#!/usr/bin/env python3
"""Build a generic cartography sidecar for an Overpass-region pack.

Uses the same staged extracts as the base tiles and the padded MultiPolygon
footprint plan. This is the reusable form of the hardcoded Tahoe/Glacier
cartography driver.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path

from shapely import make_valid
from shapely.geometry import shape

from build_cartography_preview_features import (
    peak_features,
    preview_features,
    read_collection,
    read_lines,
)

AGENCY_BY_DESIGNATION = {
    "NP": "National Park",
    "NF": "National Forest",
    "WA": "Wilderness",
    "SP": "State Park",
    "NM": "National Monument",
}


def resolve_input(path: Path) -> Path:
    if path.is_absolute() or path.exists():
        return path
    repo_relative = Path(__file__).resolve().parents[1] / path
    return repo_relative if repo_relative.exists() else path


def boundary_features(path: Path):
    features = []
    for feature in read_collection(path):
        props = feature.get("properties") or {}
        designation = props.get("designationType")
        agency = AGENCY_BY_DESIGNATION.get(designation, props.get("manager") or "Park or reserve")
        name = props.get("unitName") or props.get("localName")
        if not name:
            continue
        features.append({
            "type": "Feature",
            "properties": {
                "name": name,
                "agency": agency,
                "objectId": props.get("objectId"),
                "source": props.get("source"),
                "sourceDate": props.get("sourceDate"),
            },
            "geometry": feature["geometry"],
        })
    return features


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--region-id", required=True)
    parser.add_argument("--work", type=Path, required=True, help="base builder work directory containing *.geojsonl")
    parser.add_argument("--boundary", type=Path, required=True, help="materialized authoritative boundary GeoJSON")
    parser.add_argument("--footprint-plan", type=Path, required=True, help="plan JSON containing footprint MultiPolygon")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()

    args.boundary = resolve_input(args.boundary)
    args.footprint_plan = resolve_input(args.footprint_plan)
    plan = json.loads(args.footprint_plan.read_text())
    footprint = make_valid(shape(plan["footprint"]))
    if footprint.is_empty or footprint.geom_type not in ("Polygon", "MultiPolygon"):
        parser.error("footprint plan does not contain polygonal footprint geometry")

    transport = read_lines(args.work / "transportation.geojsonl")
    places = list(read_lines(args.work / "place.geojsonl"))
    water = read_lines(args.work / "water.geojsonl")
    land = read_lines(args.work / "landcover.geojsonl")
    boundaries = boundary_features(args.boundary)

    data = preview_features(transport, places, water, (), land, boundaries, footprint)
    data["peaks"] = peak_features(places, footprint)
    data["metadata"] = {
        "regionID": args.region_id,
        "boundarySource": str(args.boundary),
        "footprintPlan": str(args.footprint_plan),
        "sourceExtracts": str(args.work),
    }

    args.output.parent.mkdir(parents=True, exist_ok=True)
    temporary = args.output.with_suffix(args.output.suffix + ".tmp")
    temporary.write_text(json.dumps(data, separators=(",", ":"), allow_nan=False))
    temporary.replace(args.output)
    print(
        f"wrote {args.output}: {len(data['trails']['features'])} trail labels, "
        f"{len(data['boundaries']['features'])} boundary lines, "
        f"{len(data['search'])} search entries, {len(data['peaks']['features'])} peaks"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
