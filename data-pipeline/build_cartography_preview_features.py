"""Build preview-only boundary and trail label geometry and offline map search."""

import argparse
import json
import math
from collections import defaultdict
from itertools import chain
from pathlib import Path

from shapely import make_valid
from shapely.geometry import LineString, MultiLineString, box, mapping, shape
from shapely.ops import linemerge, substring, unary_union


ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / 'data-pipeline/build'
TRAILS = {'path', 'footway', 'steps', 'bridleway', 'pedestrian', 'cycleway', 'track'}
FACILITIES = {
    'trailhead', 'campsite', 'parking', 'viewpoint', 'waterfall', 'picnic_site',
    'spring', 'drinking_water', 'toilets', 'toilet', 'visitor_center',
    'ranger_station', 'lodge', 'shelter', 'outdoor_shop',
}
KIND_NAMES = {
    'toilet': 'Toilets', 'campsite': 'Campsite', 'drinking_water': 'Drinking water',
    'visitor_center': 'Visitor center', 'picnic_site': 'Picnic area',
    'place': 'Place', 'hamlet': 'Hamlet',
}


def read_lines(path):
    with path.open() as stream:
        for line in stream:
            if line.strip():
                yield json.loads(line)


def read_collection(path):
    return json.loads(path.read_text())['features']


def line_parts(geometry):
    if geometry.is_empty:
        return
    if geometry.geom_type == 'LineString':
        yield geometry
    elif geometry.geom_type in ('MultiLineString', 'GeometryCollection'):
        for child in geometry.geoms:
            yield from line_parts(child)


def properties_and_shape(feature):
    return feature['properties'], make_valid(shape(feature['geometry']))


def feature_collection(features):
    return {'type': 'FeatureCollection', 'features': features}


def peak_features(places, footprint):
    features = []
    seen = set()
    for feature in places:
        props, geom = properties_and_shape(feature)
        if ((props.get('poi_class') or props.get('kind') or props.get('natural')) != 'peak'
                or geom.geom_type != 'Point' or not footprint.covers(geom)):
            continue
        key = (geom.x, geom.y)
        if key in seen:
            continue
        seen.add(key)
        attributes = {'kind': 'peak'}
        for key in ('name', 'ele'):
            if props.get(key) not in (None, ''):
                attributes[key] = props[key]
        features.append({'type': 'Feature', 'geometry': mapping(geom), 'properties': attributes})
    return feature_collection(features)


def line_feature(line, **properties):
    return {'type': 'Feature', 'geometry': mapping(line), 'properties': properties}


def normalized_name(name):
    return ' '.join(name.casefold().split())


def label_for(kind):
    return KIND_NAMES.get(kind, kind.replace('_', ' ').capitalize())


def merge_lines(group):
    # Merge through matching way endpoints, not through crossings or gaps.
    unique = {line.normalize().wkb: line for line in group}
    return line_parts(linemerge(MultiLineString(list(unique.values()))))


BOUNDARY_MIN_EDGE_METERS = 240


def polygon_exteriors(geometry):
    if geometry.geom_type == 'Polygon':
        yield LineString(geometry.exterior.coords)
    elif geometry.geom_type == 'MultiPolygon':
        for polygon in geometry.geoms:
            yield LineString(polygon.exterior.coords)


def line_length_meters(line):
    coordinates = list(line.coords)
    if len(coordinates) < 2:
        return 0
    scale_x, scale_y = metric_scale(sum(y for _x, y in coordinates) / len(coordinates))
    return sum(math.hypot((end[0] - start[0]) * scale_x, (end[1] - start[1]) * scale_y)
               for start, end in zip(coordinates, coordinates[1:]))


def boundary_edge_lines(area, footprint):
    # Use exterior rings only. PAD-US ownership inholdings and tiny parcel slivers
    # are not meaningful park or forest boundaries on a recreation map.
    pieces = []
    for exterior in polygon_exteriors(area):
        pieces.extend(line_parts(exterior.intersection(footprint)))
    pieces = [piece for piece in pieces if not piece.is_empty]
    if not pieces:
        return []
    try:
        merged = linemerge(MultiLineString(pieces))
    except (ValueError, TypeError):
        merged = MultiLineString(pieces)
    parts = list(line_parts(merged))
    if not parts:
        return []
    lengths = [line_length_meters(part) for part in parts]
    visible = [part for part, length in zip(parts, lengths) if length >= BOUNDARY_MIN_EDGE_METERS]
    if visible:
        return visible
    return [parts[lengths.index(max(lengths))]]


def boundary_class(agency):
    if agency in ('National Forest', 'National Park'):
        return 'primary'
    if agency == 'Wilderness':
        return 'wilderness'
    if agency == 'State Park':
        return 'state-park'
    return 'local'


# Label-carrier geometry is intentionally different from the visible trail
# geometry.  MapLibre's line placement has two non-obvious failure modes:
#
#   * anchors are sampled on a large spacing lattice, so a long continuous
#     line can have perfectly readable sections that the lattice happens to
#     miss; and
#   * a finite line whose end touches a vector-tile boundary is treated as a
#     continued line and does not receive the renderer's middle-of-line
#     fallback anchor.
#
# The carrier builder therefore emits short, smooth, tile-contained label
# windows instead of either continuous lines or aggressively fragmented
# hairpin pieces.  A window is always a substring of one endpoint-merged
# source component; windows never bridge gaps or unconnected ways.  The two
# zoom tiers use physical text length at z14 and z15.  Shorter z15 windows are
# naturally too short to accept a z14-sized label, so no renderer filtering is
# required for the isolated preview, while the exposed properties let a future
# renderer rank/filter them explicitly.

LABEL_GLYPH_SIZE = 24
# MapLibre evaluates line-placement anchors and max-angle boxes at the maximum
# zoom-independent text size, not the size painted at the current zoom.  The
# preview trail-label expression tops out at 12.4px.
LABEL_TEXT_MAX_SIZE = 12.4
LABEL_SYMBOL_SPACING_PIXELS = 235
# The renderer is configured at 60 degrees.  Keep a small data-side safety
# margin for tile quantization and endpoint interpolation rather than raising
# text-max-angle, which would make switchback text less readable.
LABEL_CHECK_MAX_ANGLE = math.radians(55)
LABEL_SIMPLIFY_METERS = 5
LABEL_TILE_MARGIN = .0005
LABEL_TILE_FIT_EPSILON = .00001
LABEL_SCAN_MIN_STEP_METERS = 10
LABEL_SCAN_MAX_STEP_METERS = 10
LABEL_WINDOW_LENGTH_FACTOR = 1.03
LABEL_WINDOW_EXTRA_METERS = 12
# Low-tier windows are physically long enough for z14 labels; medium-tier
# windows become useful at z15 and remain useful at deeper zooms.
LABEL_TIERS = (
    {'tier': 'z14', 'zoom': 14, 'tile_zoom': 14, 'minzoom': 14},
    {'tier': 'z15', 'zoom': 15, 'tile_zoom': 15, 'minzoom': 15},
)

# Advances for printable ASCII in the 24-unit Noto Sans SDF glyph metrics used
# by the preview.  Non-ASCII characters use a conservative average below.
PRINTABLE_ADVANCES = [
    6, 6, 9, 15, 13, 19, 17, 5, 7, 7, 13, 13, 6, 7, 6, 8,
    13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 6, 6, 13, 13, 13, 10,
    21, 15, 15, 15, 17, 13, 12, 17, 17, 8, 6, 14, 12, 21, 18, 18, 14,
    18, 14, 13, 13, 17, 14, 22, 14, 13, 13, 7, 8, 7, 13, 10, 13,
    13, 14, 11, 14, 13, 8, 14, 14, 6, 6, 12, 6, 22, 14, 14, 14,
    14, 9, 11, 8, 14, 12, 18, 12, 12, 11, 9, 13, 9, 13,
]


def metric_scale(latitude):
    return 111195 * math.cos(math.radians(latitude)), 110574


def metric_line_and_scale(line):
    coordinates = list(line.coords)
    if len(coordinates) < 2:
        return None, (1, 1)
    scale = metric_scale(sum(y for _x, y in coordinates) / len(coordinates))
    return LineString([(x * scale[0], y * scale[1]) for x, y in coordinates]), scale


def metric_to_geographic(points, scale, precision=6):
    return [(round(x / scale[0], precision), round(y / scale[1], precision)) for x, y in points]


def label_advance_units(text):
    """Return the preview font's shaped advance width in 24-unit glyph space."""
    total = 0
    for character in text:
        codepoint = ord(character)
        if 32 <= codepoint <= 126:
            total += PRINTABLE_ADVANCES[codepoint - 32]
        else:
            # Most Latin-1 letters in Noto are close to lowercase n/o.  Using
            # a conservative average is preferable to underestimating width.
            total += 15
    return total


def mercator_meters_per_pixel(latitude, zoom):
    # MapLibre uses a 512-pixel tile size, so the familiar 156543m/px z0
    # constant is halved before applying zoom and latitude.
    return (156543.03392 / 2) * math.cos(math.radians(latitude)) / (2 ** zoom)


def label_requirements(label, latitude, zoom):
    """Physical label length and curvature-test window at a zoom, in meters."""
    meters_per_pixel = mercator_meters_per_pixel(latitude, zoom)
    label_pixels = label_advance_units(label) / LABEL_GLYPH_SIZE * LABEL_TEXT_MAX_SIZE
    return (label_pixels * meters_per_pixel,
            .6 * LABEL_TEXT_MAX_SIZE * meters_per_pixel,
            LABEL_SYMBOL_SPACING_PIXELS * meters_per_pixel)


def first_anchor_offset_meters(label, latitude, zoom):
    """Distance from a finite line start to MapLibre's first lattice anchor.

    In addition to half the shaped label, MapLibre offsets the first anchor by
    two glyph heights to avoid T-intersection collisions.  The expression is
    modulo symbol-spacing.  In tile geometry units the tile scale cancels, so
    this can be calculated in screen pixels and converted to ground meters.
    """
    offset_pixels = ((label_advance_units(label) / 2 + LABEL_GLYPH_SIZE * 2)
                     * (LABEL_TEXT_MAX_SIZE / LABEL_GLYPH_SIZE)) % LABEL_SYMBOL_SPACING_PIXELS
    return offset_pixels * mercator_meters_per_pixel(latitude, zoom)


def point_distance(a, b):
    return math.hypot(a[0] - b[0], a[1] - b[1])


def interpolate_metric(points, distance):
    accumulated = 0
    for index in range(len(points) - 1):
        segment = point_distance(points[index], points[index + 1])
        if accumulated + segment >= distance:
            fraction = (distance - accumulated) / segment if segment else 0
            return ((points[index][0] + (points[index + 1][0] - points[index][0]) * fraction,
                     points[index][1] + (points[index + 1][1] - points[index][1]) * fraction), index)
        accumulated += segment
    return points[-1], max(0, len(points) - 2)


def turn_angle(previous, current, following):
    first = math.atan2(current[1] - previous[1], current[0] - previous[0])
    second = math.atan2(following[1] - current[1], following[0] - current[0])
    return abs((first - second + 3 * math.pi) % (2 * math.pi) - math.pi)


def check_max_angle_metric(points, anchor_distance, label_length, window_size,
                           max_angle=LABEL_CHECK_MAX_ANGLE):
    """Numerically equivalent port of MapLibre GL JS checkMaxAngle.

    The input is a metric line.  A true result means a label centered at
    anchor_distance can fit without more than max_angle cumulative bend in any
    glyph-sized sliding window.
    """
    if label_length <= 0:
        return True
    anchor, segment = interpolate_metric(points, anchor_distance)
    point = anchor
    index = segment + 1
    anchor_distance_in_label = 0

    while anchor_distance_in_label > -label_length / 2:
        index -= 1
        if index < 0:
            return False
        anchor_distance_in_label -= point_distance(points[index], point)
        point = points[index]

    anchor_distance_in_label += point_distance(points[index], points[index + 1])
    index += 1
    recent_corners = []
    recent_angle_delta = 0

    while anchor_distance_in_label < label_length / 2:
        if index + 1 >= len(points):
            return False
        previous, current, following = points[index - 1], points[index], points[index + 1]
        angle_delta = turn_angle(previous, current, following)
        recent_corners.append((anchor_distance_in_label, angle_delta))
        recent_angle_delta += angle_delta
        while anchor_distance_in_label - recent_corners[0][0] > window_size:
            recent_angle_delta -= recent_corners.pop(0)[1]
        if recent_angle_delta > max_angle:
            return False
        index += 1
        anchor_distance_in_label += point_distance(current, following)
    return True


def mercator_tile_coordinate(longitude, latitude, zoom):
    tiles = 2 ** zoom
    x = (longitude + 180) / 360 * tiles
    radians = math.radians(latitude)
    y = (1 - math.log(math.tan(radians) + 1 / math.cos(radians)) / math.pi) / 2 * tiles
    return x, y


def metric_window_is_tile_contained(points, scale, zoom):
    """True when a metric window lies wholly inside one vector tile cell.

    GeoJSON sources are clipped per tile.  A finite carrier crossing a tile
    edge looks like a continued line to MapLibre and loses its middle-anchor
    fallback, so windows that cross the edge are poor label carriers even when
    they are geometrically smooth.
    """
    # Lon/lat are affine transforms of the metric carrier coordinates, and
    # Mercator tile x/y are monotonic in lon/lat.  Consequently only the four
    # metric bbox extremes need projection rather than every vertex.
    min_x = min(x for x, _y in points) / scale[0]
    max_x = max(x for x, _y in points) / scale[0]
    min_y = min(y for _x, y in points) / scale[1]
    max_y = max(y for _x, y in points) / scale[1]
    tile_min_x, tile_max_y = mercator_tile_coordinate(min_x, min_y, zoom)
    tile_max_x, tile_min_y = mercator_tile_coordinate(max_x, max_y, zoom)
    return (math.floor(tile_min_x) == math.floor(tile_max_x)
            and math.floor(tile_min_y) == math.floor(tile_max_y)
            and tile_min_x % 1 >= LABEL_TILE_MARGIN
            and tile_max_x % 1 <= 1 - LABEL_TILE_MARGIN + LABEL_TILE_FIT_EPSILON
            and tile_min_y % 1 >= LABEL_TILE_MARGIN
            and tile_max_y % 1 <= 1 - LABEL_TILE_MARGIN + LABEL_TILE_FIT_EPSILON)


def tile_axis_shift(minimum, maximum, margin):
    """Smallest tile-unit translation that fits an axis inside one cell."""
    if maximum - minimum > 1 - margin * 2:
        return None
    best = None
    for cell in range(math.floor(minimum) - 1, math.floor(maximum) + 2):
        low = cell + margin - minimum
        high = cell + 1 - margin - maximum
        if low <= high:
            shift = max(low, min(high, 0))
            if best is None or abs(shift) < abs(best):
                best = shift
    return best


def fit_metric_points_inside_tile(points, scale, zoom, max_shift_meters=6):
    """Return points rigidly nudged inside one tile, or None when unreasonable.

    The arbitrary vector-tile lattice can clip an otherwise excellent carrier
    by a few decimeters.  Because carriers are invisible, a rigid translation
    of at most a few meters is preferable to losing the whole label and preserves
    curvature exactly.  Large translations are rejected rather than inventing
    geometry away from the trail.
    """
    min_x = min(x for x, _y in points) / scale[0]
    max_x = max(x for x, _y in points) / scale[0]
    min_y = min(y for _x, y in points) / scale[1]
    max_y = max(y for _x, y in points) / scale[1]
    tile_min_x, tile_max_y = mercator_tile_coordinate(min_x, min_y, zoom)
    tile_max_x, tile_min_y = mercator_tile_coordinate(max_x, max_y, zoom)
    shift_x = tile_axis_shift(tile_min_x, tile_max_x, LABEL_TILE_MARGIN + LABEL_TILE_FIT_EPSILON)
    shift_y = tile_axis_shift(tile_min_y, tile_max_y, LABEL_TILE_MARGIN + LABEL_TILE_FIT_EPSILON)
    if shift_x is None or shift_y is None:
        return None
    if not shift_x and not shift_y:
        return points

    # X is exactly affine in longitude.  Y uses a local numerical derivative
    # of spherical Mercator latitude; windows are far too small for the
    # derivative to vary materially.
    dx = shift_x * (360 / (2 ** zoom)) * scale[0]
    latitude = (min_y + max_y) / 2
    delta = .001
    _x0, y0 = mercator_tile_coordinate(min_x, latitude, zoom)
    _x1, y1 = mercator_tile_coordinate(min_x, latitude + delta, zoom)
    tiles_per_latitude_degree = abs(y1 - y0) / delta
    dy = -shift_y / tiles_per_latitude_degree * scale[1]
    if math.hypot(dx, dy) > max_shift_meters:
        return None
    return [(x + dx, y + dy) for x, y in points]


def forbidden_label_center_intervals(points, label_length, window_size,
                                     max_angle=LABEL_CHECK_MAX_ANGLE):
    """Center-distance intervals invalidated by clusters of tight corners.

    MapLibre's sliding max-angle test depends only on whether the span covered
    by a candidate label contains an over-curved window.  Accumulating those
    clusters once per line avoids rescanning every vertex for every candidate
    anchor.  This is intentionally slightly conservative where corner spacing
    and anchor interpolation differ by a few centimeters.
    """
    distances = [0]
    for index in range(len(points) - 1):
        distances.append(distances[-1] + point_distance(points[index], points[index + 1]))
    corners = [(distances[index], turn_angle(points[index - 1], points[index], points[index + 1]))
               for index in range(1, len(points) - 1)]
    forbidden = []
    for left, (corner_distance, _angle) in enumerate(corners):
        total = 0
        for right in range(left, len(corners)):
            right_distance, angle = corners[right]
            if right_distance - corner_distance > window_size:
                break
            total += angle
            if total > max_angle:
                forbidden.append((right_distance - label_length / 2,
                                  corner_distance + label_length / 2))
                break
    merged = []
    for low, high in sorted(forbidden):
        if merged and low <= merged[-1][1]:
            merged[-1] = (merged[-1][0], max(merged[-1][1], high))
        else:
            merged.append((low, high))
    return merged


def smooth_window_centers(metric, label_length, angle_window, target_length):
    """Positions whose curvature passes MapLibre's max-angle test.

    Tile containment is checked only for the much smaller number of selected
    centers.  Checking it here for every scan position requires constructing a
    Shapely substring each time and made regional builds prohibitively slow.
    """
    if metric.length < target_length:
        return [], 0
    step = max(LABEL_SCAN_MIN_STEP_METERS,
               min(LABEL_SCAN_MAX_STEP_METERS, target_length / 14))
    first = target_length / 2
    last = metric.length - target_length / 2
    if last < first:
        return [], step
    points = list(metric.coords)
    forbidden = forbidden_label_center_intervals(points, label_length, angle_window)
    count = int((last - first) / step) + 1
    valid = []
    interval_index = 0
    for index in range(count + 1):
        center = min(first + index * step, last)
        while interval_index < len(forbidden) and center > forbidden[interval_index][1]:
            interval_index += 1
        blocked = (interval_index < len(forbidden)
                   and forbidden[interval_index][0] <= center <= forbidden[interval_index][1])
        if not blocked:
            valid.append(center)
    return valid, step

def window_at_center(metric, center, target_length):
    piece = substring(metric, max(0, center - target_length / 2),
                      min(metric.length, center + target_length / 2))
    if piece.is_empty or len(piece.coords) < 2:
        return None
    return piece


def tile_contained_piece(piece, scale, tile_zoom):
    if piece is None or piece.is_empty or len(piece.coords) < 2:
        return None, None
    original = list(piece.coords)
    points = original
    if not metric_window_is_tile_contained(points, scale, tile_zoom):
        points = fit_metric_points_inside_tile(points, scale, tile_zoom)
        if points is None or not metric_window_is_tile_contained(points, scale, tile_zoom):
            return None, None
        piece = LineString(points)
    shift = math.hypot(points[0][0] - original[0][0], points[0][1] - original[0][1])
    return piece, shift


def tile_contained_window_at_center(metric, scale, center, target_length, tile_zoom,
                                    label_length, anchor_offset):
    # Preferred compact form: center the carrier and rely on MapLibre's
    # middle-of-line fallback when the normal lattice misses it.
    centered, centered_shift = tile_contained_piece(
        window_at_center(metric, center, target_length), scale, tile_zoom)

    # Seam-aware alternative: align the deterministic first lattice anchor
    # with the validated smooth position.  This needs more leading line because
    # MapLibre deliberately offsets first anchors, but it does not depend on
    # the fallback and can use a shorter trailing end than a centered window.
    start = center - anchor_offset
    end = center + label_length / 2 + 8
    aligned = aligned_shift = None
    if start >= 0 and end <= metric.length:
        aligned, aligned_shift = tile_contained_piece(substring(metric, start, end), scale, tile_zoom)

    # Prefer the compact centered carrier when it needs no meaningful seam
    # correction.  Otherwise prefer whichever form keeps the invisible carrier
    # closest to the visible trail; this avoids multi-meter offsets at deep
    # zooms while still rescuing labels cut off by the arbitrary tile lattice.
    if centered is not None and centered_shift <= 4:
        return centered
    if aligned is not None and (centered is None or aligned_shift < centered_shift):
        return aligned
    return centered


def nearest_tile_contained_window(metric, scale, center, candidates, target_length, tile_zoom,
                                  label_length, angle_window, anchor_offset):
    """Use the selected center or the nearest equivalent smooth center.

    The fast curvature scan is intentionally conservative/approximate at run
    edges, so validate the exact MapLibre-style center test here before paying
    for a carrier.  Only a few selected positions need this more expensive
    check.
    """
    metric_points = list(metric.coords)
    exact_cache = {}

    def exact_center(position):
        if position not in exact_cache:
            exact_cache[position] = check_max_angle_metric(
                metric_points, position, label_length, angle_window)
        return exact_cache[position]

    def materialize(position):
        if not exact_center(position):
            return None
        return tile_contained_window_at_center(metric, scale, position, target_length, tile_zoom,
                                                           label_length, anchor_offset)

    piece = materialize(center)
    if piece is not None:
        return piece, center
    # A window cannot be centered within about half its length of a tile seam.
    # Searching slightly beyond that distance covers rounding/interpolation
    # without rescanning the whole line or creating dense duplicate windows.
    search_radius = target_length * .65
    nearby = sorted((position for position in candidates if abs(position - center) <= search_radius),
                    key=lambda position: (abs(position - center), position))
    for position in nearby[:32]:
        piece = materialize(position)
        if piece is not None:
            return piece, position
    return None, None


def contiguous_position_runs(positions, step):
    runs = []
    for position in positions:
        if runs and position - runs[-1][-1] <= step * 1.5:
            runs[-1].append(position)
        else:
            runs.append([position])
    return runs


def nearest_position(positions, wanted):
    return min(positions, key=lambda position: (abs(position - wanted), position))


def spread_positions_in_run(positions, spacing):
    if len(positions) == 1:
        return positions
    start, end = positions[0], positions[-1]
    span = end - start
    count = max(1, math.ceil(span / spacing))
    if count == 1:
        return [nearest_position(positions, (start + end) / 2)]
    selected = []
    for index in range(count):
        wanted = start + (index + .5) * span / count
        position = nearest_position(positions, wanted)
        if position not in selected:
            selected.append(position)
    return selected


def select_window_centers(valid_positions, step, spacing):
    selected = []
    for run in contiguous_position_runs(valid_positions, step):
        selected.extend(spread_positions_in_run(run, spacing))
    return selected


def simplified_metric_carrier(line):
    metric, scale = metric_line_and_scale(line)
    if metric is None or metric.length <= 0:
        return None, None
    simplified = metric.simplify(LABEL_SIMPLIFY_METERS, preserve_topology=False)
    if simplified.is_empty or len(simplified.coords) < 2:
        return None, None
    return simplified, scale


def tiered_label_carriers(line, label, has_reference=False):
    """Create tile-contained, smooth label windows for one continuous component.

    Returns dictionaries containing a geographic LineString and placement
    metadata.  Every non-empty component receives at least a fallback carrier;
    windows themselves are never joined across source gaps.
    """
    metric, scale = simplified_metric_carrier(line)
    if metric is None:
        return []

    latitude = sum(y for _x, y in line.coords) / len(line.coords)
    rank = 1 if has_reference or metric.length >= 3000 else 2
    carriers = []
    selected_by_tier = {}

    for tier in LABEL_TIERS:
        label_length, angle_window, spacing = label_requirements(label, latitude, tier['zoom'])
        target_length = (label_length * LABEL_WINDOW_LENGTH_FACTOR) + LABEL_WINDOW_EXTRA_METERS
        anchor_offset = first_anchor_offset_meters(label, latitude, tier['zoom'])
        valid, step = smooth_window_centers(metric, label_length, angle_window, target_length)
        centers = select_window_centers(valid, step, spacing)
        if tier['tier'] == 'z15' and selected_by_tier.get('z14'):
            # z14 windows remain visible at z15.  Do not spend bytes or create
            # near-duplicates where a long window already supplies the label;
            # medium windows fill the intervening readable stretches instead.
            low_centers = selected_by_tier['z14']
            centers = [center for center in centers
                       if all(abs(center - low) >= spacing * .45 for low in low_centers)]
        selected_by_tier[tier['tier']] = centers
        materialized = []
        for center in centers:
            piece, actual_center = nearest_tile_contained_window(
                metric, scale, center, valid, target_length, tier['tile_zoom'],
                label_length, angle_window, anchor_offset)
            if piece is None:
                continue
            materialized.append((piece, actual_center))
        centers = [actual_center for _piece, actual_center in materialized]
        selected_by_tier[tier['tier']] = centers
        for piece, actual_center in materialized:
            geometry = LineString(metric_to_geographic(list(piece.coords), scale))
            carriers.append({
                'geometry': geometry,
                'properties': {
                    'label_tier': tier['tier'],
                    'label_minzoom': tier['minzoom'],
                    'label_rank': rank,
                    'label_width_m': round(label_length, 1),
                    'carrier_length_m': round(piece.length, 1),
                    'source_distance_m': round(actual_center, 1),
                },
            })

    if not carriers:
        # Carrier coverage is a data contract even where physics prevents a
        # z14/z15 label (very short spurs and dense switchbacks).  The fallback
        # is the simplified continuous component itself; it is still confined
        # to that component and cannot bridge a gap.  MapLibre may use it at
        # deeper zooms if a genuinely readable section exists.
        geometry = LineString(metric_to_geographic(list(metric.coords), scale))
        label_length, _angle_window, _spacing = label_requirements(label, latitude, 16)
        carriers.append({
            'geometry': geometry,
            'properties': {
                'label_tier': 'fallback',
                'label_minzoom': 16,
                'label_rank': rank,
                'label_width_m': round(label_length, 1),
                'carrier_length_m': round(metric.length, 1),
                'source_distance_m': round(metric.length / 2, 1),
            },
        })
    return carriers


def trail_label_lines(line):
    """Compatibility helper returning the carrier geometries for tests/callers."""
    return [carrier['geometry'] for carrier in tiered_label_carriers(line, 'Trail')]

def preview_features(transport, places, water, water_labels, land, boundaries, footprint):
    trails, edges = [], []
    index = defaultdict(list)
    name_groups = defaultdict(list)
    references = defaultdict(set)
    display_names = {}

    def add_result(name, kind, geometry, aliases=()):
        if not name or geometry.is_empty:
            return
        anchor = (geometry.interpolate(.5, normalized=True)
                  if geometry.geom_type in ('LineString', 'MultiLineString') else geometry.representative_point())
        if not footprint.covers(anchor):
            return
        coordinate = [round(anchor.x, 6), round(anchor.y, 6)]
        key = (kind, normalized_name(name))
        aliases = set(aliases) - {'', name}
        # Collapse duplicate adjacent representations; preserve distinct places with the same name.
        for item in index[key]:
            lon, lat = item['coordinate']
            if math.hypot((lon - anchor.x) * math.cos(math.radians(lat)), lat - anchor.y) < .001:
                item['aliases'] = sorted(set(item.get('aliases', ())) | aliases)
                return
        index[key].append({'name': name, 'kind': kind, 'coordinate': coordinate, 'aliases': sorted(aliases)})

    for feature in transport:
        props, geom = properties_and_shape(feature)
        name, ref = (str(props.get(key) or '').strip() for key in ('name', 'ref'))
        if not (name or ref):
            continue
        kind = 'Trail' if props.get('highway') in TRAILS else 'Road'
        key = (kind, normalized_name(name or ref))
        display_names.setdefault(key, name or ref)
        if ref:
            references[key].add(ref)
        name_groups[key].extend(line_parts(geom.intersection(footprint)))

    for key, lines in name_groups.items():
        if not lines:
            continue
        kind, _ = key
        title = display_names[key]
        for line in merge_lines(lines):
            add_result(title, kind, line, references[key])
            if kind == 'Trail':
                refs = sorted(references[key])
                for carrier in tiered_label_carriers(line, title, bool(refs)):
                    properties = {'name': title, **carrier['properties']}
                    if refs:
                        properties['ref'] = ';'.join(refs)
                    trails.append(line_feature(carrier['geometry'], **properties))

    for feature in places:
        props, geom = properties_and_shape(feature)
        kind = props.get('poi_class') or props.get('kind') or props.get('place') or 'place'
        label = label_for(kind)
        add_result(props.get('name') or (label if kind in FACILITIES else ''), label,
                   geom.intersection(footprint))

    anchors = defaultdict(list)
    for feature in water_labels:
        props, geom = properties_and_shape(feature)
        name = props.get('name')
        if name and footprint.covers(geom):
            anchors[normalized_name(name)].append(geom)
            add_result(name, 'Water body', geom)
    for feature in water:
        props, geom = properties_and_shape(feature)
        name = props.get('name')
        if name:
            polygon = geom.geom_type in ('Polygon', 'MultiPolygon')
            if polygon and any(geom.covers(anchor) for anchor in anchors[normalized_name(name)]):
                continue
            kind = 'Water body' if polygon else label_for(props.get('waterway') or 'waterway')
            add_result(name, kind, geom.intersection(footprint))

    boundary_groups = defaultdict(list)
    for feature in chain(boundaries, land):
        props, geom = properties_and_shape(feature)
        name = props.get('name')
        if not name:
            continue
        agency = props.get('agency')
        if not agency and (props.get('boundary') == 'protected_area'
                           or props.get('leisure') in ('park', 'nature_reserve')):
            agency = 'Park or reserve'
        if agency and geom.geom_type in ('Polygon', 'MultiPolygon'):
            boundary_groups[(name, agency)].append(geom)
        else:
            add_result(name, label_for(props.get('natural') or props.get('landuse') or 'landcover'),
                       geom.intersection(footprint))

    for (name, agency), polygons in boundary_groups.items():
        area = unary_union(polygons)
        add_result(name, agency, area.intersection(footprint))
        # Clip the real boundary lines, not the polygons. Clipping the polygon
        # first would create a fake, labeled park edge on the offline pack seam.
        for line in boundary_edge_lines(area, footprint):
            edges.append(line_feature(line.simplify(.000035), name=name, agency=agency,
                                      boundary_class=boundary_class(agency)))

    results = sorted(chain.from_iterable(index.values()),
                     key=lambda item: (normalized_name(item['name']), item['kind'], item['coordinate']))
    return {'trails': feature_collection(trails), 'boundaries': feature_collection(edges), 'search': results}


def federal_boundaries(path, source_field, names, agency):
    source_features = read_collection(path)
    results = []
    for name in names:
        matches = [feature for feature in source_features
                   if feature['properties'].get(source_field) == name]
        if not matches:
            raise ValueError(f'{path} does not contain {name}')
        results.extend({'properties': {'name': name, 'agency': agency}, 'geometry': feature['geometry']}
                       for feature in matches)
    return results


def federal_boundary(path, source_field, name, agency):
    return federal_boundaries(path, source_field, [name], agency)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, default=BUILD / 'tahoe-cartography')
    boundary_sources = ROOT / 'data-pipeline/boundary-sources'
    parser.add_argument('--wilderness', type=Path, default=boundary_sources / 'desolation-wilderness-usfs.geojson',
                        help='Cached USFS Desolation boundary')
    parser.add_argument('--national-park', type=Path, default=boundary_sources / 'glacier-national-park-nps.geojson',
                        help='Cached NPS Glacier boundary')
    parser.add_argument('--national-forests', type=Path, default=boundary_sources / 'tahoe-national-forests-usfs.geojson',
                        help='Cached USFS administrative forest boundaries')
    args = parser.parse_args()
    footprints = json.loads((ROOT / 'web/coverage-fixtures.json').read_text())['footprints']
    tahoe = BUILD / 'tahoe-cartography/work'
    glacier = BUILD / 'glacier/work'
    padus = [feature for feature in read_collection(BUILD / 'tahoe-pmtiles-expanded/padus.geojson')
             if feature['properties'].get('agency') != 'National Forest']
    for key, inputs in {
        'tahoe': (
            read_lines(tahoe / 'transportation.geojson'), read_lines(tahoe / 'place.geojson'),
            read_lines(tahoe / 'water.geojson'), read_lines(tahoe / 'water_label.geojson'),
            read_lines(tahoe / 'landcover.geojson'),
            padus + federal_boundaries(args.national_forests, 'forestname', [
                'Eldorado National Forest', 'Tahoe National Forest', 'Humboldt-Toiyabe National Forest',
            ], 'National Forest') + federal_boundary(args.wilderness, 'wildernessname', 'Desolation Wilderness', 'Wilderness'),
        ),
        'glacier': (
            read_lines(glacier / 'transportation.geojsonl'), read_lines(glacier / 'place.geojsonl'),
            read_lines(glacier / 'water.geojsonl'), (),
            read_lines(glacier / 'landcover.refetch.geojsonl'),
            federal_boundary(args.national_park, 'UNIT_NAME', 'Glacier National Park', 'National Park'),
        ),
    }.items():
        bounds = footprints[key]
        footprint = box(*(bounds[edge] for edge in ('west', 'south', 'east', 'north')))
        data = preview_features(*inputs, footprint)
        if key == 'glacier':
            data['peaks'] = peak_features(read_lines(glacier / 'place.geojsonl'), footprint)
        target = args.output / f'cartography-{key}.json'
        with target.with_suffix('.json.tmp').open('w') as stream:
            json.dump(data, stream, separators=(',', ':'))
        target.with_suffix('.json.tmp').replace(target)
        print(f'Wrote {target}: {len(data["trails"]["features"])} trail lines, '
              f'{len(data["boundaries"]["features"])} boundary lines, {len(data["search"])} search entries')


if __name__ == '__main__':
    main()
