#!/usr/bin/env python3
"""Assemble a shippable JMT corridor pack directory and final manifest.

The component builders produce audit-friendly filenames and reports. This step
copies the required artifacts into one clean package directory, generates
``coverage.json`` from the exact corridor footprint, computes byte counts and
SHA-256 values, and writes the schemaVersion-1 ``manifest.json`` consumed by
the iOS installer. It performs no network access.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import shutil
import sys
from datetime import datetime, timezone
from pathlib import Path

from PIL import Image, ImageDraw
from shapely.geometry import shape
from shapely.ops import unary_union

JMT_DIR = Path(__file__).resolve().parents[1]


def verify_pinned_centerline() -> tuple[str, str]:
    """Return (pin path, sha256), failing if the source pin no longer matches."""
    definition_path = JMT_DIR / 'corridor' / 'jmt-corridor-definition.json'
    definition = json.loads(definition_path.read_text(encoding='utf-8'))
    source = definition['sourceTrail']
    pin_path = (definition_path.parent / source['file']).resolve()
    expected = source.get('sha256')
    actual = sha256_file(pin_path)
    if expected and actual.lower() != expected.lower():
        raise ValueError(
            f'pinned centerline hash mismatch: {pin_path} is {actual}, corridor definition expects {expected}'
        )
    return str(pin_path), actual


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def read_footprint_json(path: Path) -> dict:
    data = json.loads(path.read_text(encoding='utf-8'))
    if data.get('type') == 'FeatureCollection':
        geometries = [feature.get('geometry') for feature in data.get('features', [])]
    elif data.get('type') == 'Feature':
        geometries = [data.get('geometry')]
    else:
        geometries = [data]
    geoms = []
    for item in geometries:
        if item:
            geom = shape(item)
            if geom.is_empty or not geom.is_valid:
                raise ValueError(f'invalid or empty footprint geometry in {path}')
            geoms.append(geom)
    if not geoms:
        raise ValueError(f'no footprint geometry in {path}')
    union = unary_union(geoms)
    polygons = [union] if union.geom_type == 'Polygon' else list(union.geoms) if union.geom_type == 'MultiPolygon' else []
    if not polygons:
        raise ValueError('footprint must be Polygon or MultiPolygon')
    coordinates = []
    vertex_count = 0
    for polygon in polygons:
        rings = []
        for ring in [polygon.exterior] + list(polygon.interiors):
            coords = [[round(float(x), 8), round(float(y), 8)] for x, y in ring.coords]
            vertex_count += len(coords)
            rings.append(coords)
        coordinates.append(rings)
    if len(polygons) > 64:
        raise ValueError(f'footprint has {len(polygons)} polygons; iOS maximum is 64')
    if vertex_count > 12000:
        raise ValueError(f'footprint has {vertex_count} ring vertices; iOS maximum is 12000')
    return {'type': 'MultiPolygon', 'coordinates': coordinates}


def write_json(path: Path, value, compact=False) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    if compact:
        text = json.dumps(value, separators=(',', ':'), ensure_ascii=False, allow_nan=False) + '\n'
    else:
        text = json.dumps(value, indent=2, ensure_ascii=False, sort_keys=True, allow_nan=False) + '\n'
    path.write_text(text, encoding='utf-8')


def copy_artifact(source: Path, destination_dir: Path, filename: str) -> Path:
    if not source.is_file():
        raise ValueError(f'missing required artifact source: {source}')
    destination = destination_dir / filename
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source, destination)
    return destination


def artifact_entry(role: str, path: Path, encoding: str, required: bool, extra=None) -> dict:
    entry = {
        'id': role,
        'filename': path.name,
        'bytes': path.stat().st_size,
        'downloadBytes': path.stat().st_size,
        'installedBytes': path.stat().st_size,
        'encoding': encoding,
        'required': required,
        'sha256': sha256_file(path),
    }
    if extra:
        entry.update(extra)
    return entry


def write_pack_icon(path: Path, centerline_geojson: Path) -> None:
    """Write the required 128x128 black-on-transparent route silhouette.

    The glyph is derived from the audited pinned centerline rather than the
    rectangular coverage envelope. It is drawn at 4x and downsampled so the
    small pack-grid icon remains smooth. A deterministic abstract trail is used
    only if an audit file is unavailable in a deliberately partial dry-run.
    """
    points: list[tuple[float, float]] = []
    if centerline_geojson.is_file():
        data = json.loads(centerline_geojson.read_text(encoding='utf-8'))
        features = data.get('features', []) if data.get('type') == 'FeatureCollection' else [data]
        for feature in features:
            geometry = (feature or {}).get('geometry') or {}
            if geometry.get('type') == 'LineString':
                points.extend((float(x), float(y)) for x, y, *rest in geometry.get('coordinates', []))
            elif geometry.get('type') == 'MultiLineString':
                for part in geometry.get('coordinates', []):
                    points.extend((float(x), float(y)) for x, y, *rest in part)
    raw_coords = points or [(0.0, 0.0), (0.2, 0.8), (0.45, 0.35), (0.7, 0.95), (1.0, 0.1)]
    west = min(x for x, y in raw_coords)
    east = max(x for x, y in raw_coords)
    south = min(y for x, y in raw_coords)
    north = max(y for x, y in raw_coords)
    mean_lat = (south + north) / 2
    # Preserve approximate ground aspect rather than stretching longitude.
    x_scale = math.cos(math.radians(mean_lat)) if points else 1.0
    width = max((east - west) * x_scale, 1e-9)
    height = max(north - south, 1e-9)

    supersample = 4
    size = 128 * supersample
    margin = 14 * supersample
    drawable = size - margin * 2
    scale = min(drawable / width, drawable / height)
    x_offset = (size - width * scale) / 2
    y_offset = (size - height * scale) / 2

    projected = []
    for lon, lat in raw_coords:
        x = margin + x_offset - margin + ((lon - west) * x_scale) * scale
        y = margin + y_offset - margin + (north - lat) * scale
        # Center the scaled geometry in the canvas after removing the margin
        # term above; keeping the arithmetic explicit avoids aspect distortion.
        projected.append((x, y))
    min_x = min(x for x, y in projected)
    max_x = max(x for x, y in projected)
    min_y = min(y for x, y in projected)
    max_y = max(y for x, y in projected)
    dx = (size - (max_x - min_x)) / 2 - min_x
    dy = (size - (max_y - min_y)) / 2 - min_y
    projected = [(x + dx, y + dy) for x, y in projected]

    image = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    draw = ImageDraw.Draw(image)
    line_width = 10 * supersample
    try:
        draw.line(projected, fill=(0, 0, 0, 255), width=line_width, joint='curve')
    except TypeError:  # Pillow versions before joint support
        draw.line(projected, fill=(0, 0, 0, 255), width=line_width)
    radius = 4 * supersample
    for x, y in (projected[0], projected[-1]):
        draw.ellipse((x - radius, y - radius, x + radius, y + radius), fill=(0, 0, 0, 255))
    resampling = getattr(getattr(Image, 'Resampling', Image), 'LANCZOS')
    image = image.resize((128, 128), resampling)
    path.parent.mkdir(parents=True, exist_ok=True)
    image.save(path, format='PNG', optimize=True)
    with Image.open(path) as check:
        if check.size != (128, 128) or check.mode != 'RGBA':
            raise ValueError(f'invalid generated pack icon: {check.size} {check.mode}')


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-root', type=Path, required=True,
                        help='staging root containing base/terrain/contours/routing/elevation/cartography outputs')
    parser.add_argument('--footprint', type=Path, required=True,
                        help='corridor FeatureCollection/Feature/MultiPolygon GeoJSON')
    parser.add_argument('--output', type=Path, required=True, help='clean package output directory')
    parser.add_argument('--revision', required=True, help='immutable pack revision, e.g. jmt-thru-hike-v1-candidate1')
    parser.add_argument('--generation-date',
                        default=datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'))
    parser.add_argument('--routes-sqlite', type=Path,
                        help='optional approved schema-v2 routes.sqlite; pilot normally omits this')
    parser.add_argument('--route-catalog-revision', default=None)
    parser.add_argument('--replace', action='store_true',
                        help='delete and replace an existing output package directory')
    args = parser.parse_args()

    try:
        build = args.build_root.resolve()
        output = args.output.resolve()
        _pin_path, pin_sha256 = verify_pinned_centerline()
        footprint = read_footprint_json(args.footprint)
        geom = shape(footprint)
        west, south, east, north = geom.bounds
        if output.exists():
            if not args.replace:
                raise ValueError(f'output already exists; pass --replace to overwrite it: {output}')
            shutil.rmtree(output)
        output.mkdir(parents=True)

        copied = {}
        copied['baseTiles'] = copy_artifact(
            build / 'base' / 'jmt-thru-hike-base.pmtiles', output, 'jmt-thru-hike-base.pmtiles')
        copied['terrainTiles'] = copy_artifact(
            build / 'terrain' / 'terrain.pmtiles', output, 'jmt-thru-hike-terrain.pmtiles')
        copied['contours'] = copy_artifact(
            build / 'contours' / 'contours.pmtiles', output, 'jmt-thru-hike-contours.pmtiles')
        copied['routingGraph'] = copy_artifact(build / 'routing' / 'graph.sqlite', output, 'graph.sqlite')
        copied['places'] = copy_artifact(build / 'routing' / 'places.sqlite', output, 'places.sqlite')
        copied['terrain'] = copy_artifact(build / 'elevation' / 'elevation.sqlite', output, 'elevation.sqlite')
        cartography_source = build / 'cartography' / 'cartography-jmt-thru-hike.json'
        if cartography_source.is_file():
            copied['cartography'] = copy_artifact(
                cartography_source, output, 'cartography-jmt-thru-hike.json')

        icon_path = output / 'icon.png'
        write_pack_icon(icon_path, build / 'route-audit' / 'jmt-ordered-centerline.geojson')
        copied['icon'] = icon_path

        if args.routes_sqlite:
            copied['includedRoutes'] = copy_artifact(args.routes_sqlite, output, 'routes.sqlite')

        coverage_array = [west, south, east, north]
        components = sorted(list(copied) + ['coverage'])
        coverage_doc = {
            'schemaVersion': 1,
            'regionID': 'jmt-thru-hike',
            'revision': args.revision,
            'bounds': coverage_array,
            'cellDegrees': 0.001,
            'components': components,
            'footprint': footprint,
            'coverageContract': {
                'rectangularCoverageIsIndexHintOnly': True,
                'membershipGeometry': 'footprint MultiPolygon',
                'clientMaskRequired': True,
            },
        }
        coverage_path = output / 'coverage.json'
        write_json(coverage_path, coverage_doc, compact=True)
        copied['coverage'] = coverage_path

        artifacts = []
        artifacts.append(artifact_entry('baseTiles', copied['baseTiles'], 'identity', True,
                                        {'minZoom': 6, 'maxZoom': 15}))
        artifacts.append(artifact_entry('terrainTiles', copied['terrainTiles'], 'terrarium', False, {
            'minZoom': 8,
            'maxZoom': 12,
            'coverage': coverage_array,
            'sourceMaxZoom': 13,
            'overzoomNote': 'Corridor-pruned Terrarium z8-12 package; source z13 remains in the build cache and z12 tiles overzoom above z12.',
        }))
        artifacts.append(artifact_entry('contours', copied['contours'], 'identity', False, {
            'minZoom': 10,
            'maxZoom': 14,
            'coverage': coverage_array,
            'sourceLayer': 'contour',
            'sourceZoom': 13,
            'pixelStride': 2,
            'intervalMeters': 20,
            'indexIntervalMeters': 100,
        }))
        artifacts.append(artifact_entry('routingGraph', copied['routingGraph'], 'sqlite', False,
                                        {'coverage': coverage_array}))
        artifacts.append(artifact_entry('places', copied['places'], 'sqlite', False,
                                        {'coverage': coverage_array}))
        artifacts.append(artifact_entry('terrain', copied['terrain'], 'deflate-blocks', True,
                                        {'coverage': coverage_array}))
        artifacts.append(artifact_entry('coverage', copied['coverage'], 'identity', False))
        artifacts.append(artifact_entry('icon', copied['icon'], 'identity', False))
        if 'cartography' in copied:
            artifacts.append(artifact_entry('cartography', copied['cartography'], 'identity', False))
        if 'includedRoutes' in copied:
            if not args.route_catalog_revision:
                raise ValueError('--route-catalog-revision is required when --routes-sqlite is supplied')
            artifact_by_role = {entry['id']: entry for entry in artifacts}
            # The current iOS installer compares every dependencies entry with a
            # same-named sibling artifact checksum. Keep this object to actual
            # artifact checksum entries; profile algorithm/spacing/datum belong
            # in routes.sqlite meta until the client contract is clarified.
            dependencies = {
                'routing': artifact_by_role['routingGraph']['sha256'],
                # Use elevationSha256 rather than elevation: the client's broad
                # "elevation" alias can resolve to terrainTiles before the
                # elevation.sqlite artifact, while this key is exact.
                'elevationSha256': artifact_by_role['terrain']['sha256'],
            }
            artifacts.append(artifact_entry('includedRoutes', copied['includedRoutes'], 'identity', False, {
                'schemaVersion': 2,
                'regionID': 'jmt-thru-hike',
                'catalogRevision': args.route_catalog_revision,
                'compatibleMapRevision': args.revision,
                'dependencies': dependencies,
            }))

        attribution = ('Map data © OpenStreetMap contributors · Elevation data © USGS 3DEP / '
                       'Mapzen Terrarium · John Muir Trail geometry derived from OSM relation 1244828')
        manifest = {
            'schemaVersion': 1,
            'regionID': 'jmt-thru-hike',
            'revision': args.revision,
            'name': 'John Muir Trail',
            'packKind': 'thru-hike',
            'generationDate': args.generation_date,
            'coverage': {'west': west, 'south': south, 'east': east, 'north': north},
            'footprint': footprint,
            'rendering': {
                'tileSchema': 'hydro-v1',
                'relief': 'high-detail',
                'attribution': attribution,
            },
            'attribution': attribution,
            'sources': [
                {
                    'id': 'osm',
                    'sourceType': 'Overpass API rectangular acquisition clipped to the JMT corridor before tiling',
                    'attribution': '© OpenStreetMap contributors',
                    'license': 'ODbL-1.0',
                    'date': args.generation_date[:10],
                },
                {
                    'id': 'jmt-centerline',
                    'sourceType': 'Pinned GPX publication derived from OSM route relation 1244828',
                    'attribution': '© OpenStreetMap contributors',
                    'license': 'ODbL-1.0',
                    'snapshot': 'data-pipeline/jmt-thru-hike/source-pin/john-muir-osm-rel1244828.gpx',
                    'pinnedSha256': pin_sha256,
                },
                {
                    'id': 'elevation',
                    'sourceType': 'z13 Terrarium RGB elevation tiles (AWS elevation-tiles-prod)',
                    'attribution': 'Elevation data © USGS 3DEP / Mapzen',
                    'license': 'Public-domain elevation source; Terrarium tile encoding',
                    'coverage': coverage_array,
                    'date': args.generation_date[:10],
                },
            ],
            'artifacts': artifacts,
        }
        write_json(output / 'manifest.json', manifest)
        report = {
            'output': str(output),
            'manifest': str(output / 'manifest.json'),
            'revision': args.revision,
            'coverage': coverage_array,
            'artifactCount': len(artifacts),
            'totalArtifactBytes': sum(int(entry['bytes']) for entry in artifacts),
            'includedRoutes': 'includedRoutes' in copied,
        }
        write_json(output.parent / (output.name + '-assembly-report.json'), report)
        print(json.dumps(report, indent=2, sort_keys=True))
        return 0
    except (OSError, ValueError, KeyError, json.JSONDecodeError, shutil.Error) as exc:
        print(f'error: {exc}', file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main())
