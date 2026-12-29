#!/usr/bin/env python3
"""Publish one validated .trailmappack as an immutable GitHub Release asset.

The release asset is uploaded first and anonymously verified before the catalog
JSON is updated. The script intentionally does not commit or push the catalog;
that final publication step remains explicit.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import urllib.parse
import urllib.request
import zipfile

CATALOG_SCHEMA_VERSION = 1


def fail(message: str) -> None:
    raise SystemExit(f"error: {message}")


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def validate_archive(path: Path, expected_region: str) -> dict:
    if not path.is_file():
        fail(f"missing archive: {path}")
    if not zipfile.is_zipfile(path):
        fail(f"archive is not a zip file: {path}")
    with zipfile.ZipFile(path) as archive:
        bad = archive.testzip()
        if bad:
            fail(f"archive CRC validation fails at {bad}")
        unsupported = sorted({info.compress_type for info in archive.infolist()} - {0, 8})
        if unsupported:
            fail(f"archive uses unsupported zip compression methods: {unsupported}")
        try:
            manifest = json.loads(archive.read("manifest.json"))
        except KeyError:
            fail("archive does not contain manifest.json")
        except json.JSONDecodeError as error:
            fail(f"manifest.json is invalid JSON: {error}")
    if manifest.get("schemaVersion") != 1:
        fail(f"unsupported manifest schemaVersion: {manifest.get('schemaVersion')!r}")
    if manifest.get("regionID") != expected_region:
        fail(f"manifest regionID {manifest.get('regionID')!r} does not match {expected_region!r}")
    if not manifest.get("revision"):
        fail("manifest revision is missing")
    if not manifest.get("name"):
        fail("manifest name is missing")
    return manifest


def gh_json(args: list[str]) -> dict:
    result = subprocess.run(["gh", *args], text=True, capture_output=True)
    if result.returncode != 0:
        raise RuntimeError(result.stderr.strip() or result.stdout.strip() or "gh command failed")
    return json.loads(result.stdout)


def gh_mutate(args: list[str], dry_run: bool) -> None:
    if dry_run:
        print(f"dry-run: gh {' '.join(args)}")
        return
    result = subprocess.run(["gh", *args], text=True, capture_output=True)
    if result.returncode != 0:
        fail(result.stderr.strip() or result.stdout.strip() or "gh mutation failed")


def release_exists(repo: str, tag: str) -> dict | None:
    try:
        return gh_json(["release", "view", tag, "--repo", repo, "--json", "tagName,assets,url"])
    except RuntimeError:
        return None


def verify_anonymous_download(url: str, expected_bytes: int, expected_sha256: str) -> None:
    digest = hashlib.sha256()
    total = 0
    request = urllib.request.Request(url, headers={"User-Agent": "trailmap-release-validator"})
    with urllib.request.urlopen(request, timeout=60) as response:
        if response.status != 200:
            fail(f"anonymous download returned HTTP {response.status}")
        while True:
            chunk = response.read(1024 * 1024)
            if not chunk:
                break
            total += len(chunk)
            digest.update(chunk)
    if total != expected_bytes:
        fail(f"anonymous download byte mismatch: got {total}, expected {expected_bytes}")
    if digest.hexdigest() != expected_sha256:
        fail(f"anonymous download sha256 mismatch: got {digest.hexdigest()}, expected {expected_sha256}")


def update_catalog(catalog_repo: Path, entry: dict, dry_run: bool) -> Path:
    catalog_path = catalog_repo / "catalog.json"
    if not catalog_path.is_file():
        fail(f"missing catalog: {catalog_path}")
    catalog = json.loads(catalog_path.read_text())
    if catalog.get("schemaVersion") != CATALOG_SCHEMA_VERSION:
        fail(f"unsupported catalog schemaVersion: {catalog.get('schemaVersion')!r}")
    packs = catalog.get("packs")
    if not isinstance(packs, list):
        fail("catalog packs is not a list")
    packs = [pack for pack in packs if pack.get("regionID") != entry["regionID"]]
    packs.append(entry)
    catalog["packs"] = packs
    output = json.dumps(catalog, indent=2, ensure_ascii=False, sort_keys=False) + "\n"
    if dry_run:
        print(f"dry-run: would update {catalog_path}")
    else:
        with tempfile.NamedTemporaryFile("w", dir=catalog_repo, delete=False, encoding="utf-8") as stream:
            stream.write(output)
            temporary = Path(stream.name)
        temporary.replace(catalog_path)
    return catalog_path


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pack-file", type=Path, required=True)
    parser.add_argument("--region-id", required=True)
    parser.add_argument("--release-tag", required=True)
    parser.add_argument("--repo", default="Thompson818/trailmap-region-packs")
    parser.add_argument("--catalog-repo", type=Path)
    parser.add_argument("--replaces", default="", help="comma-separated prior revisions superseded by this pack")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    pack_file = args.pack_file.resolve()
    manifest = validate_archive(pack_file, args.region_id)
    size = pack_file.stat().st_size
    digest = sha256_file(pack_file)
    revision = manifest["revision"]
    asset_name = pack_file.name
    asset_url = (
        f"https://github.com/{args.repo}/releases/download/"
        f"{urllib.parse.quote(args.release_tag, safe='')}/{urllib.parse.quote(asset_name)}"
    )

    print(f"validated archive: region={args.region_id} revision={revision} bytes={size} sha256={digest}")

    if os.environ.get("GH_TOKEN") is None and not args.dry_run:
        # gh may still be authenticated interactively; this is only a warning because
        # `gh auth status` itself can be slow or noisy in proxied environments.
        print("warning: GH_TOKEN is not set; falling back to existing gh authentication", file=sys.stderr)

    if not args.dry_run:
        auth = subprocess.run(
            ["gh", "api", f"repos/{args.repo}", "--jq", ".full_name"],
            text=True,
            capture_output=True,
        )
        if auth.returncode != 0 or auth.stdout.strip() != args.repo:
            detail = auth.stderr.strip() or auth.stdout.strip() or "GitHub API preflight failed"
            fail(f"GitHub release API access is unavailable for {args.repo}: {detail}")
        release = release_exists(args.repo, args.release_tag)
    else:
        release = None
    if release is None:
        gh_mutate([
            "release", "create", args.release_tag,
            "--repo", args.repo,
            "--title", f"{manifest['name']} map pack",
            "--notes", f"Immutable offline region pack asset for `{args.region_id}` revision `{revision}`.",
        ], args.dry_run)
        assets = []
    else:
        assets = release.get("assets", [])

    existing = next((asset for asset in assets if asset.get("name") == asset_name), None)
    if existing is None:
        gh_mutate(["release", "upload", args.release_tag, str(pack_file), "--repo", args.repo], args.dry_run)
    elif existing.get("size") != size:
        fail(
            f"release asset {asset_name} already exists with {existing.get('size')} bytes, expected {size}; "
            "assets are immutable, so use a new release tag/revision rather than overwriting"
        )
    else:
        print(f"release asset already present: {asset_name}; verifying instead of re-uploading")

    if not args.dry_run:
        verify_anonymous_download(asset_url, size, digest)
        print("anonymous asset download verification passed")
    else:
        print(f"dry-run: would anonymously verify {asset_url}")

    entry = {
        "regionID": args.region_id,
        "name": manifest["name"],
        "revision": revision,
        "replaces": [item for item in args.replaces.split(",") if item],
        "bytes": size,
        "sha256": digest,
        "downloadURL": asset_url,
    }
    if args.catalog_repo is not None:
        catalog_path = update_catalog(args.catalog_repo.resolve(), entry, args.dry_run)
        print(f"catalog updated locally: {catalog_path}")
        print("review, commit, and push the catalog only after all pack assets pass verification")
    else:
        print("catalog entry:")
        print(json.dumps(entry, indent=2, sort_keys=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
