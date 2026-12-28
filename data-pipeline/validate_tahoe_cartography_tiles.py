"""Decode actual Tahoe cartography PMTiles tiles and check preview zoom/content contracts."""
import argparse
import gzip
import math
import struct
import subprocess
import sys
import zlib
from collections import defaultdict
from pathlib import Path

BOUNDS = (-120.455, 38.71, -119.915, 39.15)
TRAIL_HIGHWAYS = {'path', 'footway', 'track', 'bridleway', 'steps', 'pedestrian', 'cycleway'}
MAJOR_ROADS = {'motorway', 'trunk', 'primary', 'motorway_link', 'trunk_link', 'primary_link'}
MINOR_ROADS = {'secondary', 'tertiary', 'secondary_link', 'tertiary_link'}
SERVICE_ROADS = {'service'}


def varint(data, pos):
    value = shift = 0
    while pos < len(data):
        byte = data[pos]
        pos += 1
        value |= (byte & 127) << shift
        if byte < 128:
            return value, pos
        shift += 7
    raise ValueError('truncated protobuf varint')


def protobuf_fields(data):
    pos = 0
    while pos < len(data):
        key, pos = varint(data, pos)
        number, wire = key >> 3, key & 7
        if wire == 0:
            value, pos = varint(data, pos)
        elif wire == 1:
            value = data[pos:pos + 8]
            pos += 8
        elif wire == 2:
            length, pos = varint(data, pos)
            value = data[pos:pos + length]
            pos += length
        elif wire == 5:
            value = data[pos:pos + 4]
            pos += 4
        else:
            raise ValueError(f'unsupported protobuf wire type {wire}')
        yield number, wire, value


def packed_varints(data):
    values = []
    pos = 0
    while pos < len(data):
        value, pos = varint(data, pos)
        values.append(value)
    return values


def decode_value(data):
    result = None
    for number, wire, value in protobuf_fields(data):
        if number == 1:
            result = value.decode('utf-8', 'replace')
        elif number == 2 and wire == 5 and len(value) == 4:
            result = struct.unpack('<f', value)[0]
        elif number == 3 and wire == 1 and len(value) == 8:
            result = struct.unpack('<d', value)[0]
        elif number in (4, 5) and wire == 0:
            result = value
        elif number == 7 and wire == 0:
            result = bool(value)
    return result


def decode_feature(data, keys, values):
    feature_id = geometry_type = None
    tag_values = []
    for number, wire, value in protobuf_fields(data):
        if number == 1:
            feature_id = value
        elif number == 2 and wire == 2:
            tag_values.extend(packed_varints(value))
        elif number == 3:
            geometry_type = value
    properties = {}
    for index in range(0, len(tag_values) - 1, 2):
        key_index, value_index = tag_values[index], tag_values[index + 1]
        if key_index < len(keys) and value_index < len(values):
            properties[keys[key_index]] = values[value_index]
    return {'id': feature_id, 'type': geometry_type, 'properties': properties}


def decode_mvt(data):
    layers = defaultdict(list)
    for number, wire, layer_data in protobuf_fields(data):
        if number != 3 or wire != 2:
            continue
        name = ''
        keys, values, raw_features = [], [], []
        for layer_number, layer_wire, value in protobuf_fields(layer_data):
            if layer_number == 1:
                name = value.decode('utf-8', 'replace')
            elif layer_number == 2 and layer_wire == 2:
                raw_features.append(value)
            elif layer_number == 3 and layer_wire == 2:
                keys.append(value.decode('utf-8', 'replace'))
            elif layer_number == 4 and layer_wire == 2:
                values.append(decode_value(value))
        for raw in raw_features:
            feature = decode_feature(raw, keys, values)
            feature['layer'] = name
            layers[name].append(feature)
    return layers


def tile_coordinates(lon, lat, zoom):
    count = 2 ** zoom
    x = int((lon + 180) / 360 * count)
    radians = math.radians(lat)
    y = int((1 - math.log(math.tan(radians) + 1 / math.cos(radians)) / math.pi) / 2 * count)
    return x, y


def coverage_tile_range(zoom):
    west, south, east, north = BOUNDS
    x1, y2 = tile_coordinates(west, south, zoom)
    x2, y1 = tile_coordinates(east, north, zoom)
    return range(min(x1, x2), max(x1, x2) + 1), range(min(y1, y2), max(y1, y2) + 1)


def decompress_tile(data):
    if data.startswith(b'\x1f\x8b'):
        return gzip.decompress(data)
    if data.startswith(b'\x78'):
        return zlib.decompress(data)
    return data


def fetch_tile(pmtiles, archive, zoom, x, y):
    result = subprocess.run([str(pmtiles), 'tile', str(archive), str(zoom), str(x), str(y)],
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=False)
    if result.returncode or not result.stdout:
        return {}
    try:
        return decode_mvt(decompress_tile(result.stdout))
    except Exception as error:
        raise RuntimeError(f'Could not decode tile {zoom}/{x}/{y}: {error}') from error


def scan_zoom(pmtiles, archive, zoom):
    features = []
    xs, ys = coverage_tile_range(zoom)
    for x in xs:
        for y in ys:
            for layer_features in fetch_tile(pmtiles, archive, zoom, x, y).values():
                features.extend(layer_features)
    return features


def highways(features):
    return {feature['properties'].get('highway') for feature in features if feature['layer'] == 'transportation'}


def named_trails(features):
    return {feature['properties'].get('highway') for feature in features
            if feature['layer'] == 'transportation'
            and feature['properties'].get('highway') in TRAIL_HIGHWAYS
            and feature['properties'].get('name')}


def unnamed_trails(features):
    return {feature['properties'].get('highway') for feature in features
            if feature['layer'] == 'transportation'
            and feature['properties'].get('highway') in TRAIL_HIGHWAYS
            and not feature['properties'].get('name')}


def place_classes(features):
    return {(feature['properties'].get('poi_class') or feature['properties'].get('kind'))
            for feature in features if feature['layer'] == 'place'}


def water_features(features):
    return [feature for feature in features if feature['layer'] == 'water']


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('archive', type=Path)
    parser.add_argument('--pmtiles', type=Path, default='/tmp/trailmap-tools/pmtiles/pmtiles')
    args = parser.parse_args()

    scans = {}
    for zoom in (6, 7, 8, 9, 10, 11, 12, 13):
        scans[zoom] = scan_zoom(args.pmtiles, args.archive, zoom)
        print(f'z{zoom}: decoded {len(scans[zoom])} features')

    failures = []
    def check(condition, message):
        if not condition:
            failures.append(message)

    check(highways(scans[7]) & MAJOR_ROADS, 'major/trunk roads are absent from actual z7 tiles')
    check(not (highways(scans[6]) & MAJOR_ROADS), 'major/trunk roads appear before z7')
    check(highways(scans[9]) & MINOR_ROADS, 'secondary/tertiary roads are absent from actual z9 tiles')
    check(not (highways(scans[8]) & MINOR_ROADS), 'secondary/tertiary roads appear before z9')
    check(named_trails(scans[10]), 'named trails are absent from actual z10 tiles')
    check(not named_trails(scans[9]), 'named trails appear before z10')
    check(unnamed_trails(scans[11]), 'remaining/local trails are absent from actual z11 tiles')
    check(not unnamed_trails(scans[10]), 'unnamed local trails appear before z11')
    check(highways(scans[12]) & SERVICE_ROADS, 'service roads are absent from actual z12 tiles')
    check(not (highways(scans[11]) & SERVICE_ROADS), 'service roads appear before z12')

    check(any(feature['properties'].get('waterway') == 'river' for feature in water_features(scans[8])),
          'rivers are absent from actual z8 tiles')
    check(any(feature['properties'].get('waterway') == 'stream' and feature['properties'].get('intermittent') != 'yes'
              for feature in water_features(scans[11])), 'perennial streams are absent from actual z11 tiles')
    def polygon_rank(zoom, low, high):
        return [feature for feature in water_features(scans[zoom])
                if feature['type'] == 3 and low <= float(feature['properties'].get('label_rank') or 99999999) < high]
    check(polygon_rank(6, 0, 100), 'largest water polygons are absent from actual z6 tiles')
    check(polygon_rank(8, 100, 1000), 'medium z8 water polygons are absent from actual z8 tiles')
    check(not polygon_rank(7, 100, 1000), 'medium z8 water polygons appear before z8')
    check(polygon_rank(10, 1000, 10000), 'medium z10 water polygons are absent from actual z10 tiles')
    check(not polygon_rank(9, 1000, 10000), 'medium z10 water polygons appear before z10')
    check(polygon_rank(12, 10000, 50000), 'small z12 water polygons are absent from actual z12 tiles')
    check(not polygon_rank(11, 10000, 50000), 'small z12 water polygons appear before z12')
    check(polygon_rank(13, 50000, math.inf), 'smallest z13 water polygons are absent from actual z13 tiles')
    check(not polygon_rank(12, 50000, math.inf), 'smallest z13 water polygons appear before z13')
    check(any(feature['properties'].get('waterway') == 'stream' and feature['properties'].get('intermittent') == 'yes'
              for feature in water_features(scans[13])), 'intermittent streams are absent from actual z13 tiles')
    check(not any(feature['properties'].get('waterway') == 'stream' and feature['properties'].get('intermittent') == 'yes'
                  for feature in water_features(scans[12])), 'intermittent streams appear before z13')

    check('peak' in place_classes(scans[10]), 'peaks are absent from actual z10 tiles')
    check('peak' not in place_classes(scans[9]), 'peaks appear before z10')
    check(place_classes(scans[11]) & {'trailhead', 'campsite'}, 'trailheads/campsites are absent from actual z11 tiles')
    check(not (place_classes(scans[10]) & {'trailhead', 'campsite'}), 'trailheads/campsites appear before z11')
    check(place_classes(scans[12]) & {'parking', 'viewpoint', 'waterfall'}, 'parking/viewpoint/waterfall POIs are absent from actual z12 tiles')
    check(not (place_classes(scans[11]) & {'parking', 'viewpoint', 'waterfall'}), 'parking/viewpoint/waterfall POIs appear before z12')
    focus_classes = {'lodge', 'shelter', 'visitor_center', 'outdoor_shop', 'ranger_station',
                     'toilets', 'toilet', 'drinking_water', 'picnic_site', 'spring'}
    check(place_classes(scans[13]) & focus_classes, 'remaining focus facilities are absent from actual z13 tiles')
    check(not (place_classes(scans[12]) & focus_classes), 'remaining focus facilities appear before z13')
    for feature in scans[13]:
        if feature['layer'] != 'place':
            continue
        properties = feature['properties']
        klass = properties.get('poi_class') or properties.get('kind')
        access_values = {str(properties.get(key, '')).casefold() for key in ('access', 'access:foot', 'foot')}
        check(not (klass in {'trailhead', 'campsite', 'lodge', 'shelter', 'visitor_center', 'outdoor_shop',
                             'ranger_station', 'toilets', 'toilet', 'drinking_water', 'parking', 'picnic_site'}
                   and access_values & {'private', 'no', 'restricted'}),
              f"restricted/private facility leaked into z13 tiles: {properties}")
        check(not (klass == 'drinking_water' and str(properties.get('drinking_water', '')).casefold() in {'no', 'false', 'private'}),
              f"explicitly non-potable water feature rendered as drinking water: {properties}")

    def water_labels(zoom):
        return [feature for feature in scans[zoom] if feature['layer'] == 'water_label']
    lake_labels = [feature for feature in water_labels(9)
                   if str(feature['properties'].get('name', '')).casefold() == 'lake tahoe']
    check(len(lake_labels) == 1, f'expected exactly one Lake Tahoe water_label across z9 coverage tiles, found {len(lake_labels)}')
    check(any(feature['properties'].get('label_tier') == 'medium' for feature in water_labels(10)),
          'medium water labels are absent from actual z10 tiles')
    check(any(feature['properties'].get('label_tier') == 'minor' for feature in water_labels(12)),
          'small water labels are absent from actual z12 tiles')
    check(not any(feature['properties'].get('label_tier') == 'minor' for feature in water_labels(11)),
          'small water labels appear before z12')

    focus = place_classes(scans[13])
    print('z13 place classes:', ', '.join(sorted(filter(None, focus))) or '(none)')
    for expected in ('waterfall', 'picnic_site', 'spring', 'drinking_water'):
        if expected not in focus:
            print(f'NOTE: no {expected} feature found in scanned z13 tiles; staged source data may not contain that category')

    show = subprocess.run([str(args.pmtiles), 'show', str(args.archive)], stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL, text=True, check=False).stdout
    check('USGS GNIS/NHD' in show, 'archive attribution omits USGS GNIS/NHD')

    if failures:
        for failure in failures:
            print('FAIL:', failure)
        return 1
    print('PASS: actual tile zoom/content checks')
    return 0


if __name__ == '__main__':
    sys.exit(main())
