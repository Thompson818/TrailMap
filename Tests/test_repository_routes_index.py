"""Focused producer/validator contract tests for repository routes-index schema v2."""
from __future__ import annotations

import gzip
import hashlib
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
BUILD_SCRIPT = ROOT / 'scripts/build-repository-routes-index.py'
VALIDATE_SCRIPT = ROOT / 'scripts/validate-repository-routes-index.py'
FIXTURE_DIR = ROOT / 'TestFixtures/repository-routes-index'
CATALOG = FIXTURE_DIR / 'catalog.json'
PACK_METADATA = FIXTURE_DIR / 'pack-metadata.json'
SHAPE_FIXTURE = ROOT / 'build/route-search-fixtures/routes-index-v2.fixture.json'
DECOMPRESSED_CAP = 8 * 1024 * 1024
COMPRESSED_CAP = 2 * 1024 * 1024


def write_json(path: Path, value):
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')


def load_shape_fixture():
    return json.loads(SHAPE_FIXTURE.read_text(encoding='utf-8'))


class RepositoryRoutesIndexTest(unittest.TestCase):
    def run_cli(self, script: Path, *arguments):
        return subprocess.run(
            [sys.executable, str(script)] + [str(argument) for argument in arguments],
            text=True,
            capture_output=True,
        )

    def json_report(self, result):
        try:
            return json.loads(result.stdout)
        except json.JSONDecodeError as error:
            self.fail(
                f'CLI did not print a JSON report: {error}\n'
                f'stdout={result.stdout}\nstderr={result.stderr}'
            )

    def build_fixture(self, directory: Path, stem='routes-index', *, catalog=CATALOG,
                      extra_inputs=None, expect_failure=False):
        output_json = directory / f'{stem}.json'
        output_gzip = directory / f'{stem}.json.gz'
        descriptor = directory / f'{stem}.descriptor.json'
        inputs = extra_inputs if extra_inputs is not None else ['--pack-metadata', PACK_METADATA]
        result = self.run_cli(
            BUILD_SCRIPT,
            '--catalog', catalog,
            *inputs,
            '--index-revision', 'fixture-index-1',
            '--generated-at', '2026-12-31T00:00:00Z',
            '--output-json', output_json,
            '--output-gzip', output_gzip,
            '--descriptor-output', descriptor,
            '--json',
        )
        report = self.json_report(result)
        if not expect_failure:
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result, report, output_json, output_gzip, descriptor

    def validate_production(self, artifact: Path, *, descriptor=None, metadata=PACK_METADATA,
                            catalog=CATALOG, require=True):
        arguments = [
            artifact,
            '--catalog', catalog,
            '--json',
        ]
        if descriptor is not None:
            arguments += ['--descriptor', descriptor]
        if metadata is not None:
            arguments += ['--pack-metadata', metadata]
        if require:
            arguments += ['--require-descriptor']
        return self.run_cli(VALIDATE_SCRIPT, *arguments)

    def test_fixture_build_is_deterministic_gzip_canonical_and_validates(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            first = self.build_fixture(directory, 'first')
            second = self.build_fixture(directory, 'second')
            first_result, first_report, first_json, first_gzip, first_descriptor = first
            second_result, second_report, second_json, second_gzip, _ = second
            self.assertEqual(first_result.returncode, 0)
            self.assertEqual(second_result.returncode, 0)

            self.assertEqual(first_json.read_bytes(), second_json.read_bytes())
            self.assertEqual(first_gzip.read_bytes(), second_gzip.read_bytes())
            compressed = first_gzip.read_bytes()
            canonical = first_json.read_bytes()
            self.assertTrue(canonical.endswith(b'\n'))
            self.assertNotIn(b'\n ', canonical)
            self.assertEqual(compressed[:3], b'\x1f\x8b\x08')
            self.assertEqual(compressed[3], 0, 'gzip header must not store a filename or extra fields')
            self.assertEqual(compressed[4:8], b'\x00\x00\x00\x00', 'gzip mtime must be zero')

            expected_digest = hashlib.sha256(compressed).hexdigest()
            self.assertEqual(first_report['sha256'], expected_digest)
            self.assertEqual(second_report['sha256'], expected_digest)
            self.assertTrue(first_report['deterministicRebuild'])
            self.assertEqual(first_report['deterministicRebuildSha256'], expected_digest)
            self.assertEqual(first_report['packCount'], 2)
            self.assertEqual(first_report['routeCount'], 3)
            self.assertEqual(first_report['unindexedRegionIDs'], ['fixture-ultralight'])

            descriptor = json.loads(first_descriptor.read_text(encoding='utf-8'))
            self.assertEqual(descriptor, {
                'schemaVersion': 2,
                'encoding': 'gzip',
                'bytes': len(compressed),
                'sha256': expected_digest,
            })
            self.assertNotIn('url', descriptor, 'upload-specific URL must be added only at publication time')

            document = json.loads(canonical.decode('utf-8'))
            self.assertEqual([pack['regionID'] for pack in document['packs']],
                             ['fixture-alpine', 'fixture-desert'])
            forbidden = {'geometry', 'geometryBlob', 'profile', 'profileBlob', 'provenance', 'user', 'custom'}
            for pack in document['packs']:
                self.assertTrue(forbidden.isdisjoint(pack))
                for route in pack['routes']:
                    self.assertTrue(forbidden.isdisjoint(route))

            validate_result = self.validate_production(first_gzip, descriptor=first_descriptor)
            validate_report = self.json_report(validate_result)
            self.assertEqual(validate_result.returncode, 0, validate_result.stdout + validate_result.stderr)
            self.assertTrue(validate_report['valid'])
            self.assertTrue(validate_report['canonicalWireFormat'])
            self.assertTrue(validate_report['gzipReproducibleHeader'])
            self.assertEqual(validate_report['descriptorStatus'], 'matched')
            self.assertEqual(validate_report['sqliteInputsVerified'], 2)
            self.assertEqual(validate_report['sha256'], expected_digest)

            catalog_with_descriptor = json.loads(CATALOG.read_text(encoding='utf-8'))
            catalog_with_descriptor['routesIndex'] = dict(descriptor)
            catalog_with_descriptor['routesIndex']['url'] = 'https://example.test/routes-index.json.gz'
            embedded_catalog = directory / 'catalog-with-routes-index.json'
            write_json(embedded_catalog, catalog_with_descriptor)
            embedded_result = self.validate_production(
                first_gzip, descriptor=None, catalog=embedded_catalog)
            embedded_report = self.json_report(embedded_result)
            self.assertEqual(embedded_result.returncode, 0, embedded_result.stdout + embedded_result.stderr)
            self.assertTrue(embedded_report['valid'])
            self.assertEqual(embedded_report['descriptorStatus'], 'matched')

            # Building must not mutate or publish the candidate catalog.
            self.assertNotIn('routesIndex', json.loads(CATALOG.read_text(encoding='utf-8')))

    def test_shape_fixture_passes_schema_only_validation(self):
        result = self.run_cli(VALIDATE_SCRIPT, SHAPE_FIXTURE, '--schema-only', '--json')
        report = self.json_report(result)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(report['valid'])
        self.assertEqual(report['mode'], 'schema-only')
        self.assertEqual(report['inputEncoding'], 'identity')
        self.assertEqual(report['packCount'], 3)
        self.assertEqual(report['routeCount'], 3)
        self.assertIn('uncompressed JSON', '\n'.join(report['warnings']))

    def test_descriptor_digest_and_size_mismatch_are_rejected(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            _, report, _, artifact, descriptor_path = self.build_fixture(directory)
            original = json.loads(descriptor_path.read_text(encoding='utf-8'))

            bad_digest = dict(original)
            bad_digest['sha256'] = ('0' if original['sha256'][0] != '0' else '1') + original['sha256'][1:]
            bad_digest_path = directory / 'bad-digest.json'
            write_json(bad_digest_path, bad_digest)
            result = self.validate_production(artifact, descriptor=bad_digest_path)
            validation = self.json_report(result)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('compressed-digest mismatch', '\n'.join(validation['errors']))

            bad_size = dict(original)
            bad_size['bytes'] = original['bytes'] + 1
            bad_size_path = directory / 'bad-size.json'
            write_json(bad_size_path, bad_size)
            result = self.validate_production(artifact, descriptor=bad_size_path)
            validation = self.json_report(result)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('compressed-size mismatch', '\n'.join(validation['errors']))

    def write_schema_document(self, directory: Path, name: str, document) -> Path:
        path = directory / name
        write_json(path, document)
        return path

    def validate_schema_only(self, path: Path):
        return self.run_cli(VALIDATE_SCRIPT, path, '--schema-only', '--json')

    def test_validator_rejects_duplicate_route_ids_within_one_pack(self):
        document = load_shape_fixture()
        alpine_routes = document['packs'][0]['routes']
        alpine_routes[1]['id'] = alpine_routes[0]['id']
        with tempfile.TemporaryDirectory() as temporary:
            path = self.write_schema_document(Path(temporary), 'duplicate.json', document)
            result = self.validate_schema_only(path)
            report = self.json_report(result)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('duplicate route id', '\n'.join(report['errors']))

    def test_validator_rejects_nonempty_ultralight_section(self):
        document = load_shape_fixture()
        route = dict(document['packs'][0]['routes'][0])
        ultralight = document['packs'][2]
        ultralight['routes'] = [route]
        ultralight['routeCatalogRevision'] = 'fixture-ultralight-routes-1'
        ultralight['routeCatalogSha256'] = '0' * 64
        with tempfile.TemporaryDirectory() as temporary:
            path = self.write_schema_document(Path(temporary), 'ultralight.json', document)
            result = self.validate_schema_only(path)
            report = self.json_report(result)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('ultralight pack sections must be empty', '\n'.join(report['errors']))

    def test_validator_rejects_missing_conditional_pairs_and_route_catalog_pair(self):
        document = load_shape_fixture()
        route = document['packs'][0]['routes'][0]
        del route['difficultySource']
        document['packs'][1]['routeCatalogSha256'] = None
        with tempfile.TemporaryDirectory() as temporary:
            path = self.write_schema_document(Path(temporary), 'pairs.json', document)
            result = self.validate_schema_only(path)
            report = self.json_report(result)
            errors = '\n'.join(report['errors'])
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('difficulty and difficultySource', errors)
            self.assertIn('routeCatalogRevision and routeCatalogSha256', errors)

    def test_validator_rejects_overflowed_nonfinite_json_numbers(self):
        document = load_shape_fixture()
        raw = json.dumps(document, ensure_ascii=False)
        raw = raw.replace('{', '{"x-overflow":1e999,', 1)
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / 'overflow.json'
            path.write_text(raw + '\n', encoding='utf-8')
            result = self.validate_schema_only(path)
            report = self.json_report(result)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('NaN and infinity', '\n'.join(report['errors']))

    def test_builder_rejects_mismatched_catalog_revision_without_output(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            catalog = json.loads(CATALOG.read_text(encoding='utf-8'))
            catalog['packs'][0]['revision'] = 'fixture-alpine-map-other'
            mismatched_catalog = directory / 'catalog.json'
            write_json(mismatched_catalog, catalog)
            result, report, output_json, output_gzip, descriptor = self.build_fixture(
                directory, catalog=mismatched_catalog, expect_failure=True)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('compatibleMapRevision', '\n'.join(report['errors']))
            self.assertFalse(output_json.exists())
            self.assertFalse(output_gzip.exists())
            self.assertFalse(descriptor.exists())

    def test_builder_rejects_nonempty_ultralight_sqlite_input(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            database = directory / 'ultralight-routes.sqlite'
            shutil.copy(FIXTURE_DIR / 'fixture-alpine-routes.sqlite', database)
            with closing(sqlite3.connect(database)) as connection:
                connection.execute(
                    'UPDATE meta SET value=? WHERE key=?',
                    ('fixture-ultralight', 'regionID'),
                )
                connection.execute(
                    'UPDATE meta SET value=? WHERE key=?',
                    ('fixture-ultralight-map-1', 'compatibleMapRevision'),
                )
                connection.commit()
            result, report, output_json, output_gzip, _ = self.build_fixture(
                directory,
                extra_inputs=['--pack', f'fixture-ultralight={database}'],
                expect_failure=True,
            )
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('ultralight pack sections must be empty', '\n'.join(report['errors']))
            self.assertFalse(output_json.exists())
            self.assertFalse(output_gzip.exists())

    def test_gzip_bomb_is_capped_before_json_parsing(self):
        with tempfile.TemporaryDirectory() as temporary:
            bomb = Path(temporary) / 'bomb.json.gz'
            bomb.write_bytes(gzip.compress(b' ' * (DECOMPRESSED_CAP * 2), compresslevel=9, mtime=0))
            result = self.validate_schema_only(bomb)
            report = self.json_report(result)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            errors = '\n'.join(report['errors'])
            self.assertIn('decompressed JSON exceeds', errors)
            self.assertIn('possible gzip bomb', errors)

    def test_compressed_cap_and_trailing_gzip_data_are_rejected(self):
        document = load_shape_fixture()
        raw = (json.dumps(document, ensure_ascii=False, sort_keys=True, separators=(',', ':')) + '\n').encode('utf-8')
        valid_gzip = gzip.compress(raw, compresslevel=9, mtime=0)
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            trailing = directory / 'trailing.json.gz'
            trailing.write_bytes(valid_gzip + b'trailing-garbage')
            result = self.validate_schema_only(trailing)
            report = self.json_report(result)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('trailing garbage or multi-member', '\n'.join(report['errors']))

            oversized = directory / 'oversized.json.gz'
            oversized.write_bytes(valid_gzip + b'0' * (COMPRESSED_CAP + 1))
            result = self.validate_schema_only(oversized)
            report = self.json_report(result)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('compressed byte count', '\n'.join(report['errors']))
            self.assertIn('exceeds', '\n'.join(report['errors']))


if __name__ == '__main__':
    unittest.main()
