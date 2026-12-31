"""Offline smoke test for both CLI fallback paths, using local tools only."""
import gzip
import importlib.util
import io
import json
import math
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

from python_vector_tiles import STAGED_PMTILES, select_vector_tiler

PIPELINE = Path(__file__).resolve().parent
PMTILES = str(STAGED_PMTILES) if STAGED_PMTILES.is_file() else shutil.which('pmtiles')
HAS_DEPS = all(importlib.util.find_spec(name) for name in
               ('geojson2vt', 'vt2pbf', 'shapely', 'contourpy', 'numpy', 'PIL'))
Z, X, Y = 13, 1512, 2817


def lonlat(x, y):
    return [(X + x) / (1 << Z) * 360 - 180,
            math.degrees(math.atan(math.sinh(math.pi * (1 - 2 * (Y + y) / (1 << Z)))))]


BOUNDS = (*lonlat(.18, .82), *lonlat(.82, .18))


def decode_layers(data):
    from vt2pbf import parse_from_string

    tile = parse_from_string(gzip.decompress(data))
    return {layer.name: [
        (feature.type, list(feature.geometry),
         {layer.keys[k]: layer.values[v].ListFields()[0][1]
          for k, v in zip(feature.tags[::2], feature.tags[1::2])})
        for feature in layer.features
    ] for layer in tile.layers}


class VectorTilerSelectionTest(unittest.TestCase):
    def test_auto_prefers_tippecanoe_and_forcing_missing_does_not_fallback(self):
        with patch('python_vector_tiles.shutil.which', return_value='fake-tippecanoe'):
            self.assertEqual(select_vector_tiler('auto', 'tippecanoe'), 'tippecanoe')
        with patch('python_vector_tiles.shutil.which', return_value=None):
            with self.assertRaisesRegex(SystemExit, 'tippecanoe executable not found'):
                select_vector_tiler('tippecanoe', 'tippecanoe')


@unittest.skipUnless(PMTILES and HAS_DEPS, 'requires local go-pmtiles and vector/contour Python dependencies')
class PythonVectorTilesSmokeTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix='trailmap vector smoke ')
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)

    def run_builder(self, script, args, mode, *, default_pmtiles=False):
        pmtiles_args = [] if default_pmtiles else ['--pmtiles', PMTILES]
        return subprocess.run(
            [sys.executable, '-B', '-X', 'utf8', str(PIPELINE / script), *map(str, args),
             '--bounds=' + ','.join(map(str, BOUNDS)), '--min-zoom=12', '--max-zoom=13',
             '--vector-tiler=' + mode, '--tippecanoe', str(self.root / 'missing tippecanoe'),
             *pmtiles_args], capture_output=True, encoding='utf-8')

    def read_archive(self, archive, expected_layers):
        result = subprocess.run([PMTILES, 'verify', str(archive)], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        metadata = json.loads(subprocess.check_output([PMTILES, 'show', str(archive), '--metadata']))
        self.assertEqual({layer['id'] for layer in metadata['vector_layers']}, expected_layers)
        decoded = {}
        with closing(sqlite3.connect(archive.with_suffix('.mbtiles'))) as db:
            mb_metadata = dict(db.execute('SELECT name,value FROM metadata'))
            self.assertEqual((mb_metadata['minzoom'], mb_metadata['maxzoom']), ('12', '13'))
            tiles = db.execute('SELECT zoom_level,tile_column,tile_row,tile_data FROM tiles ORDER BY zoom_level')
            for z, x, tms, data in tiles:
                self.assertNotIn(z, decoded)
                self.assertIn(z, (12, 13))
                self.assertEqual((x, tms), (X >> (Z - z), (1 << z) - 1 - (Y >> (Z - z))))
                exported = subprocess.check_output([PMTILES, 'tile', str(archive), str(z), str(x),
                                                    str((1 << z) - 1 - tms)])
                self.assertEqual(decode_layers(exported), decode_layers(data))
                decoded[z] = decode_layers(exported)
        self.assertEqual(set(decoded), {12, 13})
        return decoded

    def test_generic_basemap_auto_fallback_preserves_layers_zoom_tags_and_clipping(self):
        def feature(kind, coordinates, properties, **zooms):
            return {'type': 'Feature', 'properties': properties, 'tippecanoe': zooms,
                    'geometry': {'type': kind, 'coordinates': coordinates}}

        work = self.root / 'work'
        work.mkdir()
        road_tags = {'highway': 'path', 'name': 'Café Trail', 'label': '1', '_minzoom': 'kept'}
        polygon = [lonlat(x, y) for x, y in ((.25, .25), (.65, .25), (.65, .55), (.25, .55), (.25, .25))]
        layers = {
            'transportation': [feature('LineString', [lonlat(.03, .4), lonlat(.95, .4)], road_tags)],
            'water': [feature('LineString', [lonlat(.35, .45), lonlat(.45, .65)], {'waterway': 'stream'})],
            'landcover': [feature('Polygon', [polygon], {'natural': 'wood'})],
            'place': [
                feature('Point', lonlat(.32, .55), {'name': 'Early', 'kind': 'peak'}, maxzoom=12),
                feature('Point', lonlat(.49, .53), {'name': 'Late', 'kind': 'spring'}, minzoom=13),
                feature('Point', lonlat(.95, .53), {'name': 'Outside'}),
            ],
        }
        for layer, features in layers.items():
            (work / f'{layer}.geojsonl').write_text('\n'.join(map(json.dumps, features)), encoding='utf-8')
        use_staged_default = (sys.platform == 'win32' and STAGED_PMTILES.is_file()
                              and not shutil.which('pmtiles'))
        result = self.run_builder('build_glacier_pmtiles.py', [
            '--skip-fetch', '--output', self.root, '--region-id', 'fixture', '--name', 'Fixture',
        ], 'auto', default_pmtiles=use_staged_default)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('tippecanoe unavailable', result.stdout)
        self.assertIn('using native Python vector fallback', result.stdout)
        if use_staged_default:
            self.assertIn(str(STAGED_PMTILES), result.stdout)
        tiles = self.read_archive(self.root / 'fixture-base.pmtiles', set(layers))
        for z, names in ((12, 'Early'), (13, 'Late')):
            self.assertEqual(set(tiles[z]), set(layers))
            self.assertEqual([f[2]['name'] for f in tiles[z]['place']], [names])
            self.assertEqual(tiles[z]['water'][0][2], {'waterway': 'stream'})
            self.assertEqual(tiles[z]['landcover'][0][0::2], (3, {'natural': 'wood'}))
            self.assertEqual(tiles[z]['transportation'][0][2], road_tags)
        # One MoveTo + one LineTo. Decode X deltas and verify the road was
        # clipped to .18..82 within the source tile, not just to the tile edges.
        kind, commands, _ = tiles[13]['transportation'][0]
        self.assertEqual((kind, commands[0], commands[3], len(commands)), (2, 9, 10, 6))
        unzig = lambda n: (n >> 1) ^ -(n & 1)
        start = unzig(commands[1])
        end = start + unzig(commands[4])
        self.assertEqual(sorted([start, end]), [round(.18 * 4096), round(.82 * 4096)])

    def test_terrarium_contour_explicit_fallback_preserves_elevation_and_index(self):
        from PIL import Image

        # One local z13 tile with an integer elevation gradient (0..255 m).
        image = Image.new('RGB', (256, 256))
        image.putdata([(128, x, 0) for _ in range(256) for x in range(256)])
        png = io.BytesIO()
        image.save(png, format='PNG')
        source = self.root / 'terrarium.mbtiles'
        with closing(sqlite3.connect(source)) as db, db:
            db.execute('CREATE TABLE tiles(zoom_level, tile_column, tile_row, tile_data)')
            db.execute('INSERT INTO tiles VALUES (?, ?, ?, ?)', (Z, X, (1 << Z) - 1 - Y, png.getvalue()))
        archive = self.root / 'contours.pmtiles'
        result = self.run_builder('build_region_contours_from_terrarium.py', [
            '--source-mbtiles', source, '--output', archive,
        ], 'python')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('using native Python vector fallback (explicitly selected)', result.stdout)
        for layers in self.read_archive(archive, {'contour'}).values():
            self.assertEqual(set(layers), {'contour'})
            features = layers['contour']
            self.assertEqual({kind for kind, _, _ in features}, {2})
            self.assertTrue(all(type(tags['elevation_m']) is int and type(tags['index']) is bool
                                for _, _, tags in features))
            self.assertEqual({(tags['elevation_m'], tags['index']) for _, _, tags in features},
                             {(elevation, elevation % 100 == 0) for elevation in range(60, 201, 20)})


if __name__ == '__main__':
    unittest.main()
