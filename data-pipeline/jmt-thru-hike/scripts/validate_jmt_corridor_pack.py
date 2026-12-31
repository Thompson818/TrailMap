#!/usr/bin/env python3
"""Polygon-aware validation gate for a built JMT corridor pack.

The rectangular ``validate_coverage_parity.py`` gate is intentionally not reused
verbatim: a corridor pack has empty rectangular corners, so archive header
envelopes may be smaller than the manifest coverage envelope. This gate checks
the stronger contract that matters for the adaptive pilot:

  * manifest footprint is valid, bounded, and within iOS vertex/polygon budgets;
  * artifact byte counts and SHA-256 hashes match the manifest;
  * no terrain/contour tile exists wholly outside the corridor polygon;
  * base/terrain/contour tiles exist along sampled points on the JMT centerline;
  * routing/search/elevation sidecars are structurally readable.

Requires pmtiles and shapely. No network access is performed.
"""
from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import math
import sqlite3
import sys
from pathlib import Path

from shapely.geometry import box, shape
from shapely.ops import unary_union

ROOT = Path(__file__).resolve().parents[3]
COVERAGE_VALIDATOR = ROOT / 'scripts' / 'validate_coverage_parity.py'
PIPELINE_DIR = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(PIPELINE_DIR))


def load_coverage_helpers():
    spec = importlib.util.spec_from_file_location('trailmap_rectangular_coverage_validator', COVERAGE_VALIDATOR)
    if spec is None or spec.loader is None:
        raise RuntimeError(f'could not load {COVERAGE_VALIDATOR}')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def read_footprint(path: Path):
    data = json.loads(path.read_text(encoding='utf-8'))
    if data.get('type') == 'FeatureCollection':
        raw = [feature.get('geometry') for feature in data.get('features', [])]
    elif data.get('type') == 'Feature':
        raw = [data.get('geometry')]
    else:
        raw = [data]
    geoms = []
    for item in raw:
        if item:
            geom = shape(item)
            if geom.is_empty or not geom.is_valid:
                raise ValueError(f'invalid or empty footprint geometry in {path}')
            geoms.append(geom)
    if not geoms:
        raise ValueError(f'no footprint geometry in {path}')
    return unary_union(geoms)


def footprint_stats(geom):
    polygons = [geom] if geom.geom_type == 'Polygon' else list(geom.geoms) if geom.geom_type == 'MultiPolygon' else []
    vertices = 0
    for polygon in polygons:
        vertices += len(polygon.exterior.coords)
        vertices += sum(len(ring.coords) for ring in polygon.interiors)
    return len(polygons), vertices


def walk_positions(geom):
    polygons = [geom] if geom.geom_type == 'Polygon' else list(geom.geoms) if geom.geom_type == 'MultiPolygon' else []
    for polygon in polygons:
        rings = [polygon.exterior] + list(polygon.interiors)
        for ring in rings:
            for x, y in ring.coords:
                yield float(x), float(y)


def haversine_m(a, b):
    lat1, lat2 = math.radians(a[1]), math.radians(b[1])
    dlat = lat2 - lat1
    dlon = math.radians(b[0] - a[0])
    h = math.sin(dlat / 2) ** 2 + math.cos(lat1) * math.cos(lat2) * math.sin(dlon / 2) ** 2
    return 2 * 6_371_008.8 * math.asin(math.sqrt(min(1.0, max(0.0, h))))


def read_centerline(path: Path) -> list[list[float]]:
    data = json.loads(path.read_text(encoding='utf-8'))
    if data.get('type') == 'FeatureCollection':
        features = data.get('features', [])
    else:
        features = [data]
    for feature in features:
        geometry = feature.get('geometry') or {}
        if geometry.get('type') == 'LineString' and len(geometry.get('coordinates') or []) >= 2:
            return [[float(x), float(y)] for x, y in geometry['coordinates']]
    raise ValueError(f'no LineString in {path}')


def sample_line(coords: list[list[float]], spacing_m: float) -> list[list[float]]:
    if len(coords) < 2:
        return coords
    samples = [coords[0]]
    since = 0.0
    for a, b in zip(coords, coords[1:]):
        since += haversine_m(a, b)
        if since >= spacing_m:
            samples.append(b)
            since = 0.0
    if samples[-1] != coords[-1]:
        samples.append(coords[-1])
    return samples


def artifact_map(manifest):
    result = {}
    for artifact in manifest.get('artifacts', []):
        result.setdefault(artifact.get('id'), artifact)
    return result


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--pack-dir', type=Path, required=True)
    parser.add_argument('--footprint', type=Path, required=True)
    parser.add_argument('--centerline', type=Path, required=True,
                        help='ordered hiking-direction centerline GeoJSON from chain_jmt_route.py')
    parser.add_argument('--samples-per-component', type=int, default=40)
    args = parser.parse_args()

    failures = []
    warnings = []
    report = []
    try:
        helpers = load_coverage_helpers()
        pack = args.pack_dir.resolve()
        manifest_path = pack / 'manifest.json'
        manifest = json.loads(manifest_path.read_text(encoding='utf-8'))
        footprint = read_footprint(args.footprint)
        if footprint.geom_type not in ('Polygon', 'MultiPolygon'):
            raise ValueError('footprint must be polygonal')

        coverage = manifest['coverage']
        cw, cs, ce, cn = (float(coverage[key]) for key in ('west', 'south', 'east', 'north'))
        fw, fs, fe, fn = footprint.bounds
        polygon_count, vertex_count = footprint_stats(footprint)
        if polygon_count > 64:
            failures.append(f'footprint has {polygon_count} polygons; iOS maximum is 64')
        if vertex_count > 12000:
            failures.append(f'footprint has {vertex_count} ring vertices; iOS maximum is 12000')
        outside_vertices = [p for p in walk_positions(footprint)
                            if not (cw - 1e-9 <= p[0] <= ce + 1e-9 and cs - 1e-9 <= p[1] <= cn + 1e-9)]
        if outside_vertices:
            failures.append(f'{len(outside_vertices)} footprint vertices fall outside manifest coverage')
        envelope_error = max(abs(cw - fw), abs(cs - fs), abs(ce - fe), abs(cn - fn))
        if envelope_error > 1e-7:
            warnings.append(f'manifest coverage differs from exact footprint envelope by {envelope_error:.8g} degrees')
        report.append(f'+ footprint polygons={polygon_count} ringVertices={vertex_count}; coverage envelope error={envelope_error:.3g}')

        artifacts = artifact_map(manifest)
        required_roles = ['baseTiles', 'terrainTiles', 'contours', 'routingGraph', 'places', 'terrain']
        for role in required_roles:
            if role not in artifacts:
                failures.append(f'manifest missing required pilot artifact role {role}')
        for artifact in manifest.get('artifacts', []):
            path = pack / artifact['filename']
            if not path.is_file():
                if artifact.get('required', False) or artifact.get('id') in required_roles:
                    failures.append(f'missing artifact file {artifact["filename"]}')
                else:
                    warnings.append(f'optional artifact absent: {artifact["filename"]}')
                continue
            size = path.stat().st_size
            digest = sha256_file(path)
            if size != int(artifact['bytes']):
                failures.append(f'{artifact["filename"]}: bytes {size} != manifest {artifact["bytes"]}')
            if digest != artifact['sha256'].lower():
                failures.append(f'{artifact["filename"]}: sha256 mismatch')
        report.append(f'+ checked {len(manifest.get("artifacts", []))} manifest artifact entries')

        coords = read_centerline(args.centerline)
        spacing = max(1000.0, sum(haversine_m(a, b) for a, b in zip(coords, coords[1:])) / max(1, args.samples_per_component - 1))
        samples = sample_line(coords, spacing)
        if not all(footprint.covers(shape({'type': 'Point', 'coordinates': point})) or
                   footprint.touches(shape({'type': 'Point', 'coordinates': point})) for point in samples):
            failures.append('one or more sampled centerline points are outside the footprint')

        def archive_for(role):
            artifact = artifacts.get(role)
            return None if artifact is None else helpers.Archive(pack / artifact['filename'])

        def check_no_outside_tiles(role):
            archive = archive_for(role)
            if archive is None:
                return
            bad = []
            total = 0
            for tile_id in archive.entries:
                z, x, y = helpers.tileid_to_zxy(tile_id)
                total += 1
                if not footprint.intersects(box(*helpers.tile_lonlat_bounds(z, x, y))):
                    bad.append(f'{z}/{x}/{y}')
            if bad:
                failures.append(f'{role}: {len(bad)} tiles wholly outside corridor polygon (e.g. {bad[:4]})')
            else:
                report.append(f'+ {role}: {total} tiles all intersect corridor polygon')
            header = archive.info()
            hb = header['bounds']
            if hb[0] < cw - .02 or hb[2] > ce + .02 or hb[1] < cs - .02 or hb[3] > cn + .02:
                failures.append(f'{role}: archive header bounds {hb} exceed coverage envelope')
            elif max(abs(hb[0] - cw), abs(hb[1] - cs), abs(hb[2] - ce), abs(hb[3] - cn)) > .005:
                report.append(f'+ {role}: header envelope is inside coverage (expected for pruned corridor tiles)')

        check_no_outside_tiles('terrainTiles')
        check_no_outside_tiles('contours')

        def check_tile_samples(role, zoom, require_nonempty=False):
            archive = archive_for(role)
            if archive is None:
                return
            missing = []
            empty = []
            for point in samples:
                x, y = helpers.x_of(point[0], zoom), helpers.y_of(point[1], zoom)
                data = archive.get(zoom, x, y)
                if data is None:
                    missing.append((point, f'{zoom}/{x}/{y}'))
                elif require_nonempty and role == 'baseTiles':
                    layers = helpers.decode_mvt(data)
                    if sum(layers.values()) == 0:
                        empty.append((point, f'{zoom}/{x}/{y}'))
            if missing or empty:
                failures.append(f'{role}: {len(missing)} missing and {len(empty)} empty centerline sample tiles at z{zoom}; '
                                f'first missing={missing[:2]} empty={empty[:2]}')
            else:
                report.append(f'+ {role}: all {len(samples)} centerline samples have tiles at z{zoom}')

        check_tile_samples('baseTiles', 13, require_nonempty=True)
        check_tile_samples('terrainTiles', 12)
        check_tile_samples('contours', 12)

        graph = artifacts.get('routingGraph')
        if graph and (pack / graph['filename']).is_file():
            db = sqlite3.connect(f"file:{pack / graph['filename']}?mode=ro", uri=True)
            try:
                if db.execute('PRAGMA quick_check').fetchone()[0] != 'ok':
                    failures.append('graph.sqlite quick_check failed')
                counts = (db.execute('SELECT COUNT(*) FROM nodes').fetchone()[0],
                          db.execute('SELECT COUNT(*) FROM edges').fetchone()[0])
                if counts[0] < 100 or counts[1] < 500:
                    failures.append(f'graph.sqlite implausibly small: nodes={counts[0]} edges={counts[1]}')
                report.append(f'+ graph.sqlite nodes={counts[0]} edges={counts[1]}')
            finally:
                db.close()

        places = artifacts.get('places')
        if places and (pack / places['filename']).is_file():
            db = sqlite3.connect(f"file:{pack / places['filename']}?mode=ro", uri=True)
            try:
                count = db.execute('SELECT COUNT(*) FROM places').fetchone()[0]
                if count < 20:
                    warnings.append(f'places.sqlite has only {count} rows')
                report.append(f'+ places.sqlite rows={count}')
            finally:
                db.close()

        elevation = artifacts.get('terrain')
        if elevation and (pack / elevation['filename']).is_file():
            from build_glacier_elevation import swift_height
            probe_indexes = [0, len(samples) // 4, len(samples) // 2, (3 * len(samples)) // 4, len(samples) - 1]
            missing = []
            values = []
            for index in sorted(set(probe_indexes)):
                point = samples[index]
                value = swift_height(pack / elevation['filename'], point[0], point[1])
                if value is None:
                    missing.append(point)
                else:
                    values.append(value)
            if missing:
                failures.append(f'elevation.sqlite has no data at {len(missing)} centerline probes: {missing[:2]}')
            else:
                report.append(f'+ elevation.sqlite centerline probes ok ({min(values):.0f}..{max(values):.0f} m)')

        coverage_art = artifacts.get('coverage')
        if coverage_art and (pack / coverage_art['filename']).is_file():
            coverage_json = json.loads((pack / coverage_art['filename']).read_text(encoding='utf-8'))
            coverage_footprint = coverage_json.get('footprint')
            if not coverage_footprint:
                warnings.append('coverage.json has no footprint object')
            elif not shape(coverage_footprint).equals_exact(footprint, 1e-10):
                warnings.append('coverage.json footprint does not geometrically match the source corridor footprint')

        print('\n'.join(report))
        for item in warnings:
            print(f'WARNING: {item}')
        if failures:
            print('\nFAILURES:')
            for item in failures:
                print(f'- {item}')
            return 1
        print('JMT corridor pack validation passed')
        return 0
    except (OSError, ValueError, KeyError, json.JSONDecodeError, sqlite3.Error, RuntimeError) as exc:
        print(f'error: {exc}', file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main())
