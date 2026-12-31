"""Regional MBTiles authoring adapted from the Washington Python vector tiler.

Reuse its streaming geojson2vt index, vt2pbf encoding and gzip/TMS layout
without the Washington profile, polygon mask or state-scale sharding. This
fallback clips to a non-wrapping WGS84 rectangle. It does not reproduce
tippecanoe's shared borders, density dropping, or automatic zoom extension.
"""
from __future__ import annotations

import gzip
import importlib
import json
import math
import os
import shutil
import sqlite3
import tempfile
from contextlib import closing
from pathlib import Path

TOOLS = Path(__file__).resolve().parent / 'build' / 'tools'
STAGED_PYTHON = TOOLS / 'python-washington-ultralight' / 'Scripts' / 'python.exe'
STAGED_PMTILES = TOOLS / 'go-pmtiles-1.31.2-windows-x86_64' / 'pmtiles.exe'
_FEATURE_ZOOMS = object()


def add_vector_tiler_argument(parser):
    parser.add_argument('--vector-tiler', choices=('auto', 'tippecanoe', 'python'), default='auto',
                        help='auto prefers tippecanoe and falls back to native Python if unavailable')


def select_vector_tiler(mode, tippecanoe):
    if mode == 'python':
        print('[python-vector] using native Python vector fallback (explicitly selected)', flush=True)
        return 'python'
    if shutil.which(str(tippecanoe)):
        return 'tippecanoe'
    if mode == 'tippecanoe':
        raise SystemExit(f'tippecanoe executable not found: {tippecanoe}')
    print(f'[python-vector] tippecanoe unavailable ({tippecanoe}); using native Python vector fallback',
          flush=True)
    return 'python'


def resolve_pmtiles(command):
    """Prefer the supplied executable or PATH; use the staged Windows CLI if needed."""
    if (str(command) == 'pmtiles' and not shutil.which('pmtiles') and
            os.name == 'nt' and STAGED_PMTILES.is_file()):
        return str(STAGED_PMTILES)
    return str(command)


def _require_module(name):
    try:
        return importlib.import_module(name)
    except ImportError as exc:
        hint = (f' Run this builder with "{STAGED_PYTHON}".' if STAGED_PYTHON.is_file() else '')
        raise SystemExit(f'Python vector tiling requires geojson2vt==1.0.1, vt2pbf==0.2.1 '
                         f'and shapely>=2.1 (could not import {name}).{hint}') from exc


def _clip_geometries(source, rectangle, prepared, geometry, orient_polygons, source_type):
    if source.is_empty:
        return
    if not source.is_valid:
        source = source.buffer(0)
    clipped = source if prepared.covers(source) else source.intersection(rectangle)
    # Discard lower-dimensional artifacts at the bounds. Split MultiPoints;
    # geojson2vt 1.0.1's tile encoder misses its MultiPoint branch.
    kind = source_type.removeprefix('Multi')
    candidates = [clipped]
    while candidates:
        shape = candidates.pop()
        if shape.is_empty:
            continue
        if shape.geom_type == 'GeometryCollection' or shape.geom_type == 'MultiPoint':
            candidates.extend(reversed(shape.geoms))
        elif shape.geom_type in (kind, 'Multi' + kind):
            if kind == 'Polygon':
                # Web Mercator flips Y: clockwise lon/lat rings give MVT
                # exterior rings positive signed area in tile coordinates.
                shape = orient_polygons(shape, exterior_cw=True)
            yield geometry.mapping(shape)


def _feature_zoom(directives, key, default):
    try:
        return int(directives.get(key, default))
    except (TypeError, ValueError, OverflowError):
        return default


def _stream_index(path, max_zoom, tolerance, rectangle, prepared, geometry, shapely, vt, convert):
    options = vt.get_default_options()
    options.update(maxZoom=max_zoom, indexMaxZoom=min(5, max_zoom), tolerance=tolerance)
    features = []
    fields = {}
    rows = 0
    with path.open(encoding='utf-8') as source:
        for line in source:
            if not line.strip():
                continue
            row = json.loads(line)
            rows += 1
            geom = row.get('geometry')
            if not geom:
                continue
            directives = row.get('tippecanoe') or {}
            properties = {}
            for key, value in (row.get('properties') or {}).items():
                if isinstance(value, (str, bool, int)) or (isinstance(value, float) and math.isfinite(value)):
                    properties[key] = value
            for clipped in _clip_geometries(geometry.shape(geom), rectangle, prepared, geometry,
                                            shapely.orient_polygons, geom['type']):
                for key, value in properties.items():
                    field = ('Boolean' if isinstance(value, bool) else
                             'String' if isinstance(value, str) else 'Number')
                    fields[key] = field if fields.get(key, field) == field else 'String'
                # Like Washington, carry zoom controls through the tag map
                # without serializing them. An object key cannot hide a real tag.
                tags = dict(properties)
                tags[_FEATURE_ZOOMS] = (_feature_zoom(directives, 'minzoom', 0),
                                        _feature_zoom(directives, 'maxzoom', max_zoom))
                convert.convert_feature(features, dict(row, geometry=clipped, properties=tags), options, rows)

    # Washington's streaming construction avoids keeping a second, full
    # GeoJSON FeatureCollection in memory. Region clipping precedes slicing.
    index = vt.GeoJsonVt.__new__(vt.GeoJsonVt)
    index.options = options
    index.tiles = {}
    index.tile_coords = []
    index.stats = {}
    index.total = 0
    if features:
        index.split_tile(features, 0, 0, 0)
    return index, fields


def _tile_range(bounds, zoom):
    n = 1 << zoom
    west, south, east, north = bounds

    def column(lon):
        return max(0, min(n - 1, math.floor((lon + 180) / 360 * n)))

    def row(lat):
        return max(0, min(n - 1, math.floor((1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * n)))

    return range(column(west), column(east) + 1), range(row(north), row(south) + 1)


def _nondegenerate_geometry(feature):
    """Discard zero-length line parts and collapsed rings after quantization."""
    kind = feature['type']
    if kind == 1:
        return feature['geometry']
    parts = []
    for part in feature['geometry']:
        points = []
        for point in part:
            if not points or point != points[-1]:
                points.append(point)
        if kind == 2 and len(points) >= 2:
            parts.append(points)
        elif kind == 3 and len(points) >= 4 and points[0] == points[-1]:
            area = sum(x * ny - y * nx for (x, y), (nx, ny) in zip(points, points[1:]))
            if area > 0 or (area < 0 and parts):
                parts.append(points)
    return parts


def _encode_tile(indexes, encoder, z, x, y, max_zoom):
    tile = encoder.Tile(extend=4096)
    written = False
    for layer, index in indexes.items():
        sliced = index.get_tile(z, x, y)
        if z == max_zoom:
            # As in Washington, do not retain max-zoom leaves after encoding.
            index.tiles.pop((((1 << z) * y + x) * 32) + z, None)
        features = []
        for feature in (sliced or {}).get('features', []):
            tags = feature['tags']
            minimum, maximum = tags[_FEATURE_ZOOMS]
            if minimum <= z <= maximum:
                geometry = _nondegenerate_geometry(feature)
                if geometry:
                    features.append({'type': feature['type'], 'geometry': geometry,
                                     'tags': {key: value for key, value in tags.items()
                                              if key is not _FEATURE_ZOOMS}})
        if features:
            tile.add_layer(layer, features)
            written = True
    return gzip.compress(tile.serialize_to_bytestring(), compresslevel=6, mtime=0) if written else None


def build_vector_mbtiles(layer_paths, output, bounds, min_zoom, max_zoom, *,
                         name, description, attribution, tolerance=3.0):
    """Tile regional GeoJSONL and write a go-pmtiles-compatible MBTiles file."""
    west, south, east, north = bounds
    if not (-180 <= west < east <= 180 and -85.05112878 <= south < north <= 85.05112878):
        raise ValueError('Python vector tiling requires non-wrapping bounds within Web Mercator')
    if not 0 <= min_zoom <= max_zoom <= 24:
        raise ValueError('Python vector tiling requires 0 <= min zoom <= max zoom <= 24')
    vt = _require_module('geojson2vt.geojson2vt')
    convert = _require_module('geojson2vt.convert')
    encoder = _require_module('vt2pbf')
    shapely = _require_module('shapely')
    geometry = _require_module('shapely.geometry')
    rectangle = geometry.box(*bounds)
    prepared = _require_module('shapely.prepared').prep(rectangle)
    if not hasattr(shapely, 'orient_polygons'):
        raise SystemExit('Python vector tiling requires shapely>=2.1.')
    indexes = {}
    vector_layers = []
    for layer, path in sorted(layer_paths.items()):
        indexes[layer], fields = _stream_index(path, max_zoom, tolerance, rectangle, prepared,
                                               geometry, shapely, vt, convert)
        vector_layers.append(dict(id=layer, minzoom=min_zoom, maxzoom=max_zoom, fields=fields))
    metadata = {
        'name': name, 'description': description, 'attribution': attribution,
        'format': 'pbf', 'compression': 'gzip', 'type': 'overlay', 'version': '2',
        'scheme': 'tms', 'generator': 'python-geojson2vt-vt2pbf',
        'bounds': ','.join(map(str, bounds)),
        'center': f'{(west + east) / 2},{(south + north) / 2},{min_zoom}',
        'minzoom': str(min_zoom), 'maxzoom': str(max_zoom),
        'json': json.dumps({'vector_layers': vector_layers}, separators=(',', ':')),
    }

    count = oversized = 0
    with tempfile.TemporaryDirectory(prefix='.python-vector-', dir=output.parent) as temporary:
        staged = Path(temporary) / 'tiles.mbtiles'
        with closing(sqlite3.connect(staged)) as db, db:
            db.executescript('''
                CREATE TABLE metadata (name TEXT, value TEXT);
                CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB);
                CREATE UNIQUE INDEX tile_index ON tiles (zoom_level, tile_column, tile_row);
            ''')
            db.executemany('INSERT INTO metadata VALUES (?, ?)', sorted(metadata.items()))
            for z in range(min_zoom, max_zoom + 1):
                columns, rows = _tile_range(bounds, z)
                for x in columns:
                    for y in rows:
                        data = _encode_tile(indexes, encoder, z, x, y, max_zoom)
                        if data is not None:
                            db.execute('INSERT INTO tiles VALUES (?, ?, ?, ?)', (z, x, (1 << z) - 1 - y, data))
                            count += 1
                            oversized += len(data) > 500_000
            if not count:
                raise ValueError('Python vector tiling produced no tiles in the requested bounds and zooms')
        staged.replace(output)
    print(f'[python-vector] wrote {count:,} tiles to {output}', flush=True)
    if oversized:
        print(f'[python-vector] warning: {oversized:,} tiles exceed 500,000 compressed bytes; '
              'Python fallback does not perform density dropping', flush=True)
