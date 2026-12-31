#!/usr/bin/env python3
"""Build a deterministic repository-level schema-v2 compressed routes index.

The builder reads metadata columns from one or more production schema-v2
``routes.sqlite`` files, binds each database to exact candidate catalog pack
metadata, emits canonical JSON plus deterministic gzip bytes, and emits the
catalog ``routesIndex`` digest/byte-count fields.  It does not update catalogs,
upload assets, or approve route content.
"""
from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import os
import sys
import tempfile
import zlib
from pathlib import Path

SCRIPT_PATH = Path(__file__).resolve()
VALIDATOR_PATH = SCRIPT_PATH.with_name('validate-repository-routes-index.py')


def load_validator_module():
    spec = importlib.util.spec_from_file_location('repository_routes_index_validator', VALIDATOR_PATH)
    if spec is None or spec.loader is None:
        raise RuntimeError(f'could not load validator module at {VALIDATOR_PATH}')
    module = importlib.util.module_from_spec(spec)
    # dataclasses inspect sys.modules for their defining module while the
    # validator module is being executed, so register it before exec_module.
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


rv = load_validator_module()

DEFAULT_PRODUCER_NAME = 'trailmap-data-pipeline'
DEFAULT_PRODUCER_VERSION = '1'


def deterministic_gzip(data: bytes) -> bytes:
    """RFC 1952 gzip, compression level 9, zero mtime, and no stored filename.

    Build the container explicitly instead of relying on platform-dependent
    gzip header bytes.  XFL 2 denotes maximum compression and OS 255 denotes
    an unknown/neutral operating system, matching Python's common deterministic
    gzip representation while remaining stable across platforms.
    """
    compressor = zlib.compressobj(
        9,
        zlib.DEFLATED,
        -zlib.MAX_WBITS,
        zlib.DEF_MEM_LEVEL,
        zlib.Z_DEFAULT_STRATEGY,
    )
    deflated = compressor.compress(data) + compressor.flush()
    header = b'\x1f\x8b\x08\x00\x00\x00\x00\x00\x02\xff'
    trailer = (zlib.crc32(data) & 0xffffffff).to_bytes(4, 'little')
    trailer += (len(data) & 0xffffffff).to_bytes(4, 'little')
    return header + deflated + trailer


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def assemble_index(input_specs, catalog, index_revision, generated_at, producer):
    """Extract and validate one complete candidate document.

    The builder calls this twice for valid inputs so database re-reads,
    canonical serialization, and compression are all covered by the rebuild
    digest comparison.
    """
    errors = []
    sections = []
    input_summaries = []
    seen_regions = {}

    for spec in input_specs:
        extracted = rv.inspect_routes_sqlite(spec.path)
        errors.extend(extracted['errors'])
        meta = extracted['meta']
        actual_region = meta.get('regionID')
        if spec.region_id is not None and actual_region != spec.region_id:
            errors.append(
                f'{spec.path}: SQLite meta regionID {actual_region!r} does not match mapped region {spec.region_id!r}')
        region_id = spec.region_id or actual_region
        if not isinstance(region_id, str) or not rv.REGION_ID_RE.fullmatch(region_id):
            errors.append(f'{spec.path}: cannot determine a valid regionID for this routes.sqlite input')
            continue
        if region_id in seen_regions:
            errors.append(f'{spec.path}: duplicate routes.sqlite input for region {region_id!r} (also {seen_regions[region_id]})')
            continue
        seen_regions[region_id] = str(spec.path)

        catalog_pack = catalog.get('packs', {}).get(region_id)
        if catalog_pack is None:
            errors.append(f'{spec.path}: candidate catalog has no pack with regionID {region_id!r}')
            continue
        rv.validate_mapping_assertions(spec, catalog_pack, errors)

        compatible_revision = meta.get('compatibleMapRevision')
        catalog_revision = catalog_pack.get('revision')
        if compatible_revision != catalog_revision:
            errors.append(
                f'{spec.path}: compatibleMapRevision {compatible_revision!r} does not exactly match '
                f'candidate catalog revision {catalog_revision!r} for {region_id!r}')

        section = {
            'regionID': region_id,
            'packRevision': catalog_revision,
            'packName': catalog_pack.get('name'),
            'packKind': catalog_pack.get('effectivePackKind', 'standard'),
            'routeCatalogRevision': meta.get('catalogRevision'),
            'routeCatalogSha256': extracted['sha256'],
            'routes': extracted['routes'],
        }
        sections.append(section)
        input_summaries.append({
            'regionID': region_id,
            'path': str(spec.path),
            'routeCount': extracted['rowCount'],
            'routeCatalogRevision': meta.get('catalogRevision'),
            'routeCatalogSha256': extracted['sha256'],
        })

    sections.sort(key=lambda section: section.get('regionID', ''))
    document = {
        'format': rv.FORMAT,
        'schemaVersion': rv.SCHEMA_VERSION,
        'indexRevision': index_revision,
        'generatedAt': generated_at,
        'producer': producer,
        'packs': sections,
    }
    validation = rv.validate_artifact_document(document, catalog=catalog)
    errors.extend(validation['errors'])
    return {
        'document': document,
        'errors': errors,
        'warnings': validation['warnings'],
        'packCount': validation['packCount'],
        'routeCount': validation['routeCount'],
        'inputs': input_summaries,
    }


def serialize_and_compress(document):
    errors = []
    try:
        json_bytes = rv.canonical_json_bytes(document)
    except (TypeError, ValueError, RecursionError) as error:
        return None, None, [f'assembled document is not serializable as canonical JSON: {error}']
    compressed = deterministic_gzip(json_bytes)
    if len(compressed) < rv.MIN_COMPRESSED_BYTES:
        errors.append(
            f'compressed artifact byte count {len(compressed)} is below the {rv.MIN_COMPRESSED_BYTES}-byte minimum')
    if len(compressed) > rv.MAX_COMPRESSED_BYTES:
        errors.append(
            f'compressed artifact byte count {len(compressed)} exceeds the {rv.MAX_COMPRESSED_BYTES}-byte cap')
    if len(json_bytes) > rv.MAX_DECOMPRESSED_BYTES:
        errors.append(
            f'decompressed JSON byte count {len(json_bytes)} exceeds the {rv.MAX_DECOMPRESSED_BYTES}-byte cap')
    facts = rv.gzip_header_facts(compressed)
    if not facts or not facts['reproducible']:
        errors.append('internal gzip output does not have the required zero-mtime/no-filename header')
    return json_bytes, compressed, errors


def stage_bytes(path: Path, data: bytes):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary_name = tempfile.mkstemp(prefix=path.name + '.', suffix='.tmp', dir=path.parent)
    temporary = Path(temporary_name)
    try:
        with os.fdopen(fd, 'wb') as stream:
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
    except Exception:
        try:
            temporary.unlink(missing_ok=True)
        except OSError:
            pass
        raise
    return temporary


def atomic_write_many(outputs):
    """Write all byte outputs through temporary files, then replace destinations."""
    staged = []
    try:
        for path, data in outputs:
            staged.append((Path(path), stage_bytes(Path(path), data)))
        for destination, temporary in staged:
            os.replace(temporary, destination)
    except Exception:
        for _, temporary in staged:
            try:
                temporary.unlink(missing_ok=True)
            except OSError:
                pass
        raise


def build_command(args) -> int:
    errors = []
    warnings = []
    output_candidates = [Path(args.output_json), Path(args.output_gzip)]
    if args.descriptor_output:
        output_candidates.append(Path(args.descriptor_output))
    seen_outputs = {}
    for output_path in output_candidates:
        key = str(output_path.expanduser().resolve(strict=False)).lower()
        if key in seen_outputs:
            errors.append(f'output paths must be distinct: {output_path} is repeated')
        seen_outputs[key] = output_path

    catalog, catalog_errors = rv.load_catalog(Path(args.catalog))
    errors.extend(catalog_errors)

    input_specs, input_errors = rv.collect_pack_inputs(
        positional_paths=args.databases or (),
        database_options=args.database or (),
        pack_options=args.pack or (),
        metadata_files=args.pack_metadata or (),
        require_inputs=True,
    )
    errors.extend(input_errors)

    producer = {'name': args.producer_name, 'version': args.producer_version}
    first = None
    second = None
    json_bytes = None
    compressed = None
    first_digest = None
    second_digest = None
    deterministic = False

    if catalog is not None and input_specs and not errors:
        first = assemble_index(
            input_specs, catalog, args.index_revision, args.generated_at, producer)
        errors.extend(first['errors'])
        warnings.extend(first['warnings'])
        if not errors:
            json_bytes, compressed, serialization_errors = serialize_and_compress(first['document'])
            errors.extend(serialization_errors)
        if not errors:
            first_digest = sha256_bytes(compressed)
            # A complete second extraction/assembly/serialization/compression pass.
            second = assemble_index(
                input_specs, catalog, args.index_revision, args.generated_at, producer)
            if second['errors']:
                errors.extend(f'deterministic rebuild failed: {message}' for message in second['errors'])
            else:
                second_json, second_compressed, second_serialization_errors = serialize_and_compress(second['document'])
                errors.extend(f'deterministic rebuild failed: {message}' for message in second_serialization_errors)
                if not second_serialization_errors:
                    second_digest = sha256_bytes(second_compressed)
                    deterministic = (first['document'] == second['document']
                                     and json_bytes == second_json
                                     and compressed == second_compressed
                                     and first_digest == second_digest)
                    if not deterministic:
                        errors.append(
                            'deterministic rebuild mismatch: compressed SHA-256 values differ '
                            f'({first_digest} versus {second_digest})')
    elif not errors:
        # collect_pack_inputs(require_inputs=True) normally prevents this path;
        # keep it as a defensive invariant.
        errors.append('no valid catalog/input combination was available')

    chosen = first if first is not None else {
        'packCount': 0,
        'routeCount': 0,
        'inputs': [],
        'document': None,
    }
    compressed_bytes = len(compressed) if compressed is not None else None
    digest = first_digest if deterministic else None
    descriptor = None
    if digest is not None and compressed_bytes is not None:
        descriptor = {
            'schemaVersion': 2,
            'encoding': 'gzip',
            'bytes': compressed_bytes,
            'sha256': digest,
        }

    outputs_written = []
    if not errors and json_bytes is not None and compressed is not None and descriptor is not None:
        outputs = [
            (Path(args.output_json), json_bytes),
            (Path(args.output_gzip), compressed),
        ]
        if args.descriptor_output:
            descriptor_json = (json.dumps(descriptor, ensure_ascii=False, sort_keys=True,
                                          separators=(',', ':')) + '\n').encode('utf-8')
            outputs.append((Path(args.descriptor_output), descriptor_json))
        try:
            atomic_write_many(outputs)
            outputs_written = [str(path) for path, _ in outputs]
        except OSError as error:
            errors.append(f'could not write output artifacts atomically: {error}')

    indexed_regions = []
    if chosen.get('document') is not None:
        indexed_regions = [pack.get('regionID') for pack in chosen['document'].get('packs', [])]
    catalog_regions = sorted(catalog.get('packs', {})) if catalog is not None else []
    unindexed_regions = sorted(set(catalog_regions) - set(indexed_regions))

    report = {
        'valid': not errors,
        'mode': 'build',
        'indexRevision': args.index_revision,
        'generatedAt': args.generated_at,
        'producer': producer,
        'catalog': str(Path(args.catalog)),
        'catalogPackCount': len(catalog_regions),
        'indexedPackCount': chosen.get('packCount', 0),
        'unindexedRegionIDs': unindexed_regions,
        'packCount': chosen.get('packCount', 0),
        'routeCount': chosen.get('routeCount', 0),
        'jsonBytes': len(json_bytes) if json_bytes is not None else None,
        'compressedBytes': compressed_bytes,
        'sha256': digest,
        'deterministicRebuild': deterministic,
        'deterministicRebuildSha256': second_digest,
        'descriptor': descriptor,
        'outputs': {
            'json': str(Path(args.output_json)) if not errors else None,
            'gzip': str(Path(args.output_gzip)) if not errors else None,
            'descriptor': str(Path(args.descriptor_output)) if args.descriptor_output and not errors else None,
            'written': outputs_written,
        },
        'sqliteInputs': chosen.get('inputs', []),
        'errors': errors,
        'warnings': warnings,
    }

    report_bytes = (json.dumps(report, ensure_ascii=False, sort_keys=True, indent=2) + '\n').encode('utf-8')
    if args.report_output and not errors:
        try:
            atomic_write_many([(Path(args.report_output), report_bytes)])
        except OSError as error:
            report['valid'] = False
            report['errors'].append(f'could not write report output: {error}')
            errors = report['errors']
            report_bytes = (json.dumps(report, ensure_ascii=False, sort_keys=True, indent=2) + '\n').encode('utf-8')

    if args.json:
        print(json.dumps(report, ensure_ascii=False, sort_keys=True, separators=(',', ':')))
    else:
        if report['valid']:
            print(f"built: {report['packCount']} packs, {report['routeCount']} routes")
            print(f"compressed: {report['compressedBytes']} bytes sha256={report['sha256']}")
            print(f"deterministic rebuild: {report['deterministicRebuild']}")
        else:
            print('build failed:')
            for error in report['errors']:
                print(f'  - {error}')
        for warning in report['warnings']:
            print(f'warning: {warning}')
    return 0 if report['valid'] else 1


def make_argument_parser():
    parser = argparse.ArgumentParser(
        description='Build a deterministic repository-level schema-v2 compressed routes index.',
        epilog=(
            'The descriptor output intentionally omits url. After immutable upload, copy these exact '
            'schemaVersion/encoding/bytes/sha256 fields under catalog routesIndex and add the immutable HTTPS URL. '
            'This tool never updates production catalogs or approves route content.'
        ),
    )
    parser.add_argument('databases', nargs='*',
                        help='routes.sqlite paths; region binding is read from SQLite meta')
    parser.add_argument('--catalog', required=True, help='candidate repository catalog.json')
    parser.add_argument('--database', action='append', default=[],
                        help='additional routes.sqlite path; region binding is read from SQLite meta')
    parser.add_argument('--pack', action='append', default=[],
                        help='explicit REGION_ID=path input mapping')
    parser.add_argument('--pack-metadata', action='append', default=[],
                        help='JSON input mapping file with schemaVersion 1 and packs[] entries')
    parser.add_argument('--index-revision', required=True,
                        help='publisher-supplied immutable index revision (1...128 chars)')
    parser.add_argument('--generated-at', required=True,
                        help='publisher-supplied frozen RFC 3339 UTC release timestamp')
    parser.add_argument('--producer-name', default=DEFAULT_PRODUCER_NAME,
                        help=f'producer name (default: {DEFAULT_PRODUCER_NAME})')
    parser.add_argument('--producer-version', default=DEFAULT_PRODUCER_VERSION,
                        help=f'producer version string (default: {DEFAULT_PRODUCER_VERSION})')
    parser.add_argument('--output-json', required=True, help='canonical uncompressed JSON output path')
    parser.add_argument('--output-gzip', required=True, help='deterministic gzip artifact output path')
    parser.add_argument('--descriptor-output', help='optional bare catalog routesIndex descriptor JSON output')
    parser.add_argument('--report-output', help='optional detailed JSON build report path')
    parser.add_argument('--json', action='store_true', help='print a machine-readable JSON report')
    return parser


def main(argv=None):
    args = make_argument_parser().parse_args(argv)
    return build_command(args)


if __name__ == '__main__':
    sys.exit(main())
