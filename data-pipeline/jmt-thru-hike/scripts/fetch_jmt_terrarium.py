#!/usr/bin/env python3
"""Fetch the shared rectangular Terrarium z13 cache for the JMT build.

This wrapper exists so terrain, contours and elevation can consume one pinned
processing-bbox source instead of downloading the same tile mosaic three times.
It performs network access only when explicitly run and never runs implicitly
during offline validation.
"""
from __future__ import annotations

import argparse
import json
import sqlite3
import sys
from pathlib import Path

PIPELINE_DIR = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(PIPELINE_DIR))
from build_region_contours_from_terrarium import make_download_mbtiles  # noqa: E402


def parse_bounds(value: str) -> tuple[float, float, float, float]:
    parts = [float(part) for part in value.split(',')]
    if len(parts) != 4:
        raise argparse.ArgumentTypeError('bounds must be west,south,east,north')
    west, south, east, north = parts
    if not west < east or not south < north:
        raise argparse.ArgumentTypeError('invalid bounds')
    return west, south, east, north


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--processing-bounds', type=parse_bounds, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--reuse', action='store_true', help='reuse a non-empty existing cache')
    args = parser.parse_args()
    try:
        if args.reuse and args.output.is_file() and args.output.stat().st_size > 0:
            expected = ','.join(str(v) for v in args.processing_bounds)
            with sqlite3.connect(args.output) as db:
                row = db.execute("SELECT value FROM metadata WHERE name='bounds'").fetchone()
            stored = row[0] if row else None
            if stored != expected:
                raise ValueError(
                    f'existing Terrarium cache bounds {stored!r} do not match requested {expected!r}; '
                    'move/delete it or use a width-specific cache path before rerunning'
                )
            report = {
                'output': str(args.output),
                'bytes': args.output.stat().st_size,
                'processingBounds': list(args.processing_bounds),
                'sourceZoom': 13,
                'reused': True,
            }
            print(json.dumps(report, indent=2, sort_keys=True))
            return 0
        if args.output.exists():
            raise ValueError(f'output already exists and was not validated for reuse: {args.output}')
        make_download_mbtiles(args.output, args.processing_bounds)
        report = {
            'output': str(args.output),
            'bytes': args.output.stat().st_size,
            'processingBounds': list(args.processing_bounds),
            'sourceZoom': 13,
        }
        print(json.dumps(report, indent=2, sort_keys=True))
        return 0
    except (OSError, RuntimeError, ValueError, sqlite3.Error) as exc:
        print(f'error: {exc}', file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main())
