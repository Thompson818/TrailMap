"""Build terrain.pmtiles (Terrarium PNG tiles) from a local DEM GeoTIFF.

Reads a float32 DEM (for example the USGS 3DEP export used by the Tahoe pack),
renders Web-Mercator PNG tiles in Terrarium elevation encoding for the requested
zoom range, writes an MBTiles archive, and converts it to PMTiles with the
pmtiles CLI so MapLibre can consume it through pmtiles:// with Range requests.
"""
import argparse
import hashlib
import io
import json
import math
import sqlite3
import struct
import subprocess
import sys
import zlib
from pathlib import Path

import numpy as np
import rasterio
from PIL import Image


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
    west, south, east, north = tile_bounds(zoom, x, y)
    xs = np.linspace(west, east, size, endpoint=False) + (east - west) / size / 2
    ys = np.linspace(north, south, size, endpoint=False) + (north - south) / size / 2
    lon = np.repeat(xs[None, :], size, axis=0)
    lat = np.repeat(ys[:, None], size, axis=1)
    return lon, lat


def sample_dem(dem, transform, lon, lat):
    # DEM is a north-up EPSG:4326 plate carrée grid; the affine transform maps
    # (lon, lat) directly to fractional (col, row).
    col = (np.asarray(lon, dtype=np.float64) - transform.c) / transform.a
    row = (np.asarray(lat, dtype=np.float64) - transform.f) / transform.e
    h, w = dem.shape
    valid = (col >= 0) & (col <= w - 1) & (row >= 0) & (row <= h - 1) & np.isfinite(dem[np.clip(row.astype(int), 0, h - 1), np.clip(col.astype(int), 0, w - 1)])
    col = np.clip(col, 0, w - 1.001)
    row = np.clip(row, 0, h - 1.001)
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
    out[~valid] = np.nan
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
    image = image.resize((size, size), Image.Resampling.BILINEAR) if image.size != (size, size) else image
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


def build(args):
    output = args.output.resolve()
    work = output / 'work'
    work.mkdir(parents=True, exist_ok=True)
    mbtiles = output / 'terrain.mbtiles'
    archive = output / 'terrain.pmtiles'

    with rasterio.open(args.dem) as src:
        dem = src.read(1)
        transform = src.transform
        bounds = src.bounds
        crs = src.crs
    west, south, east, north = bounds.left, bounds.bottom, bounds.right, bounds.top
    print(f'DEM {dem.shape[1]}x{dem.shape[0]} bounds=({west},{south},{east},{north}) crs={crs}', flush=True)

    tiles = []
    total = 0
    for zoom in range(args.min_zoom, args.max_zoom + 1):
        x0, y0, x1, y1 = tile_range((west, south, east, north), zoom)
        count = (x1 - x0 + 1) * (y1 - y0 + 1)
        print(f'z{zoom}: tiles x[{x0}..{x1}] y[{y0}..{y1}] ({count})', flush=True)
        for y in range(y0, y1 + 1):
            for x in range(x0, x1 + 1):
                lon, lat = lonlat_grid(zoom, x, y, 256)
                elev = sample_dem(dem, transform, lon, lat)
                png = terrarium_png(elev, 256)
                row = (1 << zoom) - 1 - y
                tiles.append((zoom, x, row, png))
                total += len(png)
        print(f'  cumulative png bytes {total:,}', flush=True)

    metadata = {
        'name': 'TrailMap Tahoe terrain',
        'format': 'webp' if False else 'png',
        'mime_type': 'image/png',
        'encoding': 'terrarium',
        'minzoom': str(args.min_zoom),
        'maxzoom': str(args.max_zoom),
        'bounds': f'{west},{south},{east},{north}',
        'center': f'{(west+east)/2},{(south+north)/2},{args.min_zoom}',
        'type': 'baselayer',
        'version': '1.0.0',
        'description': 'USGS 3DEP Terrarium terrain-RGB tiles for TrailMap Tahoe',
        'attribution': 'Elevation data © USGS 3DEP',
        'scheme': 'xyz',
    }
    write_mbtiles(mbtiles, tiles, metadata)
    print(f'Wrote {mbtiles} ({mbtiles.stat().st_size:,} bytes)', flush=True)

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
        'dem': str(Path(args.dem).resolve()),
    }
    (output / 'terrain.json').write_text(json.dumps(info, indent=2, sort_keys=True) + '\n')
    print(json.dumps(info, indent=2, sort_keys=True), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--dem', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--pmtiles', type=Path, default='pmtiles')
    parser.add_argument('--min-zoom', type=int, default=8)
    parser.add_argument('--max-zoom', type=int, default=13)
    args = parser.parse_args()
    build(args)


if __name__ == '__main__':
    sys.exit(main())
