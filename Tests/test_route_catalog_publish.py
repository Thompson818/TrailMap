"""Focused smoke tests for schema-v2 included-route publication."""
import hashlib
import importlib.util
import json
import sqlite3
import subprocess
import sys
import tempfile
import unittest
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PUBLISHER = ROOT / 'data-pipeline/route_catalog/publish_route_catalog.py'
PREPARE_APPROVALS = ROOT / 'data-pipeline/route_catalog/prepare_route_approvals.py'
VALIDATOR = ROOT / 'scripts/validate-route-catalog.py'

spec = importlib.util.spec_from_file_location('tahoe_catalog_fixtures', ROOT / 'Tests/test_tahoe_route_catalog.py')
fixtures = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fixtures)
assembler_spec = importlib.util.spec_from_file_location('assemble_region_pack', ROOT / 'data-pipeline/assemble_region_pack.py')
assembler = importlib.util.module_from_spec(assembler_spec)
sys.path.insert(0, str(ROOT / 'data-pipeline'))
try:
    assembler_spec.loader.exec_module(assembler)
finally:
    sys.path.remove(str(ROOT / 'data-pipeline'))


def approved_entry(route_id, warnings=()):
    return {
        'id': route_id,
        'warnings': list(warnings),
    }


def pack_digests(pack):
    return {name: hashlib.sha256((pack / name).read_bytes()).hexdigest()
            for name in ('coverage.json', 'graph.sqlite', 'places.sqlite', 'elevation.sqlite')}


class PublishRouteCatalogTest(unittest.TestCase):
    def make_draft(self, folder, routes=None, prepare_pack=None):
        folder = Path(folder)
        nodes = [[-120.009, 39.0], [-120.008, 39.0005], [-120.007, 39.001]]
        pack, _grid = fixtures.make_pack(folder, nodes, [(0, 0, 1, 3), (1, 1, 2, 3)])
        if prepare_pack is not None:
            prepare_pack(pack)
        if routes is None:
            routes = [
                fixtures.recipe('east-traverse', 'point-to-point', [nodes[0], nodes[2]]),
                fixtures.recipe('west-traverse', 'point-to-point', [nodes[2], nodes[0]]),
            ]
        recipes = folder / 'recipes.json'
        fixtures.write_recipes(recipes, routes)
        drafts = folder / 'drafts'
        result = subprocess.run(
            [sys.executable, str(ROOT / 'data-pipeline/route_catalog/build_tahoe_routes.py'),
             '--pack', str(pack), 'build', '--recipes', str(recipes), '--output', str(drafts)],
            text=True, capture_output=True, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        return pack, drafts

    def write_approvals(self, folder, payload):
        path = Path(folder) / 'approvals.json'
        path.write_text(json.dumps(payload))
        return path

    def run_publisher(self, pack, drafts, approvals, output, include_count_exception=True):
        command = [
            sys.executable, str(PUBLISHER),
            '--draft-output', str(drafts), '--pack', str(pack),
            '--region-id', 'synthetic-tahoe', '--catalog-revision', 'synthetic-routes-1',
            '--approvals', str(approvals), '--license', 'ODbL-1.0',
            '--attribution', 'Synthetic fixture data', '--output', str(output),
        ]
        if include_count_exception:
            command.extend(['--route-count-exception', 'synthetic publisher fixture'])
        return subprocess.run(command, text=True, capture_output=True, check=False)

    def test_publish_writes_only_approved_schema_v2_and_validates(self):
        with tempfile.TemporaryDirectory() as directory:
            pack, drafts = self.make_draft(directory)
            before = pack_digests(pack)
            approvals = self.write_approvals(directory, {
                'schemaVersion': 1,
                'approver': 'test-operator',
                'approvalProcess': 'synthetic publisher smoke approval',
                'approvedAt': '2026-12-29T00:00:00Z',
                'approvedRouteIds': [approved_entry('east-traverse')],
            })
            output = Path(directory) / 'published'
            result = self.run_publisher(pack, drafts, approvals, output)
            self.assertEqual(result.returncode, 0, result.stderr)
            summary = json.loads(result.stdout)
            self.assertEqual((summary['rows'], summary['approvedCount'], summary['rejectedCount']), (1, 1, 1))
            self.assertTrue(summary['valid'])
            self.assertEqual(pack_digests(pack), before)
            self.assertFalse((pack / 'routes.sqlite').exists())
            self.assertEqual(sorted(path.name for path in output.iterdir()),
                             ['publish-report.json', 'routes.sqlite', 'validation-manifest.json'])

            report = json.loads((output / 'publish-report.json').read_text())
            self.assertEqual(report['catalogSchemaVersion'], 2)
            self.assertEqual(report['regionID'], 'synthetic-tahoe')
            self.assertEqual(report['catalogRevision'], 'synthetic-routes-1')
            self.assertEqual(report['unshippedRouteIds'], ['west-traverse'])
            self.assertTrue(report['validation']['valid'])
            for key in ('routingRevision', 'routingSha256', 'elevationSourceRevision', 'elevationSha256',
                        'profileAlgorithm', 'profileSpacingMeters', 'verticalDatum'):
                self.assertIn(key, report['dependencies'])

            manifest = json.loads((output / 'validation-manifest.json').read_text())
            artifacts = [item for item in manifest['artifacts'] if item.get('id') == 'includedRoutes']
            self.assertEqual(len(artifacts), 1)
            artifact = artifacts[0]
            data = (output / 'routes.sqlite').read_bytes()
            self.assertEqual(artifact['bytes'], len(data))
            self.assertEqual(artifact['sha256'], hashlib.sha256(data).hexdigest())
            self.assertEqual(artifact['catalogRevision'], 'synthetic-routes-1')
            self.assertEqual(artifact['compatibleMapRevision'], 'coverage-revision')
            self.assertEqual(artifact['routeCount'], 1)
            golden_manifest = json.loads((ROOT / 'TrailMap/TahoeDevelopment/manifest.json').read_text())
            golden_artifact = next(item for item in golden_manifest['artifacts'] if item.get('id') == 'includedRoutes')
            self.assertEqual(set(artifact), set(golden_artifact))
            self.assertEqual(set(artifact['dependencies']), set(golden_artifact['dependencies']))
            for key, golden_value in golden_artifact.items():
                self.assertIs(type(artifact[key]), type(golden_value), key)

            validator = subprocess.run(
                [sys.executable, str(VALIDATOR), '--manifest', str(output / 'validation-manifest.json'),
                 '--pack-dir', str(output), '--json'],
                text=True, capture_output=True, check=False)
            self.assertEqual(validator.returncode, 0, validator.stdout + validator.stderr)
            self.assertTrue(json.loads(validator.stdout)['valid'])

            with sqlite3.connect(f'file:{output / "routes.sqlite"}?mode=ro', uri=True) as db:
                self.assertEqual(db.execute('PRAGMA user_version').fetchone()[0], 2)
                index_names = {row[0] for row in db.execute(
                    "SELECT name FROM sqlite_master WHERE type='index' AND name NOT LIKE 'sqlite_autoindex%'")}
                self.assertEqual(index_names, {
                    'routes_normalized_name', 'routes_trip_type', 'routes_distance', 'routes_gain',
                    'routes_difficulty', 'routes_area', 'routes_bounds',
                })
                meta = dict(db.execute('SELECT key,value FROM meta'))
                with sqlite3.connect(f'file:{ROOT / "TrailMap/TahoeDevelopment/routes.sqlite"}?mode=ro', uri=True) as golden_db:
                    golden_meta_keys = {row[0] for row in golden_db.execute('SELECT key FROM meta')}
                self.assertEqual(set(meta), golden_meta_keys)
                self.assertEqual(meta['schemaVersion'], '2')
                self.assertEqual(meta['regionID'], 'synthetic-tahoe')
                self.assertEqual(meta['catalogRevision'], 'synthetic-routes-1')
                self.assertEqual(meta['compatibleMapRevision'], 'coverage-revision')
                self.assertEqual(json.loads(meta['dependenciesJson']), artifact['dependencies'])
                rows = list(db.execute(
                    'SELECT id,status,trip_type,start_name,end_name,start_lon,start_lat,end_lon,end_lat,'
                    'west,south,east,north,route_revision FROM routes'))
                self.assertEqual(len(rows), 1)
                row = rows[0]
                self.assertEqual(row[0], 'east-traverse')
                self.assertEqual(row[1], 'published')
                self.assertEqual(row[2], 'point-to-point')
                self.assertEqual((row[3], row[4]), ('A', 'B'))
                self.assertNotEqual((row[5], row[6]), (row[7], row[8]))
                self.assertLess(row[9], row[11])
                self.assertLess(row[10], row[12])
                self.assertEqual(row[13], 1)
                self.assertEqual(db.execute("SELECT COUNT(*) FROM routes WHERE id='west-traverse'").fetchone()[0], 0)
                detail = db.execute(
                    'SELECT geometry_encoding,geometry_blob,profile_encoding,profile_blob,provenance_json,warnings_json '
                    'FROM route_details WHERE route_id=?', ('east-traverse',)).fetchone()
                self.assertIsNotNone(detail)
                self.assertEqual((detail[0], detail[2]), ('zlib-json', 'zlib-json'))
                geometry = json.loads(zlib.decompress(detail[1]))
                profile = json.loads(zlib.decompress(detail[3]))
                self.assertGreaterEqual(len(geometry), 2)
                self.assertEqual(geometry[0], [-120.009, 39.0])
                self.assertEqual(geometry[-1], [-120.007, 39.001])
                self.assertEqual(profile['algorithm'], 'trailmap-median-3m-v1')
                self.assertEqual(profile['spacingMeters'], 25)
                self.assertEqual(profile['verticalDatum'], 'NAVD88')
                self.assertIsInstance(profile['samples'][0], list)
                provenance = json.loads(detail[4])
                self.assertEqual(provenance['catalogStatus'], 'approved')
                self.assertEqual(provenance['recipe']['id'], 'east-traverse')
                self.assertEqual(provenance['approval']['approver'], 'test-operator')
                self.assertIn('candidateFingerprint', provenance['approval'])
                approval = provenance['approval']
                self.assertEqual([item['code'] for item in approval['generationWarnings']],
                                 ['alignment-access-review'])
                self.assertEqual(approval['acceptedCaveats'], approval['generationWarnings'])
                self.assertEqual(approval['productionWarnings'], [])
                self.assertEqual([item['code'] for item in approval['clearedWarnings']],
                                 ['alignment-access-review'])
                warnings = json.loads(detail[5])
                self.assertEqual(warnings, [])

            assembled = assembler.inspect_routes_catalog(
                output / 'routes.sqlite', 'synthetic-tahoe', 'coverage-revision',
                pack / 'graph.sqlite', pack / 'elevation.sqlite')
            self.assertEqual(assembled['catalogRevision'], 'synthetic-routes-1')
            self.assertEqual(assembled['compatibleMapRevision'], 'coverage-revision')
            self.assertEqual(assembled['routeCount'], 1)
            self.assertIn('routingSha256', assembled['dependencies'])
            assembled_entry = assembler.artifact_entry(
                output / 'routes.sqlite', 'includedRoutes', False, 'identity', {
                    'schemaVersion': 2,
                    'regionID': 'synthetic-tahoe',
                    'catalogRevision': assembled['catalogRevision'],
                    'compatibleMapRevision': assembled['compatibleMapRevision'],
                    'dependencies': assembled['dependencies'],
                    'routeCount': assembled['routeCount'],
                })
            self.assertEqual(set(assembled_entry), set(golden_artifact))
            with self.assertRaisesRegex(ValueError, 'compatibleMapRevision'):
                assembler.inspect_routes_catalog(output / 'routes.sqlite', 'synthetic-tahoe', 'other-map-revision')
            with self.assertRaisesRegex(ValueError, 'routingSha256'):
                assembler.inspect_routes_catalog(
                    output / 'routes.sqlite', 'synthetic-tahoe', 'coverage-revision',
                    pack / 'elevation.sqlite', pack / 'elevation.sqlite')

    def test_fewer_than_50_routes_requires_documented_exception(self):
        with tempfile.TemporaryDirectory() as directory:
            pack, drafts = self.make_draft(directory)
            approvals = self.write_approvals(directory, {
                'schemaVersion': 1,
                'approver': 'test-operator',
                'approvalProcess': 'synthetic publisher smoke approval',
                'approvedAt': '2026-12-29T00:00:00Z',
                'approvedRouteIds': [approved_entry('east-traverse')],
            })
            output = Path(directory) / 'published'
            result = self.run_publisher(pack, drafts, approvals, output, include_count_exception=False)
            self.assertEqual(result.returncode, 2)
            self.assertIn('production catalogs require at least 50', result.stderr)
            self.assertFalse(output.exists())

    def test_prepare_route_approvals_fingerprints_reviewed_candidates(self):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            pack, drafts = self.make_draft(folder)
            warnings_path = folder / 'warnings.json'
            permit_warning = {'code': 'permit-required', 'message': 'A synthetic permit is required.'}
            warnings_path.write_text(json.dumps({'east-traverse': [permit_warning]}))
            approvals = folder / 'prepared-approvals.json'
            prepared = subprocess.run(
                [sys.executable, str(PREPARE_APPROVALS),
                 '--draft-output', str(drafts), '--pack', str(pack),
                 '--region-id', 'synthetic-tahoe', '--warnings', str(warnings_path),
                 '--approver', 'test-reviewer', '--approval-process', 'synthetic editorial approval',
                 '--output', str(approvals), 'east-traverse'],
                text=True, capture_output=True, check=False)
            self.assertEqual(prepared.returncode, 0, prepared.stderr)
            payload = json.loads(approvals.read_text())
            entry = payload['approvedRouteIds'][0]
            self.assertEqual(entry['id'], 'east-traverse')
            self.assertRegex(entry['candidateFingerprint'], r'^[0-9a-f]{64}$')
            self.assertEqual(entry['warnings'], [permit_warning])
            self.assertEqual(payload['approver'], 'test-reviewer')

            output = folder / 'published-prepared'
            result = self.run_publisher(pack, drafts, approvals, output)
            self.assertEqual(result.returncode, 0, result.stderr)
            with sqlite3.connect(f'file:{output / "routes.sqlite"}?mode=ro', uri=True) as db:
                detail = db.execute('SELECT warnings_json,provenance_json FROM route_details').fetchone()
            self.assertEqual(json.loads(detail[0]), [permit_warning])
            approval = json.loads(detail[1])['approval']
            self.assertEqual(approval['candidateFingerprint'], entry['candidateFingerprint'])
            self.assertEqual(approval['productionWarnings'], [permit_warning])

    def test_out_and_back_publication_preserves_roundtrip_endpoint_semantics(self):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            nodes = [[-120.009, 39.0], [-120.008, 39.0005], [-120.007, 39.001]]
            pack, drafts = self.make_draft(folder, [
                fixtures.recipe('east-roundtrip', 'out-and-back', [nodes[0], nodes[2]]),
            ])
            approvals = self.write_approvals(folder, {'approvedRouteIds': [approved_entry('east-roundtrip')]})
            output = folder / 'published-roundtrip'
            result = self.run_publisher(pack, drafts, approvals, output)
            self.assertEqual(result.returncode, 0, result.stderr)
            with sqlite3.connect(f'file:{output / "routes.sqlite"}?mode=ro', uri=True) as db:
                row = db.execute(
                    'SELECT trip_type,start_name,end_name,start_lon,start_lat,end_lon,end_lat FROM routes').fetchone()
                self.assertEqual(row[0], 'out-and-back')
                self.assertEqual(row[1], row[2])
                self.assertEqual((row[3], row[4]), (row[5], row[6]))

    def test_usable_footprint_is_independently_enforced_by_publisher(self):
        def add_footprint(pack):
            coverage_path = pack / 'coverage.json'
            coverage = json.loads(coverage_path.read_text())
            coverage['footprint'] = {
                'type': 'Polygon',
                'coordinates': [[
                    [-120.0091, 38.9999], [-120.0069, 38.9999],
                    [-120.0069, 39.0011], [-120.0091, 39.0011],
                    [-120.0091, 38.9999],
                ]],
            }
            coverage_path.write_text(json.dumps(coverage, separators=(',', ':')))

        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            pack, drafts = self.make_draft(folder, prepare_pack=add_footprint)
            approvals = self.write_approvals(folder, {'approvedRouteIds': [approved_entry('east-traverse')]})

            valid_output = folder / 'published-inside-footprint'
            result = self.run_publisher(pack, drafts, approvals, valid_output)
            self.assertEqual(result.returncode, 0, result.stderr)

            database = drafts / 'routes.sqlite'
            with sqlite3.connect(database) as db:
                geometry = json.loads(db.execute(
                    "SELECT geometry_json FROM routes WHERE id='east-traverse'").fetchone()[0])
                geometry[1][0] = -120.0065
                db.execute('UPDATE routes SET geometry_json=? WHERE id=?',
                           (json.dumps(geometry, separators=(',', ':')), 'east-traverse'))
                db.commit()
            result = self.run_publisher(pack, drafts, approvals, folder / 'published-outside-footprint')
            self.assertEqual(result.returncode, 2)
            self.assertIn('geometry-outside-usable-footprint', result.stderr)
            self.assertFalse((folder / 'published-outside-footprint').exists())

    def test_coverage_and_places_fingerprint_changes_invalidate_drafts(self):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            pack, drafts = self.make_draft(folder)
            approvals = self.write_approvals(folder, {'approvedRouteIds': [approved_entry('east-traverse')]})

            coverage_path = pack / 'coverage.json'
            original_coverage = coverage_path.read_bytes()
            coverage_path.write_bytes(original_coverage + b'\n')
            result = self.run_publisher(pack, drafts, approvals, folder / 'coverage-changed')
            self.assertEqual(result.returncode, 2)
            self.assertIn('coverage.json changed after draft generation', result.stderr)
            self.assertFalse((folder / 'coverage-changed').exists())
            coverage_path.write_bytes(original_coverage)

            with sqlite3.connect(pack / 'places.sqlite') as db:
                db.execute('INSERT INTO places(name,normalized,lon,lat) VALUES(?,?,?,?)',
                           ('New Search Place', 'new search place', -120.008, 39.0005))
                db.commit()
            result = self.run_publisher(pack, drafts, approvals, folder / 'places-changed')
            self.assertEqual(result.returncode, 2)
            self.assertIn('places.sqlite changed after draft generation', result.stderr)
            self.assertFalse((folder / 'places-changed').exists())

    def test_approval_warnings_control_production_caveats(self):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            nodes = [[-120.009, 39.0], [-120.008, 39.0005], [-120.007, 39.001]]
            route = fixtures.recipe('reference-caveat', 'point-to-point', [nodes[0], nodes[2]], include_distance=True)
            pack, drafts = self.make_draft(folder, [route])
            with sqlite3.connect(f'file:{drafts / "routes.sqlite"}?mode=ro', uri=True) as db:
                draft_warnings = json.loads(db.execute('SELECT warnings_json FROM routes').fetchone()[0])
            self.assertEqual({item['code'] for item in draft_warnings},
                             {'alignment-access-review', 'reference-distance'})
            reference_warning = next(item for item in draft_warnings if item['code'] == 'reference-distance')

            bare = self.write_approvals(folder, {'approvedRouteIds': ['reference-caveat']})
            bare_output = folder / 'published-bare'
            result = self.run_publisher(pack, drafts, bare, bare_output)
            self.assertEqual(result.returncode, 0, result.stderr)
            with sqlite3.connect(f'file:{bare_output / "routes.sqlite"}?mode=ro', uri=True) as db:
                detail = db.execute('SELECT warnings_json,provenance_json FROM route_details').fetchone()
            self.assertEqual(json.loads(detail[0]), [])
            approval = json.loads(detail[1])['approval']
            self.assertEqual([item['code'] for item in approval['generationWarnings']],
                             ['alignment-access-review', 'reference-distance'])
            self.assertEqual(approval['acceptedCaveats'], approval['generationWarnings'])
            self.assertEqual(approval['productionWarnings'], [])
            self.assertEqual([item['code'] for item in approval['clearedWarnings']], ['alignment-access-review'])
            self.assertEqual([item['code'] for item in approval['notCarriedForwardWarnings']], ['reference-distance'])

            internal = self.write_approvals(folder, {'approvedRouteIds': [{
                'id': 'reference-caveat',
                'warnings': [{'code': 'alignment-access-review', 'message': 'internal only'}],
            }]})
            result = self.run_publisher(pack, drafts, internal, folder / 'internal-warning')
            self.assertEqual(result.returncode, 2)
            self.assertIn('internal editorial review warnings cannot ship', result.stderr)
            self.assertFalse((folder / 'internal-warning').exists())

            invalid = self.write_approvals(folder, {'approvedRouteIds': [{
                'id': 'reference-caveat',
                'warnings': [{'message': 'missing stable code'}],
            }]})
            result = self.run_publisher(pack, drafts, invalid, folder / 'invalid-warning')
            self.assertEqual(result.returncode, 2)
            self.assertIn('object requires a stable code', result.stderr)

            mixed = self.write_approvals(folder, {'approvedRouteIds': [{
                'id': 'reference-caveat',
                'warnings': [reference_warning, 'permit-required'],
            }]})
            result = self.run_publisher(pack, drafts, mixed, folder / 'mixed-warning')
            self.assertEqual(result.returncode, 2)
            self.assertIn('must not mix code strings and warning objects', result.stderr)

            seasonal = {
                'code': 'seasonal-closure',
                'message': 'Access road is typically closed during winter snow conditions.',
                'evidence': 'synthetic reviewer evidence',
            }
            permit = {'code': 'permit-required', 'message': 'A synthetic wilderness permit is required.'}
            carried = self.write_approvals(folder, {'approvedRouteIds': [
                approved_entry('reference-caveat', warnings=[reference_warning, seasonal, permit]),
            ]})
            output = folder / 'published-caveats'
            result = self.run_publisher(pack, drafts, carried, output)
            self.assertEqual(result.returncode, 0, result.stderr)
            with sqlite3.connect(f'file:{output / "routes.sqlite"}?mode=ro', uri=True) as db:
                detail = db.execute('SELECT warnings_json,provenance_json FROM route_details').fetchone()
            production_warnings = json.loads(detail[0])
            self.assertEqual([item['code'] for item in production_warnings],
                             ['reference-distance', 'seasonal-closure', 'permit-required'])
            approval = json.loads(detail[1])['approval']
            self.assertEqual(approval['productionWarnings'], production_warnings)
            self.assertEqual([item['code'] for item in approval['carriedForwardWarnings']], ['reference-distance'])
            self.assertEqual(approval['notCarriedForwardWarnings'], [])
            self.assertEqual([item['code'] for item in approval['clearedWarnings']], ['alignment-access-review'])

    def test_unknown_id_and_fingerprint_mismatch_are_fatal_and_leave_no_output(self):
        with tempfile.TemporaryDirectory() as directory:
            pack, drafts = self.make_draft(directory)
            unknown = self.write_approvals(directory, {'approvedRouteIds': ['missing-route']})
            output = Path(directory) / 'published-unknown'
            result = self.run_publisher(pack, drafts, unknown, output)
            self.assertEqual(result.returncode, 2)
            self.assertIn('missing from draft candidates', result.stderr)
            self.assertFalse(output.exists())

            mismatched = self.write_approvals(directory, {
                'schemaVersion': 1,
                'routes': [{**approved_entry('east-traverse'), 'candidateFingerprint': '0' * 64}],
            })
            output = Path(directory) / 'published-mismatch'
            result = self.run_publisher(pack, drafts, mismatched, output)
            self.assertEqual(result.returncode, 2)
            self.assertIn('does not match candidate', result.stderr)
            self.assertFalse(output.exists())

    def test_existing_output_and_output_inside_pack_are_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            pack, drafts = self.make_draft(directory)
            approvals = self.write_approvals(directory, {'approvedRouteIds': [approved_entry('east-traverse')]})
            output = Path(directory) / 'published'
            output.mkdir()
            result = self.run_publisher(pack, drafts, approvals, output)
            self.assertEqual(result.returncode, 2)
            self.assertIn('already exists', result.stderr)

            nested = pack / 'published'
            result = self.run_publisher(pack, drafts, approvals, nested)
            self.assertEqual(result.returncode, 2)
            self.assertIn('inside the source pack', result.stderr)
            self.assertFalse(nested.exists())


if __name__ == '__main__':
    unittest.main()
