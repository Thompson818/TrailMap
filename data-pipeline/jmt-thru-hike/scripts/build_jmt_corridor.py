#!/usr/bin/env python3
"""Build the John Muir Trail adaptive-corridor footprint.

Inputs are deliberately local and pinned: either the GPX copy of OSM relation
1244828 in ``source-pin/`` or a pinned Overpass JSON response. The tool writes:

  * jmt-centerline.geojson — unordered source way fragments for audit;
  * jmt-corridor-footprint-<width>.geojson — one Feature whose geometry is the
    advertised corridor footprint;
  * jmt-footprint-<width>.multipolygon.json — manifest-ready MultiPolygon;
  * jmt-corridor-plan-<width>.json — bounds, lengths, area, topology and tile
    intersection counts used for sizing/review.

The rectangular coverage object is derived from the footprint envelope. It is
an acquisition/index hint only; exact coverage membership is the polygon.

Requires: Python 3.10+, shapely>=2, pyproj. No network access is performed.
"""
from __future__ import annotations

import argparse
import json
import math
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

from pyproj import CRS, Transformer
from shapely.geometry import LineString, MultiPolygon, Polygon, box, mapping, shape
from shapely.geometry.polygon import orient
from shapely.ops import transform, unary_union


def local_name(tag: str) -> str:
    return tag.rsplit('}', 1)[-1]


def parse_gpx(path: Path) -> list[list[list[float]]]:
    """Return track segments as WGS84 [lon,lat] coordinate lists."""
    try:
        root = ET.parse(path).getroot()
    except (OSError, ET.ParseError) as exc:
        raise ValueError(f'could not parse GPX {path}: {exc}') from exc
    segments = []
    for segment in root.iter():
        if local_name(segment.tag) != 'trkseg':
            continue
        coords = []
        for point in segment.iter():
            if local_name(point.tag) != 'trkpt':
                continue
            try:
                lon = float(point.attrib['lon'])
                lat = float(point.attrib['lat'])
            except (KeyError, ValueError):
                continue
            if math.isfinite(lon) and math.isfinite(lat):
                coords.append([lon, lat])
        if len(coords) >= 2:
            segments.append(coords)
    if not segments:
        raise ValueError(f'no usable trkseg geometry in {path}')
    return segments


def parse_overpass(path: Path) -> list[list[list[float]]]:
    """Return way geometry from a pinned Overpass JSON response."""
    try:
        document = json.loads(path.read_text(encoding='utf-8'))
    except (OSError, json.JSONDecodeError) as exc:
        raise ValueError(f'could not parse Overpass JSON {path}: {exc}') from exc
    segments = []
    for element in document.get('elements', []):
        if element.get('type') != 'way':
            continue
        geometry = element.get('geometry') or []
        coords = []
        for point in geometry:
            lon = point.get('lon')
            lat = point.get('lat')
            if type(lon) in (int, float) and type(lat) in (int, float):
                coords.append([float(lon), float(lat)])
        if len(coords) >= 2:
            segments.append(coords)
    if not segments:
        raise ValueError(f'no usable way geometry in {path}')
    return segments


def read_geojson_geometries(path: Path) -> list:
    data = json.loads(path.read_text(encoding='utf-8'))
    if data.get('type') == 'FeatureCollection':
        geometries = [feature.get('geometry') for feature in data.get('features', [])]
    elif data.get('type') == 'Feature':
        geometries = [data.get('geometry')]
    else:
        geometries = [data]
    result = []
    for geometry in geometries:
        if not geometry:
            continue
        geom = shape(geometry)
        if geom.is_empty or not geom.is_valid:
            raise ValueError(f'invalid or empty geometry in {path}')
        result.append(geom)
    return result


def bounds_of_segments(segments: list[list[list[float]]]) -> tuple[float, float, float, float]:
    xs = [coord[0] for segment in segments for coord in segment]
    ys = [coord[1] for segment in segments for coord in segment]
    return min(xs), min(ys), max(xs), max(ys)


def haversine_m(a: list[float], b: list[float]) -> float:
    radius = 6_371_008.8
    lat1 = math.radians(a[1])
    lat2 = math.radians(b[1])
    dlat = lat2 - lat1
    dlon = math.radians(b[0] - a[0])
    h = math.sin(dlat / 2) ** 2 + math.cos(lat1) * math.cos(lat2) * math.sin(dlon / 2) ** 2
    return 2 * radius * math.asin(math.sqrt(min(1.0, max(0.0, h))))


def line_length_m(coords: list[list[float]]) -> float:
    return sum(haversine_m(a, b) for a, b in zip(coords, coords[1:]))


def tile_xy_fraction(lon: float, lat: float, zoom: int) -> tuple[float, float]:
    n = 1 << zoom
    x = (lon + 180.0) / 360.0 * n
    clipped = max(-85.05112878, min(85.05112878, lat))
    merc = math.log(math.tan(math.radians(clipped)) + 1.0 / math.cos(math.radians(clipped)))
    y = (1.0 - merc / math.pi) / 2.0 * n
    return x, y


def tile_range(bounds: tuple[float, float, float, float], zoom: int) -> tuple[int, int, int, int]:
    west, south, east, north = bounds
    n = 1 << zoom
    xwf, ysf = tile_xy_fraction(west, south, zoom)
    xef, ynf = tile_xy_fraction(east, north, zoom)
    x0 = max(0, int(math.floor(xwf)))
    x1 = min(n - 1, int(math.floor(xef)))
    y0 = max(0, int(math.floor(ynf)))
    y1 = min(n - 1, int(math.floor(ysf)))
    return x0, y0, x1, y1


def tile_bounds(zoom: int, x: int, y: int) -> tuple[float, float, float, float]:
    n = 1 << zoom
    west = x / n * 360.0 - 180.0
    east = (x + 1) / n * 360.0 - 180.0

    def latitude(row: int) -> float:
        return math.degrees(math.atan(math.sinh(math.pi * (1.0 - 2.0 * row / n))))

    north = latitude(y)
    south = latitude(y + 1)
    return west, south, east, north


def tile_intersection_report(footprint, bounds, min_zoom: int, max_zoom: int) -> dict:
    report = {}
    for zoom in range(min_zoom, max_zoom + 1):
        x0, y0, x1, y1 = tile_range(bounds, zoom)
        rectangular = 0
        intersecting = 0
        for x in range(x0, x1 + 1):
            for y in range(y0, y1 + 1):
                rectangular += 1
                if footprint.intersects(box(*tile_bounds(zoom, x, y))):
                    intersecting += 1
        report[str(zoom)] = {
            'rectangularEnvelopeTiles': rectangular,
            'corridorIntersectingTiles': intersecting,
            'approximateTileReductionPercent': round((1.0 - intersecting / rectangular) * 100.0, 1) if rectangular else 0.0,
        }
    return report


def ring_vertex_count(geom) -> int:
    polygons = [geom] if geom.geom_type == 'Polygon' else list(geom.geoms) if geom.geom_type == 'MultiPolygon' else []
    total = 0
    for polygon in polygons:
        total += len(polygon.exterior.coords)
        total += sum(len(ring.coords) for ring in polygon.interiors)
    return total


def polygon_parts(geom) -> list[Polygon]:
    if geom.geom_type == 'Polygon':
        return [geom]
    if geom.geom_type == 'MultiPolygon':
        return list(geom.geoms)
    raise ValueError(f'corridor buffer produced unexpected geometry type {geom.geom_type}')


def multipolygon_json(polygons: list[Polygon]) -> dict:
    return {
        'type': 'MultiPolygon',
        'coordinates': [mapping(orient(polygon))['coordinates'] for polygon in polygons],
    }


def write_json(path: Path, value) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2, ensure_ascii=False, sort_keys=True, allow_nan=False) + '\n', encoding='utf-8')


def width_label(width_km: float) -> str:
    text = f'{width_km:g}'.replace('.', 'p')
    return text + 'km'


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument('--gpx', type=Path, help='pinned GPX containing trkseg way fragments')
    source.add_argument('--overpass-json', type=Path, help='pinned Overpass JSON for the route relation')
    parser.add_argument('--include-geometry', type=Path, action='append', default=[],
                        help='approved access/resupply GeoJSON geometry to union before buffering; repeatable')
    parser.add_argument('--width-km', type=float, default=8.0,
                        help='advertised corridor half-width in kilometres (default 8)')
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--simplify-meters', type=float, default=25.0)
    parser.add_argument('--processing-buffer-km', type=float, default=2.0,
                        help='extra source-acquisition envelope beyond the advertised corridor')
    parser.add_argument('--max-ring-vertices', type=int, default=12000,
                        help='match the iOS RegionFootprint validation budget')
    parser.add_argument('--tile-min-zoom', type=int, default=6)
    parser.add_argument('--tile-max-zoom', type=int, default=15)
    args = parser.parse_args()

    if not math.isfinite(args.width_km) or not 0.5 <= args.width_km <= 50:
        parser.error('--width-km must be finite and between 0.5 and 50')
    if not math.isfinite(args.simplify_meters) or not 0 <= args.simplify_meters <= 1000:
        parser.error('--simplify-meters must be finite and between 0 and 1000')
    if not math.isfinite(args.processing_buffer_km) or not 0 <= args.processing_buffer_km <= 20:
        parser.error('--processing-buffer-km must be finite and between 0 and 20')

    try:
        segments = parse_gpx(args.gpx) if args.gpx else parse_overpass(args.overpass_json)
        track_bounds = bounds_of_segments(segments)
        trail_geometries = [LineString(segment) for segment in segments]
        access_geometries = []
        for path in args.include_geometry:
            access_geometries.extend(read_geojson_geometries(path))
        all_geometries = trail_geometries + access_geometries
        if not all_geometries:
            raise ValueError('no input geometries')

        west, south, east, north = unary_union(all_geometries).bounds
        center_lon = (west + east) / 2.0
        center_lat = (south + north) / 2.0
        wgs84 = CRS.from_epsg(4326)
        metric = CRS.from_proj4(
            f'+proj=aeqd +lat_0={center_lat:.8f} +lon_0={center_lon:.8f} +datum=WGS84 +units=m +no_defs'
        )
        forward = Transformer.from_crs(wgs84, metric, always_xy=True)
        inverse = Transformer.from_crs(metric, wgs84, always_xy=True)

        local_inputs = [transform(forward.transform, geom) for geom in all_geometries]
        local_union = unary_union(local_inputs)
        local_exact = local_union.buffer(args.width_km * 1000.0, quad_segs=16)
        if local_exact.is_empty or not local_exact.is_valid:
            raise ValueError('corridor buffer is empty or invalid')
        if not local_exact.covers(local_union):
            raise ValueError('unsimplified corridor buffer does not cover its inputs')

        tolerance = args.simplify_meters
        chosen = local_exact
        while True:
            candidate = local_exact if tolerance == 0 else local_exact.simplify(tolerance, preserve_topology=True)
            if ring_vertex_count(candidate) <= args.max_ring_vertices or tolerance >= 800:
                chosen = candidate
                break
            tolerance = max(1.0, tolerance * 2.0)
        if ring_vertex_count(chosen) > args.max_ring_vertices:
            raise ValueError(
                f'corridor still has {ring_vertex_count(chosen)} ring vertices after {tolerance:g} m simplification; '
                f'iOS budget is {args.max_ring_vertices}'
            )
        lw, ls, le, ln = chosen.bounds
        margin = args.processing_buffer_km * 1000.0
        processing_local = box(lw - margin, ls - margin, le + margin, ln + margin).segmentize(1000.0)
        pw, ps, pe, pn = transform(inverse.transform, processing_local).bounds
        processing_bounds = {'west': pw, 'south': ps, 'east': pe, 'north': pn}

        polygons = [orient(polygon) for polygon in polygon_parts(transform(inverse.transform, chosen))]
        if not 1 <= len(polygons) <= 64:
            raise ValueError(f'corridor has {len(polygons)} polygons; iOS validation allows at most 64')

        footprint_geometry = multipolygon_json(polygons)
        rehydrated = shape(footprint_geometry)
        fw, fs, fe, fn = rehydrated.bounds
        coverage = {'west': fw, 'south': fs, 'east': fe, 'north': fn}
        label = width_label(args.width_km)
        args.output.mkdir(parents=True, exist_ok=True)

        centerline_features = []
        source_length_m = 0.0
        for index, segment in enumerate(segments):
            source_length_m += line_length_m(segment)
            centerline_features.append({
                'type': 'Feature',
                'properties': {
                    'sourceSegment': index,
                    'pointCount': len(segment),
                    'osmRelation': 1244828,
                    'ordering': 'source-fragment-order-not-hiking-order',
                },
                'geometry': {'type': 'LineString', 'coordinates': segment},
            })
        write_json(args.output / 'jmt-centerline.geojson', {
            'type': 'FeatureCollection',
            'features': centerline_features,
        })

        feature = {
            'type': 'Feature',
            'properties': {
                'id': 'jmt-thru-hike',
                'name': 'John Muir Trail corridor',
                'packKind': 'thru-hike',
                'corridorHalfWidthKm': args.width_km,
                'source': 'OSM relation 1244828, pinned input',
                'attribution': 'OpenStreetMap contributors',
                'license': 'ODbL-1.0',
            },
            'geometry': footprint_geometry,
        }
        write_json(args.output / f'jmt-corridor-footprint-{label}.geojson', {
            'type': 'FeatureCollection',
            'features': [feature],
        })
        write_json(args.output / f'jmt-footprint-{label}.multipolygon.json', footprint_geometry)

        local_final = transform(forward.transform, rehydrated)
        area_km2 = local_final.area / 1_000_000.0
        plan = {
            'schemaVersion': 1,
            'id': 'jmt-thru-hike',
            'status': 'candidate-not-yet-approved',
            'input': str(args.gpx or args.overpass_json),
            'includeGeometry': [str(path) for path in args.include_geometry],
            'corridorHalfWidthKm': args.width_km,
            'simplifyMetersUsed': tolerance,
            'sourceTrack': {
                'osmRelation': 1244828,
                'segments': len(segments),
                'pointCount': sum(len(segment) for segment in segments),
                'lengthKm': round(source_length_m / 1000.0, 2),
                'unbufferedBounds': {
                    'west': track_bounds[0], 'south': track_bounds[1],
                    'east': track_bounds[2], 'north': track_bounds[3],
                },
            },
            'coverage': coverage,
            'processingBufferKm': args.processing_buffer_km,
            'processingBounds': processing_bounds,
            'footprint': {
                'type': 'MultiPolygon',
                'polygonCount': len(polygons),
                'ringVertexCount': ring_vertex_count(rehydrated),
                'areaKm2Approx': round(area_km2, 2),
            },
            'tileIntersections': tile_intersection_report(
                rehydrated, (fw, fs, fe, fn), args.tile_min_zoom, args.tile_max_zoom
            ),
            'coverageContract': {
                'rectangularCoverageIsIndexHintOnly': True,
                'membershipGeometry': 'footprint MultiPolygon',
                'requiredClientBehavior': 'inverse-footprint mask plus polygon route/location membership',
                'rasterTileRule': 'emit only tiles intersecting the footprint; pixels inside edge tiles still require client mask',
                'vectorRule': 'clip source geometry to the footprint before tiling; rectangular tile clipping alone is insufficient',
            },
        }
        write_json(args.output / f'jmt-corridor-plan-{label}.json', plan)
        print(json.dumps({
            'output': str(args.output),
            'coverage': coverage,
            'processingBounds': processing_bounds,
            'areaKm2Approx': round(area_km2, 2),
            'ringVertexCount': ring_vertex_count(rehydrated),
            'lengthKm': round(source_length_m / 1000.0, 2),
        }, indent=2, sort_keys=True))
        return 0
    except (OSError, ValueError, json.JSONDecodeError) as exc:
        print(f'error: {exc}', file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main())
