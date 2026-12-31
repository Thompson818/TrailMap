#!/usr/bin/env python3
"""Build corridor-pruned Terrarium terrain PMTiles for the JMT pilot.

This is the adaptive counterpart of ``build_terrain_from_terrarium.py``:

  * downloads/caches z13 Terrarium sources over the larger processing bbox;
  * emits package tiles only when their tile bbox intersects the corridor
    footprint;
  * masks elevation samples outside the footprint to the existing Terrarium
    no-data sentinel encoding before PNG compression.

The mask is a size/coverage optimization, not the client coverage contract.
Web and iOS must still draw the inverse-footprint overlay because tiles and
raster pixels are rectangular. Requires numpy, Pillow, shapely>=2, pyproj and
the pmtiles CLI. Network access occurs only when the source cache is absent.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import subprocess
import sys
from pathlib import Path

import numpy as np
import shapely
from shapely.geometry import box, shape
from shapely.ops import unary_union

PIPELINE_DIR = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(PIPELINE_DIR))
from build_region_contours_from_terrarium import load_elevation, make_download_mbtiles  # noqa: E402
from build_terrain_from_terrarium import (  # noqa: E402
    lonlat_grid, sample_mosaic, terrarium_png, tile_bounds, tile_range, write_mbtiles,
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


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def parse_bounds(value: str) -> tuple[float, float, float, float]:
    parts = [float(part) for part in value.split(',')]
    if len(parts) != 4:
        raise argparse.ArgumentTypeError('bounds must be west,south,east,north')
    west, south, east, north = parts
    if not west < east or not south < north:
        raise argparse.ArgumentTypeError('invalid bounds')
    return west, south, east, north


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--processing-bounds', type=parse_bounds, required=True,
                        help='larger west,south,east,north source acquisition bbox')
    parser.add_argument('--footprint', type=Path, required=True,
                        help='corridor FeatureCollection/Feature/MultiPolygon GeoJSON')
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--source-mbtiles', type=Path,
                        help='existing rectangular Terrarium z13 cache; no network access')
    parser.add_argument('--download', action='store_true',
                        help='explicitly permit Terrarium network download when cache is absent')
    parser.add_argument('--pmtiles', default='pmtiles')
    parser.add_argument('--min-zoom', type=int, default=8)
    parser.add_argument('--max-zoom', type=int, default=12)
    parser.add_argument('--name', default='TrailMap JMT corridor terrain')
    args = parser.parse_args()

    try:
        footprint = read_footprint(args.footprint)
        fw, fs, fe, fn = footprint.bounds
        coverage_bounds = (fw, fs, fe, fn)
        output = args.output.resolve()
        output.mkdir(parents=True, exist_ok=True)

        if args.source_mbtiles:
            if args.download:
                raise ValueError('choose either --source-mbtiles or --download, not both')
            source = args.source_mbtiles
            if not source.is_file():
                raise ValueError(f'--source-mbtiles does not exist: {source}')
            print(f'reusing cached {source}', flush=True)
        elif args.download:
            source = output / 'terrarium-source-processing.mbtiles'
            if not source.exists():
                print('downloading Terrarium z13 source tiles for processing bbox...', flush=True)
                make_download_mbtiles(source, args.processing_bounds)
            else:
                print(f'reusing cached {source}', flush=True)
        else:
            raise ValueError('provide --source-mbtiles for offline reuse or --download to permit network access')

        print('loading elevation mosaic...', flush=True)
        lons, lats_asc, dem, zsrc = load_elevation(source, args.processing_bounds)
        finite_fraction = float(np.mean(np.isfinite(dem)))
        print(
            f'mosaic {dem.shape[1]}x{dem.shape[0]} from z{zsrc}; valid fraction {finite_fraction:.3f}',
            flush=True,
        )

        tiles = []
        uncompressed_png_bytes = 0
        rectangular_count = 0
        emitted = 0
        per_zoom = {}
        for zoom in range(args.min_zoom, args.max_zoom + 1):
            x0, y0, x1, y1 = tile_range(coverage_bounds, zoom)
            zoom_rectangular = (x1 - x0 + 1) * (y1 - y0 + 1)
            zoom_emitted = 0
            print(f'z{zoom}: envelope tiles x[{x0}..{x1}] y[{y0}..{y1}] ({zoom_rectangular})', flush=True)
            for y in range(y0, y1 + 1):
                for x in range(x0, x1 + 1):
                    rectangular_count += 1
                    if not footprint.intersects(box(*tile_bounds(zoom, x, y))):
                        continue
                    lon, lat = lonlat_grid(zoom, x, y, 256)
                    elev = sample_mosaic(lon, lat, lons, lats_asc, dem)
                    inside = shapely.intersects_xy(footprint, lon, lat)
                    elev = np.where(inside, elev, np.nan)
                    png = terrarium_png(elev, 256)
                    row = (1 << zoom) - 1 - y
                    tiles.append((zoom, x, row, png))
                    uncompressed_png_bytes += len(png)
                    zoom_emitted += 1
                    emitted += 1
            per_zoom[str(zoom)] = {
                'rectangularEnvelopeTiles': zoom_rectangular,
                'emittedCorridorTiles': zoom_emitted,
                'omittedWhollyOutsideTiles': zoom_rectangular - zoom_emitted,
            }
            print(f'  z{zoom}: emitted {zoom_emitted}/{zoom_rectangular}; cumulative png bytes {uncompressed_png_bytes:,}', flush=True)

        west, south, east, north = coverage_bounds
        metadata = {
            'name': args.name,
            'format': 'png',
            'mime_type': 'image/png',
            'encoding': 'terrarium',
            'minzoom': str(args.min_zoom),
            'maxzoom': str(args.max_zoom),
            'bounds': f'{west},{south},{east},{north}',
            'center': f'{(west + east) / 2},{(south + north) / 2},{args.min_zoom}',
            'type': 'baselayer',
            'version': '1.0.0',
            'description': 'Corridor-pruned and footprint-masked Terrarium terrain-RGB tiles built from AWS elevation-tiles-prod z13 mosaic',
            'attribution': 'Elevation data © USGS 3DEP / Mapzen Terrarium (AWS terrain tiles)',
            'scheme': 'xyz',
            'trailmap:footprintSha256': sha256_file(args.footprint),
        }
        mbtiles = output / 'terrain.mbtiles'
        write_mbtiles(mbtiles, tiles, metadata)
        print(f'Wrote {mbtiles} ({mbtiles.stat().st_size:,} bytes, {emitted} tiles)', flush=True)

        archive = output / 'terrain.pmtiles'
        archive.unlink(missing_ok=True)
        subprocess.run([str(args.pmtiles), 'convert', str(mbtiles), str(archive)], check=True)
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        info = {
            'archive': str(archive),
            'bytes': archive.stat().st_size,
            'sha256': digest,
            'encoding': 'terrarium',
            'minZoom': args.min_zoom,
            'maxZoom': args.max_zoom,
            'bounds': [west, south, east, north],
            'processingBounds': list(args.processing_bounds),
            'footprint': str(args.footprint),
            'footprintSha256': sha256_file(args.footprint),
            'source': 'aws elevation-tiles-prod terrarium z13',
            'mosaicValidFraction': round(finite_fraction, 4),
            'tiles': emitted,
            'rectangularEnvelopeTiles': rectangular_count,
            'omittedWhollyOutsideTiles': rectangular_count - emitted,
            'perZoom': per_zoom,
            'outsideFootprintPixels': 'encoded as the existing Terrarium no-data sentinel; clients still require polygon masks',
        }
        (output / 'terrain.json').write_text(json.dumps(info, indent=2, sort_keys=True) + '\n', encoding='utf-8')
        print(json.dumps(info, indent=2, sort_keys=True), flush=True)
        return 0
    except (OSError, ValueError, json.JSONDecodeError, subprocess.CalledProcessError) as exc:
        print(f'error: {exc}', file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main())
