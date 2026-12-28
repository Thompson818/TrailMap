"""Compact an existing Tahoe development pack in place.

Reads the legacy artifacts produced by build_tahoe_development.py and replaces
them with the smaller shared formats used by the iOS app and web tooling:

* elevation.sqlite blocks compressed with zlib (schema stays compatible)
* graph.json replaced by graph.sqlite with deduplicated undirected edges,
  micro-degree node coordinates, and a 0.001 degree edgeCells index
* places.json replaced by places.sqlite with a normalized prefix index
* coverage.json and catalog.json metadata for hosted distribution
"""
import argparse
import datetime as dt
import hashlib
import json
import math
import os
import sqlite3
import tempfile
import unicodedata
import zlib
from pathlib import Path

CELL_DEGREES = 0.001
EDGE_CELL_MARGIN_DEGREES = 0.0
EARTH_RADIUS_METERS = 6_371_000.0


def sha256(path):
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def dump(path, value):
    path.write_text(json.dumps(value, separators=(',', ':'), sort_keys=True) + '\n')


def replace_database(tmp: Path, target: Path):
    os.replace(tmp, target)


def compact_elevation(pack: Path):
    source = pack / 'elevation.sqlite'
    if not source.is_file():
        raise FileNotFoundError(source)
    tmp = pack / 'elevation.compact.sqlite'
    tmp.unlink(missing_ok=True)

    reader = sqlite3.connect(f'file:{source}?mode=ro', uri=True)
    try:
        grid_columns = [row[1] for row in reader.execute('PRAGMA table_info(grid)')]
        grid = reader.execute('SELECT * FROM grid WHERE id=1').fetchone()
        blocks = reader.execute(
            'SELECT blockX,blockY,data FROM blocks WHERE gridID=1 ORDER BY blockY,blockX'
        ).fetchall()
    finally:
        reader.close()
    if grid is None or not blocks:
        raise ValueError('elevation.sqlite is missing grid or block data')

    writer = sqlite3.connect(tmp)
    try:
        writer.executescript('''
            CREATE TABLE grid(id INTEGER PRIMARY KEY, west REAL, north REAL, stepLon REAL,
                stepLat REAL, columns INTEGER, rows INTEGER, encoding TEXT, horizontalCRS TEXT,
                verticalDatum TEXT, noData INTEGER, sourceRevision TEXT);
            CREATE TABLE blocks(gridID INTEGER, blockX INTEGER, blockY INTEGER, encoding TEXT,
                data BLOB, PRIMARY KEY(gridID,blockX,blockY)) WITHOUT ROWID;
        ''')
        writer.execute('INSERT INTO grid VALUES(?,?,?,?,?,?,?,?,?,?,?,?)', grid)
        raw_bytes = compressed_bytes = 0
        for block_x, block_y, data in blocks:
            compressor = zlib.compressobj(6, zlib.DEFLATED, -15)
            compressed = compressor.compress(data) + compressor.flush()
            if len(compressed) < len(data):
                writer.execute(
                    'INSERT INTO blocks VALUES(1,?,?,?,?)',
                    (block_x, block_y, 'deflate', compressed),
                )
                compressed_bytes += len(compressed)
            else:
                writer.execute(
                    'INSERT INTO blocks VALUES(1,?,?,?,?)',
                    (block_x, block_y, 'none', data),
                )
                compressed_bytes += len(data)
            raw_bytes += len(data)
        writer.commit()
        assert writer.execute('PRAGMA quick_check').fetchone() == ('ok',)
    finally:
        writer.close()
    replace_database(tmp, source)
    return {'blocks': len(blocks), 'rawBytes': raw_bytes, 'storedBytes': compressed_bytes}


def normalize_place(name):
    folded = unicodedata.normalize('NFKD', name)
    folded = ''.join(char for char in folded if not unicodedata.combining(char))
    return ' '.join(''.join(char.lower() if char.isalnum() else ' ' for char in folded).split())


def compact_places(pack: Path):
    source = pack / 'places.json'
    target = pack / 'places.sqlite'
    tmp = pack / 'places.compact.sqlite'
    tmp.unlink(missing_ok=True)
    places = []
    if source.is_file():
        places = json.loads(source.read_text())
    writer = sqlite3.connect(tmp)
    try:
        writer.executescript('''
            CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
            CREATE TABLE places(id INTEGER PRIMARY KEY, name TEXT NOT NULL,
                normalized TEXT NOT NULL, lon REAL NOT NULL, lat REAL NOT NULL);
            CREATE INDEX places_normalized ON places(normalized);
            CREATE INDEX places_name ON places(name);
        ''')
        writer.execute("INSERT INTO meta VALUES('schemaVersion','1')")
        rows = []
        for place in places:
            name = str(place.get('name', '')).strip()
            coordinate = place.get('coordinate', [])
            if name and len(coordinate) == 2:
                rows.append((name, normalize_place(name), float(coordinate[0]), float(coordinate[1])))
        writer.executemany('INSERT INTO places(name,normalized,lon,lat) VALUES(?,?,?,?)', rows)
        writer.commit()
        assert writer.execute('PRAGMA quick_check').fetchone() == ('ok',)
    finally:
        writer.close()
    replace_database(tmp, target)
    source.unlink(missing_ok=True)
    return {'places': len(rows)}


def haversine(a, b):
    lat1, lat2 = math.radians(a[1]), math.radians(b[1])
    dlat = lat2 - lat1
    dlon = math.radians(b[0] - a[0])
    h = math.sin(dlat / 2) ** 2 + math.cos(lat1) * math.cos(lat2) * math.sin(dlon / 2) ** 2
    return 2 * EARTH_RADIUS_METERS * math.asin(math.sqrt(min(1.0, max(0.0, h))))


def compact_graph(pack: Path, manifest):
    source = pack / 'graph.json'
    target = pack / 'graph.sqlite'
    tmp = pack / 'graph.compact.sqlite'
    tmp.unlink(missing_ok=True)
    document = json.loads(source.read_text())
    nodes = document['nodes']
    directed = document['edges']
    if not nodes or not directed:
        raise ValueError('graph.json is empty')

    physical = {}
    for edge in directed:
        if len(edge) != 2:
            continue
        a, b = int(edge[0]), int(edge[1])
        if not (0 <= a < len(nodes) and 0 <= b < len(nodes)) or a == b:
            continue
        low, high = (a, b) if a < b else (b, a)
        key = (low, high)
        flags = physical.get(key, 0)
        physical[key] = flags | (1 if a < b else 2)

    edges = sorted((a, b, flags) for (a, b), flags in physical.items())
    if len(edges) < 500:
        raise ValueError('graph.json has insufficient routable edges')

    writer = sqlite3.connect(tmp)
    try:
        writer.executescript(f'''
            CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
            CREATE TABLE nodes(id INTEGER PRIMARY KEY, lonMicro INTEGER NOT NULL,
                latMicro INTEGER NOT NULL);
            CREATE TABLE edges(id INTEGER PRIMARY KEY, a INTEGER NOT NULL, b INTEGER NOT NULL,
                flags INTEGER NOT NULL, meters REAL NOT NULL);
            CREATE TABLE edgeCells(cellX INTEGER NOT NULL, cellY INTEGER NOT NULL,
                edgeID INTEGER NOT NULL, PRIMARY KEY(cellX,cellY,edgeID)) WITHOUT ROWID;
        ''')
        meta = {
            'schemaVersion': '1',
            'regionID': manifest.get('regionID', ''),
            'revision': manifest.get('revision', ''),
            'west': str(manifest['coverage']['west']),
            'south': str(manifest['coverage']['south']),
            'east': str(manifest['coverage']['east']),
            'north': str(manifest['coverage']['north']),
            'cellDegrees': str(CELL_DEGREES),
            'nodeCount': str(len(nodes)),
            'physicalEdgeCount': str(len(edges)),
            'directedEdgeCount': str(len(directed)),
        }
        writer.executemany('INSERT INTO meta VALUES(?,?)', sorted(meta.items()))
        writer.executemany(
            'INSERT INTO nodes VALUES(?,?,?)',
            [(index, int(round(node[0] * 1_000_000)), int(round(node[1] * 1_000_000)))
             for index, node in enumerate(nodes)],
        )
        cell_rows = []
        edge_rows = []
        for edge_id, (a, b, flags) in enumerate(edges):
            pa, pb = nodes[a], nodes[b]
            edge_rows.append((edge_id, a, b, flags, haversine(pa, pb)))
            west = min(pa[0], pb[0]) - EDGE_CELL_MARGIN_DEGREES
            east = max(pa[0], pb[0]) + EDGE_CELL_MARGIN_DEGREES
            south = min(pa[1], pb[1]) - EDGE_CELL_MARGIN_DEGREES
            north = max(pa[1], pb[1]) + EDGE_CELL_MARGIN_DEGREES
            x0, x1 = math.floor(west / CELL_DEGREES), math.floor(east / CELL_DEGREES)
            y0, y1 = math.floor(south / CELL_DEGREES), math.floor(north / CELL_DEGREES)
            for cx in range(x0, x1 + 1):
                for cy in range(y0, y1 + 1):
                    cell_rows.append((cx, cy, edge_id))
        writer.executemany('INSERT INTO edges VALUES(?,?,?,?,?)', edge_rows)
        writer.executemany('INSERT INTO edgeCells VALUES(?,?,?)', cell_rows)
        writer.commit()
        assert writer.execute('PRAGMA quick_check').fetchone() == ('ok',)
    finally:
        writer.close()
    replace_database(tmp, target)
    source.unlink(missing_ok=True)
    return {'nodes': len(nodes), 'physicalEdges': len(edges), 'cells': len(cell_rows)}


def write_coverage(pack: Path, manifest):
    coverage = {
        'schemaVersion': 1,
        'regionID': manifest['regionID'],
        'revision': manifest['revision'],
        'bounds': [manifest['coverage']['west'], manifest['coverage']['south'],
                   manifest['coverage']['east'], manifest['coverage']['north']],
        'cellDegrees': CELL_DEGREES,
        'components': sorted({artifact['id'] for artifact in manifest['artifacts']}),
    }
    dump(pack / 'coverage.json', coverage)
    return coverage


def artifact_entry(role, filename, path, required=True, encoding='identity'):
    return {
        'id': role,
        'filename': filename,
        'bytes': path.stat().st_size,
        'downloadBytes': path.stat().st_size,
        'installedBytes': path.stat().st_size,
        'encoding': encoding,
        'sha256': sha256(path),
        'required': required,
    }


def write_catalog(pack: Path, manifest):
    roles = {
        'map': 'baseDocument',
        'terrain': 'terrain',
        'routing': 'routing',
        'search': 'places',
        'basemap': 'baseMap',
        'terrainTiles': 'terrainTiles',
        'coverage': 'coverage',
    }
    components = []
    for artifact in manifest['artifacts']:
        role = roles.get(artifact['id'], artifact['id'])
        components.append({
            'role': role,
            'filename': artifact['filename'],
            'url': '',
            'downloadBytes': artifact.get('downloadBytes', artifact['bytes']),
            'installedBytes': artifact.get('installedBytes', artifact['bytes']),
            'encoding': artifact.get('encoding', 'identity'),
            'sha256': artifact['sha256'],
            'required': artifact.get('required', True),
        })
    catalog = {
        'catalogVersion': 1,
        'generatedAt': dt.datetime.now(dt.timezone.utc).replace(microsecond=0).isoformat().replace('+00:00', 'Z'),
        'packFormat': 'stage-a-compact',
        'regions': [{
            'id': manifest['regionID'],
            'name': manifest['name'],
            'revision': manifest['revision'],
            'bounds': [manifest['coverage']['west'], manifest['coverage']['south'],
                       manifest['coverage']['east'], manifest['coverage']['north']],
            'minZoom': 10,
            'maxNativeZoom': 15,
            'styleID': 'trailmap-geojson-dev-v1',
            'sources': manifest.get('sources', []),
            'components': components,
        }],
    }
    dump(pack / 'catalog.json', catalog)
    return catalog


def compact_pack(pack: Path):
    pack = pack.resolve()
    manifest_path = pack / 'manifest.json'
    manifest = json.loads(manifest_path.read_text())
    if manifest.get('schemaVersion') != 1:
        raise ValueError('unsupported manifest schema')

    terrain_stats = compact_elevation(pack)
    place_stats = compact_places(pack)
    graph_stats = compact_graph(pack, manifest)

    artifact_specs = [
        ('map', 'Tahoe Desolation.pdf', True, 'identity'),
        ('terrain', 'elevation.sqlite', True, 'deflate-blocks'),
        ('routing', 'graph.sqlite', True, 'identity'),
        ('search', 'places.sqlite', True, 'identity'),
        ('basemap', 'base.pmtiles', False, 'identity'),
        ('terrainTiles', 'terrain.pmtiles', False, 'identity'),
        ('coverage', 'coverage.json', False, 'identity'),
    ]
    artifacts = []
    for role, filename, required, encoding in artifact_specs:
        path = pack / filename
        if not path.is_file():
            if required:
                raise FileNotFoundError(path)
            continue
        artifacts.append(artifact_entry(role, filename, path, required, encoding))
    manifest['artifacts'] = artifacts
    manifest['packFormat'] = 'stage-a-compact'
    dump(manifest_path, manifest)
    write_coverage(pack, manifest)
    write_catalog(pack, manifest)
    return {
        'terrain': terrain_stats,
        'places': place_stats,
        'graph': graph_stats,
        'artifacts': artifacts,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--pack', type=Path, default=Path('TrailMap/TahoeDevelopment'))
    args = parser.parse_args()
    stats = compact_pack(args.pack)
    total = sum(artifact['bytes'] for artifact in stats['artifacts'])
    print(json.dumps({
        'pack': str(args.pack.resolve()),
        'totalBytes': total,
        'terrain': stats['terrain'],
        'places': stats['places'],
        'graph': stats['graph'],
    }, indent=2, sort_keys=True))


if __name__ == '__main__':
    main()
