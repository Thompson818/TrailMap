#!/usr/bin/env python3
"""Build the compact Natural Earth orientation overlay for the Washington A/B lab.

The output is deliberately small enough for a browser GeoJSON source. It uses
only Natural Earth geometry and names, clipped to the staged Washington
comparison envelope plus a small orientation buffer. No state boundary,
synthetic coastline, or invented marine name is added.

Dependencies: Python 3.11+, shapely, and pyshp. In this repository the ignored
local Washington build virtualenv already carries those dependencies.
"""
from __future__ import annotations

import argparse
import hashlib
import io
import json
import math
import sys
import urllib.request
import zipfile
from pathlib import Path

try:
    import shapefile  # pyshp
    from shapely.geometry import box, mapping, shape
    from shapely.geometry.base import BaseGeometry
    from shapely.validation import make_valid
except ImportError as error:  # pragma: no cover - exercised by operators without the local venv
    raise SystemExit(
        'This build requires shapely and pyshp. Use the local Washington build Python or install them first.'
    ) from error

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / 'data-pipeline/build/washington-orientation-overlay'
OUTPUT = ROOT / 'web/terrain-lab/data/washington-orientation-overlay.geojson'

# Matches data-pipeline/build/washington-ultralight/*/pack/coverage.json bounds.
WASHINGTON_COMPARISON_BOUNDS = (-124.848975, 45.54354, -116.91607, 49.00244)
BUFFER_DEGREES = 1.0
SIMPLIFY_TOLERANCE_DEGREES = 0.006
COORDINATE_PRECISION = 4

# ca96624 is the current natural-earth-vector master revision that contains the
# post-5.1 marine-area corrections restoring Puget Sound, Strait of Georgia,
# and Strait of Juan de Fuca. Pinning the commit keeps this build reproducible.
NE_REPOSITORY_COMMIT = 'ca96624a56bd078437bca8184e78163e5039ad19'
NE_RAW = f'https://raw.githubusercontent.com/nvkelso/natural-earth-vector/{NE_REPOSITORY_COMMIT}'
SOURCE_DIR = CACHE / 'source' / f'natural-earth-vector-{NE_REPOSITORY_COMMIT[:7]}'

USER_AGENT = 'TrailMap Washington orientation overlay build (local cartography test)'


def download(url: str, path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.is_file() and path.stat().st_size:
        return
    request = urllib.request.Request(url, headers={'User-Agent': USER_AGENT})
    print(f'Downloading {url}', flush=True)
    with urllib.request.urlopen(request, timeout=90) as response:
        data = response.read()
    if not data:
        raise RuntimeError(f'Empty download: {url}')
    temporary = path.with_suffix(path.suffix + '.tmp')
    temporary.write_bytes(data)
    temporary.replace(path)


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def cache_sources() -> dict:
    ocean = SOURCE_DIR / 'ne_10m_ocean.geojson'
    download(f'{NE_RAW}/geojson/ne_10m_ocean.geojson', ocean)

    marine = {}
    for extension in ('shp', 'shx', 'dbf', 'cpg', 'prj', 'VERSION.txt'):
        path = SOURCE_DIR / f'ne_10m_geography_marine_polys.{extension}'
        download(f'{NE_RAW}/10m_physical/ne_10m_geography_marine_polys.{extension}', path)
        marine[extension] = path
    return {'ocean_geojson': ocean, 'marine_shapefile': marine}


def polygonal(geometry: BaseGeometry) -> BaseGeometry | None:
    """Keep only polygonal parts, preserving MultiPolygon structure when present."""
    if geometry.is_empty:
        return None
    if geometry.geom_type in ('Polygon', 'MultiPolygon'):
        return geometry
    if geometry.geom_type == 'GeometryCollection':
        polygons = [part for part in geometry.geoms if part.geom_type in ('Polygon', 'MultiPolygon')]
        if not polygons:
            return None
        from shapely.ops import unary_union
        return unary_union(polygons)
    return None


def clip_and_simplify(geometry: BaseGeometry, envelope: BaseGeometry) -> BaseGeometry | None:
    if geometry.is_empty or not geometry.intersects(envelope):
        return None
    clipped = geometry.intersection(envelope)
    clipped = polygonal(clipped)
    if clipped is None or clipped.is_empty:
        return None
    if not clipped.is_valid:
        clipped = polygonal(make_valid(clipped))
        if clipped is None or clipped.is_empty:
            return None
    simplified = clipped.simplify(SIMPLIFY_TOLERANCE_DEGREES, preserve_topology=True)
    simplified = polygonal(simplified)
    if simplified is None or simplified.is_empty:
        return None
    if not simplified.is_valid:
        simplified = polygonal(make_valid(simplified))
    return simplified if simplified is not None and not simplified.is_empty else None


def round_coordinates(value):
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        if not math.isfinite(value):
            raise ValueError('Non-finite coordinate in output geometry')
        return round(value, COORDINATE_PRECISION)
    if isinstance(value, (list, tuple)):
        return [round_coordinates(item) for item in value]
    if isinstance(value, dict):
        return {key: round_coordinates(item) for key, item in value.items()}
    return value


def rounded_mapping(geometry: BaseGeometry) -> dict:
    return round_coordinates(mapping(geometry))


def load_ocean(path: Path) -> BaseGeometry:
    data = json.loads(path.read_text(encoding='utf-8'))
    features = data.get('features')
    if not isinstance(features, list) or len(features) != 1:
        raise ValueError('Expected exactly one Natural Earth ocean feature')
    geometry = shape(features[0]['geometry'])
    if geometry.geom_type not in ('Polygon', 'MultiPolygon'):
        raise ValueError(f'Unexpected ocean geometry type {geometry.geom_type}')
    return geometry


def marine_records(paths: dict):
    base = paths['shp'].with_suffix('')
    reader = shapefile.Reader(str(base) + '.shp', encoding='utf_8')
    fields = [field[0] for field in reader.fields[1:]]
    for shape_record in reader.iterShapeRecords():
        properties = dict(zip(fields, shape_record.record))
        geometry = shape(shape_record.shape.__geo_interface__)
        yield properties, geometry


def compact_properties(source: dict, role: str) -> dict:
    properties = {
        'role': role,
        'source': 'Natural Earth',
        'source_scale': '10m',
        'source_dataset': source['dataset'],
        'source_revision': NE_REPOSITORY_COMMIT[:7],
        'license': 'public domain',
    }
    for key in ('name', 'featurecla', 'scalerank', 'min_label', 'max_label', 'ne_id', 'wikidataid'):
        value = source.get(key)
        if value not in (None, ''):
            properties[key] = value
    return properties


def build(output: Path = OUTPUT) -> dict:
    paths = cache_sources()
    west, south, east, north = WASHINGTON_COMPARISON_BOUNDS
    envelope_bounds = (west - BUFFER_DEGREES, south - BUFFER_DEGREES,
                       east + BUFFER_DEGREES, north + BUFFER_DEGREES)
    envelope = box(*envelope_bounds)

    features = []
    ocean_geometry = clip_and_simplify(load_ocean(paths['ocean_geojson']), envelope)
    if ocean_geometry is None:
        raise RuntimeError('Natural Earth ocean did not intersect the Washington comparison envelope')
    ocean_properties = compact_properties({
        'dataset': 'ne_10m_ocean',
        'featurecla': 'Ocean',
        'scalerank': 0,
    }, 'ocean-fill')
    features.append({
        'type': 'Feature',
        'properties': ocean_properties,
        'geometry': rounded_mapping(ocean_geometry),
    })

    marine_count = 0
    for source_properties, geometry in marine_records(paths['marine_shapefile']):
        clipped = clip_and_simplify(geometry, envelope)
        if clipped is None:
            continue
        properties = dict(source_properties)
        properties['dataset'] = 'ne_10m_geography_marine_polys'
        properties = compact_properties(properties, 'marine-label')
        if not properties.get('name'):
            continue
        features.append({
            'type': 'Feature',
            'properties': properties,
            'geometry': rounded_mapping(clipped),
        })
        marine_count += 1

    if marine_count < 4:
        raise RuntimeError(f'Expected the corrected Natural Earth marine set in the envelope, got {marine_count}')

    collection = {
        'type': 'FeatureCollection',
        'name': 'washington-orientation-overlay',
        'bbox': [*envelope_bounds],
        'provenance': {
            'license': 'public domain',
            'attribution': 'Made with Natural Earth. Free vector and raster map data at naturalearthdata.com.',
            'sources': [
                {
                    'dataset': 'ne_10m_ocean',
                    'url': f'{NE_RAW}/geojson/ne_10m_ocean.geojson',
                    'repository_revision': NE_REPOSITORY_COMMIT,
                    'cache': str(paths['ocean_geojson'].relative_to(ROOT)),
                    'sha256': sha256(paths['ocean_geojson']),
                },
                {
                    'dataset': 'ne_10m_geography_marine_polys',
                    'url': f'{NE_RAW}/10m_physical/ne_10m_geography_marine_polys.shp',
                    'repository_revision': NE_REPOSITORY_COMMIT,
                    'cache': str(paths['marine_shapefile']['shp'].relative_to(ROOT)),
                    'sha256': sha256(paths['marine_shapefile']['shp']),
                    'note': 'Pinned post-5.1 correction revision restores Puget Sound, Strait of Georgia, and Strait of Juan de Fuca.',
                },
            ],
            'washington_comparison_bounds': list(WASHINGTON_COMPARISON_BOUNDS),
            'buffer_degrees': BUFFER_DEGREES,
            'simplify_tolerance_degrees': SIMPLIFY_TOLERANCE_DEGREES,
            'coordinate_precision_decimals': COORDINATE_PRECISION,
            'processing': 'Geometries are official Natural Earth geometries clipped to the comparison envelope plus buffer and topologically simplified. Names are copied only from source attributes; no names or geometries are synthesized.',
        },
        'features': features,
    }
    output.parent.mkdir(parents=True, exist_ok=True)
    raw = json.dumps(collection, ensure_ascii=False, separators=(',', ':'), allow_nan=False) + '\n'
    output.write_text(raw, encoding='utf-8', newline='\n')
    return collection


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, default=OUTPUT)
    args = parser.parse_args(argv)
    collection = build(args.output)
    names = [feature['properties'].get('name', '(unlabeled ocean fill)') for feature in collection['features']]
    print(f"Wrote {args.output} ({args.output.stat().st_size} bytes, {len(collection['features'])} features)")
    print('Features: ' + ', '.join(names))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
