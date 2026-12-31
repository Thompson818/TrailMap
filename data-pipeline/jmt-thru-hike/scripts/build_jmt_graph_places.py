#!/usr/bin/env python3
"""Build graph.sqlite and places.sqlite from corridor-filtered JMT geojsonl.

This is a thin, namespaced adapter over the proven Glacier graph implementation.
It preserves the exact schemas consumed by the app while giving the artifact a
JMT region/revision identity. Input must already have been filtered/clipped by
``filter_geojsonl_to_corridor.py``.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

from shapely.geometry import mapping, shape

PIPELINE_DIR = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(PIPELINE_DIR))
from build_glacier_graph import (  # noqa: E402
    ROADS, TRAILS, iter_lines, sha256, write_graph_sqlite, write_places_sqlite,
)


def line_coordinate_parts(geometry: dict) -> list[list]:
    """Return line coordinate lists, preserving MultiLineString parts.

    Corridor clipping can split one OSM way into disjoint parts. The Glacier
    builder intentionally handles simple rectangular inputs and only reads
    LineString; dropping those parts here would silently remove valid trail
    connectivity, so this adapter expands MultiLineString before applying the
    same permission logic.
    """
    geom_type = geometry.get('type')
    if geom_type == 'LineString':
        return [geometry.get('coordinates') or []]
    if geom_type == 'MultiLineString':
        return geometry.get('coordinates') or []
    return []


def build_graph(work: Path, bounds):
    """Corridor-aware equivalent of build_glacier_graph.build_graph."""
    source = work / 'transportation.geojsonl'
    nodes = {}
    node_coords = []
    directed = set()
    stats = {'ways': 0, 'skippedPermission': 0, 'skippedGeometry': 0, 'multiLineParts': 0}

    def node_index(coord):
        key = (round(coord[0], 6), round(coord[1], 6))
        idx = nodes.get(key)
        if idx is None:
            idx = len(node_coords)
            nodes[key] = idx
            node_coords.append(key)
        return idx

    for feature in iter_lines(source):
        props = feature.get('properties') or {}
        highway = props.get('highway')
        if highway not in TRAILS | ROADS:
            continue
        parts = [part for part in line_coordinate_parts(feature.get('geometry') or {}) if len(part) >= 2]
        if not parts:
            stats['skippedGeometry'] += 1
            continue
        stats['ways'] += 1
        if len(parts) > 1:
            stats['multiLineParts'] += len(parts) - 1
        permitted = (props.get('foot') not in ('no', 'private') and
                     (props.get('access') not in ('no', 'private') or
                      props.get('foot') in ('yes', 'designated', 'permissive')) and
                     props.get('construction') is None)
        oneway = props.get('oneway:foot')
        if oneway is None and highway in ROADS:
            oneway = props.get('oneway') if props.get('oneway') in ('yes', '1', 'true', '-1') else None
        for coords in parts:
            for a, b in zip(coords, coords[1:]):
                if a == b:
                    continue
                ia, ib = node_index(a), node_index(b)
                if ia == ib:
                    continue
                if not permitted:
                    stats['skippedPermission'] += 1
                    continue
                if oneway != '-1':
                    directed.add((ia, ib))
                if oneway not in ('yes', '1', 'true'):
                    directed.add((ib, ia))
    return node_coords, sorted(directed), stats


def single_part_geometry(geometry: dict) -> dict:
    """Choose the largest/primary part for the legacy places indexer.

    ``write_places_sqlite`` understands Point, LineString and Polygon but not
    their multi-part equivalents. Since it only needs a representative point,
    using the largest polygon/longest line preserves the useful named feature
    without changing the authoritative vector geometry used by tiles.
    """
    geom = shape(geometry)
    if geom.geom_type == 'MultiPolygon':
        geom = max(geom.geoms, key=lambda part: part.area)
    elif geom.geom_type == 'MultiLineString':
        geom = max(geom.geoms, key=lambda part: part.length)
    elif geom.geom_type == 'MultiPoint' and len(geom.geoms):
        geom = geom.geoms[0]
    elif geom.geom_type == 'GeometryCollection':
        polygons = [part for part in geom.geoms if part.geom_type in ('Polygon', 'MultiPolygon')]
        lines = [part for part in geom.geoms if part.geom_type in ('LineString', 'MultiLineString')]
        points = [part for part in geom.geoms if part.geom_type in ('Point', 'MultiPoint')]
        if polygons:
            geom = max(polygons, key=lambda part: part.area)
            if geom.geom_type == 'MultiPolygon':
                geom = max(geom.geoms, key=lambda part: part.area)
        elif lines:
            geom = max(lines, key=lambda part: part.length)
            if geom.geom_type == 'MultiLineString':
                geom = max(geom.geoms, key=lambda part: part.length)
        elif points:
            geom = points[0]
    return mapping(geom)


def write_places_work(source_work: Path, destination_work: Path) -> None:
    destination_work.mkdir(parents=True, exist_ok=True)
    for name in ('place.geojsonl', 'water.geojsonl', 'transportation.geojsonl'):
        source = source_work / name
        if not source.is_file():
            continue
        with source.open('r', encoding='utf-8') as reader, (destination_work / name).open('w', encoding='utf-8') as writer:
            for line in reader:
                if not line.strip():
                    continue
                feature = json.loads(line)
                geometry = feature.get('geometry')
                if geometry and geometry.get('type') in ('MultiPolygon', 'MultiLineString', 'MultiPoint', 'GeometryCollection'):
                    feature = dict(feature)
                    feature['geometry'] = single_part_geometry(geometry)
                writer.write(json.dumps(feature, separators=(',', ':'), sort_keys=True) + '\n')


def parse_bounds(value: str) -> tuple[float, float, float, float]:
    parts = [float(part) for part in value.split(',')]
    if len(parts) != 4:
        raise argparse.ArgumentTypeError('bounds must be west,south,east,north')
    west, south, east, north = parts
    if not west < east or not south < north:
        raise argparse.ArgumentTypeError('invalid bounds')
    return west, south, east, north


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--work', type=Path, required=True,
                        help='directory containing corridor-clipped transportation/water/place geojsonl')
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--bounds', type=parse_bounds, required=True)
    parser.add_argument('--region-id', default='jmt-thru-hike')
    args = parser.parse_args()
    try:
        bounds = args.bounds
        node_coords, directed, stats = build_graph(args.work, bounds)
        print(f"ways={stats['ways']} nodes={len(node_coords)} directedEdges={len(directed)}", flush=True)
        digest = sha256(args.work / 'transportation.geojsonl')[:10]
        revision = f'jmt-osm-{digest}'
        args.output.mkdir(parents=True, exist_ok=True)
        graph_out = args.output / 'graph.sqlite'
        gstats = write_graph_sqlite(node_coords, directed, graph_out, args.region_id, revision, bounds)
        places_work = args.output / 'places-work'
        write_places_work(args.work, places_work)
        places_out = args.output / 'places.sqlite'
        pstats = write_places_sqlite(places_work, places_out, bounds)
        summary = {
            'regionID': args.region_id,
            'revision': revision,
            'bounds': list(bounds),
            'inputStats': stats,
            'graph': {'path': str(graph_out), 'bytes': graph_out.stat().st_size,
                      'sha256': sha256(graph_out), **gstats},
            'places': {'path': str(places_out), 'bytes': places_out.stat().st_size,
                       'sha256': sha256(places_out), **pstats},
        }
        report = args.output / 'graph-places-report.json'
        report.write_text(json.dumps(summary, indent=2, sort_keys=True) + '\n', encoding='utf-8')
        print(json.dumps(summary, indent=2, sort_keys=True), flush=True)
        return 0
    except (OSError, ValueError, json.JSONDecodeError) as exc:
        print(f'error: {exc}', file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main())
