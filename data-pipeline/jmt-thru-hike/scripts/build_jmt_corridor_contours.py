#!/usr/bin/env python3
"""Build corridor-clipped contour PMTiles for the JMT pilot.

Contour lines are generated from the full processing DEM first, then intersected
with the corridor footprint. This deliberately avoids artificial contour edges
that a NaN mask could introduce before contouring. Only after vector clipping
are tiles written, so the shipped archive is adaptive even though contour
generation is compute-intensive.

Requires contourpy, numpy, Pillow, shapely>=2, tippecanoe and pmtiles. Network
access occurs only with --download and no reusable source cache.
"""
from __future__ import annotations

import argparse
import json
import math
import subprocess
import sys
from pathlib import Path

import contourpy
import numpy as np
from shapely.geometry import LineString, mapping, shape
from shapely.ops import unary_union

PIPELINE_DIR = Path(__file__).resolve().parents[2]
JMT_DIR = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PIPELINE_DIR))
from build_region_contours_from_terrarium import (  # noqa: E402
    line_length, load_elevation, make_download_mbtiles,
)


def read_footprint(path: Path):
    data = json.loads(path.read_text(encoding='utf-8'))
    if data.get('type') == 'FeatureCollection':
        geometries = [feature.get('geometry') for feature in data.get('features', [])]
    elif data.get('type') == 'Feature':
        geometries = [data.get('geometry')]
    else:
        geometries = [data]
    shapes = []
    for geometry in geometries:
        if geometry:
            geom = shape(geometry)
            if geom.is_empty or not geom.is_valid:
                raise ValueError(f'invalid footprint geometry in {path}')
            shapes.append(geom)
    if not shapes:
        raise ValueError(f'no footprint geometry in {path}')
    return unary_union(shapes)


def line_parts(geom) -> list[LineString]:
    if geom.is_empty:
        return []
    if geom.geom_type == 'LineString':
        return [geom]
    if geom.geom_type == 'MultiLineString':
        return list(geom.geoms)
    if geom.geom_type == 'GeometryCollection':
        result = []
        for part in geom.geoms:
            result.extend(line_parts(part))
        return result
    return []


def parse_bounds(value: str) -> tuple[float, float, float, float]:
    parts = [float(part) for part in value.split(',')]
    if len(parts) != 4:
        raise argparse.ArgumentTypeError('bounds must be west,south,east,north')
    west, south, east, north = parts
    if not west < east or not south < north:
        raise argparse.ArgumentTypeError('invalid bounds')
    return west, south, east, north


def rounded_coords(line) -> list[list[float]]:
    return [[round(float(x), 6), round(float(y), 6)] for x, y in line.coords]


def build(source: Path, out: Path, processing_bounds, footprint, footprint_path: Path, interval,
          minimum_zoom, maximum_zoom, pixel_stride, tippecanoe, pmtiles) -> dict:
    longitude, latitude, dem, source_zoom = load_elevation(source, processing_bounds)
    if pixel_stride > 1:
        longitude = longitude[::pixel_stride]
        latitude = latitude[::pixel_stride]
        dem = dem[::pixel_stride, ::pixel_stride]
    finite = dem[np.isfinite(dem)]
    if not finite.size:
        raise ValueError('Terrarium archive has no intersecting data')
    levels = np.arange(math.ceil(float(finite.min()) / interval) * interval,
                       math.floor(float(finite.max()) / interval) * interval + interval * .5,
                       interval)
    generator = contourpy.contour_generator(x=longitude, y=latitude, z=dem,
                                            name='serial', corner_mask=True)
    out.parent.mkdir(parents=True, exist_ok=True)
    geojsonl = out.with_suffix('.geojsonl')
    stats = {'generatedLines': 0, 'writtenLines': 0, 'clippedLines': 0, 'droppedLines': 0, 'shortPartsDropped': 0}
    with geojsonl.open('w', encoding='utf-8') as handle:
        for level in levels:
            is_index = int(round(level / (interval * 5))) * (interval * 5) == level
            for raw_line in generator.lines(float(level)):
                if len(raw_line) < 2:
                    continue
                stats['generatedLines'] += 1
                coordinates = [[round(float(x), 6), round(float(y), 6)] for x, y in raw_line]
                if line_length(coordinates) < 45:
                    stats['shortPartsDropped'] += 1
                    continue
                line = LineString(coordinates)
                if footprint.covers(line):
                    parts = [line]
                    was_clipped = False
                elif not footprint.intersects(line):
                    stats['droppedLines'] += 1
                    continue
                else:
                    parts = line_parts(line.intersection(footprint))
                    was_clipped = True
                wrote_part = False
                for part_index, part in enumerate(parts):
                    part_coords = rounded_coords(part)
                    if len(part_coords) < 2 or line_length(part_coords) < 45:
                        stats['shortPartsDropped'] += 1
                        continue
                    feature = {
                        'type': 'Feature',
                        'properties': {
                            'elevation_m': int(round(level)),
                            'index': bool(is_index),
                        },
                        'geometry': {'type': 'LineString', 'coordinates': part_coords},
                    }
                    if was_clipped and len(parts) > 1:
                        feature['properties']['corridor_part'] = part_index
                    handle.write(json.dumps(feature, separators=(',', ':')) + '\n')
                    stats['writtenLines'] += 1
                    wrote_part = True
                if wrote_part and was_clipped:
                    stats['clippedLines'] += 1
                elif not wrote_part and not parts:
                    stats['droppedLines'] += 1

    fw, fs, fe, fn = footprint.bounds
    # Native-Windows replacement for the former Tippecanoe invocation. The
    # contour GeoJSONL is already polygon-clipped; the generic corridor tiler
    # performs Web-Mercator slicing/simplification, MVTv2 encoding, gzip
    # compression, MBTiles assembly, and official PMTiles CLI conversion. The
    # legacy ``tippecanoe`` parameter remains accepted for command-line
    # compatibility but is deliberately not required or executed.
    command = [
        sys.executable, str(JMT_DIR / 'scripts' / 'build_jmt_native_tiles.py'),
        '--layer', 'contour=' + str(geojsonl),
        f'--bounds={fw},{fs},{fe},{fn}',
        '--footprint', str(footprint_path),
        '--output-archive', str(out),
        '--min-zoom', str(minimum_zoom), '--max-zoom', str(maximum_zoom),
        '--profile', 'contour',
        '--name', out.stem,
        '--description', 'JMT corridor-clipped 20 m contours with 100 m index lines',
        '--attribution', 'Elevation data © USGS 3DEP / Mapzen Terrarium',
        '--pmtiles', str(pmtiles),
    ]
    subprocess.run(command, check=True, cwd=PIPELINE_DIR)
    result = {
        'source': str(source),
        'archive': str(out),
        'bounds': [fw, fs, fe, fn],
        'processingBounds': list(processing_bounds),
        'sourceZoom': source_zoom,
        'pixelStride': pixel_stride,
        'effectivePixelSizeMetersApprox': round(
            156543.03392 * math.cos(math.radians((processing_bounds[1] + processing_bounds[3]) / 2))
            / (1 << source_zoom) * pixel_stride,
            1,
        ),
        'intervalMeters': interval,
        'indexIntervalMeters': interval * 5,
        'bytes': out.stat().st_size,
        'stats': stats,
    }
    print(json.dumps(result, indent=2), flush=True)
    return result


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source-mbtiles', type=Path)
    parser.add_argument('--download', action='store_true')
    parser.add_argument('--processing-bounds', type=parse_bounds, required=True,
                        help='larger west,south,east,north source acquisition bbox')
    parser.add_argument('--footprint', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--interval', type=float, default=20)
    parser.add_argument('--pixel-stride', type=int, default=2)
    parser.add_argument('--min-zoom', type=int, default=10)
    parser.add_argument('--max-zoom', type=int, default=14)
    parser.add_argument('--tippecanoe', default='tippecanoe')
    parser.add_argument('--pmtiles', default='pmtiles')
    args = parser.parse_args()

    try:
        if args.pixel_stride < 1:
            parser.error('--pixel-stride must be >= 1')
        footprint = read_footprint(args.footprint)
        if args.download:
            source = args.output.with_suffix('.source.mbtiles')
            if not source.exists():
                make_download_mbtiles(source, args.processing_bounds)
        elif args.source_mbtiles:
            source = args.source_mbtiles
        else:
            parser.error('provide --source-mbtiles or --download')
        build(source, args.output, args.processing_bounds, footprint, args.footprint, args.interval,
              args.min_zoom, args.max_zoom, args.pixel_stride, args.tippecanoe, args.pmtiles)
        return 0
    except (OSError, ValueError, json.JSONDecodeError, subprocess.CalledProcessError) as exc:
        print(f'error: {exc}', file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main())
