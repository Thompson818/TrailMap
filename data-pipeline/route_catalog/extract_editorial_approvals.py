#!/usr/bin/env python3
"""Extract deterministic route approval inputs from editorial-review results.

This does not approve routes itself. It validates the reconciliation output,
extracts selected route IDs and their production warning assignments, and writes
inputs consumed by prepare_route_approvals.py.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import publish_route_catalog as publisher  # noqa: E402


def load_json(path, label):
    try:
        return json.loads(Path(path).read_text())
    except OSError as exc:
        raise publisher.InputError(f'could not read {label}: {exc}') from exc
    except ValueError as exc:
        raise publisher.InputError(f'{label} is not valid JSON: {exc}') from exc


def write_json(path, payload):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload, indent=2, ensure_ascii=False, sort_keys=True, allow_nan=False) + '\n')


def extract_region(region_result):
    reconciliation = region_result.get('reconciliation') or {}
    region = reconciliation.get('region') or region_result.get('region')
    publisher.require(isinstance(region, str) and region, 'editorial region is missing')
    approved = reconciliation.get('approvedRouteIds') or []
    publisher.require(isinstance(approved, list) and all(isinstance(item, str) and item for item in approved),
                      f'{region}: approvedRouteIds must be a list of route IDs')
    publisher.require(len(approved) == len(set(approved)), f'{region}: duplicate approved route IDs')

    reviews = reconciliation.get('reviews') or []
    publisher.require(isinstance(reviews, list), f'{region}: reconciliation reviews must be a list')
    by_id = {}
    for review in reviews:
        if not isinstance(review, dict) or not isinstance(review.get('routeId'), str):
            continue
        route_id = review['routeId']
        publisher.require(route_id not in by_id, f'{region}: duplicate reconciliation review for {route_id}')
        by_id[route_id] = review

    missing = [route_id for route_id in approved if route_id not in by_id]
    publisher.require(not missing, f'{region}: approved routes missing final reviews: {", ".join(missing)}')
    wrong_decision = [route_id for route_id in approved if by_id[route_id].get('decision') != 'approved']
    publisher.require(not wrong_decision,
                      f'{region}: approved IDs do not have approved final decisions: {", ".join(wrong_decision)}')

    warnings = {}
    for route_id in approved:
        route_warnings = by_id[route_id].get('warnings') or []
        publisher.validate_production_warnings(route_warnings, route_id)
        warnings[route_id] = route_warnings
    return {
        'region': region,
        'approvedRouteIds': approved,
        'warnings': warnings,
        'meetsMinimum50': reconciliation.get('meetsMinimum50') is True,
        'unresolvedIssues': reconciliation.get('unresolvedIssues') or [],
        'summary': reconciliation.get('summary') or '',
    }


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--editorial-results', type=Path, required=True)
    parser.add_argument('--output-root', type=Path, required=True)
    args = parser.parse_args(argv)

    payload = load_json(args.editorial_results, 'editorial review results')
    regions = payload.get('regions') or []
    publisher.require(isinstance(regions, list) and regions, 'editorial results contain no regions')
    extracted = []
    for region_result in regions:
        item = extract_region(region_result)
        region = item['region']
        region_dir = args.output_root / region
        write_json(region_dir / 'warnings.json', item['warnings'])
        write_json(region_dir / 'selection.json', {
            'schemaVersion': 1,
            'region': region,
            'approvedRouteIds': item['approvedRouteIds'],
            'meetsMinimum50': item['meetsMinimum50'],
            'unresolvedIssues': item['unresolvedIssues'],
            'summary': item['summary'],
        })
        extracted.append({
            'region': region,
            'approvedCount': len(item['approvedRouteIds']),
            'meetsMinimum50': item['meetsMinimum50'],
            'unresolvedIssueCount': len(item['unresolvedIssues']),
        })
    write_json(args.output_root / 'approval-extraction-summary.json', extracted)
    print(json.dumps(extracted, indent=2, ensure_ascii=False, sort_keys=True, allow_nan=False))
    return 0


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except publisher.InputError as exc:
        print(f'error: {exc}', file=sys.stderr)
        raise SystemExit(2)
