#!/usr/bin/env python3
"""Run TrailMap's host checks or a bounded native UI lane."""

import argparse
import fcntl
import hashlib
import os
from pathlib import Path
import re
import shutil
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
    "TrailMap/RouteExplorer.swift",
]
BATTERY_CORE = [
    "TrailMap/BatteryTest/BatteryTestModel.swift",
    "TrailMap/BatteryTest/BatteryTestMetrics.swift",
    "TrailMap/BatteryTest/BatteryTestReport.swift",
    "TrailMap/BatteryTest/BatteryTestRunEngine.swift",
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


def production_direction_core():
    """Return the standalone production direction geometry/adapters.

    MapCanvas.swift contains UIKit/PDFKit renderer code and is no longer the
    owner of direction geometry. The host lane compiles the production module
    directly rather than extracting or copying implementation text.
    """
    source = ROOT / "TrailMap/RouteDirection.swift"
    if not source.is_file():
        raise RuntimeError("missing production direction module TrailMap/RouteDirection.swift")
    return source


def fast(artifacts, cache, requested_checks=None):
    included_route_arguments = ["TestFixtures/routes.sqlite"]
    pack_directories = ["TrailMap/TahoeDevelopment", "TrailMap/GlacierNationalPark", "TrailMap/YosemiteNationalPark"]
    if all((ROOT / directory / "manifest.json").is_file() and
           (ROOT / directory / "routes.sqlite").is_file()
           for directory in pack_directories):
        included_route_arguments += pack_directories
    jobs = [
        ("route-bundle", "Tests/RouteBundleSmoke.swift", [str(artifacts / "smoke.trailmaproute")], "common"),
        ("tahoe-routing", "Tests/TahoeRoutingSmoke.swift", ["TrailMap/TahoeDevelopment", str(artifacts)], "common"),
        ("included-routes", "Tests/IncludedRouteCatalogSmoke.swift", included_route_arguments, "common"),
        ("route-explorer", "Tests/RouteExplorerSmoke.swift", ["TestFixtures/routes.sqlite"], "common"),
        ("route-editing", "Tests/RouteEditingSmoke.swift", [], "common"),
        ("route-direction", "Tests/RouteDirectionSmoke.swift", [], "direction"),
        ("production-direction", "Tests/ProductionRouteDirectionSmoke.swift", [], "direction"),
        ("battery-core", "Tests/BatteryTestCoreSmoke.swift", [], "battery"),
    ]
    if requested_checks:
        unknown = set(requested_checks) - {job[0] for job in jobs}
        if unknown:
            print("Unknown host checks: " + ", ".join(sorted(unknown)), file=sys.stderr)
            return 2
        jobs = [job for job in jobs if job[0] in requested_checks]
    toolchain = subprocess.check_output(["xcrun", "swiftc", "--version"], timeout=15)
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], timeout=15)
    host_cache = cache / "Host"
    host_cache.mkdir(parents=True, exist_ok=True)

    def cache_key(recipe, sources):
        key = hashlib.sha256(toolchain + sdk + os.uname().machine.encode() + recipe.encode())
        for source in sources:
            key.update(str(source).encode() + b"\0")
            key.update((ROOT / source).read_bytes())
        return key.hexdigest()

    with (host_cache / "runner.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print(f"BLOCKED: another run owns {host_cache}", file=sys.stderr)
            return 75
        shared = None
        if any(job[3] == "common" for job in jobs):
            module = "TrailMapHostSupport"
            shared = host_cache / ("module-" + cache_key("shared-dylib-Onone-testing-rpath-v1", COMMON))
            if not shared.is_dir():
                staging = Path(tempfile.mkdtemp(prefix=".module-", dir=host_cache))
                try:
                    result = run("build-host-support",
                                 ["xcrun", "swiftc", "-Onone", "-enable-testing", "-emit-library",
                                  "-emit-module", "-module-name", module, *COMMON,
                                  "-emit-module-path", str(staging / f"{module}.swiftmodule"),
                                  "-Xlinker", "-install_name", "-Xlinker", f"@rpath/lib{module}.dylib",
                                  "-o", str(staging / f"lib{module}.dylib")],
                                 120, artifacts)
                    if result:
                        return result
                    staging.rename(shared)
                finally:
                    if staging.exists():
                        shutil.rmtree(staging)
        for name, test, arguments, source_kind in jobs:
            compile_mode = []
            if source_kind == "direction":
                try:
                    direction_core = production_direction_core()
                except RuntimeError as error:
                    print(f"{name}: {error}", file=sys.stderr)
                    return 1
                sources = [str(direction_core), test]
            elif source_kind == "battery":
                sources = [*BATTERY_CORE, test]
                compile_mode = ["-swift-version", "5"]
            else:
                sources = [test]
                compile_mode = ["-parse-as-library", "-D", "TRAILMAP_HOST_SUPPORT", "-I", str(shared), "-L", str(shared),
                                "-lTrailMapHostSupport", "-Xlinker", "-rpath", "-Xlinker", str(shared)]

            key = cache_key("executable-Onone-v1\0" + "\0".join(compile_mode), sources)
            binary = host_cache / f"{name}-{key}"
            if not binary.is_file():
                # A failed or interrupted compiler invocation must not leave a cache hit.
                output = host_cache / f".{binary.name}-{os.getpid()}"
                try:
                    result = run(f"build-{name}", ["xcrun", "swiftc", "-Onone", *compile_mode, *sources, "-o", str(output)],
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
        if lane != "release":
            shared.append("ONLY_ACTIVE_ARCH=YES")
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
    parser.add_argument("--check", action="append", help="Run a named host check only; repeat to select more")
    args = parser.parse_args()
    if args.lane != "fast" and not re.fullmatch(r"[0-9a-fA-F-]{36}", args.simulator or ""):
        parser.error("UI lanes require --simulator <dedicated QA simulator UUID>")
    if args.lane != "fast" and args.check:
        parser.error("--check is only for the fast lane")
    artifacts = Path(tempfile.mkdtemp(prefix=f"trailmap-{args.lane}-")).resolve()
    print(f"Artifacts: {artifacts}", flush=True)
    cache = args.cache.expanduser().resolve()
    if args.lane == "fast":
        return fast(artifacts, cache, args.check)
    return simulator(args.lane, args.simulator, cache, artifacts)


if __name__ == "__main__":
    sys.exit(main())
