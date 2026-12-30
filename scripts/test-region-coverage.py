#!/usr/bin/env python3
"""Run the archive coverage-parity gate for the shipped legacy region packs."""

import json
from pathlib import Path
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]
PACKS = {"tahoe": "TahoeDevelopment", "glacier": "GlacierNationalPark"}


def main():
    fixtures = json.loads((ROOT / "web/coverage-fixtures.json").read_text())
    failed = False
    for region, directory in PACKS.items():
        bbox = fixtures["regions"][region]["footprint"]
        named = fixtures["footprints"][region]
        if bbox != [named[field] for field in ("west", "south", "east", "north")]:
            print(f"{region}: fixture bounds disagree", file=sys.stderr)
            failed = True
            continue
        print(f"==> {region} coverage", flush=True)
        result = subprocess.run([
            sys.executable, str(ROOT / "scripts/validate_coverage_parity.py"),
            "--footprint=" + ",".join(map(str, bbox)), "--pack-dir",
            str(ROOT / "TrailMap" / directory),
        ], check=False)
        failed |= result.returncode != 0
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
