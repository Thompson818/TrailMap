#!/usr/bin/env python3
"""Validate a production schema-v2 included-route catalog and its manifest entry."""
import argparse
import bisect
import hashlib
import json
import math
import re
import sqlite3
import sys
import unicodedata
import zlib
from pathlib import Path

ROUTE_ID = re.compile(r'^[a-z0-9]+(?:-[a-z0-9]+)*$')
SHA256 = re.compile(r'^[0-9a-f]{64}$')
COORDINATE_TOLERANCE_METERS = 1.0

EXPECTED_TABLE_SQL = {
    'meta': """CREATE TABLE meta(
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL
)""",
    'routes': """CREATE TABLE routes(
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
)""",
    'route_details': """CREATE TABLE route_details(
  route_id TEXT PRIMARY KEY REFERENCES routes(id) ON DELETE CASCADE,
  geometry_encoding TEXT NOT NULL CHECK (geometry_encoding IN ('zlib-json','identity-json')),
  geometry_blob BLOB NOT NULL,
  profile_encoding TEXT NOT NULL CHECK (profile_encoding IN ('zlib-json','identity-json')),
  profile_blob BLOB NOT NULL,
  provenance_json TEXT NOT NULL,
  warnings_json TEXT NOT NULL
)""",
}
REQUIRED_INDEXES = {
    'routes_normalized_name',
    'routes_trip_type',
    'routes_distance',
    'routes_gain',
    'routes_difficulty',
    'routes_area',
    'routes_bounds',
}
REQUIRED_META_KEYS = {
    'schemaVersion', 'regionID', 'catalogRevision', 'compatibleMapRevision',
    'generatedAt', 'producer', 'license', 'attribution', 'profileAlgorithm',
    'profileSpacingMeters', 'verticalDatum', 'dependenciesJson',
}
REQUIRED_DEPENDENCY_KEYS = {
    'routingRevision', 'routingSha256', 'elevationSourceRevision', 'elevationSha256',
    'profileAlgorithm', 'profileSpacingMeters', 'verticalDatum',
}


def canonical_sql(sql):
    compact = re.sub(r'\s+', ' ', sql.lower()).strip()
    return re.sub(r'\s*([(),=<>])\s*', r'\1', compact)


def finite_number(value):
    return type(value) in (int, float) and math.isfinite(value)


def nonblank(value):
    return isinstance(value, str) and bool(value.strip())


def normalize_place_name(name):
    folded = unicodedata.normalize('NFKD', name)
    folded = ''.join(char for char in folded if not unicodedata.combining(char))
    return ' '.join(''.join(char.lower() if char.isalnum() else ' ' for char in folded).split())


def approximate_distance_meters(first, second):
    if not (isinstance(first, list) and isinstance(second, list) and len(first) == 2 and len(second) == 2):
        return math.inf
    mean_latitude_radians = math.radians((first[1] + second[1]) / 2)
    easting = math.radians(first[0] - second[0]) * math.cos(mean_latitude_radians) * 6_371_000
    northing = math.radians(first[1] - second[1]) * 6_371_000
    return math.hypot(easting, northing)


def coordinates_close(first, second, tolerance_meters=COORDINATE_TOLERANCE_METERS):
    return (isinstance(first, list) and isinstance(second, list)
            and len(first) == 2 and len(second) == 2
            and all(type(part) in (int, float) and math.isfinite(part) for part in first + second)
            and approximate_distance_meters(first, second) <= tolerance_meters)


def project_coordinates(coordinates):
    reference_lon, reference_lat = coordinates[0]
    cosine = math.cos(math.radians(reference_lat))
    return [(math.radians(lon - reference_lon) * cosine * 6_371_000,
             math.radians(lat - reference_lat) * 6_371_000)
            for lon, lat in coordinates]


def polyline_cumulative(points):
    cumulative = [0.0]
    for first, second in zip(points, points[1:]):
        cumulative.append(cumulative[-1] + math.hypot(second[0] - first[0], second[1] - first[1]))
    return cumulative


def interpolate_polyline(points, cumulative, distance):
    if distance <= 0:
        return points[0]
    if distance >= cumulative[-1]:
        return points[-1]
    index = max(1, bisect.bisect_left(cumulative, distance))
    first, second = points[index - 1], points[index]
    span = cumulative[index] - cumulative[index - 1]
    fraction = 0.0 if span == 0 else (distance - cumulative[index - 1]) / span
    return (first[0] + (second[0] - first[0]) * fraction,
            first[1] + (second[1] - first[1]) * fraction)


def split_polyline_at_distance(points, cumulative, distance):
    if distance <= 0:
        return [points[0]], list(points)
    if distance >= cumulative[-1]:
        return list(points), [points[-1]]
    index = bisect.bisect_left(cumulative, distance)
    if index < len(cumulative) and cumulative[index] == distance:
        return list(points[:index + 1]), list(points[index:])
    index = max(1, index)
    point = interpolate_polyline(points, cumulative, distance)
    return list(points[:index]) + [point], [point] + list(points[index:])


def build_segment_index(points, tolerance_meters):
    cell_size = max(tolerance_meters, 1e-6)
    index = {}
    for segment_index, (first, second) in enumerate(zip(points, points[1:])):
        if first == second:
            continue
        min_x = min(first[0], second[0]) - tolerance_meters
        max_x = max(first[0], second[0]) + tolerance_meters
        min_y = min(first[1], second[1]) - tolerance_meters
        max_y = max(first[1], second[1]) + tolerance_meters
        for cell_x in range(math.floor(min_x / cell_size), math.floor(max_x / cell_size) + 1):
            for cell_y in range(math.floor(min_y / cell_size), math.floor(max_y / cell_size) + 1):
                index.setdefault((cell_x, cell_y), []).append(segment_index)
    return index, cell_size


def projections_on_indexed_polyline(point, points, cumulative, index, cell_size):
    cell = (math.floor(point[0] / cell_size), math.floor(point[1] / cell_size))
    nearest_distance = math.inf
    projections = []
    for segment_index in index.get(cell, ()):
        first, second = points[segment_index], points[segment_index + 1]
        vector_x = second[0] - first[0]
        vector_y = second[1] - first[1]
        length_squared = vector_x * vector_x + vector_y * vector_y
        if length_squared == 0:
            continue
        fraction = ((point[0] - first[0]) * vector_x + (point[1] - first[1]) * vector_y) / length_squared
        fraction = max(0.0, min(1.0, fraction))
        projected_x = first[0] + vector_x * fraction
        projected_y = first[1] + vector_y * fraction
        distance = math.hypot(point[0] - projected_x, point[1] - projected_y)
        nearest_distance = min(nearest_distance, distance)
        projections.append((distance, cumulative[segment_index] + math.sqrt(length_squared) * fraction))
    return nearest_distance, projections


def directed_coverage_error(source, target, tolerance_meters, source_label):
    source_cumulative = polyline_cumulative(source)
    target_cumulative = polyline_cumulative(target)
    if source_cumulative[-1] <= 0 or target_cumulative[-1] <= 0:
        return 'degenerate reversed overlap'
    index, cell_size = build_segment_index(target, tolerance_meters)
    total = source_cumulative[-1]
    sample_count = max(1, math.ceil(total / (tolerance_meters / 4)))
    last_target_along = 0.0
    for sample_index in range(sample_count + 1):
        along = total * sample_index / sample_count
        point = interpolate_polyline(source, source_cumulative, along)
        distance, projections = projections_on_indexed_polyline(point, target, target_cumulative, index, cell_size)
        if distance > tolerance_meters + 1e-9:
            return (f'{source_label} geometry leaves the reversed corridor by {distance:.2f} m '
                    f'near {along:.1f} m')
        viable = [target_along for projection_distance, target_along in projections
                  if projection_distance <= tolerance_meters + 1e-9
                  and target_along + tolerance_meters >= last_target_along]
        if not viable:
            return f'{source_label} geometry reverses course within the return corridor near {along:.1f} m'
        last_target_along = max(last_target_along, min(viable))
    return None


def reversed_overlap_error(geometry, tolerance_meters):
    projected = project_coordinates(geometry)
    cumulative = polyline_cumulative(projected)
    outbound, inbound = split_polyline_at_distance(projected, cumulative, cumulative[-1] / 2)
    reversed_inbound = list(reversed(inbound))
    return (directed_coverage_error(outbound, reversed_inbound, tolerance_meters, 'outbound')
            or directed_coverage_error(reversed_inbound, outbound, tolerance_meters, 'return'))


def vertex_mirror_close(geometry, tolerance_meters):
    return all(coordinates_close(geometry[index], geometry[len(geometry) - 1 - index], tolerance_meters)
               for index in range(len(geometry) // 2))


def validate_warning_entries(value, route_id, errors):
    if not isinstance(value, list):
        fail(errors, f'{route_id}: warnings_json is not an array')
        return
    kinds = {'string' if isinstance(item, str) else 'object' if isinstance(item, dict) else 'invalid'
             for item in value}
    if 'invalid' in kinds:
        fail(errors, f'{route_id}: warnings_json entries must be stable code strings or warning objects')
        return
    if len(kinds) > 1:
        fail(errors, f'{route_id}: warnings_json mixes code strings and warning objects')
        return
    for item in value:
        if isinstance(item, str):
            if not item.strip():
                fail(errors, f'{route_id}: warnings_json contains an empty warning code')
        else:
            code = item.get('code') or item.get('type')
            if not isinstance(code, str) or not code.strip():
                fail(errors, f'{route_id}: warning object is missing a non-empty string code or type')
            if 'message' in item and not isinstance(item.get('message'), str):
                fail(errors, f'{route_id}: warning object message must be a string when present')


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
    manifest_route_count = artifact.get('routeCount')
    if manifest_route_count is not None and (type(manifest_route_count) is not int or manifest_route_count < 0):
        fail(errors, f'artifact routeCount: expected a non-negative integer, got {manifest_route_count!r}')
        manifest_route_count = None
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

    row_count = 0
    try:
        db = sqlite3.connect(f'file:{path}?mode=ro', uri=True)
        if db.execute('PRAGMA user_version').fetchone()[0] != 2:
            fail(errors, 'SQLite PRAGMA user_version is not 2')
        if db.execute('PRAGMA quick_check').fetchone()[0] != 'ok':
            fail(errors, 'SQLite quick_check failed')
        table_sql = {name: sql for name, sql in db.execute(
            "SELECT name,sql FROM sqlite_master WHERE type='table' AND name IN ('meta','routes','route_details')")}
        for table, expected_sql in EXPECTED_TABLE_SQL.items():
            if table not in table_sql:
                fail(errors, f'required table {table} is missing')
            elif canonical_sql(table_sql[table]) != canonical_sql(expected_sql):
                fail(errors, f'table {table} does not match the schema-v2 contract')
        user_indexes = {name for (name,) in db.execute(
            "SELECT name FROM sqlite_master WHERE type='index' AND name NOT LIKE 'sqlite_autoindex%'")}
        missing_indexes = sorted(REQUIRED_INDEXES - user_indexes)
        extra_indexes = sorted(user_indexes - REQUIRED_INDEXES)
        if missing_indexes:
            fail(errors, f'missing required indexes: {", ".join(missing_indexes)}')
        if extra_indexes:
            fail(errors, f'unexpected indexes present: {", ".join(extra_indexes)}')
        meta = dict(db.execute('SELECT key,value FROM meta'))
        missing_meta = sorted(REQUIRED_META_KEYS - set(meta))
        extra_meta = sorted(set(meta) - REQUIRED_META_KEYS)
        for key in missing_meta:
            fail(errors, f'meta missing {key}')
        if extra_meta:
            fail(errors, f'meta has unexpected keys: {", ".join(extra_meta)}')
        if meta.get('schemaVersion') != '2':
            fail(errors, 'meta schemaVersion is not 2')
        for key, expected in (('regionID', region_id), ('catalogRevision', artifact.get('catalogRevision')),
                              ('compatibleMapRevision', revision)):
            if meta.get(key) != expected:
                fail(errors, f'meta {key}: expected {expected!r}, got {meta.get(key)!r}')
        for key in ('generatedAt', 'producer', 'license', 'attribution', 'profileAlgorithm', 'verticalDatum'):
            if not nonblank(meta.get(key)):
                fail(errors, f'meta {key} is empty')
        dependencies = None
        try:
            decoded_dependencies = json.loads(meta.get('dependenciesJson', ''))
            if isinstance(decoded_dependencies, dict):
                dependencies = decoded_dependencies
            else:
                fail(errors, 'meta dependenciesJson is not an object')
        except Exception:
            fail(errors, 'meta dependenciesJson is not valid JSON')
        if dependencies is not None:
            missing_dependencies = sorted(REQUIRED_DEPENDENCY_KEYS - set(dependencies))
            if missing_dependencies:
                fail(errors, f'dependenciesJson missing: {", ".join(missing_dependencies)}')
            for key in ('routingRevision', 'elevationSourceRevision', 'profileAlgorithm', 'verticalDatum'):
                if key in dependencies and not nonblank(dependencies.get(key)):
                    fail(errors, f'dependenciesJson {key} is empty')
            for key in ('routingSha256', 'elevationSha256'):
                if key in dependencies and not SHA256.fullmatch(str(dependencies.get(key, ''))):
                    fail(errors, f'dependenciesJson {key} is not a lowercase SHA-256 hex digest')
            spacing = dependencies.get('profileSpacingMeters')
            if not finite_number(spacing) or spacing <= 0:
                fail(errors, f'dependenciesJson profileSpacingMeters is not a positive finite number')
            if dependencies != artifact.get('dependencies'):
                fail(errors, 'artifact dependencies do not exactly match meta dependenciesJson')
            if meta.get('profileAlgorithm') != dependencies.get('profileAlgorithm'):
                fail(errors, 'meta profileAlgorithm does not match dependenciesJson')
            try:
                meta_spacing = float(meta.get('profileSpacingMeters', ''))
            except (TypeError, ValueError):
                meta_spacing = math.nan
            if not math.isfinite(meta_spacing) or abs(meta_spacing - float(spacing or math.nan)) > 1e-9:
                fail(errors, 'meta profileSpacingMeters does not match dependenciesJson')
            if meta.get('verticalDatum') != dependencies.get('verticalDatum'):
                fail(errors, 'meta verticalDatum does not match dependenciesJson')
            for dependency, sibling_ids in (
                    ('routingSha256', {'routing', 'routingGraph'}),
                    ('elevationSha256', {'terrain', 'elevation'})):
                sibling = next((item for item in manifest.get('artifacts', [])
                                if item.get('id') != 'includedRoutes' and item.get('id') in sibling_ids), None)
                if sibling is None:
                    fail(errors, f'dependency {dependency}: sibling artifact missing')
                elif str(dependencies.get(dependency, '')).lower() != str(sibling.get('sha256', '')).lower():
                    fail(errors, f'dependency {dependency}: fingerprint does not match sibling artifact {sibling.get("id")}')

        rows = list(db.execute(
            'SELECT id,name,normalized_name,trip_type,status,distance_m,gain_m,loss_m,difficulty,difficulty_source,'
            'area,area_source,west,south,east,north,start_lon,start_lat,end_lon,end_lat,route_revision,updated_at FROM routes'))
        row_count = len(rows)
        if manifest_route_count is not None and row_count != manifest_route_count:
            fail(errors, f'artifact routeCount: expected {manifest_route_count}, actual {row_count}')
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
             west, south, east, north, start_lon, start_lat, end_lon, end_lat,
             route_revision, updated_at) = row
            if route_id in ids:
                fail(errors, f'duplicate route id {route_id}')
            ids.add(route_id)
            if not ROUTE_ID.fullmatch(route_id or ''):
                fail(errors, f'{route_id}: id is not a stable lowercase slug')
            canonical_name = normalize_place_name(name)
            if not name.strip() or not normalized or normalized not in (canonical_name, name.lower()):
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
            geometry_is_line = False
            if isinstance(geometry, list):
                if len(geometry) < 2:
                    fail(errors, f'{route_id}: geometry has fewer than two coordinates')
                coordinates_wellformed = len(geometry) >= 2
                for coordinate in geometry:
                    if not (isinstance(coordinate, list) and len(coordinate) == 2 and
                            all(type(part) in (int, float) and math.isfinite(part) for part in coordinate)):
                        fail(errors, f'{route_id}: invalid coordinate {coordinate!r}')
                        coordinates_wellformed = False
                        break
                    lon, lat = coordinate
                    if not (-180 <= lon <= 180 and -90 <= lat <= 90):
                        fail(errors, f'{route_id}: coordinate outside WGS84 range {coordinate!r}')
                        coordinates_wellformed = False
                        break
                    if not (west - 1e-9 <= lon <= east + 1e-9 and south - 1e-9 <= lat <= north + 1e-9):
                        fail(errors, f'{route_id}: geometry coordinate outside declared bounds')
                        break
                geometry_is_line = coordinates_wellformed

            if geometry_is_line:
                first = geometry[0]
                last = geometry[-1]
                endpoint_columns = (('start', start_lon, start_lat, first), ('end', end_lon, end_lat, last))
                for label, lon, lat, actual in endpoint_columns:
                    if (lon is None) != (lat is None):
                        fail(errors, f'{route_id}: {label} endpoint metadata is partial')
                        continue
                    if lon is None:
                        continue
                    declared = [lon, lat]
                    if not (type(lon) in (int, float) and type(lat) in (int, float)
                            and math.isfinite(lon) and math.isfinite(lat)
                            and -180 <= lon <= 180 and -90 <= lat <= 90):
                        fail(errors, f'{route_id}: {label} endpoint metadata is invalid')
                    elif not coordinates_close(declared, actual):
                        fail(errors, f'{route_id}: declared {label} endpoint {declared!r} does not match ordered geometry {actual!r}')
                if trip_type in ('out-and-back', 'loop') and not coordinates_close(first, last):
                    fail(errors, f'{route_id}: {trip_type} ordered geometry is not closed')
                if trip_type == 'point-to-point' and coordinates_close(first, last):
                    fail(errors, f'{route_id}: point-to-point ordered geometry has identical endpoints')
                if trip_type == 'out-and-back':
                    if len(geometry) < 3:
                        fail(errors, f'{route_id}: out-and-back geometry has no interior turnaround')
                    else:
                        projected = project_coordinates(geometry)
                        cumulative = polyline_cumulative(projected)
                        turnaround = interpolate_polyline(projected, cumulative, cumulative[-1] / 2)
                        if math.hypot(turnaround[0] - projected[0][0], turnaround[1] - projected[0][1]) <= COORDINATE_TOLERANCE_METERS:
                            fail(errors, f'{route_id}: out-and-back reversal lacks a distinct interior turnaround')
                        if not vertex_mirror_close(geometry, COORDINATE_TOLERANCE_METERS):
                            overlap_error = reversed_overlap_error(geometry, COORDINATE_TOLERANCE_METERS)
                            if overlap_error:
                                fail(errors, f'{route_id}: out-and-back return does not retrace the outbound corridor: {overlap_error}')

            profile = decode_json_blob(detail[2], detail[3], route_id + ' profile', errors)
            if isinstance(profile, dict):
                profile_totals_valid = True
                for key, row_value, tolerance in (
                        ('distanceMeters', distance, max(0.5, distance * 1e-6)),
                        ('gainMeters', gain, 0.01),
                        ('lossMeters', loss or 0.0, 0.01)):
                    profile_value = profile.get(key)
                    if not finite_number(profile_value) or profile_value < 0:
                        fail(errors, f'{route_id}: profile {key} is missing or invalid')
                        profile_totals_valid = False
                    elif loss is None and key == 'lossMeters':
                        continue
                    elif abs(profile_value - row_value) > tolerance:
                        fail(errors, f'{route_id}: profile {key} {profile_value!r} does not match row metric {row_value!r}')
                        profile_totals_valid = False
                samples = profile.get('samples')
                if not isinstance(samples, list) or len(samples) < 2:
                    fail(errors, f'{route_id}: profile has fewer than two samples')
                else:
                    distances = []
                    sample_coordinate_values = []
                    first_sample_coordinates = None
                    last_sample_coordinates = None
                    for sample_index, sample in enumerate(samples):
                        sample_coordinates = None
                        if isinstance(sample, dict):
                            distances.append(sample.get('distanceMeters'))
                            raw_coordinates = sample.get('coordinates')
                            if raw_coordinates is not None:
                                if (isinstance(raw_coordinates, list) and len(raw_coordinates) == 2 and
                                        all(type(part) in (int, float) and math.isfinite(part) for part in raw_coordinates)):
                                    sample_coordinates = raw_coordinates
                                else:
                                    fail(errors, f'{route_id}: invalid profile sample coordinates {raw_coordinates!r}')
                        elif isinstance(sample, list) and len(sample) == 4:
                            distance_m, elevation_m, lon, lat = sample
                            if not (type(lon) in (int, float) and -180 <= lon <= 180
                                    and type(lat) in (int, float) and -90 <= lat <= 90
                                    and (elevation_m is None or (type(elevation_m) in (int, float)
                                                                  and math.isfinite(elevation_m)))):
                                break
                            distances.append(distance_m)
                            sample_coordinates = [lon, lat]
                        else:
                            break
                        sample_coordinate_values.append(sample_coordinates)
                        if sample_index == 0:
                            first_sample_coordinates = sample_coordinates
                        if sample_index == len(samples) - 1:
                            last_sample_coordinates = sample_coordinates
                    if len(distances) != len(samples) or any(type(value) not in (int, float) or not math.isfinite(value) or value < 0 for value in distances):
                        fail(errors, f'{route_id}: profile distances invalid')
                    elif any(b < a for a, b in zip(distances, distances[1:])):
                        fail(errors, f'{route_id}: profile distances decrease')
                    elif any(b == a and not coordinates_close(sample_coordinate_values[index], sample_coordinate_values[index + 1])
                             for index, (a, b) in enumerate(zip(distances, distances[1:]))):
                        fail(errors, f'{route_id}: equal-distance profile samples are not zero-length duplicates')
                    elif (profile_totals_valid and finite_number(profile.get('distanceMeters')) and distances
                          and abs(distances[-1] - profile['distanceMeters']) > 0.5):
                        fail(errors, f'{route_id}: final profile sample distance does not match profile distanceMeters')
                    if geometry_is_line:
                        if first_sample_coordinates is None or last_sample_coordinates is None:
                            warnings.append(f'{route_id}: profile endpoint coordinates unavailable; stored direction not independently verified')
                        else:
                            if not coordinates_close(first_sample_coordinates, geometry[0]):
                                fail(errors, f'{route_id}: first profile sample does not match ordered geometry start')
                            if not coordinates_close(last_sample_coordinates, geometry[-1]):
                                fail(errors, f'{route_id}: last profile sample does not match ordered geometry finish')
            try:
                if not isinstance(json.loads(detail[4]), dict):
                    fail(errors, f'{route_id}: provenance_json is not an object')
                validate_warning_entries(json.loads(detail[5]), route_id, errors)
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
