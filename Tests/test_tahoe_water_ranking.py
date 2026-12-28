"""Checks the low-zoom water ranking without requiring the OSM parser."""
import importlib.util
import json
import sys
import tempfile
import types
import unittest
from pathlib import Path

sys.modules.setdefault('osmium', types.ModuleType('osmium'))
spec = importlib.util.spec_from_file_location('tahoe_builder', Path(__file__).resolve().parents[1] / 'data-pipeline/build_tahoe_pmtiles.py')
builder = importlib.util.module_from_spec(spec)
spec.loader.exec_module(builder)

class WaterRankingTest(unittest.TestCase):
    def test_larger_water_appears_earlier_and_gets_priority(self):
        def feature(size):
            return {'type': 'Feature', 'properties': {'natural': 'water'}, 'geometry': {'type': 'Polygon', 'coordinates': [[[0,0],[size,0],[size,size],[0,size],[0,0]]]}}
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'water.geojson'
            path.write_text('\n'.join(json.dumps(feature(s)) for s in (0.2, 0.001)) + '\n')
            builder.rank_water_for_zoom(path)
            large, small = [json.loads(line) for line in path.read_text().splitlines()]
            self.assertLess(large['tippecanoe']['minzoom'], small['tippecanoe']['minzoom'])
            self.assertLess(large['properties']['label_rank'], small['properties']['label_rank'])
            self.assertEqual(large['geometry']['type'], 'Polygon')

    def test_cartography_preview_water_zooms_and_single_label_points(self):
        def lake(name, size, west=0, south=0):
            return {'type': 'Feature', 'properties': {'name': name, 'natural': 'water'},
                    'geometry': {'type': 'Polygon', 'coordinates': [[[west,south],[west+size,south],[west+size,south+size],[west,south+size],[west,south]]]}}
        stream = {'type': 'Feature', 'properties': {'waterway': 'stream'},
                  'geometry': {'type': 'LineString', 'coordinates': [[0,0],[.1,0]]}}
        ditch = {'type': 'Feature', 'properties': {'waterway': 'ditch'},
                 'geometry': {'type': 'LineString', 'coordinates': [[0,0],[.1,0]]}}
        features = [lake('Lake Tahoe', .2), lake('Lake Tahoe', .19, .01, .01), lake('Small Lake', .02, 1, 1), stream, ditch]
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'water.geojson'
            path.write_text('\n'.join(json.dumps(item) for item in features) + '\n')
            builder.rank_water_for_zoom(path, cartography_preview=True)
            ranked = [json.loads(line) for line in path.read_text().splitlines()]
            labels = [json.loads(line) for line in (Path(folder) / 'water_label.geojson').read_text().splitlines()]
        by_name = [item for item in ranked if item['properties'].get('name') == 'Lake Tahoe']
        self.assertTrue(all(item['tippecanoe']['minzoom'] == 6 for item in by_name))
        self.assertEqual([item['tippecanoe']['minzoom'] for item in ranked[-2:]], [11, 13])
        tahoe_labels = [item for item in labels if item['properties'].get('name') == 'Lake Tahoe']
        self.assertEqual(len(tahoe_labels), 1)
        x, y = tahoe_labels[0]['geometry']['coordinates']
        ring = features[0]['geometry']['coordinates'][0]
        self.assertTrue(builder.point_in_ring(x, y, ring))

    def test_overlapping_nhd_water_does_not_duplicate_osm_name(self):
        def lake(name, source, west, south, east, north):
            return {'type': 'Feature', 'properties': {'name': name, 'source': source},
                    'geometry': {'type': 'Polygon', 'coordinates': [[[west,south],[east,south],[east,north],[west,north],[west,south]]]}}
        features = [lake('Fallen Leaf Lake', 'OpenStreetMap', 1, 1, 2, 2),
                    lake('Fallen Leaf Lake', 'USGS NHD', 1.02, 1.02, 1.98, 1.98),
                    lake('Fallen Leaf Lake', 'USGS NHD', 4, 4, 5, 5)]
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'water.geojson'
            path.write_text('\n'.join(json.dumps(item) for item in features) + '\n')
            builder.rank_water_for_zoom(path)
            ranked = [json.loads(line) for line in path.read_text().splitlines()]
        self.assertEqual(len(ranked), 2)
        self.assertEqual([item['properties']['source'] for item in ranked], ['OpenStreetMap', 'USGS NHD'])

    def test_minor_water_labels_and_distant_same_names(self):
        def lake(name, size, west, south):
            return {'type': 'Feature', 'properties': {'name': name, 'natural': 'water'},
                    'geometry': {'type': 'Polygon', 'coordinates': [[[west,south],[west+size,south],[west+size,south+size],[west,south+size],[west,south]]]}}
        features = [lake('Tiny Lake', .005, 1, 1),
                    lake('Echo Lake', .01, 3, 3), lake('Echo Lake', .009, 3.01, 3.01),
                    lake('Echo Lake', .01, 6, 6)]
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'water.geojson'
            path.write_text('\n'.join(json.dumps(item) for item in features) + '\n')
            builder.rank_water_for_zoom(path, cartography_preview=True)
            labels = [json.loads(line) for line in (Path(folder) / 'water_label.geojson').read_text().splitlines()]
        self.assertEqual(sum(item['properties']['name'] == 'Tiny Lake' for item in labels), 1)
        self.assertEqual(sum(item['properties']['name'] == 'Echo Lake' for item in labels), 2)
        tiny = next(item for item in labels if item['properties']['name'] == 'Tiny Lake')
        self.assertEqual(tiny['properties']['label_tier'], 'minor')

if __name__ == '__main__': unittest.main()
