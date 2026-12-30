"""Tests for extracting approval inputs from editorial reconciliation output."""
import importlib.util
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location(
    'extract_editorial_approvals', ROOT / 'data-pipeline/route_catalog/extract_editorial_approvals.py')
extractor = importlib.util.module_from_spec(spec)
spec.loader.exec_module(extractor)


class EditorialApprovalExtractionTest(unittest.TestCase):
    def test_extracts_approved_ids_and_warning_assignments(self):
        result = extractor.extract_region({
            'region': 'synthetic-region',
            'reconciliation': {
                'region': 'synthetic-region',
                'approvedRouteIds': ['approved-route'],
                'meetsMinimum50': False,
                'unresolvedIssues': [],
                'summary': 'synthetic',
                'reviews': [
                    {
                        'routeId': 'approved-route',
                        'decision': 'approved',
                        'warnings': [{
                            'code': 'seasonal-closure',
                            'message': 'The access road is closed seasonally.',
                            'evidence': 'https://example.com/closure',
                        }],
                    },
                    {'routeId': 'rejected-route', 'decision': 'rejected', 'warnings': []},
                ],
            },
        })
        self.assertEqual(result['approvedRouteIds'], ['approved-route'])
        self.assertEqual(result['warnings']['approved-route'][0]['code'], 'seasonal-closure')
        self.assertFalse(result['meetsMinimum50'])

    def test_rejects_approved_id_without_final_review(self):
        with self.assertRaisesRegex(Exception, 'missing final reviews'):
            extractor.extract_region({
                'region': 'synthetic-region',
                'reconciliation': {
                    'region': 'synthetic-region',
                    'approvedRouteIds': ['approved-route'],
                    'reviews': [],
                },
            })

    def test_rejects_internal_review_warning_codes(self):
        with self.assertRaisesRegex(Exception, 'internal editorial review warnings'):
            extractor.extract_region({
                'region': 'synthetic-region',
                'reconciliation': {
                    'region': 'synthetic-region',
                    'approvedRouteIds': ['approved-route'],
                    'reviews': [{
                        'routeId': 'approved-route',
                        'decision': 'approved',
                        'warnings': [{'code': 'loop-reuses-edges', 'message': 'internal'}],
                    }],
                },
            })


if __name__ == '__main__':
    unittest.main()
