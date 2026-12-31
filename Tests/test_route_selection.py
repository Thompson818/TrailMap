"""Contract tests for the deterministic dynamic route-selection engine.

All route approvals in these fixtures are synthetic. They exercise explicit
approval mechanics only and are not real-world trail approvals.
"""
import copy
import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'data-pipeline/route_catalog/selection.py'
PUBLISHER = ROOT / 'data-pipeline/route_catalog/publish_schema_v2.py'
FIXTURES = ROOT / 'data-pipeline/route_catalog/fixtures/selection'

spec = importlib.util.spec_from_file_location('route_selection', SCRIPT)
selection = importlib.util.module_from_spec(spec)
spec.loader.exec_module(selection)


def load_fixture(name):
    return json.loads((FIXTURES / name).read_text(encoding='utf-8'))


def rank_map(report):
    rows = report['approved'] + report['review'] + report['deferred']
    return {row['id']: row['rank'] for row in rows if row.get('rank') is not None}


def deferred_by_id(report):
    return {row['id']: row for row in report['deferred']}


def measured_pair_document(first_comparison, second_comparison):
    """Create two measured candidates differing only in use/prominence cohorts."""
    base = load_fixture('high-supply.json')['candidates'][0]

    def clone(route_id, use, prominence, comparison):
        candidate = copy.deepcopy(base)
        candidate['id'] = route_id
        candidate['name'] = route_id.replace('-', ' ').title()
        candidate['dedupeGroup'] = route_id
        candidate['coverage'] = {
            'gateway': f'{route_id}-gateway',
            'destination': f'{route_id}-destination',
            'corridor': f'{route_id}-corridor',
        }
        candidate['popularityEvidence']['normalizedUse'] = use
        candidate['popularityEvidence']['comparisonKey'] = comparison
        candidate['itineraryEvidence']['officialFeatured'] = True
        candidate['itineraryEvidence']['prominenceRank'] = prominence
        return candidate

    low = clone('a-low-use-less-prominent', 0.10, 2, first_comparison)
    high = clone('z-high-use-more-prominent', 0.90, 1, second_comparison)
    return {
        'schemaVersion': 1,
        'region': {'id': 'synthetic-comparability-region'},
        'candidates': [high, low],
    }


class RouteSelectionTest(unittest.TestCase):
    def test_yosemite_like_high_supply_and_small_park_scale_without_hidden_quota(self):
        high = selection.select_routes(load_fixture('high-supply.json'))
        small = selection.select_routes(load_fixture('small-park.json'))

        self.assertEqual(high['counts']['inputCandidates'], 8)
        self.assertEqual(high['counts']['distinctEligibleAfterDedupe'], 8)
        self.assertEqual(len(high['approved']), 7)
        self.assertEqual(len(high['review']), 1)
        self.assertEqual(high['deferred'], [])
        self.assertEqual(high['stoppingConditions'], [])
        self.assertGreater(len(high['approved']), len(small['approved']))

        self.assertEqual(len(small['approved']), 2)
        self.assertEqual(len(small['review']), 1)
        self.assertEqual(small['deferred'], [])
        self.assertEqual(small['stoppingConditions'], [])

        self.assertEqual(high['regionContext']['demandContext']['parkVisitation']['category'], 'high')
        self.assertEqual(high['regionContext']['networkSupply']['distinctCandidateSupply'], 8)
        self.assertIn('no universal cap', high['regionContext']['use'])
        self.assertTrue(high['includedCatalog'])
        self.assertTrue(small['includedCatalog'])

    def test_same_cohort_normalized_use_controls_measured_rank_order(self):
        report = selection.select_routes(load_fixture('high-supply.json'))
        ranks = rank_map(report)
        expected = [
            'sy-ridge-summit',
            'sy-waterfall-loop',
            'sy-meadow-loop',
            'sy-north-view',
            'sy-south-ridge',
            'sy-high-pass',
            'sy-lake-traverse',
            'sy-canyon-outlook',
        ]
        self.assertEqual([item[0] for item in sorted(ranks.items(), key=lambda pair: pair[1])], expected)
        self.assertEqual(report['review'][0]['id'], 'sy-lake-traverse')
        self.assertEqual(report['review'][0]['reviewPriority'], 1)

    def test_normalized_use_is_not_compared_across_incompatible_cohorts(self):
        different = selection.select_routes(measured_pair_document('cohort-a', 'cohort-b'))
        self.assertEqual(rank_map(different)['a-low-use-less-prominent'], 1)
        self.assertEqual(rank_map(different)['z-high-use-more-prominent'], 2)

        same = selection.select_routes(measured_pair_document('same-cohort', 'same-cohort'))
        self.assertEqual(rank_map(same)['z-high-use-more-prominent'], 1)
        self.assertEqual(rank_map(same)['a-low-use-less-prominent'], 2)

    def test_reverse_duplicates_use_explicit_group_and_no_geometry_inference(self):
        report = selection.select_routes(load_fixture('dedupe-access.json'))
        approved_ids = {row['id'] for row in report['approved']}
        deferred = deferred_by_id(report)

        self.assertIn('dup-ridge-counterclockwise', approved_ids)
        self.assertNotIn('dup-ridge-clockwise', approved_ids)
        self.assertEqual(deferred['dup-ridge-clockwise']['reason'], 'duplicate-explicit-dedupe-group')
        self.assertEqual(deferred['dup-ridge-clockwise']['duplicateOf'], 'dup-ridge-counterclockwise')

        # These rows intentionally share gateway/destination/corridor keys but
        # have different explicit dedupe groups.  V1 must not infer duplication
        # from sameness of itinerary shape, coverage, or hypothetical geometry.
        self.assertIn('dup-same-corridor-a', approved_ids)
        self.assertIn('dup-same-corridor-b', approved_ids)

    def test_access_closure_geometry_and_coverage_gates_happen_before_ranking(self):
        report = selection.select_routes(load_fixture('dedupe-access.json'))
        deferred = deferred_by_id(report)
        expected_reasons = {
            'ax-closed': 'access-closed',
            'ax-prohibited': 'access-prohibited',
            'ax-unknown': 'access-unknown',
            'ax-permit-unreviewed': 'access-permit-or-seasonal-review-required',
            'ax-geom-unverified': 'geometry-unverified',
            'ax-coverage-missing': 'compatible-map-coverage-missing',
        }
        for route_id, reason in expected_reasons.items():
            self.assertEqual(deferred[route_id]['reason'], reason)
            self.assertIsNone(deferred[route_id]['rank'])
        self.assertEqual(deferred['ax-closed']['decision'], 'rejected')
        self.assertEqual(deferred['ax-prohibited']['decision'], 'rejected')
        self.assertEqual(deferred['ax-unknown']['decision'], 'deferred')

        approved_ids = {row['id'] for row in report['approved']}
        self.assertIn('ax-permit-reviewed', approved_ids)
        self.assertIn('ax-seasonal-reviewed', approved_ids)
        log = {entry['routeId']: entry for entry in report['decisionLog']}
        self.assertIsNone(log['ax-closed']['rank'])
        self.assertEqual(log['ax-closed']['evidence']['access']['source'], 'synthetic access fixture')
        self.assertEqual(log['ax-closed']['evidence']['access']['period'], '2026 access review')
        self.assertEqual(log['ax-closed']['evidence']['popularity']['operatingDays'], 92)
        self.assertEqual(log['ax-closed']['evidence']['popularity']['direction'], 'both')
        self.assertIn('synthetic fixture', log['ax-closed']['evidence']['popularity']['samplingLimitations'])

    def test_missing_popularity_remains_missing_not_zero(self):
        report = selection.select_routes(load_fixture('small-park.json'))
        review_row = next(row for row in report['review'] if row['id'] == 'sp-ridge-walk')
        self.assertIsNone(review_row['normalizedUse'])
        self.assertNotEqual(review_row['normalizedUse'], 0)
        self.assertEqual(review_row['evidenceTier'], selection.TIER_LOCAL_DOCUMENTED)
        log = {entry['routeId']: entry for entry in report['decisionLog']}
        self.assertIsNone(log['sp-ridge-walk']['evidence']['popularity'])
        self.assertIsNone(log['sp-ridge-walk']['normalizedUse'])

    def test_invalid_or_missing_immutable_evidence_fields_are_fatal(self):
        doc = load_fixture('small-park.json')
        broken = copy.deepcopy(doc)
        del broken['candidates'][0]['accessEvidence']
        with self.assertRaises(selection.SelectionInputError) as missing_access:
            selection.select_routes(broken)
        self.assertIn('accessEvidence', str(missing_access.exception))

        broken = copy.deepcopy(doc)
        broken['candidates'][0]['id'] = 'Uppercase_NotStable'
        with self.assertRaises(selection.SelectionInputError) as bad_id:
            selection.select_routes(broken)
        self.assertIn('stable lowercase hyphenated route ID', str(bad_id.exception))

        broken = copy.deepcopy(doc)
        broken['candidates'][1]['id'] = broken['candidates'][0]['id']
        with self.assertRaises(selection.SelectionInputError) as duplicate_id:
            selection.select_routes(broken)
        self.assertIn('duplicate immutable route id', str(duplicate_id.exception))

        broken = copy.deepcopy(doc)
        broken['candidates'][0]['geometry'] = [[-120.0, 39.0], [-120.1, 39.1]]
        with self.assertRaises(selection.SelectionInputError) as geometry_field:
            selection.select_routes(broken)
        self.assertIn('unsupported field', str(geometry_field.exception))

        broken = copy.deepcopy(doc)
        broken['candidates'][1]['dedupeGroup'] = broken['candidates'][0]['dedupeGroup']
        broken['candidates'][1]['editorialReview'] = {'state': 'unreviewed'}
        with self.assertRaises(selection.SelectionInputError) as conflicting_editorial:
            selection.select_routes(broken)
        self.assertIn('conflicting editorial states', str(conflicting_editorial.exception))

        broken = copy.deepcopy(doc)
        broken['candidates'][0]['popularityEvidence'] = {
            'source': 'synthetic incomplete counter',
            'sourceDate': '2026-01-01',
            'period': 'summer 2025',
            'kind': 'measured-use',
            'measurementScope': 'trailhead',
            'comparisonKey': 'fixture-cohort',
            'season': 'summer',
        }
        with self.assertRaises(selection.SelectionInputError) as missing_use:
            selection.select_routes(broken)
        self.assertIn('zero is not synthesized', str(missing_use.exception))

    def test_explicit_byte_and_qa_stopping_conditions(self):
        byte_doc = load_fixture('explicit-constraints.json')
        byte_report = selection.select_routes(byte_doc)
        self.assertEqual([row['id'] for row in byte_report['approved']], ['cx-first', 'cx-second'])
        self.assertEqual(byte_report['counts']['approvedIncrementalPayloadBytes'], 250)
        byte_deferred = deferred_by_id(byte_report)
        self.assertEqual(byte_deferred['cx-third']['reason'], 'approved-incremental-payload-byte-limit-would-be-exceeded')
        self.assertEqual(byte_deferred['cx-third']['constraint']['id'], 'fixture-byte-capacity')
        self.assertEqual(byte_deferred['cx-fourth']['reason'], 'after-approved-stopping-condition')
        self.assertEqual(byte_report['stoppingEvents'][0]['constraintId'], 'fixture-byte-capacity')

        qa_doc = copy.deepcopy(byte_doc)
        qa_doc['stoppingConditions'] = [
            condition for condition in qa_doc['stoppingConditions']
            if condition['kind'] == 'maxApprovedForQa'
        ]
        qa_report = selection.select_routes(qa_doc)
        self.assertEqual([row['id'] for row in qa_report['approved']], ['cx-first', 'cx-second', 'cx-third'])
        qa_deferred = deferred_by_id(qa_report)
        self.assertEqual(qa_deferred['cx-fourth']['reason'], 'approved-qa-capacity-would-be-exceeded')
        self.assertEqual(qa_deferred['cx-fourth']['constraint']['id'], 'fixture-qa-capacity')

        capless = copy.deepcopy(byte_doc)
        capless['stoppingConditions'] = []
        capless_report = selection.select_routes(capless)
        self.assertEqual(len(capless_report['approved']), 4)
        self.assertEqual(capless_report['deferred'], [])

    def test_explicit_review_qa_stopping_condition(self):
        doc = load_fixture('small-park.json')
        for candidate in doc['candidates']:
            candidate['editorialReview'] = {'state': 'unreviewed'}
        doc['stoppingConditions'] = [{
            'id': 'fixture-review-capacity',
            'kind': 'maxReviewForQa',
            'limit': 1,
            'unit': 'routes',
            'measuredBy': 'synthetic review QA audit',
            'measuredAt': '2026-01-15',
            'reason': 'fixture-only explicit review capacity',
        }]
        report = selection.select_routes(doc)
        self.assertEqual(len(report['review']), 1)
        self.assertEqual(len(report['approved']), 0)
        reasons = {row['reason'] for row in report['deferred']}
        self.assertIn('review-qa-capacity-would-be-exceeded', reasons)
        self.assertIn('after-review-stopping-condition', reasons)
        self.assertEqual(report['stoppingEvents'][0]['kind'], 'maxReviewForQa')

    def test_missing_payload_bytes_stops_instead_of_fabricating_zero(self):
        doc = load_fixture('explicit-constraints.json')
        doc['stoppingConditions'] = [
            condition for condition in doc['stoppingConditions']
            if condition['kind'] == 'maxApprovedIncrementalPayloadBytes'
        ]
        del doc['candidates'][0]['incrementalPayloadBytes']
        report = selection.select_routes(doc)
        self.assertEqual(report['approved'], [])
        self.assertFalse(report['includedCatalog'])
        self.assertEqual(report['counts']['approvedIncrementalPayloadBytes'], 0)
        deferred = deferred_by_id(report)
        self.assertEqual(deferred['cx-first']['reason'], 'approved-incremental-payload-bytes-missing')
        self.assertEqual(report['publishSchemaV2ApprovalHandoff']['routes'], [])

        unconstrained = load_fixture('explicit-constraints.json')
        unconstrained['stoppingConditions'] = []
        del unconstrained['candidates'][0]['incrementalPayloadBytes']
        unconstrained_report = selection.select_routes(unconstrained)
        self.assertIsNone(unconstrained_report['counts']['approvedIncrementalPayloadBytes'])
        self.assertFalse(unconstrained_report['counts']['approvedIncrementalPayloadBytesComplete'])

    def test_publish_handoff_contains_only_explicit_capacity_selected_approvals(self):
        report = selection.select_routes(load_fixture('high-supply.json'))
        approved_ids = [row['id'] for row in report['approved']]
        handoff = report['publishSchemaV2ApprovalHandoff']
        self.assertEqual(set(handoff), {'schemaVersion', 'routes'})
        self.assertEqual(handoff['schemaVersion'], 1)
        self.assertEqual([row['id'] for row in handoff['routes']], approved_ids)
        self.assertNotIn('sy-lake-traverse', [row['id'] for row in handoff['routes']])
        self.assertTrue(all(row['decision'] == 'approved' for row in handoff['routes']))
        self.assertTrue(all(row['editorialApproval']['state'] == 'approved' for row in report['approved']))

        # The nested object is exactly the approval document shape consumed by
        # publish_schema_v2.py.  Loading it validates that no selection-only
        # metadata leaks into the handoff keys.
        publisher_spec = importlib.util.spec_from_file_location('publish_schema_v2', PUBLISHER)
        publisher = importlib.util.module_from_spec(publisher_spec)
        publisher_spec.loader.exec_module(publisher)
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'approvals.json'
            path.write_text(json.dumps(handoff), encoding='utf-8')
            loaded = publisher.load_approvals(path)
        self.assertEqual(loaded['order'], approved_ids)

    def test_zero_approved_rows_means_no_included_catalog_or_filler(self):
        doc = load_fixture('small-park.json')
        for candidate in doc['candidates']:
            candidate['editorialReview'] = {'state': 'unreviewed'}
        report = selection.select_routes(doc)
        self.assertEqual(report['approved'], [])
        self.assertFalse(report['includedCatalog'])
        self.assertEqual(report['publishSchemaV2ApprovalHandoff']['routes'], [])
        self.assertEqual(len(report['review']), 3)

    def test_output_is_byte_deterministic_and_candidate_order_independent(self):
        doc = load_fixture('high-supply.json')
        before = copy.deepcopy(doc)
        first = selection.select_routes(doc)
        self.assertEqual(doc, before)
        second = selection.select_routes(copy.deepcopy(doc))
        self.assertEqual(selection.canonical_json_bytes(first), selection.canonical_json_bytes(second))

        reordered = copy.deepcopy(doc)
        reordered['candidates'] = list(reversed(reordered['candidates']))
        reordered_report = selection.select_routes(reordered)
        self.assertEqual(selection.canonical_json_bytes(first), selection.canonical_json_bytes(reordered_report))

    def test_cli_writes_canonical_report_and_refuses_to_overwrite(self):
        input_path = FIXTURES / 'small-park.json'
        with tempfile.TemporaryDirectory() as folder:
            output = Path(folder) / 'report.json'
            result = subprocess.run(
                [sys.executable, str(SCRIPT), str(input_path), '--output', str(output)],
                text=True, capture_output=True, check=False)
            self.assertEqual(result.returncode, 0, result.stderr)
            first_bytes = output.read_bytes()
            report = json.loads(first_bytes)
            self.assertEqual(report['region']['id'], 'synthetic-small-park')
            self.assertEqual(report['counts']['approved'], 2)

            repeat = subprocess.run(
                [sys.executable, str(SCRIPT), str(input_path), '--output', str(output)],
                text=True, capture_output=True, check=False)
            self.assertEqual(repeat.returncode, 2)
            self.assertIn('already exists', repeat.stderr)
            self.assertEqual(output.read_bytes(), first_bytes)


if __name__ == '__main__':
    unittest.main()
