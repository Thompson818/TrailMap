#!/usr/bin/env python3
"""Publish approved schema-v1 route candidates as a schema-v2 catalog.

The input draft directory must be a complete schema-v1 draft-builder output in
the build_tahoe_routes.py format, containing routes.sqlite and review.json.
The source pack is read only. The output is a new atomically renamed directory
containing the production routes.sqlite, a validation manifest, and a publish report.

Approval input may be a JSON array of route IDs, or an object with an
approvedRouteIds/approved/routes list. Object entries may be strings or objects
with id, optional routeRevision, optional candidateFingerprint, and an optional
warnings array. The approval warnings array is the complete production warning
set for that route (default []); warnings may be stable code strings or objects
and are never copied implicitly from draft warnings_json. To carry forward a
draft caveat such as reference-distance, the reviewer deliberately includes it
in warnings. New evidence-backed closure, permit, seasonal, or access caveats
are attached the same way. Internal editorial review warnings (currently
alignment-access-review) are forbidden in production even if listed. Draft
warnings are preserved in approval provenance as generation/accepted caveats.
Top-level approver, approvalProcess, approvedAt, sourceQueue, and notes strings
are preserved in per-route provenance when present. Draft/source fingerprints
for coverage, graph, places, and elevation inputs must match exactly. When the
coverage declares a usable Polygon/MultiPolygon footprint, publication rejects
approved geometry that crosses outside it.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import re
import shutil
import sqlite3
import shlex
import subprocess
import sys
import tempfile
import unicodedata
import zlib
from contextlib import closing
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
VALIDATOR = ROOT / 'scripts/validate-route-catalog.py'
PRODUCER = 'data-pipeline/route_catalog/publish_route_catalog.py'
PROFILE_ALGORITHM = 'trailmap-median-3m-v1'
PROFILE_SPACING_METERS = 25
PROFILE_VERSION = 1
COORDINATE_DIGITS = 6
ALLOWED_CANDIDATE_STATUSES = {'candidate-review-required', 'approved'}
INTERNAL_REVIEW_WARNING_CODES = {'alignment-access-review', 'loop-reuses-edges'}
REQUIRED_META_KEYS = (
    'schemaVersion', 'regionID', 'catalogRevision', 'compatibleMapRevision',
    'generatedAt', 'producer', 'license', 'attribution', 'profileAlgorithm',
    'profileSpacingMeters', 'verticalDatum', 'dependenciesJson',
)
DRAFT_ROUTE_COLUMNS = (
    'id', 'name', 'trip_type', 'status', 'distance_m', 'gain_m', 'loss_m',
    'geometry_json', 'profile_json', 'recipe_json', 'warnings_json',
)

SCHEMA_SQL = """
PRAGMA user_version=2;
CREATE TABLE meta(
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL
);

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


class InputError(ValueError):
    pass


ROUTE_ID_RE = re.compile(r'^[a-z0-9]+(?:-[a-z0-9]+)*$')


def compact_json(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(',', ':'), allow_nan=False)


def write_json(path, value):
    path.write_text(json.dumps(value, indent=2, ensure_ascii=False, sort_keys=True, allow_nan=False) + '\n')


def normalize_place(name):
    folded = unicodedata.normalize('NFKD', name)
    folded = ''.join(char for char in folded if not unicodedata.combining(char))
    return ' '.join(''.join(char.lower() if char.isalnum() else ' ' for char in folded).split())


def connect_ro(path):
    path = Path(path).resolve()
    return sqlite3.connect(path.as_uri() + '?mode=ro', uri=True)


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, 'rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def display_path(path):
    resolved = Path(path).resolve()
    try:
        return str(resolved.relative_to(ROOT))
    except ValueError:
        return str(resolved)


def require(condition, message):
    if not condition:
        raise InputError(message)


def read_json(path, label):
    try:
        return json.loads(Path(path).read_text())
    except OSError as exc:
        raise InputError(f'could not read {label}: {exc}') from exc
    except ValueError as exc:
        raise InputError(f'{label} is not valid JSON: {exc}') from exc


def utc_now():
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat().replace('+00:00', 'Z')


def finite_number(value):
    return type(value) in (int, float) and math.isfinite(value)


def table_columns(db, table):
    return [row[1] for row in db.execute(f'PRAGMA table_info({table})')]


def require_schema(db, table, required, nonempty=False):
    columns = table_columns(db, table)
    missing = [column for column in required if column not in columns]
    if missing:
        raise InputError(f'{table} missing required columns: {", ".join(missing)}')
    if nonempty and db.execute(f'SELECT COUNT(*) FROM {table}').fetchone()[0] == 0:
        raise InputError(f'{table} is empty')


def coverage_footprint(coverage):
    """Return (usable footprint geometry, report) from coverage.json."""
    payload = coverage.get('footprint')
    if payload is None:
        return None, None
    try:
        from shapely import make_valid
        from shapely.geometry import shape
    except ImportError as exc:
        raise InputError('coverage footprint validation requires shapely') from exc
    if not isinstance(payload, dict) or payload.get('type') not in ('Polygon', 'MultiPolygon'):
        raise InputError('coverage.json footprint must be a Polygon or MultiPolygon when present')
    try:
        geometry = shape(payload)
    except Exception as exc:
        raise InputError(f'coverage.json footprint is invalid GeoJSON geometry: {exc}') from exc
    if geometry.is_empty:
        raise InputError('coverage.json footprint is empty')
    if not geometry.is_valid:
        geometry = make_valid(geometry)
    if geometry.geom_type not in ('Polygon', 'MultiPolygon') or geometry.is_empty:
        raise InputError('coverage.json footprint does not validate as polygonal coverage')

    def exterior_vertex_count(geom):
        if geom.geom_type == 'Polygon':
            return len(geom.exterior.coords) + sum(len(ring.coords) for ring in geom.interiors)
        return sum(exterior_vertex_count(part) for part in geom.geoms)

    return geometry, {
        'type': payload.get('type'),
        'validatedGeometryType': geometry.geom_type,
        'areaSquareDegrees': geometry.area,
        'vertexCount': exterior_vertex_count(geometry),
    }


def inspect_pack(pack):
    """Inspect the route-generation inputs needed for dependency and bounds validation."""
    pack = Path(pack).resolve()
    if not pack.is_dir():
        raise InputError(f'pack directory does not exist: {pack}')
    paths = {name: pack / name for name in ('coverage.json', 'graph.sqlite', 'places.sqlite', 'elevation.sqlite')}
    for name, path in paths.items():
        if not path.is_file():
            raise InputError(f'missing required pack file: {name}')
    fingerprints = {name: sha256_file(path) for name, path in paths.items()}

    coverage = read_json(paths['coverage.json'], 'coverage.json')
    if not isinstance(coverage, dict):
        raise InputError('coverage.json root must be an object')
    bounds = coverage.get('bounds')
    if not (isinstance(bounds, list) and len(bounds) == 4 and all(finite_number(value) for value in bounds)):
        raise InputError('coverage.json bounds must be four finite numbers')
    coverage_west, coverage_south, coverage_east, coverage_north = map(float, bounds)
    if not (coverage_west < coverage_east and coverage_south < coverage_north):
        raise InputError('coverage.json bounds are not a nonempty rectangle')

    with closing(connect_ro(paths['graph.sqlite'])) as db:
        require_schema(db, 'meta', ['key', 'value'], nonempty=True)
        require_schema(db, 'nodes', ['id', 'lonMicro', 'latMicro'], nonempty=True)
        require_schema(db, 'edges', ['id', 'a', 'b', 'flags', 'meters'], nonempty=True)
        graph_meta = {str(key): value for key, value in db.execute('SELECT key,value FROM meta')}
    for key in ('schemaVersion', 'west', 'south', 'east', 'north', 'revision'):
        if key not in graph_meta:
            raise InputError(f'graph meta missing {key}')
    if str(graph_meta['schemaVersion']) != '1':
        raise InputError(f"unsupported graph schemaVersion {graph_meta['schemaVersion']!r}")
    try:
        graph_bounds = [float(graph_meta[key]) for key in ('west', 'south', 'east', 'north')]
    except (TypeError, ValueError) as exc:
        raise InputError('graph meta bounds must be finite numbers') from exc
    if not (all(math.isfinite(value) for value in graph_bounds) and
            graph_bounds[0] < graph_bounds[2] and graph_bounds[1] < graph_bounds[3]):
        raise InputError('graph meta bounds are not a finite nonempty rectangle')
    coverage_region = coverage.get('regionID')
    graph_region = graph_meta.get('regionID')
    if coverage_region and graph_region and coverage_region != graph_region:
        raise InputError(f'conflicting coverage/graph region IDs: {coverage_region!r} vs {graph_region!r}')

    with closing(connect_ro(paths['places.sqlite'])) as db:
        require_schema(db, 'meta', ['key', 'value'], nonempty=True)
        require_schema(db, 'places', ['name', 'normalized', 'lon', 'lat'], nonempty=True)

    with closing(connect_ro(paths['elevation.sqlite'])) as db:
        require_schema(db, 'grid', ['id', 'west', 'north', 'stepLon', 'stepLat', 'columns', 'rows',
                                    'encoding', 'horizontalCRS', 'verticalDatum', 'noData', 'sourceRevision'],
                       nonempty=True)
        require_schema(db, 'blocks', ['gridID', 'blockX', 'blockY', 'encoding', 'data'], nonempty=True)
        row = db.execute(
            'SELECT west,north,stepLon,stepLat,columns,rows,encoding,horizontalCRS,verticalDatum,noData,sourceRevision '
            'FROM grid WHERE id=1').fetchone()
        if row is None:
            raise InputError('elevation grid id=1 is missing')
        west, north, dx, dy, columns, rows, encoding, horizontal_crs, vertical_datum, _nodata, source_revision = row
        if encoding != 'int16-le':
            raise InputError(f'unsupported elevation grid encoding {encoding!r}')
        if horizontal_crs != 'EPSG:4326':
            raise InputError(f'unsupported elevation grid CRS {horizontal_crs!r}')
        if not (finite_number(dx) and finite_number(dy) and dx > 0 and dy > 0 and columns > 0 and rows > 0):
            raise InputError('elevation grid dimensions must be positive')

    dem_west = west + 0.5 * dx
    dem_east = west + (columns - 0.5) * dx
    dem_north = north - 0.5 * dy
    dem_south = north - (rows - 0.5) * dy
    effective = [
        max(coverage_west, graph_bounds[0], dem_west),
        max(coverage_south, graph_bounds[1], dem_south),
        min(coverage_east, graph_bounds[2], dem_east),
        min(coverage_north, graph_bounds[3], dem_north),
    ]
    if not (effective[0] <= effective[2] and effective[1] <= effective[3]):
        raise InputError('coverage, graph, and elevation pixel-center bounds do not intersect')
    footprint, footprint_report = coverage_footprint(coverage)

    return {
        'effectiveBounds': effective,
        '_footprintGeometry': footprint,
        'footprint': footprint_report,
        'region': {
            'id': coverage_region or graph_region,
            'coverageRevision': coverage.get('revision'),
            'coverageSchemaVersion': coverage.get('schemaVersion'),
            'graphRegionID': graph_region,
            'graphRevision': graph_meta.get('revision'),
            'graphSchemaVersion': int(graph_meta['schemaVersion']),
            'elevationSourceRevision': source_revision,
            'elevationEncoding': encoding,
            'elevationCRS': horizontal_crs,
            'elevationVerticalDatum': vertical_datum,
        },
        'sources': {
            name: {'path': str(path.resolve()), 'sha256': fingerprints[name]}
            for name, path in paths.items()
        },
    }


def rounded(value, digits):
    result = round(float(value), digits)
    return 0.0 if result == 0 else result


def validate_coordinate(value, context):
    require(isinstance(value, list) and len(value) == 2, f'{context} must be [longitude,latitude]')
    lon, lat = value
    require(finite_number(lon) and finite_number(lat), f'{context} coordinates must be finite numbers')
    require(-180 <= lon <= 180 and -90 <= lat <= 90, f'{context} must be WGS84 longitude/latitude')
    return [rounded(lon, COORDINATE_DIGITS), rounded(lat, COORDINATE_DIGITS)]


def haversine(first, second):
    lat1 = math.radians(first[1])
    lat2 = math.radians(second[1])
    dlat = lat2 - lat1
    dlon = math.radians(second[0] - first[0])
    hav = (math.sin(dlat / 2) ** 2 +
           math.cos(lat1) * math.cos(lat2) * math.sin(dlon / 2) ** 2)
    return 2 * 6_371_000.0 * math.asin(math.sqrt(min(1.0, max(0.0, hav))))


def line_length(line):
    return sum(haversine(first, second) for first, second in zip(line, line[1:]))


def compressed_json(value):
    return zlib.compress(compact_json(value).encode('utf-8'), 9)


def load_approvals(path):
    payload = read_json(path, 'approval input')
    metadata = {}
    entries = None
    if isinstance(payload, list):
        entries = payload
    elif isinstance(payload, dict):
        if 'schemaVersion' in payload:
            require(type(payload['schemaVersion']) is int and payload['schemaVersion'] == 1,
                    'approval input schemaVersion must be 1 when present')
        keys = [key for key in ('approvedRouteIds', 'approved', 'routes') if key in payload]
        require(len(keys) == 1, 'approval input must contain exactly one of approvedRouteIds, approved, or routes')
        entries = payload[keys[0]]
        require('warnings' not in payload,
                'top-level warnings are not supported; attach production warnings to each approval entry')
        for key in ('approver', 'approvalProcess', 'approvedAt', 'sourceQueue', 'notes'):
            if key in payload:
                require(isinstance(payload[key], str) and payload[key].strip(),
                        f'approval input {key} must be nonblank text')
                metadata[key] = payload[key]
    else:
        raise InputError('approval input root must be an array or object')

    require(isinstance(entries, list) and entries, 'approval input must list at least one route ID')
    approvals = {}
    order = []
    for index, entry in enumerate(entries):
        context = f'approval entry {index + 1}'
        if isinstance(entry, str):
            item = {'id': entry}
        elif isinstance(entry, dict):
            item = dict(entry)
        else:
            raise InputError(f'{context} must be a route ID string or object')
        route_id = item.get('id') or item.get('routeId')
        require(isinstance(route_id, str) and ROUTE_ID_RE.fullmatch(route_id),
                f'{context} has an invalid route ID')
        require(route_id not in approvals, f'duplicate approved route ID {route_id}')
        route_revision = item.get('routeRevision', 1)
        require(type(route_revision) is int and route_revision > 0,
                f'{route_id}: routeRevision must be a positive integer')
        candidate_fingerprint = item.get('candidateFingerprint') or item.get('fingerprint')
        if candidate_fingerprint is not None:
            require(isinstance(candidate_fingerprint, str) and candidate_fingerprint.strip(),
                    f'{route_id}: candidateFingerprint must be nonblank text')
        provenance = item.get('provenance', {})
        require(isinstance(provenance, dict), f'{route_id}: provenance override must be an object')
        legacy_warning_keys = sorted(set(item) & {
            'clearedWarningCodes', 'acceptedWarningCodes', 'clearedWarnings', 'acceptedWarnings',
        })
        require(not legacy_warning_keys,
                f'{route_id}: use the explicit production warnings array instead of '
                f'{", ".join(legacy_warning_keys)}')
        production_warnings = item.get('warnings', [])
        validate_production_warnings(production_warnings, route_id)
        approvals[route_id] = {
            'routeRevision': route_revision,
            'candidateFingerprint': candidate_fingerprint,
            'provenance': provenance,
            'warnings': production_warnings,
        }
        order.append(route_id)
    return metadata, approvals, order


def load_draft(draft_dir):
    draft_dir = Path(draft_dir).resolve()
    require(draft_dir.is_dir(), f'draft output directory does not exist: {draft_dir}')
    draft_db = draft_dir / 'routes.sqlite'
    review_path = draft_dir / 'review.json'
    require(draft_db.is_file(), f'draft routes.sqlite is missing: {draft_db}')
    require(review_path.is_file(), f'draft review.json is missing: {review_path}')
    review = read_json(review_path, 'draft review.json')
    require(isinstance(review, dict), 'draft review.json root must be an object')

    rows = {}
    with closing(connect_ro(draft_db)) as db:
        require(db.execute('PRAGMA user_version').fetchone()[0] == 1,
                'draft routes.sqlite PRAGMA user_version is not 1')
        columns = table_columns(db, 'routes')
        missing = [column for column in DRAFT_ROUTE_COLUMNS if column not in columns]
        require(not missing, f'draft routes table is missing columns: {", ".join(missing)}')
        meta = dict(db.execute('SELECT key,value FROM meta'))
        require('pack' in meta, 'draft meta is missing pack provenance')
        try:
            draft_pack = json.loads(meta['pack'])
        except ValueError as exc:
            raise InputError(f'draft meta pack provenance is invalid JSON: {exc}') from exc
        require(isinstance(draft_pack, dict), 'draft meta pack provenance must be an object')
        for row in db.execute(
                'SELECT id,name,trip_type,status,distance_m,gain_m,loss_m,geometry_json,profile_json,recipe_json,warnings_json '
                'FROM routes'):
            (route_id, name, trip_type, status, distance, gain, loss,
             geometry_json, profile_json, recipe_json, warnings_json) = row
            require(isinstance(route_id, str) and ROUTE_ID_RE.fullmatch(route_id),
                    f'draft route ID is invalid: {route_id!r}')
            require(route_id not in rows, f'duplicate draft route ID {route_id}')
            rows[route_id] = {
                'id': route_id,
                'name': name,
                'tripType': trip_type,
                'status': status,
                'distanceMeters': distance,
                'gainMeters': gain,
                'lossMeters': loss,
                'geometryJson': geometry_json,
                'profileJson': profile_json,
                'recipeJson': recipe_json,
                'warningsJson': warnings_json,
            }
    return {
        'directory': draft_dir,
        'database': draft_db,
        'databaseSha256': sha256_file(draft_db),
        'review': review,
        'pack': draft_pack,
        'rows': rows,
    }


def load_pack_context(pack_dir, region_id):
    pack_dir = Path(pack_dir).resolve()
    preflight = inspect_pack(pack_dir)
    pack_region = preflight['region'].get('id')
    require(pack_region == region_id,
            f'pack region ID {pack_region!r} does not match --region-id {region_id!r}')

    coverage = read_json(pack_dir / 'coverage.json', 'pack coverage.json')
    coverage_revision = coverage.get('revision')
    coverage_region = coverage.get('regionID')
    require(coverage_region == region_id,
            f'coverage regionID {coverage_region!r} does not match --region-id {region_id!r}')
    require(isinstance(coverage_revision, str) and coverage_revision.strip(),
            'coverage.json does not declare the immutable map revision')

    manifest_path = pack_dir / 'manifest.json'
    manifest = None
    manifest_revision = None
    if manifest_path.is_file():
        manifest = read_json(manifest_path, 'pack manifest.json')
        require(isinstance(manifest, dict), 'pack manifest.json root must be an object')
        require(manifest.get('regionID') == region_id,
                f'manifest regionID {manifest.get("regionID")!r} does not match --region-id {region_id!r}')
        manifest_revision = manifest.get('revision')
        require(isinstance(manifest_revision, str) and manifest_revision.strip(),
                'pack manifest does not declare the immutable map revision')
        require(manifest_revision == coverage_revision,
                f'manifest revision {manifest_revision!r} does not match coverage revision {coverage_revision!r}')
    compatible_map_revision = manifest_revision or coverage_revision
    return {
        'directory': pack_dir,
        'preflight': preflight,
        'coverage': coverage,
        'manifest': manifest,
        'compatibleMapRevision': compatible_map_revision,
    }


def verify_draft_pack_consistency(draft, pack_context):
    preflight_sources = pack_context['preflight']['sources']
    draft_sources = draft['pack'].get('sources')
    require(isinstance(draft_sources, dict), 'draft pack provenance is missing source fingerprints')
    for filename in ('coverage.json', 'graph.sqlite', 'places.sqlite', 'elevation.sqlite'):
        draft_source = draft_sources.get(filename) or {}
        current_source = preflight_sources.get(filename) or {}
        require(draft_source.get('sha256') == current_source.get('sha256'),
                f'{filename} changed after draft generation; rebuild or re-review the draft candidates')
    draft_region = draft['pack'].get('region') or {}
    current_region = pack_context['preflight']['region']
    for key in ('graphRevision', 'elevationSourceRevision', 'elevationVerticalDatum'):
        require(draft_region.get(key) == current_region.get(key),
                f'draft/pack {key} mismatch: {draft_region.get(key)!r} vs {current_region.get(key)!r}')
    require(draft['pack'].get('effectiveBounds') == pack_context['preflight']['effectiveBounds'],
            'draft/pack effective bounds differ; rebuild or re-review the draft candidates')
    require(draft['pack'].get('footprint') == pack_context['preflight'].get('footprint'),
            'draft/pack usable footprint metadata differs; rebuild or re-review the draft candidates')


def parse_json_column(raw, route_id, label):
    try:
        return json.loads(raw)
    except ValueError as exc:
        raise InputError(f'{route_id}: draft {label} is invalid JSON: {exc}') from exc


def warning_code(item):
    if isinstance(item, str):
        return item
    if isinstance(item, dict):
        return item.get('code') or item.get('type')
    return None


def validate_warnings(value, route_id, label='warnings_json'):
    require(isinstance(value, list), f'{route_id}: {label} must be an array')
    kinds = {'string' if isinstance(item, str) else 'object' if isinstance(item, dict) else 'invalid'
             for item in value}
    require('invalid' not in kinds, f'{route_id}: {label} must contain stable code strings or objects')
    require(len(kinds) <= 1, f'{route_id}: {label} must not mix code strings and warning objects')
    for item in value:
        if isinstance(item, str):
            require(item.strip(), f'{route_id}: {label} codes must be nonblank')
        elif isinstance(item, dict):
            code = warning_code(item)
            require(isinstance(code, str) and code.strip(), f'{route_id}: {label} object requires a stable code')
            if 'message' in item:
                require(isinstance(item['message'], str), f'{route_id}: {label} object message must be text')


def validate_production_warnings(value, route_id):
    validate_warnings(value, route_id, 'approval warnings')
    internal = sorted({warning_code(item) for item in value if warning_code(item) in INTERNAL_REVIEW_WARNING_CODES})
    require(not internal,
            f'{route_id}: internal editorial review warnings cannot ship in production warnings: '
            f'{", ".join(internal)}')


def compact_profile(profile, route_id, vertical_datum):
    require(isinstance(profile, dict), f'{route_id}: profile_json must decode to an object')
    for key in ('distanceMeters', 'gainMeters', 'lossMeters'):
        require(finite_number(profile.get(key)) and profile[key] >= 0,
                f'{route_id}: profile {key} must be a non-negative finite number')
    require(profile.get('missingSamples', 0) == 0,
            f'{route_id}: profile has missing elevation samples and cannot be published')
    samples = profile.get('samples')
    require(isinstance(samples, list) and len(samples) >= 2,
            f'{route_id}: profile requires at least two samples')
    compact_samples = []
    previous_distance = None
    for index, sample in enumerate(samples):
        context = f'{route_id} profile sample {index + 1}'
        require(isinstance(sample, dict), f'{context} must be an object')
        distance = sample.get('distanceMeters')
        elevation = sample.get('elevationMeters')
        require(finite_number(distance) and distance >= 0, f'{context} distanceMeters is invalid')
        require(finite_number(elevation), f'{context} elevationMeters is missing or invalid')
        require(previous_distance is None or distance >= previous_distance,
                f'{route_id}: profile sample distances decrease')
        previous_distance = distance
        coordinate = validate_coordinate(sample.get('coordinates'), context)
        compact_samples.append([
            rounded(distance, 1),
            rounded(elevation, 2),
            coordinate[0],
            coordinate[1],
        ])
    require(abs(samples[-1]['distanceMeters'] - profile['distanceMeters']) <= 0.5,
            f'{route_id}: final profile sample distance does not match profile distanceMeters')
    return {
        'version': PROFILE_VERSION,
        'algorithm': PROFILE_ALGORITHM,
        'spacingMeters': PROFILE_SPACING_METERS,
        'verticalDatum': vertical_datum,
        'distanceMeters': profile['distanceMeters'],
        'gainMeters': profile['gainMeters'],
        'lossMeters': profile['lossMeters'],
        'samples': compact_samples,
    }


def candidate_fingerprint(candidate):
    payload = {
        'id': candidate['id'],
        'name': candidate['name'],
        'tripType': candidate['tripType'],
        'status': candidate['status'],
        'distanceMeters': candidate['distanceMeters'],
        'gainMeters': candidate['gainMeters'],
        'lossMeters': candidate['lossMeters'],
        'geometry': candidate['geometry'],
        'profile': candidate['profile'],
        'recipe': candidate['recipe'],
        'warnings': candidate['warnings'],
    }
    return hashlib.sha256(compact_json(payload).encode('utf-8')).hexdigest()


def transform_candidate(raw, approval, approval_metadata, approval_input, draft, pack_context):
    route_id = raw['id']
    require(raw['status'] in ALLOWED_CANDIDATE_STATUSES,
            f'{route_id}: draft status {raw["status"]!r} is not publishable candidate input')
    recipe = parse_json_column(raw['recipeJson'], route_id, 'recipe_json')
    require(isinstance(recipe, dict), f'{route_id}: recipe_json must decode to an object')
    require(recipe.get('id') == route_id, f'{route_id}: recipe ID does not match the draft row')
    require(recipe.get('name') == raw['name'], f'{route_id}: recipe name does not match the draft row')
    require(recipe.get('tripType') == raw['tripType'], f'{route_id}: recipe tripType does not match the draft row')
    require(raw['tripType'] in ('out-and-back', 'loop', 'point-to-point'),
            f'{route_id}: unsupported trip type {raw["tripType"]!r}')

    draft_geometry = parse_json_column(raw['geometryJson'], route_id, 'geometry_json')
    require(isinstance(draft_geometry, list) and len(draft_geometry) >= 2,
            f'{route_id}: geometry_json must contain at least two coordinates')
    geometry = [validate_coordinate(value, f'{route_id} geometry coordinate') for value in draft_geometry]
    effective_bounds = pack_context['preflight']['effectiveBounds']
    for coordinate in geometry:
        lon, lat = coordinate
        require(effective_bounds[0] <= lon <= effective_bounds[2] and
                effective_bounds[1] <= lat <= effective_bounds[3],
                f'{route_id}: geometry coordinate {coordinate!r} is outside the effective pack bounds')
    usable_footprint = pack_context['preflight'].get('_footprintGeometry')
    if usable_footprint is not None:
        from shapely.geometry import LineString
        require(usable_footprint.covers(LineString(geometry)),
                f'{route_id}: geometry-outside-usable-footprint; approved geometry crosses outside the pack usable footprint')

    profile = compact_profile(parse_json_column(raw['profileJson'], route_id, 'profile_json'),
                              route_id, pack_context['preflight']['region']['elevationVerticalDatum'])
    warnings = parse_json_column(raw['warningsJson'], route_id, 'warnings_json')
    validate_warnings(warnings, route_id)

    for key in ('distanceMeters', 'gainMeters', 'lossMeters'):
        require(finite_number(raw[key]) and raw[key] >= 0,
                f'{route_id}: draft {key} must be a non-negative finite number')
    require(raw['distanceMeters'] > 0, f'{route_id}: distance must be positive')
    for key in ('distanceMeters', 'gainMeters', 'lossMeters'):
        require(abs(raw[key] - profile[key]) <= 1e-6,
                f'{route_id}: route row {key} does not match the draft profile total')
    measured_length = line_length(geometry)
    length_tolerance = max(2.0, raw['distanceMeters'] * 0.001)
    require(abs(measured_length - raw['distanceMeters']) <= length_tolerance,
            f'{route_id}: quantized geometry length {measured_length:.3f} m does not match '
            f'distance {raw["distanceMeters"]:.3f} m')

    first = geometry[0]
    last = geometry[-1]
    endpoints_close = haversine(first, last) <= 1.0
    if raw['tripType'] in ('out-and-back', 'loop'):
        require(endpoints_close, f'{route_id}: {raw["tripType"]} geometry is not closed')
    else:
        require(not endpoints_close, f'{route_id}: point-to-point geometry endpoints are identical')

    anchors = recipe.get('anchors')
    require(isinstance(anchors, list) and len(anchors) >= 2,
            f'{route_id}: recipe requires at least two anchors for endpoint provenance')
    first_label = anchors[0].get('label') if isinstance(anchors[0], dict) else None
    last_label = anchors[-1].get('label') if isinstance(anchors[-1], dict) else None
    require(isinstance(first_label, str) and first_label.strip(), f'{route_id}: first anchor label is missing')
    require(isinstance(last_label, str) and last_label.strip(), f'{route_id}: last anchor label is missing')
    if raw['tripType'] in ('out-and-back', 'loop'):
        start_name = end_name = first_label
    else:
        start_name = first_label
        end_name = last_label

    candidate = dict(raw)
    candidate['geometry'] = geometry
    candidate['profile'] = profile
    candidate['recipe'] = recipe
    candidate['warnings'] = warnings
    fingerprint = candidate_fingerprint(candidate)
    expected_fingerprint = approval.get('candidateFingerprint')
    if expected_fingerprint:
        require(expected_fingerprint.lower() == fingerprint,
                f'{route_id}: approval fingerprint {expected_fingerprint} does not match candidate {fingerprint}')
    production_warnings = approval['warnings']
    generation_codes = {warning_code(item) for item in warnings}
    production_codes = {warning_code(item) for item in production_warnings}
    carried_forward = [item for item in production_warnings if warning_code(item) in generation_codes]
    cleared_internal = [item for item in warnings if warning_code(item) in INTERNAL_REVIEW_WARNING_CODES]
    not_carried_forward = [
        item for item in warnings
        if warning_code(item) not in INTERNAL_REVIEW_WARNING_CODES and warning_code(item) not in production_codes
    ]

    west = min(coordinate[0] for coordinate in geometry)
    south = min(coordinate[1] for coordinate in geometry)
    east = max(coordinate[0] for coordinate in geometry)
    north = max(coordinate[1] for coordinate in geometry)
    normalized = normalize_place(raw['name'])
    require(normalized, f'{route_id}: normalized route name is empty')

    approval_provenance = dict(approval_metadata)
    approval_provenance.update(approval.get('provenance') or {})
    approval_provenance.update({
        'input': display_path(approval_input['path']),
        'inputSha256': approval_input['sha256'],
        'candidateFingerprint': fingerprint,
        'candidateStatus': raw['status'],
        'candidateOrigin': display_path(draft['database']),
        'generationWarnings': warnings,
        'acceptedCaveats': warnings,
        'productionWarnings': production_warnings,
        'carriedForwardWarnings': carried_forward,
        'clearedWarnings': cleared_internal,
        'notCarriedForwardWarnings': not_carried_forward,
        'dependencyEvidence': {
            'graph.sqlite': pack_context['preflight']['sources']['graph.sqlite']['sha256'],
            'elevation.sqlite': pack_context['preflight']['sources']['elevation.sqlite']['sha256'],
        },
        'packDependencies': approval_input['packDependencies'],
    })

    provenance = {
        'catalogStatus': 'approved',
        'candidateStatus': raw['status'],
        'candidateSource': {
            'draftSchemaVersion': 1,
            'origin': display_path(draft['database']),
            'sha256': draft['databaseSha256'],
        },
        'recipe': recipe,
        'reference': recipe.get('reference'),
        'routeProvenance': {
            'candidateStatus': raw['status'],
        },
        'approval': approval_provenance,
    }
    return {
        'id': route_id,
        'name': raw['name'],
        'normalizedName': normalized,
        'tripType': raw['tripType'],
        'distanceMeters': raw['distanceMeters'],
        'gainMeters': raw['gainMeters'],
        'lossMeters': raw['lossMeters'],
        'bounds': (west, south, east, north),
        'startName': start_name,
        'endName': end_name,
        'start': first,
        'end': last,
        'routeRevision': approval['routeRevision'],
        'geometry': geometry,
        'profile': profile,
        'warnings': production_warnings,
        'provenance': provenance,
    }


def dependency_metadata(pack_context):
    region = pack_context['preflight']['region']
    return {
        'routingRevision': region['graphRevision'],
        'routingSha256': pack_context['preflight']['sources']['graph.sqlite']['sha256'],
        'elevationSourceRevision': region['elevationSourceRevision'],
        'elevationSha256': pack_context['preflight']['sources']['elevation.sqlite']['sha256'],
        'profileAlgorithm': PROFILE_ALGORITHM,
        'profileSpacingMeters': PROFILE_SPACING_METERS,
        'verticalDatum': region['elevationVerticalDatum'],
    }


def write_production_database(path, routes, meta):
    with closing(sqlite3.connect(path)) as db:
        db.execute('PRAGMA foreign_keys=ON')
        db.executescript(SCHEMA_SQL)
        meta_values = {
            'schemaVersion': '2',
            'regionID': meta['regionID'],
            'catalogRevision': meta['catalogRevision'],
            'compatibleMapRevision': meta['compatibleMapRevision'],
            'generatedAt': meta['generatedAt'],
            'producer': PRODUCER,
            'license': meta['license'],
            'attribution': meta['attribution'],
            'profileAlgorithm': PROFILE_ALGORITHM,
            'profileSpacingMeters': str(PROFILE_SPACING_METERS),
            'verticalDatum': meta['dependencies']['verticalDatum'],
            'dependenciesJson': compact_json(meta['dependencies']),
        }
        require(set(meta_values) == set(REQUIRED_META_KEYS), 'internal meta key mismatch')
        db.executemany('INSERT INTO meta(key,value) VALUES(?,?)',
                       [(key, meta_values[key]) for key in REQUIRED_META_KEYS])
        for route in routes:
            west, south, east, north = route['bounds']
            db.execute(
                'INSERT INTO routes VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
                (
                    route['id'], route['name'], route['normalizedName'], route['tripType'], 'published',
                    route['distanceMeters'], route['gainMeters'], route['lossMeters'],
                    None, None, None, None,
                    west, south, east, north,
                    route['startName'], route['endName'],
                    route['start'][0], route['start'][1], route['end'][0], route['end'][1],
                    route['routeRevision'], meta['generatedAt'],
                ))
            db.execute(
                'INSERT INTO route_details VALUES(?,?,?,?,?,?,?)',
                (
                    route['id'],
                    'zlib-json', compressed_json(route['geometry']),
                    'zlib-json', compressed_json(route['profile']),
                    compact_json(route['provenance']),
                    compact_json(route['warnings']),
                ))
        db.commit()


def validation_manifest(source_manifest, pack_context, region_id, compatible_map_revision, routes_entry):
    if source_manifest is None:
        manifest = {
            'schemaVersion': 1,
            'regionID': region_id,
            'revision': compatible_map_revision,
            'name': region_id,
            'artifacts': [],
        }
    else:
        manifest = json.loads(json.dumps(source_manifest))
    artifacts = [artifact for artifact in manifest.get('artifacts', [])
                 if artifact.get('id') != 'includedRoutes']
    artifact_ids = {artifact.get('id') for artifact in artifacts}

    def add_file_stub(role, filename, encoding):
        if role in artifact_ids:
            return
        path = pack_context['directory'] / filename
        artifacts.append({
            'id': role,
            'filename': filename,
            'bytes': path.stat().st_size,
            'downloadBytes': path.stat().st_size,
            'installedBytes': path.stat().st_size,
            'encoding': encoding,
            'required': False,
            'sha256': sha256_file(path),
        })
        artifact_ids.add(role)

    if not artifact_ids.intersection({'routing', 'routingGraph'}):
        add_file_stub('routingGraph', 'graph.sqlite', 'sqlite')
    if not artifact_ids.intersection({'terrain', 'elevation'}):
        add_file_stub('terrain', 'elevation.sqlite', 'deflate-blocks')
    artifacts.append(routes_entry)
    manifest['artifacts'] = artifacts
    manifest['schemaVersion'] = 1
    manifest['regionID'] = region_id
    manifest['revision'] = compatible_map_revision
    return manifest


def validate_output_directory(directory):
    result = subprocess.run(
        [sys.executable, str(VALIDATOR), '--manifest', str(directory / 'validation-manifest.json'),
         '--pack-dir', str(directory), '--json'],
        text=True, capture_output=True, check=False)
    if result.returncode != 0:
        detail = result.stdout.strip() or result.stderr.strip()
        raise InputError(f'production catalog validation failed: {detail}')
    try:
        return json.loads(result.stdout)
    except ValueError as exc:
        raise InputError(f'route catalog validator did not return JSON: {exc}') from exc


def validate_output_path(output, pack):
    output = Path(output).expanduser().resolve()
    pack = Path(pack).resolve()
    require(output.parent.is_dir(), f'output parent directory does not exist: {output.parent}')
    require(not output.exists(), f'output path already exists: {output}')
    require(output != pack and pack not in output.parents,
            'output path must not be inside the source pack')
    return output


def publish(args):
    require(isinstance(args.region_id, str) and args.region_id.strip(), '--region-id must be nonblank')
    require(isinstance(args.catalog_revision, str) and args.catalog_revision.strip(),
            '--catalog-revision must be nonblank')
    require(isinstance(args.license, str) and args.license.strip(), '--license must be nonblank')
    require(isinstance(args.attribution, str) and args.attribution.strip(), '--attribution must be nonblank')

    pack_context = load_pack_context(args.pack, args.region_id)
    output = validate_output_path(args.output, pack_context['directory'])
    draft = load_draft(args.draft_output)
    verify_draft_pack_consistency(draft, pack_context)
    approval_metadata, approvals, approval_order = load_approvals(args.approvals)

    unknown = [route_id for route_id in approval_order if route_id not in draft['rows']]
    require(not unknown, f'approval input lists IDs missing from draft candidates: {", ".join(unknown)}')
    exceptions = draft['review'].get('exceptions', [])
    require(isinstance(exceptions, list), 'draft review exceptions must be an array')
    exception_ids = {item.get('routeId') for item in exceptions if isinstance(item, dict)}
    approved_exceptions = sorted(exception_ids & set(approval_order))
    require(not approved_exceptions,
            f'approval input lists routes with draft exceptions: {", ".join(approved_exceptions)}')

    generated_at = utc_now()
    dependencies = dependency_metadata(pack_context)
    approval_input = {
        'path': Path(args.approvals).resolve(),
        'sha256': sha256_file(args.approvals),
        'packDependencies': {
            key: dependencies[key] for key in
            ('routingRevision', 'routingSha256', 'elevationSourceRevision', 'elevationSha256')
        },
    }
    routes = [
        transform_candidate(draft['rows'][route_id], approvals[route_id], approval_metadata,
                            approval_input, draft, pack_context)
        for route_id in sorted(approval_order)
    ]
    require(routes, 'approval input did not select any publishable candidates')
    require(type(args.minimum_routes) is int and args.minimum_routes > 0,
            '--minimum-routes must be a positive integer')
    if len(routes) < args.minimum_routes:
        require(isinstance(args.route_count_exception, str) and args.route_count_exception.strip(),
                f'only {len(routes)} routes were approved; production catalogs require at least '
                f'{args.minimum_routes} unless --route-count-exception documents explicit approval')

    temporary = Path(tempfile.mkdtemp(prefix=output.name + '.tmp-', dir=output.parent))
    try:
        database_path = temporary / 'routes.sqlite'
        meta = {
            'regionID': args.region_id,
            'catalogRevision': args.catalog_revision,
            'compatibleMapRevision': pack_context['compatibleMapRevision'],
            'generatedAt': generated_at,
            'license': args.license,
            'attribution': args.attribution,
            'dependencies': dependencies,
        }
        write_production_database(database_path, routes, meta)
        data = database_path.read_bytes()
        artifact = {
            'id': 'includedRoutes',
            'filename': 'routes.sqlite',
            'bytes': len(data),
            'downloadBytes': len(data),
            'installedBytes': len(data),
            'encoding': 'identity',
            'required': False,
            'sha256': hashlib.sha256(data).hexdigest(),
            'schemaVersion': 2,
            'regionID': args.region_id,
            'catalogRevision': args.catalog_revision,
            'compatibleMapRevision': pack_context['compatibleMapRevision'],
            'dependencies': dependencies,
            'routeCount': len(routes),
        }
        write_json(temporary / 'validation-manifest.json',
                   validation_manifest(pack_context['manifest'], pack_context, args.region_id,
                                       pack_context['compatibleMapRevision'], artifact))
        validation = validate_output_directory(temporary)
        review_routes = draft['review'].get('routes', [])
        review_candidate_count = len(review_routes) if isinstance(review_routes, list) else len(draft['rows'])
        unshipped = sorted(set(draft['rows']) - set(approval_order))
        report = {
            'schemaVersion': 1,
            'generatedAt': generated_at,
            'producer': PRODUCER,
            'regionID': args.region_id,
            'catalogRevision': args.catalog_revision,
            'compatibleMapRevision': pack_context['compatibleMapRevision'],
            'catalogSchemaVersion': 2,
            'rows': len(routes),
            'approvedCount': len(approval_order),
            'minimumRoutes': args.minimum_routes,
            'routeCountException': args.route_count_exception if len(routes) < args.minimum_routes else None,
            'rejectedCount': len(unshipped) + len(exceptions),
            'unshippedCandidateCount': len(unshipped),
            'unshippedRouteIds': unshipped,
            'draftCandidateCount': len(draft['rows']),
            'reviewCandidateCount': review_candidate_count,
            'draftExceptionCount': len(exceptions),
            'output': {
                'filename': 'routes.sqlite',
                'bytes': artifact['bytes'],
                'sha256': artifact['sha256'],
            },
            'dependencies': dependencies,
            'inputs': {
                'draftOutput': display_path(draft['directory']),
                'draftDatabaseSha256': draft['databaseSha256'],
                'pack': display_path(pack_context['directory']),
                'approvals': display_path(approval_input['path']),
                'approvalsSha256': approval_input['sha256'],
            },
            'commands': {
                'publish': shlex.join(sys.argv),
                'validate': shlex.join([
                    sys.executable, 'scripts/validate-route-catalog.py',
                    '--manifest', str(output / 'validation-manifest.json'), '--pack-dir', str(output),
                ]),
            },
            'validation': validation,
        }
        write_json(temporary / 'publish-report.json', report)
        os.replace(temporary, output)
    except Exception:
        shutil.rmtree(temporary, ignore_errors=True)
        raise

    return json.loads((output / 'publish-report.json').read_text())


def parser():
    result = argparse.ArgumentParser(description=__doc__)
    result.add_argument('--draft-output', type=Path, required=True,
                        help='draft builder output directory containing routes.sqlite and review.json')
    result.add_argument('--pack', type=Path, required=True,
                        help='source pack directory; read only and never mutated')
    result.add_argument('--region-id', required=True, help='exact region ID owning the catalog')
    result.add_argument('--catalog-revision', required=True, help='immutable route catalog revision string')
    result.add_argument('--approvals', type=Path, required=True,
                        help='JSON array/object listing approved draft route IDs')
    result.add_argument('--license', required=True, help='route catalog license string')
    result.add_argument('--attribution', required=True, help='route catalog attribution string')
    result.add_argument('--output', type=Path, required=True,
                        help='new output directory; must not already exist')
    result.add_argument('--minimum-routes', type=int, default=50,
                        help='minimum approved production route count; default 50')
    result.add_argument('--route-count-exception',
                        help='documented explicit approval required when fewer than --minimum-routes publish')
    return result


def main(argv=None):
    args = parser().parse_args(argv)
    try:
        report = publish(args)
    except (InputError, sqlite3.Error, OSError) as exc:
        print(f'error: {exc}', file=sys.stderr)
        return 2
    print(json.dumps({
        'output': str(Path(args.output).expanduser().resolve()),
        'rows': report['rows'],
        'approvedCount': report['approvedCount'],
        'rejectedCount': report['rejectedCount'],
        'unshippedCandidateCount': report['unshippedCandidateCount'],
        'catalogRevision': report['catalogRevision'],
        'compatibleMapRevision': report['compatibleMapRevision'],
        'sha256': report['output']['sha256'],
        'bytes': report['output']['bytes'],
        'valid': report['validation']['valid'],
    }, indent=2, ensure_ascii=False, sort_keys=True, allow_nan=False))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
