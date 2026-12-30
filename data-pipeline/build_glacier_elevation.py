#!/usr/bin/env python3
"""Build elevation.sqlite for Glacier National Park in the exact format the
iOS TahoeTerrain reader (TrailMap/TahoeRouting.swift) consumes.

Format contract (reverse-engineered from TrailMap/TahoeDevelopment/elevation.sqlite
and the Swift reader):

  grid table:   one row, id=1
      west, north     lon/lat of the WEST/NORTH EDGE of pixel (0,0); pixel (x,y)
                      center is lon = west + (x+0.5)*stepLon,
                      lat = north - (y+0.5)*stepLat. Row 0 is northernmost.
      stepLon,stepLat degrees per pixel (Tahoe: 1/9000 lon, 1/12000 lat)
      columns, rows   total pixel dimensions
      encoding        'int16-le' (grid-level metadata)
      noData          -32768
  blocks table: PRIMARY KEY(gridID, blockX, blockY)
      each block covers 256x256 pixels, row-major within the block,
      little-endian int16 meters; block index: bx = x//256, by = y//256.
      encoding 'deflate' => data is a RAW deflate stream (no zlib header,
      Apple COMPRESSION_ZLIB) inflating to exactly 131072 bytes
      (256*256*2). Edge blocks are padded with the nodata sentinel.
      Value -32768 (Int16.min) is nodata; all other values are meters.

Elevation source: AWS elevation-tiles-prod Terrarium z13 tiles
(elevation_m = R*256 + G + B/256 - 32768), downloaded fresh into a cache
MBTiles in this script's output directory. The glacier terrain.mbtiles build
cache is NOT used as the source because its z13 tiles were re-rendered through
a uniform-latitude-spacing bilinear resample; pristine source tiles avoid that
registration error. Sampling here uses the true (non-uniform, web-mercator)
latitude coordinate of every source row.

Usage:
  python3 build_glacier_elevation.py [--output build/glacier-elevation]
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

sys.path.insert(0, str(Path(__file__).parent))
from build_region_contours_from_terrarium import (  # noqa: E402
    ZOOM, fetch_tile, tile_xy, bounds_for_pixel_grid,
)

BOUNDS = (-114.25, 48.40, -113.12, 49.02)  # west, south, east, north
STEP_LON = 1.0 / 9000.0    # degrees/pixel, same as Tahoe elevation.sqlite
STEP_LAT = 1.0 / 12000.0
BLOCK = 256
BLOCK_BYTES = BLOCK * BLOCK * 2  # 131072
NODATA = -32768
GRID_DDL = """CREATE TABLE grid(id INTEGER PRIMARY KEY, west REAL, north REAL, stepLon REAL,
                stepLat REAL, columns INTEGER, rows INTEGER, encoding TEXT, horizontalCRS TEXT,
                verticalDatum TEXT, noData INTEGER, sourceRevision TEXT)"""
BLOCKS_DDL = """CREATE TABLE blocks(gridID INTEGER, blockX INTEGER, blockY INTEGER, encoding TEXT,
                data BLOB, PRIMARY KEY(gridID,blockX,blockY)) WITHOUT ROWID"""


def download_source(path: Path, bounds) -> None:
    """Fetch z13 Terrarium tiles covering bounds into a TMS-row MBTiles cache."""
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
    """Decode Terrarium tiles into one elevation mosaic.

    Returns (lons, lats_asc, dem) where lons are ascending pixel-center
    longitudes, lats_asc ascending pixel-center latitudes (south to north,
    non-uniform spacing because web mercator), and dem[row, col] with
    row 0 = southernmost, aligned with lats_asc.
    """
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



def resolve_repo_path(path: Path) -> Path:
    if path.is_absolute() or path.exists():
        return path
    repo_relative = Path(__file__).resolve().parents[1] / path
    return repo_relative if repo_relative.exists() else path


def load_footprint(plan_path: Path):
    from shapely import make_valid
    from shapely.geometry import shape

    plan = json.loads(plan_path.read_text())
    footprint = shape(plan['footprint'])
    if not footprint.is_valid:
        footprint = make_valid(footprint)
    return footprint

def build(bounds, out_dir: Path, source_mbtiles: Path | None = None,
          source_revision: str = 'glacier-terrarium', footprint_plan: Path | None = None):
    west, south, east, north = bounds
    out_dir.mkdir(parents=True, exist_ok=True)
    footprint = load_footprint(resolve_repo_path(footprint_plan)) if footprint_plan else None

    source = source_mbtiles.resolve() if source_mbtiles else out_dir / 'terrarium-source.mbtiles'
    if not source.exists():
        download_source(source, bounds)
    else:
        print(f'reusing cached {source}', flush=True)

    print('loading mosaic...', flush=True)
    lons, lats_asc, dem, zsrc = load_mosaic(source, bounds)
    print(f'mosaic {dem.shape[1]}x{dem.shape[0]} z{zsrc} '
          f'lon {lons[0]:.5f}..{lons[-1]:.5f} lat {lats_asc[0]:.5f}..{lats_asc[-1]:.5f} '
          f'valid {100 * float(np.mean(np.isfinite(dem))):.1f}%', flush=True)

    # Output grid: edges exactly on the bounds, steps identical to Tahoe.
    columns = int(round((east - west) / STEP_LON))
    rows = int(round((north - south) / STEP_LAT))
    print(f'grid {columns}x{rows} stepLon {STEP_LON} stepLat {STEP_LAT}', flush=True)
    blocks_x = (columns + BLOCK - 1) // BLOCK
    blocks_y = (rows + BLOCK - 1) // BLOCK

    # Source mosaic axes. Longitude spacing is uniform; latitude is not
    # (web mercator), so fractional source rows are located with np.interp
    # against the true latitude of every source row.
    src_lon0 = float(lons[0])
    src_dx = float(lons[1] - lons[0])
    src_h, src_w = dem.shape
    src_rows_index = np.arange(src_h, dtype=np.float64)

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
         'EPSG:4326', 'NAVD88', NODATA,
         f'{source_revision}-z{zsrc}-{time.strftime("%Y%m%d")}'))
    db.commit()

    total_bytes = 0
    skipped_blocks = 0
    t0 = time.time()
    for by in range(blocks_y):
        # Sample one stripe of 256 output rows (row 0 = northernmost).
        stripe_rows = min(BLOCK, rows - by * BLOCK)
        out_lats = north - (np.arange(by * BLOCK, by * BLOCK + stripe_rows,
                                      dtype=np.float64) + 0.5) * STEP_LAT
        out_lons = west + (np.arange(columns, dtype=np.float64) + 0.5) * STEP_LON

        col = (out_lons - src_lon0) / src_dx          # fractional source cols
        rowf = np.interp(out_lats, lats_asc, src_rows_index)  # fractional source rows

        c0 = np.floor(col).astype(np.int64)
        cfrac = col - c0
        valid_c = (col >= 0) & (col <= src_w - 1)
        c0c = np.clip(c0, 0, src_w - 1)
        c1c = np.clip(c0 + 1, 0, src_w - 1)

        stripe = np.full((stripe_rows, columns), NODATA, dtype=np.int16)
        for band in range(0, stripe_rows, 64):  # chunk rows to bound memory
            rslice = slice(band, min(band + 64, stripe_rows))
            rf = rowf[rslice]
            r0 = np.floor(rf).astype(np.int64)
            rfrac = rf - r0
            valid_r = (rf >= 0) & (rf <= src_h - 1)
            r0c = np.clip(r0, 0, src_h - 1)
            r1c = np.clip(r0 + 1, 0, src_h - 1)
            # bilinear gather: (rows x cols) via advanced indexing
            v00 = dem[r0c[:, None], c0c[None, :]].astype(np.float64)
            v01 = dem[r0c[:, None], c1c[None, :]].astype(np.float64)
            v10 = dem[r1c[:, None], c0c[None, :]].astype(np.float64)
            v11 = dem[r1c[:, None], c1c[None, :]].astype(np.float64)
            dc = cfrac[None, :]
            dr = rfrac[:, None]
            out = (v00 * (1 - dc) * (1 - dr) + v01 * dc * (1 - dr) +
                   v10 * (1 - dc) * dr + v11 * dc * dr)
            ok = valid_r[:, None] & valid_c[None, :] & np.isfinite(out)
            vals = np.rint(out).astype(np.int64)
            vals = np.clip(vals, NODATA + 1, 32767)
            band_out = np.where(ok, vals, NODATA).astype(np.int16)
            stripe[rslice] = band_out

        # Cut the stripe into 256x256 blocks, pad edges with nodata, deflate.
        for bx in range(blocks_x):
            block = np.full((BLOCK, BLOCK), NODATA, dtype=np.int16)
            x0 = bx * BLOCK
            xw = min(BLOCK, columns - x0)
            if footprint is not None:
                from shapely.geometry import box
                block_west = west + x0 * STEP_LON
                block_east = min(east, west + (x0 + BLOCK) * STEP_LON)
                block_north = north - by * BLOCK * STEP_LAT
                block_south = max(south, north - (by + 1) * BLOCK * STEP_LAT)
                if not footprint.intersects(box(block_west, block_south, block_east, block_north)):
                    skipped_blocks += 1
                    continue
            block[:stripe_rows, :xw] = stripe[:, x0:x0 + xw]
            raw = block.astype('<i2').tobytes()
            compressor = zlib.compressobj(9, zlib.DEFLATED, -15)
            blob = compressor.compress(raw) + compressor.flush()
            total_bytes += len(blob)
            db.execute('INSERT INTO blocks VALUES(?,?,?,?,?)',
                       (1, bx, by, 'deflate', blob))
        db.commit()
        print(f'block row {by + 1}/{blocks_y} ({time.time() - t0:.0f}s)', flush=True)

    db.commit()
    db.execute('VACUUM')
    db.close()
    print(f'wrote {db_path} compressed blob bytes {total_bytes:,}; skipped outside blocks {skipped_blocks:,}', flush=True)
    return db_path


def swift_height(db_path, lon, lat):
    """Reimplementation of the Swift TahoeTerrain.height(at:) lookup for
    validation: same block addressing, raw-deflate inflate, int16-le decode,
    nodata handling and bilinear interpolation."""
    db = sqlite3.connect(db_path)
    west, north, dx, dy, columns, rows = db.execute(
        'SELECT west,north,stepLon,stepLat,columns,rows FROM grid WHERE id=1').fetchone()
    x = (lon - west) / dx - 0.5
    y = (north - lat) / dy - 0.5
    if not (0 <= x < columns and 0 <= y < rows):
        return None
    column, row = int(math.floor(x)), int(math.floor(y))
    u, v = x - column, y - row

    def pixel(px, py):
        if not (0 <= px < columns and 0 <= py < rows):
            return None
        bx, by = px // BLOCK, py // BLOCK
        r = db.execute('SELECT data, encoding FROM blocks WHERE gridID=1 AND blockX=? AND blockY=?',
                       (bx, by)).fetchone()
        if not r:
            return None
        data = r[0]
        if r[1] in ('deflate', 'zlib'):
            data = zlib.decompress(data, -15)
        if len(data) != BLOCK_BYTES:
            return None
        i = 2 * ((py % BLOCK) * BLOCK + px % BLOCK)
        value = int.from_bytes(data[i:i + 2], 'little', signed=True)
        return None if value == -32768 else float(value)

    total = 0.0
    for (cx, ry, w) in [(column, row, (1 - u) * (1 - v)), (column + 1, row, u * (1 - v)),
                        (column, row + 1, (1 - u) * v), (column + 1, row + 1, u * v)]:
        if w <= 1e-10:
            continue
        value = pixel(cx, ry)
        if value is None:
            return None
        total += value * w
    return total


def validate(db_path):
    """Generic elevation validation for any region built with this script.

    The original version hardcoded Glacier landmarks, which made every other
    region report NO DATA. Validation now checks stored-block data quality and
    round-trips deterministic pixel centers through the Swift-reader model.
    """
    print('\nvalidation (stored data + Swift-reader round-trip):', flush=True)
    db = sqlite3.connect(db_path)
    west, north, dx, dy, columns, rows = db.execute(
        'SELECT west,north,stepLon,stepLat,columns,rows FROM grid WHERE id=1').fetchone()
    block_rows = list(db.execute(
        'SELECT blockX,blockY,data,encoding FROM blocks WHERE gridID=1 ORDER BY blockY,blockX'))
    db.close()
    if not block_rows:
        raise RuntimeError('elevation validation failed: no blocks present')

    total_values = 0
    valid_values = 0
    minimum = None
    maximum = None
    center_candidates = []
    for block_x, block_y, blob, encoding in block_rows:
        if encoding not in ('deflate', 'zlib'):
            raise RuntimeError(f'elevation validation failed: unsupported block encoding {encoding!r}')
        raw = zlib.decompress(blob, -15)
        if len(raw) != BLOCK_BYTES:
            raise RuntimeError(f'elevation validation failed: block ({block_x},{block_y}) inflates to {len(raw)} bytes')
        values = np.frombuffer(raw, dtype='<i2').astype(np.int32)
        valid = values[values != NODATA]
        total_values += len(values)
        valid_values += len(valid)
        if len(valid):
            minimum = int(valid.min()) if minimum is None else min(minimum, int(valid.min()))
            maximum = int(valid.max()) if maximum is None else max(maximum, int(valid.max()))
            local_x = min(BLOCK // 2, max(0, columns - block_x * BLOCK - 1))
            local_y = min(BLOCK // 2, max(0, rows - block_y * BLOCK - 1))
            center_value = int(values[local_y * BLOCK + local_x])
            if center_value != NODATA:
                center_candidates.append((block_x, block_y, local_x, local_y, center_value))

    if not valid_values or minimum is None:
        raise RuntimeError('elevation validation failed: all stored values are nodata')
    valid_fraction = valid_values / total_values if total_values else 0.0
    print(f'  blocks {len(block_rows)}; valid stored samples {100 * valid_fraction:.1f}%; '
          f'elevation range {minimum}..{maximum} m', flush=True)

    if not center_candidates:
        raise RuntimeError('elevation validation failed: no valid deterministic block-center sample')
    sample_indexes = sorted({round(index * (len(center_candidates) - 1) / 4)
                             for index in range(min(5, len(center_candidates)))})
    results = []
    failures = []
    for index in sample_indexes:
        block_x, block_y, local_x, local_y, expected = center_candidates[index]
        pixel_x = block_x * BLOCK + local_x
        pixel_y = block_y * BLOCK + local_y
        lon = west + (pixel_x + 0.5) * dx
        lat = north - (pixel_y + 0.5) * dy
        got = swift_height(db_path, lon, lat)
        diff = None if got is None else got - expected
        label = f'block({block_x},{block_y}) pixel({pixel_x},{pixel_y})'
        if diff is None or abs(diff) > 0.5:
            failures.append((label, expected, got))
        print(f'  {label}: sampled {got} m (stored {expected} m, diff {diff:+.2f} m)'
              if diff is not None else f'  {label}: NO DATA (stored {expected} m)', flush=True)
        results.append((label, got, expected, diff))
    if failures:
        raise RuntimeError(f'elevation Swift-reader round-trip failed for {len(failures)} samples')
    return {'blocks': len(block_rows), 'validFraction': valid_fraction,
            'minimum': minimum, 'maximum': maximum, 'samples': results}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path,
                        default=Path(__file__).parent / 'build' / 'glacier-elevation')
    parser.add_argument('--bounds', default=','.join(str(v) for v in BOUNDS))
    parser.add_argument('--source-mbtiles', type=Path,
                        help='existing Terrarium z13 cache for exactly these bounds; avoids duplicate downloads')
    parser.add_argument('--source-revision', default='glacier-terrarium')
    parser.add_argument('--footprint-plan', type=Path,
                        help='omit elevation blocks wholly outside this usable footprint')
    args = parser.parse_args()
    bounds = tuple(float(v) for v in args.bounds.split(','))
    out_dir = args.output.resolve()
    db_path = build(bounds, out_dir, args.source_mbtiles, args.source_revision, footprint_plan=args.footprint_plan)
    validate(db_path)


if __name__ == '__main__':
    main()
