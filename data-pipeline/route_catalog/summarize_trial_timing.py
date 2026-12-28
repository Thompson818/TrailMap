#!/usr/bin/env python3
"""Summarize JSONL wall-clock timing events for a route-catalog trial."""
import argparse
import json
import math
import statistics
from datetime import datetime, timezone
from pathlib import Path


def parse_time(value):
    return datetime.fromisoformat(value.replace('Z', '+00:00'))


def seconds(event):
    start = parse_time(event['startUtc'])
    end = parse_time(event['endUtc'])
    return max(0.0, (end - start).total_seconds())


def percentile(values, p):
    if not values:
        return None
    ordered = sorted(values)
    index = min(len(ordered) - 1, max(0, math.ceil(p / 100 * len(ordered)) - 1))
    return ordered[index]


def summarize(values):
    if not values:
        return {'count': 0, 'totalSeconds': 0.0}
    return {
        'count': len(values),
        'totalSeconds': round(sum(values), 3),
        'meanSeconds': round(statistics.mean(values), 3),
        'medianSeconds': round(statistics.median(values), 3),
        'p80Seconds': round(percentile(values, 80), 3),
        'p95Seconds': round(percentile(values, 95), 3),
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('events', nargs='+', type=Path)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()

    by_category = {}
    by_route = {}
    invalid = []
    event_count = 0
    for path in args.events:
        for line_number, line in enumerate(path.read_text().splitlines(), 1):
            if not line.strip():
                continue
            event_count += 1
            try:
                event = json.loads(line)
                duration = seconds(event)
            except Exception as exc:
                invalid.append({'file': str(path), 'line': line_number, 'error': str(exc)})
                continue
            category = event.get('category', 'unknown')
            route_id = event.get('routeId', 'batch')
            by_category.setdefault(category, []).append(duration)
            by_route.setdefault(route_id, []).append(duration)

    result = {
        'eventCount': event_count,
        'invalidEvents': invalid,
        'byCategory': {key: summarize(values) for key, values in sorted(by_category.items())},
        'byRoute': {key: summarize(values) for key, values in sorted(by_route.items())},
    }
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(result, indent=2, sort_keys=True) + '\n')
    print(json.dumps(result, indent=2, sort_keys=True))


if __name__ == '__main__':
    main()
