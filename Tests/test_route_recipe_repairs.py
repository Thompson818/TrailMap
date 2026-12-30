"""Tests for mechanical application of repaired and supplemental route recipes."""
import importlib.util
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location(
    'apply_route_recipe_repairs', ROOT / 'data-pipeline/route_catalog/apply_route_recipe_repairs.py')
repairs_tool = importlib.util.module_from_spec(spec)
spec.loader.exec_module(repairs_tool)
fixture_spec = importlib.util.spec_from_file_location(
    'tahoe_catalog_fixtures', ROOT / 'Tests/test_tahoe_route_catalog.py')
fixtures = importlib.util.module_from_spec(fixture_spec)
fixture_spec.loader.exec_module(fixtures)


class RouteRecipeRepairApplicationTest(unittest.TestCase):
    def test_replaces_repairs_adds_supplements_and_applies_rejections(self):
        original = [
            fixtures.recipe('keep-route', 'point-to-point', [[-120.0, 39.0], [-120.1, 39.0]]),
            fixtures.recipe('replace-me', 'point-to-point', [[-120.0, 39.0], [-120.1, 39.0]]),
            fixtures.recipe('remove-me', 'point-to-point', [[-120.0, 39.0], [-120.1, 39.0]]),
        ]
        replacement = fixtures.recipe('replace-me', 'point-to-point', [[-120.0, 39.0], [-120.2, 39.0]])
        replacement['notes'] = 'complete trailhead access stem restored'
        added_repair = fixtures.recipe('former-rejection', 'point-to-point', [[-120.0, 39.0], [-120.3, 39.0]])
        supplemental = fixtures.recipe('new-candidate', 'point-to-point', [[-120.0, 39.0], [-120.4, 39.0]])
        duplicate = fixtures.recipe('new-candidate-copy', 'point-to-point', [[-120.0, 39.0], [-120.5, 39.0]])
        duplicate['name'] = supplemental['name']

        recipes, report = repairs_tool.apply_region(
            original,
            {
                'replacementRecipes': [replacement, added_repair],
                'confirmedRejections': [{'id': 'remove-me', 'name': 'Remove Me', 'reason': 'outside footprint'}],
            },
            [{'zone': 'all', 'supplementalRecipes': [supplemental, duplicate]}],
        )

        ids = [route['id'] for route in recipes]
        self.assertEqual(ids, ['keep-route', 'replace-me', 'former-rejection', 'new-candidate'])
        self.assertEqual(recipes[1]['notes'], 'complete trailhead access stem restored')
        self.assertEqual(report['inputRecipeCount'], 3)
        self.assertEqual(report['outputRecipeCount'], 4)
        self.assertEqual(report['removedByConfirmedRejection'], [{'id': 'remove-me', 'name': 'Remove Me'}])
        self.assertEqual(report['replacedRecipes'], [{'id': 'replace-me', 'name': 'Replace Me'}])
        self.assertEqual(report['addedRepairRecipes'], [{'id': 'former-rejection', 'name': 'Former Rejection'}])
        self.assertEqual(report['addedSupplementalRecipes'], [
            {'id': 'new-candidate', 'name': 'New Candidate', 'zone': 'all'}
        ])
        self.assertEqual(len(report['duplicateSupplementalRecipesDropped']), 1)
        self.assertEqual(report['conflicts'], [])

    def test_rejection_wins_over_replacement_and_invalid_recipe_is_reported(self):
        original = [fixtures.recipe('keep-route', 'point-to-point', [[-120.0, 39.0], [-120.1, 39.0]])]
        replacement = fixtures.recipe('new-route', 'point-to-point', [[-120.0, 39.0], [-120.2, 39.0]])
        invalid = {'id': 'broken', 'name': 'Broken', 'tripType': 'point-to-point'}
        recipes, report = repairs_tool.apply_region(
            original,
            {
                'replacementRecipes': [replacement, invalid],
                'confirmedRejections': [{'id': 'new-route', 'name': 'New Route', 'reason': 'ambiguous'}],
            },
            [],
        )
        self.assertEqual([route['id'] for route in recipes], ['keep-route'])
        self.assertEqual(len(report['conflicts']), 1)
        self.assertEqual(len(report['invalidRecipesDropped']), 1)


if __name__ == '__main__':
    unittest.main()
