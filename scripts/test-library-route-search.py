#!/usr/bin/env python3
"""Build and run the portable Library repository route-search smoke test.

The test uses only in-memory repositories, catalogs, index artifacts, and pack
states. It performs no network requests and never invokes pack installation.
"""

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]
SOURCES = [
    ROOT / "TrailMap/RepositoryRouteSearch.swift",
    ROOT / "TrailMap/OfflinePacks.swift",
    ROOT / "TrailMap/LibraryRepositoryRouteSearch.swift",
    ROOT / "Tests/LibraryRepositoryRouteSearchSmoke.swift",
]


def swiftc_command() -> str:
    if os.name != "nt" and shutil.which("xcrun"):
        return "xcrun"
    return shutil.which("swiftc") or "swiftc"


def main() -> int:
    with tempfile.TemporaryDirectory(prefix="trailmap-library-route-search-") as temporary:
        executable = Path(temporary) / ("library-route-search-smoke.exe" if os.name == "nt" else "library-route-search-smoke")
        compiler = swiftc_command()
        compile_command = (
            [compiler, "swiftc"] if compiler == "xcrun" else [compiler]
        ) + [
            "-swift-version", "5",
            "-Onone",
            "-D", "TRAILMAP_PORTABLE_CORE",
            *[str(source) for source in SOURCES],
            "-o", str(executable),
        ]
        print("==> compile portable library route-search smoke", flush=True)
        subprocess.run(compile_command, cwd=ROOT, check=True)
        print("==> run portable library route-search smoke", flush=True)
        subprocess.run([str(executable)], cwd=ROOT, check=True)
        print("library-route-search: PASS", flush=True)
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except subprocess.CalledProcessError as error:
        raise SystemExit(error.returncode)
