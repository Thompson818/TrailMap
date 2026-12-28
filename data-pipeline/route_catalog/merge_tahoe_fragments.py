#!/usr/bin/env python3
"""Merge Tahoe trial lane fragments into one recipe document."""
from __future__ import annotations

import argparse
import json
from pathlib import Path


def load_json(path: Path):
    return json.loads(path.read_text())


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--fragments-root', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--exceptions-output', type=Path, required=True)
    parser.add_argument('--report-output', type=Path, required=True)
    args = parser.parse_args()

    routes = []
    exceptions = []
    agents = []
    seen = set()
    problems = []

    for fragment_path in sorted(args.fragments_root.glob('**/fragment.json')):
        agent = str(fragment_path.parent.relative_to(args.fragments_root))
        try:
            fragment = load_json(fragment_path)
        except Exception as exc:
            problems.append({'agent': agent, 'problem': f'JSON parse failed: {exc}'})
            continue
        fragment_routes = fragment.get('routes') if isinstance(fragment, dict) else None
        if not isinstance(fragment_routes, list):
            problems.append({'agent': agent, 'problem': 'missing routes array'})
            continue
        accepted = []
        for route in fragment_routes:
            route_id = route.get('id') if isinstance(route, dict) else None
            if route_id in seen:
                problems.append({'agent': agent, 'routeId': route_id, 'problem': 'duplicate route ID'})
                continue
            seen.add(route_id)
            routes.append(route)
            accepted.append(route_id)
        agents.append({'agent': agent, 'routes': accepted})

        exceptions_path = fragment_path.parent / 'exceptions.json'
        if exceptions_path.exists():
            try:
                lane_exceptions = load_json(exceptions_path)
                if isinstance(lane_exceptions, list):
                    exceptions.extend(lane_exceptions)
                else:
                    problems.append({'agent': agent, 'problem': 'exceptions.json is not a list'})
            except Exception as exc:
                problems.append({'agent': agent, 'problem': f'exceptions JSON parse failed: {exc}'})

    routes.sort(key=lambda route: route.get('id', ''))
    exceptions.sort(key=lambda item: (item.get('routeId', ''), item.get('code', '')))
    merged = {'schemaVersion': 1, 'routes': routes}
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(merged, indent=2, ensure_ascii=False, sort_keys=True) + '\n')
    args.exceptions_output.write_text(json.dumps(exceptions, indent=2, ensure_ascii=False, sort_keys=True) + '\n')
    report = {
        'status': 'pass' if not problems else 'fail',
        'agents': agents,
        'routeCount': len(routes),
        'exceptionCount': len(exceptions),
        'problems': problems,
    }
    args.report_output.write_text(json.dumps(report, indent=2, sort_keys=True) + '\n')
    print(json.dumps(report, indent=2, sort_keys=True))
    return 0 if not problems else 1


if __name__ == '__main__':
    raise SystemExit(main())
