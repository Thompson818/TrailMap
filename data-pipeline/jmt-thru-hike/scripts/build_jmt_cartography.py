#!/usr/bin/env python3
"""Build the optional cartography/search preview artifact for the JMT pack.

This adapter reuses ``build_cartography_preview_features.py`` but uses the
exact corridor polygon rather than a rectangular box. In the pilot there is no
extra federal-boundary source: protected-area data already present in the
corridor-clipped OSM layers is used as-is, and boundary edge extraction is left
to a later source-review step.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

from shapely.geometry import shape
from shapely.ops import unary_union

PIPELINE_DIR = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(PIPELINE_DIR))
from build_cartography_preview_features import peak_features, preview_features, read_lines  # noqa: E402


def read_footprint(path: Path):
    data = json.loads(path.read_text(encoding='utf-8'))
    if data.get('type') == 'FeatureCollection':
        raw = [feature.get('geometry') for feature in data.get('features', [])]
    elif data.get('type') == 'Feature':
        raw = [data.get('geometry')]
    else:
        raw = [data]
    geometries = []
    for item in raw:
        if item:
            geom = shape(item)
            if geom.is_empty or not geom.is_valid:
                raise ValueError(f'invalid or empty footprint geometry in {path}')
            geometries.append(geom)
    if not geometries:
        raise ValueError(f'no footprint geometry in {path}')
    return unary_union(geometries)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--work', type=Path, required=True,
                        help='corridor-filtered geojsonl work directory')
    parser.add_argument('--footprint', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True,
                        help='cartography JSON output path')
    args = parser.parse_args()
    try:
        footprint = read_footprint(args.footprint)
        transport = list(read_lines(args.work / 'transportation.geojsonl'))
        places = list(read_lines(args.work / 'place.geojsonl'))
        water = list(read_lines(args.work / 'water.geojsonl'))
        land = list(read_lines(args.work / 'landcover.geojsonl'))
        data = preview_features(transport, places, water, (), land, (), footprint)
        data['peaks'] = peak_features(places, footprint)
        data['provenance'] = {
            'regionID': 'jmt-thru-hike',
            'footprint': str(args.footprint),
            'boundaryReviewStatus': 'pilot-uses-osm-corridor-layers-only; federal boundary source review pending',
        }
        args.output.parent.mkdir(parents=True, exist_ok=True)
        temporary = args.output.with_suffix('.json.tmp')
        temporary.write_text(json.dumps(data, separators=(',', ':'), ensure_ascii=False, allow_nan=False), encoding='utf-8')
        temporary.replace(args.output)
        print(json.dumps({
            'output': str(args.output),
            'bytes': args.output.stat().st_size,
            'trailFeatures': len(data['trails']['features']),
            'boundaryFeatures': len(data['boundaries']['features']),
            'searchEntries': len(data['search']),
            'peakFeatures': len(data['peaks']['features']) if isinstance(data.get('peaks'), dict) else len(data.get('peaks', [])),
        }, indent=2, sort_keys=True))
        return 0
    except (OSError, ValueError, json.JSONDecodeError) as exc:
        print(f'error: {exc}', file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main())
