"""Shared contract tests for production included-route package fixtures."""
import hashlib
import json
import math
import sqlite3
import shutil
import subprocess
import tempfile
import unittest
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FIXTURE = ROOT / 'TestFixtures/routes.sqlite'
MANIFEST = ROOT / 'TestFixtures/manifest-included-routes.json'


class IncludedRoutesPackContractTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.manifest = json.loads(MANIFEST.read_text())
        cls.artifact = cls.manifest['artifacts'][0]
        cls.bytes = FIXTURE.read_bytes()

    def connect(self):
        return sqlite3.connect(f'file:{FIXTURE}?mode=ro', uri=True)

    def test_manifest_artifact_identity_and_integrity(self):
        artifact = self.artifact
        self.assertEqual(self.manifest['schemaVersion'], 1)
        self.assertEqual(self.manifest['regionID'], 'tahoe-desolation')
        self.assertEqual(self.manifest['revision'], 'fixture-map-1')
        self.assertEqual(artifact['id'], 'includedRoutes')
        self.assertEqual(artifact['filename'], 'routes.sqlite')
        self.assertIs(artifact['required'], False)
        self.assertEqual(artifact['encoding'], 'identity')
        self.assertEqual(artifact['schemaVersion'], 2)
        self.assertEqual(artifact['regionID'], self.manifest['regionID'])
        self.assertEqual(artifact['catalogRevision'], 'fixture-routes-1')
        self.assertEqual(artifact['compatibleMapRevision'], self.manifest['revision'])
        self.assertEqual(artifact['bytes'], len(self.bytes))
        self.assertEqual(artifact['installedBytes'], len(self.bytes))
        self.assertEqual(artifact['sha256'], hashlib.sha256(self.bytes).hexdigest())
        self.assertRegex(artifact['sha256'], r'^[0-9a-f]{64}$')
        for dependency in ('routingRevision', 'routingSha256', 'elevationSourceRevision', 'elevationSha256',
                           'profileAlgorithm', 'profileSpacingMeters', 'verticalDatum'):
            self.assertIn(dependency, artifact['dependencies'])
            self.assertTrue(artifact['dependencies'][dependency])


    def test_validator_cli_accepts_golden_fixture(self):
        with tempfile.TemporaryDirectory() as directory:
            shutil.copy(FIXTURE, Path(directory) / 'routes.sqlite')
            result = subprocess.run(
                [str(ROOT / 'scripts/validate-route-catalog.py'), '--manifest', str(MANIFEST),
                 '--pack-dir', directory, '--json'],
                text=True, capture_output=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            report = json.loads(result.stdout)
            self.assertTrue(report['valid'])
            self.assertEqual(report['rows'], 3)
            self.assertEqual(report['sha256'], self.artifact['sha256'])

    def test_sqlite_schema_metadata_and_publication_rows(self):
        with self.connect() as db:
            self.assertEqual(db.execute('PRAGMA user_version').fetchone()[0], 2)
            self.assertEqual(db.execute('PRAGMA quick_check').fetchone()[0], 'ok')
            meta = dict(db.execute('SELECT key,value FROM meta'))
            self.assertEqual(meta['schemaVersion'], '2')
            self.assertEqual(meta['regionID'], self.manifest['regionID'])
            self.assertEqual(meta['catalogRevision'], self.artifact['catalogRevision'])
            self.assertEqual(meta['compatibleMapRevision'], self.manifest['revision'])
            for key in ('generatedAt', 'producer', 'license', 'attribution', 'profileAlgorithm',
                        'profileSpacingMeters', 'verticalDatum', 'dependenciesJson'):
                self.assertIn(key, meta)
            json.loads(meta['dependenciesJson'])
            columns = {row[1] for row in db.execute('PRAGMA table_info(routes)')}
            required = {'id', 'name', 'normalized_name', 'trip_type', 'status', 'distance_m',
                        'gain_m', 'loss_m', 'difficulty', 'difficulty_source', 'area', 'area_source',
                        'west', 'south', 'east', 'north', 'route_revision', 'updated_at'}
            self.assertTrue(required <= columns)
            rows = list(db.execute('SELECT id,name,normalized_name,status,distance_m,gain_m,loss_m,west,south,east,north FROM routes'))
            self.assertEqual(len(rows), 3)
            self.assertEqual(len({row[0] for row in rows}), len(rows))
            for route_id, name, normalized, status, distance, gain, loss, west, south, east, north in rows:
                self.assertTrue(route_id.strip())
                self.assertTrue(name.strip())
                self.assertEqual(normalized, name.lower())
                self.assertEqual(status, 'published')
                self.assertGreater(distance, 0)
                self.assertGreaterEqual(gain, 0)
                self.assertGreaterEqual(loss, 0)
                self.assertTrue(all(math.isfinite(value) for value in (west, south, east, north)))
                self.assertLess(west, east)
                self.assertLess(south, north)
                self.assertTrue(-180 <= west <= 180 and -180 <= east <= 180)
                self.assertTrue(-90 <= south <= 90 and -90 <= north <= 90)
            self.assertEqual(db.execute("SELECT COUNT(*) FROM routes WHERE status != 'published'").fetchone()[0], 0)
            self.assertEqual(db.execute('SELECT COUNT(*) FROM routes r LEFT JOIN route_details d ON d.route_id=r.id WHERE d.route_id IS NULL').fetchone()[0], 0)
            self.assertEqual(db.execute('SELECT COUNT(*) FROM route_details d LEFT JOIN routes r ON r.id=d.route_id WHERE r.id IS NULL').fetchone()[0], 0)
            self.assertFalse(list(db.execute('PRAGMA foreign_key_check')))

    def test_route_details_decode_and_stay_within_bounds(self):
        with self.connect() as db:
            rows = list(db.execute(
                'SELECT r.id,r.west,r.south,r.east,r.north,d.geometry_encoding,d.geometry_blob,'
                'd.profile_encoding,d.profile_blob,d.provenance_json,d.warnings_json '
                'FROM routes r JOIN route_details d ON d.route_id=r.id'))
            self.assertEqual(len(rows), 3)
            for route_id, west, south, east, north, geometry_encoding, geometry_blob, profile_encoding, profile_blob, provenance, warnings in rows:
                self.assertIn(geometry_encoding, ('identity-json', 'zlib-json'))
                raw = zlib.decompress(geometry_blob) if geometry_encoding == 'zlib-json' else geometry_blob
                geometry = json.loads(raw)
                self.assertGreaterEqual(len(geometry), 2)
                for coordinate in geometry:
                    lon, lat = coordinate
                    self.assertTrue(math.isfinite(lon) and math.isfinite(lat))
                    self.assertGreaterEqual(lon, west - 1e-9)
                    self.assertLessEqual(lon, east + 1e-9)
                    self.assertGreaterEqual(lat, south - 1e-9)
                    self.assertLessEqual(lat, north + 1e-9)
                raw_profile = zlib.decompress(profile_blob) if profile_encoding == 'zlib-json' else profile_blob
                profile = json.loads(raw_profile)
                self.assertIn('samples', profile)
                self.assertGreaterEqual(len(profile['samples']), 2)
                self.assertIsInstance(json.loads(provenance), dict)
                self.assertIsInstance(json.loads(warnings), list)


if __name__ == '__main__':
    unittest.main()
