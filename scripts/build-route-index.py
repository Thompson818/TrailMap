#!/usr/bin/env python3
"""Build and validate deterministic schemaVersion-1 remote route indexes.

The index is a small public catalog artifact derived from a schema-v2
``routes.sqlite`` database. It deliberately contains only stable route IDs,
display names, and optional scalar search metadata; geometry and elevation
profiles remain inside the offline pack.
"""
import argparse
import json
import math
import os
import re
import sqlite3
import sys
import tempfile
from pathlib import Path

INDEX_SCHEMA_VERSION = 1
ROUTE_DATABASE_SCHEMA_VERSION = 2
DEFAULT_MAX_BYTES = 1024 * 1024
REGION_ID = re.compile(r'^[A-Za-z0-9_-]+$')
ROUTE_ID = re.compile(r'^[a-z0-9]+(?:-[a-z0-9]+)*$')
TOP_LEVEL_KEYS = {'schemaVersion', 'regionID', 'revision', 'routes'}
REQUIRED_ROUTE_KEYS = {'id', 'name'}
OPTIONAL_ROUTE_KEYS = {'distanceMeters', 'gainMeters'}
ALLOWED_ROUTE_KEYS = REQUIRED_ROUTE_KEYS | OPTIONAL_ROUTE_KEYS
GEOMETRY_KEYS = {
    'geometry', 'geometry_blob', 'geometryBlob', 'profile', 'profile_blob',
    'profileBlob', 'coordinates', 'linestring', 'lineString', 'bbox', 'bounds',
}


def fail(errors, message):
    errors.append(message)


def valid_region_id(value):
    return isinstance(value, str) and REGION_ID.fullmatch(value) is not None


def valid_revision(value):
    return isinstance(value, str) and bool(value.strip()) and '\x00' not in value


def valid_metric(value):
    return (type(value) in (int, float) and math.isfinite(value) and value >= 0)


def canonical_metric(value):
    """Return the same JSON number in a compact deterministic form."""
    if type(value) is int:
        return value
    if type(value) is float and value.is_integer():
        return int(value)
    return value


def open_readonly(path):
    return sqlite3.connect(path.resolve().as_uri() + '?mode=ro', uri=True)


def validate_common_identity(region_id, revision, errors):
    if not valid_region_id(region_id):
        fail(errors, f'regionID {region_id!r} does not match ^[A-Za-z0-9_-]+$')
    if not valid_revision(revision):
        fail(errors, 'revision must be a non-empty opaque string without NUL')


def validate_metric_pair(route_id, distance, gain, errors):
    if not valid_metric(distance):
        fail(errors, f'{route_id}: distance_m is not a finite non-negative number')
    if not valid_metric(gain):
        fail(errors, f'{route_id}: gain_m is not a finite non-negative number')


def read_published_routes(database_path, region_id, revision, errors):
    """Read and validate route rows, returning rows in canonical ID order."""
    rows = []
    try:
        db = open_readonly(database_path)
    except (OSError, sqlite3.Error, ValueError) as error:
        fail(errors, f'cannot open schema-v2 routes database: {error}')
        return rows

    try:
        try:
            user_version = db.execute('PRAGMA user_version').fetchone()[0]
            if user_version != ROUTE_DATABASE_SCHEMA_VERSION:
                fail(errors, f'SQLite PRAGMA user_version is {user_version}, not {ROUTE_DATABASE_SCHEMA_VERSION}')
        except sqlite3.Error as error:
            fail(errors, f'cannot read SQLite user_version: {error}')

        try:
            quick_check_rows = db.execute('PRAGMA quick_check').fetchall()
            if any(row[0] != 'ok' for row in quick_check_rows):
                detail = '; '.join(str(row[0]) for row in quick_check_rows[:3])
                fail(errors, f'SQLite quick_check failed: {detail}')
        except sqlite3.Error as error:
            fail(errors, f'SQLite quick_check could not run: {error}')

        meta_available = False
        try:
            meta = dict(db.execute('SELECT key,value FROM meta'))
            meta_available = True
        except sqlite3.Error as error:
            meta = {}
            fail(errors, f'cannot read schema-v2 meta table: {error}')
        if meta_available:
            if meta.get('schemaVersion') != str(ROUTE_DATABASE_SCHEMA_VERSION):
                fail(errors, f'meta schemaVersion is {meta.get("schemaVersion")!r}, not "2"')
            if meta.get('regionID') != region_id:
                fail(errors, f'regionID mismatch: expected {region_id!r}, database has {meta.get("regionID")!r}')
            if meta.get('compatibleMapRevision') != revision:
                fail(errors, 'revision mismatch: expected exact public catalog revision '
                           f'{revision!r}, database compatibleMapRevision is '
                           f'{meta.get("compatibleMapRevision")!r}')

        try:
            table_columns = {row[1] for row in db.execute('PRAGMA table_info(routes)')}
        except sqlite3.Error as error:
            table_columns = set()
            fail(errors, f'cannot inspect routes table: {error}')
        required_columns = {'id', 'name', 'status', 'distance_m', 'gain_m'}
        missing_columns = sorted(required_columns - table_columns)
        if missing_columns:
            fail(errors, 'routes table is missing required columns: ' + ', '.join(missing_columns))
            return rows

        try:
            rows = list(db.execute('SELECT id,name,status,distance_m,gain_m FROM routes'))
        except sqlite3.Error as error:
            rows = []
            fail(errors, f'cannot read routes table: {error}')
    finally:
        db.close()

    seen_ids = set()
    valid_rows = []
    for row in rows:
        route_id, name, status, distance, gain = row
        row_valid = True
        if not isinstance(route_id, str) or ROUTE_ID.fullmatch(route_id or '') is None:
            fail(errors, f'{route_id!r}: route id is not a stable lowercase slug')
            row_valid = False
        elif route_id in seen_ids:
            fail(errors, f'{route_id}: duplicate route id')
            row_valid = False
        else:
            seen_ids.add(route_id)

        if not isinstance(name, str) or not name.strip():
            fail(errors, f'{route_id}: route name is empty or not a string')
            row_valid = False
        if status != 'published':
            fail(errors, f'{route_id}: status is {status!r}, not "published"')
            row_valid = False
        before_metric_errors = len(errors)
        validate_metric_pair(route_id, distance, gain, errors)
        if len(errors) != before_metric_errors:
            row_valid = False
        if row_valid:
            valid_rows.append((route_id, name, distance, gain))

    # Route IDs are stable across display-name changes, so canonical artifact
    # order is ascending ASCII slug rather than presentation/name order.
    valid_rows.sort(key=lambda row: row[0])
    return valid_rows


def canonical_index_bytes(document):
    text = json.dumps(document, ensure_ascii=False, allow_nan=False, separators=(',', ':'))
    return (text + '\n').encode('utf-8')


def write_bytes_atomically(path, payload):
    path.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temporary_name = tempfile.mkstemp(prefix=path.name + '.', suffix='.tmp', dir=path.parent)
    try:
        with os.fdopen(descriptor, 'wb') as handle:
            handle.write(payload)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary_name, path)
    except Exception:
        try:
            os.unlink(temporary_name)
        except OSError:
            pass
        raise


def base_report(mode, region_id, revision, max_bytes):
    return {
        'valid': False,
        'mode': mode,
        'regionID': region_id,
        'revision': revision,
        'routeCount': 0,
        'bytes': 0,
        'maxBytes': max_bytes,
        'errors': [],
        'warnings': [],
    }


def build_index(database_path, region_id, revision, output_path, max_bytes=DEFAULT_MAX_BYTES,
                include_metrics=True):
    report = base_report('build', region_id, revision, max_bytes)
    report['output'] = str(output_path)
    errors = report['errors']

    if max_bytes < 1:
        fail(errors, f'max bytes must be positive, got {max_bytes}')
    validate_common_identity(region_id, revision, errors)
    if errors:
        return report

    rows = read_published_routes(database_path, region_id, revision, errors)
    routes = []
    for route_id, name, distance, gain in rows:
        item = {'id': route_id, 'name': name}
        if include_metrics:
            item['distanceMeters'] = canonical_metric(distance)
            item['gainMeters'] = canonical_metric(gain)
        routes.append(item)

    report['routeCount'] = len(routes)
    if errors:
        return report

    document = {
        'schemaVersion': INDEX_SCHEMA_VERSION,
        'regionID': region_id,
        'revision': revision,
        'routes': routes,
    }
    try:
        payload = canonical_index_bytes(document)
    except (TypeError, ValueError) as error:
        fail(errors, f'index JSON is not representable: {error}')
        return report
    report['bytes'] = len(payload)
    if len(payload) > max_bytes:
        fail(errors, f'index is {len(payload)} bytes, exceeding the {max_bytes}-byte cap')
        return report

    try:
        write_bytes_atomically(output_path, payload)
    except OSError as error:
        fail(errors, f'cannot write index atomically: {error}')
        return report

    report['valid'] = True
    return report


def validate_route_entry(entry, position, errors):
    if not isinstance(entry, dict):
        fail(errors, f'routes[{position}] is not an object')
        return None

    keys = set(entry)
    missing = sorted(REQUIRED_ROUTE_KEYS - keys)
    if missing:
        fail(errors, f'routes[{position}] missing required keys: ' + ', '.join(missing))
    unknown = sorted(keys - ALLOWED_ROUTE_KEYS)
    geometry_keys = sorted(keys & GEOMETRY_KEYS)
    if geometry_keys:
        fail(errors, f'routes[{position}] contains geometry/profile data keys: ' + ', '.join(geometry_keys))
    elif unknown:
        fail(errors, f'routes[{position}] contains keys outside schemaVersion 1: ' + ', '.join(unknown))

    route_id = entry.get('id')
    if not isinstance(route_id, str) or ROUTE_ID.fullmatch(route_id or '') is None:
        fail(errors, f'routes[{position}]: id is not a stable lowercase slug')
        route_id = None

    name = entry.get('name')
    if not isinstance(name, str) or not name.strip():
        fail(errors, f'routes[{position}] ({route_id or "unknown"}): name is empty or not a string')

    for key in sorted(OPTIONAL_ROUTE_KEYS & keys):
        if not valid_metric(entry.get(key)):
            fail(errors, f'routes[{position}] ({route_id or "unknown"}): {key} is not a finite non-negative number')
    return route_id


def validate_index_document(document, region_id, revision, errors):
    if not isinstance(document, dict):
        fail(errors, 'index root is not a JSON object')
        return 0

    keys = set(document)
    missing = sorted(TOP_LEVEL_KEYS - keys)
    unknown = sorted(keys - TOP_LEVEL_KEYS)
    if missing:
        fail(errors, 'index missing required keys: ' + ', '.join(missing))
    if unknown:
        fail(errors, 'index contains keys outside schemaVersion 1: ' + ', '.join(unknown))

    schema_version = document.get('schemaVersion')
    if type(schema_version) is not int or schema_version != INDEX_SCHEMA_VERSION:
        fail(errors, f'schemaVersion must be integer 1, got {schema_version!r}')

    actual_region = document.get('regionID')
    if not isinstance(actual_region, str) or not valid_region_id(actual_region):
        fail(errors, f'index regionID {actual_region!r} is invalid')
    elif actual_region != region_id:
        fail(errors, f'regionID mismatch: expected {region_id!r}, index has {actual_region!r}')

    actual_revision = document.get('revision')
    if not isinstance(actual_revision, str) or not valid_revision(actual_revision):
        fail(errors, f'index revision {actual_revision!r} is invalid')
    elif actual_revision != revision:
        fail(errors, f'revision mismatch: expected {revision!r}, index has {actual_revision!r}')

    routes = document.get('routes')
    if not isinstance(routes, list):
        fail(errors, 'routes is not an array')
        return 0

    ids = []
    seen = set()
    for position, entry in enumerate(routes):
        route_id = validate_route_entry(entry, position, errors)
        if route_id is not None:
            if route_id in seen:
                fail(errors, f'{route_id}: duplicate route id')
            seen.add(route_id)
            ids.append(route_id)

    if ids != sorted(ids):
        fail(errors, 'routes are not in canonical ascending id order')
    return len(routes)


def validate_index(index_path, region_id, revision, max_bytes=DEFAULT_MAX_BYTES):
    report = base_report('validate', region_id, revision, max_bytes)
    report['index'] = str(index_path)
    errors = report['errors']

    if max_bytes < 1:
        fail(errors, f'max bytes must be positive, got {max_bytes}')
    validate_common_identity(region_id, revision, errors)
    if errors:
        return report

    try:
        payload = index_path.read_bytes()
    except OSError as error:
        fail(errors, f'cannot read index: {error}')
        return report

    report['bytes'] = len(payload)
    if len(payload) > max_bytes:
        fail(errors, f'index is {len(payload)} bytes, exceeding the {max_bytes}-byte cap')
    if not payload:
        fail(errors, 'index is empty')
        return report

    try:
        document = json.loads(payload.decode('utf-8'))
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        fail(errors, f'index is not valid UTF-8 JSON: {error}')
        return report

    report['routeCount'] = validate_index_document(document, region_id, revision, errors)
    report['valid'] = not errors
    return report


def first_path(positional, option, label, errors):
    if positional is not None and option is not None and Path(positional) != option:
        fail(errors, f'{label} supplied both positionally and by option with different values')
    return option if option is not None else (Path(positional) if positional is not None else None)


def normalize_argv(argv):
    """Accept subcommands and the documented flat ``--mode`` spelling.

    ``build`` remains the implicit mode so the primary producer invocation is
    short, while ``validate`` is available both as a subcommand and as
    ``--mode validate``. This is CLI compatibility sugar only; all modes use
    the same validated arguments.
    """
    if not argv or argv[0] in ('build', 'validate', '-h', '--help'):
        return list(argv)

    mode = None
    rest = []
    index = 0
    while index < len(argv):
        argument = argv[index]
        if argument == '--mode' and index + 1 < len(argv):
            mode = argv[index + 1].lower()
            index += 2
        elif argument.startswith('--mode='):
            mode = argument.split('=', 1)[1].lower()
            index += 1
        elif argument == '--validate':
            mode = 'validate'
            index += 1
        else:
            rest.append(argument)
            index += 1
    if mode is None:
        mode = 'build'
    return [mode] + rest


def make_parser():
    parser = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog='''examples:
  build-route-index.py build --database routes.sqlite --region-id glacier-national-park \\
      --revision 2026-12-29.1 --output glacier-route-index.json --json
  build-route-index.py validate --index glacier-route-index.json \\
      --region-id glacier-national-park --revision 2026-12-29.1 --json

The flat forms --mode build and --mode validate are also accepted.
''')
    subparsers = parser.add_subparsers(dest='command', required=True)

    def identity_arguments(subparser):
        subparser.add_argument('--region-id', '--regionID', dest='region_id', required=True,
                               help='exact public catalog regionID')
        subparser.add_argument('--revision', '--catalog-revision', dest='revision', required=True,
                               help='exact public catalog pack revision')
        subparser.add_argument('--max-bytes', type=int, default=DEFAULT_MAX_BYTES,
                               help=f'index byte cap (default {DEFAULT_MAX_BYTES})')
        subparser.add_argument('--json', action='store_true', help='print only a machine-readable report')

    build = subparsers.add_parser('build', help='build an index from schema-v2 routes.sqlite')
    build.add_argument('database_positional', nargs='?', metavar='routes.sqlite')
    build.add_argument('--database', '--routes-sqlite', '--input', dest='database', type=Path,
                       help='schema-v2 routes.sqlite path')
    build.add_argument('--output', '--output-path', '-o', type=Path, required=True, help='output JSON path')
    metrics = build.add_mutually_exclusive_group()
    metrics.add_argument('--include-metrics', dest='include_metrics', action='store_true', default=True,
                         help='include optional distanceMeters/gainMeters (default)')
    metrics.add_argument('--no-metrics', dest='include_metrics', action='store_false',
                         help='emit only id and name for every route')
    identity_arguments(build)

    validate = subparsers.add_parser('validate', help='validate an existing index against the contract')
    validate.add_argument('index_positional', nargs='?', metavar='route-index.json')
    validate.add_argument('--index', '--route-index', '--input', dest='index', type=Path,
                          help='existing index JSON path')
    identity_arguments(validate)
    return parser


def print_report(report, as_json):
    if as_json:
        print(json.dumps(report, indent=2, sort_keys=True))
        return
    status = 'VALID' if report['valid'] else 'INVALID'
    target = report.get('output') or report.get('index') or 'route index'
    print(f"{status}: {report['routeCount']} routes, {report['bytes']} bytes "
          f"(cap {report['maxBytes']}): {target}")
    for warning in report['warnings']:
        print('warning:', warning)
    for error in report['errors']:
        print('error:', error)


def main(argv=None):
    parser = make_parser()
    args = parser.parse_args(normalize_argv(list(sys.argv[1:] if argv is None else argv)))
    errors = []
    if args.command == 'build':
        database = first_path(args.database_positional, args.database, 'routes.sqlite path', errors)
        if database is None:
            errors.append('routes.sqlite path is required (positional or --database)')
        if errors:
            report = base_report('build', args.region_id, args.revision, args.max_bytes)
            report['output'] = str(args.output)
            report['errors'] = errors
        else:
            report = build_index(database, args.region_id, args.revision, args.output,
                                 args.max_bytes, args.include_metrics)
    else:
        index = first_path(args.index_positional, args.index, 'index path', errors)
        if index is None:
            errors.append('index path is required (positional or --index)')
        if errors:
            report = base_report('validate', args.region_id, args.revision, args.max_bytes)
            report['errors'] = errors
        else:
            report = validate_index(index, args.region_id, args.revision, args.max_bytes)

    print_report(report, args.json)
    return 0 if report['valid'] else 1


if __name__ == '__main__':
    sys.exit(main())
