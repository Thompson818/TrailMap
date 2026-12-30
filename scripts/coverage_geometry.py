"""Dependency-free planar helpers for regional MultiPolygon coverage checks.

The pipeline's footprints are regional, non-antimeridian lon/lat geometries.  For
validation we intentionally treat them as planar coordinates: point-in-polygon,
axis-aligned tile intersection and scanline sampling do not need geodesic edges,
and keeping this module stdlib-only lets the release gate run in the same small
Python environment as the PMTiles reader.
"""

import math


class GeometryError(ValueError):
    pass


def _finite_pair(value):
    if not isinstance(value, (list, tuple)) or len(value) < 2:
        raise GeometryError("position must be a [lon, lat] pair")
    lon, lat = float(value[0]), float(value[1])
    if not (math.isfinite(lon) and math.isfinite(lat)):
        raise GeometryError("position contains a non-finite coordinate")
    if not (-180.0 <= lon <= 180.0 and -90.0 <= lat <= 90.0):
        raise GeometryError("position outside lon/lat range")
    return lon, lat


def _ring_area(ring):
    if len(ring) < 3:
        return 0.0
    total = 0.0
    for a, b in zip(ring, ring[1:] + ring[:1]):
        total += a[0] * b[1] - b[0] * a[1]
    return abs(total) / 2.0


def _ring(value):
    if not isinstance(value, list) or len(value) < 4:
        raise GeometryError("linear ring must contain at least four positions")
    points = [_finite_pair(position) for position in value]
    if points[0] != points[-1]:
        raise GeometryError("linear ring is not closed")
    # Drop the repeated closing coordinate internally.
    points = points[:-1]
    if len(points) < 3:
        raise GeometryError("linear ring has fewer than three distinct positions")
    if _ring_area(points) == 0.0:
        raise GeometryError("linear ring has zero area")
    return tuple(points)


def _close(a, b, eps=1e-12):
    return abs(a - b) <= eps


def _point_on_segment(point, a, b, eps=1e-11):
    px, py = point
    ax, ay = a
    bx, by = b
    dx, dy = bx - ax, by - ay
    cross = (px - ax) * dy - (py - ay) * dx
    scale = max(abs(dx), abs(dy), 1.0)
    if abs(cross) > eps * scale:
        return False
    return (min(ax, bx) - eps <= px <= max(ax, bx) + eps and
            min(ay, by) - eps <= py <= max(ay, by) + eps)


def _segment_intersects_bbox(a, b, west, south, east, north):
    """Inclusive segment/axis-aligned-box intersection (Liang-Barsky)."""
    x1, y1 = a
    x2, y2 = b
    dx = x2 - x1
    dy = y2 - y1
    t0, t1 = 0.0, 1.0
    for p, q in ((-dx, x1 - west), (dx, east - x1),
                 (-dy, y1 - south), (dy, north - y1)):
        if abs(p) < 1e-30:
            if q < 0:
                return False
            continue
        r = q / p
        if p < 0:
            if r > t1:
                return False
            if r > t0:
                t0 = r
        else:
            if r < t0:
                return False
            if r < t1:
                t1 = r
    return True


def _segment_distance_degrees(point, a, b):
    """Approximate lon/lat-plane distance, with longitude scaled by latitude."""
    px, py = point
    ax, ay = a
    bx, by = b
    scale = math.cos(math.radians(py))
    axs, bxs, pxs = ax * scale, bx * scale, px * scale
    dx, dy = bxs - axs, by - ay
    length2 = dx * dx + dy * dy
    if length2 == 0:
        return math.hypot(pxs - axs, py - ay)
    t = max(0.0, min(1.0, ((pxs - axs) * dx + (py - ay) * dy) / length2))
    cx, cy = axs + t * dx, ay + t * dy
    return math.hypot(pxs - cx, py - cy)


def _clip_ring_bbox(ring, west, south, east, north):
    """Clip one linear ring to a convex lon/lat bbox (Sutherland-Hodgman)."""

    def clip(points, inside, intersection):
        if not points:
            return []
        output = []
        previous = points[-1]
        previous_inside = inside(previous)
        for current in points:
            current_inside = inside(current)
            if current_inside:
                if not previous_inside:
                    output.append(intersection(previous, current))
                output.append(current)
            elif previous_inside:
                output.append(intersection(previous, current))
            previous = current
            previous_inside = current_inside
        return output

    def mix(a, b, fixed, axis):
        other_axis = 1 - axis
        denominator = b[axis] - a[axis]
        if denominator == 0:
            return (fixed, a[other_axis]) if axis == 0 else (a[other_axis], fixed)
        fraction = (fixed - a[axis]) / denominator
        other = a[other_axis] + fraction * (b[other_axis] - a[other_axis])
        return (fixed, other) if axis == 0 else (other, fixed)

    points = list(ring)
    points = clip(points, lambda p: p[0] >= west, lambda a, b: mix(a, b, west, 0))
    points = clip(points, lambda p: p[0] <= east, lambda a, b: mix(a, b, east, 0))
    points = clip(points, lambda p: p[1] >= south, lambda a, b: mix(a, b, south, 1))
    points = clip(points, lambda p: p[1] <= north, lambda a, b: mix(a, b, north, 1))
    return points



class Footprint(object):
    """Validated GeoJSON Polygon/MultiPolygon with validation-oriented queries."""

    def __init__(self, polygons):
        if not polygons:
            raise GeometryError("footprint has no polygon members")
        self.polygons = []
        for polygon in polygons:
            if not isinstance(polygon, list) or not polygon:
                raise GeometryError("polygon must contain an exterior ring")
            exterior = _ring(polygon[0])
            holes = tuple(_ring(ring) for ring in polygon[1:])
            self.polygons.append((exterior, holes))
        self.polygons = tuple(self.polygons)
        xs = []
        ys = []
        self.edges = []
        for polygon_index, (exterior, holes) in enumerate(self.polygons):
            for ring in (exterior,) + holes:
                for a, b in zip(ring, ring[1:] + ring[:1]):
                    if a == b:
                        continue
                    minx, maxx = min(a[0], b[0]), max(a[0], b[0])
                    miny, maxy = min(a[1], b[1]), max(a[1], b[1])
                    self.edges.append((a, b, minx, miny, maxx, maxy, polygon_index))
                    xs.extend((a[0], b[0]))
                    ys.extend((a[1], b[1]))
        if not self.edges:
            raise GeometryError("footprint has no usable ring edges")
        self.bounds = (min(xs), min(ys), max(xs), max(ys))
        width = max(self.bounds[2] - self.bounds[0], 1e-6)
        height = max(self.bounds[3] - self.bounds[1], 1e-6)
        self._cell = max(width, height) / 256.0
        self._edge_index = {}
        self._y_index = {}
        self._y_cell = max(height / 256.0, 1e-9)
        for index, edge in enumerate(self.edges):
            _a, _b, minx, miny, maxx, maxy, _polygon_index = edge
            ix0 = int(math.floor((minx - self.bounds[0]) / self._cell))
            ix1 = int(math.floor((maxx - self.bounds[0]) / self._cell))
            iy0 = int(math.floor((miny - self.bounds[1]) / self._cell))
            iy1 = int(math.floor((maxy - self.bounds[1]) / self._cell))
            for ix in range(ix0, ix1 + 1):
                for iy in range(iy0, iy1 + 1):
                    self._edge_index.setdefault((ix, iy), []).append(index)
            y0 = int(math.floor((miny - self.bounds[1]) / self._y_cell))
            y1 = int(math.floor((maxy - self.bounds[1]) / self._y_cell))
            for iy in range(y0, y1 + 1):
                self._y_index.setdefault(iy, []).append(index)

    @classmethod
    def from_geojson(cls, geometry):
        if not isinstance(geometry, dict):
            raise GeometryError("footprint must be a GeoJSON geometry object")
        geometry_type = geometry.get("type")
        coordinates = geometry.get("coordinates")
        if geometry_type == "Polygon":
            footprint = cls([coordinates])
        elif geometry_type == "MultiPolygon":
            footprint = cls(coordinates)
        else:
            raise GeometryError("footprint must be a Polygon or MultiPolygon, got %r" % geometry_type)
        footprint.geojson = geometry
        return footprint

    def _candidate_edges(self, west, south, east, north):
        pad = self._cell * 1e-9
        ix0 = int(math.floor((west - self.bounds[0] - pad) / self._cell))
        ix1 = int(math.floor((east - self.bounds[0] + pad) / self._cell))
        iy0 = int(math.floor((south - self.bounds[1] - pad) / self._cell))
        iy1 = int(math.floor((north - self.bounds[1] + pad) / self._cell))
        seen = set()
        for ix in range(ix0, ix1 + 1):
            for iy in range(iy0, iy1 + 1):
                for index in self._edge_index.get((ix, iy), ()):
                    if index not in seen:
                        seen.add(index)
                        yield self.edges[index]

    def point_on_boundary(self, lon, lat):
        eps = 1e-11
        point = (lon, lat)
        for a, b, _minx, _miny, _maxx, _maxy, _pi in self._candidate_edges(
                lon - eps, lat - eps, lon + eps, lat + eps):
            if _point_on_segment(point, a, b):
                return True
        return False

    def point_strictly_inside(self, lon, lat):
        return self.contains_point(lon, lat) and not self.point_on_boundary(lon, lat)

    def contains_point(self, lon, lat):
        """Return True for interior or boundary points, False inside holes."""
        if not (self.bounds[0] <= lon <= self.bounds[2] and
                self.bounds[1] <= lat <= self.bounds[3]):
            return False

        # Boundary probes are measure-zero for generated samples, but tile corners
        # can land exactly on simple synthetic test geometry.  The spatial edge
        # index avoids scanning every ring vertex for this inclusive check.
        if self.point_on_boundary(lon, lat):
            return True

        # Ray casting over every exterior and hole ring together gives the same
        # even-odd result for valid GeoJSON polygons: hole crossings toggle the
        # point back outside.  Indexing edges by latitude avoids an O(ring
        # vertices) scan for every tile corner in large archives.
        y_index = int(math.floor((lat - self.bounds[1]) / self._y_cell))
        inside = False
        for index in self._y_index.get(y_index, ()):
            a, b, _minx, miny, _maxx, maxy, _pi = self.edges[index]
            ax, ay = a
            bx, by = b
            if ay == by or lat < miny or lat > maxy:
                continue
            if (ay > lat) != (by > lat):
                x_cross = (bx - ax) * (lat - ay) / (by - ay) + ax
                if lon < x_cross:
                    inside = not inside
        return inside

    def distance_to_boundary(self, lon, lat):
        pad = max(self._cell, 0.001)
        best = float("inf")
        for a, b, _minx, _miny, _maxx, _maxy, _pi in self._candidate_edges(
                lon - pad, lat - pad, lon + pad, lat + pad):
            best = min(best, _segment_distance_degrees((lon, lat), a, b))
        return best

    def covers_point(self, lon, lat, tolerance_degrees=0.0):
        if self.contains_point(lon, lat):
            return True
        return tolerance_degrees > 0 and self.distance_to_boundary(lon, lat) <= tolerance_degrees

    def intersects_bbox(self, west, south, east, north):
        """Inclusive intersection test for a lon/lat axis-aligned tile bbox."""
        fw, fs, fe, fn = self.bounds
        if east < fw or west > fe or north < fs or south > fn:
            return False
        corners = ((west, south), (west, north), (east, south), (east, north))
        if any(self.contains_point(lon, lat) for lon, lat in corners):
            return True
        for a, b, minx, miny, maxx, maxy, _pi in self._candidate_edges(west, south, east, north):
            if maxx < west or minx > east or maxy < south or miny > north:
                continue
            if _segment_intersects_bbox(a, b, west, south, east, north):
                return True
        return False

    def bbox_intersection_area(self, west, south, east, north):
        """Approximate planar intersection area by clipping each ring to the bbox."""
        if not self.intersects_bbox(west, south, east, north):
            return 0.0
        area = 0.0
        for exterior, holes in self.polygons:
            clipped = _clip_ring_bbox(exterior, west, south, east, north)
            exterior_area = _ring_area(clipped)
            if exterior_area == 0.0:
                continue
            hole_area = 0.0
            for hole in holes:
                hole_area += _ring_area(_clip_ring_bbox(hole, west, south, east, north))
            area += max(0.0, exterior_area - hole_area)
        return area

    def intersects_bbox_area(self, west, south, east, north):
        """Return True when bbox overlap has positive area, not only a point/edge touch."""
        if not self.intersects_bbox(west, south, east, north):
            return False
        width = east - west
        height = north - south
        scale = max(width, height, 1e-12)
        inset = max(scale * 1e-9, 1e-12)

        # Strictly interior reference points prove positive-area overlap without
        # clipping every boundary tile.  Center/edge midpoint checks also cover
        # the common case where a polygon boundary is exactly tile-aligned.
        probes = ((west, south), (west, north), (east, south), (east, north),
                  ((west + east) / 2.0, (south + north) / 2.0),
                  ((west + east) / 2.0, south), ((west + east) / 2.0, north),
                  (west, (south + north) / 2.0), (east, (south + north) / 2.0))
        if any(self.point_strictly_inside(lon, lat) for lon, lat in probes):
            return True

        # A polygon vertex strictly inside the tile, or a boundary segment
        # crossing the tile interior, also proves positive-area overlap.  These
        # cheap predicates keep exact clipping limited to rare boundary-aligned
        # ambiguous tiles.
        inner_west = west + inset
        inner_south = south + inset
        inner_east = east - inset
        inner_north = north - inset
        for a, b, minx, miny, maxx, maxy, _pi in self._candidate_edges(west, south, east, north):
            if maxx < west or minx > east or maxy < south or miny > north:
                continue
            for point in (a, b):
                if west < point[0] < east and south < point[1] < north:
                    return True
            if (inner_west < inner_east and inner_south < inner_north and
                    _segment_intersects_bbox(a, b, inner_west, inner_south, inner_east, inner_north)):
                return True

        tile_area = max(width * height, 1e-24)
        return self.bbox_intersection_area(west, south, east, north) > tile_area * 1e-12

    def scanline_intervals(self, orientation, fixed, polygon_index=None):
        """Return interior coordinate intervals along a horizontal/vertical line.

        orientation='horizontal': fixed is latitude and intervals are lon ranges.
        orientation='vertical': fixed is longitude and intervals are lat ranges.
        When polygon_index is supplied, only that MultiPolygon member contributes
        crossings, so disconnected members do not contaminate each other's labels.
        """
        if orientation not in ("horizontal", "vertical"):
            raise ValueError("orientation must be horizontal or vertical")
        hits = []
        for a, b, _minx, _miny, _maxx, _maxy, _pi in self.edges:
            if polygon_index is not None and _pi != polygon_index:
                continue
            ax, ay = a
            bx, by = b
            if orientation == "horizontal":
                av, bv = ay, by
                ao, bo = ax, bx
            else:
                av, bv = ax, bx
                ao, bo = ay, by
            if av == bv:
                continue
            if (av <= fixed < bv) or (bv <= fixed < av):
                fraction = (fixed - av) / (bv - av)
                hits.append(ao + fraction * (bo - ao))
        hits.sort()
        deduped = []
        for value in hits:
            if not deduped or not _close(value, deduped[-1]):
                deduped.append(value)
        intervals = []
        for start, end in zip(deduped, deduped[1:]):
            if end - start <= 1e-12:
                continue
            middle = (start + end) / 2.0
            if orientation == "horizontal":
                lon, lat = middle, fixed
            else:
                lon, lat = fixed, middle
            if self.contains_point(lon, lat):
                intervals.append((start, end))
        return intervals

    def interior_samples(self, target_count):
        """Deterministically sample interior transects across every polygon member.

        Horizontal and vertical scanlines are placed within each polygon's own
        envelope.  Every interior interval (including holes and disconnected
        members) contributes points away from interval endpoints; a large result
        is then evenly thinned to target_count.
        """
        if target_count < 1:
            raise ValueError("target_count must be positive")
        fractions = (0.17, 0.31, 0.47, 0.63, 0.79, 0.91)
        point_fractions = (0.2, 0.35, 0.5, 0.65, 0.8)
        candidates = []
        seen = set()
        for polygon_index, (exterior, _holes) in enumerate(self.polygons):
            xs = [point[0] for point in exterior]
            ys = [point[1] for point in exterior]
            west, east = min(xs), max(xs)
            south, north = min(ys), max(ys)
            for orientation in ("horizontal", "vertical"):
                for line_index, fraction in enumerate(fractions):
                    if orientation == "horizontal":
                        fixed = south + fraction * (north - south)
                    else:
                        fixed = west + fraction * (east - west)
                    intervals = self.scanline_intervals(orientation, fixed, polygon_index)
                    for interval_index, (start, end) in enumerate(intervals):
                        for point_fraction in point_fractions:
                            varying = start + point_fraction * (end - start)
                            if orientation == "horizontal":
                                lon, lat = varying, fixed
                            else:
                                lon, lat = fixed, varying
                            key = (round(lon, 10), round(lat, 10))
                            if key in seen or not self.contains_point(lon, lat):
                                continue
                            seen.add(key)
                            candidates.append({
                                "lon": lon,
                                "lat": lat,
                                "polygon": polygon_index,
                                "transect": "p%d-%s%d-i%d" % (
                                    polygon_index, orientation[0], line_index, interval_index),
                                "position": point_fraction,
                            })
        if not candidates:
            raise GeometryError("could not place any interior scanline samples inside footprint")
        if len(candidates) <= target_count:
            return candidates

        # Thin the deterministic scanline candidates, but retain at least one
        # probe per polygon member whenever target_count permits it.  Plain
        # endpoint-to-endpoint thinning can skip a small disconnected member
        # sandwiched between two larger members.
        by_member = {}
        for index, candidate in enumerate(candidates):
            by_member.setdefault(candidate["polygon"], []).append(index)
        members = sorted(by_member)
        if target_count < len(members):
            if target_count == 1:
                members = [members[len(members) // 2]]
            else:
                members = sorted({members[int(round(i * (len(members) - 1) / float(target_count - 1)))]
                                  for i in range(target_count)})
        indexes = set()
        for member in members:
            choices = by_member[member]
            indexes.add(choices[len(choices) // 2])

        even_indexes = {len(candidates) // 2} if target_count == 1 else {
            int(round(i * (len(candidates) - 1) / float(target_count - 1)))
            for i in range(target_count)
        }
        for index in sorted(even_indexes):
            if len(indexes) >= target_count:
                break
            indexes.add(index)
        cursor = 0
        while len(indexes) < target_count and cursor < len(candidates):
            indexes.add(cursor)
            cursor += 1
        return [candidates[index] for index in sorted(indexes)[:target_count]]


def rectangle_from(value):
    """Parse west,south,east,north from a CSV string, sequence, or coverage object."""
    if isinstance(value, str):
        parts = [float(part) for part in value.split(",")]
    elif isinstance(value, dict):
        parts = [float(value[key]) for key in ("west", "south", "east", "north")]
    else:
        parts = [float(part) for part in value]
    if len(parts) != 4:
        raise GeometryError("rectangle must have west,south,east,north")
    west, south, east, north = parts
    if not all(math.isfinite(part) for part in parts) or not (west < east and south < north):
        raise GeometryError("invalid rectangular envelope")
    return west, south, east, north
