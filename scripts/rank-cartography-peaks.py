"""Build named peak anchors using local terrain relief, not absolute height."""
import argparse
import json
import math
import runpy
import sqlite3
from pathlib import Path


def rank_peaks(places, elevation, bounds, sample):
    west, south, east, north = bounds
    peaks = []
    for line in places:
        feature = json.loads(line)
        props = feature['properties']
        if props.get('kind') != 'peak' or not str(props.get('name', '')).strip():
            continue
        lon, lat = feature['geometry']['coordinates']
        if not (west <= lon <= east and south <= lat <= north):
            continue

        # Fixed ground distances keep the ranking independent of tile/viewport boundaries.
        meters_per_lon = 111320 * math.cos(math.radians(lat))
        ring = [(lon + r * math.cos(a) / meters_per_lon, lat + r * math.sin(a) / 111320)
                for r in (500, 1000, 2000) for a in (i * math.tau / 16 for i in range(16))]
        summit, *surroundings = sample(elevation, [(lon, lat), *ring])
        heights = sorted(height for height in surroundings if height is not None)
        properties = {key: props[key] for key in ('kind', 'name', 'ele') if key in props}
        if summit is not None and len(heights) >= 36:
            # The lower quartile captures cliffs/domes without letting one deep pixel dominate.
            properties['local_relief_m'] = round(max(0, summit - heights[len(heights) // 4]))
        peaks.append({'type': 'Feature', 'geometry': feature['geometry'], 'properties': properties})
    return {'type': 'FeatureCollection', 'features': peaks}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('places', type=Path, help='Named place extract (GeoJSON Lines)')
    parser.add_argument('pack', type=Path, help='Pack containing coverage.json and elevation.sqlite')
    parser.add_argument('sidecar', type=Path, help='Existing cartography JSON to update')
    args = parser.parse_args()
    sample = runpy.run_path(str(Path(__file__).with_name('serve-tahoe-web.py')))['sample']
    bounds = json.loads((args.pack / 'coverage.json').read_text())['bounds']
    sidecar = json.loads(args.sidecar.read_text())
    elevation = (args.pack / 'elevation.sqlite').resolve().as_uri()
    with args.places.open() as places, sqlite3.connect(elevation + '?mode=ro', uri=True) as db:
        sidecar['peaks'] = rank_peaks(places, db, bounds, sample)
    if not sidecar['peaks']['features']:
        parser.error('no named peaks within pack coverage; sidecar not updated')
    args.sidecar.write_text(json.dumps(sidecar, separators=(',', ':')) + '\n')


if __name__ == '__main__':
    main()
