#!/usr/bin/env python3
"""Validate a production schema-v2 included-route catalog and its manifest entry."""
import argparse
import hashlib
import json
import math
import re
import sqlite3
import sys
import zlib
from pathlib import Path

ROUTE_ID = re.compile(r'^[a-z0-9]+(?:-[a-z0-9]+)*$')


def fail(errors, message):
    errors.append(message)


def decode_json_blob(encoding, blob, label, errors):
    try:
        if encoding == 'identity-json':
            raw = blob
        elif encoding == 'zlib-json':
            raw = zlib.decompress(blob)
        else:
            fail(errors, f'{label}: unsupported encoding {encoding!r}')
            return None
        return json.loads(raw)
    except Exception as error:
        fail(errors, f'{label}: undecodable {encoding} JSON: {error}')
        return None


def validate(manifest_path, pack_dir):
    errors = []
    warnings = []
    manifest_path = manifest_path.resolve()
    pack_dir = pack_dir.resolve()
    try:
        manifest = json.loads(manifest_path.read_text())
    except Exception as error:
        return {'valid': False, 'errors': [f'manifest unreadable: {error}'], 'warnings': warnings}

    artifacts = [artifact for artifact in manifest.get('artifacts', []) if artifact.get('id') == 'includedRoutes']
    if not artifacts:
        return {'valid': True, 'includedRoutes': False, 'errors': [], 'warnings': warnings,
                'message': 'No includedRoutes artifact declared; package has no Included Routes.'}
    if len(artifacts) != 1:
        fail(errors, 'includedRoutes artifact declared more than once')
        return {'valid': False, 'errors': errors, 'warnings': warnings}
    artifact = artifacts[0]
    region_id = manifest.get('regionID')
    revision = manifest.get('revision')
    expectations = {
        'filename': 'routes.sqlite',
        'encoding': 'identity',
        'required': False,
        'schemaVersion': 2,
        'regionID': region_id,
        'compatibleMapRevision': revision,
    }
    for key, expected in expectations.items():
        if artifact.get(key) != expected:
            fail(errors, f'artifact {key}: expected {expected!r}, got {artifact.get(key)!r}')
    if not artifact.get('catalogRevision'):
        fail(errors, 'artifact catalogRevision is empty')
    if not artifact.get('dependencies'):
        fail(errors, 'artifact dependencies metadata is empty')
    path = pack_dir / artifact.get('filename', '')
    if not path.is_file():
        fail(errors, f'{path} is missing')
        return {'valid': False, 'errors': errors, 'warnings': warnings}
    data = path.read_bytes()
    digest = hashlib.sha256(data).hexdigest()
    if artifact.get('bytes') != len(data):
        fail(errors, f'artifact bytes: expected {artifact.get("bytes")}, actual {len(data)}')
    if artifact.get('sha256') != digest:
        fail(errors, f'artifact sha256: expected {artifact.get("sha256")}, actual {digest}')

    dependency_aliases = {
        'routing': {'routing', 'routingGraph'},
        'terrain': {'terrain', 'terrainTiles'},
        'elevation': {'terrain', 'terrainTiles'},
        'cartography': {'cartography'},
        'map': {'map', 'basemap', 'baseTiles'},
        'basemap': {'map', 'basemap', 'baseTiles'},
    }
    for dependency, expected in (artifact.get('dependencies') or {}).items():
        aliases = dependency_aliases.get(dependency, {dependency})
        sibling = next((item for item in manifest.get('artifacts', [])
                        if item.get('id') != 'includedRoutes' and item.get('id') in aliases), None)
        if sibling and str(expected).lower() != str(sibling.get('sha256', '')).lower():
            fail(errors, f'dependency {dependency}: fingerprint does not match sibling artifact {sibling.get("id")}')

    row_count = 0
    try:
        db = sqlite3.connect(f'file:{path}?mode=ro', uri=True)
        if db.execute('PRAGMA user_version').fetchone()[0] != 2:
            fail(errors, 'SQLite PRAGMA user_version is not 2')
        if db.execute('PRAGMA quick_check').fetchone()[0] != 'ok':
            fail(errors, 'SQLite quick_check failed')
        meta = dict(db.execute('SELECT key,value FROM meta'))
        required_meta = ('schemaVersion', 'regionID', 'catalogRevision', 'compatibleMapRevision',
                         'generatedAt', 'producer', 'license', 'attribution', 'profileAlgorithm',
                         'profileSpacingMeters', 'verticalDatum', 'dependenciesJson')
        for key in required_meta:
            if key not in meta:
                fail(errors, f'meta missing {key}')
        if meta.get('schemaVersion') != '2':
            fail(errors, 'meta schemaVersion is not 2')
        for key, expected in (('regionID', region_id), ('catalogRevision', artifact.get('catalogRevision')),
                              ('compatibleMapRevision', revision)):
            if meta.get(key) != expected:
                fail(errors, f'meta {key}: expected {expected!r}, got {meta.get(key)!r}')
        try:
            json.loads(meta.get('dependenciesJson', ''))
        except Exception:
            fail(errors, 'meta dependenciesJson is not valid JSON')

        rows = list(db.execute(
            'SELECT id,name,normalized_name,trip_type,status,distance_m,gain_m,loss_m,difficulty,difficulty_source,'
            'area,area_source,west,south,east,north,route_revision,updated_at FROM routes'))
        row_count = len(rows)
        detail_count = db.execute('SELECT COUNT(*) FROM route_details').fetchone()[0]
        if detail_count != row_count:
            fail(errors, f'route/detail count mismatch: {row_count} routes, {detail_count} details')
        if db.execute("SELECT COUNT(*) FROM routes WHERE status != 'published'").fetchone()[0]:
            fail(errors, 'non-published rows are present')
        if list(db.execute('PRAGMA foreign_key_check')):
            fail(errors, 'foreign key violations are present')
        ids = set()
        for row in rows:
            (route_id, name, normalized, trip_type, status, distance, gain, loss,
             difficulty, difficulty_source, area, area_source,
             west, south, east, north, route_revision, updated_at) = row
            if route_id in ids:
                fail(errors, f'duplicate route id {route_id}')
            ids.add(route_id)
            if not ROUTE_ID.fullmatch(route_id or ''):
                fail(errors, f'{route_id}: id is not a stable lowercase slug')
            if not name.strip() or normalized != name.lower():
                fail(errors, f'{route_id}: name/normalized_name invalid')
            if trip_type not in ('out-and-back', 'loop', 'point-to-point'):
                fail(errors, f'{route_id}: unsupported trip_type {trip_type!r}')
            if not all(math.isfinite(value) for value in (distance, gain, west, south, east, north)):
                fail(errors, f'{route_id}: nonfinite metric or bounds')
            if distance < 0 or gain < 0 or (loss is not None and loss < 0):
                fail(errors, f'{route_id}: negative metric')
            if not (-180 <= west < east <= 180 and -90 <= south < north <= 90):
                fail(errors, f'{route_id}: invalid bounds')
            if bool(difficulty) != bool(difficulty_source):
                fail(errors, f'{route_id}: difficulty without difficulty_source or vice versa')
            if bool(area) != bool(area_source):
                fail(errors, f'{route_id}: area without area_source or vice versa')
            detail = db.execute(
                'SELECT geometry_encoding,geometry_blob,profile_encoding,profile_blob,provenance_json,warnings_json '
                'FROM route_details WHERE route_id=?', (route_id,)).fetchone()
            if not detail:
                fail(errors, f'{route_id}: missing detail row')
                continue
            geometry = decode_json_blob(detail[0], detail[1], route_id, errors)
            if isinstance(geometry, list):
                if len(geometry) < 2:
                    fail(errors, f'{route_id}: geometry has fewer than two coordinates')
                for coordinate in geometry:
                    if not (isinstance(coordinate, list) and len(coordinate) == 2 and
                            all(type(part) in (int, float) and math.isfinite(part) for part in coordinate)):
                        fail(errors, f'{route_id}: invalid coordinate {coordinate!r}')
                        break
                    lon, lat = coordinate
                    if not (west - 1e-9 <= lon <= east + 1e-9 and south - 1e-9 <= lat <= north + 1e-9):
                        fail(errors, f'{route_id}: geometry coordinate outside declared bounds')
                        break
            profile = decode_json_blob(detail[2], detail[3], route_id + ' profile', errors)
            if isinstance(profile, dict):
                samples = profile.get('samples')
                if not isinstance(samples, list) or len(samples) < 2:
                    fail(errors, f'{route_id}: profile has fewer than two samples')
                else:
                    distances = [sample.get('distanceMeters') for sample in samples if isinstance(sample, dict)]
                    if len(distances) != len(samples) or any(not isinstance(value, (int, float)) or not math.isfinite(value) for value in distances):
                        fail(errors, f'{route_id}: profile distances invalid')
                    elif any(b < a for a, b in zip(distances, distances[1:])):
                        fail(errors, f'{route_id}: profile distances are not monotonic')
            try:
                if not isinstance(json.loads(detail[4]), dict):
                    fail(errors, f'{route_id}: provenance_json is not an object')
                if not isinstance(json.loads(detail[5]), list):
                    fail(errors, f'{route_id}: warnings_json is not an array')
            except Exception as error:
                fail(errors, f'{route_id}: provenance/warnings JSON invalid: {error}')
        db.close()
    except sqlite3.Error as error:
        fail(errors, f'SQLite validation failed: {error}')

    return {
        'valid': not errors,
        'includedRoutes': True,
        'regionID': region_id,
        'revision': revision,
        'catalogRevision': artifact.get('catalogRevision'),
        'rows': row_count,
        'bytes': len(data),
        'sha256': digest,
        'errors': errors,
        'warnings': warnings,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest', type=Path, required=True)
    parser.add_argument('--pack-dir', type=Path, required=True)
    parser.add_argument('--json', action='store_true', help='print machine-readable JSON only')
    args = parser.parse_args()
    report = validate(args.manifest, args.pack_dir)
    if args.json:
        print(json.dumps(report, indent=2, sort_keys=True))
    else:
        status = 'VALID' if report['valid'] else 'INVALID'
        print(f"{status}: {report.get('rows', 0)} published included routes, sha256 {report.get('sha256', 'unavailable')}")
        for warning in report['warnings']:
            print('warning:', warning)
        for error in report['errors']:
            print('error:', error)
    return 0 if report['valid'] else 1


if __name__ == '__main__':
    sys.exit(main())
