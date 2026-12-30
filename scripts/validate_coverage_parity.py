#!/usr/bin/env python3
"""Coverage-parity validation gate for TrailMap region packs.

For legacy rectangular packs this retains the original archive-edge checks.  For
Glacier-style packs whose coverage.json/manifest.json carries a usable Polygon or
MultiPolygon footprint, validation becomes polygon-aware:

  * PMTiles headers still declare the rectangular acquisition envelope;
  * terrain archives must include representative tiles intersecting the usable
    footprint, but are not required to omit acquisition-margin tiles outside it;
  * base/contour vector archives are sampled along interior horizontal and
    vertical scanline transects rather than only at rectangle edges;
  * graph/places SQLite artifacts are checked for bulk leakage outside the
    usable footprint and for basic non-empty spatial content;
  * elevation.sqlite is sampled at interior footprint points using the same
    block addressing/deflate/int16 decoding as the client reader.

Self-contained: stdlib + the `pmtiles` python package when PMTiles archives are
opened.  Geometry handling is dependency-free and supports concave corridors,
holes, and MultiPolygon members.  Antimeridian-crossing regions are outside the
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

def check_outside_tiles(reader, envelope, label, failures, report, footprint=None,
                        strict_usable=False):
    """No tile wholly outside the acquisition envelope may exist.

    In polygon mode, tiles wholly outside the usable footprint are counted as a
    diagnostic.  They are legal acquisition/interpolation margin unless
    --strict-outside-usable is requested.
    """
    fw, fs, fe, fn = envelope
    h = reader.info()
    total_bad = 0
    total_outside_usable = 0
    total_entries = 0
    by_zoom = archive_tiles_by_zoom(reader)
    for z in range(h['minzoom'], h['maxzoom'] + 1):
        bad = []
        outside_usable = []
        for x, y in sorted(by_zoom.get(z, ())):
            total_entries += 1
            tw, ts, te, tn = tile_lonlat_bounds(z, x, y)
            if te <= fw or tw >= fe or tn <= fs or ts >= fn:
                bad.append(f'{z}/{x}/{y}')
            elif footprint is not None and not footprint.intersects_bbox(tw, ts, te, tn):
                outside_usable.append(f'{z}/{x}/{y}')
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
        if strict_usable and total_outside_usable:
            failures.append(f'{label}: {total_outside_usable} tiles exist wholly outside the usable footprint')
    return total_bad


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
    for probe in probes:
        lon, lat = probe['lon'], probe['lat']
        x, y = x_of(lon, z), y_of(lat, z)
        where = f'{z}/{x}/{y}@({lon:.5f},{lat:.5f},{probe["transect"]})'
        data = reader.get(z, x, y)
        if data is None:
            missing.append(where)
            continue
        try:
            layers = decode_mvt(data)
        except (ValueError, IndexError, gzip.BadGzipFile) as exc:
            empty.append(f'{where} undecodable:{exc}')
            continue
        count = sum(layers.values())
        tiles_seen += 1
        total_features += count
        expected_features += layers.get(expected_layer, 0)
        for layer, layer_count in layers.items():
            layer_totals[layer] = layer_totals.get(layer, 0) + layer_count
        if count == 0:
            empty.append(where)
    bad_count = len(missing) + len(empty)
    hard = bad_count > len(probes) * max_bad_fraction or expected_features == 0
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
        + (f'; NO {expected_layer} features across interior probes' if expected_features == 0 else ''))
    if hard:
        failures.append(
            f'{label}: systematic missing/empty vector tiles or no {expected_layer} features '
            f'across {len(probes)} interior footprint transect samples')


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


def check_declared_bounds(components, footprint, epsilon, failures, report):
    fp = [round(v, 6) for v in footprint]
    reference = None
    for label, info in components.items():
        b = [round(v, 6) for v in info['bounds']]
        diff = max(abs(a - b_) for a, b_ in zip(b, fp))
        match = diff <= epsilon
        report.append(f'{"+" if match else "-"} {label} declares bounds {b} '
                      f'(max delta vs acquisition envelope {diff:.6f} deg)')
        if not match:
            failures.append(f'{label}: declared bounds {b} != acquisition envelope {fp}')
        if reference is None:
            reference = b
        elif any(abs(a - c) > epsilon for a, c in zip(b, reference)):
            failures.append(f'{label}: declared bounds {b} differ from other components {reference}')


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


def _inside_counts(rows, footprint, tolerance):
    inside = 0
    outside = []
    for row_index, lon, lat in rows:
        if footprint.covers_point(lon, lat, tolerance):
            inside += 1
        elif len(outside) < 5:
            outside.append(f'({lon:.5f},{lat:.5f},row{row_index})')
    return inside, outside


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
                         failures, report):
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
        for index, (lon_micro, lat_micro) in enumerate(
                db.execute('SELECT lonMicro,latMicro FROM nodes ORDER BY id')):
            if index % stride == 0:
                rows.append((index, lon_micro / 1e6, lat_micro / 1e6))
        inside, outside_examples = _inside_counts(rows, footprint, 1e-6)
        sampled = len(rows)
        outside = sampled - inside
        fraction = outside / float(sampled or 1)
        status = fraction <= max_outside_fraction and node_count and edge_count
        report.append(
            f'{"+" if status else "-"} routing graph: nodes={node_count} edges={edge_count}; '
            f'{inside}/{sampled} sampled nodes inside usable footprint '
            f'({outside} outside, fraction {fraction:.3f})'
            + (f'; outside examples {outside_examples}' if outside_examples else ''))
        if fraction > max_outside_fraction:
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


def check_places_coverage(path, footprint, probes, max_outside_fraction, failures, report):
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
        for index, (lon, lat) in enumerate(db.execute('SELECT lon,lat FROM places ORDER BY id')):
            if index % stride == 0:
                rows.append((index, float(lon), float(lat)))
        inside, outside_examples = _inside_counts(rows, footprint, 1e-6)
        sampled = len(rows)
        outside = sampled - inside
        fraction = outside / float(sampled or 1)
        status = fraction <= max_outside_fraction and count
        report.append(
            f'{"+" if status else "-"} places: rows={count}; {inside}/{sampled} sampled places inside '
            f'usable footprint ({outside} outside, fraction {fraction:.3f})'
            + (f'; outside examples {outside_examples}' if outside_examples else ''))
        proximity = _scanline_proximity_report(rows, probes)
        if proximity:
            report.append(f'  places scanline proximity: {proximity}')
        if fraction > max_outside_fraction:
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
                             max_bad_fraction, failures, report):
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
                   help='maximum sampled graph/places coordinate fraction outside usable footprint')
    p.add_argument('--max-elevation-bad-fraction', type=float, default=0.0,
                   help='maximum interior elevation samples allowed missing/no-data')
    p.add_argument('--strict-outside-usable', action='store_true',
                   help='fail PMTiles entries wholly outside the usable footprint instead of treating '
                        'them as legal acquisition margin')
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

    # PMTiles declared rectangular acquisition bounds remain identical.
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
        if 'contours' in readers:
            check_vector_interior_transects(readers['contours'], footprint, probes, 'contours', 'contour',
                                            failures, report, args.max_bad_fraction)
        if 'graph' in paths and Path(paths['graph']).is_file():
            check_graph_coverage(paths['graph'], footprint, probes, rectangle, args.bounds_epsilon,
                                 args.max_sqlite_outside_fraction, failures, report)
        if 'places' in paths and Path(paths['places']).is_file():
            check_places_coverage(paths['places'], footprint, probes, args.max_sqlite_outside_fraction,
                                  failures, report)
        if 'elevation' in paths and Path(paths['elevation']).is_file():
            check_elevation_coverage(paths['elevation'], footprint, probes, rectangle, args.bounds_epsilon,
                                     args.max_elevation_bad_fraction, failures, report)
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
