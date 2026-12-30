"""Shared OSM POI class contract for Tahoe and Glacier vector place layers."""
import importlib.util
import io
import json
import sys
import types
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.modules.setdefault('osmium', types.ModuleType('osmium'))

def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

tahoe = load('tahoe_poi_builder', ROOT / 'data-pipeline/build_tahoe_pmtiles.py')
glacier = load('glacier_poi_builder', ROOT / 'data-pipeline/build_glacier_pmtiles.py')

CASES = [
    ({'tourism': 'camp_site'}, 'campsite'),
    ({'building': 'chalet'}, 'lodge'),
    ({'building': 'chateau'}, 'lodge'),
    ({'tourism': 'alpine_hut'}, 'lodge'),
    ({'amenity': 'shelter'}, 'shelter'),
    ({'information': 'visitor_centre'}, 'visitor_center'),
    ({'office': 'forestry'}, 'ranger_station'),
    ({'amenity': 'toilets'}, 'toilets'),
    ({'amenity': 'drinking_water'}, 'drinking_water'),
    ({'amenity': 'parking'}, 'parking'),
    ({'shop': 'outdoor'}, 'outdoor_shop'),
    ({'highway': 'trailhead'}, 'trailhead'),
    ({'tourism': 'viewpoint'}, 'viewpoint'),
    ({'natural': 'peak'}, 'peak'),
]

class POIClassificationTest(unittest.TestCase):
    def test_tahoe_and_glacier_share_stable_class_vocabulary(self):
        for tags, expected in CASES:
            with self.subTest(tags=tags):
                self.assertEqual(tahoe.poi_class(tags), expected)
                self.assertEqual(glacier.poi_class(tags), expected)
        self.assertIsNone(tahoe.poi_class({'natural': 'saddle'}))
        self.assertIsNone(glacier.poi_class({'natural': 'saddle'}))

    def test_tahoe_cartography_preview_classes_and_access_guards(self):
        cases = [
            ({'waterway': 'waterfall'}, 'waterfall'),
            ({'tourism': 'picnic_site'}, 'picnic_site'),
            ({'natural': 'spring'}, 'spring'),
            ({'waterway': 'spring'}, 'spring'),
            ({'amenity': 'water_point', 'drinking_water': 'yes'}, 'drinking_water'),
        ]
        for tags, expected in cases:
            with self.subTest(tags=tags):
                self.assertEqual(tahoe.poi_class(tags, cartography_preview=True), expected)
        for tags in [
            {'amenity': 'water_point'},
            {'amenity': 'water_point', 'drinking_water': 'no'},
            {'amenity': 'drinking_water', 'drinking_water': 'no'},
            {'amenity': 'parking', 'access': 'private'},
            {'tourism': 'camp_site', 'access': 'restricted'},
        ]:
            with self.subTest(tags=tags):
                self.assertIsNone(tahoe.poi_class(tags, cartography_preview=True))

    def test_glacier_place_extract_preserves_tags_and_adds_class(self):
        element = {'type': 'way', 'id': 42, 'center': {'lon': -120.0, 'lat': 39.0},
                   'geometry': [{'lon': -120.01, 'lat': 38.99}, {'lon': -119.99, 'lat': 39.01}],
                   'tags': {'name': 'Granite Chalet', 'building': 'chateau',
                            'operator': 'Trail Crew', 'ref': 'HC-7'}}
        original = glacier.overpass_query
        try:
            glacier.overpass_query = lambda *args, **kwargs: {'elements': [element]}
            output = io.StringIO()
            self.assertEqual(glacier._fetch_and_write('fixture', output, 'place', 1), 1)
        finally:
            glacier.overpass_query = original
        feature = json.loads(output.getvalue())
        self.assertEqual(feature['geometry'], {'type': 'Point', 'coordinates': [-120.0, 39.0]})
        self.assertEqual(feature['properties']['poi_class'], 'lodge')
        self.assertEqual(feature['properties']['name'], 'Granite Chalet')
        self.assertEqual(feature['properties']['operator'], 'Trail Crew')
        self.assertEqual(feature['properties']['ref'], 'HC-7')
        self.assertEqual(feature['properties']['building'], 'chateau')

    def test_glacier_place_query_requests_named_services_and_areas(self):
        original_fetch = glacier.fetch_layer
        original_append = glacier.append_layer
        try:
            captured = {}

            def capture(query, path, label, **kwargs):
                captured[label] = query
                return 0

            glacier.fetch_layer = capture
            glacier.append_layer = capture
            glacier.build_place(1, 2, 3, 4, Path('/tmp/place.geojsonl'))
        finally:
            glacier.fetch_layer = original_fetch
            glacier.append_layer = original_append
        self.assertEqual(list(captured), [
            'place-core', 'place-facilities', 'place-named-services',
            'place-named-buildings', 'place-protected-areas',
        ])
        combined = '\n'.join(captured.values())
        for needle in ['visitor_centre', 'drinking_water', 'ranger_station',
                       'shop"="outdoor', 'building"~', 'chateau']:
            self.assertIn(needle, combined)

if __name__ == '__main__':
    unittest.main()
