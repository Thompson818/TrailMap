#!/usr/bin/env python3
"""Append a wall-clock timing event to a JSONL file."""
import argparse
import json
from datetime import datetime, timezone
from pathlib import Path


def parse_time(value):
    if not value:
        return datetime.now(timezone.utc).isoformat(timespec='seconds').replace('+00:00', 'Z')
    parsed = datetime.fromisoformat(value.replace('Z', '+00:00'))
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone.utc)
    return parsed.astimezone(timezone.utc).isoformat(timespec='seconds').replace('+00:00', 'Z')


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('log', type=Path)
    parser.add_argument('--actor', required=True)
    parser.add_argument('--route-id', default='batch')
    parser.add_argument('--category', required=True)
    parser.add_argument('--start-utc')
    parser.add_argument('--end-utc')
    parser.add_argument('--notes', default='')
    args = parser.parse_args()
    event = {
        'actor': args.actor,
        'routeId': args.route_id,
        'category': args.category,
        'startUtc': parse_time(args.start_utc),
        'endUtc': parse_time(args.end_utc),
        'notes': args.notes,
    }
    args.log.parent.mkdir(parents=True, exist_ok=True)
    with args.log.open('a') as handle:
        handle.write(json.dumps(event, sort_keys=True) + '\n')


if __name__ == '__main__':
    main()
