#!/usr/bin/env python3
"""Structural validation for Yosemite route-catalog outputs."""
import argparse
import json
import math
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DEFAULT_OUT = ROOT / 'data-pipeline/build/yosemite-route-catalog'


def haversine_m(a, b):
    radius = 6371000.0
    lon1, lat1 = math.radians(a[0]), math.radians(a[1])
    lon2, lat2 = math.radians(b[0]), math.radians(b[1])
    dlon = lon2 - lon1
    dlat = lat2 - lat1
    x = math.sin(dlat / 2) ** 2 + math.cos(lat1) * math.cos(lat2) * math.sin(dlon / 2) ** 2
    return 2 * radius * math.asin(math.sqrt(x))


def min_distance_to_line(point, coordinates):
    return min(haversine_m(point, c[:2]) for c in coordinates) if coordinates else None


def validate_file(path, problems):
    if not path.exists() or path.stat().st_size == 0:
        problems.append(f'missing or empty: {path.name}')
        return False
    return True


def parse_args(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument('--generation-dir', type=Path, default=DEFAULT_OUT,
                        help='Directory containing routes.json, route-candidates.json, and route exports')
    parser.add_argument('--output', type=Path, default=None,
                        help='Where to write output-validation.json; defaults to <generation-dir>/output-validation.json')
    parser.add_argument('--swift-evidence', type=Path, default=None,
                        help='Swift interchange validation text file; defaults to <generation-dir>/swift-interchange-validation.txt')
    return parser.parse_args(argv)


def main(argv=None):
    args = parse_args(argv)
    OUT = args.generation_dir
    output = args.output or (OUT / 'output-validation.json')
    swift_path = args.swift_evidence or (OUT / 'swift-interchange-validation.txt')
    problems = []
    catalog_path = OUT / 'routes.json'
    candidates_path = OUT / 'route-candidates.json'
    if not validate_file(catalog_path, problems) or not validate_file(candidates_path, problems):
        raise SystemExit('\n'.join(problems))
    catalog = json.loads(catalog_path.read_text())
    candidates = json.loads(candidates_path.read_text())
    detailed = {route['id']: route for route in candidates['routes']}
    route_results = []

    if candidates.get('unresolvedAnchors'):
        problems.append(f"unresolved anchors: {candidates['unresolvedAnchors']}")

    for route in catalog['routes']:
        route_id = route['id']
        detail = detailed.get(route_id)
        if detail is None:
            problems.append(f'{route_id}: missing detailed candidate')
            continue
        files = route['files']
        geojson_path = OUT / files['geojson']
        gpx_path = OUT / files['gpx']
        json_path = OUT / files['trailmapRouteJson']
        for path in (geojson_path, gpx_path, json_path):
            validate_file(path, problems)

        geojson = json.loads(geojson_path.read_text())
        geometry = geojson['features'][0]['geometry']['coordinates']
        if geometry != detail['geometry']:
            problems.append(f'{route_id}: GeoJSON geometry differs from candidate geometry')
        steps = [haversine_m(geometry[i], geometry[i + 1]) for i in range(len(geometry) - 1)]
        max_step = max(steps) if steps else 0.0
        over_250 = sum(step > 250 for step in steps)
        if over_250:
            problems.append(f'{route_id}: {over_250} geometry steps exceed 250 m')
        bounds_ok = all(-180 <= c[0] <= 180 and -90 <= c[1] <= 90 and math.isfinite(c[0]) and math.isfinite(c[1]) for c in geometry)
        if not bounds_ok:
            problems.append(f'{route_id}: invalid GeoJSON coordinate')

        try:
            root = ET.parse(gpx_path).getroot()
            ns = {'g': 'http://www.topografix.com/GPX/1/1'}
            trkpts = root.findall('.//g:trkpt', ns)
            if len(trkpts) != len(geometry):
                problems.append(f'{route_id}: GPX point count {len(trkpts)} != geometry count {len(geometry)}')
        except Exception as exc:
            problems.append(f'{route_id}: GPX XML parse failed: {exc}')

        package = json.loads(json_path.read_text())
        segment = package['route']['segments'][0]
        if len(segment.get('geometry', [])) != len(geometry):
            problems.append(f'{route_id}: TrailMap JSON geometry count mismatch')
        samples = segment.get('elevation', {}).get('samples', [])
        missing = sum(sample.get('elevationMeters') is None for sample in samples)
        if missing:
            problems.append(f'{route_id}: {missing} missing elevation samples in export')
        if package['route'].get('provenance', {}).get('packRefs') is None:
            problems.append(f'{route_id}: provenance missing packRefs')

        ratio = route['metrics'].get('referenceComparison', {}).get('distance', {}).get('ratio')
        route_results.append({
            'id': route_id,
            'status': route['status'],
            'geometryPoints': len(geometry),
            'maxStepMeters': round(max_step, 2),
            'stepsOver250Meters': over_250,
            'startEndSeparationMeters': round(haversine_m(geometry[0], geometry[-1]), 2),
            'elevationSamples': len(samples),
            'missingElevationSamples': missing,
            'referenceDistanceRatio': ratio,
            'warnings': route['warnings'],
        })

    route_specific = {}
    by_id = {route['id']: route for route in catalog['routes']}
    summit_checks = {
        'half-dome-via-jmt': 2694.0,
        'clouds-rest': 3028.0,
        'sentinel-dome': 2475.0,
    }
    for route_id, expected_m in summit_checks.items():
        route = by_id.get(route_id)
        if route:
            measured = route['metrics'].get('primaryEndElevationMeters')
            diff = abs(measured - expected_m) if measured is not None else None
            route_specific[f'{route_id}-summit-elevation-difference-m'] = round(diff, 2) if diff is not None else None
            if diff is None or diff > 75:
                problems.append(f'{route_id}: endpoint elevation differs from expected summit by {diff}')

    landmark_checks = {
        'panorama-trail-glacier-to-happy-isles': ('Illilouette Fall', (-119.5614481, 37.7139258), 150.0),
    }
    for route_id, (label, point, threshold) in landmark_checks.items():
        detail_route = detailed.get(route_id)
        if detail_route:
            distance = min_distance_to_line(point, detail_route['geometry'])
            route_specific[f'{route_id}-{label.lower().replace(" ", "-")}-distance-m'] = round(distance, 2)
            if distance > threshold:
                problems.append(f'{route_id}: passes {distance:.1f} m from {label}, expected within {threshold:.0f} m')

    yosemite_detail = detailed.get('yosemite-falls')
    if yosemite_detail:
        endpoint_distance = min_distance_to_line((-119.5968901, 37.7570175), yosemite_detail['geometry'])
        route_specific['yosemite-falls-overlook-distance-m'] = round(endpoint_distance, 2)
        if endpoint_distance > 15:
            problems.append(f'yosemite-falls route passes {endpoint_distance:.1f} m from Yosemite Falls Overlook')

    nevada = detailed.get('nevada-fall-mist-jmt-loop')
    clark_point = (-119.5450118, 37.7250163)
    clark_distance = None
    if nevada:
        clark_distance = min(haversine_m(clark_point, c[:2]) for c in nevada['geometry'])
        if clark_distance > 25:
            problems.append(f'nevada-fall loop does not pass near Clark Point: {clark_distance:.1f} m')

    swift_lines = swift_path.read_text().splitlines() if swift_path.exists() else []
    swift_pass_count = sum('decoded and validated' in line for line in swift_lines)
    if swift_pass_count != len(catalog['routes']):
        problems.append(f'Swift validation passes {swift_pass_count}, expected {len(catalog["routes"])}')

    result = {
        'status': 'pass' if not problems else 'fail',
        'problems': problems,
        'routeCount': len(catalog['routes']),
        'routes': route_results,
        'nevadaLoopClarkPointDistanceMeters': round(clark_distance, 2) if clark_distance is not None else None,
        'routeSpecificChecks': route_specific,
        'reviewRequiredCount': sum(route['status'] == 'candidate-review-required' for route in catalog['routes']),
        'swiftValidationPassCount': swift_pass_count,
    }
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(result, indent=2, sort_keys=True) + '\n')
    print(json.dumps(result, indent=2, sort_keys=True))
    return 0 if not problems else 1


if __name__ == '__main__':
    sys.exit(main())
