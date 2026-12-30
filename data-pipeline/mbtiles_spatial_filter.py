"""Spatial pruning helpers for Tippecanoe MBTiles intermediates."""
from __future__ import annotations

import argparse
import json
import math
import sqlite3
from pathlib import Path


def tile_lonlat_bounds(zoom: int, x: int, y: int) -> tuple[float, float, float, float]:
    count = 1 << zoom
    west = x / count * 360.0 - 180.0
    east = (x + 1) / count * 360.0 - 180.0

    def latitude(row: int) -> float:
        mercator = math.pi * (1.0 - 2.0 * row / count)
        return math.degrees(math.atan(math.sinh(mercator)))

    return west, latitude(y + 1), east, latitude(y)


def tile_wholly_outside(zoom: int, x: int, xyz_y: int, bounds) -> bool:
    west, south, east, north = bounds
    tile_west, tile_south, tile_east, tile_north = tile_lonlat_bounds(zoom, x, xyz_y)
    return tile_east <= west or tile_west >= east or tile_north <= south or tile_south >= north


def _schema_kind(db: sqlite3.Connection) -> tuple[str, str]:
    row = db.execute(
        "SELECT type FROM sqlite_master WHERE name='tiles' AND type IN ('table','view')"
    ).fetchone()
    if row is None:
        raise ValueError("MBTiles archive has no tiles table/view")
    if row[0] == "table":
        return "tiles", "tiles"
    map_row = db.execute(
        "SELECT type FROM sqlite_master WHERE name='map' AND type='table'"
    ).fetchone()
    if map_row is None:
        raise ValueError("normalized MBTiles tiles view has no map table")
    return "view", "map"


def prune_tiles_outside_bounds(mbtiles: Path, bounds, vacuum: bool = True) -> dict:
    """Delete tiles whose XYZ tile bounds are wholly outside ``bounds``.

    Tippecanoe's standard tile buffers can produce a few tile containers just
    beyond a fractional clip bounding box. Those containers are outside the
    acquisition contract and cannot add rendered coverage inside it, so remove
    them before converting the intermediate MBTiles archive to PMTiles.
    ``bounds`` is west,south,east,north in degrees. MBTiles rows are TMS and
    are converted to XYZ before evaluating their tile bounds.
    """
    mbtiles = Path(mbtiles)
    if len(bounds) != 4:
        raise ValueError("bounds must be west,south,east,north")
    with sqlite3.connect(mbtiles) as db:
        kind, mutable_table = _schema_kind(db)
        rows = list(db.execute(f"SELECT zoom_level,tile_column,tile_row FROM {mutable_table}"))
        outside = []
        for zoom, column, tms_row in rows:
            xyz_row = (1 << zoom) - 1 - tms_row
            if tile_wholly_outside(int(zoom), int(column), int(xyz_row), bounds):
                outside.append((int(zoom), int(column), int(tms_row), int(xyz_row)))
        db.executemany(
            f"DELETE FROM {mutable_table} WHERE zoom_level=? AND tile_column=? AND tile_row=?",
            [(zoom, column, tms_row) for zoom, column, tms_row, _xyz in outside],
        )
        if kind == "view":
            db.execute(
                "DELETE FROM images WHERE NOT EXISTS "
                "(SELECT 1 FROM map WHERE map.tile_id=images.tile_id "
                "AND map.zoom_level=images.zoom_level)"
            )
        remaining = db.execute(f"SELECT COUNT(*) FROM {mutable_table}").fetchone()[0]
    if vacuum and outside:
        with sqlite3.connect(mbtiles, isolation_level=None) as db:
            db.execute("VACUUM")
    return {
        "archive": str(mbtiles),
        "schema": kind,
        "inputTiles": len(rows),
        "prunedTiles": len(outside),
        "remainingTiles": remaining,
        "examples": [
            f"{zoom}/{column}/{xyz_row}"
            for zoom, column, _tms_row, xyz_row in outside[:8]
        ],
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mbtiles", type=Path)
    parser.add_argument("--bounds", required=True, help="west,south,east,north")
    parser.add_argument("--no-vacuum", action="store_true")
    args = parser.parse_args()
    bounds = tuple(float(part) for part in args.bounds.split(","))
    print(json.dumps(prune_tiles_outside_bounds(args.mbtiles, bounds, vacuum=not args.no_vacuum), indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
