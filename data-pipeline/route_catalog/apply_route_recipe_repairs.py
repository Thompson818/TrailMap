#!/usr/bin/env python3
"""Apply mechanical route-recipe repairs and supplemental recipes.

The repair/supplement workflow provides judgment-based replacement recipes and
new candidates. This tool only performs deterministic application: validation,
replacement, duplicate detection, explicit rejection removal, ordering, and
reporting. It does not approve routes editorially.
"""
from __future__ import annotations

import argparse
import json
import sys
import unicodedata
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import build_tahoe_routes  # noqa: E402


def load_json(path: Path):
    try:
        return json.loads(path.read_text())
    except Exception as exc:
        raise SystemExit(f'{path}: invalid JSON: {exc}')


def normalized_name(value) -> str:
    text = unicodedata.normalize('NFKD', str(value or ''))
    text = ''.join(character for character in text if not unicodedata.combining(character))
    return ' '.join(''.join(character.lower() if character.isalnum() else ' ' for character in text).split())


def validate_recipe(route: dict):
    if not isinstance(route, dict):
        raise build_tahoe_routes.InputError('route is not an object')
    return build_tahoe_routes.validate_recipes({'schemaVersion': 1, 'routes': [route]})[0]


def rejection_keys(rejection: dict) -> set[str]:
    keys = set()
    route_id = rejection.get('id') or rejection.get('routeId')
    if isinstance(route_id, str) and route_id:
        keys.add(f'id:{route_id}')
    name = normalized_name(rejection.get('name'))
    if name:
        keys.add(f'name:{name}')
    return keys


def route_keys(route: dict) -> set[str]:
    keys = {f'id:{route.get("id")}'}
    name = normalized_name(route.get('name'))
    if name:
        keys.add(f'name:{name}')
    return keys


def apply_region(original_recipes: list[dict], repair: dict | None, supplement_groups: list[dict]) -> tuple[list[dict], dict]:
    recipes = list(original_recipes)
    report = {
        'inputRecipeCount': len(recipes),
        'removedByConfirmedRejection': [],
        'replacedRecipes': [],
        'addedRepairRecipes': [],
        'addedSupplementalRecipes': [],
        'duplicateSupplementalRecipesDropped': [],
        'invalidRecipesDropped': [],
        'conflicts': [],
    }

    reject_keys = set()
    if repair:
        for rejection in repair.get('confirmedRejections') or []:
            if isinstance(rejection, dict):
                reject_keys.update(rejection_keys(rejection))
    if reject_keys:
        kept = []
        for route in recipes:
            if route_keys(route) & reject_keys:
                report['removedByConfirmedRejection'].append({'id': route.get('id'), 'name': route.get('name')})
            else:
                kept.append(route)
        recipes = kept

    def validate_or_report(route, source):
        try:
            return validate_recipe(route)
        except build_tahoe_routes.InputError as exc:
            report['invalidRecipesDropped'].append({
                'source': source,
                'id': route.get('id') if isinstance(route, dict) else None,
                'name': route.get('name') if isinstance(route, dict) else None,
                'error': str(exc),
            })
            return None

    if repair:
        for route in repair.get('replacementRecipes') or []:
            validated = validate_or_report(route, 'repair')
            if validated is None:
                continue
            keys = route_keys(validated)
            if keys & reject_keys:
                report['conflicts'].append({
                    'id': validated.get('id'), 'name': validated.get('name'),
                    'reason': 'replacement recipe also appears in confirmedRejections; rejection wins',
                })
                continue
            replacement_index = next((index for index, existing in enumerate(recipes)
                                      if existing.get('id') == validated.get('id')), None)
            if replacement_index is not None:
                recipes[replacement_index] = validated
                report['replacedRecipes'].append({'id': validated.get('id'), 'name': validated.get('name')})
                continue
            name_key = f'name:{normalized_name(validated.get("name"))}'
            existing_name = next((existing for existing in recipes if name_key in route_keys(existing)), None)
            if existing_name is not None:
                report['conflicts'].append({
                    'id': validated.get('id'), 'name': validated.get('name'),
                    'reason': f'repair name duplicates existing recipe {existing_name.get("id")}',
                })
                continue
            recipes.append(validated)
            report['addedRepairRecipes'].append({'id': validated.get('id'), 'name': validated.get('name')})

    for group in sorted(supplement_groups, key=lambda item: str(item.get('zone') or '')):
        zone = group.get('zone') or 'unknown'
        for route in group.get('supplementalRecipes') or []:
            validated = validate_or_report(route, f'supplement-{zone}')
            if validated is None:
                continue
            keys = route_keys(validated)
            if keys & reject_keys:
                report['conflicts'].append({
                    'id': validated.get('id'), 'name': validated.get('name'), 'zone': zone,
                    'reason': 'supplemental recipe appears in confirmedRejections; rejection wins',
                })
                continue
            duplicate = next((existing for existing in recipes if route_keys(existing) & keys), None)
            if duplicate is not None:
                report['duplicateSupplementalRecipesDropped'].append({
                    'id': validated.get('id'), 'name': validated.get('name'), 'zone': zone,
                    'keptId': duplicate.get('id'), 'keptName': duplicate.get('name'),
                })
                continue
            recipes.append(validated)
            report['addedSupplementalRecipes'].append({
                'id': validated.get('id'), 'name': validated.get('name'), 'zone': zone,
            })

    report['outputRecipeCount'] = len(recipes)
    report['meetsMinimum50'] = len(recipes) >= 50
    return recipes, report


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--recipes-root', type=Path, required=True,
                        help='root containing <region>/<region>-recipes.json from merge_workflow_recipes.py')
    parser.add_argument('--repair-results', type=Path, required=True,
                        help='route-repair-supplement workflow JSON output')
    parser.add_argument('--output-root', type=Path, required=True)
    parser.add_argument('--workflow-results', type=Path,
                        help='optional original research workflow results used to emit an augmented review input')
    parser.add_argument('--augmented-workflow-results-output', type=Path,
                        help='optional output path for workflow-shaped augmented recipes')
    args = parser.parse_args()

    if args.augmented_workflow_results_output and not args.workflow_results:
        parser.error('--augmented-workflow-results-output requires --workflow-results')

    repair_results = load_json(args.repair_results)
    repairs = repair_results.get('repairs') or {}
    supplements = repair_results.get('supplements') or {}
    args.output_root.mkdir(parents=True, exist_ok=True)
    summary = []
    final_by_region = {}
    for recipe_path in sorted(args.recipes_root.glob('*/*-recipes.json')):
        region = recipe_path.parent.name
        payload = load_json(recipe_path)
        original = payload.get('routes') or []
        recipes, report = apply_region(original, repairs.get(region), supplements.get(region) or [])
        report['region'] = region
        final_by_region[region] = recipes
        output_dir = args.output_root / region
        output_dir.mkdir(parents=True, exist_ok=True)
        (output_dir / f'{region}-recipes.json').write_text(json.dumps({
            'schemaVersion': 1,
            'routes': recipes,
        }, indent=2, ensure_ascii=False, allow_nan=False) + '\n')
        (output_dir / 'repair-report.json').write_text(json.dumps(report, indent=2, ensure_ascii=False, allow_nan=False) + '\n')
        summary.append(report)
    (args.output_root / 'repair-summary.json').write_text(json.dumps(summary, indent=2, ensure_ascii=False, allow_nan=False) + '\n')

    if args.augmented_workflow_results_output:
        original_results = load_json(args.workflow_results)
        augmented = {}
        for region, recipes in sorted(final_by_region.items()):
            original_payload = original_results.get(region) or {}
            batches = []
            for index in range(0, len(recipes), 10):
                batches.append({
                    'region': region,
                    'batch': index // 10 + 1,
                    'routeRecipes': recipes[index:index + 10],
                    'rejectedRoutes': [],
                    'notes': 'Mechanically merged repaired and supplemental recipes; see repair-report.json for provenance.',
                })
            augmented[region] = {
                'region': original_payload.get('region') or {'id': region},
                'inventory': original_payload.get('inventory') or {'routes': [], 'summary': '', 'warnings': []},
                'recipeBatches': batches,
            }
        output_path = args.augmented_workflow_results_output
        output_path.parent.mkdir(parents=True, exist_ok=True)
        output_path.write_text(json.dumps(augmented, indent=2, ensure_ascii=False, sort_keys=True, allow_nan=False) + '\n')
    print(json.dumps([{
        'region': item['region'],
        'input': item['inputRecipeCount'],
        'output': item['outputRecipeCount'],
        'replaced': len(item['replacedRecipes']),
        'addedRepair': len(item['addedRepairRecipes']),
        'addedSupplemental': len(item['addedSupplementalRecipes']),
        'removed': len(item['removedByConfirmedRejection']),
        'invalidDropped': len(item['invalidRecipesDropped']),
        'conflicts': len(item['conflicts']),
        'meetsMinimum50': item['meetsMinimum50'],
    } for item in summary], indent=2, allow_nan=False))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
