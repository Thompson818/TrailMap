"""Loopback integration tests for the real staged Terrain Lab Washington pair."""
import gzip
import http.server
import importlib.util
import json
import os
from pathlib import Path
import struct
import threading
import unittest
from urllib.error import HTTPError
from urllib.parse import urlsplit
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[1]
STAGES = ROOT / 'data-pipeline/build/washington-ultralight'
FULL = 'washington-ultralight'
FLAT = 'washington-ultralight-no-terrain'


class WashingtonTerrainLabTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.stage_dirs = {FULL: STAGES / 'recovery-local-1/pack', FLAT: STAGES / 'ab-no-terrain-v1/pack'}
        if not all((directory / 'manifest.json').is_file() for directory in cls.stage_dirs.values()):
            raise unittest.SkipTest('The two real staged Washington packs are required')
        cls.origin = os.environ.get('TERRAIN_LAB_TEST_ORIGIN')
        if cls.origin:
            origin = urlsplit(cls.origin)
            if origin.scheme != 'http' or origin.hostname not in {'localhost', '127.0.0.1', '::1'}:
                raise ValueError('TERRAIN_LAB_TEST_ORIGIN must point to an HTTP loopback server')
            return
        spec = importlib.util.spec_from_file_location('terrain_lab_server', ROOT / 'scripts/serve-tahoe-web.py')
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), module.Handler)
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        cls.origin = f'http://127.0.0.1:{server.server_port}'
        cls.addClassCleanup(server.server_close)
        cls.addClassCleanup(worker.join)
        cls.addClassCleanup(server.shutdown)

    def get_range(self, url, start, length):
        request = Request(self.origin + url, headers={'Range': f'bytes={start}-{start + length - 1}'})
        with urlopen(request, timeout=5) as response:
            self.assertEqual(response.status, 206)
            self.assertTrue(response.headers['Content-Range'].startswith(f'bytes {start}-{start + length - 1}/'))
            self.assertEqual(response.headers['Cache-Control'], 'no-store')
            data = response.read()
        self.assertEqual(len(data), length)
        return data

    def test_real_config_and_pmtiles_metadata(self):
        with urlopen(self.origin + '/api/v1/terrain-lab/washington', timeout=5) as response:
            self.assertEqual(response.headers.get_content_type(), 'application/json')
            config = json.load(response)
        self.assertEqual(config['camera'], {'center': [-120.8825, 47.273], 'zoom': 5.4})
        variants = {pack['id']: pack for pack in config['variants']}
        self.assertEqual(set(variants), {FULL, FLAT})
        self.assertEqual(variants[FULL]['files']['terrain']['tileSize'], 512)
        self.assertEqual(variants[FULL]['files']['terrain']['demEncoding'], 'terrarium')
        for region, stage in self.stage_dirs.items():
            with self.subTest(region=region):
                coverage = json.loads((stage / 'coverage.json').read_text(encoding='utf-8'))
                self.assertEqual(config['footprint'], coverage['footprint'])
                self.assertEqual(config['bounds'], coverage['bounds'])
                variant = variants[region]
                self.assertEqual(variant['revision'], coverage['revision'])
                self.assertEqual(set(variant['files']), {'base', 'contours', 'terrain'} if region == FULL else {'base', 'contours'})
                for role, item in variant['files'].items():
                    url = item['url']
                    self.assertEqual(url, f'/terrain-lab-pack/{region}/{role}.pmtiles')
                    header = self.get_range(url, 0, 127)
                    self.assertEqual(header[:8], b'PMTiles\x03')
                    self.assertEqual(tuple(header[100:102]), (item['minZoom'], item['maxZoom']))
                    offset, length = struct.unpack_from('<QQ', header, 24)
                    metadata_bytes = self.get_range(url, offset, length)
                    metadata = json.loads(gzip.decompress(metadata_bytes) if header[97] == 2 else metadata_bytes)
                    layers = {layer['id'] for layer in metadata.get('vector_layers', [])}
                    if role == 'base':
                        self.assertEqual(layers, {'transportation', 'water', 'landcover', 'place', 'boundary'})
                    elif role == 'contours':
                        self.assertEqual(layers, {'contour'})
                    else:
                        self.assertEqual(header[99], 4)  # WebP
                        self.assertEqual(layers, set())

    def test_staged_namespace_does_not_fall_back_or_expose_other_files(self):
        for path in (f'{FLAT}/terrain.pmtiles', f'{FULL}/places.sqlite', f'{FULL}/manifest.json',
                     f'{FULL}/', f'{FULL}/../{FLAT}/base.pmtiles', f'{FULL}/%2e%2e/base.pmtiles',
                     f'{FULL}/%62ase.pmtiles', 'tahoe/base.pmtiles'):
            with self.subTest(path=path), self.assertRaises(HTTPError) as error:
                self.get_range('/terrain-lab-pack/' + path, 0, 127)
            self.assertEqual(error.exception.code, 404)


if __name__ == '__main__':
    unittest.main()
