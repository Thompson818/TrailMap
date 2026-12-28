#!/usr/bin/env python3
"""Fetch and cache one bulk OSM extract for the Yosemite route-catalog pilot.

This is intentionally one regional extraction, not one request per hike. It is
used as the fast prototype extractor while the slower direct-PBF extractor is
evaluated separately. The cached output has the same shape as osm_index.py.
"""
from __future__ import annotations

import argparse
import gzip
import json
import pickle
import time
import urllib.parse
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OUT_DIR = ROOT / 'data-pipeline/build/yosemite-route-catalog'
RAW = OUT_DIR / 'yosemite-overpass.json'
INDEX = OUT_DIR / 'yosemite-osm-index.pkl.gz'
BBOX = (-119.66, 37.69, -119.27, 37.94)

QUERY = '''[out:json][timeout:180];
(
  way["highway"](37.69,-119.66,37.94,-119.27);
  way["natural"="water"]["name"](37.69,-119.66,37.94,-119.27);
  relation["natural"="water"]["name"](37.69,-119.66,37.94,-119.27);
  node["highway"="trailhead"](37.69,-119.66,37.94,-119.27);
  node["natural"~"^(peak|water|saddle|waterfall)$"](37.69,-119.66,37.94,-119.27);
  node["waterway"="waterfall"](37.69,-119.66,37.94,-119.27);
  node["tourism"~"^(camp_site|viewpoint|information)$"](37.69,-119.66,37.94,-119.27);
  node["amenity"="visitor_centre"](37.69,-119.66,37.94,-119.27);
  relation["type"="route"]["route"~"^(hiking|foot)$"](37.69,-119.66,37.94,-119.27);
)->.items;
(.items; >;);
out body;
'''


def member_type(value):
    return {'node': 'n', 'way': 'w', 'relation': 'r'}.get(value, value)


def convert(raw_path: Path, output: Path, fetch_metrics):
    document = json.loads(raw_path.read_text())
    nodes = {}
    pois = []
    ways = {}
    relations = {}
    for element in document['elements']:
        if element['type'] == 'node':
            lon = round(element['lon'], 7)
            lat = round(element['lat'], 7)
            nodes[element['id']] = (lon, lat)
            tags = element.get('tags', {})
            if tags:
                pois.append({'id': element['id'], 'lon': lon, 'lat': lat, 'tags': tags})
        elif element['type'] == 'way':
            ways[element['id']] = {
                'refs': list(element.get('nodes', [])),
                'tags': element.get('tags', {}),
                'version': element.get('version'),
                'timestamp': element.get('timestamp'),
            }
        elif element['type'] == 'relation':
            relations[element['id']] = {
                'tags': element.get('tags', {}),
                'members': [{'type': member_type(member['type']), 'ref': member['ref'],
                             'role': member.get('role', '')}
                            for member in element.get('members', [])],
                'version': element.get('version'),
                'timestamp': element.get('timestamp'),
            }
    way_relation_ids = {}
    relevant_relations = {}
    for relation_id, relation in relations.items():
        retained = []
        for member in relation['members']:
            if member['type'] == 'w' and member['ref'] in ways:
                retained.append(member['ref'])
                way_relation_ids.setdefault(member['ref'], set()).add(relation_id)
        relation['retainedWayCount'] = len(retained)
        # Water relations do not have route tags; retain only route relations in
        # the relation registry used for routing. Water geometry remains in ways.
        if relation['tags'].get('type') == 'route':
            relevant_relations[relation_id] = relation

    index = {
        'key': {'schemaVersion': 2, 'source': 'overpass', 'bbox': list(BBOX),
                'timestamp': document.get('osm3s', {}).get('timestamp_osm_base')},
        'bbox': list(BBOX),
        'nodes': nodes,
        'pois': pois,
        'ways': ways,
        'relations': relevant_relations,
        'wayRelations': {str(way_id): sorted(ids) for way_id, ids in way_relation_ids.items()},
        'source': {
            'path': str(raw_path),
            'attribution': '© OpenStreetMap contributors',
            'license': 'ODbL-1.0',
            'overpassTimestamp': document.get('osm3s', {}).get('timestamp_osm_base'),
            'copyright': document.get('osm3s', {}).get('copyright'),
        },
        'scanCounts': {
            'retainedNodes': len(nodes),
            'retainedWays': len(ways),
            'relevantRelations': len(relevant_relations),
            'pois': len(pois),
        },
        'fetchMetrics': fetch_metrics,
    }
    output.parent.mkdir(parents=True, exist_ok=True)
    with gzip.open(output, 'wb') as stream:
        pickle.dump(index, stream, protocol=4)
    return index


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--raw', type=Path, default=RAW)
    parser.add_argument('--output', type=Path, default=INDEX)
    parser.add_argument('--refresh', action='store_true')
    args = parser.parse_args()
    started = time.perf_counter()
    if args.refresh or not args.raw.exists():
        request = urllib.request.Request(
            'https://overpass-api.de/api/interpreter',
            data=urllib.parse.urlencode({'data': QUERY}).encode(),
            headers={'User-Agent': 'TrailMap Yosemite route-catalog pilot'},
        )
        with urllib.request.urlopen(request, timeout=240) as response:
            data = response.read()
        args.raw.parent.mkdir(parents=True, exist_ok=True)
        args.raw.write_bytes(data)
        query_seconds = time.perf_counter() - started
        downloaded = len(data)
    else:
        query_seconds = 0.0
        downloaded = 0
    convert_started = time.perf_counter()
    metrics = {'overpassQuerySeconds': query_seconds, 'downloadedBytes': downloaded,
                   'rawBytes': args.raw.stat().st_size}
    index = convert(args.raw, args.output, metrics)
    metrics['convertSeconds'] = time.perf_counter() - convert_started
    metrics['totalSeconds'] = time.perf_counter() - started
    metrics['indexBytes'] = args.output.stat().st_size
    metrics['counts'] = index['scanCounts']
    (args.output.parent / 'overpass-index-metrics.json').write_text(json.dumps(metrics, indent=2, sort_keys=True) + '\n')
    print(json.dumps(metrics, indent=2, sort_keys=True))


if __name__ == '__main__':
    main()
