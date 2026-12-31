"""Shared contract tests for production included-route package fixtures."""
import hashlib
import json
import math
import sqlite3
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
import zlib
from contextlib import closing
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FIXTURE = ROOT / 'TestFixtures/routes.sqlite'
MANIFEST = ROOT / 'TestFixtures/manifest-included-routes.json'
PUBLISHER = ROOT / 'data-pipeline/route_catalog/publish_schema_v2.py'
PUBLISH_FIXTURES = ROOT / 'data-pipeline/route_catalog/fixtures'
PUBLISH_PACK = PUBLISH_FIXTURES / 'pack'
VALIDATOR = ROOT / 'scripts/validate-route-catalog.py'


def compact_json(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(',', ':'), allow_nan=False)


def deflate_raw(raw):
    compressor = zlib.compressobj(level=6, wbits=-15)
    return compressor.compress(raw) + compressor.flush()


def make_schema_v1_draft_fixture(root):
    """Create a minimal real schema-v1 draft directory and dependency pack."""
    root = Path(root)
    pack = root / 'pack'
    draft = root / 'draft'
    pack.mkdir(parents=True)
    draft.mkdir()
    nodes = [[-120.009, 39.0], [-120.008, 39.0005], [-120.007, 39.001]]
    coverage_bounds = [-120.03, 38.99, -119.98, 39.03]
    (pack / 'coverage.json').write_text(compact_json({
        'bounds': coverage_bounds,
        'cellDegrees': 0.001,
        'components': ['routing', 'search', 'terrain'],
        'regionID': 'synthetic-tahoe',
        'revision': 'synthetic-map-1',
        'schemaVersion': 1,
    }))

    graph_bounds = [-120.01, 38.999, -120.006, 39.002]
    with closing(sqlite3.connect(pack / 'graph.sqlite')) as db:
        db.execute('CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT)')
        db.execute('CREATE TABLE nodes(id INTEGER PRIMARY KEY, lonMicro INTEGER NOT NULL, latMicro INTEGER NOT NULL)')
        db.execute('CREATE TABLE edges(id INTEGER PRIMARY KEY, a INTEGER NOT NULL, b INTEGER NOT NULL, flags INTEGER NOT NULL, meters REAL NOT NULL)')
        meta = {
            'cellDegrees': '0.001', 'directedEdgeCount': '4', 'east': str(graph_bounds[2]),
            'nodeCount': '3', 'north': str(graph_bounds[3]), 'physicalEdgeCount': '2',
            'regionID': 'synthetic-tahoe', 'revision': 'synthetic-routing-1', 'schemaVersion': '1',
            'south': str(graph_bounds[1]), 'west': str(graph_bounds[0]),
        }
        db.executemany('INSERT INTO meta VALUES(?,?)', meta.items())
        db.executemany('INSERT INTO nodes VALUES(?,?,?)',
                       [(index, round(lon * 1_000_000), round(lat * 1_000_000))
                        for index, (lon, lat) in enumerate(nodes)])
        db.executemany('INSERT INTO edges VALUES(?,?,?,?,?)',
                       [(0, 0, 1, 3, 100.0), (1, 1, 2, 3, 100.0)])
        db.commit()
        db.close()

    with closing(sqlite3.connect(pack / 'places.sqlite')) as db:
        db.execute('CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT)')
        db.execute('CREATE TABLE places(id INTEGER PRIMARY KEY, name TEXT NOT NULL, normalized TEXT NOT NULL, lon REAL NOT NULL, lat REAL NOT NULL)')
        db.execute('INSERT INTO meta VALUES(?,?)', ('schemaVersion', '1'))
        db.execute('INSERT INTO places(name,normalized,lon,lat) VALUES(?,?,?,?)',
                   ('Start', 'start', nodes[0][0], nodes[0][1]))
        db.commit()
        db.close()

    columns = rows = 256
    grid_west, grid_north, step = -120.02, 39.02, 0.0001
    raw = struct.pack('<' + 'h' * (columns * rows), *([1000] * (columns * rows)))
    with closing(sqlite3.connect(pack / 'elevation.sqlite')) as db:
        db.execute('CREATE TABLE grid(id INTEGER PRIMARY KEY, west REAL, north REAL, stepLon REAL, stepLat REAL, columns INTEGER, rows INTEGER, encoding TEXT, horizontalCRS TEXT, verticalDatum TEXT, noData INTEGER, sourceRevision TEXT)')
        db.execute('CREATE TABLE blocks(gridID INTEGER, blockX INTEGER, blockY INTEGER, encoding TEXT, data BLOB, PRIMARY KEY(gridID,blockX,blockY)) WITHOUT ROWID')
        db.execute('INSERT INTO grid VALUES(?,?,?,?,?,?,?,?,?,?,?,?)',
                   (1, grid_west, grid_north, step, step, columns, rows, 'int16-le', 'EPSG:4326', 'NAVD88', -32768, 'synthetic-elevation-1'))
        db.execute('INSERT INTO blocks VALUES(?,?,?,?,?)', (1, 0, 0, 'deflate', deflate_raw(raw)))
        db.commit()
        db.close()

    (pack / 'cartography.txt').write_text('synthetic cartography fixture\n', encoding='utf-8')
    (pack / 'terrain-tiles.bin').write_bytes(b'synthetic raster terrain tiles\n')

    def artifact(role, filename, encoding):
        data = (pack / filename).read_bytes()
        return {
            'id': role, 'filename': filename, 'bytes': len(data), 'downloadBytes': len(data),
            'installedBytes': len(data), 'encoding': encoding, 'required': False,
            'sha256': hashlib.sha256(data).hexdigest(),
        }
    manifest = {
        'schemaVersion': 1,
        'regionID': 'synthetic-tahoe',
        'revision': 'synthetic-map-1',
        'name': 'Synthetic schema-v1 publisher fixture',
        'artifacts': [
            artifact('routing', 'graph.sqlite', 'sqlite'),
            artifact('terrain', 'elevation.sqlite', 'deflate-blocks'),
            artifact('cartography', 'cartography.txt', 'identity'),
            artifact('terrainTiles', 'terrain-tiles.bin', 'identity'),
        ],
    }
    (pack / 'manifest.json').write_text(json.dumps(manifest, indent=2, sort_keys=True) + '\n')

    sources = {
        name: {'path': str((pack / name).resolve()), 'sha256': hashlib.sha256((pack / name).read_bytes()).hexdigest()}
        for name in ('coverage.json', 'graph.sqlite', 'places.sqlite', 'elevation.sqlite')
    }
    pack_provenance = {
        'effectiveBounds': graph_bounds,
        'region': {
            'id': 'synthetic-tahoe',
            'coverageRevision': 'synthetic-map-1',
            'coverageSchemaVersion': 1,
            'graphRegionID': 'synthetic-tahoe',
            'graphRevision': 'synthetic-routing-1',
            'graphSchemaVersion': 1,
            'elevationSourceRevision': 'synthetic-elevation-1',
            'elevationEncoding': 'int16-le',
            'elevationCRS': 'EPSG:4326',
            'elevationVerticalDatum': 'NAVD88',
            'placesSchemaVersion': '1',
        },
        'sources': sources,
    }
    distance = 200.0
    profile = {
        'distanceMeters': distance,
        'gainMeters': 0.0,
        'lossMeters': 0.0,
        'sampleCount': 2,
        'missingSamples': 0,
        'samples': [
            {'distanceMeters': 0.0, 'elevationMeters': 1000.0, 'coordinates': nodes[0]},
            {'distanceMeters': distance, 'elevationMeters': 1000.0, 'coordinates': nodes[-1]},
        ],
    }
    recipe = {
        'id': 'east-traverse',
        'name': 'East Traverse',
        'tripType': 'point-to-point',
        'anchors': [
            {'label': 'Start', 'coordinates': nodes[0], 'evidence': 'synthetic draft evidence'},
            {'label': 'Finish', 'coordinates': nodes[-1], 'evidence': 'synthetic draft evidence'},
        ],
        'reference': {'url': 'https://example.com/synthetic-itinerary', 'basis': 'synthetic schema-v1 fixture'},
        'notes': 'draft-only note that must not ship',
    }
    with closing(sqlite3.connect(draft / 'routes.sqlite')) as db:
        db.execute('PRAGMA user_version=1')
        db.execute('CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)')
        db.execute('CREATE TABLE routes(id TEXT PRIMARY KEY,name TEXT NOT NULL,trip_type TEXT NOT NULL,status TEXT NOT NULL,distance_m REAL NOT NULL,gain_m REAL NOT NULL,loss_m REAL NOT NULL,geometry_json TEXT NOT NULL,profile_json TEXT NOT NULL,recipe_json TEXT NOT NULL,warnings_json TEXT NOT NULL)')
        db.execute('INSERT INTO meta VALUES(?,?)', ('pack', compact_json(pack_provenance)))
        db.execute('INSERT INTO routes VALUES(?,?,?,?,?,?,?,?,?,?,?)',
                   ('east-traverse', 'East Traverse', 'point-to-point', 'candidate-review-required',
                    distance, 0.0, 0.0, compact_json(nodes), compact_json(profile), compact_json(recipe),
                    compact_json([{'code': 'alignment-access-review', 'message': 'draft only'}])))
        db.commit()
        db.close()
    (draft / 'review.json').write_text(json.dumps({
        'pack': pack_provenance,
        'routes': [{'routeId': 'east-traverse', 'status': 'candidate-review-required', 'snaps': [], 'warnings': []}],
        'exceptions': [],
    }))
    approvals = root / 'approvals.json'
    approvals.write_text(json.dumps({'schemaVersion': 1, 'routes': [{'id': 'east-traverse', 'decision': 'approved'}]}))
    return pack, draft, approvals


class IncludedRoutesPackContractTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.manifest = json.loads(MANIFEST.read_text())
        cls.artifact = cls.manifest['artifacts'][0]
        cls.bytes = FIXTURE.read_bytes()

    def connect(self):
        return sqlite3.connect(f'file:{FIXTURE}?mode=ro', uri=True)

    def publisher_command(self, output, approvals=None, pack_dir=None, dry_run=False):
        command = [
            sys.executable, str(PUBLISHER),
            '--draft-json', str(PUBLISH_FIXTURES / 'schema-v2-fixture-draft.json'),
            '--pack-dir', str(pack_dir or PUBLISH_PACK),
            '--region-id', 'tahoe-desolation',
            '--catalog-revision', 'fixture-routes-1',
            '--generated-at', '2026-12-28T00:00:00Z',
            '--approvals', str(approvals or (PUBLISH_FIXTURES / 'schema-v2-fixture-approvals.json')),
            '--license', 'ODbL',
            '--attribution', 'Fixture data',
            '--output', str(output),
        ]
        if dry_run:
            command.append('--dry-run')
        return command

    def run_publisher(self, output, **kwargs):
        return subprocess.run(self.publisher_command(output, **kwargs), text=True, capture_output=True)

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
        for dependency in ('cartography', 'routing', 'terrain'):
            self.assertIn(dependency, artifact['dependencies'])
            self.assertTrue(artifact['dependencies'][dependency])


    def test_validator_cli_accepts_golden_fixture(self):
        with tempfile.TemporaryDirectory() as directory:
            shutil.copy(FIXTURE, Path(directory) / 'routes.sqlite')
            result = subprocess.run(
                [sys.executable, str(ROOT / 'scripts/validate-route-catalog.py'), '--manifest', str(MANIFEST),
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

    def test_dependency_fingerprints_exactly_match_sibling_fixture_artifacts(self):
        dependencies = self.artifact['dependencies']
        artifacts = {artifact['id']: artifact for artifact in self.manifest['artifacts']}
        expected_pairs = {
            'routing': 'routing',
            'routingSha256': 'routing',
            'terrain': 'terrain',
            'elevationSha256': 'terrain',
            'cartography': 'cartography',
        }
        for dependency_key, artifact_id in expected_pairs.items():
            sibling = artifacts[artifact_id]
            sibling_bytes = (ROOT / 'TestFixtures' / sibling['filename']).read_bytes()
            self.assertEqual(sibling['bytes'], len(sibling_bytes))
            self.assertEqual(sibling['sha256'], hashlib.sha256(sibling_bytes).hexdigest())
            self.assertEqual(dependencies[dependency_key], sibling['sha256'])
        with self.connect() as db:
            meta = dict(db.execute('SELECT key,value FROM meta'))
            self.assertEqual(json.loads(meta['dependenciesJson']), dependencies)

    def test_publisher_deterministically_regenerates_committed_fixture(self):
        with tempfile.TemporaryDirectory() as directory:
            first = Path(directory) / 'first'
            second = Path(directory) / 'second'
            outputs = []
            for output in (first, second):
                result = self.run_publisher(output)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                summary = json.loads(result.stdout)
                self.assertTrue(summary['valid'])
                self.assertEqual(summary['rows'], 3)
                outputs.append((output, summary))

            first_bytes = (first / 'routes.sqlite').read_bytes()
            second_bytes = (second / 'routes.sqlite').read_bytes()
            self.assertEqual(first_bytes, second_bytes)
            self.assertEqual(first_bytes, self.bytes)
            self.assertEqual(hashlib.sha256(first_bytes).hexdigest(), self.artifact['sha256'])
            self.assertEqual(outputs[0][1]['bytes'], len(first_bytes))
            self.assertEqual(outputs[0][1]['sha256'], self.artifact['sha256'])
            regenerated_manifest = json.loads((first / 'validation-manifest.json').read_text())
            self.assertEqual(regenerated_manifest, self.manifest)
            artifact_fragment = json.loads((first / 'included-routes-artifact.json').read_text())
            self.assertEqual(artifact_fragment, self.artifact)

            validation = subprocess.run(
                [sys.executable, str(VALIDATOR), '--manifest', str(first / 'validation-manifest.json'),
                 '--pack-dir', str(first), '--json'],
                text=True, capture_output=True)
            self.assertEqual(validation.returncode, 0, validation.stdout + validation.stderr)
            validation_report = json.loads(validation.stdout)
            self.assertTrue(validation_report['valid'])
            self.assertEqual(validation_report['rows'], 3)
            self.assertEqual(validation_report['sha256'], self.artifact['sha256'])

    def test_publisher_accepts_schema_v1_draft_output_without_mutating_pack(self):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            pack, draft, approvals = make_schema_v1_draft_fixture(folder)
            dependency_files = ('coverage.json', 'graph.sqlite', 'places.sqlite', 'elevation.sqlite', 'cartography.txt', 'terrain-tiles.bin', 'manifest.json')
            before = {name: hashlib.sha256((pack / name).read_bytes()).hexdigest() for name in dependency_files}
            output = folder / 'published-v1'
            result = subprocess.run([
                sys.executable, str(PUBLISHER),
                '--draft-output', str(draft),
                '--pack-dir', str(pack),
                '--region-id', 'synthetic-tahoe',
                '--catalog-revision', 'synthetic-routes-1',
                '--generated-at', '2026-12-31T00:00:00Z',
                '--approvals', str(approvals),
                '--license', 'ODbL-1.0',
                '--attribution', 'Synthetic schema-v1 fixture',
                '--output', str(output),
            ], text=True, capture_output=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            summary = json.loads(result.stdout)
            self.assertTrue(summary['valid'])
            self.assertEqual((summary['rows'], summary['approvedCount'], summary['rejectedCount']), (1, 1, 0))
            after = {name: hashlib.sha256((pack / name).read_bytes()).hexdigest() for name in dependency_files}
            self.assertEqual(after, before)
            self.assertFalse((pack / 'routes.sqlite').exists())
            self.assertEqual(sorted(path.name for path in output.iterdir()),
                             ['included-routes-artifact.json', 'publish-report.json', 'routes.sqlite', 'validation-manifest.json'])

            with closing(sqlite3.connect(f'file:{output / "routes.sqlite"}?mode=ro', uri=True)) as db:
                self.assertEqual(db.execute('PRAGMA user_version').fetchone()[0], 2)
                row = db.execute('SELECT id,status,trip_type,start_name,end_name FROM routes').fetchone()
                self.assertEqual(row, ('east-traverse', 'published', 'point-to-point', 'Start', 'Finish'))
                detail = db.execute('SELECT provenance_json,warnings_json FROM route_details WHERE route_id=?',
                                    ('east-traverse',)).fetchone()
                self.assertIsNotNone(detail)
                self.assertNotIn('draft-only note', detail[0])
                self.assertNotIn('alignment-access-review', detail[0] + detail[1])
                meta = dict(db.execute('SELECT key,value FROM meta'))
                dependencies = json.loads(meta['dependenciesJson'])
                self.assertEqual(dependencies['routingSha256'], before['graph.sqlite'])
                self.assertEqual(dependencies['elevationSha256'], before['elevation.sqlite'])
                self.assertEqual(dependencies['cartography'], before['cartography.txt'])
                self.assertEqual(dependencies['routing'], before['graph.sqlite'])
                self.assertNotIn('terrain', dependencies)
                artifact = json.loads((output / 'included-routes-artifact.json').read_text())
                self.assertEqual(artifact['dependencies'], dependencies)
                db.close()

    def test_publisher_dry_run_reports_rejected_rows_without_writing(self):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            approval_payload = json.loads((PUBLISH_FIXTURES / 'schema-v2-fixture-approvals.json').read_text())
            approval_payload['routes'].extend([
                {'id': 'not-in-draft', 'decision': 'approved'},
                {'id': 'not-approved-fixture', 'decision': 'rejected'},
            ])
            approvals = folder / 'approvals-with-rejections.json'
            approvals.write_text(json.dumps(approval_payload))
            output = folder / 'published'
            result = self.run_publisher(output, approvals=approvals, dry_run=True)
            self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
            self.assertFalse(output.exists())
            report = json.loads(result.stdout)
            self.assertTrue(report['dryRun'])
            self.assertEqual(report['status'], 'rejected')
            self.assertEqual(report['approvedCount'], 4)
            self.assertEqual(report['publishableCount'], 3)
            self.assertEqual(report['rejectedCount'], 2)
            rejections = {row['routeId']: row for row in report['rejectedRows']}
            self.assertEqual(rejections['not-in-draft']['code'], 'missing-draft-candidate')
            self.assertTrue(rejections['not-in-draft']['blocksPublication'])
            self.assertEqual(rejections['not-approved-fixture']['code'], 'not-approved')
            self.assertFalse(rejections['not-approved-fixture']['blocksPublication'])

    def test_publisher_rejects_inexact_dependency_fingerprint_before_writing(self):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            pack_copy = folder / 'pack'
            shutil.copytree(PUBLISH_PACK, pack_copy)
            (pack_copy / 'fixture-routing.txt').write_text('tampered routing artifact')
            output = folder / 'published'
            result = self.run_publisher(output, pack_dir=pack_copy, dry_run=True)
            self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
            self.assertIn('routing dependency fingerprint mismatch', result.stderr)
            self.assertFalse(output.exists())

    def test_published_payload_contains_no_draft_review_evidence(self):
        forbidden = (
            'Fixture-only review note',
            'alignment-access-review',
            'generationWarnings',
            'clearedWarnings',
            'notCarriedForwardWarnings',
            'approver',
        )
        with self.connect() as db:
            details = list(db.execute('SELECT route_id,provenance_json,warnings_json FROM route_details'))
            self.assertEqual(len(details), 3)
            for route_id, provenance_json, warnings_json in details:
                payload_text = provenance_json + '\n' + warnings_json
                for text in forbidden:
                    self.assertNotIn(text, payload_text)
                provenance = json.loads(provenance_json)
                self.assertEqual(set(provenance), {'source', 'generation', 'approval'})
                self.assertEqual(provenance['approval']['decision'], 'approved')
                self.assertIn('reference', provenance['source'])
            warnings_by_id = {route_id: json.loads(warnings_json) for route_id, _provenance, warnings_json in details}
            self.assertEqual(warnings_by_id['angora-ridge-loop'], ['fixture-string-caution'])
            self.assertEqual(warnings_by_id['echo-lakes-trail'], [])
            self.assertEqual(warnings_by_id['tallac-summit-route'],
                             [{'type': 'fixture-object-caution', 'message': 'Fixture structured warning.'}])


if __name__ == '__main__':
    unittest.main()
