#!/usr/bin/env python3
"""Build small, shared Tahoe contour PMTiles from the pinned 3DEP DEM.

Input is a georeferenced DEM, output is an optional vector layer archive. The
base map, routing graph and profile DEM remain independent assets. Contours use
20 m intervals and every fifth level is marked for labels. Tippecanoe clips,
quantizes and generalizes lines across zoom levels.
"""
from __future__ import annotations
import argparse
import json
import math
import subprocess
from pathlib import Path

import contourpy
import numpy as np
import rasterio
from rasterio.windows import from_bounds


def line_length(coords):
    total = 0.0
    for (x1, y1), (x2, y2) in zip(coords, coords[1:]):
        lat = math.radians((y1 + y2) / 2)
        dx = math.radians(x2 - x1) * 6371008.8 * math.cos(lat)
        dy = math.radians(y2 - y1) * 6371008.8
        total += math.hypot(dx, dy)
    return total


def build(dem_path: Path, out_path: Path, tippecanoe: str, pmtiles: str, interval: float, coverage_path: Path | None):
    with rasterio.open(dem_path) as ds:
        coverage = json.loads(coverage_path.read_text())['bounds'] if coverage_path else list(ds.bounds)
        west, south, east, north = map(float, coverage)
        window = from_bounds(west, south, east, north, ds.transform).round_offsets().round_lengths()
        dem = ds.read(1, window=window, masked=True).filled(np.nan).astype(np.float32)
        transform = ds.window_transform(window)
        # A 20 m grid is enough for 20 m contour intervals and halves geometry.
        stride = max(1, round(20 / (111_000 * abs(transform.a))))
        dem = dem[::stride, ::stride]
        # ContourPy expects increasing y. Raster row zero is north, so flip it.
        xs = transform.c + ((np.arange(dem.shape[1]) * stride) + 0.5) * transform.a
        ys_desc = transform.f + ((np.arange(dem.shape[0]) * stride) + 0.5) * transform.e
        ys = ys_desc[::-1]
        values = np.flipud(dem)
    finite = values[np.isfinite(values)]
    low = math.ceil(float(finite.min()) / interval) * interval
    high = math.floor(float(finite.max()) / interval) * interval
    generator = contourpy.contour_generator(x=xs, y=ys, z=values, name='serial', corner_mask=True)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    mbtiles = out_path.with_suffix('.mbtiles')
    count = 0
    total_vertices = 0
    with out_path.with_suffix('.geojsonl').open('w') as handle:
        for elevation in np.arange(low, high + interval * 0.5, interval):
            major = int(round(elevation / (interval * 5))) * (interval * 5) == elevation
            for line in generator.lines(float(elevation)):
                if len(line) < 2:
                    continue
                coordinates = [[round(float(lon), 6), round(float(lat), 6)] for lon, lat in line]
                if line_length(coordinates) < 45:
                    continue
                feature = {'type':'Feature','properties':{'elevation_m':int(round(elevation)), 'index':bool(major)},
                           'geometry':{'type':'LineString','coordinates':coordinates}}
                handle.write(json.dumps(feature, separators=(',',':')) + '\n')
                count += 1
                total_vertices += len(coordinates)
    west, south, east, north = map(float, [west, south, east, north])
    command = [tippecanoe, '-o', str(mbtiles), '--force', '--name=Tahoe contours',
      '--description=20 m contours from USGS 3DEP; 100 m index contours',
      '--attribution=Elevation © USGS 3DEP', '--minimum-zoom=10', '--maximum-zoom=15',
      f'--clip-bounding-box={west},{south},{east},{north}', '--drop-densest-as-needed',
      '--extend-zooms-if-still-dropping', '--maximum-tile-bytes=500000',
      '--simplification=1.5', '--simplify-only-low-zooms', '--named-layer=contour:' + str(out_path.with_suffix('.geojsonl'))]
    subprocess.run(command, check=True)
    subprocess.run([pmtiles, 'convert', str(mbtiles), str(out_path)], check=True)
    print(json.dumps({'dem':str(dem_path),'intervalMeters':interval,'indexIntervalMeters':interval*5,
      'features':count,'vertices':total_vertices,'archiveBytes':out_path.stat().st_size,
      'bounds':[west,south,east,north]},indent=2))

if __name__ == '__main__':
    p=argparse.ArgumentParser()
    p.add_argument('--dem',type=Path,required=True)
    p.add_argument('--output',type=Path,required=True)
    p.add_argument('--tippecanoe',default='tippecanoe')
    p.add_argument('--pmtiles',default='pmtiles')
    p.add_argument('--interval',type=float,default=20)
    p.add_argument('--coverage',type=Path)
    a=p.parse_args(); build(a.dem,a.output,a.tippecanoe,a.pmtiles,a.interval,a.coverage)
