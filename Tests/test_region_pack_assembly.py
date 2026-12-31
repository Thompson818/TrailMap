"""Focused contract tests for the region-generic standard-pack machinery."""
import hashlib
import io
import json
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from contextlib import closing, redirect_stderr
from pathlib import Path
from unittest import mock

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
PIPELINE = ROOT / 'data-pipeline'
sys.path.insert(0, str(PIPELINE))

import assemble_region_pack  # noqa: E402
import build_glacier_elevation  # noqa: E402
import build_glacier_graph  # noqa: E402

FIXTURE = PIPELINE / 'test-fixtures' / 'synthetic-pack'
ASSEMBLER = PIPELINE / 'assemble_region_pack.py'
VALIDATOR = ROOT / 'scripts' / 'validate-route-catalog.py'
REVISION = 'synthetic-map-1'
GENERATED = '2026-01-01T00:00:00Z'


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def compact_json(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(',', ':'), allow_nan=False)


def copy_fixture(directory):
    destination = Path(directory) / 'fixture'
    shutil.copytree(FIXTURE, destination)
    return destination


def run_assembler(fixture_dir, output, *extra_args):
    command = [
        sys.executable, str(ASSEMBLER),
        '--config', str(Path(fixture_dir) / 'assembly-config.json'),
        '--output', str(output),
        '--revision', REVISION,
        '--generation-date', GENERATED,
        *extra_args,
    ]
    return subprocess.run(command, text=True, capture_output=True)


def make_schema_v2_routes_fixture(path, fixture_dir):
    """Create one small but contract-valid schema-v2 route database."""
    dependencies = {
        'routingRevision': 'synthetic-routing-1',
        'routingSha256': sha256(Path(fixture_dir) / 'graph.sqlite'),
        'elevationSourceRevision': 'synthetic-elevation-1',
        'elevationSha256': sha256(Path(fixture_dir) / 'elevation.sqlite'),
        # publish_schema_v2 keeps this legacy role key when the elevation grid
        # artifact uses the role id "terrain"; the explicit *Sha256 key above
        # remains the canonical fingerprint.
        'terrain': sha256(Path(fixture_dir) / 'elevation.sqlite'),
        'cartography': sha256(Path(fixture_dir) / 'cartography-synthetic-test-region.json'),
        'profileAlgorithm': 'trailmap-median-3m-v1',
        'profileSpacingMeters': 25,
        'verticalDatum': 'NAVD88',
    }
    geometry = [[-122.005, 37.992], [-122.0, 38.0], [-121.995, 37.996]]
    profile = {
        'distanceMeters': 100.0,
        'gainMeters': 10.0,
        'lossMeters': 0.0,
        'sampleCount': 2,
        'missingSamples': 0,
        'samples': [
            {'distanceMeters': 0.0, 'elevationMeters': 100.0, 'coordinates': geometry[0]},
            {'distanceMeters': 100.0, 'elevationMeters': 110.0, 'coordinates': geometry[-1]},
        ],
    }
    meta = {
        'schemaVersion': '2',
        'regionID': 'synthetic-test-region',
        'catalogRevision': 'synthetic-routes-1',
        'compatibleMapRevision': REVISION,
        'generatedAt': GENERATED,
        'producer': 'Tests/test_region_pack_assembly.py',
        'license': 'test-only',
        'attribution': 'Synthetic fixture data',
        'profileAlgorithm': 'trailmap-median-3m-v1',
        'profileSpacingMeters': '25',
        'verticalDatum': 'NAVD88',
        'dependenciesJson': compact_json(dependencies),
    }
    with closing(sqlite3.connect(path)) as db:
        db.execute('PRAGMA user_version=2')
        db.executescript('''
            CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
            CREATE TABLE routes(
              id TEXT PRIMARY KEY,
              name TEXT NOT NULL,
              normalized_name TEXT NOT NULL,
              trip_type TEXT NOT NULL CHECK (trip_type IN ('out-and-back','loop','point-to-point')),
              status TEXT NOT NULL CHECK (status = 'published'),
              distance_m REAL NOT NULL CHECK (distance_m >= 0),
              gain_m REAL NOT NULL CHECK (gain_m >= 0),
              loss_m REAL CHECK (loss_m >= 0),
              difficulty TEXT NULL,
              difficulty_source TEXT NULL,
              area TEXT NULL,
              area_source TEXT NULL,
              west REAL NOT NULL,
              south REAL NOT NULL,
              east REAL NOT NULL,
              north REAL NOT NULL,
              start_name TEXT NULL,
              end_name TEXT NULL,
              start_lon REAL NULL,
              start_lat REAL NULL,
              end_lon REAL NULL,
              end_lat REAL NULL,
              route_revision INTEGER NOT NULL CHECK (route_revision > 0),
              updated_at TEXT NOT NULL
            );
            CREATE TABLE route_details(
              route_id TEXT PRIMARY KEY REFERENCES routes(id) ON DELETE CASCADE,
              geometry_encoding TEXT NOT NULL CHECK (geometry_encoding IN ('zlib-json','identity-json')),
              geometry_blob BLOB NOT NULL,
              profile_encoding TEXT NOT NULL CHECK (profile_encoding IN ('zlib-json','identity-json')),
              profile_blob BLOB NOT NULL,
              provenance_json TEXT NOT NULL,
              warnings_json TEXT NOT NULL
            );
            CREATE INDEX routes_normalized_name ON routes(normalized_name);
            CREATE INDEX routes_trip_type ON routes(trip_type);
            CREATE INDEX routes_distance ON routes(distance_m);
            CREATE INDEX routes_gain ON routes(gain_m);
            CREATE INDEX routes_difficulty ON routes(difficulty) WHERE difficulty IS NOT NULL;
            CREATE INDEX routes_area ON routes(area) WHERE area IS NOT NULL;
            CREATE INDEX routes_bounds ON routes(west, south, east, north);
        ''')
        db.executemany('INSERT INTO meta VALUES(?,?)', sorted(meta.items()))
        west = min(point[0] for point in geometry)
        east = max(point[0] for point in geometry)
        south = min(point[1] for point in geometry)
        north = max(point[1] for point in geometry)
        db.execute('INSERT INTO routes VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)', (
            'synthetic-traverse', 'Synthetic Traverse', 'synthetic traverse', 'point-to-point',
            'published', 100.0, 10.0, 0.0, None, None, None, None,
            west, south, east, north, 'Synthetic Start', 'Synthetic End',
            geometry[0][0], geometry[0][1], geometry[-1][0], geometry[-1][1], 1, GENERATED,
        ))
        db.execute('INSERT INTO route_details VALUES(?,?,?,?,?,?,?)', (
            'synthetic-traverse', 'identity-json', compact_json(geometry).encode('utf-8'),
            'identity-json', compact_json(profile).encode('utf-8'), '{}', '[]',
        ))
        db.commit()
    return dependencies


class RegionPackAssemblyTests(unittest.TestCase):
    def test_manifest_assembly_contract(self):
        with tempfile.TemporaryDirectory() as directory:
            fixture_dir = copy_fixture(directory)
            output = Path(directory) / 'pack'
            result = run_assembler(fixture_dir, output)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            report = json.loads(result.stdout)
            self.assertEqual(report['regionID'], 'synthetic-test-region')
            self.assertEqual(report['revision'], REVISION)
            self.assertFalse(report['includedRoutes'])

            expected_files = {
                'base.pmtiles', 'terrain.pmtiles', 'contours.pmtiles', 'graph.sqlite',
                'places.sqlite', 'elevation.sqlite', 'cartography-synthetic-test-region.json',
                'coverage.json', 'icon.png', 'manifest.json',
            }
            self.assertEqual({path.name for path in output.iterdir()}, expected_files)

            manifest = json.loads((output / 'manifest.json').read_text(encoding='utf-8'))
            self.assertEqual(manifest['schemaVersion'], 1)
            self.assertEqual(manifest['regionID'], 'synthetic-test-region')
            self.assertEqual(manifest['revision'], REVISION)
            self.assertEqual(manifest['name'], 'Synthetic Test Region')
            self.assertEqual(manifest['packKind'], 'standard')
            self.assertEqual(manifest['generationDate'], GENERATED)
            self.assertEqual(manifest['coverage'], {
                'west': -122.01, 'south': 37.99, 'east': -121.99, 'north': 38.01,
            })
            self.assertEqual(manifest['rendering']['tileSchema'], 'ranked-v1')
            self.assertEqual(manifest['rendering']['relief'], 'balanced')
            self.assertTrue(manifest['capabilities']['routing'])
            self.assertTrue(manifest['capabilities']['elevationProfile'])
            self.assertFalse(manifest['capabilities']['includedRoutes'])
            self.assertEqual(len(manifest['sources']), 2)
            self.assertEqual(manifest['footprint']['type'], 'MultiPolygon')

            coverage = json.loads((output / 'coverage.json').read_text(encoding='utf-8'))
            self.assertEqual(coverage['regionID'], manifest['regionID'])
            self.assertEqual(coverage['revision'], REVISION)
            self.assertEqual(coverage['bounds'], [-122.01, 37.99, -121.99, 38.01])
            self.assertEqual(coverage['cellDegrees'], 0.001)
            self.assertEqual(coverage['footprint'], manifest['footprint'])
            self.assertIn('coverage', coverage['components'])
            self.assertIn('icon', coverage['components'])
            self.assertTrue(coverage['coverageContract']['clientMaskRequired'])

            with Image.open(output / 'icon.png') as icon:
                self.assertEqual(icon.size, (128, 128))
                self.assertEqual(icon.mode, 'RGBA')

    def test_artifact_standard_names_exact_bytes_checksums_and_replace_guard(self):
        with tempfile.TemporaryDirectory() as directory:
            fixture_dir = copy_fixture(directory)
            output = Path(directory) / 'pack'
            result = run_assembler(fixture_dir, output)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            manifest = json.loads((output / 'manifest.json').read_text(encoding='utf-8'))
            artifacts = {artifact['id']: artifact for artifact in manifest['artifacts']}
            expected_names = {
                'baseTiles': 'base.pmtiles',
                'terrainTiles': 'terrain.pmtiles',
                'contours': 'contours.pmtiles',
                'routingGraph': 'graph.sqlite',
                'places': 'places.sqlite',
                'terrain': 'elevation.sqlite',
                'cartography': 'cartography-synthetic-test-region.json',
                'coverage': 'coverage.json',
                'icon': 'icon.png',
            }
            self.assertEqual({role: artifact['filename'] for role, artifact in artifacts.items()}, expected_names)
            for role, artifact in artifacts.items():
                payload = (output / artifact['filename']).read_bytes()
                self.assertEqual(artifact['bytes'], len(payload), role)
                self.assertEqual(artifact['downloadBytes'], len(payload), role)
                self.assertEqual(artifact['installedBytes'], len(payload), role)
                self.assertEqual(artifact['sha256'], hashlib.sha256(payload).hexdigest(), role)
            self.assertTrue(artifacts['baseTiles']['required'])
            self.assertTrue(artifacts['terrain']['required'])
            self.assertFalse(artifacts['terrainTiles']['required'])
            self.assertEqual((artifacts['baseTiles']['minZoom'], artifacts['baseTiles']['maxZoom']), (6, 15))
            self.assertEqual(artifacts['routingGraph']['coverage'], [-122.01, 37.99, -121.99, 38.01])
            self.assertEqual(artifacts['terrain']['coverage'], [-122.01, 37.99, -121.99, 38.01])

            repeat = run_assembler(fixture_dir, output)
            self.assertEqual(repeat.returncode, 2)
            self.assertIn('output already exists', repeat.stderr)
            replaced = run_assembler(fixture_dir, output, '--replace')
            self.assertEqual(replaced.returncode, 0, replaced.stdout + replaced.stderr)

    def test_included_routes_metadata_matches_schema_v2_contract_and_validator(self):
        with tempfile.TemporaryDirectory() as directory:
            fixture_dir = copy_fixture(directory)
            dependencies = make_schema_v2_routes_fixture(fixture_dir / 'routes.sqlite', fixture_dir)
            config_path = fixture_dir / 'assembly-config.json'
            config = json.loads(config_path.read_text(encoding='utf-8'))
            config['artifacts'].append({'id': 'includedRoutes', 'source': 'routes.sqlite'})
            config['capabilities']['includedRoutes'] = True
            config_path.write_text(json.dumps(config, indent=2) + '\n', encoding='utf-8')

            output = Path(directory) / 'pack'
            result = run_assembler(fixture_dir, output)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            manifest = json.loads((output / 'manifest.json').read_text(encoding='utf-8'))
            artifact = next(item for item in manifest['artifacts'] if item['id'] == 'includedRoutes')
            payload = (output / 'routes.sqlite').read_bytes()
            self.assertEqual(artifact['filename'], 'routes.sqlite')
            self.assertEqual(artifact['encoding'], 'identity')
            self.assertFalse(artifact['required'])
            self.assertEqual(artifact['schemaVersion'], 2)
            self.assertEqual(artifact['regionID'], manifest['regionID'])
            self.assertEqual(artifact['catalogRevision'], 'synthetic-routes-1')
            self.assertEqual(artifact['compatibleMapRevision'], REVISION)
            self.assertEqual(artifact['routeCount'], 1)
            self.assertEqual(artifact['bytes'], len(payload))
            self.assertEqual(artifact['sha256'], hashlib.sha256(payload).hexdigest())
            self.assertEqual(artifact['dependencies'], dependencies)
            artifacts = {item['id']: item for item in manifest['artifacts']}
            artifact_order = [item['id'] for item in manifest['artifacts']]
            self.assertLess(artifact_order.index('terrain'), artifact_order.index('terrainTiles'))
            self.assertEqual(artifact['dependencies']['routingSha256'], artifacts['routingGraph']['sha256'])
            self.assertEqual(artifact['dependencies']['elevationSha256'], artifacts['terrain']['sha256'])
            self.assertEqual(artifact['dependencies']['cartography'], artifacts['cartography']['sha256'])

            validation = subprocess.run(
                [sys.executable, str(VALIDATOR), '--manifest', str(output / 'manifest.json'),
                 '--pack-dir', str(output), '--json'],
                text=True, capture_output=True)
            self.assertEqual(validation.returncode, 0, validation.stdout + validation.stderr)
            validation_report = json.loads(validation.stdout)
            self.assertTrue(validation_report['valid'])
            self.assertEqual(validation_report['rows'], 1)
            self.assertEqual(validation_report['sha256'], artifact['sha256'])


class GlacierGraphMultiLineTests(unittest.TestCase):
    def test_multilinestring_parts_are_routed_without_bridging_gaps(self):
        with tempfile.TemporaryDirectory() as directory:
            work = Path(directory)
            feature = {
                'type': 'Feature',
                'properties': {'highway': 'path'},
                'geometry': {
                    'type': 'MultiLineString',
                    'coordinates': [
                        [[-122.0, 38.0], [-122.001, 38.0]],
                        [[-122.01, 38.0], [-122.011, 38.0]],
                    ],
                },
            }
            (work / 'transportation.geojsonl').write_text(json.dumps(feature) + '\n', encoding='utf-8')
            node_coords, directed, stats = build_glacier_graph.build_graph(
                work, (-122.02, 37.99, -121.99, 38.01))
            self.assertEqual(stats['ways'], 1)
            self.assertEqual(stats['multiLineParts'], 1)
            self.assertEqual(len(node_coords), 4)
            # Two independent segments, each bidirectional.  A naive concatenation
            # would add two more directed edges across the deliberate gap.
            self.assertEqual(len(directed), 4)

    def test_multilinestring_place_geometry_gets_representative_point(self):
        with tempfile.TemporaryDirectory() as directory:
            work = Path(directory)
            output = Path(directory) / 'places.sqlite'
            feature = {
                'type': 'Feature',
                'properties': {'name': 'Split Trail', 'highway': 'path'},
                'geometry': {
                    'type': 'MultiLineString',
                    'coordinates': [
                        [[-122.0, 38.0], [-122.001, 38.0]],
                        [[-122.01, 38.0], [-122.011, 38.0], [-122.012, 38.0]],
                    ],
                },
            }
            (work / 'transportation.geojsonl').write_text(json.dumps(feature) + '\n', encoding='utf-8')
            stats = build_glacier_graph.write_places_sqlite(
                work, output, (-122.02, 37.99, -121.99, 38.01))
            self.assertEqual(stats['places'], 1)
            with closing(sqlite3.connect(output)) as db:
                row = db.execute('SELECT name,lon,lat FROM places').fetchone()
            self.assertEqual(row[0], 'Split Trail')
            self.assertTrue(-122.02 <= row[1] <= -121.99)
            self.assertTrue(37.99 <= row[2] <= 38.01)


class ElevationCLIParameterizationTests(unittest.TestCase):
    def test_validation_references_load_from_external_config_shapes(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'region.json'
            payload = {
                'elevation': {
                    'validationReferences': [
                        {'name': 'Synthetic Summit', 'lon': -122.0, 'lat': 38.0, 'expectedMeters': 1234.5}
                    ]
                }
            }
            path.write_text(json.dumps(payload), encoding='utf-8')
            refs = build_glacier_elevation.load_validation_references(path)
            self.assertEqual(refs, [{'name': 'Synthetic Summit', 'lon': -122.0, 'lat': 38.0, 'expectedMeters': 1234.5}])

    def test_cli_defaults_remain_glacier_and_region_id_is_passed_to_build(self):
        with tempfile.TemporaryDirectory() as directory:
            refs_path = Path(directory) / 'refs.json'
            refs_path.write_text(json.dumps({'references': [
                {'name': 'Synthetic Summit', 'lon': -122.0, 'lat': 38.0, 'expectedMeters': 1234.5}
            ]}), encoding='utf-8')
            with mock.patch.object(build_glacier_elevation, 'build', return_value=Path('elevation.sqlite')) as build, \
                 mock.patch.object(build_glacier_elevation, 'validate') as validate:
                build_glacier_elevation.main([])
                args = build.call_args[0]
                self.assertEqual(args[1].name, 'glacier-elevation')
                self.assertEqual(build.call_args[1]['region_id'], 'glacier-national-park')
                self.assertEqual(validate.call_args[0][1], None)

                build.reset_mock()
                validate.reset_mock()
                output = Path(directory) / 'synthetic-elevation'
                build_glacier_elevation.main([
                    '--region-id', 'synthetic-test-region',
                    '--validation-references', str(refs_path),
                    '--bounds=-122.1,37.9,-121.9,38.1',
                    '--output', str(output),
                ])
                self.assertEqual(build.call_args[0][0], (-122.1, 37.9, -121.9, 38.1))
                self.assertEqual(build.call_args[0][1], output.resolve())
                self.assertEqual(build.call_args[1]['region_id'], 'synthetic-test-region')
                refs = validate.call_args[0][1]
                self.assertEqual(refs[0]['name'], 'Synthetic Summit')

    def test_non_glacier_region_requires_external_validation_or_explicit_skip(self):
        stderr = io.StringIO()
        with redirect_stderr(stderr), self.assertRaises(SystemExit) as raised:
            build_glacier_elevation.main(['--region-id', 'synthetic-test-region'])
        self.assertEqual(raised.exception.code, 2)
        self.assertIn('--validation-references is required', stderr.getvalue())


if __name__ == '__main__':
    unittest.main()
