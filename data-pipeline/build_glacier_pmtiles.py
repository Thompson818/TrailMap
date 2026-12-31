#!/usr/bin/env python3
"""Build a Glacier National Park vector basemap as a PMTiles archive.

This is a reference implementation of the recommended scaling pattern:
  * Fetch only the region's features from Overpass API (no whole-state PBF parse).
  * Tile per layer into a single MBTiles (tippecanoe or native Python fallback).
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
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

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
    if tags.get('natural') == 'peak': return 'peak'
    if tags.get('highway') == 'trailhead': return 'trailhead'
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


def write_feature(handle, feature: dict) -> None:
    props = feature['properties']
    if feature['geometry']['type'] == 'Point' and props.get('name'):
        place = props.get('place')
        if place in ('city', 'region', 'state', 'country', 'town', 'village'):
            feature.setdefault('tippecanoe', {}).setdefault('minzoom', 8 if place == 'village' else 7)
    handle.write(json.dumps(feature, separators=(',', ':'), sort_keys=True) + '\n')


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
        # Relations are only meaningful to this builder as landcover
        # multipolygons. Keep historical way/node behavior unchanged for the
        # transportation, water, and place extracts.
        if element.get('type') == 'relation' and group_stats is None:
            continue
        geometry = element.get('geometry')
        if not geometry and element.get('type') == 'way':
            continue
        tags = element.get('tags', {}) or {}
        props = dict(tags)
        props['osm_id'] = element.get('id')
        props['osm_type'] = element.get('type')
        if label == 'place':
            classification = poi_class(tags)
            if classification:
                props['poi_class'] = classification
                props.setdefault('kind', classification)
        if element.get('type') == 'relation':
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
            center = element.get('center')
            if label == 'place' and poi_class(tags) and center:
                geom = {'type': 'Point', 'coordinates': [round(center['lon'], 6), round(center['lat'], 6)]}
                feature = {'type': 'Feature', 'properties': props, 'geometry': geom}
                if tags.get('name'): props['label'] = '1'
                write_feature(handle, feature); count += 1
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


def build_transportation(south, west, north, east, out_path: Path) -> int:
    highways = '|'.join(TRANSPORT_HIGHWAYS)
    query = (
        f'[out:json][timeout:90];'
        f'way["highway"~"^({highways})$"]({south},{west},{north},{east});'
        f'out tags geom;'
    )
    return fetch_layer(query, out_path, 'transportation')


def build_water(south, west, north, east, out_path: Path) -> int:
    total = 0
    waterways = '|'.join(WATER_WAYS)
    total += append_layer(
        f'[out:json][timeout:120];way["waterway"~"^({waterways})$"]({south},{west},{north},{east});'
        f'out tags geom;',
        out_path,
        'waterways',
        timeout=150,
    )
    # Named water areas only (keeps Glacier's many lakes but bounds the payload).
    total += append_layer(
        f'[out:json][timeout:120];way["natural"="water"]["name"]({south},{west},{north},{east});'
        f'out tags geom;',
        out_path,
        'water-areas',
        timeout=180,
    )
    print(f'water: {total:,} features -> {out_path.name}', flush=True)
    return total


def build_landcover(south, west, north, east, out_path: Path) -> int:
    total = 0
    stats = _empty_landcover_stats()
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
            f'[out:json][timeout:180];(way{tag_filter}({south},{west},{north},{east});'
            f'rel{tag_filter}({south},{west},{north},{east}););out geom;',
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


def build_place(south, west, north, east, out_path: Path) -> int:
    natural = '|'.join(('peak', 'saddle', 'spring', 'water'))
    tourism = '|'.join(('camp_site', 'viewpoint'))
    place = '|'.join(('country', 'state', 'region', 'city', 'town', 'village', 'hamlet', 'locality', 'neighbourhood'))
    bounds = f'({south},{west},{north},{east})'
    services = 'camp_site|chalet|guest_house|hostel|hotel|alpine_hut|wilderness_hut|viewpoint|information'
    amenities = 'shelter|toilets|drinking_water|parking|ranger_station'
    buildings = 'chalet|chateau|hotel|hostel|guest_house|shelter|hut'
    query = (
        f'[out:json][timeout:120];('
        f'node["natural"~"^({natural})$"]{bounds};'
        f'node["highway"="trailhead"]{bounds};'
        f'node["place"~"^({place})$"]{bounds};'
        f'node["tourism"~"^(camp_site|viewpoint)$"]{bounds};'
        f'node["amenity"~"^({amenities})$"]{bounds};'
        f'node["information"~"^(visitor_centre|visitor_center)$"]{bounds};'
        f'node["shop"="outdoor"]{bounds};'
        f'nwr["name"]["tourism"~"^({services})$"]{bounds};'
        f'nwr["name"]["amenity"~"^({amenities})$"]{bounds};'
        f'nwr["name"]["information"~"^(visitor_centre|visitor_center)$"]{bounds};'
        f'nwr["name"]["shop"="outdoor"]{bounds};'
        f'nwr["name"]["building"~"^({buildings})$"]{bounds};'
        f');out center geom tags;'
    )
    return fetch_layer(query, out_path, 'place')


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
    from python_vector_tiles import (add_vector_tiler_argument, build_vector_mbtiles,
                                     resolve_pmtiles, select_vector_tiler)

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--region-id', required=True, help='region identifier, e.g. glacier-national-park')
    parser.add_argument('--name', required=True, help='display name, e.g. "Glacier National Park"')
    parser.add_argument('--bounds', type=parse_bounds, required=True,
                        help='west,south,east,north (degrees)')
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--tippecanoe', type=Path, default='tippecanoe')
    add_vector_tiler_argument(parser)
    parser.add_argument('--pmtiles', type=Path, default='pmtiles',
                        help='PMTiles CLI executable (uses its `convert` subcommand)')
    parser.add_argument('--min-zoom', type=int, default=6)
    parser.add_argument('--max-zoom', type=int, default=15)
    parser.add_argument('--skip-fetch', action='store_true',
                        help='reuse existing work/*.geojsonl files')
    args = parser.parse_args()
    tiler = select_vector_tiler(args.vector_tiler, args.tippecanoe)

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

    if not args.skip_fetch:
        print(f'Fetching {args.name} ({west},{south},{east},{north}) from Overpass', flush=True)
        for name, builder in (
            ('transportation', build_transportation),
            ('water', build_water),
            ('landcover', build_landcover),
            ('place', build_place),
        ):
            builder(south, west, north, east, layer_files[name])
            time.sleep(INTERLAYER_DELAY)

    for name, path in layer_files.items():
        if not path.is_file() or path.stat().st_size == 0:
            parser.error(f'missing or empty {name} layer: {path}')

    mbtiles = output / f'{args.region_id}-base.mbtiles'
    archive = output / f'{args.region_id}-base.pmtiles'

    description = f'TrailMap {args.name} vector basemap from OpenStreetMap (Overpass)'
    attribution = 'Map data © OpenStreetMap contributors'
    if tiler == 'python':
        build_vector_mbtiles(layer_files, mbtiles, args.bounds, args.min_zoom, args.max_zoom,
                             name=args.name, description=description, attribution=attribution)
    else:
        run([
            args.tippecanoe,
            '-o', str(mbtiles),
            '--force',
            f'--name={args.name}',
            f'--description={description}',
            f'--attribution={attribution}',
            '--minimum-zoom', str(args.min_zoom),
            '--maximum-zoom', str(args.max_zoom),
            f'--clip-bounding-box={west},{south},{east},{north}',
            '--detect-shared-borders',
            '--drop-densest-as-needed',
            '--extend-zooms-if-still-dropping',
            '--maximum-tile-bytes=500000',
            *(f'--named-layer={layer}:{path}' for layer, path in layer_files.items()),
        ])

    archive.unlink(missing_ok=True)
    run([resolve_pmtiles(args.pmtiles), 'convert', str(mbtiles), str(archive)])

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
