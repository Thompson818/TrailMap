#!/usr/bin/env python3
"""Prepare fingerprinted schema-v2 approval entries for reviewed draft routes.

This is mechanical tooling, not editorial approval. Run it only after route
review has selected candidates and assigned any persistent production warnings.
It independently revalidates selected draft candidates against the current pack,
computes candidate fingerprints, and writes the approval JSON consumed by
publish_route_catalog.py.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import sys
from datetime import datetime, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import publish_route_catalog as publisher  # noqa: E402


def utc_now():
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat().replace('+00:00', 'Z')


def load_json(path, label):
    try:
        return json.loads(Path(path).read_text())
    except OSError as exc:
        raise publisher.InputError(f'could not read {label}: {exc}') from exc
    except ValueError as exc:
        raise publisher.InputError(f'{label} is not valid JSON: {exc}') from exc


def load_warning_assignments(path):
    if path is None:
        return {}
    payload = load_json(path, 'warning assignments')
    publisher.require(isinstance(payload, dict), 'warning assignments root must be an object keyed by route ID')
    result = {}
    for route_id, warnings in payload.items():
        publisher.require(isinstance(route_id, str) and publisher.ROUTE_ID_RE.fullmatch(route_id),
                          f'warning assignment route ID is invalid: {route_id!r}')
        publisher.validate_production_warnings(warnings, route_id)
        result[route_id] = warnings
    return result


def prepare(args):
    publisher.require(args.route_ids or args.all_candidates,
                      'select route IDs explicitly or pass --all-candidates')
    publisher.require(not (args.route_ids and args.all_candidates),
                      'route IDs and --all-candidates are mutually exclusive')

    pack_context = publisher.load_pack_context(args.pack, args.region_id)
    draft = publisher.load_draft(args.draft_output)
    publisher.verify_draft_pack_consistency(draft, pack_context)
    warning_assignments = load_warning_assignments(args.warnings)

    review_exceptions = draft['review'].get('exceptions', [])
    exception_ids = {item.get('routeId') for item in review_exceptions if isinstance(item, dict)}
    selected = sorted(draft['rows']) if args.all_candidates else list(args.route_ids)
    unknown = [route_id for route_id in selected if route_id not in draft['rows']]
    publisher.require(not unknown,
                      f'selected route IDs missing from draft candidates: {", ".join(unknown)}')
    selected_exceptions = sorted(exception_ids & set(selected))
    publisher.require(not selected_exceptions,
                      f'selected route IDs have draft exceptions: {", ".join(selected_exceptions)}')
    unused_warnings = sorted(set(warning_assignments) - set(selected))
    publisher.require(not unused_warnings,
                      f'warning assignments reference unselected route IDs: {", ".join(unused_warnings)}')

    dependencies = publisher.dependency_metadata(pack_context)
    approval_input = {
        'path': Path(args.output).resolve(),
        'sha256': '0' * 64,
        'packDependencies': {
            key: dependencies[key] for key in
            ('routingRevision', 'routingSha256', 'elevationSourceRevision', 'elevationSha256')
        },
    }

    entries = []
    fingerprints = {}
    for route_id in selected:
        warnings = warning_assignments.get(route_id, [])
        approval = {
            'routeRevision': args.route_revision,
            'candidateFingerprint': None,
            'provenance': {},
            'warnings': warnings,
        }
        candidate = publisher.transform_candidate(
            draft['rows'][route_id], approval, {}, approval_input, draft, pack_context)
        fingerprint = candidate['provenance']['approval']['candidateFingerprint']
        fingerprints[route_id] = fingerprint
        entries.append({
            'id': route_id,
            'routeRevision': args.route_revision,
            'candidateFingerprint': fingerprint,
            'warnings': warnings,
        })

    payload = {
        'schemaVersion': 1,
        'approver': args.approver,
        'approvalProcess': args.approval_process,
        'approvedAt': args.approved_at or utc_now(),
        'approvedRouteIds': entries,
    }
    if args.notes:
        payload['notes'] = args.notes
    output = Path(args.output).resolve()
    publisher.require(not output.exists(), f'output path already exists: {output}')
    output.write_text(json.dumps(payload, indent=2, ensure_ascii=False, allow_nan=False) + '\n')
    return {
        'output': str(output),
        'routeCount': len(entries),
        'routeIds': [entry['id'] for entry in entries],
        'sha256': hashlib.sha256(output.read_bytes()).hexdigest(),
        'fingerprints': fingerprints,
    }


def parser():
    result = argparse.ArgumentParser(description=__doc__)
    result.add_argument('--draft-output', type=Path, required=True,
                        help='draft builder output containing routes.sqlite and review.json')
    result.add_argument('--pack', type=Path, required=True,
                        help='current source pack directory used to validate candidates')
    result.add_argument('--region-id', required=True)
    result.add_argument('--warnings', type=Path,
                        help='optional JSON object mapping route IDs to complete production warning arrays')
    result.add_argument('--all-candidates', action='store_true',
                        help='select every draft row after editorial review; use deliberately')
    result.add_argument('--route-revision', type=int, default=1)
    result.add_argument('--approver', required=True,
                        help='required reviewer identity recorded in provenance')
    result.add_argument('--approval-process', required=True,
                        help='required description of the editorial review process')
    result.add_argument('--approved-at', help='ISO-8601 approval time; defaults to current UTC time')
    result.add_argument('--notes', help='optional approval notes recorded in provenance')
    result.add_argument('--output', type=Path, required=True, help='new approvals JSON path')
    result.add_argument('route_ids', nargs='*', help='reviewed draft route IDs to approve')
    return result


def main(argv=None):
    args = parser().parse_args(argv)
    try:
        publisher.require(type(args.route_revision) is int and args.route_revision > 0,
                          '--route-revision must be a positive integer')
        for value, label in ((args.approver, '--approver'), (args.approval_process, '--approval-process')):
            publisher.require(isinstance(value, str) and value.strip(), f'{label} must be nonblank')
        result = prepare(args)
    except (publisher.InputError, OSError) as exc:
        print(f'error: {exc}', file=sys.stderr)
        return 2
    print(json.dumps(result, indent=2, ensure_ascii=False, sort_keys=True, allow_nan=False))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
