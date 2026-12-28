#!/usr/bin/env python3
"""Coverage-parity validation gate for TrailMap region packs.

Asserts, for a region's base/terrain/contours PMTiles components:
  (a) all components declare identical bounds in their PMTiles headers
      (within a small epsilon) and those bounds match the advertised footprint;
  (b) NO terrain or contour tiles exist wholly outside the footprint
      (+0 tile buffer; tiles straddling the boundary are legal);
  (c) base vector tiles exist and decode to non-empty feature counts along
      transects ~1 km inside each footprint edge (N samples per edge);
  (d) exits non-zero with a diff-style report on any failure.

Self-contained: stdlib + the `pmtiles` python package only.

Usage:
  python3 validate_coverage_parity.py --footprint W,S,E,N \
      --base base.pmtiles --terrain terrain.pmtiles --contours contours.pmtiles

  python3 validate_coverage_parity.py --footprint W,S,E,N --pack-dir TrailMap/TahoeDevelopment
"""
from __future__ import annotations

import argparse
import gzip
import math
import struct
import sys
from pathlib import Path

from pmtiles.reader import MmapSource
from pmtiles.tile import (deserialize_header, deserialize_directory, find_tile,
                          zxy_to_tileid, tileid_to_zxy)


class Archive:
    """PMTiles archive with a one-pass cached directory index.

    The stock pmtiles Reader re-parses the root/leaf directories on every
    tile lookup (O(dir) per tile); scanning thousands of probe tiles that way
    takes minutes. Here we parse the directory once.
    """

    def __init__(self, path):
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


# ---------------------------------------------------------------------------
# Checks
# ---------------------------------------------------------------------------

def check_outside_tiles(reader, footprint, label, failures, report):
    """No tile wholly outside the footprint may exist, at any zoom."""
    fw, fs, fe, fn = footprint
    h = reader.info()
    total_bad = 0
    # group every tile in the archive by zoom once
    by_zoom = {}
    for tile_id in reader.entries:
        z, x, y = tileid_to_zxy(tile_id)
        by_zoom.setdefault(z, []).append((x, y))
    for z in range(h['minzoom'], h['maxzoom'] + 1):
        bad = []
        for x, y in by_zoom.get(z, []):
            tw, ts, te, tn = tile_lonlat_bounds(z, x, y)
            # strictly outside: no intersection with footprint at all
            if te <= fw or tw >= fe or tn <= fs or ts >= fn:
                bad.append(f'{z}/{x}/{y}')
        if bad:
            total_bad += len(bad)
            report.append(f'- {label} z{z}: {len(bad)} tiles wholly outside footprint '
                          f'(e.g. {", ".join(sorted(bad)[:4])})')
    if total_bad:
        failures.append(f'{label}: {total_bad} tiles exist wholly outside the footprint')
    else:
        report.append(f'+ {label}: no tiles wholly outside footprint (z{h["minzoom"]}..z{h["maxzoom"]})')
    return total_bad


def check_edge_transects(reader, footprint, samples_per_edge, failures, report,
                         max_bad_fraction=0.5):
    """Base vector tiles must exist/decode non-empty ~1km inside each edge."""
    fw, fs, fe, fn = footprint
    h = reader.info()
    z = min(13, h['maxzoom'])
    # ~1 km in degrees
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
        # Systematic extraction gaps affect most/all samples along an edge;
        # isolated missing tiles in genuinely sparse wilderness are warnings.
        hard = bad_count > samples_per_edge * max_bad_fraction
        # The extraction dying out before the footprint boundary is the exact
        # failure mode this gate exists for: tiles can still decode non-empty
        # (water/boundary fragments) while carrying no trail/road data anywhere
        # along the edge. Zero transportation along an entire edge is a hard fail.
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
                      f'(max delta vs footprint {diff:.6f} deg)')
        if not match:
            failures.append(f'{label}: declared bounds {b} != footprint {fp}')
        if reference is None:
            reference = b
        elif any(abs(a - c) > epsilon for a, c in zip(b, reference)):
            failures.append(f'{label}: declared bounds {b} differ from other components {reference}')


def discover_pack(pack_dir):
    pack = Path(pack_dir)
    out = {}
    for f in sorted(pack.glob('*.pmtiles')):
        name = f.name.lower()
        if 'terrain' in name:
            out['terrain'] = f
        elif 'contour' in name:
            out['contours'] = f
        elif 'base' in name or name == 'base.pmtiles':
            out['base'] = f
    return out


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--footprint', required=True, help='west,south,east,north advertised footprint')
    p.add_argument('--pack-dir', type=Path, help='auto-discover base/terrain/contours pmtiles in a directory')
    p.add_argument('--base', type=Path)
    p.add_argument('--terrain', type=Path)
    p.add_argument('--contours', type=Path)
    p.add_argument('--samples-per-edge', type=int, default=6)
    p.add_argument('--max-bad-fraction', type=float, default=0.5,
                   help='fraction of edge samples allowed missing/empty before failing '
                        '(default 0.5: systematic gaps fail, isolated wilderness holes warn)')
    p.add_argument('--bounds-epsilon', type=float, default=1e-4,
                   help='max degrees of slack when comparing declared bounds')
    args = p.parse_args()

    footprint = tuple(float(v) for v in args.footprint.split(','))
    paths = {}
    if args.pack_dir:
        paths.update(discover_pack(args.pack_dir))
    for key in ('base', 'terrain', 'contours'):
        if getattr(args, key):
            paths[key] = getattr(args, key)

    if len(paths) < 2:
        print('ERROR: need at least two of base/terrain/contours (via --pack-dir or explicit paths)')
        return 2

    report = []
    failures = []
    report.append(f'coverage-parity: footprint {list(footprint)}')
    report.append(f'components: {", ".join(f"{k}={v}" for k, v in sorted(paths.items()))}')

    infos = {}
    readers = {}
    for label, path in sorted(paths.items()):
        if not Path(path).is_file():
            failures.append(f'{label}: file missing: {path}')
            continue
        readers[label] = Archive(path)
        infos[label] = readers[label].info()

    # (a) declared bounds identical + matching footprint
    check_declared_bounds(infos, footprint, args.bounds_epsilon, failures, report)

    # (b) terrain/contours: no tiles wholly outside the footprint
    for label in ('terrain', 'contours'):
        if label in readers:
            check_outside_tiles(readers[label], footprint, label, failures, report)
    # base too — clipped exactly by tippecanoe, so it should pass the same scan
    if 'base' in readers:
        check_outside_tiles(readers['base'], footprint, 'base', failures, report)

    # (c) base edge transects
    if 'base' in readers:
        check_edge_transects(readers['base'], footprint, args.samples_per_edge, failures, report,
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
