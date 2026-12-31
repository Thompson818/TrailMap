"""Contract tests for read-only included-route web APIs."""
import json
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


class IncludedRoutesAPITest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tempdir = tempfile.TemporaryDirectory()
        pack = Path(cls.tempdir.name)
        shutil.copy(ROOT / 'TestFixtures/routes.sqlite', pack / 'routes.sqlite')
        sock = socket.socket()
        sock.bind(('127.0.0.1', 0))
        cls.port = sock.getsockname()[1]
        sock.close()
        cls.server = subprocess.Popen(
            [sys.executable, str(ROOT / 'scripts/serve-tahoe-web.py'), '--port', str(cls.port), '--pack', str(pack)],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        deadline = time.time() + 5
        while time.time() < deadline:
            try:
                cls.get_json('/api/v1/regions/tahoe-desolation/included-routes')
                break
            except OSError:
                time.sleep(0.05)
        else:
            raise RuntimeError('web test server did not start')

    @classmethod
    def tearDownClass(cls):
        cls.server.terminate()
        cls.server.wait(timeout=5)
        cls.tempdir.cleanup()

    @classmethod
    def get_json(cls, path):
        with urllib.request.urlopen(f'http://127.0.0.1:{cls.port}{path}', timeout=5) as response:
            assert response.status == 200
            return json.loads(response.read())

    def test_catalog_metadata_and_rows(self):
        body = self.get_json('/api/v1/regions/tahoe-desolation/included-routes')
        self.assertEqual(body['schemaVersion'], 2)
        self.assertEqual(body['regionID'], 'tahoe-desolation')
        self.assertEqual(body['catalogRevision'], 'fixture-routes-1')
        self.assertEqual(body['compatibleMapRevision'], 'fixture-map-1')
        self.assertEqual(body['count'], 3)
        self.assertEqual([route['name'] for route in body['routes']],
                         ['Angora Ridge Loop', 'Echo Lakes Trail', 'Tallac Summit Route'])
        for route in body['routes']:
            self.assertIn('distanceMeters', route)
            self.assertIn('gainMeters', route)
            self.assertNotIn('difficulty', route)
            self.assertNotIn('area', route)

    def test_search_and_metadata_filters(self):
        echo = self.get_json('/api/v1/regions/tahoe-desolation/included-routes?query=echo')
        self.assertEqual([route['id'] for route in echo['routes']], ['echo-lakes-trail'])
        long = self.get_json('/api/v1/regions/tahoe-desolation/included-routes?minDistanceM=10000')
        self.assertEqual([route['id'] for route in long['routes']], ['tallac-summit-route'])
        high_gain = self.get_json('/api/v1/regions/tahoe-desolation/included-routes?minGainM=1000')
        self.assertEqual([route['id'] for route in high_gain['routes']], ['tallac-summit-route'])
        narrow = self.get_json('/api/v1/regions/tahoe-desolation/included-routes?maxDistanceM=4000&maxGainM=300')
        self.assertEqual([route['id'] for route in narrow['routes']], ['echo-lakes-trail'])

    def test_detail_decodes_geometry_and_profile(self):
        body = self.get_json('/api/v1/regions/tahoe-desolation/included-routes/echo-lakes-trail')
        self.assertEqual(body['name'], 'Echo Lakes Trail')
        self.assertGreaterEqual(len(body['geometry']), 2)
        self.assertEqual(body['geometry'][0], [-120.12, 39.02])
        self.assertIn('samples', body['profile'])
        self.assertEqual(body['warnings'], [])
        self.assertIn('source', body['provenance'])

    def test_missing_region_and_route_are_not_successful(self):
        for path in ('/api/v1/regions/other-region/included-routes',
                     '/api/v1/regions/tahoe-desolation/included-routes/no-such-route'):
            with self.assertRaises(urllib.error.HTTPError) as raised:
                self.get_json(path)
            self.assertEqual(raised.exception.code, 404)


if __name__ == '__main__':
    unittest.main()
