#!/usr/bin/env python3
"""Build routes.sqlite (schema v2) for the Yosemite included-routes catalog.

Reads the generated .trailmap-route.json artifacts from the Yosemite route
expansion trial and writes the production routes.sqlite contract described in
TrailMap-Offline-Package-Included-Routes-Architecture.md.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import re
import sqlite3
import sys
import time
import zlib
from pathlib import Path

SCHEMA = """
PRAGMA user_version = 2;
CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE routes(
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  normalized_name TEXT NOT NULL,
  trip_type TEXT NOT NULL CHECK (trip_type IN ('out-and-back','loop','point-to-point')),
  status TEXT NOT NULL CHECK (status = 'published'),
  distance_m REAL NOT NULL CHECK (distance_m >= 0),
  gain_m REAL NOT NULL CHECK (gain_m >= 0),
  loss_m REAL CHECK (loss_m >= 0),
  difficulty TEXT NULL,
  difficulty_source TEXT NULL,
  area TEXT NULL,
  area_source TEXT NULL,
  west REAL NOT NULL,
  south REAL NOT NULL,
  east REAL NOT NULL,
  north REAL NOT NULL,
  start_name TEXT NULL,
  end_name TEXT NULL,
  start_lon REAL NULL,
  start_lat REAL NULL,
  end_lon REAL NULL,
  end_lat REAL NULL,
  route_revision INTEGER NOT NULL CHECK (route_revision > 0),
  updated_at TEXT NOT NULL
);
CREATE TABLE route_details(
  route_id TEXT PRIMARY KEY REFERENCES routes(id) ON DELETE CASCADE,
  geometry_encoding TEXT NOT NULL CHECK (geometry_encoding IN ('zlib-json','identity-json')),
  geometry_blob BLOB NOT NULL,
  profile_encoding TEXT NOT NULL CHECK (profile_encoding IN ('zlib-json','identity-json')),
  profile_blob BLOB NOT NULL,
  provenance_json TEXT NOT NULL,
  warnings_json TEXT NOT NULL
);
CREATE INDEX routes_normalized_name ON routes(normalized_name);
CREATE INDEX routes_trip_type ON routes(trip_type);
CREATE INDEX routes_distance ON routes(distance_m);
CREATE INDEX routes_gain ON routes(gain_m);
CREATE INDEX routes_difficulty ON routes(difficulty) WHERE difficulty IS NOT NULL;
CREATE INDEX routes_area ON routes(area) WHERE area IS NOT NULL;
CREATE INDEX routes_bounds ON routes(west, south, east, north);
"""


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def normalized(name: str) -> str:
    return re.sub(r'[^a-z0-9]+', ' ', name.lower()).strip()


def q6(value: float) -> float:
    return round(float(value), 6)


def encode_json(payload, compress: bool = True):
    raw = json.dumps(payload, separators=(',', ':'), sort_keys=False).encode('utf-8')
    if compress:
        return 'zlib-json', zlib.compress(raw, 9)
    return 'identity-json', raw


def route_geometry(route: dict):
    coords = []
    for seg in route.get('segments', []):
        for lon, lat in seg.get('geometry', []):
            point = [q6(lon), q6(lat)]
            if coords and coords[-1] == point:
                continue
            coords.append(point)
    return coords


def route_profile(route: dict, metrics: dict):
    samples = []
    offset = 0.0
    for seg in route.get('segments', []):
        elevation = seg.get('elevation') or {}
        seg_distance = float(elevation.get('distanceMeters') or 0.0)
        for sample in elevation.get('samples', []):
            lon, lat = (sample.get('coordinates') or [None, None])[:2]
            if lon is None or lat is None:
                continue
            samples.append([
                round(float(sample.get('distanceMeters', 0.0)) + offset, 1),
                round(float(sample.get('elevationMeters', 0.0)), 2),
                q6(lon), q6(lat),
            ])
        if seg_distance <= 0 and samples:
            offset += float(samples[-1][0])
        else:
            offset += seg_distance
    profile = {
        'version': 1,
        'algorithm': 'trailmap-median-3m-v1',
        'spacingMeters': 25,
        'verticalDatum': 'NAVD88',
        'distanceMeters': float(metrics.get('distanceMeters') or (samples[-1][0] if samples else 0.0)),
        'gainMeters': float(metrics.get('gainMeters') or 0.0),
        'lossMeters': float(metrics.get('lossMeters') or 0.0),
        'samples': samples,
    }
    return profile


def bounds_of(coords):
    lons = [c[0] for c in coords]
    lats = [c[1] for c in coords]
    return min(lons), min(lats), max(lons), max(lats)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--routes-dir', type=Path, required=True,
                        help='Directory containing *.trailmap-route.json files')
    parser.add_argument('--routes-json', type=Path, required=True,
                        help='routes.json catalog with metrics/status per route id')
    parser.add_argument('--graph-sqlite', type=Path, required=True)
    parser.add_argument('--elevation-sqlite', type=Path, required=True)
    parser.add_argument('--elevation-source-revision', required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--region-id', default='yosemite-national-park')
    parser.add_argument('--catalog-revision', default='yosemite-routes-2026-12-28-a')
    parser.add_argument('--compatible-map-revision', default='dev-20261228-yosemite-v1')
    parser.add_argument('--producer', default='data-pipeline/build_yosemite_included_routes.py')
    parser.add_argument('--license', default='ODbL-1.0')
    parser.add_argument('--attribution', default='Map data © OpenStreetMap contributors · NHD · NPS')
    args = parser.parse_args()

    catalog = json.loads(args.routes_json.read_text())
    by_id = {r['id']: r for r in catalog.get('routes', [])}
    generated_at = catalog.get('generatedAt') or time.strftime('%Y-%m-%dT%H:%M:%S')

    graph_sha = sha256(args.graph_sqlite)
    elev_sha = sha256(args.elevation_sqlite)
    dependencies = {
        'routingRevision': 'yosemite-osm-3d62ee7fa4',
        'routingSha256': graph_sha,
        'elevationSourceRevision': args.elevation_source_revision,
        'elevationSha256': elev_sha,
        'profileAlgorithm': 'trailmap-median-3m-v1',
        'profileSpacingMeters': 25,
        'verticalDatum': 'NAVD88',
    }

    if args.output.exists():
        args.output.unlink()
    args.output.parent.mkdir(parents=True, exist_ok=True)
    db = sqlite3.connect(args.output)
    db.executescript(SCHEMA)
    meta = {
        'schemaVersion': '2',
        'regionID': args.region_id,
        'catalogRevision': args.catalog_revision,
        'compatibleMapRevision': args.compatible_map_revision,
        'generatedAt': generated_at,
        'producer': args.producer,
        'license': args.license,
        'attribution': args.attribution,
        'profileAlgorithm': 'trailmap-median-3m-v1',
        'profileSpacingMeters': '25',
        'verticalDatum': 'NAVD88',
        'dependenciesJson': json.dumps(dependencies, sort_keys=True),
    }
    db.executemany('INSERT INTO meta(key,value) VALUES(?,?)', sorted(meta.items()))

    files = sorted(args.routes_dir.glob('*.trailmap-route.json'))
    if not files:
        raise SystemExit(f'no route files under {args.routes_dir}')

    inserted = 0
    skipped = []
    for path in files:
        doc = json.loads(path.read_text())
        route = doc.get('route') or {}
        route_id = route.get('id') or path.name.removesuffix('.trailmap-route.json')
        catalog_row = by_id.get(route_id, {})
        metrics = catalog_row.get('metrics') or {}
        provenance = route.get('provenance') or {}
        catalog_prov = doc.get('catalogProvenance') or {}
        recipe = catalog_prov.get('recipe') or {}
        warnings = catalog_prov.get('warnings') or provenance.get('warningCodes') or []
        coords = route_geometry(route)
        if len(coords) < 2:
            skipped.append((route_id, 'insufficient geometry'))
            continue
        west, south, east, north = bounds_of(coords)
        if not all(math.isfinite(v) for v in (west, south, east, north)):
            skipped.append((route_id, 'non-finite bounds'))
            continue
        name = route.get('name') or recipe.get('name') or catalog_row.get('name') or route_id
        trip_type = recipe.get('tripType') or catalog_row.get('tripType') or 'out-and-back'
        if trip_type not in {'out-and-back', 'loop', 'point-to-point'}:
            trip_type = 'out-and-back'
        distance_m = float(metrics.get('distanceMeters') or 0.0)
        gain_m = float(metrics.get('gainMeters') or 0.0)
        loss_m = float(metrics.get('lossMeters') or 0.0)
        if distance_m <= 0 or gain_m < 0:
            skipped.append((route_id, 'missing metrics'))
            continue
        start_name = recipe.get('startName')
        end_name = recipe.get('endName')
        start_lon = start_lat = end_lon = end_lat = None
        if coords:
            start_lon, start_lat = coords[0]
            end_lon, end_lat = coords[-1]
        geom_enc, geom_blob = encode_json(coords, compress=True)
        profile = route_profile(route, metrics)
        prof_enc, prof_blob = encode_json(profile, compress=True)
        prov_obj = {
            'recipe': recipe,
            'reference': recipe.get('reference'),
            'source': doc.get('source'),
            'routeProvenance': provenance,
            'catalogStatus': catalog_row.get('status'),
        }
        db.execute(
            'INSERT INTO routes(id,name,normalized_name,trip_type,status,distance_m,gain_m,loss_m,'
            'difficulty,difficulty_source,area,area_source,west,south,east,north,'
            'start_name,end_name,start_lon,start_lat,end_lon,end_lat,route_revision,updated_at)'
            ' VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
            (route_id, name, normalized(name), trip_type, 'published', distance_m, gain_m, loss_m,
             None, None, None, None, west, south, east, north,
             start_name, end_name, start_lon, start_lat, end_lon, end_lat, 1, generated_at))
        db.execute(
            'INSERT INTO route_details(route_id,geometry_encoding,geometry_blob,profile_encoding,'
            'profile_blob,provenance_json,warnings_json) VALUES(?,?,?,?,?,?,?)',
            (route_id, geom_enc, geom_blob, prof_enc, prof_blob,
             json.dumps(prov_obj, sort_keys=True), json.dumps(warnings)))
        inserted += 1

    db.commit()
    db.execute('VACUUM')
    db.close()
    print(json.dumps({
        'output': str(args.output),
        'bytes': args.output.stat().st_size,
        'sha256': sha256(args.output),
        'routes': inserted,
        'skipped': skipped,
        'catalogRevision': args.catalog_revision,
        'compatibleMapRevision': args.compatible_map_revision,
        'dependencies': dependencies,
    }, indent=2))
    return 0


if __name__ == '__main__':
    sys.exit(main())
