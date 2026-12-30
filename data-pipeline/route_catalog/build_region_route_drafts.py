#!/usr/bin/env python3
"""Build schema-v1 review drafts for multiple region packs.

This is orchestration only. The output remains draft review material; production
publication requires the schema-v2 publisher and editorial approval.
"""
from __future__ import annotations

import argparse
import json
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--recipe-root', type=Path, required=True)
    parser.add_argument('--build-root', type=Path, default=Path('data-pipeline/build'))
    parser.add_argument('--output-root', type=Path, required=True)
    parser.add_argument('--regions', nargs='+', required=True)
    parser.add_argument('--python', default=sys.executable)
    parser.add_argument('--jobs', type=int, default=3, help='parallel region builds; each loads an independent routing graph')
    args = parser.parse_args()
    builder = Path(__file__).with_name('build_tahoe_routes.py')

    def build_region(region):
        recipes = args.recipe_root / region / f'{region}-recipes.json'
        pack = args.build_root / region / 'pack'
        output = args.output_root / region / 'draft-v1'
        if output.exists():
            return {'region': region, 'returnCode': 2, 'stderr': f'output already exists: {output}'}
        command = [args.python, str(builder), '--pack', str(pack), 'build', '--recipes', str(recipes), '--output', str(output)]
        completed = subprocess.run(command, capture_output=True, text=True)
        report = {'region': region, 'command': command, 'returnCode': completed.returncode}
        if completed.stdout.strip():
            try:
                report['result'] = json.loads(completed.stdout)
            except Exception:
                report['stdout'] = completed.stdout[-4000:]
        if completed.stderr.strip():
            report['stderr'] = completed.stderr[-4000:]
        return report

    jobs = max(1, min(args.jobs, len(args.regions)))
    with ThreadPoolExecutor(max_workers=jobs) as pool:
        unordered = list(pool.map(build_region, args.regions))
    order = {region: index for index, region in enumerate(args.regions)}
    reports = sorted(unordered, key=lambda report: order[report['region']])
    failures = [
        {'region': report['region'], 'error': report.get('stderr') or 'builder failed'}
        for report in reports if report['returnCode']
    ]
    args.output_root.mkdir(parents=True, exist_ok=True)
    (args.output_root / 'draft-build-report.json').write_text(json.dumps({'reports': reports, 'failures': failures}, indent=2, allow_nan=False) + '\n')
    print(json.dumps({'regions': len(reports), 'failures': len(failures), 'report': str(args.output_root / 'draft-build-report.json')}, indent=2))
    return 1 if failures else 0


if __name__ == '__main__':
    raise SystemExit(main())
