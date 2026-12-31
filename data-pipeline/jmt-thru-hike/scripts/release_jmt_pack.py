#!/usr/bin/env python3
"""Create a release-grade exact-inventory JMT ``.trailmappack`` archive.

The app installer's archive contract is strict: one ``manifest.json`` plus
exactly the artifact filenames declared by that manifest, no extras, no
omissions, no case-colliding duplicates, ordinary zip stored/deflate members,
no encryption, and no zip64-only requirement. This script enforces that shape
locally, writes deterministic deflate-level-6 zip entries, and emits the
schemaVersion-1 catalog snippet, checksum file, and machine-readable release
validation report used for review before anyone uploads/publishes a release.

It performs no network access and does not publish anything.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import shutil
import sys
import zipfile
from pathlib import Path
from urllib.parse import quote, urlparse

from PIL import Image

REGION_ID_PATTERN = re.compile(r'^[A-Za-z0-9_-]+$')
SHA256_PATTERN = re.compile(r'^[0-9a-f]{64}$')
MIN_ARCHIVE_BYTES = 22
MAX_ARCHIVE_BYTES = 1_073_741_824


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def write_json(path: Path, value) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2, ensure_ascii=False, sort_keys=True, allow_nan=False) + '\n', encoding='utf-8')


def validate_artifact_filename(filename: str) -> list[str]:
    errors = []
    if not filename:
        errors.append('empty artifact filename')
    if filename.startswith('.'):
        errors.append(f'hidden artifact filename {filename!r}')
    if '\\' in filename:
        errors.append(f'artifact filename contains backslash {filename!r}')
    if '/' in filename or filename != Path(filename).name:
        errors.append(f'artifact filename is not a simple basename {filename!r}')
    if filename.lower() == 'manifest.json':
        errors.append('artifact must not reuse manifest.json')
    return errors


def validate_manifest_and_inventory(pack_dir: Path) -> tuple[dict, list[str]]:
    errors: list[str] = []
    manifest_path = pack_dir / 'manifest.json'
    if not manifest_path.is_file():
        raise ValueError(f'missing {manifest_path}')
    manifest = json.loads(manifest_path.read_text(encoding='utf-8'))
    if manifest.get('schemaVersion') != 1:
        errors.append('manifest schemaVersion is not 1')
    if not REGION_ID_PATTERN.fullmatch(str(manifest.get('regionID', ''))):
        errors.append(f'unsafe regionID {manifest.get("regionID")!r}')
    coverage = manifest.get('coverage') or {}
    if not (float(coverage.get('west', 0)) < float(coverage.get('east', 0)) and
            float(coverage.get('south', 0)) < float(coverage.get('north', 0))):
        errors.append('invalid rectangular coverage envelope')
    artifacts = manifest.get('artifacts')
    if not isinstance(artifacts, list) or not artifacts:
        errors.append('manifest artifacts missing/empty')
        artifacts = []

    expected = {'manifest.json'}
    artifact_names: list[str] = []
    lowered = {'manifest.json'}
    for artifact in artifacts:
        filename = str(artifact.get('filename', ''))
        artifact_names.append(filename)
        errors.extend(validate_artifact_filename(filename))
        key = filename.lower()
        if key in lowered:
            errors.append(f'duplicate artifact filename ignoring case: {filename}')
        lowered.add(key)
        expected.add(key)
        artifact_path = pack_dir / filename
        if not artifact_path.is_file():
            errors.append(f'missing artifact payload: {filename}')
        else:
            if int(artifact.get('bytes', -1)) != artifact_path.stat().st_size:
                errors.append(f'artifact byte count mismatch: {filename}')
            if not SHA256_PATTERN.fullmatch(str(artifact.get('sha256', '')).lower()):
                errors.append(f'artifact sha256 is not 64 lowercase hex: {filename}')
            elif sha256_file(artifact_path) != str(artifact['sha256']).lower():
                errors.append(f'artifact sha256 mismatch: {filename}')

    actual_entries = sorted(item.name for item in pack_dir.iterdir()) if pack_dir.is_dir() else []
    actual_keys = [name.lower() for name in actual_entries]
    if len(actual_keys) != len(set(actual_keys)):
        errors.append('package directory contains case-colliding duplicate filenames')
    for name in artifact_names + ['manifest.json']:
        if name.lower() not in actual_keys:
            errors.append(f'package directory missing declared entry {name}')
    for name in actual_entries:
        if name.lower() not in expected:
            errors.append(f'package directory has undeclared extra entry {name}')

    icon = next((artifact for artifact in artifacts if artifact.get('id') == 'icon'), None)
    if icon is None:
        errors.append('missing non-required icon artifact')
    elif (pack_dir / icon['filename']).is_file():
        with Image.open(pack_dir / icon['filename']) as image:
            if image.size != (128, 128) or image.mode != 'RGBA':
                errors.append(f'icon must be 128x128 RGBA, got {image.size} {image.mode}')
            alpha = image.getchannel('A')
            transparent, opaque = alpha.getextrema()
            if transparent != 0:
                errors.append('icon has no transparent pixels')
            rgb = image.convert('RGBA')
            opaque_colors = {pixel[:3] for pixel in rgb.getdata() if pixel[3] > 0}
            if opaque_colors != {(0, 0, 0)}:
                errors.append(f'icon is not black-on-transparent; colors={sorted(opaque_colors)[:5]}')

    if errors:
        raise ValueError('manifest/package validation failed:\n  - ' + '\n  - '.join(errors))
    return manifest, artifact_names


def write_deterministic_archive(pack_dir: Path, archive: Path, artifact_names: list[str]) -> None:
    archive.parent.mkdir(parents=True, exist_ok=True)
    archive.unlink(missing_ok=True)
    ordered = ['manifest.json'] + artifact_names
    with zipfile.ZipFile(archive, 'w', compression=zipfile.ZIP_DEFLATED,
                         compresslevel=6, allowZip64=False) as zf:
        for filename in ordered:
            source = pack_dir / filename
            info = zipfile.ZipInfo(filename, date_time=(1980, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            info.create_system = 3
            info.external_attr = 0o100644 << 16
            with source.open('rb') as stream, zf.open(info, 'w', force_zip64=False) as member:
                shutil.copyfileobj(stream, member, length=1024 * 1024)


def verify_archive(archive: Path, artifact_names: list[str], manifest: dict) -> dict:
    errors = []
    expected_order = ['manifest.json'] + artifact_names
    with zipfile.ZipFile(archive, 'r') as zf:
        infos = zf.infolist()
        names = [info.filename for info in infos]
        if names != expected_order:
            errors.append(f'archive entry order/inventory differs: {names!r}')
        keys = [name.lower() for name in names]
        if len(keys) != len(set(keys)):
            errors.append('archive contains case-colliding duplicate entries')
        for info in infos:
            if info.compress_type not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED):
                errors.append(f'{info.filename}: unsupported zip method {info.compress_type}')
            if info.flag_bits & 0x1:
                errors.append(f'{info.filename}: encrypted member')
            if info.is_dir():
                errors.append(f'{info.filename}: directory entry')
            if info.file_size >= 0xFFFFFFFF or info.compress_size >= 0xFFFFFFFF:
                errors.append(f'{info.filename}: zip64-sized member')
        bad = zf.testzip()
        if bad:
            errors.append(f'zip CRC failure at {bad}')
        by_name = {info.filename: info for info in infos}
        artifacts = {str(item['filename']): item for item in manifest['artifacts']}
        for filename, artifact in artifacts.items():
            info = by_name.get(filename)
            if info is None:
                errors.append(f'archive missing artifact {filename}')
                continue
            if info.file_size != int(artifact['bytes']):
                errors.append(f'{filename}: zip uncompressed size {info.file_size} != manifest {artifact["bytes"]}')
            data = zf.read(filename)
            if hashlib.sha256(data).hexdigest() != artifact['sha256'].lower():
                errors.append(f'{filename}: archived bytes hash mismatch')
    archive_size = archive.stat().st_size
    if not (MIN_ARCHIVE_BYTES <= archive_size <= MAX_ARCHIVE_BYTES):
        errors.append(f'archive size {archive_size} outside schema bounds')
    if errors:
        raise ValueError('archive validation failed:\n  - ' + '\n  - '.join(errors))
    return {
        'entries': names,
        'entryCount': len(names),
        'methods': sorted({int(info.compress_type) for info in infos}),
        'bytes': archive_size,
        'sha256': sha256_file(archive),
    }


def valid_https_url(value: str) -> bool:
    parsed = urlparse(value)
    return (parsed.scheme.lower() == 'https' and bool(parsed.netloc) and
            not parsed.username and not parsed.password and not parsed.fragment)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--pack-dir', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True, help='release output directory')
    parser.add_argument('--archive-name', help='defaults to <revision>.trailmappack')
    parser.add_argument('--download-url',
                        help='HTTPS asset URL; default follows Thompson818/trailmap-region-packs release layout')
    parser.add_argument('--replace', action='store_true')
    args = parser.parse_args()

    try:
        pack_dir = args.pack_dir.resolve()
        output = args.output.resolve()
        manifest, artifact_names = validate_manifest_and_inventory(pack_dir)
        region_id = manifest['regionID']
        revision = manifest['revision']
        archive_name = args.archive_name or f'{revision}.trailmappack'
        if not archive_name.endswith('.trailmappack') or '/' in archive_name or '\\' in archive_name:
            raise ValueError(f'invalid archive name {archive_name!r}')
        download_url = args.download_url or (
            'https://github.com/Thompson818/trailmap-region-packs/releases/download/'
            f'{quote(revision, safe="")}/{quote(archive_name, safe="")}'
        )
        if not valid_https_url(download_url):
            raise ValueError(f'download URL is not a clean HTTPS URL: {download_url}')
        if output.exists():
            if not args.replace:
                raise ValueError(f'output exists; pass --replace: {output}')
            shutil.rmtree(output)
        output.mkdir(parents=True)

        archive = output / archive_name
        write_deterministic_archive(pack_dir, archive, artifact_names)
        archive_report = verify_archive(archive, artifact_names, manifest)
        digest = archive_report['sha256']
        archive_size = archive_report['bytes']

        checksum_name = 'SHA256SUMS.txt'
        (output / checksum_name).write_text(f'{digest}  {archive_name}\n', encoding='ascii')
        entry = {
            'regionID': region_id,
            'name': manifest['name'],
            'revision': revision,
            'replaces': [],
            'generationDate': manifest['generationDate'],
            'packKind': manifest.get('packKind', 'standard'),
            'bytes': archive_size,
            'sha256': digest,
            'downloadURL': download_url,
        }
        catalog = {'schemaVersion': 1, 'packs': [entry]}
        write_json(output / 'jmt-thru-hike-catalog-entry.json', entry)
        write_json(output / 'jmt-thru-hike-catalog-snippet.json', catalog)
        report = {
            'archive': str(archive),
            'archiveName': archive_name,
            'bytes': archive_size,
            'sha256': digest,
            'sha256Sums': str(output / checksum_name),
            'catalogEntry': str(output / 'jmt-thru-hike-catalog-entry.json'),
            'catalogSnippet': str(output / 'jmt-thru-hike-catalog-snippet.json'),
            'downloadURL': download_url,
            'zip': archive_report,
            'manifest': {
                'schemaVersion': manifest['schemaVersion'],
                'regionID': region_id,
                'revision': revision,
                'name': manifest['name'],
                'packKind': manifest.get('packKind'),
                'generationDate': manifest.get('generationDate'),
                'artifactCount': len(manifest['artifacts']),
                'totalArtifactBytes': sum(int(item['bytes']) for item in manifest['artifacts']),
            },
            'catalogValidation': {
                'schemaVersion': 1,
                'regionIDPattern': bool(REGION_ID_PATTERN.fullmatch(region_id)),
                'sha256LowerHex64': bool(SHA256_PATTERN.fullmatch(digest)),
                'bytesInClientRange': MIN_ARCHIVE_BYTES <= archive_size <= MAX_ARCHIVE_BYTES,
                'httpsDownloadURL': valid_https_url(download_url),
                'hostingNote': 'The downloadURL is a release-asset target. Upload and anonymously verify the asset before publishing the catalog.',
            },
            'publicationStatus': 'local candidate only; not uploaded or published by this script',
        }
        write_json(output / 'release-validation.json', report)
        print(json.dumps(report, indent=2, sort_keys=True), flush=True)
        return 0
    except (OSError, ValueError, KeyError, json.JSONDecodeError, zipfile.BadZipFile) as exc:
        print(f'error: {exc}', file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main())
