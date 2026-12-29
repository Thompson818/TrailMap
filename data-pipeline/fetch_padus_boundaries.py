#!/usr/bin/env python3
"""Materialize PAD-US boundary GeoJSON for an inventory region.

The California hiking-region inventory stores PAD-US object IDs as planning
references. This script fetches the exact polygons for one inventory region and
writes a deterministic FeatureCollection suitable for plan_pack_footprint.py.
PAD-US object IDs are snapshot references, so the output should be committed or
otherwise preserved with the build inputs.
"""
from __future__ import annotations

import argparse
import json
import time
import urllib.parse
import urllib.request
from pathlib import Path

PADUS_URL = "https://services.arcgis.com/v01gqwM5QqNysAAi/arcgis/rest/services/Manager_Name_PADUS/FeatureServer/0/query"
OUT_FIELDS = "OBJECTID,Mang_Name,Mang_Type,Des_Tp,Unit_Nm,Loc_Nm,State_Nm,GIS_Src,Src_Date,Pub_Access,Source_PAID"


def load_inventory(path: Path) -> dict:
    data = json.loads(path.read_text())
    return {region["id"]: region for region in data["regions"]}


def object_ids(region: dict) -> list[int]:
    ids = []
    for component in region.get("boundary", {}).get("components", []):
        for match in component.get("matches", []):
            object_id = match.get("objectId")
            if isinstance(object_id, int) and object_id not in ids:
                ids.append(object_id)
    return ids


def query_padus(ids: list[int], tries: int = 4) -> dict:
    where = "OBJECTID IN (" + ",".join(str(i) for i in ids) + ")"
    params = urllib.parse.urlencode({
        "where": where,
        "outFields": OUT_FIELDS,
        "outSR": "4326",
        "returnGeometry": "true",
        "f": "geojson",
    })
    url = PADUS_URL + "?" + params
    last_error = None
    for attempt in range(tries):
        try:
            request = urllib.request.Request(url, headers={"User-Agent": "TrailMap region-boundary build"})
            with urllib.request.urlopen(request, timeout=90) as response:
                document = json.load(response)
            if "error" in document:
                raise RuntimeError(document["error"])
            return document
        except Exception as exc:  # network/service transient; retry bounded times
            last_error = exc
            if attempt + 1 < tries:
                time.sleep(3 * (attempt + 1))
    raise RuntimeError(f"PAD-US query failed: {last_error}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--inventory", type=Path, default=Path(__file__).parent / "inventory" / "california-region-candidates.json")
    parser.add_argument("--region-id", required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()

    regions = load_inventory(args.inventory)
    if args.region_id not in regions:
        parser.error(f"unknown inventory region {args.region_id!r}")
    region = regions[args.region_id]
    ids = object_ids(region)
    if not ids:
        parser.error(f"{args.region_id} has no PAD-US object IDs; use a custom authoritative source instead")

    document = query_padus(ids)
    features = []
    missing = set(ids)
    for feature in document.get("features", []):
        properties = feature.get("properties") or {}
        object_id = properties.get("OBJECTID")
        if object_id in missing:
            missing.remove(object_id)
        if not feature.get("geometry"):
            raise RuntimeError(f"PAD-US OBJECTID {object_id} returned no geometry")
        features.append({
            "type": "Feature",
            "properties": {
                "objectId": object_id,
                "unitName": properties.get("Unit_Nm"),
                "localName": properties.get("Loc_Nm"),
                "designationType": properties.get("Des_Tp"),
                "manager": properties.get("Mang_Name"),
                "managerType": properties.get("Mang_Type"),
                "state": properties.get("State_Nm"),
                "publicAccess": properties.get("Pub_Access"),
                "sourceDate": properties.get("Src_Date"),
                "gisSource": properties.get("GIS_Src"),
                "sourcePaid": properties.get("Source_PAID"),
                "source": "PAD-US Manager_Name_PADUS FeatureServer",
            },
            "geometry": feature["geometry"],
        })
    features.sort(key=lambda feature: (feature["properties"].get("unitName") or "", feature["properties"].get("objectId") or 0))
    if missing:
        raise RuntimeError(f"PAD-US did not return inventory object IDs: {sorted(missing)}")

    collection = {
        "type": "FeatureCollection",
        "name": args.region_id,
        "metadata": {
            "regionID": args.region_id,
            "regionName": region.get("name"),
            "inventoryRank": region.get("rank"),
            "source": PADUS_URL,
            "objectIds": ids,
            "note": "PAD-US object IDs are snapshot references; retain this materialized GeoJSON as the build input.",
        },
        "features": features,
    }
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(collection, indent=2, sort_keys=True, allow_nan=False) + "\n")
    print(f"wrote {args.output}: {len(features)} features for {args.region_id}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
