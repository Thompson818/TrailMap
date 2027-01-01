#!/usr/bin/env python3
"""Assemble and validate schema-v1 TrailMap packages with approved includedRoutes artifacts."""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import re
import sqlite3
import sys
import tempfile
import zipfile
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ROLE_BY_ARTIFACT_ID = {
    'map': 'baseDocument',
    'terrain': 'terrain',
    'routing': 'routing',
    'routingGraph': 'routingGraph',
    'search': 'places',
    'places': 'places',
    'basemap': 'baseMap',
    'baseTiles': 'baseTiles',
    'terrainTiles': 'terrainTiles',
    'contours': 'contours',
    'cartography': 'cartography',
    'coverage': 'coverage',
    'includedRoutes': 'includedRoutes',
}


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_path(path: Path) -> str:
    h = hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def dump_json(path: Path, payload, *, compact: bool = False, sort_keys: bool = True):
    path.parent.mkdir(parents=True, exist_ok=True)
    if compact:
        path.write_text(json.dumps(payload, separators=(',', ':'), sort_keys=sort_keys, allow_nan=False) + '\n')
    else:
        path.write_text(json.dumps(payload, indent=2, sort_keys=sort_keys, allow_nan=False) + '\n')


def load_json(path: Path):
    return json.loads(path.read_text())


def coverage_object(manifest: dict) -> dict:
    coverage = manifest.get('coverage')
    if isinstance(coverage, list):
        if len(coverage) != 4:
            raise ValueError('manifest coverage array must contain west,south,east,north')
        west, south, east, north = coverage
        return {'west': west, 'south': south, 'east': east, 'north': north}
    if isinstance(coverage, dict):
        return dict(coverage)
    raise ValueError('manifest coverage must be an object or four-number array')


def bounds_array(coverage: dict) -> list[float]:
    return [coverage['west'], coverage['south'], coverage['east'], coverage['north']]


def safe_filename(filename: str) -> bool:
    return bool(filename) and filename == Path(filename).name and not filename.startswith('.') and '\\' not in filename and '/' not in filename


def link_or_copy(source: Path, target: Path):
    target.parent.mkdir(parents=True, exist_ok=True)
    if target.exists() or target.is_symlink():
        target.unlink()
    try:
        os.link(source, target)
    except OSError:
        target.write_bytes(source.read_bytes())


def artifact_component(artifact: dict) -> dict:
    component = {k: v for k, v in artifact.items() if k != 'id'}
    component['role'] = ROLE_BY_ARTIFACT_ID.get(artifact.get('id'), artifact.get('id'))
    return component


def write_catalog(source_pack: Path, catalog_path: Path, manifest: dict, artifacts: list[dict], generated_at: str):
    components = [artifact_component(a) for a in artifacts]
    source_catalog_path = source_pack / 'catalog.json'
    if source_catalog_path.is_file():
        catalog = load_json(source_catalog_path)
    else:
        catalog = None
    if isinstance(catalog, dict) and isinstance(catalog.get('regions'), list):
        for region in catalog['regions']:
            if region.get('id') == manifest['regionID'] or region.get('regionID') == manifest['regionID']:
                region['revision'] = manifest['revision']
                region['bounds'] = bounds_array(manifest['coverage'])
                region['components'] = components
                break
        else:
            catalog['regions'].append({
                'id': manifest['regionID'],
                'regionID': manifest['regionID'],
                'name': manifest['name'],
                'revision': manifest['revision'],
                'bounds': bounds_array(manifest['coverage']),
                'components': components,
            })
        catalog['generatedAt'] = generated_at
    elif isinstance(catalog, dict):
        catalog['revision'] = manifest['revision']
        catalog['bounds'] = bounds_array(manifest['coverage'])
        catalog['components'] = components
    else:
        catalog = {
            'bounds': bounds_array(manifest['coverage']),
            'components': components,
            'id': manifest['regionID'],
            'maxNativeZoom': 15,
            'minZoom': 6,
            'name': manifest['name'],
            'regionID': manifest['regionID'],
            'revision': manifest['revision'],
            'sources': manifest.get('sources', []),
            'styleID': 'trailmap-topo-v1',
        }
    dump_json(catalog_path, catalog)


def routes_db_meta(path: Path) -> dict:
    with sqlite3.connect(f'file:{path}?mode=ro', uri=True) as db:
        return dict(db.execute('SELECT key,value FROM meta').fetchall())


def validate_routes_db(path: Path, manifest: dict, artifact: dict, staging_dir: Path) -> dict:
    with sqlite3.connect(f'file:{path}?mode=ro', uri=True) as db:
        quick = db.execute('PRAGMA quick_check').fetchone()[0]
        version = db.execute('PRAGMA user_version').fetchone()[0]
        meta = dict(db.execute('SELECT key,value FROM meta').fetchall())
        routes = db.execute(
            'SELECT id,name,normalized_name,trip_type,status,distance_m,gain_m,loss_m,difficulty,difficulty_source,'
            'area,area_source,west,south,east,north,start_name,end_name,start_lon,start_lat,end_lon,end_lat,'
            'route_revision,updated_at FROM routes ORDER BY id').fetchall()
        details = db.execute(
            'SELECT route_id,geometry_encoding,geometry_blob,profile_encoding,profile_blob,provenance_json,warnings_json '
            'FROM route_details').fetchall()
    if quick != 'ok':
        raise ValueError(f'{path}: quick_check {quick}')
    if version != 2:
        raise ValueError(f'{path}: user_version {version} != 2')
    if meta.get('schemaVersion') != '2':
        raise ValueError(f'{path}: meta.schemaVersion {meta.get("schemaVersion")!r}')
    if meta.get('regionID') != manifest['regionID'] or artifact.get('regionID') != manifest['regionID']:
        raise ValueError(f'{path}: regionID mismatch')
    if meta.get('catalogRevision') != artifact.get('catalogRevision'):
        raise ValueError(f'{path}: catalogRevision mismatch')
    if meta.get('compatibleMapRevision') != artifact.get('compatibleMapRevision') or artifact.get('compatibleMapRevision') != manifest['revision']:
        raise ValueError(f'{path}: compatibleMapRevision mismatch')
    dependencies = json.loads(meta.get('dependenciesJson') or '{}')
    dep_artifact = artifact.get('dependencies') or {}
    for key in ('routingRevision', 'routingSha256', 'elevationSourceRevision', 'elevationSha256',
                'profileAlgorithm', 'profileSpacingMeters', 'verticalDatum'):
        if dependencies.get(key) != dep_artifact.get(key):
            raise ValueError(f'{path}: dependency {key} mismatch')
    detail_by_id = {row[0]: row for row in details}
    if len(detail_by_id) != len(details):
        raise ValueError(f'{path}: duplicate route_details rows')
    expected_routes = artifact.get('routeCount') or 15
    if len(routes) != expected_routes:
        raise ValueError(f'{path}: expected {expected_routes} routes, found {len(routes)}')
    seen = set()
    for row in routes:
        (route_id, name, normalized_name, trip_type, status, distance_m, gain_m, loss_m,
         difficulty, difficulty_source, area, area_source, west, south, east, north,
         start_name, end_name, start_lon, start_lat, end_lon, end_lat,
         route_revision, updated_at) = row
        if route_id in seen:
            raise ValueError(f'{path}: duplicate route id {route_id}')
        seen.add(route_id)
        if not re.fullmatch(r'[a-z0-9]+(?:-[a-z0-9]+)*', route_id):
            raise ValueError(f'{path}: invalid route id {route_id}')
        if not name or not name.strip() or len(name) > 200:
            raise ValueError(f'{path}: invalid name for {route_id}')
        if trip_type not in {'out-and-back', 'loop', 'point-to-point'}:
            raise ValueError(f'{path}: invalid trip_type for {route_id}')
        if status != 'published':
            raise ValueError(f'{path}: non-published status for {route_id}')
        if not all(math.isfinite(float(v)) for v in (distance_m, gain_m, west, south, east, north)):
            raise ValueError(f'{path}: non-finite metadata for {route_id}')
        if distance_m < 0 or gain_m < 0 or (loss_m is not None and loss_m < 0):
            raise ValueError(f'{path}: negative metric for {route_id}')
        if not (west < east and south < north):
            raise ValueError(f'{path}: invalid bounds for {route_id}')
        if (difficulty is None) != (difficulty_source is None) or (area is None) != (area_source is None):
            raise ValueError(f'{path}: unpaired difficulty/area source for {route_id}')
        detail = detail_by_id.get(route_id)
        if not detail:
            raise ValueError(f'{path}: missing detail for {route_id}')
        geometry = decode_detail(detail[2], detail[1])
        profile = decode_detail(detail[4], detail[3])
        if not isinstance(geometry, list) or len(geometry) < 2:
            raise ValueError(f'{path}: invalid geometry for {route_id}')
        lons = [float(p[0]) for p in geometry]
        lats = [float(p[1]) for p in geometry]
        if not all(math.isfinite(v) for v in lons + lats):
            raise ValueError(f'{path}: non-finite geometry for {route_id}')
        if min(lons) < west - 1e-6 or max(lons) > east + 1e-6 or min(lats) < south - 1e-6 or max(lats) > north + 1e-6:
            raise ValueError(f'{path}: geometry outside bounds for {route_id}')
        samples = profile.get('samples') if isinstance(profile, dict) else None
        if not samples:
            raise ValueError(f'{path}: missing profile samples for {route_id}')
        distances = [float(s[0]) for s in samples]
        if any(b < a for a, b in zip(distances, distances[1:])):
            raise ValueError(f'{path}: non-monotonic profile for {route_id}')
        if abs(float(profile.get('distanceMeters') or 0) - distance_m) > max(1.0, distance_m * 0.001):
            raise ValueError(f'{path}: profile distance mismatch for {route_id}')
        if abs(float(profile.get('gainMeters') or 0) - gain_m) > max(1.0, gain_m * 0.02):
            raise ValueError(f'{path}: profile gain mismatch for {route_id}')
        json.loads(detail[5])
        json.loads(detail[6])
    if set(detail_by_id) != seen:
        raise ValueError(f'{path}: route/details id mismatch')
    graph_sha = sha256_path(staging_dir / 'graph.sqlite')
    elevation_sha = sha256_path(staging_dir / 'elevation.sqlite')
    if dependencies.get('routingSha256') != graph_sha or dependencies.get('elevationSha256') != elevation_sha:
        raise ValueError(f'{path}: dependency hashes do not match packaged graph/elevation')
    return {'routes': len(routes), 'bytes': path.stat().st_size, 'sha256': sha256_path(path)}


def decode_detail(blob: bytes, encoding: str):
    raw = zlib.decompress(blob) if encoding == 'zlib-json' else blob
    if encoding not in {'zlib-json', 'identity-json'}:
        raise ValueError(f'unsupported encoding {encoding}')
    return json.loads(raw)


def validate_archive(path: Path, staging_dir: Path) -> dict:
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        if len(names) != len(set(names)):
            raise ValueError(f'{path}: duplicate archive entries')
        for name in names:
            if not safe_filename(name):
                raise ValueError(f'{path}: unsafe archive entry {name!r}')
        if 'manifest.json' not in names:
            raise ValueError(f'{path}: missing manifest.json')
        manifest = json.loads(archive.read('manifest.json'))
        if manifest.get('schemaVersion') != 1:
            raise ValueError(f'{path}: unsupported manifest schema')
        coverage = coverage_object(manifest)
        if not (coverage['west'] < coverage['east'] and coverage['south'] < coverage['north']):
            raise ValueError(f'{path}: invalid manifest coverage')
        artifacts = manifest.get('artifacts') or []
        ids = [a.get('id') for a in artifacts]
        filenames = [a.get('filename') for a in artifacts]
        if len(ids) != len(set(ids)) or len(filenames) != len(set(f.lower() for f in filenames)):
            raise ValueError(f'{path}: duplicate artifact id or filename')
        total = 0
        route_artifact = None
        for artifact in artifacts:
            filename = artifact.get('filename')
            if not safe_filename(filename):
                raise ValueError(f'{path}: unsafe artifact filename {filename!r}')
            if filename not in names:
                if artifact.get('required'):
                    raise ValueError(f'{path}: missing required artifact {filename}')
                continue
            data = archive.read(filename)
            if len(data) != artifact.get('bytes'):
                raise ValueError(f'{path}: byte count mismatch for {filename}')
            if sha256_bytes(data) != str(artifact.get('sha256', '')).lower():
                raise ValueError(f'{path}: sha256 mismatch for {filename}')
            total += len(data)
            if artifact.get('id') == 'includedRoutes':
                route_artifact = artifact
        if route_artifact is None:
            raise ValueError(f'{path}: missing includedRoutes artifact')
        if route_artifact.get('schemaVersion') != 2:
            raise ValueError(f'{path}: includedRoutes schemaVersion != 2')
        with tempfile.TemporaryDirectory() as temp:
            routes_path = Path(temp) / 'routes.sqlite'
            routes_path.write_bytes(archive.read(route_artifact['filename']))
            db_summary = validate_routes_db(routes_path, manifest, route_artifact, staging_dir)
    if total >= 1_070_000_000:
        raise ValueError(f'{path}: archive exceeds mobile budget')
    return {'archiveBytes': path.stat().st_size, 'artifactBytes': total, 'routes': db_summary['routes'],
            'catalogRevision': route_artifact.get('catalogRevision'), 'compatibleMapRevision': manifest.get('revision')}


def build_region(cfg: dict, output_root: Path, generated_at: str) -> dict:
    region_id = cfg['regionID']
    source_pack = ROOT / cfg['sourcePack']
    staging_dir = output_root / 'packs' / region_id
    archive_path = output_root / 'archives' / cfg['archiveName']
    catalog_path = output_root / 'catalog' / f'{region_id}.catalog.json'
    routes_path = ROOT / cfg['routesSqlite']
    for path in (source_pack, routes_path):
        if not path.exists():
            raise ValueError(f'missing input {path}')
    source_manifest = load_json(source_pack / 'manifest.json')
    if source_manifest.get('schemaVersion') != 1:
        raise ValueError(f'{source_pack}: unsupported manifest schema')
    if source_manifest.get('regionID') != region_id:
        raise ValueError(f'{source_pack}: regionID mismatch')
    routes_meta = routes_db_meta(routes_path)
    if routes_meta.get('regionID') != region_id:
        raise ValueError(f'{routes_path}: routes regionID mismatch')
    if routes_meta.get('catalogRevision') != cfg['catalogRevision']:
        raise ValueError(f'{routes_path}: catalogRevision does not match package config')
    if routes_meta.get('compatibleMapRevision') != cfg['revision']:
        raise ValueError(f'{routes_path}: compatibleMapRevision does not match package revision')

    manifest = json.loads(json.dumps(source_manifest))
    manifest['revision'] = cfg['revision']
    manifest['coverage'] = coverage_object(manifest)
    base_artifacts = []
    for artifact in manifest.get('artifacts', []):
        if artifact.get('id') == 'includedRoutes' or artifact.get('filename') == 'routes.sqlite':
            continue
        filename = artifact.get('filename')
        if filename == 'coverage.json':
            continue
        if not safe_filename(filename):
            raise ValueError(f'{source_pack}: unsafe artifact filename {filename!r}')
        path = source_pack / filename
        if not path.is_file():
            if artifact.get('required'):
                raise ValueError(f'{source_pack}: missing required artifact {filename}')
            continue
        if path.is_symlink() or path.stat().st_size != artifact.get('bytes') or sha256_path(path) != str(artifact.get('sha256', '')).lower():
            raise ValueError(f'{source_pack}: artifact mismatch {filename}')
        base_artifacts.append(artifact)

    artifact_ids = {a['id'] for a in base_artifacts} | {'coverage', 'includedRoutes'}
    coverage = {
        'schemaVersion': 1,
        'regionID': region_id,
        'revision': cfg['revision'],
        'bounds': bounds_array(manifest['coverage']),
        'cellDegrees': 0.001,
        'components': sorted(artifact_ids),
    }
    coverage_path = staging_dir / 'coverage.json'
    dump_json(coverage_path, coverage, compact=True)
    coverage_artifact = {
        'id': 'coverage',
        'filename': 'coverage.json',
        'bytes': coverage_path.stat().st_size,
        'downloadBytes': coverage_path.stat().st_size,
        'installedBytes': coverage_path.stat().st_size,
        'encoding': 'identity',
        'sha256': sha256_path(coverage_path),
        'required': False,
    }
    dependencies = json.loads(routes_meta.get('dependenciesJson') or '{}')
    routes_size = routes_path.stat().st_size
    routes_sha = sha256_path(routes_path)
    included_artifact = {
        'id': 'includedRoutes',
        'filename': 'routes.sqlite',
        'bytes': routes_size,
        'downloadBytes': routes_size,
        'installedBytes': routes_size,
        'encoding': 'identity',
        'sha256': routes_sha,
        'required': False,
        'schemaVersion': 2,
        'regionID': region_id,
        'catalogRevision': routes_meta.get('catalogRevision'),
        'compatibleMapRevision': routes_meta.get('compatibleMapRevision'),
        'dependencies': dependencies,
    }
    if cfg.get('routeCount'):
        included_artifact['routeCount'] = cfg['routeCount']
    artifacts = list(base_artifacts)
    artifacts.append(coverage_artifact)
    artifacts.append(included_artifact)
    manifest['artifacts'] = artifacts
    staging_dir.mkdir(parents=True, exist_ok=True)
    dump_json(staging_dir / 'manifest.json', manifest)
    for artifact in artifacts:
        filename = artifact['filename']
        if filename == 'coverage.json':
            continue
        if filename == 'routes.sqlite':
            link_or_copy(routes_path, staging_dir / filename)
            continue
        link_or_copy(source_pack / filename, staging_dir / filename)
    write_catalog(source_pack, catalog_path, manifest, artifacts, generated_at)
    archive_path.parent.mkdir(parents=True, exist_ok=True)
    if archive_path.exists():
        archive_path.unlink()
    with zipfile.ZipFile(archive_path, 'x', compression=zipfile.ZIP_STORED, allowZip64=False) as archive:
        archive.write(staging_dir / 'manifest.json', 'manifest.json')
        for artifact in artifacts:
            archive.write(staging_dir / artifact['filename'], artifact['filename'])
    validation = validate_archive(archive_path, staging_dir)
    validation.update({'regionID': region_id, 'revision': cfg['revision'], 'archive': str(archive_path.relative_to(ROOT)),
                       'staging': str(staging_dir.relative_to(ROOT)), 'catalog': str(catalog_path.relative_to(ROOT))})
    return validation


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--config', type=Path, required=True)
    args = parser.parse_args()
    config = load_json(args.config)
    output_root = ROOT / config['outputRoot']
    generated_at = config.get('generatedAt') or '2026-12-28T21:49:20Z'
    results = []
    for cfg in config['regions']:
        results.append(build_region(cfg, output_root, generated_at))
    summary = {'generatedAt': generated_at, 'regions': results}
    validation_dir = output_root / 'validation'
    validation_dir.mkdir(parents=True, exist_ok=True)
    for result in results:
        dump_json(validation_dir / f"{result['regionID']}-validation.json", result)
    dump_json(validation_dir / 'summary.json', summary)
    print(json.dumps(summary, indent=2))
    return 0


if __name__ == '__main__':
    sys.exit(main())
