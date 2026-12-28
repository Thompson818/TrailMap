"""Regression checks for the preview's offline label and search geometry."""

import json
import sys
import tempfile
import unittest
from pathlib import Path

from shapely.geometry import LineString, MultiPolygon, Point, box, mapping, shape

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'data-pipeline'))
from build_cartography_preview_features import (
    federal_boundaries,
    fit_metric_points_inside_tile,
    metric_line_and_scale,
    metric_window_is_tile_contained,
    peak_features,
    preview_features,
)


def feature(geometry, **properties):
    return {'geometry': mapping(geometry), 'properties': properties}


class PreviewFeaturesTests(unittest.TestCase):
    def test_peak_features_preserve_source_tags_and_filter_points(self):
        places = [
            feature(Point(.2, .5), poi_class='peak', name='Mount Oberlin', ele='2494 m', extra='ignored'),
            feature(Point(1, .5), kind='peak', name='Mount Cannon', ele=2730),
            feature(Point(.3, .5), natural='peak', name='', ele=None),
            feature(Point(.2, .5), kind='peak', name='Duplicate'),
            feature(LineString([(.2, .5), (.4, .5)]), natural='peak'),
            feature(Point(.4, .5), poi_class='viewpoint', kind='peak'),
            feature(Point(2, .5), kind='peak'),
        ]
        self.assertEqual(peak_features(places, box(0, 0, 1, 1)), {
            'type': 'FeatureCollection',
            'features': [
                {'type': 'Feature', **feature(Point(.2, .5), kind='peak', name='Mount Oberlin', ele='2494 m')},
                {'type': 'Feature', **feature(Point(1, .5), kind='peak', name='Mount Cannon', ele=2730)},
                {'type': 'Feature', **feature(Point(.3, .5), kind='peak')},
            ],
        })

    def test_trails_join_at_endpoints_but_not_across_gaps(self):
        def trail(start, end):
            return feature(LineString([(start, .5), (end, .5)]), highway='path', name='Test Trail', ref='42')

        data = preview_features([trail(-1, .2), trail(.2, .4), trail(.6, 2)],
                                [], [], [], [], [], box(0, 0, 1, 1))
        lines = [shape(item['geometry']) for item in data['trails']['features']]
        self.assertGreater(len(lines), 2)
        # Output geometry is a set of label-carrier windows, not the visible
        # continuous trail.  Every window must remain inside one endpoint-
        # merged component; none may bridge the .4-.6 degree source gap.
        for line in lines:
            min_x, _min_y, max_x, _max_y = line.bounds
            self.assertTrue(max_x <= .4 or min_x >= .6,
                            f'carrier bridges source gap: {line.bounds}')
        self.assertTrue(any(line.bounds[2] <= .4 for line in lines))
        self.assertTrue(any(line.bounds[0] >= .6 for line in lines))
        self.assertEqual([item['aliases'] for item in data['search']], [['42'], ['42']])

    def test_label_carriers_expose_zoom_tiered_window_contract(self):
        trail = feature(LineString([(0, .5), (.03, .5)]), highway='path', name='Window Trail')
        data = preview_features([trail], [], [], [], [], [], box(-.001, .49, .031, .51))
        carriers = data['trails']['features']
        self.assertTrue(carriers)
        self.assertIn('z14', {item['properties']['label_tier'] for item in carriers})
        self.assertIn('z15', {item['properties']['label_tier'] for item in carriers})
        for item in carriers:
            properties = item['properties']
            self.assertIn(properties['label_tier'], {'z14', 'z15', 'fallback'})
            self.assertGreaterEqual(len(item['geometry']['coordinates']), 2)
            self.assertGreater(properties['label_width_m'], 0)
            self.assertGreaterEqual(properties['carrier_length_m'], properties['label_width_m'])
            self.assertIn('label_rank', properties)
            self.assertIn('source_distance_m', properties)
            if properties['label_tier'] == 'z14':
                self.assertEqual(properties['label_minzoom'], 14)
            elif properties['label_tier'] == 'z15':
                self.assertEqual(properties['label_minzoom'], 15)
            if properties['label_tier'] in {'z14', 'z15'}:
                metric, scale = metric_line_and_scale(shape(item['geometry']))
                tile_zoom = 14 if properties['label_tier'] == 'z14' else 15
                self.assertTrue(metric_window_is_tile_contained(list(metric.coords), scale, tile_zoom),
                                properties)

    def test_small_tile_seam_crossing_is_rigidly_nudged_not_dropped(self):
        # Longitude zero is exactly a z14 tile boundary.  A line crossing it by
        # only a few meters can be translated invisibly into one tile; a large
        # translation would invent visibly detached geometry and is rejected.
        small = LineString([(-.00002, .5), (.00002, .5)])
        metric, scale = metric_line_and_scale(small)
        points = list(metric.coords)
        self.assertFalse(metric_window_is_tile_contained(points, scale, 14))
        shifted = fit_metric_points_inside_tile(points, scale, 14)
        self.assertIsNotNone(shifted)
        self.assertTrue(metric_window_is_tile_contained(shifted, scale, 14))
        self.assertLess(max(abs(a[0] - b[0]) + abs(a[1] - b[1])
                            for a, b in zip(points, shifted)), 6)

        large = LineString([(-.0001, .5), (.0001, .5)])
        metric, scale = metric_line_and_scale(large)
        self.assertIsNone(fit_metric_points_inside_tile(list(metric.coords), scale, 14))

    def test_hairpin_trail_labels_split_instead_of_wrapping(self):
        meter = .000009
        coordinates = [(index * 10 * meter, .5) for index in range(41)]
        coordinates += [(.0036, .5 + index * 2 * meter) for index in range(1, 6)]
        coordinates += [(.0036 - index * 10 * meter, .50009) for index in range(1, 41)]
        coordinates += [(0, .50009 + index * 2 * meter) for index in range(1, 6)]
        coordinates += [(index * 10 * meter, .50018) for index in range(1, 41)]
        trail = feature(LineString(coordinates), highway='path', name='Switchback Trail')
        data = preview_features([trail], [], [], [], [], [], box(-.001, .49, .004, .51))
        carriers = data['trails']['features']
        self.assertTrue(carriers)
        self.assertTrue(all(len(item['geometry']['coordinates']) >= 2 for item in carriers))
        # A valid carrier may use one straight switchback leg, but it must not
        # wrap through the vertical connector onto the reverse-direction leg.
        # Ten meter data steps make even one connector create a much larger
        # latitude span than the quantization noise on a single horizontal leg.
        for item in carriers:
            min_x, min_y, max_x, max_y = shape(item['geometry']).bounds
            self.assertLess(max_y - min_y, .00002, item['properties'])
        self.assertTrue(any(item['properties']['label_tier'] == 'z15' for item in carriers))

    def test_pack_clip_does_not_invent_boundary_edges(self):
        park = feature(box(-1, .2, 2, .8), name='Example Park', agency='State Park')
        data = preview_features([], [], [], [], [], [park], box(0, 0, 1, 1))
        edges = [shape(item['geometry']) for item in data['boundaries']['features']]
        self.assertEqual(sorted(edge.bounds for edge in edges), [(0, .2, 1, .2), (0, .8, 1, .8)])
        self.assertEqual(data['search'][0]['coordinate'], [.5, .5])

    def test_boundary_slivers_drop_but_small_area_keeps_longest_edge(self):
        big = box(.1, .1, .105, .105)
        tiny = box(.2, .2, .200001, .200001)
        park = feature(MultiPolygon([big, tiny]), name='Example Park', agency='State Park')
        data = preview_features([], [], [], [], [], [park], box(0, 0, 1, 1))
        self.assertEqual(len(data['boundaries']['features']), 1)
        self.assertEqual(shape(data['boundaries']['features'][0]['geometry']).bounds, (.1, .1, .105, .105))
        self.assertEqual(data['boundaries']['features'][0]['properties']['boundary_class'], 'state-park')

        small = feature(box(.2, .2, .200001, .200001), name='Small Park', agency='State Park')
        data = preview_features([], [], [], [], [], [small], box(0, 0, 1, 1))
        self.assertEqual(len(data['boundaries']['features']), 1)

    def test_federal_boundaries_requires_each_requested_name(self):
        collection = {'type': 'FeatureCollection', 'features': [
            feature(box(0, 0, 1, 1), forestname='Eldorado National Forest'),
            feature(box(1, 0, 2, 1), forestname='Tahoe National Forest'),
        ]}
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'forests.geojson'
            path.write_text(json.dumps(collection))
            results = federal_boundaries(path, 'forestname', ['Eldorado National Forest'], 'National Forest')
            self.assertEqual(results[0]['properties']['name'], 'Eldorado National Forest')
            with self.assertRaises(ValueError):
                federal_boundaries(path, 'forestname', ['Missing National Forest'], 'National Forest')

    def test_search_keeps_named_and_unnamed_facilities_inside_the_pack(self):
        places = [feature(Point(.2, .3), poi_class='trailhead'),
                  feature(Point(.7, .8), kind='peak', name='Test Peak'),
                  feature(Point(2, .5), poi_class='trailhead', name='Outside')]
        data = preview_features([], places, [], [], [], [], box(0, 0, 1, 1))
        self.assertEqual([(item['name'], item['kind'], item['coordinate']) for item in data['search']],
                         [('Test Peak', 'Peak', [.7, .8]), ('Trailhead', 'Trailhead', [.2, .3])])


if __name__ == '__main__':
    unittest.main()
