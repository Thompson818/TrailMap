#!/usr/bin/env python3
"""Build a footprint-masked elevation.sqlite for the JMT corridor pilot.

The app-facing grid remains rectangular because elevation.sqlite is a grid
format, not a tile archive. Adaptivity is achieved inside the grid: pixels
outside the corridor footprint are written as nodata before deflate
compression. Valid pixels retain the exact reader contract documented in
``build_glacier_elevation.py`` (256x256 raw-deflate int16 blocks).

Source acquisition uses the wider processing bbox; output rows are the tighter
footprint coverage bbox. Network access is needed only when the Terrarium
source cache is absent and ``--download`` is supplied.
"""
from __future__ import annotations

import argparse
import concurrent.futures
import io
import json
import math
import sqlite3
import sys
import time
import zlib
from pathlib import Path

import numpy as np
from PIL import Image
from shapely import intersects_xy
from shapely.geometry import shape
from shapely.ops import unary_union

PIPELINE_DIR = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(PIPELINE_DIR))
from build_region_contours_from_terrarium import ZOOM, fetch_tile, tile_xy, bounds_for_pixel_grid  # noqa: E402

STEP_LON = 1.0 / 9000.0
STEP_LAT = 1.0 / 12000.0
BLOCK = 256
BLOCK_BYTES = BLOCK * BLOCK * 2
NODATA = -32768
GRID_DDL = """CREATE TABLE grid(id INTEGER PRIMARY KEY, west REAL, north REAL, stepLon REAL,
            stepLat REAL, columns INTEGER, rows INTEGER, encoding TEXT, horizontalCRS TEXT,
            verticalDatum TEXT, noData INTEGER, sourceRevision TEXT)"""
BLOCKS_DDL = """CREATE TABLE blocks(gridID INTEGER, blockX INTEGER, blockY INTEGER, encoding TEXT,
            data BLOB, PRIMARY KEY(gridID,blockX,blockY)) WITHOUT ROWID"""


def parse_bounds(value: str) -> tuple[float, float, float, float]:
    parts = [float(part) for part in value.split(',')]
    if len(parts) != 4:
        raise argparse.ArgumentTypeError('bounds must be west,south,east,north')
    west, south, east, north = parts
    if not west < east or not south < north:
        raise argparse.ArgumentTypeError('invalid bounds')
    return west, south, east, north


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


def download_source(path: Path, bounds) -> None:
    west, south, east, north = bounds
    x0, y0 = tile_xy(west, north, ZOOM)
    x1, y1 = tile_xy(east, south, ZOOM)
    tiles = [(x, y) for x in range(x0, x1 + 1) for y in range(y0, y1 + 1)]
    print(f'fetching {len(tiles)} Terrarium z{ZOOM} tiles', flush=True)
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        fetched = list(pool.map(lambda pair: fetch_tile(*pair), tiles))
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists():
        path.unlink()
    with sqlite3.connect(path) as db:
        db.executescript(
            'CREATE TABLE metadata (name TEXT, value TEXT);'
            'CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB);'
            'CREATE UNIQUE INDEX tile_index ON tiles(zoom_level,tile_column,tile_row);')
        db.executemany('INSERT INTO tiles VALUES(?,?,?,?)',
                       [(ZOOM, x, (1 << ZOOM) - 1 - y, data) for x, y, data in fetched])
        db.executemany('INSERT INTO metadata VALUES(?,?)', [
            ('name', 'Terrarium elevation source'), ('format', 'png'),
            ('encoding', 'terrarium'), ('scheme', 'tms'),
            ('minzoom', str(ZOOM)), ('maxzoom', str(ZOOM)),
            ('bounds', f'{west},{south},{east},{north}')])


def load_mosaic(source: Path, bounds):
    west, south, east, north = bounds
    with sqlite3.connect(source) as db:
        z = int(db.execute('SELECT MAX(zoom_level) FROM tiles').fetchone()[0])
        x0, y0 = tile_xy(west, north, z)
        x1, y1 = tile_xy(east, south, z)
        width, height = (x1 - x0 + 1) * 256, (y1 - y0 + 1) * 256
        elevation = np.full((height, width), np.nan, dtype=np.float32)
        n = 1 << z
        missing = 0
        for x in range(x0, x1 + 1):
            for y in range(y0, y1 + 1):
                tms_y = n - 1 - y
                row = db.execute(
                    'SELECT tile_data FROM tiles WHERE zoom_level=? AND tile_column=? AND tile_row=?',
                    (z, x, tms_y)).fetchone()
                if not row:
                    missing += 1
                    continue
                with Image.open(io.BytesIO(row[0])) as image:
                    rgb = np.asarray(image.convert('RGB'), dtype=np.float32)
                tile = rgb[:, :, 0] * 256 + rgb[:, :, 1] + rgb[:, :, 2] / 256 - 32768
                elevation[(y - y0) * 256:(y - y0) * 256 + 256,
                          (x - x0) * 256:(x - x0) * 256 + 256] = tile
    if missing:
        raise RuntimeError(f'{missing} terrarium tiles missing from cache')
    lons, lats_desc = bounds_for_pixel_grid(x0, y0, z, width, height)
    return lons, lats_desc[::-1].copy(), np.flipud(elevation), z


def build(bounds, processing_bounds, footprint, source: Path, out_dir: Path, source_revision: str):
    west, south, east, north = bounds
    out_dir.mkdir(parents=True, exist_ok=True)
    print('loading mosaic...', flush=True)
    lons, lats_asc, dem, zsrc = load_mosaic(source, processing_bounds)
    print(f'mosaic {dem.shape[1]}x{dem.shape[0]} z{zsrc} valid '
          f'{100 * float(np.mean(np.isfinite(dem))):.1f}%', flush=True)

    columns = int(math.ceil((east - west) / STEP_LON))
    rows = int(math.ceil((north - south) / STEP_LAT))
    # Recenter east/south on the exact output grid so edge behavior is stable.
    east = west + columns * STEP_LON
    south = north - rows * STEP_LAT
    print(f'grid {columns}x{rows} coverage adjusted to {west},{south},{east},{north}', flush=True)
    blocks_x = (columns + BLOCK - 1) // BLOCK
    blocks_y = (rows + BLOCK - 1) // BLOCK

    src_lon0 = float(lons[0])
    src_dx = float(lons[1] - lons[0])
    src_h, src_w = dem.shape
    # Terrarium source rows are uniformly spaced in Web-Mercator y, not in
    # geographic latitude. Convert target latitudes before interpolation; the
    # distortion is small over the JMT envelope but material on steep terrain.
    src_merc_south, src_merc_north = np.arcsinh(np.tan(np.radians(lats_asc[[0, -1]])))
    src_merc_dy = (src_merc_north - src_merc_south) / (src_h - 1)

    db_path = out_dir / 'elevation.sqlite'
    if db_path.exists():
        db_path.unlink()
    db = sqlite3.connect(db_path)
    db.execute('PRAGMA journal_mode=OFF')
    db.execute('PRAGMA synchronous=OFF')
    db.execute(GRID_DDL)
    db.execute(BLOCKS_DDL)
    db.execute(
        'INSERT INTO grid VALUES(?,?,?,?,?,?,?,?,?,?,?,?)',
        (1, west, north, STEP_LON, STEP_LAT, columns, rows, 'int16-le',
         'EPSG:4326', 'NAVD88', NODATA, source_revision))
    db.commit()

    total_bytes = 0
    valid_pixels = 0
    t0 = time.time()
    for by in range(blocks_y):
        stripe_rows = min(BLOCK, rows - by * BLOCK)
        row_indexes = np.arange(by * BLOCK, by * BLOCK + stripe_rows, dtype=np.float64)
        out_lats = north - (row_indexes + 0.5) * STEP_LAT
        out_lons = west + (np.arange(columns, dtype=np.float64) + 0.5) * STEP_LON

        col = (out_lons - src_lon0) / src_dx
        out_merc = np.arcsinh(np.tan(np.radians(out_lats)))
        rowf = (out_merc - src_merc_south) / src_merc_dy
        c0 = np.floor(col).astype(np.int64)
        cfrac = col - c0
        valid_c = (col >= 0) & (col <= src_w - 1)
        c0c = np.clip(c0, 0, src_w - 1)
        c1c = np.clip(c0 + 1, 0, src_w - 1)

        stripe = np.full((stripe_rows, columns), NODATA, dtype=np.int16)
        for band in range(0, stripe_rows, 64):
            rslice = slice(band, min(band + 64, stripe_rows))
            lats_band = out_lats[rslice]
            corridor = intersects_xy(
                footprint,
                np.repeat(out_lons[None, :], len(lats_band), axis=0),
                np.repeat(lats_band[:, None], columns, axis=1),
            )
            active_cols = np.flatnonzero(corridor.any(axis=0))
            if active_cols.size == 0:
                continue
            # The corridor is narrow and diagonal. Restrict interpolation to the
            # columns touched by this row band rather than paying for the full
            # rectangular envelope on every row.
            corridor_active = corridor[:, active_cols]
            col_active = col[active_cols]
            c0_active = c0[active_cols]
            cfrac_active = cfrac[active_cols]
            valid_c_active = valid_c[active_cols]
            c0c_active = c0c[active_cols]
            c1c_active = c1c[active_cols]
            rf = rowf[rslice]
            r0 = np.floor(rf).astype(np.int64)
            rfrac = rf - r0
            valid_r = (rf >= 0) & (rf <= src_h - 1)
            r0c = np.clip(r0, 0, src_h - 1)
            r1c = np.clip(r0 + 1, 0, src_h - 1)
            v00 = dem[r0c[:, None], c0c_active[None, :]].astype(np.float64)
            v01 = dem[r0c[:, None], c1c_active[None, :]].astype(np.float64)
            v10 = dem[r1c[:, None], c0c_active[None, :]].astype(np.float64)
            v11 = dem[r1c[:, None], c1c_active[None, :]].astype(np.float64)
            dc = cfrac_active[None, :]
            dr = rfrac[:, None]
            out = (v00 * (1 - dc) * (1 - dr) + v01 * dc * (1 - dr) +
                   v10 * (1 - dc) * dr + v11 * dc * dr)
            ok = valid_r[:, None] & valid_c_active[None, :] & np.isfinite(out) & corridor_active
            vals = np.rint(out).astype(np.int64)
            vals = np.clip(vals, NODATA + 1, 32767)
            band_out = np.full((len(lats_band), columns), NODATA, dtype=np.int16)
            band_out[:, active_cols] = np.where(ok, vals, NODATA).astype(np.int16)
            stripe[rslice] = band_out
            valid_pixels += int(np.count_nonzero(ok))

        for bx in range(blocks_x):
            block = np.full((BLOCK, BLOCK), NODATA, dtype=np.int16)
            x0 = bx * BLOCK
            xw = min(BLOCK, columns - x0)
            block[:stripe_rows, :xw] = stripe[:, x0:x0 + xw]
            raw = block.astype('<i2').tobytes()
            compressor = zlib.compressobj(9, zlib.DEFLATED, -15)
            blob = compressor.compress(raw) + compressor.flush()
            total_bytes += len(blob)
            db.execute('INSERT INTO blocks VALUES(?,?,?,?,?)', (1, bx, by, 'deflate', blob))
        db.commit()
        print(f'block row {by + 1}/{blocks_y} ({time.time() - t0:.0f}s)', flush=True)

    db.commit()
    db.execute('VACUUM')
    db.close()
    result = {
        'path': str(db_path),
        'bytes': db_path.stat().st_size,
        'compressedBlobBytes': total_bytes,
        'validPixels': valid_pixels,
        'coverage': {'west': west, 'south': south, 'east': east, 'north': north},
        'processingBounds': list(processing_bounds),
        'sourceZoom': zsrc,
    }
    print(json.dumps(result, indent=2), flush=True)
    return result


def validate(db_path: Path) -> list[dict]:
    sys.path.insert(0, str(PIPELINE_DIR))
    from build_glacier_elevation import swift_height
    refs = [
        ('Happy Isles', -119.557779, 37.732821, 1230.0),
        ('Forester Pass', -118.3725, 36.6940, 4009.0),
        ('Mount Whitney summit area', -118.292138, 36.578590, 4421.0),
    ]
    results = []
    print('\nvalidation (Swift-reader round-trip):', flush=True)
    for name, lon, lat, expected in refs:
        got = swift_height(db_path, lon, lat)
        diff = None if got is None else got - expected
        result = {'name': name, 'sampledMeters': got, 'referenceMeters': expected, 'diffMeters': diff}
        results.append(result)
        print(f'  {name}: sampled {got} m (reference ~{expected} m)' if got is not None
              else f'  {name}: NO DATA', flush=True)
    return results


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--footprint', type=Path, required=True)
    parser.add_argument('--processing-bounds', type=parse_bounds, required=True)
    parser.add_argument('--output', type=Path, required=True, help='output directory')
    parser.add_argument('--source-mbtiles', type=Path)
    parser.add_argument('--download', action='store_true')
    parser.add_argument('--source-revision', default=f'jmt-terrarium-z{ZOOM}-{time.strftime("%Y%m%d")}')
    args = parser.parse_args()
    try:
        footprint = read_footprint(args.footprint)
        west, south, east, north = footprint.bounds
        if args.download:
            source = args.output / 'terrarium-source.mbtiles'
            if not source.exists():
                download_source(source, args.processing_bounds)
        elif args.source_mbtiles:
            source = args.source_mbtiles
        else:
            parser.error('provide --source-mbtiles or --download')
        build((west, south, east, north), args.processing_bounds, footprint, source,
              args.output.resolve(), args.source_revision)
        validation = validate(args.output.resolve() / 'elevation.sqlite')
        bad = [item for item in validation if item['sampledMeters'] is None or abs(item['diffMeters']) > 150]
        if bad:
            raise ValueError(f'elevation reference validation failed: {bad}')
        return 0
    except (OSError, RuntimeError, ValueError, sqlite3.Error, json.JSONDecodeError) as exc:
        print(f'error: {exc}', file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main())
