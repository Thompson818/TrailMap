#!/usr/bin/env python3
"""Build and run the portable repository route-search core smoke test.

The generated catalogs and gzip members are test-temp artifacts only. They are
never written to production catalog directories or publication inputs.
"""

import gzip
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]
FIXTURE = ROOT / "build/route-search-fixtures/routes-index-v2.fixture.json"
PRODUCTION = ROOT / "TrailMap/RepositoryRouteSearch.swift"
SMOKE = ROOT / "Tests/RepositoryRouteSearchSmoke.swift"
PACK_SHA = "a" * 64


def gzip_deterministic(payload: bytes) -> bytes:
    first = gzip.compress(payload, compresslevel=9, mtime=0)
    second = gzip.compress(payload, compresslevel=9, mtime=0)
    if first != second:
        raise RuntimeError("Python gzip output was not deterministic for the fixture")
    return first


def descriptor_for(artifact: bytes, name: str) -> dict:
    digest = hashlib.sha256(artifact).hexdigest()
    return {
        "url": f"https://fixtures.invalid/releases/download/{name}/{digest}.json.gz",
        "schemaVersion": 2,
        "encoding": "gzip",
        "bytes": len(artifact),
        "sha256": digest,
    }


def pack(region: str, revision: str, name: str, kind: str) -> dict:
    return {
        "regionID": region,
        "name": name,
        "revision": revision,
        "bytes": 1024,
        "sha256": PACK_SHA,
        "downloadURL": f"https://fixtures.invalid/packs/{region}-{revision}.trailmappack",
        "generationDate": "2026-12-31T00:00:00Z",
        "packKind": kind,
    }


def catalog_for(artifact: bytes, name: str) -> bytes:
    document = {
        "schemaVersion": 1,
        "routesIndex": descriptor_for(artifact, name),
        "packs": [
            pack("fixture-alpine", "fixture-alpine-map-1", "Fixture Alpine", "standard"),
            pack("fixture-desert", "fixture-desert-map-1", "Fixture Desert", "thru-hike"),
            pack("fixture-ultralight", "fixture-ultralight-map-1", "Fixture Ultralight", "ultralight"),
        ],
    }
    return (json.dumps(document, indent=2) + "\n").encode("utf-8")


def swiftc_command() -> str:
    if os.name != "nt" and shutil.which("xcrun"):
        return "xcrun"
    return shutil.which("swiftc") or "swiftc"


def main() -> int:
    fixture = FIXTURE.read_bytes()
    compressed = gzip_deterministic(fixture)
    updated_fixture = fixture.replace(
        b"fixture-routes-index-2026-12-31.1",
        b"fixture-routes-index-2026-12-31.2",
        1,
    )
    if updated_fixture == fixture:
        raise RuntimeError("could not derive updated fixture revision")
    updated_compressed = gzip_deterministic(updated_fixture)
    bomb_plaintext = b"A" * (8_388_608 + 1)
    bomb = gzip_deterministic(bomb_plaintext)

    with tempfile.TemporaryDirectory(prefix="trailmap-route-search-core-") as temporary:
        temp = Path(temporary)
        (temp / "artifact.json").write_bytes(fixture)
        (temp / "valid.json.gz").write_bytes(compressed)
        (temp / "updated.json.gz").write_bytes(updated_compressed)
        (temp / "catalog.json").write_bytes(catalog_for(compressed, "routes-index-v1"))
        (temp / "updated-catalog.json").write_bytes(catalog_for(updated_compressed, "routes-index-v2"))
        (temp / "trailing.gz").write_bytes(compressed + b"trailing garbage")
        (temp / "concatenated.gz").write_bytes(compressed + compressed)
        (temp / "invalid.gz").write_bytes(b"this is deliberately not a gzip member" + bytes(32))
        (temp / "bomb.gz").write_bytes(bomb)
        round_trips = {
            "empty": b"",
            "tiny": b"hello hello hello hello\n",
            "binary": bytes((index * 37 + 11) % 256 for index in range(70_000)),
        }
        for name, plaintext in round_trips.items():
            (temp / f"{name}.bin").write_bytes(plaintext)
            (temp / f"{name}.gz").write_bytes(gzip_deterministic(plaintext))

        executable = temp / ("route-search-smoke.exe" if os.name == "nt" else "route-search-smoke")
        compiler = swiftc_command()
        compile_command = (
            [compiler, "swiftc"] if compiler == "xcrun" else [compiler]
        ) + [
            "-swift-version", "5",
            "-Onone",
            str(PRODUCTION),
            str(SMOKE),
            "-o", str(executable),
        ]
        print("==> compile portable route-search smoke", flush=True)
        subprocess.run(compile_command, cwd=ROOT, check=True)
        print("==> run portable route-search smoke", flush=True)
        subprocess.run([str(executable), str(temp), str(FIXTURE)], cwd=ROOT, check=True)
        print(f"fixture compressed sha256: {hashlib.sha256(compressed).hexdigest()}", flush=True)
        print("route-search-core: PASS", flush=True)
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except subprocess.CalledProcessError as error:
        raise SystemExit(error.returncode)
