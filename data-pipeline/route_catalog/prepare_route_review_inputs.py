#!/usr/bin/env python3
"""Prepare deterministic editorial-review input batches from route drafts.

The output is review input only. It combines authoritative inventory evidence,
agent-authored recipes, generated draft metrics/endpoints, and generation
exceptions without embedding full route geometry.
"""
from __future__ import annotations

import argparse
import json
import sqlite3
import unicodedata
from pathlib import Path


def normalized_key(value):
    folded = unicodedata.normalize('NFKD', value or '')
    folded = ''.join(char for char in folded if not unicodedata.combining(char))
    return ' '.join(''.join(char.lower() if char.isalnum() else ' ' for char in folded).split())


def read_json(path, label):
    try:
        return json.loads(Path(path).read_text())
    except OSError as exc:
        raise SystemExit(f'could not read {label}: {exc}')
    except ValueError as exc:
        raise SystemExit(f'{label} is invalid JSON: {exc}')


def write_json(path, payload):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload, indent=2, ensure_ascii=False, sort_keys=True, allow_nan=False) + '\n')


def load_draft_rows(database):
    rows = {}
    with sqlite3.connect(f'file:{database}?mode=ro', uri=True) as db:
        for row in db.execute(
                'SELECT id,name,trip_type,distance_m,gain_m,loss_m,geometry_json,profile_json,recipe_json,warnings_json '
                'FROM routes'):
            (route_id, name, trip_type, distance, gain, loss,
             geometry_raw, profile_raw, recipe_raw, warnings_raw) = row
            geometry = json.loads(geometry_raw)
            profile = json.loads(profile_raw)
            recipe = json.loads(recipe_raw)
            warnings = json.loads(warnings_raw)
            elevations = []
            for sample in profile.get('samples', []):
                if isinstance(sample, dict) and type(sample.get('elevationMeters')) in (int, float):
                    elevations.append(sample['elevationMeters'])
                elif isinstance(sample, list) and len(sample) >= 2 and type(sample[1]) in (int, float):
                    elevations.append(sample[1])
            rows[route_id] = {
                'id': route_id,
                'name': name,
                'tripType': trip_type,
                'generated': {
                    'distanceMeters': distance,
                    'gainMeters': gain,
                    'lossMeters': loss,
                    'coordinateCount': len(geometry),
                    'start': geometry[0] if geometry else None,
                    'end': geometry[-1] if geometry else None,
                    'bounds': [
                        min(point[0] for point in geometry),
                        min(point[1] for point in geometry),
                        max(point[0] for point in geometry),
                        max(point[1] for point in geometry),
                    ] if geometry else None,
                    'profileSampleCount': len(profile.get('samples', [])),
                    'elevationRangeMeters': [min(elevations), max(elevations)] if elevations else None,
                    'missingSamples': profile.get('missingSamples', 0),
                },
                'recipe': recipe,
                'generationWarnings': warnings,
            }
    return rows


def generation_summary(route_id, draft_rows, exceptions):
    if route_id in draft_rows:
        return 'candidate-generated'
    exception = exceptions.get(route_id)
    if exception:
        return 'generation-exception'
    return 'not-drafted'


def prepare_region(region_id, payload, draft_dir, output_root):
    inventory = payload.get('inventory') or {}
    inventory_routes = inventory.get('routes') or []
    inventory_by_name = {}
    for candidate in inventory_routes:
        key = normalized_key(candidate.get('name'))
        if key and key not in inventory_by_name:
            inventory_by_name[key] = candidate

    review = read_json(draft_dir / 'review.json', f'{region_id} draft review.json')
    draft_rows = load_draft_rows(draft_dir / 'routes.sqlite')
    exceptions = {}
    for item in review.get('exceptions') or []:
        if isinstance(item, dict) and item.get('routeId'):
            exceptions[item['routeId']] = item

    inventory_batches = [inventory_routes[index:index + 10]
                         for index in range(0, min(len(inventory_routes), 60), 10)]
    recipe_batches = {batch.get('batch'): batch for batch in payload.get('recipeBatches') or []
                      if isinstance(batch, dict)}
    region_output = output_root / region_id
    batch_files = []
    totals = {'candidates': 0, 'generated': 0, 'exceptions': 0, 'notDrafted': 0}

    batch_count = max([len(inventory_batches)] + list(recipe_batches))
    for batch_index in range(1, batch_count + 1):
        inventory_batch = inventory_batches[batch_index - 1] if batch_index <= len(inventory_batches) else []
        agent_batch = recipe_batches.get(batch_index, {'batch': batch_index, 'routeRecipes': [], 'rejectedRoutes': [], 'notes': ''})
        entries = []
        for recipe in agent_batch.get('routeRecipes') or []:
            route_id = recipe.get('id')
            generated = draft_rows.get(route_id)
            exception = exceptions.get(route_id)
            status = generation_summary(route_id, draft_rows, exceptions)
            inventory_match = inventory_by_name.get(normalized_key(recipe.get('name')))
            entries.append({
                'id': route_id,
                'status': status,
                'inventory': inventory_match,
                'recipe': recipe,
                'generated': generated.get('generated') if generated else None,
                'generationWarnings': generated.get('generationWarnings') if generated else [],
                'generationException': exception,
            })
            totals['candidates'] += 1
            if status == 'candidate-generated':
                totals['generated'] += 1
            elif status == 'generation-exception':
                totals['exceptions'] += 1
            else:
                totals['notDrafted'] += 1
        review_input = {
            'schemaVersion': 1,
            'region': region_id,
            'batch': batch_index,
            'inventoryCandidates': inventory_batch,
            'recipeAgentRejections': agent_batch.get('rejectedRoutes') or [],
            'recipeAgentNotes': agent_batch.get('notes') or '',
            'candidates': entries,
            'draftReviewSummary': {
                'draftCandidateCount': len(draft_rows),
                'draftExceptionCount': len(exceptions),
            },
        }
        path = region_output / f'batch-{batch_index}.json'
        write_json(path, review_input)
        batch_files.append({'batch': batch_index, 'path': str(path), 'candidates': len(entries)})

    manifest = {
        'schemaVersion': 1,
        'region': region_id,
        'inventorySummary': inventory.get('summary'),
        'inventoryWarnings': inventory.get('warnings') or [],
        'batchFiles': batch_files,
        'totals': totals,
    }
    write_json(region_output / 'review-manifest.json', manifest)
    return manifest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--workflow-results', type=Path, required=True)
    parser.add_argument('--draft-root', type=Path, required=True,
                        help='root containing <region>/draft-v1 outputs')
    parser.add_argument('--output-root', type=Path, required=True)
    parser.add_argument('--regions', nargs='+', required=True)
    args = parser.parse_args()
    results = read_json(args.workflow_results, 'route research workflow results')
    manifests = []
    for region in args.regions:
        if region not in results:
            raise SystemExit(f'workflow results are missing region {region}')
        manifests.append(prepare_region(region, results[region], args.draft_root / region / 'draft-v1', args.output_root))
    write_json(args.output_root / 'review-input-summary.json', manifests)
    print(json.dumps([{
        'region': manifest['region'],
        'candidates': manifest['totals']['candidates'],
        'generated': manifest['totals']['generated'],
        'exceptions': manifest['totals']['exceptions'],
        'notDrafted': manifest['totals']['notDrafted'],
    } for manifest in manifests], indent=2, allow_nan=False))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
