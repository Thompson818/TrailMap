#!/usr/bin/env python3
"""Publish explicitly approved schema-v1 route drafts as schema-v2 routes.sqlite.

Production use starts with the review-only output of build_tahoe_routes.py and
an approval JSON document.  The publisher validates the approved rows, verifies
that routing/elevation dependency fingerprints exactly match sibling package
artifacts, builds a deterministic schema-v2 database in a temporary directory,
validates it with scripts/validate-route-catalog.py, and only then renames the
completed output directory into place.

A frozen JSON draft representation is also supported for small text fixtures.
It is a serialization of the same draft rows, not an approval shortcut: every
row still requires an explicit per-row ``decision: "approved"`` approval entry.
"""
from __future__ import annotations

import argparse
import hashlib
import importlib.util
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
from datetime import datetime
from pathlib import Path
from urllib.parse import urlparse

ROOT = Path(__file__).resolve().parents[2]
VALIDATOR = ROOT / 'scripts/validate-route-catalog.py'
PRODUCER = 'data-pipeline/route_catalog/publish_schema_v2.py'
PRODUCER_VERSION = 1
PROFILE_ALGORITHM = 'trailmap-median-3m-v1'
PROFILE_SPACING_METERS = 25
PROFILE_VERSION = 1
ROUTE_ID_RE = re.compile(r'^[a-z0-9]+(?:-[a-z0-9]+)*$')
UTC_TIMESTAMP_RE = re.compile(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$')
ALLOWED_CANDIDATE_STATUSES = {'candidate-review-required', 'approved'}
INTERNAL_REVIEW_WARNING_CODES = {'alignment-access-review'}
TRIP_TYPES = {'out-and-back', 'loop', 'point-to-point'}
PROFILE_TOTAL_TOLERANCE_METERS = 0.5
ENDPOINT_TOLERANCE_METERS = 1.0
DEGENERATE_BOUNDS_PADDING_DEGREES = 1e-9

REQUIRED_META_KEYS = (
    'schemaVersion', 'regionID', 'catalogRevision', 'compatibleMapRevision',
    'generatedAt', 'producer', 'license', 'attribution', 'profileAlgorithm',
    'profileSpacingMeters', 'verticalDatum', 'dependenciesJson',
)
DRAFT_ROUTE_COLUMNS = (
    'id', 'name', 'trip_type', 'status', 'distance_m', 'gain_m', 'loss_m',
    'geometry_json', 'profile_json', 'recipe_json', 'warnings_json',
)
APPROVAL_ROUTE_KEYS = {
    'id', 'decision', 'routeRevision', 'candidateFingerprint', 'warnings',
    'difficulty', 'difficultySource', 'area', 'areaSource',
    'startName', 'endName', 'updatedAt',
}
DRAFT_JSON_ROUTE_KEYS = {
    'id', 'name', 'tripType', 'status', 'distanceMeters', 'gainMeters',
    'lossMeters', 'geometry', 'profile', 'recipe', 'warnings',
}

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
    """Fatal input, dependency, or output error."""


class RowRejection(ValueError):
    """A single approved draft row cannot be published."""

    def __init__(self, code, message):
        super().__init__(message)
        self.code = code
        self.message = message


def compact_json(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(',', ':'), allow_nan=False)


def write_json(path, value):
    path.write_text(json.dumps(value, indent=2, ensure_ascii=False, sort_keys=True, allow_nan=False) + '\n')


def canonical_json_sha256(value):
    return hashlib.sha256(compact_json(value).encode('utf-8')).hexdigest()


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, 'rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def reject_json_constant(value):
    raise ValueError(f'non-standard JSON constant {value}')


def unique_json_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f'duplicate object key {key!r}')
        result[key] = value
    return result


def strict_json_loads(text):
    return json.loads(text, parse_constant=reject_json_constant, object_pairs_hook=unique_json_object)


def read_json(path, label):
    try:
        return strict_json_loads(Path(path).read_text(encoding='utf-8'))
    except OSError as exc:
        raise InputError(f'could not read {label}: {exc}') from exc
    except ValueError as exc:
        raise InputError(f'{label} is not valid JSON: {exc}') from exc


def require(condition, message):
    if not condition:
        raise InputError(message)


def row_require(condition, code, message):
    if not condition:
        raise RowRejection(code, message)


def finite_number(value):
    return type(value) in (int, float) and math.isfinite(value)


def validate_timestamp(value, label):
    require(isinstance(value, str) and UTC_TIMESTAMP_RE.fullmatch(value),
            f'{label} must be an RFC3339 UTC timestamp in YYYY-MM-DDTHH:MM:SSZ form')
    try:
        datetime.strptime(value, '%Y-%m-%dT%H:%M:%SZ')
    except ValueError as exc:
        raise InputError(f'{label} is not a valid UTC calendar timestamp: {exc}') from exc
    return value


def validate_row_timestamp(value, route_id, label):
    if not (isinstance(value, str) and UTC_TIMESTAMP_RE.fullmatch(value)):
        raise RowRejection('invalid-timestamp', f'{route_id}: {label} must use YYYY-MM-DDTHH:MM:SSZ')
    try:
        datetime.strptime(value, '%Y-%m-%dT%H:%M:%SZ')
    except ValueError as exc:
        raise RowRejection('invalid-timestamp', f'{route_id}: {label} is not a valid timestamp: {exc}')
    return value


def normalize_place(name):
    folded = unicodedata.normalize('NFKD', name)
    folded = ''.join(char for char in folded if not unicodedata.combining(char))
    return ' '.join(''.join(char.lower() if char.isalnum() else ' ' for char in folded).split())


def connect_ro(path):
    path = Path(path).resolve()
    return sqlite3.connect(path.as_uri() + '?mode=ro', uri=True)


def table_columns(db, table):
    return [row[1] for row in db.execute(f'PRAGMA table_info({table})')]


def require_schema(db, table, required, nonempty=False):
    columns = table_columns(db, table)
    missing = [column for column in required if column not in columns]
    if missing:
        raise InputError(f'{table} missing required columns: {", ".join(missing)}')
    if nonempty and db.execute(f'SELECT COUNT(*) FROM {table}').fetchone()[0] == 0:
        raise InputError(f'{table} is empty')


def haversine(first, second):
    lat1 = math.radians(first[1])
    lat2 = math.radians(second[1])
    dlat = lat2 - lat1
    dlon = math.radians(second[0] - first[0])
    hav = (math.sin(dlat / 2) ** 2 +
           math.cos(lat1) * math.cos(lat2) * math.sin(dlon / 2) ** 2)
    return 2 * 6_371_000.0 * math.asin(math.sqrt(min(1.0, max(0.0, hav))))


def coordinates_close(first, second, tolerance_meters=ENDPOINT_TOLERANCE_METERS):
    return (isinstance(first, list) and isinstance(second, list)
            and len(first) == 2 and len(second) == 2
            and haversine(first, second) <= tolerance_meters)


def validate_coordinate(value, context, row_reject=False):
    def invalid(code, message):
        if row_reject:
            raise RowRejection(code, message)
        raise InputError(message)

    if not (isinstance(value, list) and len(value) == 2):
        invalid('invalid-coordinate', f'{context} must be [longitude,latitude]')
    lon, lat = value
    if not (finite_number(lon) and finite_number(lat)):
        invalid('invalid-coordinate', f'{context} coordinates must be finite numbers')
    if not (-180 <= lon <= 180 and -90 <= lat <= 90):
        invalid('coordinate-outside-wgs84', f'{context} must be WGS84 longitude/latitude')
    return [float(lon), float(lat)]


def validate_warning_entries(value, route_id, label='warnings'):
    if not isinstance(value, list):
        raise RowRejection('invalid-warnings', f'{route_id}: {label} must be an array')
    kinds = {'string' if isinstance(item, str) else 'object' if isinstance(item, dict) else 'invalid'
             for item in value}
    if 'invalid' in kinds:
        raise RowRejection('invalid-warnings', f'{route_id}: {label} entries must be code strings or objects')
    if len(kinds) > 1:
        raise RowRejection('invalid-warnings', f'{route_id}: {label} must not mix strings and objects')
    for item in value:
        if isinstance(item, str):
            if not item.strip():
                raise RowRejection('invalid-warnings', f'{route_id}: {label} contains an empty code')
        else:
            code = item.get('code') or item.get('type')
            if not isinstance(code, str) or not code.strip():
                raise RowRejection('invalid-warnings', f'{route_id}: warning object requires a stable code or type')
            if 'message' in item and not isinstance(item['message'], str):
                raise RowRejection('invalid-warnings', f'{route_id}: warning object message must be text')


def warning_code(item):
    if isinstance(item, str):
        return item
    if isinstance(item, dict):
        return item.get('code') or item.get('type')
    return None


def validate_production_warnings(value, route_id):
    validate_warning_entries(value, route_id, 'approval warnings')
    internal = sorted({warning_code(item) for item in value
                       if warning_code(item) in INTERNAL_REVIEW_WARNING_CODES})
    if internal:
        raise RowRejection(
            'internal-review-warning',
            f'{route_id}: internal draft-review warnings cannot be production warnings: {", ".join(internal)}')


def load_approvals(path):
    payload = read_json(path, 'approval input')
    require(isinstance(payload, dict), 'approval input root must be an object')
    require(set(payload) == {'schemaVersion', 'routes'},
            'approval input must contain exactly schemaVersion and routes')
    require(type(payload['schemaVersion']) is int and payload['schemaVersion'] == 1,
            'approval input schemaVersion must be 1')
    entries = payload['routes']
    require(isinstance(entries, list), 'approval input routes must be an array')

    approvals = {}
    order = []
    for index, entry in enumerate(entries):
        context = f'approval routes[{index}]'
        require(isinstance(entry, dict), f'{context} must be an object')
        require(set(entry) <= APPROVAL_ROUTE_KEYS,
                f'{context} has unsupported fields: {", ".join(sorted(set(entry) - APPROVAL_ROUTE_KEYS))}')
        route_id = entry.get('id')
        require(isinstance(route_id, str) and ROUTE_ID_RE.fullmatch(route_id),
                f'{context}.id must be a stable lowercase hyphenated route ID')
        require(route_id not in approvals, f'duplicate approval route ID {route_id}')
        decision = entry.get('decision')
        require(isinstance(decision, str) and decision.strip(),
                f'{route_id}: decision must be explicit nonblank text; use exactly "approved" to publish')

        route_revision = entry.get('routeRevision', 1)
        require(type(route_revision) is int and route_revision > 0,
                f'{route_id}: routeRevision must be a positive integer')
        candidate_fingerprint = entry.get('candidateFingerprint')
        if candidate_fingerprint is not None:
            require(isinstance(candidate_fingerprint, str) and re.fullmatch(r'[0-9a-fA-F]{64}', candidate_fingerprint),
                    f'{route_id}: candidateFingerprint must be a hexadecimal SHA-256 string')
            candidate_fingerprint = candidate_fingerprint.lower()
        warnings = entry.get('warnings', [])
        if decision == 'approved':
            # Warning shape errors are row-level publication rejections later;
            # structural type checking here keeps the approval document itself sane.
            require(isinstance(warnings, list), f'{route_id}: warnings must be an array')
        for pair in (('difficulty', 'difficultySource'), ('area', 'areaSource')):
            value, source = entry.get(pair[0]), entry.get(pair[1])
            require((value is None) == (source is None),
                    f'{route_id}: {pair[0]} and {pair[1]} must either both be present or both be omitted')
            if value is not None:
                require(isinstance(value, str) and value.strip() and isinstance(source, str) and source.strip(),
                        f'{route_id}: {pair[0]} source pair values must be nonblank text')
        for key in ('startName', 'endName'):
            if entry.get(key) is not None:
                require(isinstance(entry[key], str) and entry[key].strip(),
                        f'{route_id}: {key} must be nonblank text when present')
        updated_at = entry.get('updatedAt')
        if updated_at is not None:
            validate_timestamp(updated_at, f'{route_id} updatedAt')

        approvals[route_id] = {
            'id': route_id,
            'decision': decision,
            'routeRevision': route_revision,
            'candidateFingerprint': candidate_fingerprint,
            'warnings': warnings,
            'difficulty': entry.get('difficulty'),
            'difficultySource': entry.get('difficultySource'),
            'area': entry.get('area'),
            'areaSource': entry.get('areaSource'),
            'startName': entry.get('startName'),
            'endName': entry.get('endName'),
            'updatedAt': updated_at,
        }
        order.append(route_id)
    return {
        'path': Path(path).resolve(),
        'sha256': canonical_json_sha256(payload),
        'entries': approvals,
        'order': order,
    }


def load_draft_output(draft_dir):
    """Load the schema-v1 SQLite/review directory produced by build_tahoe_routes.py."""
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
            draft_pack = strict_json_loads(meta['pack'])
        except (TypeError, ValueError) as exc:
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
    exceptions = review.get('exceptions', [])
    require(isinstance(exceptions, list), 'draft review exceptions must be an array')
    return {
        'kind': 'schema-v1-sqlite',
        'directory': draft_dir,
        'database': draft_db,
        'sha256': sha256_file(draft_db),
        'review': review,
        'exceptions': exceptions,
        'pack': draft_pack,
        'rows': rows,
    }


def validate_draft_pack_metadata(pack, label):
    require(isinstance(pack, dict), f'{label} pack metadata must be an object')
    bounds = pack.get('effectiveBounds')
    require(isinstance(bounds, list) and len(bounds) == 4 and all(finite_number(value) for value in bounds),
            f'{label} pack effectiveBounds must be four finite numbers')
    west, south, east, north = map(float, bounds)
    require(west < east and south < north and -180 <= west <= 180 and -180 <= east <= 180
            and -90 <= south <= 90 and -90 <= north <= 90,
            f'{label} pack effectiveBounds are not valid WGS84 bounds')
    region = pack.get('region')
    require(isinstance(region, dict), f'{label} pack region metadata must be an object')
    for key in ('id', 'coverageRevision', 'graphRevision', 'elevationSourceRevision', 'elevationVerticalDatum'):
        require(isinstance(region.get(key), str) and region[key].strip(),
                f'{label} pack region {key} must be nonblank text')
    return {
        'effectiveBounds': [west, south, east, north],
        'region': dict(region),
    }


def load_draft_json(path):
    """Load a frozen text serialization of schema-v1 draft rows.

    This mode exists so contract fixtures and approval handoffs can be reviewed
    as text.  It is not a relaxation of approval requirements.
    """
    path = Path(path).resolve()
    payload = read_json(path, 'draft JSON input')
    require(isinstance(payload, dict), 'draft JSON root must be an object')
    require(set(payload) <= {'schemaVersion', 'pack', 'routes', 'exceptions'},
            'draft JSON contains unsupported top-level fields')
    require({'schemaVersion', 'pack', 'routes'} <= set(payload),
            'draft JSON requires schemaVersion, pack, and routes')
    require(type(payload['schemaVersion']) is int and payload['schemaVersion'] == 1,
            'draft JSON schemaVersion must be 1')
    pack = validate_draft_pack_metadata(payload['pack'], 'draft JSON')
    exceptions = payload.get('exceptions', [])
    require(isinstance(exceptions, list), 'draft JSON exceptions must be an array')
    raw_routes = payload['routes']
    require(isinstance(raw_routes, list), 'draft JSON routes must be an array')

    rows = {}
    for index, route in enumerate(raw_routes):
        context = f'draft JSON routes[{index}]'
        require(isinstance(route, dict), f'{context} must be an object')
        require(set(route) <= DRAFT_JSON_ROUTE_KEYS,
                f'{context} has unsupported fields: {", ".join(sorted(set(route) - DRAFT_JSON_ROUTE_KEYS))}')
        require(DRAFT_JSON_ROUTE_KEYS == set(route), f'{context} is missing required draft route fields')
        route_id = route['id']
        require(isinstance(route_id, str) and ROUTE_ID_RE.fullmatch(route_id),
                f'{context}.id must be a stable lowercase hyphenated route ID')
        require(route_id not in rows, f'duplicate draft route ID {route_id}')
        rows[route_id] = {
            'id': route_id,
            'name': route['name'],
            'tripType': route['tripType'],
            'status': route['status'],
            'distanceMeters': route['distanceMeters'],
            'gainMeters': route['gainMeters'],
            'lossMeters': route['lossMeters'],
            'geometryJson': compact_json(route['geometry']),
            'profileJson': compact_json(route['profile']),
            'recipeJson': compact_json(route['recipe']),
            'warningsJson': compact_json(route['warnings']),
        }
    return {
        'kind': 'schema-v1-json',
        'directory': path.parent,
        'database': path,
        'sha256': canonical_json_sha256(payload),
        'review': {'exceptions': exceptions, 'routes': []},
        'exceptions': exceptions,
        'pack': payload['pack'],
        'rows': rows,
    }


def inspect_pack(pack):
    """Inspect the real route-generation inputs for schema/revision/bounds evidence."""
    pack = Path(pack).resolve()
    if not pack.is_dir():
        raise InputError(f'pack directory does not exist: {pack}')
    paths = {name: pack / name for name in ('coverage.json', 'graph.sqlite', 'places.sqlite', 'elevation.sqlite')}
    for name, path in paths.items():
        if not path.is_file():
            raise InputError(f'missing required pack file: {name}')
    fingerprints = {name: sha256_file(path) for name, path in paths.items()}

    coverage = read_json(paths['coverage.json'], 'coverage.json')
    require(isinstance(coverage, dict), 'coverage.json root must be an object')
    require(coverage.get('schemaVersion') == 1, 'coverage.json schemaVersion must be 1')
    require(isinstance(coverage.get('regionID'), str) and coverage['regionID'].strip(),
            'coverage.json regionID must be nonblank text')
    bounds = coverage.get('bounds')
    require(isinstance(bounds, list) and len(bounds) == 4 and all(finite_number(value) for value in bounds),
            'coverage.json bounds must be four finite numbers')
    coverage_west, coverage_south, coverage_east, coverage_north = map(float, bounds)
    require(coverage_west < coverage_east and coverage_south < coverage_north,
            'coverage.json bounds are not a nonempty rectangle')

    with closing(connect_ro(paths['graph.sqlite'])) as db:
        require_schema(db, 'meta', ['key', 'value'], nonempty=True)
        require_schema(db, 'nodes', ['id', 'lonMicro', 'latMicro'], nonempty=True)
        require_schema(db, 'edges', ['id', 'a', 'b', 'flags', 'meters'], nonempty=True)
        graph_meta = {str(key): value for key, value in db.execute('SELECT key,value FROM meta')}
    for key in ('schemaVersion', 'west', 'south', 'east', 'north', 'revision'):
        if key not in graph_meta:
            raise InputError(f'graph meta missing {key}')
    require(str(graph_meta['schemaVersion']) == '1',
            f"unsupported graph schemaVersion {graph_meta['schemaVersion']!r}")
    try:
        graph_bounds = [float(graph_meta[key]) for key in ('west', 'south', 'east', 'north')]
    except (TypeError, ValueError) as exc:
        raise InputError('graph meta bounds must be finite numbers') from exc
    require(all(math.isfinite(value) for value in graph_bounds)
            and graph_bounds[0] < graph_bounds[2] and graph_bounds[1] < graph_bounds[3],
            'graph meta bounds are not a finite nonempty rectangle')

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
        require(row is not None, 'elevation grid id=1 is missing')
        west, north, dx, dy, columns, rows_count, encoding, horizontal_crs, vertical_datum, _nodata, source_revision = row
        require(encoding == 'int16-le', f'unsupported elevation grid encoding {encoding!r}')
        require(horizontal_crs == 'EPSG:4326', f'unsupported elevation grid CRS {horizontal_crs!r}')
        require(finite_number(dx) and finite_number(dy) and dx > 0 and dy > 0
                and type(columns) is int and type(rows_count) is int and columns > 0 and rows_count > 0,
                'elevation grid dimensions must be positive')

    dem_west = west + 0.5 * dx
    dem_east = west + (columns - 0.5) * dx
    dem_north = north - 0.5 * dy
    dem_south = north - (rows_count - 0.5) * dy
    effective = [
        max(coverage_west, graph_bounds[0], dem_west),
        max(coverage_south, graph_bounds[1], dem_south),
        min(coverage_east, graph_bounds[2], dem_east),
        min(coverage_north, graph_bounds[3], dem_north),
    ]
    require(effective[0] <= effective[2] and effective[1] <= effective[3],
            'coverage, graph, and elevation pixel-center bounds do not intersect')

    return {
        'effectiveBounds': effective,
        'region': {
            'id': coverage.get('regionID') or graph_meta.get('regionID'),
            'coverageRevision': coverage.get('revision'),
            'coverageSchemaVersion': coverage.get('schemaVersion'),
            'graphRegionID': graph_meta.get('regionID'),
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


def verify_draft_pack_consistency(draft, preflight):
    draft_sources = draft['pack'].get('sources')
    require(isinstance(draft_sources, dict), 'draft pack provenance is missing source fingerprints')
    for filename in ('coverage.json', 'graph.sqlite', 'places.sqlite', 'elevation.sqlite'):
        draft_source = draft_sources.get(filename) or {}
        current_source = preflight['sources'].get(filename) or {}
        require(draft_source.get('sha256') == current_source.get('sha256'),
                f'{filename} changed after draft generation; rebuild or re-review the draft candidates')
    draft_region = draft['pack'].get('region') or {}
    current_region = preflight['region']
    for key in ('graphRevision', 'elevationSourceRevision', 'elevationVerticalDatum'):
        require(draft_region.get(key) == current_region.get(key),
                f'draft/pack {key} mismatch: {draft_region.get(key)!r} vs {current_region.get(key)!r}')
    require(draft['pack'].get('effectiveBounds') == preflight['effectiveBounds'],
            'draft/pack effective bounds differ; rebuild or re-review the draft candidates')


def valid_artifact_filename(filename):
    return (isinstance(filename, str) and filename and filename == Path(filename).name
            and not filename.startswith('.') and '\\' not in filename)


def find_sibling_artifact(manifest, aliases, label, required=True):
    matches = [artifact for artifact in manifest.get('artifacts', [])
               if isinstance(artifact.get('id'), str)
               and artifact.get('id') != 'includedRoutes' and artifact.get('id') in aliases]
    if not matches:
        if required:
            raise InputError(f'pack manifest does not declare a sibling {label} artifact')
        return None
    ids = sorted({artifact.get('id') for artifact in matches})
    require(len(matches) == 1,
            f'pack manifest declares ambiguous sibling {label} artifacts: {", ".join(ids)}')
    artifact = matches[0]
    require(valid_artifact_filename(artifact.get('filename')),
            f'{label} artifact filename is invalid: {artifact.get("filename")!r}')
    require(isinstance(artifact.get('sha256'), str) and re.fullmatch(r'[0-9a-f]{64}', artifact['sha256']),
            f'{label} artifact sha256 must be lowercase hexadecimal SHA-256')
    require(type(artifact.get('bytes')) is int and artifact['bytes'] >= 0,
            f'{label} artifact bytes must be a non-negative integer')
    return artifact


def verify_sibling_file(pack_dir, artifact, label):
    path = Path(pack_dir).resolve() / artifact['filename']
    require(path.is_file(), f'{label} sibling artifact is missing: {path}')
    actual_sha = sha256_file(path)
    actual_bytes = path.stat().st_size
    require(actual_sha == artifact['sha256'],
            f'{label} dependency fingerprint mismatch: manifest {artifact["sha256"]}, actual file {actual_sha}')
    require(actual_bytes == artifact['bytes'],
            f'{label} dependency byte count mismatch: manifest {artifact["bytes"]}, actual file {actual_bytes}')
    return {'path': path, 'sha256': actual_sha, 'bytes': actual_bytes}


def load_pack_context(args, draft):
    pack_dir = Path(args.pack_dir).resolve()
    require(pack_dir.is_dir(), f'pack directory does not exist: {pack_dir}')
    manifest_path = Path(args.pack_manifest).resolve() if args.pack_manifest else pack_dir / 'manifest.json'
    require(manifest_path.is_file(), f'pack manifest does not exist: {manifest_path}')
    manifest = read_json(manifest_path, 'pack manifest')
    require(isinstance(manifest, dict), 'pack manifest root must be an object')
    require(manifest.get('schemaVersion') == 1, 'pack manifest schemaVersion must be 1')
    require(manifest.get('regionID') == args.region_id,
            f'pack manifest regionID {manifest.get("regionID")!r} does not match --region-id {args.region_id!r}')
    compatible_revision = manifest.get('revision')
    require(isinstance(compatible_revision, str) and compatible_revision.strip(),
            'pack manifest does not declare the immutable map revision')
    require(isinstance(manifest.get('artifacts'), list), 'pack manifest artifacts must be an array')
    for artifact_index, artifact in enumerate(manifest['artifacts']):
        require(isinstance(artifact, dict), f'pack manifest artifacts[{artifact_index}] must be an object')

    routing_artifact = find_sibling_artifact(manifest, {'routing', 'routingGraph'}, 'routing')
    elevation_artifact = find_sibling_artifact(manifest, {'terrain', 'elevation'}, 'elevation')
    cartography_artifact = find_sibling_artifact(manifest, {'cartography'}, 'cartography')
    routing_file = verify_sibling_file(pack_dir, routing_artifact, 'routing')
    elevation_file = verify_sibling_file(pack_dir, elevation_artifact, 'elevation')
    cartography_file = verify_sibling_file(pack_dir, cartography_artifact, 'cartography')

    if draft['kind'] == 'schema-v1-sqlite':
        preflight = inspect_pack(pack_dir)
        verify_draft_pack_consistency(draft, preflight)
        pack_region = preflight['region']['id']
        coverage_revision = preflight['region']['coverageRevision']
    else:
        pack_metadata = validate_draft_pack_metadata(draft['pack'], 'draft JSON')
        preflight = {
            'effectiveBounds': pack_metadata['effectiveBounds'],
            'region': pack_metadata['region'],
            'sources': {},
        }
        pack_region = pack_metadata['region']['id']
        coverage_revision = pack_metadata['region']['coverageRevision']
        sources = draft['pack'].get('sources')
        require(isinstance(sources, dict), 'draft JSON pack sources must identify routing and elevation input fingerprints')
        for key, actual in (('routing', routing_file['sha256']), ('elevation', elevation_file['sha256'])):
            source = sources.get(key)
            require(isinstance(source, dict) and source.get('sha256') == actual,
                    f'draft JSON {key} input fingerprint does not exactly match the sibling artifact')
    require(pack_region == args.region_id,
            f'pack region ID {pack_region!r} does not match --region-id {args.region_id!r}')
    require(coverage_revision == compatible_revision,
            f'coverage/draft revision {coverage_revision!r} does not match pack manifest revision {compatible_revision!r}')

    region = preflight['region']
    dependencies = {
        'routingRevision': region['graphRevision'],
        'routingSha256': routing_file['sha256'],
        'elevationSourceRevision': region['elevationSourceRevision'],
        'elevationSha256': elevation_file['sha256'],
        'profileAlgorithm': PROFILE_ALGORITHM,
        'profileSpacingMeters': PROFILE_SPACING_METERS,
        'verticalDatum': region['elevationVerticalDatum'],
    }
    # Keep legacy role keys only when they are unambiguous for the validator's
    # alias rules.  In particular, a pack with both terrain and terrainTiles
    # must rely on elevationSha256; a broad "terrain" key could resolve to the
    # raster terrainTiles sibling instead of elevation.sqlite.
    artifact_ids = {artifact.get('id') for artifact in manifest.get('artifacts', [])
                    if isinstance(artifact.get('id'), str)}
    if routing_artifact.get('id') == 'routing' and 'routingGraph' not in artifact_ids:
        dependencies['routing'] = routing_file['sha256']
    if elevation_artifact.get('id') == 'terrain' and 'terrainTiles' not in artifact_ids:
        dependencies['terrain'] = elevation_file['sha256']
    if cartography_file:
        dependencies['cartography'] = cartography_file['sha256']

    return {
        'directory': pack_dir,
        'manifestPath': manifest_path,
        'manifest': manifest,
        'compatibleMapRevision': compatible_revision,
        'preflight': preflight,
        'dependencies': dependencies,
        'routingArtifact': routing_artifact,
        'elevationArtifact': elevation_artifact,
        'cartographyArtifact': cartography_artifact,
    }


def parse_json_column(raw, route_id, label):
    row_require(isinstance(raw, str), 'invalid-draft-json', f'{route_id}: draft {label} must be JSON text')
    try:
        return strict_json_loads(raw)
    except ValueError as exc:
        raise RowRejection('invalid-draft-json', f'{route_id}: draft {label} is invalid JSON: {exc}')


def compact_profile(profile, route_id, vertical_datum):
    row_require(isinstance(profile, dict), 'invalid-profile', f'{route_id}: profile_json must decode to an object')
    for key in ('distanceMeters', 'gainMeters', 'lossMeters'):
        row_require(finite_number(profile.get(key)) and profile[key] >= 0,
                    'invalid-profile', f'{route_id}: profile {key} must be a non-negative finite number')
    row_require(profile.get('missingSamples', 0) == 0,
                'missing-elevation', f'{route_id}: profile has missing elevation samples')
    samples = profile.get('samples')
    row_require(isinstance(samples, list) and len(samples) >= 2,
                'invalid-profile', f'{route_id}: profile requires at least two samples')

    compact_samples = []
    previous_distance = None
    previous_coordinates = None
    for index, sample in enumerate(samples):
        context = f'{route_id} profile sample {index + 1}'
        row_require(isinstance(sample, dict), 'invalid-profile', f'{context} must be an object')
        distance = sample.get('distanceMeters')
        elevation = sample.get('elevationMeters')
        row_require(finite_number(distance) and distance >= 0,
                    'invalid-profile', f'{context} distanceMeters is invalid')
        row_require(finite_number(elevation), 'invalid-profile', f'{context} elevationMeters is missing or invalid')
        if previous_distance is not None:
            row_require(distance >= previous_distance, 'profile-distances-decrease',
                        f'{route_id}: profile sample distances decrease')
            if distance == previous_distance:
                coordinate = validate_coordinate(sample.get('coordinates'), context, row_reject=True)
                row_require(coordinates_close(coordinate, previous_coordinates),
                            'invalid-profile', f'{route_id}: equal-distance profile samples are not duplicates')
        coordinate = validate_coordinate(sample.get('coordinates'), context, row_reject=True)
        compact_samples.append({
            'distanceMeters': float(distance),
            'elevationMeters': float(elevation),
            'coordinates': coordinate,
        })
        previous_distance = distance
        previous_coordinates = coordinate

    row_require(abs(compact_samples[-1]['distanceMeters'] - profile['distanceMeters']) <= PROFILE_TOTAL_TOLERANCE_METERS,
                'profile-total-mismatch', f'{route_id}: final profile sample distance does not match profile distanceMeters')
    output = {
        'version': PROFILE_VERSION,
        'algorithm': PROFILE_ALGORITHM,
        'spacingMeters': PROFILE_SPACING_METERS,
        'verticalDatum': vertical_datum,
        'distanceMeters': float(profile['distanceMeters']),
        'gainMeters': float(profile['gainMeters']),
        'lossMeters': float(profile['lossMeters']),
        'samples': compact_samples,
    }
    for key in ('minElevationMeters', 'maxElevationMeters'):
        if finite_number(profile.get(key)):
            output[key] = float(profile[key])
    return output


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
        'profile': candidate['inputProfile'],
        'recipe': candidate['recipe'],
        'warnings': candidate['draftWarnings'],
    }
    return canonical_json_sha256(payload)


def nonempty_bounds(geometry, route_id):
    west = min(coordinate[0] for coordinate in geometry)
    south = min(coordinate[1] for coordinate in geometry)
    east = max(coordinate[0] for coordinate in geometry)
    north = max(coordinate[1] for coordinate in geometry)
    if west == east:
        west -= DEGENERATE_BOUNDS_PADDING_DEGREES
        east += DEGENERATE_BOUNDS_PADDING_DEGREES
    if south == north:
        south -= DEGENERATE_BOUNDS_PADDING_DEGREES
        north += DEGENERATE_BOUNDS_PADDING_DEGREES
    west = max(-180.0, west)
    south = max(-90.0, south)
    east = min(180.0, east)
    north = min(90.0, north)
    row_require(west < east and south < north, 'invalid-bounds',
                f'{route_id}: geometry cannot form nonempty WGS84 bounds')
    return west, south, east, north


_VALIDATOR_GEOMETRY_HELPERS = None


def validator_geometry_helpers():
    """Load the authoritative validator's pure geometry helpers without running its CLI."""
    global _VALIDATOR_GEOMETRY_HELPERS
    if _VALIDATOR_GEOMETRY_HELPERS is None:
        spec = importlib.util.spec_from_file_location('route_catalog_validator', VALIDATOR)
        require(spec is not None and spec.loader is not None, f'could not load route catalog validator: {VALIDATOR}')
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        _VALIDATOR_GEOMETRY_HELPERS = module
    return _VALIDATOR_GEOMETRY_HELPERS


def transform_candidate(raw, approval, draft, pack_context, generated_at):
    route_id = raw['id']
    row_require(isinstance(raw['name'], str) and raw['name'].strip(),
                'invalid-name', f'{route_id}: draft route name is blank')
    row_require(raw['status'] in ALLOWED_CANDIDATE_STATUSES,
                'unapproved-draft-status', f'{route_id}: draft status {raw["status"]!r} is not publishable candidate input')
    row_require(raw['tripType'] in TRIP_TYPES,
                'invalid-trip-type', f'{route_id}: unsupported trip type {raw["tripType"]!r}')

    recipe = parse_json_column(raw['recipeJson'], route_id, 'recipe_json')
    row_require(isinstance(recipe, dict), 'invalid-recipe', f'{route_id}: recipe_json must decode to an object')
    allowed_recipe_fields = {'id', 'name', 'tripType', 'anchors', 'reference', 'notes'}
    row_require(set(recipe) <= allowed_recipe_fields, 'invalid-recipe',
                f'{route_id}: recipe has unsupported fields {sorted(set(recipe) - allowed_recipe_fields)}')
    row_require({'id', 'name', 'tripType', 'anchors', 'reference'} <= set(recipe), 'invalid-recipe',
                f'{route_id}: recipe is missing required v1 fields')
    if 'notes' in recipe:
        row_require(isinstance(recipe['notes'], str), 'invalid-recipe', f'{route_id}: recipe notes must be text')
    row_require(recipe.get('id') == route_id, 'recipe-mismatch', f'{route_id}: recipe ID does not match the draft row')
    row_require(recipe.get('name') == raw['name'], 'recipe-mismatch', f'{route_id}: recipe name does not match the draft row')
    row_require(recipe.get('tripType') == raw['tripType'], 'recipe-mismatch',
                f'{route_id}: recipe tripType does not match the draft row')
    reference = recipe.get('reference')
    row_require(isinstance(reference, dict), 'missing-source-reference', f'{route_id}: recipe reference must be an object')
    allowed_reference_fields = {'url', 'basis', 'distanceMeters'}
    row_require(set(reference) <= allowed_reference_fields, 'invalid-source-reference',
                f'{route_id}: recipe reference has unsupported fields {sorted(set(reference) - allowed_reference_fields)}')
    row_require({'url', 'basis'} <= set(reference), 'missing-source-reference',
                f'{route_id}: recipe reference requires url and basis')
    row_require(isinstance(reference.get('url'), str) and reference['url'].strip(),
                'missing-source-reference', f'{route_id}: recipe reference URL is missing')
    parsed_reference_url = urlparse(reference['url'])
    row_require(parsed_reference_url.scheme in ('http', 'https') and bool(parsed_reference_url.netloc),
                'invalid-source-reference', f'{route_id}: recipe reference URL must be an http(s) URL')
    row_require(isinstance(reference.get('basis'), str) and reference['basis'].strip(),
                'missing-source-reference', f'{route_id}: recipe reference basis is missing')
    source_reference = {'url': reference['url'], 'basis': reference['basis']}
    if 'distanceMeters' in reference:
        row_require(finite_number(reference['distanceMeters']) and reference['distanceMeters'] > 0,
                    'invalid-source-reference', f'{route_id}: reference distanceMeters must be positive and finite')
        source_reference['distanceMeters'] = float(reference['distanceMeters'])

    draft_geometry = parse_json_column(raw['geometryJson'], route_id, 'geometry_json')
    row_require(isinstance(draft_geometry, list) and len(draft_geometry) >= 2,
                'invalid-geometry', f'{route_id}: geometry_json must contain at least two coordinates')
    geometry = [validate_coordinate(value, f'{route_id} geometry coordinate', row_reject=True)
                for value in draft_geometry]
    effective_bounds = pack_context['preflight']['effectiveBounds']
    for coordinate in geometry:
        lon, lat = coordinate
        row_require(effective_bounds[0] <= lon <= effective_bounds[2]
                    and effective_bounds[1] <= lat <= effective_bounds[3],
                    'geometry-outside-effective-bounds',
                    f'{route_id}: geometry coordinate {coordinate!r} is outside the effective dependency bounds')

    input_profile = parse_json_column(raw['profileJson'], route_id, 'profile_json')
    profile = compact_profile(input_profile, route_id, pack_context['preflight']['region']['elevationVerticalDatum'])
    row_require(coordinates_close(profile['samples'][0]['coordinates'], geometry[0]),
                'profile-endpoint-mismatch', f'{route_id}: first profile sample does not match geometry start')
    row_require(coordinates_close(profile['samples'][-1]['coordinates'], geometry[-1]),
                'profile-endpoint-mismatch', f'{route_id}: final profile sample does not match geometry end')

    draft_warnings = parse_json_column(raw['warningsJson'], route_id, 'warnings_json')
    validate_warning_entries(draft_warnings, route_id, 'draft warnings_json')

    for key in ('distanceMeters', 'gainMeters', 'lossMeters'):
        row_require(finite_number(raw[key]) and raw[key] >= 0,
                    'invalid-metrics', f'{route_id}: draft {key} must be a non-negative finite number')
    row_require(raw['distanceMeters'] > 0, 'invalid-metrics', f'{route_id}: distance must be positive')
    for key in ('distanceMeters', 'gainMeters', 'lossMeters'):
        row_require(abs(float(raw[key]) - profile[key]) <= PROFILE_TOTAL_TOLERANCE_METERS,
                    'profile-total-mismatch', f'{route_id}: route row {key} does not match the profile total')

    first = geometry[0]
    last = geometry[-1]
    endpoints_close = coordinates_close(first, last)
    if raw['tripType'] in ('out-and-back', 'loop'):
        row_require(endpoints_close, 'trip-endpoint-mismatch', f'{route_id}: {raw["tripType"]} geometry is not closed')
    else:
        row_require(not endpoints_close, 'trip-endpoint-mismatch',
                    f'{route_id}: point-to-point geometry endpoints are identical')
    if raw['tripType'] == 'out-and-back':
        row_require(len(geometry) >= 3, 'invalid-geometry',
                    f'{route_id}: out-and-back geometry has no interior turnaround')
        helpers = validator_geometry_helpers()
        projected = helpers.project_coordinates(geometry)
        cumulative = helpers.polyline_cumulative(projected)
        turnaround = helpers.interpolate_polyline(projected, cumulative, cumulative[-1] / 2)
        row_require(math.hypot(turnaround[0] - projected[0][0], turnaround[1] - projected[0][1]) > ENDPOINT_TOLERANCE_METERS,
                    'invalid-geometry', f'{route_id}: out-and-back reversal lacks a distinct interior turnaround')
        if not helpers.vertex_mirror_close(geometry, ENDPOINT_TOLERANCE_METERS):
            overlap_error = helpers.reversed_overlap_error(geometry, ENDPOINT_TOLERANCE_METERS)
            row_require(overlap_error is None, 'out-and-back-retrace-mismatch',
                        f'{route_id}: out-and-back return does not retrace the outbound corridor: {overlap_error}')

    anchors = recipe.get('anchors')
    first_label = None
    last_label = None
    if anchors is not None:
        row_require(isinstance(anchors, list) and len(anchors) >= 2,
                    'invalid-recipe', f'{route_id}: recipe anchors must contain at least two entries')
        if raw['tripType'] == 'loop':
            row_require(len(anchors) >= 4, 'invalid-recipe',
                        f'{route_id}: loop recipe anchors must contain at least four entries')
        clean_anchor_coordinates = []
        for anchor_index, anchor in enumerate(anchors):
            context = f'{route_id} anchors[{anchor_index}]'
            row_require(isinstance(anchor, dict) and set(anchor) == {'label', 'coordinates', 'evidence'},
                        'invalid-recipe', f'{context} must contain exactly label, coordinates, evidence')
            row_require(isinstance(anchor['label'], str) and anchor['label'].strip(),
                        'invalid-recipe', f'{context} label must be nonblank text')
            row_require(isinstance(anchor['evidence'], str) and anchor['evidence'].strip(),
                        'invalid-recipe', f'{context} evidence must be nonblank text')
            clean_anchor_coordinates.append(validate_coordinate(anchor['coordinates'], context, row_reject=True))
        anchor_endpoints_close = clean_anchor_coordinates[0] == clean_anchor_coordinates[-1]
        if raw['tripType'] == 'loop':
            row_require(anchor_endpoints_close, 'invalid-recipe',
                        f'{route_id}: loop recipe anchors are not closed')
        else:
            # Out-and-back and point-to-point recipes describe the outbound
            # itinerary; only the generated out-and-back geometry is closed.
            row_require(not anchor_endpoints_close, 'invalid-recipe',
                        f'{route_id}: {raw["tripType"]} recipe anchors are closed')
        first_label = anchors[0]['label']
        last_label = anchors[-1]['label']
    start_name = approval['startName'] if approval['startName'] is not None else first_label
    end_name = approval['endName'] if approval['endName'] is not None else last_label

    candidate = dict(raw)
    candidate['geometry'] = geometry
    candidate['inputProfile'] = input_profile
    candidate['recipe'] = recipe
    candidate['draftWarnings'] = draft_warnings
    fingerprint = candidate_fingerprint(candidate)
    expected_fingerprint = approval.get('candidateFingerprint')
    if expected_fingerprint:
        row_require(expected_fingerprint == fingerprint, 'candidate-fingerprint-mismatch',
                    f'{route_id}: approval fingerprint {expected_fingerprint} does not match candidate {fingerprint}')

    production_warnings = approval['warnings']
    validate_production_warnings(production_warnings, route_id)

    west, south, east, north = nonempty_bounds(geometry, route_id)
    normalized = normalize_place(raw['name'])
    row_require(normalized, 'invalid-name', f'{route_id}: normalized route name is empty')
    updated_at = approval['updatedAt'] or generated_at
    validate_row_timestamp(updated_at, route_id, 'updatedAt')

    provenance = {
        'source': {
            'reference': source_reference,
            'draftSchemaVersion': 1,
        },
        'generation': {
            'producer': PRODUCER,
            'producerVersion': PRODUCER_VERSION,
            'draftInputSha256': draft['sha256'],
            'approvalInputSha256': pack_context['approvalInputSha256'],
            'candidateFingerprint': fingerprint,
            'profileAlgorithm': PROFILE_ALGORITHM,
            'profileSpacingMeters': PROFILE_SPACING_METERS,
            'verticalDatum': pack_context['preflight']['region']['elevationVerticalDatum'],
        },
        'approval': {
            'decision': 'approved',
            'routeRevision': approval['routeRevision'],
        },
    }
    return {
        'id': route_id,
        'name': raw['name'],
        'normalizedName': normalized,
        'tripType': raw['tripType'],
        'distanceMeters': float(raw['distanceMeters']),
        'gainMeters': float(raw['gainMeters']),
        'lossMeters': float(raw['lossMeters']),
        'difficulty': approval['difficulty'],
        'difficultySource': approval['difficultySource'],
        'area': approval['area'],
        'areaSource': approval['areaSource'],
        'bounds': (west, south, east, north),
        'startName': start_name,
        'endName': end_name,
        'start': first,
        'end': last,
        'routeRevision': approval['routeRevision'],
        'updatedAt': updated_at,
        'geometry': geometry,
        'profile': profile,
        'warnings': production_warnings,
        'provenance': provenance,
    }


def compressed_json(value):
    return zlib.compress(compact_json(value).encode('utf-8'), 9)


def write_production_database(path, routes, meta):
    with closing(sqlite3.connect(path)) as db:
        db.execute('PRAGMA foreign_keys=ON')
        db.execute('PRAGMA page_size=4096')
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
                'INSERT INTO routes('
                'id,name,normalized_name,trip_type,status,distance_m,gain_m,loss_m,'
                'difficulty,difficulty_source,area,area_source,west,south,east,north,'
                'start_name,end_name,start_lon,start_lat,end_lon,end_lat,route_revision,updated_at'
                ') VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
                (
                    route['id'], route['name'], route['normalizedName'], route['tripType'], 'published',
                    route['distanceMeters'], route['gainMeters'], route['lossMeters'],
                    route['difficulty'], route['difficultySource'], route['area'], route['areaSource'],
                    west, south, east, north,
                    route['startName'], route['endName'],
                    route['start'][0], route['start'][1], route['end'][0], route['end'][1],
                    route['routeRevision'], route['updatedAt'],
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
        quick_check = [row[0] for row in db.execute('PRAGMA quick_check')]
        require(quick_check == ['ok'], f'production SQLite quick_check failed: {quick_check}')


def validation_manifest(base_manifest, artifact, region_id, compatible_revision):
    manifest = json.loads(json.dumps(base_manifest))
    siblings = [item for item in manifest.get('artifacts', []) if item.get('id') != 'includedRoutes']
    manifest['artifacts'] = [artifact] + siblings
    manifest['schemaVersion'] = 1
    manifest['regionID'] = region_id
    manifest['revision'] = compatible_revision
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


def prepare_publication(args):
    require(isinstance(args.region_id, str) and args.region_id.strip(), '--region-id must be nonblank')
    require(isinstance(args.catalog_revision, str) and args.catalog_revision.strip(),
            '--catalog-revision must be nonblank')
    require(isinstance(args.license, str) and args.license.strip(), '--license must be nonblank')
    require(isinstance(args.attribution, str) and args.attribution.strip(), '--attribution must be nonblank')
    validate_timestamp(args.generated_at, '--generated-at')

    if bool(args.draft_output) == bool(args.draft_json):
        raise InputError('exactly one of --draft-output or --draft-json is required')
    draft = load_draft_output(args.draft_output) if args.draft_output else load_draft_json(args.draft_json)
    approvals = load_approvals(args.approvals)
    pack_context = load_pack_context(args, draft)
    pack_context['approvalInputSha256'] = approvals['sha256']

    exception_ids = {item.get('routeId') for item in draft['exceptions'] if isinstance(item, dict)}
    rejected = []
    routes = []
    approved_count = 0
    for route_id in sorted(approvals['order']):
        approval = approvals['entries'][route_id]
        if approval['decision'] != 'approved':
            rejected.append({
                'routeId': route_id,
                'decision': approval['decision'],
                'code': 'not-approved',
                'message': 'row does not carry the exact explicit decision "approved"',
                'blocksPublication': False,
            })
            continue
        approved_count += 1
        rejection = None
        if route_id not in draft['rows']:
            rejection = RowRejection('missing-draft-candidate', f'{route_id}: approved row is missing from draft candidates')
        elif route_id in exception_ids:
            rejection = RowRejection('draft-exception', f'{route_id}: draft generation recorded an exception for this row')
        if rejection is None:
            try:
                routes.append(transform_candidate(draft['rows'][route_id], approval, draft,
                                                  pack_context, args.generated_at))
            except RowRejection as exc:
                rejection = exc
        if rejection is not None:
            rejected.append({
                'routeId': route_id,
                'decision': approval['decision'],
                'code': rejection.code,
                'message': rejection.message,
                'blocksPublication': True,
            })

    unselected = sorted(set(draft['rows']) - set(approvals['order']))
    report = {
        'schemaVersion': 1,
        'dryRun': bool(args.dry_run),
        'generatedAt': args.generated_at,
        'producer': PRODUCER,
        'producerVersion': PRODUCER_VERSION,
        'regionID': args.region_id,
        'catalogRevision': args.catalog_revision,
        'compatibleMapRevision': pack_context['compatibleMapRevision'],
        'catalogSchemaVersion': 2,
        'inputRowCount': len(approvals['order']),
        'approvedCount': approved_count,
        'publishableCount': len(routes),
        'rejectedCount': len(rejected),
        'rejectedRows': rejected,
        'unselectedCandidateCount': len(unselected),
        'unselectedCandidateIds': unselected,
        'draftCandidateCount': len(draft['rows']),
        'draftExceptionCount': len(draft['exceptions']),
        'dependencies': pack_context['dependencies'],
        'inputs': {
            'draftKind': draft['kind'],
            'draftSha256': draft['sha256'],
            'approvalsSha256': approvals['sha256'],
            'packManifestSha256': sha256_file(pack_context['manifestPath']),
        },
        'commands': {
            'publish': shlex.join(sys.argv),
            'validate': shlex.join([
                sys.executable, 'scripts/validate-route-catalog.py', '--manifest',
                'validation-manifest.json', '--pack-dir', '.',
            ]),
        },
    }
    return draft, approvals, pack_context, routes, rejected, report


def publish(args):
    output = validate_output_path(args.output, args.pack_dir) if not args.dry_run else None
    draft, _approvals, pack_context, routes, rejected, report = prepare_publication(args)
    blocking = [item for item in rejected if item['blocksPublication']]
    if blocking:
        if args.dry_run:
            report['status'] = 'rejected'
            return report, 1
        ids = ', '.join(item['routeId'] for item in blocking)
        raise InputError(f'approved rows failed publication validation ({ids}); run with --dry-run for the row report')
    if args.dry_run:
        if not routes:
            report['status'] = 'rejected'
            return report, 1
        report['status'] = 'validated'
        return report, 0
    require(routes, 'approval input did not select any publishable approved candidates')
    report['status'] = 'published'

    temporary = Path(tempfile.mkdtemp(prefix=output.name + '.tmp-', dir=output.parent))
    try:
        database_path = temporary / 'routes.sqlite'
        meta = {
            'regionID': args.region_id,
            'catalogRevision': args.catalog_revision,
            'compatibleMapRevision': pack_context['compatibleMapRevision'],
            'generatedAt': args.generated_at,
            'license': args.license,
            'attribution': args.attribution,
            'dependencies': pack_context['dependencies'],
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
            'dependencies': pack_context['dependencies'],
            'routeCount': len(routes),
        }
        write_json(temporary / 'included-routes-artifact.json', artifact)
        write_json(temporary / 'validation-manifest.json',
                   validation_manifest(pack_context['manifest'], artifact,
                                       args.region_id, pack_context['compatibleMapRevision']))
        validation = validate_output_directory(temporary)
        report.update({
            'rows': len(routes),
            'output': {
                'filename': 'routes.sqlite',
                'bytes': artifact['bytes'],
                'sha256': artifact['sha256'],
            },
            'artifact': artifact,
            'validation': validation,
        })
        write_json(temporary / 'publish-report.json', report)
        os.replace(temporary, output)
    except Exception:
        shutil.rmtree(temporary, ignore_errors=True)
        raise
    return json.loads((output / 'publish-report.json').read_text(encoding='utf-8')), 0


def parser():
    result = argparse.ArgumentParser(description=__doc__)
    draft = result.add_mutually_exclusive_group(required=True)
    draft.add_argument('--draft-output', type=Path,
                       help='schema-v1 draft builder output directory containing routes.sqlite and review.json')
    draft.add_argument('--draft-json', type=Path,
                       help='frozen schema-v1 draft JSON serialization (intended for text fixtures/handoffs)')
    result.add_argument('--pack-dir', type=Path, required=True,
                        help='package directory containing sibling dependency artifacts; read only')
    result.add_argument('--pack-manifest', type=Path,
                        help='base package manifest (default: <pack-dir>/manifest.json); includedRoutes entries are replaced')
    result.add_argument('--region-id', required=True, help='exact region ID owning the catalog')
    result.add_argument('--catalog-revision', required=True, help='immutable route catalog revision string')
    result.add_argument('--generated-at', required=True,
                        help='fixed RFC3339 UTC timestamp; required so output is reproducible')
    result.add_argument('--approvals', type=Path, required=True,
                        help='schema-v1 approval JSON with explicit per-row decision fields')
    result.add_argument('--license', required=True, help='route catalog license string')
    result.add_argument('--attribution', required=True, help='route catalog attribution string')
    result.add_argument('--output', type=Path, required=True,
                        help='new output directory; must not already exist for publication and is not written by --dry-run')
    result.add_argument('--dry-run', action='store_true',
                        help='validate and print the row report without writing the output directory')
    return result


def main(argv=None):
    args = parser().parse_args(argv)
    try:
        report, exit_code = publish(args)
    except (InputError, sqlite3.Error, OSError) as exc:
        print(f'error: {exc}', file=sys.stderr)
        return 2
    if args.dry_run:
        print(json.dumps(report, indent=2, ensure_ascii=False, sort_keys=True, allow_nan=False))
    else:
        print(json.dumps({
            'output': str(Path(args.output).expanduser().resolve()),
            'rows': report['rows'],
            'approvedCount': report['approvedCount'],
            'publishableCount': report['publishableCount'],
            'rejectedCount': report['rejectedCount'],
            'catalogRevision': report['catalogRevision'],
            'compatibleMapRevision': report['compatibleMapRevision'],
            'sha256': report['output']['sha256'],
            'bytes': report['output']['bytes'],
            'valid': report['validation']['valid'],
        }, indent=2, ensure_ascii=False, sort_keys=True, allow_nan=False))
    return exit_code


if __name__ == '__main__':
    raise SystemExit(main())
