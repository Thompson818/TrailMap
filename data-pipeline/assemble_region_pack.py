#!/usr/bin/env python3
"""Assemble a shippable, region-generic standard pack directory.

The component builders produce audit-friendly staging outputs.  This script is
the reusable final-copy step: it copies explicitly declared artifacts into a
clean package directory using standard runtime filenames, generates the exact
footprint ``coverage.json`` and ``icon.png``, hashes the shipped bytes, and
writes the schemaVersion-1 ``manifest.json`` consumed by the installer.  It
performs no network access and does not infer region-specific sources,
validation landmarks, or route content.

Configuration is JSON with this shape (paths are relative to the config file):

{
  "schemaVersion": 1,
  "regionID": "example-region",
  "name": "Example Region",
  "packKind": "standard",
  "footprint": {"path": "footprint.geojson"},
  "coverage": {"cellDegrees": 0.001},
  "capabilities": {"routing": true, "search": true},
  "rendering": {"tileSchema": "hydro-v1", "relief": "balanced"},
  "sources": [...],
  "icon": {"centerline": "centerline.geojson"},
  "artifacts": [
    {"id": "baseTiles", "source": "stage/base.pmtiles", "encoding": "identity",
     "required": true, "metadata": {"minZoom": 6, "maxZoom": 15}}
  ]
}

An artifact with ``id: "includedRoutes"`` must source a schema-v2
``routes.sqlite`` produced by the route-catalog publisher.  The assembler reads
its authoritative metadata, checks region/map compatibility and dependency
fingerprints against sibling artifacts, forces the contractual filename and
encoding, and records the exact shipped bytes/digest.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import shutil
import sqlite3
import sys
from datetime import datetime, timezone
from pathlib import Path

from PIL import Image, ImageDraw

SCHEMA_VERSION = 1
DEFAULT_CELL_DEGREES = 0.001
RECOGNIZED_TILE_SCHEMAS = {'ranked-v1', 'hydro-v1'}
RECOGNIZED_RELIEF = {'balanced', 'soft', 'high-detail'}
GENERATED_ROLES = {'coverage', 'icon'}

# Runtime fallback filenames documented in NEW-MAP-RUNBOOK.md.  Base/terrain/
# contour archive names are intentionally generic inside a pack; region identity
# is carried by the directory, regionID and manifest revision.
STANDARD_FILENAMES = {
    'baseTiles': 'base.pmtiles',
    'map': 'base.pmtiles',
    'basemap': 'base.pmtiles',
    'terrainTiles': 'terrain.pmtiles',
    'contours': 'contours.pmtiles',
    'routingGraph': 'graph.sqlite',
    'routing': 'graph.sqlite',
    'places': 'places.sqlite',
    'search': 'places.sqlite',
    'terrain': 'elevation.sqlite',
    'elevation': 'elevation.sqlite',
    'cartography': None,  # region-specific default filled below
    'includedRoutes': 'routes.sqlite',
}
COVERAGE_ARTIFACT_ROLES = {
    'terrainTiles', 'contours', 'routingGraph', 'routing', 'places', 'search',
    'terrain', 'elevation',
}
RESERVED_METADATA_KEYS = {
    'id', 'filename', 'bytes', 'downloadBytes', 'installedBytes', 'sha256',
    'encoding', 'required',
}
ALLOWED_ARTIFACT_KEYS = {'id', 'source', 'filename', 'encoding', 'required', 'metadata'}

ROUTE_REQUIRED_META_KEYS = (
    'schemaVersion', 'regionID', 'catalogRevision', 'compatibleMapRevision',
    'generatedAt', 'producer', 'license', 'attribution', 'profileAlgorithm',
    'profileSpacingMeters', 'verticalDatum', 'dependenciesJson',
)
ROUTE_REQUIRED_DEPENDENCIES = (
    'routingSha256', 'elevationSha256', 'profileAlgorithm', 'profileSpacingMeters',
    'verticalDatum',
)
DEPENDENCY_ARTIFACT_ALIASES = {
    'routing': {'routing', 'routingGraph'},
    'routingSha256': {'routing', 'routingGraph'},
    'terrain': {'terrain', 'elevation'},
    'elevation': {'terrain', 'elevation'},
    'elevationSha256': {'terrain', 'elevation'},
    'cartography': {'cartography'},
}


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def write_json(path: Path, value, compact=False) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    if compact:
        text = json.dumps(value, separators=(',', ':'), ensure_ascii=False, allow_nan=False) + '\n'
    else:
        text = json.dumps(value, indent=2, ensure_ascii=False, sort_keys=True, allow_nan=False) + '\n'
    path.write_text(text, encoding='utf-8')


def parse_footprint_data(data, label: str) -> dict:
    """Normalize Polygon/MultiPolygon footprint GeoJSON without a GEOS dependency.

    The assembler must be runnable in the small Windows/Python test environment
    used for pack contract tests.  It therefore validates and canonicalizes the
    polygonal coordinates directly instead of requiring shapely.  This is not a
    clipping or union operation: overlapping input polygons are preserved as
    separate polygons, and boundary validation remains a pre-build gate.
    """
    if not isinstance(data, dict):
        raise ValueError(f'footprint in {label} must be a GeoJSON object')
    if data.get('type') == 'FeatureCollection':
        geometries = [feature.get('geometry') for feature in data.get('features', [])
                      if isinstance(feature, dict)]
    elif data.get('type') == 'Feature':
        geometries = [data.get('geometry')]
    else:
        geometries = [data]

    polygonsets = []
    for geometry in geometries:
        if not isinstance(geometry, dict):
            continue
        geom_type = geometry.get('type')
        coordinates = geometry.get('coordinates')
        if geom_type == 'Polygon':
            polygonsets.append(coordinates)
        elif geom_type == 'MultiPolygon':
            polygonsets.extend(coordinates or [])
        else:
            raise ValueError(f'footprint geometry in {label} must be Polygon or MultiPolygon, got {geom_type!r}')
    if not polygonsets:
        raise ValueError(f'no footprint geometry in {label}')

    def finite_number(value):
        return type(value) in (int, float) and math.isfinite(value)

    def normalize_ring(ring, context):
        if not isinstance(ring, list) or len(ring) < 4:
            raise ValueError(f'{context} in {label} must have at least four positions')
        coords = []
        for position in ring:
            if not isinstance(position, list) or len(position) < 2:
                raise ValueError(f'{context} in {label} contains a malformed coordinate')
            lon, lat = position[0], position[1]
            if not finite_number(lon) or not finite_number(lat):
                raise ValueError(f'{context} in {label} contains a non-finite coordinate')
            if not (-180 <= lon <= 180 and -90 <= lat <= 90):
                raise ValueError(f'{context} in {label} is outside WGS84 longitude/latitude')
            coords.append([float(lon), float(lat)])
        if coords[0] != coords[-1]:
            raise ValueError(f'{context} in {label} is not closed')
        area2 = sum(a[0] * b[1] - b[0] * a[1] for a, b in zip(coords, coords[1:]))
        if abs(area2) <= 1e-18:
            raise ValueError(f'{context} in {label} has zero area')
        return coords

    normalized = []
    vertex_count = 0
    for polygon_index, polygon in enumerate(polygonsets):
        if not isinstance(polygon, list) or not polygon:
            raise ValueError(f'footprint polygon {polygon_index} in {label} has no rings')
        rings = []
        for ring_index, ring in enumerate(polygon):
            coords = normalize_ring(ring, f'footprint polygon {polygon_index} ring {ring_index}')
            vertex_count += len(coords)
            rings.append(coords)
        normalized.append(rings)
    if len(normalized) > 64:
        raise ValueError(f'footprint has {len(normalized)} polygons; iOS maximum is 64')
    if vertex_count > 12000:
        raise ValueError(f'footprint has {vertex_count} ring vertices; iOS maximum is 12000')
    return {'type': 'MultiPolygon', 'coordinates': normalized}


def footprint_bounds(footprint: dict) -> list[float]:
    longitudes = []
    latitudes = []
    for polygon in footprint['coordinates']:
        for ring in polygon:
            for lon, lat in ring:
                longitudes.append(lon)
                latitudes.append(lat)
    return [min(longitudes), min(latitudes), max(longitudes), max(latitudes)]


def read_footprint_json(path: Path) -> dict:
    return parse_footprint_data(json.loads(path.read_text(encoding='utf-8')), str(path))


def resolve_config_path(value, config_dir: Path, label: str) -> Path:
    if not isinstance(value, str) or not value.strip():
        raise ValueError(f'{label} must be a non-empty path string')
    path = Path(value)
    if not path.is_absolute():
        path = config_dir / path
    return path.resolve()


def load_config(path: Path) -> dict:
    config = json.loads(path.read_text(encoding='utf-8'))
    if not isinstance(config, dict):
        raise ValueError('assembly config root must be an object')
    if config.get('schemaVersion') != SCHEMA_VERSION:
        raise ValueError(f'assembly config schemaVersion must be {SCHEMA_VERSION}')
    # Region build configs use ``id`` while the installer manifest uses
    # ``regionID``.  Accept the former as an authoring convenience but emit the
    # exact installer key.
    if 'regionID' not in config and isinstance(config.get('id'), str):
        config['regionID'] = config['id']
    for key in ('regionID', 'name'):
        if not isinstance(config.get(key), str) or not config[key].strip():
            raise ValueError(f'assembly config requires non-empty {key}')
    pack_kind = config.get('packKind', 'standard')
    if not isinstance(pack_kind, str) or not pack_kind.strip():
        raise ValueError('packKind must be non-empty text when present')
    config['packKind'] = pack_kind
    if ('sources' not in config or not config['sources']
            or not isinstance(config['sources'], (list, dict))):
        raise ValueError('assembly config requires non-empty sources as an array or object; no region default is safe to invent')
    rendering = config.get('rendering')
    if rendering is not None:
        if not isinstance(rendering, dict):
            raise ValueError('rendering must be an object')
        tile_schema = rendering.get('tileSchema')
        if tile_schema is not None and tile_schema not in RECOGNIZED_TILE_SCHEMAS:
            raise ValueError(f'rendering.tileSchema must be one of {sorted(RECOGNIZED_TILE_SCHEMAS)}')
        relief = rendering.get('relief')
        if relief is not None and relief not in RECOGNIZED_RELIEF:
            raise ValueError(f'rendering.relief must be one of {sorted(RECOGNIZED_RELIEF)}')
    return config


def default_filename(role: str, region_id: str) -> str:
    filename = STANDARD_FILENAMES.get(role)
    if filename is None and role == 'cartography':
        return f'cartography-{region_id}.json'
    if filename:
        return filename
    raise ValueError(
        f'artifact {role!r} has no standard filename; declare filename explicitly '
        'or use one of the recognized pack roles')


def normalize_artifact_specs(config: dict) -> list[dict]:
    raw = config.get('artifacts')
    if isinstance(raw, dict):
        items = []
        for role, value in raw.items():
            if not isinstance(value, dict):
                raise ValueError(f'artifact {role!r} must be an object')
            items.append({'id': role, **value})
    elif isinstance(raw, list):
        items = raw
    else:
        raise ValueError('assembly config requires an artifacts array or object')

    specs = []
    roles = set()
    filenames = set()
    for index, item in enumerate(items):
        if not isinstance(item, dict):
            raise ValueError(f'artifacts[{index}] must be an object')
        unknown = set(item) - ALLOWED_ARTIFACT_KEYS
        if unknown:
            raise ValueError(f'artifacts[{index}] has unsupported keys: {", ".join(sorted(unknown))}')
        role = item.get('id')
        if not isinstance(role, str) or not role.strip():
            raise ValueError(f'artifacts[{index}] requires a non-empty id')
        role = role.strip()
        if role in GENERATED_ROLES:
            raise ValueError(f'artifact role {role!r} is generated by the assembler and must not be declared')
        if role in roles:
            raise ValueError(f'duplicate artifact role {role!r}')
        roles.add(role)
        if not isinstance(item.get('source'), str) or not item['source'].strip():
            raise ValueError(f'artifact {role!r} requires a source path')
        metadata = item.get('metadata', {})
        if not isinstance(metadata, dict):
            raise ValueError(f'artifact {role!r} metadata must be an object')
        reserved = RESERVED_METADATA_KEYS & set(metadata)
        if reserved:
            raise ValueError(f'artifact {role!r} metadata may not override {", ".join(sorted(reserved))}')

        filename = item.get('filename') or default_filename(role, config['regionID'])
        if not isinstance(filename, str) or Path(filename).name != filename or not filename:
            raise ValueError(f'artifact {role!r} filename must be a bare filename')
        if filename in {'coverage.json', 'icon.png', 'manifest.json'}:
            raise ValueError(f'artifact {role!r} uses assembler-generated filename {filename!r}')
        required = item.get('required', role in ('baseTiles', 'map', 'basemap'))
        if type(required) is not bool:
            raise ValueError(f'artifact {role!r} required must be boolean')
        encoding = item.get('encoding')
        if role == 'includedRoutes':
            if filename != 'routes.sqlite':
                raise ValueError('includedRoutes filename must be exactly routes.sqlite')
            if required is not False:
                raise ValueError('includedRoutes required must be false')
            if encoding not in (None, 'identity'):
                raise ValueError('includedRoutes encoding must be identity')
            encoding = 'identity'
        if not isinstance(encoding, str) or not encoding.strip():
            raise ValueError(f'artifact {role!r} requires an explicit non-empty encoding')
        if filename in filenames:
            raise ValueError(f'duplicate artifact filename {filename!r}')
        filenames.add(filename)
        specs.append({
            'id': role,
            'source': item['source'],
            'filename': filename,
            'encoding': encoding,
            'required': required,
            'metadata': dict(metadata),
        })
    if not any(spec['id'] in ('baseTiles', 'map', 'basemap') for spec in specs):
        raise ValueError('assembly config must declare one base artifact with id baseTiles, map, or basemap')
    return specs


def copy_artifact(source: Path, destination_dir: Path, filename: str) -> Path:
    if not source.is_file():
        raise ValueError(f'missing required artifact source: {source}')
    destination = destination_dir / filename
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source, destination)
    return destination


def artifact_entry(role: str, path: Path, encoding: str, required: bool, extra=None) -> dict:
    size = path.stat().st_size
    entry = {
        'id': role,
        'filename': path.name,
        'bytes': size,
        'downloadBytes': size,
        'installedBytes': size,
        'encoding': encoding,
        'required': required,
        'sha256': sha256_file(path),
    }
    if extra:
        entry.update(extra)
    return entry


def write_pack_icon(path: Path, centerline_geojson: Path | None) -> None:
    """Write the required 128x128 black-on-transparent route silhouette.

    The glyph is derived from configured line geometry.  A deterministic
    abstract trail is used only when no centerline is configured, which keeps
    small synthetic/region packs possible without inventing geographic input.
    """
    points: list[tuple[float, float]] = []
    if centerline_geojson is not None and centerline_geojson.is_file():
        data = json.loads(centerline_geojson.read_text(encoding='utf-8'))
        features = data.get('features', []) if data.get('type') == 'FeatureCollection' else [data]
        for feature in features:
            geometry = (feature or {}).get('geometry') or {}
            if geometry.get('type') == 'LineString':
                points.extend((float(x), float(y)) for x, y, *rest in geometry.get('coordinates', []))
            elif geometry.get('type') == 'MultiLineString':
                for part in geometry.get('coordinates', []):
                    points.extend((float(x), float(y)) for x, y, *rest in part)
    raw_coords = points or [(0.0, 0.0), (0.2, 0.8), (0.45, 0.35), (0.7, 0.95), (1.0, 0.1)]
    west = min(x for x, y in raw_coords)
    east = max(x for x, y in raw_coords)
    south = min(y for x, y in raw_coords)
    north = max(y for x, y in raw_coords)
    mean_lat = (south + north) / 2
    x_scale = math.cos(math.radians(mean_lat)) if points else 1.0
    width = max((east - west) * x_scale, 1e-9)
    height = max(north - south, 1e-9)

    supersample = 4
    size = 128 * supersample
    margin = 14 * supersample
    drawable = size - margin * 2
    scale = min(drawable / width, drawable / height)
    x_offset = (size - width * scale) / 2
    y_offset = (size - height * scale) / 2

    projected = []
    for lon, lat in raw_coords:
        x = margin + x_offset - margin + ((lon - west) * x_scale) * scale
        y = margin + y_offset - margin + (north - lat) * scale
        projected.append((x, y))
    min_x = min(x for x, y in projected)
    max_x = max(x for x, y in projected)
    min_y = min(y for x, y in projected)
    max_y = max(y for x, y in projected)
    dx = (size - (max_x - min_x)) / 2 - min_x
    dy = (size - (max_y - min_y)) / 2 - min_y
    projected = [(x + dx, y + dy) for x, y in projected]

    image = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    draw = ImageDraw.Draw(image)
    line_width = 10 * supersample
    try:
        draw.line(projected, fill=(0, 0, 0, 255), width=line_width, joint='curve')
    except TypeError:  # Pillow versions before joint support
        draw.line(projected, fill=(0, 0, 0, 255), width=line_width)
    radius = 4 * supersample
    for x, y in (projected[0], projected[-1]):
        draw.ellipse((x - radius, y - radius, x + radius, y + radius), fill=(0, 0, 0, 255))
    resampling = getattr(getattr(Image, 'Resampling', Image), 'LANCZOS')
    image = image.resize((128, 128), resampling)
    path.parent.mkdir(parents=True, exist_ok=True)
    image.save(path, format='PNG', optimize=True)
    with Image.open(path) as check:
        if check.size != (128, 128) or check.mode != 'RGBA':
            raise ValueError(f'invalid generated pack icon: {check.size} {check.mode}')


def connect_sqlite_readonly(path: Path):
    return sqlite3.connect(path.resolve().as_uri() + '?mode=ro', uri=True)


def inspect_routes_sqlite(path: Path, region_id: str, map_revision: str) -> dict:
    """Read and enforce the schema-v2 package metadata owned by publish_schema_v2."""
    try:
        with connect_sqlite_readonly(path) as db:
            if db.execute('PRAGMA user_version').fetchone()[0] != 2:
                raise ValueError(f'{path}: routes.sqlite PRAGMA user_version is not 2')
            if db.execute('PRAGMA quick_check').fetchone()[0] != 'ok':
                raise ValueError(f'{path}: routes.sqlite quick_check failed')
            tables = {row[0] for row in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
            missing_tables = {'meta', 'routes', 'route_details'} - tables
            if missing_tables:
                raise ValueError(f'{path}: routes.sqlite missing tables: {", ".join(sorted(missing_tables))}')
            meta = dict(db.execute('SELECT key,value FROM meta'))
            route_count = db.execute('SELECT COUNT(*) FROM routes').fetchone()[0]
    except sqlite3.Error as exc:
        raise ValueError(f'{path}: unable to inspect routes.sqlite: {exc}') from exc

    missing = [key for key in ROUTE_REQUIRED_META_KEYS if key not in meta]
    if missing:
        raise ValueError(f'{path}: routes.sqlite meta missing: {", ".join(missing)}')
    if meta['schemaVersion'] != '2':
        raise ValueError(f'{path}: meta schemaVersion is not 2')
    if meta['regionID'] != region_id:
        raise ValueError(f'{path}: route regionID {meta["regionID"]!r} does not match pack regionID {region_id!r}')
    if meta['compatibleMapRevision'] != map_revision:
        raise ValueError(
            f'{path}: compatibleMapRevision {meta["compatibleMapRevision"]!r} does not match '
            f'pack revision {map_revision!r}')
    if not meta['catalogRevision'].strip():
        raise ValueError(f'{path}: route catalogRevision is empty')
    try:
        dependencies = json.loads(meta['dependenciesJson'])
    except json.JSONDecodeError as exc:
        raise ValueError(f'{path}: dependenciesJson is not valid JSON') from exc
    if not isinstance(dependencies, dict):
        raise ValueError(f'{path}: dependenciesJson must decode to an object')
    missing_dependencies = [key for key in ROUTE_REQUIRED_DEPENDENCIES if key not in dependencies]
    if missing_dependencies:
        raise ValueError(f'{path}: dependenciesJson missing: {", ".join(missing_dependencies)}')
    return {
        'schemaVersion': 2,
        'regionID': region_id,
        'catalogRevision': meta['catalogRevision'],
        'compatibleMapRevision': map_revision,
        'dependencies': dependencies,
        'routeCount': int(route_count),
    }


def validate_route_dependencies(dependencies: dict, artifacts: list[dict]) -> None:
    """Check checksum-shaped dependency entries against sibling manifest artifacts."""
    for dependency, aliases in DEPENDENCY_ARTIFACT_ALIASES.items():
        if dependency not in dependencies:
            continue
        sibling = next((entry for entry in artifacts
                        if entry['id'] != 'includedRoutes' and entry['id'] in aliases), None)
        if sibling is None:
            raise ValueError(f'includedRoutes dependency {dependency}: sibling artifact missing')
        expected = str(dependencies[dependency]).lower()
        if expected != str(sibling.get('sha256', '')).lower():
            raise ValueError(
                f'includedRoutes dependency {dependency}: fingerprint does not match '
                f'sibling artifact {sibling["id"]}')


def derive_capabilities(config_capabilities, roles: set[str]) -> dict:
    derived = {
        'routing': bool(roles & {'routing', 'routingGraph'}),
        'search': bool(roles & {'places', 'search', 'cartography'}),
        'hillshade': 'terrainTiles' in roles,
        'contours': 'contours' in roles,
        'elevationProfile': bool(roles & {'terrain', 'elevation'}),
        'cartography': 'cartography' in roles,
        'includedRoutes': 'includedRoutes' in roles,
    }
    if config_capabilities is None:
        return derived
    if not isinstance(config_capabilities, dict):
        raise ValueError('capabilities must be an object when present')
    capabilities = dict(derived)
    for key, value in config_capabilities.items():
        if type(value) is not bool:
            raise ValueError(f'capability {key!r} must be boolean')
        capabilities[key] = value

    requirements = {
        'routing': bool(roles & {'routing', 'routingGraph'}),
        'search': bool(roles & {'places', 'search', 'cartography'}),
        'hillshade': 'terrainTiles' in roles,
        'contours': 'contours' in roles,
        'elevationProfile': bool(roles & {'terrain', 'elevation'}),
        'cartography': 'cartography' in roles,
        'includedRoutes': 'includedRoutes' in roles,
    }
    for key, present in requirements.items():
        if capabilities.get(key) is True and not present:
            raise ValueError(f'capability {key!r} is true but no corresponding artifact is declared')
    return capabilities


def load_footprint(config: dict, config_dir: Path) -> dict:
    spec = config.get('footprint')
    if isinstance(spec, str):
        return read_footprint_json(resolve_config_path(spec, config_dir, 'footprint'))
    if isinstance(spec, dict) and isinstance(spec.get('path'), str):
        return read_footprint_json(resolve_config_path(spec['path'], config_dir, 'footprint.path'))
    if isinstance(spec, dict) and spec.get('type'):
        return parse_footprint_data(spec, 'inline assembly config footprint')
    raise ValueError('assembly config requires footprint as a path, {"path": ...}, or inline GeoJSON')


def assemble_pack(config_path: Path, output: Path, revision: str, generation_date: str,
                  replace: bool = False, report_path: Path | None = None) -> dict:
    config_path = config_path.resolve()
    config_dir = config_path.parent
    output = output.resolve()
    config = load_config(config_path)
    specs = normalize_artifact_specs(config)
    region_id = config['regionID']
    footprint = load_footprint(config, config_dir)
    west, south, east, north = footprint_bounds(footprint)
    coverage_array = [west, south, east, north]

    if output == config_dir or output in config_dir.parents:
        raise ValueError(f'output must not be the assembly config directory or one of its ancestors: {output}')
    if output.exists():
        if not replace:
            raise ValueError(f'output already exists; pass --replace to overwrite it: {output}')
        shutil.rmtree(output)
    output.mkdir(parents=True)

    copied: dict[str, dict] = {}
    for spec in specs:
        source = resolve_config_path(spec['source'], config_dir, f'artifact {spec["id"]} source')
        destination = copy_artifact(source, output, spec['filename'])
        copied[spec['id']] = {'path': destination, 'spec': spec}

    icon_spec = config.get('icon') or {}
    if not isinstance(icon_spec, dict):
        raise ValueError('icon config must be an object when present')
    centerline = None
    if icon_spec.get('centerline') is not None:
        centerline = resolve_config_path(icon_spec['centerline'], config_dir, 'icon.centerline')
    icon_path = output / 'icon.png'
    write_pack_icon(icon_path, centerline)

    roles = set(copied)
    coverage_config = config.get('coverage') or {}
    if not isinstance(coverage_config, dict):
        raise ValueError('coverage config must be an object when present')
    cell_degrees = coverage_config.get('cellDegrees', DEFAULT_CELL_DEGREES)
    if type(cell_degrees) not in (int, float) or not math.isfinite(cell_degrees) or cell_degrees <= 0:
        raise ValueError('coverage.cellDegrees must be a positive finite number')
    components = sorted(roles | {'coverage', 'icon'})
    coverage_doc = {
        'schemaVersion': 1,
        'regionID': region_id,
        'revision': revision,
        'bounds': coverage_array,
        'cellDegrees': cell_degrees,
        'components': components,
        'footprint': footprint,
        'coverageContract': {
            'rectangularCoverageIsIndexHintOnly': True,
            'membershipGeometry': 'footprint MultiPolygon',
            'clientMaskRequired': True,
        },
    }
    coverage_path = output / 'coverage.json'
    write_json(coverage_path, coverage_doc, compact=True)

    route_info = None
    if 'includedRoutes' in copied:
        route_info = inspect_routes_sqlite(copied['includedRoutes']['path'], region_id, revision)

    artifacts = []
    for spec in specs:
        role = spec['id']
        path = copied[role]['path']
        metadata = dict(spec['metadata'])
        if role == 'includedRoutes':
            metadata.update(route_info)
        entry = artifact_entry(role, path, spec['encoding'], spec['required'], metadata)
        if role in COVERAGE_ARTIFACT_ROLES:
            entry['coverage'] = coverage_array
        artifacts.append(entry)
    artifacts.append(artifact_entry('coverage', coverage_path, 'identity', False))
    artifacts.append(artifact_entry('icon', icon_path, 'identity', False))

    if route_info and 'terrain' in route_info['dependencies']:
        # publish_schema_v2 preserves the legacy ``terrain`` dependency key in
        # addition to canonical elevationSha256.  The validator resolves that
        # legacy key to the first sibling in {terrain, terrainTiles}; keep the
        # elevation-grid artifact ahead of the optional terrain PMTiles archive
        # so the alias cannot accidentally bind to the wrong sibling.  Artifact
        # order is otherwise presentational because role resolution is explicit.
        role_order = [entry['id'] for entry in artifacts]
        elevation_index = next((index for index, role in enumerate(role_order)
                                if role in ('terrain', 'elevation')), None)
        terrain_tiles_index = (role_order.index('terrainTiles')
                               if 'terrainTiles' in role_order else None)
        if (elevation_index is not None and terrain_tiles_index is not None
                and terrain_tiles_index < elevation_index):
            entry = artifacts.pop(elevation_index)
            artifacts.insert(terrain_tiles_index, entry)

    if route_info:
        validate_route_dependencies(route_info['dependencies'], artifacts)

    capabilities = derive_capabilities(config.get('capabilities'), roles)
    rendering = config.get('rendering')
    attribution = config.get('attribution') or ((rendering or {}).get('attribution'))
    manifest = {
        'schemaVersion': 1,
        'regionID': region_id,
        'revision': revision,
        'name': config['name'],
        'packKind': config['packKind'],
        'generationDate': generation_date,
        'coverage': {'west': west, 'south': south, 'east': east, 'north': north},
        'footprint': footprint,
        'capabilities': capabilities,
        'sources': config['sources'],
        'artifacts': artifacts,
    }
    if rendering is not None:
        manifest['rendering'] = rendering
    if attribution:
        manifest['attribution'] = attribution
    write_json(output / 'manifest.json', manifest)

    report = {
        'output': str(output),
        'manifest': str(output / 'manifest.json'),
        'regionID': region_id,
        'revision': revision,
        'packKind': config['packKind'],
        'coverage': coverage_array,
        'artifactCount': len(artifacts),
        'totalArtifactBytes': sum(int(entry['bytes']) for entry in artifacts),
        'includedRoutes': 'includedRoutes' in copied,
        'capabilities': capabilities,
    }
    if report_path is None:
        report_path = output.parent / (output.name + '-assembly-report.json')
    write_json(report_path, report)
    return report


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--config', type=Path, required=True, help='region pack assembly JSON')
    parser.add_argument('--output', type=Path, required=True, help='clean package output directory')
    parser.add_argument('--revision', required=True, help='immutable pack revision')
    parser.add_argument('--generation-date',
                        default=datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'))
    parser.add_argument('--replace', action='store_true',
                        help='delete and replace an existing output package directory')
    parser.add_argument('--report', type=Path,
                        help='assembly report path; defaults beside output as <name>-assembly-report.json')
    args = parser.parse_args(argv)
    try:
        report = assemble_pack(args.config, args.output, args.revision, args.generation_date,
                               replace=args.replace, report_path=args.report)
        print(json.dumps(report, indent=2, sort_keys=True))
        return 0
    except (OSError, ValueError, KeyError, json.JSONDecodeError, shutil.Error) as exc:
        print(f'error: {exc}', file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main())
