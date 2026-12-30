#!/usr/bin/env python3
"""Merge per-agent schema-v1 route recipe batches into per-region recipe files.

The research workflow intentionally writes independent batch outputs. This tool
performs deterministic mechanical merging only: ordering, duplicate detection,
schema validation, and reporting. It does not approve routes editorially.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import build_tahoe_routes  # noqa: E402


def load_json(path: Path):
    try:
        return json.loads(path.read_text())
    except Exception as exc:
        raise SystemExit(f'{path}: invalid JSON: {exc}')


def merge_region(region_id: str, payload: dict) -> tuple[list[dict], dict]:
    batches = payload.get('recipeBatches') or []
    recipes: list[dict] = []
    seen = {}
    duplicates = []
    malformed_batches = []
    for batch_index, batch in enumerate(batches, start=1):
        if not isinstance(batch, dict):
            malformed_batches.append({'batch': batch_index, 'reason': 'batch is not an object'})
            continue
        batch_number = batch.get('batch', batch_index)
        for route_index, route in enumerate(batch.get('routeRecipes') or []):
            if not isinstance(route, dict):
                malformed_batches.append({'batch': batch_number, 'routeIndex': route_index, 'reason': 'route is not an object'})
                continue
            route_id = route.get('id')
            if not isinstance(route_id, str) or not route_id:
                malformed_batches.append({'batch': batch_number, 'routeIndex': route_index, 'reason': 'missing route id'})
                continue
            if route_id in seen:
                duplicates.append({
                    'id': route_id,
                    'keptBatch': seen[route_id]['batch'],
                    'droppedBatch': batch_number,
                    'name': route.get('name'),
                })
                continue
            seen[route_id] = {'batch': batch_number, 'routeIndex': route_index}
            recipes.append(route)
    validated = []
    invalid_recipes = []
    for index, route in enumerate(recipes):
        try:
            validated.extend(build_tahoe_routes.validate_recipes({'schemaVersion': 1, 'routes': [route]}))
        except build_tahoe_routes.InputError as exc:
            invalid_recipes.append({
                'mergedIndex': index,
                'id': route.get('id'),
                'name': route.get('name'),
                'error': str(exc),
            })
    report = {
        'region': region_id,
        'inventoryCandidates': len((payload.get('inventory') or {}).get('routes') or []),
        'batchCount': len(batches),
        'inputRecipeCount': sum(len(batch.get('routeRecipes') or []) for batch in batches if isinstance(batch, dict)),
        'mergedRecipeCount': len(recipes),
        'schemaValidRecipeCount': len(validated),
        'duplicateRecipesDropped': duplicates,
        'malformedEntries': malformed_batches,
        'rejectedByAgents': [
            {'batch': batch.get('batch'), 'rejections': batch.get('rejectedRoutes') or []}
            for batch in batches if isinstance(batch, dict) and batch.get('rejectedRoutes')
        ],
        'invalidRecipes': invalid_recipes,
        'meetsMinimum50': len(validated) >= 50,
        'approvalStatus': 'draft-unapproved',
    }
    return validated, report


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--workflow-results', type=Path, required=True)
    parser.add_argument('--output-root', type=Path, required=True)
    args = parser.parse_args()
    results = load_json(args.workflow_results)
    args.output_root.mkdir(parents=True, exist_ok=True)
    summary = []
    for region_id in sorted(results):
        payload = results[region_id]
        recipes, report = merge_region(region_id, payload)
        region_dir = args.output_root / region_id
        region_dir.mkdir(parents=True, exist_ok=True)
        (region_dir / f'{region_id}-recipes.json').write_text(json.dumps({
            'schemaVersion': 1,
            'routes': recipes,
        }, indent=2, ensure_ascii=False, allow_nan=False) + '\n')
        (region_dir / 'merge-report.json').write_text(json.dumps(report, indent=2, ensure_ascii=False, allow_nan=False) + '\n')
        summary.append(report)
    (args.output_root / 'merge-summary.json').write_text(json.dumps(summary, indent=2, ensure_ascii=False, allow_nan=False) + '\n')
    print(json.dumps([{
        'region': item['region'],
        'valid': item['schemaValidRecipeCount'],
        'merged': item['mergedRecipeCount'],
        'duplicates': len(item['duplicateRecipesDropped']),
        'meetsMinimum50': item['meetsMinimum50'],
    } for item in summary], indent=2, allow_nan=False))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
