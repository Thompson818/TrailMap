import hashlib
import importlib.util
import json
import sqlite3
import struct
import subprocess
import sys
import tempfile
import unittest
import zlib
from contextlib import closing
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'data-pipeline/route_catalog/build_tahoe_routes.py'
spec = importlib.util.spec_from_file_location('build_tahoe_routes', SCRIPT)
builder = importlib.util.module_from_spec(spec)
sys.path.insert(0, str(SCRIPT.parent))
try:
    spec.loader.exec_module(builder)
finally:
    sys.path.remove(str(SCRIPT.parent))


def digest_tree(path):
    return {name: hashlib.sha256((path / name).read_bytes()).hexdigest()
            for name in ('coverage.json', 'graph.sqlite', 'places.sqlite', 'elevation.sqlite')}


def deflate_raw(raw):
    compressor = zlib.compressobj(level=6, wbits=-15)
    return compressor.compress(raw) + compressor.flush()


def make_pack(root, nodes, edges, nodata_all=False):
    pack = Path(root) / 'pack'
    pack.mkdir()
    coverage_bounds = [-120.03, 38.99, -119.98, 39.03]
    (pack / 'coverage.json').write_text(json.dumps({
        'bounds': coverage_bounds,
        'cellDegrees': 0.001,
        'components': ['routing', 'search', 'terrain'],
        'regionID': 'synthetic-tahoe',
        'revision': 'coverage-revision',
        'schemaVersion': 1,
    }, separators=(',', ':')))

    west = min(node[0] for node in nodes) - 0.001
    south = min(node[1] for node in nodes) - 0.001
    east = max(node[0] for node in nodes) + 0.001
    north = max(node[1] for node in nodes) + 0.001
    with sqlite3.connect(pack / 'graph.sqlite') as db:
        db.execute('CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT)')
        db.execute('CREATE TABLE nodes(id INTEGER PRIMARY KEY, lonMicro INTEGER NOT NULL, latMicro INTEGER NOT NULL)')
        db.execute('CREATE TABLE edges(id INTEGER PRIMARY KEY, a INTEGER NOT NULL, b INTEGER NOT NULL, flags INTEGER NOT NULL, meters REAL NOT NULL)')
        db.execute('CREATE TABLE edgeCells(cellX INTEGER NOT NULL, cellY INTEGER NOT NULL, edgeID INTEGER NOT NULL, PRIMARY KEY(cellX,cellY,edgeID)) WITHOUT ROWID')
        meta = {
            'cellDegrees': '0.001', 'directedEdgeCount': str(len(edges) * 2), 'east': str(east),
            'nodeCount': str(len(nodes)), 'north': str(north), 'physicalEdgeCount': str(len(edges)),
            'regionID': 'synthetic-tahoe', 'revision': 'graph-revision', 'schemaVersion': '1',
            'south': str(south), 'west': str(west),
        }
        db.executemany('INSERT INTO meta VALUES(?,?)', meta.items())
        db.executemany('INSERT INTO nodes VALUES(?,?,?)',
                       [(index, round(node[0] * 1_000_000), round(node[1] * 1_000_000))
                        for index, node in enumerate(nodes)])
        db.executemany('INSERT INTO edges VALUES(?,?,?,?,?)',
                       [(edge_id, a, b, flags, 10.0) for edge_id, a, b, flags in edges])

    with sqlite3.connect(pack / 'places.sqlite') as db:
        db.execute('CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT)')
        db.execute('CREATE TABLE places(id INTEGER PRIMARY KEY, name TEXT NOT NULL, normalized TEXT NOT NULL, lon REAL NOT NULL, lat REAL NOT NULL)')
        db.execute('CREATE INDEX places_normalized ON places(normalized)')
        db.execute('CREATE INDEX places_name ON places(name)')
        db.execute('INSERT INTO meta VALUES(?,?)', ('schemaVersion', '1'))
        db.execute('INSERT INTO places(name,normalized,lon,lat) VALUES(?,?,?,?)',
                   ('Echo Lake', 'echo lake', nodes[0][0], nodes[0][1]))

    grid_west, grid_north, step = -120.02, 39.02, 0.0001
    columns = rows = 256
    values = []
    for row in range(rows):
        for column in range(columns):
            values.append(-32768 if nodata_all else 1000 + column + 2 * row)
    raw = struct.pack('<' + 'h' * len(values), *values)
    with sqlite3.connect(pack / 'elevation.sqlite') as db:
        db.execute('CREATE TABLE grid(id INTEGER PRIMARY KEY, west REAL, north REAL, stepLon REAL, stepLat REAL, columns INTEGER, rows INTEGER, encoding TEXT, horizontalCRS TEXT, verticalDatum TEXT, noData INTEGER, sourceRevision TEXT)')
        db.execute('CREATE TABLE blocks(gridID INTEGER, blockX INTEGER, blockY INTEGER, encoding TEXT, data BLOB, PRIMARY KEY(gridID,blockX,blockY)) WITHOUT ROWID')
        db.execute('INSERT INTO grid VALUES(?,?,?,?,?,?,?,?,?,?,?,?)',
                   (1, grid_west, grid_north, step, step, columns, rows, 'int16-le', 'EPSG:4326', 'NAVD88', -32768, 'dem-revision'))
        db.execute('INSERT INTO blocks VALUES(?,?,?,?,?)', (1, 0, 0, 'deflate', deflate_raw(raw)))
    return pack, {'west': grid_west, 'north': grid_north, 'step': step}


def anchor(label, coordinate):
    return {'label': label, 'coordinates': list(coordinate), 'evidence': 'synthetic official fixture evidence'}


def recipe(route_id, trip_type, coordinates, include_distance=False):
    labels = [chr(ord('A') + index) for index in range(len(coordinates))]
    if trip_type == 'loop' and coordinates[0] == coordinates[-1]:
        labels[-1] = labels[0]
    reference = {'url': 'https://example.com/official-itinerary', 'basis': 'synthetic fixture itinerary'}
    if include_distance:
        reference['distanceMeters'] = 1000.0
    return {
        'id': route_id,
        'name': route_id.replace('-', ' ').title(),
        'tripType': trip_type,
        'anchors': [anchor(label, coordinate) for label, coordinate in zip(labels, coordinates)],
        'reference': reference,
    }


def write_recipes(path, routes):
    path.write_text(json.dumps({'schemaVersion': 1, 'routes': routes}))


class TahoeRouteCatalogTest(unittest.TestCase):
    def run_cli(self, pack, *args):
        return subprocess.run(
            [sys.executable, str(SCRIPT), '--pack', str(pack), *map(str, args)],
            text=True, capture_output=True, check=False)

    def build(self, pack, folder, routes, output_name='out'):
        recipes = Path(folder) / 'recipes.json'
        write_recipes(recipes, routes)
        output = Path(folder) / output_name
        result = self.run_cli(pack, 'build', '--recipes', recipes, '--output', output)
        return result, output

    def test_successful_point_to_point_outputs_distance_and_bilinear_sample(self):
        nodes = [[-120.009, 39.0], [-120.008, 39.0], [-120.007, 39.0]]
        edges = [(0, 0, 1, 3), (1, 1, 2, 3)]
        with tempfile.TemporaryDirectory() as folder:
            pack, grid = make_pack(folder, nodes, edges)
            before = digest_tree(pack)
            result, output = self.build(pack, folder, [recipe('east-traverse', 'point-to-point', [nodes[0], nodes[2]], include_distance=True)])
            self.assertEqual(result.returncode, 0, result.stderr)
            summary = json.loads(result.stdout)
            self.assertEqual((summary['routes'], summary['candidates'], summary['exceptions']), (1, 1, 0))
            self.assertEqual(digest_tree(pack), before)

            with sqlite3.connect(output / 'routes.sqlite') as db:
                self.assertEqual(db.execute('PRAGMA user_version').fetchone()[0], 1)
                row = db.execute('SELECT id,status,distance_m,gain_m,loss_m,geometry_json,profile_json,recipe_json,warnings_json FROM routes').fetchone()
                self.assertIsNotNone(row)
                self.assertEqual(json.loads(db.execute("SELECT value FROM meta WHERE key='pack'").fetchone()[0])['sources']['graph.sqlite']['sha256'], before['graph.sqlite'])
            route_id, status, distance, gain, loss, geometry_json, profile_json, recipe_json, warnings_json = row
            self.assertEqual((route_id, status), ('east-traverse', 'candidate-review-required'))
            geometry = json.loads(geometry_json)
            self.assertEqual(geometry, nodes)
            expected_distance = builder.line_length(nodes)
            self.assertAlmostEqual(distance, expected_distance, places=7)
            self.assertIsNotNone(gain)
            self.assertIsNotNone(loss)
            profile = json.loads(profile_json)
            self.assertEqual(profile['missingSamples'], 0)
            self.assertEqual(json.loads(recipe_json)['reference']['url'], 'https://example.com/official-itinerary')
            self.assertEqual([item['code'] for item in json.loads(warnings_json)], ['alignment-access-review', 'reference-distance'])

            review = json.loads((output / 'review.json').read_text())
            self.assertEqual(len(review['routes']), 1)
            self.assertEqual(review['exceptions'], [])
            self.assertEqual(review['routes'][0]['status'], 'candidate-review-required')
            geojson = json.loads((output / 'route-review.geojson').read_text())
            self.assertEqual(len(geojson['features']), 1)
            self.assertEqual(geojson['features'][0]['geometry']['coordinates'], nodes)

            with closing(builder.connect_ro(pack / 'elevation.sqlite')) as db:
                sampler = builder.SQLiteElevationSampler(db)
                lon, lat = -120.0083, 39.0007
                x = (lon - grid['west']) / grid['step'] - 0.5
                y = (grid['north'] - lat) / grid['step'] - 0.5
                self.assertAlmostEqual(sampler.height_at([lon, lat]), 1000 + x + 2 * y, places=6)

    def test_out_and_back_directed_gap_is_rejected(self):
        nodes = [[-120.009, 39.0], [-120.008, 39.0]]
        edges = [(0, 0, 1, 1)]
        with tempfile.TemporaryDirectory() as folder:
            pack, _grid = make_pack(folder, nodes, edges)
            result, output = self.build(pack, folder, [recipe('directed-gap', 'out-and-back', [nodes[0], nodes[1]])])
            self.assertEqual(result.returncode, 0, result.stderr)
            summary = json.loads(result.stdout)
            self.assertEqual((summary['candidates'], summary['exceptions']), (0, 1))
            review = json.loads((output / 'review.json').read_text())
            self.assertEqual(review['exceptions'][0]['code'], 'out-and-back-return-mismatch')
            with sqlite3.connect(output / 'routes.sqlite') as db:
                self.assertEqual(db.execute('SELECT COUNT(*) FROM routes').fetchone()[0], 0)

    def test_out_and_back_retraces_outbound_geometry_exactly(self):
        nodes = [[-120.009, 39.0], [-120.008, 39.0], [-120.0075, 39.0005]]
        edges = [(0, 0, 1, 3), (1, 1, 2, 3)]
        with tempfile.TemporaryDirectory() as folder:
            pack, _grid = make_pack(folder, nodes, edges)
            result, output = self.build(pack, folder, [recipe('exact-retrace', 'out-and-back', [nodes[0], nodes[2]])])
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(json.loads(result.stdout)['candidates'], 1)
            with sqlite3.connect(output / 'routes.sqlite') as db:
                geometry = json.loads(db.execute('SELECT geometry_json FROM routes WHERE id=?', ('exact-retrace',)).fetchone()[0])
            self.assertEqual(geometry, [nodes[0], nodes[1], nodes[2], nodes[1], nodes[0]])

    def test_vehicle_oneway_does_not_constrain_pedestrian_routing(self):
        index = {
            'nodes': {
                1: [-120.009, 39.0],
                2: [-120.008, 39.0],
            },
            'ways': {
                7: {'refs': [1, 2], 'tags': {'highway': 'service', 'oneway': 'yes'}},
                8: {'refs': [1, 2], 'tags': {'highway': 'path', 'oneway:foot': 'yes'}},
            },
            'relations': {},
        }
        road_only = builder.TrailNetwork({'nodes': index['nodes'], 'ways': {7: index['ways'][7]}, 'relations': {}})
        self.assertEqual(road_only.shortest_path(2, 1)['nodes'], [2, 1])
        footway_only = builder.TrailNetwork({'nodes': index['nodes'], 'ways': {8: index['ways'][8]}, 'relations': {}})
        with self.assertRaises(builder.NoPathError):
            footway_only.shortest_path(2, 1)

    def test_closed_trail_infrastructure_remains_routable_but_private_access_does_not(self):
        nodes = {
            1: [-120.009, 39.0],
            2: [-120.008, 39.0],
        }

        def network_for(tags):
            return builder.TrailNetwork({
                'nodes': nodes,
                'ways': {7: {'refs': [1, 2], 'tags': tags}},
                'relations': {},
            })

        closed_path = network_for({'highway': 'path', 'access': 'no'})
        self.assertEqual(closed_path.shortest_path(1, 2)['nodes'], [1, 2])
        closed_track = network_for({'highway': 'track', 'access': 'no'})
        self.assertEqual(closed_track.shortest_path(1, 2)['nodes'], [1, 2])
        closed_road = network_for({'highway': 'service', 'access': 'no'})
        with self.assertRaises(builder.NoPathError):
            closed_road.shortest_path(1, 2)
        private_path = network_for({'highway': 'path', 'access': 'private'})
        with self.assertRaises(builder.NoPathError):
            private_path.shortest_path(1, 2)
        foot_private_path = network_for({'highway': 'path', 'access': 'no', 'foot': 'private'})
        with self.assertRaises(builder.NoPathError):
            foot_private_path.shortest_path(1, 2)

    def test_directed_alternate_return_is_not_substituted_for_retrace(self):
        nodes = [[-120.009, 39.0], [-120.008, 39.0], [-120.0085, 39.0008]]
        edges = [(0, 0, 1, 1), (1, 1, 2, 1), (2, 2, 0, 1)]
        with tempfile.TemporaryDirectory() as folder:
            pack, _grid = make_pack(folder, nodes, edges)
            result, output = self.build(pack, folder, [recipe('alternate-return', 'out-and-back', [nodes[0], nodes[1]])])
            self.assertEqual(result.returncode, 0, result.stderr)
            review = json.loads((output / 'review.json').read_text())
            self.assertEqual(review['exceptions'][0]['code'], 'out-and-back-return-mismatch')
            self.assertEqual(json.loads(result.stdout)['candidates'], 0)

    def test_false_loop_reusing_physical_edge_is_rejected(self):
        nodes = [[-120.009, 39.0], [-120.008, 39.0], [-120.007, 39.0]]
        edges = [(0, 0, 1, 3), (1, 1, 2, 3)]
        with tempfile.TemporaryDirectory() as folder:
            pack, _grid = make_pack(folder, nodes, edges)
            result, output = self.build(pack, folder, [recipe('false-loop', 'loop', [nodes[0], nodes[1], nodes[2], nodes[0]])])
            self.assertEqual(result.returncode, 0, result.stderr)
            review = json.loads((output / 'review.json').read_text())
            self.assertEqual(review['exceptions'][0]['code'], 'false-loop')

    def test_lollipop_loop_access_stem_is_candidate_with_review_warning(self):
        nodes = [
            [-120.009, 39.0],
            [-120.008, 39.0],
            [-120.0078, 39.0007],
            [-120.0084, 39.0011],
        ]
        edges = [
            (0, 0, 1, 3),
            (1, 1, 2, 3),
            (2, 2, 3, 3),
            (3, 3, 1, 3),
        ]
        with tempfile.TemporaryDirectory() as folder:
            pack, _grid = make_pack(folder, nodes, edges)
            route = recipe('lollipop-loop', 'loop', [nodes[0], nodes[1], nodes[2], nodes[3], nodes[1], nodes[0]])
            result, output = self.build(pack, folder, [route])
            self.assertEqual(result.returncode, 0, result.stderr)
            summary = json.loads(result.stdout)
            self.assertEqual((summary['candidates'], summary['exceptions']), (1, 0))
            with sqlite3.connect(output / 'routes.sqlite') as db:
                warnings = json.loads(db.execute('SELECT warnings_json FROM routes WHERE id=?', ('lollipop-loop',)).fetchone()[0])
            self.assertIn('loop-reuses-edges', [warning['code'] for warning in warnings])

    def test_anchor_outside_usable_polygon_is_rejected_even_inside_rectangle(self):
        nodes = [[-120.009, 39.0], [-120.008, 39.0], [-120.007, 39.0]]
        edges = [(0, 0, 1, 3), (1, 1, 2, 3)]
        with tempfile.TemporaryDirectory() as folder:
            pack, _grid = make_pack(folder, nodes, edges)
            coverage_path = pack / 'coverage.json'
            coverage = json.loads(coverage_path.read_text())
            lon, lat = nodes[0]
            inset = 0.0002
            coverage['footprint'] = {
                'type': 'Polygon',
                'coordinates': [[
                    [lon - inset, lat - inset], [lon + inset, lat - inset],
                    [lon + inset, lat + inset], [lon - inset, lat + inset],
                    [lon - inset, lat - inset],
                ]],
            }
            coverage_path.write_text(json.dumps(coverage, separators=(',', ':')))
            result, output = self.build(pack, folder, [recipe('polygon-outlier', 'point-to-point', [nodes[0], nodes[2]])])
            self.assertEqual(result.returncode, 0, result.stderr)
            review = json.loads((output / 'review.json').read_text())
            self.assertEqual(review['exceptions'][0]['code'], 'anchor-outside-usable-footprint')
            self.assertEqual(json.loads(result.stdout)['candidates'], 0)

    def test_disconnected_out_of_coverage_and_missing_dem_are_structured_exceptions(self):
        nodes = [[-120.009, 39.0], [-120.008, 39.0], [-120.007, 39.0], [-120.006, 39.0]]
        edges = [(0, 0, 1, 3), (1, 2, 3, 3)]
        with tempfile.TemporaryDirectory() as folder:
            pack, _grid = make_pack(folder, nodes, edges)
            routes = [
                recipe('disconnected', 'point-to-point', [nodes[0], nodes[2]]),
                recipe('outside-coverage', 'point-to-point', [nodes[0], [-120.5, 39.0]]),
            ]
            result, output = self.build(pack, folder, routes)
            self.assertEqual(result.returncode, 0, result.stderr)
            review = json.loads((output / 'review.json').read_text())
            codes = {item['routeId']: item['code'] for item in review['exceptions']}
            self.assertEqual(codes, {'disconnected': 'no-path', 'outside-coverage': 'anchor-outside-effective-bounds'})

        with tempfile.TemporaryDirectory() as folder:
            pack, _grid = make_pack(folder, nodes[:2], [(0, 0, 1, 3)], nodata_all=True)
            result, output = self.build(pack, folder, [recipe('missing-dem', 'point-to-point', nodes[:2])])
            self.assertEqual(result.returncode, 0, result.stderr)
            review = json.loads((output / 'review.json').read_text())
            self.assertEqual(review['exceptions'][0]['code'], 'missing-dem')
            self.assertEqual(json.loads(result.stdout)['candidates'], 0)

    def test_schema_validation_is_fatal_and_leaves_no_output(self):
        nodes = [[-120.009, 39.0], [-120.008, 39.0]]
        with tempfile.TemporaryDirectory() as folder:
            pack, _grid = make_pack(folder, nodes, [(0, 0, 1, 3)])
            recipes = Path(folder) / 'bad.json'
            bad = recipe('bad-route', 'point-to-point', nodes)
            bad['tripType'] = ['point-to-point']
            recipes.write_text(json.dumps({'schemaVersion': '1', 'routes': [bad]}))
            output = Path(folder) / 'out'
            result = self.run_cli(pack, 'build', '--recipes', recipes, '--output', output)
            self.assertEqual(result.returncode, 2)
            self.assertIn('schemaVersion', result.stderr)
            self.assertFalse(output.exists())

            recipes.write_text(json.dumps({'schemaVersion': 1, 'routes': [bad]}))
            result = self.run_cli(pack, 'build', '--recipes', recipes, '--output', output)
            self.assertEqual(result.returncode, 2)
            self.assertIn('tripType', result.stderr)
            self.assertFalse(output.exists())

    def test_existing_output_is_rejected_and_left_unchanged(self):
        nodes = [[-120.009, 39.0], [-120.008, 39.0]]
        with tempfile.TemporaryDirectory() as folder:
            pack, _grid = make_pack(folder, nodes, [(0, 0, 1, 3)])
            before = digest_tree(pack)
            output = Path(folder) / 'out'
            output.mkdir()
            sentinel = output / 'sentinel.txt'
            sentinel.write_text('keep me')
            result, _unused = self.build(pack, folder, [recipe('east-traverse', 'point-to-point', nodes)], output_name='out')
            self.assertEqual(result.returncode, 2)
            self.assertIn('already exists', result.stderr)
            self.assertEqual(sentinel.read_text(), 'keep me')
            self.assertEqual(digest_tree(pack), before)

    def test_locate_uses_writer_normalization_and_nonempty_query(self):
        nodes = [[-120.009, 39.0], [-120.008, 39.0]]
        with tempfile.TemporaryDirectory() as folder:
            pack, _grid = make_pack(folder, nodes, [(0, 0, 1, 3)])
            result = self.run_cli(pack, 'locate', '--name', 'ECHO!! lake')
            self.assertEqual(result.returncode, 0, result.stderr)
            payload = json.loads(result.stdout)
            self.assertEqual(payload['query'], 'echo lake')
            self.assertEqual(payload['results'][0]['name'], 'Echo Lake')
            self.assertTrue(payload['results'][0]['insideEffectiveBounds'])
            result = self.run_cli(pack, 'locate', '--name', '!!!')
            self.assertEqual(result.returncode, 2)
            self.assertIn('alphanumeric', result.stderr)


if __name__ == '__main__':
    unittest.main()
