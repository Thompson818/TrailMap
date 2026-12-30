#!/usr/bin/env python3
"""Focused regressions for polygon-aware pack coverage validation."""

import importlib.util
import json
import math
import sqlite3
import subprocess
import sys
import tempfile
import unittest
import zlib
from pathlib import Path
from types import SimpleNamespace

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))

from coverage_geometry import Footprint  # noqa: E402
import validate_coverage_parity as validator  # noqa: E402


def polygon(coords):
    return {"type": "Polygon", "coordinates": [coords]}


class FootprintGeometryTests(unittest.TestCase):
    def test_concave_corridor_points_and_samples(self):
        footprint = Footprint.from_geojson(polygon([
            [0, 0], [10, 0], [10, 10], [7, 10], [7, 4], [3, 4], [3, 10], [0, 10], [0, 0],
        ]))
        self.assertTrue(footprint.contains_point(2, 5))
        self.assertTrue(footprint.contains_point(5, 2))
        self.assertFalse(footprint.contains_point(5, 5))
        samples = footprint.interior_samples(24)
        self.assertGreaterEqual(len(samples), 12)
        self.assertTrue(all(footprint.contains_point(p["lon"], p["lat"]) for p in samples))

    def test_holes_are_excluded_from_points_bboxes_and_samples(self):
        footprint = Footprint.from_geojson({
            "type": "Polygon",
            "coordinates": [
                [[0, 0], [10, 0], [10, 10], [0, 10], [0, 0]],
                [[4, 4], [6, 4], [6, 6], [4, 6], [4, 4]],
            ],
        })
        self.assertTrue(footprint.contains_point(2, 2))
        self.assertFalse(footprint.contains_point(5, 5))
        self.assertFalse(footprint.intersects_bbox(4.25, 4.25, 5.75, 5.75))
        self.assertTrue(footprint.intersects_bbox(3.75, 3.75, 4.25, 4.25))
        samples = footprint.interior_samples(24)
        self.assertTrue(all(footprint.contains_point(p["lon"], p["lat"]) for p in samples))

    def test_tile_touching_only_at_boundary_is_not_positive_coverage(self):
        footprint = Footprint.from_geojson(polygon([[0, 0], [1, 0], [1, 1], [0, 1], [0, 0]]))
        self.assertTrue(footprint.intersects_bbox(-1, -1, 0, 0))
        self.assertFalse(footprint.intersects_bbox_area(-1, -1, 0, 0))
        self.assertTrue(footprint.intersects_bbox_area(-0.5, -0.5, 0.5, 0.5))

    def test_multipolygon_samples_cover_disconnected_members(self):
        footprint = Footprint.from_geojson({
            "type": "MultiPolygon",
            "coordinates": [
                [[[0, 0], [1, 0], [1, 1], [0, 1], [0, 0]]],
                [[[10, 0], [11, 0], [11, 1], [10, 1], [10, 0]]],
            ],
        })
        samples = footprint.interior_samples(24)
        self.assertTrue(any(p["lon"] < 2 for p in samples))
        self.assertTrue(any(p["lon"] > 9 for p in samples))
        self.assertTrue(all(footprint.contains_point(p["lon"], p["lat"]) for p in samples))
        self.assertTrue(all((p["lon"] > 9) == (p["polygon"] == 1) for p in samples))

    def test_thinned_samples_retain_small_middle_multipolygon_member(self):
        footprint = Footprint.from_geojson({
            "type": "MultiPolygon",
            "coordinates": [
                [[[0, 0], [10, 0], [10, 1], [0, 1], [0, 0]]],
                [[[20, 0], [20.2, 0], [20.2, 0.2], [20, 0.2], [20, 0]]],
                [[[30, 0], [40, 0], [40, 1], [30, 1], [30, 0]]],
            ],
        })
        samples = footprint.interior_samples(12)
        self.assertEqual({p["polygon"] for p in samples}, {0, 1, 2})

    def test_real_santa_cruz_corridor_sampling_is_fast_and_interior(self):
        plan = json.loads((ROOT / "data-pipeline/footprints/santa-cruz-mountains-plan.json").read_text())
        footprint = Footprint.from_geojson(plan["footprint"])
        samples = footprint.interior_samples(48)
        self.assertGreaterEqual(len(samples), 30)
        self.assertTrue(all(footprint.contains_point(p["lon"], p["lat"]) for p in samples))
        self.assertGreaterEqual(len({p["transect"] for p in samples}), 8)


class MetadataTests(unittest.TestCase):
    def _args(self, pack_dir):
        return SimpleNamespace(
            coverage_json=None, manifest=None, pack_dir=Path(pack_dir),
            footprint_plan=None, footprint=None, bounds_epsilon=1e-4,
        )

    def test_coverage_and_manifest_polygon_metadata_load(self):
        geometry = {
            "type": "MultiPolygon",
            "coordinates": [[[[0, 0], [1, 0], [1, 1], [0, 1], [0, 0]]]],
        }
        with tempfile.TemporaryDirectory() as tmp:
            pack = Path(tmp)
            (pack / "coverage.json").write_text(json.dumps({
                "bounds": [0, 0, 1, 1], "footprint": geometry,
            }))
            (pack / "manifest.json").write_text(json.dumps({
                "coverage": {"west": 0, "south": 0, "east": 1, "north": 1},
                "footprint": geometry,
            }))
            failures = []
            report = []
            rectangle, footprint, source = validator.load_pack_geometry(self._args(pack), failures, report)
        self.assertEqual(failures, [])
        self.assertEqual(rectangle, (0.0, 0.0, 1.0, 1.0))
        self.assertIsNotNone(footprint)
        self.assertIn("coverage.json", source)

    @unittest.skipIf(validator.shapely_shape is None, "shapely package is not installed")
    def test_invalid_polygon_topology_is_a_metadata_failure(self):
        bowtie = {"type": "Polygon", "coordinates": [[[0, 0], [1, 1], [1, 0], [0, 1], [0, 0]]]}
        with tempfile.TemporaryDirectory() as tmp:
            pack = Path(tmp)
            (pack / "coverage.json").write_text(json.dumps({"bounds": [0, 0, 1, 1], "footprint": bowtie}))
            failures = []
            validator.load_pack_geometry(self._args(pack), failures, [])
        self.assertTrue(any("invalid usable footprint geometry" in failure for failure in failures))

    def test_contradictory_polygon_metadata_is_a_failure(self):
        first = {"type": "MultiPolygon", "coordinates": [[[[0, 0], [1, 0], [1, 1], [0, 1], [0, 0]]]]}
        second = {"type": "MultiPolygon", "coordinates": [[[[0, 0], [2, 0], [2, 1], [0, 1], [0, 0]]]]}
        with tempfile.TemporaryDirectory() as tmp:
            pack = Path(tmp)
            (pack / "coverage.json").write_text(json.dumps({"bounds": [0, 0, 1, 1], "footprint": first}))
            (pack / "manifest.json").write_text(json.dumps({
                "coverage": {"west": 0, "south": 0, "east": 1, "north": 1}, "footprint": second,
            }))
            failures = []
            validator.load_pack_geometry(self._args(pack), failures, [])
        self.assertTrue(any("usable footprints differ" in failure for failure in failures))

    def test_smaller_pmtiles_header_extent_is_valid_exact_clipped_index(self):
        failures = []
        report = []
        validator.check_declared_bounds(
            {"base": {"bounds": (0.2, 0.2, 0.8, 0.8)}}, (0, 0, 1, 1), 1e-4, failures, report)
        self.assertEqual(failures, [])
        self.assertTrue(any("smaller extents are valid" in line for line in report))

    def test_materially_excessive_pmtiles_header_extent_fails(self):
        failures = []
        validator.check_declared_bounds(
            {"base": {"bounds": (-0.01, 0, 1, 1)}}, (0, 0, 1, 1), 1e-4, failures, [])
        self.assertTrue(any("materially exceed acquisition envelope" in failure for failure in failures))

    def test_inverted_pmtiles_header_extent_fails(self):
        failures = []
        validator.check_declared_bounds(
            {"base": {"bounds": (0.8, 0, 0.2, 1)}}, (0, 0, 1, 1), 1e-4, failures, [])
        self.assertTrue(any("internally invalid" in failure for failure in failures))


@unittest.skipIf(validator.zxy_to_tileid is None or validator.shapely_shape is None,
                 "pmtiles/shapely packages are not installed")
class VisibleOvershootTests(unittest.TestCase):
    def _reader(self, z, x, y, data):
        class Reader:
            def __init__(self):
                self.entries = {validator.zxy_to_tileid(z, x, y): (0, len(data))}

            def info(self):
                return {"minzoom": z, "maxzoom": z}

            def get(self, tile_z, tile_x, tile_y):
                return data if (tile_z, tile_x, tile_y) == (z, x, y) else None

        return Reader()

    def test_nonempty_vector_tile_outside_usable_footprint_is_margin_diagnostic(self):
        footprint = Footprint.from_geojson(polygon([[0, 0], [0.01, 0], [0.01, 0.01], [0, 0.01], [0, 0]]))
        z = 13
        x = validator.x_of(0.005, z) + 1
        y = validator.y_of(0.005, z)
        reader = self._reader(z, x, y, tiny_mvt("transportation"))
        failures = []
        report = []
        validator.check_outside_tiles(reader, (0, 0, 0.08, 0.08), "base", failures, report,
                                      footprint=footprint)
        self.assertEqual(failures, [], report)
        self.assertTrue(any("renderable acquisition-margin content" in line for line in report))

    def test_empty_vector_tile_outside_usable_footprint_is_only_diagnostic(self):
        footprint = Footprint.from_geojson(polygon([[0, 0], [0.01, 0], [0.01, 0.01], [0, 0.01], [0, 0]]))
        z = 13
        x = validator.x_of(0.005, z) + 1
        y = validator.y_of(0.005, z)
        reader = self._reader(z, x, y, b"")
        failures = []
        report = []
        validator.check_outside_tiles(reader, (0, 0, 0.08, 0.08), "base", failures, report,
                                      footprint=footprint)
        self.assertEqual(failures, [])
        self.assertTrue(any("outside usable footprint" in line for line in report))

    def test_nodata_terrain_tile_outside_usable_footprint_is_only_diagnostic(self):
        if validator.Image is None:
            self.skipTest("Pillow is not installed")
        import io
        image = validator.Image.new("RGB", (2, 2), (0, 0, 0))
        encoded = io.BytesIO()
        image.save(encoded, format="PNG")
        footprint = Footprint.from_geojson(polygon([[0, 0], [0.01, 0], [0.01, 0.01], [0, 0.01], [0, 0]]))
        z = 13
        x = validator.x_of(0.005, z) + 1
        y = validator.y_of(0.005, z)
        reader = self._reader(z, x, y, encoded.getvalue())
        failures = []
        validator.check_outside_tiles(reader, (0, 0, 0.08, 0.08), "terrain", failures, [],
                                      footprint=footprint)
        self.assertEqual(failures, [])

    def test_nonzero_terrain_tile_outside_usable_footprint_is_margin_diagnostic(self):
        if validator.Image is None:
            self.skipTest("Pillow is not installed")
        import io
        image = validator.Image.new("RGB", (2, 2), (128, 0, 0))
        encoded = io.BytesIO()
        image.save(encoded, format="PNG")
        footprint = Footprint.from_geojson(polygon([[0, 0], [0.01, 0], [0.01, 0.01], [0, 0.01], [0, 0]]))
        z = 13
        x = validator.x_of(0.005, z) + 1
        y = validator.y_of(0.005, z)
        reader = self._reader(z, x, y, encoded.getvalue())
        failures = []
        validator.check_outside_tiles(reader, (0, 0, 0.08, 0.08), "terrain", failures, [],
                                      footprint=footprint)
        self.assertEqual(failures, [])

    def test_nearby_nonzero_terrain_tile_is_interpolation_margin_diagnostic(self):
        if validator.Image is None:
            self.skipTest("Pillow is not installed")
        import io
        image = validator.Image.new("RGB", (2, 2), (128, 0, 0))
        encoded = io.BytesIO()
        image.save(encoded, format="PNG")
        z = 13
        x = validator.x_of(0.005, z) + 1
        y = validator.y_of(0.005, z)
        tw, ts, te, tn = validator.tile_lonlat_bounds(z, x, y)
        pixel = (te - tw) / 256.0
        west = tw - 10 * pixel
        east = tw - pixel / 2.0
        footprint = Footprint.from_geojson(polygon([[west, ts], [east, ts], [east, tn], [west, tn], [west, ts]]))
        reader = self._reader(z, x, y, encoded.getvalue())
        failures = []
        report = []
        validator.check_outside_tiles(reader, (west, ts, te + pixel, tn), "terrain", failures, report,
                                      footprint=footprint)
        self.assertEqual(failures, [])
        self.assertTrue(any("interpolation margin" in line for line in report))

    def test_line_crossing_outside_usable_footprint_is_clipping_diagnostic(self):
        footprint = Footprint.from_geojson(polygon([[0, 0], [0.01, 0], [0.01, 0.01], [0, 0.01], [0, 0]]))
        z = 13
        x = validator.x_of(0.005, z)
        y = validator.y_of(0.005, z)
        points = [tile_units_for_lonlat(0.005, 0.005, z, x, y),
                  tile_units_for_lonlat(0.02, 0.005, z, x, y)]
        reader = self._reader(z, x, y, line_mvt("transportation", points))
        failures = []
        report = []
        validator.check_vector_visible_feature_leakage(reader, footprint, (0, 0, 0.08, 0.08),
                                                        "base", failures, report)
        self.assertEqual(failures, [], report)
        self.assertTrue(any("acquisition-margin vector geometry" in line and "largest outside extent" in line
                            for line in report), report)

    def test_line_inside_usable_footprint_passes_clipping_scan(self):
        footprint = Footprint.from_geojson(polygon([[0, 0], [0.01, 0], [0.01, 0.01], [0, 0.01], [0, 0]]))
        z = 13
        x = validator.x_of(0.005, z)
        y = validator.y_of(0.005, z)
        points = [tile_units_for_lonlat(0.002, 0.005, z, x, y),
                  tile_units_for_lonlat(0.008, 0.005, z, x, y)]
        reader = self._reader(z, x, y, line_mvt("transportation", points))
        failures = []
        report = []
        validator.check_vector_visible_feature_leakage(reader, footprint, (0, 0, 0.08, 0.08),
                                                        "base", failures, report)
        self.assertEqual(failures, [], report)
        self.assertTrue(any("no vector geometry outside usable footprint" in line for line in report))

    def test_line_crossing_outside_acquisition_envelope_fails(self):
        footprint = Footprint.from_geojson(polygon([[0, 0], [0.01, 0], [0.01, 0.01], [0, 0.01], [0, 0]]))
        z = 13
        x = validator.x_of(0.005, z)
        y = validator.y_of(0.005, z)
        points = [tile_units_for_lonlat(0.005, 0.005, z, x, y),
                  tile_units_for_lonlat(0.02, 0.005, z, x, y)]
        reader = self._reader(z, x, y, line_mvt("transportation", points))
        failures = []
        report = []
        validator.check_vector_visible_feature_leakage(reader, footprint, (0, 0, 0.015, 0.015),
                                                        "base", failures, report)
        self.assertTrue(any("outside the acquisition envelope" in failure for failure in failures), report)


class VectorCoverageTests(unittest.TestCase):
    def test_disconnected_member_without_nonempty_tile_is_a_failure(self):
        footprint = Footprint.from_geojson({
            "type": "MultiPolygon",
            "coordinates": [
                [[[0, 0], [0.01, 0], [0.01, 0.01], [0, 0.01], [0, 0]]],
                [[[10, 10], [10.01, 10], [10.01, 10.01], [10, 10.01], [10, 10]]],
            ],
        })
        z = 13
        present_x = validator.x_of(0.005, z)
        present_y = validator.y_of(0.005, z)

        class Reader:
            def info(self):
                return {"minzoom": z, "maxzoom": z}

            def get(self, tile_z, x, y):
                if (tile_z, x, y) == (z, present_x, present_y):
                    return tiny_mvt("transportation")
                return None

        probes = footprint.interior_samples(24)
        self.assertTrue(any(probe["polygon"] == 1 for probe in probes))
        failures = []
        report = []
        validator.check_vector_interior_transects(
            Reader(), footprint, probes, "base", "transportation", failures, report)
        self.assertTrue(any("polygon member(s) 1" in failure for failure in failures), report)


class SqliteCoverageTests(unittest.TestCase):
    def _footprint(self):
        return Footprint.from_geojson({
            "type": "MultiPolygon",
            "coordinates": [[[[0, 0], [1, 0], [1, 1], [0, 1], [0, 0]]]],
        })

    def _write_graph(self, path, nodes):
        db = sqlite3.connect(path)
        db.executescript("""
            CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
            CREATE TABLE nodes(id INTEGER PRIMARY KEY, lonMicro INTEGER NOT NULL, latMicro INTEGER NOT NULL);
            CREATE TABLE edges(id INTEGER PRIMARY KEY, a INTEGER NOT NULL, b INTEGER NOT NULL,
                               flags INTEGER NOT NULL, meters REAL NOT NULL);
            CREATE TABLE edgeCells(cellX INTEGER NOT NULL, cellY INTEGER NOT NULL,
                                   edgeID INTEGER NOT NULL, PRIMARY KEY(cellX,cellY,edgeID)) WITHOUT ROWID;
        """)
        meta = {
            "west": "0", "south": "0", "east": "1", "north": "1", "cellDegrees": "0.001",
        }
        db.executemany("INSERT INTO meta VALUES(?,?)", sorted(meta.items()))
        db.executemany("INSERT INTO nodes VALUES(?,?,?)", [
            (index, int(lon * 1e6), int(lat * 1e6)) for index, (lon, lat) in enumerate(nodes)
        ])
        if len(nodes) >= 2:
            db.execute("INSERT INTO edges VALUES(0,0,1,3,100.0)")
            db.execute("INSERT INTO edgeCells VALUES(?,?,?)", (
                int(math.floor(nodes[0][0] / 0.001)), int(math.floor(nodes[0][1] / 0.001)), 0,
            ))
        db.commit()
        db.close()

    def test_graph_outside_overshoot_warns_without_failing(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "graph.sqlite"
            nodes = [(0.5, 0.5)] + [(1.2, 0.5)] * 8
            self._write_graph(path, nodes)
            failures = []
            report = []
            validator.check_graph_coverage(path, self._footprint(), [], (0, 0, 1, 1), 1e-4,
                                           0.05, failures, report)
            strict_failures = []
            validator.check_graph_coverage(path, self._footprint(), [], (0, 0, 1, 1), 1e-4,
                                           0.05, strict_failures, [], strict_usable=True)
        self.assertEqual(failures, [])
        self.assertTrue(any("acquisition-margin overshoot" in line and "warning" in line
                            for line in report))
        self.assertTrue(any("beyond-envelope examples" in line for line in report))
        self.assertTrue(any("outside the usable footprint" in failure for failure in strict_failures))

    def test_graph_hole_overshoot_inside_envelope_is_margin_diagnostic(self):
        footprint = Footprint.from_geojson({
            "type": "Polygon",
            "coordinates": [
                [[0, 0], [1, 0], [1, 1], [0, 1], [0, 0]],
                [[0.4, 0.4], [0.4, 0.6], [0.6, 0.6], [0.6, 0.4], [0.4, 0.4]],
            ],
        })
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "graph.sqlite"
            nodes = [(0.1, 0.1)] + [(0.5, 0.5)] * 4
            self._write_graph(path, nodes)
            failures = []
            report = []
            validator.check_graph_coverage(path, footprint, [], (0, 0, 1, 1), 1e-4,
                                           0.05, failures, report)
        self.assertEqual(failures, [])
        self.assertTrue(any("4 acquisition-margin overshoot" in line for line in report), report)
        self.assertFalse(any("beyond acquisition envelope" in line for line in report), report)

    def test_elevation_height_decodes_deflate_block(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "elevation.sqlite"
            db = sqlite3.connect(path)
            db.execute("CREATE TABLE grid(id INTEGER PRIMARY KEY, west REAL, north REAL, stepLon REAL,"
                       "stepLat REAL, columns INTEGER, rows INTEGER, encoding TEXT, horizontalCRS TEXT,"
                       "verticalDatum TEXT, noData INTEGER, sourceRevision TEXT)")
            db.execute("CREATE TABLE blocks(gridID INTEGER, blockX INTEGER, blockY INTEGER, encoding TEXT,"
                       "data BLOB, PRIMARY KEY(gridID,blockX,blockY)) WITHOUT ROWID")
            db.execute("INSERT INTO grid VALUES(1,0,1,0.01,0.01,100,100,'int16-le','EPSG:4326','NAVD88',-32768,'test')")
            raw = (100).to_bytes(2, "little", signed=True) * (256 * 256)
            compressor = zlib.compressobj(9, zlib.DEFLATED, -15)
            blob = compressor.compress(raw) + compressor.flush()
            db.execute("INSERT INTO blocks VALUES(1,0,0,'deflate',?)", (blob,))
            db.commit()
            grid = (1, 0, 1, 0.01, 0.01, 100, 100, -32768)
            height = validator.elevation_height(db, grid, 0.5, 0.5, {})
            db.close()
        self.assertAlmostEqual(height, 100.0)


# -------- synthetic end-to-end pack fixture (requires the pmtiles package) --------

def _varint(value):
    out = bytearray()
    while True:
        byte = value & 0x7F
        value >>= 7
        if value:
            out.append(byte | 0x80)
        else:
            out.append(byte)
            return bytes(out)


def _length_delim(field, payload):
    return _varint((field << 3) | 2) + _varint(len(payload)) + payload


def tiny_mvt(layer_name):
    layer = _length_delim(1, layer_name.encode()) + _length_delim(2, b"")
    return _length_delim(3, layer)


def _zigzag_encode(value):
    return (value << 1) ^ (value >> 31)


def line_mvt(layer_name, points, extent=4096):
    commands = [_varint((1 << 3) | 1)]
    first = points[0]
    commands.append(_varint(_zigzag_encode(first[0])) + _varint(_zigzag_encode(first[1])))
    previous = first
    if len(points) > 1:
        commands.append(_varint(((len(points) - 1) << 3) | 2))
        for point in points[1:]:
            commands.append(_varint(_zigzag_encode(point[0] - previous[0])) +
                            _varint(_zigzag_encode(point[1] - previous[1])))
            previous = point
    geometry_payload = b"".join(commands)
    feature = bytes([(3 << 3), 2]) + _length_delim(4, geometry_payload)
    layer = (_length_delim(1, layer_name.encode()) + _length_delim(2, feature) +
             bytes([(5 << 3)]) + _varint(extent))
    return _length_delim(3, layer)


def tile_units_for_lonlat(lon, lat, z, x, y, extent=4096):
    n = 1 << z
    px = ((lon + 180.0) / 360.0 * n - x) * extent
    merc = (1.0 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2.0
    py = (merc * n - y) * extent
    return int(round(px)), int(round(py))


def write_pmtiles(path, tiles, bounds, tile_type):
    pmtiles_writer = load_pmtiles_modules()
    if pmtiles_writer is None:
        raise unittest.SkipTest("pmtiles package is not installed")
    writer_module, tile_module = pmtiles_writer
    west, south, east, north = bounds
    header = {
        "tile_compression": tile_module.Compression.NONE,
        "tile_type": tile_type,
        "min_lon_e7": int(west * 1e7),
        "min_lat_e7": int(south * 1e7),
        "max_lon_e7": int(east * 1e7),
        "max_lat_e7": int(north * 1e7),
    }
    with writer_module.write(str(path)) as writer:
        for z, x, y, data in tiles:
            writer.write_tile(tile_module.zxy_to_tileid(z, x, y), data)
        writer.finalize(header, {})


def load_pmtiles_modules():
    if importlib.util.find_spec("pmtiles") is None:
        return None
    import pmtiles.writer as writer_module
    import pmtiles.tile as tile_module
    return writer_module, tile_module


@unittest.skipIf(importlib.util.find_spec("pmtiles") is None, "pmtiles package is not installed")
class EndToEndPolygonPackTests(unittest.TestCase):
    def test_cli_polygon_mode_passes_synthetic_multipolygon_pack(self):
        with tempfile.TemporaryDirectory() as tmp:
            pack = Path(tmp)
            bounds = (0.0, 0.0, 0.01, 0.01)
            footprint = {
                "type": "MultiPolygon",
                "coordinates": [
                    [[[0.0, 0.0], [0.006, 0.0], [0.006, 0.006], [0.0, 0.006], [0.0, 0.0]]],
                    [[[0.004, 0.007], [0.01, 0.007], [0.01, 0.01], [0.004, 0.01], [0.004, 0.007]]],
                ],
            }
            z = 13
            x = validator.x_of(0.005, z)
            y = validator.y_of(0.005, z)
            _, tile_module = load_pmtiles_modules()
            write_pmtiles(pack / "synthetic-base.pmtiles", [(z, x, y, tiny_mvt("transportation"))],
                          (0.002, 0.002, 0.01, 0.01), tile_module.TileType.MVT)
            write_pmtiles(pack / "synthetic-contours.pmtiles", [(z, x, y, tiny_mvt("contour"))],
                          bounds, tile_module.TileType.MVT)
            write_pmtiles(pack / "synthetic-terrain.pmtiles", [(z, x, y, b"png-ish")],
                          bounds, tile_module.TileType.PNG)

            db = sqlite3.connect(pack / "graph.sqlite")
            db.executescript("""
                CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
                CREATE TABLE nodes(id INTEGER PRIMARY KEY, lonMicro INTEGER NOT NULL, latMicro INTEGER NOT NULL);
                CREATE TABLE edges(id INTEGER PRIMARY KEY, a INTEGER NOT NULL, b INTEGER NOT NULL,
                                   flags INTEGER NOT NULL, meters REAL NOT NULL);
                CREATE TABLE edgeCells(cellX INTEGER NOT NULL, cellY INTEGER NOT NULL,
                                       edgeID INTEGER NOT NULL, PRIMARY KEY(cellX,cellY,edgeID)) WITHOUT ROWID;
            """)
            db.executemany("INSERT INTO meta VALUES(?,?)", [
                ("cellDegrees", "0.001"), ("west", "0"), ("south", "0"), ("east", "0.01"), ("north", "0.01"),
            ])
            db.executemany("INSERT INTO nodes VALUES(?,?,?)", [(0, 2000, 2000), (1, 3000, 3000)])
            db.execute("INSERT INTO edges VALUES(0,0,1,3,100.0)")
            db.execute("INSERT INTO edgeCells VALUES(2,2,0)")
            db.commit()
            db.close()

            db = sqlite3.connect(pack / "places.sqlite")
            db.executescript("""
                CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
                CREATE TABLE places(id INTEGER PRIMARY KEY, name TEXT NOT NULL,
                                    normalized TEXT NOT NULL, lon REAL NOT NULL, lat REAL NOT NULL);
            """)
            db.execute("INSERT INTO meta VALUES('schemaVersion','1')")
            db.execute("INSERT INTO places VALUES(0,'Test Peak','test peak',0.002,0.002)")
            db.commit()
            db.close()

            db = sqlite3.connect(pack / "elevation.sqlite")
            db.execute("CREATE TABLE grid(id INTEGER PRIMARY KEY, west REAL, north REAL, stepLon REAL,"
                       "stepLat REAL, columns INTEGER, rows INTEGER, encoding TEXT, horizontalCRS TEXT,"
                       "verticalDatum TEXT, noData INTEGER, sourceRevision TEXT)")
            db.execute("CREATE TABLE blocks(gridID INTEGER, blockX INTEGER, blockY INTEGER, encoding TEXT,"
                       "data BLOB, PRIMARY KEY(gridID,blockX,blockY)) WITHOUT ROWID")
            db.execute("INSERT INTO grid VALUES(1,0,0.01,0.0005,0.0005,20,20,'int16-le','EPSG:4326','NAVD88',-32768,'test')")
            raw = (100).to_bytes(2, "little", signed=True) * (256 * 256)
            compressor = zlib.compressobj(9, zlib.DEFLATED, -15)
            db.execute("INSERT INTO blocks VALUES(1,0,0,'deflate',?)", (compressor.compress(raw) + compressor.flush(),))
            db.commit()
            db.close()

            artifacts = []
            for artifact_id, filename in (
                    ("baseTiles", "synthetic-base.pmtiles"), ("terrainTiles", "synthetic-terrain.pmtiles"),
                    ("contours", "synthetic-contours.pmtiles"), ("routingGraph", "graph.sqlite"),
                    ("places", "places.sqlite"), ("terrain", "elevation.sqlite")):
                artifacts.append({"id": artifact_id, "filename": filename, "bytes": 1, "sha256": "0" * 64,
                                  "required": False})
            (pack / "coverage.json").write_text(json.dumps({
                "schemaVersion": 1, "bounds": list(bounds), "footprint": footprint,
            }))
            (pack / "manifest.json").write_text(json.dumps({
                "schemaVersion": 1,
                "coverage": {"west": bounds[0], "south": bounds[1], "east": bounds[2], "north": bounds[3]},
                "footprint": footprint,
                "artifacts": artifacts,
            }))

            result = subprocess.run(
                [sys.executable, str(ROOT / "scripts/validate_coverage_parity.py"), "--pack-dir", str(pack)],
                text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=False)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("smaller extents are valid exact-clipped data indexes", result.stdout)
        self.assertIn("usable footprint: 2 polygon member(s)", result.stdout)
        self.assertIn("base interior transects", result.stdout)
        self.assertIn("terrain z13: all 1 tiles intersecting usable footprint present", result.stdout)
        self.assertIn("elevation interior transects", result.stdout)
        self.assertIn("PASS: coverage parity holds", result.stdout)


if __name__ == "__main__":
    unittest.main()
