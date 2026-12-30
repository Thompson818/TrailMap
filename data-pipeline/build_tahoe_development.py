"""Build the Tahoe development pack from saved OSM/3DEP source inputs."""
import argparse
from concurrent.futures import ProcessPoolExecutor
import hashlib
import json
import sqlite3
import struct
import tempfile
import zipfile
import zlib
from pathlib import Path

import numpy as np
import osmium
import rasterio
from PIL import Image
from rasterio.transform import from_bounds
from rasterio.warp import reproject, Resampling

BOUNDS = (-120.32, 38.82, -120.05, 39.04)
BUFFER = (-120.334, 38.808, -120.036, 39.052)
GRID = (2682, 2928)
TRAILS = {'path', 'footway', 'track', 'bridleway', 'steps', 'pedestrian', 'cycleway'}
ROADS = {'living_street', 'service', 'residential', 'unclassified', 'tertiary',
         'secondary', 'primary', 'road'}
NO_DATA = -32768


def sha(path):
    with path.open('rb') as stream:
        digest = hashlib.sha256()
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
        return digest.hexdigest()


def dump(path, value):
    path.write_text(json.dumps(value, separators=(',', ':'), sort_keys=True))


def osm_nodes(path):
    west, south, east, north = BUFFER
    coordinates, places = {}, []
    for node in osmium.FileProcessor(path, osmium.osm.NODE):
        if not node.location.valid():
            continue
        x, y = node.location.lon, node.location.lat
        if west <= x <= east and south <= y <= north:
            coordinates[node.id] = (x, y)
            tags = node.tags
            if tags.get('name') and (tags.get('natural') in ('peak', 'saddle') or
                                     tags.get('highway') == 'trailhead' or
                                     tags.get('place') or tags.get('tourism') == 'camp_site'):
                places.append((tags['name'], x, y))

    return coordinates, places


def osm_ways(path, coordinates):
    edges, lines, lakes, names = set(), [], [], set()
    for way in osmium.FileProcessor(path, osmium.osm.WAY):
        highway = way.tags.get('highway')
        water = way.tags.get('natural') == 'water'
        if highway not in TRAILS | ROADS and not water:
            continue
        refs = [node.ref for node in way.nodes]
        if not any(ref in coordinates for ref in refs):
            continue
        if water and refs[0] == refs[-1] and all(ref in coordinates for ref in refs):
            lakes.append([coordinates[ref] for ref in refs])
        if highway not in TRAILS | ROADS:
            continue
        if way.tags.get('name'):
            local = [coordinates[ref] for ref in refs if ref in coordinates]
            names.add((way.tags['name'], *local[len(local)//2]))
        foot_override = way.tags.get('foot') in ('yes', 'designated', 'permissive')
        closed_trail_infrastructure = (way.tags.get('access') == 'no' and
                                   highway in TRAILS)
        permitted = (way.tags.get('foot') not in ('no', 'private') and
                     (way.tags.get('access') not in ('no', 'private') or
                      foot_override or closed_trail_infrastructure) and
                     way.tags.get('construction') is None)
        for first, second in zip(refs, refs[1:]):
            if first == second or first not in coordinates or second not in coordinates:
                continue
            if coordinates[first] == coordinates[second]:
                continue
            lines.append((coordinates[first], coordinates[second], highway in TRAILS))
            if permitted:
                a, b = first, second
                direction = way.tags.get('oneway:foot')
                if direction != '-1':
                    edges.add((a, b))
                if direction not in ('yes', '1', 'true'):
                    edges.add((b, a))
    return edges, lines, lakes, names


def pbf_shards(path, directory, workers):
    """Copy whole PBF blobs at their framing boundaries for parallel clipping."""
    threshold = (path.stat().st_size + workers-1)//workers
    outputs = []
    with path.open('rb') as stream:
        def blob():
            size = stream.read(4)
            if not size:
                return None
            header = stream.read(struct.unpack('>I', size)[0])
            # BlobHeader is protobuf. Read the datasize field (field 3).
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
            return size+header+data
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


def source_osm(path, workers):
    coordinates, edges, lines, lakes, names = {}, set(), [], [], set()
    with tempfile.TemporaryDirectory(prefix='trailmap-osm-') as temporary:
        shards = pbf_shards(path, Path(temporary), workers) if workers > 1 else [path]
        with ProcessPoolExecutor(max_workers=workers) as pool:
            for points, labels in pool.map(osm_nodes, shards):
                coordinates.update(points)
                names.update(labels)
            print(f"Clipped {len(coordinates):,} OSM nodes", flush=True)
            for links, strokes, rings, labels in pool.map(osm_ways, shards, [coordinates]*len(shards)):
                edges.update(links)
                lines.extend(strokes)
                lakes.extend(rings)
                names.update(labels)
    if len(edges) < 500:
        raise ValueError('Source has insufficient routable Tahoe data')
    refs = sorted({ref for edge in edges for ref in edge})
    index = {ref: i for i, ref in enumerate(refs)}
    return [coordinates[ref] for ref in refs], sorted((index[a],index[b]) for a,b in edges), lines, lakes, sorted(names)


def source_usfs(path):
    document = json.loads(path.read_text())
    if document.get('type') != 'FeatureCollection' or document.get('exceededTransferLimit'):
        raise ValueError('Expected complete USFS trail features')
    nodes, edges, lines, labels = {}, set(), [], set()
    for feature in document['features']:
        geometry = feature['geometry']
        if not geometry or geometry['type'] not in ('LineString', 'MultiLineString'):
            continue
        paths = [geometry['coordinates']] if geometry['type'] == 'LineString' else geometry['coordinates']
        for line in paths:
            coordinates = [tuple(round(v, 6) for v in p[:2]) for p in line]
            for a, b in zip(coordinates, coordinates[1:]):
                if a != b and all(BUFFER[0] <= p[0] <= BUFFER[2] and BUFFER[1] <= p[1] <= BUFFER[3] for p in (a,b)):
                    i, j = nodes.setdefault(a, len(nodes)), nodes.setdefault(b, len(nodes))
                    edges.update(((i,j),(j,i)))
                    lines.append((a,b,True))
            name = feature['properties'].get('TRAIL_NAME')
            if name and coordinates:
                labels.add((name.title(), *coordinates[len(coordinates)//2]))
    if len(edges) < 500:
        raise ValueError('Source has insufficient routable Tahoe trail data')
    return list(nodes), sorted(edges), lines, [], sorted(labels)


def build_dem(source, output, revision):
    target = np.full((GRID[1], GRID[0]), NO_DATA, dtype=np.float32)
    transform = from_bounds(*BUFFER, *GRID)
    with rasterio.open(source) as dem:
        if not dem.crs or dem.dtypes[0] not in ('float32', 'float64', 'int16', 'int32'):
            raise ValueError('Expected a georeferenced numeric DEM')
        reproject(rasterio.band(dem, 1), target, dst_transform=transform,
                  dst_crs='EPSG:4326', dst_nodata=NO_DATA, resampling=Resampling.bilinear)
    valid = np.isfinite(target) & (target >= -200) & (target <= 5000)
    if float(np.mean(valid)) < .99:
        raise ValueError('DEM does not cover buffered Tahoe')
    grid = np.where(valid, np.rint(target), NO_DATA).astype('<i2')
    with sqlite3.connect(output) as db:
        db.executescript("""
            CREATE TABLE grid(id INTEGER PRIMARY KEY, west REAL, north REAL, stepLon REAL,
                stepLat REAL, columns INTEGER, rows INTEGER, encoding TEXT, horizontalCRS TEXT,
                verticalDatum TEXT, noData INTEGER, sourceRevision TEXT);
            CREATE TABLE blocks(gridID INTEGER, blockX INTEGER, blockY INTEGER, data BLOB,
                PRIMARY KEY(gridID,blockX,blockY)) WITHOUT ROWID;
        """)
        db.execute('INSERT INTO grid VALUES(1,?,?,?,?,?,?,?,?,?,?,?)',
                   (BUFFER[0], BUFFER[3], transform.a, -transform.e, *GRID,
                    'int16-le', 'EPSG:4326', 'NAVD88', NO_DATA, revision))
        for y in range(0, GRID[1], 256):
            for x in range(0, GRID[0], 256):
                chunk = grid[y:y + 256, x:x + 256]
                block = np.full((256, 256), NO_DATA, dtype='<i2')
                block[:chunk.shape[0], :chunk.shape[1]] = chunk
                db.execute('INSERT INTO blocks VALUES(1,?,?,?)', (x//256, y//256, block.tobytes()))
        assert db.execute('PRAGMA quick_check').fetchone() == ('ok',)
    return grid


def create_map(destination, grid, lines, lakes, places, attribution):
    w, h = 1600, 1680
    west, south, east, north = BOUNDS
    bw, bs, be, bn = BUFFER
    shape = grid.shape
    cropped = grid[round((bn-north)/(bn-bs)*shape[0]):round((bn-south)/(bn-bs)*shape[0]),
                   round((west-bw)/(be-bw)*shape[1]):round((east-bw)/(be-bw)*shape[1])]
    arr = np.asarray(Image.fromarray(cropped.astype('float32')).resize((w, h),
                     Image.Resampling.BILINEAR)).copy()
    dy, dx = np.gradient(arr)
    shade = np.clip((dy-dx)*2.5, -36, 30)
    rgb = np.clip(np.stack([239 + shade, 235 + shade, 217 + shade], axis=-1), 0, 255)
    bands = np.floor(arr / 20)
    contour = (bands != np.roll(bands, 1, axis=0)) | (bands != np.roll(bands, 1, axis=1))
    contour[0] = False
    contour[:,0] = False
    rgb[contour] *= .74

    def xy(p):
        return f'{(p[0]-west)/(east-west)*w:.2f} {(p[1]-south)/(north-south)*h:.2f}'

    def label(value):
        text = value.encode('ascii', errors='replace').decode()
        return text.replace('\\','\\\\').replace('(','\\(').replace(')','\\)')

    content = [f'q {w} 0 0 {h} 0 0 cm /Relief Do Q', '0.69 0.82 0.87 rg']
    for ring in lakes:
        content.append(f'{xy(ring[0])} m ' + ' '.join(f'{xy(p)} l' for p in ring[1:]) + ' h f')
    for trail, style in [(False,'0.96 0.95 0.92 RG 1.6 w'), (True,'0.50 0.23 0.12 RG 1.1 w')]:
        content.append(style)
        paths = [f'{xy(a)} m {xy(b)} l' for a,b,is_trail in lines if trail == is_trail]
        for i in range(0, len(paths), 400):
            content.extend(paths[i:i+400])
            content.append('S')
    content.append('0.18 0.20 0.16 rg')
    occupied = set()
    for name,x,y in places:
        if west < x < east and south < y < north:
            cell = (int((x-west)*80), int((y-south)*140))
            if cell not in occupied:
                content.append(f'BT /F 8 Tf {xy((x,y))} Td ({label(name)}) Tj ET')
                occupied.add(cell)
    content += ['0.12 0.16 0.13 rg 0 0 564 20 re f', '1 1 1 rg',
                f'BT /F 10 Tf 8 7 Td (Tahoe / Desolation | USGS 3DEP | {label(attribution)}) Tj ET']

    def stream(data, attributes=''):
        data = zlib.compress(data)
        return f'<< /Filter /FlateDecode /Length {len(data)} {attributes} >>\nstream\n'.encode() + data + b'\nendstream'

    page = (f'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {w} {h}] /Contents 4 0 R '
            f'/Resources << /XObject << /Relief 5 0 R >> /Font << /F 6 0 R >> >> '
            f'/VP [<< /Type /Viewport /BBox [0 0 {w} {h}] /Measure << /Type /Measure /Subtype /GEO '
            f'/LPTS [0 0 1 0 1 1 0 1] /GPTS [{south} {west} {south} {east} {north} {east} {north} {west}] '
            f'/GCS << /Type /GEOGCS /EPSG 4326 >> >> >>] >>').encode()
    objects = [b'<< /Type /Catalog /Pages 2 0 R >>', b'<< /Type /Pages /Count 1 /Kids [3 0 R] >>',
               page, stream('\n'.join(content).encode()),
               stream(rgb.astype('uint8').tobytes(), f'/Type /XObject /Subtype /Image /Width {w} /Height {h} /ColorSpace /DeviceRGB /BitsPerComponent 8'),
               b'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>']
    result = bytearray(b'%PDF-1.7\n%\xe2\xe3\xcf\xd3\n')
    offsets = [0]
    for i, item in enumerate(objects, 1):
        offsets.append(len(result))
        result.extend(f'{i} 0 obj\n'.encode() + item + b'\nendobj\n')
    start = len(result)
    result.extend(f'xref\n0 {len(offsets)}\n0000000000 65535 f \n'.encode())
    result.extend(''.join(f'{i:010} 00000 n \n' for i in offsets[1:]).encode())
    result.extend(f'trailer\n<< /Size {len(offsets)} /Root 1 0 R >>\nstartxref\n{start}\n%%EOF\n'.encode())
    destination.write_bytes(result)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    input_source = parser.add_mutually_exclusive_group(required=True)
    input_source.add_argument('--osm', type=Path)
    input_source.add_argument('--usfs', type=Path)
    parser.add_argument('--dem', type=Path, required=True)
    parser.add_argument('--dem-metadata', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--workers', type=int, choices=range(1,9), default=4)
    args = parser.parse_args()
    out = args.output
    out.mkdir(parents=True, exist_ok=True)
    trail_hash, dem_hash = sha(args.osm or args.usfs), sha(args.dem)
    builder_hash = sha(Path(__file__))
    revision = f'dev-{trail_hash[:8]}-{dem_hash[:8]}-{builder_hash[:8]}'
    if args.osm:
        attribution = 'OpenStreetMap contributors, ODbL'
        trail_source = {'url':'https://download.geofabrik.de/north-america/us/california-latest.osm.pbf',
                        'attribution':'© OpenStreetMap contributors', 'license':'ODbL'}
        nodes, edges, lines, lakes, places = source_osm(args.osm, args.workers)
    else:
        attribution = 'USDA Forest Service trails'
        trail_source = {'url':'https://services9.arcgis.com/5rkKDrGuFJxI7V5b/arcgis/rest/services/USFS_National_Forest_System_Trails/FeatureServer/0',
                         'attribution':attribution}
        nodes, edges, lines, lakes, places = source_usfs(args.usfs)
    trail_source['sha256'] = trail_hash
    print(f'{len(nodes)} nodes, {len(edges)} directed edges, {len(places)} named features', flush=True)
    dump(out/'graph.json', {'nodes':nodes, 'edges':edges})
    dump(out/'places.json', [{'name':n,'coordinate':[x,y]} for n,x,y in places])
    database = out/'elevation.sqlite'
    database.unlink(missing_ok=True)
    grid = build_dem(args.dem, database, revision)
    create_map(out/'Tahoe Desolation.pdf', grid, lines, lakes, places, attribution)
    names = ['Tahoe Desolation.pdf', 'graph.json', 'elevation.sqlite', 'places.json']
    west, south, east, north = BOUNDS
    manifest = {
        'schemaVersion': 1, 'regionID': 'tahoe-desolation', 'revision': revision, 'name': 'Tahoe / Desolation',
        'coverage': {'west':west, 'south':south, 'east':east, 'north':north},
        'sources': [
            trail_source,
            {'url':'https://elevation.nationalmap.gov/arcgis/rest/services/3DEPElevation/ImageServer',
             'sha256':dem_hash, 'attribution':'USGS 3DEP', 'export':json.loads(args.dem_metadata.read_text())}
        ],
        'artifacts': [{'id': role, 'filename': file, 'bytes': (out/file).stat().st_size,
                       'sha256':sha(out/file), 'required':True}
                      for role,file in zip(('map','graph','terrain','search'), names)]
    }
    dump(out/'manifest.json', manifest)
    archive = out.parent / 'Tahoe-Desolation-development.trailmappack'
    with zipfile.ZipFile(archive, 'w', compression=zipfile.ZIP_STORED) as package:
        for file in ['manifest.json'] + names:
            info = zipfile.ZipInfo(file)
            info.compress_type = zipfile.ZIP_STORED
            package.writestr(info, (out/file).read_bytes())
    print(f'{revision} · {archive.stat().st_size:,} bytes archive')


if __name__ == '__main__':
    main()
