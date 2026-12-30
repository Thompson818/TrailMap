import importlib.util
import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'data-pipeline/build_glacier_graph.py'
spec = importlib.util.spec_from_file_location('build_glacier_graph', SCRIPT)
graph_builder = importlib.util.module_from_spec(spec)
spec.loader.exec_module(graph_builder)


def feature(osm_id, highway, geometry, **tags):
    properties = {'osm_id': osm_id, 'highway': highway, **tags}
    return {'type': 'Feature', 'properties': properties, 'geometry': geometry}


class RegionGraphBuildTest(unittest.TestCase):
    def test_multiline_and_closed_linear_polygon_geometries_are_routable(self):
        features = [
            feature(1, 'path', {'type': 'LineString', 'coordinates': [[-120.0, 39.0], [-120.001, 39.0]]}),
            feature(2, 'path', {'type': 'MultiLineString', 'coordinates': [
                [[-120.001, 39.0], [-120.002, 39.0]],
                [[-120.002, 39.0], [-120.002, 39.001]],
            ]}),
            feature(3, 'path', {'type': 'Polygon', 'coordinates': [[
                [-120.003, 39.0], [-120.004, 39.0], [-120.004, 39.001], [-120.003, 39.0],
            ]]}),
            feature(4, 'footway', {'type': 'Polygon', 'coordinates': [[
                [-120.005, 39.0], [-120.006, 39.0], [-120.006, 39.001], [-120.005, 39.0],
            ]]}, area='yes'),
        ]
        with tempfile.TemporaryDirectory() as folder:
            work = Path(folder)
            with (work / 'transportation.geojsonl').open('w') as stream:
                for item in features:
                    stream.write(json.dumps(item) + '\n')
            node_coords, directed, stats = graph_builder.build_graph(work, (-120.1, 38.9, -119.9, 39.1))

        index = {coord: position for position, coord in enumerate(node_coords)}
        def edge(a, b):
            key_a = (round(a[0], 6), round(a[1], 6))
            key_b = (round(b[0], 6), round(b[1], 6))
            if key_a not in index or key_b not in index:
                return None
            return index[key_a], index[key_b]

        self.assertIn(edge([-120.003, 39.0], [-120.004, 39.0]), directed)
        self.assertIn(edge([-120.004, 39.001], [-120.003, 39.0]), directed)
        self.assertIn(edge([-120.002, 39.0], [-120.002, 39.001]), directed)
        excluded = edge([-120.005, 39.0], [-120.006, 39.0])
        self.assertNotIn(excluded, directed)
        self.assertEqual(stats['skippedGeometry'], 1)


if __name__ == '__main__':
    unittest.main()
