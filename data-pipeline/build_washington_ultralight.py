#!/usr/bin/env python3
"""Build scaffolding for the Washington ultralight offline map pack.

The script is deliberately offline-safe by default: `plan` and the non-execute
modes do not download anything. Heavy inputs (the Geofabrik Washington PBF and
Mapterhorn terrain extraction) are explicit command-line operations.

Subcommands:
  plan         estimate tile counts/bytes and print the current design inputs
  extract-osm  parse a staged Geofabrik PBF into simplified GeoJSONL layers
  tile-base    run tippecanoe + pmtiles for the base vector archive
  places       build the offline-search places.sqlite
  terrain      print or run the Mapterhorn `pmtiles extract` command
  contours     build streaming coarse contours directly from terrain PMTiles
  assemble     copy artifacts into a pack and write coverage/manifest/catalog
  archive      zip the assembled pack as a .trailmappack

Implementation notes:
  * No routing graph, route catalog, or elevation.sqlite is produced.
  * Taco Bell is a first-class POI/search category (`taco_bell`).
  * Optional dependencies are imported only by the subcommands that need them.
"""
from __future__ import annotations

import argparse
import bisect
import concurrent.futures
import gzip
import hashlib
import importlib
import io
import json
import math
import os
import re
import shutil
import shlex
import sqlite3
import struct
import subprocess
import sys
import time
import unicodedata
import urllib.request
import zipfile
from pathlib import Path

PIPELINE_DIR = Path(__file__).resolve().parent
DEFAULT_PROFILE = PIPELINE_DIR / 'washington-ultralight-profile.json'
DEFAULT_BOUNDARY = PIPELINE_DIR / 'boundary-sources' / 'washington-ultralight-state-census-2026.geojson'
DEFAULT_STAGING = PIPELINE_DIR / 'build' / 'washington-ultralight'
EARTH_RADIUS_METERS = 6_371_000.0
REQUIRED_BASE_LAYERS = ('transportation', 'water', 'landcover', 'place')
OPTIONAL_BASE_LAYERS = ('boundary',)
VECTOR_LAYER_ORDER = REQUIRED_BASE_LAYERS + OPTIONAL_BASE_LAYERS


def load_json(path: Path) -> dict:
    return json.loads(Path(path).read_text())


def write_json(path: Path, value: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2, sort_keys=True, allow_nan=False) + '\n')


def write_compact_json(path: Path, value: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, separators=(',', ':'), sort_keys=True, allow_nan=False) + '\n')


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, 'rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def require_module(name: str, pip_name: str | None = None):
    try:
        return importlib.import_module(name)
    except ImportError as exc:
        raise SystemExit(
            f'Missing dependency {name!r}. Install {pip_name or name!r} in the GIS Python environment before running this subcommand.'
        ) from exc


def parse_bounds(value: str) -> tuple[float, float, float, float]:
    parts = [float(part) for part in value.split(',')]
    if len(parts) != 4:
        raise argparse.ArgumentTypeError('bounds must be west,south,east,north')
    west, south, east, north = parts
    if not (west < east and south < north):
        raise argparse.ArgumentTypeError('invalid bounds: west<east and south<north required')
    return west, south, east, north


def profile_bounds(profile: dict) -> tuple[float, float, float, float]:
    return tuple(float(v) for v in profile['coverage']['bounds'])


def tile_xy(lon: float, lat: float, zoom: int) -> tuple[int, int]:
    n = 1 << zoom
    x = int(math.floor((lon + 180.0) / 360.0 * n))
    radians = math.radians(max(-85.05112878, min(85.05112878, lat)))
    y = int(math.floor((1.0 - math.asinh(math.tan(radians)) / math.pi) / 2.0 * n))
    return x, y


def tile_range(bounds: tuple[float, float, float, float], zoom: int) -> tuple[int, int, int, int]:
    west, south, east, north = bounds
    x0, y0 = tile_xy(west, north, zoom)
    x1, y1 = tile_xy(east, south, zoom)
    n = 1 << zoom
    return max(0, x0), max(0, y0), min(n - 1, x1), min(n - 1, y1)


def tile_bounds(zoom: int, x: int, y: int) -> tuple[float, float, float, float]:
    n = 1 << zoom
    west = x / n * 360.0 - 180.0
    east = (x + 1) / n * 360.0 - 180.0

    def lat_of(row: int) -> float:
        return math.degrees(math.atan(math.sinh(math.pi * (1.0 - 2.0 * row / n))))

    north = lat_of(y)
    south = lat_of(y + 1)
    return west, south, east, north


def write_feature(handle, feature: dict) -> None:
    handle.write(json.dumps(feature, separators=(',', ':'), sort_keys=True, allow_nan=False) + '\n')


def iter_positions(coordinates):
    if isinstance(coordinates, (list, tuple)):
        if len(coordinates) >= 2 and isinstance(coordinates[0], (int, float)) and isinstance(coordinates[1], (int, float)):
            yield coordinates
        else:
            for part in coordinates:
                yield from iter_positions(part)


def round_nested(value, digits=5):
    if isinstance(value, (list, tuple)):
        if value and all(isinstance(part, (int, float)) for part in value):
            return [round(float(part), digits) for part in value]
        return [round_nested(part, digits) for part in value]
    return value


def round_geometry(geometry: dict, digits=5) -> dict:
    return {'type': geometry['type'], 'coordinates': round_nested(geometry.get('coordinates', []), digits)}


def geometry_bbox_area_degrees(geometry: dict) -> float:
    points = list(iter_positions(geometry.get('coordinates', [])))
    if not points:
        return 0.0
    west = min(float(p[0]) for p in points)
    east = max(float(p[0]) for p in points)
    south = min(float(p[1]) for p in points)
    north = max(float(p[1]) for p in points)
    return max(0.0, east - west) * max(0.0, north - south)


def geometry_dimension(geometry: dict) -> int:
    kind = geometry.get('type')
    if kind in ('Point', 'MultiPoint'):
        return 0
    if kind in ('LineString', 'MultiLineString'):
        return 1
    return 2


def load_boundary(boundary_path: Path):
    """Return (shapely geometry, original GeoJSON geometry)."""
    shapely_geometry = require_module('shapely.geometry', 'shapely>=2')
    document = json.loads(Path(boundary_path).read_text())
    if document.get('type') == 'FeatureCollection':
        geometries = [feature['geometry'] for feature in document.get('features', []) if feature.get('geometry')]
    elif document.get('type') == 'Feature':
        geometries = [document['geometry']]
    else:
        geometries = [document]
    if not geometries:
        raise ValueError(f'No boundary geometry in {boundary_path}')
    shapes = [shapely_geometry.shape(geometry) for geometry in geometries]
    if len(shapes) == 1:
        result = shapes[0]
        original = geometries[0]
    else:
        ops = require_module('shapely.ops', 'shapely>=2')
        result = ops.unary_union(shapes)
        original = json.loads(json.dumps(shapely_geometry.mapping(result)))
    if result.is_empty or not result.is_valid:
        raise ValueError(f'Boundary geometry is empty or invalid: {boundary_path}')
    return result, original


def footprint_multipolygon(geometry: dict) -> dict:
    if geometry.get('type') == 'Polygon':
        return {'type': 'MultiPolygon', 'coordinates': [geometry['coordinates']]}
    if geometry.get('type') == 'MultiPolygon':
        return {'type': 'MultiPolygon', 'coordinates': geometry['coordinates']}
    raise ValueError(f'Expected Polygon or MultiPolygon footprint, got {geometry.get("type")}')


def count_footprint_points(footprint: dict) -> int:
    return sum(len(ring) for polygon in footprint.get('coordinates', []) for ring in polygon)


def _dimension_filtered_shape(shape, dimension: int):
    geom = require_module('shapely.geometry', 'shapely>=2')
    if dimension == 0 and shape.geom_type in ('Point', 'MultiPoint'):
        return shape
    if dimension == 1 and shape.geom_type in ('LineString', 'MultiLineString'):
        return shape
    if dimension == 2 and shape.geom_type in ('Polygon', 'MultiPolygon'):
        return shape
    if shape.geom_type != 'GeometryCollection':
        return None

    wanted = {
        0: ('Point',),
        1: ('LineString', 'LinearRing'),
        2: ('Polygon',),
    }[dimension]
    parts = []

    def visit(item):
        if item.geom_type == 'GeometryCollection':
            for child in item.geoms:
                visit(child)
        elif item.geom_type in wanted:
            parts.append(item)
        elif dimension == 1 and item.geom_type == 'MultiLineString':
            parts.extend(list(item.geoms))
        elif dimension == 2 and item.geom_type == 'MultiPolygon':
            parts.extend(list(item.geoms))
        elif dimension == 0 and item.geom_type == 'MultiPoint':
            parts.extend(list(item.geoms))

    visit(shape)
    if not parts:
        return None
    if len(parts) == 1:
        return parts[0]
    if dimension == 0:
        return geom.MultiPoint(parts)
    if dimension == 1:
        return geom.MultiLineString(parts)
    return geom.MultiPolygon(parts)


def clip_geometry_to_state(geometry: dict, state_shape, prepared_state=None) -> dict | None:
    shapely_geometry = require_module('shapely.geometry', 'shapely>=2')
    try:
        source = shapely_geometry.shape(geometry)
        if not source.is_valid:
            source = source.buffer(0)
        # Most OSM features are wholly inside the state. A prepared predicate
        # is much cheaper than intersecting every feature with the detailed
        # Census boundary; only edge-crossing features pay that cost.
        if prepared_state is not None and prepared_state.covers(source):
            clipped = source
        else:
            clipped = source.intersection(state_shape)
        clipped = _dimension_filtered_shape(clipped, geometry_dimension(geometry))
        if clipped is None or clipped.is_empty:
            return None
        return json.loads(json.dumps(shapely_geometry.mapping(clipped), allow_nan=False))
    except Exception:
        return None


def clip_boundary_polygon(geometry: dict, mask=None, prepared_mask=None) -> dict | None:
    shapely = require_module('shapely', 'shapely>=2')
    geom = require_module('shapely.geometry', 'shapely>=2')
    source = geom.shape(geometry)
    if not source.is_valid:
        source = shapely.make_valid(source)
    source = _dimension_filtered_shape(source, 2)
    if source is None or source.is_empty or not source.is_valid:
        return None
    if mask is not None and (prepared_mask is None or not prepared_mask.covers(source)):
        source = _dimension_filtered_shape(source.intersection(mask), 2)
    if source is None or source.is_empty or not source.is_valid:
        return None
    # Rounding independent vertices can collapse small holes/parts or cause
    # rings to touch. Keep source/intersection precision through vector staging.
    return geom.mapping(source)


def point_feature(lon: float, lat: float, properties: dict, minzoom: int | None = None) -> dict:
    feature = {
        'type': 'Feature',
        'properties': properties,
        'geometry': {'type': 'Point', 'coordinates': [round(float(lon), 6), round(float(lat), 6)]},
    }
    if minzoom is not None:
        feature['tippecanoe'] = {'minzoom': int(minzoom)}
    return feature


def normalize_place(name: str) -> str:
    folded = unicodedata.normalize('NFKD', name)
    folded = ''.join(char for char in folded if not unicodedata.combining(char))
    return ' '.join(''.join(char.lower() if char.isalnum() else ' ' for char in folded).split())


def lower_tags(tags: dict, *keys: str) -> set[str]:
    return {str(tags.get(key, '')).casefold() for key in keys}


def restricted_access(tags: dict) -> bool:
    foot = str(tags.get('foot', '')).casefold()
    access = str(tags.get('access', '')).casefold()
    access_foot = str(tags.get('access:foot', '')).casefold()
    if foot in ('yes', 'designated', 'permissive') or access_foot in ('yes', 'designated', 'permissive'):
        return False
    values = {foot, access, access_foot}
    return bool(values & {'private', 'no', 'restricted'})


TRAIL_HIGHWAYS = {'path', 'footway', 'track', 'bridleway', 'steps', 'pedestrian', 'cycleway'}
LOCAL_ROADS = {'service', 'residential', 'unclassified', 'road', 'living_street'}
MAJOR_ROADS = {
    'tertiary', 'secondary', 'primary', 'trunk', 'motorway',
    'tertiary_link', 'secondary_link', 'primary_link', 'trunk_link', 'motorway_link',
}
TRANSPORT_HIGHWAYS = TRAIL_HIGHWAYS | LOCAL_ROADS | MAJOR_ROADS
URBAN_FOOTWAYS = {'sidewalk', 'crossing', 'access_aisle', 'traffic_island'}
WATERWAYS = {'river', 'stream', 'canal'}
LANDCOVER_NATURAL = {'wood', 'glacier', 'bare_rock', 'wetland', 'scree', 'talus'}
SETTLEMENTS = {'city', 'town', 'village', 'hamlet', 'locality'}
ADMIN_BOUNDARY_LEVELS = {'2', '4'}
BOUNDARY_SOURCE_FIELDS = ('boundary', 'protect_class', 'admin_level', 'name', 'source')


def orientation_boundary_kind(tags: dict) -> str | None:
    """Return the orientation boundary class for protected-area polygons.

    The first pilot intentionally keeps only OSM's coarse protected-land tags.
    In particular it does not pull in county/city administrative polygons,
    cadastral boundaries, or the many small local park/landuse polygons that
    would overwhelm the ultralight byte budget.
    """
    if tags.get('boundary') in ('national_park', 'protected_area'):
        return str(tags['boundary'])
    return None


def is_national_park_orientation(tags: dict) -> bool:
    """True for explicit national-park orientation rows, not every IUCN-II parcel."""
    if tags.get('boundary') == 'national_park':
        return True
    return (str(tags.get('protect_class') or '') == '2'
            and 'national park' in str(tags.get('name') or '').lower())


def protected_boundary_minzoom(tags: dict, area_degrees: float) -> int | None:
    """Size-aware minzoom for protected orientation polygons.

    `area_degrees` is the same inexpensive bounding-box-degree measure already
    used for water/landcover in this builder, not geodesic area. Large national
    parks and other region-scale protected lands appear in the state view;
    small local parcels wait until detail zooms and unnamed small parcels are
    omitted entirely.
    """
    kind = orientation_boundary_kind(tags)
    # OSM often tags the large National Park Service units as protected_area +
    # protect_class=2 rather than boundary=national_park. Many Washington state
    # parks also carry protect_class=2, so the name must independently identify
    # a national park before using the statewide national-park thresholds.
    if is_national_park_orientation(tags):
        if area_degrees > 0.001:
            return 5
        if area_degrees > 0.0001:
            return 7
        return 9 if tags.get('name') and area_degrees > 0.000005 else None
    if kind == 'protected_area':
        if area_degrees > 0.01:
            return 7
        if area_degrees > 0.001:
            return 9
        if tags.get('name') and area_degrees > 0.0001:
            return 11
    return None


def is_interstate_route_network(network) -> bool:
    """True for US Interstate route networks, excluding lookalike state networks.

    OSM uses values such as `US:I`, `US:I:Business:Loop`, and
    `US:I:Business:Spur`. A plain startswith('US:I') check would incorrectly
    include Idaho's state network `US:ID`.
    """
    value = str(network or '')
    return value == 'US:I' or value.startswith('US:I:')


def boundary_properties(tags: dict, kind: str) -> dict:
    props = clean_properties(tags, BOUNDARY_SOURCE_FIELDS)
    props['kind'] = kind
    if tags.get('name'):
        props['label'] = '1'
    return props


def state_boundary_line_geometry(geometry: dict) -> dict:
    """Return exterior rings of the pinned Census state polygon as lines."""
    kind = geometry.get('type')
    coordinates = geometry.get('coordinates') or []
    rings = []
    if kind == 'Polygon':
        rings = [coordinates[0]] if coordinates else []
    elif kind == 'MultiPolygon':
        rings = [polygon[0] for polygon in coordinates if polygon]
    lines = [round_nested(ring, 6) for ring in rings if len(ring) >= 2]
    if not lines:
        raise ValueError('State boundary has no exterior rings')
    if len(lines) == 1:
        return {'type': 'LineString', 'coordinates': lines[0]}
    return {'type': 'MultiLineString', 'coordinates': lines}


def state_boundary_properties() -> dict:
    return {
        'boundary': 'administrative',
        'admin_level': '4',
        'name': 'Washington',
        'kind': 'state_boundary',
        'label': '1',
        'source': 'US Census TIGERweb January 2026 state polygon',
    }


def include_transport(tags: dict) -> bool:
    highway = tags.get('highway')
    if highway not in TRANSPORT_HIGHWAYS:
        return False
    if restricted_access(tags) or tags.get('construction'):
        return False
    if highway == 'footway' and tags.get('footway') in URBAN_FOOTWAYS:
        return False
    if highway == 'service' and tags.get('service') in ('parking_aisle', 'driveway') and not tags.get('name'):
        return False
    return True


def transport_minzoom(tags: dict) -> int:
    highway = tags.get('highway')
    if highway in ('motorway', 'trunk'):
        return 5
    if highway == 'primary':
        return 6
    if highway == 'secondary':
        return 8
    if highway == 'tertiary':
        return 9
    if highway and highway.endswith('_link'):
        base_zoom = transport_minzoom({**tags, 'highway': highway[:-5]})
        return min(12, base_zoom + 2)
    if highway in ('path', 'footway', 'bridleway', 'cycleway'):
        return 10 if tags.get('name') or tags.get('ref') else 11
    if highway in ('steps', 'pedestrian', 'service'):
        return 12
    return 11


def waterway_minzoom(tags: dict) -> int:
    waterway = tags.get('waterway')
    base = {'river': 7, 'canal': 9}.get(waterway, 11)
    if tags.get('intermittent') == 'yes':
        base += 1
    return min(13, base)


def is_water_area(tags: dict) -> bool:
    water_values = {
        'lake', 'reservoir', 'river', 'canal', 'pond', 'basin', 'lagoon', 'bay', 'oxbow',
        'sea', 'ocean', 'strait', 'sound', 'channel', 'inlet'
    }
    return (
        tags.get('natural') in ('water', 'bay', 'strait')
        or tags.get('waterway') in ('riverbank', 'dock', 'basin')
        or tags.get('water') in water_values
    )


def is_landcover(tags: dict) -> bool:
    return tags.get('natural') in LANDCOVER_NATURAL or tags.get('landuse') == 'forest'


def water_area_minzoom(tags: dict, area_degrees: float) -> int | None:
    if area_degrees > 0.01:
        return 5
    if area_degrees > 0.001:
        return 7
    if area_degrees > 0.0002:
        return 9
    if area_degrees > 0.00002:
        return 11
    return 12 if tags.get('name') else None


def landcover_minzoom(tags: dict, area_degrees: float) -> int | None:
    if tags.get('natural') == 'glacier':
        return 8
    if tags.get('landuse') == 'forest' or tags.get('natural') == 'wood':
        return 9 if area_degrees > 0.0005 else 11
    return 11 if area_degrees > 0.00002 else None


def is_taco_bell(tags: dict) -> bool:
    if str(tags.get('brand:wikidata', '')).strip().upper() == 'Q752941':
        return True
    names = [str(tags.get(key, '')).casefold() for key in ('brand', 'name')]
    is_brand = any('taco bell' in value for value in names)
    return is_brand and tags.get('amenity') in ('fast_food', 'restaurant', 'food_court', 'cafe')


POI_TOURISM = {
    'camp_site': 'campsite', 'chalet': 'lodge', 'guest_house': 'lodge',
    'hostel': 'lodge', 'hotel': 'lodge', 'alpine_hut': 'lodge',
    'wilderness_hut': 'lodge', 'viewpoint': 'viewpoint', 'picnic_site': 'picnic_site',
}
POI_AMENITY = {
    'shelter': 'shelter', 'toilets': 'toilets', 'drinking_water': 'drinking_water',
    'parking': 'parking', 'ranger_station': 'ranger_station',
}


def poi_class(tags: dict) -> str | None:
    if is_taco_bell(tags):
        return 'taco_bell'
    if tags.get('natural') in ('peak', 'volcano'):
        return 'peak'
    if tags.get('highway') == 'trailhead':
        return 'trailhead'
    if tags.get('waterway') == 'waterfall':
        return 'waterfall'
    if tags.get('natural') == 'spring' or tags.get('waterway') == 'spring':
        return 'spring'
    if tags.get('tourism') in POI_TOURISM:
        return POI_TOURISM[tags['tourism']]
    if tags.get('amenity') in POI_AMENITY:
        return POI_AMENITY[tags['amenity']]
    if tags.get('information') in ('visitor_centre', 'visitor_center') or tags.get('tourism') == 'information':
        return 'visitor_center'
    if tags.get('shop') == 'outdoor':
        return 'outdoor_shop'
    if tags.get('office') == 'forestry':
        return 'ranger_station'
    if tags.get('building') in ('chalet', 'chateau', 'hotel', 'hostel', 'guest_house'):
        return 'lodge'
    if tags.get('building') in ('shelter', 'hut'):
        return 'shelter'
    if tags.get('natural') == 'viewpoint':
        return 'viewpoint'
    return None


def numeric_elevation_meters(tags: dict) -> float | None:
    match = re.match(r'^\s*(\d+(?:\.\d+)?)', str(tags.get('ele') or ''))
    return float(match.group(1)) if match else None


def place_minzoom(tags: dict, classification: str | None) -> int | None:
    place = tags.get('place')
    if place == 'city':
        return 5
    if place == 'town':
        return 7
    if place in ('village', 'hamlet', 'locality'):
        return 9
    if classification == 'peak':
        elevation = numeric_elevation_meters(tags)
        if elevation is not None:
            if elevation >= 4000:
                return 5
            if elevation >= 3000:
                return 6
            if elevation >= 2400:
                return 8
        if tags.get('natural') == 'volcano':
            return 8
        return 10
    if classification in ('trailhead', 'campsite'):
        return 11
    if classification in ('parking', 'viewpoint', 'waterfall', 'taco_bell'):
        return 12
    if classification:
        return 13
    return None


def clean_properties(tags: dict, allowed: tuple[str, ...]) -> dict:
    return {key: str(tags[key]) for key in allowed if tags.get(key) not in (None, '')}


def place_properties(tags: dict, classification: str | None) -> dict:
    props = clean_properties(tags, (
        'name', 'ele', 'place', 'amenity', 'tourism', 'brand', 'brand:wikidata', 'cuisine'
    ))
    if classification:
        props['poi_class'] = classification
        props['kind'] = classification
    elif tags.get('place') in SETTLEMENTS:
        props['kind'] = 'place'
    if tags.get('name'):
        props['label'] = '1'
    return props


class WashingtonUltralightExtractor:
    """pyosmium handler. Class is created dynamically so osmium is optional."""

    def __init__(self, osmium, state_shape, prepared_state, handles, search_handle, clip_state=True,
                 way_route_networks=None):
        self.osmium = osmium
        self.state_shape = state_shape
        self.prepared_state = prepared_state
        self.handles = handles
        self.search_handle = search_handle
        self.clip_state = clip_state
        self.way_route_networks = way_route_networks if way_route_networks is not None else {}
        self.counts = {
            'nodes': 0, 'ways': 0, 'areas': 0,
            **dict.fromkeys(handles, 0),
            'searchCandidates': 0, 'tacoBell': 0, 'clippedOut': 0, 'geometryErrors': 0,
        }
        self.geojson_factory = osmium.geom.GeoJSONFactory()

    def point_in_state(self, lon: float, lat: float) -> bool:
        if not self.clip_state:
            return True
        geom = require_module('shapely.geometry', 'shapely>=2')
        return bool(self.prepared_state.covers(geom.Point(lon, lat)))

    def clip(self, geometry: dict) -> dict | None:
        if not self.clip_state:
            return round_geometry(geometry, 5)
        clipped = clip_geometry_to_state(geometry, self.state_shape, self.prepared_state)
        if clipped is None:
            self.counts['clippedOut'] += 1
            return None
        return round_geometry(clipped, 5)

    def emit_layer_feature(self, layer: str, properties: dict, geometry: dict, minzoom: int | None) -> None:
        feature = {'type': 'Feature', 'properties': properties, 'geometry': geometry}
        if minzoom is not None:
            feature['tippecanoe'] = {'minzoom': int(minzoom)}
        write_feature(self.handles[layer], feature)
        self.counts[layer] += 1

    def emit_search(self, name, kind: str, lon: float, lat: float, tags: dict, osm_type='', osm_id=None, source='osm') -> None:
        if not name and kind == 'taco_bell':
            name = 'Taco Bell'
        if not name:
            return
        aliases = []
        for key in ('alt_name', 'official_name', 'loc_name', 'ref'):
            value = tags.get(key)
            if value and value != name and value not in aliases:
                aliases.append(str(value))
        row = {
            'name': str(name), 'kind': kind,
            'lon': round(float(lon), 6), 'lat': round(float(lat), 6),
            'aliases': aliases, 'source': source,
            'osmType': osm_type, 'osmId': osm_id,
        }
        self.search_handle.write(json.dumps(row, separators=(',', ':'), sort_keys=True) + '\n')
        self.counts['searchCandidates'] += 1

    def node(self, node) -> None:
        self.counts['nodes'] += 1
        tags = dict(node.tags)
        if not tags or not node.location.valid():
            return
        classification = poi_class(tags)
        is_settlement = tags.get('place') in SETTLEMENTS
        if not classification and not is_settlement:
            return
        lon, lat = node.location.lon, node.location.lat
        if not self.point_in_state(lon, lat):
            self.counts['clippedOut'] += 1
            return
        props = place_properties(tags, classification)
        minzoom = place_minzoom(tags, classification)
        self.emit_layer_feature('place', props, {'type': 'Point', 'coordinates': [round(lon, 6), round(lat, 6)]}, minzoom)
        kind = classification or 'place'
        self.emit_search(tags.get('name'), kind, lon, lat, tags, 'node', node.id)
        if classification == 'taco_bell':
            self.counts['tacoBell'] += 1

    def linestring_geometry(self, way) -> dict | None:
        try:
            geometry_text = self.geojson_factory.create_linestring(way)
            geometry = json.loads(geometry_text)
            if geometry and geometry.get('coordinates'):
                return geometry
        except Exception:
            pass
        coordinates = []
        for node in way.nodes:
            try:
                if node.location.valid():
                    coordinates.append([round(node.location.lon, 6), round(node.location.lat, 6)])
            except Exception:
                continue
        if len(coordinates) < 2:
            return None
        return {'type': 'LineString', 'coordinates': coordinates}

    def way(self, way) -> None:
        self.counts['ways'] += 1
        tags = dict(way.tags)
        if not tags:
            return

        closed = False
        try:
            closed = bool(way.is_closed())
        except Exception:
            pass
        if closed and (is_water_area(tags) or is_landcover(tags) or poi_class(tags)):
            # pyosmium emits a separate Area for closed ways and multipolygons.
            return

        if include_transport(tags):
            geometry = self.linestring_geometry(way)
            if geometry is None:
                self.counts['geometryErrors'] += 1
                return
            clipped = self.clip(geometry)
            if clipped is None:
                return
            props = clean_properties(tags, (
                'highway', 'name', 'ref', 'surface', 'sac_scale', 'trail_visibility',
                'access', 'foot', 'bridge', 'tunnel'
            ))
            if tags.get('name'):
                props['label'] = '1'
            network = tags.get('network')
            relation_network = self.way_route_networks.get(way.id)
            if not network or (is_interstate_route_network(relation_network) and
                               not is_interstate_route_network(network)):
                network = relation_network
            if network:
                props['network'] = network
                if is_interstate_route_network(network):
                    props['interstate'] = '1'
            self.emit_layer_feature('transportation', props, clipped, transport_minzoom(tags))
            midpoint = line_midpoint(clipped)
            if midpoint:
                self.emit_search(tags.get('name'), 'trail' if tags.get('highway') in TRAIL_HIGHWAYS else 'road',
                                 midpoint[0], midpoint[1], tags, 'way', way.id)
            return

        if tags.get('waterway') in WATERWAYS:
            geometry = self.linestring_geometry(way)
            if geometry is None:
                self.counts['geometryErrors'] += 1
                return
            clipped = self.clip(geometry)
            if clipped is None:
                return
            props = clean_properties(tags, ('waterway', 'natural', 'water', 'name', 'intermittent', 'salt'))
            self.emit_layer_feature('water', props, clipped, waterway_minzoom(tags))
            midpoint = line_midpoint(clipped)
            if midpoint:
                kind = 'river' if tags.get('waterway') == 'river' else 'stream'
                self.emit_search(tags.get('name'), kind, midpoint[0], midpoint[1], tags, 'way', way.id)

    def area(self, area) -> None:
        self.counts['areas'] += 1
        tags = dict(area.tags)
        if not tags:
            return
        water = is_water_area(tags)
        land = is_landcover(tags)
        classification = poi_class(tags)
        boundary_kind = orientation_boundary_kind(tags) if 'boundary' in self.handles else None
        if not water and not land and not classification and not boundary_kind:
            return
        try:
            geometry = json.loads(self.geojson_factory.create_multipolygon(area))
        except Exception:
            self.counts['geometryErrors'] += 1
            return
        if boundary_kind:
            self.emit_boundary(tags, boundary_kind, geometry)
        if not water and not land and not classification:
            return
        clipped = self.clip(geometry)
        if clipped is None:
            return
        area_degrees = geometry_bbox_area_degrees(clipped)
        osm_type = 'way' if bool(area.from_way()) else 'relation'
        try:
            osm_id = int(area.orig_id())
        except Exception:
            osm_id = int(area.id)

        if water:
            minzoom = water_area_minzoom(tags, area_degrees)
            if minzoom is not None:
                props = clean_properties(tags, ('waterway', 'natural', 'water', 'name', 'intermittent', 'salt'))
                self.emit_layer_feature('water', props, clipped, minzoom)
        elif land:
            minzoom = landcover_minzoom(tags, area_degrees)
            if minzoom is not None:
                props = clean_properties(tags, ('natural', 'landuse', 'name'))
                self.emit_layer_feature('landcover', props, clipped, minzoom)

        if classification:
            point = representative_point(clipped)
            if point:
                props = place_properties(tags, classification)
                self.emit_layer_feature('place', props, {'type': 'Point', 'coordinates': point}, place_minzoom(tags, classification))
                self.emit_search(tags.get('name'), classification, point[0], point[1], tags, osm_type, osm_id)
                if classification == 'taco_bell':
                    self.counts['tacoBell'] += 1
        elif tags.get('name') and (water or land):
            point = representative_point(clipped)
            if point:
                kind = 'water' if water else 'landcover'
                self.emit_search(tags.get('name'), kind, point[0], point[1], tags, osm_type, osm_id)

    def emit_boundary(self, tags: dict, kind: str, geometry: dict) -> None:
        try:
            clipped = clip_boundary_polygon(
                geometry, self.state_shape if self.clip_state else None, self.prepared_state,
            )
        except Exception:
            self.counts['geometryErrors'] += 1
            return
        if clipped is None:
            self.counts['clippedOut'] += 1
            return
        minzoom = protected_boundary_minzoom(tags, geometry_bbox_area_degrees(clipped))
        if minzoom is not None:
            self.emit_layer_feature('boundary', boundary_properties(tags, kind), clipped, minzoom)


def line_midpoint(geometry: dict):
    points = list(iter_positions(geometry.get('coordinates', [])))
    if not points:
        return None
    point = points[len(points) // 2]
    return round(float(point[0]), 6), round(float(point[1]), 6)


def representative_point(geometry: dict):
    shapely_geometry = require_module('shapely.geometry', 'shapely>=2')
    try:
        point = shapely_geometry.shape(geometry).representative_point()
        return round(float(point.x), 6), round(float(point.y), 6)
    except Exception:
        points = list(iter_positions(geometry.get('coordinates', [])))
        if not points:
            return None
        point = points[0]
        return round(float(point[0]), 6), round(float(point[1]), 6)


def make_extractor_class(osmium):
    class Handler(osmium.SimpleHandler):
        """Thin pyosmium subclass with an explicit delegate.

        Delegation avoids relying on multiple-inheritance method resolution in
        pyosmium's native handler base class.
        """

        def __init__(self, *args, **kwargs):
            super().__init__()
            self.delegate = WashingtonUltralightExtractor(osmium, *args, **kwargs)

        @property
        def counts(self):
            return self.delegate.counts

        def node(self, node):
            self.delegate.node(node)

        def way(self, way):
            self.delegate.way(way)

        def area(self, area):
            self.delegate.area(area)

    return Handler


def make_route_network_collector(osmium, way_networks):
    class RouteNetworks(osmium.SimpleHandler):
        """Collect source road networks in pyosmium's existing relation prepass."""

        def relation(self, relation):
            tags = relation.tags
            if tags.get('type') != 'route' or tags.get('route') != 'road':
                return
            network = tags.get('network', '')
            if not network.startswith('US:'):
                return
            rank = self.rank(network)
            for member in relation.members:
                if member.type == 'w':
                    previous = way_networks.get(member.ref)
                    if previous is None or rank < self.rank(previous):
                        way_networks[member.ref] = network

        @staticmethod
        def rank(network):
            # Concurrent routes: favor mainline Interstate, then Interstate
            # variants, then other networks. Use a stable tie-break for repeats.
            return network != 'US:I', not is_interstate_route_network(network), network

    return RouteNetworks()


def cmd_extract_osm(args) -> int:
    osmium = require_module('osmium', 'osmium==4.4.0')
    prepared = require_module('shapely.prepared', 'shapely>=2')
    state_shape, original_boundary = load_boundary(args.boundary)
    prepared_state = prepared.prep(state_shape)
    output = args.output.resolve()
    work = output / 'work'
    work.mkdir(parents=True, exist_ok=True)

    handles = {name: (work / f'{name}.geojsonl').open('w') for name in VECTOR_LAYER_ORDER}
    search_path = work / 'places-candidates.jsonl'
    cache_path = work / 'washington-ultralight-nodecache.bin'
    cache_path.unlink(missing_ok=True)
    handler = None
    started = time.time()
    try:
        with search_path.open('w') as search_handle:
            handler_class = make_extractor_class(osmium)
            way_networks = {}
            handler = handler_class(state_shape, prepared_state, handles, search_handle,
                                    clip_state=not args.no_clip_state, way_route_networks=way_networks)
            idx = 'sparse_file_array,' + str(cache_path)
            print(f'[extract-osm] reading {args.osm} (two passes for ways/areas); cache={cache_path}', flush=True)
            handler.apply_file(str(args.osm), locations=True, idx=idx,
                               filters=[make_route_network_collector(osmium, way_networks)])
            if 'boundary' in handler.delegate.handles:
                handler.delegate.emit_layer_feature(
                    'boundary', state_boundary_properties(),
                    state_boundary_line_geometry(original_boundary), 5,
                )
    finally:
        for handle in handles.values():
            handle.close()

    counts = dict(handler.counts if handler else {})
    counts['seconds'] = round(time.time() - started, 1)
    counts['input'] = str(args.osm)
    counts['clipState'] = not args.no_clip_state
    write_json(output / 'washington-ultralight-extract-report.json', counts)
    # pyosmium's sparse file-backed location cache stays open while the native
    # handler object is alive. Drop the reference before cleanup; this matters
    # on Windows, where an open file cannot be unlinked.
    handler = None
    try:
        cache_path.unlink(missing_ok=True)
    except PermissionError:
        # pyosmium can keep the native sparse cache mapped until process exit
        # on Windows. The file is inside work/ and can be deleted after the
        # extractor process terminates; do not fail an otherwise complete run.
        print(f'[extract-osm] warning: node cache remains until process exit: {cache_path}', flush=True)
    print('[extract-osm] ' + json.dumps(counts, sort_keys=True), flush=True)
    return 0


# ---- Native Windows vector-tile fallback -----------------------------------
#
# Tippecanoe remains the preferred vector tiler, but upstream does not publish
# or support a native Windows binary. The fallback below uses two small,
# license-compatible Python ports of Mapbox's browser tiling primitives:
# geojson2vt (ISC) for slicing/simplification and vt2pbf (MIT) for protobuf
# encoding. It is intentionally narrow rather than a general tippecanoe clone:
# it consumes this builder's already-filtered GeoJSONL, honors per-feature
# tippecanoe.minzoom, clips only tiles intersecting the Census state polygon,
# writes gzip-compressed MVT MBTiles, and leaves PMTiles conversion/deduplexing
# to the official cross-platform go-pmtiles binary.

PYTHON_VECTOR_SHARD_ZOOM = 8
PYTHON_VECTOR_SHARD_MARGIN_DEGREES = 0.005


def geometry_coordinate_bounds(geometry: dict) -> tuple[float, float, float, float] | None:
    west = south = float('inf')
    east = north = float('-inf')
    found = False
    for point in iter_positions(geometry.get('coordinates', [])):
        lon, lat = float(point[0]), float(point[1])
        west = min(west, lon)
        east = max(east, lon)
        south = min(south, lat)
        north = max(north, lat)
        found = True
    if not found:
        return None
    return west, south, east, north


def feature_minzoom(feature: dict, default: int = 0) -> int:
    try:
        return int((feature.get('tippecanoe') or {}).get('minzoom', default))
    except Exception:
        return default


def exact_state_tile_coordinates(bounds, state_shape, minzoom: int, maxzoom: int) -> list[tuple[int, int, int]]:
    shapely_geometry = require_module('shapely.geometry', 'shapely>=2')
    coordinates = []
    for zoom in range(int(minzoom), int(maxzoom) + 1):
        x0, y0, x1, y1 = tile_range(bounds, zoom)
        for x in range(x0, x1 + 1):
            for y in range(y0, y1 + 1):
                if shapely_geometry.box(*tile_bounds(zoom, x, y)).intersects(state_shape):
                    coordinates.append((zoom, x, y))
    return sorted(coordinates)


def python_vector_tile_options(maxzoom: int, tolerance: float) -> dict:
    module = require_module('geojson2vt.geojson2vt', 'geojson2vt==1.0.1')
    options = module.get_default_options()
    options.update({
        'maxZoom': int(maxzoom),
        'indexMaxZoom': min(5, int(maxzoom)),
        'indexMaxPoints': 100000,
        'tolerance': float(tolerance),
        'extent': 4096,
        'buffer': 64,
        'lineMetrics': False,
        'promoteId': None,
        'generateId': False,
    })
    return options


def streaming_geojson2vt_index(path: Path, maxzoom: int, tolerance: float):
    """Convert GeoJSONL directly to geojson2vt's compact internal form.

    Constructing a giant FeatureCollection first would keep both the source
    nested GeoJSON and the projected/simplified representation alive at once.
    Streaming conversion lets each input geometry be released immediately after
    it is copied into geojson2vt's flat arrays. Washington is far from the
    antimeridian, so the library's world-wrapping pass is deliberately omitted.
    """
    geojson2vt_module = require_module('geojson2vt.geojson2vt', 'geojson2vt==1.0.1')
    convert_module = require_module('geojson2vt.convert', 'geojson2vt==1.0.1')
    options = python_vector_tile_options(maxzoom, tolerance)
    features = []
    input_rows = 0
    if path.is_file() and path.stat().st_size:
        with path.open('r', encoding='utf-8') as source:
            for line in source:
                if not line.strip():
                    continue
                row = json.loads(line)
                properties = row.get('properties') or {}
                # geojson2vt carries only properties into tile tags. Keep the
                # minzoom in a private property during slicing, then strip it
                # when encoding each zoom's tile.
                properties['_minzoom'] = feature_minzoom(row, 0)
                row['properties'] = properties
                convert_module.convert_feature(features, row, options, input_rows)
                input_rows += 1

    index = geojson2vt_module.GeoJsonVt.__new__(geojson2vt_module.GeoJsonVt)
    index.options = options
    index.tiles = {}
    index.tile_coords = []
    index.stats = {}
    index.total = 0
    if features:
        index.split_tile(features, 0, 0, 0)
    return index, input_rows


def sanitize_vector_tags(tags: dict) -> dict:
    clean = {}
    for key, value in (tags or {}).items():
        if key == '_minzoom' or value is None or isinstance(value, (dict, list, tuple, set)):
            continue
        if isinstance(value, float) and not math.isfinite(value):
            continue
        if isinstance(value, (str, int, float, bool)):
            clean[str(key)] = value
        else:
            clean[str(key)] = str(value)
    return clean


def filtered_geojsonvt_features(tile: dict | None, zoom: int) -> list[dict]:
    if not tile:
        return []
    output = []
    for feature in tile.get('features', []):
        tags = feature.get('tags') or {}
        try:
            minzoom = int(tags.get('_minzoom', 0))
        except Exception:
            minzoom = 0
        if minzoom > zoom:
            continue
        encoded = {
            'geometry': feature.get('geometry'),
            'type': feature.get('type'),
            'tags': sanitize_vector_tags(tags),
        }
        output.append(encoded)
    return output


def vector_geometry_cost(feature: dict) -> int:
    geometry = feature.get('geometry') or []
    if feature.get('type') == 1:
        return len(geometry)
    return sum(max(1, len(ring) // 2) for ring in geometry)


def vector_drop_priority(layer: str, tags: dict) -> int:
    """Higher is more important; low values are dropped first in overlarge tiles."""
    if layer == 'transportation':
        highway = tags.get('highway', '')
        if highway in ('motorway', 'trunk'):
            return 100
        if highway == 'primary':
            return 95
        if highway == 'secondary':
            return 90
        if highway == 'tertiary':
            return 85
        if highway and highway.endswith('_link'):
            return 78
        if tags.get('name') or tags.get('ref'):
            return 76
        if highway in ('path', 'footway', 'bridleway', 'cycleway'):
            return 68
        if highway == 'track':
            return 58
        if highway in ('residential', 'unclassified', 'road', 'living_street'):
            return 54
        return 38
    if layer == 'water':
        if tags.get('waterway') == 'river':
            return 92
        if tags.get('name'):
            return 84
        if tags.get('waterway') == 'canal':
            return 78
        if tags.get('water') in ('lake', 'reservoir', 'river', 'bay', 'strait', 'sound', 'sea', 'ocean'):
            return 76
        return 58
    if layer == 'landcover':
        if tags.get('natural') == 'glacier':
            return 78
        if tags.get('landuse') == 'forest' or tags.get('natural') == 'wood':
            return 56
        return 42
    if layer == 'place':
        place = tags.get('place', '')
        if place == 'city':
            return 100
        if place == 'town':
            return 92
        if place in ('village', 'hamlet'):
            return 82
        if tags.get('poi_class') in ('peak', 'trailhead', 'campsite', 'taco_bell'):
            return 74
        return 40
    return 50


def encode_mvt_layers(layer_features: dict[str, list[dict]]):
    tile_module = require_module('vt2pbf', 'vt2pbf==0.2.1')
    tile = tile_module.Tile(extend=4096)
    feature_count = 0
    for layer in sorted(layer_features):
        features = layer_features[layer]
        if features:
            tile.add_layer(layer, features)
            feature_count += len(features)
    if not feature_count:
        return None, 0
    return tile.serialize_to_bytestring(), feature_count


def encode_capped_vector_tile(layer_features: dict[str, list[dict]], maximum_tile_bytes: int) -> tuple[bytes | None, dict]:
    """Encode one tile, deterministically shedding low-priority detail if needed.

    This is intentionally conservative: the configured byte budget is applied
    to gzip-compressed MVT bytes. Tippecanoe's exact density algorithm is not
    reproducible in the browser-derived slicer, but the ultralight contract only
    requires that dense tiles shed detail rather than grow beyond z13.
    """
    stats = {
        'featuresWritten': 0, 'featuresDropped': 0, 'trimmed': False,
        'oversized': False, 'compressedBytes': 0,
    }
    raw, feature_count = encode_mvt_layers(layer_features)
    if raw is None:
        return None, stats
    compressed = gzip.compress(raw, compresslevel=6)
    stats['featuresWritten'] = feature_count
    stats['compressedBytes'] = len(compressed)
    if len(compressed) <= maximum_tile_bytes:
        return compressed, stats

    entries = []
    for layer in sorted(layer_features):
        for order, feature in enumerate(layer_features[layer]):
            tags = feature.get('tags') or {}
            entries.append({
                'layer': layer, 'order': order, 'feature': feature,
                'priority': vector_drop_priority(layer, tags),
                'cost': vector_geometry_cost(feature),
            })
    # Within the same priority, expensive geometry is shed before tiny labels;
    # input order is retained as a deterministic final tiebreaker.
    drop_order = sorted(
        range(len(entries)),
        key=lambda index: (entries[index]['priority'], -entries[index]['cost'], entries[index]['layer'], entries[index]['order']),
    )
    dropped = set()
    compressed = b''
    for _round in range(16):
        active = [entry for index, entry in enumerate(entries) if index not in dropped]
        regrouped = {layer: [] for layer in layer_features}
        for entry in sorted(active, key=lambda item: (item['layer'], item['order'])):
            regrouped[entry['layer']].append(entry['feature'])
        raw, active_count = encode_mvt_layers(regrouped)
        if raw is None:
            return None, stats
        compressed = gzip.compress(raw, compresslevel=6)
        stats['compressedBytes'] = len(compressed)
        stats['featuresWritten'] = active_count
        stats['featuresDropped'] = len(dropped)
        stats['trimmed'] = bool(dropped)
        if len(compressed) <= maximum_tile_bytes:
            return compressed, stats
        remaining = len(entries) - len(dropped)
        if remaining <= 1 or len(dropped) >= int(len(entries) * 0.9):
            break
        # Drop a larger batch when the tile is far over budget so rare dense
        # tiles do not spend most of the build re-encoding one feature at a time.
        over_ratio = len(compressed) / max(1, maximum_tile_bytes)
        fraction = min(0.45, max(0.10, (over_ratio - 1.0) / over_ratio + 0.05))
        count = max(1, int(math.ceil(remaining * fraction)))
        count = min(count, remaining - 1)
        for index in drop_order[len(dropped):len(dropped) + count]:
            dropped.add(index)

    stats['oversized'] = True
    stats['trimmed'] = bool(dropped)
    stats['featuresDropped'] = len(dropped)
    return compressed, stats


def geojsonvt_tile_key(zoom: int, x: int, y: int) -> int:
    # Same compact key as geojson2vt.to_Id; reproduced here so encoded max-zoom
    # leaves can be evicted without depending on a non-exported library helper.
    return (((1 << zoom) * y + x) * 32) + zoom


def write_vector_tile_shard(indexes: dict[str, object], tiles: list[tuple[int, int, int]], database_path: Path,
                            maximum_tile_bytes: int) -> dict:
    database_path.parent.mkdir(parents=True, exist_ok=True)
    database_path.unlink(missing_ok=True)
    maximum_output_zoom = max((tile[0] for tile in tiles), default=0)
    db = sqlite3.connect(database_path)
    stats = {
        'candidateTiles': len(tiles), 'encodedTiles': 0, 'emptyTiles': 0,
        'featuresWritten': 0, 'featuresDropped': 0, 'trimmedTiles': 0,
        'oversizedTiles': 0, 'maxCompressedTileBytes': 0,
    }
    try:
        db.execute('CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB)')
        db.execute('CREATE UNIQUE INDEX tile_index ON tiles(zoom_level,tile_column,tile_row)')
        pending = 0
        for zoom, x, y in tiles:
            layer_features = {}
            has_features = False
            for layer in sorted(indexes):
                features = filtered_geojsonvt_features(indexes[layer].get_tile(zoom, x, y), zoom)
                layer_features[layer] = features
                has_features = has_features or bool(features)
            if zoom == maximum_output_zoom:
                # A max-zoom leaf is never an ancestor of another output tile.
                # geojson2vt otherwise retains both transformed tile geometry
                # and the leaf's clipped source geometry, roughly doubling peak
                # memory in dense z13 shards. Evict empty and nonempty leaves.
                key = geojsonvt_tile_key(zoom, x, y)
                for index in indexes.values():
                    index.tiles.pop(key, None)
            if not has_features:
                stats['emptyTiles'] += 1
                continue
            compressed, tile_stats = encode_capped_vector_tile(layer_features, maximum_tile_bytes)
            if compressed is None:
                stats['emptyTiles'] += 1
                continue
            row_y = (1 << zoom) - 1 - y  # MBTiles uses TMS rows; PMTiles/XYZ conversion flips them back.
            db.execute('INSERT INTO tiles VALUES(?,?,?,?)', (zoom, x, row_y, compressed))
            pending += 1
            stats['encodedTiles'] += 1
            stats['featuresWritten'] += tile_stats['featuresWritten']
            stats['featuresDropped'] += tile_stats['featuresDropped']
            stats['trimmedTiles'] += 1 if tile_stats['trimmed'] else 0
            stats['oversizedTiles'] += 1 if tile_stats['oversized'] else 0
            stats['maxCompressedTileBytes'] = max(stats['maxCompressedTileBytes'], tile_stats['compressedBytes'])
            if pending >= 500:
                db.commit()
                pending = 0
        db.commit()
    finally:
        db.close()
    stats['bytes'] = database_path.stat().st_size if database_path.is_file() else 0
    return stats


def python_vector_shard_worker(task: dict) -> dict:
    layers = task['layers']
    indexes = {}
    input_rows = {}
    for layer in sorted(layers):
        index, rows = streaming_geojson2vt_index(
            Path(layers[layer]), int(task['detailZoom']), float(task['tolerance'])
        )
        indexes[layer] = index
        input_rows[layer] = rows
    tiles = [tuple(tile) for tile in task['tiles']]
    stats = write_vector_tile_shard(
        indexes, tiles, Path(task['database']), int(task['maximumTileBytes'])
    )
    stats['inputRows'] = input_rows
    stats['shard'] = task['name']
    stats['database'] = task['database']
    return stats


def clip_feature_to_shape(feature: dict, shape, prepared_shape=None, *, preserve_polygon=False) -> dict | None:
    geometry = feature.get('geometry') or {}
    if preserve_polygon:
        clipped = clip_boundary_polygon(geometry, shape, prepared_shape)
    else:
        clipped = clip_geometry_to_state(geometry, shape, prepared_shape)
    if clipped is None:
        return None
    output = dict(feature)
    output['geometry'] = clipped if preserve_polygon else round_geometry(clipped, 5)
    return output


def prepare_python_vector_inputs(layer_paths: dict[str, Path], preparation_dir: Path,
                                 bounds, state_shape) -> dict:
    shapely_geometry = require_module('shapely.geometry', 'shapely>=2')
    prepared_module = require_module('shapely.prepared', 'shapely>=2')
    shard_zoom = PYTHON_VECTOR_SHARD_ZOOM
    x0, y0, x1, y1 = tile_range(bounds, shard_zoom)
    shard_keys = sorted(
        (x, y)
        for x in range(x0, x1 + 1)
        for y in range(y0, y1 + 1)
        if shapely_geometry.box(*tile_bounds(shard_zoom, x, y)).intersects(state_shape)
    )
    shard_set = set(shard_keys)
    preparation_dir.mkdir(parents=True, exist_ok=True)
    low_dir = preparation_dir / 'low'
    low_dir.mkdir(parents=True, exist_ok=True)
    shard_dirs = {}
    for x, y in shard_keys:
        directory = preparation_dir / 'shards' / f'z{shard_zoom}-{x}-{y}'
        directory.mkdir(parents=True, exist_ok=True)
        shard_dirs[(x, y)] = directory

    handles = {}
    counts = {
        'inputRows': {}, 'lowRows': {}, 'shardRowReferences': {}, 'shardUniqueRows': {},
        'clippedCrossingRows': 0, 'geometrylessRows': 0, 'fields': {},
    }

    def handle_for(kind: str, layer: str, key=None):
        handle_key = (kind, layer, key)
        if handle_key not in handles:
            if kind == 'low':
                path = low_dir / f'{layer}.geojsonl'
            else:
                path = shard_dirs[key] / f'{layer}.geojsonl'
            handles[handle_key] = path.open('w', encoding='utf-8', newline='')
        return handles[handle_key]

    try:
        for layer in sorted(layer_paths):
            path = Path(layer_paths[layer])
            counts['inputRows'][layer] = 0
            counts['lowRows'][layer] = 0
            counts['shardRowReferences'][layer] = 0
            counts['shardUniqueRows'][layer] = 0
            counts['fields'][layer] = set()
            if not path.is_file():
                continue
            with path.open('r', encoding='utf-8') as source:
                for line in source:
                    if not line.strip():
                        continue
                    feature = json.loads(line)
                    counts['inputRows'][layer] += 1
                    counts['fields'][layer].update((feature.get('properties') or {}).keys())
                    minzoom = feature_minzoom(feature, 0)
                    if minzoom <= min(7, 13):
                        handle_for('low', layer).write(line if line.endswith('\n') else line + '\n')
                        counts['lowRows'][layer] += 1
                    bbox = geometry_coordinate_bounds(feature.get('geometry') or {})
                    if bbox is None:
                        counts['geometrylessRows'] += 1
                        continue
                    west, south, east, north = bbox
                    margin = PYTHON_VECTOR_SHARD_MARGIN_DEGREES
                    tx0, ty0, tx1, ty1 = tile_range(
                        (west - margin, south - margin, east + margin, north + margin), shard_zoom
                    )
                    intersecting = sorted(shard_set.intersection(
                        (x, y) for x in range(tx0, tx1 + 1) for y in range(ty0, ty1 + 1)
                    ))
                    if not intersecting:
                        continue
                    counts['shardUniqueRows'][layer] += 1
                    wholly_inside_one = False
                    if len(intersecting) == 1:
                        key = intersecting[0]
                        core = tile_bounds(shard_zoom, key[0], key[1])
                        wholly_inside_one = (
                            core[0] <= west and core[2] >= east and core[1] <= south and core[3] >= north
                        )
                    if wholly_inside_one:
                        handle_for('shard', layer, key).write(line if line.endswith('\n') else line + '\n')
                        counts['shardRowReferences'][layer] += 1
                        continue

                    for key in intersecting:
                        core = tile_bounds(shard_zoom, key[0], key[1])
                        expanded = (
                            core[0] - margin, core[1] - margin,
                            core[2] + margin, core[3] + margin,
                        )
                        if east < expanded[0] or west > expanded[2] or north < expanded[1] or south > expanded[3]:
                            continue
                        shard_shape = shapely_geometry.box(*expanded)
                        prepared_shard = prepared_module.prep(shard_shape)
                        clipped_feature = clip_feature_to_shape(
                            feature, shard_shape, prepared_shard, preserve_polygon=layer == 'boundary',
                        )
                        if clipped_feature is None:
                            continue
                        if clipped_feature is feature or clipped_feature.get('geometry') == feature.get('geometry'):
                            handle_for('shard', layer, key).write(line if line.endswith('\n') else line + '\n')
                        else:
                            write_feature(handle_for('shard', layer, key), clipped_feature)
                            counts['clippedCrossingRows'] += 1
                        counts['shardRowReferences'][layer] += 1
    finally:
        for handle in handles.values():
            handle.close()

    # Touch empty files for missing layer/shard combinations so worker task
    # construction remains simple and empty inputs are explicit.
    for layer in sorted(layer_paths):
        (low_dir / f'{layer}.geojsonl').touch(exist_ok=True)
        for directory in shard_dirs.values():
            (directory / f'{layer}.geojsonl').touch(exist_ok=True)

    serializable_counts = dict(counts)
    serializable_counts['fields'] = {layer: sorted(values) for layer, values in counts['fields'].items()}
    serializable_counts['shardZoom'] = shard_zoom
    serializable_counts['shards'] = [list(key) for key in shard_keys]
    write_json(preparation_dir / 'preparation-report.json', serializable_counts)
    return {
        'shardZoom': shard_zoom,
        'shardKeys': shard_keys,
        'lowDir': low_dir,
        'shardDirs': shard_dirs,
        'fields': serializable_counts['fields'],
        'counts': serializable_counts,
    }


def vector_shard_ancestor(zoom: int, x: int, y: int, shard_zoom: int) -> tuple[int, int]:
    shift = zoom - shard_zoom
    return x >> shift, y >> shift


def merge_python_vector_mbtiles(shard_databases: list[Path], output: Path, metadata: dict) -> dict:
    output.parent.mkdir(parents=True, exist_ok=True)
    output.unlink(missing_ok=True)
    db = sqlite3.connect(output)
    try:
        db.execute('PRAGMA journal_mode=MEMORY')
        db.execute('PRAGMA synchronous=OFF')
        db.execute('CREATE TABLE metadata (name TEXT, value TEXT)')
        db.execute('CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB)')
        db.execute('CREATE UNIQUE INDEX tile_index ON tiles(zoom_level,tile_column,tile_row)')
        db.executemany('INSERT INTO metadata VALUES(?,?)', sorted((str(key), str(value)) for key, value in metadata.items()))
        inserted = 0
        input_tiles = 0
        for shard in shard_databases:
            if not Path(shard).is_file() or not Path(shard).stat().st_size:
                continue
            db.execute('ATTACH DATABASE ? AS shard', (str(shard),))
            try:
                count = db.execute('SELECT COUNT(*) FROM shard.tiles').fetchone()[0]
                input_tiles += count
                db.execute('INSERT OR IGNORE INTO tiles SELECT zoom_level,tile_column,tile_row,tile_data FROM shard.tiles')
                inserted += int(db.total_changes)
                db.commit()
            finally:
                db.execute('DETACH DATABASE shard')
        db.commit()
        result = db.execute('PRAGMA quick_check').fetchone()
        if result != ('ok',):
            raise RuntimeError(f'{output} quick_check failed: {result}')
        tile_count = db.execute('SELECT COUNT(*) FROM tiles').fetchone()[0]
    finally:
        db.close()
    return {
        'mbtiles': str(output), 'bytes': output.stat().st_size, 'sha256': sha256(output),
        'tiles': tile_count, 'inputTiles': input_tiles,
    }


def build_python_vector_mbtiles(layer_paths: dict[str, Path], output: Path, work_dir: Path,
                                profile: dict, boundary_path: Path, zoom_min: int, zoom_max: int,
                                metadata: dict, maximum_tile_bytes: int, workers: int,
                                tolerance: float, report_path: Path | None = None) -> dict:
    """Build gzip-compressed MVT MBTiles without tippecanoe.

    z8 is the spatial ownership boundary. Every output tile z8+ has exactly one
    z8 ancestor, so z8 shards can be built in parallel without duplicate rows.
    z5-z7 are small enough to build as one low-zoom shard; only features whose
    declared minzoom can appear at those zooms are copied into that input.
    """
    require_module('geojson2vt.geojson2vt', 'geojson2vt==1.0.1')
    require_module('vt2pbf', 'vt2pbf==0.2.1')
    started = time.time()
    state_shape, _ = load_boundary(boundary_path)
    bounds = profile_bounds(profile)
    if work_dir.exists():
        shutil.rmtree(work_dir)
    work_dir.mkdir(parents=True, exist_ok=True)

    preparation = prepare_python_vector_inputs(layer_paths, work_dir / 'inputs', bounds, state_shape)
    all_tiles = exact_state_tile_coordinates(bounds, state_shape, zoom_min, zoom_max)
    shard_zoom = int(preparation['shardZoom'])
    low_tiles = [tile for tile in all_tiles if tile[0] < shard_zoom]
    high_tiles = [tile for tile in all_tiles if tile[0] >= shard_zoom]
    by_shard = {}
    for zoom, x, y in high_tiles:
        key = vector_shard_ancestor(zoom, x, y, shard_zoom)
        by_shard.setdefault(key, []).append((zoom, x, y))

    tasks = []
    if low_tiles:
        low_layers = {layer: preparation['lowDir'] / f'{layer}.geojsonl' for layer in sorted(layer_paths)}
        low_detail_zoom = max(tile[0] for tile in low_tiles)
        tasks.append({
            'name': 'low-z5-z7', 'layers': low_layers, 'tiles': low_tiles,
            'database': str(work_dir / 'low.mbtiles-shard'),
            'detailZoom': low_detail_zoom, 'tolerance': tolerance,
            'maximumTileBytes': maximum_tile_bytes,
        })
    for key, tiles in sorted(by_shard.items()):
        directory = preparation['shardDirs'].get(tuple(key))
        if directory is None:
            continue
        shard_layers = {layer: directory / f'{layer}.geojsonl' for layer in sorted(layer_paths)}
        if not any(path.is_file() and path.stat().st_size for path in shard_layers.values()):
            continue
        tasks.append({
            'name': f'z{shard_zoom}-{key[0]}-{key[1]}', 'layers': shard_layers, 'tiles': tiles,
            'database': str(work_dir / f'z{shard_zoom}-{key[0]}-{key[1]}.mbtiles-shard'),
            'detailZoom': zoom_max, 'tolerance': tolerance,
            'maximumTileBytes': maximum_tile_bytes,
        })

    print(f'[python-vector] prepared {len(tasks)} shard task(s), {len(all_tiles)} candidate tiles', flush=True)
    shard_stats = []
    worker_count = max(1, int(workers))
    if len(tasks) == 1 or worker_count == 1:
        for task in tasks:
            shard_stats.append(python_vector_shard_worker(task))
    else:
        with concurrent.futures.ProcessPoolExecutor(max_workers=min(worker_count, len(tasks))) as pool:
            for result in pool.map(python_vector_shard_worker, tasks):
                shard_stats.append(result)

    databases = [Path(item['database']) for item in shard_stats]
    merge = merge_python_vector_mbtiles(databases, output, metadata)
    totals = {
        'tiler': 'python-geojson2vt-vt2pbf',
        'candidateTiles': sum(item['candidateTiles'] for item in shard_stats),
        'encodedTiles': sum(item['encodedTiles'] for item in shard_stats),
        'emptyTiles': sum(item['emptyTiles'] for item in shard_stats),
        'featuresWritten': sum(item['featuresWritten'] for item in shard_stats),
        'featuresDropped': sum(item['featuresDropped'] for item in shard_stats),
        'trimmedTiles': sum(item['trimmedTiles'] for item in shard_stats),
        'oversizedTiles': sum(item['oversizedTiles'] for item in shard_stats),
        'maxCompressedTileBytes': max((item['maxCompressedTileBytes'] for item in shard_stats), default=0),
        'maximumTileBytes': maximum_tile_bytes,
        'workers': min(worker_count, len(tasks)), 'shards': len(tasks),
        'inputRows': {},
        'preparation': preparation['counts'],
        'merge': merge,
        'seconds': round(time.time() - started, 1),
    }
    for item in shard_stats:
        for layer, rows in item.get('inputRows', {}).items():
            totals['inputRows'][layer] = totals['inputRows'].get(layer, 0) + rows
    if report_path:
        write_json(report_path, {'summary': totals, 'shards': shard_stats})
    print('[python-vector] ' + json.dumps(totals, sort_keys=True), flush=True)
    return totals


def executable_available(command) -> bool:
    text = str(command)
    if not text:
        return False
    path = Path(text)
    if path.is_absolute() or os.sep in text or (os.altsep and os.altsep in text):
        return path.is_file()
    return shutil.which(text) is not None


def convert_mbtiles_to_pmtiles(pmtiles_cli, mbtiles: Path, archive: Path) -> None:
    archive.unlink(missing_ok=True)
    convert = [str(pmtiles_cli), 'convert', str(mbtiles), str(archive)]
    print('+ ' + shlex.join(convert), flush=True)
    subprocess.run(convert, check=True)


def cmd_tile_base(args) -> int:
    profile = load_json(args.profile)
    west, south, east, north = profile_bounds(profile)
    output = args.output.resolve()
    work = output / 'work'
    layers = {name: work / f'{name}.geojsonl' for name in REQUIRED_BASE_LAYERS}
    missing = [str(path) for path in layers.values() if not path.is_file() or path.stat().st_size == 0]
    if missing:
        raise SystemExit('Missing or empty extracted layer files: ' + ', '.join(missing))
    for name in OPTIONAL_BASE_LAYERS:
        path = work / f'{name}.geojsonl'
        if path.is_file() and path.stat().st_size > 0:
            layers[name] = path

    zooms = profile['zooms']['base']
    max_tile_bytes = int(profile['tileBudgets']['baseMaximumTileBytes'])
    simplification = str(profile['tileBudgets'].get('baseSimplification', 2.0))
    mbtiles = output / 'washington-ultralight-base.mbtiles'
    archive = output / 'washington-ultralight-base.pmtiles'
    requested_tiler = getattr(args, 'vector_tiler', 'auto')
    if requested_tiler == 'auto':
        tiler = 'tippecanoe' if executable_available(args.tippecanoe) else 'python'
    else:
        tiler = requested_tiler

    if tiler == 'python':
        tolerance = float(profile['tileBudgets'].get('baseSimplification', 2.0))
        vector_layers = [
            {
                'id': 'transportation', 'minzoom': zooms['min'], 'maxzoom': zooms['max'],
                'fields': {name: 'String' for name in (
                    'highway', 'name', 'ref', 'surface', 'sac_scale', 'trail_visibility',
                    'access', 'foot', 'bridge', 'tunnel', 'label', 'network', 'interstate'
                )},
            },
            {
                'id': 'water', 'minzoom': zooms['min'], 'maxzoom': zooms['max'],
                'fields': {name: 'String' for name in ('waterway', 'natural', 'water', 'name', 'intermittent', 'salt', 'label')},
            },
            {
                'id': 'landcover', 'minzoom': zooms['min'], 'maxzoom': zooms['max'],
                'fields': {name: 'String' for name in ('natural', 'landuse', 'name', 'label')},
            },
            {
                'id': 'place', 'minzoom': zooms['min'], 'maxzoom': zooms['max'],
                'fields': {name: 'String' for name in (
                    'name', 'kind', 'poi_class', 'ele', 'place', 'amenity', 'tourism',
                    'brand', 'brand:wikidata', 'cuisine', 'label'
                )},
            },
        ]
        if 'boundary' in layers:
            vector_layers.append({
                'id': 'boundary', 'minzoom': zooms['min'], 'maxzoom': zooms['max'],
                'fields': {name: 'String' for name in (*BOUNDARY_SOURCE_FIELDS, 'kind', 'label')},
            })
        metadata = {
            'name': 'Washington Ultralight',
            'description': 'TrailMap Washington ultralight vector basemap from OpenStreetMap',
            'attribution': 'Map data © OpenStreetMap contributors',
            'format': 'pbf', 'compression': 'gzip', 'type': 'overlay', 'version': '2',
            'minzoom': str(zooms['min']), 'maxzoom': str(zooms['max']),
            'bounds': f'{west},{south},{east},{north}',
            'center': f'{(west + east) / 2},{(south + north) / 2},{zooms["min"]}',
            'scheme': 'tms',
            'generator': 'build_washington_ultralight.py python-geojson2vt-vt2pbf',
            'json': json.dumps({'vector_layers': vector_layers}, separators=(',', ':')),
        }
        print('[tile-base] tippecanoe unavailable/not selected; using native Python vector fallback', flush=True)
        build_python_vector_mbtiles(
            layers, mbtiles, output / 'washington-ultralight-base-python-vector-work',
            profile, args.boundary, int(zooms['min']), int(zooms['max']), metadata,
            max_tile_bytes, int(getattr(args, 'vector_workers', 4)), tolerance,
            output / 'washington-ultralight-base-python-vector-report.json',
        )
        convert_mbtiles_to_pmtiles(args.pmtiles, mbtiles, archive)
        print(f'[tile-base] wrote {archive} ({archive.stat().st_size:,} bytes)', flush=True)
        return 0
    if tiler != 'tippecanoe':
        raise SystemExit(f'Unknown vector tiler {requested_tiler!r}')

    command = [
        str(args.tippecanoe), '-o', str(mbtiles), '--force',
        '--name=Washington Ultralight',
        '--description=TrailMap Washington ultralight vector basemap from OpenStreetMap',
        '--attribution=Map data © OpenStreetMap contributors',
        '--minimum-zoom', str(zooms['min']), '--maximum-zoom', str(zooms['max']),
        f'--clip-bounding-box={west},{south},{east},{north}',
        '--detect-shared-borders', '--drop-densest-as-needed',
        # Do not use --extend-zooms-if-still-dropping: the ultralight contract
        # hard-caps vector output at z13 even if dense urban tiles shed detail.
        f'--maximum-tile-bytes={max_tile_bytes}',
        f'--simplification={simplification}', '--simplify-only-low-zooms',
    ]
    for name, path in layers.items():
        layer_spec = json.dumps({'file': str(path), 'layer': name}, separators=(',', ':'))
        command.append(f'--named-layer={layer_spec}')
    print('+ ' + shlex.join(command), flush=True)
    subprocess.run(command, check=True)
    convert_mbtiles_to_pmtiles(args.pmtiles, mbtiles, archive)
    print(f'[tile-base] wrote {archive} ({archive.stat().st_size:,} bytes)', flush=True)
    return 0


def cmd_terrain(args) -> int:
    profile = load_json(args.profile)
    zooms = profile['zooms']['terrain']
    output = args.output.resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    command = [
        str(args.pmtiles_cli), 'extract',
        f'--region={args.boundary}',
        f'--maxzoom={zooms["max"]}',
        f'--download-threads={args.download_threads}',
    ]
    if int(zooms['min']) > 0:
        # Prefer a complete z0..maxzoom subpyramid. A positive minzoom is a
        # partial-pyramid extract and can cost many extra source requests.
        command.append(f'--minzoom={zooms["min"]}')
    if args.dry_run:
        command.append('--dry-run')
    command.extend([str(args.source), str(output)])
    print('[terrain] exact command:')
    print(shlex.join(command))
    if not args.execute:
        print('[terrain] not executed; pass --execute after reviewing size/network impact')
        return 0
    if output.exists() and not args.force:
        raise SystemExit(f'{output} already exists; pass --force to replace it')
    output.unlink(missing_ok=True)
    attribution_path = output.parent / 'mapterhorn-attribution.json'
    if not args.dry_run:
        # Fetch the small legal/source snapshot before the large tile transfer
        # so an attribution-endpoint failure does not strand a completed
        # hundred-megabyte extraction in a failed component state.
        attribution_url = 'https://download.mapterhorn.com/attribution.json'
        print(f'[terrain] fetching source attribution snapshot {attribution_url}', flush=True)
        # Cloudflare currently rejects Python's default urllib user agent with
        # HTTP 403 even though the public object is small and curl/pmtiles can
        # read it. Identify the build explicitly instead of requiring users to
        # stage this legal/source snapshot through a second tool.
        attribution_request = urllib.request.Request(
            attribution_url,
            headers={'User-Agent': 'TrailMap-washington-ultralight-build/1.0'},
        )
        with urllib.request.urlopen(attribution_request, timeout=30) as response:
            attribution_path.write_bytes(response.read())
        print(f'[terrain] wrote {attribution_path} ({attribution_path.stat().st_size:,} bytes)', flush=True)
    subprocess.run(command, check=True)
    if output.exists():
        print(f'[terrain] wrote {output} ({output.stat().st_size:,} bytes)', flush=True)
    return 0


def cmd_places(args) -> int:
    output = args.output.resolve()
    candidates_path = output / 'work' / 'places-candidates.jsonl'
    if not candidates_path.is_file():
        raise SystemExit(f'Missing {candidates_path}; run extract-osm first')
    destination = args.places.resolve()
    destination.parent.mkdir(parents=True, exist_ok=True)

    priorities = {
        'place': 70, 'peak': 60, 'water': 55, 'river': 52, 'stream': 45,
        'trail': 40, 'road': 35, 'saddle': 30, 'viewpoint': 25,
        'campsite': 20, 'trailhead': 20, 'spring': 18, 'waterfall': 18,
        'taco_bell': 15, 'lodge': 14, 'visitor_center': 14, 'shelter': 10,
    }
    best = {}
    counts = {'rows': 0, 'inputRows': 0, 'tacoBell': 0}
    aliases_by_key = {}

    def dedupe_key(kind: str, normalized: str, lon: float, lat: float):
        if kind in ('trail', 'road', 'river', 'stream'):
            return (kind, normalized)
        if kind == 'taco_bell':
            # Branch-level search is an explicit product requirement. Do not
            # collapse nearby restaurants into one statewide or neighborhood
            # row; roughly 10 m quantization dedupes node/building representations
            # of the same branch without merging distinct neighboring branches.
            return (kind, normalized, round(lon, 4), round(lat, 4))
        # At Washington latitudes, three decimal degrees is approximately a
        # 75 x 111 m grid: enough to collapse duplicate node/area POI mappings
        # without the approximately 1 km collisions caused by two decimals.
        return (kind, normalized, round(lon, 3), round(lat, 3))

    with candidates_path.open() as source:
        for line in source:
            if not line.strip():
                continue
            counts['inputRows'] += 1
            row = json.loads(line)
            name = str(row.get('name') or '').strip()
            normalized = normalize_place(name)
            if not normalized:
                continue
            lon, lat = float(row['lon']), float(row['lat'])
            if not (args.bounds[0] <= lon <= args.bounds[2] and args.bounds[1] <= lat <= args.bounds[3]):
                continue
            kind = str(row.get('kind') or 'place')
            key = dedupe_key(kind, normalized, lon, lat)
            priority = priorities.get(kind, 10)
            current = best.get(key)
            candidate = (priority, name, normalized, lon, lat, kind)
            if current is None or priority > current[0] or (priority == current[0] and len(name) < len(current[1])):
                best[key] = candidate
            aliases_by_key.setdefault(key, set()).update(row.get('aliases') or [])

    rows = sorted(best.values(), key=lambda row: (row[2], row[1]))
    tmp = destination.with_suffix('.building.sqlite')
    tmp.unlink(missing_ok=True)
    db = sqlite3.connect(tmp)
    try:
        db.executescript('''
            CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
            CREATE TABLE places(id INTEGER PRIMARY KEY, name TEXT NOT NULL,
                normalized TEXT NOT NULL, lon REAL NOT NULL, lat REAL NOT NULL);
            CREATE INDEX places_normalized ON places(normalized);
            CREATE INDEX places_name ON places(name);
            CREATE TABLE place_categories(place_id INTEGER PRIMARY KEY, kind TEXT NOT NULL);
            CREATE TABLE place_aliases(place_id INTEGER NOT NULL, alias TEXT NOT NULL,
                normalized TEXT NOT NULL, PRIMARY KEY(place_id, normalized));
            CREATE INDEX place_aliases_normalized ON place_aliases(normalized);
        ''')
        meta = {
            'schemaVersion': '1', 'regionID': 'washington-ultralight', 'packKind': 'ultralight',
            'profileVersion': '1', 'generatedAt': time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()),
        }
        db.executemany('INSERT INTO meta VALUES(?,?)', sorted(meta.items()))
        for row in rows:
            priority, name, normalized, lon, lat, kind = row
            cursor = db.execute('INSERT INTO places(name,normalized,lon,lat) VALUES(?,?,?,?)', (name, normalized, lon, lat))
            place_id = int(cursor.lastrowid)
            db.execute('INSERT INTO place_categories VALUES(?,?)', (place_id, kind))
            key = dedupe_key(kind, normalized, lon, lat)
            for alias in sorted(aliases_by_key.get(key, ())):
                alias_normalized = normalize_place(alias)
                if alias_normalized and alias_normalized != normalized:
                    db.execute('INSERT OR IGNORE INTO place_aliases VALUES(?,?,?)', (place_id, alias, alias_normalized))
            counts['rows'] += 1
            if kind == 'taco_bell':
                counts['tacoBell'] += 1
        db.commit()
        result = db.execute('PRAGMA quick_check').fetchone()
        if result != ('ok',):
            raise RuntimeError(f'places.sqlite quick_check failed: {result}')
    finally:
        db.close()
    tmp.replace(destination)
    counts['bytes'] = destination.stat().st_size
    counts['sha256'] = sha256(destination)
    write_json(output / 'washington-ultralight-places-report.json', counts)
    print('[places] ' + json.dumps(counts, sort_keys=True), flush=True)
    return 0


def mbtiles_scheme(db: sqlite3.Connection) -> str:
    try:
        row = db.execute("SELECT value FROM metadata WHERE name='scheme'").fetchone()
        if row and str(row[0]).lower() == 'xyz':
            return 'xyz'
    except sqlite3.Error:
        pass
    return 'tms'


def zxy_to_tileid(zoom: int, x: int, y: int) -> int:
    """PMTiles v3 Hilbert TileID for XYZ coordinates."""
    if zoom < 0 or x < 0 or y < 0 or x >= (1 << zoom) or y >= (1 << zoom):
        raise ValueError(f'invalid tile coordinate z{zoom}/{x}/{y}')
    # Sum of all tiles at zooms below this one: 1 + 4 + ... + 4^(z-1).
    acc = ((1 << (2 * zoom)) - 1) // 3
    n = 1 << zoom
    distance = 0
    scale = n >> 1
    while scale:
        rx = 1 if x & scale else 0
        ry = 1 if y & scale else 0
        distance += scale * scale * ((3 * rx) ^ ry)
        if ry == 0:
            if rx == 1:
                x = n - 1 - x
                y = n - 1 - y
            x, y = y, x
        scale >>= 1
    return acc + distance


def _read_varint(buffer: bytes, position: int) -> tuple[int, int]:
    result = 0
    shift = 0
    while True:
        if position >= len(buffer) or shift > 70:
            raise ValueError('truncated or invalid PMTiles varint')
        byte = buffer[position]
        position += 1
        result |= (byte & 0x7F) << shift
        if not byte & 0x80:
            return result, position
        shift += 7


def decode_pmtiles_directory(buffer: bytes) -> list[tuple[int, int, int, int]]:
    """Decode a PMTiles directory to (tile_id, offset, length, run_length)."""
    count, position = _read_varint(buffer, 0)
    entries = []
    last_id = 0
    for _ in range(count):
        delta, position = _read_varint(buffer, position)
        last_id += delta
        entries.append([last_id, 0, 0, 0])
    for index in range(count):
        entries[index][3], position = _read_varint(buffer, position)
    for index in range(count):
        entries[index][2], position = _read_varint(buffer, position)
    for index in range(count):
        encoded, position = _read_varint(buffer, position)
        if encoded == 0 and index > 0:
            entries[index][1] = entries[index - 1][1] + entries[index - 1][2]
        else:
            entries[index][1] = encoded - 1
    return [tuple(entry) for entry in entries]


def parse_pmtiles_header(header: bytes) -> dict:
    if len(header) != 127 or header[:7] != b'PMTiles' or header[7] != 3:
        raise ValueError('not a complete PMTiles v3 header')
    (
        root_offset, root_length,
        metadata_offset, metadata_length,
        leaf_offset, leaf_length,
        tile_data_offset, tile_data_length,
    ) = struct.unpack_from('<8Q', header, 8)
    return {
        'root_offset': root_offset, 'root_length': root_length,
        'metadata_offset': metadata_offset, 'metadata_length': metadata_length,
        'leaf_offset': leaf_offset, 'leaf_length': leaf_length,
        'tile_data_offset': tile_data_offset, 'tile_data_length': tile_data_length,
        'internal_compression': header[97], 'tile_compression': header[98],
        'tile_type': header[99], 'minzoom': header[100], 'maxzoom': header[101],
    }


def decompress_pmtiles(data: bytes, compression: int, label: str = 'directory') -> bytes:
    if compression == 1:
        return data
    if compression == 2:
        return gzip.decompress(data)
    if compression == 3:
        try:
            brotli = importlib.import_module('brotli')
        except ImportError as exc:
            raise RuntimeError(f'PMTiles {label} uses brotli compression; install brotli') from exc
        return brotli.decompress(data)
    if compression == 4:
        try:
            zstandard = importlib.import_module('zstandard')
        except ImportError as exc:
            raise RuntimeError(f'PMTiles {label} uses zstd compression; install zstandard') from exc
        return zstandard.ZstdDecompressor().decompress(data)
    raise RuntimeError(f'PMTiles {label} uses unknown compression enum {compression}')


def pmtiles_entry_lookup(entries, tile_id: int):
    """Return the covering PMTiles entry, whether tile or leaf pointer."""
    if not entries:
        return None
    ids = [entry[0] for entry in entries]
    index = bisect.bisect_right(ids, tile_id) - 1
    if index < 0:
        return None
    entry = entries[index]
    if entry[3] == 0:
        return entry
    if tile_id < entry[0] + entry[3]:
        return entry
    return None


class PMTilesReader:
    """Small read-only PMTiles v3 client for local raster terrain archives.

    Implementing this reader is intentional: tippecanoe's tile-join is a
    vector-tile tool and cannot convert Mapterhorn raster WebP PMTiles to
    MBTiles. Contour generation therefore reads the clipped PMTiles directly.
    """

    header_length = 127

    def __init__(self, path: Path):
        self.path = Path(path)
        self.file = self.path.open('rb')
        header = self.file.read(self.header_length)
        if len(header) != self.header_length or header[:7] != b'PMTiles' or header[7] != 3:
            self.file.close()
            raise ValueError(f'{self.path} is not a PMTiles v3 archive')
        (
            self.root_offset, self.root_length,
            self.metadata_offset, self.metadata_length,
            self.leaf_offset, self.leaf_length,
            self.tile_data_offset, self.tile_data_length,
        ) = struct.unpack_from('<8Q', header, 8)
        self.clustered = bool(header[96])
        self.internal_compression = header[97]
        self.tile_compression = header[98]
        self.tile_type = header[99]
        self.minzoom = header[100]
        self.maxzoom = header[101]
        self._leaf_cache = {}
        self.root_entries = self._read_directory(self.root_offset, self.root_length)
        self.root_ids = [entry[0] for entry in self.root_entries]

    def close(self) -> None:
        self.file.close()

    def __enter__(self):
        return self

    def __exit__(self, *_args):
        self.close()

    @staticmethod
    def decompress(data: bytes, compression: int, label: str) -> bytes:
        return decompress_pmtiles(data, compression, label)

    def _read_at(self, offset: int, length: int) -> bytes:
        self.file.seek(offset)
        data = self.file.read(length)
        if len(data) != length:
            raise ValueError(f'Truncated read in {self.path} at {offset}:{length}')
        return data

    def _read_directory(self, offset: int, length: int) -> list[tuple[int, int, int, int]]:
        compressed = self._read_at(offset, length)
        return decode_pmtiles_directory(self.decompress(compressed, self.internal_compression, 'directory'))

    @staticmethod
    def _lookup_entries(entries, ids, tile_id: int):
        index = bisect.bisect_right(ids, tile_id) - 1
        if index < 0:
            return None
        entry = entries[index]
        entry_id, offset, length, run_length = entry
        if run_length == 0:
            return ('leaf', offset, length)
        if tile_id < entry_id + run_length:
            # Run-length entries reuse the same blob for each tile ID; they
            # are not concatenated copies. This primarily deduplicates empty
            # or uniform tiles.
            return ('tile', offset, length)
        return None

    def lookup(self, zoom: int, x: int, y: int):
        tile_id = zxy_to_tileid(zoom, x, y)
        result = self._lookup_entries(self.root_entries, self.root_ids, tile_id)
        while result and result[0] == 'leaf':
            _, leaf_relative_offset, leaf_length = result
            key = (leaf_relative_offset, leaf_length)
            if key not in self._leaf_cache:
                entries = self._read_directory(self.leaf_offset + leaf_relative_offset, leaf_length)
                self._leaf_cache[key] = (entries, [entry[0] for entry in entries])
            entries, ids = self._leaf_cache[key]
            result = self._lookup_entries(entries, ids, tile_id)
        if result and result[0] == 'tile':
            _, tile_relative_offset, length = result
            return self.tile_data_offset + tile_relative_offset, length
        return None

    def has_tile(self, zoom: int, x: int, y: int) -> bool:
        return self.lookup(zoom, x, y) is not None

    def tile(self, zoom: int, x: int, y: int) -> bytes | None:
        location = self.lookup(zoom, x, y)
        if location is None:
            return None
        offset, length = location
        return self.decompress(self._read_at(offset, length), self.tile_compression, 'tile')

    def metadata(self) -> dict:
        if self.metadata_length == 0:
            return {}
        raw = self._read_at(self.metadata_offset, self.metadata_length)
        return json.loads(self.decompress(raw, self.internal_compression, 'metadata'))


def decode_terrarium_tile(data: bytes):
    np = require_module('numpy', 'numpy>=2')
    image_module = require_module('PIL.Image', 'pillow')
    with image_module.open(io.BytesIO(data)) as image:
        rgb = np.asarray(image.convert('RGB'), dtype=np.float32)
    elevation = rgb[:, :, 0] * 256.0 + rgb[:, :, 1] + rgb[:, :, 2] / 256.0 - 32768.0
    nodata = (rgb[:, :, 0] == 0) & (rgb[:, :, 1] == 0) & (rgb[:, :, 2] == 0)
    elevation[nodata] = np.nan
    return elevation


def read_mbtiles_tile(db: sqlite3.Connection, zoom: int, x: int, y: int, scheme: str):
    row_number = y if scheme == 'xyz' else (1 << zoom) - 1 - y
    row = db.execute(
        'SELECT tile_data FROM tiles WHERE zoom_level=? AND tile_column=? AND tile_row=?',
        (zoom, x, row_number),
    ).fetchone()
    if row is None:
        alternate = (1 << zoom) - 1 - y if scheme == 'xyz' else y
        row = db.execute(
            'SELECT tile_data FROM tiles WHERE zoom_level=? AND tile_column=? AND tile_row=?',
            (zoom, x, alternate),
        ).fetchone()
    if row is None:
        return None
    return decode_terrarium_tile(row[0])


def line_length_m(coordinates) -> float:
    result = 0.0
    for a, b in zip(coordinates, coordinates[1:]):
        lat1, lat2 = math.radians(a[1]), math.radians(b[1])
        dlat = lat2 - lat1
        dlon = math.radians(b[0] - a[0])
        h = math.sin(dlat / 2) ** 2 + math.cos(lat1) * math.cos(lat2) * math.sin(dlon / 2) ** 2
        result += 2 * EARTH_RADIUS_METERS * math.asin(math.sqrt(min(1.0, max(0.0, h))))
    return result


def contour_line_parts(shape):
    if shape.is_empty:
        return []
    if shape.geom_type == 'LineString':
        return [list(shape.coords)]
    if shape.geom_type == 'MultiLineString':
        return [list(part.coords) for part in shape.geoms]
    if shape.geom_type == 'GeometryCollection':
        parts = []
        for child in shape.geoms:
            parts.extend(contour_line_parts(child))
        return parts
    return []


def read_pmtiles_terrarium_tile(reader: PMTilesReader, zoom: int, x: int, y: int):
    data = reader.tile(zoom, x, y)
    if data is None:
        return None
    return decode_terrarium_tile(data)


def process_contour_tile(reader: PMTilesReader, zoom: int, x: int, y: int, state_shape, interval: float,
                         minor_minzoom: int, index_minzoom: int, minimum_length_m: float):
    np = require_module('numpy', 'numpy>=2')
    contourpy_module = require_module('contourpy', 'contourpy>=1.3')
    shapely_geometry = require_module('shapely.geometry', 'shapely>=2')

    center = read_pmtiles_terrarium_tile(reader, zoom, x, y)
    if center is None or center.shape[0] != center.shape[1]:
        return []
    size = int(center.shape[0])
    rows = []
    for ty in range(y - 1, y + 2):
        parts = []
        for tx in range(x - 1, x + 2):
            tile = read_pmtiles_terrarium_tile(reader, zoom, tx, ty) if 0 <= tx < (1 << zoom) and 0 <= ty < (1 << zoom) else None
            if tile is None or tile.shape != center.shape:
                tile = np.full(center.shape, np.nan, dtype=np.float32)
            parts.append(tile)
        rows.append(np.concatenate(parts, axis=1))
    dem_north_down = np.concatenate(rows, axis=0)
    dem = np.flipud(dem_north_down).astype(np.float32, copy=False)

    pixel_x = (x - 1) * size + np.arange(3 * size, dtype=np.float64) + 0.5
    pixel_y = (y - 1) * size + np.arange(3 * size, dtype=np.float64) + 0.5
    lon = pixel_x / (size * (1 << zoom)) * 360.0 - 180.0
    mercator = 1.0 - 2.0 * pixel_y / (size * (1 << zoom))
    lat_desc = np.degrees(np.arctan(np.sinh(np.pi * mercator)))
    lat = lat_desc[::-1]

    center_dem = dem[size:size * 2, size:size * 2]
    finite = center_dem[np.isfinite(center_dem)]
    if finite.size == 0:
        return []
    lowest = math.ceil(float(finite.min()) / interval) * interval
    highest = math.floor(float(finite.max()) / interval) * interval
    if highest < lowest:
        return []
    # Washington has no below-sea-level land. Skip zero/negative marine values
    # because the Census state footprint includes Puget Sound and other water;
    # contour lines there would duplicate or clutter the water rendering.
    levels = np.arange(lowest, highest + interval * 0.5, interval)
    levels = levels[levels > 0]
    generator = contourpy_module.contour_generator(x=lon, y=lat, z=dem, name='serial', corner_mask=True)

    west, south, east, north = tile_bounds(zoom, x, y)
    clip_target = shapely_geometry.box(west, south, east, north).intersection(state_shape)
    if clip_target.is_empty:
        return []

    features = []
    for level in levels:
        index_interval = interval * 5.0
        is_index = abs(float(level) / index_interval - round(float(level) / index_interval)) < 0.001
        try:
            lines = generator.lines(float(level))
        except Exception:
            continue
        for line in lines:
            if len(line) < 2:
                continue
            try:
                clipped = shapely_geometry.LineString(line).intersection(clip_target)
            except Exception:
                continue
            for coordinates in contour_line_parts(clipped):
                if len(coordinates) < 2 or line_length_m(coordinates) < minimum_length_m:
                    continue
                geometry = round_geometry({'type': 'LineString', 'coordinates': coordinates}, 5)
                feature = {
                    'type': 'Feature',
                    'properties': {'elevation_m': int(round(float(level))), 'index': bool(is_index)},
                    'geometry': geometry,
                    'tippecanoe': {'minzoom': index_minzoom if is_index else minor_minzoom},
                }
                features.append(feature)
    return features


def contour_worker(task):
    (source_path, shard_path, tiles, interval, minor_minzoom, index_minzoom, minimum_length_m, boundary_path) = task
    state_shape, _ = load_boundary(Path(boundary_path))
    reader = PMTilesReader(source_path)
    count = 0
    try:
        with open(shard_path, 'w') as output:
            for zoom, x, y in tiles:
                features = process_contour_tile(
                    reader, zoom, x, y, state_shape, interval,
                    minor_minzoom, index_minzoom, minimum_length_m,
                )
                for feature in features:
                    write_feature(output, feature)
                    count += 1
    finally:
        reader.close()
    return {'shard': str(shard_path), 'features': count, 'tiles': len(tiles)}


def enumerate_pmtiles_tiles(reader: PMTilesReader, zoom: int, bounds, state_shape) -> list[tuple[int, int, int]]:
    shapely_geometry = require_module('shapely.geometry', 'shapely>=2')
    x0, y0, x1, y1 = tile_range(bounds, zoom)
    result = []
    bbox = shapely_geometry.box(*bounds)
    for x in range(x0, x1 + 1):
        for y in range(y0, y1 + 1):
            tile_box = shapely_geometry.box(*tile_bounds(zoom, x, y))
            if tile_box.intersects(bbox) and tile_box.intersects(state_shape) and reader.has_tile(zoom, x, y):
                result.append((zoom, x, y))
    return sorted(result)


def cmd_contours(args) -> int:
    profile = load_json(args.profile)
    zooms = profile['zooms']['contours']
    interval = float(args.interval or zooms['intervalMeters'])
    minor_minzoom = int(zooms.get('minorMinzoom', 13))
    index_minzoom = int(zooms.get('indexMinzoom', 11))
    state_shape, _ = load_boundary(args.boundary)
    source = args.source_pmtiles.resolve()
    output = args.output.resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    work = output.parent / 'contour-work'
    work.mkdir(parents=True, exist_ok=True)

    with PMTilesReader(source) as reader:
        if reader.tile_type != 4:
            print(f'[contours] warning: PMTiles tile type enum is {reader.tile_type}, expected WebP (4)', flush=True)
        source_zoom = int(reader.maxzoom)
        tiles = enumerate_pmtiles_tiles(reader, source_zoom, profile_bounds(profile), state_shape)
    if not tiles:
        raise SystemExit(f'No z{source_zoom} source tiles intersect the Washington boundary in {source}')
    print(f'[contours] processing {len(tiles)} z{source_zoom} tiles with {args.workers} worker(s)', flush=True)

    shard_tasks = []
    workers = max(1, int(args.workers))
    for worker_index in range(workers):
        subset = tiles[worker_index::workers]
        if not subset:
            continue
        shard = work / f'contours-{worker_index:02d}.geojsonl'
        shard_tasks.append((source, shard, subset, interval, minor_minzoom, index_minzoom,
                            args.minimum_length_m, args.boundary))

    started = time.time()
    results = []
    if len(shard_tasks) == 1:
        results.append(contour_worker(shard_tasks[0]))
    else:
        with concurrent.futures.ProcessPoolExecutor(max_workers=len(shard_tasks)) as pool:
            results.extend(pool.map(contour_worker, shard_tasks))

    geojsonl = output.with_suffix('.geojsonl')
    feature_count = 0
    with geojsonl.open('w') as merged:
        for result in sorted(results, key=lambda row: row['shard']):
            shard = Path(result['shard'])
            if shard.is_file():
                with shard.open() as part:
                    for line in part:
                        if line.strip():
                            merged.write(line)
                            feature_count += 1
    print(f'[contours] wrote {feature_count} clipped features in {time.time() - started:.0f}s', flush=True)

    west, south, east, north = profile_bounds(profile)
    mbtiles = output.with_suffix('.mbtiles')
    max_tile_bytes = int(profile['tileBudgets']['contourMaximumTileBytes'])
    simplification = str(profile['tileBudgets'].get('contourSimplification', 2.0))
    requested_tiler = getattr(args, 'vector_tiler', 'auto')
    if requested_tiler == 'auto':
        tiler = 'tippecanoe' if executable_available(args.tippecanoe) else 'python'
    else:
        tiler = requested_tiler
    vector_report = None
    if tiler == 'python':
        tolerance = float(profile['tileBudgets'].get('contourSimplification', 2.0))
        metadata = {
            'name': 'Washington Ultralight contours',
            'description': '50 m minor contours with 250 m index lines from Mapterhorn Terrarium terrain',
            'attribution': 'Elevation data © USGS 3DEP / Copernicus / Mapterhorn sources',
            'format': 'pbf', 'compression': 'gzip', 'type': 'overlay', 'version': '2',
            'minzoom': str(zooms['min']), 'maxzoom': str(zooms['max']),
            'bounds': f'{west},{south},{east},{north}',
            'center': f'{(west + east) / 2},{(south + north) / 2},{zooms["min"]}',
            'scheme': 'tms',
            'generator': 'build_washington_ultralight.py python-geojson2vt-vt2pbf',
            'json': json.dumps({'vector_layers': [{
                'id': 'contour', 'minzoom': zooms['min'], 'maxzoom': zooms['max'],
                'fields': {'elevation_m': 'Number', 'index': 'Boolean'},
            }]}, separators=(',', ':')),
        }
        print('[contours] tippecanoe unavailable/not selected; using native Python vector fallback', flush=True)
        vector_report = build_python_vector_mbtiles(
            {'contour': geojsonl}, mbtiles, output.parent / 'washington-ultralight-contours-python-vector-work',
            profile, args.boundary, int(zooms['min']), int(zooms['max']), metadata,
            max_tile_bytes, int(getattr(args, 'vector_workers', 4)), tolerance,
            output.parent / 'washington-ultralight-contours-python-vector-report.json',
        )
        convert_mbtiles_to_pmtiles(args.pmtiles, mbtiles, output)
    elif tiler == 'tippecanoe':
        command = [
            str(args.tippecanoe), '-o', str(mbtiles), '--force',
            '--name=Washington Ultralight contours',
            '--description=50 m minor contours with 250 m index lines from Mapterhorn Terrarium terrain',
            '--attribution=Elevation data © USGS 3DEP / Copernicus / Mapterhorn sources',
            '--minimum-zoom', str(zooms['min']), '--maximum-zoom', str(zooms['max']),
            f'--clip-bounding-box={west},{south},{east},{north}',
            '--drop-densest-as-needed',
            # Keep the contour archive hard-capped at z13 rather than allowing
            # tippecanoe to create z14+ tiles in exceptionally rugged terrain.
            f'--maximum-tile-bytes={max_tile_bytes}',
            f'--simplification={simplification}', '--simplify-only-low-zooms',
            '--named-layer=' + json.dumps({'file': str(geojsonl), 'layer': 'contour'}, separators=(',', ':')),
        ]
        print('+ ' + shlex.join(command), flush=True)
        subprocess.run(command, check=True)
        convert_mbtiles_to_pmtiles(args.pmtiles, mbtiles, output)
    else:
        raise SystemExit(f'Unknown vector tiler {requested_tiler!r}')
    report = {
        'archive': str(output), 'bytes': output.stat().st_size, 'sha256': sha256(output),
        'features': feature_count, 'sourceZoom': source_zoom, 'sourceTiles': len(tiles),
        'intervalMeters': interval, 'indexIntervalMeters': interval * 5,
        'minorMinzoom': minor_minzoom, 'indexMinzoom': index_minzoom,
        'workers': len(shard_tasks), 'seconds': round(time.time() - started, 1),
    }
    if vector_report is not None:
        report['vectorTiler'] = vector_report
    write_json(output.parent / 'washington-ultralight-contours-report.json', report)
    print('[contours] ' + json.dumps(report, sort_keys=True), flush=True)
    return 0


def http_range_bytes(url: str, offset: int, length: int, timeout: int = 30) -> bytes:
    """Read one exact HTTP byte range, refusing servers that ignore Range."""
    request = urllib.request.Request(
        url,
        headers={
            'Range': f'bytes={offset}-{offset + length - 1}',
            'User-Agent': 'TrailMap-washington-ultralight-plan/1.0',
        },
    )
    with urllib.request.urlopen(request, timeout=timeout) as response:
        if getattr(response, 'status', None) != 206:
            raise RuntimeError(f'HTTP server did not honor byte range for {url}')
        data = response.read(length + 1)
    if len(data) != length:
        raise RuntimeError(f'HTTP range for {url} returned {len(data)} bytes, expected {length}')
    return data


def measure_remote_pmtiles_tile_bytes(source_url: str, target_tile_ids: dict[int, list[int]]) -> dict:
    """Measure exact source tile-byte totals from remote PMTiles directories.

    This lightweight dry-run measurement reads only the archive header, root
    directory, and the few leaf directories containing target Washington tiles.
    It does not download terrain tile payloads. Unique tile-content lengths in
    a clustered PMTiles archive are the byte ranges copied by `pmtiles extract`
    (which deduplicates shared run-length blobs), so the total is an exact
    pre-overhead tile-payload measurement for the source snapshot.
    """
    header = parse_pmtiles_header(http_range_bytes(source_url, 0, 127))
    root = decode_pmtiles_directory(decompress_pmtiles(
        http_range_bytes(source_url, header['root_offset'], header['root_length']),
        header['internal_compression'],
    ))

    wanted = sorted(tile_id for ids in target_tile_ids.values() for tile_id in ids)
    leaf_requests = {}
    direct_entries = {}
    for tile_id in wanted:
        entry = pmtiles_entry_lookup(root, tile_id)
        if entry is None:
            continue
        if entry[3] == 0:
            leaf_requests[(entry[1], entry[2])] = None
        else:
            direct_entries[tile_id] = entry

    def fetch_leaf(key):
        offset, length = key
        data = http_range_bytes(source_url, header['leaf_offset'] + offset, length)
        return key, decode_pmtiles_directory(decompress_pmtiles(data, header['internal_compression']))

    leaves = {}
    if leaf_requests:
        workers = min(4, len(leaf_requests))
        with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as pool:
            for key, entries in pool.map(fetch_leaf, sorted(leaf_requests)):
                leaves[key] = entries

    zoom_by_tile = {
        tile_id: zoom
        for zoom, ids in target_tile_ids.items()
        for tile_id in ids
    }
    entries_by_tile = {}
    missing_by_zoom = {zoom: [] for zoom in target_tile_ids}
    found_by_zoom = {zoom: 0 for zoom in target_tile_ids}
    for tile_id in wanted:
        zoom = zoom_by_tile[tile_id]
        entry = direct_entries.get(tile_id)
        if entry is None:
            root_entry = pmtiles_entry_lookup(root, tile_id)
            if root_entry is not None and root_entry[3] == 0:
                leaf = leaves.get((root_entry[1], root_entry[2]))
                entry = pmtiles_entry_lookup(leaf, tile_id) if leaf is not None else None
        if entry is None:
            missing_by_zoom[zoom].append(tile_id)
        else:
            entries_by_tile[tile_id] = entry
            found_by_zoom[zoom] += 1

    # go-pmtiles `extract` re-encodes shared run-length/duplicate tile contents
    # only once (keyed by source offset). Attribute each unique blob to the
    # first selected tile in tile-ID order, matching that clustered output pass.
    seen_offsets = set()
    unique_sizes_by_zoom = {zoom: [] for zoom in target_tile_ids}
    for tile_id in wanted:
        entry = entries_by_tile.get(tile_id)
        if entry is None or entry[1] in seen_offsets:
            continue
        seen_offsets.add(entry[1])
        unique_sizes_by_zoom[zoom_by_tile[tile_id]].append(entry[2])

    total = sum(size for sizes in unique_sizes_by_zoom.values() for size in sizes)
    addressed_entry_bytes = sum(entry[2] for entry in entries_by_tile.values())
    return {
        'sourceUrl': source_url,
        'method': 'remote-pmtiles-directory-metadata',
        'tilePayloadBytes': total,
        'tilePayloadMB': round(total / 1_000_000, 1),
        'addressedEntryBytesBeforeRunDedup': addressed_entry_bytes,
        'tiles': sum(found_by_zoom.values()),
        'uniqueTileContents': len(seen_offsets),
        'missingTiles': sum(len(items) for items in missing_by_zoom.values()),
        'leafDirectoriesRead': len(leaves),
        'leafDirectoryCompressedBytes': sum(key[1] for key in leaves),
        'byZoom': {
            str(zoom): {
                'tiles': found_by_zoom[zoom],
                'bytes': sum(unique_sizes_by_zoom[zoom]),
                'mb': round(sum(unique_sizes_by_zoom[zoom]) / 1_000_000, 2),
                'meanKB': round((sum(unique_sizes_by_zoom[zoom]) / found_by_zoom[zoom] / 1024) if found_by_zoom[zoom] else 0, 1),
                'missingTiles': len(missing_by_zoom[zoom]),
            }
            for zoom in sorted(unique_sizes_by_zoom)
        },
    }


def cmd_plan(args) -> int:
    profile = load_json(args.profile)
    bounds = profile_bounds(profile)
    terrain_counts = {}
    terrain_bytes = 0
    bbox_terrain_bytes = 0
    exact_boundary_available = False
    state_shape = None
    shapely_geometry = None
    try:
        state_shape, _ = load_boundary(args.boundary)
        shapely_geometry = require_module('shapely.geometry', 'shapely>=2')
        exact_boundary_available = True
    except Exception:
        # `plan` remains useful in a minimal Python environment before GIS
        # dependencies are installed; it just falls back to bbox-only counts.
        pass
    size_model = profile.get('terrainSizeModel', {}).get('assumedBytesPerTile', {})
    target_tile_ids = {}
    for zoom in range(profile['zooms']['terrain']['min'], profile['zooms']['terrain']['max'] + 1):
        x0, y0, x1, y1 = tile_range(bounds, zoom)
        count = (x1 - x0 + 1) * (y1 - y0 + 1)
        region_count = count
        if exact_boundary_available:
            region_count = 0
            zoom_tile_ids = []
            for x in range(x0, x1 + 1):
                for y in range(y0, y1 + 1):
                    if shapely_geometry.box(*tile_bounds(zoom, x, y)).intersects(state_shape):
                        region_count += 1
                        zoom_tile_ids.append(zxy_to_tileid(zoom, x, y))
            target_tile_ids[zoom] = zoom_tile_ids
        assumed = int(size_model.get(f'z{zoom}', 0))
        bbox_estimated = count * assumed
        estimated = region_count * assumed
        bbox_terrain_bytes += bbox_estimated
        terrain_bytes += estimated
        terrain_counts[f'z{zoom}'] = {
            'bboxTiles': count, 'regionIntersectingTiles': region_count,
            'xRange': [x0, x1], 'yRange': [y0, y1],
            'assumedBytesPerTile': assumed, 'estimatedBytes': estimated,
            'bboxEstimatedBytes': bbox_estimated,
        }
    legacy_z13 = tile_range(bounds, 13)
    legacy_z13_count = (legacy_z13[2] - legacy_z13[0] + 1) * (legacy_z13[3] - legacy_z13[1] + 1)
    budgets = profile['artifactBudgetsMB']
    estimate = {
        'id': profile['id'],
        'packKind': profile['packKind'],
        'bounds': list(bounds),
        'boundary': profile['coverage']['boundary'],
        'zooms': profile['zooms'],
        'terrainTileEstimate': terrain_counts,
        'terrainEstimatedMB': round(terrain_bytes / 1_000_000, 1),
        'terrainBboxUpperEstimateMB': round(bbox_terrain_bytes / 1_000_000, 1),
        'exactBoundaryTileCounting': exact_boundary_available,
        'legacyTerrariumZ13SourceTilesAvoided': legacy_z13_count,
        'legacyZ13MosaicPixelsAvoided': legacy_z13_count * 256 * 256,
        'artifactBudgetsMB': budgets,
        'centralPlanningEstimateMB': {
            'base': 95, 'terrain': round(terrain_bytes / 1_000_000, 1),
            'contours': 40, 'places': 8, 'coverageManifestIcon': 1,
            'total': round(95 + terrain_bytes / 1_000_000 + 40 + 8 + 1, 1),
        },
        'notes': [
            'pmtiles extract --region uses tiles intersecting the exact Census polygon. When shapely is installed, regionIntersectingTiles/terrainEstimatedMB use that polygon; terrainBboxUpperEstimateMB remains the rectangular upper bound.',
            'Run plan --measure-remote-terrain for a lightweight exact tile-payload measurement from PMTiles directory metadata, or run the terrain command with --dry-run --execute for the pmtiles CLI transfer estimate before downloading tiles.',
            'The legacy z13 Terrarium mosaic path would require more than one billion in-memory pixels for Washington and is intentionally not used.',
        ],
    }
    if getattr(args, 'measure_remote_terrain', False):
        if not exact_boundary_available or not target_tile_ids:
            raise RuntimeError('--measure-remote-terrain requires shapely and the exact Census boundary')
        measurement = measure_remote_pmtiles_tile_bytes(args.terrain_source, target_tile_ids)
        estimate['terrainMeasuredTilePayload'] = measurement
        estimate['centralPlanningEstimateMeasuredTerrainMB'] = {
            'base': 95,
            'terrain': measurement['tilePayloadMB'],
            'contours': 40,
            'places': 8,
            'coverageManifestIcon': 1,
            'total': round(95 + measurement['tilePayloadMB'] + 40 + 8 + 1, 1),
        }
    rendered = json.dumps(estimate, indent=2, sort_keys=True)
    print(rendered)
    if getattr(args, 'report', None):
        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_text(rendered + '\n')
    return 0


def copy_artifact(staging: Path, pack: Path, source_name: str, filename: str, artifact_id: str,
                  required: bool, encoding: str, extra: dict | None = None) -> tuple[dict | None, str | None]:
    source = staging / source_name
    if not source.is_file():
        return None, source_name
    destination = pack / filename
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(source, destination)
    artifact = {
        'id': artifact_id,
        'filename': filename,
        'bytes': destination.stat().st_size,
        'downloadBytes': destination.stat().st_size,
        'installedBytes': destination.stat().st_size,
        'encoding': encoding,
        'required': required,
        'sha256': sha256(destination),
    }
    if extra:
        artifact.update(extra)
    return artifact, None


def cmd_assemble(args) -> int:
    profile = load_json(args.profile)
    state_shape, original_boundary = load_boundary(args.boundary)
    del state_shape  # only the GeoJSON geometry is needed here
    footprint = round_geometry(footprint_multipolygon(original_boundary), 6)
    point_count = count_footprint_points(footprint)
    if point_count > 12_000:
        raise SystemExit(f'Footprint has {point_count} ring vertices; iOS schema accepts at most 12,000')
    west, south, east, north = profile_bounds(profile)
    staging = args.staging.resolve()
    pack = args.pack.resolve()
    if pack.exists() and args.force:
        shutil.rmtree(pack)
    pack.mkdir(parents=True, exist_ok=True)

    revision = args.revision or 'washington-ultralight-' + time.strftime('%Y-%m-%d') + '.dev1'
    generation_date = args.generation_date or time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())
    coverage = {'west': west, 'south': south, 'east': east, 'north': north}

    coverage_doc = {
        'schemaVersion': 1,
        'regionID': 'washington-ultralight',
        'revision': revision,
        'bounds': [west, south, east, north],
        'cellDegrees': 0.001,
        'components': ['baseTiles', 'contours', 'coverage', 'places', 'terrainTiles'],
        'footprint': footprint,
    }
    write_compact_json(pack / 'coverage.json', coverage_doc)

    terrain_tile_size = int(profile['zooms']['terrain'].get('tileSize', 512))
    if terrain_tile_size not in (256, 512):
        raise SystemExit(f'Unsupported terrain tileSize {terrain_tile_size}; iOS schema accepts 256 or 512')
    artifact_specs = [
        ('washington-ultralight-base.pmtiles', 'base.pmtiles', 'baseTiles', True, 'identity',
         {'minZoom': profile['zooms']['base']['min'], 'maxZoom': profile['zooms']['base']['max']}),
        ('washington-ultralight-terrain.pmtiles', 'terrain.pmtiles', 'terrainTiles', True, 'terrarium',
         {'minZoom': profile['zooms']['terrain']['min'], 'maxZoom': profile['zooms']['terrain']['max'],
          'tileSize': terrain_tile_size, 'demEncoding': 'terrarium',
          'sourceMaxZoom': profile['zooms']['terrain']['max'],
          'overzoomNote': profile['zooms']['terrain']['overzoomNote']}),
        ('washington-ultralight-contours.pmtiles', 'contours.pmtiles', 'contours', False, 'identity',
         {'minZoom': profile['zooms']['contours']['min'], 'maxZoom': profile['zooms']['contours']['max'],
          'intervalMeters': profile['zooms']['contours']['intervalMeters'],
          'indexIntervalMeters': profile['zooms']['contours']['indexIntervalMeters']}),
        ('places.sqlite', 'places.sqlite', 'search', True, 'identity', {}),
        ('icon.png', 'icon.png', 'icon', False, 'identity', {}),
    ]
    artifacts = []
    missing = []
    for source_name, filename, artifact_id, required, encoding, extra in artifact_specs:
        artifact, missing_name = copy_artifact(staging, pack, source_name, filename, artifact_id, required, encoding, extra)
        if artifact:
            artifacts.append(artifact)
        elif missing_name:
            missing.append(missing_name)

    core_inputs = {
        'washington-ultralight-base.pmtiles',
        'washington-ultralight-terrain.pmtiles',
        'washington-ultralight-contours.pmtiles',
        'places.sqlite',
    }
    missing_core = sorted(core_inputs.intersection(missing))
    if missing_core:
        raise SystemExit(
            'Refusing to assemble an incomplete ultralight pack; missing core artifacts: ' + ', '.join(missing_core)
        )

    source_attribution = staging / 'mapterhorn-attribution.json'
    if source_attribution.is_file():
        # Keep the upstream source snapshot inside the downloadable archive as
        # documentation. It must be declared because installable archives have
        # an exact manifest-entry inventory: undeclared extra files are rejected.
        packaged_attribution = pack / 'mapterhorn-attribution.json'
        shutil.copy2(source_attribution, packaged_attribution)
        artifacts.append({
            'id': 'mapterhornAttribution', 'filename': 'mapterhorn-attribution.json',
            'bytes': packaged_attribution.stat().st_size,
            'downloadBytes': packaged_attribution.stat().st_size,
            'installedBytes': packaged_attribution.stat().st_size,
            'encoding': 'identity', 'required': False, 'sha256': sha256(packaged_attribution),
        })

    coverage_file = pack / 'coverage.json'
    artifacts.append({
        'id': 'coverage', 'filename': 'coverage.json', 'bytes': coverage_file.stat().st_size,
        'downloadBytes': coverage_file.stat().st_size, 'installedBytes': coverage_file.stat().st_size,
        'encoding': 'identity', 'required': False, 'sha256': sha256(coverage_file),
    })

    attribution = ('Map data © OpenStreetMap contributors · Elevation © USGS 3DEP and other '
                   'Mapterhorn sources (https://mapterhorn.com/attribution) · Boundary © U.S. Census Bureau')
    manifest = {
        'schemaVersion': 1,
        'regionID': 'washington-ultralight',
        'revision': revision,
        'name': 'Washington Ultralight',
        'coverage': coverage,
        'footprint': footprint,
        'generationDate': generation_date,
        'packKind': 'ultralight',
        'rendering': {
            'tileSchema': 'hydro-v1',
            'relief': 'soft',
            'attribution': attribution,
        },
        'attribution': attribution,
        'sources': [
            {
                'id': 'osm', 'sourceType': 'Geofabrik Washington OSM PBF extract',
                'attribution': '© OpenStreetMap contributors', 'license': 'ODbL-1.0',
                'url': 'https://download.geofabrik.de/north-america/us/washington-latest.osm.pbf',
            },
            {
                'id': 'elevation', 'sourceType': 'Mapterhorn Terrarium lossless WebP terrain extract',
                'attribution': 'Elevation data © USGS 3DEP / Copernicus / Mapterhorn sources',
                'url': 'https://download.mapterhorn.com/planet.pmtiles',
                'attributionUrl': 'https://download.mapterhorn.com/attribution.json',
                'license': 'Source-dependent; Washington land elevation is primarily USGS 3DEP public domain. Ship mapterhorn-attribution.json in the archive.',
            },
            {
                'id': 'boundary', 'sourceType': 'U.S. Census TIGERweb States, January 2026 vintage',
                'attribution': 'U.S. Census Bureau', 'snapshot': str(args.boundary),
            },
        ],
        'capabilities': {
            'routing': False,
            'routeCreation': False,
            'routeLoading': False,
            'temporaryPins': True,
            'search': True,
            'hillshade': True,
            'contours': True,
            'elevationProfile': False,
        },
        'ultralight': {
            'featureProfile': 'washington-ultralight-profile.json',
            'artifactBudgetsMB': profile['artifactBudgetsMB'],
            'notes': 'No graph.sqlite, routes.sqlite, routeIndex, or elevation.sqlite is generated for this pack kind.',
        },
        'artifacts': artifacts,
    }
    write_compact_json(pack / 'manifest.json', manifest)

    catalog = {
        'schemaVersion': 1,
        'id': 'washington-ultralight',
        'name': 'Washington Ultralight',
        'packKind': 'ultralight',
        'revision': revision,
        'generatedAt': generation_date,
        'coverage': coverage,
        'capabilities': manifest['capabilities'],
        'artifacts': artifacts,
        'missingInputs': missing,
        'sources': manifest['sources'],
    }
    # A build catalog cannot be inside the installable pack: it summarizes the
    # artifact set, while the client enforces exact archive inventory. Keep it
    # beside the pack as build evidence instead.
    write_json(staging / 'washington-ultralight-pack-catalog.json', catalog)

    artifact_bytes = sum(item['bytes'] for item in artifacts)
    print(json.dumps({
        'pack': str(pack), 'revision': revision, 'artifacts': len(artifacts), 'missingInputs': missing,
        'artifactBytes': artifact_bytes,
        'artifactMB': round(artifact_bytes / 1_000_000, 1),
        'targetTotalMB': profile['artifactBudgetsMB'].get('targetTotal'),
        'hardCeilingTotalMB': profile['artifactBudgetsMB'].get('hardCeilingTotal'),
        'overTargetMB': round(max(0.0, artifact_bytes / 1_000_000 - float(profile['artifactBudgetsMB'].get('targetTotal', 0))), 1),
        'footprintVertices': point_count,
    }, indent=2, sort_keys=True))
    if missing:
        print('[assemble] warning: missing optional/staged inputs: ' + ', '.join(missing), flush=True)
    return 0


def cmd_archive(args) -> int:
    pack = args.pack.resolve()
    manifest = pack / 'manifest.json'
    if not manifest.is_file():
        raise SystemExit(f'Missing {manifest}; run assemble first')
    manifest_doc = load_json(manifest)
    payload_files = sorted(path.name for path in pack.iterdir() if path.is_file() and path.name != 'manifest.json')
    declared_files = sorted(str(item.get('filename', '')) for item in manifest_doc.get('artifacts', []))
    if payload_files != declared_files:
        missing = sorted(set(declared_files) - set(payload_files))
        extra = sorted(set(payload_files) - set(declared_files))
        raise SystemExit(
            'Pack inventory does not match manifest artifacts '
            f'(missing={missing}, undeclared={extra}); installable archives use exact set equality'
        )
    output = args.output.resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    output.unlink(missing_ok=True)
    with zipfile.ZipFile(output, 'w', compression=zipfile.ZIP_DEFLATED, compresslevel=6) as archive:
        for path in sorted(pack.iterdir()):
            if path.is_file():
                archive.write(path, path.name)
    result = {'archive': str(output), 'bytes': output.stat().st_size, 'sha256': sha256(output)}
    print(json.dumps(result, indent=2, sort_keys=True))
    return 0


def add_common_profile_args(parser):
    parser.add_argument('--profile', type=Path, default=DEFAULT_PROFILE)
    parser.add_argument('--boundary', type=Path, default=DEFAULT_BOUNDARY)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    subcommands = parser.add_subparsers(dest='command', required=True)

    plan = subcommands.add_parser('plan', help='estimate tile counts and artifact budget; remote terrain measurement is opt-in')
    add_common_profile_args(plan)
    plan.add_argument('--report', type=Path, help='also write the JSON estimate to this path')
    plan.add_argument('--measure-remote-terrain', action='store_true',
                      help='read only remote PMTiles directory metadata to measure exact terrain tile payload bytes (no tile downloads)')
    plan.add_argument('--terrain-source', default='https://download.mapterhorn.com/planet.pmtiles')
    plan.set_defaults(func=cmd_plan)

    extract = subcommands.add_parser('extract-osm', help='extract simplified OSM layers from a staged Washington PBF')
    add_common_profile_args(extract)
    extract.add_argument('--osm', type=Path, required=True, help='staged washington-latest.osm.pbf')
    extract.add_argument('--output', type=Path, default=DEFAULT_STAGING)
    extract.add_argument('--no-clip-state', action='store_true', help='keep the rectangular envelope instead of clipping geometry to the Census state polygon')
    extract.set_defaults(func=cmd_extract_osm)

    tile = subcommands.add_parser('tile-base', help='tile extracted GeoJSONL layers into base PMTiles')
    add_common_profile_args(tile)
    tile.add_argument('--output', type=Path, default=DEFAULT_STAGING)
    tile.add_argument('--tippecanoe', type=Path, default='tippecanoe')
    tile.add_argument('--pmtiles', type=Path, default='pmtiles')
    tile.add_argument('--vector-tiler', choices=('auto', 'tippecanoe', 'python'), default='auto',
                      help='auto uses tippecanoe when present and the native Python fallback otherwise')
    tile.add_argument('--vector-workers', type=int, default=4,
                      help='parallel z8 shards for the native Python vector fallback')
    tile.set_defaults(func=cmd_tile_base)

    places = subcommands.add_parser('places', help='build places.sqlite offline search index')
    add_common_profile_args(places)
    places.add_argument('--output', type=Path, default=DEFAULT_STAGING)
    places.add_argument('--places', type=Path, default=DEFAULT_STAGING / 'places.sqlite')
    places.add_argument('--bounds', type=parse_bounds, default=parse_bounds('-124.848975,45.54354,-116.91607,49.00244'))
    places.set_defaults(func=cmd_places)

    terrain = subcommands.add_parser('terrain', help='print or execute the Mapterhorn extraction command')
    add_common_profile_args(terrain)
    terrain.add_argument('--source', default='https://download.mapterhorn.com/planet.pmtiles')
    terrain.add_argument('--output', type=Path, default=DEFAULT_STAGING / 'washington-ultralight-terrain.pmtiles')
    terrain.add_argument('--pmtiles-cli', type=Path, default='pmtiles')
    terrain.add_argument('--download-threads', type=int, default=4)
    terrain.add_argument('--execute', action='store_true')
    terrain.add_argument('--dry-run', action='store_true', help='pass --dry-run to pmtiles extract (still contacts remote metadata when executed)')
    terrain.add_argument('--force', action='store_true')
    terrain.set_defaults(func=cmd_terrain)

    contours = subcommands.add_parser('contours', help='build streaming coarse contour PMTiles directly from terrain PMTiles')
    add_common_profile_args(contours)
    contours.add_argument('--source-pmtiles', type=Path, required=True,
                          help='clipped washington-ultralight-terrain.pmtiles; read directly because tile-join does not support raster tiles')
    contours.add_argument('--output', type=Path, default=DEFAULT_STAGING / 'washington-ultralight-contours.pmtiles')
    contours.add_argument('--interval', type=float, help='override contour interval in meters')
    contours.add_argument('--minimum-length-m', type=float, default=100.0)
    contours.add_argument('--workers', type=int, default=4)
    contours.add_argument('--tippecanoe', type=Path, default='tippecanoe')
    contours.add_argument('--pmtiles', type=Path, default='pmtiles')
    contours.add_argument('--vector-tiler', choices=('auto', 'tippecanoe', 'python'), default='auto',
                          help='auto uses tippecanoe when present and the native Python fallback otherwise')
    contours.add_argument('--vector-workers', type=int, default=4,
                          help='parallel z8 shards for the native Python vector fallback')
    contours.set_defaults(func=cmd_contours)

    assemble = subcommands.add_parser('assemble', help='assemble pack directory and version-1 manifest')
    add_common_profile_args(assemble)
    assemble.add_argument('--staging', type=Path, default=DEFAULT_STAGING)
    assemble.add_argument('--pack', type=Path, default=DEFAULT_STAGING / 'pack')
    assemble.add_argument('--revision')
    assemble.add_argument('--generation-date')
    assemble.add_argument('--force', action='store_true')
    assemble.set_defaults(func=cmd_assemble)

    archive = subcommands.add_parser('archive', help='zip an assembled pack directory as .trailmappack')
    archive.add_argument('--pack', type=Path, default=DEFAULT_STAGING / 'pack')
    archive.add_argument('--output', type=Path, default=DEFAULT_STAGING / 'washington-ultralight.trailmappack')
    archive.set_defaults(func=cmd_archive)

    args = parser.parse_args()
    return int(args.func(args) or 0)


if __name__ == '__main__':
    sys.exit(main())
