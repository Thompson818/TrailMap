#!/usr/bin/env python3
"""Publish explicitly approved Included Route candidates to schema-v2 routes.sqlite."""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import re
import sqlite3
import sys
import time
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCHEMA = """
PRAGMA user_version = 2;
CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE routes(
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  normalized_name TEXT NOT NULL,
  trip_type TEXT NOT NULL CHECK (trip_type IN ('out-and-back','loop','point-to-point')),
  status TEXT NOT NULL CHECK (status = 'published'),
  distance_m REAL NOT NULL CHECK (distance_m >= 0),
  gain_m REAL NOT NULL CHECK (gain_m >= 0),
  loss_m REAL CHECK (loss_m >= 0),
  difficulty TEXT NULL,
  difficulty_source TEXT NULL,
  area TEXT NULL,
  area_source TEXT NULL,
  west REAL NOT NULL,
  south REAL NOT NULL,
  east REAL NOT NULL,
  north REAL NOT NULL,
  start_name TEXT NULL,
  end_name TEXT NULL,
  start_lon REAL NULL,
  start_lat REAL NULL,
  end_lon REAL NULL,
  end_lat REAL NULL,
  route_revision INTEGER NOT NULL CHECK (route_revision > 0),
  updated_at TEXT NOT NULL
);
CREATE TABLE route_details(
  route_id TEXT PRIMARY KEY REFERENCES routes(id) ON DELETE CASCADE,
  geometry_encoding TEXT NOT NULL CHECK (geometry_encoding IN ('zlib-json','identity-json')),
  geometry_blob BLOB NOT NULL,
  profile_encoding TEXT NOT NULL CHECK (profile_encoding IN ('zlib-json','identity-json')),
  profile_blob BLOB NOT NULL,
  provenance_json TEXT NOT NULL,
  warnings_json TEXT NOT NULL
);
CREATE INDEX routes_normalized_name ON routes(normalized_name);
CREATE INDEX routes_trip_type ON routes(trip_type);
CREATE INDEX routes_distance ON routes(distance_m);
CREATE INDEX routes_gain ON routes(gain_m);
CREATE INDEX routes_difficulty ON routes(difficulty) WHERE difficulty IS NOT NULL;
CREATE INDEX routes_area ON routes(area) WHERE area IS NOT NULL;
CREATE INDEX routes_bounds ON routes(west, south, east, north);
"""
ROUTE_ID_RE = re.compile(r'^[a-z0-9]+(?:-[a-z0-9]+)*$')
TRIP_TYPES = {'out-and-back', 'loop', 'point-to-point'}


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def normalized(name: str) -> str:
    return re.sub(r'[^a-z0-9]+', ' ', name.lower()).strip()


def q6(value: float) -> float:
    return round(float(value), 6)


def encode_json(payload, compress: bool = True):
    raw = json.dumps(payload, separators=(',', ':'), allow_nan=False).encode('utf-8')
    if compress:
        return 'zlib-json', zlib.compress(raw, 9)
    return 'identity-json', raw


def decode_blob(encoding: str, blob: bytes):
    raw = zlib.decompress(blob) if encoding == 'zlib-json' else blob
    if encoding not in {'zlib-json', 'identity-json'}:
        raise ValueError(f'unsupported encoding {encoding}')
    return json.loads(raw)


def load_json(path: Path):
    return json.loads(path.read_text())


def metric_close(actual: float, expected: float, rel: float, absolute: float) -> bool:
    return math.isfinite(actual) and math.isfinite(expected) and abs(actual - expected) <= max(absolute, abs(expected) * rel)


def pack_dependencies(pack_dir: Path) -> dict:
    graph = pack_dir / 'graph.sqlite'
    elevation = pack_dir / 'elevation.sqlite'
    for path in (graph, elevation):
        if not path.is_file():
            raise ValueError(f'missing dependency artifact: {path}')
    with sqlite3.connect(f'file:{graph}?mode=ro', uri=True) as db:
        graph_meta = dict(db.execute('SELECT key,value FROM meta').fetchall())
    with sqlite3.connect(f'file:{elevation}?mode=ro', uri=True) as db:
        grid = db.execute('SELECT verticalDatum, encoding, sourceRevision FROM grid LIMIT 1').fetchone()
    if not grid:
        raise ValueError(f'no elevation grid metadata in {elevation}')
    vertical_datum, encoding, source_revision = grid
    if vertical_datum != 'NAVD88':
        raise ValueError(f'unsupported elevation vertical datum {vertical_datum!r}')
    return {
        'routingRevision': graph_meta.get('revision'),
        'routingSha256': sha256(graph),
        'elevationSourceRevision': source_revision,
        'elevationSha256': sha256(elevation),
        'profileAlgorithm': 'trailmap-median-3m-v1',
        'profileSpacingMeters': 25,
        'verticalDatum': vertical_datum,
        'graphEncoding': encoding,
    }


def queue_candidate(queue: dict, route_id: str) -> dict:
    for candidate in queue.get('candidates', []):
        if candidate.get('id') == route_id:
            return candidate
    raise ValueError(f'route {route_id!r} is not present in the review queue')


def approval_for(approvals: dict, route_id: str) -> dict:
    for item in approvals.get('routes', []):
        if item.get('routeId') == route_id:
            return item
    raise ValueError(f'route {route_id!r} has no approval record')


def endpoint_names(recipe: dict, trip_type: str) -> tuple[str | None, str | None]:
    anchors = recipe.get('anchors') or []
    labels = [a.get('label') for a in anchors if isinstance(a, dict) and a.get('label')]
    start = labels[0] if labels else recipe.get('startName')
    if trip_type == 'point-to-point' and len(labels) > 1:
        end = labels[-1]
    else:
        end = start
    return start, end


def draft_candidate(db_path: Path, route_id: str, origin: str) -> dict:
    with sqlite3.connect(f'file:{db_path}?mode=ro', uri=True) as db:
        row = db.execute(
            'SELECT id,name,trip_type,status,distance_m,gain_m,loss_m,geometry_json,profile_json,recipe_json,warnings_json '
            'FROM routes WHERE id=?', (route_id,)).fetchone()
    if not row:
        raise ValueError(f'{origin}: route {route_id!r} not found')
    cols = ['id', 'name', 'trip_type', 'status', 'distance_m', 'gain_m', 'loss_m',
            'geometry_json', 'profile_json', 'recipe_json', 'warnings_json']
    record = dict(zip(cols, row))
    geometry = json.loads(record['geometry_json'])
    profile = json.loads(record['profile_json'])
    recipe = json.loads(record['recipe_json'])
    warnings = json.loads(record['warnings_json'])
    trip_type = record['trip_type']
    coords = [[q6(lon), q6(lat)] for lon, lat in geometry]
    start_name, end_name = endpoint_names(recipe, trip_type)
    return {
        'kind': 'draft-v1',
        'id': route_id,
        'origin': origin,
        'row': record,
        'geometry': coords,
        'profile_source': profile,
        'recipe': recipe,
        'warnings': warnings,
        'candidate_status': record['status'],
        'name': record['name'],
        'trip_type': trip_type,
        'distance_m': float(record['distance_m']),
        'gain_m': float(record['gain_m']),
        'loss_m': float(record['loss_m']),
        'start_name': start_name,
        'end_name': end_name,
    }


def v2_candidate(db_path: Path, route_id: str, origin: str) -> dict:
    with sqlite3.connect(f'file:{db_path}?mode=ro', uri=True) as db:
        cols = [r[1] for r in db.execute('PRAGMA table_info(routes)')]
        row = db.execute('SELECT * FROM routes WHERE id=?', (route_id,)).fetchone()
        if not row:
            raise ValueError(f'{origin}: route {route_id!r} not found')
        record = dict(zip(cols, row))
        detail = db.execute(
            'SELECT geometry_encoding,geometry_blob,profile_encoding,profile_blob,provenance_json,warnings_json '
            'FROM route_details WHERE route_id=?', (route_id,)).fetchone()
    if not detail:
        raise ValueError(f'{origin}: route {route_id!r} has no route_details row')
    geometry = decode_blob(detail[0], detail[1])
    profile = decode_blob(detail[2], detail[3])
    provenance = json.loads(detail[4])
    warnings = json.loads(detail[5])
    return {
        'kind': 'schema-v2',
        'id': route_id,
        'origin': origin,
        'row': record,
        'detail': {
            'geometry_encoding': detail[0],
            'geometry_blob': detail[1],
            'profile_encoding': detail[2],
            'profile_blob': detail[3],
            'provenance': provenance,
            'warnings': warnings,
        },
        'geometry': geometry,
        'profile_source': profile,
        'recipe': (provenance.get('recipe') or {}),
        'warnings': warnings,
        'candidate_status': provenance.get('candidateStatus') or provenance.get('catalogStatus'),
        'name': record['name'],
        'trip_type': record['trip_type'],
        'distance_m': float(record['distance_m']),
        'gain_m': float(record['gain_m']),
        'loss_m': float(record['loss_m']) if record['loss_m'] is not None else None,
        'start_name': record['start_name'],
        'end_name': record['end_name'],
    }


def v2_route_exists(db_path: Path, route_id: str) -> bool:
    with sqlite3.connect(f'file:{db_path}?mode=ro', uri=True) as db:
        return db.execute('SELECT 1 FROM routes WHERE id=?', (route_id,)).fetchone() is not None


def validate_geometry(geometry) -> list[list[float]]:
    if not isinstance(geometry, list) or len(geometry) < 2:
        raise ValueError('geometry must contain at least two coordinates')
    coords = []
    for point in geometry:
        if not isinstance(point, list) or len(point) < 2:
            raise ValueError('geometry coordinates must be [lon, lat] pairs')
        lon, lat = float(point[0]), float(point[1])
        if not (math.isfinite(lon) and math.isfinite(lat)) or not (-180 <= lon <= 180) or not (-90 <= lat <= 90):
            raise ValueError('geometry coordinate outside WGS84 bounds')
        coords.append([q6(lon), q6(lat)])
    return coords


def bounds_of(coords):
    lons = [c[0] for c in coords]
    lats = [c[1] for c in coords]
    return min(lons), min(lats), max(lons), max(lats)


def validate_profile(profile, distance_m: float, gain_m: float, loss_m: float | None,
                     west: float, south: float, east: float, north: float,
                     algorithm: str, spacing: int, datum: str) -> dict:
    if not isinstance(profile, dict):
        raise ValueError('profile must be an object')
    if profile.get('version') != 1:
        raise ValueError('profile version must be 1')
    if profile.get('algorithm') != algorithm:
        raise ValueError(f"profile algorithm {profile.get('algorithm')!r} != {algorithm!r}")
    if profile.get('spacingMeters') != spacing:
        raise ValueError(f"profile spacing {profile.get('spacingMeters')!r} != {spacing!r}")
    if profile.get('verticalDatum') != datum:
        raise ValueError(f"profile datum {profile.get('verticalDatum')!r} != {datum!r}")
    samples = profile.get('samples')
    if not isinstance(samples, list) or not samples:
        raise ValueError('profile samples missing')
    distances = []
    for sample in samples:
        if not isinstance(sample, list) or len(sample) < 4:
            raise ValueError('profile samples must be [distance, elevation, lon, lat]')
        distance, elevation, lon, lat = sample[:4]
        distance = float(distance)
        if not math.isfinite(distance) or distance < 0:
            raise ValueError('profile distance invalid')
        if elevation is not None and not math.isfinite(float(elevation)):
            raise ValueError('profile elevation invalid')
        lon, lat = float(lon), float(lat)
        if not (math.isfinite(lon) and math.isfinite(lat)) or not (west - 1e-6 <= lon <= east + 1e-6 and south - 1e-6 <= lat <= north + 1e-6):
            raise ValueError('profile coordinate outside route bounds')
        distances.append(distance)
    if any(b < a for a, b in zip(distances, distances[1:])):
        raise ValueError('profile distances are not monotonic')
    p_distance = float(profile.get('distanceMeters') or 0.0)
    p_gain = float(profile.get('gainMeters') or 0.0)
    p_loss = float(profile.get('lossMeters') or 0.0)
    if not metric_close(distance_m, p_distance, 0.001, 1.0):
        raise ValueError(f'row distance {distance_m} does not match profile {p_distance}')
    if not metric_close(gain_m, p_gain, 0.02, 1.0):
        raise ValueError(f'row gain {gain_m} does not match profile {p_gain}')
    if loss_m is not None and not metric_close(loss_m, p_loss, 0.02, 1.0):
        raise ValueError(f'row loss {loss_m} does not match profile {p_loss}')
    if abs(distances[-1] - p_distance) > max(1.0, p_distance * 0.001):
        raise ValueError('profile last sample distance does not match profile distance')
    return profile


def draft_profile(profile_source: dict, distance_m: float, gain_m: float, loss_m: float,
                  algorithm: str, spacing: int, datum: str) -> dict:
    samples = []
    for sample in profile_source.get('samples', []):
        coords = sample.get('coordinates') or []
        if len(coords) < 2:
            raise ValueError('draft profile sample missing coordinates')
        elevation = sample.get('elevationMeters')
        samples.append([
            round(float(sample.get('distanceMeters', 0.0)), 1),
            round(float(elevation), 2) if elevation is not None else None,
            q6(coords[0]), q6(coords[1]),
        ])
    return {
        'version': 1,
        'algorithm': algorithm,
        'spacingMeters': spacing,
        'verticalDatum': datum,
        'distanceMeters': float(profile_source.get('distanceMeters') or distance_m),
        'gainMeters': float(profile_source.get('gainMeters') or gain_m),
        'lossMeters': float(profile_source.get('lossMeters') or loss_m),
        'samples': samples,
    }


def build_approval_record(approval: dict, candidate: dict, queue_candidate: dict,
                          dependencies: dict, generated_at: str) -> dict:
    return {
        'approver': approval.get('approver'),
        'approvalProcess': approval.get('approvalProcess'),
        'approvedAt': approval.get('approvedAt') or generated_at,
        'candidateFingerprint': approval.get('candidateFingerprint'),
        'acceptedCaveats': approval.get('acceptedCaveats') or [],
        'candidateOrigin': candidate.get('origin'),
        'candidateStatus': candidate.get('candidate_status'),
        'sourceQueue': approval.get('_sourceQueue'),
        'dependencyEvidence': queue_candidate.get('dependencyEvidence'),
        'packDependencies': {
            'routingRevision': dependencies.get('routingRevision'),
            'routingSha256': dependencies.get('routingSha256'),
            'elevationSourceRevision': dependencies.get('elevationSourceRevision'),
            'elevationSha256': dependencies.get('elevationSha256'),
        },
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--queue', type=Path, required=True)
    parser.add_argument('--approvals', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--pack-dir', type=Path, required=True)
    parser.add_argument('--region-id', required=True)
    parser.add_argument('--catalog-revision', required=True)
    parser.add_argument('--compatible-map-revision', required=True)
    parser.add_argument('--source-db', type=Path, help='schema-v2 routes.sqlite to copy approved rows from')
    parser.add_argument('--expected-count', type=int, default=15)
    parser.add_argument('--profile-algorithm', default='trailmap-median-3m-v1')
    parser.add_argument('--profile-spacing-meters', type=int, default=25)
    parser.add_argument('--vertical-datum', default='NAVD88')
    parser.add_argument('--license', default='ODbL-1.0')
    parser.add_argument('--attribution', default='Map data © OpenStreetMap contributors · NHD · NPS')
    parser.add_argument('--producer', default='data-pipeline/route_catalog/publish_route_catalog.py')
    parser.add_argument('--generated-at', help='ISO timestamp; defaults to the approval timestamp')
    args = parser.parse_args()

    queue = load_json(args.queue)
    approvals = load_json(args.approvals)
    if approvals.get('regionID') != args.region_id or queue.get('regionID') != args.region_id:
        raise SystemExit('queue/approval regionID does not match --region-id')
    if approvals.get('decision') != 'approved' or not approvals.get('approver'):
        raise SystemExit('approval file must record an approved decision and approver')
    review_first = queue.get('reviewFirst') or []
    approved_ids = [item.get('routeId') for item in approvals.get('routes', [])]
    if args.expected_count and len(approved_ids) != args.expected_count:
        raise SystemExit(f'expected {args.expected_count} approvals, found {len(approved_ids)}')
    if set(approved_ids) != set(review_first):
        raise SystemExit('approved route IDs must exactly match the queue reviewFirst list')
    if len(set(approved_ids)) != len(approved_ids):
        raise SystemExit('duplicate approved route IDs')

    generated_at = args.generated_at or approvals.get('approvedAt') or time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())
    dependencies = pack_dependencies(args.pack_dir)
    dependencies.pop('graphEncoding', None)
    if dependencies['profileAlgorithm'] != args.profile_algorithm or dependencies['profileSpacingMeters'] != args.profile_spacing_meters or dependencies['verticalDatum'] != args.vertical_datum:
        raise SystemExit('pack dependency profile contract does not match publisher arguments')

    if args.output.exists():
        args.output.unlink()
    args.output.parent.mkdir(parents=True, exist_ok=True)
    db = sqlite3.connect(args.output)
    db.executescript(SCHEMA)
    meta = {
        'schemaVersion': '2',
        'regionID': args.region_id,
        'catalogRevision': args.catalog_revision,
        'compatibleMapRevision': args.compatible_map_revision,
        'generatedAt': generated_at,
        'producer': args.producer,
        'license': args.license,
        'attribution': args.attribution,
        'profileAlgorithm': args.profile_algorithm,
        'profileSpacingMeters': str(args.profile_spacing_meters),
        'verticalDatum': args.vertical_datum,
        'dependenciesJson': json.dumps(dependencies, sort_keys=True),
    }
    db.executemany('INSERT INTO meta(key,value) VALUES(?,?)', sorted(meta.items()))

    inserted = []
    for approval in approvals['routes']:
        route_id = approval['routeId']
        qc = queue_candidate(queue, route_id)
        approval_record = {
            **approval,
            **{key: approval.get(key) or approvals.get(key)
               for key in ('approver', 'approvalProcess', 'approvedAt')},
        }
        approval_record['_sourceQueue'] = str(args.queue)
        if approval.get('candidateFingerprint') != qc.get('candidateFingerprint'):
            raise SystemExit(f'{route_id}: approval fingerprint does not match queue candidate')
        if qc.get('tripType') and qc['tripType'] not in TRIP_TYPES:
            raise SystemExit(f'{route_id}: invalid queue tripType {qc["tripType"]!r}')
        if args.source_db and v2_route_exists(args.source_db, route_id):
            candidate = v2_candidate(args.source_db, route_id, str(args.source_db))
        else:
            origin = qc.get('origin')
            if not origin:
                raise SystemExit(f'{route_id}: queue candidate has no origin')
            origin_path = Path(origin)
            if not origin_path.is_absolute():
                origin_path = ROOT / origin_path
            candidate = draft_candidate(origin_path, route_id, origin)
        if not metric_close(candidate['distance_m'], float(qc.get('distanceMeters') or candidate['distance_m']), 0.001, 1.0):
            raise SystemExit(f'{route_id}: candidate distance does not match queue')
        if not metric_close(candidate['gain_m'], float(qc.get('gainMeters') or candidate['gain_m']), 0.02, 1.0):
            raise SystemExit(f'{route_id}: candidate gain does not match queue')
        if candidate['loss_m'] is not None and not metric_close(candidate['loss_m'], float(qc.get('lossMeters') or candidate['loss_m']), 0.02, 1.0):
            raise SystemExit(f'{route_id}: candidate loss does not match queue')
        if not ROUTE_ID_RE.match(route_id):
            raise SystemExit(f'{route_id}: invalid route id')
        name = candidate['name']
        if not isinstance(name, str) or not name.strip() or len(name) > 200:
            raise SystemExit(f'{route_id}: invalid route name')
        trip_type = candidate['trip_type']
        if trip_type not in TRIP_TYPES:
            raise SystemExit(f'{route_id}: invalid trip_type {trip_type!r}')
        coords = validate_geometry(candidate['geometry'])
        west, south, east, north = bounds_of(coords)
        if candidate['kind'] == 'schema-v2':
            row = candidate['row']
            west, south, east, north = float(row['west']), float(row['south']), float(row['east']), float(row['north'])
            if not (west <= min(c[0] for c in coords) + 1e-6 and east >= max(c[0] for c in coords) - 1e-6 and
                    south <= min(c[1] for c in coords) + 1e-6 and north >= max(c[1] for c in coords) - 1e-6):
                raise SystemExit(f'{route_id}: geometry outside declared bounds')
            geometry_encoding, geometry_blob = candidate['detail']['geometry_encoding'], candidate['detail']['geometry_blob']
            profile_encoding, profile_blob = candidate['detail']['profile_encoding'], candidate['detail']['profile_blob']
            profile = candidate['profile_source']
            warnings = candidate['warnings']
            provenance = dict(candidate['detail']['provenance'])
            old_status = provenance.get('catalogStatus')
            if old_status:
                provenance['candidateStatus'] = old_status
            provenance['catalogStatus'] = 'approved'
            provenance['approval'] = build_approval_record(approval_record, candidate, qc, dependencies, generated_at)
        else:
            profile = draft_profile(candidate['profile_source'], candidate['distance_m'], candidate['gain_m'], candidate['loss_m'],
                                    args.profile_algorithm, args.profile_spacing_meters, args.vertical_datum)
            validate_profile(profile, candidate['distance_m'], candidate['gain_m'], candidate['loss_m'],
                             west, south, east, north, args.profile_algorithm, args.profile_spacing_meters, args.vertical_datum)
            warnings = candidate['warnings']
            recipe = candidate['recipe']
            start_name, end_name = candidate['start_name'], candidate['end_name']
            if trip_type != 'point-to-point':
                end_name = start_name
            provenance = {
                'recipe': recipe,
                'reference': recipe.get('reference'),
                'candidateSource': {'origin': candidate['origin'], 'draftSchemaVersion': 1},
                'routeProvenance': {'candidateStatus': candidate['candidate_status']},
                'catalogStatus': 'approved',
                'candidateStatus': candidate['candidate_status'],
                'approval': build_approval_record(approval_record, candidate, qc, dependencies, generated_at),
            }
            geometry_encoding, geometry_blob = encode_json(coords, compress=True)
            profile_encoding, profile_blob = encode_json(profile, compress=True)
        if candidate['kind'] == 'schema-v2':
            validate_profile(profile, candidate['distance_m'], candidate['gain_m'], candidate['loss_m'],
                             west, south, east, north, args.profile_algorithm, args.profile_spacing_meters, args.vertical_datum)
        if not isinstance(warnings, list):
            raise SystemExit(f'{route_id}: warnings_json must decode to a list')
        start_lon = start_lat = end_lon = end_lat = None
        if coords:
            if candidate['kind'] == 'schema-v2':
                start_lon = float(candidate['row']['start_lon']) if candidate['row']['start_lon'] is not None else coords[0][0]
                start_lat = float(candidate['row']['start_lat']) if candidate['row']['start_lat'] is not None else coords[0][1]
                end_lon = float(candidate['row']['end_lon']) if candidate['row']['end_lon'] is not None else coords[-1][0]
                end_lat = float(candidate['row']['end_lat']) if candidate['row']['end_lat'] is not None else coords[-1][1]
            else:
                start_lon, start_lat = coords[0]
                end_lon, end_lat = coords[-1]
        start_name = candidate.get('start_name') if candidate['kind'] == 'schema-v2' else start_name
        end_name = candidate.get('end_name') if candidate['kind'] == 'schema-v2' else end_name
        db.execute(
            'INSERT INTO routes(id,name,normalized_name,trip_type,status,distance_m,gain_m,loss_m,'
            'difficulty,difficulty_source,area,area_source,west,south,east,north,'
            'start_name,end_name,start_lon,start_lat,end_lon,end_lat,route_revision,updated_at)'
            ' VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
            (route_id, name, normalized(name), trip_type, 'published', candidate['distance_m'], candidate['gain_m'], candidate['loss_m'],
             None, None, None, None, west, south, east, north,
             start_name, end_name, start_lon, start_lat, end_lon, end_lat, 1, generated_at))
        db.execute(
            'INSERT INTO route_details(route_id,geometry_encoding,geometry_blob,profile_encoding,'
            'profile_blob,provenance_json,warnings_json) VALUES(?,?,?,?,?,?,?)',
            (route_id, geometry_encoding, geometry_blob, profile_encoding, profile_blob,
             json.dumps(provenance, sort_keys=True, allow_nan=False), json.dumps(warnings, allow_nan=False)))
        inserted.append(route_id)

    db.commit()
    quick = db.execute('PRAGMA quick_check').fetchone()[0]
    version = db.execute('PRAGMA user_version').fetchone()[0]
    route_count = db.execute('SELECT COUNT(*) FROM routes').fetchone()[0]
    detail_count = db.execute('SELECT COUNT(*) FROM route_details').fetchone()[0]
    orphans = db.execute('SELECT COUNT(*) FROM route_details d LEFT JOIN routes r ON r.id=d.route_id WHERE r.id IS NULL').fetchone()[0]
    missing = db.execute('SELECT COUNT(*) FROM routes r LEFT JOIN route_details d ON d.route_id=r.id WHERE d.route_id IS NULL').fetchone()[0]
    bad_status = db.execute("SELECT COUNT(*) FROM routes WHERE status != 'published'").fetchone()[0]
    if quick != 'ok' or version != 2 or route_count != len(inserted) or detail_count != len(inserted) or orphans or missing or bad_status:
        db.close()
        raise SystemExit(f'publication validation failed: quick={quick} version={version} routes={route_count} details={detail_count} orphans={orphans} missing={missing} bad_status={bad_status}')
    db.execute('VACUUM')
    db.close()
    print(json.dumps({
        'output': str(args.output),
        'bytes': args.output.stat().st_size,
        'sha256': sha256(args.output),
        'routes': len(inserted),
        'routeIds': inserted,
        'regionID': args.region_id,
        'catalogRevision': args.catalog_revision,
        'compatibleMapRevision': args.compatible_map_revision,
        'dependencies': dependencies,
        'generatedAt': generated_at,
    }, indent=2))
    return 0


if __name__ == '__main__':
    sys.exit(main())
