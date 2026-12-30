"""Small source-aware hiking network and shortest-path assembler."""
from __future__ import annotations

import heapq
import math
from collections import defaultdict

EARTH_RADIUS_METERS = 6_371_000.0
TRAILS = {'path', 'footway', 'track', 'bridleway', 'steps', 'pedestrian', 'cycleway'}
ROADS = {'living_street', 'service', 'residential', 'unclassified', 'tertiary',
         'secondary', 'primary', 'road'}
MAIN_ROLES = {'', 'main', 'forward', 'backward'}
CLOSED_TRAIL_INFRASTRUCTURE = TRAILS


def haversine(a, b):
    lat1 = math.radians(a[1])
    lat2 = math.radians(b[1])
    dlat = lat2 - lat1
    dlon = math.radians(b[0] - a[0])
    h = math.sin(dlat / 2) ** 2 + math.cos(lat1) * math.cos(lat2) * math.sin(dlon / 2) ** 2
    return 2 * EARTH_RADIUS_METERS * math.asin(math.sqrt(min(1.0, max(0.0, h))))


def line_length(line):
    return sum(haversine(a, b) for a, b in zip(line, line[1:]))


class NoPathError(ValueError):
    pass


class TrailNetwork:
    def __init__(self, index):
        self.coords = index['nodes']
        self.edges = []
        self.adjacency = defaultdict(list)
        self.stats = {'ways': 0, 'segments': 0, 'skippedPermission': 0,
                      'skippedGeometry': 0, 'skippedHighway': 0}
        self.grid = defaultdict(list)
        self.grid_cell_degrees = 0.001

        main_way_relations = defaultdict(set)
        relation_names = {}
        for relation_id, relation in index['relations'].items():
            relation_names[relation_id] = relation['tags'].get('name', str(relation_id))
            for member in relation['members']:
                if member['type'] == 'w' and member['role'] in MAIN_ROLES:
                    main_way_relations[member['ref']].add(relation_id)
        self.relation_names = relation_names

        for way_id, way in index['ways'].items():
            tags = way['tags']
            highway = tags.get('highway')
            if highway not in TRAILS | ROADS:
                self.stats['skippedHighway'] += 1
                continue
            foot_override = tags.get('foot') in ('yes', 'designated', 'permissive')
            closed_trail_infrastructure = (tags.get('access') == 'no' and
                                       highway in CLOSED_TRAIL_INFRASTRUCTURE)
            permitted = (tags.get('foot') not in ('no', 'private') and
                         (tags.get('access') not in ('no', 'private') or
                          foot_override or closed_trail_infrastructure) and
                         tags.get('construction') is None)
            if not permitted:
                self.stats['skippedPermission'] += 1
                continue
            self.stats['ways'] += 1
            # Vehicle one-way restrictions do not constrain pedestrian routing;
            # only an explicit foot override can make a way directional here.
            oneway = tags.get('oneway:foot')
            refs = way['refs']
            relations = set(main_way_relations.get(way_id, ()))
            for first, second in zip(refs, refs[1:]):
                if first == second or first not in self.coords or second not in self.coords:
                    self.stats['skippedGeometry'] += 1
                    continue
                ca = self.coords[first]
                cb = self.coords[second]
                if ca == cb:
                    self.stats['skippedGeometry'] += 1
                    continue
                edge_id = len(self.edges)
                edge = {
                    'id': edge_id,
                    'a': first,
                    'b': second,
                    'wayId': way_id,
                    'name': tags.get('name'),
                    'highway': highway,
                    'relations': relations,
                    'meters': haversine(ca, cb),
                    'forward': oneway != '-1',
                    'backward': oneway not in ('yes', '1', 'true'),
                    'tags': {key: tags[key] for key in ('access', 'foot', 'sac_scale', 'surface', 'trail_visibility') if key in tags},
                }
                self.edges.append(edge)
                self.adjacency[first].append(edge_id)
                self.adjacency[second].append(edge_id)
                self.stats['segments'] += 1

        for node in self.adjacency:
            lon, lat = self.coords[node]
            self.grid[(math.floor(lon / self.grid_cell_degrees),
                       math.floor(lat / self.grid_cell_degrees))].append(node)

    def edge_matches(self, edge, relation_id=None):
        return relation_id is None or relation_id in edge['relations']

    def traversable(self, edge, from_node):
        if from_node == edge['a']:
            return edge['forward'], edge['b']
        if from_node == edge['b']:
            return edge['backward'], edge['a']
        return False, None

    def snap(self, coordinate, relation_id=None, max_meters=250.0):
        best = None
        best_distance = None
        lon, lat = coordinate
        # At Yosemite latitudes 0.001 degrees is about 88 m east-west and
        # 111 m north-south. Padding the cell window by the snap radius keeps
        # snapping interactive even on the complete long-distance-route cache.
        lon_pad = max_meters / max(1.0, 111_320.0 * math.cos(math.radians(lat))) / self.grid_cell_degrees
        lat_pad = max_meters / 110_574.0 / self.grid_cell_degrees
        cx = math.floor(lon / self.grid_cell_degrees)
        cy = math.floor(lat / self.grid_cell_degrees)
        xpad = int(math.ceil(lon_pad)) + 1
        ypad = int(math.ceil(lat_pad)) + 1
        for cell_x in range(cx - xpad, cx + xpad + 1):
            for cell_y in range(cy - ypad, cy + ypad + 1):
                for node in self.grid.get((cell_x, cell_y), ()):
                    if relation_id is not None and not any(
                            relation_id in self.edges[edge_id]['relations']
                            for edge_id in self.adjacency[node]):
                        continue
                    distance = haversine(coordinate, self.coords[node])
                    if best_distance is None or distance < best_distance:
                        best = node
                        best_distance = distance
        if best is None or best_distance > max_meters:
            raise NoPathError(f'no network node within {max_meters:.0f} m of anchor {coordinate}')
        return {'node': best, 'coordinate': self.coords[best], 'snapDistanceMeters': best_distance}

    def shortest_path(self, start_node, end_node, relation_id=None, prefer_relation_id=None,
                      nonpreferred_factor=4.0):
        if start_node == end_node:
            return {'nodes': [start_node], 'steps': [], 'cost': 0.0}
        distances = {start_node: 0.0}
        previous = {}
        target = self.coords[end_node]

        def heuristic(node):
            return haversine(self.coords[node], target)

        # A* is important on compact region graphs with hundreds of thousands of
        # nodes. Straight-line distance is admissible because every physical edge
        # costs at least its geographic length; relation preference multipliers
        # are >= 1, so they cannot make the true cost lower than that bound.
        heap = [(heuristic(start_node), 0.0, start_node)]
        visited = set()
        while heap:
            _priority, cost, node = heapq.heappop(heap)
            if node in visited:
                continue
            visited.add(node)
            if node == end_node:
                break
            for edge_id in self.adjacency.get(node, ()):
                edge = self.edges[edge_id]
                if not self.edge_matches(edge, relation_id):
                    continue
                allowed, other = self.traversable(edge, node)
                if not allowed:
                    continue
                factor = 1.0
                if prefer_relation_id is not None and prefer_relation_id not in edge['relations']:
                    factor = nonpreferred_factor
                new_cost = cost + edge['meters'] * factor
                if new_cost < distances.get(other, float('inf')):
                    distances[other] = new_cost
                    previous[other] = (node, edge_id)
                    heapq.heappush(heap, (new_cost + heuristic(other), new_cost, other))
        if end_node not in previous:
            raise NoPathError(f'no path between network nodes {start_node} and {end_node}')

        reverse_steps = []
        node = end_node
        while node != start_node:
            prior, edge_id = previous[node]
            reverse_steps.append((prior, node, edge_id))
            node = prior
        reverse_steps.reverse()
        nodes = [start_node] + [to_node for _, to_node, _ in reverse_steps]
        return {'nodes': nodes, 'steps': reverse_steps, 'cost': distances[end_node]}

    def geometry_for_path(self, path):
        coordinates = []
        used_ways = []
        used_relations = set()
        oneway_conflicts = 0
        for from_node, to_node, edge_id in path['steps']:
            edge = self.edges[edge_id]
            if edge['wayId'] not in used_ways:
                used_ways.append(edge['wayId'])
            used_relations.update(edge['relations'])
            ca = self.coords[edge['a']]
            cb = self.coords[edge['b']]
            pair = [ca, cb] if from_node == edge['a'] else [cb, ca]
            if coordinates and coordinates[-1] == pair[0]:
                coordinates.append(pair[1])
            elif not coordinates:
                coordinates.extend(pair)
            else:
                # This should not happen for a node path; keep it explicit in validation.
                coordinates.extend(pair)
        return {
            'coordinates': [[round(x, 7), round(y, 7)] for x, y in coordinates],
            'wayIds': used_ways,
            'relationIds': sorted(used_relations),
            'onewayConflicts': oneway_conflicts,
        }

    def route_between(self, start_coordinate, end_coordinate, relation_id=None,
                      prefer_relation_id=None, snap_meters=250.0):
        start = self.snap(start_coordinate, relation_id=relation_id, max_meters=snap_meters)
        end = self.snap(end_coordinate, relation_id=relation_id, max_meters=snap_meters)
        path = self.shortest_path(start['node'], end['node'], relation_id=relation_id,
                                  prefer_relation_id=prefer_relation_id)
        result = self.geometry_for_path(path)
        result['lengthMeters'] = line_length(result['coordinates'])
        result['startSnap'] = start
        result['endSnap'] = end
        result['pathCost'] = path['cost']
        return result
