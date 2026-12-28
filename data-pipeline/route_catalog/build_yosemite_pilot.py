#!/usr/bin/env python3
"""Generate the Yosemite route-catalog acceptance-pilot artifacts.

The builder intentionally keeps the prototype scope narrow: it tests whether
versioned route recipes plus the existing map-data inputs can generate complete,
measurable hiking itineraries quickly. Outputs are candidates for review, not a
production-approved public catalog.
"""
from __future__ import annotations

import argparse
import gzip
import json
import subprocess
import sys
import math
import time
import xml.etree.ElementTree as ET
from pathlib import Path

from osm_index import load_index
from router import TrailNetwork, NoPathError, haversine, line_length
from terrain import TerrariumSampler, profile_line, reversal_gain_loss

ROOT = Path(__file__).resolve().parents[2]
DEFAULT_OUTPUT = ROOT / 'data-pipeline/build/yosemite-route-catalog'
DEFAULT_RECIPES = ROOT / 'data-pipeline/route_catalog/yosemite-pilot-recipes.json'
DEFAULT_PBF = ROOT / 'data-pipeline/build/tahoe-dev/california.osm.pbf'
BBOX = (-119.66, 37.69, -119.27, 37.94)


def dump_json(path: Path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2, ensure_ascii=False, sort_keys=True) + '\n')


def normalized(value):
    return ' '.join((value or '').lower().replace('’', "'").split())


def way_center(way, nodes):
    points = [nodes[ref] for ref in way['refs'] if ref in nodes]
    if not points:
        return None
    middle = points[len(points) // 2]
    return [middle[0], middle[1]]


def resolve_anchor(index, spec):
    """Resolve a recipe anchor, preferring named OSM objects over coordinates."""
    nodes = index['nodes']
    name = spec.get('name')
    kind = spec.get('kind')
    hint = spec.get('hint') or spec.get('coordinates')
    matches = []
    if name:
        wanted = normalized(name)
        for poi in index['pois']:
            object_name = normalized(poi['tags'].get('name'))
            if object_name == wanted or wanted in object_name:
                score = 0
                if object_name == wanted:
                    score += 10
                if kind and (poi['tags'].get('highway') == kind or poi['tags'].get('natural') == kind or
                             poi['tags'].get('tourism') == kind or poi['tags'].get('waterway') == kind):
                    score += 8
                if poi['tags'].get('highway') == 'trailhead':
                    score += 4
                distance = haversine(hint, [poi['lon'], poi['lat']]) if hint else 0.0
                matches.append({'coordinate': [poi['lon'], poi['lat']], 'score': score,
                                'distanceToHint': distance, 'source': {'type': 'node', 'id': poi['id'], 'tags': poi['tags']}})
        for way_id, way in index['ways'].items():
            object_name = normalized(way['tags'].get('name'))
            if object_name == wanted or wanted in object_name:
                center = way_center(way, nodes)
                if center is None:
                    continue
                score = 5 if object_name == wanted else 2
                if kind and way['tags'].get('natural') == kind:
                    score += 8
                distance = haversine(hint, center) if hint else 0.0
                matches.append({'coordinate': center, 'score': score, 'distanceToHint': distance,
                                'source': {'type': 'way', 'id': way_id, 'tags': way['tags']}})
    if matches:
        if hint:
            matches.sort(key=lambda item: (-item['score'], item['distanceToHint']))
        else:
            matches.sort(key=lambda item: -item['score'])
        chosen = matches[0]
        return {'id': spec['id'], 'coordinate': chosen['coordinate'], 'resolution': chosen['source'],
                'candidates': len(matches), 'explicit': False}
    if 'coordinates' in spec:
        return {'id': spec['id'], 'coordinate': list(spec['coordinates']),
                'resolution': {'type': 'explicit-coordinate'}, 'candidates': 0, 'explicit': True}
    raise ValueError(f"could not resolve anchor {spec.get('id')} / {name!r}")


def resolve_anchors(index, recipe):
    resolved = {}
    unresolved = []
    for spec in recipe.get('anchors', []):
        try:
            resolved[spec['id']] = resolve_anchor(index, spec)
        except Exception as exc:
            unresolved.append({'id': spec.get('id'), 'error': str(exc), 'spec': spec})
    return resolved, unresolved


def append_geometry(destination, addition):
    if not addition:
        return 0.0
    if not destination:
        destination.extend(addition)
        return 0.0
    gap = haversine(destination[-1], addition[0])
    if gap <= 1.0:
        destination.extend(addition[1:])
    else:
        destination.extend(addition)
    return gap


def reverse_without_duplicate(line):
    return list(reversed(line))[1:]


def generate_route(network, recipe, anchors):
    leg_results = []
    joint_gaps = []
    geometry = []
    started = time.perf_counter()
    errors = []
    for leg in recipe.get('legs', []):
        try:
            start = anchors[leg['start']]['coordinate']
            end = anchors[leg['end']]['coordinate']
            result = network.route_between(
                start, end,
                relation_id=leg.get('corridorRelation'),
                prefer_relation_id=leg.get('preferRelation'),
                snap_meters=leg.get('snapMeters', 250.0),
            )
            result['label'] = leg.get('label')
            result['startAnchor'] = leg['start']
            result['endAnchor'] = leg['end']
            result['corridorRelation'] = leg.get('corridorRelation')
            leg_results.append(result)
            joint_gaps.append({'afterLeg': leg.get('label'), 'gapMeters': append_geometry(geometry, result['coordinates'])})
        except Exception as exc:
            errors.append({'leg': leg.get('label'), 'error': str(exc)})
    if recipe.get('return') == 'reverse' and geometry:
        append_geometry(geometry, reverse_without_duplicate(geometry))
    routing_seconds = time.perf_counter() - started
    return {
        'geometry': geometry,
        'legs': leg_results,
        'jointGaps': joint_gaps,
        'errors': errors,
        'routingSeconds': routing_seconds,
    }


def esc(text):
    return (str(text).replace('&', '&amp;').replace('<', '&lt;').replace('>', '&gt;')
            .replace('"', '&quot;'))


def write_gpx(path: Path, route, sampler):
    path.parent.mkdir(parents=True, exist_ok=True)
    lines = ['<?xml version="1.0" encoding="UTF-8"?>',
             '<gpx version="1.1" creator="TrailMap route catalog pilot" xmlns="http://www.topografix.com/GPX/1/1">',
             f'  <metadata><name>{esc(route["name"])}</name></metadata>',
             '  <trk>',
             f'    <name>{esc(route["name"])}</name>',
             '    <trkseg>']
    for coordinate in route['geometry']:
        elevation = sampler.height_at(coordinate)
        ele = f'<ele>{elevation:.1f}</ele>' if elevation is not None else ''
        lines.append(f'      <trkpt lat="{coordinate[1]:.7f}" lon="{coordinate[0]:.7f}">{ele}</trkpt>')
    lines.extend(['    </trkseg>', '  </trk>', '</gpx>', ''])
    path.write_text('\n'.join(lines))


def write_geojson(path: Path, route, include_profile=False):
    properties = dict(route['catalogProperties'])
    if include_profile:
        properties['profile'] = route['profileSummary']
    feature = {
        'type': 'Feature',
        'properties': properties,
        'geometry': {'type': 'LineString', 'coordinates': route['geometry']},
    }
    dump_json(path, {'type': 'FeatureCollection', 'features': [feature]})


def write_trailmap_json(path: Path, route):
    geometry = route['geometry']
    route_id = route['id']
    payload = {
        'format': 'trailmap-route',
        'version': 1,
        'source': {
            'type': 'trailmap-route-catalog-pilot',
            'generatedBy': 'data-pipeline/route_catalog/build_yosemite_pilot.py',
            'license': 'ODbL-1.0',
            'attribution': '© OpenStreetMap contributors; elevation tiles: Mapzen/Terrarium/AWS Open Data',
            'researchUseOnly': True,
        },
        'catalogProvenance': {
            'recipe': route['recipe'],
            'metrics': route['metrics'],
            'warnings': route['warnings'],
        },
        'route': {
            'id': route_id,
            'name': route['name'],
            'segments': [{
                'id': f'{route_id}-segment-1',
                'name': route['name'],
                'color': '#CE5F32',
                'points': [
                    {'id': f'{route_id}-start', 'name': route.get('startName', 'Start'), 'order': 1, 'coordinates': geometry[0]},
                    {'id': f'{route_id}-end', 'name': route.get('endName', 'End'), 'order': 2, 'coordinates': geometry[-1]},
                ],
                'geometry': geometry,
                'elevation': {
                    'samples': [
                        {
                            'distanceMeters': sample['distanceMeters'],
                            'elevationMeters': sample['elevationMeters'],
                            'coordinates': sample['coordinates'],
                        }
                        for sample in route.get('profile', {}).get('samples', [])
                    ],
                    'gainMeters': route['metrics']['gainMeters'],
                    'lossMeters': route['metrics']['lossMeters'],
                    'distanceMeters': route['metrics']['distanceMeters'],
                },
            }],
            'pins': [],
            'provenance': {
                'packRefs': [],
                'warningCodes': [warning.get('type', 'warning') for warning in route['warnings']],
            },
        },
    }
    dump_json(path, payload)


def heights_within(profile, cutoff_meters):
    return [sample['elevationMeters'] for sample in profile['samples']
            if sample['distanceMeters'] <= cutoff_meters + 1e-6]


def nearest_height(profile, distance_meters):
    best = None
    best_delta = None
    for sample in profile['samples']:
        height = sample['elevationMeters']
        if height is None or not math.isfinite(height):
            continue
        delta = abs(sample['distanceMeters'] - distance_meters)
        if best_delta is None or delta < best_delta:
            best = height
            best_delta = delta
    return best


def gzip_size(path: Path):
    if not path.exists():
        return 0
    return len(gzip.compress(path.read_bytes(), compresslevel=9))


def compare_metrics(distance_m, gain_m, reference):
    result = {}
    if reference.get('distanceMi') is not None and distance_m is not None:
        measured = distance_m / 1609.344
        expected = reference['distanceMi']
        result['distance'] = {'measuredMi': measured, 'referenceMi': expected,
                              'differenceMi': measured - expected,
                              'ratio': measured / expected if expected else None}
    if reference.get('gainFt') is not None and gain_m is not None:
        measured = gain_m * 3.28084
        expected = reference['gainFt']
        result['gain'] = {'measuredFt': measured, 'referenceFt': expected,
                          'differenceFt': measured - expected,
                          'ratio': measured / expected if expected else None}
    return result


def gain_comparison(label, gain_m, reference):
    if gain_m is None or reference.get('gainFt') is None:
        return None
    measured = gain_m * 3.28084
    expected = reference['gainFt']
    return {'label': label, 'measuredFt': measured, 'referenceFt': expected,
            'differenceFt': measured - expected,
            'ratio': measured / expected if expected else None}


def validate_route(route, profile, generation, index):
    warnings = list(generation['errors'])
    geometry = route['geometry']
    if len(geometry) < 2:
        warnings.append({'type': 'geometry', 'message': 'route has fewer than two coordinates'})
    max_joint_gap = max((item['gapMeters'] for item in generation['jointGaps']), default=0.0)
    if max_joint_gap > 5.0:
        warnings.append({'type': 'continuity', 'message': f'leg joint gap is {max_joint_gap:.1f} m'})
    if profile['missingSamples']:
        warnings.append({'type': 'elevation-coverage', 'message': f"{profile['missingSamples']} of {profile['sampleCount']} elevation samples missing"})
    for leg_index, leg in enumerate(generation['legs']):
        for endpoint in ('startSnap', 'endSnap'):
            if leg[endpoint]['snapDistanceMeters'] > 75:
                warnings.append({'type': 'snap', 'message': f"leg {leg_index + 1} {endpoint} snapped {leg[endpoint]['snapDistanceMeters']:.1f} m"})
    distance_comparison = route.get('metrics', {}).get('referenceComparison', {}).get('distance')
    if distance_comparison and distance_comparison.get('ratio') is not None:
        ratio = distance_comparison['ratio']
        if ratio < 0.90 or ratio > 1.10:
            warnings.append({'type': 'reference-distance',
                             'message': f"measured distance is {ratio:.2f}x the published reference"})
    permit_way_ids = set()
    conditional_way_ids = set()
    for leg in generation['legs']:
        for way_id in leg.get('wayIds', []):
            tags = index.get('ways', {}).get(way_id, {}).get('tags', {})
            if tags.get('foot') == 'permit' or tags.get('access') == 'permit':
                permit_way_ids.add(way_id)
            if any(key.endswith(':conditional') for key in tags):
                conditional_way_ids.add(way_id)
    if permit_way_ids or conditional_way_ids:
        parts = []
        if permit_way_ids:
            parts.append(f"{len(permit_way_ids)} OSM ways tagged permit-required")
        if conditional_way_ids:
            parts.append(f"{len(conditional_way_ids)} ways with conditional access tags")
        warnings.append({'type': 'operational-access',
                         'message': 'route uses ' + ' and '.join(parts) +
                                    '; dated agency permit/seasonal status is required before publication'})
    return warnings


def summarize_leg(leg):
    return {
        'label': leg.get('label'),
        'startAnchor': leg.get('startAnchor'),
        'endAnchor': leg.get('endAnchor'),
        'corridorRelation': leg.get('corridorRelation'),
        'lengthMeters': leg.get('lengthMeters'),
        'wayIds': leg.get('wayIds'),
        'relationIds': leg.get('relationIds'),
        'startSnapMeters': leg['startSnap']['snapDistanceMeters'],
        'endSnapMeters': leg['endSnap']['snapDistanceMeters'],
    }


def build(recipes_path: Path, output: Path, pbf: Path, workers=8, refresh_index=False):
    overall_started = time.perf_counter()
    output.mkdir(parents=True, exist_ok=True)
    index_path = output / 'yosemite-osm-index.pkl.gz'
    index_started = time.perf_counter()
    if index_path.exists() and not refresh_index:
        index = load_index(index_path)
        index_metrics = {'cache': 'hit', 'seconds': time.perf_counter() - index_started,
                         'outputBytes': index_path.stat().st_size}
    else:
        extractor = Path(__file__).with_name('fetch_overpass_index.py')
        command = [sys.executable, str(extractor), '--output', str(index_path)]
        if refresh_index:
            command.append('--refresh')
        completed = subprocess.run(command, check=True, capture_output=True, text=True)
        index = load_index(index_path)
        index_metrics = json.loads(completed.stdout)
        index_metrics['cache'] = 'rebuilt-overpass'
        index_metrics['seconds'] = time.perf_counter() - index_started
    timings = {'index': index_metrics}

    stage = time.perf_counter()
    network = TrailNetwork(index)
    timings['networkBuildSeconds'] = time.perf_counter() - stage
    timings['networkStats'] = network.stats

    recipe_document = json.loads(recipes_path.read_text())
    anchors, unresolved_anchors = resolve_anchors(index, recipe_document)
    sampler = TerrariumSampler(output / 'terrarium', zoom=13)
    route_dir = output / 'routes'
    route_dir.mkdir(parents=True, exist_ok=True)

    catalog_routes = []
    detailed_routes = []
    review_features = []
    route_timings = []
    for recipe in recipe_document['routes']:
        route_started = time.perf_counter()
        route_base = {
            'id': recipe['id'],
            'name': recipe['name'],
            'recipe': recipe,
            'startName': recipe.get('startName', 'Start'),
            'endName': recipe.get('endName', 'End'),
        }
        generation = generate_route(network, recipe, anchors)
        route_base['geometry'] = generation['geometry']
        route_base['distanceMeters'] = line_length(generation['geometry']) if generation['geometry'] else 0.0

        terrain_started = time.perf_counter()
        prefetch = sampler.prefetch(generation['geometry']) if generation['geometry'] else {'tiles': 0, 'downloaded': 0, 'seconds': 0.0}
        terrain_prefetch_seconds = time.perf_counter() - terrain_started
        profile_started = time.perf_counter()
        profile = profile_line(generation['geometry'], sampler) if generation['geometry'] else {
            'distanceMeters': 0.0, 'gainMeters': None, 'lossMeters': None, 'sampleCount': 0,
            'missingSamples': 0, 'samples': []}
        profile_seconds = time.perf_counter() - profile_started

        outbound_distance = sum(leg.get('lengthMeters', 0.0) for leg in generation['legs'])
        is_reversed_roundtrip = recipe.get('return') == 'reverse'
        primary_distance = outbound_distance if is_reversed_roundtrip else route_base['distanceMeters']
        primary_heights = heights_within(profile, primary_distance)
        primary_gain, primary_loss = reversal_gain_loss(primary_heights)
        start_height = nearest_height(profile, 0.0)
        primary_end_height = nearest_height(profile, primary_distance)
        end_height = nearest_height(profile, profile.get('distanceMeters', 0.0))
        primary_net = (primary_end_height - start_height
                       if start_height is not None and primary_end_height is not None else None)
        endpoint_net = (end_height - start_height
                        if start_height is not None and end_height is not None else None)
        metrics = {
            'distanceMeters': route_base['distanceMeters'],
            'distanceMi': route_base['distanceMeters'] / 1609.344 if route_base['distanceMeters'] else 0.0,
            'gainMeters': profile['gainMeters'],
            'gainFt': profile['gainMeters'] * 3.28084 if profile['gainMeters'] is not None else None,
            'lossMeters': profile['lossMeters'],
            'lossFt': profile['lossMeters'] * 3.28084 if profile['lossMeters'] is not None else None,
            'elevationBasis': 'full-trip cumulative over the exact directed geometry',
            'primaryDirectionDistanceMeters': primary_distance,
            'primaryDirectionGainMeters': primary_gain,
            'primaryDirectionGainFt': primary_gain * 3.28084 if primary_gain is not None else None,
            'primaryDirectionLossMeters': primary_loss,
            'primaryDirectionLossFt': primary_loss * 3.28084 if primary_loss is not None else None,
            'primaryDirectionNetElevationMeters': primary_net,
            'primaryDirectionNetElevationFt': primary_net * 3.28084 if primary_net is not None else None,
            'endpointNetElevationMeters': endpoint_net,
            'endpointNetElevationFt': endpoint_net * 3.28084 if endpoint_net is not None else None,
            'startElevationMeters': start_height,
            'primaryEndElevationMeters': primary_end_height,
            'endElevationMeters': end_height,
            'minElevationMeters': profile.get('minElevationMeters'),
            'maxElevationMeters': profile.get('maxElevationMeters'),
            'elevationSampleCount': profile['sampleCount'],
            'missingElevationSamples': profile['missingSamples'],
        }
        reference = recipe.get('reference', {})
        reference_comparison = compare_metrics(route_base['distanceMeters'], profile['gainMeters'], reference)
        reference_comparison['gainCandidates'] = [
            value for value in (
                gain_comparison('full-trip cumulative gain', profile['gainMeters'], reference),
                gain_comparison('primary-direction cumulative gain', primary_gain, reference),
                gain_comparison('primary-direction net elevation change', primary_net, reference),
            ) if value is not None
        ]
        metrics['referenceComparison'] = reference_comparison
        route_base['metrics'] = metrics
        route_base['warnings'] = validate_route(route_base, profile, generation, index)
        route_base['profile'] = profile
        route_base['profileSummary'] = {key: value for key, value in profile.items() if key != 'samples'}
        route_base['catalogProperties'] = {
            'id': recipe['id'],
            'name': recipe['name'],
            'tripType': recipe.get('tripType'),
            'distanceMeters': metrics['distanceMeters'],
            'gainMeters': metrics['gainMeters'],
            'status': 'candidate',
            'warnings': [warning.get('type', 'warning') for warning in route_base['warnings']],
        }

        export_started = time.perf_counter()
        geojson_path = route_dir / f"{recipe['id']}.geojson"
        gpx_path = route_dir / f"{recipe['id']}.gpx"
        trailmap_path = route_dir / f"{recipe['id']}.trailmap-route.json"
        write_geojson(geojson_path, route_base)
        if generation['geometry']:
            write_gpx(gpx_path, route_base, sampler)
            write_trailmap_json(trailmap_path, route_base)
        export_seconds = time.perf_counter() - export_started

        file_sizes = {
            'geojsonBytes': geojson_path.stat().st_size if geojson_path.exists() else 0,
            'gpxBytes': gpx_path.stat().st_size if gpx_path.exists() else 0,
            'trailmapRouteJsonBytes': trailmap_path.stat().st_size if trailmap_path.exists() else 0,
            'geojsonGzipBytes': gzip_size(geojson_path),
            'gpxGzipBytes': gzip_size(gpx_path),
            'trailmapRouteJsonGzipBytes': gzip_size(trailmap_path),
        }
        file_sizes['exportTotalBytes'] = (file_sizes['geojsonBytes'] + file_sizes['gpxBytes'] +
                                          file_sizes['trailmapRouteJsonBytes'])
        file_sizes['exportTotalGzipBytes'] = (file_sizes['geojsonGzipBytes'] + file_sizes['gpxGzipBytes'] +
                                              file_sizes['trailmapRouteJsonGzipBytes'])
        elapsed = time.perf_counter() - route_started
        route_timing = {
            'id': recipe['id'],
            'routingSeconds': generation['routingSeconds'],
            'terrainPrefetchSeconds': terrain_prefetch_seconds,
            'terrainTiles': prefetch['tiles'],
            'terrainTilesDownloaded': prefetch['downloaded'],
            'profileSeconds': profile_seconds,
            'exportSeconds': export_seconds,
            'totalSeconds': elapsed,
        }
        route_timings.append(route_timing)

        catalog_entry = {
            'id': recipe['id'],
            'name': recipe['name'],
            'tripType': recipe.get('tripType'),
            'status': 'candidate-validated' if not route_base['warnings'] else 'candidate-review-required',
            'metrics': metrics,
            'reference': recipe.get('reference'),
            'files': {key: str(Path('routes') / value.name) for key, value in
                      {'geojson': geojson_path, 'gpx': gpx_path, 'trailmapRouteJson': trailmap_path}.items()},
            'fileSizes': file_sizes,
            'warnings': route_base['warnings'],
        }
        catalog_routes.append(catalog_entry)
        detailed = dict(route_base)
        detailed['legs'] = [summarize_leg(leg) for leg in generation['legs']]
        detailed['jointGaps'] = generation['jointGaps']
        detailed['profile'] = profile
        detailed['timing'] = route_timing
        detailed_routes.append(detailed)
        review_features.append({
            'type': 'Feature',
            'properties': catalog_entry['metrics'] | {
                'id': recipe['id'], 'name': recipe['name'], 'status': catalog_entry['status']},
            'geometry': {'type': 'LineString', 'coordinates': generation['geometry']},
        })
        for leg in generation['legs']:
            for endpoint, label in ((leg['startSnap'], 'start'), (leg['endSnap'], 'end')):
                review_features.append({
                    'type': 'Feature',
                    'properties': {'routeId': recipe['id'], 'kind': 'snap', 'endpoint': label,
                                   'snapMeters': endpoint['snapDistanceMeters']},
                    'geometry': {'type': 'Point', 'coordinates': endpoint['coordinate']},
                })

    stage = time.perf_counter()
    catalog = {
        'schemaVersion': 1,
        'status': 'prototype-candidates-not-editorially-approved',
        'generatedAt': time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()),
        'source': {
            'osm': index.get('source'),
            'osmLicense': 'ODbL-1.0',
            'attribution': '© OpenStreetMap contributors',
            'prototypeInput': 'one cached bulk Overpass extract; direct PBF extraction was evaluated separately but was too slow for interactive iteration',
            'evaluatedPbf': str(pbf),
            'elevation': 'Terrarium elevation tiles (same source family used by the existing TrailMap terrain pipeline)',
        },
        'routes': catalog_routes,
    }
    dump_json(output / 'routes.json', catalog)
    dump_json(output / 'route-candidates.json', {
        'anchors': anchors,
        'unresolvedAnchors': unresolved_anchors,
        'networkStats': network.stats,
        'scanCounts': index.get('scanCounts'),
        'routes': detailed_routes,
    })
    dump_json(output / 'route-review.geojson', {'type': 'FeatureCollection', 'features': review_features})
    timings['catalogWriteSeconds'] = time.perf_counter() - stage
    timings['routes'] = route_timings
    timings['totalSeconds'] = time.perf_counter() - overall_started
    timings['catalogBytes'] = (output / 'routes.json').stat().st_size
    timings['routeCandidatesBytes'] = (output / 'route-candidates.json').stat().st_size
    timings['routeReviewBytes'] = (output / 'route-review.geojson').stat().st_size
    timings['terrariumDownloads'] = sampler.downloads
    timings['terrariumDownloadSeconds'] = sampler.download_seconds
    dump_json(output / 'build-metrics.json', timings)
    return {'catalog': catalog, 'timings': timings, 'anchors': anchors, 'unresolvedAnchors': unresolved_anchors}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--recipes', type=Path, default=DEFAULT_RECIPES)
    parser.add_argument('--output', type=Path, default=DEFAULT_OUTPUT)
    parser.add_argument('--pbf', type=Path, default=DEFAULT_PBF)
    parser.add_argument('--workers', type=int, default=8)
    parser.add_argument('--refresh-index', action='store_true')
    args = parser.parse_args()
    result = build(args.recipes, args.output, args.pbf, workers=args.workers, refresh_index=args.refresh_index)
    print(json.dumps({
        'routes': len(result['catalog']['routes']),
        'timings': result['timings'],
        'unresolvedAnchors': result['unresolvedAnchors'],
    }, indent=2))


if __name__ == '__main__':
    main()
