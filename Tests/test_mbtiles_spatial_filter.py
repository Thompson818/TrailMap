import importlib.util
import sqlite3
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location(
    "mbtiles_spatial_filter", ROOT / "data-pipeline/mbtiles_spatial_filter.py")
spatial_filter = importlib.util.module_from_spec(spec)
spec.loader.exec_module(spatial_filter)


class MbtilesSpatialFilterTests(unittest.TestCase):
    def test_prunes_normalized_tiles_wholly_outside_bounds(self):
        z = 14
        inside_x, inside_xyz_y = 2775, 6361
        outside_x, outside_xyz_y = inside_x, inside_xyz_y - 1

        def tms(xyz_y):
            return (1 << z) - 1 - xyz_y

        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "test.mbtiles"
            with sqlite3.connect(path) as db:
                db.executescript(
                    """
                    CREATE TABLE metadata (name TEXT, value TEXT);
                    CREATE TABLE map (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_id TEXT);
                    CREATE TABLE images (tile_data BLOB, tile_id TEXT, zoom_level INTEGER);
                    CREATE VIEW tiles AS SELECT map.zoom_level AS zoom_level,
                        map.tile_column AS tile_column, map.tile_row AS tile_row,
                        images.tile_data AS tile_data
                        FROM map JOIN images ON images.tile_id = map.tile_id
                        AND images.zoom_level = map.zoom_level;
                    """
                )
                rows = [
                    (z, inside_x, tms(inside_xyz_y), "inside"),
                    (z, outside_x, tms(outside_xyz_y), "outside"),
                ]
                db.executemany("INSERT INTO map VALUES(?,?,?,?)", rows)
                db.executemany(
                    "INSERT INTO images VALUES(?,?,?)",
                    [(b"inside", "inside", z), (b"outside", "outside", z)],
                )
            tile_west, tile_south, tile_east, _tile_north = spatial_filter.tile_lonlat_bounds(
                z, inside_x, inside_xyz_y)
            bounds = (tile_west - 0.001, tile_south - 0.001, tile_east + 0.001,
                      spatial_filter.tile_lonlat_bounds(z, inside_x, inside_xyz_y)[3] - 0.00001)
            result = spatial_filter.prune_tiles_outside_bounds(path, bounds, vacuum=False)
            self.assertEqual(result["inputTiles"], 2)
            self.assertEqual(result["prunedTiles"], 1)
            self.assertEqual(result["remainingTiles"], 1)
            with sqlite3.connect(path) as db:
                remaining = db.execute("SELECT tile_column, tile_row FROM tiles").fetchall()
                image_count = db.execute("SELECT COUNT(*) FROM images").fetchone()[0]
            self.assertEqual(remaining, [(inside_x, tms(inside_xyz_y))])
            self.assertEqual(image_count, 1)

    def test_tile_at_boundary_intersects_envelope(self):
        z = 14
        west, south, east, north = spatial_filter.tile_lonlat_bounds(z, 100, 200)
        self.assertFalse(spatial_filter.tile_wholly_outside(z, 100, 200, (west, south, east, north)))
        self.assertTrue(spatial_filter.tile_wholly_outside(z, 100, 199, (west, south, east, north)))


if __name__ == "__main__":
    unittest.main()
