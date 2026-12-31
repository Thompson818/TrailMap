#!/usr/bin/env python3
"""Build schema-compatible vector PMTiles without Tippecanoe.

This is the native-Windows corridor builder used by the JMT pilot. It keeps the
existing Glacier/Overpass layer contract (transportation/water/landcover/place
or contour), delegates Web-Mercator slicing and MVTv2 protobuf encoding to the
small MapLibre-based Node helper in ``mvt_tile_geojsonl.mjs``, writes a normal
gzip-compressed-vector MBTiles container, and converts it with the official
portable Protomaps PMTiles CLI.

The generated archive is not intended to be bit-identical to Tippecanoe. Its
format contract is the same: gzip MVTv2 tiles, schema layer names/properties,
z/x/y tile matrix, bounds/zoom metadata, and a 500 kB per-tile budget. The
low-zoom semantic filtering is documented in the Node helper and tile report.
"""
from __future__ import annotations

import argparse
import gzip
import hashlib
import json
import math
import shutil
import sqlite3
import subprocess
import sys
import time
from pathlib import Path

from shapely.geometry import box, shape
from shapely.ops import unary_union

JMT_DIR = Path(__file__).resolve().parents[1]
PIPELINE_DIR = JMT_DIR.parent
DEFAULT_NODE_MODULES = PIPELINE_DIR / 'build' / 'tools' / 'vector-tile-node' / 'node_modules'
DEFAULT_PMTILES = PIPELINE_DIR / 'build' / 'tools' / 'pmtiles-cli' / 'pmtiles.exe'
DEFAULT_NODE_CANDIDATES = (
    Path(r'C:\Program Files\nodejs\node.exe'),
    Path(r'C:\Program Files (x86)\nodejs\node.exe'),
)


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def parse_bounds(value: str) -> tuple[float, float, float, float]:
    parts = [float(part) for part in value.split(',')]
    if len(parts) != 4:
        raise argparse.ArgumentTypeError('bounds must be west,south,east,north')
    west, south, east, north = parts
    if not west < east or not south < north:
        raise argparse.ArgumentTypeError('invalid bounds')
    return west, south, east, north


def layer_spec(value: str) -> tuple[str, Path]:
    if '=' not in value:
        raise argparse.ArgumentTypeError('layer must be name=path')
    name, filename = value.split('=', 1)
    if not name or not filename:
        raise argparse.ArgumentTypeError('layer must be name=path')
    return name, Path(filename)


def default_node() -> str:
    for candidate in DEFAULT_NODE_CANDIDATES:
        if candidate.is_file():
            return str(candidate)
    return 'node'


def property_type(value) -> str | None:
    if value is None:
        return None
    if isinstance(value, bool):
        return 'Boolean'
    if isinstance(value, (int, float)):
        return 'Number'
    return 'String'


def scan_vector_layers(layers: list[tuple[str, Path]], min_zoom: int, max_zoom: int) -> list[dict]:
    result = []
    for name, path in layers:
        fields: dict[str, str] = {}
        feature_count = 0
        with path.open('r', encoding='utf-8') as stream:
            for line in stream:
                if not line.strip():
                    continue
                feature_count += 1
                try:
                    feature = json.loads(line)
                except json.JSONDecodeError:
                    continue
                for key, value in (feature.get('properties') or {}).items():
                    kind = property_type(value)
                    if kind is None:
                        continue
                    previous = fields.get(key)
                    if previous is None:
                        fields[key] = kind
                    elif previous != kind:
                        # MVT values are typed per value. Tippecanoe's metadata
                        # uses a single field type; mixed OSM data degrades to String.
                        fields[key] = 'String'
        # Keep this object strictly in the conventional Tippecanoe vector-layer
        # metadata shape; per-file input counts remain in the native tile report.
        _ = feature_count
        result.append({
            'id': name,
            'description': '',
            'minzoom': min_zoom,
            'maxzoom': max_zoom,
            'fields': dict(sorted(fields.items())),
        })
    return result


def read_footprint(path: Path):
    data = json.loads(path.read_text(encoding='utf-8'))
    if data.get('type') == 'FeatureCollection':
        geometries = [feature.get('geometry') for feature in data.get('features', [])]
    elif data.get('type') == 'Feature':
        geometries = [data.get('geometry')]
    else:
        geometries = [data]
    shapes = []
    for geometry in geometries:
        if geometry:
            geom = shape(geometry)
            if geom.is_empty or not geom.is_valid:
                raise ValueError(f'invalid footprint geometry in {path}')
            shapes.append(geom)
    if not shapes:
        raise ValueError(f'no footprint geometry in {path}')
    return unary_union(shapes)


def tile_bbox(z: int, x: int, y: int):
    scale = 1 << z
    west = x / scale * 360.0 - 180.0
    east = (x + 1) / scale * 360.0 - 180.0

    def latitude(row: int) -> float:
        return math.degrees(math.atan(math.sinh(math.pi * (1.0 - 2.0 * row / scale))))

    return box(west, latitude(y + 1), east, latitude(y))


def read_entries(report_path: Path, tile_root: Path, max_tile_bytes: int, footprint=None) -> tuple[list[dict], list[dict]]:
    report = json.loads(report_path.read_text(encoding='utf-8'))
    entries = []
    omitted_outside = []
    for entry in report.get('entries', []):
        z, x, y = int(entry['z']), int(entry['x']), int(entry['y'])
        relative = entry['file']
        if footprint is not None and tile_bbox(z, x, y).disjoint(footprint):
            # MVT tiles conventionally carry a rendering buffer. A line clipped
            # exactly at the corridor edge can therefore create a tile whose
            # interior is wholly outside the advertised polygon even though its
            # encoded bytes only occupy that tile's buffer. Such payload is not
            # visible inside the tile and must not be shipped under the strict
            # corridor coverage contract.
            omitted_outside.append({'z': z, 'x': x, 'y': y, 'bytes': int(entry['bytes'])})
            continue
        path = tile_root / relative
        blob = path.read_bytes()
        if len(blob) != int(entry['bytes']):
            raise ValueError(f'{relative}: report byte count mismatch')
        if len(blob) > max_tile_bytes:
            raise ValueError(f'{relative}: {len(blob)} gzip bytes exceeds budget {max_tile_bytes}')
        if blob[:2] != b'\x1f\x8b':
            raise ValueError(f'{relative}: tile is not gzip-compressed')
        raw = gzip.decompress(blob)
        if len(raw) != int(entry['rawBytes']):
            raise ValueError(f'{relative}: decompressed byte count mismatch')
        if not raw:
            raise ValueError(f'{relative}: empty MVT payload')
        entries.append({
            'z': z, 'x': x, 'y': y,
            'blob': blob, 'features': int(entry['features']),
        })
    if not entries:
        raise ValueError(f'no vector tiles were generated; see {report_path}')
    entries.sort(key=lambda item: (item['z'], item['x'], item['y']))
    return entries, omitted_outside


def write_mbtiles(path: Path, entries: list[dict], metadata: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.unlink(missing_ok=True)
    db = sqlite3.connect(path)
    try:
        db.execute('PRAGMA journal_mode=OFF')
        db.execute('PRAGMA synchronous=OFF')
        db.execute('CREATE TABLE metadata (name TEXT, value TEXT)')
        db.execute('CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB)')
        db.execute('CREATE UNIQUE INDEX tile_index ON tiles (zoom_level, tile_column, tile_row)')
        for key, value in sorted(metadata.items()):
            db.execute('INSERT INTO metadata VALUES (?, ?)', (key, str(value)))
        rows = []
        for entry in entries:
            z, x, y = entry['z'], entry['x'], entry['y']
            tms_y = (1 << z) - 1 - y
            rows.append((z, x, tms_y, entry['blob']))
        db.executemany('INSERT INTO tiles VALUES (?, ?, ?, ?)', rows)
        db.commit()
        if db.execute('PRAGMA quick_check').fetchone()[0] != 'ok':
            raise ValueError(f'{path} failed sqlite quick_check')
    finally:
        db.close()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--layer', type=layer_spec, action='append', required=True,
                        help='name=file.geojsonl; repeat in stable layer order')
    parser.add_argument('--bounds', type=parse_bounds, required=True)
    parser.add_argument('--footprint', type=Path,
                        help='optional truthful corridor polygon; tiles wholly outside it are not packaged')
    parser.add_argument('--output-archive', type=Path, required=True)
    parser.add_argument('--work-dir', type=Path)
    parser.add_argument('--min-zoom', type=int, required=True)
    parser.add_argument('--max-zoom', type=int, required=True)
    parser.add_argument('--profile', choices=('base', 'contour'), default='base')
    parser.add_argument('--name', required=True)
    parser.add_argument('--description', required=True)
    parser.add_argument('--attribution', required=True)
    parser.add_argument('--node', default=default_node())
    parser.add_argument('--module-root', type=Path, default=DEFAULT_NODE_MODULES)
    parser.add_argument('--pmtiles', default=str(DEFAULT_PMTILES))
    parser.add_argument('--max-tile-bytes', type=int, default=500000)
    parser.add_argument('--keep-tiles', action='store_true',
                        help='retain the per-tile staging directory after MBTiles packaging')
    args = parser.parse_args()

    try:
        if args.min_zoom < 0 or args.max_zoom > 24 or args.min_zoom > args.max_zoom:
            raise ValueError('invalid zoom range')
        module_root = args.module_root.resolve()
        if not (module_root / '@maplibre' / 'geojson-vt').is_dir():
            raise ValueError(f'MapLibre geojson-vt is not installed under {module_root}')
        if not (module_root / '@maplibre' / 'vt-pbf').is_dir():
            raise ValueError(f'MapLibre vt-pbf is not installed under {module_root}')
        for name, layer_path in args.layer:
            if not layer_path.is_file() or layer_path.stat().st_size == 0:
                raise ValueError(f'missing/empty {name} layer: {layer_path}')

        output_archive = args.output_archive.resolve()
        output_archive.parent.mkdir(parents=True, exist_ok=True)
        work = (args.work_dir.resolve() if args.work_dir else
                output_archive.parent / f'{output_archive.stem}-native-tiles')
        tile_root = work / 'tiles'
        report_path = work / 'tile-report.json'
        if work.exists():
            shutil.rmtree(work)
        tile_root.mkdir(parents=True)

        helper = JMT_DIR / 'scripts' / 'mvt_tile_geojsonl.mjs'
        bounds_csv = ','.join(str(v) for v in args.bounds)
        command = [
            str(args.node), str(helper),
            '--module-root', str(module_root),
            '--output', str(tile_root),
            '--tile-report', str(report_path),
            '--bounds', bounds_csv,
            '--min-zoom', str(args.min_zoom),
            '--max-zoom', str(args.max_zoom),
            '--profile', args.profile,
            '--max-tile-bytes', str(args.max_tile_bytes),
        ]
        for name, layer_path in args.layer:
            command.extend(['--layer', f'{name}={layer_path.resolve()}'])
        print('+ ' + ' '.join(command), flush=True)
        started = time.time()
        subprocess.run(command, check=True, cwd=PIPELINE_DIR)
        seconds = time.time() - started

        footprint = read_footprint(args.footprint.resolve()) if args.footprint else None
        entries, omitted_outside = read_entries(report_path, tile_root, args.max_tile_bytes, footprint)
        west, south, east, north = args.bounds
        vector_layers = scan_vector_layers(args.layer, args.min_zoom, args.max_zoom)
        metadata = {
            'name': args.name,
            'description': args.description,
            'attribution': args.attribution,
            'format': 'pbf',
            'minzoom': str(args.min_zoom),
            'maxzoom': str(args.max_zoom),
            'bounds': f'{west},{south},{east},{north}',
            'center': f'{(west + east) / 2},{(south + north) / 2},{args.max_zoom}',
            'type': 'overlay',
            'version': '2',
            'generator': 'jmt-native-mvt builder; @maplibre/geojson-vt 7.1.1; @maplibre/vt-pbf 4.3.5',
            'generator_options': (
                f'profile={args.profile}; semantic zoom filtering; extent=4096; gzip level 9; '
                f'max_tile_bytes={args.max_tile_bytes}'
            ),
            'json': json.dumps({'vector_layers': vector_layers}, separators=(',', ':'), sort_keys=True),
        }
        mbtiles = output_archive.with_suffix('.mbtiles')
        write_mbtiles(mbtiles, entries, metadata)
        output_archive.unlink(missing_ok=True)
        subprocess.run([str(args.pmtiles), 'convert', str(mbtiles), str(output_archive)], check=True, cwd=PIPELINE_DIR)
        if not output_archive.is_file() or output_archive.stat().st_size == 0:
            raise ValueError(f'PMTiles conversion did not produce {output_archive}')

        report = json.loads(report_path.read_text(encoding='utf-8'))
        summary = {
            'archive': str(output_archive),
            'mbtiles': str(mbtiles),
            'bytes': output_archive.stat().st_size,
            'sha256': sha256_file(output_archive),
            'tiles': len(entries),
            'gzipTileBytes': sum(len(entry['blob']) for entry in entries),
            'featureCount': sum(entry['features'] for entry in entries),
            'bounds': list(args.bounds),
            'minZoom': args.min_zoom,
            'maxZoom': args.max_zoom,
            'profile': args.profile,
            'nodeSeconds': round(seconds, 1),
            'maxTileBytes': args.max_tile_bytes,
            'largestTiles': report.get('largestTiles', []),
            'perZoom': report.get('perZoom', {}),
            'semanticFiltering': report.get('semanticFiltering'),
            'oversizedTilesSkipped': report.get('oversizedTilesSkipped'),
            'footprint': str(args.footprint.resolve()) if args.footprint else None,
            'omittedWhollyOutsideFootprintTiles': len(omitted_outside),
            'omittedWhollyOutsideFootprintTileExamples': omitted_outside[:100],
        }
        summary_path = output_archive.parent / f'{output_archive.stem}-native-build.json'
        summary_path.write_text(json.dumps(summary, indent=2, sort_keys=True, allow_nan=False) + '\n', encoding='utf-8')
        if not args.keep_tiles:
            shutil.rmtree(tile_root)
        print(json.dumps(summary, indent=2, sort_keys=True), flush=True)
        print(f'wrote {summary_path}', flush=True)
        return 0
    except (OSError, ValueError, json.JSONDecodeError, sqlite3.Error, subprocess.CalledProcessError) as exc:
        print(f'error: {exc}', file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main())
