#!/usr/bin/env python3
"""Build a Glacier National Park vector basemap as a PMTiles archive.

This is a reference implementation of the recommended scaling pattern:
  * Fetch only the region's features from Overpass API (no whole-state PBF parse).
  * Tile per layer with tippecanoe into a single MBTiles.
  * Convert MBTiles -> PMTiles so MapLibre (web + iOS) reads it via pmtiles://.

Reusable for any region: pass --bounds and --region-id. Layer names match the
TrailMap style schema (transportation, water, landcover, boundary, place) so
the existing iOS/web styles render unchanged, including trail names which flow
through the existing `transportation-labels` symbol layer.

Outputs:
  <out>/<regionId>-base.pmtiles
  <out>/<regionId>-catalog.json   (region entry for the catalog/registry)
  <out>/work/*.geojsonl            (per-layer sources, retained for auditing)

Trail names: OSM `name` tags on transportation ways become a `label` property
and are rendered by the already-present `transportation-labels` layer, so no
style or tile change is required to show trail names.
"""
from __future__ import annotations

import argparse
import json
import math
import os
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

from mbtiles_spatial_filter import prune_tiles_outside_bounds

OVERPASS_URLS = [
    'https://overpass-api.de/api/interpreter',
    # VK Maps operates a public global Overpass mirror listed on the OSM wiki.
    # It is a fallback for one-off regional builds when the main instance or
    # private.coffee/kumi is unhealthy; the query set and output schema are the same.
    'https://maps.vk.com/osm/tools/overpass/api/interpreter',
    'https://overpass.kumi.systems/api/interpreter',
    'https://overpass.private.coffee/api/interpreter',
]
USER_AGENT = 'TrailMap/1.0 (glacier-map-build; contact@example.com)'
DEFAULT_TIMEOUT = 200
INTERLAYER_DELAY = 6

# ---- Layer definitions (tag filters -> output source-layer name) -----------
# transportation carries both roads and trails. Named ways get `label='1'`
# so the existing transportation-labels layer draws trail/road names.
TRANSPORT_HIGHWAYS = (
    'path', 'footway', 'track', 'bridleway', 'steps', 'pedestrian', 'cycleway',
    'living_street', 'service', 'residential', 'unclassified', 'tertiary',
    'secondary', 'primary', 'primary_link', 'trunk', 'trunk_link', 'motorway', 'motorway_link', 'road',
)
WATER_WAYS = ('river', 'stream', 'canal', 'ditch')
LANDCOVER_NATURAL = (
    'wood', 'scrub', 'glacier', 'bare_rock', 'cliff', 'wetland', 'beach',
    'sand', 'grassland', 'heath', 'moor', 'scree', 'talus',
)
LANDCOVER_LANDUSE = (
    'forest', 'meadow', 'grass', 'recreation_ground', 'cemetery',
    'village_green', 'orchard', 'vineyard', 'farmland', 'quarry', 'rock',
    'wetland',
)
PLACE_KINDS = (
    'peak', 'saddle', 'spring', 'water', 'trailhead', 'camp_site', 'viewpoint',
    'hamlet', 'village', 'town', 'locality', 'neighbourhood', 'toilets',
)
POI_TOURISM = {
    'camp_site': 'campsite', 'chalet': 'lodge', 'guest_house': 'lodge',
    'hostel': 'lodge', 'hotel': 'lodge', 'alpine_hut': 'lodge',
    'wilderness_hut': 'lodge', 'viewpoint': 'viewpoint',
}
POI_AMENITY = {
    'shelter': 'shelter', 'toilets': 'toilets', 'drinking_water': 'drinking_water',
    'parking': 'parking', 'ranger_station': 'ranger_station',
}


def poi_class(tags: dict) -> str | None:
    """Stable, cross-platform POI class. Raw OSM tags stay in the feature."""
    if tags.get('natural') in ('peak', 'volcano'): return 'peak'
    if tags.get('highway') == 'trailhead': return 'trailhead'
    if tags.get('boundary') == 'national_park': return 'national_park'
    if tags.get('boundary') == 'protected_area' or tags.get('leisure') == 'nature_reserve':
        wilderness = (
            tags.get('protected_area') == 'wilderness_preserve'
            or tags.get('protection_title') == 'Wilderness Area'
            or tags.get('protect_class') in ('1a', '1b')
        )
        return 'wilderness' if wilderness else 'place'
    if tags.get('tourism') in POI_TOURISM: return POI_TOURISM[tags['tourism']]
    if tags.get('amenity') in POI_AMENITY: return POI_AMENITY[tags['amenity']]
    if tags.get('information') in ('visitor_centre', 'visitor_center') or tags.get('tourism') == 'information':
        return 'visitor_center'
    if tags.get('shop') == 'outdoor': return 'outdoor_shop'
    if tags.get('office') == 'forestry': return 'ranger_station'
    if tags.get('building') in ('chalet', 'chateau', 'hotel', 'hostel', 'guest_house'):
        return 'lodge'
    if tags.get('building') in ('shelter', 'hut'): return 'shelter'
    if tags.get('natural') == 'viewpoint': return 'viewpoint'
    return None


def overpass_query(query: str, timeout: int = DEFAULT_TIMEOUT, tries: int = 5) -> dict:
    """Run an Overpass API query, trying multiple endpoints and retrying with backoff."""
    data = urllib.parse.urlencode({'data': query}).encode()
    last_error = None
    for attempt in range(tries):
        for url in OVERPASS_URLS:
            try:
                req = urllib.request.Request(
                    url,
                    data=data,
                    headers={
                        'User-Agent': USER_AGENT,
                        'Content-Type': 'application/x-www-form-urlencoded',
                        'Accept': 'application/json',
                    },
                    method='POST',
                )
                with urllib.request.urlopen(req, timeout=timeout) as response:
                    body = response.read()
                document = json.loads(body)
                if not isinstance(document.get('elements'), list) or document.get('remark'):
                    raise RuntimeError(
                        f'Overpass response may be incomplete: {document.get("remark", "missing element list")}'
                    )
                return document
            except (urllib.error.URLError, OSError, json.JSONDecodeError, RuntimeError) as exc:
                last_error = exc
        if attempt < tries - 1:
            backoff = min(30, 5 * (attempt + 1))
            print(f'  retrying in {backoff}s...', flush=True)
            time.sleep(backoff)
    raise RuntimeError(f'Overpass query failed after {tries} tries: {last_error}')


def annotate_feature(feature: dict) -> None:
    props = feature['properties']
    if feature['geometry']['type'] == 'Point' and props.get('name'):
        place = props.get('place')
        place_minzoom = {
            'country': 4, 'state': 5, 'region': 5, 'city': 6,
            'town': 8, 'village': 10, 'hamlet': 11, 'locality': 12,
            'neighbourhood': 12,
        }.get(place)
        if place_minzoom is not None:
            feature.setdefault('tippecanoe', {}).setdefault('minzoom', place_minzoom)
    # Hiking maps need city access context, not a complete urban street atlas.
    # Keep routing geometry intact in the staged extract, but defer dense local
    # visual roads in the vector tiles. Major/minor connectors and trails are
    # deliberately unaffected.
    road_minzoom = {
        'service': 15,
        'residential': 14,
        'unclassified': 14,
        'living_street': 14,
        'road': 14,
    }.get(props.get('highway'))
    if road_minzoom is not None:
        feature.setdefault('tippecanoe', {}).setdefault('minzoom', road_minzoom)


def write_feature(handle, feature: dict) -> None:
    annotate_feature(feature)
    handle.write(json.dumps(feature, separators=(',', ':'), sort_keys=True) + '\n')


def representative_point_coordinates(geometry: dict) -> list[float] | None:
    try:
        from shapely.geometry import shape
        point = shape(geometry).representative_point()
    except Exception:
        return None
    if point.is_empty:
        return None
    return [round(point.x, 6), round(point.y, 6)]


# ---- OSM multipolygon assembly ---------------------------------------------
# Overpass `rel ... out geom` returns member-way coordinates, but not a ready
# polygon. Glacier's forest and rock/ice landcover make substantial use of
# multipolygons; treating only tagged ways drops most vegetation. The helpers
# below join member ways into rings and emit GeoJSON Polygon/MultiPolygon
# features without adding a heavyweight GIS dependency to this focused build.

def _member_coords(geometry: list[dict]) -> list[tuple[float, float]]:
    coords = [(round(p['lon'], 6), round(p['lat'], 6)) for p in geometry]
    deduped = []
    for coord in coords:
        if not deduped or coord != deduped[-1]:
            deduped.append(coord)
    return deduped


def _assemble_rings(segments: list[list[tuple[float, float]]]) -> tuple[list[list[tuple[float, float]]], list[list[tuple[float, float]]]]:
    """Join endpoint-connected OSM member ways into closed rings.

    Returns (closed rings, open fragments). Members in a multipolygon share
    endpoint nodes, so exact coordinate equality is appropriate after the same
    six-decimal rounding used for way output. The scan is deliberately small
    and deterministic; Glacier relations have tens, not thousands, of members.
    """
    unused = [segment[:] for segment in segments if len(segment) >= 2]
    rings = []
    fragments = []
    while unused:
        chain = unused.pop(0)
        changed = True
        while chain[0] != chain[-1] and changed:
            changed = False
            for index, segment in enumerate(unused):
                if chain[-1] == segment[0]:
                    chain.extend(segment[1:])
                elif chain[-1] == segment[-1]:
                    chain.extend(segment[::-1][1:])
                elif chain[0] == segment[-1]:
                    chain = segment[:-1] + chain
                elif chain[0] == segment[0]:
                    chain = segment[::-1][:-1] + chain
                else:
                    continue
                unused.pop(index)
                changed = True
                break
        if chain[0] == chain[-1] and len(chain) >= 4:
            rings.append(chain)
        else:
            fragments.append(chain)
    return rings, fragments


def _signed_ring_area(ring: list[tuple[float, float]]) -> float:
    area = 0.0
    for (x1, y1), (x2, y2) in zip(ring, ring[1:]):
        area += x1 * y2 - x2 * y1
    return area / 2.0


def _orient_ring(ring: list[tuple[float, float]], counterclockwise: bool) -> list[list[float]]:
    if (_signed_ring_area(ring) >= 0) != counterclockwise:
        ring = ring[::-1]
    return [[x, y] for x, y in ring]


def _point_in_ring(point: tuple[float, float], ring: list[tuple[float, float]]) -> bool:
    x, y = point
    inside = False
    for (x1, y1), (x2, y2) in zip(ring, ring[1:]):
        if (y1 > y) != (y2 > y):
            crossing_x = (x2 - x1) * (y - y1) / (y2 - y1) + x1
            if x < crossing_x:
                inside = not inside
    return inside


def _relation_multipolygon(element: dict) -> tuple[dict | None, dict]:
    """Assemble an Overpass relation's member geometry into GeoJSON.

    Empty member roles are treated as outer, as in conventional multipolygon
    data. Inner rings are assigned to the smallest outer ring containing their
    first vertex. Open fragments and non-way members are counted for the audit
    report rather than silently changing topology.
    """
    outer_segments = []
    inner_segments = []
    ignored_members = 0
    geometryless_members = 0
    for member in element.get('members', []) or []:
        if member.get('type') != 'way':
            ignored_members += 1
            continue
        geometry = member.get('geometry')
        if not geometry:
            geometryless_members += 1
            continue
        coords = _member_coords(geometry)
        if len(coords) < 2:
            geometryless_members += 1
            continue
        role = member.get('role') or 'outer'
        if role == 'outer':
            outer_segments.append(coords)
        elif role == 'inner':
            inner_segments.append(coords)
        else:
            ignored_members += 1

    outer_rings, outer_fragments = _assemble_rings(outer_segments)
    inner_rings, inner_fragments = _assemble_rings(inner_segments)
    info = {
        'members': len(element.get('members', []) or []),
        'outerRings': len(outer_rings),
        'innerRings': len(inner_rings),
        'outerFragments': len(outer_fragments),
        'innerFragments': len(inner_fragments),
        'ignoredMembers': ignored_members,
        'geometrylessMembers': geometryless_members,
    }
    if not outer_rings:
        return None, info

    # Largest-first makes the no-container fallback deterministic. For nested
    # containment, the smallest containing outer is the correct hole owner.
    order = sorted(range(len(outer_rings)), key=lambda i: abs(_signed_ring_area(outer_rings[i])), reverse=True)
    holes = [[] for _ in outer_rings]
    unassigned_holes = 0
    for ring in inner_rings:
        probe = ring[0]
        candidates = [i for i in order if _point_in_ring(probe, outer_rings[i])]
        if candidates:
            owner = min(candidates, key=lambda i: abs(_signed_ring_area(outer_rings[i])))
        else:
            owner = order[0]
            unassigned_holes += 1
        holes[owner].append(ring)
    info['unassignedHoles'] = unassigned_holes

    polygons = []
    for index in order:
        polygon = [_orient_ring(outer_rings[index], True)]
        polygon.extend(_orient_ring(ring, False) for ring in holes[index])
        polygons.append(polygon)
    if len(polygons) == 1:
        geometry = {'type': 'Polygon', 'coordinates': polygons[0]}
    else:
        geometry = {'type': 'MultiPolygon', 'coordinates': polygons}
    info['polygons'] = len(polygons)
    return geometry, info


def _empty_landcover_stats() -> dict:
    return {
        'ways': 0,
        'relations': 0,
        'writtenWays': 0,
        'writtenRelations': 0,
        'skippedRelations': 0,
        'outerRings': 0,
        'innerRings': 0,
        'outerFragments': 0,
        'innerFragments': 0,
        'unassignedHoles': 0,
        'relationDetails': [],
        'groups': {},
    }


def _record_landcover_group(stats: dict | None, label: str) -> dict | None:
    if stats is None or not (label.startswith('natural-') or label.startswith('landuse-')):
        return None
    return stats['groups'].setdefault(label, {'ways': 0, 'relations': 0, 'writtenWays': 0, 'writtenRelations': 0})


def _fetch_and_write(query: str, handle, label: str, timeout: int, stats: dict | None = None) -> int:
    document = overpass_query(query, timeout=timeout)
    count = 0
    group_stats = _record_landcover_group(stats, label)
    for element in document.get('elements', []):
        if element.get('type') not in ('way', 'node', 'relation'):
            continue
        # Relations are landcover multipolygons, except named protected areas in
        # the place extract, which become a single center-point label.
        if element.get('type') == 'relation' and group_stats is None and not label.startswith('place'):
            continue
        geometry = element.get('geometry')
        if (not geometry and element.get('type') == 'way'
                and not (label.startswith('place') and element.get('center'))):
            continue
        tags = element.get('tags', {}) or {}
        props = dict(tags)
        props['osm_id'] = element.get('id')
        props['osm_type'] = element.get('type')
        if label.startswith('place'):
            classification = poi_class(tags)
            if classification:
                props['poi_class'] = classification
                props.setdefault('kind', classification)
        if element.get('type') == 'relation':
            if label.startswith('place'):
                if poi_class(tags):
                    center = element.get('center')
                    coordinates = ([round(center['lon'], 6), round(center['lat'], 6)] if center else None)
                    if coordinates is None:
                        relation_geom, _ = _relation_multipolygon(element)
                        coordinates = representative_point_coordinates(relation_geom) if relation_geom else None
                    if coordinates:
                        geom = {'type': 'Point', 'coordinates': coordinates}
                        feature = {'type': 'Feature', 'properties': props, 'geometry': geom}
                        if tags.get('name'): props['label'] = '1'
                        write_feature(handle, feature)
                        count += 1
                continue
            geom, relation_info = _relation_multipolygon(element)
            if group_stats is not None:
                group_stats['relations'] += 1
                stats['relations'] += 1
                for key in ('outerRings', 'innerRings', 'outerFragments', 'innerFragments', 'unassignedHoles'):
                    stats[key] += relation_info.get(key, 0)
                detail = {'id': element.get('id'), 'group': label, **relation_info}
                stats['relationDetails'].append(detail)
            if geom is None:
                if group_stats is not None:
                    stats['skippedRelations'] += 1
                continue
        elif element.get('type') == 'way':
            # Place features use a single center point for small vector tiles;
            # preserve source tags and IDs for names, classes, and attribution.
            if label.startswith('place') and poi_class(tags):
                center = element.get('center')
                coordinates = [round(center['lon'], 6), round(center['lat'], 6)] if center else None
                if coordinates is None:
                    if not geometry:
                        continue
                    coords = [[round(p['lon'], 6), round(p['lat'], 6)] for p in geometry]
                    if len(coords) < 2:
                        continue
                    source_geom = ({'type': 'Polygon', 'coordinates': [coords]}
                                   if coords[0] == coords[-1] and len(coords) > 2
                                   else {'type': 'LineString', 'coordinates': coords})
                    coordinates = representative_point_coordinates(source_geom)
                if not coordinates:
                    continue
                geom = {'type': 'Point', 'coordinates': coordinates}
                feature = {'type': 'Feature', 'properties': props, 'geometry': geom}
                if tags.get('name'): props['label'] = '1'
                write_feature(handle, feature); count += 1
                continue
            if not geometry:
                continue
            coords = [[round(p['lon'], 6), round(p['lat'], 6)] for p in geometry]
            if len(coords) < 2:
                continue
            if coords[0] == coords[-1] and len(coords) > 2:
                geom = {'type': 'Polygon', 'coordinates': [coords]}
            else:
                geom = {'type': 'LineString', 'coordinates': coords}
            if group_stats is not None:
                group_stats['ways'] += 1
                stats['ways'] += 1
        else:
            lon = element.get('lon')
            lat = element.get('lat')
            if lon is None or lat is None:
                continue
            geom = {
                'type': 'Point',
                'coordinates': [round(lon, 6), round(lat, 6)],
            }
        feature = {'type': 'Feature', 'properties': props, 'geometry': geom}
        if tags.get('name'):
            props['label'] = '1'
        write_feature(handle, feature)
        count += 1
        if group_stats is not None:
            if element.get('type') == 'relation':
                group_stats['writtenRelations'] += 1
                stats['writtenRelations'] += 1
            elif element.get('type') == 'way':
                group_stats['writtenWays'] += 1
                stats['writtenWays'] += 1
    print(f'  {label}: {count:,} features', flush=True)
    return count


def fetch_layer(query: str, out_path: Path, label: str, timeout: int = DEFAULT_TIMEOUT, stats: dict | None = None) -> int:
    with out_path.open('w') as handle:
        return _fetch_and_write(query, handle, label, timeout, stats=stats)


def append_layer(query: str, out_path: Path, label: str, timeout: int = DEFAULT_TIMEOUT, stats: dict | None = None) -> int:
    with out_path.open('a') as handle:
        return _fetch_and_write(query, handle, label, timeout, stats=stats)



def resolve_repo_path(path: Path) -> Path:
    if path.is_absolute() or path.exists():
        return path
    repo_relative = Path(__file__).resolve().parents[1] / path
    return repo_relative if repo_relative.exists() else path


def load_footprint(plan_path: Path):
    from shapely import make_valid
    from shapely.geometry import shape

    plan = json.loads(plan_path.read_text())
    footprint = shape(plan['footprint'])
    if not footprint.is_valid:
        footprint = make_valid(footprint)
    if footprint.is_empty:
        raise ValueError(f'empty footprint in {plan_path}')
    return footprint


def spatial_selector(south, west, north, east, poly_filter: str | None = None) -> str:
    return poly_filter or f'({south},{west},{north},{east})'


def _flatten_geometry(geometry, target_type: str) -> list:
    multi_type = {'Point': 'MultiPoint', 'LineString': 'MultiLineString', 'Polygon': 'MultiPolygon'}[target_type]
    if geometry.geom_type == target_type:
        return [geometry]
    if geometry.geom_type == multi_type:
        return list(geometry.geoms)
    if geometry.geom_type == 'GeometryCollection':
        parts = []
        for member in geometry.geoms:
            parts.extend(_flatten_geometry(member, target_type))
        return parts
    return []


def clip_feature_geometry(geometry, footprint):
    from shapely import make_valid
    from shapely.errors import GEOSException
    from shapely.geometry import MultiLineString, MultiPoint, MultiPolygon

    family = {
        'Point': 'Point', 'MultiPoint': 'Point',
        'LineString': 'LineString', 'MultiLineString': 'LineString',
        'Polygon': 'Polygon', 'MultiPolygon': 'Polygon',
    }.get(geometry.geom_type)
    if family is None:
        return None
    fb = footprint.bounds
    gb = geometry.bounds
    if gb[2] < fb[0] or gb[0] > fb[2] or gb[3] < fb[1] or gb[1] > fb[3]:
        return None
    if not geometry.is_valid:
        geometry = make_valid(geometry)
    try:
        clipped = geometry if footprint.covers(geometry) else geometry.intersection(footprint)
    except GEOSException:
        clipped = make_valid(geometry).intersection(footprint)
    if clipped.is_empty:
        return None
    parts = [part for part in _flatten_geometry(clipped, family) if not part.is_empty]
    if not parts:
        return None
    if len(parts) == 1:
        return parts[0]
    if family == 'Point':
        return MultiPoint(parts)
    if family == 'LineString':
        return MultiLineString(parts)
    return MultiPolygon(parts)


def clip_layer(raw_path: Path, out_path: Path, footprint, label: str) -> dict:
    from shapely.geometry import mapping, shape

    total = kept = 0
    duplicates = 0
    seen = set()
    with raw_path.open() as source, out_path.open('w') as target:
        for line in source:
            if not line.strip():
                continue
            total += 1
            feature = json.loads(line)
            props = feature.get('properties') or {}
            source_key = (props.get('osm_type'), props.get('osm_id'))
            if None not in source_key:
                if source_key in seen:
                    duplicates += 1
                    continue
                seen.add(source_key)
            clipped = clip_feature_geometry(shape(feature['geometry']), footprint)
            if clipped is None:
                continue
            if label.startswith('place') and clipped.geom_type not in ('Point', 'MultiPoint'):
                clipped = clipped.representative_point()
            feature['geometry'] = mapping(clipped)
            annotate_feature(feature)
            target.write(json.dumps(feature, separators=(',', ':'), sort_keys=True) + '\n')
            kept += 1
    stats = {'layer': label, 'inputFeatures': total, 'keptFeatures': kept, 'droppedFeatures': total - kept, 'duplicateFeatures': duplicates}
    out_path.with_name(f'{label}-clip-report.json').write_text(json.dumps(stats, indent=2, sort_keys=True) + '\n')
    print(f'{label} footprint clip: kept {kept:,}/{total:,} features ({duplicates:,} duplicates)', flush=True)
    if kept == 0:
        raise RuntimeError(f'{label} clipping removed every feature; check footprint plan')
    return stats

def build_transportation(south, west, north, east, out_path: Path, poly_filter: str | None = None) -> int:
    highways = '|'.join(TRANSPORT_HIGHWAYS)
    spatial = spatial_selector(south, west, north, east, poly_filter)
    query = (
        f'[out:json][timeout:90];'
        f'way["highway"~"^({highways})$"]{spatial};'
        f'out tags geom;'
    )
    return fetch_layer(query, out_path, 'transportation')


def build_water(south, west, north, east, out_path: Path, poly_filter: str | None = None) -> int:
    total = 0
    waterways = '|'.join(WATER_WAYS)
    spatial = spatial_selector(south, west, north, east, poly_filter)
    out_path.write_text('')
    total += append_layer(
        f'[out:json][timeout:120];way["waterway"~"^({waterways})$"]{spatial};'
        f'out tags geom;',
        out_path,
        'waterways',
        timeout=150,
    )
    # Named water areas only (keeps Glacier's many lakes but bounds the payload).
    total += append_layer(
        f'[out:json][timeout:120];way["natural"="water"]["name"]{spatial};'
        f'out tags geom;',
        out_path,
        'water-areas',
        timeout=180,
    )
    print(f'water: {total:,} features -> {out_path.name}', flush=True)
    return total


def build_landcover(south, west, north, east, out_path: Path, poly_filter: str | None = None) -> int:
    total = 0
    stats = _empty_landcover_stats()
    spatial = spatial_selector(south, west, north, east, poly_filter)
    groups = [
        ('natural-wood-scrub', '["natural"~"^(wood|scrub)$"]'),
        ('natural-glacier-rock', '["natural"~"^(glacier|bare_rock|cliff|scree|talus)$"]'),
        ('natural-wetland-other', '["natural"~"^(wetland|beach|sand|grassland|heath|moor)$"]'),
        ('landuse-forest', '["landuse"="forest"]'),
        ('landuse-other', '["landuse"~"^(meadow|grass|recreation_ground|cemetery|village_green|orchard|vineyard|farmland|quarry|rock|wetland)$"]'),
    ]
    # Append-mode layer builders historically left stale rows in place when a
    # fetch was retried. Landcover is a single logical layer composed of these
    # tag groups, so truncate it once before the first group.
    out_path.write_text('')
    for label, tag_filter in groups:
        total += append_layer(
            f'[out:json][timeout:180];(way{tag_filter}{spatial};'
            f'rel{tag_filter}{spatial};);out geom;',
            out_path,
            label,
            timeout=220,
            stats=stats,
        )
    stats['featureCount'] = total
    stats['generatedAt'] = time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())
    stats['included'] = {
        'natural': list(LANDCOVER_NATURAL),
        'landuse': list(LANDCOVER_LANDUSE),
        'geometry': 'closed tagged ways plus assembled OSM multipolygon relations; open tagged ways remain LineStrings (notably linear cliffs)',
    }
    report_path = out_path.with_name('landcover-report.json')
    report_path.write_text(json.dumps(stats, indent=2, sort_keys=True) + '\n')
    print(
        f'landcover: {total:,} features -> {out_path.name} '
        f'({stats["writtenWays"]:,} ways, {stats["writtenRelations"]:,} multipolygon relations; '
        f'report {report_path.name})',
        flush=True,
    )
    return total


def build_place(south, west, north, east, out_path: Path, poly_filter: str | None = None) -> int:
    natural = '|'.join(('peak', 'volcano', 'saddle', 'spring', 'water'))
    place = '|'.join(('country', 'state', 'region', 'city', 'town', 'village', 'hamlet', 'locality', 'neighbourhood'))
    bounds = spatial_selector(south, west, north, east, poly_filter)
    services = 'camp_site|chalet|guest_house|hostel|hotel|alpine_hut|wilderness_hut|viewpoint|information'
    amenities = 'shelter|toilets|drinking_water|parking|ranger_station'
    buildings = 'chalet|chateau|hotel|hostel|guest_house|shelter|hut'

    def query(clauses):
        return f'[out:json][timeout:120];({"".join(clauses)});out center tags;'

    # Keep individual Overpass unions small. Each bbox selector carries a fixed
    # scan cost; one 12-clause union can exceed the public-server timeout in
    # urban-adjacent envelopes even when the final payload is modest.
    groups = [
        ('place-core', [
            f'node["natural"~"^({natural})$"]{bounds};',
            f'node["highway"="trailhead"]{bounds};',
            f'node["place"~"^({place})$"]{bounds};',
        ]),
        ('place-facilities', [
            f'node["tourism"~"^(camp_site|viewpoint)$"]{bounds};',
            f'node["amenity"~"^({amenities})$"]{bounds};',
            f'node["information"~"^(visitor_centre|visitor_center)$"]{bounds};',
            f'node["shop"="outdoor"]{bounds};',
        ]),
        ('place-named-services', [
            f'nwr["name"]["tourism"~"^({services})$"]{bounds};',
            f'nwr["name"]["information"~"^(visitor_centre|visitor_center)$"]{bounds};',
            f'nwr["name"]["shop"="outdoor"]{bounds};',
        ]),
        ('place-named-buildings', [
            f'nwr["name"]["amenity"~"^({amenities})$"]{bounds};',
            f'nwr["name"]["building"~"^({buildings})$"]{bounds};',
        ]),
        ('place-protected-areas', [
            f'nwr["name"]["boundary"~"^(national_park|protected_area)$"]{bounds};',
            f'nwr["name"]["leisure"="nature_reserve"]{bounds};',
        ]),
    ]
    total = 0
    for index, (label, clauses) in enumerate(groups):
        if index == 0:
            total += fetch_layer(query(clauses), out_path, label, timeout=150)
        else:
            total += append_layer(query(clauses), out_path, label, timeout=150)
    print(f'place: {total:,} features -> {out_path.name}', flush=True)
    return total


def run(command: list[str]) -> None:
    print('+', ' '.join(str(part) for part in command), flush=True)
    subprocess.run([str(part) for part in command], check=True)


def parse_bounds(value: str) -> tuple[float, float, float, float]:
    parts = [float(p) for p in value.split(',')]
    if len(parts) != 4:
        raise argparse.ArgumentTypeError('--bounds must be west,south,east,north')
    west, south, east, north = parts
    if not (west < east and south < north):
        raise argparse.ArgumentTypeError('invalid bounds: west<east and south<north required')
    return west, south, east, north


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--region-id', required=True, help='region identifier, e.g. glacier-national-park')
    parser.add_argument('--name', required=True, help='display name, e.g. "Glacier National Park"')
    parser.add_argument('--bounds', type=parse_bounds, required=True,
                        help='west,south,east,north (degrees)')
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--tippecanoe', type=Path, default='tippecanoe')
    parser.add_argument('--pmtiles', type=Path, default='pmtiles',
                        help='PMTiles CLI executable (uses its `convert` subcommand)')
    parser.add_argument('--min-zoom', type=int, default=6)
    parser.add_argument('--max-zoom', type=int, default=15)
    parser.add_argument('--skip-fetch', action='store_true',
                        help='reuse existing work/*.geojsonl files')
    parser.add_argument('--footprint-plan', type=Path,
                        help='footprint plan JSON; spatially limits Overpass queries and exact-clips staged extracts')
    args = parser.parse_args()

    west, south, east, north = args.bounds
    output = args.output.resolve()
    work = output / 'work'
    work.mkdir(parents=True, exist_ok=True)

    layer_files = {
        'transportation': work / 'transportation.geojsonl',
        'water': work / 'water.geojsonl',
        'landcover': work / 'landcover.geojsonl',
        'place': work / 'place.geojsonl',
    }

    footprint = None
    poly_filter = None
    fetch_files = layer_files
    if args.footprint_plan:
        plan_path = resolve_repo_path(args.footprint_plan)
        footprint = load_footprint(plan_path)
        poly_filter = None
        raw_dir = work / 'raw'
        raw_dir.mkdir(parents=True, exist_ok=True)
        fetch_files = {name: raw_dir / path.name for name, path in layer_files.items()}
        print(f'Using footprint plan {plan_path}; exact-clipping staged extracts', flush=True)

    if not args.skip_fetch:
        print(f'Fetching {args.name} ({west},{south},{east},{north}) from Overpass', flush=True)
        for name, builder in (
            ('transportation', build_transportation),
            ('water', build_water),
            ('landcover', build_landcover),
            ('place', build_place),
        ):
            builder(south, west, north, east, fetch_files[name], poly_filter)
            time.sleep(INTERLAYER_DELAY)

    if footprint is not None:
        for name, path in layer_files.items():
            raw_path = fetch_files[name]
            if not raw_path.exists() and path.exists():
                shutil.copyfile(path, raw_path)
            clip_layer(raw_path, path, footprint, name)

    for name, path in layer_files.items():
        if not path.is_file() or path.stat().st_size == 0:
            parser.error(f'missing or empty {name} layer: {path}')

    mbtiles = output / f'{args.region_id}-base.mbtiles'
    archive = output / f'{args.region_id}-base.pmtiles'

    tippecanoe = [
        args.tippecanoe,
        '-o', str(mbtiles),
        '--force',
        f'--name={args.name}',
        f'--description=TrailMap {args.name} vector basemap from OpenStreetMap (Overpass)',
        '--attribution=Map data © OpenStreetMap contributors',
        '--minimum-zoom', str(args.min_zoom),
        '--maximum-zoom', str(args.max_zoom),
        f'--clip-bounding-box={west},{south},{east},{north}',
        '--detect-shared-borders',
        '--drop-densest-as-needed',
        '--extend-zooms-if-still-dropping',
        '--maximum-tile-bytes=500000',
        f'--named-layer=transportation:{layer_files["transportation"]}',
        f'--named-layer=water:{layer_files["water"]}',
        f'--named-layer=landcover:{layer_files["landcover"]}',
        f'--named-layer=place:{layer_files["place"]}',
    ]
    run(tippecanoe)
    prune_result = prune_tiles_outside_bounds(mbtiles, args.bounds)
    if prune_result['prunedTiles']:
        print('Pruned tile containers wholly outside acquisition bounds: '
              f"{prune_result['prunedTiles']} (e.g. {', '.join(prune_result['examples'])})", flush=True)

    archive.unlink(missing_ok=True)
    run([args.pmtiles, 'convert', str(mbtiles), str(archive)])

    size = archive.stat().st_size
    digest = __import__('hashlib').sha256(archive.read_bytes()).hexdigest()
    catalog_entry = {
        'id': args.region_id,
        'name': args.name,
        'regionID': args.region_id,
        'revision': '1',
        'bounds': [west, south, east, north],
        'minZoom': args.min_zoom,
        'maxNativeZoom': args.max_zoom,
        'styleID': 'trailmap-topo-v1',
        'components': [
            {
                'role': 'baseTiles',
                'filename': f'{args.region_id}-base.pmtiles',
                'url': '',
                'downloadBytes': size,
                'installedBytes': size,
                'encoding': 'identity',
                'sha256': digest,
                'required': True,
            },
        ],
        'sources': [
            {'id': 'osm', 'date': time.strftime('%Y-%m-%d', time.gmtime()),
             'attribution': '© OpenStreetMap contributors', 'license': 'ODbL-1.0'},
        ],
    }
    (output / f'{args.region_id}-catalog.json').write_text(
        json.dumps(catalog_entry, indent=2, sort_keys=True) + '\n'
    )
    print(f'Wrote {archive} ({size:,} bytes, sha256={digest})', flush=True)
    print(f'Catalog entry -> {(output / f"{args.region_id}-catalog.json")}', flush=True)
    return 0


if __name__ == '__main__':
    sys.exit(main())
