#!/usr/bin/env python3
"""Build a cartography sidecar for a config-driven regional vector pack.

This is the generic form of the Tahoe/Glacier pilot in
build_cartography_preview_features.py. It reuses that module's label-carrier,
boundary-edge, search, and peak extraction logic against the staged Overpass
layer files produced by build_glacier_pmtiles.py.
"""
from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path

from shapely.geometry import box

sys.path.insert(0, str(Path(__file__).parent))
from build_cartography_preview_features import (  # noqa: E402
    preview_features, peak_features, read_collection, read_lines,
)

AGENCY_BY_DESIGNATION = {
    'WA': 'Wilderness',
    'SP': 'State Park',
    'NP': 'National Park',
    'NF': 'National Forest',
}


def boundary_features(path: Path):
    """Normalize authoritative protected-area polygons for preview_features."""
    results = []
    for feature in read_collection(path):
        props = dict(feature.get('properties') or {})
        name = props.get('name') or props.get('Unit_Nm') or props.get('UNIT_NAME') or props.get('Loc_Nm')
        if not name:
            continue
        agency = (props.get('agency') or AGENCY_BY_DESIGNATION.get(props.get('Des_Tp'))
                  or props.get('Mang_Name') or 'Park or reserve')
        results.append({
            'type': 'Feature',
            'properties': {'name': name, 'agency': agency},
            'geometry': feature['geometry'],
        })
    if not results:
        raise ValueError(f'no usable named boundary features in {path}')
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--work', type=Path, required=True,
                        help='staged vector work directory containing transportation/place/water/landcover geojsonl')
    parser.add_argument('--boundary-source', type=Path, required=True,
                        help='authoritative boundary polygon GeoJSON')
    parser.add_argument('--bounds', required=True, help='west,south,east,north advertised coverage')
    parser.add_argument('--output', type=Path, required=True, help='cartography JSON output path')
    args = parser.parse_args()

    west, south, east, north = (float(value) for value in args.bounds.split(','))
    footprint = box(west, south, east, north)
    work = args.work
    transport = read_lines(work / 'transportation.geojsonl')
    places_path = work / 'place.geojsonl'
    places = read_lines(places_path)
    water = read_lines(work / 'water.geojsonl')
    land = read_lines(work / 'landcover.geojsonl')
    data = preview_features(transport, places, water, (), land,
                            boundary_features(args.boundary_source), footprint)
    # Keep named peaks even when vector-tile thinning drops them; Glacier uses
    # the same optional section and both clients tolerate its presence.
    places_again = read_lines(places_path)
    data['peaks'] = peak_features(places_again, footprint)
    data['metadata'] = {
        'schemaVersion': 1,
        'generatedAt': time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()),
        'bounds': [west, south, east, north],
        'boundarySource': str(args.boundary_source),
    }

    args.output.parent.mkdir(parents=True, exist_ok=True)
    temporary = args.output.with_suffix(args.output.suffix + '.tmp')
    with temporary.open('w') as stream:
        json.dump(data, stream, separators=(',', ':'))
    temporary.replace(args.output)
    print(f'Wrote {args.output}: {len(data["trails"]["features"])} trail lines, '
          f'{len(data["boundaries"]["features"])} boundary lines, {len(data["search"])} search entries, '
          f'{len(data["peaks"]["features"])} peaks')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
