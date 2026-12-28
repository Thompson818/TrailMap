"""Build the Tahoe vector basemap as a PMTiles archive.

Tahoe MapLibre-spike only. Per Plans/TrailMap-US-Scaling-Architecture.md
Section 7, do NOT reuse this script for Yosemite, California, or US regions —
state/national builds move to Planetiler (or `pmtiles extract` from Protomaps /
Mapterhorn) in CI, with `pmtiles extract` slicing region packs.

Extracts a deliberately small trail-map feature set from the saved California
OSM PBF plus PAD-US boundaries, tiles it with tippecanoe, and converts the
result to a single PMTiles file that MapLibre can read locally or over HTTP
Range requests.
"""
import argparse
import json
import math
import os
import subprocess
import sys
import tempfile
import struct
import urllib.parse
import urllib.request
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import osmium

BOUNDS = (-120.455, 38.71, -119.915, 39.15)
BUFFER = (-120.469, 38.698, -119.901, 39.162)
PADUS_QUERY = "State_Nm='CA' AND ((Mang_Name='NPS' AND Des_Tp='NP') OR (Mang_Name='USFS' AND Des_Tp='NF') OR (Mang_Name='SPR' AND Des_Tp='SP') OR Mang_Name='BLM')"
PADUS_URL = 'https://services.arcgis.com/v01gqwM5QqNysAAi/arcgis/rest/services/Manager_Name_PADUS/FeatureServer/0/query'

TRAIL_HIGHWAYS = {'path', 'footway', 'track', 'bridleway', 'steps', 'pedestrian', 'cycleway'}
ROAD_HIGHWAYS = {'living_street', 'service', 'residential', 'unclassified', 'tertiary',
                 'secondary', 'primary', 'road'}
TRANSPORT_HIGHWAYS = TRAIL_HIGHWAYS | ROAD_HIGHWAYS
MAJOR_PREVIEW_ROADS = {'motorway', 'trunk', 'primary', 'motorway_link', 'trunk_link', 'primary_link'}
MINOR_PREVIEW_ROADS = {'secondary', 'tertiary', 'secondary_link', 'tertiary_link'}
LOCAL_PREVIEW_ROADS = {'living_street', 'residential', 'unclassified', 'road'}
PREVIEW_ROAD_HIGHWAYS = ROAD_HIGHWAYS | MAJOR_PREVIEW_ROADS | MINOR_PREVIEW_ROADS
PREVIEW_TRANSPORT_HIGHWAYS = TRAIL_HIGHWAYS | PREVIEW_ROAD_HIGHWAYS
PUBLIC_FACILITY_CLASSES = {'trailhead', 'campsite', 'lodge', 'shelter', 'visitor_center',
                           'outdoor_shop', 'ranger_station', 'toilets', 'drinking_water',
                           'parking', 'picnic_site'}
WATER_WAYS = {'river', 'stream', 'canal', 'ditch'}
LANDCOVER_NATURAL = {'wood', 'scrub', 'glacier', 'bare_rock', 'cliff', 'wetland',
                     'beach', 'sand', 'grassland', 'heath', 'moor', 'scree', 'talus'}
LANDCOVER_LANDUSE = {'forest', 'meadow', 'grass', 'recreation_ground', 'cemetery',
                     'village_green', 'orchard', 'vineyard', 'farmland', 'quarry',
                     'sand', 'rock', 'wetland'}
PLACE_KINDS = {
    'peak': 'peak', 'saddle': 'saddle', 'trailhead': 'trailhead',
    'camp_site': 'campsite', 'campsite': 'campsite', 'viewpoint': 'viewpoint',
    'toilets': 'toilet', 'spring': 'spring', 'water': 'water',
}
POI_TOURISM = {
    'camp_site': 'campsite', 'chalet': 'lodge', 'guest_house': 'lodge',
    'hostel': 'lodge', 'hotel': 'lodge', 'alpine_hut': 'lodge',
    'wilderness_hut': 'lodge', 'viewpoint': 'viewpoint',
}
POI_AMENITY = {
    'shelter': 'shelter', 'toilets': 'toilets', 'drinking_water': 'drinking_water',
    'parking': 'parking', 'ranger_station': 'ranger_station',
}


def restricted_access(tags):
    values = {str(tags.get(key, '')).casefold() for key in ('access', 'access:foot', 'foot')}
    return bool(values & {'private', 'no', 'restricted'})


def poi_class(tags, cartography_preview=False):
    """Stable lowercase POI vocabulary shared by iOS and web place styles."""
    result = None
    if cartography_preview:
        if tags.get('waterway') == 'waterfall': result = 'waterfall'
        elif tags.get('tourism') == 'picnic_site': result = 'picnic_site'
        elif tags.get('natural') == 'spring' or tags.get('waterway') == 'spring': result = 'spring'
        elif tags.get('amenity') == 'water_point':
            if tags.get('drinking_water') == 'yes': result = 'drinking_water'
    if result is None and tags.get('natural') == 'peak': result = 'peak'
    if result is None and tags.get('highway') == 'trailhead': result = 'trailhead'
    if result is None and tags.get('tourism') in POI_TOURISM: result = POI_TOURISM[tags['tourism']]
    if result is None and tags.get('amenity') in POI_AMENITY:
        result = POI_AMENITY[tags['amenity']]
        if cartography_preview and tags.get('amenity') == 'drinking_water' and tags.get('drinking_water') in ('no', 'false', 'private'):
            result = None
    if result is None and (tags.get('information') in ('visitor_centre', 'visitor_center') or tags.get('tourism') == 'information'):
        result = 'visitor_center'
    if result is None and tags.get('shop') == 'outdoor': result = 'outdoor_shop'
    if result is None and tags.get('office') == 'forestry': result = 'ranger_station'
    if result is None and tags.get('building') in ('chalet', 'chateau', 'hotel', 'hostel', 'guest_house'):
        result = 'lodge'
    if result is None and tags.get('building') in ('shelter', 'hut'): result = 'shelter'
    if result is None and tags.get('natural') == 'viewpoint': result = 'viewpoint'
    if cartography_preview and result in PUBLIC_FACILITY_CLASSES and restricted_access(tags):
        return None
    return result

GNIS_URL = 'https://carto-wfs.nationalmap.gov/arcgis/rest/services/geonames/FeatureServer'
NHD_URL = 'https://hydro.nationalmap.gov/arcgis/rest/services/nhd/MapServer'


def query_named_layer(base, layer_id, bounds, fields):
    west, south, east, north = bounds
    params = urllib.parse.urlencode({
        'where': '1=1', 'geometry': f'{west},{south},{east},{north}',
        'geometryType': 'esriGeometryEnvelope', 'inSR': '4326',
        'spatialRel': 'esriSpatialRelIntersects', 'outFields': fields,
        'outSR': '4326', 'returnGeometry': 'true', 'f': 'geojson',
        'resultRecordCount': '2000'
    })
    request = urllib.request.Request(f'{base}/{layer_id}/query?{params}',
                                     headers={'User-Agent': 'TrailMap/0.1 map-data-builder'})
    with urllib.request.urlopen(request, timeout=90) as response:
        result = json.load(response)
    if not isinstance(result.get('features'), list):
        raise RuntimeError(f'Named-feature query {base}/{layer_id} returned no feature collection')
    return result['features']


def add_authoritative_labels(work, bounds):
    """Add federal names to OSM label geometry before vector tiling.

    GNIS provides official summits. OSM provides waterway geometry. NHD provides
    named lake/reservoir polygons. Geometry and names are copied into existing
    tiny place/water vector layers, not a separate per-map label database.
    """
    landforms = query_named_layer(GNIS_URL, 2, bounds, 'gaz_name,gaz_featureclass,gaz_id')
    streams = []  # GNIS hydro lines encode name reference endpoints, not stream geometry.
    waterbodies = query_named_layer(NHD_URL, 12, bounds, 'GNIS_NAME,GNIS_ID,FTYPE,FCODE')
    place_path, water_path = work / 'place.geojson', work / 'water.geojson'
    summits = 0
    with place_path.open('a') as handle:
        for feature in landforms:
            props, geometry = feature.get('properties') or {}, feature.get('geometry')
            kind = {'Summit': 'peak', 'Gap': 'saddle', 'Valley': 'valley', 'Ridge': 'ridge',
                    'Basin': 'basin', 'Flat': 'flat', 'Range': 'range'}.get(props.get('gaz_featureclass'))
            if not props.get('gaz_name') or not kind or not geometry:
                continue
            write_feature(handle, {'type': 'Feature', 'properties': {'name': props['gaz_name'], 'kind': kind,
                'source': 'USGS GNIS', 'gnis_id': props.get('gaz_id')}, 'geometry': geometry})
            summits += 1
    named_streams = 0
    with water_path.open('a') as handle:
        lakes = 0
        for feature in waterbodies:
            props, geometry = feature.get('properties') or {}, feature.get('geometry')
            name = props.get('GNIS_NAME')
            if not name or not geometry:
                continue
            write_feature(handle, {'type': 'Feature', 'properties': {'name': name, 'natural': 'water',
                'source': 'USGS NHD', 'gnis_id': props.get('GNIS_ID')}, 'geometry': geometry})
            lakes += 1
    print(f'Added federal labels: {summits} summits, {named_streams} streams/rivers, {lakes} lakes/reservoirs', flush=True)
    return {'gnis': len(landforms) + len(streams), 'nhd': len(waterbodies),
            'summits': summits, 'streams': named_streams, 'waterbodies': lakes}



def geometry_coords(value):
    if isinstance(value, list) and len(value) > 1 and isinstance(value[0], (int, float)) and isinstance(value[1], (int, float)):
        yield value
    elif isinstance(value, list):
        for part in value:
            yield from geometry_coords(part)


def feature_bbox(feature):
    points = list(geometry_coords((feature.get('geometry') or {}).get('coordinates', [])))
    if not points:
        return None
    return (min(p[0] for p in points), min(p[1] for p in points),
            max(p[0] for p in points), max(p[1] for p in points))


def polygon_outer_rings(geometry):
    coordinates = geometry.get('coordinates') or []
    if geometry.get('type') == 'Polygon' and coordinates:
        return [coordinates[0]]
    if geometry.get('type') == 'MultiPolygon':
        return [polygon[0] for polygon in coordinates if polygon]
    return []


def ring_bbox_area(ring):
    if not ring:
        return 0
    return (max(p[0] for p in ring) - min(p[0] for p in ring)) * (max(p[1] for p in ring) - min(p[1] for p in ring))


def point_in_ring(x, y, ring):
    inside = False
    for index, a in enumerate(ring):
        b = ring[index - 1]
        if (a[1] > y) != (b[1] > y) and x < (b[0] - a[0]) * (y - a[1]) / (b[1] - a[1]) + a[0]:
            inside = not inside
    return inside


def scanline_inside_point(ring, clip_bounds=None):
    """Return an interior point using horizontal even-odd scanline intersections.

    Shapely's representative_point is preferred when available. The fallback
    scans rows across the ring (clipped to the pack extent when supplied),
    pairs each row's even-odd edge intersections, and uses the midpoint of the
    longest inside segment. This stays inside concave rings where a bbox center
    can fall outside; holes are not present in the simple OSM way polygons here.
    """
    clean = ring[:-1] if len(ring) > 1 and ring[0] == ring[-1] else ring
    if len(clean) < 3:
        return list(ring[0]) if ring else [0, 0]
    try:
        from shapely.geometry import box, Polygon
        shape = Polygon(clean)
        if clip_bounds:
            west, south, east, north = clip_bounds
            shape = shape.intersection(box(west, south, east, north))
        if not shape.is_empty:
            point = shape.representative_point()
            return [point.x, point.y]
    except Exception:
        pass
    west, east = min(p[0] for p in clean), max(p[0] for p in clean)
    south, north = min(p[1] for p in clean), max(p[1] for p in clean)
    if clip_bounds:
        clip_west, clip_south, clip_east, clip_north = clip_bounds
        west, south = max(west, clip_west), max(south, clip_south)
        east, north = min(east, clip_east), min(north, clip_north)
    if west >= east or south >= north:
        return [(min(p[0] for p in clean) + max(p[0] for p in clean)) / 2,
                (min(p[1] for p in clean) + max(p[1] for p in clean)) / 2]
    best = None
    rows = 64
    for row in range(rows):
        y = south + (north - south) * (row + 0.5) / rows
        crossings = []
        for index, a in enumerate(clean):
            b = clean[index - 1]
            if (a[1] <= y < b[1]) or (b[1] <= y < a[1]):
                crossings.append(a[0] + (y - a[1]) * (b[0] - a[0]) / (b[1] - a[1]))
        crossings.sort()
        for index in range(0, len(crossings) - 1, 2):
            left, right = max(crossings[index], west), min(crossings[index + 1], east)
            if right > left and (best is None or right - left > best[0]):
                best = (right - left, [(left + right) / 2, y])
    if best:
        return best[1]
    centroid = [sum(p[0] for p in clean) / len(clean), sum(p[1] for p in clean) / len(clean)]
    if point_in_ring(centroid[0], centroid[1], clean):
        return centroid
    return [(west + east) / 2, (south + north) / 2]


def rank_water_for_zoom(path, cartography_preview=False):
    """Keep large waters visible and give their labels priority at low zoom."""
    target = path.with_suffix('.ranked.tmp')
    named_osm = {}
    ranked = []
    with path.open() as source:
        for line in source:
            feature = json.loads(line)
            properties = feature.setdefault('properties', {})
            geometry = feature.get('geometry') or {}
            name = ' '.join(str(properties.get('name', '')).casefold().split())
            bounds = feature_bbox(feature) if name else None
            # OSM and NHD both contain large lakes. When their bboxes almost
            # coincide, retain the OSM polygon to avoid duplicate labels.
            if name and bounds and properties.get('source') != 'USGS NHD':
                named_osm.setdefault(name, []).append(bounds)
            elif name and bounds and properties.get('source') == 'USGS NHD':
                duplicate = False
                for prior in named_osm.get(name, []):
                    width = max(0, min(bounds[2], prior[2]) - max(bounds[0], prior[0]))
                    height = max(0, min(bounds[3], prior[3]) - max(bounds[1], prior[1]))
                    intersection = width * height
                    smaller = min((bounds[2] - bounds[0]) * (bounds[3] - bounds[1]),
                                  (prior[2] - prior[0]) * (prior[3] - prior[1]))
                    if smaller > 0 and intersection / smaller >= 0.7:
                        duplicate = True
                        break
                if duplicate:
                    continue
            polygon_area = 0
            if geometry.get('type') in ('Polygon', 'MultiPolygon'):
                points = list(geometry_coords(geometry.get('coordinates', [])))
                if points:
                    polygon_area = (max(p[0] for p in points) - min(p[0] for p in points)) * (max(p[1] for p in points) - min(p[1] for p in points))
                    properties['label_rank'] = round(1 / max(polygon_area, 0.000001), 2)
                    if cartography_preview:
                        minzoom = 6 if polygon_area > .01 else 8 if polygon_area > .001 else 10 if polygon_area > .0001 else 12 if polygon_area > .00002 else 13
                    else:
                        minzoom = 7 if polygon_area > .01 else 9 if polygon_area > .001 else 11 if polygon_area > .0001 else 13
                    feature['tippecanoe'] = {'minzoom': minzoom}
            elif cartography_preview and geometry.get('type') in ('LineString', 'MultiLineString'):
                waterway = properties.get('waterway')
                intermittent = properties.get('intermittent') == 'yes'
                if waterway == 'river':
                    minzoom = 8
                elif waterway == 'ditch' or intermittent:
                    minzoom = 13
                elif waterway in ('stream', 'canal'):
                    minzoom = 11
                else:
                    minzoom = 13
                feature['tippecanoe'] = {'minzoom': minzoom}
            ranked.append(feature)
    with target.open('w') as output:
        for feature in ranked:
            write_feature(output, feature)
    target.replace(path)

    if not cartography_preview:
        return
    candidates = []
    for feature in ranked:
        properties = feature.get('properties') or {}
        geometry = feature.get('geometry') or {}
        name = properties.get('name')
        if not name or geometry.get('type') not in ('Polygon', 'MultiPolygon'):
            continue
        bounds = feature_bbox(feature)
        if not bounds:
            continue
        area = (bounds[2] - bounds[0]) * (bounds[3] - bounds[1])
        if area <= 0:
            continue
        rings = polygon_outer_rings(geometry)
        if not rings:
            continue
        ring = max(rings, key=ring_bbox_area)
        point = scanline_inside_point(ring, BOUNDS)
        key = ' '.join(str(name).casefold().split())
        source_priority = 0 if properties.get('source') != 'USGS NHD' else 1
        candidates.append({'key': key, 'bounds': bounds, 'area': area, 'priority': source_priority,
                           'feature': feature, 'point': point})

    def expanded_intersects(first, second, pad):
        return not (first[2] + pad < second[0] or second[2] + pad < first[0] or
                    first[3] + pad < second[1] or second[3] + pad < first[1])

    selected = []
    for key in sorted({candidate['key'] for candidate in candidates}):
        items = [candidate for candidate in candidates if candidate['key'] == key]
        parent = list(range(len(items)))

        def find(index):
            while parent[index] != index:
                parent[index] = parent[parent[index]]
                index = parent[index]
            return index

        def union(first, second):
            first_root, second_root = find(first), find(second)
            if first_root != second_root:
                parent[second_root] = first_root

        # Nearby same-named polygons are normally parts of one water body; roughly
        # 500 m of bbox slack deduplicates those pieces without merging distant lakes.
        for first in range(len(items)):
            for second in range(first + 1, len(items)):
                if expanded_intersects(items[first]['bounds'], items[second]['bounds'], .006):
                    union(first, second)
        groups = {}
        for index, item in enumerate(items):
            groups.setdefault(find(index), []).append(item)
        selected.extend(max(group, key=lambda item: (item['area'], -item['priority'])) for group in groups.values())

    label_path = path.parent / 'water_label.geojson'
    with label_path.open('w') as output:
        for item in sorted(selected, key=lambda candidate: (candidate['key'], -candidate['area'])):
            area = item['area']
            source_feature = item['feature']
            point = item['point']
            properties = dict(source_feature.get('properties') or {})
            properties['label_rank'] = round(1 / max(area, 0.000001), 2)
            source_minzoom = (source_feature.get('tippecanoe') or {}).get('minzoom', 13)
            properties['label_tier'] = 'major' if source_minzoom <= 8 else 'medium' if source_minzoom <= 10 else 'minor'
            label = {'type': 'Feature', 'properties': properties,
                     'geometry': {'type': 'Point', 'coordinates': point}}
            if 'tippecanoe' in source_feature:
                label['tippecanoe'] = dict(source_feature['tippecanoe'])
            write_feature(output, label)

def in_bounds(lon, lat, bounds):
    west, south, east, north = bounds
    return west <= lon <= east and south <= lat <= north


def write_feature(handle, feature):
    handle.write(json.dumps(feature, separators=(',', ':'), sort_keys=True) + '\n')


def preview_place_minzoom(properties):
    poi = properties.get('poi_class') or properties.get('kind')
    kind = properties.get('kind')
    if poi == 'peak' or kind == 'peak':
        return 10
    if poi in ('trailhead', 'campsite'):
        return 11
    if poi in ('parking', 'viewpoint', 'waterfall'):
        return 12
    if poi in ('lodge', 'shelter', 'visitor_center', 'outdoor_shop', 'ranger_station',
               'toilets', 'toilet', 'drinking_water', 'picnic_site', 'spring') or kind in ('toilet', 'spring', 'water'):
        return 13
    return None


def apply_preview_place_minzoom(feature):
    minzoom = preview_place_minzoom(feature.get('properties') or {})
    if minzoom is not None:
        feature['tippecanoe'] = {'minzoom': minzoom}


def preview_transport_minzoom(properties):
    highway = properties.get('highway')
    if highway in MAJOR_PREVIEW_ROADS:
        return 7
    if highway in MINOR_PREVIEW_ROADS:
        return 9
    if highway == 'service':
        return 12
    if highway in TRAIL_HIGHWAYS:
        return 10 if properties.get('name') else 11
    if highway in LOCAL_PREVIEW_ROADS:
        return 11
    return 11


def merge_cached_federal(work, cache):
    """Append only cached USGS GNIS/NHD features, without live federal API calls."""
    merged = {}
    for layer in ('place', 'water'):
        source_path = cache / f'{layer}.geojson'
        if not source_path.is_file():
            raise FileNotFoundError(f'Federal cache is missing {source_path}')
        count = 0
        with source_path.open() as source, (work / f'{layer}.geojson').open('a') as output:
            for line in source:
                feature = json.loads(line)
                properties = feature.get('properties') or {}
                if (layer == 'place' and properties.get('source') != 'USGS GNIS') or \
                   (layer == 'water' and properties.get('source') != 'USGS NHD'):
                    continue
                if layer == 'place':
                    apply_preview_place_minzoom(feature)
                write_feature(output, feature)
                count += 1
        merged[layer] = count
    print(f'Cached federal labels: {merged["place"]} place, {merged["water"]} water', flush=True)
    return merged


def normalized_name(value):
    return ' '.join(str(value or '').casefold().split())


def feature_point(feature):
    coordinates = (feature.get('geometry') or {}).get('coordinates') or []
    while isinstance(coordinates, list) and coordinates and isinstance(coordinates[0], list):
        coordinates = coordinates[0]
    if isinstance(coordinates, list) and len(coordinates) >= 2:
        return coordinates[0], coordinates[1]
    return None


def valid_elevation(value):
    try:
        elevation = float(str(value).strip().split()[0])
        return math.isfinite(elevation) and elevation > 0
    except (TypeError, ValueError):
        return False


def approximate_meters(a, b):
    scale = math.cos(math.radians((a[1] + b[1]) / 2))
    return math.hypot((a[0] - b[0]) * 111195 * scale, (a[1] - b[1]) * 111195)


def dedupe_preview_summits(path):
    features = [json.loads(line) for line in path.open()]
    drop = set()
    for index, feature in enumerate(features):
        if index in drop:
            continue
        props = feature.get('properties') or {}
        if props.get('kind') != 'peak' or not props.get('name'):
            continue
        point = feature_point(feature)
        if not point:
            continue
        for other_index in range(index + 1, len(features)):
            if other_index in drop:
                continue
            other = features[other_index]
            other_props = other.get('properties') or {}
            if other_props.get('kind') != 'peak' or normalized_name(other_props.get('name')) != normalized_name(props.get('name')):
                continue
            other_point = feature_point(other)
            if not other_point or approximate_meters(point, other_point) > 150:
                continue
            first_gnis = props.get('source') == 'USGS GNIS'
            second_gnis = other_props.get('source') == 'USGS GNIS'
            if first_gnis == second_gnis:
                continue
            gnis_index = index if first_gnis else other_index
            osm_index = other_index if first_gnis else index
            osm_props = (other if first_gnis else feature).get('properties') or {}
            # OSM wins only when its elevation parses as a plausible positive value;
            # otherwise the authoritative GNIS position/name remains the single copy.
            drop.add(gnis_index if valid_elevation(osm_props.get('ele')) else osm_index)
    if drop:
        retained = [feature for index, feature in enumerate(features) if index not in drop]
        with path.open('w') as output:
            for feature in retained:
                write_feature(output, feature)
    print(f'Deduplicated {len(drop)} overlapping GNIS/OSM summits', flush=True)
    return len(drop)


def osm_nodes(path, bounds, cartography_preview=False):
    west, south, east, north = bounds
    coordinates = {}
    places = []
    for node in osmium.FileProcessor(str(path), osmium.osm.NODE):
        if not node.location.valid():
            continue
        lon, lat = node.location.lon, node.location.lat
        if west <= lon <= east and south <= lat <= north:
            coordinates[node.id] = (lon, lat)
            tags = node.tags
            name = tags.get('name')
            kind = None
            if tags.get('natural') in ('peak', 'saddle'):
                kind = tags['natural']
            elif tags.get('highway') == 'trailhead':
                kind = 'trailhead'
            elif tags.get('tourism') == 'camp_site':
                kind = 'campsite'
            elif tags.get('place') in ('hamlet', 'village', 'town', 'locality', 'neighbourhood'):
                kind = 'place'
            elif tags.get('natural') == 'spring':
                kind = 'spring'
            elif tags.get('amenity') == 'toilets':
                kind = 'toilet'
            elif tags.get('tourism') == 'viewpoint':
                kind = 'viewpoint'
            elif tags.get('natural') == 'water' or tags.get('waterway') == 'spring':
                kind = 'water'
            service_class = poi_class(dict(tags), cartography_preview)
            if cartography_preview and kind in ('campsite', 'trailhead', 'toilet', 'viewpoint') and restricted_access(dict(tags)):
                kind = None
            if kind or service_class:
                properties = dict(tags)
                # `kind` retains broader map-label categories like saddle,
                # spring, water, and settlements. `poi_class` stays within
                # the shared service/feature enum used by iOS and web.
                if service_class:
                    properties['poi_class'] = service_class
                properties.update({'kind': kind or service_class,
                                   'osm_id': node.id, 'osm_type': 'node'})
                feature = {'type': 'Feature', 'properties': properties,
                           'geometry': {'type': 'Point', 'coordinates': [lon, lat]}}
                if cartography_preview:
                    apply_preview_place_minzoom(feature)
                places.append(feature)
    return coordinates, places


def clean_tags(tags, keys):
    result = {}
    for key in keys:
        value = tags.get(key)
        if value:
            result[key] = value
    return result


def osm_ways(path, coordinates, output, cartography_preview=False):
    transportation = output / 'transportation.geojson'
    water = output / 'water.geojson'
    landcover = output / 'landcover.geojson'
    place = output / 'place.geojson'
    counts = {'transportation': 0, 'water': 0, 'landcover': 0, 'place': 0}
    with transportation.open('w') as transport_file, water.open('w') as water_file, \
            landcover.open('w') as land_file, place.open('w') as place_file:
        for way in osmium.FileProcessor(str(path), osmium.osm.WAY):
            tags = way.tags
            refs = [node.ref for node in way.nodes]
            if not refs or not any(ref in coordinates for ref in refs):
                continue
            points = [coordinates[ref] for ref in refs if ref in coordinates]
            if len(points) < 2:
                continue
            closed = len(refs) > 2 and refs[0] == refs[-1] and len(points) > 2
            complete_ring = closed and len(points) == len(refs)
            service_class = poi_class(dict(tags), cartography_preview)
            include_poi = closed and service_class and (complete_ring if cartography_preview else bool(tags.get('name')))
            if include_poi:
                props = dict(tags)
                props.update({'poi_class': service_class, 'kind': service_class,
                              'osm_id': way.id, 'osm_type': 'way'})
                if cartography_preview:
                    lon, lat = scanline_inside_point(points)
                else:
                    # A bbox center gives the symbol layer one stable label point
                    # without repeating the building polygon in a vector tile.
                    lon = (min(point[0] for point in points) + max(point[0] for point in points)) / 2
                    lat = (min(point[1] for point in points) + max(point[1] for point in points)) / 2
                feature = {'type': 'Feature', 'properties': props,
                           'geometry': {'type': 'Point', 'coordinates': [lon, lat]}}
                if cartography_preview:
                    apply_preview_place_minzoom(feature)
                write_feature(place_file, feature)
                counts['place'] += 1
            highway = tags.get('highway')
            transport_highways = PREVIEW_TRANSPORT_HIGHWAYS if cartography_preview else TRANSPORT_HIGHWAYS
            if highway in transport_highways:
                properties = clean_tags(tags, ('highway', 'name', 'ref', 'surface', 'sac_scale',
                                               'trail_visibility', 'access', 'foot', 'oneway:foot',
                                               'bridge', 'tunnel', 'width'))
                if tags.get('name'):
                    properties['label'] = '1'
                geometry = {'type': 'LineString', 'coordinates': [[lon, lat] for lon, lat in points]}
                feature = {'type': 'Feature', 'properties': properties, 'geometry': geometry}
                if cartography_preview:
                    feature['tippecanoe'] = {'minzoom': preview_transport_minzoom(properties)}
                write_feature(transport_file, feature)
                counts['transportation'] += 1
                continue

            waterway = tags.get('waterway')
            natural = tags.get('natural')
            if waterway in WATER_WAYS or natural == 'water' and waterway:
                properties = clean_tags(tags, ('waterway', 'natural', 'name', 'intermittent'))
                write_feature(water_file, {'type': 'Feature', 'properties': properties,
                                           'geometry': {'type': 'LineString', 'coordinates': [[lon, lat] for lon, lat in points]}})
                counts['water'] += 1
                continue

            landuse = tags.get('landuse')
            leisure = tags.get('leisure')
            boundary = tags.get('boundary')
            is_water_area = natural == 'water' or waterway in ('riverbank', 'dock', 'basin')
            is_landcover = natural in LANDCOVER_NATURAL or landuse in LANDCOVER_LANDUSE or \
                leisure in ('park', 'nature_reserve', 'garden', 'common') or boundary == 'protected_area'
            if not closed or not (is_water_area or is_landcover):
                continue
            properties = clean_tags(tags, ('natural', 'landuse', 'leisure', 'boundary', 'name',
                                           'access', 'protect_class'))
            layer_file = water_file if is_water_area else land_file
            key = 'water' if is_water_area else 'landcover'
            write_feature(layer_file, {'type': 'Feature', 'properties': properties,
                                       'geometry': {'type': 'Polygon', 'coordinates': [[[lon, lat] for lon, lat in points]]}})
            counts[key] += 1
    return counts


def node_worker(task):
    path, bounds, cartography_preview = task
    return osm_nodes(path, bounds, cartography_preview)


def way_worker(task):
    path, coordinates, outdir, cartography_preview = task
    output = Path(outdir)
    output.mkdir(parents=True, exist_ok=True)
    return osm_ways(path, coordinates, output, cartography_preview)


def fetch_padus(path, bounds):
    west, south, east, north = bounds
    params = urllib.parse.urlencode({
        'where': PADUS_QUERY,
        'geometry': f'{west},{south},{east},{north}',
        'geometryType': 'esriGeometryEnvelope',
        'inSR': '4326',
        'spatialRel': 'esriSpatialRelIntersects',
        'outFields': 'OBJECTID,Mang_Name,Mang_Type,Des_Tp,Unit_Nm,Loc_Nm,GIS_Src,Src_Date,Pub_Access,Source_PAID',
        'outSR': '4326',
        'returnGeometry': 'true',
        'f': 'geojson',
    })
    with urllib.request.urlopen(PADUS_URL + '?' + params, timeout=60) as response:
        document = json.load(response)
    features = []
    agency_names = {'NPS': 'National Park', 'USFS': 'National Forest', 'SPR': 'State Park', 'BLM': 'BLM'}
    for feature in document.get('features', []):
        props = feature.get('properties', {})
        agency = agency_names.get(props.get('Mang_Name'), props.get('Mang_Name') or 'Other')
        geometry = feature.get('geometry')
        if not geometry:
            continue
        features.append({
            'type': 'Feature',
            'properties': {
                'name': props.get('Unit_Nm') or props.get('Loc_Nm') or 'Protected area',
                'agency': agency,
                'designation': props.get('Des_Tp'),
                'access': props.get('Pub_Access'),
                'source_date': props.get('Src_Date'),
                'source': 'PAD-US',
            },
            'geometry': geometry,
        })
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({'type': 'FeatureCollection', 'features': features}, separators=(',', ':')))
    return len(features)


def pbf_shards(path, directory, workers):
    """Copy whole PBF blobs at their framing boundaries for parallel clipping."""
    threshold = (path.stat().st_size + workers - 1) // workers
    outputs = []
    with path.open('rb') as stream:
        def blob():
            size = stream.read(4)
            if not size:
                return None
            header = stream.read(struct.unpack('>I', size)[0])
            pos = 0
            def varint():
                nonlocal pos
                value, shift = 0, 0
                while True:
                    byte = header[pos]
                    pos += 1
                    value |= (byte & 127) << shift
                    if byte < 128:
                        return value
                    shift += 7
            length = None
            while pos < len(header):
                tag = varint()
                if tag & 7 == 2:
                    count = varint()
                    pos += count
                elif tag & 7 == 0:
                    field = varint()
                    if tag >> 3 == 3:
                        length = field
                else:
                    raise ValueError("Unsupported PBF header")
            if length is None or not 0 < length <= 32_000_000:
                raise ValueError("Invalid PBF blob")
            data = stream.read(length)
            if len(data) != length:
                raise ValueError("Truncated PBF blob")
            return size + header + data
        header = blob()
        if header is None:
            raise ValueError("Empty PBF source")
        payload = blob()
        while payload is not None:
            shard = directory / f"shard-{len(outputs):02d}.osm.pbf"
            with shard.open('wb') as file:
                file.write(header)
                while payload is not None and file.tell() < threshold:
                    file.write(payload)
                    payload = blob()
            outputs.append(shard)
    return outputs


def run(command):
    print('+', ' '.join(str(part) for part in command), flush=True)
    subprocess.run([str(part) for part in command], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--osm', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--padus', type=Path)
    parser.add_argument('--tippecanoe', type=Path, default='tippecanoe')
    parser.add_argument('--pmtiles', type=Path, default='pmtiles')
    parser.add_argument('--min-zoom', type=int, default=6)
    parser.add_argument('--max-zoom', type=int, default=15)
    parser.add_argument('--workers', type=int, default=max(1, (os.cpu_count() or 4) - 1))
    parser.add_argument('--cartography-preview', action='store_true')
    parser.add_argument('--federal-cache', type=Path)
    args = parser.parse_args()

    if args.cartography_preview:
        if not args.federal_cache or not args.federal_cache.is_dir():
            parser.error('--cartography-preview requires --federal-cache with cached place/water GeoJSON')

    output = args.output.resolve()
    work = output / 'work'
    work.mkdir(parents=True, exist_ok=True)

    print(f'Extracting OSM nodes and ways with {args.workers} workers', flush=True)
    with tempfile.TemporaryDirectory(prefix='trailmap-pmtiles-') as temporary:
        shard_dir = Path(temporary) / 'shards'
        shard_dir.mkdir(parents=True, exist_ok=True)
        shards = pbf_shards(args.osm, shard_dir, args.workers)
        print(f'{len(shards)} PBF shards', flush=True)
        coordinates, places = {}, []
        with ProcessPoolExecutor(max_workers=args.workers) as pool:
            for points, labels in pool.map(node_worker, [(shard, BUFFER, args.cartography_preview) for shard in shards]):
                coordinates.update(points)
                places.extend(labels)
        print(f'{len(coordinates):,} nodes, {len(places):,} places', flush=True)
        with (work / 'place.geojson').open('w') as handle:
            for feature in places:
                write_feature(handle, feature)

        way_dirs = [work / f'ways-{index:02d}' for index in range(len(shards))]
        counts = {'transportation': 0, 'water': 0, 'landcover': 0, 'place': 0}
        with ProcessPoolExecutor(max_workers=args.workers) as pool:
            for shard_counts in pool.map(way_worker, [(shard, coordinates, outdir, args.cartography_preview)
                                                       for shard, outdir in zip(shards, way_dirs)]):
                for key, value in shard_counts.items():
                    counts[key] += value
        print('OSM way counts:', counts, flush=True)
        for layer in ('transportation', 'water', 'landcover'):
            with (work / f'{layer}.geojson').open('w') as merged:
                for directory in way_dirs:
                    part = directory / f'{layer}.geojson'
                    if part.is_file():
                        merged.write(part.read_text())
        # Named amenity buildings are parsed with ways, then merged into the
        # same compact point layer as named POI nodes.
        with (work / 'place.geojson').open('a') as places_output:
            for directory in way_dirs:
                part = directory / 'place.geojson'
                if part.is_file():
                    places_output.write(part.read_text())
        if args.cartography_preview:
            merge_cached_federal(work, args.federal_cache)
            dedupe_preview_summits(work / 'place.geojson')
        else:
            add_authoritative_labels(work, BOUNDS)

    padus = args.padus
    if padus is None and args.cartography_preview:
        cached_padus = args.federal_cache.parent / 'padus.geojson'
        if cached_padus.is_file():
            padus = cached_padus
    padus = padus or (output / 'padus.geojson')
    if args.cartography_preview and not padus.is_file():
        raise FileNotFoundError('Cartography preview requires cached PAD-US GeoJSON; live fetching is disabled')
    if not padus.is_file():
        print('Fetching PAD-US boundaries', flush=True)
        count = fetch_padus(padus, BOUNDS)
        print(f'{count} PAD-US features', flush=True)
    else:
        document = json.loads(padus.read_text())
        print(f'{len(document.get("features", []))} PAD-US features from {padus}', flush=True)

    rank_water_for_zoom(work / 'water.geojson', args.cartography_preview)
    west, south, east, north = BOUNDS
    mbtiles = output / 'base.mbtiles'
    tippecanoe = [
        args.tippecanoe,
        '-o', mbtiles,
        '--force',
        '--name=Tahoe / Desolation',
        '--description=TrailMap Tahoe vector basemap from OpenStreetMap and PAD-US',
        '--attribution=Map data © OpenStreetMap contributors · Boundaries © USGS PAD-US' + (' · Federal names/water © USGS GNIS/NHD' if args.cartography_preview else ''),
        '--minimum-zoom', args.min_zoom,
        '--maximum-zoom', args.max_zoom,
        f'--clip-bounding-box={west},{south},{east},{north}',
        '--detect-shared-borders',
        '--drop-densest-as-needed',
        '--extend-zooms-if-still-dropping',
        '--maximum-tile-bytes=500000',
        f'--named-layer=transportation:{work / "transportation.geojson"}',
        f'--named-layer=water:{work / "water.geojson"}',
        f'--named-layer=landcover:{work / "landcover.geojson"}',
        f'--named-layer=boundary:{padus}',
        f'--named-layer=place:{work / "place.geojson"}',
    ]
    if args.cartography_preview:
        tippecanoe.append(f'--named-layer=water_label:{work / "water_label.geojson"}')
    run(tippecanoe)

    archive = output / 'base.pmtiles'
    archive.unlink(missing_ok=True)
    run([args.pmtiles, 'convert', mbtiles, archive])
    print(f'Wrote {archive} ({archive.stat().st_size:,} bytes)', flush=True)


if __name__ == '__main__':
    sys.exit(main())
