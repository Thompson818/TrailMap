#!/usr/bin/env python3
"""Derive a local Washington no-terrain .trailmappack from an assembled pack."""

from __future__ import annotations

import argparse
import hashlib
import json
import ntpath
import re
import shutil
import zipfile
from pathlib import Path, PureWindowsPath


SOURCE_REGION_ID = "washington-ultralight"
REGION_ID = "washington-ultralight-no-terrain"
REGION_NAME = "Washington Ultralight (No Terrain)"
EXCLUDED_IDS = {"terrainTiles", "mapterhornAttribution"}
REQUIRED_IDS = {"baseTiles", "contours", "coverage", "search"}


def windows_reserved(name: str) -> bool:
    if hasattr(ntpath, "isreserved"):
        return ntpath.isreserved(name)
    return PureWindowsPath(name).is_reserved()


def validate_inventory(source: Path, artifacts: list[dict]) -> None:
    filenames = {"manifest.json"}
    folded_names = set(filenames)
    ids = set()
    for item in artifacts:
        artifact_id = item["id"]
        name = item["filename"]
        # Require portable, flat paths; reject case aliases even on POSIX.
        if (
            not isinstance(name, str)
            or not re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9_.-]*", name)
            or name.endswith(".")
            or windows_reserved(name)
            or name.casefold() in folded_names
        ):
            raise ValueError(f"Unsafe or duplicate artifact filename: {name!r}")
        if not isinstance(artifact_id, str) or not artifact_id or artifact_id in ids:
            raise ValueError(f"Invalid or duplicate artifact ID: {artifact_id!r}")
        ids.add(artifact_id)
        filenames.add(name)
        folded_names.add(name.casefold())

    if "terrainTiles" not in ids:
        raise ValueError("Source must declare exactly one terrainTiles artifact")
    if missing_ids := REQUIRED_IDS - ids:
        raise ValueError(f"Source is missing required artifacts: {sorted(missing_ids)}")
    if next(item["filename"] for item in artifacts if item["id"] == "coverage") != "coverage.json":
        raise ValueError("Source coverage artifact must be coverage.json")

    actual = set()
    for path in source.iterdir():
        if path.is_symlink() or not path.is_file():
            raise ValueError(f"Source pack entry must be a regular file: {path}")
        actual.add(path.name)
    if actual != filenames:
        raise ValueError(
            f"Source inventory mismatch (missing={sorted(filenames - actual)}, "
            f"undeclared={sorted(actual - filenames)})"
        )


def sha256(path: Path) -> str:
    with path.open("rb") as stream:
        digest = hashlib.sha256()
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def json_bytes(value: dict) -> bytes:
    return (json.dumps(value, separators=(",", ":"), sort_keys=True, allow_nan=False) + "\n").encode("utf-8")


def derive(source: Path, output: Path, revision: str) -> Path:
    if not revision.strip():
        raise ValueError("Revision must not be blank")
    if output.exists() or output.is_symlink():
        raise ValueError(f"Output already exists: {output}")
    source = source.resolve(strict=True)
    output = output.resolve()
    if output.is_relative_to(source):
        raise ValueError("Output must not be inside the source pack")

    source_manifest = source / "manifest.json"
    if source_manifest.is_symlink() or not source_manifest.is_file():
        raise ValueError(f"Missing regular source manifest: {source_manifest}")
    manifest = json.loads(source_manifest.read_bytes())
    if manifest["regionID"] != SOURCE_REGION_ID or manifest["packKind"] != "ultralight":
        raise ValueError("Source must be the washington-ultralight ultralight pack")
    artifacts = manifest["artifacts"]
    validate_inventory(source, artifacts)

    kept = [item for item in artifacts if item["id"] not in EXCLUDED_IDS]
    for item in kept:
        path = source / item["filename"]
        if path.stat().st_size != item["bytes"] or sha256(path) != str(item["sha256"]).lower():
            raise ValueError(f"Source size or SHA-256 mismatch: {path.name}")

    coverage = json.loads((source / "coverage.json").read_bytes())
    if coverage["regionID"] != SOURCE_REGION_ID or coverage["revision"] != manifest["revision"]:
        raise ValueError("Source coverage identity does not match the manifest")
    coverage.update(regionID=REGION_ID, revision=revision)
    coverage["components"] = [item for item in coverage["components"] if item != "terrainTiles"]
    coverage_bytes = json_bytes(coverage)
    coverage_entry = next(item for item in kept if item["id"] == "coverage")
    coverage_entry.update(
        bytes=len(coverage_bytes),
        downloadBytes=len(coverage_bytes),
        installedBytes=len(coverage_bytes),
        sha256=hashlib.sha256(coverage_bytes).hexdigest(),
    )

    manifest.update(regionID=REGION_ID, name=REGION_NAME, revision=revision, artifacts=kept)
    manifest["capabilities"]["hillshade"] = False
    manifest["ultralight"]["notes"] += (
        " Includes the same derived contours as the source pack, with no bundled DEM "
        "or terrain attribution sidecar. Elevation-source credit is retained for the contours."
    )
    for source_credit in manifest["sources"]:
        if source_credit["id"] == "elevation" and "license" in source_credit:
            source_credit["license"] = source_credit["license"].removesuffix(
                " Ship mapterhorn-attribution.json in the archive."
            )
    manifest_bytes = json_bytes(manifest)

    # Reserve a new output directory without touching any existing path.
    output.mkdir()
    try:
        pack = output / "pack"
        pack.mkdir()
        (pack / "coverage.json").write_bytes(coverage_bytes)
        (pack / "manifest.json").write_bytes(manifest_bytes)
        for item in kept:
            if item["id"] != "coverage":
                shutil.copyfile(source / item["filename"], pack / item["filename"])

        archive_path = output / f"{REGION_ID}.trailmappack"
        with zipfile.ZipFile(archive_path, "x", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as archive:
            for path in sorted(pack.iterdir()):
                archive.write(path, path.name)
    except BaseException:
        shutil.rmtree(output)
        raise
    return archive_path


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-pack", required=True, type=Path, help="assembled Washington ultralight pack directory")
    parser.add_argument("--output", required=True, type=Path, help="new output directory (parent must exist)")
    parser.add_argument("--revision", required=True, help="revision of the derived no-terrain pack")
    args = parser.parse_args()
    try:
        archive = derive(args.source_pack, args.output, args.revision)
    except (OSError, ValueError, KeyError, TypeError) as exc:
        parser.exit(1, f"error: {exc}\n")
    print(json.dumps({"archive": str(archive), "bytes": archive.stat().st_size, "sha256": sha256(archive)}, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
