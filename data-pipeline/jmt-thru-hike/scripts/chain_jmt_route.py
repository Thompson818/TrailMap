#!/usr/bin/env python3
"""Chain the unordered pinned JMT GPX fragments into hiking-order geometry.

The Long Hikes GPX publication preserves OSM relation 1244828 as 94 connected
way fragments but not as a serialized navigation track. This utility chains
endpoint-touching fragments, orients them from Happy Isles toward Mount
Whitney, and writes audit GeoJSON. It intentionally does **not** publish a
schema-v2 ``routes.sqlite``: that step needs the final routing/elevation
artifacts, dependency hashes, elevation profile generation, and route-content
approval.

Uses only the Python standard library and performs no network access.
"""
from __future__ import annotations

import argparse
import json
import math
import sys
import xml.etree.ElementTree as ET
from collections import defaultdict
from pathlib import Path

EARTH_RADIUS_METERS = 6_371_008.8
HAPPY_ISLES = (-119.557779, 37.732821)
WHITNEY = (-118.292138, 36.578590)


def local_name(tag: str) -> str:
    return tag.rsplit('}', 1)[-1]


def parse_gpx(path: Path) -> list[list[list[float]]]:
    root = ET.parse(path).getroot()
    segments = []
    for segment in root.iter():
        if local_name(segment.tag) != 'trkseg':
            continue
        coords = []
        for point in segment.iter():
            if local_name(point.tag) != 'trkpt':
                continue
            try:
                lon = float(point.attrib['lon'])
                lat = float(point.attrib['lat'])
            except (KeyError, ValueError):
                continue
            if math.isfinite(lon) and math.isfinite(lat):
                coords.append([round(lon, 6), round(lat, 6)])
        if len(coords) >= 2:
            segments.append(coords)
    if not segments:
        raise ValueError(f'no usable track segments in {path}')
    return segments


def key(coord: list[float]) -> tuple[float, float]:
    return round(coord[0], 6), round(coord[1], 6)


def haversine_m(a: list[float], b: list[float]) -> float:
    lat1 = math.radians(a[1])
    lat2 = math.radians(b[1])
    dlat = lat2 - lat1
    dlon = math.radians(b[0] - a[0])
    h = math.sin(dlat / 2) ** 2 + math.cos(lat1) * math.cos(lat2) * math.sin(dlon / 2) ** 2
    return 2 * EARTH_RADIUS_METERS * math.asin(math.sqrt(min(1.0, max(0.0, h))))


def distance_m(a: tuple[float, float], b: tuple[float, float]) -> float:
    return haversine_m([a[0], a[1]], [b[0], b[1]])


def chain_segments(segments: list[list[list[float]]], start=HAPPY_ISLES) -> tuple[list[list[float]], dict]:
    endpoint_degree = defaultdict(int)
    endpoint_to_segments = defaultdict(list)
    for index, segment in enumerate(segments):
        for endpoint in (key(segment[0]), key(segment[-1])):
            endpoint_degree[endpoint] += 1
            endpoint_to_segments[endpoint].append(index)

    terminals = [endpoint for endpoint, degree in endpoint_degree.items() if degree == 1]
    if len(terminals) != 2:
        raise ValueError(f'expected exactly two degree-one endpoints, found {len(terminals)}')
    start_key = min(terminals, key=lambda endpoint: distance_m(endpoint, start))
    if distance_m(start_key, start) > 250:
        raise ValueError(f'nearest start endpoint {start_key} is {distance_m(start_key, start):.1f} m from Happy Isles')

    unused = set(range(len(segments)))
    first_candidates = endpoint_to_segments[start_key]
    if len(first_candidates) != 1:
        raise ValueError('start endpoint is not unique; refusing to guess through a branch')
    first_index = first_candidates[0]
    first = segments[first_index]
    if key(first[-1]) == start_key:
        first = list(reversed(first))
    elif key(first[0]) != start_key:
        raise ValueError('start segment does not touch the selected start endpoint')
    chain = list(first)
    unused.remove(first_index)
    segment_order = [first_index]

    while unused:
        end = key(chain[-1])
        candidates = [index for index in endpoint_to_segments[end] if index in unused]
        if len(candidates) != 1:
            raise ValueError(
                f'chain stopped at {end}: expected one unused continuation, found {len(candidates)} '
                f'with {len(unused)} segments remaining'
            )
        index = candidates[0]
        segment = segments[index]
        if key(segment[0]) == end:
            oriented = segment
        elif key(segment[-1]) == end:
            oriented = list(reversed(segment))
        else:
            raise ValueError(f'segment {index} was indexed at {end} but no endpoint matches')
        chain.extend(oriented[1:])
        segment_order.append(index)
        unused.remove(index)

    stats = {
        'segmentCount': len(segments),
        'sourcePointCount': sum(len(segment) for segment in segments),
        'chainedPointCount': len(chain),
        'chainLengthMeters': sum(haversine_m(a, b) for a, b in zip(chain, chain[1:])),
        'segmentOrder': segment_order,
        'start': {'lon': chain[0][0], 'lat': chain[0][1]},
        'end': {'lon': chain[-1][0], 'lat': chain[-1][1]},
        'endDistanceToWhitneyMeters': distance_m(key(chain[-1]), WHITNEY),
    }
    return chain, stats


def write_json(path: Path, value) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2, ensure_ascii=False, sort_keys=True, allow_nan=False) + '\n', encoding='utf-8')


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--gpx', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    try:
        segments = parse_gpx(args.gpx)
        chain, stats = chain_segments(segments)
        if stats['endDistanceToWhitneyMeters'] > 250:
            raise ValueError(
                f'chained endpoint is {stats["endDistanceToWhitneyMeters"]:.1f} m from the expected Mount Whitney endpoint'
            )
        west = min(coord[0] for coord in chain)
        south = min(coord[1] for coord in chain)
        east = max(coord[0] for coord in chain)
        north = max(coord[1] for coord in chain)
        feature = {
            'type': 'Feature',
            'properties': {
                'id': 'john-muir-trail',
                'name': 'John Muir Trail',
                'osmRelation': 1244828,
                'direction': 'Happy Isles to Mount Whitney',
                'attribution': 'OpenStreetMap contributors',
                'license': 'ODbL-1.0',
                'reviewStatus': 'geometry-chained-for-pilot-review-not-editorially-approved',
                'lengthMeters': round(stats['chainLengthMeters'], 1),
            },
            'geometry': {'type': 'LineString', 'coordinates': chain},
        }
        write_json(args.output / 'jmt-ordered-centerline.geojson', {
            'type': 'FeatureCollection',
            'features': [feature],
        })
        stats['bounds'] = {'west': west, 'south': south, 'east': east, 'north': north}
        write_json(args.output / 'jmt-chain-report.json', stats)
        print(json.dumps(stats, indent=2, sort_keys=True))
        return 0
    except (OSError, ET.ParseError, ValueError) as exc:
        print(f'error: {exc}', file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main())
