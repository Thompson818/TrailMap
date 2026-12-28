#!/usr/bin/env python3
"""Merge agent route fragments into a trial recipe document."""
import argparse
import json
from pathlib import Path

TRIP_TYPES = {'out-and-back', 'loop', 'point-to-point'}
RESEARCH_STATUSES = {'candidate', 'needs-coordinator-decision', 'unsuitable'}


def load_json(path):
    return json.loads(Path(path).read_text())


def coordinate_key(value):
    return tuple(round(float(v), 7) for v in value)


def validate_fragment(path, problems):
    try:
        fragment = load_json(path)
    except Exception as exc:
        problems.append({'agent': path.parent.name, 'problem': f'JSON parse failed: {exc}'})
        return None
    agent = fragment.get('agent') or path.parent.name
    if not isinstance(fragment.get('anchors'), list):
        problems.append({'agent': agent, 'problem': 'missing anchors array'})
    if not isinstance(fragment.get('routes'), list):
        problems.append({'agent': agent, 'problem': 'missing routes array'})
        return fragment
    for index, route in enumerate(fragment['routes']):
        route_id = route.get('id', f'<route {index}>')
        for field in ('id', 'name', 'tripType', 'legs'):
            if field not in route:
                problems.append({'agent': agent, 'routeId': route_id, 'problem': f'missing {field}'})
        if route.get('tripType') not in TRIP_TYPES:
            problems.append({'agent': agent, 'routeId': route_id, 'problem': f"invalid tripType {route.get('tripType')!r}"})
        research = route.get('research') or {}
        if research.get('status') not in RESEARCH_STATUSES:
            problems.append({'agent': agent, 'routeId': route_id, 'problem': 'missing or invalid research.status'})
        if not route.get('reference', {}).get('url'):
            problems.append({'agent': agent, 'routeId': route_id, 'problem': 'missing reference.url'})
        for leg_index, leg in enumerate(route.get('legs', [])):
            for field in ('start', 'end'):
                if field not in leg:
                    problems.append({'agent': agent, 'routeId': route_id, 'problem': f'leg {leg_index} missing {field}'})
    return fragment


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--base', type=Path, required=True)
    parser.add_argument('--agents-dir', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--report', type=Path, required=True)
    args = parser.parse_args()

    base = load_json(args.base)
    problems = []
    fragments = []
    for fragment_path in sorted(args.agents_dir.glob('agent-*/routes-fragment.json')):
        fragment = validate_fragment(fragment_path, problems)
        if fragment is not None:
            fragments.append((fragment_path.parent.name, fragment))

    anchors = {anchor['id']: dict(anchor) for anchor in base.get('anchors', [])}
    routes = list(base.get('routes', []))
    route_ids = {route['id'] for route in routes}
    accepted = []
    rejected = []
    needs_decision = []
    anchor_conflicts = []

    for agent, fragment in fragments:
        agent_accepted = []
        agent_rejected = []
        for anchor in fragment.get('anchors', []):
            anchor_id = anchor.get('id')
            if not anchor_id:
                problems.append({'agent': agent, 'problem': 'anchor missing id'})
                continue
            existing = anchors.get(anchor_id)
            if existing is None:
                anchors[anchor_id] = dict(anchor)
            elif coordinate_key(existing.get('coordinates', [])) != coordinate_key(anchor.get('coordinates', [])):
                anchor_conflicts.append({'agent': agent, 'anchorId': anchor_id,
                                         'kept': existing.get('coordinates'), 'proposed': anchor.get('coordinates')})
                problems.append({'agent': agent, 'anchorId': anchor_id, 'problem': 'anchor ID coordinate conflict'})
        for route in fragment.get('routes', []):
            route_id = route.get('id')
            research_status = (route.get('research') or {}).get('status')
            if route_id in route_ids:
                problems.append({'agent': agent, 'routeId': route_id, 'problem': 'duplicate route ID'})
                agent_rejected.append(route_id)
                continue
            missing_anchors = [leg[field] for leg in route.get('legs', []) for field in ('start', 'end') if leg.get(field) not in anchors]
            if missing_anchors:
                problems.append({'agent': agent, 'routeId': route_id,
                                 'problem': f'missing anchor references: {sorted(set(missing_anchors))}'})
                agent_rejected.append(route_id)
                continue
            route_ids.add(route_id)
            routes.append(route)
            agent_accepted.append(route_id)
            if research_status == 'needs-coordinator-decision':
                needs_decision.append(route_id)
        accepted.append({'agent': agent, 'routes': agent_accepted})
        rejected.append({'agent': agent, 'routes': agent_rejected})

    merged = dict(base)
    merged['name'] = 'Yosemite route-catalog expansion trial'
    merged['anchors'] = [anchors[key] for key in sorted(anchors)]
    merged['routes'] = routes
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(merged, indent=2, ensure_ascii=False) + '\n')

    report = {
        'status': 'pass' if not problems else 'fail',
        'fragmentCount': len(fragments),
        'baselineRouteCount': len(base.get('routes', [])),
        'mergedRouteCount': len(routes),
        'mergedAnchorCount': len(anchors),
        'accepted': accepted,
        'rejected': rejected,
        'needsCoordinatorDecision': needs_decision,
        'anchorConflicts': anchor_conflicts,
        'problems': problems,
    }
    args.report.parent.mkdir(parents=True, exist_ok=True)
    args.report.write_text(json.dumps(report, indent=2, sort_keys=True) + '\n')
    print(json.dumps(report, indent=2, sort_keys=True))
    return 0 if not problems else 1


if __name__ == '__main__':
    raise SystemExit(main())
