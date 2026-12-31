#!/usr/bin/env python3
"""Build compact contour PMTiles from a Terrarium MBTiles raster source.

The source may be an existing regional terrain.mbtiles archive. For an expanded
region, pass --download to refresh the requested z13 tile window directly from
the public elevation-tiles-prod Terrarium endpoint. Terrarium tiles encode
elevation as R*256 + G + B/256 - 32768 meters. Generated contour vectors are
clipped to the requested bounds and remain separate from the base archive.
Tippecanoe is preferred; native Python vector tiling is available as a fallback.
"""
from __future__ import annotations
import argparse
import concurrent.futures
import io
import json
import math
import sqlite3
import subprocess
import time
import urllib.request
from pathlib import Path

import contourpy
import numpy as np
from PIL import Image

ZOOM = 13
TERRARIUM_URL = 'https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png'

def tile_xy(lon: float, lat: float, zoom: int) -> tuple[int, int]:
    n = 1 << zoom
    x = int(math.floor((lon + 180) / 360 * n))
    r = math.radians(max(-85.05112878, min(85.05112878, lat)))
    y = int(math.floor((1 - math.asinh(math.tan(r)) / math.pi) / 2 * n))
    return x, y

def bounds_for_pixel_grid(x0: int, y0: int, zoom: int, width: int, height: int):
    n = 1 << zoom
    pixel_x = x0 * 256 + np.arange(width, dtype=np.float64) + 0.5
    longitude = pixel_x / (256 * n) * 360 - 180
    pixel_y = y0 * 256 + np.arange(height, dtype=np.float64) + 0.5
    mercator = 1 - 2 * pixel_y / (256 * n)
    latitude = np.degrees(np.arctan(np.sinh(np.pi * mercator)))
    return longitude, latitude

def fetch_tile(x: int, y: int) -> tuple[int, int, bytes]:
    url = TERRARIUM_URL.format(z=ZOOM, x=x, y=y)
    last = None
    for attempt in range(4):
        try:
            request = urllib.request.Request(url, headers={'User-Agent': 'TrailMap/1.0 contour-builder'})
            with urllib.request.urlopen(request, timeout=45) as response:
                data = response.read()
            with Image.open(io.BytesIO(data)) as image:
                if image.size != (256, 256): raise ValueError(f'unexpected tile size {image.size}')
            return x, y, data
        except Exception as exc:
            last = exc
            if attempt < 3: time.sleep(2 ** attempt)
    raise RuntimeError(f'could not fetch Terrarium tile z{ZOOM}/{x}/{y}: {last}')

def make_download_mbtiles(path: Path, bounds: tuple[float, float, float, float]):
    west, south, east, north = bounds
    x0, y0 = tile_xy(west, north, ZOOM)
    x1, y1 = tile_xy(east, south, ZOOM)
    tiles = [(x, y) for x in range(x0, x1 + 1) for y in range(y0, y1 + 1)]
    print(f'Fetching {len(tiles)} Terrarium tiles at z{ZOOM}', flush=True)
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        fetched = list(pool.map(lambda pair: fetch_tile(*pair), tiles))
    path.parent.mkdir(parents=True, exist_ok=True)
    with sqlite3.connect(path) as db:
        db.executescript('CREATE TABLE metadata (name TEXT, value TEXT); CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB); CREATE UNIQUE INDEX tile_index ON tiles(zoom_level,tile_column,tile_row);')
        db.executemany('INSERT INTO tiles VALUES(?,?,?,?)',
                       [(ZOOM, x, (1 << ZOOM) - 1 - y, data) for x, y, data in fetched])
        db.executemany('INSERT INTO metadata VALUES(?,?)', [
            ('name', 'Terrarium contour source'), ('format', 'png'), ('encoding', 'terrarium'),
            ('scheme', 'tms'), ('minzoom', str(ZOOM)), ('maxzoom', str(ZOOM)),
            ('bounds', f'{west},{south},{east},{north}')])

def load_elevation(source: Path, bounds: tuple[float, float, float, float]):
    west, south, east, north = bounds
    with sqlite3.connect(source) as db:
        available_zoom = db.execute('SELECT MAX(zoom_level) FROM tiles').fetchone()[0]
        if available_zoom is None: raise ValueError(f'no tiles in {source}')
        z = int(available_zoom)
        x0, y0 = tile_xy(west, north, z)
        x1, y1 = tile_xy(east, south, z)
        width, height = (x1-x0+1)*256, (y1-y0+1)*256
        elevation = np.full((height, width), np.nan, dtype=np.float32)
        n = 1 << z
        for x in range(x0, x1+1):
            for y in range(y0, y1+1):
                tms_y = n - 1 - y
                row = db.execute('SELECT tile_data FROM tiles WHERE zoom_level=? AND tile_column=? AND tile_row=?', (z,x,tms_y)).fetchone()
                if not row:
                    # Accommodate an XYZ tile_row source if standard TMS lookup misses.
                    row = db.execute('SELECT tile_data FROM tiles WHERE zoom_level=? AND tile_column=? AND tile_row=?', (z,x,y)).fetchone()
                if not row: continue
                with Image.open(io.BytesIO(row[0])) as image:
                    rgb = np.asarray(image.convert('RGB'), dtype=np.float32)
                tile = rgb[:,:,0]*256 + rgb[:,:,1] + rgb[:,:,2]/256 - 32768
                col = (x-x0)*256
                # MBTiles rows are inverted. y0 is topmost XYZ row.
                # Query prefers MBTiles TMS row, then supports nonstandard XYZ.
                # Either way the loop's `y` is the desired north-down XYZ row.
                out_row = (y-y0)*256
                if 0 <= out_row <= height-256:
                    elevation[out_row:out_row+256, col:col+256] = tile
        longitude, latitude_desc = bounds_for_pixel_grid(x0, y0, z, width, height)
    return longitude, latitude_desc[::-1], np.flipud(elevation), z

def line_length(line):
    result = 0.0
    for (x1,y1),(x2,y2) in zip(line,line[1:]):
        lat = math.radians((y1+y2)/2)
        result += math.hypot(math.radians(x2-x1)*6371008.8*math.cos(lat), math.radians(y2-y1)*6371008.8)
    return result

def build(source: Path, out: Path, bounds, interval, minimum_zoom, maximum_zoom,
          pixel_stride, tippecanoe, pmtiles, *, vector_tiler='auto'):
    from python_vector_tiles import build_vector_mbtiles, resolve_pmtiles, select_vector_tiler

    tiler = select_vector_tiler(vector_tiler, tippecanoe)
    longitude, latitude, dem, source_zoom = load_elevation(source, bounds)
    if pixel_stride > 1:
        # Contours need much less detail than the source DEM. A 2x stride cuts
        # working memory and contour complexity by ~4 while retaining about
        # 38 m horizontal sampling at z13 in the northern Rockies/Sierra.
        longitude = longitude[::pixel_stride]
        latitude = latitude[::pixel_stride]
        dem = dem[::pixel_stride, ::pixel_stride]
    finite = dem[np.isfinite(dem)]
    if not finite.size: raise ValueError('Terrarium archive has no intersecting data')
    levels = np.arange(math.ceil(float(finite.min())/interval)*interval,
                       math.floor(float(finite.max())/interval)*interval + interval*.5, interval)
    generator = contourpy.contour_generator(x=longitude, y=latitude, z=dem,
                                            name='serial', corner_mask=True)
    out.parent.mkdir(parents=True, exist_ok=True)
    geojsonl = out.with_suffix('.geojsonl')
    count = 0
    with geojsonl.open('w') as handle:
        for level in levels:
            is_index = int(round(level / (interval*5))) * (interval*5) == level
            for line in generator.lines(float(level)):
                if len(line) < 2: continue
                coordinates = [[round(float(x),6),round(float(y),6)] for x,y in line]
                if line_length(coordinates) < 45: continue
                feature={'type':'Feature','properties':{'elevation_m':int(round(level)),'index':bool(is_index)},
                         'geometry':{'type':'LineString','coordinates':coordinates}}
                handle.write(json.dumps(feature,separators=(',',':'))+'\n'); count += 1
    mbtiles=out.with_suffix('.mbtiles')
    west,south,east,north=bounds
    attribution = 'Elevation data © USGS 3DEP / Mapzen Terrarium'
    if tiler == 'python':
        description = f'{interval:g} m contours with {interval * 5:g} m index lines'
        build_vector_mbtiles({'contour': geojsonl}, mbtiles, bounds, minimum_zoom, maximum_zoom,
                             name=out.stem, description=description, attribution=attribution,
                             tolerance=1.5)
    else:
        command=[tippecanoe,'-o',str(mbtiles),'--force','--name='+out.stem,
                 '--description=five-tier 20 m contours with 100 m index lines',
                 '--attribution='+attribution,
                 '--minimum-zoom='+str(minimum_zoom),'--maximum-zoom='+str(maximum_zoom),
                 f'--clip-bounding-box={west},{south},{east},{north}',
                 '--drop-densest-as-needed','--extend-zooms-if-still-dropping',
                 '--maximum-tile-bytes=500000','--simplification=1.5','--simplify-only-low-zooms',
                 '--named-layer=contour:'+str(geojsonl)]
        subprocess.run(command,check=True)
    subprocess.run([resolve_pmtiles(pmtiles),'convert',str(mbtiles),str(out)],check=True)
    print(json.dumps({'source':str(source),'archive':str(out),'features':count,
                      'bounds':list(bounds),'sourceZoom':source_zoom,
                      'pixelStride':pixel_stride,
                      'effectivePixelSizeMetersApprox':round(156543.03392 * math.cos(math.radians((bounds[1]+bounds[3])/2)) / (1 << source_zoom) * pixel_stride, 1),
                      'intervalMeters':interval,'indexIntervalMeters':interval*5,
                      'bytes':out.stat().st_size},indent=2),flush=True)

if __name__ == '__main__':
    from python_vector_tiles import add_vector_tiler_argument

    p=argparse.ArgumentParser()
    p.add_argument('--source-mbtiles',type=Path)
    p.add_argument('--download',action='store_true')
    p.add_argument('--bounds',required=True,help='west,south,east,north')
    p.add_argument('--output',type=Path,required=True)
    p.add_argument('--interval',type=float,default=20)
    p.add_argument('--pixel-stride',type=int,default=2,
                   help='sample every Nth source pixel (default 2; z13 remains ~38 m at these latitudes)')
    p.add_argument('--min-zoom',type=int,default=10)
    p.add_argument('--max-zoom',type=int,default=15)
    p.add_argument('--tippecanoe',default='tippecanoe')
    add_vector_tiler_argument(p)
    p.add_argument('--pmtiles',default='pmtiles')
    a=p.parse_args(); bounds=tuple(map(float,a.bounds.split(',')))
    if a.download:
        source=a.output.with_suffix('.source.mbtiles')
        make_download_mbtiles(source,bounds)
    elif a.source_mbtiles:
        source=a.source_mbtiles
    else: p.error('provide --source-mbtiles or --download')
    if a.pixel_stride < 1: p.error('--pixel-stride must be >= 1')
    build(source,a.output,bounds,a.interval,a.min_zoom,a.max_zoom,a.pixel_stride,a.tippecanoe,a.pmtiles,
          vector_tiler=a.vector_tiler)
