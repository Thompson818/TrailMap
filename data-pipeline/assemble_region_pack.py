#!/usr/bin/env python3
"""Assemble a config-built region into a version-1 .trailmappack.

The assembler copies only current staging artifacts, writes coverage/catalog/
manifest metadata from scratch, hashes the final bytes, and creates a
deflate-compressed zip archive. It does not publish the archive or mutate the
downloadable catalog.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import shutil
import sqlite3
import subprocess
import sys
import zipfile
from contextlib import closing
from pathlib import Path

from build_region import inspect_artifact


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def copy_artifact(source: Path, destination: Path) -> None:
    if not source.is_file():
        raise FileNotFoundError(source)
    if source.resolve() == destination.resolve():
        raise ValueError(f"source and destination are the same: {source}")
    destination.parent.mkdir(parents=True, exist_ok=True)
    temporary = destination.with_name(destination.name + ".tmp")
    shutil.copyfile(source, temporary)
    temporary.replace(destination)


def artifact_entry(path: Path, role: str, required: bool, encoding: str, extra: dict | None = None) -> dict:
    size = path.stat().st_size
    entry = {
        "id": role,
        "filename": path.name,
        "bytes": size,
        "downloadBytes": size,
        "installedBytes": size,
        "encoding": encoding,
        "required": required,
        "sha256": sha256(path),
    }
    if extra:
        entry.update(extra)
    return entry


def inspect_routes_catalog(path: Path, region_id: str, map_revision: str,
                           routing_path: Path | None = None, elevation_path: Path | None = None) -> dict:
    """Read required schema-v2 route metadata before copying it into a pack."""
    try:
        connection = sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)
    except sqlite3.Error as exc:
        raise ValueError(f"routes.sqlite is not readable: {exc}") from exc
    with closing(connection) as db:
        if db.execute("PRAGMA user_version").fetchone()[0] != 2:
            raise ValueError("routes.sqlite PRAGMA user_version is not 2")
        if db.execute("PRAGMA quick_check").fetchone()[0] != "ok":
            raise ValueError("routes.sqlite quick_check failed")
        meta = dict(db.execute("SELECT key,value FROM meta"))
        required_meta = {
            "schemaVersion", "regionID", "catalogRevision", "compatibleMapRevision",
            "generatedAt", "producer", "license", "attribution", "profileAlgorithm",
            "profileSpacingMeters", "verticalDatum", "dependenciesJson",
        }
        missing = sorted(required_meta - set(meta))
        if missing:
            raise ValueError(f"routes.sqlite meta missing: {', '.join(missing)}")
        if meta["schemaVersion"] != "2":
            raise ValueError("routes.sqlite meta schemaVersion is not 2")
        if meta["regionID"] != region_id:
            raise ValueError(f"routes.sqlite regionID {meta['regionID']!r} does not match {region_id!r}")
        if meta["compatibleMapRevision"] != map_revision:
            raise ValueError(
                f"routes.sqlite compatibleMapRevision {meta['compatibleMapRevision']!r} "
                f"does not match pack revision {map_revision!r}")
        if not meta["catalogRevision"].strip():
            raise ValueError("routes.sqlite catalogRevision is empty")
        try:
            dependencies = json.loads(meta["dependenciesJson"])
        except ValueError as exc:
            raise ValueError(f"routes.sqlite dependenciesJson is invalid: {exc}") from exc
        if not isinstance(dependencies, dict):
            raise ValueError("routes.sqlite dependenciesJson is not an object")
        required_dependencies = {
            "routingRevision", "routingSha256", "elevationSourceRevision", "elevationSha256",
            "profileAlgorithm", "profileSpacingMeters", "verticalDatum",
        }
        missing_dependencies = sorted(required_dependencies - set(dependencies))
        if missing_dependencies:
            raise ValueError(f"routes.sqlite dependenciesJson missing: {', '.join(missing_dependencies)}")
        if routing_path is not None and dependencies.get("routingSha256") != sha256(Path(routing_path)):
            raise ValueError("routes.sqlite routingSha256 does not match the pack graph.sqlite")
        if elevation_path is not None and dependencies.get("elevationSha256") != sha256(Path(elevation_path)):
            raise ValueError("routes.sqlite elevationSha256 does not match the pack elevation.sqlite")
        row_count = db.execute("SELECT COUNT(*) FROM routes").fetchone()[0]
        detail_count = db.execute("SELECT COUNT(*) FROM route_details").fetchone()[0]
        unpublished = db.execute("SELECT COUNT(*) FROM routes WHERE status != 'published'").fetchone()[0]
        if detail_count != row_count:
            raise ValueError(f"routes.sqlite route/detail count mismatch: {row_count} routes, {detail_count} details")
        if unpublished:
            raise ValueError("routes.sqlite contains non-published rows")
    return {
        "catalogRevision": meta["catalogRevision"],
        "compatibleMapRevision": meta["compatibleMapRevision"],
        "dependencies": dependencies,
        "routeCount": row_count,
    }


def pmtiles_zooms(path: Path) -> dict:
    info = inspect_artifact(path)
    result = {}
    if "minZoom" in info:
        result["minZoom"] = info["minZoom"]
    if "maxZoom" in info:
        result["maxZoom"] = info["maxZoom"]
    return result


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", type=Path, required=True)
    parser.add_argument("--build-root", type=Path, default=Path(__file__).parent / "build")
    parser.add_argument("--output", type=Path, help="pack directory; default <build>/<region>/pack")
    parser.add_argument("--revision", required=True)
    parser.add_argument("--icon", type=Path)
    parser.add_argument("--routes", type=Path, help="optional validated schema-v2 routes.sqlite")
    parser.add_argument("--route-count-exception",
                        help="documented explicit approval required when the catalog contains fewer than 50 routes")
    parser.add_argument("--archive", type=Path, help="archive output; default <pack parent>/<region>.trailmappack")
    args = parser.parse_args()

    config = json.loads(args.config.read_text())
    region_id = config["id"]
    build_root = args.build_root.resolve()
    staging = build_root / region_id
    pack_dir = (args.output or staging / "pack").resolve()
    if pack_dir.exists():
        shutil.rmtree(pack_dir)
    pack_dir.mkdir(parents=True)

    plan_path = Path(config["footprint"]["plan"])
    if not plan_path.is_absolute():
        plan_path = Path.cwd() / plan_path
    plan = json.loads(plan_path.read_text())
    coverage_object = plan["coverage"]
    bounds = [coverage_object[key] for key in ("west", "south", "east", "north")]
    footprint = plan["footprint"]

    icon = args.icon or Path(__file__).parent / "icons" / f"{region_id}.png"
    copies = [
        (staging / f"{region_id}-base.pmtiles", pack_dir / f"{region_id}-base.pmtiles"),
        (build_root / f"{region_id}-terrain" / "terrain.pmtiles", pack_dir / f"{region_id}-terrain.pmtiles"),
        (build_root / f"{region_id}-contours" / f"{region_id}-contours.pmtiles", pack_dir / f"{region_id}-contours.pmtiles"),
        (staging / "graph.sqlite", pack_dir / "graph.sqlite"),
        (staging / "places.sqlite", pack_dir / "places.sqlite"),
        (build_root / f"{region_id}-elevation" / "elevation.sqlite", pack_dir / "elevation.sqlite"),
        (staging / f"cartography-{region_id}.json", pack_dir / f"cartography-{region_id}.json"),
    ]
    if icon.is_file():
        copies.append((icon, pack_dir / "icon.png"))
    if args.routes:
        copies.append((args.routes, pack_dir / "routes.sqlite"))
    for source, destination in copies:
        copy_artifact(source, destination)

    component_ids = ["baseTiles", "terrainTiles", "contours", "routingGraph", "places", "terrain", "coverage", "cartography"]
    if args.routes:
        component_ids.append("includedRoutes")
    coverage = {
        "schemaVersion": 1,
        "regionID": region_id,
        "revision": args.revision,
        "bounds": bounds,
        "cellDegrees": 0.001,
        "components": sorted(component_ids),
        "footprint": footprint,
    }
    (pack_dir / "coverage.json").write_text(json.dumps(coverage, separators=(",", ":"), allow_nan=False) + "\n")

    artifacts = []
    base = pack_dir / f"{region_id}-base.pmtiles"
    terrain_tiles = pack_dir / f"{region_id}-terrain.pmtiles"
    contours = pack_dir / f"{region_id}-contours.pmtiles"
    artifacts.append(artifact_entry(base, "baseTiles", True, "identity", pmtiles_zooms(base)))
    artifacts.append(artifact_entry(terrain_tiles, "terrainTiles", False, "terrarium", {
        **pmtiles_zooms(terrain_tiles),
        "coverage": bounds,
        "sourceMaxZoom": 13,
        "overzoomNote": "Terrarium z8–12 package; source z13 remains in the build cache and z12 tiles overzoom above z12.",
    }))
    artifacts.append(artifact_entry(contours, "contours", False, "identity", {
        **pmtiles_zooms(contours),
        "coverage": bounds,
        "sourceLayer": "contour",
        "sourceZoom": 13,
        "pixelStride": 2,
        "intervalMeters": 20,
        "indexIntervalMeters": 100,
        "effectivePixelSizeMetersApprox": round(156543.03392 * math.cos(math.radians((bounds[1] + bounds[3]) / 2)) / (1 << 13) * 2, 1),
    }))
    artifacts.append(artifact_entry(pack_dir / "graph.sqlite", "routingGraph", False, "sqlite", {"coverage": bounds}))
    artifacts.append(artifact_entry(pack_dir / "places.sqlite", "places", False, "sqlite", {"coverage": bounds}))
    artifacts.append(artifact_entry(pack_dir / "elevation.sqlite", "terrain", True, "deflate-blocks", {"coverage": bounds}))
    artifacts.append(artifact_entry(pack_dir / "coverage.json", "coverage", False, "identity"))
    artifacts.append(artifact_entry(pack_dir / f"cartography-{region_id}.json", "cartography", False, "identity"))
    if (pack_dir / "icon.png").is_file():
        artifacts.append(artifact_entry(pack_dir / "icon.png", "icon", False, "identity"))
    if args.routes:
        routes_metadata = inspect_routes_catalog(
            pack_dir / "routes.sqlite", region_id, args.revision,
            pack_dir / "graph.sqlite", pack_dir / "elevation.sqlite")
        if routes_metadata["routeCount"] < 50 and not (args.route_count_exception or "").strip():
            raise RuntimeError(
                f"included route catalog has {routes_metadata['routeCount']} routes; production packs require "
                "at least 50 unless --route-count-exception documents explicit approval")
        routes_entry = artifact_entry(pack_dir / "routes.sqlite", "includedRoutes", False, "identity", {
            "schemaVersion": 2,
            "regionID": region_id,
            "catalogRevision": routes_metadata["catalogRevision"],
            "compatibleMapRevision": routes_metadata["compatibleMapRevision"],
            "dependencies": routes_metadata["dependencies"],
            "routeCount": routes_metadata["routeCount"],
        })
        artifacts.append(routes_entry)

    today = __import__("time").strftime("%Y-%m-%d")
    sources = [
        {
            "id": "osm",
            "sourceType": f"Overpass API extract (bounding-box clip of {config['name']})",
            "attribution": "© OpenStreetMap contributors",
            "license": "ODbL-1.0",
            "date": today,
        },
        {
            "id": "elevation",
            "sourceType": "z13 Terrarium RGB elevation tiles (AWS elevation-tiles-prod)",
            "attribution": "Elevation data © USGS 3DEP / Mapzen",
            "license": "Public-domain elevation source; Terrarium tile encoding",
            "coverage": bounds,
            "date": today,
        },
        {
            "id": "boundary",
            "sourceType": "PAD-US Manager_Name_PADUS FeatureServer materialized object-ID snapshot",
            "attribution": "U.S. Geological Survey (USGS) Gap Analysis Project (GAP), Protected Areas Database of the United States (PAD-US) 4.1",
            "license": "CC0-1.0 public domain",
            "citation": "https://doi.org/10.5066/P96WBCHS",
            "snapshot": config["footprint"]["boundarySource"],
            "date": today,
        },
    ]
    manifest = {
        "schemaVersion": 1,
        "regionID": region_id,
        "revision": args.revision,
        "name": config["name"],
        "coverage": coverage_object,
        "footprint": footprint,
        "rendering": {
            "tileSchema": "hydro-v1",
            "relief": "soft",
            "attribution": "Map data © OpenStreetMap contributors · Elevation © USGS 3DEP / Mapzen Terrarium · PAD-US",
        },
        "attribution": "Map data © OpenStreetMap contributors · Elevation © USGS 3DEP / Mapzen Terrarium · PAD-US",
        "sources": sources,
        "artifacts": artifacts,
    }
    (pack_dir / "manifest.json").write_text(json.dumps(manifest, indent=2, allow_nan=False) + "\n")

    if args.routes:
        validator = Path(__file__).resolve().parents[1] / "scripts" / "validate-route-catalog.py"
        validation = subprocess.run(
            [sys.executable, str(validator), "--manifest", str(pack_dir / "manifest.json"),
             "--pack-dir", str(pack_dir)],
            text=True, capture_output=True, check=False)
        if validation.returncode != 0:
            detail = validation.stdout.strip() or validation.stderr.strip()
            raise RuntimeError(f"assembled route catalog validation failed: {detail}")

    catalog = {
        "id": region_id,
        "regionID": region_id,
        "name": config["name"],
        "revision": args.revision,
        "bounds": bounds,
        "minZoom": next((a.get("minZoom") for a in artifacts if a["id"] == "baseTiles"), 6),
        "maxNativeZoom": next((a.get("maxZoom") for a in artifacts if a["id"] == "baseTiles"), 15),
        "styleID": "trailmap-topo-v1",
        "components": [{**{"role": artifact.pop("id")}, **artifact} for artifact in json.loads(json.dumps(artifacts))],
        "sources": sources,
    }
    (pack_dir / "catalog.json").write_text(json.dumps(catalog, indent=2, allow_nan=False) + "\n")

    archive = (args.archive or pack_dir.parent / f"{region_id}.trailmappack").resolve()
    if archive.exists():
        archive.unlink()
    with zipfile.ZipFile(archive, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for path in sorted(pack_dir.iterdir(), key=lambda item: item.name):
            if path.is_file() and not path.name.startswith("."):
                zf.write(path, path.name)
    with zipfile.ZipFile(archive) as zf:
        methods = {info.compress_type for info in zf.infolist()}
        bad = zf.testzip()
    if bad or not methods.issubset({zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED}):
        raise RuntimeError(f"archive validation failed: bad={bad} methods={methods}")
    print(json.dumps({
        "packDir": str(pack_dir),
        "archive": str(archive),
        "bytes": archive.stat().st_size,
        "sha256": sha256(archive),
        "files": sorted(path.name for path in pack_dir.iterdir() if path.is_file()),
    }, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
