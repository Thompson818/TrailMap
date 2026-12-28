#!/usr/bin/env python3
"""Build the cached Yosemite OSM route-catalog index."""
import json
from pathlib import Path

from osm_index import build_index

BBOX = (-119.66, 37.69, -119.27, 37.94)
ROOT = Path(__file__).resolve().parents[2]
PBF = ROOT / 'data-pipeline/build/tahoe-dev/california.osm.pbf'
OUT = ROOT / 'data-pipeline/build/yosemite-route-catalog/yosemite-osm-index.pkl.gz'


def main():
    index, metrics = build_index(PBF, BBOX, OUT, workers=8, refresh=True)
    print(json.dumps(metrics, indent=2))
    print('relations')
    for rid, relation in sorted(index['relations'].items(), key=lambda item: item[1]['tags'].get('name', '')):
        print(rid, relation['tags'].get('name'), relation['retainedWayCount'], len(relation['members']))
    print('poi matches')
    for query in ['Happy Isles', 'Half Dome', 'Nevada Fall', 'Vernal Fall', 'Cathedral',
                  'Four Mile', 'Glacier Point', 'Tuolumne Meadows Visitor']:
        matches = []
        for poi in index['pois']:
            if query.lower() in poi['tags'].get('name', '').lower():
                matches.append((poi['id'], poi['lon'], poi['lat'], poi['tags']))
        print(query, matches[:8])
    print('way matches')
    for query in ['Cathedral', 'Four Mile', 'Mist Trail', 'John Muir', 'Nevada', 'Vernal', 'Happy Isles']:
        matches = []
        for way_id, way in index['ways'].items():
            if query.lower() in way['tags'].get('name', '').lower():
                matches.append((way_id, way['tags'].get('name'), way['tags'].get('highway'), len(way['refs'])))
        print(query, matches[:20], 'count', len(matches))


if __name__ == '__main__':
    main()
