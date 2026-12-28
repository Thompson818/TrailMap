#!/usr/bin/env python3
"""Run TrailMap's host checks or a bounded native UI lane."""

import argparse
import fcntl
import hashlib
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
SUITE = "TrailMapUITests/TrailMapUITests"
COMMON = [
    "TrailMap/Geo.swift",
    "TrailMap/RegionMap.swift",
    "TrailMap/RouteModels.swift",
    "TrailMap/TahoeRouting.swift",
    "TrailMap/RouteBundle.swift",
    "TrailMap/IncludedRouteCatalog.swift",
]


def run(label, command, timeout, artifacts):
    start = time.monotonic()
    print(f"==> {label} ({timeout}s limit)", flush=True)
    log = artifacts / (label + ".log")
    with log.open("w") as stream:
        proc = subprocess.Popen(command, cwd=ROOT, stdout=stream,
                                stderr=subprocess.STDOUT, start_new_session=True)
        try:
            result = proc.wait(timeout=timeout)
        except (subprocess.TimeoutExpired, KeyboardInterrupt) as error:
            os.killpg(proc.pid, signal.SIGTERM)
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                os.killpg(proc.pid, signal.SIGKILL)
                proc.wait()
            result = 124 if isinstance(error, subprocess.TimeoutExpired) else 130
    print(f"{label}: {time.monotonic() - start:.1f}s, exit {result} ({log})", flush=True)
    lines = log.read_text(errors="replace").splitlines()
    if result != 0 or label.startswith("check-"):
        print("\n".join(lines[-30:]))
    return result


def fast(artifacts, cache):
    jobs = [
        ("route-bundle", "Tests/RouteBundleSmoke.swift", [str(artifacts / "smoke.trailmaproute")]),
        ("tahoe-routing", "Tests/TahoeRoutingSmoke.swift", ["TrailMap/TahoeDevelopment", str(artifacts)]),
        ("included-routes", "Tests/IncludedRouteCatalogSmoke.swift", ["TestFixtures/routes.sqlite"]),
    ]
    toolchain = subprocess.check_output(["xcrun", "swiftc", "--version"], timeout=15)
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], timeout=15)
    host_cache = cache / "Host"
    host_cache.mkdir(parents=True, exist_ok=True)
    with (host_cache / "runner.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print(f"BLOCKED: another run owns {host_cache}", file=sys.stderr)
            return 75
        for name, test, arguments in jobs:
            key = hashlib.sha256(toolchain + sdk + Path(__file__).read_bytes())
            for source in [*COMMON, test]:
                key.update(source.encode() + b"\0")
                key.update((ROOT / source).read_bytes())
            binary = host_cache / f"{name}-{key.hexdigest()}"
            if not binary.is_file():
                # A failed or interrupted compiler invocation must not leave a cache hit.
                output = host_cache / f".{binary.name}-{os.getpid()}"
                try:
                    result = run(f"build-{name}", ["xcrun", "swiftc", "-Onone", *COMMON, test, "-o", str(output)],
                                 120, artifacts)
                    if result:
                        return result
                    output.replace(binary)
                finally:
                    output.unlink(missing_ok=True)
            else:
                print(f"{name}: reusing compiled host check", flush=True)
            result = run(f"check-{name}", [str(binary), *arguments], 30, artifacts)
            if result:
                return result
    return 0


def simulator(lane, udid, cache, artifacts):
    cache.mkdir(parents=True, exist_ok=True)
    with (cache / "runner.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print(f"BLOCKED: another run owns {cache}", file=sys.stderr)
            return 75
        shared = ["xcodebuild", "-project", "TrailMap.xcodeproj", "-scheme", "TrailMap",
                  "-destination", f"platform=iOS Simulator,id={udid}", "-derivedDataPath",
                  str(cache / "DerivedData"), "-parallel-testing-enabled", "NO"]
        result = run("simulator-ready", ["xcrun", "simctl", "bootstatus", udid, "-b"], 90, artifacts)
        if result:
            return result
        result = run("build-for-testing", [*shared, "build-for-testing"], 300, artifacts)
        if result:
            return result
        selection = {
            "echo": [f"-only-testing:{SUITE}/testEchoLakeMixedRoute"],
            "render": [f"-only-testing:{SUITE}/testContoursRenderEvidence"],
            "release": [],
        }[lane]
        result = run(lane, [*shared, "-resultBundlePath", str(artifacts / f"{lane}.xcresult"),
                            "-test-timeouts-enabled", "YES", "-maximum-test-execution-time-allowance",
                            "120", *selection, "test-without-building"],
                     {"echo": 180, "render": 180, "release": 1200}[lane], artifacts)
        if result:
            run("last-screen", ["xcrun", "simctl", "io", udid, "screenshot",
                                str(artifacts / "last-screen.png")], 15, artifacts)
        return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("lane", choices=("fast", "echo", "render", "release"))
    parser.add_argument("--simulator", default=os.environ.get("TRAILMAP_QA_SIMULATOR"),
                        help="UUID of a dedicated QA simulator, never a personal simulator")
    parser.add_argument("--cache", type=Path, default=Path.home() / "Library/Caches/TrailMapQA",
                        help="Cache root for this checkout; use a distinct root for concurrent checkouts")
    args = parser.parse_args()
    if args.lane != "fast" and not re.fullmatch(r"[0-9a-fA-F-]{36}", args.simulator or ""):
        parser.error("UI lanes require --simulator <dedicated QA simulator UUID>")
    artifacts = Path(tempfile.mkdtemp(prefix=f"trailmap-{args.lane}-")).resolve()
    print(f"Artifacts: {artifacts}", flush=True)
    cache = args.cache.expanduser().resolve()
    if args.lane == "fast":
        return fast(artifacts, cache)
    return simulator(args.lane, args.simulator, cache, artifacts)


if __name__ == "__main__":
    sys.exit(main())
