"""Contract tests for the schemaVersion-1 remote route-index producer."""
import json
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from contextlib import closing
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'scripts/build-route-index.py'
FIXTURE = ROOT / 'TestFixtures/routes.sqlite'
REGION = 'tahoe-desolation'
PUBLIC_REVISION = 'fixture-map-1'


def write_json(path, value):
    path.write_text(json.dumps(value, separators=(',', ':'), ensure_ascii=False) + '\n', encoding='utf-8')


def make_minimal_schema_v2(path, rows, user_version=2):
    with closing(sqlite3.connect(path)) as db:
        db.execute('CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)')
        db.executemany('INSERT INTO meta VALUES(?,?)', [
            ('schemaVersion', '2'),
            ('regionID', REGION),
            ('catalogRevision', 'synthetic-routes-1'),
            ('compatibleMapRevision', PUBLIC_REVISION),
        ])
        db.execute('CREATE TABLE routes(id TEXT PRIMARY KEY, name TEXT, status TEXT, distance_m REAL, gain_m REAL)')
        db.executemany('INSERT INTO routes VALUES(?,?,?,?,?)', rows)
        db.execute(f'PRAGMA user_version={user_version}')
        db.commit()


class RouteIndexContractTest(unittest.TestCase):
    def run_cli(self, *arguments):
        return subprocess.run(
            [sys.executable, str(SCRIPT)] + [str(argument) for argument in arguments],
            text=True, capture_output=True)

    def build_fixture(self, output, *extra):
        return self.run_cli(
            'build', '--database', FIXTURE, '--region-id', REGION,
            '--revision', PUBLIC_REVISION, '--output', output, '--json', *extra)

    def validate_index(self, index, *extra, revision=PUBLIC_REVISION, region=REGION):
        return self.run_cli(
            'validate', '--index', index, '--region-id', region,
            '--revision', revision, '--json', *extra)

    def json_report(self, result):
        try:
            return json.loads(result.stdout)
        except json.JSONDecodeError as error:
            self.fail(f'CLI did not print a JSON report: {error}\nstdout={result.stdout}\nstderr={result.stderr}')

    def test_fixture_build_is_deterministic_compact_and_validates(self):
        with tempfile.TemporaryDirectory() as directory:
            first = Path(directory) / 'first.json'
            second = Path(directory) / 'nested' / 'second.json'
            first_result = self.build_fixture(first)
            second_result = self.build_fixture(second)
            self.assertEqual(first_result.returncode, 0, first_result.stdout + first_result.stderr)
            self.assertEqual(second_result.returncode, 0, second_result.stdout + second_result.stderr)
            self.assertEqual(first.read_bytes(), second.read_bytes())

            report = self.json_report(first_result)
            payload = first.read_bytes()
            self.assertTrue(report['valid'])
            self.assertEqual(report['routeCount'], 3)
            self.assertEqual(report['bytes'], len(payload))
            self.assertEqual(report['maxBytes'], 1024 * 1024)
            self.assertLessEqual(len(payload), report['maxBytes'])
            self.assertTrue(payload.endswith(b'\n'))

            document = json.loads(payload)
            self.assertEqual(set(document), {'schemaVersion', 'regionID', 'revision', 'routes'})
            self.assertEqual(document['schemaVersion'], 1)
            self.assertEqual(document['regionID'], REGION)
            self.assertEqual(document['revision'], PUBLIC_REVISION)
            self.assertEqual(document['routes'], [
                {'id': 'angora-ridge-loop', 'name': 'Angora Ridge Loop', 'distanceMeters': 7200, 'gainMeters': 180},
                {'id': 'echo-lakes-trail', 'name': 'Echo Lakes Trail', 'distanceMeters': 3200, 'gainMeters': 250},
                {'id': 'tallac-summit-route', 'name': 'Tallac Summit Route', 'distanceMeters': 15800, 'gainMeters': 1100},
            ])
            forbidden = {'geometry', 'geometry_blob', 'profile', 'profile_blob', 'coordinates'}
            for route in document['routes']:
                self.assertTrue(forbidden.isdisjoint(route))

            validate_result = self.validate_index(first)
            validate_report = self.json_report(validate_result)
            self.assertEqual(validate_result.returncode, 0, validate_result.stdout + validate_result.stderr)
            self.assertTrue(validate_report['valid'])
            self.assertEqual(validate_report['routeCount'], 3)
            self.assertEqual(validate_report['bytes'], len(payload))

    def test_no_metrics_emits_the_minimal_specified_rows(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / 'minimal.json'
            result = self.build_fixture(output, '--no-metrics')
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            document = json.loads(output.read_bytes())
            self.assertEqual(document['routes'][0], {'id': 'angora-ridge-loop', 'name': 'Angora Ridge Loop'})
            self.assertTrue(all(set(route) == {'id', 'name'} for route in document['routes']))
            validate_result = self.validate_index(output)
            self.assertEqual(validate_result.returncode, 0, validate_result.stdout + validate_result.stderr)

    def test_build_rejects_region_and_public_revision_mismatch_without_output(self):
        with tempfile.TemporaryDirectory() as directory:
            for label, region, revision, expected in [
                ('region', 'wrong-region', PUBLIC_REVISION, 'regionID mismatch'),
                ('revision', REGION, 'wrong-public-revision', 'compatibleMapRevision'),
            ]:
                with self.subTest(label=label):
                    output = Path(directory) / f'{label}.json'
                    result = self.run_cli(
                        'build', '--database', FIXTURE, '--region-id', region,
                        '--revision', revision, '--output', output, '--json')
                    self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertFalse(output.exists())
                    report = self.json_report(result)
                    self.assertFalse(report['valid'])
                    self.assertIn(expected, '\n'.join(report['errors']))

    def test_build_enforces_schema_publication_identity_names_metrics_and_order(self):
        rows = [
            ('z-last', 'Z Last', 'published', 20.0, 2.0),
            ('Bad-ID', 'Bad ID', 'published', 1.0, 0.0),
            ('a-first', 'A First', 'draft', 10.0, 1.0),
            ('empty-name', '   ', 'published', 5.0, 0.0),
            ('negative-gain', 'Negative Gain', 'published', 5.0, -1.0),
        ]
        with tempfile.TemporaryDirectory() as directory:
            database = Path(directory) / 'routes.sqlite'
            output = Path(directory) / 'index.json'
            make_minimal_schema_v2(database, rows)
            result = self.run_cli(
                'build', '--database', database, '--region-id', REGION,
                '--revision', PUBLIC_REVISION, '--output', output, '--json')
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertFalse(output.exists())
            errors = '\n'.join(self.json_report(result)['errors'])
            self.assertIn('not a stable lowercase slug', errors)
            self.assertIn('not "published"', errors)
            self.assertIn('route name is empty', errors)
            self.assertIn('gain_m is not a finite non-negative number', errors)

    def test_build_requires_user_version_2(self):
        with tempfile.TemporaryDirectory() as directory:
            database = Path(directory) / 'routes.sqlite'
            shutil.copy(FIXTURE, database)
            with closing(sqlite3.connect(database)) as db:
                db.execute('PRAGMA user_version=1')
                db.commit()
            output = Path(directory) / 'index.json'
            result = self.run_cli(
                '--database', database, '--region-id', REGION,
                '--revision', PUBLIC_REVISION, '--output', output, '--json')
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertFalse(output.exists())
            self.assertIn('user_version is 1, not 2', '\n'.join(self.json_report(result)['errors']))

    def test_build_rejects_empty_schema_metadata(self):
        with tempfile.TemporaryDirectory() as directory:
            database = Path(directory) / 'routes.sqlite'
            with closing(sqlite3.connect(database)) as db:
                db.execute('CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)')
                db.execute('CREATE TABLE routes(id TEXT PRIMARY KEY, name TEXT, status TEXT, distance_m REAL, gain_m REAL)')
                db.execute('PRAGMA user_version=2')
                db.commit()
            output = Path(directory) / 'index.json'
            result = self.run_cli(
                'build', '--database', database, '--region-id', REGION,
                '--revision', PUBLIC_REVISION, '--output', output, '--json')
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertFalse(output.exists())
            errors = '\n'.join(self.json_report(result)['errors'])
            self.assertIn('meta schemaVersion', errors)
            self.assertIn('regionID mismatch', errors)
            self.assertIn('compatibleMapRevision', errors)

    def test_build_orders_rows_by_stable_id_and_enforces_byte_cap(self):
        rows = [
            ('z-last', 'Z Last', 'published', 20.5, 2.25),
            ('a-first', 'A First', 'published', 10.0, 1.0),
            ('m-middle', 'M Middle', 'published', 15.0, 0.0),
        ]
        with tempfile.TemporaryDirectory() as directory:
            database = Path(directory) / 'routes.sqlite'
            output = Path(directory) / 'index.json'
            make_minimal_schema_v2(database, rows)
            result = self.run_cli(
                'build', database, '--region-id', REGION, '--revision', PUBLIC_REVISION,
                '--output', output, '--json')
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            document = json.loads(output.read_bytes())
            self.assertEqual([route['id'] for route in document['routes']], ['a-first', 'm-middle', 'z-last'])
            self.assertEqual(document['routes'][0]['distanceMeters'], 10)
            self.assertEqual(document['routes'][2]['gainMeters'], 2.25)

            capped = Path(directory) / 'capped.json'
            result = self.run_cli(
                'build', '--database', database, '--region-id', REGION,
                '--revision', PUBLIC_REVISION, '--output', capped,
                '--max-bytes', '10', '--json')
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertFalse(capped.exists())
            report = self.json_report(result)
            self.assertEqual(report['routeCount'], 3)
            self.assertGreater(report['bytes'], 10)
            self.assertIn('exceeding the 10-byte cap', '\n'.join(report['errors']))

    def test_validate_rejects_duplicate_ids_and_mismatched_revision(self):
        with tempfile.TemporaryDirectory() as directory:
            index = Path(directory) / 'duplicate.json'
            write_json(index, {
                'schemaVersion': 1,
                'regionID': REGION,
                'revision': PUBLIC_REVISION,
                'routes': [
                    {'id': 'echo-lakes-trail', 'name': 'Echo Lakes Trail'},
                    {'id': 'echo-lakes-trail', 'name': 'Duplicate Echo'},
                ],
            })
            result = self.validate_index(index)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('duplicate route id', '\n'.join(self.json_report(result)['errors']))

            result = self.validate_index(index, revision='different-public-revision')
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('revision mismatch', '\n'.join(self.json_report(result)['errors']))

    def test_validate_rejects_geometry_extra_fields_bad_metrics_and_noncanonical_order(self):
        cases = [
            ('geometry', [
                {'id': 'a-first', 'name': 'A First', 'geometry_blob': 'not allowed'},
            ], 'geometry/profile data keys'),
            ('unknown', [
                {'id': 'a-first', 'name': 'A First', 'notes': 'undocumented'},
            ], 'outside schemaVersion 1'),
            ('metric', [
                {'id': 'a-first', 'name': 'A First', 'gainMeters': -1},
            ], 'gainMeters is not a finite non-negative number'),
            ('order', [
                {'id': 'z-last', 'name': 'Z Last'},
                {'id': 'a-first', 'name': 'A First'},
            ], 'canonical ascending id order'),
        ]
        with tempfile.TemporaryDirectory() as directory:
            for label, routes, expected in cases:
                with self.subTest(label=label):
                    index = Path(directory) / f'{label}.json'
                    write_json(index, {
                        'schemaVersion': 1,
                        'regionID': REGION,
                        'revision': PUBLIC_REVISION,
                        'routes': routes,
                    })
                    result = self.validate_index(index)
                    self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertIn(expected, '\n'.join(self.json_report(result)['errors']))

    def test_validate_mode_spelling_and_byte_cap(self):
        with tempfile.TemporaryDirectory() as directory:
            index = Path(directory) / 'index.json'
            write_json(index, {
                'schemaVersion': 1,
                'regionID': REGION,
                'revision': PUBLIC_REVISION,
                'routes': [],
            })
            result = self.run_cli(
                '--mode', 'validate', '--index', index, '--region-id', REGION,
                '--revision', PUBLIC_REVISION, '--json')
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            report = self.json_report(result)
            self.assertTrue(report['valid'])
            self.assertEqual(report['routeCount'], 0)

            result = self.run_cli(
                '--validate', index, '--region-id', REGION, '--revision', PUBLIC_REVISION,
                '--max-bytes', str(index.stat().st_size - 1), '--json')
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('byte cap', '\n'.join(self.json_report(result)['errors']))


if __name__ == '__main__':
    unittest.main()
