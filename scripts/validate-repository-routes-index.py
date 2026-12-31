#!/usr/bin/env python3
"""Validate a repository-level schema-v2 compressed routes-index artifact.

This validator implements the producer-side wire contract described in
Plans/TrailMap-Repository-Route-Search.md.  It is intentionally independent of
the legacy per-pack schema-v1 route-index tooling.

Full validation requires a gzip artifact and a candidate catalog.  The
``--schema-only`` mode is reserved for shape fixtures: it validates the data
model and resource caps without requiring catalog consistency, compressed
bytes, a descriptor digest, or canonical producer serialization.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import re
import sqlite3
import sys
import unicodedata
import zlib
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path
from urllib.parse import urlsplit

FORMAT = 'trailmap-routes-index'
SCHEMA_VERSION = 2
MIN_COMPRESSED_BYTES = 32
MAX_COMPRESSED_BYTES = 2_097_152
MAX_DECOMPRESSED_BYTES = 8_388_608
MAX_CATALOG_BYTES = 1_048_576
MAX_PACKS = 512
MAX_TOTAL_ROUTES = 20_000
MAX_ROUTES_PER_PACK = 2_000

REGION_ID_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9_-]{0,79}$')
CATALOG_REGION_ID_RE = re.compile(r'^[A-Za-z0-9_-]+$')
ROUTE_ID_RE = re.compile(r'^[a-z0-9]+(?:-[a-z0-9]+)*$')
SHA256_RE = re.compile(r'^[0-9a-f]{64}$')
HEX_SHA256_RE = re.compile(r'^[0-9a-fA-F]{64}$')
UTC_TIMESTAMP_RE = re.compile(
    r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z$')
URL_TEXT_RE = re.compile(r'https?://', re.IGNORECASE)
HTML_TEXT_RE = re.compile(r'</?[A-Za-z][^>]*>')

TRIP_TYPES = {'out-and-back', 'loop', 'point-to-point'}
PACK_KINDS = {'standard', 'ultralight', 'thru-hike'}
FORBIDDEN_COMPACT_KEYS = {
    'geometry', 'geometryblob', 'profile', 'profileblob', 'provenance',
    'user', 'custom', 'url', 'urls', 'html',
}
OPTIONAL_NULL_ROUTE_KEYS = {
    'lossMeters', 'startCoordinate', 'startName', 'endName',
    'difficulty', 'difficultySource', 'area', 'areaSource',
}

REQUIRED_META_KEYS = (
    'schemaVersion', 'regionID', 'catalogRevision', 'compatibleMapRevision',
    'generatedAt', 'producer', 'license', 'attribution', 'profileAlgorithm',
    'profileSpacingMeters', 'verticalDatum', 'dependenciesJson',
)
REQUIRED_ROUTE_COLUMNS = {
    'id', 'name', 'normalized_name', 'trip_type', 'status', 'distance_m',
    'gain_m', 'loss_m', 'difficulty', 'difficulty_source', 'area',
    'area_source', 'west', 'south', 'east', 'north', 'start_name',
    'end_name', 'start_lon', 'start_lat', 'end_lon', 'end_lat',
    'route_revision', 'updated_at',
}
REQUIRED_DETAIL_COLUMNS = {
    'route_id', 'geometry_encoding', 'geometry_blob', 'profile_encoding',
    'profile_blob', 'provenance_json', 'warnings_json',
}

GZIP_MAGIC = b'\x1f\x8b'


@dataclass(frozen=True)
class PackInput:
    region_id: str | None
    path: Path
    assertions: dict
    source: str


@dataclass
class ArtifactLoadResult:
    path: Path
    input_bytes: bytes = b''
    encoding: str = 'unknown'
    compressed_bytes: int | None = None
    decompressed_bytes: int | None = None
    sha256: str | None = None
    gzip_reproducible_header: bool | None = None
    decompressed_json: bytes | None = None
    document: object | None = None
    canonical_wire_format: bool = False
    errors: list | None = None
    warnings: list | None = None

    def __post_init__(self):
        if self.errors is None:
            self.errors = []
        if self.warnings is None:
            self.warnings = []


class DuplicateKeyError(ValueError):
    pass


def no_control_characters(value: str) -> bool:
    return all(unicodedata.category(char) != 'Cc' for char in value)


def finite_number(value) -> bool:
    return type(value) in (int, float) and math.isfinite(value)


def valid_utc_timestamp(value) -> bool:
    if not isinstance(value, str) or not UTC_TIMESTAMP_RE.fullmatch(value):
        return False
    try:
        datetime.fromisoformat(value[:-1] + '+00:00')
    except ValueError:
        return False
    return True


def validate_length_string(value, label, minimum, maximum, errors, *,
                           nonempty=False) -> bool:
    if not isinstance(value, str):
        errors.append(f'{label} must be a string')
        return False
    if not (minimum <= len(value) <= maximum):
        errors.append(f'{label} must be {minimum}...{maximum} characters')
        return False
    if nonempty and not value.strip():
        errors.append(f'{label} must be nonempty')
        return False
    if not no_control_characters(value):
        errors.append(f'{label} must not contain control characters')
        return False
    return True


def normalize_search_key(name: str) -> str:
    """Reference producer normalization: NFKC, case-fold, strip marks, collapse whitespace."""
    folded = unicodedata.normalize('NFKC', name).casefold()
    decomposed = unicodedata.normalize('NFD', folded)
    without_marks = ''.join(char for char in decomposed if not unicodedata.combining(char))
    recomposed = unicodedata.normalize('NFKC', without_marks)
    return ' '.join(recomposed.split())


def compact_forbidden_key(key: str) -> str:
    return key.lower().replace('_', '').replace('-', '')


def is_forbidden_key(key: str) -> bool:
    compact = compact_forbidden_key(key)
    return compact in FORBIDDEN_COMPACT_KEYS or compact.endswith('url')


def scan_forbidden_content(value, path, errors):
    """Reject forbidden payload keys, embedded URLs, and HTML-bearing strings.

    Unknown non-forbidden extension keys remain legal, but their contents are
    still scanned because they are part of a pack or route object.
    """
    stack = [(value, path)]
    seen = set()
    while stack:
        current, current_path = stack.pop()
        if isinstance(current, dict):
            # JSON objects cannot contain reference cycles, but the iterative
            # guard also keeps malformed in-memory producer values safe.
            identity = id(current)
            if identity in seen:
                continue
            seen.add(identity)
            for key, child in current.items():
                child_path = f'{current_path}.{key}'
                if isinstance(key, str) and is_forbidden_key(key):
                    errors.append(f'{child_path}: forbidden geometry/profile/provenance/user/custom/URL/HTML field')
                stack.append((child, child_path))
        elif isinstance(current, list):
            identity = id(current)
            if identity in seen:
                continue
            seen.add(identity)
            for index, child in enumerate(current):
                stack.append((child, f'{current_path}[{index}]'))
        elif isinstance(current, str):
            if URL_TEXT_RE.search(current):
                errors.append(f'{current_path}: URLs are forbidden in route-index pack/route data')
            if HTML_TEXT_RE.search(current):
                errors.append(f'{current_path}: HTML-bearing fields are forbidden')


def scan_nonfinite_json_numbers(value, path, errors):
    """Reject NaN/infinity anywhere, including overflow such as 1e999 in x- fields."""
    stack = [(value, path)]
    seen = set()
    while stack:
        current, current_path = stack.pop()
        if isinstance(current, dict):
            identity = id(current)
            if identity in seen:
                continue
            seen.add(identity)
            for key, child in current.items():
                stack.append((child, f'{current_path}.{key}'))
        elif isinstance(current, list):
            identity = id(current)
            if identity in seen:
                continue
            seen.add(identity)
            for index, child in enumerate(current):
                stack.append((child, f'{current_path}[{index}]'))
        elif type(current) is float and not math.isfinite(current):
            errors.append(f'{current_path}: NaN and infinity are not valid artifact numbers')


def _object_without_duplicate_keys(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise DuplicateKeyError(f'duplicate JSON object key {key!r}')
        result[key] = value
    return result


def _reject_json_constant(value):
    raise ValueError(f'non-finite JSON number {value}')


def parse_json_bytes(raw: bytes, label: str):
    errors = []
    if raw.startswith(b'\xef\xbb\xbf'):
        errors.append(f'{label}: UTF-8 BOM is not allowed')
        return None, errors
    try:
        text = raw.decode('utf-8', errors='strict')
    except UnicodeDecodeError as error:
        errors.append(f'{label}: invalid UTF-8: {error}')
        return None, errors
    try:
        value = json.loads(
            text,
            object_pairs_hook=_object_without_duplicate_keys,
            parse_constant=_reject_json_constant,
        )
    except DuplicateKeyError as error:
        errors.append(f'{label}: {error}')
        return None, errors
    except RecursionError:
        errors.append(f'{label}: JSON nesting exceeds the parser limit')
        return None, errors
    except ValueError as error:
        errors.append(f'{label}: invalid JSON: {error}')
        return None, errors
    return value, errors


def parse_json_file(path: Path, label: str, max_bytes: int | None = None):
    try:
        if max_bytes is not None and Path(path).stat().st_size > max_bytes:
            return None, [f'{label}: {Path(path).stat().st_size} bytes exceeds the {max_bytes}-byte cap']
        if max_bytes is None:
            raw = Path(path).read_bytes()
        else:
            with open(path, 'rb') as stream:
                raw = stream.read(max_bytes + 1)
    except OSError as error:
        return None, [f'{label}: could not read {path}: {error}']
    if max_bytes is not None and len(raw) > max_bytes:
        return None, [f'{label}: {len(raw)} bytes exceeds the {max_bytes}-byte cap']
    return parse_json_bytes(raw, label)


def canonical_json_bytes(document) -> bytes:
    return (json.dumps(
        document,
        ensure_ascii=False,
        sort_keys=True,
        separators=(',', ':'),
        allow_nan=False,
    ) + '\n').encode('utf-8')


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, 'rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def validate_https_url(value, label: str, errors, max_bytes=2048) -> bool:
    if not isinstance(value, str) or not value:
        errors.append(f'{label}: URL must be a nonempty string')
        return False
    if len(value.encode('utf-8')) > max_bytes:
        errors.append(f'{label}: URL exceeds {max_bytes} bytes')
        return False
    if not no_control_characters(value):
        errors.append(f'{label}: URL must not contain control characters')
        return False
    try:
        parts = urlsplit(value)
        # Accessing .port validates malformed port text.
        _ = parts.port
    except ValueError as error:
        errors.append(f'{label}: URL is malformed: {error}')
        return False
    if parts.scheme.lower() != 'https' or not parts.hostname:
        errors.append(f'{label}: URL must be an absolute HTTPS URL')
        return False
    if parts.username is not None or parts.password is not None:
        errors.append(f'{label}: URL must not contain a username or password')
        return False
    if parts.fragment:
        errors.append(f'{label}: URL must not contain a fragment')
        return False
    return True


def validate_catalog_document(document, label='catalog'):
    errors = []
    packs = {}
    if not isinstance(document, dict):
        return None, [f'{label}: top-level JSON value must be an object']
    if type(document.get('schemaVersion')) is not int or document.get('schemaVersion') != 1:
        errors.append(f'{label}: schemaVersion must be exactly integer 1')
    raw_packs = document.get('packs')
    if not isinstance(raw_packs, list):
        errors.append(f'{label}: packs must be an array')
        raw_packs = []
    for index, pack in enumerate(raw_packs):
        pack_label = f'{label}.packs[{index}]'
        if not isinstance(pack, dict):
            errors.append(f'{pack_label}: must be an object')
            continue
        region_id = pack.get('regionID')
        if not isinstance(region_id, str) or not CATALOG_REGION_ID_RE.fullmatch(region_id):
            errors.append(f'{pack_label}.regionID: invalid catalog region ID')
            region_id = None
        elif region_id in packs:
            errors.append(f'{pack_label}.regionID: duplicate catalog region ID {region_id!r}')
        for key in ('name', 'revision'):
            value = pack.get(key)
            if not isinstance(value, str) or not value.strip() or not no_control_characters(value):
                errors.append(f'{pack_label}.{key}: must be nonempty text without control characters')
        pack_kind = pack.get('packKind', 'standard')
        if pack_kind not in PACK_KINDS:
            errors.append(f'{pack_label}.packKind: must be standard, ultralight, or thru-hike when present')
            pack_kind = 'standard'
        if type(pack.get('bytes')) is not int or not (22 <= pack.get('bytes', -1) <= 1_073_741_824):
            errors.append(f'{pack_label}.bytes: must be an integer in 22...1073741824')
        sha256 = pack.get('sha256')
        if not isinstance(sha256, str) or not HEX_SHA256_RE.fullmatch(sha256):
            errors.append(f'{pack_label}.sha256: must be exactly 64 hexadecimal characters')
        validate_https_url(pack.get('downloadURL'), f'{pack_label}.downloadURL', errors)
        if region_id is not None and region_id not in packs:
            copied = dict(pack)
            copied['effectivePackKind'] = pack_kind
            packs[region_id] = copied
    return {'document': document, 'packs': packs}, errors


def load_catalog(path: Path):
    document, errors = parse_json_file(Path(path), 'catalog', MAX_CATALOG_BYTES)
    if document is None:
        return None, errors
    catalog, catalog_errors = validate_catalog_document(document)
    errors.extend(catalog_errors)
    return catalog, errors


def validate_timestamp_field(value, label, errors):
    if not valid_utc_timestamp(value):
        errors.append(f'{label}: must be an RFC 3339 UTC timestamp ending in Z')
        return False
    return True


def validate_conditional_pair(container, value_key, source_key, value_max, source_max,
                              label, errors):
    value = container.get(value_key)
    source = container.get(source_key)
    if (value is None) != (source is None):
        errors.append(f'{label}: {value_key} and {source_key} must either both be absent/null or both be nonempty')
        return
    if value is None:
        return
    validate_length_string(value, f'{label}.{value_key}', 1, value_max, errors, nonempty=True)
    validate_length_string(source, f'{label}.{source_key}', 1, source_max, errors, nonempty=True)


def validate_route(route, label, errors):
    if not isinstance(route, dict):
        errors.append(f'{label}: route must be an object')
        return None
    # scan_forbidden_content is invoked once at the pack-section level and
    # recursively covers every route object; do not duplicate those errors here.
    required = (
        'id', 'name', 'normalizedName', 'tripType', 'distanceMeters',
        'gainMeters', 'bounds', 'routeRevision', 'updatedAt',
    )
    for key in required:
        if key not in route:
            errors.append(f'{label}.{key}: required field is missing')

    route_id = route.get('id')
    valid_id = isinstance(route_id, str) and 1 <= len(route_id) <= 128 and ROUTE_ID_RE.fullmatch(route_id)
    if not valid_id:
        errors.append(f'{label}.id: must be 1...128 characters matching ^[a-z0-9]+(?:-[a-z0-9]+)*$')

    name = route.get('name')
    name_valid = validate_length_string(name, f'{label}.name', 1, 160, errors)
    normalized = route.get('normalizedName')
    normalized_valid = validate_length_string(normalized, f'{label}.normalizedName', 1, 256, errors)
    if name_valid and normalized_valid and normalized != normalize_search_key(name):
        errors.append(f'{label}.normalizedName: does not match the reference NFKC/case-folded normalization of name')

    if route.get('tripType') not in TRIP_TYPES:
        errors.append(f'{label}.tripType: must be out-and-back, loop, or point-to-point')

    distance = route.get('distanceMeters')
    if not finite_number(distance) or not (0 <= distance <= 10_000_000):
        errors.append(f'{label}.distanceMeters: must be a finite number in 0...10000000')
    gain = route.get('gainMeters')
    if not finite_number(gain) or not (0 <= gain <= 1_000_000):
        errors.append(f'{label}.gainMeters: must be a finite number in 0...1000000')
    if 'lossMeters' in route and route.get('lossMeters') is not None:
        loss = route.get('lossMeters')
        if not finite_number(loss) or not (0 <= loss <= 1_000_000):
            errors.append(f'{label}.lossMeters: must be null or a finite number in 0...1000000')

    bounds = route.get('bounds')
    if not isinstance(bounds, dict):
        errors.append(f'{label}.bounds: must be an object')
    else:
        expected_keys = {'west', 'south', 'east', 'north'}
        missing = sorted(expected_keys - set(bounds))
        extra = sorted(set(bounds) - expected_keys)
        if missing:
            errors.append(f'{label}.bounds: missing keys {", ".join(missing)}')
        if extra:
            errors.append(f'{label}.bounds: unsupported keys {", ".join(extra)}')
        west, south, east, north = (bounds.get(key) for key in ('west', 'south', 'east', 'north'))
        if not all(finite_number(value) for value in (west, south, east, north)):
            errors.append(f'{label}.bounds: coordinates must be finite numbers')
        else:
            if not (-180 <= west <= 180 and -180 <= east <= 180):
                errors.append(f'{label}.bounds: longitudes must be in -180...180')
            if not (-85 <= south <= 85 and -85 <= north <= 85):
                errors.append(f'{label}.bounds: latitudes must be in -85...85')
            if not west < east:
                errors.append(f'{label}.bounds: west must be less than east')
            if not south < north:
                errors.append(f'{label}.bounds: south must be less than north')

    if 'startCoordinate' in route and route.get('startCoordinate') is not None:
        coordinate = route.get('startCoordinate')
        if not (isinstance(coordinate, list) and len(coordinate) == 2):
            errors.append(f'{label}.startCoordinate: must be [longitude,latitude]')
        else:
            lon, lat = coordinate
            if not (finite_number(lon) and finite_number(lat)):
                errors.append(f'{label}.startCoordinate: coordinates must be finite numbers')
            elif not (-180 <= lon <= 180 and -85 <= lat <= 85):
                errors.append(f'{label}.startCoordinate: outside the longitude/latitude ranges')

    for key in ('startName', 'endName'):
        if key in route and route.get(key) is not None:
            validate_length_string(route.get(key), f'{label}.{key}', 0, 160, errors)

    revision = route.get('routeRevision')
    if type(revision) is not int or not (1 <= revision <= 2_147_483_647):
        errors.append(f'{label}.routeRevision: must be an integer in 1...2147483647')
    validate_timestamp_field(route.get('updatedAt'), f'{label}.updatedAt', errors)

    if 'aliases' in route:
        aliases = route.get('aliases')
        if not isinstance(aliases, list):
            errors.append(f'{label}.aliases: must be an array when present')
        else:
            if len(aliases) > 8:
                errors.append(f'{label}.aliases: at most 8 entries are allowed')
            seen_aliases = set()
            for alias_index, alias in enumerate(aliases):
                alias_label = f'{label}.aliases[{alias_index}]'
                if validate_length_string(alias, alias_label, 1, 120, errors):
                    if alias in seen_aliases:
                        errors.append(f'{alias_label}: duplicate alias')
                    seen_aliases.add(alias)

    validate_conditional_pair(route, 'difficulty', 'difficultySource', 80, 160, label, errors)
    validate_conditional_pair(route, 'area', 'areaSource', 120, 160, label, errors)
    return route_id if valid_id else None


def validate_artifact_document(document, catalog=None):
    """Validate the schema-v2 data model, ordering, caps, and optional catalog binding."""
    errors = []
    warnings = []
    pack_count = 0
    route_count = 0
    if not isinstance(document, dict):
        return {
            'errors': ['artifact: top-level JSON value must be an object'],
            'warnings': warnings,
            'packCount': 0,
            'routeCount': 0,
            'packsByRegion': {},
        }

    scan_nonfinite_json_numbers(document, 'artifact', errors)
    for key in ('format', 'schemaVersion', 'indexRevision', 'generatedAt', 'producer', 'packs'):
        if key not in document:
            errors.append(f'artifact.{key}: required field is missing')
    if document.get('format') != FORMAT:
        errors.append(f'artifact.format: must be exactly {FORMAT!r}')
    if type(document.get('schemaVersion')) is not int or document.get('schemaVersion') != 2:
        errors.append('artifact.schemaVersion: must be exactly integer 2')
    validate_length_string(document.get('indexRevision'), 'artifact.indexRevision', 1, 128, errors)
    validate_timestamp_field(document.get('generatedAt'), 'artifact.generatedAt', errors)

    producer = document.get('producer')
    if not isinstance(producer, dict):
        errors.append('artifact.producer: must be an object')
    else:
        validate_length_string(producer.get('name'), 'artifact.producer.name', 1, 80, errors)
        validate_length_string(producer.get('version'), 'artifact.producer.version', 1, 80, errors)

    raw_packs = document.get('packs')
    if not isinstance(raw_packs, list):
        errors.append('artifact.packs: must be an array')
        raw_packs = []
    if len(raw_packs) > MAX_PACKS:
        errors.append(f'artifact.packs: {len(raw_packs)} exceeds the {MAX_PACKS}-pack cap')

    packs_by_region = {}
    region_sequence = []
    for pack_index, pack in enumerate(raw_packs):
        pack_label = f'artifact.packs[{pack_index}]'
        if not isinstance(pack, dict):
            errors.append(f'{pack_label}: pack section must be an object')
            continue
        scan_forbidden_content(pack, pack_label, errors)
        for key in ('regionID', 'packRevision', 'packName', 'packKind', 'routes'):
            if key not in pack:
                errors.append(f'{pack_label}.{key}: required field is missing')

        region_id = pack.get('regionID')
        region_valid = isinstance(region_id, str) and bool(REGION_ID_RE.fullmatch(region_id))
        if not region_valid:
            errors.append(f'{pack_label}.regionID: must match ^[A-Za-z0-9][A-Za-z0-9_-]{{0,79}}$')
        else:
            region_sequence.append(region_id)
            if region_id in packs_by_region:
                errors.append(f'{pack_label}.regionID: duplicate pack section for {region_id!r}')
        validate_length_string(pack.get('packRevision'), f'{pack_label}.packRevision', 1, 128, errors)
        validate_length_string(pack.get('packName'), f'{pack_label}.packName', 1, 160, errors)
        pack_kind = pack.get('packKind')
        if pack_kind not in PACK_KINDS:
            errors.append(f'{pack_label}.packKind: must be standard, ultralight, or thru-hike')

        route_catalog_revision = pack.get('routeCatalogRevision')
        route_catalog_sha256 = pack.get('routeCatalogSha256')
        if (route_catalog_revision is None) != (route_catalog_sha256 is None):
            errors.append(f'{pack_label}: routeCatalogRevision and routeCatalogSha256 must either both be absent/null or both be present')
        if route_catalog_revision is not None:
            validate_length_string(
                route_catalog_revision,
                f'{pack_label}.routeCatalogRevision', 1, 128, errors)
        if route_catalog_sha256 is not None and (
                not isinstance(route_catalog_sha256, str) or not SHA256_RE.fullmatch(route_catalog_sha256)):
            errors.append(f'{pack_label}.routeCatalogSha256: must be exactly 64 lowercase hex characters')

        routes = pack.get('routes')
        if not isinstance(routes, list):
            errors.append(f'{pack_label}.routes: must be an array')
            routes = []
        if len(routes) > MAX_ROUTES_PER_PACK:
            errors.append(f'{pack_label}.routes: {len(routes)} exceeds the {MAX_ROUTES_PER_PACK}-route pack cap')
        if pack_kind == 'ultralight' and routes:
            errors.append(f'{pack_label}.routes: ultralight pack sections must be empty')
        if routes and (route_catalog_revision is None or route_catalog_sha256 is None):
            errors.append(f'{pack_label}: nonempty routes require routeCatalogRevision and routeCatalogSha256')

        route_ids = []
        seen_route_ids = set()
        for route_index, route in enumerate(routes):
            route_label = f'{pack_label}.routes[{route_index}]'
            valid_route_id = validate_route(route, route_label, errors)
            if valid_route_id is not None:
                route_ids.append(valid_route_id)
                if valid_route_id in seen_route_ids:
                    errors.append(f'{route_label}.id: duplicate route id {valid_route_id!r} within pack')
                seen_route_ids.add(valid_route_id)
        if route_ids != sorted(route_ids):
            errors.append(f'{pack_label}.routes: routes are not in canonical ascending id order')

        route_count += len(routes)
        pack_count += 1
        if region_valid:
            packs_by_region[region_id] = pack

    if region_sequence != sorted(region_sequence):
        errors.append('artifact.packs: pack sections are not in canonical ascending regionID order')
    if route_count > MAX_TOTAL_ROUTES:
        errors.append(f'artifact: {route_count} routes exceeds the {MAX_TOTAL_ROUTES}-route artifact cap')

    if catalog is not None:
        catalog_packs = catalog.get('packs', {})
        for region_id, pack in packs_by_region.items():
            catalog_pack = catalog_packs.get(region_id)
            pack_label = f'artifact pack {region_id!r}'
            if catalog_pack is None:
                errors.append(f'{pack_label}: no matching candidate catalog pack')
                continue
            comparisons = (
                ('packRevision', 'revision'),
                ('packName', 'name'),
                ('packKind', 'effectivePackKind'),
            )
            for artifact_key, catalog_key in comparisons:
                if pack.get(artifact_key) != catalog_pack.get(catalog_key):
                    errors.append(
                        f'{pack_label}.{artifact_key}: catalog mismatch; expected '
                        f'{catalog_pack.get(catalog_key)!r}, got {pack.get(artifact_key)!r}')

    return {
        'errors': errors,
        'warnings': warnings,
        'packCount': pack_count,
        'routeCount': route_count,
        'packsByRegion': packs_by_region,
    }


def gzip_header_facts(data: bytes):
    if len(data) < 10 or not data.startswith(GZIP_MAGIC):
        return None
    method = data[2]
    flags = data[3]
    mtime = int.from_bytes(data[4:8], 'little')
    return {
        'method': method,
        'flags': flags,
        'mtime': mtime,
        'hasFilename': bool(flags & 0x08),
        'reproducible': method == 8 and flags == 0 and mtime == 0,
    }


def decompress_gzip_single_member_capped(data: bytes):
    try:
        decompressor = zlib.decompressobj(16 + zlib.MAX_WBITS)
        output = decompressor.decompress(data, MAX_DECOMPRESSED_BYTES + 1)
    except zlib.error as error:
        return None, f'artifact: invalid gzip stream: {error}'
    # Do not call flush() before this check: flush() is not max_length-capped
    # and would materialize the remainder of a gzip bomb.  When len(output) is
    # within the cap, the cap+1 allowance proves output was not truncated by
    # max_length, and flush() has no additional payload for a valid member.
    if len(output) > MAX_DECOMPRESSED_BYTES:
        return None, (
            f'artifact: decompressed JSON exceeds the {MAX_DECOMPRESSED_BYTES}-byte cap '
            '(possible gzip bomb)')
    if decompressor.unconsumed_tail:
        return None, f'artifact: decompression stopped before the input was consumed'
    if not decompressor.eof:
        return None, 'artifact: truncated or otherwise invalid gzip stream'
    if decompressor.unused_data:
        return None, 'artifact: gzip trailing garbage or multi-member concatenation is not allowed'
    return output, None


def load_artifact(path: Path) -> ArtifactLoadResult:
    path = Path(path)
    result = ArtifactLoadResult(path=path)
    try:
        stat_size = path.stat().st_size
        with open(path, 'rb') as stream:
            prefix = stream.read(2)
            is_gzip = prefix == GZIP_MAGIC
            byte_cap = MAX_COMPRESSED_BYTES if is_gzip else MAX_DECOMPRESSED_BYTES
            if stat_size > byte_cap:
                result.encoding = 'gzip' if is_gzip else 'identity'
                if is_gzip:
                    result.compressed_bytes = stat_size
                    result.errors.append(
                        f'artifact: compressed byte count {stat_size} exceeds the {MAX_COMPRESSED_BYTES}-byte cap')
                else:
                    result.decompressed_bytes = stat_size
                    result.errors.append(
                        f'artifact: uncompressed JSON byte count {stat_size} exceeds the {MAX_DECOMPRESSED_BYTES}-byte cap')
                return result
            # Read at most cap+1 bytes so a file changing underneath the
            # validator cannot defeat the allocation cap.
            data = prefix + stream.read(byte_cap + 1 - len(prefix))
    except OSError as error:
        result.errors.append(f'artifact: could not read {path}: {error}')
        return result
    result.input_bytes = data

    if data.startswith(GZIP_MAGIC):
        result.encoding = 'gzip'
        result.compressed_bytes = len(data)
        result.sha256 = sha256_bytes(data)
        if len(data) < MIN_COMPRESSED_BYTES:
            result.errors.append(
                f'artifact: compressed byte count {len(data)} is below the {MIN_COMPRESSED_BYTES}-byte minimum')
        if len(data) > MAX_COMPRESSED_BYTES:
            result.errors.append(
                f'artifact: compressed byte count {len(data)} exceeds the {MAX_COMPRESSED_BYTES}-byte cap')
            return result
        facts = gzip_header_facts(data)
        result.gzip_reproducible_header = bool(facts and facts['reproducible'])
        raw, error = decompress_gzip_single_member_capped(data)
        if error:
            result.errors.append(error)
            return result
    else:
        result.encoding = 'identity'
        result.decompressed_bytes = len(data)
        if len(data) > MAX_DECOMPRESSED_BYTES:
            result.errors.append(
                f'artifact: uncompressed JSON byte count {len(data)} exceeds the {MAX_DECOMPRESSED_BYTES}-byte cap')
            return result
        raw = data

    result.decompressed_bytes = len(raw)
    result.decompressed_json = raw
    document, parse_errors = parse_json_bytes(raw, 'artifact')
    result.errors.extend(parse_errors)
    result.document = document
    if document is not None:
        try:
            result.canonical_wire_format = raw == canonical_json_bytes(document)
        except (TypeError, ValueError, RecursionError):
            result.canonical_wire_format = False
    return result


def validate_descriptor_object(descriptor, label: str, errors, *, require_url: bool):
    if not isinstance(descriptor, dict):
        errors.append(f'{label}: routesIndex descriptor must be an object')
        return None
    if type(descriptor.get('schemaVersion')) is not int or descriptor.get('schemaVersion') != 2:
        errors.append(f'{label}.schemaVersion: must be exactly integer 2')
    encoding = descriptor.get('encoding')
    if not isinstance(encoding, str) or not encoding or len(encoding) > 32 or not encoding.isascii():
        errors.append(f'{label}.encoding: must be a nonempty ASCII token of at most 32 characters')
    elif encoding != 'gzip':
        errors.append(f'{label}.encoding: schemaVersion 2 requires exactly "gzip"')
    byte_count = descriptor.get('bytes')
    if type(byte_count) is not int or not (MIN_COMPRESSED_BYTES <= byte_count <= MAX_COMPRESSED_BYTES):
        errors.append(f'{label}.bytes: must be an integer in {MIN_COMPRESSED_BYTES}...{MAX_COMPRESSED_BYTES}')
    digest = descriptor.get('sha256')
    if not isinstance(digest, str) or not SHA256_RE.fullmatch(digest):
        errors.append(f'{label}.sha256: must be exactly 64 lowercase hex characters')
    if require_url or 'url' in descriptor:
        validate_https_url(descriptor.get('url'), f'{label}.url', errors)
    return descriptor


def validate_descriptor_against_artifact(descriptor, label, compressed_bytes, digest, errors):
    if descriptor is None:
        return
    actual_bytes = descriptor.get('bytes')
    actual_sha256 = descriptor.get('sha256')
    if type(actual_bytes) is int and actual_bytes != compressed_bytes:
        errors.append(f'{label}.bytes: compressed-size mismatch; expected {actual_bytes}, actual {compressed_bytes}')
    if isinstance(actual_sha256, str) and SHA256_RE.fullmatch(actual_sha256) and actual_sha256 != digest:
        errors.append(f'{label}.sha256: compressed-digest mismatch; expected {actual_sha256}, actual {digest}')


def load_descriptor_file(path: Path):
    document, errors = parse_json_file(Path(path), 'descriptor', 65_536)
    if document is None:
        return None, errors
    descriptor = document
    if isinstance(document, dict) and 'routesIndex' in document:
        descriptor = document.get('routesIndex')
    descriptor_errors = []
    validated = validate_descriptor_object(descriptor, 'descriptor', descriptor_errors, require_url=False)
    errors.extend(descriptor_errors)
    return validated, errors


def table_columns(db, table):
    return [row[1] for row in db.execute(f'PRAGMA table_info({table})')]


def inspect_routes_sqlite(path: Path):
    """Read schema-v2 metadata columns only from a routes.sqlite file.

    Geometry/profile/provenance blobs are never selected or copied into the
    route index.  Structural checks here complement, rather than replace, the
    full package validator's geometry and dependency checks.
    """
    path = Path(path).resolve()
    result = {
        'path': path,
        'sha256': None,
        'meta': {},
        'routes': [],
        'rowCount': 0,
        'errors': [],
    }
    errors = result['errors']
    try:
        result['sha256'] = sha256_file(path)
    except OSError as error:
        errors.append(f'{path}: could not read routes.sqlite: {error}')
        return result

    try:
        uri = path.as_uri() + '?mode=ro'
        db = sqlite3.connect(uri, uri=True)
    except (OSError, sqlite3.Error, ValueError) as error:
        errors.append(f'{path}: could not open SQLite read-only: {error}')
        return result

    try:
        try:
            user_version = db.execute('PRAGMA user_version').fetchone()[0]
        except sqlite3.Error as error:
            errors.append(f'{path}: could not read PRAGMA user_version: {error}')
            return result
        if user_version != 2:
            errors.append(f'{path}: PRAGMA user_version is {user_version}, not 2')
        try:
            quick_check = db.execute('PRAGMA quick_check').fetchone()[0]
            if quick_check != 'ok':
                errors.append(f'{path}: SQLite quick_check failed: {quick_check}')
        except sqlite3.Error as error:
            errors.append(f'{path}: SQLite quick_check could not run: {error}')

        try:
            route_columns = set(table_columns(db, 'routes'))
            detail_columns = set(table_columns(db, 'route_details'))
        except sqlite3.Error as error:
            errors.append(f'{path}: could not inspect required tables: {error}')
            return result
        missing_route_columns = sorted(REQUIRED_ROUTE_COLUMNS - route_columns)
        missing_detail_columns = sorted(REQUIRED_DETAIL_COLUMNS - detail_columns)
        if missing_route_columns:
            errors.append(f'{path}: routes table missing columns: {", ".join(missing_route_columns)}')
        if missing_detail_columns:
            errors.append(f'{path}: route_details table missing columns: {", ".join(missing_detail_columns)}')
        if missing_route_columns or missing_detail_columns:
            return result

        try:
            meta_rows = list(db.execute('SELECT key,value FROM meta'))
        except sqlite3.Error as error:
            errors.append(f'{path}: could not read meta table: {error}')
            return result
        meta = dict(meta_rows)
        result['meta'] = meta
        for key in REQUIRED_META_KEYS:
            if key not in meta:
                errors.append(f'{path}: meta missing {key}')
        if meta.get('schemaVersion') != '2':
            errors.append(f'{path}: meta schemaVersion is not exactly "2"')
        region_id = meta.get('regionID')
        if not isinstance(region_id, str) or not REGION_ID_RE.fullmatch(region_id):
            errors.append(f'{path}: meta regionID is invalid')
        for key in ('catalogRevision', 'compatibleMapRevision'):
            validate_length_string(meta.get(key), f'{path}: meta {key}', 1, 128, errors)
        validate_timestamp_field(meta.get('generatedAt'), f'{path}: meta generatedAt', errors)
        try:
            json.loads(meta.get('dependenciesJson', ''))
        except (TypeError, ValueError) as error:
            errors.append(f'{path}: meta dependenciesJson is not valid JSON: {error}')

        try:
            rows = list(db.execute(
                'SELECT id,name,normalized_name,trip_type,status,distance_m,gain_m,loss_m,'
                'difficulty,difficulty_source,area,area_source,west,south,east,north,'
                'start_name,end_name,start_lon,start_lat,end_lon,end_lat,route_revision,updated_at '
                'FROM routes ORDER BY id'
            ))
            detail_count = db.execute('SELECT COUNT(*) FROM route_details').fetchone()[0]
            foreign_key_violations = list(db.execute('PRAGMA foreign_key_check'))
        except sqlite3.Error as error:
            errors.append(f'{path}: could not read route metadata: {error}')
            return result
        if detail_count != len(rows):
            errors.append(f'{path}: route/detail count mismatch: {len(rows)} routes, {detail_count} details')
        if foreign_key_violations:
            errors.append(f'{path}: SQLite foreign key violations are present')

        seen_ids = set()
        converted = []
        for row in rows:
            (route_id, name, normalized_name, trip_type, status, distance_m, gain_m, loss_m,
             difficulty, difficulty_source, area, area_source, west, south, east, north,
             start_name, end_name, start_lon, start_lat, end_lon, end_lat,
             route_revision, updated_at) = row
            if route_id in seen_ids:
                errors.append(f'{path}: duplicate route id {route_id!r}')
            seen_ids.add(route_id)
            if status != 'published':
                errors.append(f'{path}: route {route_id!r} status is {status!r}, not "published"')
            route = {
                'id': route_id,
                'name': name,
                'normalizedName': normalized_name,
                'tripType': trip_type,
                'distanceMeters': distance_m,
                'gainMeters': gain_m,
                'bounds': {
                    'west': west,
                    'south': south,
                    'east': east,
                    'north': north,
                },
                'routeRevision': route_revision,
                'updatedAt': updated_at,
            }
            if loss_m is not None:
                route['lossMeters'] = loss_m
            if start_lon is not None or start_lat is not None:
                route['startCoordinate'] = [start_lon, start_lat]
            if start_name is not None:
                route['startName'] = start_name
            if end_name is not None:
                route['endName'] = end_name
            if difficulty is not None or difficulty_source is not None:
                route['difficulty'] = difficulty
                route['difficultySource'] = difficulty_source
            if area is not None or area_source is not None:
                route['area'] = area
                route['areaSource'] = area_source
            converted.append(route)
        result['routes'] = converted
        result['rowCount'] = len(rows)
    finally:
        db.close()
    return result


def parse_pack_argument(value: str):
    if '=' not in value:
        return None, f'--pack must use REGION_ID=PATH form, got {value!r}'
    region_id, raw_path = value.split('=', 1)
    if not REGION_ID_RE.fullmatch(region_id):
        return None, f'--pack region ID {region_id!r} is invalid'
    if not raw_path:
        return None, f'--pack path for {region_id!r} is empty'
    return (region_id, Path(raw_path)), None


def load_pack_metadata_file(path: Path):
    path = Path(path)
    document, errors = parse_json_file(path, 'pack metadata', 65_536)
    specs = []
    if document is None:
        return specs, errors
    if not isinstance(document, dict):
        return specs, errors + ['pack metadata: top-level JSON value must be an object']
    if type(document.get('schemaVersion')) is not int or document.get('schemaVersion') != 1:
        errors.append('pack metadata: schemaVersion must be exactly integer 1')
    entries = document.get('packs')
    if not isinstance(entries, list):
        errors.append('pack metadata: packs must be an array')
        entries = []
    allowed_keys = {'regionID', 'routesSqlite', 'packRevision', 'packName', 'packKind'}
    seen_regions = set()
    for index, entry in enumerate(entries):
        label = f'pack metadata packs[{index}]'
        if not isinstance(entry, dict):
            errors.append(f'{label}: must be an object')
            continue
        unsupported = sorted(set(entry) - allowed_keys)
        if unsupported:
            errors.append(f'{label}: unsupported fields {", ".join(unsupported)}')
        region_id = entry.get('regionID')
        if not isinstance(region_id, str) or not REGION_ID_RE.fullmatch(region_id):
            errors.append(f'{label}.regionID: invalid region ID')
            continue
        if region_id in seen_regions:
            errors.append(f'{label}.regionID: duplicate input mapping for {region_id!r}')
        seen_regions.add(region_id)
        raw_database = entry.get('routesSqlite')
        if not isinstance(raw_database, str) or not raw_database:
            errors.append(f'{label}.routesSqlite: must be a nonempty path string')
            continue
        database_path = Path(raw_database)
        if not database_path.is_absolute():
            database_path = path.parent / database_path
        assertions = {}
        for key in ('packRevision', 'packName', 'packKind'):
            if key in entry:
                assertions[key] = entry[key]
        specs.append(PackInput(region_id, database_path, assertions, str(path)))
    return specs, errors


def collect_pack_inputs(positional_paths=(), database_options=(), pack_options=(),
                        metadata_files=(), *, require_inputs=False):
    specs = []
    errors = []
    for raw_path in positional_paths:
        specs.append(PackInput(None, Path(raw_path), {}, 'positional database'))
    for raw_path in database_options:
        specs.append(PackInput(None, Path(raw_path), {}, '--database'))
    for option in pack_options:
        parsed, error = parse_pack_argument(option)
        if error:
            errors.append(error)
        else:
            region_id, database_path = parsed
            specs.append(PackInput(region_id, database_path, {}, '--pack'))
    for metadata_file in metadata_files:
        metadata_specs, metadata_errors = load_pack_metadata_file(Path(metadata_file))
        specs.extend(metadata_specs)
        errors.extend(metadata_errors)

    seen_paths = {}
    seen_keyed_regions = {}
    for spec in specs:
        resolved = spec.path.expanduser()
        try:
            resolved_key = str(resolved.resolve(strict=False)).lower()
        except OSError:
            resolved_key = str(resolved).lower()
        if resolved_key in seen_paths:
            errors.append(f'duplicate routes.sqlite input path {spec.path} ({spec.source} and {seen_paths[resolved_key]})')
        else:
            seen_paths[resolved_key] = spec.source
        if spec.region_id is not None:
            if spec.region_id in seen_keyed_regions:
                errors.append(f'duplicate input mapping for region {spec.region_id!r}')
            else:
                seen_keyed_regions[spec.region_id] = spec.source
    if require_inputs and not specs:
        errors.append('at least one routes.sqlite input is required (positional, --database, --pack, or --pack-metadata)')
    return specs, errors


def validate_mapping_assertions(spec: PackInput, catalog_pack, errors):
    if not spec.assertions:
        return
    comparisons = (
        ('packRevision', 'revision'),
        ('packName', 'name'),
        ('packKind', 'effectivePackKind'),
    )
    for assertion_key, catalog_key in comparisons:
        if assertion_key in spec.assertions and spec.assertions[assertion_key] != catalog_pack.get(catalog_key):
            errors.append(
                f'{spec.source}: {assertion_key} for {spec.region_id!r} is {spec.assertions[assertion_key]!r}, '
                f'but candidate catalog has {catalog_pack.get(catalog_key)!r}')


def strip_null_optional_route_fields(route):
    if not isinstance(route, dict):
        return route
    return {
        key: value for key, value in route.items()
        if not (key in OPTIONAL_NULL_ROUTE_KEYS and value is None)
    }


def comparable_routes(routes):
    return [strip_null_optional_route_fields(route) for route in routes]


def verify_sqlite_inputs(specs, document_packs, catalog, errors):
    seen_regions = {}
    verified = 0
    for spec in specs:
        extracted = inspect_routes_sqlite(spec.path)
        path_label = str(spec.path)
        errors.extend(extracted['errors'])
        meta = extracted['meta']
        actual_region = meta.get('regionID')
        if spec.region_id is not None and actual_region != spec.region_id:
            errors.append(
                f'{path_label}: SQLite meta regionID {actual_region!r} does not match mapped region {spec.region_id!r}')
        region_id = spec.region_id or actual_region
        if not isinstance(region_id, str) or not REGION_ID_RE.fullmatch(region_id):
            errors.append(f'{path_label}: cannot determine a valid regionID for this routes.sqlite input')
            continue
        if region_id in seen_regions:
            errors.append(f'{path_label}: duplicate routes.sqlite input for region {region_id!r} (also {seen_regions[region_id]})')
            continue
        seen_regions[region_id] = path_label

        section = document_packs.get(region_id)
        if section is None:
            errors.append(f'{path_label}: artifact has no pack section for mapped region {region_id!r}')
            continue
        catalog_pack = catalog.get('packs', {}).get(region_id) if catalog else None
        if catalog_pack is not None:
            validate_mapping_assertions(spec, catalog_pack, errors)

        if meta.get('compatibleMapRevision') != section.get('packRevision'):
            errors.append(
                f'{path_label}: compatibleMapRevision {meta.get("compatibleMapRevision")!r} does not match '
                f'indexed packRevision {section.get("packRevision")!r}')
        if extracted['sha256'] != section.get('routeCatalogSha256'):
            errors.append(
                f'{path_label}: routes.sqlite sha256 mismatch; artifact has {section.get("routeCatalogSha256")!r}, '
                f'actual {extracted["sha256"]!r}')
        if meta.get('catalogRevision') != section.get('routeCatalogRevision'):
            errors.append(
                f'{path_label}: catalogRevision mismatch; artifact has {section.get("routeCatalogRevision")!r}, '
                f'SQLite has {meta.get("catalogRevision")!r}')
        if comparable_routes(extracted['routes']) != comparable_routes(section.get('routes', [])):
            errors.append(f'{path_label}: extracted SQLite route metadata does not exactly match artifact routes')
        verified += 1
    return verified


def validate_command(args) -> int:
    errors = []
    warnings = []
    loaded = load_artifact(Path(args.artifact))
    errors.extend(loaded.errors)
    warnings.extend(loaded.warnings)

    validation = {
        'errors': [],
        'warnings': [],
        'packCount': 0,
        'routeCount': 0,
        'packsByRegion': {},
    }
    catalog = None
    descriptor_status = 'not-checked'
    sqlite_status = 'not-requested'
    sqlite_verified = 0

    if loaded.document is not None:
        if args.schema_only:
            validation = validate_artifact_document(loaded.document, catalog=None)
            if loaded.encoding == 'identity':
                warnings.append('schema-only input is uncompressed JSON, not a production gzip artifact')
            elif loaded.gzip_reproducible_header is False:
                warnings.append('gzip header is not the reproducible zero-mtime/no-filename form')
            if loaded.encoding == 'gzip' and not loaded.canonical_wire_format:
                warnings.append('decompressed JSON is not canonical producer serialization')
            descriptor_status = 'skipped'
        else:
            if loaded.encoding != 'gzip':
                errors.append('artifact: production validation requires a gzip-compressed input')
            if loaded.encoding == 'gzip' and loaded.gzip_reproducible_header is False:
                errors.append('artifact: gzip header must have zero mtime and no stored filename or extra fields')
            if loaded.encoding == 'gzip' and not loaded.canonical_wire_format:
                errors.append('artifact: decompressed JSON is not canonical sorted compact UTF-8 with one trailing newline')
            if not args.catalog:
                errors.append('--catalog is required unless --schema-only is used')
            else:
                catalog, catalog_errors = load_catalog(Path(args.catalog))
                errors.extend(catalog_errors)
                if catalog is not None:
                    validation = validate_artifact_document(loaded.document, catalog=catalog)
                else:
                    validation = validate_artifact_document(loaded.document, catalog=None)

            descriptors = []
            if args.descriptor:
                descriptor, descriptor_errors = load_descriptor_file(Path(args.descriptor))
                errors.extend(descriptor_errors)
                if descriptor is not None:
                    descriptors.append(('descriptor', descriptor))
            catalog_descriptor = None
            if catalog is not None and 'routesIndex' in catalog.get('document', {}):
                catalog_descriptor = catalog.get('document', {}).get('routesIndex')
                descriptor_errors = []
                validated_catalog_descriptor = validate_descriptor_object(
                    catalog_descriptor, 'catalog.routesIndex', descriptor_errors, require_url=True)
                errors.extend(descriptor_errors)
                if validated_catalog_descriptor is not None:
                    descriptors.append(('catalog.routesIndex', validated_catalog_descriptor))

            if not descriptors:
                descriptor_status = 'absent'
                if args.require_descriptor:
                    errors.append('no routesIndex descriptor was supplied for compressed digest validation')
            else:
                descriptor_status = 'matched'
                if loaded.compressed_bytes is not None and loaded.sha256 is not None:
                    for label, descriptor in descriptors:
                        validate_descriptor_against_artifact(
                            descriptor, label, loaded.compressed_bytes, loaded.sha256, errors)

            input_specs, input_errors = collect_pack_inputs(
                database_options=args.database or (),
                pack_options=args.pack or (),
                metadata_files=args.pack_metadata or (),
                require_inputs=False,
            )
            errors.extend(input_errors)
            if input_specs:
                sqlite_status = 'validated'
                sqlite_verified = verify_sqlite_inputs(
                    input_specs, validation.get('packsByRegion', {}), catalog, errors)

    errors.extend(validation.get('errors', []))
    warnings.extend(validation.get('warnings', []))

    report = {
        'valid': not errors,
        'mode': 'schema-only' if args.schema_only else 'production',
        'artifact': str(Path(args.artifact)),
        'inputEncoding': loaded.encoding,
        'compressedBytes': loaded.compressed_bytes,
        'decompressedBytes': loaded.decompressed_bytes,
        'sha256': loaded.sha256,
        'packCount': validation.get('packCount', 0),
        'routeCount': validation.get('routeCount', 0),
        'canonicalWireFormat': loaded.canonical_wire_format,
        'gzipReproducibleHeader': loaded.gzip_reproducible_header,
        'descriptorStatus': descriptor_status,
        'catalogConsistency': 'skipped' if args.schema_only else ('validated' if catalog is not None else 'not-validated'),
        'sqliteConsistency': sqlite_status,
        'sqliteInputsVerified': sqlite_verified,
        'errors': errors,
        'warnings': warnings,
    }
    if args.json:
        print(json.dumps(report, ensure_ascii=False, sort_keys=True, separators=(',', ':')))
    else:
        if report['valid']:
            print(f"valid: {report['packCount']} packs, {report['routeCount']} routes")
        else:
            print('invalid:')
            for error in errors:
                print(f'  - {error}')
        for warning in warnings:
            print(f'warning: {warning}')
    return 0 if not errors else 1


def make_argument_parser():
    parser = argparse.ArgumentParser(
        description='Validate a repository-level schema-v2 routes-index artifact.',
    )
    parser.add_argument('artifact', help='gzip artifact, or uncompressed JSON in --schema-only mode')
    parser.add_argument('--catalog', help='candidate repository catalog.json for exact pack consistency')
    parser.add_argument('--descriptor', help='bare routesIndex descriptor JSON or object containing routesIndex')
    parser.add_argument('--schema-only', action='store_true',
                        help='validate the schema/data caps only; permits uncompressed fixture JSON')
    parser.add_argument('--require-descriptor', action='store_true',
                        help='require a catalog or --descriptor digest/byte-count check')
    parser.add_argument('--database', action='append', default=[],
                        help='routes.sqlite path; region binding comes from SQLite meta')
    parser.add_argument('--pack', action='append', default=[],
                        help='explicit REGION_ID=path mapping for a routes.sqlite input')
    parser.add_argument('--pack-metadata', action='append', default=[],
                        help='JSON mapping file with schemaVersion 1 and packs[] regionID/routesSqlite entries')
    parser.add_argument('--json', action='store_true', help='print a machine-readable JSON report')
    return parser


def main(argv=None):
    args = make_argument_parser().parse_args(argv)
    return validate_command(args)


if __name__ == '__main__':
    sys.exit(main())
