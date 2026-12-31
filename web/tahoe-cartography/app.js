/* Isolated offline cartography preview for locally served regional packs. */
const z = (...stops) => ['interpolate', ['linear'], ['zoom'], ...stops];
const fadeIn = (start, opacity, length = 1) => z(start, 0, start + length, opacity);
const named = ['all', ['has', 'name'], ['!=', ['get', 'name'], '']];
const lineLayout = {
  'symbol-placement': 'line',
  'text-rotation-alignment': 'map',
  'text-keep-upright': true,
  'text-max-angle': 30,
  'text-padding': 4,
  'text-font': ['Noto Sans Regular']
};
const trailText = ['coalesce', ['get', 'name'], ['get', 'ref'], ''];

const presets = {
  basin: {center: [-120.15, 38.94], zoom: 9},
  emerald: {center: [-120.105, 38.952], zoom: 12.4},
  tallac: {center: [-120.10, 38.905], zoom: 13},
  glen: {center: [-120.09, 38.875], zoom: 14.3}
};
const regions = {
  tahoe: {
    name: 'Tahoe / Desolation',
    base: 'tahoe-cartography.pmtiles',
    dem: 'terrain.pmtiles',
    contours: 'contours.pmtiles',
    preset: presets.basin
  },
  glacier: {
    name: 'Glacier National Park',
    base: 'glacier-national-park-base.pmtiles',
    dem: 'glacier-terrain.pmtiles',
    contours: 'glacier-contours.pmtiles',
    preset: {center: [-113.705, 48.697], zoom: 9}
  }
};

const majorRoads = ['motorway', 'trunk', 'primary', 'motorway_link', 'trunk_link', 'primary_link'];
const minorRoads = ['secondary', 'tertiary', 'secondary_link', 'tertiary_link'];
const localRoads = ['living_street', 'residential', 'unclassified', 'road'];
const walkPaths = ['path', 'footway', 'steps', 'bridleway'];
const solidPaths = ['pedestrian', 'cycleway'];
const primaryPlaceClasses = ['trailhead', 'campsite'];
const accessPlaceClasses = ['parking', 'viewpoint', 'waterfall'];
const servicePlaceClasses = ['picnic_site', 'spring', 'drinking_water', 'toilets', 'toilet',
  'visitor_center', 'ranger_station', 'lodge', 'shelter', 'outdoor_shop'];

const svgIcon = body => `<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24"><g fill="none" stroke="#202327" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"><g fill="#f4efe4">${body}</g></g></svg>`;
const icons = {
  'icon-peak': svgIcon('<path d="M4 18 12 5l8 13Z"/><path d="M9 11.5 12 9l3 2.5" fill="none"/>'),
  'icon-parking': svgIcon('<rect x="5" y="4" width="14" height="16" rx="3"/><path d="M9.5 16V8h4a2.8 2.8 0 0 1 0 5.6h-4" fill="none"/>'),
  'icon-trailhead': svgIcon('<path d="M12 4v16"/><path d="M12 5h7l-2 3 2 3h-7Z"/><path d="M7 20h10" fill="none"/>'),
  'icon-campsite': svgIcon('<path d="M4 18 12 5l8 13Z"/><path d="M12 18v-7" fill="none"/>'),
  'icon-drinking-water': svgIcon('<path d="M7 8h7V5h4"/><path d="M7 8v4h7a3 3 0 0 1 3 3v5"/><path d="M6 18h5"/>'),
  'icon-spring': svgIcon('<path d="M12 4s6 6.2 6 10a6 6 0 0 1-12 0c0-3.8 6-10 6-10Z"/><path d="M8 18.5c2.5 1.4 5.5 1.4 8 0" fill="none"/>'),
  'icon-waterfall': svgIcon('<path d="M5 5h14"/><path d="M8 5v5l-2 3v6M12 5v6l-2 3v5M16 5v5l2 3v6"/>'),
  'icon-picnic': svgIcon('<path d="M7 9h10l2 4H5Z"/><path d="M8 13 5 20M16 13l3 3M9 9V5h6v4" fill="none"/>'),
  'icon-toilets': svgIcon('<path d="M8 4a2 2 0 1 0 0 .1"/><path d="M6 9h4l1 5h-2v6H8v-6H6Z"/><path d="M16 4a2 2 0 1 0 0 .1M14 9h4l1 11h-2l-1-7-1 7h-2Z"/>'),
  'icon-viewpoint': svgIcon('<path d="M5 6h14v12H5Z"/><path d="m5 15 4-4 3 3 3-4 4 5"/><circle cx="9" cy="9" r="1.5"/>')
};

function seededRandom(seed) {
  let value = seed >>> 0;
  return () => {
    value = (value * 1664525 + 1013904223) >>> 0;
    return value / 4294967296;
  };
}

function vegetationPatternCanvas(kind) {
  const canvas = document.createElement('canvas');
  canvas.width = 64;
  canvas.height = 64;
  const ctx = canvas.getContext('2d');
  ctx.lineCap = 'round';
  const rand = seededRandom({forest: 90210, scrub: 4175, meadow: 12637}[kind] || 77);
  const count = kind === 'forest' ? 42 : kind === 'scrub' ? 34 : 30;
  for (let i = 0; i < count; i++) {
    const x = 4 + rand() * 56;
    const y = 4 + rand() * 56;
    const dark = rand() < (kind === 'forest' ? .42 : .3);
    const alpha = dark ? .42 : .5;
    ctx.strokeStyle = dark ? `rgba(18, 29, 20, ${alpha})` : `rgba(139, 157, 101, ${alpha})`;
    ctx.lineWidth = kind === 'meadow' ? .85 + rand() * .45 : .95 + rand() * .55;
    const length = kind === 'forest' ? 2 + rand() * 3.2 : kind === 'scrub' ? 1.2 + rand() * 2.1 : 2.6 + rand() * 3.4;
    const angle = kind === 'meadow'
      ? (-.65 + rand() * 1.3)
      : rand() * Math.PI * 2;
    ctx.beginPath();
    ctx.moveTo(x, y);
    ctx.lineTo(x + Math.cos(angle) * length, y + Math.sin(angle) * length);
    ctx.stroke();
    if (kind === 'forest' && rand() < .34) {
      ctx.beginPath();
      ctx.moveTo(x, y);
      ctx.lineTo(x + Math.cos(angle + 1.9) * length * .55, y + Math.sin(angle + 1.9) * length * .55);
      ctx.stroke();
    }
  }
  return ctx.getImageData(0, 0, canvas.width, canvas.height);
}

function addVegetationPatterns(map) {
  for (const kind of ['forest', 'scrub', 'meadow']) {
    map.addImage(`pattern-vegetation-${kind}`, vegetationPatternCanvas(kind));
  }
}

function loadIcons(map) {
  addVegetationPatterns(map);
  return Promise.all(Object.entries(icons).map(([id, markup]) => new Promise((resolve, reject) => {
    const image = new Image(24, 24);
    image.onload = () => {
      map.addImage(id, image);
      resolve();
    };
    image.onerror = () => reject(new Error(`Could not load ${id}`));
    image.src = `data:image/svg+xml;charset=utf-8,${encodeURIComponent(markup)}`;
  })));
}

if (window.pmtiles && window.maplibregl?.addProtocol) {
  const protocol = new pmtiles.Protocol();
  maplibregl.addProtocol('pmtiles', protocol.tile);
}

const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
const status = document.querySelector('#map-status');
const cameraStatus = document.querySelector('#camera-status');
const map = new maplibregl.Map({
  container: 'map',
  style: {
    version: 8,
    glyphs: `${location.origin}/fonts/{fontstack}/{range}.pbf`,
    sources: {},
    layers: [{id: 'background', type: 'background', paint: {'background-color': z(7, '#1d2226', 12, '#22292c', 15, '#2d363a')}}]
  },
  center: regions.tahoe.preset.center,
  zoom: regions.tahoe.preset.zoom,
  fadeDuration: reducedMotion ? 0 : 250,
  attributionControl: {compact: true},
  renderWorldCopies: false,
  maxPitch: 0,
  dragRotate: false,
  touchPitch: false
});

window.tahoeCartographyMap = map;
map.addControl(new maplibregl.NavigationControl({showCompass: false, showZoom: true}), 'top-right');
map.addControl(new maplibregl.ScaleControl({maxWidth: 100, unit: 'imperial'}), 'bottom-left');
document.querySelector('.maplibregl-ctrl-attrib')?.classList.remove('maplibregl-compact-show');
if (map.dragRotate) map.dragRotate.disable();
if (map.touchPitch) map.touchPitch.disable();
if (map.touchZoomRotate?.disableRotation) map.touchZoomRotate.disableRotation();

const pickerToggle = document.querySelector('#map-picker-toggle');
const searchToggle = document.querySelector('#map-search-toggle');
const layersToggle = document.querySelector('#layers-toggle');
const terrainToggle = document.querySelector('#terrain-toggle');
const currentMapLabel = document.querySelector('#current-map-label');
const pickerPanel = document.querySelector('#map-picker');
const searchPanel = document.querySelector('#map-search');
const layersPanel = document.querySelector('#layers-panel');
const pickerQuery = document.querySelector('#map-picker-query');
const pickerResults = document.querySelector('#map-picker-results');
const tahoePresetsPanel = document.querySelector('#tahoe-presets');
const searchQuery = document.querySelector('#map-search-query');
const searchResults = document.querySelector('#map-search-results');
const searchFeedback = document.querySelector('#map-search-feedback');
const cameraControls = document.querySelector('#camera-controls');
const tiltRange = document.querySelector('#tilt-range');

let coverageDocument = null;
let coveragePromise = null;
let currentRegionId = null;
let installedAssets = null;
let regionGeneration = 0;
let regionLoading = false;
let layersAdded = false;
let candidateBaseTileLoaded = false;
let candidateBaseFailed = false;
let iconsReady = false;
let resultMarker = null;
const regionAssetCache = new Map();
const regionLayerIds = [];
const regionSourceIds = [];

function setStatus(message, {error = false} = {}) {
  status.textContent = message;
  status.classList.toggle('error', error);
  status.classList.remove('ready');
}

function updateReadyState() {
  if (regionLoading || status.classList.contains('error')) return;
  if (!layersAdded || candidateBaseFailed || !candidateBaseTileLoaded || !map.loaded()) return;
  status.classList.remove('error');
  status.textContent = 'Local cartography preview ready';
  status.classList.add('ready');
}

function trackSource(id) {
  if (!regionSourceIds.includes(id)) regionSourceIds.push(id);
}

function addManagedSource(id, definition) {
  if (!map.getSource(id)) map.addSource(id, definition);
  trackSource(id);
}

function addManagedLayer(layer) {
  map.addLayer(layer);
  regionLayerIds.push(layer.id);
}

function lineLayer(id, source, sourceLayer, filter, paint, layout = {}, minzoom, maxzoom) {
  const layer = {id, type: 'line', source, layout, paint};
  if (sourceLayer) layer['source-layer'] = sourceLayer;
  if (filter) layer.filter = filter;
  if (minzoom !== undefined) layer.minzoom = minzoom;
  if (maxzoom !== undefined) layer.maxzoom = maxzoom;
  addManagedLayer(layer);
}

function symbolLayer(id, source, sourceLayer, filter, layout, paint, minzoom, maxzoom) {
  const layer = {id, type: 'symbol', source, layout, paint};
  if (sourceLayer) layer['source-layer'] = sourceLayer;
  if (filter) layer.filter = filter;
  if (minzoom !== undefined) layer.minzoom = minzoom;
  if (maxzoom !== undefined) layer.maxzoom = maxzoom;
  addManagedLayer(layer);
}

function roadFilter(values) {
  return ['in', ['get', 'highway'], ['literal', values]];
}

function removeRegionContent() {
  for (const id of [...regionLayerIds].reverse()) {
    if (map.getLayer(id)) map.removeLayer(id);
  }
  regionLayerIds.length = 0;
  for (const id of [...regionSourceIds].reverse()) {
    if (map.getSource(id)) map.removeSource(id);
  }
  regionSourceIds.length = 0;
  if (window.__tahoeCartography) {
    for (const key of Object.keys(window.__tahoeCartography.sourceLoaded)) {
      delete window.__tahoeCartography.sourceLoaded[key];
    }
  }
}

function emptyFeatureCollection() {
  return {type: 'FeatureCollection', features: []};
}

function getCoverageDocument() {
  if (!coveragePromise) {
    coveragePromise = fetch('/coverage-fixtures.json')
      .then(response => {
        if (!response.ok) throw new Error(`Coverage fixtures returned ${response.status}`);
        return response.json();
      })
      .then(document => {
        coverageDocument = document;
        return document;
      })
      .catch(error => {
        coveragePromise = null;
        throw error;
      });
  }
  return coveragePromise;
}

function getRegionAssets(regionId) {
  if (!regionAssetCache.has(regionId)) {
    const request = fetch(`/pack/cartography-${regionId}.json`)
      .then(response => {
        if (!response.ok) throw new Error(`${regions[regionId].name} cartography data returned ${response.status}`);
        return response.json();
      })
      .then(({trails, boundaries, search}) => {
        if (trails?.type !== 'FeatureCollection' || boundaries?.type !== 'FeatureCollection' || !Array.isArray(search)) {
          throw new Error(`${regions[regionId].name} cartography data does not match the local contract`);
        }
        return {trails, boundaries, search};
      })
      .catch(error => {
        regionAssetCache.delete(regionId);
        throw error;
      });
    regionAssetCache.set(regionId, request);
  }
  return regionAssetCache.get(regionId);
}

function footprintFor(regionId) {
  return coverageDocument?.footprints?.[regionId] || null;
}

function footprintMaskGeoJSON(bounds) {
  const {west, south, east, north} = bounds;
  const outline = [[west, south], [west, north], [east, north], [east, south], [west, south]];
  const exterior = [[-179.9, -85], [179.9, -85], [179.9, 85], [-179.9, 85], [-179.9, -85]];
  return {
    type: 'Feature',
    properties: {},
    geometry: {type: 'Polygon', coordinates: [exterior, outline]}
  };
}

function addCartographyLayers(regionId) {
  const glacier = regionId === 'glacier';
  const vegetationKind = ['coalesce', ['get', 'natural'], ['get', 'landuse'], ['get', 'leisure']];
  const vegetationClasses = ['wood', 'forest', 'scrub', 'wetland', 'meadow', 'grass', 'grassland'];
  addManagedLayer({id: 'landcover-fill', type: 'fill', source: 'region-base', 'source-layer': 'landcover', minzoom: 6,
    filter: ['!', ['in', vegetationKind, ['literal', vegetationClasses]]],
    paint: {
      'fill-color': ['match', vegetationKind,
        'bare_rock', '#55534b', 'cliff', '#5c584f', 'scree', '#59544c', 'talus', '#59544c',
        'beach', '#6a604c', 'sand', '#6a604c', '#393c37'],
      'fill-opacity': z(6.2, 0, 7.2, .14)
    }});
  addManagedLayer({id: 'landcover-vegetation-fill', type: 'fill', source: 'region-base', 'source-layer': 'landcover', minzoom: 6.4,
    filter: ['in', vegetationKind, ['literal', vegetationClasses]],
    paint: {
      'fill-color': ['match', vegetationKind,
        'wood', '#485641', 'forest', '#485641', 'scrub', '#515a44', 'wetland', '#405d55',
        'meadow', '#646e49', 'grass', '#646e49', 'grassland', '#646e49', '#485641'],
      'fill-opacity': z(6.8, 0, 7.7, .18, 12, .2, 15, .25)
    }});

  const vegetationTexture = (id, values, pattern, opacity) => {
    addManagedLayer({id, type: 'fill', source: 'region-base', 'source-layer': 'landcover', minzoom: 6.9,
      filter: ['in', vegetationKind, ['literal', values]],
      paint: {'fill-pattern': pattern, 'fill-opacity': fadeIn(7.2, opacity, .9)}});
  };
  vegetationTexture('landcover-texture-forest', ['wood', 'forest'], 'pattern-vegetation-forest', .4);
  vegetationTexture('landcover-texture-scrub', ['scrub', 'wetland'], 'pattern-vegetation-scrub', .3);
  vegetationTexture('landcover-texture-meadow', ['meadow', 'grass', 'grassland'], 'pattern-vegetation-meadow', .26);

  addManagedLayer({id: 'hillshade', type: 'hillshade', source: 'region-terrain', minzoom: 6, paint: {
    'hillshade-exaggeration': z(6.2, 0, 7.2, .34, 10, .32, 12, .28, 14, .2, 16, .16),
    'hillshade-shadow-color': '#2d373b',
    'hillshade-highlight-color': '#f1ebdd',
    'hillshade-accent-color': '#827b6d'
  }});

  // label_rank is inverse water bbox area; these bands mirror the tile builder's z6/8/10/12/13 water tiers.
  const waterRank = ['coalesce', ['to-number', ['get', 'label_rank']], 0];
  const waterPolygon = ['==', ['geometry-type'], 'Polygon'];
  const waterRankBelow = max => ['<', waterRank, max];
  const waterRankBetween = (min, max) => ['all', ['>=', waterRank, min], ['<', waterRank, max]];
  const waterRankAtLeast = min => ['>=', waterRank, min];
  const waterFillPaint = fadeStart => ({
    'fill-color': '#397692',
    'fill-opacity': z(fadeStart, 0, fadeStart + .9, .68, fadeStart + 1.6, .82)
  });
  const addWaterFill = (id, rankFilter, fadeStart, minzoom) => {
    addManagedLayer({id, type: 'fill', source: 'region-base', 'source-layer': 'water', minzoom,
      filter: ['all', waterPolygon, rankFilter],
      paint: waterFillPaint(fadeStart)});
  };
  addWaterFill('water-fill', waterRankBelow(100), 6, 5.7);
  addWaterFill('water-fill-medium', waterRankBetween(100, 1000), 8, 7.7);
  addWaterFill('water-fill-minor', waterRankBetween(1000, 10000), 10, 9.7);
  addWaterFill('water-fill-detail', waterRankBetween(10000, 50000), 12, 11.7);
  addWaterFill('water-fill-tiny', waterRankAtLeast(50000), 13, 12.7);
  addManagedLayer({id: 'contours-minor', type: 'line', source: 'region-contours', 'source-layer': 'contour', minzoom: 11,
    filter: ['!', ['==', ['get', 'index'], true]],
    paint: {'line-color': '#b6aa8d', 'line-width': z(11, .3, 12, .4, 13.5, .52, 15, .62),
      'line-opacity': z(11.4, 0, 12.2, .24, 13.5, .36, 15, .46)}});
  addManagedLayer({id: 'contours-index', type: 'line', source: 'region-contours', 'source-layer': 'contour', minzoom: 9.7,
    filter: ['==', ['get', 'index'], true],
    paint: {'line-color': '#beb08e', 'line-width': z(10, .75, 12, 1, 13, 1.2, 15, 1.55),
      'line-opacity': z(10, 0, 10.9, .34, 12, .48, 14, .58, 15, .62)}});
  symbolLayer('contour-labels-index', 'region-contours', 'contour', ['==', ['get', 'index'], true], {
    'symbol-placement': 'line',
    'text-field': ['concat', ['to-string', ['round', ['*', ['to-number', ['get', 'elevation_m']], 3.28084]]], ' ft'],
    'text-font': ['Noto Sans Regular'],
    'text-size': z(12, 8.2, 14, 9.2, 16, 10),
    'symbol-spacing': z(12, 680, 14, 560, 16, 480),
    'text-max-angle': 60,
    'text-padding': 8,
    'text-optional': true,
    'symbol-avoid-edges': true
  }, {'text-color': '#d4c9ae', 'text-halo-color': '#20242a', 'text-halo-width': 1.25,
    'text-opacity': z(12, 0, 12.9, .34, 14, .48, 15, .55)}, 11.7);

  const agencyText = ['downcase', ['coalesce', ['get', 'agency'], '']];
  const boundaryColor = ['case',
    ['any', ['in', 'national forest', agencyText], ['in', 'forest service', agencyText], ['in', 'usfs', agencyText], ['in', 'basin management unit', agencyText]], '#8f93ad',
    ['any', ['in', 'state park', agencyText], ['in', 'state parks', agencyText]], '#9a8dae',
    ['any', ['in', 'national park', agencyText], ['in', 'nps', agencyText]], '#8b90b8',
    ['in', 'wilderness', agencyText], '#a193bd',
    '#8991a6'];
  const significantBoundary = ['any',
    ['!', ['has', 'boundary_class']],
    ['in', ['get', 'boundary_class'], ['literal', ['primary', 'wilderness', 'state-park']]]
  ];
  lineLayer('boundary-cartography-line', 'cartography-boundaries', null, significantBoundary, {
    'line-color': boundaryColor,
    'line-width': z(7, .75, 12, 1.15, 15, 1.5),
    'line-opacity': z(7, 0, 7.9, .66, 12, .72),
    'line-dasharray': [.55, 1.6]
  }, {'line-cap': 'round', 'line-join': 'round'}, 6.7);

  lineLayer('water-river', 'region-base', 'water', ['all', ['==', ['geometry-type'], 'LineString'], ['==', ['get', 'waterway'], 'river'], ['!=', ['get', 'intermittent'], 'yes']], {
    'line-color': '#5c9aba', 'line-width': z(8, .9, 11, 1.9, 15, 3), 'line-opacity': z(8, 0, 8.9, .65, 10, .9)
  }, {}, 7.7);
  lineLayer('water-stream', 'region-base', 'water', ['all', ['==', ['geometry-type'], 'LineString'], ['==', ['get', 'waterway'], 'stream'], ['!=', ['get', 'intermittent'], 'yes']], {
    'line-color': '#548aa7', 'line-width': z(11, .55, 13, 1.1, 15, 1.6), 'line-opacity': z(11, 0, 12, .72)
  }, {}, 10.7);
  lineLayer('water-intermittent', 'region-base', 'water', ['all', ['==', ['geometry-type'], 'LineString'], ['any', ['==', ['get', 'intermittent'], 'yes'], ['==', ['get', 'waterway'], 'ditch']]], {
    'line-color': '#4d7589', 'line-width': z(13, .5, 15, 1.2), 'line-dasharray': [2.5, 2], 'line-opacity': z(13, 0, 14, .48)
  }, {}, 12.7);

  const casing = '#171b1e';
  // Tahoe tiles introduce road/path classes at integer zooms. Start each opacity ramp at that
  // integer boundary and activate the style layer slightly earlier so zooming either way is continuous.
  const roadStyles = [
    ['road-service', ['service'], '#87959a', 1.15, {}, glacier ? 10.7 : 12],
    ['road-local', localRoads, '#aeb8ba', 1.55, {}, glacier ? 9.8 : 11],
    ['road-minor', minorRoads, '#c8c0ab', 2.15, {}, glacier ? 8.2 : 9],
    ['road-major', majorRoads, '#ddc98f', 2.8, {}, 7],
    ['path-track', ['track'], '#b8894e', 1.35, {}, glacier ? 9.2 : 10],
    ['path-solid', solidPaths, '#c69a5c', 1.2, {}, glacier ? 9.2 : 10],
    ['path-walk', walkPaths, '#d0a05c', 1.25, {'line-dasharray': [1.6, 1.35]}, glacier ? 9.2 : 10]
  ];
  const namedTransport = ['all', ['has', 'name'], ['!=', ['get', 'name'], '']];
  const unnamedTransport = ['any', ['!', ['has', 'name']], ['==', ['get', 'name'], '']];
  const transportVariants = [];
  for (const [id, values, color, width, extra = {}, fadeStart = 9] of roadStyles) {
    const variants = id.startsWith('path-')
      ? [
        {suffix: '', filterExtra: namedTransport, fadeStart},
        {suffix: '-unnamed', filterExtra: unnamedTransport, fadeStart: fadeStart + (glacier ? 0 : 1)}
      ]
      : [{suffix: '', filterExtra: null, fadeStart}];
    for (const variant of variants) transportVariants.push({id, values, color, width, extra, ...variant});
  }
  const transportFilter = (values, filterExtra) => filterExtra
    ? ['all', roadFilter(values), filterExtra]
    : roadFilter(values);
  for (const variant of transportVariants) {
    const layerId = `${variant.id}${variant.suffix}`;
    lineLayer(`${layerId}-casing`, 'region-base', 'transportation', transportFilter(variant.values, variant.filterExtra), {
      'line-color': casing,
      'line-width': ['interpolate', ['linear'], ['zoom'], 7, variant.width + 1.4, 12, variant.width + 2.3, 15, variant.width + 3],
      'line-opacity': fadeIn(variant.fadeStart, .82, .9)
    }, {'line-cap': 'round', 'line-join': 'round'}, Math.max(0, variant.fadeStart - .25));
  }
  for (const variant of transportVariants) {
    const layerId = `${variant.id}${variant.suffix}`;
    lineLayer(layerId, 'region-base', 'transportation', transportFilter(variant.values, variant.filterExtra), {
      'line-color': variant.color,
      'line-width': ['interpolate', ['linear'], ['zoom'], 7, variant.width * .55, 12, variant.width, 15, variant.width * 1.65],
      'line-opacity': fadeIn(variant.fadeStart, .95, .9),
      ...variant.extra
    }, {'line-cap': 'round', 'line-join': 'round'}, Math.max(0, variant.fadeStart - .25));
  }
  lineLayer('transportation-tunnels', 'region-base', 'transportation', ['all', ['has', 'tunnel'], ['!=', ['get', 'tunnel'], 'no']], {
    'line-color': '#818b8f', 'line-width': z(10, 1, 14, 2.4), 'line-opacity': fadeIn(12, .34, .9), 'line-dasharray': [2.4, 2.2]
  }, {}, 11.7);

  const waterLabelLayout = size => ({
    'symbol-placement': 'point', 'text-field': ['get', 'name'], 'text-font': ['Noto Sans Regular'],
    'text-size': size, 'symbol-sort-key': ['coalesce', ['to-number', ['get', 'label_rank']], 999999],
    'text-padding': 8, 'text-optional': true
  });
  const waterLabelPaint = (opacity, width) => ({
    'text-color': '#acd3e1', 'text-halo-color': '#1d3038', 'text-halo-width': width, 'text-opacity': opacity
  });
  if (glacier) {
    const glacierWaterLabel = (id, rankFilter, fadeStart, minzoom) => {
      symbolLayer(id, 'region-base', 'water', ['all', named, waterPolygon, rankFilter],
        waterLabelLayout(z(6, 9.5, 10, 11.5, 14, 13.5)),
        waterLabelPaint(z(fadeStart, 0, fadeStart + .9, .72, fadeStart + 1.8, .94), 1.55), minzoom);
    };
    glacierWaterLabel('water-area-labels-glacier', waterRankBelow(100), 6, 5.7);
    glacierWaterLabel('water-area-labels-glacier-z8', waterRankBetween(100, 1000), 8, 7.7);
    glacierWaterLabel('water-area-labels-glacier-medium', waterRankBetween(1000, 10000), 10, 9.7);
    glacierWaterLabel('water-area-labels-glacier-minor', waterRankBetween(10000, 50000), 12, 11.7);
    glacierWaterLabel('water-area-labels-glacier-tiny', waterRankAtLeast(50000), 13, 12.7);
  } else {
    const waterTier = (tier, rankFilter) => ['all', named, ['==', ['get', 'label_tier'], tier], rankFilter];
    symbolLayer('water-area-labels-major', 'region-base', 'water_label', waterTier('major', waterRankBelow(100)),
      waterLabelLayout(z(6, 10.5, 10, 12.5, 14, 15)), waterLabelPaint(z(6, 0, 6.9, .82, 10, .96), 1.7), 5.7);
    symbolLayer('water-area-labels-major-z8', 'region-base', 'water_label', waterTier('major', waterRankBetween(100, 1000)),
      waterLabelLayout(z(6, 10.5, 10, 12.5, 14, 15)), waterLabelPaint(z(8, 0, 8.9, .82, 10, .96), 1.7), 7.7);
    symbolLayer('water-area-labels-medium', 'region-base', 'water_label', waterTier('medium', waterRankBetween(1000, 10000)),
      waterLabelLayout(z(10, 9.5, 13, 12, 15, 13.5)), waterLabelPaint(z(10, 0, 11, .9), 1.55), 9.7);
    symbolLayer('water-area-labels-minor', 'region-base', 'water_label', waterTier('minor', waterRankBetween(10000, 50000)),
      waterLabelLayout(z(12, 8.5, 14, 10, 15, 11)), waterLabelPaint(z(12, 0, 13, .78), 1.35), 11.7);
    symbolLayer('water-area-labels-minor-z13', 'region-base', 'water_label', waterTier('minor', waterRankAtLeast(50000)),
      waterLabelLayout(z(12, 8.5, 14, 10, 15, 11)), waterLabelPaint(z(13, 0, 14, .78), 1.35), 12.7);
  }

  const nameWithRef = ['case', ['all', ['has', 'ref'], ['!=', ['get', 'ref'], ''], ['<', ['length', ['get', 'ref']], 9]],
    ['concat', ['get', 'name'], ' · ', ['get', 'ref']], ['get', 'name']];
  symbolLayer('road-labels-major', 'region-base', 'transportation', ['all', named, roadFilter(majorRoads)], {
    ...lineLayout, 'text-field': nameWithRef, 'text-size': z(8, 9.5, 12, 11.5, 15, 13),
    'symbol-spacing': 500, 'symbol-sort-key': 5, 'text-optional': true
  }, {'text-color': '#eadcae', 'text-halo-color': '#1d2226', 'text-halo-width': 1.5, 'text-opacity': z(7.9, 0, 8.8, .92)}, 7.7);
  symbolLayer('road-labels-minor', 'region-base', 'transportation', ['all', named, roadFilter(minorRoads)], {
    ...lineLayout, 'text-field': nameWithRef, 'text-size': z(9, 9, 13, 11, 15, 12),
    'symbol-spacing': 430, 'symbol-sort-key': 12, 'text-optional': true
  }, {'text-color': '#cfc8b8', 'text-halo-color': '#1d2226', 'text-halo-width': 1.4, 'text-opacity': z(9.5, 0, 10.4, .88)}, 9.2);

  symbolLayer('boundary-cartography-labels', 'cartography-boundaries', null, ['all', named, significantBoundary], {
    ...lineLayout,
    'text-field': ['get', 'name'],
    'text-size': z(8, 8.7, 12, 10.8, 14, 12),
    'symbol-spacing': z(8, 430, 14, 280),
    'text-offset': [0, -.75],
    'text-max-angle': 50,
    'text-optional': true
  }, {'text-color': '#bdb9d6', 'text-halo-color': '#1d2226', 'text-halo-width': 1.5,
    'text-opacity': z(8, 0, 9, .62, 12, .82)}, 7.7);

  const trailNamed = ['any',
    ['all', ['has', 'name'], ['!=', ['get', 'name'], '']],
    ['all', ['has', 'ref'], ['!=', ['get', 'ref'], '']]
  ];
  const trailLabelLayout = {
    ...lineLayout,
    'text-field': trailText,
    'text-size': z(10, 8.4, 12, 9.4, 14, 10.8, 16, 12.4),
    'symbol-spacing': z(10, 390, 12, 320, 14, 235),
    'symbol-sort-key': ['coalesce', ['to-number', ['get', 'label_rank']], 20],
    'text-max-angle': 60,
    'text-padding': 3,
    'text-optional': true
  };
  const trailLabelPaint = fadeStart => ({'text-color': '#f4d7a5', 'text-halo-color': '#1d2226', 'text-halo-width': 1.65,
    'text-opacity': z(fadeStart, 0, fadeStart + 1, .68, fadeStart + 2, .94)});
  const trailTier = tier => ['all', trailNamed,
    tier === 'z14'
      ? ['any', ['!', ['has', 'label_tier']], ['==', ['get', 'label_tier'], 'z14']]
      : ['==', ['get', 'label_tier'], tier]
  ];
  symbolLayer('trail-labels-merged', 'cartography-trails', null, trailTier('z14'), trailLabelLayout, trailLabelPaint(10), 9.7);
  symbolLayer('trail-labels-z15', 'cartography-trails', null, trailTier('z15'), trailLabelLayout, trailLabelPaint(14.5), 14.2);
  symbolLayer('trail-labels-fallback', 'cartography-trails', null, trailTier('fallback'), trailLabelLayout, trailLabelPaint(15.5), 15.2);

  symbolLayer('road-labels-local', 'region-base', 'transportation', ['all', named, ['any', roadFilter(localRoads), roadFilter(['service'])]], {
    ...lineLayout, 'text-field': ['get', 'name'], 'text-size': z(12, 8.5, 15, 10.5),
    'symbol-spacing': 390, 'symbol-sort-key': 26, 'text-optional': true
  }, {'text-color': '#abb4b4', 'text-halo-color': '#1d2226', 'text-halo-width': 1.3, 'text-opacity': z(12, 0, 13, .78)}, 11.7);
  const waterLineLabelFilter = extraFilter => ['all', named, ['==', ['geometry-type'], 'LineString'],
    ['!=', ['get', 'intermittent'], 'yes'], ['!=', ['get', 'waterway'], 'ditch'], extraFilter];
  const addWaterLineLabels = (id, extraFilter, fadeStart) => {
    symbolLayer(id, 'region-base', 'water', waterLineLabelFilter(extraFilter), {
      ...lineLayout, 'text-field': ['get', 'name'], 'text-size': z(9, 9, 13, 11), 'symbol-spacing': 430,
      'text-optional': true
    }, {'text-color': '#9bc7d9', 'text-halo-color': '#1d2226', 'text-halo-width': 1.35,
      'text-opacity': z(fadeStart, 0, fadeStart + 1.5, .86)}, Math.max(0, fadeStart - .3));
  };
  const streamWaterways = ['in', ['get', 'waterway'], ['literal', ['stream', 'canal']]];
  const otherWaterways = ['!', ['in', ['get', 'waterway'], ['literal', ['river', 'stream', 'canal', 'ditch']]]];
  addWaterLineLabels('water-line-labels', ['==', ['get', 'waterway'], 'river'], 8.5);
  addWaterLineLabels('water-line-labels-stream', streamWaterways, glacier ? 8.5 : 11);
  addWaterLineLabels('water-line-labels-detail', otherWaterways, glacier ? 8.5 : 13);

  const elevationLabel = ['case', ['>', ['coalesce', ['to-number', ['get', 'ele']], 0], 0],
    ['concat', ['get', 'name'], ' · ', ['to-string', ['round', ['*', ['to-number', ['get', 'ele']], 3.28084]]], ' ft'],
    ['get', 'name']];
  const peakSort = ['case', ['>', ['coalesce', ['to-number', ['get', 'ele']], 0], 0], 1, 30];
  const peakBaseLayout = {
    'symbol-placement': 'point',
    'icon-image': 'icon-peak',
    'icon-size': z(10, .72, 13, .84, 15, .96),
    'icon-padding': 3,
    'text-font': ['Noto Sans Regular'],
    'text-size': z(11, 10, 14, 12),
    'text-offset': [0, .82],
    'text-anchor': 'top',
    'text-padding': 5,
    'text-optional': true,
    'symbol-sort-key': peakSort
  };
  const peakPaintBase = {
    'text-color': '#f1eadc',
    'text-halo-color': '#1d2226',
    'text-halo-width': 1.55
  };
  const peakFilter = ['==', ['get', 'kind'], 'peak'];
  // The z11/z13 peak layers use identical icon paint/layout at their handoffs, keeping icons
  // visually continuous while the name/elevation text fades out and back in.
  symbolLayer('peak-symbols', 'region-base', 'place', peakFilter, {
    ...peakBaseLayout, 'text-field': ''
  }, {...peakPaintBase, 'icon-opacity': z(10, 0, 10.8, .96), 'text-opacity': 0}, 9.7, 11);
  symbolLayer('peak-symbols-named', 'region-base', 'place', peakFilter, {
    ...peakBaseLayout, 'text-field': ['coalesce', ['get', 'name'], '']
  }, {...peakPaintBase, 'icon-opacity': .96, 'text-opacity': z(11, 0, 11.8, .95, 12.45, .95, 12.9, 0)}, 11, 13);
  symbolLayer('peak-symbols-elevation', 'region-base', 'place', peakFilter, {
    ...peakBaseLayout, 'text-field': elevationLabel
  }, {...peakPaintBase, 'icon-opacity': .96, 'text-opacity': z(13, 0, 13.8, .95)}, 13);

  const poiClass = ['coalesce', ['get', 'poi_class'], ['get', 'kind']];
  const poiLayout = {
    'icon-image': ['match', poiClass,
      'parking', 'icon-parking', 'trailhead', 'icon-trailhead',
      'campsite', 'icon-campsite', 'drinking_water', 'icon-drinking-water', 'spring', 'icon-spring',
      'waterfall', 'icon-waterfall', 'picnic_site', 'icon-picnic', 'toilets', 'icon-toilets', 'toilet', 'icon-toilets',
      'viewpoint', 'icon-viewpoint', 'icon-viewpoint'],
    'icon-size': z(10, .72, 13, .82, 15, .95),
    'icon-padding': 3,
    'text-field': ['coalesce', ['get', 'name'], ''],
    'text-font': ['Noto Sans Regular'],
    'text-size': z(11, 8.5, 14, 10.5),
    'text-offset': [0, .95],
    'text-anchor': 'top',
    'text-padding': 5,
    'text-optional': true,
    'symbol-sort-key': ['match', poiClass,
      'peak', 3, 'trailhead', 8, 'campsite', 9, 'parking', 12, 'viewpoint', 13, 'waterfall', 13, 22]
  };
  const addPoiLayer = (id, classes, iconFadeStart, textFadeStart) => {
    symbolLayer(id, 'region-base', 'place', ['in', poiClass, ['literal', classes]], poiLayout, {
      'icon-opacity': z(iconFadeStart, 0, iconFadeStart + .9, .96),
      'text-color': '#eee6d5', 'text-halo-color': '#1d2226', 'text-halo-width': 1.45,
      'text-opacity': z(textFadeStart, 0, textFadeStart + 1, .92)
    }, Math.max(0, iconFadeStart - .25));
  };
  addPoiLayer('poi-icons', primaryPlaceClasses, glacier ? 10 : 11, glacier ? 11 : 11.5);
  addPoiLayer('poi-icons-access', accessPlaceClasses, glacier ? 10 : 12, glacier ? 11 : 12.5);
  addPoiLayer('poi-icons-services', servicePlaceClasses, glacier ? 10 : 13, glacier ? 11 : 13.5);

  const placeKind = ['coalesce', ['get', 'kind'], ['get', 'place']];
  const townKindMatch = ['match', placeKind,
    'place', 11, 'city', 11, 'town', 11, 'village', 10.5, 'hamlet', 10.5,
    'locality', 10, 'neighbourhood', 10, 'range', 11, 9.5];
  const townKindLargeMatch = ['match', placeKind,
    'place', 13, 'city', 13, 'town', 13, 'village', 12, 'hamlet', 12,
    'locality', 11.5, 'neighbourhood', 11.5, 'range', 14, 11];
  symbolLayer('town-range-labels', 'region-base', 'place', ['all', named, ['any',
    ['in', ['get', 'kind'], ['literal', ['place', 'valley', 'ridge', 'basin', 'flat', 'range', 'saddle']]],
    ['in', ['get', 'place'], ['literal', ['city', 'town', 'village', 'hamlet', 'locality', 'neighbourhood']]]
  ]], {
    'symbol-placement': 'point', 'text-field': ['get', 'name'], 'text-font': ['Noto Sans Regular'],
    'text-size': z(9, townKindMatch, 13, townKindLargeMatch),
    'text-padding': 7, 'symbol-sort-key': ['match', placeKind, 'place', 8, 'city', 8, 'town', 8, 'range', 7, 24],
    'text-optional': true
  }, {'text-color': '#d8d0be', 'text-halo-color': '#1d2226', 'text-halo-width': 1.45, 'text-opacity': z(8.5, 0, 9.5, .88)}, 8.2);
}

function installRegion(regionId, assets) {
  const footprint = footprintFor(regionId);
  if (!footprint) throw new Error(`Coverage footprint is missing for ${regionId}`);
  removeRegionContent();
  candidateBaseTileLoaded = false;
  candidateBaseFailed = false;
  layersAdded = false;

  const region = regions[regionId];
  addManagedSource('region-base', {
    type: 'vector',
    url: `pmtiles://${location.origin}/pack/${region.base}`,
    attribution: 'Map data © OpenStreetMap contributors · Federal names/water © USGS GNIS/NHD'
  });
  addManagedSource('region-terrain', {
    type: 'raster-dem',
    url: `pmtiles://${location.origin}/pack/${region.dem}`,
    encoding: 'terrarium',
    tileSize: region.terrainTileSize || 256,
    attribution: 'Elevation © USGS 3DEP'
  });
  addManagedSource('region-contours', {
    type: 'vector',
    url: `pmtiles://${location.origin}/pack/${region.contours}`,
    attribution: 'Elevation © USGS 3DEP'
  });
  addManagedSource('cartography-trails', {type: 'geojson', data: assets.trails || emptyFeatureCollection(), tolerance: .15, buffer: 192});
  addManagedSource('cartography-boundaries', {
    type: 'geojson',
    data: assets.boundaries || emptyFeatureCollection(),
    tolerance: .15,
    buffer: 192,
    attribution: 'Boundaries © USGS PAD-US · USDA Forest Service · National Park Service · OpenStreetMap contributors'
  });
  addManagedSource('offline-footprint', {type: 'geojson', data: footprintMaskGeoJSON(footprint)});

  addCartographyLayers(regionId);
  addManagedLayer({
    id: 'offline-footprint-mask',
    type: 'fill',
    source: 'offline-footprint',
    paint: {'fill-color': z(7, '#1d2226', 12, '#22292c', 15, '#2d363a'), 'fill-opacity': 1, 'fill-antialias': false}
  });

  if (map.getLayer('town-range-labels')) {
    for (const id of ['trail-labels-merged', 'trail-labels-z15', 'trail-labels-fallback']) {
      if (map.getLayer(id)) map.moveLayer(id, 'town-range-labels');
    }
  }

  installedAssets = assets;
  currentRegionId = regionId;
  layersAdded = true;
  currentMapLabel.textContent = region.name;
  document.title = `${region.name} cartography preview`;
  applyLayerPreferences();
  renderMapPicker();
  renderSearchResults();
}

const layerGroups = {
  relief: ['hillshade'],
  contours: ['contours-minor', 'contours-index', 'contour-labels-index'],
  vegetation: ['landcover-fill', 'landcover-vegetation-fill', 'landcover-texture-forest', 'landcover-texture-scrub', 'landcover-texture-meadow'],
  water: ['water-fill', 'water-fill-medium', 'water-fill-minor', 'water-fill-detail', 'water-fill-tiny',
    'water-river', 'water-stream', 'water-intermittent', 'water-line-labels',
    'water-line-labels-stream', 'water-line-labels-detail',
    'water-area-labels-major', 'water-area-labels-major-z8', 'water-area-labels-medium',
    'water-area-labels-minor', 'water-area-labels-minor-z13', 'water-area-labels-glacier',
    'water-area-labels-glacier-z8', 'water-area-labels-glacier-medium', 'water-area-labels-glacier-minor',
    'water-area-labels-glacier-tiny'],
  roads: ['road-service-casing', 'road-service', 'road-local-casing', 'road-local',
    'road-minor-casing', 'road-minor', 'road-major-casing', 'road-major', 'transportation-tunnels',
    'road-labels-major', 'road-labels-minor', 'road-labels-local'],
  trails: ['path-track-casing', 'path-track', 'path-track-unnamed-casing', 'path-track-unnamed',
    'path-solid-casing', 'path-solid', 'path-solid-unnamed-casing', 'path-solid-unnamed',
    'path-walk-casing', 'path-walk', 'path-walk-unnamed-casing', 'path-walk-unnamed',
    'trail-labels-merged', 'trail-labels-z15', 'trail-labels-fallback'],
  peaks: ['peak-symbols', 'peak-symbols-named', 'peak-symbols-elevation'],
  facilities: ['poi-icons', 'poi-icons-access', 'poi-icons-services'],
  boundaries: ['boundary-cartography-line', 'boundary-cartography-labels'],
  places: ['town-range-labels']
};
const layerStorageKey = 'offline-cartography-layer-preferences-v1';

function readStoredLayerPreferences() {
  try {
    const parsed = JSON.parse(localStorage.getItem(layerStorageKey) || '{}');
    return parsed && typeof parsed === 'object' ? parsed : {};
  } catch (_error) {
    return {};
  }
}

const layerPreferences = Object.fromEntries(Object.keys(layerGroups).map(key => [key, true]));
Object.assign(layerPreferences, Object.fromEntries(Object.entries(readStoredLayerPreferences())
  .filter(([key, value]) => key in layerGroups && typeof value === 'boolean')));

function storeLayerPreferences() {
  try {
    localStorage.setItem(layerStorageKey, JSON.stringify(layerPreferences));
  } catch (_error) {
  }
}

function applyLayerPreferences() {
  for (const [group, layerIds] of Object.entries(layerGroups)) {
    const enabled = layerPreferences[group] !== false;
    for (const id of layerIds) {
      if (map.getLayer(id)) map.setLayoutProperty(id, 'visibility', enabled ? 'visible' : 'none');
    }
  }
}

document.querySelectorAll('[data-layer-group]').forEach(input => {
  input.checked = layerPreferences[input.dataset.layerGroup] !== false;
  input.addEventListener('change', () => {
    layerPreferences[input.dataset.layerGroup] = input.checked;
    storeLayerPreferences();
    applyLayerPreferences();
  });
});

const meshSourceId = 'region-terrain-mesh';
let terrain3D = false;
let evaluating3D = false;

function updateTerrainControls() {
  terrainToggle.setAttribute('aria-pressed', String(terrain3D));
  cameraControls.hidden = !terrain3D;
}

function removeMeshSource() {
  if (map.getTerrain()) map.setTerrain(null);
  if (map.getSource(meshSourceId)) map.removeSource(meshSourceId);
  const index = regionSourceIds.indexOf(meshSourceId);
  if (index >= 0) regionSourceIds.splice(index, 1);
}

function exit3D() {
  if (!terrain3D && !map.getTerrain() && !map.getSource(meshSourceId)) {
    updateTerrainControls();
    return;
  }
  terrain3D = false;
  updateTerrainControls();
  map.stop();
  if (map.dragRotate) map.dragRotate.disable();
  if (map.touchPitch) map.touchPitch.disable();
  if (map.touchZoomRotate?.disableRotation) map.touchZoomRotate.disableRotation();
  removeMeshSource();
  map.jumpTo({pitch: 0, bearing: 0});
  map.setMaxPitch(0);
}

function footprintAllows3D() {
  const footprint = footprintFor(currentRegionId);
  if (!footprint) return false;
  const {west, south, east, north} = footprint;
  const b = map.getBounds();
  return b.getWest() > west + .025 && b.getEast() < east - .025 &&
    b.getSouth() > south + .025 && b.getNorth() < north - .025;
}

function enter3D() {
  if (terrain3D) return;
  const source = map.getSource('region-terrain');
  if (!source || !currentRegionId || !footprintFor(currentRegionId)) {
    cameraStatus.textContent = '3D is unavailable until the local map finishes loading.';
    return;
  }
  terrain3D = true;
  updateTerrainControls();
  const definition = map.getStyle().sources['region-terrain'];
  if (!map.getSource(meshSourceId)) {
    map.addSource(meshSourceId, {...definition});
    trackSource(meshSourceId);
  }
  map.setMaxPitch(60);
  map.setTerrain({source: meshSourceId, exaggeration: 1});
  if (map.touchPitch) map.touchPitch.enable();
  if (map.dragRotate) map.dragRotate.enable();
  if (map.touchZoomRotate?.enableRotation) map.touchZoomRotate.enableRotation();
  tiltRange.value = '40';
  evaluating3D = true;
  map.jumpTo({pitch: 40});
  const safe = footprintAllows3D();
  evaluating3D = false;
  if (!safe) {
    cameraStatus.textContent = '3D is available farther inside the offline map.';
    exit3D();
    return;
  }
  cameraStatus.textContent = '3D terrain on.';
}

function guard3D() {
  if (!terrain3D || evaluating3D) return;
  if (!footprintAllows3D()) {
    cameraStatus.textContent = '3D is available farther inside the offline map.';
    exit3D();
  }
}

terrainToggle.addEventListener('click', () => {
  if (terrain3D) {
    cameraStatus.textContent = '';
    exit3D();
  } else {
    enter3D();
  }
});
document.querySelector('#rotate-left').addEventListener('click', () => {
  if (terrain3D) map.jumpTo({bearing: map.getBearing() - 15});
});
document.querySelector('#rotate-right').addEventListener('click', () => {
  if (terrain3D) map.jumpTo({bearing: map.getBearing() + 15});
});
document.querySelector('#reset-north').addEventListener('click', () => {
  if (terrain3D) map.jumpTo({bearing: 0});
});
tiltRange.addEventListener('input', () => {
  if (terrain3D) map.jumpTo({pitch: Number(tiltRange.value)});
});
map.on('move', guard3D);
map.on('resize', guard3D);
map.on('pitch', () => {
  tiltRange.value = String(Math.round(map.getPitch()));
});
updateTerrainControls();

const disclosures = [
  {key: 'picker', button: pickerToggle, panel: pickerPanel},
  {key: 'search', button: searchToggle, panel: searchPanel},
  {key: 'layers', button: layersToggle, panel: layersPanel}
];

function closeDisclosure(item, restoreFocus = false) {
  item.panel.hidden = true;
  item.button.setAttribute('aria-expanded', 'false');
  if (restoreFocus) item.button.focus();
}

function closeOtherDisclosures(active) {
  for (const item of disclosures) {
    if (item !== active && !item.panel.hidden) closeDisclosure(item);
  }
}

for (const item of disclosures) {
  item.button.addEventListener('click', () => {
    const opening = item.panel.hidden;
    closeOtherDisclosures(item);
    item.panel.hidden = !opening;
    item.button.setAttribute('aria-expanded', String(opening));
    if (opening) {
      if (item.key === 'picker') {
        renderMapPicker();
        pickerQuery.focus();
      } else if (item.key === 'search') {
        renderSearchResults();
        searchQuery.focus();
      }
    }
  });
}

document.querySelectorAll('[data-close-panel]').forEach(button => {
  button.addEventListener('click', () => {
    const panel = button.closest('.disclosure-panel');
    const item = disclosures.find(candidate => candidate.panel === panel);
    if (item) closeDisclosure(item);
  });
});

document.addEventListener('click', event => {
  if (event.target.closest('.disclosure-panel') || event.target.closest('.header-actions')) return;
  for (const item of disclosures) {
    if (!item.panel.hidden) closeDisclosure(item);
  }
});

document.addEventListener('keydown', event => {
  if (event.key !== 'Escape') return;
  const open = disclosures.find(item => !item.panel.hidden);
  if (open) closeDisclosure(open, true);
});

function normalizeText(value) {
  return String(value || '').normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLocaleLowerCase().trim();
}

function humanizeKind(value) {
  return String(value || 'place').replace(/_/g, ' ');
}

function renderMapPicker() {
  const query = normalizeText(pickerQuery.value);
  pickerResults.replaceChildren();
  let resultCount = 0;
  for (const [regionId, region] of Object.entries(regions)) {
    if (query && !normalizeText(region.name).includes(query) && !normalizeText(regionId).includes(query)) continue;
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'result-button';
    button.classList.toggle('active', regionId === currentRegionId);
    button.setAttribute('aria-current', String(regionId === currentRegionId));
    const title = document.createElement('span');
    title.className = 'result-title';
    title.textContent = region.name;
    const detail = document.createElement('span');
    detail.className = 'result-kind';
    detail.textContent = regionId === currentRegionId ? 'Current map · reset overview' : 'Switch to this map';
    button.append(title, detail);
    button.addEventListener('click', () => activateRegion(regionId));
    pickerResults.append(button);
    resultCount++;
  }
  if (!resultCount) {
    const empty = document.createElement('p');
    empty.className = 'panel-caption';
    empty.textContent = 'No offline maps match.';
    pickerResults.append(empty);
  }

  const presetButtons = [...document.querySelectorAll('[data-context-preset]')];
  let visiblePresets = 0;
  for (const button of presetButtons) {
    const visible = currentRegionId === 'tahoe' &&
      (!query || normalizeText(button.textContent).includes(query) || normalizeText('tahoe').includes(query));
    button.hidden = !visible;
    if (visible) visiblePresets++;
  }
  tahoePresetsPanel.hidden = currentRegionId !== 'tahoe' || visiblePresets === 0;
}

document.querySelectorAll('[data-context-preset]').forEach(button => {
  button.addEventListener('click', () => {
    const preset = presets[button.dataset.contextPreset];
    if (!preset || currentRegionId !== 'tahoe') return;
    exit3D();
    cameraStatus.textContent = '';
    clearResultMarker();
    map.jumpTo({center: preset.center, zoom: preset.zoom, bearing: 0, pitch: 0});
    closeOtherDisclosures(null);
    closeDisclosure(disclosures[0]);
  });
});
pickerQuery.addEventListener('input', renderMapPicker);

function clearResultMarker() {
  if (resultMarker) resultMarker.remove();
  resultMarker = null;
}

function searchRank(entry, query) {
  const fields = [entry.name, entry.kind, ...(entry.aliases || [])].filter(Boolean);
  let best = null;
  for (const field of fields) {
    const normalized = normalizeText(field);
    let rank = null;
    if (normalized === query) rank = 0;
    else if (normalized.startsWith(query)) rank = 1;
    else if (normalized.includes(query)) rank = 2;
    if (rank !== null && (best === null || rank < best)) best = rank;
  }
  return best;
}

function renderSearchResults() {
  const query = normalizeText(searchQuery.value);
  searchResults.replaceChildren();
  if (regionLoading) {
    searchFeedback.textContent = 'Loading search data…';
    return;
  }
  if (!installedAssets) {
    searchFeedback.textContent = 'Search data is not available yet.';
    return;
  }
  if (!query) {
    searchFeedback.textContent = `Searching ${regions[currentRegionId]?.name || 'the selected map'} offline.`;
    return;
  }
  const matches = installedAssets.search
    .map((entry, index) => ({entry, index, rank: searchRank(entry, query)}))
    .filter(item => item.rank !== null)
    .sort((a, b) => a.rank - b.rank || String(a.entry.name || '').localeCompare(String(b.entry.name || '')) || a.index - b.index)
    .slice(0, 20);
  searchFeedback.textContent = matches.length ? `${matches.length} result${matches.length === 1 ? '' : 's'}` : 'No results in this offline map.';
  for (const {entry} of matches) {
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'result-button';
    const title = document.createElement('span');
    title.className = 'result-title';
    title.textContent = entry.name || humanizeKind(entry.kind);
    const kind = document.createElement('span');
    kind.className = 'result-kind';
    kind.textContent = humanizeKind(entry.kind);
    button.append(title, kind);
    button.addEventListener('click', () => activateSearchResult(entry));
    searchResults.append(button);
  }
}

function activateSearchResult(result) {
  if (!Array.isArray(result.coordinate) || result.coordinate.length !== 2) return;
  exit3D();
  cameraStatus.textContent = '';
  const {zoom} = map.calculateCameraOptionsFromTo(result.coordinate, 1609.344, result.coordinate, 0);
  map.jumpTo({center: result.coordinate, zoom, bearing: 0, pitch: 0});
  clearResultMarker();
  const label = result.name || humanizeKind(result.kind);
  const element = document.createElement('div');
  element.className = 'search-result-marker';
  element.setAttribute('role', 'img');
  element.setAttribute('aria-label', `Search result: ${label}`);
  resultMarker = new maplibregl.Marker({element}).setLngLat(result.coordinate).addTo(map);
  closeDisclosure(disclosures[1]);
}
searchQuery.addEventListener('input', renderSearchResults);

function clearSearchForRegion() {
  searchQuery.value = '';
  renderSearchResults();
}

async function activateRegion(regionId) {
  if (!regions[regionId] || !iconsReady) return;
  const token = ++regionGeneration;
  regionLoading = true;
  exit3D();
  cameraStatus.textContent = '';
  clearResultMarker();
  clearSearchForRegion();
  closeOtherDisclosures(null);
  for (const item of disclosures) closeDisclosure(item);
  status.classList.remove('ready');
  setStatus(`Loading ${regions[regionId].name}…`);
  renderSearchResults();
  try {
    await getCoverageDocument();
    const assets = await getRegionAssets(regionId);
    if (token !== regionGeneration) return;
    installRegion(regionId, assets);
    const preset = regions[regionId].preset;
    map.jumpTo({center: preset.center, zoom: preset.zoom, bearing: 0, pitch: 0});
    regionLoading = false;
    setStatus('Loading local vector tiles…');
    updateReadyState();
    renderMapPicker();
    renderSearchResults();
  } catch (error) {
    if (token !== regionGeneration) return;
    regionLoading = false;
    const stay = currentRegionId ? ` Staying on ${regions[currentRegionId].name}.` : '';
    setStatus(`Could not load ${regions[regionId].name} offline cartography.${stay}`, {error: true});
    console.warn('Could not load offline cartography region', error);
    renderSearchResults();
  }
}

function countRenderedFeatures(layerId, predicate = () => true) {
  if (!map.getLayer(layerId)) return 0;
  try {
    const seen = new Set();
    return map.queryRenderedFeatures(undefined, {layers: [layerId]}).filter(feature => {
      if (!predicate(feature)) return false;
      const key = JSON.stringify([feature.properties?.osm_type, feature.properties?.osm_id,
        feature.properties?.name, feature.geometry?.type]);
      if (seen.has(key)) return false;
      seen.add(key);
      return true;
    }).length;
  } catch (_error) {
    return 0;
  }
}

window.__tahoeCartography = {
  map,
  sourceLoaded: {},
  errors: [],
  countFeatures: countRenderedFeatures,
  get ready() {
    return status.classList.contains('ready');
  },
  get status() {
    return status.textContent;
  },
  get region() {
    return currentRegionId;
  },
  get terrain3D() {
    return terrain3D;
  }
};

map.on('sourcedata', event => {
  if (event.sourceId === 'region-base' && event.tile) {
    candidateBaseTileLoaded = true;
    candidateBaseFailed = false;
  }
  if (event.sourceId && event.tile) window.__tahoeCartography.sourceLoaded[event.sourceId] = true;
  updateReadyState();
});
map.on('idle', updateReadyState);
map.on('error', event => {
  const message = event.error?.message || 'Map error';
  const sourceId = event.sourceId || event.source?.id || '';
  if (sourceId === 'region-base' || message.includes(regions[currentRegionId || 'tahoe'].base)) candidateBaseFailed = true;
  window.__tahoeCartography.errors.push(message);
  if (sourceId) window.__tahoeCartography.sourceLoaded[sourceId] = false;
  status.classList.remove('ready');
  setStatus(message, {error: true});
});

map.on('load', async () => {
  try {
    await loadIcons(map);
    iconsReady = true;
    activateRegion('tahoe');
  } catch (error) {
    setStatus(`Cartography preview failed: ${error.message}`, {error: true});
    console.error(error);
  }
});
