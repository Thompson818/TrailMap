#!/usr/bin/env python3
"""Build graph.sqlite + places.sqlite for Glacier National Park.

Reuses the exact schemas the iOS app reads (see TrailMap/TahoeRouting.swift,
compact_tahoe_pack.py):

  graph.sqlite:  meta / nodes(id,lonMicro,latMicro) / edges(id,a,b,flags,meters)
                 / edgeCells(cellX,cellY,edgeID), cell size 0.001 degrees.
                 flags bit1 = a->b routable, bit2 = b->a routable.
  places.sqlite: meta / places(id,name,normalized,lon,lat) with the same
                 normalize_place folding as compact_tahoe_pack.py.

Input: the staged Overpass work files in build/glacier/work/*.geojsonl produced
by build_glacier_pmtiles.py (full-resolution OSM way geometry, original tags).
Routable ways: the same highway classes as the Tahoe graph builder
(path/footway/track/bridleway/steps/pedestrian/cycleway + road classes),
with identical foot/access/oneway:foot permission logic. Connectivity is derived
from shared rounded coordinates, exactly like the USFS adapter in
build_tahoe_development.py.

Usage:
  python3 build_glacier_graph.py \
    --work build/glacier/work --output build/glacier \
    --bounds -114.25,48.40,-113.12,49.02
"""
from __future__ import annotations
import argparse
import hashlib
import json
import math
import sqlite3
import unicodedata
from pathlib import Path

CELL_DEGREES = 0.001
EARTH_RADIUS_METERS = 6_371_000.0

TRAILS = {'path', 'footway', 'track', 'bridleway', 'steps', 'pedestrian', 'cycleway'}
ROADS = {'living_street', 'service', 'residential', 'unclassified', 'tertiary',
         'secondary', 'primary', 'road'}


def normalize_place(name):
    """Identical to compact_tahoe_pack.normalize_place — keep in sync."""
    folded = unicodedata.normalize('NFKD', name)
    folded = ''.join(char for char in folded if not unicodedata.combining(char))
    return ' '.join(''.join(char.lower() if char.isalnum() else ' ' for char in folded).split())


def haversine(a, b):
    lat1, lat2 = math.radians(a[1]), math.radians(b[1])
    dlat = lat2 - lat1
    dlon = math.radians(b[0] - a[0])
    h = math.sin(dlat / 2) ** 2 + math.cos(lat1) * math.cos(lat2) * math.sin(dlon / 2) ** 2
    return 2 * EARTH_RADIUS_METERS * math.asin(math.sqrt(min(1.0, max(0.0, h))))


def iter_lines(path):
    with open(path) as handle:
        for line in handle:
            line = line.strip()
            if not line:
                continue
            yield json.loads(line)


def line_coordinate_parts(geometry: dict) -> list[list]:
    """Return line coordinate lists, preserving MultiLineString parts.

    Boundary/corridor clipping can split one OSM way into disjoint parts.  The
    original rectangular Glacier inputs were usually simple LineStrings, but
    treating a MultiLineString as one continuous coordinate list would create a
    false routable edge across the gap (and dropping it would lose connectivity).
    """
    geom_type = geometry.get('type')
    if geom_type == 'LineString':
        return [geometry.get('coordinates') or []]
    if geom_type == 'MultiLineString':
        return geometry.get('coordinates') or []
    return []


def build_graph(work: Path, bounds):
    west, south, east, north = bounds
    source = work / 'transportation.geojsonl'
    nodes = {}          # (lon,lat) rounded -> index
    node_coords = []
    directed = set()    # (ia, ib)
    stats = {'ways': 0, 'skippedPermission': 0, 'skippedGeometry': 0, 'multiLineParts': 0}

    def node_index(coord):
        key = (round(coord[0], 6), round(coord[1], 6))
        idx = nodes.get(key)
        if idx is None:
            idx = len(node_coords)
            nodes[key] = idx
            node_coords.append(key)
        return idx

    for feature in iter_lines(source):
        props = feature.get('properties') or {}
        highway = props.get('highway')
        if highway not in TRAILS | ROADS:
            continue
        geom = feature.get('geometry') or {}
        parts = [part for part in line_coordinate_parts(geom) if len(part) >= 2]
        if not parts:
            stats['skippedGeometry'] += 1
            continue
        stats['ways'] += 1
        if len(parts) > 1:
            stats['multiLineParts'] += len(parts) - 1
        # Permission logic mirrors build_tahoe_development.source_osm.
        permitted = (props.get('foot') not in ('no', 'private') and
                     (props.get('access') not in ('no', 'private') or
                      props.get('foot') in ('yes', 'designated', 'permissive')) and
                     props.get('construction') is None)
        oneway = props.get('oneway:foot')
        # also respect vehicle oneway for road classes when no foot override
        if oneway is None and highway in ROADS:
            oneway = props.get('oneway') if props.get('oneway') in ('yes', '1', 'true', '-1') else None
        for coords in parts:
            for a, b in zip(coords, coords[1:]):
                if a == b:
                    continue
                ia, ib = node_index(a), node_index(b)
                if ia == ib:
                    continue
                if not permitted:
                    stats['skippedPermission'] += 1
                    continue
                if oneway != '-1':
                    directed.add((ia, ib))
                if oneway not in ('yes', '1', 'true'):
                    directed.add((ib, ia))
    return node_coords, sorted(directed), stats


def write_graph_sqlite(node_coords, directed, output: Path, region_id, revision, bounds):
    west, south, east, north = bounds
    # dedupe to physical undirected edges with direction flags (compact_tahoe_pack logic)
    physical = {}
    for a, b in directed:
        if a == b:
            continue
        low, high = (a, b) if a < b else (b, a)
        key = (low, high)
        flags = physical.get(key, 0)
        physical[key] = flags | (1 if a < b else 2)
    edges = sorted((a, b, flags) for (a, b), flags in physical.items())
    if len(edges) < 500:
        raise ValueError(f'insufficient routable edges: {len(edges)}')

    output.parent.mkdir(parents=True, exist_ok=True)
    tmp = output.with_suffix('.building.sqlite')
    tmp.unlink(missing_ok=True)
    writer = sqlite3.connect(tmp)
    try:
        writer.executescript('''
            CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
            CREATE TABLE nodes(id INTEGER PRIMARY KEY, lonMicro INTEGER NOT NULL,
                latMicro INTEGER NOT NULL);
            CREATE TABLE edges(id INTEGER PRIMARY KEY, a INTEGER NOT NULL, b INTEGER NOT NULL,
                flags INTEGER NOT NULL, meters REAL NOT NULL);
            CREATE TABLE edgeCells(cellX INTEGER NOT NULL, cellY INTEGER NOT NULL,
                edgeID INTEGER NOT NULL, PRIMARY KEY(cellX,cellY,edgeID)) WITHOUT ROWID;
        ''')
        meta = {
            'schemaVersion': '1',
            'regionID': region_id,
            'revision': revision,
            'west': str(west), 'south': str(south), 'east': str(east), 'north': str(north),
            'cellDegrees': str(CELL_DEGREES),
            'nodeCount': str(len(node_coords)),
            'physicalEdgeCount': str(len(edges)),
            'directedEdgeCount': str(len(directed)),
        }
        writer.executemany('INSERT INTO meta VALUES(?,?)', sorted(meta.items()))
        writer.executemany(
            'INSERT INTO nodes VALUES(?,?,?)',
            [(i, int(round(c[0] * 1_000_000)), int(round(c[1] * 1_000_000)))
             for i, c in enumerate(node_coords)])
        edge_rows = []
        cell_rows = []
        for edge_id, (a, b, flags) in enumerate(edges):
            pa, pb = node_coords[a], node_coords[b]
            edge_rows.append((edge_id, a, b, flags, haversine(pa, pb)))
            w = min(pa[0], pb[0]); e = max(pa[0], pb[0])
            s = min(pa[1], pb[1]); n = max(pa[1], pb[1])
            x0, x1 = math.floor(w / CELL_DEGREES), math.floor(e / CELL_DEGREES)
            y0, y1 = math.floor(s / CELL_DEGREES), math.floor(n / CELL_DEGREES)
            for cx in range(x0, x1 + 1):
                for cy in range(y0, y1 + 1):
                    cell_rows.append((cx, cy, edge_id))
        writer.executemany('INSERT INTO edges VALUES(?,?,?,?,?)', edge_rows)
        writer.executemany('INSERT INTO edgeCells VALUES(?,?,?)', cell_rows)
        writer.commit()
        assert writer.execute('PRAGMA quick_check').fetchone() == ('ok',)
    finally:
        writer.close()
    tmp.replace(output)
    return {'nodes': len(node_coords), 'physicalEdges': len(edges),
            'directedEdges': len(directed), 'cells': len(cell_rows)}


def write_places_sqlite(work: Path, output: Path, bounds):
    """Named places from the staged place/water/transportation layers.

    Same output schema as Tahoe's places.sqlite. Dedupe by normalized name,
    preferring peaks/places/water polygons over minor features.
    """
    west, south, east, north = bounds
    KIND_PRIORITY = {
        'place': 60, 'peak': 50, 'saddle': 45, 'water': 40, 'river': 35,
        'valley': 30, 'ridge': 30, 'stream': 25, 'viewpoint': 20,
        'campsite': 15, 'camp_site': 15, 'trailhead': 15, 'spring': 15,
        'lodge': 12, 'visitor_center': 12, 'shelter': 10, 'toilets': 5,
    }
    best = {}
    counts = {'features': 0, 'outside': 0}

    def consider(name, kind, lon, lat):
        if not (west <= lon <= east and south <= lat <= north):
            counts['outside'] += 1
            return
        name = str(name).strip()
        normalized = normalize_place(name)
        if not name or not normalized:
            return
        counts['features'] += 1
        prio = KIND_PRIORITY.get(kind or '', 10)
        current = best.get(normalized)
        if current is None or prio > current[0] or (prio == current[0] and len(name) < len(current[1])):
            best[normalized] = (prio, name, lon, lat)

    def rep_point(geom):
        """Representative point for simple and multi-part place geometry.

        The places index only needs a searchable point.  Multi-part inputs are
        reduced to their largest/longest part rather than dropped; no part is
        connected to another part, which is the important routing invariant.
        """
        def line_length(coords):
            return sum(math.hypot(b[0] - a[0], b[1] - a[1]) for a, b in zip(coords, coords[1:]))

        def ring_area(ring):
            if len(ring) < 3:
                return 0.0
            return abs(sum(a[0] * b[1] - b[0] * a[1] for a, b in zip(ring, ring[1:] + ring[:1]))) / 2

        def polygon_area(rings):
            if not rings:
                return 0.0
            return max(0.0, ring_area(rings[0]) - sum(ring_area(ring) for ring in rings[1:]))

        if not geom:
            return None
        t = geom.get('type')
        c = geom.get('coordinates')
        if t == 'Point' and c:
            return float(c[0]), float(c[1])
        if t == 'MultiPoint' and c:
            return float(c[0][0]), float(c[0][1])
        if t == 'LineString' and c:
            p = c[len(c) // 2]
            return float(p[0]), float(p[1])
        if t == 'MultiLineString' and c:
            part = max((part for part in c if part), key=line_length, default=None)
            if part:
                p = part[len(part) // 2]
                return float(p[0]), float(p[1])
        if t == 'Polygon' and c and c[0]:
            ring = c[0]
            return (sum(p[0] for p in ring) / len(ring), sum(p[1] for p in ring) / len(ring))
        if t == 'MultiPolygon' and c:
            polygon = max((part for part in c if part and part[0]), key=polygon_area, default=None)
            if polygon:
                ring = polygon[0]
                return (sum(p[0] for p in ring) / len(ring), sum(p[1] for p in ring) / len(ring))
        if t == 'GeometryCollection':
            for part in geom.get('geometries') or []:
                point = rep_point(part)
                if point is not None:
                    return point
        return None

    for layer, default_kind in (('place.geojsonl', 'place'), ('water.geojsonl', 'water'),
                                ('transportation.geojsonl', 'trail')):
        path = work / layer
        if not path.is_file():
            continue
        for feature in iter_lines(path):
            props = feature.get('properties') or {}
            name = props.get('name')
            if not name:
                continue
            point = rep_point(feature.get('geometry'))
            if point is None:
                continue
            if layer == 'water.geojsonl':
                geomtype = (feature.get('geometry') or {}).get('type', '')
                if geomtype in ('Polygon', 'MultiPolygon'):
                    kind = 'water'
                elif props.get('waterway') == 'river':
                    kind = 'river'
                else:
                    kind = 'stream'
            elif layer == 'place.geojsonl':
                kind = props.get('poi_class') or props.get('kind') or props.get('natural') or 'place'
                if props.get('place'):
                    kind = 'place'
                elif props.get('natural') == 'peak':
                    kind = 'peak'
            else:
                kind = 'trail'
            consider(name, kind, point[0], point[1])
            counts.setdefault('total', 0)

    rows = sorted(((name, normalized, lon, lat)
                   for normalized, (_prio, name, lon, lat) in best.items()),
                  key=lambda row: (row[1], row[0]))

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
    return {'places': len(rows), 'features': counts['features'], 'outside': counts['outside']}


def sha256(path):
    digest = hashlib.sha256()
    with open(path, 'rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--work', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--bounds', default='-114.25,48.40,-113.12,49.02')
    parser.add_argument('--region-id', default='glacier-national-park')
    args = parser.parse_args()
    bounds = tuple(map(float, args.bounds.split(',')))

    node_coords, directed, stats = build_graph(args.work, bounds)
    print(f"ways={stats['ways']} nodes={len(node_coords)} directedEdges={len(directed)}", flush=True)

    # revision from input hash
    digest = sha256(args.work / 'transportation.geojsonl')[:10]
    revision = f'glacier-osm-{digest}'

    graph_out = args.output / 'graph.sqlite'
    gstats = write_graph_sqlite(node_coords, directed, graph_out, args.region_id, revision, bounds)
    print('graph:', json.dumps(gstats), flush=True)

    places_out = args.output / 'places.sqlite'
    pstats = write_places_sqlite(args.work, places_out, bounds)
    print('places:', json.dumps(pstats), flush=True)

    summary = {
        'regionID': args.region_id,
        'revision': revision,
        'bounds': list(bounds),
        'graph': {'path': str(graph_out), 'bytes': graph_out.stat().st_size,
                  'sha256': sha256(graph_out), **gstats},
        'places': {'path': str(places_out), 'bytes': places_out.stat().st_size,
                   'sha256': sha256(places_out), **pstats},
    }
    (args.output / 'graph-places-report.json').write_text(json.dumps(summary, indent=2) + '\n')
    print(json.dumps(summary, indent=2), flush=True)


if __name__ == '__main__':
    main()
