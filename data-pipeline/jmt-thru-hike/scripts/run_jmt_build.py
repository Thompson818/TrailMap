#!/usr/bin/env python3
"""Thin ordered driver for the JMT corridor pilot build.

The driver intentionally invokes the component scripts as subprocesses rather
than reimplementing tiling logic. It reads exact coverage/processing envelopes
from ``jmt-corridor-plan-<width>.json`` after the offline corridor step, so the
large network acquisition bounds and the smaller advertised coverage bounds can
never be accidentally transposed.

Network steps (Overpass and Terrarium) are explicit steps in the sequence;
use ``--steps corridor,chain`` or ``--dry-run`` for offline review. Nothing in
this file downloads data by itself.
"""
from __future__ import annotations

import argparse
import json
import subprocess
import sys
import time
from pathlib import Path

JMT_DIR = Path(__file__).resolve().parents[1]
PIPELINE_DIR = JMT_DIR.parent
DEFAULT_BUILD = PIPELINE_DIR / 'build' / 'jmt-thru-hike'
ALL_STEPS = [
    'corridor', 'chain', 'overpass', 'filter', 'base', 'terrarium', 'terrain',
    'contours', 'routing', 'elevation', 'cartography', 'assemble', 'validate',
]
NETWORK_STEPS = {'overpass', 'terrarium'}


def csv(mapping: dict) -> str:
    return ','.join(str(mapping[key]) for key in ('west', 'south', 'east', 'north'))


def write_json(path: Path, value) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2, sort_keys=True, ensure_ascii=False, allow_nan=False) + '\n', encoding='utf-8')


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-root', type=Path, default=DEFAULT_BUILD)
    parser.add_argument('--width-km', type=float, default=8.0)
    parser.add_argument('--revision', default='jmt-thru-hike-v1-candidate1')
    parser.add_argument('--steps', default=','.join(ALL_STEPS),
                        help='comma-separated ordered subset; default is the full build')
    parser.add_argument('--include-geometry', type=Path, action='append', default=[],
                        help='approved access/resupply geometry passed through to corridor builder')
    parser.add_argument('--tippecanoe', default='/tmp/trailmap-tools/opt/local/bin/tippecanoe')
    parser.add_argument('--pmtiles', default='/tmp/trailmap-tools/pmtiles/pmtiles')
    parser.add_argument('--contour-pixel-stride', type=int, default=2,
                        help='DEM sampling stride for contour generation (default 2)')
    parser.add_argument('--dry-run', action='store_true')
    args = parser.parse_args()
    if args.width_km <= 0:
        parser.error('--width-km must be positive')
    if args.contour_pixel_stride < 1:
        parser.error('--contour-pixel-stride must be >= 1')

    requested = [step.strip() for step in args.steps.split(',') if step.strip()]
    unknown = [step for step in requested if step not in ALL_STEPS]
    if unknown:
        parser.error(f'unknown steps: {unknown}; valid steps are {ALL_STEPS}')
    steps = [step for step in ALL_STEPS if step in requested]
    build = args.build_root.resolve()
    width_label = f'{args.width_km:g}'.replace('.', 'p') + 'km'
    corridor_dir = build / 'corridor'
    footprint_file = corridor_dir / f'jmt-corridor-footprint-{width_label}.geojson'
    plan_file = corridor_dir / f'jmt-corridor-plan-{width_label}.json'
    centerline_file = build / 'route-audit' / 'jmt-ordered-centerline.geojson'
    terrarium_source = build / 'terrarium-source' / 'terrarium-z13-processing.mbtiles'

    report = {'buildRoot': str(build), 'steps': {}, 'networkStepsPresent': [s for s in steps if s in NETWORK_STEPS]}
    started = time.time()

    def record(step, status, command, seconds=0.0):
        report['steps'][step] = {'status': status, 'seconds': round(seconds, 1), 'command': [str(x) for x in command]}

    def run(step, command):
        print(f'\n[jmt-build] {step}: ' + ' '.join(str(x) for x in command), flush=True)
        if args.dry_run:
            record(step, 'dry-run', command)
            return True
        start = time.time()
        proc = subprocess.run([str(x) for x in command], cwd=PIPELINE_DIR)
        elapsed = time.time() - start
        status = 'ok' if proc.returncode == 0 else f'failed(exit {proc.returncode})'
        record(step, status, command, elapsed)
        if proc.returncode != 0:
            print(f'[jmt-build] {step} failed with exit {proc.returncode}', file=sys.stderr, flush=True)
            return False
        return True

    def script(relative):
        return PIPELINE_DIR / relative

    def py():
        return sys.executable or 'python3'

    commands = {}
    corridor_cmd = [
        py(), script('jmt-thru-hike/scripts/build_jmt_corridor.py'),
        '--gpx', JMT_DIR / 'source-pin' / 'john-muir-osm-rel1244828.gpx',
        '--width-km', str(args.width_km),
        '--output', corridor_dir,
    ]
    for path in args.include_geometry:
        corridor_cmd.extend(['--include-geometry', path])
    commands['corridor'] = corridor_cmd
    commands['chain'] = [
        py(), script('jmt-thru-hike/scripts/chain_jmt_route.py'),
        '--gpx', JMT_DIR / 'source-pin' / 'john-muir-osm-rel1244828.gpx',
        '--output', build / 'route-audit',
    ]

    coverage_csv = '<run corridor step; coverageCsv unavailable>'
    processing_csv = '<run corridor step; processingBoundsCsv unavailable>'
    if plan_file.is_file():
        plan = json.loads(plan_file.read_text(encoding='utf-8'))
        coverage_csv = csv(plan['coverage'])
        processing_csv = csv(plan['processingBounds'])

    # Commands whose bounds are known only after corridor generation. In a real
    # (non-dry) run the driver refreshes these strings after the corridor step.
    def refresh_commands():
        commands['overpass'] = [
            py(), script('jmt-thru-hike/scripts/fetch_jmt_overpass.py'),
            # Use --option=value for signed CSV bounds: argparse otherwise treats
            # a leading negative west coordinate as another option on Windows/Linux alike.
            f'--bounds={processing_csv}',
            '--output', build / 'overpass-rectangular',
            '--reuse',
        ]
        commands['filter'] = [
            py(), script('jmt-thru-hike/scripts/filter_geojsonl_to_corridor.py'),
            '--footprint', footprint_file,
            '--input', build / 'overpass-rectangular' / 'work',
            '--output', build / 'base' / 'work',
        ]
        commands['base'] = [
            py(), script('jmt-thru-hike/scripts/build_jmt_native_tiles.py'),
            '--layer', f'transportation={build / "base" / "work" / "transportation.geojsonl"}',
            '--layer', f'water={build / "base" / "work" / "water.geojsonl"}',
            '--layer', f'landcover={build / "base" / "work" / "landcover.geojsonl"}',
            '--layer', f'place={build / "base" / "work" / "place.geojsonl"}',
            f'--bounds={coverage_csv}',
            '--footprint', footprint_file,
            '--output-archive', build / 'base' / 'jmt-thru-hike-base.pmtiles',
            '--min-zoom', '6',
            '--max-zoom', '15',
            '--profile', 'base',
            '--name', 'John Muir Trail',
            '--description', 'TrailMap John Muir Trail corridor vector basemap from OpenStreetMap (Overpass), corridor-clipped before tiling',
            '--attribution', 'Map data © OpenStreetMap contributors',
            '--pmtiles', args.pmtiles,
        ]
        commands['terrarium'] = [
            py(), script('jmt-thru-hike/scripts/fetch_jmt_terrarium.py'),
            f'--processing-bounds={processing_csv}',
            '--output', terrarium_source,
            '--reuse',
        ]
        commands['terrain'] = [
            py(), script('jmt-thru-hike/scripts/build_jmt_corridor_terrain.py'),
            '--footprint', footprint_file,
            f'--processing-bounds={processing_csv}',
            '--source-mbtiles', terrarium_source,
            '--output', build / 'terrain',
            '--pmtiles', args.pmtiles,
            '--min-zoom', '8',
            '--max-zoom', '12',
        ]
        commands['contours'] = [
            py(), script('jmt-thru-hike/scripts/build_jmt_corridor_contours.py'),
            '--footprint', footprint_file,
            f'--processing-bounds={processing_csv}',
            '--source-mbtiles', terrarium_source,
            '--output', build / 'contours' / 'contours.pmtiles',
            '--tippecanoe', args.tippecanoe,
            '--pmtiles', args.pmtiles,
            '--interval', '20',
            '--pixel-stride', str(args.contour_pixel_stride),
            '--min-zoom', '10',
            '--max-zoom', '14',
        ]
        commands['routing'] = [
            py(), script('jmt-thru-hike/scripts/build_jmt_graph_places.py'),
            '--work', build / 'base' / 'work',
            '--output', build / 'routing',
            f'--bounds={coverage_csv}',
            '--region-id', 'jmt-thru-hike',
        ]
        commands['elevation'] = [
            py(), script('jmt-thru-hike/scripts/build_jmt_corridor_elevation.py'),
            '--footprint', footprint_file,
            f'--processing-bounds={processing_csv}',
            '--source-mbtiles', terrarium_source,
            '--output', build / 'elevation',
        ]
        commands['cartography'] = [
            py(), script('jmt-thru-hike/scripts/build_jmt_cartography.py'),
            '--work', build / 'base' / 'work',
            '--footprint', footprint_file,
            '--output', build / 'cartography' / 'cartography-jmt-thru-hike.json',
        ]
        commands['assemble'] = [
            py(), script('jmt-thru-hike/scripts/assemble_jmt_pack.py'),
            '--build-root', build,
            '--footprint', footprint_file,
            '--output', build / 'pack',
            '--revision', args.revision,
            '--replace',
        ]
        commands['validate'] = [
            py(), script('jmt-thru-hike/scripts/validate_jmt_corridor_pack.py'),
            '--pack-dir', build / 'pack',
            '--footprint', footprint_file,
            '--centerline', centerline_file,
        ]

    refresh_commands()
    ok = True
    for step in steps:
        if step != 'corridor' and step not in commands:
            print(f'[jmt-build] internal error: no command for {step}', file=sys.stderr)
            ok = False
            break
        if not run(step, commands[step]):
            ok = False
            break
        if step == 'corridor' and not args.dry_run:
            if not plan_file.is_file():
                print(f'[jmt-build] corridor plan was not written: {plan_file}', file=sys.stderr)
                ok = False
                break
            plan = json.loads(plan_file.read_text(encoding='utf-8'))
            coverage_csv = csv(plan['coverage'])
            processing_csv = csv(plan['processingBounds'])
            refresh_commands()

    report['seconds'] = round(time.time() - started, 1)
    report['status'] = 'dry-run' if args.dry_run else ('ok' if ok else 'failed')
    write_json(build / 'jmt-build-report.json', report)
    status = report['status']
    report_path = build / 'jmt-build-report.json'
    print(f'\n[jmt-build] status={status}; report={report_path}', flush=True)
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
