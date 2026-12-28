"""Serve the web planner and bulk elevation from the bundled terrain on localhost."""
import argparse
import functools
import gzip
import http.server
import json
import math
import re
import shutil
import sqlite3
import struct
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PACK_DIR = ROOT / 'TrailMap/TahoeDevelopment'
GLACIER_PACK_DIR = ROOT / 'data-pipeline/build/glacier'


def sample(db, points):
    west, north, dx, dy, columns, rows, nodata = db.execute(
        'SELECT west,north,stepLon,stepLat,columns,rows,noData FROM grid WHERE id=1').fetchone()
    has_encoding = any(row[1] == 'encoding' for row in db.execute('PRAGMA table_info(blocks)'))

    @functools.lru_cache(maxsize=24)
    def block(x, y):
        if has_encoding:
            row = db.execute('SELECT data,encoding FROM blocks WHERE gridID=1 AND blockX=? AND blockY=?', (x,y)).fetchone()
            if not row:
                return None
            data, encoding = row
            if encoding == 'deflate':
                data = zlib.decompress(data, -15)
            elif encoding == 'zlib':
                data = zlib.decompress(data)
        else:
            row = db.execute('SELECT data FROM blocks WHERE gridID=1 AND blockX=? AND blockY=?', (x,y)).fetchone()
            data = row[0] if row else None
        if data is None or len(data) != 131072:
            return None
        return data

    def height(point):
        longitude, latitude = point
        x, y = (longitude-west)/dx-.5, (north-latitude)/dy-.5
        col, row = math.floor(x), math.floor(y)
        u, v = x-col, y-row
        result = 0
        for cx, cy, weight in ((col,row,(1-u)*(1-v)), (col+1,row,u*(1-v)),
                               (col,row+1,(1-u)*v), (col+1,row+1,u*v)):
            if weight <= 1e-10:
                continue
            if not 0 <= cx < columns or not 0 <= cy < rows:
                return None
            data = block(cx//256, cy//256)
            if data is None:
                return None
            value = struct.unpack_from('<h', data, 2*((cy%256)*256+cx%256))[0]
            if value == nodata:
                return None
            result += value*weight
        return result

    return [height(point) for point in points]


@functools.lru_cache(maxsize=2)
def routing_graph(path, _revision):
    with sqlite3.connect(path.as_uri() + '?mode=ro', uri=True) as db:
        rows = list(db.execute('SELECT id, lonMicro, latMicro FROM nodes ORDER BY id'))
        if not rows or any(node_id != i for i, (node_id, _, _) in enumerate(rows)):
            raise ValueError('Routing graph nodes are not densely indexed')
        nodes = [[lon, lat] for _, lon, lat in rows]
        edges = list(db.execute('SELECT a, b, flags, meters FROM edges ORDER BY id'))
        if not edges:
            raise ValueError('Routing graph has no edges')
    body = json.dumps({'nodes': nodes, 'edges': edges}, separators=(',', ':'), allow_nan=False).encode()
    return body, gzip.compress(body, compresslevel=3, mtime=0)


class Handler(http.server.SimpleHTTPRequestHandler):
    terrain = ROOT / 'TrailMap/TahoeDevelopment/elevation.sqlite'
    pack_dir = PACK_DIR

    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=str(ROOT/'web'), **kwargs)

    def end_headers(self):
        path = self.path.split('?', 1)[0]
        if path in ('/', '/index.html') or path.endswith(('.js', '.html', '.css')) or path.startswith('/pack/cartography-'):
            self.send_header('Cache-Control', 'no-store')
        super().end_headers()

    def do_GET(self):
        path = self.path.split('?', 1)[0]
        if path == '/api/v1/catalog':
            return self.send_json(self.pack_dir / 'catalog.json')
        if path == '/api/v1/places':
            return self.send_places()
        if path in ('/api/v1/routing-graph/tahoe', '/api/v1/routing-graph/glacier'):
            return self.send_routing_graph(path.rsplit('/', 1)[-1])
        if path.startswith('/pack/'):
            name = path[len('/pack/'):]
            return self.send_pack_file(name)
        return super().do_GET()

    def send_json(self, path):
        try:
            body = path.read_bytes()
        except OSError:
            return self.send_error(404)
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def send_places(self):
        sqlite_path = self.pack_dir / 'places.sqlite'
        json_path = self.pack_dir / 'places.json'
        places = []
        try:
            if sqlite_path.is_file():
                with sqlite3.connect(f'file:{sqlite_path}?mode=ro', uri=True) as db:
                    places = [{'name': name, 'coordinate': [lon, lat]}
                              for name, lon, lat in db.execute(
                                  'SELECT name,lon,lat FROM places ORDER BY normalized,name LIMIT 1000')]
            elif json_path.is_file():
                places = json.loads(json_path.read_text())
        except (OSError, sqlite3.Error, ValueError):
            places = []
        body = json.dumps(places, separators=(',', ':')).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def send_routing_graph(self, region):
        directory = self.pack_dir if region == 'tahoe' else ROOT / 'TrailMap/GlacierNationalPark'
        try:
            path = (directory / 'graph.sqlite').resolve()
            raw, compressed = routing_graph(path, path.stat().st_mtime_ns)
        except (OSError, sqlite3.Error, ValueError):
            return self.send_error(503, 'Routing graph unavailable')
        encodings = self.headers.get('Accept-Encoding', '').lower().split(',')
        use_gzip = any(value.strip() == 'gzip' for value in encodings)
        body = compressed if use_gzip else raw
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Vary', 'Accept-Encoding')
        if use_gzip:
            self.send_header('Content-Encoding', 'gzip')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def send_pack_file(self, name):
        if not name or name != Path(name).name or name.startswith('.'):
            return self.send_error(404)
        path = None
        if name == 'cartography-tahoe.json':
            candidates = (self.pack_dir / name,)
        elif name == 'cartography-glacier.json':
            candidates = [ROOT / 'TrailMap/GlacierNationalPark' / name, GLACIER_PACK_DIR / name]
            if self.pack_dir == (ROOT / 'data-pipeline/build/tahoe-cartography').resolve():
                candidates.insert(0, self.pack_dir / name)
        else:
            candidates = None
        if candidates is not None:
            path = next((candidate for candidate in candidates if candidate.is_file()), None)
        else:
            path = self.pack_dir / name
            if not path.is_file():
                for fallback in (ROOT / 'TrailMap/GlacierNationalPark', GLACIER_PACK_DIR):
                    candidate = fallback / name
                    if candidate.is_file():
                        path = candidate
                        break
        if path is None or not path.is_file():
            return self.send_error(404)
        size = path.stat().st_size
        range_header = self.headers.get('Range')
        start, end = 0, size - 1
        status = 200
        if range_header:
            match = re.fullmatch(r'bytes=(\d*)-(\d*)', range_header.strip())
            if match and (match.group(1) or match.group(2)):
                if match.group(1):
                    start = int(match.group(1))
                    end = int(match.group(2)) if match.group(2) else size - 1
                else:
                    suffix = int(match.group(2))
                    start = max(0, size - suffix)
                end = min(end, size - 1)
                if start > end or start >= size:
                    self.send_response(416)
                    self.send_header('Content-Range', f'bytes */{size}')
                    self.end_headers()
                    return
                status = 206
        length = end - start + 1
        self.send_response(status)
        self.send_header('Content-Type', 'application/octet-stream')
        self.send_header('Accept-Ranges', 'bytes')
        self.send_header('Content-Length', str(length))
        if status == 206:
            self.send_header('Content-Range', f'bytes {start}-{end}/{size}')
        self.end_headers()
        with path.open('rb') as stream:
            stream.seek(start)
            remaining = length
            while remaining:
                chunk = stream.read(min(1024 * 1024, remaining))
                if not chunk:
                    break
                self.wfile.write(chunk)
                remaining -= len(chunk)

    def do_POST(self):
        if self.path != '/api/v1/elevation-samples':
            return self.send_error(404)
        try:
            length = int(self.headers.get('Content-Length', '0'))
            if not 0 < length <= 384_000:
                return self.send_error(413)
            payload = json.loads(self.rfile.read(length))
            if not (isinstance(payload, list) and len(payload) <= 6000 and all(
                isinstance(point, list) and len(point) == 2 and
                all(type(component) in (int,float) and math.isfinite(component) and abs(component) <= 180
                    for component in point) for point in payload)):
                return self.send_error(400)
        except (ValueError, OverflowError):
            return self.send_error(400)
        if not self.terrain.is_file():
            return self.send_error(404)
        try:
            with sqlite3.connect(self.terrain.as_uri() + '?mode=ro', uri=True) as db:
                body = json.dumps(sample(db, payload), allow_nan=False).encode()
        except (sqlite3.Error, ValueError):
            return self.send_error(503)
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--port', type=int, default=4173)
    parser.add_argument('--terrain', type=Path, default=Handler.terrain)
    parser.add_argument('--pack', type=Path, default=PACK_DIR)
    args = parser.parse_args()
    Handler.terrain = args.terrain.resolve()
    Handler.pack_dir = args.pack.resolve()
    with http.server.ThreadingHTTPServer(('127.0.0.1', args.port), Handler) as server:
        print(f'TrailMap at http://localhost:{args.port}/ using {Handler.terrain}', flush=True)
        server.serve_forever()
