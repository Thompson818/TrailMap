"""Parallel OSM index extraction for route-catalog generation.

This is a prototype build tool. It reuses the pinned Geofabrik PBF already used
by the map pipeline and produces a small, cacheable regional index containing
full-resolution ways, named anchor candidates, and hiking-route relations.
"""
from __future__ import annotations

import gzip
import json
import pickle
import struct
import tempfile
import time
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import osmium

TRAILS = {'path', 'footway', 'track', 'bridleway', 'steps', 'pedestrian', 'cycleway'}
ROADS = {'living_street', 'service', 'residential', 'unclassified', 'tertiary',
         'secondary', 'primary', 'road'}
ROUTE_TYPES = {'hiking', 'foot'}


def pbf_shards(path: Path, directory: Path, workers: int):
    """Copy whole PBF blobs at framing boundaries for parallel scans.

    Kept in sync with the implementation in build_tahoe_development.py.
    """
    threshold = (path.stat().st_size + workers - 1) // workers
    outputs = []
    directory.mkdir(parents=True, exist_ok=True)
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
                    raise ValueError('Unsupported PBF header')
            if length is None or not 0 < length <= 32_000_000:
                raise ValueError('Invalid PBF blob')
            data = stream.read(length)
            if len(data) != length:
                raise ValueError('Truncated PBF blob')
            return size + header + data

        header = blob()
        if header is None:
            raise ValueError('Empty PBF source')
        payload = blob()
        while payload is not None:
            shard = directory / f'shard-{len(outputs):02d}.osm.pbf'
            with shard.open('wb') as file:
                file.write(header)
                while payload is not None and file.tell() < threshold:
                    file.write(payload)
                    payload = blob()
            outputs.append(shard)
    return outputs


def scan_nodes(shard: str, bbox):
    west, south, east, north = bbox
    nodes = {}
    pois = []
    scanned = 0
    for node in osmium.FileProcessor(shard, osmium.osm.NODE):
        scanned += 1
        if not node.location.valid():
            continue
        lon, lat = node.location.lon, node.location.lat
        if not (west <= lon <= east and south <= lat <= north):
            continue
        nodes[node.id] = (round(lon, 7), round(lat, 7))
        tags = dict(node.tags)
        if (tags.get('name') or tags.get('highway') == 'trailhead' or
                tags.get('natural') in ('peak', 'water', 'saddle', 'waterfall') or
                tags.get('waterway') == 'waterfall' or tags.get('tourism') in ('camp_site', 'viewpoint', 'information')):
            pois.append({'id': node.id, 'lon': round(lon, 7), 'lat': round(lat, 7), 'tags': tags})
    return nodes, pois, scanned


def scan_ways_relations(shard: str, node_ids):
    ways = {}
    relations = {}
    scanned_ways = 0
    scanned_relations = 0
    entities = osmium.osm.WAY | osmium.osm.RELATION
    for obj in osmium.FileProcessor(shard, entities):
        if isinstance(obj, osmium.osm.Way):
            scanned_ways += 1
            refs = [node.ref for node in obj.nodes]
            if not refs or not any(ref in node_ids for ref in refs):
                continue
            tags = dict(obj.tags)
            # Retain all intersecting ways. The routing builder applies the
            # permission/highway filter later; this keeps route relations and
            # anchor matching from losing context because of an early filter.
            ways[obj.id] = {
                'refs': refs,
                'tags': tags,
                'version': obj.version,
                'timestamp': str(obj.timestamp),
            }
        elif isinstance(obj, osmium.osm.Relation):
            scanned_relations += 1
            tags = dict(obj.tags)
            if tags.get('type') == 'route' and tags.get('route') in ROUTE_TYPES:
                relations[obj.id] = {
                    'tags': tags,
                    'members': [{'type': member.type, 'ref': member.ref, 'role': member.role}
                                for member in obj.members],
                    'version': obj.version,
                    'timestamp': str(obj.timestamp),
                }
    return ways, relations, scanned_ways, scanned_relations


def load_index(path: Path):
    with gzip.open(path, 'rb') as stream:
        return pickle.load(stream)


def build_index(pbf: Path, bbox, output: Path, workers: int = 8, refresh: bool = False):
    """Build or load a cached regional OSM index.

    Returns `(index, metrics)`. The cache is keyed by source path/size/mtime,
    bbox, and a schema version. Cache validation deliberately avoids hashing the
    1.3 GB source on every warm run.
    """
    output.parent.mkdir(parents=True, exist_ok=True)
    stat = pbf.stat()
    key = {
        'schemaVersion': 1,
        'source': str(pbf),
        'sourceBytes': stat.st_size,
        'sourceMtimeNs': stat.st_mtime_ns,
        'bbox': list(bbox),
    }
    if output.exists() and not refresh:
        try:
            cached = load_index(output)
            if cached.get('key') == key:
                return cached, {'cache': 'hit', 'seconds': 0.0}
        except Exception:
            pass

    started = time.perf_counter()
    timings = {}
    with tempfile.TemporaryDirectory(prefix='trailmap-route-osm-') as temporary:
        stage = time.perf_counter()
        shards = pbf_shards(pbf, Path(temporary), workers)
        timings['shard_copy_seconds'] = time.perf_counter() - stage

        stage = time.perf_counter()
        nodes = {}
        pois = []
        scanned_nodes = 0
        with ProcessPoolExecutor(max_workers=workers) as pool:
            for part_nodes, part_pois, scanned in pool.map(scan_nodes, [str(p) for p in shards], [bbox] * len(shards)):
                nodes.update(part_nodes)
                pois.extend(part_pois)
                scanned_nodes += scanned
        timings['node_scan_seconds'] = time.perf_counter() - stage

        stage = time.perf_counter()
        node_ids = set(nodes)
        ways = {}
        relations = {}
        scanned_ways = 0
        scanned_relations = 0
        with ProcessPoolExecutor(max_workers=workers) as pool:
            args = [(str(p), node_ids) for p in shards]
            # The node-id set is large enough that starmap chunking is useful.
            for part_ways, part_relations, way_count, relation_count in pool.starmap(scan_ways_relations, args):
                ways.update(part_ways)
                relations.update(part_relations)
                scanned_ways += way_count
                scanned_relations += relation_count
        timings['way_relation_scan_seconds'] = time.perf_counter() - stage

    stage = time.perf_counter()
    way_relation_ids = {}
    relevant_relations = {}
    for relation_id, relation in relations.items():
        retained = []
        for member in relation['members']:
            if member['type'] == 'w' and member['ref'] in ways:
                retained.append(member['ref'])
                way_relation_ids.setdefault(member['ref'], set()).add(relation_id)
        if retained:
            relation['retainedWayCount'] = len(retained)
            relevant_relations[relation_id] = relation

    index = {
        'key': key,
        'bbox': list(bbox),
        'nodes': nodes,
        'pois': pois,
        'ways': ways,
        'relations': relevant_relations,
        'wayRelations': {str(way_id): sorted(ids) for way_id, ids in way_relation_ids.items()},
        'source': {
            'path': str(pbf),
            'attribution': '© OpenStreetMap contributors',
            'license': 'ODbL-1.0',
        },
        'scanCounts': {
            'nodes': scanned_nodes,
            'ways': scanned_ways,
            'relations': scanned_relations,
            'retainedNodes': len(nodes),
            'retainedWays': len(ways),
            'relevantRelations': len(relevant_relations),
            'pois': len(pois),
        },
    }
    with gzip.open(output, 'wb') as stream:
        pickle.dump(index, stream, protocol=4)
    timings['write_seconds'] = time.perf_counter() - stage
    timings['total_seconds'] = time.perf_counter() - started
    metrics = {'cache': 'miss', 'seconds': timings['total_seconds'], 'timings': timings,
               'counts': index['scanCounts'], 'outputBytes': output.stat().st_size}
    return index, metrics
