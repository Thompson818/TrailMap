"""Rebuild TrailMap/TahoeDevelopment/places.sqlite for the expanded Tahoe pack.

The shipped `base.pmtiles` (bounds -120.455,38.71 -> -119.915,39.15, z6-15)
was tiled from the named GeoJSON staging files in
`data-pipeline/build/tahoe-pmtiles/work/` (verified via the pmtiles
`generator_options` metadata, which references that work directory). Those
files already contain every searchable named feature merged before tiling:

* `place.geojson` — OSM named nodes (towns, peaks, viewpoints, springs,
  trailheads, campsites) plus USGS GNIS summits appended by
  `build_tahoe_pmtiles.add_authoritative_labels()`.
* `water.geojson` — named OSM waterways/polygons plus USGS NHD named
  waterbodies (lakes/reservoirs) and GNIS hydro lines appended by the same
  step.

This script re-reads those staged files (the most reliable path — the exact
features that were tiled, no network re-query needed), computes a
representative coordinate for each feature (point coordinate, line midpoint
vertex, polygon exterior-ring centroid), dedupes by normalized name keeping
the most important feature, and writes `places.sqlite` with the exact schema
and `normalize_place` logic used by `compact_tahoe_pack.py`.

`terrain.pmtiles` and `contours.pmtiles` still cover only the old extent;
this index intentionally covers the new base.pmtiles bounds only.
"""
import argparse
import json
import math
import sqlite3
import unicodedata
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_WORK = ROOT / 'data-pipeline' / 'build' / 'tahoe-pmtiles' / 'work'
DEFAULT_OUTPUT = ROOT / 'TrailMap' / 'TahoeDevelopment' / 'places.sqlite'
# Matches build_tahoe_pmtiles.BOUNDS for the expanded named build.
PACK_BOUNDS = (-120.455, 38.71, -119.915, 39.15)

# Importance used when two features share a normalized name. Higher wins.
KIND_PRIORITY = {
    'place': 60,        # towns / localities / neighbourhoods
    'peak': 50,         # summits, OSM natural=peak
    'saddle': 45,
    'water': 40,        # named lake / reservoir polygon
    'river': 35,
    'valley': 30,
    'ridge': 30,
    'stream': 25,
    'range': 25,
    'basin': 25,
    'flat': 25,
    'viewpoint': 20,
    'campsite': 15,
    'trailhead': 15,
    'spring': 15,
    'toilet': 10,
}
SOURCE_PRIORITY = {'USGS NHD': 5, 'USGS GNIS': 5}
GEOMETRY_PRIORITY = {'Polygon': 3, 'MultiPolygon': 3, 'Point': 2, 'MultiPoint': 2,
                     'LineString': 1, 'MultiLineString': 1}


def normalize_place(name):
    """Identical to compact_tahoe_pack.normalize_place — keep in sync."""
    folded = unicodedata.normalize('NFKD', name)
    folded = ''.join(char for char in folded if not unicodedata.combining(char))
    return ' '.join(''.join(char.lower() if char.isalnum() else ' ' for char in folded).split())


def each_position(coords):
    """Yield every [lon, lat] position inside arbitrarily nested GeoJSON coords."""
    if (isinstance(coords, list) and len(coords) >= 2
            and isinstance(coords[0], (int, float)) and isinstance(coords[1], (int, float))):
        yield coords
    elif isinstance(coords, list):
        for part in coords:
            yield from each_position(part)


def representative_point(geometry):
    """Return (lon, lat) representative of a feature geometry, or None."""
    if not isinstance(geometry, dict):
        return None
    gtype = geometry.get('type')
    coords = geometry.get('coordinates')
    points = list(each_position(coords)) if coords else []
    if not points:
        return None
    if gtype in ('Point', 'MultiPoint'):
        return float(points[0][0]), float(points[0][1])
    if gtype in ('LineString', 'MultiLineString'):
        # Middle vertex of the longest linear part is a stable label anchor.
        if gtype == 'LineString':
            pick = points[len(points) // 2]
        else:
            # Choose midpoint of the longest part.
            best = []
            for part in coords:
                flat = list(each_position(part))
                if len(flat) > len(best):
                    best = flat
            pick = best[len(best) // 2] if best else points[len(points) // 2]
        return float(pick[0]), float(pick[1])
    if gtype in ('Polygon', 'MultiPolygon'):
        # Centroid of the exterior ring vertices (cheap, good enough for labels).
        if gtype == 'Polygon':
            ring = coords[0] if coords else []
        else:
            ring = max((poly[0] for poly in coords if poly), key=len, default=[])
        ring_points = [p for p in ring if isinstance(p, list) and len(p) >= 2
                       and isinstance(p[0], (int, float))]
        if not ring_points:
            ring_points = points
        lon = sum(p[0] for p in ring_points) / len(ring_points)
        lat = sum(p[1] for p in ring_points) / len(ring_points)
        return float(lon), float(lat)
    return None


def water_kind(properties, geometry):
    gtype = (geometry or {}).get('type', '')
    if gtype in ('Polygon', 'MultiPolygon'):
        return 'water'
    waterway = properties.get('waterway')
    if waterway == 'river':
        return 'river'
    if waterway == 'canal':
        return 'stream'
    return 'stream'


def iter_features(work):
    """Yield (name, kind, source, geometry) for every named staged feature."""
    place_path = work / 'place.geojson'
    if place_path.is_file():
        with place_path.open() as handle:
            for line in handle:
                line = line.strip()
                if not line:
                    continue
                feature = json.loads(line)
                props = feature.get('properties') or {}
                name = props.get('name')
                if not name:
                    continue
                yield name, props.get('kind') or 'place', props.get('source'), feature.get('geometry')
    water_path = work / 'water.geojson'
    if water_path.is_file():
        with water_path.open() as handle:
            for line in handle:
                line = line.strip()
                if not line:
                    continue
                feature = json.loads(line)
                props = feature.get('properties') or {}
                name = props.get('name')
                if not name:
                    continue
                yield name, water_kind(props, feature.get('geometry')), props.get('source'), feature.get('geometry')


def in_bounds(lon, lat, bounds):
    west, south, east, north = bounds
    return west <= lon <= east and south <= lat <= north


def rank(candidate):
    """Higher is better: kind importance, then federal source, then geometry."""
    _name, kind, source, geometry = candidate
    gtype = (geometry or {}).get('type', '')
    return (KIND_PRIORITY.get(kind, 10),
            SOURCE_PRIORITY.get(source, 0),
            GEOMETRY_PRIORITY.get(gtype, 0))


def build_places(work, bounds):
    best = {}
    counts = {'features': 0, 'outside': 0}
    for name, kind, source, geometry in iter_features(work):
        point = representative_point(geometry)
        if point is None:
            continue
        lon, lat = point
        if not in_bounds(lon, lat, bounds):
            counts['outside'] += 1
            continue
        name = str(name).strip()
        normalized = normalize_place(name)
        if not name or not normalized:
            continue
        counts['features'] += 1
        candidate = (name, kind, source, geometry)
        current = best.get(normalized)
        if current is None:
            best[normalized] = (name, kind, source, geometry, lon, lat)
            continue
        # Keep the more important feature; tie-break on shorter display name.
        if rank(candidate) > rank(current[:4]) or (
                rank(candidate) == rank(current[:4]) and len(name) < len(current[0])):
            best[normalized] = (name, kind, source, geometry, lon, lat)
    rows = [(name, normalized, lon, lat)
            for normalized, (name, _kind, _source, _geom, lon, lat) in best.items()]
    rows.sort(key=lambda row: (row[1], row[0]))
    return rows, counts


def write_sqlite(rows, output):
    output.parent.mkdir(parents=True, exist_ok=True)
    tmp = output.with_suffix('.building.sqlite')
    tmp.unlink(missing_ok=True)
    writer = sqlite3.connect(tmp)
    try:
        writer.executescript('''
            CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
            CREATE TABLE places(id INTEGER PRIMARY KEY, name TEXT NOT NULL,
                normalized TEXT NOT NULL, lon REAL NOT NULL, lat REAL NOT NULL);
            CREATE INDEX places_normalized ON places(normalized);
            CREATE INDEX places_name ON places(name);
        ''')
        writer.execute("INSERT INTO meta VALUES('schemaVersion','1')")
        writer.executemany('INSERT INTO places(name,normalized,lon,lat) VALUES(?,?,?,?)', rows)
        writer.commit()
        assert writer.execute('PRAGMA quick_check').fetchone() == ('ok',)
    finally:
        writer.close()
    tmp.replace(output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--work', type=Path, default=DEFAULT_WORK,
                        help='Staged GeoJSON work directory (default: %(default)s)')
    parser.add_argument('--output', type=Path, default=DEFAULT_OUTPUT,
                        help='places.sqlite target (default: %(default)s)')
    parser.add_argument('--west', type=float, default=PACK_BOUNDS[0])
    parser.add_argument('--south', type=float, default=PACK_BOUNDS[1])
    parser.add_argument('--east', type=float, default=PACK_BOUNDS[2])
    parser.add_argument('--north', type=float, default=PACK_BOUNDS[3])
    args = parser.parse_args()

    bounds = (args.west, args.south, args.east, args.north)
    rows, counts = build_places(args.work, bounds)
    write_sqlite(rows, args.output)
    size = args.output.stat().st_size
    print(f'{counts["features"]} named features -> {len(rows)} deduped places '
          f'({counts["outside"]} outside pack bounds)')
    print(f'wrote {args.output} ({size:,} bytes)')


if __name__ == '__main__':
    main()
