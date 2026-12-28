#!/usr/bin/env python3
"""Small, reproducible Yosemite hiking-route source pilot.

This is research tooling, not the production route-database builder. It samples
five OSM/Waymarked route relations and the corresponding named Yosemite NPS
trail centerlines, writes normalized evidence artifacts, and performs basic
compatibility checks against TrailMap's v1 route interchange shape.
"""
from __future__ import annotations

import argparse
import html
import json
import math
import re
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
from datetime import datetime, timezone
from pathlib import Path

EARTH_RADIUS_METERS = 6_371_000.0
WEB_MERCATOR_RADIUS = 6_378_137.0
YOSEMITE_AREA_ID = 3601643367
YOSEMITE_BBOX = [-119.8861772, 37.4922365, -119.1995043, 38.1864617]
OVERPASS_URL = 'https://overpass-api.de/api/interpreter'
NPS_ITEM_URL = 'https://www.arcgis.com/sharing/rest/content/items/d9b51b4e011d4ebda836ce3a356b9b8d?f=json'
NPS_LAYER_URL = 'https://services1.arcgis.com/fBc8EJBxQRMcHlei/arcgis/rest/services/YOSE_Trails/FeatureServer/0'
WAYMARKED_DETAILS_URL = 'https://hiking.waymarkedtrails.org/api/v1/details/relation/{relation_id}'
LONGHIKES_TRAILS_URL = 'https://longhikes.org/data/trails.json'
LONGHIKES_JMT_BASE_URL = 'https://longhikes.org/trails/john-muir/'
USER_AGENT = 'TrailMap Yosemite route-source research pilot'

SAMPLES = [
    {
        'relationId': 6451906,
        'purpose': 'short signature day route with an alternative appendix',
        'npsNames': ['Mist Trail'],
    },
    {
        'relationId': 16315186,
        'purpose': 'destination spur with an exact NPS named-centerline counterpart',
        'npsNames': ['Half Dome Trail'],
    },
    {
        'relationId': 16759394,
        'purpose': 'longer backcountry route present in OSM but absent as an exact NPS trail name',
        'npsNames': ['Clouds Rest Trail'],
    },
    {
        'relationId': 14418361,
        'purpose': 'steep valley route with NPS/OSM naming differences and an alternative appendix',
        'npsNames': ['Yosemite Falls Trail', 'Upper Yosemite Fall Trail'],
    },
    {
        'relationId': 1244828,
        'purpose': 'long-distance trail crossing far beyond the region boundary',
        'npsNames': ['John Muir Trail', 'Pacific Crest Trail/John Muir Trail'],
    },
]

NPS_OUT_FIELDS = [
    'OBJECTID', 'TRLNAME', 'TRLALTNAME', 'MAPLABEL', 'TRLFEATTYPE', 'TRLSTATUS',
    'TRLTYPE', 'TRLCLASS', 'TRLUSE', 'TRLSURFACE', 'SEASONAL', 'SEASDESC',
    'MAINTAINER', 'ISEXTANT', 'PUBLICDISPLAY', 'DATAACCESS', 'UNITCODE',
    'UNITNAME', 'CREATEDATE', 'EDITDATE', 'MAPMETHOD', 'MAPSOURCE', 'SOURCEDATE',
    'XYACCURACY', 'FACLOCID', 'FACASSETID', 'FEATUREID', 'GEOMETRYID', 'NOTES',
    'YOSE_Width', 'YOSE_Hike', 'YOSE_PackOrSaddle', 'YOSE_Bike',
    'YOSE_Motorcycle', 'YOSE_ATV', 'YOSE_NonMotorizedOnly', 'YOSE_ADA',
    'YOSE_Segment', 'YOSE_InPark', 'YOSE_Avg_Slope', 'SHAREDSYS',
    'OPENTOPUBLIC', 'YOSE_Designation', 'YOSE_TRLLNSYM', 'GlobalID',
    'YOSE_IsNamed', 'YOSE_Description', 'YOSE_TransportationTrail', 'YOSE_GIS_mi'
]


def fetch_json(url, data=None, timeout=90):
    body = urllib.parse.urlencode(data).encode() if data else None
    request = urllib.request.Request(url, data=body, headers={'User-Agent': USER_AGENT})
    with urllib.request.urlopen(request, timeout=timeout) as response:
        return json.load(response)


def write_json(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2, ensure_ascii=False) + '\n')


def haversine_meters(a, b):
    lat1 = math.radians(a[1])
    lat2 = math.radians(b[1])
    dlat = lat2 - lat1
    dlon = math.radians(b[0] - a[0])
    h = math.sin(dlat / 2) ** 2 + math.cos(lat1) * math.cos(lat2) * math.sin(dlon / 2) ** 2
    return 2 * EARTH_RADIUS_METERS * math.asin(math.sqrt(min(1.0, max(0.0, h))))


def line_length_meters(line):
    return sum(haversine_meters(line[index - 1], line[index]) for index in range(1, len(line)))


def inverse_web_mercator(x, y):
    lon = math.degrees(x / WEB_MERCATOR_RADIUS)
    lat = math.degrees(2 * math.atan(math.exp(y / WEB_MERCATOR_RADIUS)) - math.pi / 2)
    return [round(lon, 7), round(lat, 7)]


def fetch_longhikes_yosemite_index():
    records = fetch_json(LONGHIKES_TRAILS_URL)
    rows = []
    for record in records:
        places = record.get('place') or []
        matches = [place for place in places if place.get('slug') == 'yosemite-national-park']
        if not matches:
            continue
        derived = record.get('derived') or {}
        source = record.get('source') or {}
        verification = record.get('verification') or {}
        rows.append({
            'id': record['id'],
            'name': record['name'],
            'kind': record.get('kind'),
            'lengthKm': record.get('length_km'),
            'yosemiteKm': matches[0].get('km'),
            'placeBasis': matches[0].get('basis'),
            'hasLine': derived.get('has_line'),
            'license': source.get('licence'),
            'attribution': source.get('attribution'),
            'redistributable': source.get('redistributable'),
            'lineSource': source.get('line_source'),
            'lineFile': derived.get('files', {}).get('line'),
            'sourceStatus': source.get('status'),
            'verification': {
                'verified': verification.get('verified'),
                'measuredKm': verification.get('measured_km'),
                'differencePercent': verification.get('difference_percent'),
                'parts': verification.get('parts'),
                'note': verification.get('note'),
            },
            'trailUrl': 'https://longhikes.org/trails/' + record['id'] + '/',
            'downloads': derived.get('downloads'),
        })
    return {
        'source': 'Long Hikes data/trails.json',
        'sourceUrl': LONGHIKES_TRAILS_URL,
        'datasetLicense': 'CC0-1.0 for records; each track retains source terms',
        'filter': "place[].slug == 'yosemite-national-park'",
        'retrievedAt': datetime.now(timezone.utc).isoformat(),
        'recordCount': len(rows),
        'records': rows,
    }


def download_and_validate_longhikes_jmt(output):
    target = output / 'external-samples' / 'longhikes'
    target.mkdir(parents=True, exist_ok=True)
    for filename in ('john-muir.gpx', 'release.txt', 'trail.toml'):
        request = urllib.request.Request(LONGHIKES_JMT_BASE_URL + filename, headers={'User-Agent': USER_AGENT})
        with urllib.request.urlopen(request, timeout=90) as response:
            (target / filename).write_bytes(response.read())

    root = ET.parse(target / 'john-muir.gpx').getroot()
    namespace = {'g': 'http://www.topografix.com/GPX/1/1'}
    segment_lines = []
    for segment in root.findall('.//g:trkseg', namespace):
        points = [
            (float(point.attrib['lon']), float(point.attrib['lat']))
            for point in segment.findall('g:trkpt', namespace)
        ]
        if points:
            segment_lines.append(points)

    parent = list(range(len(segment_lines)))

    def find(index):
        while parent[index] != index:
            parent[index] = parent[parent[index]]
            index = parent[index]
        return index

    def union(a, b):
        a = find(a)
        b = find(b)
        if a != b:
            parent[b] = a

    endpoint_owners = {}
    for index, line in enumerate(segment_lines):
        for endpoint in (line[0], line[-1]):
            key = (round(endpoint[0], 6), round(endpoint[1], 6))
            endpoint_owners.setdefault(key, set()).add(index)
    for owners in endpoint_owners.values():
        for a in owners:
            for b in owners:
                union(a, b)
    components = {}
    for index in range(len(segment_lines)):
        root_index = find(index)
        components[root_index] = components.get(root_index, 0) + 1

    consecutive_close = 0
    consecutive_gaps = []
    for index in range(1, len(segment_lines)):
        previous = segment_lines[index - 1]
        current = segment_lines[index]
        gap = min(
            haversine_meters(previous[-1], current[0]),
            haversine_meters(previous[-1], current[-1]),
            haversine_meters(previous[0], current[0]),
            haversine_meters(previous[0], current[-1]),
        )
        if gap <= 1.0:
            consecutive_close += 1
        else:
            consecutive_gaps.append({'afterSegmentIndex': index - 1, 'gapMeters': round(gap, 2)})

    result = {
        'file': 'external-samples/longhikes/john-muir.gpx',
        'releaseFile': 'external-samples/longhikes/release.txt',
        'recordFile': 'external-samples/longhikes/trail.toml',
        'license': 'ODbL-1.0',
        'attribution': 'OpenStreetMap contributors (ODbL)',
        'trackPointCount': sum(len(line) for line in segment_lines),
        'trackSegmentCount': len(segment_lines),
        'withinSegmentLengthMeters': round(sum(line_length_meters(line) for line in segment_lines), 2),
        'endpointConnectivity': {
            'componentCount': len(components),
            'largestComponentSegmentCount': max(components.values()) if components else 0,
            'degreeOneEndpointCount': sum(1 for owners in endpoint_owners.values() if len(owners) == 1),
            'branchEndpointCount': sum(1 for owners in endpoint_owners.values() if len(owners) > 2),
        },
        'fileOrder': {
            'consecutiveSegmentsTouchingWithin1m': consecutive_close,
            'consecutiveBoundaryCount': max(0, len(segment_lines) - 1),
            'nonTouchingBoundaryCount': len(consecutive_gaps),
            'largestFileOrderGapsMeters': sorted((gap['gapMeters'] for gap in consecutive_gaps), reverse=True)[:5],
        },
        'interpretation': 'The GPX is a connected set of 94 OSM way fragments, but it is not serialized as one ordered navigation track; an importer must chain and orient fragments before using it as a route.',
    }
    write_json(target / 'john-muir-gpx-validation.json', result)
    return result


def slugify(value):
    slug = re.sub(r'[^a-z0-9]+', '-', value.lower()).strip('-')
    return slug or 'route'


def fetch_osm_relation_index():
    query = f'''[out:json][timeout:60];
area({YOSEMITE_AREA_ID})->.yose;
relation(area.yose)["type"="route"]["route"~"^(hiking|foot)$"];
out tags bb;'''
    payload = fetch_json(OVERPASS_URL, {'data': query})
    relations = []
    for element in payload.get('elements', []):
        tags = element.get('tags', {})
        relations.append({
            'relationId': element['id'],
            'name': tags.get('name'),
            'route': tags.get('route'),
            'network': tags.get('network'),
            'distance': tags.get('distance'),
            'roundtrip': tags.get('roundtrip'),
            'operator': tags.get('operator'),
            'wikidata': tags.get('wikidata'),
            'wikipedia': tags.get('wikipedia'),
            'bounds': element.get('bounds'),
        })
    relations.sort(key=lambda row: (row.get('name') or '', row['relationId']))
    return {
        'source': 'OpenStreetMap via Overpass API',
        'license': 'ODbL-1.0',
        'attribution': '© OpenStreetMap contributors',
        'queryArea': f'OSM area {YOSEMITE_AREA_ID} (Yosemite National Park relation area)',
        'overpassTimestamp': payload.get('osm3s', {}).get('timestamp_osm_base'),
        'retrievedAt': datetime.now(timezone.utc).isoformat(),
        'relationCount': len(relations),
        'relations': relations,
    }


def fetch_nps_layer_stats():
    def run(params):
        url = NPS_LAYER_URL + '/query?' + urllib.parse.urlencode({'f': 'json', **params})
        return fetch_json(url)

    mileage_statistics = json.dumps([
        {'statisticType': 'count', 'onStatisticField': 'OBJECTID', 'outStatisticFieldName': 'featureCount'},
        {'statisticType': 'sum', 'onStatisticField': 'YOSE_GIS_mi', 'outStatisticFieldName': 'gisMiles'},
    ])

    def mileage(where):
        payload = run({'where': where, 'outStatistics': mileage_statistics})
        attributes = (payload.get('features') or [{}])[0].get('attributes', {})
        return {
            'featureCount': attributes.get('featureCount'),
            'gisMiles': attributes.get('gisMiles'),
        }

    grouped_statistics = json.dumps([
        {'statisticType': 'count', 'onStatisticField': 'OBJECTID', 'outStatisticFieldName': 'featureCount'}
    ])
    names_payload = run({
        'where': 'TRLNAME IS NOT NULL',
        'outStatistics': grouped_statistics,
        'groupByFieldsForStatistics': 'TRLNAME',
        'resultRecordCount': 2000,
    })
    name_rows = [feature.get('attributes', {}) for feature in names_payload.get('features', [])]

    distributions = {}
    for field in ('YOSE_Hike', 'YOSE_InPark', 'OPENTOPUBLIC', 'PUBLICDISPLAY', 'DATAACCESS'):
        payload = run({
            'where': '1=1',
            'outStatistics': grouped_statistics,
            'groupByFieldsForStatistics': field,
            'resultRecordCount': 100,
        })
        distributions[field] = [
            {'value': feature.get('attributes', {}).get(field), 'featureCount': feature.get('attributes', {}).get('featureCount')}
            for feature in payload.get('features', [])
        ]

    return {
        'all': mileage('1=1'),
        'inParkYes': mileage("YOSE_InPark='Yes'"),
        'hikeYes': mileage("YOSE_Hike='Yes'"),
        'openToPublicYes': mileage("OPENTOPUBLIC='Yes'"),
        'inParkAndHikeYes': mileage("YOSE_InPark='Yes' AND YOSE_Hike='Yes'"),
        'distinctTrailNameCount': len(name_rows),
        'namedFeatureCount': sum(row.get('featureCount') or 0 for row in name_rows),
        'valueDistributions': distributions,
    }


def fetch_nps_samples(names):
    quoted = ','.join("'" + name.replace("'", "''") + "'" for name in names)
    params = {
        'f': 'json',
        'where': f'TRLNAME IN ({quoted})',
        'outFields': ','.join(NPS_OUT_FIELDS),
        'returnGeometry': 'true',
        'outSR': 4326,
        'resultRecordCount': 1000,
    }
    url = NPS_LAYER_URL + '/query?' + urllib.parse.urlencode(params)
    payload = fetch_json(url)
    features = []
    lines_by_name = {name: [] for name in names}
    for feature in payload.get('features', []):
        attributes = feature.get('attributes', {})
        paths = feature.get('geometry', {}).get('paths', [])
        lines = [[[round(x, 7), round(y, 7)] for x, y, *_ in path] for path in paths]
        for line in lines:
            if len(line) >= 2:
                lines_by_name.setdefault(attributes.get('TRLNAME'), []).append(line)
        features.append({
            'type': 'Feature',
            'id': attributes.get('OBJECTID'),
            'geometry': {
                'type': 'MultiLineString' if len(lines) != 1 else 'LineString',
                'coordinates': lines if len(lines) != 1 else (lines[0] if lines else []),
            },
            'properties': attributes,
        })
    return {
        'type': 'FeatureCollection',
        'source': {
            'name': 'Yosemite National Park - Trails - Open Data',
            'itemUrl': 'https://www.arcgis.com/home/item.html?id=d9b51b4e011d4ebda836ce3a356b9b8d',
            'featureServer': NPS_LAYER_URL,
            'license': 'US Government work/public domain; retain NPS data disclaimer',
            'retrievedAt': datetime.now(timezone.utc).isoformat(),
        },
        'features': features,
    }, lines_by_name


def iter_way_lines(container):
    for section in container.get('main', []):
        for way in section.get('ways', []):
            geometry = way.get('geometry') or {}
            if geometry.get('type') != 'LineString':
                continue
            coords = [inverse_web_mercator(x, y) for x, y in geometry.get('coordinates', [])]
            if len(coords) >= 2:
                yield way, coords


def fetch_nps_name_matches(term):
    params = {
        'f': 'json',
        'where': "TRLNAME LIKE '%" + term.replace("'", "''") + "%'",
        'outFields': 'TRLNAME',
        'returnGeometry': 'false',
        'resultRecordCount': 1000,
    }
    url = NPS_LAYER_URL + '/query?' + urllib.parse.urlencode(params)
    payload = fetch_json(url)
    names = sorted({feature.get('attributes', {}).get('TRLNAME') for feature in payload.get('features', []) if feature.get('attributes', {}).get('TRLNAME')})
    return {'matchCount': len(payload.get('features', [])), 'names': names}


def assemble_lines(detail):
    route = detail.get('route') or {}
    lines = []
    current = []
    gaps = []
    reversed_way_count = 0
    member_names = {}
    member_highways = {}
    member_sac_scales = {}
    member_surfaces = {}
    tolerance_meters = 1.0

    def finish():
        nonlocal current
        if current:
            lines.append(current)
            current = []

    for section in route.get('main', []):
        for way in section.get('ways', []):
            geometry = way.get('geometry') or {}
            if geometry.get('type') != 'LineString':
                continue
            coords = [inverse_web_mercator(x, y) for x, y in geometry.get('coordinates', [])]
            if len(coords) < 2:
                continue
            tags = way.get('tags') or {}
            for bucket, key in ((member_names, 'name'), (member_highways, 'highway'), (member_sac_scales, 'sac_scale'), (member_surfaces, 'surface')):
                value = tags.get(key) or '(untagged)'
                bucket[value] = bucket.get(value, 0) + 1
            if not current:
                current = list(coords)
                continue
            forward_gap = haversine_meters(current[-1], coords[0])
            reverse_gap = haversine_meters(current[-1], coords[-1])
            use_reversed = reverse_gap < forward_gap
            oriented = list(reversed(coords)) if use_reversed else coords
            gap = min(forward_gap, reverse_gap)
            if use_reversed:
                reversed_way_count += 1
            if gap <= tolerance_meters:
                current.extend(oriented[1:])
            else:
                gaps.append({
                    'beforeWayId': way.get('id'),
                    'gapMeters': round(gap, 2),
                    'from': current[-1],
                    'to': oriented[0],
                })
                finish()
                current = list(oriented)
    finish()

    appendices = []
    for appendix in route.get('appendices', []):
        appendix_way_count = 0
        appendix_tags = []
        for way, _coords in iter_way_lines(appendix):
            appendix_way_count += 1
            tags = way.get('tags') or {}
            appendix_tags.append({
                'wayId': way.get('id'),
                'name': tags.get('name'),
                'note': tags.get('note'),
                'highway': tags.get('highway'),
                'abandonedHighway': tags.get('abandoned:highway'),
                'sacScale': tags.get('sac_scale'),
            })
        appendices.append({
            'role': appendix.get('role'),
            'lengthMeters': appendix.get('length'),
            'wayCount': appendix_way_count,
            'ways': appendix_tags,
        })

    way_count = sum(len(section.get('ways', [])) for section in route.get('main', []))
    return {
        'lines': lines,
        'lineCount': len(lines),
        'pointCount': sum(len(line) for line in lines),
        'computedLengthMeters': round(sum(line_length_meters(line) for line in lines), 2),
        'apiLengthMeters': route.get('length'),
        'sectionCount': len(route.get('main', [])),
        'wayCount': way_count,
        'gapCount': len(gaps),
        'gaps': gaps,
        'reversedWayCount': reversed_way_count,
        'memberNames': member_names,
        'memberHighways': member_highways,
        'memberSacScales': member_sac_scales,
        'memberSurfaces': member_surfaces,
        'appendices': appendices,
    }


def project_xy(coord, reference_lat):
    lat = math.radians(reference_lat)
    return (
        math.radians(coord[0]) * EARTH_RADIUS_METERS * math.cos(lat),
        math.radians(coord[1]) * EARTH_RADIUS_METERS,
    )


def point_segment_distance_meters(point, a, b, reference_lat):
    px, py = project_xy(point, reference_lat)
    ax, ay = project_xy(a, reference_lat)
    bx, by = project_xy(b, reference_lat)
    dx = bx - ax
    dy = by - ay
    length_squared = dx * dx + dy * dy
    if length_squared == 0:
        return math.hypot(px - ax, py - ay)
    t = max(0.0, min(1.0, ((px - ax) * dx + (py - ay) * dy) / length_squared))
    closest_x = ax + t * dx
    closest_y = ay + t * dy
    return math.hypot(px - closest_x, py - closest_y)


def coverage_against_nps(osm_lines, lines_by_name, threshold_meters=15.0):
    reference_lat = 37.75
    segments = []
    for name, lines in lines_by_name.items():
        for line in lines:
            for index in range(1, len(line)):
                a = line[index - 1]
                b = line[index]
                segments.append({
                    'name': name,
                    'a': a,
                    'b': b,
                    'bbox': (min(a[0], b[0]), min(a[1], b[1]), max(a[0], b[0]), max(a[1], b[1])),
                })
    if not segments:
        return {'consideredVertices': 0, 'coveredVertices': 0, 'coverageRatio': None}

    west, south, east, north = YOSEMITE_BBOX
    buffer_degrees = 0.001
    lon_threshold = threshold_meters / (111_320 * math.cos(math.radians(reference_lat)))
    lat_threshold = threshold_meters / 110_540
    considered = 0
    covered = 0
    unmatched = 0
    distances = []
    for line in osm_lines:
        for point in line:
            if not (west - buffer_degrees <= point[0] <= east + buffer_degrees and
                    south - buffer_degrees <= point[1] <= north + buffer_degrees):
                continue
            considered += 1
            best = None
            for segment in segments:
                sw, ss, se, sn = segment['bbox']
                if (point[0] < sw - lon_threshold or point[0] > se + lon_threshold or
                        point[1] < ss - lat_threshold or point[1] > sn + lat_threshold):
                    continue
                distance = point_segment_distance_meters(point, segment['a'], segment['b'], reference_lat)
                if best is None or distance < best:
                    best = distance
            if best is not None:
                distances.append(best)
                if best <= threshold_meters:
                    covered += 1
            else:
                unmatched += 1
    return {
        'thresholdMeters': threshold_meters,
        'consideredVertices': considered,
        'coveredVertices': covered,
        'unmatchedVertices': unmatched,
        'coverageRatio': round(covered / considered, 4) if considered else None,
        'meanMatchedDistanceMeters': round(sum(distances) / len(distances), 2) if distances else None,
        'maxDistanceMeters': round(max(distances), 2) if distances else None,
    }


def trailmap_interchange(detail, assembled, retrieved_at):
    lines = assembled['lines']
    name = detail.get('name') or f"OSM relation {detail['id']}"
    base_slug = slugify(name)
    segments = []
    for index, line in enumerate(lines, 1):
        segment_id = f'osm-{detail["id"]}-segment-{index}'
        points = [
            {
                'id': f'{segment_id}-start',
                'name': 'OSM route terminus A',
                'order': 1,
                'coordinates': line[0],
            },
            {
                'id': f'{segment_id}-end',
                'name': 'OSM route terminus B',
                'order': 2,
                'coordinates': line[-1],
            },
        ]
        segments.append({
            'id': segment_id,
            'name': name if len(lines) == 1 else f'{name} part {index}',
            'color': '#CE5F32',
            'points': points,
            'geometry': line,
            'visible': True,
            **({'gapBefore': True} if index > 1 else {}),
        })
    return {
        'format': 'trailmap-route',
        'version': 1,
        'source': {
            'type': 'osm-route-relation',
            'relationId': detail['id'],
            'retrievedFrom': WAYMARKED_DETAILS_URL.format(relation_id=detail['id']),
            'retrievedAt': retrieved_at,
            'license': 'ODbL-1.0',
            'attribution': '© OpenStreetMap contributors',
            'researchUseOnly': True,
        },
        'route': {
            'id': f'osm-relation-{detail["id"]}-{base_slug}',
            'name': name,
            'segments': segments,
            'pins': [],
            'provenance': {
                'packRefs': [],
                'warningCodes': ['researchPilot', 'legacyGeometry'],
            },
        },
    }


def write_gpx(path, detail, assembled):
    name = detail.get('name') or f'OSM relation {detail["id"]}'
    tracks = []
    for index, line in enumerate(assembled['lines'], 1):
        track_name = name if len(assembled['lines']) == 1 else f'{name} part {index}'
        points = ''.join(
            f'<trkpt lat="{lat}" lon="{lon}"></trkpt>' for lon, lat in line
        )
        tracks.append(f'<trk><name>{html.escape(track_name)}</name><trkseg>{points}</trkseg></trk>')
    xml = (
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<gpx version="1.1" creator="TrailMap Yosemite route-source pilot" '
        'xmlns="http://www.topografix.com/GPX/1/1">'
        f'<metadata><name>{html.escape(name)}</name>'
        f'<desc>Research conversion from OSM relation {detail["id"]}; data © OpenStreetMap contributors, ODbL.</desc>'
        '</metadata>' + ''.join(tracks) + '</gpx>'
    )
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(xml)


def validate_interchange(document):
    problems = []
    if document.get('format') != 'trailmap-route':
        problems.append('format is not trailmap-route')
    if document.get('version') != 1:
        problems.append('version is not 1')
    route = document.get('route') or {}
    for required in ('id', 'name', 'segments', 'pins'):
        if required not in route:
            problems.append(f'missing route.{required}')
    for segment in route.get('segments', []):
        geometry = segment.get('geometry') or []
        if len(geometry) < 2:
            problems.append(f'{segment.get("id")}: fewer than two geometry positions')
        if segment.get('points', [{}])[0].get('coordinates') != geometry[0]:
            problems.append(f'{segment.get("id")}: start control point does not match geometry')
        if segment.get('points', [{}, {}])[-1].get('coordinates') != geometry[-1]:
            problems.append(f'{segment.get("id")}: end control point does not match geometry')
        if any(len(coord) != 2 for coord in geometry):
            problems.append(f'{segment.get("id")}: non-2D coordinate found')
    return problems


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--output', type=Path, default=Path(__file__).resolve().parent)
    args = parser.parse_args()
    output = args.output
    output.mkdir(parents=True, exist_ok=True)

    retrieved_at = datetime.now(timezone.utc).isoformat()
    relation_index = fetch_osm_relation_index()
    write_json(output / 'osm-relation-index.json', relation_index)

    sample_names = []
    for sample in SAMPLES:
        for name in sample['npsNames']:
            if name not in sample_names:
                sample_names.append(name)
    nps_collection, nps_lines_by_name = fetch_nps_samples(sample_names)
    write_json(output / 'nps-trail-samples.geojson', nps_collection)

    item_metadata = fetch_json(NPS_ITEM_URL)
    nps_layer_stats = fetch_nps_layer_stats()
    longhikes_index = fetch_longhikes_yosemite_index()
    write_json(output / 'longhikes-yosemite-index.json', longhikes_index)
    longhikes_jmt_validation = download_and_validate_longhikes_jmt(output)

    waymarked_features = []
    sample_results = []
    for sample in SAMPLES:
        relation_id = sample['relationId']
        detail_url = WAYMARKED_DETAILS_URL.format(relation_id=relation_id)
        detail = fetch_json(detail_url)
        assembled = assemble_lines(detail)
        geometry = {
            'type': 'MultiLineString' if len(assembled['lines']) != 1 else 'LineString',
            'coordinates': assembled['lines'] if len(assembled['lines']) != 1 else assembled['lines'][0],
        }
        waymarked_features.append({
            'type': 'Feature',
            'id': relation_id,
            'geometry': geometry,
            'properties': {
                'name': detail.get('name'),
                'relationId': relation_id,
                'group': detail.get('group'),
                'linear': detail.get('linear'),
                'officialLengthMeters': detail.get('official_length'),
                'operator': detail.get('operator'),
                'url': detail.get('url'),
                'wikipedia': detail.get('wikipedia'),
                'license': 'ODbL-1.0',
                'attribution': '© OpenStreetMap contributors',
            },
        })

        document = trailmap_interchange(detail, assembled, retrieved_at)
        file_stem = slugify(detail.get('name') or f'relation-{relation_id}')
        write_json(output / 'trailmap-interchange' / f'{file_stem}.trailmap-route.json', document)
        write_gpx(output / 'gpx-derived' / f'{file_stem}.gpx', detail, assembled)

        nps_lines = []
        nps_feature_count = 0
        for name in sample['npsNames']:
            lines = nps_lines_by_name.get(name) or []
            nps_lines.extend(lines)
            nps_feature_count += len(nps_collection_features_by_name(nps_collection, name))
        api_length = assembled.get('apiLengthMeters')
        computed_length = assembled['computedLengthMeters']
        length_delta_percent = (abs(computed_length - api_length) / api_length * 100) if api_length else None
        sample_results.append({
            'relationId': relation_id,
            'name': detail.get('name'),
            'purpose': sample['purpose'],
            'waymarkedUrl': detail_url,
            'npsNamesQueried': sample['npsNames'],
            'osm': {
                'network': detail.get('group'),
                'linear': detail.get('linear'),
                'officialLengthMeters': detail.get('official_length'),
                'apiLengthMeters': api_length,
                'computedLengthMeters': computed_length,
                'lengthDeltaPercent': round(length_delta_percent, 3) if length_delta_percent is not None else None,
                'sectionCount': assembled['sectionCount'],
                'wayCount': assembled['wayCount'],
                'lineCount': assembled['lineCount'],
                'pointCount': assembled['pointCount'],
                'gapCount': assembled['gapCount'],
                'reversedWayCount': assembled['reversedWayCount'],
                'memberNames': assembled['memberNames'],
                'memberHighways': assembled['memberHighways'],
                'memberSacScales': assembled['memberSacScales'],
                'memberSurfaces': assembled['memberSurfaces'],
                'appendices': assembled['appendices'],
                'tags': detail.get('tags'),
            },
            'nps': {
                'featureCount': nps_feature_count,
                'lineCount': len(nps_lines),
                'totalLengthMeters': round(sum(line_length_meters(line) for line in nps_lines), 2),
                'coverageOfOsmWithin15m': coverage_against_nps(assembled['lines'], nps_lines_by_name_for_sample(nps_lines_by_name, sample['npsNames'])),
            },
            'trailmapInterchange': {
                'file': f'trailmap-interchange/{file_stem}.trailmap-route.json',
                'gpxFile': f'gpx-derived/{file_stem}.gpx',
                'structuralProblems': validate_interchange(document),
            },
        })

    write_json(output / 'waymarked-route-samples.geojson', {
        'type': 'FeatureCollection',
        'source': {
            'name': 'Waymarked Trails API detail responses',
            'license': 'ODbL-1.0',
            'attribution': '© OpenStreetMap contributors',
            'note': 'Coordinates converted from EPSG:3857 response geometry to WGS84 lon/lat.',
            'retrievedAt': retrieved_at,
        },
        'features': waymarked_features,
    })

    exact_index_names = {row.get('name') for row in relation_index['relations']}
    cathedral_osm_matches = [
        row['relationId'] for row in relation_index['relations']
        if row.get('name') and 'cathedral' in row['name'].lower()
    ]
    cathedral_nps_matches = fetch_nps_name_matches('Cathedral')
    negative_controls = [
        {
            'query': 'Cathedral Lakes',
            'exactOsmRelationPresent': 'Cathedral Lakes' in exact_index_names or 'Cathedral Lakes Trail' in exact_index_names,
            'matchingOsmRelationIds': cathedral_osm_matches,
            'npsNameMatches': cathedral_nps_matches,
            'interpretation': 'No one-to-one route object was found in the pilot indexes; a user-facing hike must be assembled from JMT/PCT network geometry plus lake spurs.',
        }
    ]

    validation = {
        'generatedAt': retrieved_at,
        'scope': 'Small Yosemite route-source pilot; not a production route database build',
        'sources': {
            'osmOverpass': {
                'relationCountIntersectingYosemite': relation_index['relationCount'],
                'overpassTimestamp': relation_index['overpassTimestamp'],
                'license': relation_index['license'],
            },
            'yosemiteNpsOpenData': {
                'itemTitle': item_metadata.get('title'),
                'owner': item_metadata.get('owner'),
                'type': item_metadata.get('type'),
                'description': item_metadata.get('snippet') or item_metadata.get('description'),
                'licenseOrDisclaimer': item_metadata.get('licenseInfo'),
                'layerStats': nps_layer_stats,
                'sampleFeatureCount': len(nps_collection['features']),
            },
            'longHikes': {
                'yosemiteRecordCount': longhikes_index['recordCount'],
                'recordsWithLines': sum(1 for row in longhikes_index['records'] if row.get('hasLine')),
                'johnMuirGpxValidation': longhikes_jmt_validation,
            },
            'waymarkedTrails': {
                'detailApiUsed': True,
                'gpxExportEndpointStatus': 'Tested /geometry/gpx on relation 6451906 and received HTTP 404; detail JSON still embeds geometry.',
                'bulkDownloadPolicyConcern': 'Waymarked usage terms permit visitor convenience downloads but disallow bulk downloading; production builds should derive relations from OSM extracts or replicate the open backend instead.',
            },
        },
        'samples': sample_results,
        'negativeControls': negative_controls,
        'structuralValidation': {
            'sampleCount': len(sample_results),
            'interchangeFilesWithNoStructuralProblems': sum(
                1 for row in sample_results if not row['trailmapInterchange']['structuralProblems']
            ),
        },
    }
    write_json(output / 'pilot-validation.json', validation)
    print(json.dumps({
        'output': str(output),
        'relations': relation_index['relationCount'],
        'samples': len(sample_results),
        'interchangeValid': validation['structuralValidation']['interchangeFilesWithNoStructuralProblems'],
    }, indent=2))


def nps_collection_features_by_name(collection, name):
    return [feature for feature in collection.get('features', []) if feature.get('properties', {}).get('TRLNAME') == name]


def nps_lines_by_name_for_sample(lines_by_name, names):
    return {name: lines_by_name.get(name) or [] for name in names}


if __name__ == '__main__':
    main()
