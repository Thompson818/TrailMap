#!/usr/bin/env python3
"""Plan padded coverage from authoritative GeoJSON (requires shapely, pyproj).

This tool does not publish a pack or mark tile coverage as rebuilt.
"""

import argparse
import json
import math
from pathlib import Path

from pyproj import CRS, Transformer
from shapely.geometry import box, mapping, shape
from shapely.geometry.polygon import orient
from shapely.ops import transform, unary_union


def read_geometries(path):
    data = json.loads(path.read_text())
    if data["type"] == "FeatureCollection":
        return [shape(feature["geometry"]) for feature in data["features"]]
    if data["type"] == "Feature":
        return [shape(data["geometry"])]
    return [shape(data)]


def read_region(path):
    geometries = read_geometries(path)
    if not geometries or any(not g.is_valid or g.is_empty or
                             g.geom_type not in {"Polygon", "MultiPolygon"}
                             for g in geometries):
        raise ValueError("Provide valid park or region polygons")
    result = unary_union(geometries)
    west, south, east, north = result.bounds
    if not (-179.9 < west < east < 179.9 and -84 < south < north < 84
            and east - west < 20 and north - south < 20):
        raise ValueError("Only regional, non-antimeridian coverage is supported")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("boundary", type=Path)
    parser.add_argument("--padding-km", type=float, required=True)
    parser.add_argument("--access-corridors", type=Path, action="append", default=[],
                        help="authoritative gateway points/lines/polygons included before buffering")
    parser.add_argument("--current-manifest", type=Path)
    args = parser.parse_args()
    if not math.isfinite(args.padding_km) or not 0 < args.padding_km <= 100:
        parser.error("padding must be greater than zero and at most 100 km")

    region = read_region(args.boundary)
    corridors = [geom for path in args.access_corridors for geom in read_geometries(path)]
    if any(g.is_empty or not g.is_valid or g.geom_type not in
           {"Point", "MultiPoint", "LineString", "MultiLineString", "Polygon", "MultiPolygon"}
           for g in corridors):
        raise ValueError("Access fixtures must be valid, non-empty points, lines or polygons")
    region_and_access = unary_union([region] + corridors)
    west, south, east, north = region_and_access.bounds
    if not (-179.9 < west < east < 179.9 and -84 < south < north < 84
            and east - west < 20 and north - south < 20):
        raise ValueError("Access fixtures fall outside regional, non-antimeridian coverage")
    center = region.centroid
    wgs84 = CRS.from_epsg(4326)
    metric = CRS.from_proj4(f"+proj=aeqd +lat_0={center.y} +lon_0={center.x} +datum=WGS84 +units=m")
    forward = Transformer.from_crs(wgs84, metric, always_xy=True)
    inverse = Transformer.from_crs(metric, wgs84, always_xy=True)
    local_region = transform(forward.transform, region)
    local_footprint = transform(forward.transform, region_and_access).buffer(args.padding_km * 1000, quad_segs=16)
    footprint = transform(inverse.transform, local_footprint)
    if footprint.geom_type == "Polygon":
        polys = [orient(footprint)]
    else:
        polys = [orient(polygon) for polygon in footprint.geoms]
    if not footprint.is_valid or not footprint.covers(region_and_access):
        raise ValueError("Projected footprint did not cover the entire input boundary and access network")

    out = {
        "boundarySource": str(args.boundary), "accessSources": list(map(str, args.access_corridors)),
        "paddingKm": args.padding_km,
        "coverage": dict(zip(("west", "south", "east", "north"), footprint.bounds)),
        "footprint": {"type": "MultiPolygon", "coordinates": [mapping(polygon)["coordinates"] for polygon in polys]},
    }
    if args.current_manifest:
        current = json.loads(args.current_manifest.read_text())["coverage"]
        previous = box(*(current[key] for key in ("west", "south", "east", "north")))
        local_previous = transform(forward.transform, previous)
        out["currentBoundsCheck"] = {
            "coversEntireBoundary": previous.covers(region),
            "coversPaddedFootprint": previous.covers(footprint),
            "boundaryPercentInsideApprox": round(local_region.intersection(local_previous).area * 100 / local_region.area, 2),
        }
    print(json.dumps(out, indent=2, allow_nan=False))


if __name__ == "__main__":
    main()
