#!/usr/bin/env python3
"""Clip staged GeoJSONL layer files to the JMT corridor footprint.

The existing rectangular builders can fetch broad bounding boxes, but adaptive
pack size comes from clipping vectors before Tippecanoe. This filter preserves
feature properties and replaces only geometry. Lines/polygons crossing the
corridor edge are geometrically clipped rather than dropped, so trail and road
connectivity is retained up to the advertised coverage boundary.

Requires shapely>=2. No network access is performed.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

from shapely import make_valid, prepare
from shapely.errors import GEOSException
from shapely.geometry import mapping, shape
from shapely.ops import unary_union


def read_geometries(path: Path) -> list:
    data = json.loads(path.read_text(encoding='utf-8'))
    if data.get('type') == 'FeatureCollection':
        raw = [feature.get('geometry') for feature in data.get('features', [])]
    elif data.get('type') == 'Feature':
        raw = [data.get('geometry')]
    else:
        raw = [data]
    geometries = []
    for item in raw:
        if item:
            geom = shape(item)
            if geom.is_empty or not geom.is_valid:
                raise ValueError(f'invalid or empty footprint geometry in {path}')
            geometries.append(geom)
    if not geometries:
        raise ValueError(f'no footprint geometry in {path}')
    return geometries


def dimension_parts(geom, dimension: int) -> list:
    """Return point/line/polygon parts of the requested dimension."""
    if geom.is_empty:
        return []
    if dimension == 0 and geom.geom_type in ('Point', 'MultiPoint'):
        return [geom] if geom.geom_type == 'Point' else list(geom.geoms)
    if dimension == 1 and geom.geom_type in ('LineString', 'MultiLineString', 'LinearRing'):
        return [geom] if geom.geom_type in ('LineString', 'LinearRing') else list(geom.geoms)
    if dimension == 2 and geom.geom_type in ('Polygon', 'MultiPolygon'):
        return [geom] if geom.geom_type == 'Polygon' else list(geom.geoms)
    if geom.geom_type == 'GeometryCollection':
        result = []
        for part in geom.geoms:
            result.extend(dimension_parts(part, dimension))
        return result
    return []


def clipped_geometry(original, footprint):
    """Clip while preserving the source geometry dimension."""
    source_dimension = {'Point': 0, 'MultiPoint': 0,
                        'LineString': 1, 'MultiLineString': 1,
                        'Polygon': 2, 'MultiPolygon': 2}.get(original.geom_type)
    if source_dimension is None:
        return None
    if footprint.covers(original):
        return original
    intersection = original.intersection(footprint)
    parts = dimension_parts(intersection, source_dimension)
    if not parts:
        return None
    if source_dimension == 0:
        if len(parts) == 1:
            return parts[0]
        return unary_union(parts)
    if source_dimension == 1:
        merged = unary_union(parts)
        lines = dimension_parts(merged, 1)
        if not lines:
            return None
        if len(lines) == 1:
            return lines[0]
        return unary_union(lines)
    polygons = dimension_parts(unary_union(parts), 2)
    if not polygons:
        return None
    if len(polygons) == 1:
        return polygons[0]
    return unary_union(polygons)


def filter_file(source: Path, destination: Path, footprint) -> dict:
    counts = {'input': 0, 'unchanged': 0, 'clipped': 0, 'dropped': 0, 'output': 0, 'malformed': 0}
    destination.parent.mkdir(parents=True, exist_ok=True)
    with source.open('r', encoding='utf-8') as reader, destination.open('w', encoding='utf-8') as writer:
        for line in reader:
            if not line.strip():
                continue
            counts['input'] += 1
            try:
                feature = json.loads(line)
                geom = shape(feature.get('geometry'))
                if not geom.is_valid:
                    geom = make_valid(geom)
            except (json.JSONDecodeError, TypeError, ValueError, KeyError, GEOSException):
                counts['malformed'] += 1
                continue
            if geom.is_empty:
                counts['dropped'] += 1
                continue
            try:
                if footprint.covers(geom):
                    output = feature
                    counts['unchanged'] += 1
                else:
                    clipped = clipped_geometry(geom, footprint)
                    if clipped is None or clipped.is_empty:
                        counts['dropped'] += 1
                        continue
                    output = dict(feature)
                    output['geometry'] = mapping(clipped)
                    counts['clipped'] += 1
            except (TypeError, ValueError, GEOSException):
                counts['malformed'] += 1
                continue
            # Keep the interchange files ASCII-only (JSON \uXXXX escapes for
            # non-ASCII names). Several proven Glacier readers still use the
            # platform default encoding; on native Windows that is cp1252.
            # Escaped JSON is byte-identical semantically but safe for those
            # readers, Node's UTF-8 reader, and Tippecanoe-style tooling alike.
            writer.write(json.dumps(output, ensure_ascii=True, sort_keys=True, separators=(',', ':')) + '\n')
            counts['output'] += 1
    counts['sourceBytes'] = source.stat().st_size
    counts['outputBytes'] = destination.stat().st_size if destination.exists() else 0
    return counts


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--footprint', type=Path, required=True,
                        help='corridor FeatureCollection/Feature/MultiPolygon GeoJSON')
    parser.add_argument('--input', type=Path, required=True,
                        help='directory containing *.geojsonl or one GeoJSONL file')
    parser.add_argument('--output', type=Path, required=True,
                        help='output directory (or output file when input is one file)')
    args = parser.parse_args()

    try:
        footprint = unary_union(read_geometries(args.footprint))
        prepare(footprint)
        if args.input.is_dir():
            files = sorted(args.input.glob('*.geojsonl'))
            if not files:
                raise ValueError(f'no *.geojsonl files in {args.input}')
            output_dir = args.output
            pairs = [(path, output_dir / path.name) for path in files]
        else:
            if args.output.suffix:
                pairs = [(args.input, args.output)]
            else:
                pairs = [(args.input, args.output / args.input.name)]

        report = {'footprint': str(args.footprint), 'layers': {}}
        for source, destination in pairs:
            report['layers'][source.name] = filter_file(source, destination, footprint)
        report_path = (args.output if args.output.suffix == '' else args.output.parent) / 'corridor-filter-report.json'
        report_path.parent.mkdir(parents=True, exist_ok=True)
        report_path.write_text(json.dumps(report, indent=2, sort_keys=True, allow_nan=False) + '\n', encoding='utf-8')
        print(json.dumps(report, indent=2, sort_keys=True))
        print(f'wrote {report_path}')
        return 0
    except (OSError, ValueError, json.JSONDecodeError) as exc:
        print(f'error: {exc}', file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main())
