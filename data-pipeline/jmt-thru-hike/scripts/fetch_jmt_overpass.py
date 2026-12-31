#!/usr/bin/env python3
"""Fetch only the rectangular Overpass staging extracts for the JMT pack.

This adapter reuses the layer queries in ``data-pipeline/build_glacier_pmtiles.py``
without invoking Tippecanoe. The output is raw rectangular acquisition data;
run ``filter_geojsonl_to_corridor.py`` before tiling so the shipped vectors are
corridor-clipped.

This script performs network access only when explicitly run. It is not part of
any offline validation step.
"""
from __future__ import annotations

import argparse
import gzip
import importlib.util
import json
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import zlib
from pathlib import Path

PIPELINE_DIR = Path(__file__).resolve().parents[2]
BUILDER_PATH = PIPELINE_DIR / 'build_glacier_pmtiles.py'


def load_rectangular_builder():
    spec = importlib.util.spec_from_file_location('trailmap_rectangular_overpass_builder', BUILDER_PATH)
    if spec is None or spec.loader is None:
        raise RuntimeError(f'could not load {BUILDER_PATH}')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def decode_overpass_body(body: bytes, content_encoding: str) -> bytes:
    """Decode the response bytes some Overpass mirrors actually return.

    Python urllib does not transparently decompress HTTP content codings. Most
    endpoints return identity JSON, but a mirror occasionally labels or emits
    gzip/deflate anyway. The upstream Glacier helper passes the compressed bytes
    directly to ``json.loads`` and, worse, does not catch UnicodeDecodeError as
    an endpoint failure. Decode only standard codings here; if the bytes are
    still not strict UTF-8 JSON, the endpoint is rejected rather than silently
    lossy-decoding OSM names.
    """
    encoding = (content_encoding or '').strip().lower()
    if body.startswith(b'\x1f\x8b') or encoding == 'gzip':
        return gzip.decompress(body)
    if encoding == 'deflate':
        try:
            return zlib.decompress(body)
        except zlib.error:
            return zlib.decompress(body, -zlib.MAX_WBITS)
    if body.startswith(b'\x28\xb5\x2f\xfd'):
        raise UnicodeDecodeError('zstd', body, 0, 4, 'zstd content coding is unsupported')
    return body


def resilient_overpass_query(builder, query: str, timeout: int, tries: int = 5) -> dict:
    """Endpoint-rotating Overpass query with correct compression/error handling.

    This is a local adapter patch around ``build_glacier_pmtiles.py`` so the JMT
    pilot does not have to edit the shared rectangular-region builder. It keeps
    the same endpoints, retry budget, payload, User-Agent, and incomplete-
    response checks, while treating compressed/invalid responses as ordinary
    retryable endpoint failures.
    """
    data = urllib.parse.urlencode({'data': query}).encode()
    last_error = None
    for attempt in range(tries):
        for url in builder.OVERPASS_URLS:
            try:
                request = urllib.request.Request(
                    url,
                    data=data,
                    headers={
                        'User-Agent': builder.USER_AGENT,
                        'Content-Type': 'application/x-www-form-urlencoded',
                        'Accept': 'application/json',
                        # urllib does not decode these itself; decode_overpass_body
                        # handles exactly the two standard codings we advertise.
                        'Accept-Encoding': 'gzip, deflate',
                    },
                    method='POST',
                )
                with urllib.request.urlopen(request, timeout=timeout) as response:
                    body = response.read()
                    content_encoding = response.headers.get('Content-Encoding', '')
                plain = decode_overpass_body(body, content_encoding)
                document = json.loads(plain.decode('utf-8'))
                if not isinstance(document.get('elements'), list) or document.get('remark'):
                    raise RuntimeError(
                        f'Overpass response may be incomplete: {document.get("remark", "missing element list")}'
                    )
                return document
            except (urllib.error.URLError, OSError, json.JSONDecodeError, UnicodeDecodeError, RuntimeError) as exc:
                last_error = exc
        if attempt < tries - 1:
            backoff = min(30, 5 * (attempt + 1))
            print(f'  retrying in {backoff}s...', flush=True)
            time.sleep(backoff)
    raise RuntimeError(f'Overpass query failed after {tries} tries: {last_error}')


def parse_bounds(value: str) -> tuple[float, float, float, float]:
    parts = [float(part) for part in value.split(',')]
    if len(parts) != 4:
        raise argparse.ArgumentTypeError('bounds must be west,south,east,north')
    west, south, east, north = parts
    if not west < east or not south < north:
        raise argparse.ArgumentTypeError('invalid bounds')
    return west, south, east, north


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bounds', type=parse_bounds, required=True,
                        help='processing acquisition bounds west,south,east,north')
    parser.add_argument('--output', type=Path, required=True,
                        help='staging output directory; work/*.geojsonl is written below it')
    parser.add_argument('--reuse', action='store_true',
                        help='reuse non-empty staged files instead of fetching them again')
    parser.add_argument('--interlayer-delay', type=float, default=6.0)
    args = parser.parse_args()

    west, south, east, north = args.bounds
    work = args.output.resolve() / 'work'
    work.mkdir(parents=True, exist_ok=True)
    builder = load_rectangular_builder()

    def patched_query(query: str, timeout: int = builder.DEFAULT_TIMEOUT, tries: int = 5):
        return resilient_overpass_query(builder, query, timeout, tries)

    builder.overpass_query = patched_query
    layer_builders = {
        'transportation': builder.build_transportation,
        'water': builder.build_water,
        'landcover': builder.build_landcover,
        'place': builder.build_place,
    }
    report_path = work / 'overpass-fetch-report.json'
    if args.reuse:
        layer_paths = [work / f'{name}.geojsonl' for name in ('transportation', 'water', 'landcover', 'place')]
        has_staged_files = any(path.is_file() and path.stat().st_size > 0 for path in layer_paths)
        if has_staged_files:
            if not report_path.is_file():
                parser.error(f'refusing to reuse unprovenanced staged Overpass files without {report_path}')
            previous = json.loads(report_path.read_text(encoding='utf-8')).get('bounds')
            requested = [west, south, east, north]
            if not isinstance(previous, list) or len(previous) != 4 or any(
                    abs(float(a) - float(b)) > 1e-9 for a, b in zip(previous, requested)):
                parser.error(
                    f'staged Overpass bounds {previous!r} do not match requested {requested!r}; '
                    'move/delete the staging directory before rerunning'
                )

    report = {
        'bounds': [west, south, east, north],
        'endpointOrder': list(builder.OVERPASS_URLS),
        'layers': {},
    }
    print(f'Fetching rectangular JMT Overpass layers ({west},{south},{east},{north})', flush=True)
    for index, (name, function) in enumerate(layer_builders.items()):
        path = work / f'{name}.geojsonl'
        if args.reuse and path.is_file() and path.stat().st_size > 0:
            count = sum(1 for line in path.open('r', encoding='utf-8') if line.strip())
            print(f'  reusing {name}: {count:,} features', flush=True)
        else:
            count = function(south, west, north, east, path)
        report['layers'][name] = {'file': str(path), 'features': count, 'bytes': path.stat().st_size}
        if count == 0:
            print(f'error: {name} fetch produced no features', file=sys.stderr)
            return 2
        if index + 1 < len(layer_builders) and args.interlayer_delay > 0:
            time.sleep(args.interlayer_delay)
    report_path = work / 'overpass-fetch-report.json'
    report_path.write_text(json.dumps(report, indent=2, sort_keys=True) + '\n', encoding='utf-8')
    print(f'wrote {report_path}', flush=True)
    return 0


if __name__ == '__main__':
    sys.exit(main())
