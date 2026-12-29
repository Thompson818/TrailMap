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
from pathlib import Path


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--recipe-root', type=Path, required=True)
    parser.add_argument('--build-root', type=Path, default=Path('data-pipeline/build'))
    parser.add_argument('--output-root', type=Path, required=True)
    parser.add_argument('--regions', nargs='+', required=True)
    parser.add_argument('--python', default=sys.executable)
    args = parser.parse_args()
    builder = Path(__file__).with_name('build_tahoe_routes.py')
    reports = []
    failures = []
    for region in args.regions:
        recipes = args.recipe_root / region / f'{region}-recipes.json'
        pack = args.build_root / region / 'pack'
        output = args.output_root / region / 'draft-v1'
        if output.exists():
            failures.append({'region': region, 'error': f'output already exists: {output}'})
            continue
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
        reports.append(report)
        if completed.returncode:
            failures.append({'region': region, 'error': completed.stderr.strip() or 'builder failed'})
    args.output_root.mkdir(parents=True, exist_ok=True)
    (args.output_root / 'draft-build-report.json').write_text(json.dumps({'reports': reports, 'failures': failures}, indent=2, allow_nan=False) + '\n')
    print(json.dumps({'regions': len(reports), 'failures': len(failures), 'report': str(args.output_root / 'draft-build-report.json')}, indent=2))
    return 1 if failures else 0


if __name__ == '__main__':
    raise SystemExit(main())
