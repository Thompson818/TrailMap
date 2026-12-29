#!/usr/bin/env python3
"""Build terrain.pmtiles (Terrarium PNG tiles) for a region whose extent exceeds
the local 3DEP DEM, using AWS elevation-tiles-prod Terrarium z13 tiles as the
elevation source (same source the contour builder uses).

Reuses the download/mosaic machinery of build_region_contours_from_terrarium.py:
  1. download z13 Terrarium tiles covering --bounds into a source MBTiles (cached;
     re-used on re-runs),
  2. mosaic them into one elevation grid,
  3. render Web-Mercator Terrarium-encoded PNG tiles for --min-zoom..--max-zoom
     with bilinear interpolation,
  4. write MBTiles and convert to PMTiles with the pmtiles CLI.

Usage:
  python3 build_terrain_from_terrarium.py \
    --bounds -120.455,38.710,-119.915,39.150 \
    --output build/tahoe-terrain-expanded \
    --pmtiles /tmp/trailmap-tools/pmtiles/pmtiles \
    --min-zoom 8 --max-zoom 13
"""
from __future__ import annotations
import argparse
import hashlib
import io
import json
import math
import sqlite3
import subprocess
import sys
from pathlib import Path

import numpy as np
from PIL import Image

sys.path.insert(0, str(Path(__file__).parent))
from build_region_contours_from_terrarium import (  # noqa: E402
    make_download_mbtiles, load_elevation, tile_xy,
)


def tile_range(bounds, zoom):
    west, south, east, north = bounds
    n = 1 << zoom

    def x_of(lon):
        return int((lon + 180.0) / 360.0 * n)

    def y_of(lat):
        lat = math.radians(max(-85.05112878, min(85.05112878, lat)))
        return int((1.0 - math.asinh(math.tan(lat)) / math.pi) / 2.0 * n)

    # Exact coverage: only tiles intersecting the footprint, no padding.
    # Tiles straddling the boundary are kept (they intersect); tiles wholly
    # outside are never emitted. Coverage parity spec Round5.
    x0 = max(0, x_of(west))
    x1 = min(n - 1, x_of(east))
    y0 = max(0, y_of(north))
    y1 = min(n - 1, y_of(south))
    return x0, y0, x1, y1


def tile_bounds(zoom, x, y):
    n = 1 << zoom
    west = x / n * 360.0 - 180.0
    east = (x + 1) / n * 360.0 - 180.0

    def lat_of(ty):
        return math.degrees(math.atan(math.sinh(math.pi * (1 - 2 * ty / n))))
    north = lat_of(y)
    south = lat_of(y + 1)
    return west, south, east, north


def lonlat_grid(zoom, x, y, size):
    n = 1 << zoom
    pixel_centers = (np.arange(size, dtype=np.float64) + 0.5) / size
    xs = (x + pixel_centers) * (360.0 / n) - 180.0
    ys = np.degrees(np.arctan(np.sinh(np.pi * (1.0 - 2.0 * (y + pixel_centers) / n))))
    lon = np.repeat(xs[None, :], size, axis=0)
    lat = np.repeat(ys[:, None], size, axis=1)
    return lon, lat


def sample_mosaic(lon_grid, lat_grid, mosaic_lons, mosaic_lats, dem):
    """Bilinear sample of the mosaic.

    mosaic_lons: ascending 1-D longitudes of pixel centers (width,)
    mosaic_lats: ascending 1-D latitudes of pixel centers (height,) matching dem rows
    dem: (height, width) float array; row 0 is southernmost.
    """
    h, w = dem.shape
    dx = mosaic_lons[1] - mosaic_lons[0]
    # Terrarium pixels are evenly spaced in Mercator y, not latitude.
    south, north = np.arcsinh(np.tan(np.radians(mosaic_lats[[0, -1]])))
    dy = (north - south) / (h - 1)
    col = (lon_grid - mosaic_lons[0]) / dx
    row = (np.arcsinh(np.tan(np.radians(lat_grid))) - south) / dy
    valid = (col >= 0) & (col <= w - 1) & (row >= 0) & (row <= h - 1)
    col = np.clip(col, 0, w - 1)
    row = np.clip(row, 0, h - 1)
    c0 = np.floor(col).astype(np.int32)
    r0 = np.floor(row).astype(np.int32)
    c1 = np.minimum(c0 + 1, w - 1)
    r1 = np.minimum(r0 + 1, h - 1)
    dc = col - c0
    dr = row - r0
    v00 = dem[r0, c0]
    v01 = dem[r0, c1]
    v10 = dem[r1, c0]
    v11 = dem[r1, c1]
    out = (v00 * (1 - dc) * (1 - dr) + v01 * dc * (1 - dr) +
           v10 * (1 - dc) * dr + v11 * dc * dr)
    finite = np.isfinite(out)
    out[~(valid & finite)] = np.nan
    return out


def terrarium_png(elevation, size):
    h = elevation.astype(np.float64)
    nodata = ~np.isfinite(h)
    h = np.clip(h, -32768.0, 32767.999)
    v = h + 32768.0
    r = np.floor(v / 256.0)
    g = np.floor(v % 256.0)
    b = np.floor((v - np.floor(v)) * 256.0)
    rgb = np.stack([r, g, b], axis=-1).astype(np.uint8)
    rgb[nodata] = 0
    image = Image.fromarray(rgb, 'RGB')
    if image.size != (size, size):
        image = image.resize((size, size), Image.Resampling.BILINEAR)
    buffer = io.BytesIO()
    image.save(buffer, 'PNG', optimize=False, compress_level=6)
    return buffer.getvalue()


def write_mbtiles(path, tiles, metadata):
    if path.exists():
        path.unlink()
    db = sqlite3.connect(path)
    db.execute('CREATE TABLE metadata (name TEXT, value TEXT)')
    db.execute('CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB)')
    db.execute('CREATE UNIQUE INDEX tile_index on tiles (zoom_level, tile_column, tile_row)')
    for key, value in metadata.items():
        db.execute('INSERT INTO metadata VALUES (?, ?)', (key, str(value)))
    db.executemany('INSERT INTO tiles VALUES (?, ?, ?, ?)', tiles)
    db.commit()
    db.close()


def missing_source_tiles(source: Path, bounds) -> int:
    """Count z13 source tiles required for bounds but absent from a cache."""
    west, south, east, north = bounds
    with sqlite3.connect(source) as db:
        row = db.execute('SELECT MAX(zoom_level) FROM tiles').fetchone()
        if row is None or row[0] is None:
            return 1
        zoom = int(row[0])
        x0, y0 = tile_xy(west, north, zoom)
        x1, y1 = tile_xy(east, south, zoom)
        missing = 0
        n = 1 << zoom
        for x in range(x0, x1 + 1):
            for y in range(y0, y1 + 1):
                tms_y = n - 1 - y
                found = db.execute(
                    'SELECT 1 FROM tiles WHERE zoom_level=? AND tile_column=? AND tile_row IN (?,?) LIMIT 1',
                    (zoom, x, tms_y, y)).fetchone()
                if not found:
                    missing += 1
        return missing


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bounds', required=True, help='west,south,east,north')
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--pmtiles', default='pmtiles')
    parser.add_argument('--min-zoom', type=int, default=8)
    parser.add_argument('--max-zoom', type=int, default=13)
    parser.add_argument('--name', default='TrailMap terrain (Terrarium-sourced)')
    args = parser.parse_args()

    bounds = tuple(map(float, args.bounds.split(',')))
    west, south, east, north = bounds
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)

    # 1. fetch/cache z13 terrarium source
    source = output / 'terrarium-source.mbtiles'
    if source.exists():
        missing = missing_source_tiles(source, bounds)
        if missing:
            print(f'cached {source} is missing {missing} required tiles; refreshing cache', flush=True)
            source.unlink()
        else:
            print(f'reusing cached {source}', flush=True)
    if not source.exists():
        print('downloading Terrarium z13 source tiles...', flush=True)
        make_download_mbtiles(source, bounds)

    # 2. mosaic
    print('loading elevation mosaic...', flush=True)
    lons, lats_asc, dem, zsrc = load_elevation(source, bounds)
    # load_elevation returns latitude ascending (it flips), dem rows aligned to lats_asc
    print(f'mosaic {dem.shape[1]}x{dem.shape[0]} from z{zsrc}; lon {lons[0]:.4f}..{lons[-1]:.4f} lat {lats_asc[0]:.4f}..{lats_asc[-1]:.4f}', flush=True)
    finite_fraction = float(np.mean(np.isfinite(dem)))
    print(f'mosaic valid fraction {finite_fraction:.3f}', flush=True)

    # 3. render tiles
    tiles = []
    total = 0
    rendered = 0
    for zoom in range(args.min_zoom, args.max_zoom + 1):
        x0, y0, x1, y1 = tile_range(bounds, zoom)
        count = (x1 - x0 + 1) * (y1 - y0 + 1)
        print(f'z{zoom}: tiles x[{x0}..{x1}] y[{y0}..{y1}] ({count})', flush=True)
        for y in range(y0, y1 + 1):
            for x in range(x0, x1 + 1):
                lon, lat = lonlat_grid(zoom, x, y, 256)
                elev = sample_mosaic(lon, lat, lons, lats_asc, dem)
                png = terrarium_png(elev, 256)
                row = (1 << zoom) - 1 - y
                tiles.append((zoom, x, row, png))
                total += len(png)
                rendered += 1
        print(f'  cumulative png bytes {total:,}', flush=True)

    metadata = {
        'name': args.name,
        'format': 'png',
        'mime_type': 'image/png',
        'encoding': 'terrarium',
        'minzoom': str(args.min_zoom),
        'maxzoom': str(args.max_zoom),
        'bounds': f'{west},{south},{east},{north}',
        'center': f'{(west+east)/2},{(south+north)/2},{args.min_zoom}',
        'type': 'baselayer',
        'version': '1.0.0',
        'description': 'Terrarium terrain-RGB tiles built from AWS elevation-tiles-prod z13 mosaic',
        'attribution': 'Elevation data © USGS 3DEP / Mapzen Terrarium (AWS terrain tiles)',
        'scheme': 'xyz',
    }
    mbtiles = output / 'terrain.mbtiles'
    write_mbtiles(mbtiles, tiles, metadata)
    print(f'Wrote {mbtiles} ({mbtiles.stat().st_size:,} bytes, {rendered} tiles)', flush=True)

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
        'source': 'aws elevation-tiles-prod terrarium z13',
        'mosaicValidFraction': round(finite_fraction, 4),
        'tiles': rendered,
    }
    (output / 'terrain.json').write_text(json.dumps(info, indent=2, sort_keys=True) + '\n')
    print(json.dumps(info, indent=2, sort_keys=True), flush=True)


if __name__ == '__main__':
    main()
