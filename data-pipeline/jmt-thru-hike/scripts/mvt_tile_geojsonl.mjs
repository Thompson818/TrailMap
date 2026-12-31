#!/usr/bin/env node
/*
 * Corridor-focused native-Windows MVT slicer/encoder for the JMT pilot.
 *
 * Tippecanoe has no supported native Windows build. This tool uses the
 * credible, maintained MapLibre geojson-vt/vt-pbf implementations to perform
 * the same two format-critical operations needed by this narrow corridor:
 * Web-Mercator tile slicing/simplification and MVTv2 protobuf encoding. It is
 * intentionally small and deterministic; semantic zoom filtering below is a
 * documented replacement for Tippecanoe's densest-feature dropping, not a bit-
 * compatible reimplementation of Tippecanoe.
 *
 * Input layers are GeoJSONL files already clipped to the advertised corridor.
 * Output files are gzip-compressed protobuf tiles in XYZ paths:
 *   <output>/<z>/<x>/<y>.pbf.gz
 * plus a JSON tile report consumed by build_jmt_native_tiles.py.
 */
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import { pathToFileURL } from 'node:url';

function usage() {
  console.error(`usage: node mvt_tile_geojsonl.mjs \\
  --module-root <node_modules> --output <dir> --tile-report <json> \\
  --bounds west,south,east,north --min-zoom N --max-zoom N \\
  --profile base|contour --layer name=file.geojsonl [--layer ...]`);
  process.exit(2);
}

function parseArgs(argv) {
  const args = { layers: [], profile: 'base', minZoom: 6, maxZoom: 15, maxTileBytes: 500000 };
  for (let i = 2; i < argv.length; i += 1) {
    const arg = argv[i];
    const take = () => {
      i += 1;
      if (i >= argv.length) usage();
      return argv[i];
    };
    if (arg === '--module-root') args.moduleRoot = take();
    else if (arg === '--output') args.output = take();
    else if (arg === '--tile-report') args.tileReport = take();
    else if (arg === '--bounds') args.bounds = take();
    else if (arg === '--min-zoom') args.minZoom = Number(take());
    else if (arg === '--max-zoom') args.maxZoom = Number(take());
    else if (arg === '--profile') args.profile = take();
    else if (arg === '--max-tile-bytes') args.maxTileBytes = Number(take());
    else if (arg === '--layer') {
      const spec = take();
      const eq = spec.indexOf('=');
      if (eq <= 0) usage();
      args.layers.push({ name: spec.slice(0, eq), file: spec.slice(eq + 1) });
    } else usage();
  }
  if (!args.moduleRoot || !args.output || !args.tileReport || !args.bounds || !args.layers.length) usage();
  args.bounds = args.bounds.split(',').map(Number);
  if (args.bounds.length !== 4 || args.bounds.some((v) => !Number.isFinite(v))) usage();
  if (!Number.isInteger(args.minZoom) || !Number.isInteger(args.maxZoom) || args.minZoom < 0 || args.maxZoom > 24 || args.minZoom > args.maxZoom) usage();
  if (!['base', 'contour'].includes(args.profile)) usage();
  return args;
}

function readGeoJSONL(file) {
  const features = [];
  let malformed = 0;
  // PowerShell's legacy UTF-8 writer emits a BOM; Python-produced pipeline
  // files do not. Accept both rather than misclassifying the first feature.
  const text = fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, '');
  for (const line of text.split(/\r?\n/)) {
    if (!line.trim()) continue;
    try {
      const feature = JSON.parse(line);
      if (feature && feature.type === 'Feature' && feature.geometry && feature.geometry.coordinates) {
        // Defensive copy: geojson-vt adds internal state to feature objects.
        features.push({
          type: 'Feature',
          properties: { ...(feature.properties || {}) },
          geometry: feature.geometry,
        });
      } else {
        malformed += 1;
      }
    } catch {
      malformed += 1;
    }
  }
  return { collection: { type: 'FeatureCollection', features }, inputFeatures: features.length, malformed };
}

function xOf(lon, z) {
  const n = 2 ** z;
  return Math.max(0, Math.min(n - 1, Math.floor(((lon + 180) / 360) * n)));
}

function yOf(lat, z) {
  const n = 2 ** z;
  const clipped = Math.max(-85.05112878, Math.min(85.05112878, lat));
  const radians = (clipped * Math.PI) / 180;
  return Math.max(0, Math.min(n - 1, Math.floor(((1 - Math.asinh(Math.tan(radians)) / Math.PI) / 2) * n)));
}

function numericElevation(value) {
  if (value === undefined || value === null || value === '') return null;
  const parsed = Number(String(value).replace(/[^0-9.+-].*$/, ''));
  return Number.isFinite(parsed) ? parsed : null;
}

function transportationPriority(tags) {
  const highway = tags.highway || '';
  const name = Boolean(tags.name || tags.ref);
  const jmt = /john muir|pacific crest/i.test(String(tags.name || ''));
  if (jmt) return 92;
  if (/^(motorway|trunk|primary)(_|$)/.test(highway)) return 100;
  if (/^secondary/.test(highway)) return 88;
  if (/^tertiary/.test(highway)) return 78;
  if (['unclassified', 'residential'].includes(highway)) return 64;
  if (['living_street', 'service', 'pedestrian'].includes(highway)) return 50;
  if (highway === 'track') return name ? 48 : 36;
  if (['path', 'footway', 'bridleway', 'steps', 'cycleway', 'road'].includes(highway)) return name ? 46 : 28;
  return 15;
}

function waterPriority(tags, type) {
  const named = Boolean(tags.name);
  const waterway = tags.waterway || '';
  if (type === 3) return named ? 76 : 55;
  if (waterway === 'river') return 66;
  if (waterway === 'canal') return 50;
  if (waterway === 'stream') return named ? 42 : 25;
  if (waterway === 'ditch') return 12;
  return named ? 42 : 18;
}

function landcoverPriority(tags, type) {
  const natural = tags.natural || '';
  const landuse = tags.landuse || '';
  if (natural === 'glacier') return 72;
  if (natural === 'wood' || landuse === 'forest') return 60;
  if (['bare_rock', 'scree', 'talus'].includes(natural)) return 55;
  if (natural === 'wetland' || landuse === 'wetland') return 45;
  if (natural === 'scrub' || ['meadow', 'grass', 'recreation_ground'].includes(landuse)) return 40;
  if (natural === 'cliff') return type === 2 ? 22 : 35;
  return 25;
}

function placePriority(tags) {
  const place = tags.place || '';
  const natural = tags.natural || '';
  const kind = tags.poi_class || tags.kind || '';
  const ele = numericElevation(tags.ele);
  if (['city', 'town'].includes(place)) return 92;
  if (place === 'village') return 80;
  if (['hamlet', 'locality', 'neighbourhood'].includes(place)) return 64;
  if (natural === 'peak') return ele !== null && ele >= 4000 ? 68 : 55;
  if (kind === 'trailhead' || tags.highway === 'trailhead') return 52;
  if (['campsite', 'lodge', 'shelter', 'visitor_center'].includes(kind)) return 46;
  if (natural === 'saddle') return 36;
  if (kind === 'viewpoint') return 32;
  if (['spring', 'drinking_water', 'parking', 'ranger_station', 'outdoor_shop'].includes(kind) || natural === 'spring') return 24;
  return tags.name ? 16 : 5;
}

function contourPriority(tags) {
  const elevation = Number(tags.elevation_m || 0);
  if (tags.index === true || elevation % 100 === 0) return 100;
  if (elevation % 40 === 0) return 58;
  return 30;
}

function priorityFor(profile, layer, feature) {
  const tags = feature.tags || {};
  if (profile === 'contour') return contourPriority(tags);
  if (layer === 'transportation') return transportationPriority(tags);
  if (layer === 'water') return waterPriority(tags, feature.type);
  if (layer === 'landcover') return landcoverPriority(tags, feature.type);
  if (layer === 'place') return placePriority(tags);
  return 1;
}

function baseThreshold(z) {
  if (z <= 7) return 64;
  if (z === 8) return 52;
  if (z === 9) return 40;
  if (z === 10) return 20;
  return 0;
}

function contourThreshold(z) {
  // The app style fades regular 20 m contours in only around z12, while index
  // contours appear near z10. Keeping only index lines at z10-z11 preserves
  // the useful overview and prevents the long Sierra corridor from forming
  // unreadable multi-megabyte low-zoom tiles.
  if (z <= 11) return 100;
  return 0;
}

function thresholdFor(profile, z) {
  return profile === 'contour' ? contourThreshold(z) : baseThreshold(z);
}

function filterTileFeatures(profile, layerName, tile, z, boost) {
  if (!tile || !Array.isArray(tile.features)) return null;
  const threshold = thresholdFor(profile, z) + boost;
  const features = tile.features.filter((feature) => priorityFor(profile, layerName, feature) >= threshold);
  if (!features.length) return null;
  return { ...tile, features };
}

function countTileFeatures(layerMap) {
  let count = 0;
  for (const tile of Object.values(layerMap)) count += tile.features.length;
  return count;
}

async function main() {
  const args = parseArgs(process.argv);
  const moduleRoot = path.resolve(args.moduleRoot);
  const geojsonVtPath = pathToFileURL(path.join(moduleRoot, '@maplibre', 'geojson-vt', 'dist', 'geojson-vt.mjs')).href;
  const vtPbfPath = pathToFileURL(path.join(moduleRoot, '@maplibre', 'vt-pbf', 'dist', 'index.es.js')).href;
  const { GeoJSONVT } = await import(geojsonVtPath);
  const { fromGeojsonVt } = await import(vtPbfPath);

  const [west, south, east, north] = args.bounds;
  const layerIndexes = new Map();
  const layerReports = {};
  for (const layer of args.layers) {
    const loaded = readGeoJSONL(layer.file);
    layerIndexes.set(layer.name, new GeoJSONVT(loaded.collection, {
      maxZoom: args.maxZoom,
      tolerance: 3,
      extent: 4096,
      buffer: 64,
      lineMetrics: false,
      indexMaxZoom: 5,
      indexMaxPoints: 100000,
    }));
    layerReports[layer.name] = {
      file: layer.file,
      inputFeatures: loaded.inputFeatures,
      malformedFeatures: loaded.malformed,
    };
  }

  fs.mkdirSync(args.output, { recursive: true });
  const entries = [];
  const perZoom = {};
  const droppedDenseFeatures = {};
  let failures = 0;
  for (let z = args.minZoom; z <= args.maxZoom; z += 1) {
    const x0 = xOf(west, z);
    const x1 = xOf(east, z);
    const y0 = yOf(north, z);
    const y1 = yOf(south, z);
    let zoomTiles = 0;
    let zoomBytes = 0;
    let zoomFeatures = 0;
    for (let x = x0; x <= x1; x += 1) {
      for (let y = y0; y <= y1; y += 1) {
        const boosts = [0, 10, 20, 30, 45, 60, 80, 100];
        let selected = null;
        let encoded = null;
        let compressed = null;
        let usedBoost = 0;
        let emptiedByDenseDrop = false;
        for (const boost of boosts) {
          const layerMap = {};
          for (const layer of args.layers) {
            const rawTile = layerIndexes.get(layer.name).getTile(z, x, y);
            const filtered = filterTileFeatures(args.profile, layer.name, rawTile, z, boost);
            if (filtered) layerMap[layer.name] = filtered;
          }
          if (!Object.keys(layerMap).length) {
            // At boost zero this is merely a tile outside all feature extents.
            // During adaptive dropping it is a valid outcome equivalent to
            // Tippecanoe dropping every low-priority feature in a dense tile.
            emptiedByDenseDrop = boost > 0;
            break;
          }
          encoded = fromGeojsonVt(layerMap, { version: 2, extent: 4096 });
          compressed = zlib.gzipSync(Buffer.from(encoded), { level: 9 });
          selected = layerMap;
          usedBoost = boost;
          if (compressed.length <= args.maxTileBytes) break;
        }
        if (!selected || !compressed) {
          if (emptiedByDenseDrop) droppedDenseFeatures[String(z)] = (droppedDenseFeatures[String(z)] || 0) + 1;
          continue;
        }
        if (compressed.length > args.maxTileBytes) {
          failures += 1;
          console.error(`tile ${z}/${x}/${y} remains ${compressed.length} gzip bytes after semantic dropping`);
          continue;
        }
        if (usedBoost) {
          const key = `${z}`;
          droppedDenseFeatures[key] = (droppedDenseFeatures[key] || 0) + 1;
        }
        const relative = path.join(String(z), String(x), `${y}.pbf.gz`);
        const destination = path.join(args.output, relative);
        fs.mkdirSync(path.dirname(destination), { recursive: true });
        fs.writeFileSync(destination, compressed);
        const layers = {};
        let featureCount = 0;
        for (const [name, tile] of Object.entries(selected)) {
          layers[name] = tile.features.length;
          featureCount += tile.features.length;
        }
        entries.push({
          z, x, y,
          file: relative.split(path.sep).join('/'),
          bytes: compressed.length,
          rawBytes: encoded.length,
          features: featureCount,
          layers,
          semanticDropBoost: usedBoost,
        });
        zoomTiles += 1;
        zoomBytes += compressed.length;
        zoomFeatures += featureCount;
      }
    }
    perZoom[String(z)] = {
      tiles: zoomTiles,
      gzipBytes: zoomBytes,
      features: zoomFeatures,
      envelopeTiles: (x1 - x0 + 1) * (y1 - y0 + 1),
    };
    console.log(`z${z}: wrote ${zoomTiles} tiles, ${zoomBytes} gzip bytes, ${zoomFeatures} features`);
  }

  entries.sort((a, b) => (a.z - b.z) || (a.x - b.x) || (a.y - b.y));
  const largest = entries.slice().sort((a, b) => b.bytes - a.bytes).slice(0, 20)
    .map(({ z, x, y, bytes, rawBytes, features, semanticDropBoost }) => ({ z, x, y, bytes, rawBytes, features, semanticDropBoost }));
  const report = {
    schemaVersion: 1,
    generator: 'mvt_tile_geojsonl.mjs using @maplibre/geojson-vt 7.1.1 and @maplibre/vt-pbf 4.3.5',
    profile: args.profile,
    bounds: [west, south, east, north],
    minZoom: args.minZoom,
    maxZoom: args.maxZoom,
    extent: 4096,
    compression: 'gzip-level-9 deterministic header',
    semanticFiltering: args.profile === 'contour'
      ? 'z10-z11 keep 100 m index contours; z12+ retain generated contour lines unless adaptive dense-tile dropping raises priority threshold'
      : 'priority thresholds retain major roads, named water/landcover, high-value places and the named JMT/PCT at low zooms; z11+ retain all sliced layer features unless adaptive dense-tile dropping raises priority threshold',
    layers: layerReports,
    entries,
    tileCount: entries.length,
    gzipBytes: entries.reduce((sum, entry) => sum + entry.bytes, 0),
    rawBytes: entries.reduce((sum, entry) => sum + entry.rawBytes, 0),
    perZoom,
    largestTiles: largest,
    adaptiveDenseTiles: droppedDenseFeatures,
    oversizedTilesSkipped: failures,
  };
  fs.mkdirSync(path.dirname(args.tileReport), { recursive: true });
  fs.writeFileSync(args.tileReport, `${JSON.stringify(report, null, 2)}\n`, 'utf8');
  if (failures) process.exit(1);
}

main().catch((error) => {
  console.error(error && error.stack ? error.stack : String(error));
  process.exit(2);
});
