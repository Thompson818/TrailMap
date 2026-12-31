#!/usr/bin/env python3
"""Config-driven region build orchestrator (spec §Build-contract).

Usage:
  python3 build_region.py build-region --config regions/glacier-national-park.json \
      [--output build] [--only base,contours] [--dry-run]

Reads regions/<id>.json (id, name, footprint, sources, zooms, standardComponents,
capabilities, pipeline adapters) and runs the EXISTING per-component scripts
through thin adapters — it does not reimplement any tiling logic:

  * base vectors      -> build_glacier_pmtiles.py / build_tahoe_pmtiles.py
  * terrain (DEM PNG) -> build_terrain_from_terrarium.py (Terrarium-sourced, full footprint)
                         or build_tahoe_terrain_pmtiles.py (legacy 3DEP GeoTIFF path)
  * contours          -> build_region_contours_from_terrarium.py
  * places/routing    -> build_glacier_graph.py / build_tahoe_places.py +
                         build_tahoe_development.py + compact_tahoe_pack.py

After each adapter finishes, the artifact(s) are inspected (pmtiles header for
archives, sqlite meta tables for graph/places) and a per-component catalog is
emitted to <output>/<region-id>-catalog.json with sha256, bytes, zooms, declared
bounds/coverage and capability flags, conforming to the spec §Manifest-and-lifecycle
shape so both clients can consume one catalog format.

Tool paths default to the Round-5 toolchain locations and can be overridden with
--tippecanoe / --pmtiles-cli. Network access is required for adapters whose config
uses --download or Overpass fetching; staged inputs are reused where present.
"""
from __future__ import annotations
import argparse
import hashlib
import json
import os
import sqlite3
import subprocess
import sys
import time
from pathlib import Path

PIPELINE_DIR = Path(__file__).resolve().parent
DEFAULT_TIPPECANOE = '/tmp/trailmap-tools/opt/local/bin/tippecanoe'
DEFAULT_PMTILES = '/tmp/trailmap-tools/pmtiles/pmtiles'


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, 'rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def inspect_artifact(path: Path):
    """Return catalog detail for one artifact: bytes/sha256 plus zooms+bounds for
    PMTiles archives or node/edge counts for graph.sqlite."""
    info = {
        'filename': path.name,
        'bytes': path.stat().st_size,
        'sha256': sha256(path),
    }
    if path.suffix == '.pmtiles':
        try:
            from pmtiles.reader import Reader, MemorySource
            with open(path, 'rb') as f:
                reader = Reader(MemorySource(f.read()))
            header = reader.header()
            info['minZoom'] = header['min_zoom']
            info['maxZoom'] = header['max_zoom']
            info['bounds'] = [header['min_lon_e7'] / 1e7, header['min_lat_e7'] / 1e7,
                              header['max_lon_e7'] / 1e7, header['max_lat_e7'] / 1e7]
            info['tileType'] = str(header['tile_type']).split('.')[-1]
        except Exception as exc:  # pragma: no cover - diagnostic only
            info['inspectError'] = str(exc)
    elif path.name == 'graph.sqlite':
        db = sqlite3.connect(f'file:{path}?mode=ro', uri=True)
        try:
            meta = dict(db.execute('SELECT key,value FROM meta'))
            info['nodes'] = int(meta.get('nodeCount', 0))
            info['physicalEdges'] = int(meta.get('physicalEdgeCount', 0))
            info['zooms'] = None
        finally:
            db.close()
    elif path.name == 'places.sqlite':
        db = sqlite3.connect(f'file:{path}?mode=ro', uri=True)
        try:
            info['places'] = db.execute('SELECT COUNT(*) FROM places').fetchone()[0]
        finally:
            db.close()
    return info


def expand(value, mapping):
    if isinstance(value, str):
        return value.format(**mapping)
    if isinstance(value, list):
        return [expand(v, mapping) for v in value]
    return value


def run_component(name, spec, mapping, env, dry_run, log):
    script = PIPELINE_DIR / spec['script']
    args = expand(spec.get('args', []), mapping)
    command = [sys.executable, str(script)] + [str(a) for a in args]
    print(f'[build-region] component {name}: {" ".join(command)}', flush=True)
    if dry_run:
        return {'status': 'dry-run'}
    start = time.time()
    proc = subprocess.run(command, cwd=PIPELINE_DIR, env=env,
                          stdout=log, stderr=subprocess.STDOUT)
    elapsed = time.time() - start
    status = 'ok' if proc.returncode == 0 else f'failed(exit {proc.returncode})'
    print(f'[build-region] component {name}: {status} in {elapsed:.0f}s', flush=True)
    return {'status': status, 'seconds': round(elapsed, 1)}


def cmd_build_region(args):
    config_path = Path(args.config)
    if not config_path.is_absolute():
        config_path = PIPELINE_DIR / config_path
    config = json.loads(config_path.read_text())
    region_id = config['id']
    build_root = Path(args.output)
    if not build_root.is_absolute():
        build_root = PIPELINE_DIR / build_root
    build_root.mkdir(parents=True, exist_ok=True)

    bounds = config['footprint']['bounds']
    mapping = {
        'build': str(build_root),
        'boundsCsv': ','.join(str(b) for b in bounds),
        'regionId': region_id,
    }
    env = dict(os.environ)
    env.setdefault('PATH', '/usr/bin:/bin:/usr/local/bin')
    # put tool dirs on PATH so adapters find tippecanoe/pmtiles by default name
    for tool in (args.tippecanoe, args.pmtiles_cli):
        tool_path = Path(tool)
        if tool_path.parent.is_dir():
            env['PATH'] = f"{tool_path.parent}{os.pathsep}{env['PATH']}"

    log_path = build_root / f'{region_id}-build.log'
    print(f'[build-region] region={region_id} log={log_path}', flush=True)

    only = set(args.only.split(',')) if args.only else None
    components = {}
    with open(log_path, 'a') as log:
        log.write(f'\n=== build-region {region_id} {time.strftime("%Y-%m-%d %H:%M:%S")} ===\n')
        for name, spec in config.get('pipeline', {}).items():
            key = name.split('+')[0] if '+' in name else name
            if only and not any(part in only for part in name.split('+')):
                continue
            if spec.get('optional') and not args.include_optional:
                print(f'[build-region] skipping optional component {name}', flush=True)
                continue
            result = run_component(name, spec, mapping, env, args.dry_run, log)
            artifacts = spec.get('artifacts') or ([spec['artifact']] if spec.get('artifact') else [])
            entries = []
            for artifact in artifacts:
                path = Path(expand(artifact, mapping))
                if path.is_file():
                    entries.append(inspect_artifact(path))
                else:
                    entries.append({'filename': path.name, 'missing': True})
            components[name] = {**result, 'artifacts': entries}

    catalog = {
        'schemaVersion': 1,
        'id': region_id,
        'name': config['name'],
        'profileVersion': config.get('profileVersion', 1),
        'generatedAt': time.strftime('%Y-%m-%dT%H:%M:%S'),
        'footprint': config['footprint'],
        'zooms': config.get('zooms'),
        'standardComponents': config.get('standardComponents'),
        'capabilities': config.get('capabilities'),
        'sources': config.get('sources'),
        'components': components,
    }
    catalog_path = build_root / f'{region_id}-catalog.json'
    catalog_path.write_text(json.dumps(catalog, indent=2, sort_keys=True) + '\n')
    print(f'[build-region] wrote {catalog_path}', flush=True)
    failed = [n for n, c in components.items() if str(c.get('status', '')).startswith('failed')]
    if failed:
        print(f'[build-region] FAILED components: {failed}', flush=True)
        return 1
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest='command', required=True)
    build = sub.add_parser('build-region', help='build one region from its config')
    build.add_argument('--config', required=True, help='regions/<id>.json')
    build.add_argument('--output', default='build', help='build staging root')
    build.add_argument('--only', help='comma-separated component filter')
    build.add_argument('--dry-run', action='store_true')
    build.add_argument('--include-optional', action='store_true')
    build.add_argument('--tippecanoe', default=DEFAULT_TIPPECANOE)
    build.add_argument('--pmtiles-cli', default=DEFAULT_PMTILES)
    args = parser.parse_args()
    if args.command == 'build-region':
        return cmd_build_region(args)


if __name__ == '__main__':
    sys.exit(main() or 0)
