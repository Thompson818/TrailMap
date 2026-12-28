"""Terrarium elevation sampling and TrailMap-compatible profile metrics."""
from __future__ import annotations

import concurrent.futures
import io
import math
import time
import urllib.request
from pathlib import Path

import numpy as np
from PIL import Image

TERRARIUM_URL = 'https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png'
EARTH_RADIUS_METERS = 6_371_000.0


def haversine(a, b):
    lat1 = math.radians(a[1])
    lat2 = math.radians(b[1])
    dlat = lat2 - lat1
    dlon = math.radians(b[0] - a[0])
    h = math.sin(dlat / 2) ** 2 + math.cos(lat1) * math.cos(lat2) * math.sin(dlon / 2) ** 2
    return 2 * EARTH_RADIUS_METERS * math.asin(math.sqrt(min(1.0, max(0.0, h))))


def tile_xy(lon, lat, zoom):
    n = 1 << zoom
    x = int(math.floor((lon + 180.0) / 360.0 * n))
    clipped = math.radians(max(-85.05112878, min(85.05112878, lat)))
    y = int(math.floor((1.0 - math.asinh(math.tan(clipped)) / math.pi) / 2.0 * n))
    return x, y


def global_pixel(lon, lat, zoom):
    n = 1 << zoom
    x = (lon + 180.0) / 360.0 * n * 256.0 - 0.5
    clipped = math.radians(max(-85.05112878, min(85.05112878, lat)))
    y = (1.0 - math.asinh(math.tan(clipped)) / math.pi) / 2.0 * n * 256.0 - 0.5
    return x, y


class TerrariumSampler:
    def __init__(self, cache_dir: Path, zoom=13):
        self.cache_dir = Path(cache_dir)
        self.zoom = zoom
        self.cache_dir.mkdir(parents=True, exist_ok=True)
        self.tiles = {}
        self.downloads = 0
        self.cache_hits = 0
        self.download_seconds = 0.0

    def tile_path(self, x, y):
        return self.cache_dir / str(self.zoom) / str(x) / f'{y}.png'

    def fetch_tile(self, x, y):
        path = self.tile_path(x, y)
        if path.exists():
            return x, y, path, False, 0.0
        url = TERRARIUM_URL.format(z=self.zoom, x=x, y=y)
        started = time.perf_counter()
        last = None
        for attempt in range(3):
            try:
                request = urllib.request.Request(url, headers={'User-Agent': 'TrailMap/1.0 route-catalog-pilot'})
                with urllib.request.urlopen(request, timeout=45) as response:
                    data = response.read()
                with Image.open(io.BytesIO(data)) as image:
                    if image.size != (256, 256):
                        raise ValueError(f'unexpected Terrarium tile size {image.size}')
                path.parent.mkdir(parents=True, exist_ok=True)
                temporary = path.with_suffix('.download')
                temporary.write_bytes(data)
                temporary.replace(path)
                return x, y, path, True, time.perf_counter() - started
            except Exception as exc:
                last = exc
                time.sleep(1 + attempt)
        raise RuntimeError(f'could not fetch Terrarium tile z{self.zoom}/{x}/{y}: {last}')

    def prefetch(self, coordinates, workers=6):
        xs = []
        ys = []
        for lon, lat in coordinates:
            x, y = tile_xy(lon, lat, self.zoom)
            xs.append(x)
            ys.append(y)
        if not xs:
            return {'tiles': 0, 'downloaded': 0, 'seconds': 0.0}
        # Pad one tile so bilinear edge samples do not miss neighboring data.
        tiles = {(x, y) for x in range(min(xs) - 1, max(xs) + 2)
                 for y in range(min(ys) - 1, max(ys) + 2)}
        started = time.perf_counter()
        downloaded = 0
        with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as pool:
            for x, y, path, did_download, _seconds in pool.map(lambda pair: self.fetch_tile(*pair), sorted(tiles)):
                if did_download:
                    downloaded += 1
        elapsed = time.perf_counter() - started
        self.downloads += downloaded
        self.download_seconds += elapsed
        return {'tiles': len(tiles), 'downloaded': downloaded, 'seconds': elapsed}

    def tile_array(self, x, y):
        key = (x, y)
        if key in self.tiles:
            self.cache_hits += 1
            return self.tiles[key]
        path = self.tile_path(x, y)
        if not path.exists():
            self.fetch_tile(x, y)
        with Image.open(path) as image:
            rgb = np.asarray(image.convert('RGB'), dtype=np.float32)
        elevation = rgb[:, :, 0] * 256.0 + rgb[:, :, 1] + rgb[:, :, 2] / 256.0 - 32768.0
        self.tiles[key] = elevation
        return elevation

    def raw_pixel(self, global_x, global_y):
        px = int(global_x)
        py = int(global_y)
        tile_x = math.floor(px / 256.0)
        tile_y = math.floor(py / 256.0)
        local_x = px - tile_x * 256
        local_y = py - tile_y * 256
        if not (0 <= local_x < 256 and 0 <= local_y < 256):
            return float('nan')
        return float(self.tile_array(tile_x, tile_y)[local_y, local_x])

    def height_at(self, coordinate):
        lon, lat = coordinate
        gx, gy = global_pixel(lon, lat, self.zoom)
        x0 = math.floor(gx)
        y0 = math.floor(gy)
        dx = gx - x0
        dy = gy - y0
        values = []
        weights = []
        for ox, weight_x in ((0, 1.0 - dx), (1, dx)):
            for oy, weight_y in ((0, 1.0 - dy), (1, dy)):
                value = self.raw_pixel(x0 + ox, y0 + oy)
                weight = weight_x * weight_y
                if math.isfinite(value) and weight > 0:
                    values.append(value)
                    weights.append(weight)
        if not values or sum(weights) < 0.5:
            return None
        return sum(v * w for v, w in zip(values, weights)) / sum(weights)


def interpolate(a, b, t):
    return [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t]


def resample_line(line, spacing=25.0):
    if not line:
        return [], []
    coordinates = [line[0]]
    distances = [0.0]
    length = 0.0
    next_distance = spacing
    for a, b in zip(line, line[1:]):
        meters = haversine(a, b)
        if meters <= 1e-7:
            continue
        while next_distance <= length + meters:
            coordinates.append(interpolate(a, b, (next_distance - length) / meters))
            distances.append(next_distance)
            next_distance += spacing
        length += meters
    if length > distances[-1]:
        coordinates.append(line[-1])
        distances.append(length)
    return coordinates, distances


def reversal_gain_loss(heights, threshold=3.0):
    """Median smoothing plus 3 m reversal threshold, matching TahoeRouting.swift."""
    valid_runs = []
    run = []
    for height in heights:
        if height is None or not math.isfinite(height):
            if run:
                valid_runs.append(run)
                run = []
        else:
            run.append(height)
    if run:
        valid_runs.append(run)

    total_gain = 0.0
    total_loss = 0.0
    valid = False
    for run in valid_runs:
        if len(run) < 2:
            continue
        valid = True
        filtered = []
        for index, value in enumerate(run):
            if 0 < index < len(run) - 1:
                filtered.append(sorted((run[index - 1], value, run[index + 1]))[1])
            else:
                filtered.append(value)
        anchor = filtered[0]
        extreme = anchor
        direction = 0

        def accumulate():
            nonlocal total_gain, total_loss, anchor, extreme
            change = extreme - anchor
            if change >= threshold:
                total_gain += change
            if change <= -threshold:
                total_loss -= change

        for value in filtered[1:]:
            if direction >= 0 and value >= extreme:
                extreme = value
                direction = 1
            elif direction <= 0 and value <= extreme:
                extreme = value
                direction = -1
            elif abs(value - extreme) >= threshold:
                accumulate()
                anchor = extreme
                extreme = value
                direction = -direction
        accumulate()
    return (total_gain, total_loss) if valid else (None, None)


def profile_line(line, sampler: TerrariumSampler, spacing=25.0):
    coordinates, distances = resample_line(line, spacing)
    samples = []
    missing = 0
    for coordinate, distance in zip(coordinates, distances):
        height = sampler.height_at(coordinate)
        if height is None:
            missing += 1
        samples.append({'distanceMeters': distance, 'elevationMeters': height,
                        'coordinates': [round(coordinate[0], 7), round(coordinate[1], 7)]})
    heights = [sample['elevationMeters'] for sample in samples]
    gain, loss = reversal_gain_loss(heights)
    valid_heights = [height for height in heights if height is not None and math.isfinite(height)]
    return {
        'distanceMeters': distances[-1] if distances else 0.0,
        'gainMeters': gain,
        'lossMeters': loss,
        'sampleCount': len(samples),
        'missingSamples': missing,
        'minElevationMeters': min(valid_heights) if valid_heights else None,
        'maxElevationMeters': max(valid_heights) if valid_heights else None,
        'samples': samples,
    }
