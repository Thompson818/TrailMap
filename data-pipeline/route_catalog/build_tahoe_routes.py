#!/usr/bin/env python3
"""Build synthetic-review Tahoe route candidates from a bundled compact pack.

Outputs are deterministic draft candidates for review only; they are not an
approved public route catalog and this tool never mutates the source pack.
"""
from __future__ import annotations

import argparse
import functools
from contextlib import closing
import hashlib
import json
import math
import re
import sqlite3
import struct
import sys
import unicodedata
import zlib
from pathlib import Path
from urllib.parse import urlparse

from router import NoPathError, TrailNetwork, line_length
from terrain import profile_line

ROOT = Path(__file__).resolve().parents[2]
DEFAULT_PACK = ROOT / 'TrailMap/TahoeDevelopment'
SNAP_METERS = 50.0
BLOCK_SIZE = 256
BLOCK_BYTES = BLOCK_SIZE * BLOCK_SIZE * 2
ROUTE_ID_RE = re.compile(r'^[a-z0-9]+(?:-[a-z0-9]+)*$')
TRIP_TYPES = {'out-and-back', 'loop', 'point-to-point'}
FLAG_ONEWAY = {1: 'yes', 2: '-1', 3: 'no'}


class InputError(ValueError):
    pass


class RouteFailure(ValueError):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code
        self.message = message


class ElevationDataError(ValueError):
    pass


def connect_ro(path):
    path = Path(path).resolve()
    return sqlite3.connect(path.resolve().as_uri() + '?mode=ro', uri=True)


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, 'rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def normalize_place(name):
    folded = unicodedata.normalize('NFKD', name)
    folded = ''.join(char for char in folded if not unicodedata.combining(char))
    return ' '.join(''.join(char.lower() if char.isalnum() else ' ' for char in folded).split())


def compact_json(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(',', ':'), allow_nan=False)


def write_json(path, value):
    path.write_text(json.dumps(value, indent=2, ensure_ascii=False, sort_keys=True, allow_nan=False) + '\n')


def finite_number(value):
    return type(value) in (int, float) and math.isfinite(value)


def require(condition, message):
    if not condition:
        raise InputError(message)


def table_columns(db, table):
    return [row[1] for row in db.execute(f'PRAGMA table_info({table})')]


def require_schema(db, table, required, report, nonempty=False):
    columns = table_columns(db, table)
    missing = [column for column in required if column not in columns]
    if missing:
        raise InputError(f'{table} missing required columns: {", ".join(missing)}')
    rows = db.execute(f'SELECT COUNT(*) FROM {table}').fetchone()[0]
    if nonempty and rows == 0:
        raise InputError(f'{table} is empty')
    report[table] = {'columns': columns, 'rows': rows, 'nonempty': rows > 0}


def decode_block(data, encoding, block_x, block_y):
    if type(data) is not bytes:
        raise ElevationDataError(f'corrupt elevation block {block_x},{block_y}: data is missing or not a blob')
    if encoding in (None, 'none'):
        raw = data
    elif encoding == 'deflate':
        try:
            raw = zlib.decompress(data, -15)
        except zlib.error as exc:
            raise ElevationDataError(f'corrupt deflate elevation block {block_x},{block_y}: {exc}') from exc
    elif encoding == 'zlib':
        try:
            raw = zlib.decompress(data)
        except zlib.error as exc:
            raise ElevationDataError(f'corrupt zlib elevation block {block_x},{block_y}: {exc}') from exc
    else:
        raise ElevationDataError(f'unsupported elevation block encoding {encoding!r} at {block_x},{block_y}')
    if len(raw) != BLOCK_BYTES:
        raise ElevationDataError(
            f'corrupt elevation block {block_x},{block_y}: decoded length {len(raw)} != {BLOCK_BYTES}')
    return raw


class SQLiteElevationSampler:
    def __init__(self, db):
        row = db.execute(
            'SELECT west,north,stepLon,stepLat,columns,rows,encoding,horizontalCRS,verticalDatum,noData,sourceRevision '
            'FROM grid WHERE id=1').fetchone()
        if row is None:
            raise ElevationDataError('elevation grid id=1 is missing')
        (self.west, self.north, self.dx, self.dy, self.columns, self.rows,
         self.encoding, self.horizontal_crs, self.vertical_datum, self.nodata,
         self.source_revision) = row
        if self.encoding != 'int16-le':
            raise ElevationDataError(f'unsupported elevation grid encoding {self.encoding!r}')
        if self.horizontal_crs != 'EPSG:4326':
            raise ElevationDataError(f'unsupported elevation grid CRS {self.horizontal_crs!r}')
        if not (finite_number(self.west) and finite_number(self.north) and
                finite_number(self.dx) and finite_number(self.dy) and
                self.dx > 0 and self.dy > 0 and self.columns > 0 and self.rows > 0):
            raise ElevationDataError('elevation grid has invalid dimensions or origin')
        self.db = db

        @functools.lru_cache(maxsize=24)
        def cached_block(block_x, block_y):
            row = self.db.execute(
                'SELECT data,encoding FROM blocks WHERE gridID=1 AND blockX=? AND blockY=?',
                (block_x, block_y)).fetchone()
            if row is None:
                return None
            return decode_block(row[0], row[1], block_x, block_y)

        self._block = cached_block

    def pixel_value(self, column, row):
        data = self._block(column // BLOCK_SIZE, row // BLOCK_SIZE)
        if data is None:
            return None
        return struct.unpack_from('<h', data, 2 * ((row % BLOCK_SIZE) * BLOCK_SIZE + column % BLOCK_SIZE))[0]

    def height_at(self, coordinate):
        lon, lat = coordinate
        x = (lon - self.west) / self.dx - 0.5
        y = (self.north - lat) / self.dy - 0.5
        if x < 0 or x >= self.columns or y < 0 or y >= self.rows:
            return None
        column = math.floor(x)
        row = math.floor(y)
        u = x - column
        v = y - row
        result = 0.0
        for cx, cy, weight in (
                (column, row, (1 - u) * (1 - v)),
                (column + 1, row, u * (1 - v)),
                (column, row + 1, (1 - u) * v),
                (column + 1, row + 1, u * v)):
            if weight <= 1e-10:
                continue
            if not 0 <= cx < self.columns or not 0 <= cy < self.rows:
                return None
            value = self.pixel_value(cx, cy)
            if value is None or value == self.nodata:
                return None
            result += value * weight
        return result


def coverage_footprint(coverage):
    """Return (prepared usable footprint geometry, report) from coverage.json."""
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


def public_preflight_report(preflight):
    """Remove in-memory geometry/objects before JSON output or draft provenance."""
    if isinstance(preflight, dict):
        return {key: public_preflight_report(value) for key, value in preflight.items()
                if not key.startswith('_')}
    if isinstance(preflight, list):
        return [public_preflight_report(value) for value in preflight]
    return preflight


def inspect_pack(pack):
    pack = Path(pack).resolve()
    if not pack.is_dir():
        raise InputError(f'pack directory does not exist: {pack}')
    paths = {name: pack / name for name in ('coverage.json', 'graph.sqlite', 'places.sqlite', 'elevation.sqlite')}
    for name, path in paths.items():
        if not path.is_file():
            raise InputError(f'missing required pack file: {name}')
    fingerprints = {name: sha256_file(path) for name, path in paths.items()}

    try:
        coverage = json.loads(paths['coverage.json'].read_text())
    except (OSError, ValueError) as exc:
        raise InputError(f'invalid coverage.json: {exc}') from exc
    if not isinstance(coverage, dict):
        raise InputError('coverage.json root must be an object')
    bounds = coverage.get('bounds')
    if not (isinstance(bounds, list) and len(bounds) == 4 and all(finite_number(value) for value in bounds)):
        raise InputError('coverage.json bounds must be four finite numbers')
    coverage_west, coverage_south, coverage_east, coverage_north = map(float, bounds)
    if not (coverage_west < coverage_east and coverage_south < coverage_north):
        raise InputError('coverage.json bounds are not a nonempty rectangle')

    graph_report = {}
    with closing(connect_ro(paths['graph.sqlite'])) as db:
        require_schema(db, 'meta', ['key', 'value'], graph_report, nonempty=True)
        require_schema(db, 'nodes', ['id', 'lonMicro', 'latMicro'], graph_report, nonempty=True)
        require_schema(db, 'edges', ['id', 'a', 'b', 'flags', 'meters'], graph_report, nonempty=True)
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

    places_report = {}
    with closing(connect_ro(paths['places.sqlite'])) as db:
        require_schema(db, 'meta', ['key', 'value'], places_report, nonempty=True)
        require_schema(db, 'places', ['name', 'normalized', 'lon', 'lat'], places_report, nonempty=True)
        places_meta = {str(key): value for key, value in db.execute('SELECT key,value FROM meta')}

    elevation_report = {}
    with closing(connect_ro(paths['elevation.sqlite'])) as db:
        require_schema(db, 'grid', ['id', 'west', 'north', 'stepLon', 'stepLat', 'columns', 'rows',
                                    'encoding', 'horizontalCRS', 'verticalDatum', 'noData', 'sourceRevision'],
                       elevation_report, nonempty=True)
        require_schema(db, 'blocks', ['gridID', 'blockX', 'blockY', 'encoding', 'data'], elevation_report, nonempty=True)
        row = db.execute(
            'SELECT west,north,stepLon,stepLat,columns,rows,encoding,horizontalCRS,verticalDatum,noData,sourceRevision '
            'FROM grid WHERE id=1').fetchone()
        if row is None:
            raise InputError('elevation grid id=1 is missing')
        west, north, dx, dy, columns, rows, encoding, horizontal_crs, vertical_datum, nodata, source_revision = row
        if encoding != 'int16-le':
            raise InputError(f'unsupported elevation grid encoding {encoding!r}')
        if horizontal_crs != 'EPSG:4326':
            raise InputError(f'unsupported elevation grid CRS {horizontal_crs!r}')
        if not (dx > 0 and dy > 0 and columns > 0 and rows > 0):
            raise InputError('elevation grid dimensions must be positive')
        for block_x, block_y, block_encoding, data in db.execute(
                'SELECT blockX,blockY,encoding,data FROM blocks WHERE gridID=1 ORDER BY blockX,blockY'):
            decode_block(data, block_encoding, block_x, block_y)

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
            'placesSchemaVersion': places_meta.get('schemaVersion'),
        },
        'requiredTables': {
            'graph': graph_report,
            'places': places_report,
            'elevation': elevation_report,
        },
        'sources': {
            name: {'path': str(path.resolve()), 'sha256': fingerprints[name]}
            for name, path in paths.items()
        },
    }


def in_bounds(coordinate, bounds):
    lon, lat = coordinate
    return bounds[0] <= lon <= bounds[2] and bounds[1] <= lat <= bounds[3]


def validate_coordinate(value, context):
    require(isinstance(value, list) and len(value) == 2, f'{context} must be [lon,lat]')
    lon, lat = value
    require(finite_number(lon) and finite_number(lat), f'{context} coordinates must be finite numbers')
    require(-180 <= lon <= 180 and -90 <= lat <= 90, f'{context} coordinates must be WGS84 longitude/latitude')
    return [lon, lat]


def validate_recipes(payload):
    require(isinstance(payload, dict), 'recipes root must be an object')
    require(set(payload) == {'schemaVersion', 'routes'}, 'recipes root must contain exactly schemaVersion and routes')
    require(type(payload['schemaVersion']) is int and payload['schemaVersion'] == 1, 'recipes schemaVersion must be 1')
    require(isinstance(payload['routes'], list), 'routes must be a list')
    require(len(payload['routes']) > 0, 'routes input is empty')
    seen_ids = set()
    validated = []
    for index, route in enumerate(payload['routes']):
        context = f'routes[{index}]'
        require(isinstance(route, dict), f'{context} must be an object')
        allowed = {'id', 'name', 'tripType', 'anchors', 'reference', 'notes'}
        require(set(route) <= allowed, f'{context} has unsupported fields')
        require({'id', 'name', 'tripType', 'anchors', 'reference'} <= set(route), f'{context} is missing required fields')
        route_id = route['id']
        require(isinstance(route_id, str) and ROUTE_ID_RE.fullmatch(route_id), f'{context}.id must be a lowercase hyphen id')
        require(route_id not in seen_ids, f'duplicate route id {route_id}')
        seen_ids.add(route_id)
        require(isinstance(route['name'], str) and route['name'].strip(), f'{context}.name must be nonblank text')
        require(isinstance(route['tripType'], str) and route['tripType'] in TRIP_TYPES, f'{context}.tripType is invalid')
        if 'notes' in route:
            require(isinstance(route['notes'], str), f'{context}.notes must be text')
        anchors = route['anchors']
        require(isinstance(anchors, list) and len(anchors) >= 2, f'{context} requires at least two ordered anchors')
        if route['tripType'] == 'loop':
            require(len(anchors) >= 4, f'{context} loop requires at least four anchors')
        clean_anchors = []
        for anchor_index, anchor in enumerate(anchors):
            anchor_context = f'{context}.anchors[{anchor_index}]'
            require(isinstance(anchor, dict) and set(anchor) == {'label', 'coordinates', 'evidence'},
                    f'{anchor_context} must contain exactly label, coordinates, evidence')
            require(isinstance(anchor['label'], str) and anchor['label'].strip(), f'{anchor_context}.label must be nonblank text')
            require(isinstance(anchor['evidence'], str) and anchor['evidence'].strip(),
                    f'{anchor_context}.evidence must be nonblank text')
            clean_anchors.append({
                'label': anchor['label'],
                'coordinates': validate_coordinate(anchor['coordinates'], anchor_context),
                'evidence': anchor['evidence'],
            })
        reference = route['reference']
        require(isinstance(reference, dict), f'{context}.reference must be an object')
        require(set(reference) <= {'url', 'basis', 'distanceMeters'}, f'{context}.reference has unsupported fields')
        require({'url', 'basis'} <= set(reference), f'{context}.reference requires url and basis')
        require(isinstance(reference['url'], str), f'{context}.reference.url must be text')
        parsed = urlparse(reference['url'])
        require(parsed.scheme in ('http', 'https') and parsed.netloc, f'{context}.reference.url must be an http(s) URL')
        require(isinstance(reference['basis'], str) and reference['basis'].strip(),
                f'{context}.reference.basis must be nonblank text')
        if 'distanceMeters' in reference:
            distance = reference['distanceMeters']
            require(finite_number(distance) and distance > 0, f'{context}.reference.distanceMeters must be positive and finite')
        first = clean_anchors[0]['coordinates']
        last = clean_anchors[-1]['coordinates']
        if route['tripType'] == 'loop':
            require(first == last, f'{context} loop last coordinate must exactly equal the first')
        else:
            require(first != last, f'{context} non-loop endpoints must be distinct')
        clean = dict(route)
        clean['anchors'] = clean_anchors
        validated.append(clean)
    return validated


def load_network(graph_path):
    with closing(connect_ro(graph_path)) as db:
        node_rows = list(db.execute('SELECT id,lonMicro,latMicro FROM nodes ORDER BY id'))
        edge_rows = list(db.execute('SELECT id,a,b,flags FROM edges ORDER BY id'))
    if not node_rows:
        raise InputError('graph nodes table is empty')
    if not edge_rows:
        raise InputError('graph edges table is empty')
    coords = {}
    for node_id, lon_micro, lat_micro in node_rows:
        if type(node_id) is not int or type(lon_micro) is not int or type(lat_micro) is not int:
            raise InputError('graph node ids and microdegree coordinates must be integers')
        coords[node_id] = [lon_micro / 1_000_000.0, lat_micro / 1_000_000.0]
    ways = {}
    for edge_id, a, b, flags in edge_rows:
        if type(edge_id) is not int or edge_id in ways:
            raise InputError('graph edge ids must be unique integers')
        if a not in coords or b not in coords:
            raise InputError(f'graph edge {edge_id} has an invalid endpoint')
        if flags not in FLAG_ONEWAY:
            raise InputError(f'graph edge {edge_id} has invalid direction flags {flags!r}')
        ways[edge_id] = {'refs': [a, b], 'tags': {'highway': 'path', 'oneway:foot': FLAG_ONEWAY[flags]}}
    return TrailNetwork({'nodes': coords, 'ways': ways, 'relations': {}})


def physical_edge_ids(network, path):
    return [network.edges[edge_id]['wayId'] for _from, _to, edge_id in path['steps']]


def route_geometry(network, paths):
    nodes = []
    edge_ids = []
    for path in paths:
        if not nodes:
            nodes.extend(path['nodes'])
        else:
            if path['nodes'][0] != nodes[-1]:
                raise RouteFailure('discontinuous-path', 'independently routed legs do not share a graph endpoint')
            nodes.extend(path['nodes'][1:])
        edge_ids.extend(physical_edge_ids(network, path))
    geometry = [list(network.coords[node]) for node in nodes]
    return geometry, edge_ids, nodes


def generate_candidate(route, network, sampler, effective_bounds, usable_footprint=None):
    for anchor in route['anchors']:
        if not in_bounds(anchor['coordinates'], effective_bounds):
            raise RouteFailure('anchor-outside-effective-bounds',
                               f"anchor {anchor['label']!r} is outside the effective pack/graph/DEM bounds")
        if usable_footprint is not None:
            from shapely.geometry import Point
            if not usable_footprint.covers(Point(anchor['coordinates'])):
                raise RouteFailure('anchor-outside-usable-footprint',
                                   f"anchor {anchor['label']!r} is outside the pack's usable footprint")
    try:
        snaps = [network.snap(a['coordinates'], max_meters=SNAP_METERS) for a in route['anchors']]
    except NoPathError as exc:
        raise RouteFailure('snap-failed', str(exc)) from exc

    snap_nodes = [snap['node'] for snap in snaps]
    nodes = list(snap_nodes)

    paths = []
    for index, (start, end) in enumerate(zip(nodes, nodes[1:])):
        if start == end:
            raise RouteFailure('same-node-leg', f'leg {index + 1} snaps to the same graph node')
        try:
            paths.append(network.shortest_path(start, end))
        except NoPathError as exc:
            raise RouteFailure('no-path', f'leg {index + 1}: {exc}') from exc

    if route['tripType'] == 'out-and-back':
        outbound_paths = list(paths)
        return_paths = []
        for path in outbound_paths:
            reverse_steps = []
            for from_node, to_node, edge_id in reversed(path['steps']):
                edge = network.edges[edge_id]
                allowed, other = network.traversable(edge, to_node)
                if not allowed or other != from_node:
                    raise RouteFailure('out-and-back-return-mismatch',
                                       'directed graph does not permit the out-and-back route to retrace the outbound trip')
                reverse_steps.append((to_node, from_node, edge_id))
            return_paths.append({
                'nodes': list(reversed(path['nodes'])),
                'steps': reverse_steps,
                'cost': path['cost'],
            })
        paths = outbound_paths + list(reversed(return_paths))

    loop_reuse = None
    if route['tripType'] == 'loop':
        ids = []
        for path in paths:
            ids.extend(physical_edge_ids(network, path))
        if ids == ids[::-1]:
            raise RouteFailure('false-loop', 'loop geometry exactly retraces itself and does not contain a loop')
        repeated_count = len(ids) - len(set(ids))
        if repeated_count:
            loop_reuse = {
                'count': repeated_count,
                'fraction': repeated_count / float(len(ids) or 1),
            }

    geometry, edge_ids, _node_sequence = route_geometry(network, paths)
    for coordinate in geometry:
        if not in_bounds(coordinate, effective_bounds):
            raise RouteFailure('geometry-outside-effective-bounds',
                               'generated route geometry crosses outside the effective pack/graph/DEM bounds')
    if usable_footprint is not None:
        from shapely.geometry import LineString
        if not usable_footprint.covers(LineString(geometry)):
            raise RouteFailure('geometry-outside-usable-footprint',
                               'generated route geometry crosses outside the pack usable footprint')

    profile = profile_line(geometry, sampler)
    if profile['missingSamples'] or profile['gainMeters'] is None or profile['lossMeters'] is None:
        raise RouteFailure('missing-dem', 'route profile has missing elevation samples or invalid gain/loss')

    distance = line_length(geometry)
    warnings = [{
        'code': 'alignment-access-review',
        'message': 'Compact graph does not preserve source corridors or current access; verify intended alignment and access before publication.',
    }]
    if loop_reuse is not None:
        warnings.append({
            'code': 'loop-reuses-edges',
            'message': 'loop repeats part of its access corridor; verify that the repeated segment is an intentional lollipop stem',
            'reusedEdgeCount': loop_reuse['count'],
            'reusedEdgeFraction': loop_reuse['fraction'],
        })
    reference_distance = route['reference'].get('distanceMeters')
    if reference_distance is not None:
        relative = abs(distance - reference_distance) / reference_distance
        if relative > 0.10:
            warnings.append({
                'code': 'reference-distance',
                'message': 'measured distance differs from the official reference by more than 10 percent',
                'measuredDistanceMeters': distance,
                'referenceDistanceMeters': reference_distance,
                'relativeDifference': relative,
            })

    snap_records = []
    for anchor, snap in zip(route['anchors'], snaps):
        snap_records.append({
            'label': anchor['label'],
            'coordinate': anchor['coordinates'],
            'node': snap['node'],
            'snappedCoordinate': list(snap['coordinate']),
            'snapDistanceMeters': snap['snapDistanceMeters'],
        })

    return {
        'routeId': route['id'],
        'status': 'candidate-review-required',
        'snaps': snap_records,
        'warnings': warnings,
        'distanceMeters': distance,
        'gainMeters': profile['gainMeters'],
        'lossMeters': profile['lossMeters'],
        'geometry': geometry,
        'profile': profile,
        'edgeIds': edge_ids,
    }


def validate_output_path(output, pack):
    output = Path(output).expanduser().resolve()
    pack = Path(pack).resolve()
    if output.exists():
        raise InputError(f'output path already exists: {output}')
    if output == pack or pack in output.parents:
        raise InputError('output path must not be inside the source pack')
    return output


def write_build_outputs(output, preflight, routes, candidates, exceptions):
    output.mkdir(parents=True, exist_ok=False)
    db_path = output / 'routes.sqlite'
    with closing(sqlite3.connect(db_path)) as db:
        db.execute('PRAGMA user_version=1')
        db.execute('CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)')
        db.execute('''CREATE TABLE routes(
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            trip_type TEXT NOT NULL,
            status TEXT NOT NULL,
            distance_m REAL NOT NULL,
            gain_m REAL NOT NULL,
            loss_m REAL NOT NULL,
            geometry_json TEXT NOT NULL,
            profile_json TEXT NOT NULL,
            recipe_json TEXT NOT NULL,
            warnings_json TEXT NOT NULL
        )''')
        db.execute('CREATE INDEX routes_name ON routes(name COLLATE NOCASE)')
        db.execute('INSERT INTO meta(key,value) VALUES(?,?)',
                   ('pack', compact_json(public_preflight_report(preflight))))
        by_id = {route['id']: route for route in routes}
        for candidate in candidates:
            route = by_id[candidate['routeId']]
            db.execute(
                'INSERT INTO routes VALUES(?,?,?,?,?,?,?,?,?,?,?)',
                (route['id'], route['name'], route['tripType'], candidate['status'], candidate['distanceMeters'],
                 candidate['gainMeters'], candidate['lossMeters'], compact_json(candidate['geometry']),
                 compact_json(candidate['profile']), compact_json(route), compact_json(candidate['warnings'])))
        db.commit()

    review_routes = [{
        'routeId': candidate['routeId'],
        'status': candidate['status'],
        'snaps': candidate['snaps'],
        'warnings': candidate['warnings'],
    } for candidate in candidates]
    review = {
        'pack': public_preflight_report(preflight),
        'routes': review_routes,
        'exceptions': exceptions,
    }
    write_json(output / 'review.json', review)
    features = [{
        'type': 'Feature',
        'properties': {'id': candidate['routeId'], 'name': by_id[candidate['routeId']]['name'], 'status': candidate['status']},
        'geometry': {'type': 'LineString', 'coordinates': candidate['geometry']},
    } for candidate in candidates]
    write_json(output / 'route-review.geojson', {'type': 'FeatureCollection', 'features': features})


def load_recipe_file(path):
    try:
        payload = json.loads(Path(path).read_text())
    except OSError as exc:
        raise InputError(f'could not read recipes file: {exc}') from exc
    except ValueError as exc:
        raise InputError(f'recipes file is not valid JSON: {exc}') from exc
    return validate_recipes(payload)


def command_preflight(args):
    report = public_preflight_report(inspect_pack(args.pack))
    print(json.dumps(report, indent=2, ensure_ascii=False, sort_keys=True, allow_nan=False))
    return 0


def command_locate(args):
    preflight = inspect_pack(args.pack)
    query = normalize_place(args.name)
    if not query:
        raise InputError('locate --name must contain at least one alphanumeric character')
    places_path = Path(args.pack).resolve() / 'places.sqlite'
    results = []
    with closing(connect_ro(places_path)) as db:
        for name, lon, lat in db.execute(
                'SELECT name, lon, lat FROM places WHERE instr(normalized, ?) > 0 ORDER BY normalized, name, lon, lat LIMIT 25',
                (query,)):
            coordinate = [lon, lat]
            results.append({
                'name': name,
                'coordinates': coordinate,
                'insideEffectiveBounds': in_bounds(coordinate, preflight['effectiveBounds']),
            })
    print(json.dumps({'query': query, 'effectiveBounds': preflight['effectiveBounds'], 'results': results},
                     indent=2, ensure_ascii=False, sort_keys=True, allow_nan=False))
    return 0


def command_build(args):
    routes = load_recipe_file(args.recipes)
    pack = Path(args.pack).resolve()
    output = validate_output_path(args.output, pack)
    preflight = inspect_pack(pack)
    network = load_network(pack / 'graph.sqlite')

    candidates = []
    exceptions = []
    with closing(connect_ro(pack / 'elevation.sqlite')) as elevation_db:
        sampler = SQLiteElevationSampler(elevation_db)
        for route in sorted(routes, key=lambda item: item['id']):
            try:
                candidates.append(generate_candidate(
                    route, network, sampler, preflight['effectiveBounds'],
                    usable_footprint=preflight.get('_footprintGeometry')))
            except RouteFailure as exc:
                exceptions.append({'routeId': route['id'], 'code': exc.code, 'message': exc.message})

    candidates.sort(key=lambda item: item['routeId'])
    exceptions.sort(key=lambda item: (item['routeId'], item['code']))
    write_build_outputs(output, preflight, routes, candidates, exceptions)
    print(json.dumps({
        'output': str(output),
        'routes': len(routes),
        'candidates': len(candidates),
        'exceptions': len(exceptions),
    }, indent=2, ensure_ascii=False, sort_keys=True, allow_nan=False))
    return 0


def parser():
    result = argparse.ArgumentParser(description=__doc__)
    result.add_argument('--pack', type=Path, default=DEFAULT_PACK,
                        help=f'bundled pack directory (default: {DEFAULT_PACK})')
    commands = result.add_subparsers(dest='command', required=True)
    commands.add_parser('preflight', help='inspect and fingerprint a pack without routing it')
    locate = commands.add_parser('locate', help='find place-name hints in the bundled places index')
    locate.add_argument('--name', required=True, help='place-name text to find')
    build = commands.add_parser('build', help='build review candidates from v1 recipes')
    build.add_argument('--recipes', type=Path, required=True, help='v1 recipes JSON file')
    build.add_argument('--output', type=Path, required=True, help='new output directory; must not already exist')
    return result


def main(argv=None):
    args = parser().parse_args(argv)
    try:
        if args.command == 'preflight':
            return command_preflight(args)
        if args.command == 'locate':
            return command_locate(args)
        if args.command == 'build':
            return command_build(args)
        raise InputError(f'unknown command {args.command}')
    except (InputError, ElevationDataError, sqlite3.Error, OSError) as exc:
        print(f'error: {exc}', file=sys.stderr)
        return 2


if __name__ == '__main__':
    raise SystemExit(main())
