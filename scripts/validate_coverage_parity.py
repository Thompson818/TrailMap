#!/usr/bin/env python3
"""Coverage-parity validation gate for TrailMap region packs.

For legacy rectangular packs this retains the original archive-edge checks.  For
Glacier-style packs whose coverage.json/manifest.json carries a usable Polygon or
MultiPolygon footprint, validation becomes polygon-aware:

  * PMTiles headers are validated as sane data extents that do not materially
    exceed the rectangular acquisition envelope, not as coverage contracts;
  * terrain archives must include representative tiles intersecting the usable
    footprint;
  * visible artifacts inside the envelope may carry masked acquisition-margin
    content outside the usable footprint; base/contour MVT geometry is decoded
    around boundary tiles for count/size diagnostics and fails only when it
    materially crosses outside the rectangular acquisition envelope;
  * base/contour vector archives are sampled along interior horizontal and
    vertical scanline transects rather than only at rectangle edges;
  * graph/places SQLite artifacts are checked for basic non-empty spatial
    content; outside-footprint nodes/rows are invisible acquisition-margin
    overshoot diagnostics/warnings, not automatic failures;
  * elevation.sqlite is sampled at interior footprint points using the same
    block addressing/deflate/int16 decoding as the client reader, while
    outside-footprint blocks are likewise invisible overshoot diagnostics.

Self-contained core geometry is stdlib-only and supports concave corridors,
holes, and MultiPolygon members.  The `pmtiles` python package is required when
PMTiles archives are opened; Shapely is used when available for exact vector
clipping diagnostics.  Antimeridian-crossing regions are outside the
pipeline contract.

Usage:
  python3 validate_coverage_parity.py --pack-dir TrailMap/GlacierNationalPark

  python3 validate_coverage_parity.py --footprint W,S,E,N \
      --base base.pmtiles --terrain terrain.pmtiles --contours contours.pmtiles

  python3 validate_coverage_parity.py --pack-dir data-pipeline/build/<region>/pack \
      --footprint-plan data-pipeline/footprints/<region>-plan.json
"""
from __future__ import annotations

import argparse
import gzip
import io
import json
import math
import sqlite3
import struct
import sys
import zlib
from pathlib import Path

try:
    from coverage_geometry import Footprint, GeometryError, rectangle_from
except ImportError:  # allows `python -m unittest` imports as scripts.validate_coverage_parity
    from scripts.coverage_geometry import Footprint, GeometryError, rectangle_from

try:
    from PIL import Image
except ImportError:
    Image = None

try:
    from shapely import make_valid
    from shapely.geometry import LineString, MultiLineString, MultiPoint, MultiPolygon as ShapelyMultiPolygon
    from shapely.geometry import Point, Polygon as ShapelyPolygon, box as shapely_box, shape as shapely_shape
except ImportError:  # exact visible-feature validation is optional; tile-level checks still run
    make_valid = None
    LineString = None
    MultiLineString = None
    MultiPoint = None
    ShapelyMultiPolygon = None
    Point = None
    ShapelyPolygon = None
    shapely_box = None
    shapely_shape = None

try:
    from pmtiles.reader import MmapSource
    from pmtiles.tile import (deserialize_header, deserialize_directory,
                              zxy_to_tileid, tileid_to_zxy)
except ImportError:  # geometry/sqlite-focused tests can run without pmtiles
    MmapSource = None
    deserialize_header = None
    deserialize_directory = None
    zxy_to_tileid = None
    tileid_to_zxy = None


class Archive:
    """PMTiles archive with a one-pass cached directory index.

    The stock pmtiles Reader re-parses the root/leaf directories on every
    tile lookup (O(dir) per tile); scanning thousands of probe tiles that way
    takes minutes. Here we parse the directory once.
    """

    def __init__(self, path):
        if MmapSource is None:
            raise RuntimeError("the Python 'pmtiles' package is required to read PMTiles archives")
        self.get_bytes = MmapSource(open(str(path), 'rb'))
        self.header = deserialize_header(self.get_bytes(0, 127))
        self.entries = {}  # tile_id -> (offset, length) in tile data
        self._index(self.header['root_offset'], self.header['root_length'])

    def _index(self, dir_offset, dir_length, depth=0):
        if depth > 4:
            return
        for entry in deserialize_directory(self.get_bytes(dir_offset, dir_length)):
            if entry.run_length > 0:
                for i in range(entry.run_length):
                    self.entries[entry.tile_id + i] = (entry.offset, entry.length)
            else:
                self._index(self.header['leaf_directory_offset'] + entry.offset,
                            entry.length, depth + 1)

    def tile_ids(self):
        return set(self.entries)

    def get(self, z, x, y):
        hit = self.entries.get(zxy_to_tileid(z, x, y))
        if hit is None:
            return None
        return self.get_bytes(self.header['tile_data_offset'] + hit[0], hit[1])

    def info(self):
        h = self.header
        return {
            'bounds': [h['min_lon_e7'] / 1e7, h['min_lat_e7'] / 1e7,
                       h['max_lon_e7'] / 1e7, h['max_lat_e7'] / 1e7],
            'minzoom': h['min_zoom'],
            'maxzoom': h['max_zoom'],
        }


# ---------------------------------------------------------------------------
# Minimal MVT (Mapbox Vector Tile) decoder — stdlib only.
# ---------------------------------------------------------------------------

def _varint(buf, pos):
    result = 0
    shift = 0
    while True:
        b = buf[pos]
        pos += 1
        result |= (b & 0x7F) << shift
        if not (b & 0x80):
            return result, pos
        shift += 7


def _fields(buf):
    """Yield (field_number, wire_type, value) for a protobuf message."""
    pos = 0
    end = len(buf)
    while pos < end:
        key, pos = _varint(buf, pos)
        field = key >> 3
        wire = key & 7
        if wire == 0:
            value, pos = _varint(buf, pos)
        elif wire == 1:
            value = struct.unpack('<d', buf[pos:pos + 8])[0]
            pos += 8
        elif wire == 2:
            length, pos = _varint(buf, pos)
            value = buf[pos:pos + length]
            pos += length
        elif wire == 5:
            value = struct.unpack('<f', buf[pos:pos + 4])[0]
            pos += 4
        else:
            raise ValueError(f'unsupported wire type {wire}')
        yield field, wire, value


def decode_mvt(data):
    """Decode an MVT tile. Returns {layer_name: feature_count}."""
    if data[:2] == b'\x1f\x8b':
        data = gzip.decompress(data)
    layers = {}
    for field, wire, value in _fields(data):
        if field != 3 or wire != 2:
            continue
        name = None
        count = 0
        for lf, lw, lv in _fields(value):
            if lf == 1 and lw == 2:
                name = lv.decode('utf-8', 'replace')
            elif lf == 2 and lw == 2:
                count += 1
        if name is not None:
            layers[name] = layers.get(name, 0) + count
    return layers



def _zigzag(value):
    return (value >> 1) ^ -(value & 1)


def _packed_varints(data):
    values = []
    pos = 0
    while pos < len(data):
        value, pos = _varint(data, pos)
        values.append(value)
    return values


def _decode_mvt_geometry(data):
    """Decode MVT command integers into line parts in tile-local coordinates."""
    values = _packed_varints(data)
    parts = []
    current = []
    pos = 0
    x = 0
    y = 0
    while pos < len(values):
        command = values[pos] & 7
        count = values[pos] >> 3
        pos += 1
        if command in (1, 2):  # MoveTo / LineTo
            for _index in range(count):
                if pos + 1 >= len(values):
                    raise ValueError('truncated MVT geometry coordinates')
                x += _zigzag(values[pos])
                y += _zigzag(values[pos + 1])
                pos += 2
                if command == 1:
                    if current:
                        parts.append(current)
                    current = [(x, y)]
                else:
                    current.append((x, y))
        elif command == 7:  # ClosePath
            if current and current[0] != current[-1]:
                current.append(current[0])
        else:
            raise ValueError(f'unsupported MVT geometry command {command}')
    if current:
        parts.append(current)
    return parts


def decode_mvt_detailed(data):
    """Decode an MVT tile into layer feature geometries.

    Returns [{name, extent, features:[{type, parts}]}].  Geometry parts remain
    in tile-local coordinates; callers need the tile z/x/y to georeference them.
    Only the geometry fields needed by coverage validation are interpreted.
    """
    if data[:2] == b'\x1f\x8b':
        data = gzip.decompress(data)
    layers = []
    for field, wire, value in _fields(data):
        if field != 3 or wire != 2:
            continue
        layer = {'name': None, 'extent': 4096, 'features': []}
        feature_messages = []
        for lf, lw, lv in _fields(value):
            if lf == 1 and lw == 2:
                layer['name'] = lv.decode('utf-8', 'replace')
            elif lf == 2 and lw == 2:
                feature_messages.append(lv)
            elif lf == 5 and lw == 0:
                layer['extent'] = int(lv)
        if layer['name'] is None:
            continue
        for feature in feature_messages:
            geometry_type = None
            geometry_data = None
            for ff, fw, fv in _fields(feature):
                if ff == 3 and fw == 0:
                    geometry_type = int(fv)
                elif ff == 4 and fw == 2:
                    geometry_data = fv
            if geometry_data is not None:
                layer['features'].append({
                    'type': geometry_type,
                    'parts': _decode_mvt_geometry(geometry_data),
                })
        layers.append(layer)
    return layers


# ---------------------------------------------------------------------------
# Tile math helpers
# ---------------------------------------------------------------------------

def x_of(lon, z):
    return int((lon + 180.0) / 360.0 * (1 << z))


def y_of(lat, z):
    lat = math.radians(max(-85.05112878, min(85.05112878, lat)))
    return int((1.0 - math.asinh(math.tan(lat)) / math.pi) / 2.0 * (1 << z))


def tile_lonlat_bounds(z, x, y):
    n = 1 << z
    west = x / n * 360.0 - 180.0
    east = (x + 1) / n * 360.0 - 180.0

    def lat_of(ty):
        return math.degrees(math.atan(math.sinh(math.pi * (1 - 2 * ty / n))))

    return west, lat_of(y + 1), east, lat_of(y)


def mvt_point_to_lonlat(z, x, y, px, py, extent):
    """Georeference one MVT tile-local point using Web-Mercator tile math."""
    n = 1 << z
    lon = (x + px / float(extent)) / n * 360.0 - 180.0
    mercator_y = (y + py / float(extent)) / n
    lat = math.degrees(math.atan(math.sinh(math.pi * (1.0 - 2.0 * mercator_y))))
    return lon, lat


def _signed_area(ring):
    return sum(a[0] * b[1] - b[0] * a[1]
               for a, b in zip(ring, ring[1:] + ring[:1])) / 2.0


def _mvt_feature_geometry(feature, z, x, y, extent):
    """Convert one decoded MVT feature to a Shapely lon/lat geometry."""
    if shapely_shape is None:
        return None
    converted = []
    for part in feature['parts']:
        converted.append([mvt_point_to_lonlat(z, x, y, px, py, extent) for px, py in part])
    geometry_type = feature['type']
    try:
        if geometry_type == 1:  # point / multipoint
            points = [point for part in converted for point in part]
            if not points:
                return None
            return Point(points[0]) if len(points) == 1 else MultiPoint(points)
        if geometry_type == 2:  # line / multiline
            lines = [part for part in converted if len(part) >= 2]
            if not lines:
                return None
            return LineString(lines[0]) if len(lines) == 1 else MultiLineString(lines)
        if geometry_type == 3:  # polygon / multipolygon
            rings = []
            for part in converted:
                if len(part) < 3:
                    continue
                if part[0] != part[-1]:
                    part = part + [part[0]]
                rings.append(part)
            if not rings:
                return None
            polygons = []
            current = None
            for ring in rings:
                # MVT exterior rings are clockwise in y-down screen space;
                # after conversion to y-up lon/lat they have negative signed area.
                exterior = _signed_area(ring) < 0
                if current is None or exterior:
                    current = {'shell': ring, 'holes': []}
                    polygons.append(current)
                else:
                    current['holes'].append(ring)
            built = []
            for polygon in polygons:
                try:
                    geom = ShapelyPolygon(polygon['shell'], polygon['holes'])
                    if not geom.is_empty:
                        built.append(geom)
                except (TypeError, ValueError):
                    continue
            if not built:
                return None
            geom = built[0] if len(built) == 1 else ShapelyMultiPolygon(built)
        else:
            return None
        if not geom.is_valid and make_valid is not None:
            geom = make_valid(geom)
        return geom
    except (TypeError, ValueError):
        return None


def tile_range_for_bounds(bounds, z):
    """Inclusive Web-Mercator tile range for a rectangular envelope.

    The range is widened by one cell before polygon intersection filtering so
    floating-point header rounding cannot drop a straddling tile.
    """
    west, south, east, north = bounds
    n = 1 << z
    x0 = max(0, x_of(west, z) - 1)
    x1 = min(n - 1, x_of(east, z) + 1)
    y0 = max(0, y_of(north, z) - 1)
    y1 = min(n - 1, y_of(south, z) + 1)
    return x0, y0, x1, y1


def archive_tiles_by_zoom(reader):
    by_zoom = {}
    for tile_id in reader.entries:
        z, x, y = tileid_to_zxy(tile_id)
        by_zoom.setdefault(z, set()).add((x, y))
    return by_zoom


# ---------------------------------------------------------------------------
# Metadata ingestion
# ---------------------------------------------------------------------------

def _read_json(path, label, failures):
    try:
        return json.loads(Path(path).read_text())
    except (OSError, json.JSONDecodeError) as exc:
        failures.append(f'{label}: cannot read JSON metadata {path}: {exc}')
        return None


def _canonical_json(value):
    return json.dumps(value, sort_keys=True, separators=(',', ':'), allow_nan=False)


def _add_rectangle(rectangles, value, label, failures):
    try:
        rectangles.append((rectangle_from(value), label))
    except (GeometryError, TypeError, ValueError) as exc:
        failures.append(f'{label}: invalid rectangular coverage envelope: {exc}')


def _add_footprint(footprints, value, label, failures):
    try:
        footprint = Footprint.from_geojson(value)
        if shapely_shape is not None:
            topology = shapely_shape(value)
            if topology.is_empty or not topology.is_valid:
                raise GeometryError('footprint topology is empty or invalid')
        footprints.append((footprint, _canonical_json(value), label))
    except (GeometryError, TypeError, ValueError) as exc:
        failures.append(f'{label}: invalid usable footprint geometry: {exc}')


def load_pack_geometry(args, failures, report):
    """Load acquisition rectangle and usable footprint from pack metadata.

    Returns (rectangle, Footprint|None, polygon_source).  Explicit --footprint
    remains supported for legacy rectangular packs.  When both coverage.json and
    manifest.json carry geometry, contradictory values are validation failures.
    """
    rectangles = []
    footprints = []

    coverage_path = args.coverage_json
    manifest_path = args.manifest
    if args.pack_dir:
        coverage_path = coverage_path or args.pack_dir / 'coverage.json'
        manifest_path = manifest_path or args.pack_dir / 'manifest.json'

    if coverage_path and Path(coverage_path).is_file():
        data = _read_json(coverage_path, 'coverage.json', failures)
        if isinstance(data, dict):
            if 'bounds' in data:
                _add_rectangle(rectangles, data['bounds'], f'{coverage_path}:bounds', failures)
            elif isinstance(data.get('coverage'), dict):
                _add_rectangle(rectangles, data['coverage'], f'{coverage_path}:coverage', failures)
            if 'footprint' in data:
                _add_footprint(footprints, data['footprint'], f'{coverage_path}:footprint', failures)
    elif args.coverage_json:
        failures.append(f'coverage.json: explicit metadata file missing: {coverage_path}')

    if manifest_path and Path(manifest_path).is_file():
        data = _read_json(manifest_path, 'manifest.json', failures)
        if isinstance(data, dict):
            if 'coverage' in data:
                _add_rectangle(rectangles, data['coverage'], f'{manifest_path}:coverage', failures)
            if 'footprint' in data:
                _add_footprint(footprints, data['footprint'], f'{manifest_path}:footprint', failures)
    elif args.manifest:
        failures.append(f'manifest.json: explicit metadata file missing: {manifest_path}')

    if args.footprint_plan:
        data = _read_json(args.footprint_plan, 'footprint plan', failures)
        if isinstance(data, dict):
            if 'coverage' in data:
                _add_rectangle(rectangles, data['coverage'], f'{args.footprint_plan}:coverage', failures)
            if 'footprint' in data:
                _add_footprint(footprints, data['footprint'], f'{args.footprint_plan}:footprint', failures)

    if args.footprint:
        _add_rectangle(rectangles, args.footprint, '--footprint', failures)

    rectangle = None
    if rectangles:
        rectangle, first_label = rectangles[0]
        for other, label in rectangles[1:]:
            delta = max(abs(a - b) for a, b in zip(rectangle, other))
            if delta > args.bounds_epsilon:
                failures.append(
                    f'metadata rectangular envelopes differ: {first_label}={list(rectangle)} '
                    f'vs {label}={list(other)} (max delta {delta:.6f} deg)')

    footprint = None
    polygon_source = None
    if footprints:
        footprint, canonical, first_label = footprints[0]
        polygon_source = first_label
        for _other, other_canonical, label in footprints[1:]:
            if canonical != other_canonical:
                failures.append(f'metadata usable footprints differ: {first_label} vs {label}')

    if rectangle is not None and footprint is not None:
        delta = max(abs(a - b) for a, b in zip(rectangle, footprint.bounds))
        if delta > args.bounds_epsilon:
            failures.append(
                f'acquisition envelope {list(rectangle)} is not the rectangular envelope of the '
                f'usable footprint {list(footprint.bounds)} (max delta {delta:.6f} deg)')

    if rectangle is not None:
        report.append(f'acquisition envelope: {list(rectangle)}')
    if footprint is not None:
        members = len(footprint.polygons)
        holes = sum(len(rings) for _exterior, rings in footprint.polygons)
        report.append(
            f'usable footprint: {members} polygon member(s), {holes} hole(s), '
            f'{len(footprint.edges)} ring edges from {polygon_source}')
    elif rectangle is not None:
        report.append('usable footprint: not present; using legacy rectangular-edge mode')
    return rectangle, footprint, polygon_source


# ---------------------------------------------------------------------------
# PMTiles checks
# ---------------------------------------------------------------------------

def _tile_has_renderable_content(label, data):
    """Best-effort tile payload check used for usable-footprint overshoot.

    Raster terrain tiles are renderable payloads by contract.  Vector tiles are
    decoded so an empty container in acquisition margin remains only a warning.
    """
    if not data:
        return False
    if label not in ('base', 'contours'):
        if Image is not None:
            try:
                image = Image.open(io.BytesIO(data)).convert('RGB')
                extrema = image.getextrema()
                return any(channel_max > 0 for _channel_min, channel_max in extrema)
            except Exception:
                # Preserve a conservative failure for opaque/corrupt raster payloads.
                return True
        return True
    try:
        return sum(decode_mvt(data).values()) > 0
    except (ValueError, IndexError, gzip.BadGzipFile):
        # An undecodable tile is already a correctness problem if it is needed;
        # outside the usable footprint treat it as potentially renderable rather
        # than hiding it behind an empty-container exception.
        return True


def _within_terrain_interpolation_margin(footprint, west, south, east, north):
    """Approximate whether an outside raster tile is within two pixels of the footprint."""
    pixel_margin = max(east - west, north - south) * 2.0 / 256.0
    return footprint.intersects_bbox_area(west - pixel_margin, south - pixel_margin,
                                          east + pixel_margin, north + pixel_margin)


def check_outside_tiles(reader, envelope, label, failures, report, footprint=None,
                        strict_usable=False):
    """No tile wholly outside the acquisition envelope may exist.

    In polygon mode, usable-footprint overshoot is content-aware for visible
    artifacts: empty containers and renderable acquisition-margin content are
    diagnostics because clients mask rendering to the advertised polygon.
    Raster tiles within two pixels of the polygon are additionally classified
    as interpolation margin.  --strict-outside-usable is an opt-in exact-clip
    experiment that fails all outside-footprint containers.
    """
    fw, fs, fe, fn = envelope
    h = reader.info()
    total_bad = 0
    total_outside_usable = 0
    total_entries = 0
    total_outside_renderable = 0
    total_terrain_margin = 0
    renderable_examples = []
    by_zoom = archive_tiles_by_zoom(reader)
    for z in range(h['minzoom'], h['maxzoom'] + 1):
        bad = []
        outside_usable = []
        for x, y in sorted(by_zoom.get(z, ())):
            total_entries += 1
            tw, ts, te, tn = tile_lonlat_bounds(z, x, y)
            if te <= fw or tw >= fe or tn <= fs or ts >= fn:
                bad.append(f'{z}/{x}/{y}')
            elif footprint is not None and not footprint.intersects_bbox_area(tw, ts, te, tn):
                tile = f'{z}/{x}/{y}'
                outside_usable.append(tile)
                if _tile_has_renderable_content(label, reader.get(z, x, y)):
                    if label == 'terrain' and _within_terrain_interpolation_margin(
                            footprint, tw, ts, te, tn):
                        total_terrain_margin += 1
                    else:
                        total_outside_renderable += 1
                        if len(renderable_examples) < 4:
                            renderable_examples.append(tile)
        if bad:
            total_bad += len(bad)
            report.append(f'- {label} z{z}: {len(bad)} tiles wholly outside acquisition envelope '
                          f'(e.g. {", ".join(bad[:4])})')
        if outside_usable:
            total_outside_usable += len(outside_usable)
            report.append(f'  {label} z{z}: {len(outside_usable)} acquisition-margin tiles do not '
                          f'intersect usable footprint (e.g. {", ".join(outside_usable[:4])})')
    if total_bad:
        failures.append(f'{label}: {total_bad} tiles exist wholly outside the acquisition envelope')
    else:
        report.append(f'+ {label}: no tiles wholly outside acquisition envelope '
                      f'(z{h["minzoom"]}..z{h["maxzoom"]})')
    if footprint is not None:
        report.append(f'  {label}: {total_outside_usable}/{total_entries} tiles are outside usable '
                      'footprint but inside/at the acquisition envelope')
        if total_terrain_margin:
            report.append(f'  {label}: {total_terrain_margin} outside-footprint raster tiles are within '
                          'the two-pixel interpolation margin (diagnostic)')
        if total_outside_renderable:
            report.append(f'  {label}: {total_outside_renderable} tiles outside usable footprint contain '
                          f'renderable acquisition-margin content (diagnostic; masked by clients; '
                          f'e.g. {", ".join(renderable_examples)})')
        if strict_usable and total_outside_usable:
            failures.append(f'{label}: {total_outside_usable} tiles exist wholly outside the usable footprint')
    return total_bad


def _spread_selection(items, limit):
    if len(items) <= limit:
        return list(items)
    if limit == 1:
        return [items[len(items) // 2]]
    indexes = sorted(set(int(round(i * (len(items) - 1) / float(limit - 1)))
                         for i in range(limit)))
    return [items[index] for index in indexes]


def check_vector_visible_feature_leakage(reader, footprint, envelope, label, failures, report,
                                         max_boundary_tiles_per_zoom=96, leak_tile_limit=20):
    """Inspect boundary/outside vector tiles for clipping diagnostics.

    Acquisition-margin MVT geometry inside the rectangular envelope is expected
    and masked by clients, so it is measured rather than failed.  Geometry is a
    hard failure only when it extends materially beyond the acquisition envelope.
    Deep-interior tiles are skipped after proving their expanded tile box is
    covered by the footprint; boundary tiles are deterministically capped per
    zoom to keep large archives practical.
    """
    if shapely_shape is None:
        report.append(f'  {label} clipping scan: shapely unavailable; only tile-container '
                      'overshoot diagnostics were possible')
        return
    usable = shapely_shape(footprint.geojson)
    if not usable.is_valid and make_valid is not None:
        usable = make_valid(usable)
    envelope_box = shapely_box(*envelope)
    by_zoom = archive_tiles_by_zoom(reader)
    scanned_tiles = 0
    scanned_features = 0
    leaking_tiles = []
    leaking_tile_count = 0
    leaking_feature_count = 0
    exact_span_measurements = 0
    max_outside_span = 0.0
    envelope_leaking_tiles = []
    envelope_leaking_features = 0
    decode_warnings = []
    stopped_early = False

    for z in sorted(by_zoom):
        outside = []
        boundary = []
        tile_width = 360.0 / (1 << z)
        for x, y in sorted(by_zoom[z]):
            tw, ts, te, tn = tile_lonlat_bounds(z, x, y)
            if not footprint.intersects_bbox_area(tw, ts, te, tn):
                outside.append((x, y))
                continue
            # MVT geometry carries a small tile buffer.  Deep tiles whose
            # slightly expanded box remains inside the footprint cannot leak a
            # meaningful rendered feature outside it.
            margin = tile_width * 0.04
            if usable.covers(shapely_box(tw - margin, ts - margin, te + margin, tn + margin)):
                continue
            boundary.append((x, y))
        scan = outside + _spread_selection(boundary, max_boundary_tiles_per_zoom)
        edge_margin = tile_width * 0.04
        inner_w, inner_s = envelope[0] + edge_margin, envelope[1] + edge_margin
        inner_e, inner_n = envelope[2] - edge_margin, envelope[3] - edge_margin
        for x, y in scan:
            tw, ts, te, tn = tile_lonlat_bounds(z, x, y)
            near_envelope_edge = not (tw >= inner_w and te <= inner_e and
                                      ts >= inner_s and tn <= inner_n)
            if stopped_early and not near_envelope_edge:
                # Margin diagnostics are capped, but keep scanning envelope-edge
                # tiles because material envelope crossings remain hard failures.
                continue
            data = reader.get(z, x, y)
            if not data:
                continue
            try:
                layers = decode_mvt_detailed(data)
            except (ValueError, IndexError, gzip.BadGzipFile) as exc:
                if len(decode_warnings) < 3:
                    decode_warnings.append(f'{z}/{x}/{y}:{exc}')
                continue
            scanned_tiles += 1
            tile_leak = None
            tile_envelope_leak = False
            buffered_cache = {}
            envelope_cache = {}
            for layer in layers:
                extent = layer['extent'] or 4096
                tolerance = tile_width * 2.5 / float(extent)
                key = round(tolerance, 14)
                if key not in buffered_cache:
                    buffered_cache[key] = usable.buffer(tolerance, resolution=1)
                    envelope_cache[key] = envelope_box.buffer(tolerance, resolution=1)
                buffered = buffered_cache[key]
                envelope_buffered = envelope_cache[key]
                for feature in layer['features']:
                    scanned_features += 1
                    geometry = _mvt_feature_geometry(feature, z, x, y, extent)
                    if geometry is None or geometry.is_empty or buffered.covers(geometry):
                        continue
                    leaking_feature_count += 1
                    try:
                        measured = geometry
                        if exact_span_measurements < 500:
                            measured = geometry.difference(buffered)
                            exact_span_measurements += 1
                        if not measured.is_empty:
                            minx, miny, maxx, maxy = measured.bounds
                            max_outside_span = max(max_outside_span, maxx - minx, maxy - miny)
                    except Exception:
                        # Geometry span refinement is diagnostic only.
                        pass
                    if tile_leak is None:
                        tile_leak = f'{z}/{x}/{y} layer {layer["name"]} type {feature["type"]}'
                    if not envelope_buffered.covers(geometry):
                        envelope_leaking_features += 1
                        tile_envelope_leak = True
            if tile_leak:
                leaking_tile_count += 1
                if len(leaking_tiles) < leak_tile_limit:
                    leaking_tiles.append(tile_leak)
                else:
                    stopped_early = True
            if tile_envelope_leak:
                tile_name = f'{z}/{x}/{y}'
                if tile_name not in envelope_leaking_tiles:
                    envelope_leaking_tiles.append(tile_name)

    if leaking_tiles:
        span_m = max_outside_span * 111320.0
        report.append(f'  {label} acquisition-margin vector geometry: {leaking_feature_count} feature(s) '
                      f'outside the usable footprint in {leaking_tile_count}{"+" if stopped_early else ""} '
                      f'boundary/outside tiles; largest outside extent about {span_m:.0f} m '
                      f'({scanned_features} features in {scanned_tiles} tiles scanned; masked by clients; '
                      f'e.g. {", ".join(leaking_tiles[:4])})')
    else:
        detail = f'+ {label} clipping scan: no vector geometry outside usable footprint '
        detail += f'({scanned_features} features in {scanned_tiles} boundary/outside tiles scanned)'
        report.append(detail)
    if envelope_leaking_features:
        report.append(f'- {label} acquisition-envelope overshoot: {envelope_leaking_features} feature(s) '
                      f'extend beyond the rectangular acquisition envelope '
                      f'(e.g. {", ".join(envelope_leaking_tiles[:4])})')
        failures.append(f'{label}: renderable vector geometry extends outside the acquisition envelope')
    if decode_warnings:
        report.append(f'  {label} clipping scan decode warnings: {"; ".join(decode_warnings)}')


def check_terrain_tile_intersections(reader, envelope, footprint, failures, report):
    """Exhaustively require terrain tiles for tile bboxes intersecting the footprint."""
    h = reader.info()
    by_zoom = archive_tiles_by_zoom(reader)
    total_expected = 0
    total_missing = 0
    for z in range(h['minzoom'], h['maxzoom'] + 1):
        x0, y0, x1, y1 = tile_range_for_bounds(envelope, z)
        expected = set()
        for x in range(x0, x1 + 1):
            for y in range(y0, y1 + 1):
                if footprint.intersects_bbox_area(*tile_lonlat_bounds(z, x, y)):
                    expected.add((x, y))
        present = by_zoom.get(z, set())
        missing = sorted(expected - present)
        total_expected += len(expected)
        total_missing += len(missing)
        if missing:
            examples = ', '.join(f'{z}/{x}/{y}' for x, y in missing[:5])
            report.append(f'- terrain z{z}: {len(missing)}/{len(expected)} tiles intersecting usable '
                          f'footprint are missing (e.g. {examples})')
        else:
            report.append(f'+ terrain z{z}: all {len(expected)} tiles intersecting usable footprint present')
    if total_missing:
        failures.append(f'terrain: {total_missing} PMTiles entries missing for tile intersections '
                        'with the usable footprint')


def check_vector_interior_transects(reader, footprint, probes, label, expected_layer,
                                    failures, report, max_bad_fraction=0.5):
    """Sample vector tiles at interior scanline points rather than rectangle edges."""
    h = reader.info()
    z = max(h['minzoom'], min(13, h['maxzoom']))
    missing = []
    empty = []
    tiles_seen = 0
    total_features = 0
    expected_features = 0
    layer_totals = {}
    member_stats = {}

    def member_bad(probe, bad):
        member = probe.get('polygon', 0)
        total, bad_count = member_stats.get(member, (0, 0))
        member_stats[member] = (total + 1, bad_count + (1 if bad else 0))

    for probe in probes:
        lon, lat = probe['lon'], probe['lat']
        x, y = x_of(lon, z), y_of(lat, z)
        where = f'{z}/{x}/{y}@({lon:.5f},{lat:.5f},{probe["transect"]})'
        data = reader.get(z, x, y)
        if data is None:
            missing.append(where)
            member_bad(probe, True)
            continue
        try:
            layers = decode_mvt(data)
        except (ValueError, IndexError, gzip.BadGzipFile) as exc:
            empty.append(f'{where} undecodable:{exc}')
            member_bad(probe, True)
            continue
        count = sum(layers.values())
        tiles_seen += 1
        total_features += count
        expected_features += layers.get(expected_layer, 0)
        for layer, layer_count in layers.items():
            layer_totals[layer] = layer_totals.get(layer, 0) + layer_count
        if count == 0:
            empty.append(where)
        member_bad(probe, count == 0)
    bad_count = len(missing) + len(empty)
    empty_members = sorted(str(member) for member, (total, bad) in member_stats.items()
                           if total and bad == total)
    hard = (bad_count > len(probes) * max_bad_fraction or expected_features == 0 or
            bool(empty_members))
    status = 'ok' if bad_count == 0 and expected_features else ('FAIL' if hard else 'warn')
    top_layers = ', '.join(f'{name}={count}' for name, count in
                           sorted(layer_totals.items(), key=lambda item: (-item[1], item[0]))[:5])
    report.append(
        f'{"+" if status == "ok" else "-"} {label} interior transects z{z} [{status}]: '
        f'{tiles_seen}/{len(probes)} sampled tiles decode non-empty; '
        f'{expected_layer}={expected_features}, total-features={total_features}'
        + (f'; layers {top_layers}' if top_layers else '')
        + (f'; missing tiles: {missing[:3]}' if missing else '')
        + (f'; empty tiles: {empty[:3]}' if empty else '')
        + (f'; polygon member(s) with only missing/empty samples: {", ".join(empty_members)}'
           if empty_members else '')
        + (f'; NO {expected_layer} features across interior probes' if expected_features == 0 else ''))
    if hard:
        failures.append(
            f'{label}: systematic missing/empty vector tiles or no {expected_layer} features '
            f'across {len(probes)} interior footprint transect samples'
            + (f'; polygon member(s) {", ".join(empty_members)} have no non-empty sampled tile'
               if empty_members else ''))


def check_edge_transects(reader, footprint, samples_per_edge, failures, report,
                         max_bad_fraction=0.5):
    """Legacy rectangular check: base tiles ~1km inside each rectangle edge."""
    fw, fs, fe, fn = footprint
    h = reader.info()
    z = max(h['minzoom'], min(13, h['maxzoom']))
    lat_km = 1.0 / 110.574
    mid_lat = (fs + fn) / 2
    lon_km = 1.0 / (111.320 * math.cos(math.radians(mid_lat)))
    west_in = fw + lon_km
    east_in = fe - lon_km
    south_in = fs + lat_km
    north_in = fn - lat_km

    def sample_points(edge):
        pts = []
        for i in range(samples_per_edge):
            f = (i + 0.5) / samples_per_edge
            if edge == 'west':
                pts.append((west_in, fs + f * (fn - fs)))
            elif edge == 'east':
                pts.append((east_in, fs + f * (fn - fs)))
            elif edge == 'south':
                pts.append((fw + f * (fe - fw), south_in))
            else:
                pts.append((fw + f * (fe - fw), north_in))
        return pts

    bad_edges = []
    for edge in ('west', 'east', 'south', 'north'):
        empty = []
        missing = []
        totals = {'transportation': 0, 'water': 0}
        tiles_seen = 0
        for lon, lat in sample_points(edge):
            x, y = x_of(lon, z), y_of(lat, z)
            data = reader.get(z, x, y)
            if data is None:
                missing.append(f'{z}/{x}/{y}@({lon:.4f},{lat:.4f})')
                continue
            layers = decode_mvt(data)
            count = sum(layers.values())
            tiles_seen += 1
            totals['transportation'] += layers.get('transportation', 0)
            totals['water'] += layers.get('water', 0)
            if count == 0:
                empty.append(f'{z}/{x}/{y}@({lon:.4f},{lat:.4f})')
        bad_count = len(missing) + len(empty)
        hard = bad_count > samples_per_edge * max_bad_fraction
        no_transportation = totals['transportation'] == 0
        if no_transportation:
            hard = True
        status = 'ok' if bad_count == 0 and not no_transportation else ('FAIL' if hard else 'warn')
        report.append(
            f'{"+" if status == "ok" else "-"} base {edge} edge z{z} [{status}]: '
            f'{tiles_seen}/{samples_per_edge} tiles decode non-empty; '
            f'transportation={totals["transportation"]} water={totals["water"]} '
            f'features across samples'
            + (f'; missing tiles: {missing[:3]}' if missing else '')
            + (f'; empty tiles: {empty[:3]}' if empty else '')
            + ('; NO transportation features along entire edge' if no_transportation else ''))
        if hard:
            bad_edges.append(edge)
    if bad_edges:
        failures.append(f'base: systematic missing/empty/no-transportation vector tiles just inside edges: {", ".join(bad_edges)}')


def check_declared_bounds(components, envelope, epsilon, failures, report):
    """Validate PMTiles header bounds as data extents, not coverage contracts.

    Exact-clipped vector archives may legitimately declare a smaller data extent
    than the rectangular acquisition envelope.  Headers are therefore checked
    only for sanity and material overshoot beyond that envelope; coverage itself
    is proven by tile presence and interior probes.
    """
    ew, es, ee, en = envelope
    for label, info in components.items():
        b = [round(v, 6) for v in info['bounds']]
        west, south, east, north = info['bounds']
        sane = (all(math.isfinite(v) for v in info['bounds']) and west < east and south < north and
                west >= -180.0 - epsilon and east <= 180.0 + epsilon and
                south >= -90.0 - epsilon and north <= 90.0 + epsilon)
        if not sane:
            failures.append(f'{label}: internally invalid PMTiles header bounds {b}')
            report.append(f'- {label} header bounds {b} are internally invalid')
            continue
        overshoot = max(ew - west, es - south, east - ee, north - en)
        within = overshoot <= epsilon
        report.append(f'{"+" if within else "-"} {label} header data extent {b} '
                      f'(max material overshoot beyond acquisition envelope {max(overshoot, 0.0):.6f} deg; '
                      'smaller extents are valid exact-clipped data indexes)')
        if not within:
            failures.append(f'{label}: PMTiles header bounds {b} materially exceed acquisition envelope '
                            f'{[round(v, 6) for v in envelope]}')


# ---------------------------------------------------------------------------
# SQLite artifact checks
# ---------------------------------------------------------------------------

def _open_sqlite(path, label, failures):
    try:
        db = sqlite3.connect(str(path))
        db.execute('PRAGMA query_only=ON')
        return db
    except sqlite3.Error as exc:
        failures.append(f'{label}: cannot open SQLite artifact {path}: {exc}')
        return None


def _meta_dict(db):
    try:
        return {key: value for key, value in db.execute('SELECT key,value FROM meta')}
    except sqlite3.Error:
        return {}


def _check_meta_bounds(meta, envelope, epsilon, label, failures, report):
    keys = ('west', 'south', 'east', 'north')
    if not all(key in meta for key in keys):
        report.append(f'  {label}: no rectangular bounds in SQLite meta')
        return
    try:
        actual = tuple(float(meta[key]) for key in keys)
    except (TypeError, ValueError):
        failures.append(f'{label}: non-numeric rectangular bounds in SQLite meta')
        return
    delta = max(abs(a - b) for a, b in zip(actual, envelope))
    report.append(f'{"+" if delta <= epsilon else "-"} {label} SQLite meta bounds {list(actual)} '
                  f'(max delta vs acquisition envelope {delta:.6f} deg)')
    if delta > epsilon:
        failures.append(f'{label}: SQLite meta bounds {list(actual)} != acquisition envelope {list(envelope)}')


def _inside_counts(rows, footprint, tolerance, envelope=None):
    inside = 0
    margin_count = 0
    margin_examples = []
    outside_envelope_count = 0
    outside_envelope_examples = []
    for row_index, lon, lat in rows:
        if footprint.covers_point(lon, lat, tolerance):
            inside += 1
            continue
        example = f'({lon:.5f},{lat:.5f},row{row_index})'
        in_envelope = True
        if envelope is not None:
            west, south, east, north = envelope
            in_envelope = (west - tolerance <= lon <= east + tolerance and
                           south - tolerance <= lat <= north + tolerance)
        if in_envelope:
            margin_count += 1
            if len(margin_examples) < 5:
                margin_examples.append(example)
        else:
            outside_envelope_count += 1
            if len(outside_envelope_examples) < 5:
                outside_envelope_examples.append(example)
    return inside, margin_count, margin_examples, outside_envelope_count, outside_envelope_examples


def _distance_km(a_lon, a_lat, b_lon, b_lat):
    mid_lat = math.radians((a_lat + b_lat) / 2.0)
    return math.hypot((a_lon - b_lon) * 111.320 * math.cos(mid_lat),
                      (a_lat - b_lat) * 110.574)


def _scanline_proximity_report(rows, probes):
    """Summarize nearest artifact rows around generated interior probes.

    Routing and place artifacts are sparse network/name indexes, so a random
    interior point is not expected to contain a row.  Distance bands are a
    useful dispersion diagnostic without inventing a false every-point contract.
    """
    if not rows or not probes:
        return None
    nearest = []
    for probe in probes:
        nearest.append(min(_distance_km(probe['lon'], probe['lat'], lon, lat)
                           for _index, lon, lat in rows))
    nearest.sort()
    median = nearest[len(nearest) // 2]
    bands = (
        sum(distance <= 0.25 for distance in nearest),
        sum(distance <= 1.0 for distance in nearest),
        sum(distance <= 5.0 for distance in nearest),
    )
    return (f'{bands[0]}/{len(probes)} probes within 0.25 km, '
            f'{bands[1]}/{len(probes)} within 1 km, {bands[2]}/{len(probes)} within 5 km; '
            f'median nearest {median:.2f} km')


def check_graph_coverage(path, footprint, probes, envelope, epsilon, max_outside_fraction,
                         failures, report, strict_usable=False):
    label = 'routing graph'
    db = _open_sqlite(path, label, failures)
    if db is None:
        return
    try:
        quick = db.execute('PRAGMA quick_check').fetchone()
        if quick != ('ok',):
            failures.append(f'{label}: SQLite quick_check returned {quick[0]!r}')
        meta = _meta_dict(db)
        _check_meta_bounds(meta, envelope, epsilon, label, failures, report)
        node_count = db.execute('SELECT COUNT(*) FROM nodes').fetchone()[0]
        edge_count = db.execute('SELECT COUNT(*) FROM edges').fetchone()[0]
        if node_count == 0 or edge_count == 0:
            failures.append(f'{label}: nodes/edges must be non-zero (nodes={node_count}, edges={edge_count})')
        sample_limit = max(200, len(probes) * 20)
        stride = max(1, int(math.ceil(node_count / float(sample_limit))) if node_count else 1)
        rows = []
        for index, lon_micro, lat_micro in db.execute(
                'SELECT id,lonMicro,latMicro FROM nodes WHERE id % ? = 0 ORDER BY id', (stride,)):
            rows.append((index, lon_micro / 1e6, lat_micro / 1e6))
        (inside, margin_count, margin_examples,
         beyond_count, beyond_examples) = _inside_counts(rows, footprint, 1e-6, envelope)
        sampled = len(rows)
        outside = margin_count + beyond_count
        fraction = outside / float(sampled or 1)
        status = node_count and edge_count
        overshoot_status = 'warning' if fraction > max_outside_fraction else 'diagnostic'
        report.append(
            f'{"+" if status else "-"} routing graph: nodes={node_count} edges={edge_count}; '
            f'{inside}/{sampled} sampled nodes inside usable footprint '
            f'({outside} outside footprint total, fraction {fraction:.3f}, {overshoot_status}; '
            f'{margin_count} acquisition-margin overshoot'
            + (f'; {beyond_count} beyond acquisition envelope' if beyond_count else '') + ')'
            + (f'; margin examples {margin_examples}' if margin_examples else '')
            + (f'; beyond-envelope examples {beyond_examples}' if beyond_examples else ''))
        if strict_usable and fraction > max_outside_fraction:
            failures.append(f'{label}: {fraction:.1%} of sampled nodes are outside the usable footprint')

        cell_degrees = float(meta.get('cellDegrees', '0.001'))
        hits = 0
        for probe in probes:
            cell_x = int(math.floor(probe['lon'] / cell_degrees))
            cell_y = int(math.floor(probe['lat'] / cell_degrees))
            hit = db.execute('SELECT 1 FROM edgeCells WHERE cellX=? AND cellY=? LIMIT 1',
                             (cell_x, cell_y)).fetchone()
            hits += hit is not None
        report.append(f'  routing graph interior scanline diagnostic: exact edgeCells hit at '
                      f'{hits}/{len(probes)} generated sample points (sparse trail networks may be low)')
        proximity = _scanline_proximity_report(rows, probes)
        if proximity:
            report.append(f'  routing graph scanline proximity: {proximity}')
    except (sqlite3.Error, ValueError, KeyError) as exc:
        failures.append(f'{label}: validation failed for {path}: {exc}')
    finally:
        db.close()


def check_places_coverage(path, footprint, probes, envelope, max_outside_fraction, failures, report,
                          strict_usable=False):
    label = 'places'
    db = _open_sqlite(path, label, failures)
    if db is None:
        return
    try:
        quick = db.execute('PRAGMA quick_check').fetchone()
        if quick != ('ok',):
            failures.append(f'{label}: SQLite quick_check returned {quick[0]!r}')
        count = db.execute('SELECT COUNT(*) FROM places').fetchone()[0]
        if count == 0:
            failures.append(f'{label}: places table is empty')
        sample_limit = 2000
        stride = max(1, int(math.ceil(count / float(sample_limit))) if count else 1)
        rows = []
        for index, lon, lat in db.execute(
                'SELECT id,lon,lat FROM places WHERE id % ? = 0 ORDER BY id', (stride,)):
            rows.append((index, float(lon), float(lat)))
        (inside, margin_count, margin_examples,
         beyond_count, beyond_examples) = _inside_counts(rows, footprint, 1e-6, envelope)
        sampled = len(rows)
        outside = margin_count + beyond_count
        fraction = outside / float(sampled or 1)
        status = bool(count)
        overshoot_status = 'warning' if fraction > max_outside_fraction else 'diagnostic'
        report.append(
            f'{"+" if status else "-"} places: rows={count}; {inside}/{sampled} sampled places inside '
            f'usable footprint ({outside} outside footprint total, fraction {fraction:.3f}, '
            f'{overshoot_status}; {margin_count} acquisition-margin overshoot'
            + (f'; {beyond_count} beyond acquisition envelope' if beyond_count else '') + ')'
            + (f'; margin examples {margin_examples}' if margin_examples else '')
            + (f'; beyond-envelope examples {beyond_examples}' if beyond_examples else ''))
        proximity = _scanline_proximity_report(rows, probes)
        if proximity:
            report.append(f'  places scanline proximity: {proximity}')
        if strict_usable and fraction > max_outside_fraction:
            failures.append(f'{label}: {fraction:.1%} of sampled places are outside the usable footprint')
    except (sqlite3.Error, ValueError) as exc:
        failures.append(f'{label}: validation failed for {path}: {exc}')
    finally:
        db.close()


def _decode_elevation_block(db, grid_id, block_x, block_y, cache):
    key = (block_x, block_y)
    if key in cache:
        return cache[key]
    row = db.execute('SELECT data,encoding FROM blocks WHERE gridID=? AND blockX=? AND blockY=?',
                     (grid_id, block_x, block_y)).fetchone()
    if row is None:
        cache[key] = None
        return None
    data, encoding = row
    if encoding in ('deflate', 'zlib'):
        data = zlib.decompress(data, -15)
    if len(data) != 256 * 256 * 2:
        cache[key] = None
        return None
    cache[key] = data
    return data


def elevation_height(db, grid, lon, lat, cache):
    """Client-compatible elevation lookup used for interior coverage probes."""
    grid_id, west, north, step_lon, step_lat, columns, rows, no_data = grid
    x = (lon - west) / step_lon - 0.5
    y = (north - lat) / step_lat - 0.5
    if not (0 <= x < columns and 0 <= y < rows):
        return None
    column, row = int(math.floor(x)), int(math.floor(y))
    u, v = x - column, y - row

    def pixel(px, py):
        if not (0 <= px < columns and 0 <= py < rows):
            return None
        block_x, block_y = px // 256, py // 256
        data = _decode_elevation_block(db, grid_id, block_x, block_y, cache)
        if data is None:
            return None
        index = 2 * ((py % 256) * 256 + px % 256)
        value = int.from_bytes(data[index:index + 2], 'little', signed=True)
        return None if value == no_data else float(value)

    total = 0.0
    for cx, ry, weight in ((column, row, (1 - u) * (1 - v)),
                           (column + 1, row, u * (1 - v)),
                           (column, row + 1, (1 - u) * v),
                           (column + 1, row + 1, u * v)):
        if weight <= 1e-10:
            continue
        value = pixel(cx, ry)
        if value is None:
            return None
        total += value * weight
    return total


def check_elevation_coverage(path, footprint, probes, envelope, epsilon,
                             max_bad_fraction, failures, report, strict_usable=False):
    label = 'elevation profile grid'
    db = _open_sqlite(path, label, failures)
    if db is None:
        return
    try:
        quick = db.execute('PRAGMA quick_check').fetchone()
        if quick != ('ok',):
            failures.append(f'{label}: SQLite quick_check returned {quick[0]!r}')
        row = db.execute('SELECT id,west,north,stepLon,stepLat,columns,rows,noData FROM grid WHERE id=1').fetchone()
        if row is None:
            failures.append(f'{label}: grid row id=1 missing')
            return
        grid_id, west, north, step_lon, step_lat, columns, rows, no_data = row
        actual_envelope = (west, north - rows * step_lat, west + columns * step_lon, north)
        delta = max(abs(a - b) for a, b in zip(actual_envelope, envelope))
        report.append(f'{"+" if delta <= epsilon else "-"} elevation grid envelope {list(actual_envelope)} '
                      f'(max delta vs acquisition envelope {delta:.6f} deg)')
        if delta > epsilon:
            failures.append(f'{label}: grid envelope {list(actual_envelope)} != acquisition envelope {list(envelope)}')
        outside_blocks = []
        total_blocks = 0
        for block_x, block_y in db.execute('SELECT blockX,blockY FROM blocks WHERE gridID=?', (grid_id,)):
            total_blocks += 1
            x0 = block_x * 256
            x1 = min(columns, x0 + 256)
            y0 = block_y * 256
            y1 = min(rows, y0 + 256)
            block_bounds = (west + x0 * step_lon, north - y1 * step_lat,
                            west + x1 * step_lon, north - y0 * step_lat)
            if not footprint.intersects_bbox_area(*block_bounds):
                outside_blocks.append(f'{block_x},{block_y}')
        if total_blocks:
            report.append(f'  elevation blocks: {len(outside_blocks)}/{total_blocks} are acquisition-margin '
                          'overshoot outside the usable footprint (invisible internal index; diagnostic)'
                          + (f'; examples {outside_blocks[:5]}' if outside_blocks else ''))
            if strict_usable and outside_blocks:
                failures.append(f'{label}: {len(outside_blocks)} blocks exist wholly outside the usable footprint')

        grid = (grid_id, west, north, step_lon, step_lat, columns, rows, no_data)
        cache = {}
        missing = []
        heights = []
        for probe in probes:
            height = elevation_height(db, grid, probe['lon'], probe['lat'], cache)
            if height is None:
                missing.append(f'({probe["lon"]:.5f},{probe["lat"]:.5f},{probe["transect"]})')
            else:
                heights.append(height)
        fraction = len(missing) / float(len(probes) or 1)
        status = fraction <= max_bad_fraction
        detail = ''
        if heights:
            detail = f'; sampled elevation range {min(heights):.0f}..{max(heights):.0f} m'
        report.append(
            f'{"+" if status else "-"} elevation interior transects: '
            f'{len(probes) - len(missing)}/{len(probes)} usable-footprint samples decode to data'
            + detail
            + (f'; missing/no-data examples {missing[:5]}' if missing else ''))
        if fraction > max_bad_fraction:
            failures.append(f'{label}: {len(missing)}/{len(probes)} interior footprint samples have no elevation data')
    except (sqlite3.Error, zlib.error, ValueError) as exc:
        failures.append(f'{label}: validation failed for {path}: {exc}')
    finally:
        db.close()


# ---------------------------------------------------------------------------
# Discovery and CLI
# ---------------------------------------------------------------------------

def discover_pack(pack_dir):
    pack = Path(pack_dir)
    out = {}
    manifest = pack / 'manifest.json'
    role_map = {
        'baseTiles': 'base',
        'terrainTiles': 'terrain',
        'contours': 'contours',
        'routingGraph': 'graph',
        'places': 'places',
        'terrain': 'elevation',
    }
    if manifest.is_file():
        try:
            data = json.loads(manifest.read_text())
            for artifact in data.get('artifacts', []):
                key = role_map.get(artifact.get('id'))
                filename = artifact.get('filename')
                if key and filename and key not in out:
                    out[key] = pack / filename
        except (OSError, json.JSONDecodeError):
            pass
    for f in sorted(pack.glob('*.pmtiles')):
        name = f.name.lower()
        if 'terrain' in name:
            out.setdefault('terrain', f)
        elif 'contour' in name:
            out.setdefault('contours', f)
        elif 'base' in name or name == 'base.pmtiles':
            out.setdefault('base', f)
    for key, filename in (('graph', 'graph.sqlite'), ('places', 'places.sqlite'),
                          ('elevation', 'elevation.sqlite')):
        if (pack / filename).is_file():
            out.setdefault(key, pack / filename)
    return out


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--footprint', help='west,south,east,north rectangular acquisition envelope '
                                       '(legacy mode when no usable footprint metadata exists)')
    p.add_argument('--footprint-plan', type=Path,
                   help='footprint plan JSON containing coverage rectangle and usable MultiPolygon')
    p.add_argument('--coverage-json', type=Path, help='pack coverage.json; defaults to <pack-dir>/coverage.json')
    p.add_argument('--manifest', type=Path, help='pack manifest.json; defaults to <pack-dir>/manifest.json')
    p.add_argument('--pack-dir', type=Path, help='auto-discover artifacts and metadata in a directory')
    p.add_argument('--base', type=Path)
    p.add_argument('--terrain', type=Path)
    p.add_argument('--contours', type=Path)
    p.add_argument('--graph', type=Path)
    p.add_argument('--places', type=Path)
    p.add_argument('--elevation', type=Path)
    p.add_argument('--samples-per-edge', type=int, default=6,
                   help='legacy rectangle-mode samples per edge')
    p.add_argument('--sample-count', type=int, default=48,
                   help='polygon-mode interior scanline sample target')
    p.add_argument('--max-bad-fraction', type=float, default=0.5,
                   help='fraction of vector samples allowed missing/empty before failing '
                        '(default 0.5: systematic gaps fail, isolated wilderness holes warn)')
    p.add_argument('--max-sqlite-outside-fraction', type=float, default=0.05,
                   help='sampled graph/places overshoot fraction that escalates the diagnostic to a '
                        'warning (only --strict-outside-usable makes it a failure)')
    p.add_argument('--max-elevation-bad-fraction', type=float, default=0.0,
                   help='maximum interior elevation samples allowed missing/no-data')
    p.add_argument('--strict-outside-usable', action='store_true',
                   help='opt-in exact-clip experiment: fail invisible SQLite overshoot and any PMTiles '
                        'containers outside the usable footprint')
    p.add_argument('--bounds-epsilon', type=float, default=1e-4,
                   help='max degrees of slack when comparing declared rectangular bounds')
    args = p.parse_args()

    paths = {}
    if args.pack_dir:
        paths.update(discover_pack(args.pack_dir))
    for key in ('base', 'terrain', 'contours', 'graph', 'places', 'elevation'):
        if getattr(args, key):
            paths[key] = getattr(args, key)

    if len(paths) < 2:
        print('ERROR: need at least two artifacts (via --pack-dir or explicit paths)')
        return 2

    report = []
    failures = []
    rectangle, footprint, _polygon_source = load_pack_geometry(args, failures, report)
    if rectangle is None:
        failures.append('no rectangular acquisition envelope supplied or found in coverage/manifest metadata')
        rectangle = (0.0, 0.0, 1.0, 1.0)  # let remaining diagnostics render consistently
    report.append(f'components: {", ".join(f"{k}={v}" for k, v in sorted(paths.items()))}')

    infos = {}
    readers = {}
    for label, path in sorted(paths.items()):
        if not Path(path).is_file():
            failures.append(f'{label}: file missing: {path}')
            continue
        if label in ('base', 'terrain', 'contours'):
            try:
                readers[label] = Archive(path)
                infos[label] = readers[label].info()
            except (OSError, RuntimeError, KeyError, ValueError) as exc:
                failures.append(f'{label}: cannot open PMTiles archive {path}: {exc}')

    # PMTiles header bounds are data extents/index hints, not coverage contracts.
    check_declared_bounds(infos, rectangle, args.bounds_epsilon, failures, report)

    # No archive may include tiles wholly outside the rectangular acquisition
    # envelope.  In polygon mode, usable-footprint outsiders are acquisition
    # margin by default and reported as a diagnostic.
    for label in ('terrain', 'contours', 'base'):
        if label in readers:
            check_outside_tiles(readers[label], rectangle, label, failures, report,
                                footprint=footprint, strict_usable=args.strict_outside_usable)

    probes = []
    if footprint is not None:
        try:
            probes = footprint.interior_samples(args.sample_count)
            report.append(f'polygon interior sampling: {len(probes)} probes from horizontal/vertical '
                          'scanline transects (target %d)' % args.sample_count)
        except (GeometryError, ValueError) as exc:
            failures.append(f'usable footprint: cannot generate interior samples: {exc}')

    if footprint is not None and probes:
        if 'terrain' in readers:
            check_terrain_tile_intersections(readers['terrain'], rectangle, footprint, failures, report)
        if 'base' in readers:
            check_vector_interior_transects(readers['base'], footprint, probes, 'base', 'transportation',
                                            failures, report, args.max_bad_fraction)
            check_vector_visible_feature_leakage(readers['base'], footprint, rectangle, 'base', failures, report)
        if 'contours' in readers:
            check_vector_interior_transects(readers['contours'], footprint, probes, 'contours', 'contour',
                                            failures, report, args.max_bad_fraction)
            check_vector_visible_feature_leakage(readers['contours'], footprint, rectangle, 'contours', failures, report)
        if 'graph' in paths and Path(paths['graph']).is_file():
            check_graph_coverage(paths['graph'], footprint, probes, rectangle, args.bounds_epsilon,
                                 args.max_sqlite_outside_fraction, failures, report,
                                 strict_usable=args.strict_outside_usable)
        if 'places' in paths and Path(paths['places']).is_file():
            check_places_coverage(paths['places'], footprint, probes, rectangle,
                                  args.max_sqlite_outside_fraction,
                                  failures, report, strict_usable=args.strict_outside_usable)
        if 'elevation' in paths and Path(paths['elevation']).is_file():
            check_elevation_coverage(paths['elevation'], footprint, probes, rectangle, args.bounds_epsilon,
                                     args.max_elevation_bad_fraction, failures, report,
                                     strict_usable=args.strict_outside_usable)
    elif 'base' in readers:
        check_edge_transects(readers['base'], rectangle, args.samples_per_edge, failures, report,
                             args.max_bad_fraction)

    print('\n'.join(report))
    if failures:
        print('\nFAILURES:')
        for f in failures:
            print(f'  FAIL: {f}')
        return 1
    print('\nPASS: coverage parity holds')
    return 0


if __name__ == '__main__':
    sys.exit(main())
