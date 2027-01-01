const compareStyles = {
  'field-atlas': {
    ground: '#f2e8d3', forest: '#c9d4b6', water: '#a8cdd5', stream: '#4c8294',
    contour: '#987651', road: '#606467', minor: '#89847a', track: '#786855', trail: '#a03f26',
    ink: '#282f27', hydroInk: '#245769', majorHydroInk: '#174457', campInk: '#345a3a', trailInk: '#752c1d',
    halo: '#f5efdf', highlight: '#fff9e8', shadow: '#8d8a76', relief: 0.31,
    boundary: '#687765', boundaryInk: '#526452', stateBoundary: '#5e4f42', nationalParkFill: '#6f8a68',
    placeFont: 'Noto Serif Regular', networkFont: 'Open Sans Regular'
  },
  'night-signal': {
    ground: '#17252c', forest: '#243b39', water: '#193d51', stream: '#68a2c4',
    contour: '#50616a', road: '#b6c0c8', minor: '#71808a', track: '#a4a6a1', trail: '#f1b758',
    ink: '#f3f5ef', hydroInk: '#a9dcf3', campInk: '#99e1bd', trailInk: '#ffdd9c',
    halo: '#172229', highlight: '#afbdc3', shadow: '#0c141a', relief: 0.40,
    placeFont: 'Open Sans SemiBold', networkFont: 'Open Sans Regular'
  }
};

Object.assign(compareStyles, {
  'field-atlas-depth': {
    ...compareStyles['field-atlas'], highlight: '#fff9eb', shadow: '#61594c',
    accent: '#958473', relief: 0.49, indexContours: true
  },
  'night-signal-native': { ...compareStyles['night-signal'], nativeRelief: true },
  'alpine-blueprint': {
    ground: '#dce6e8', forest: '#bdcfc9', water: '#8baabf', stream: '#406880',
    contour: '#728088', road: '#414a54', minor: '#777e84', track: '#565969', trail: '#78254e',
    ink: '#222d36', hydroInk: '#284e66', campInk: '#215b49', trailInk: '#642140',
    halo: '#e8eff1', highlight: '#f6f9fa', shadow: '#657784', accent: '#83929e', relief: 0.44,
    placeFont: 'Open Sans SemiBold', networkFont: 'Open Sans Regular', indexContours: true
  },
  // Synthesis of the current dark iPhone direction and the winning A/B probes:
  // dashed hiking lines, a longer track dash, fast smooth access-road fades,
  // warm type, green overnight labels, and native pack-specific relief tones.
  'classic-optimized': {
    ground: '#20242a', forest: '#3a4a3a', water: '#274b5f', stream: '#6f9eb8',
    contour: '#b6aa8d', road: '#b8c1c7', minor: '#98a2a9', track: '#a3804f', trail: '#a3804f',
    ink: '#f5efdf', hydroInk: '#9fd0e7', campInk: '#9ed1a5', trailInk: '#e8cf9e',
    halo: '#20242a', relief: 0.45, nativeRelief: true,
    placeFont: 'Open Sans SemiBold', networkFont: 'Open Sans Regular',
    zoomfadeFast: true, matchTerrainMask: true, prototypeIcons: true,
    peakIconZoom: 8.3, peakLabelZoom: 10.25, campIconZoom: 9.2,
    labelZoomShift: {
      'transportation-labels-trails-major': 0.5,
      'transportation-labels-trails': 0.25,
      'transportation-labels-trails-ref': 0.25,
      'water-line-labels': 0.5,
      'service-labels-overnight': 0.5,
      'service-labels-facilities': 0.5,
      'place-labels': 0.25,
      'place-labels-towns': 0.25,
      'place-labels-landforms': 0.25,
      'place-labels-trailheads': 0.35,
      'place-labels-sources': 0.25,
      'water-area-labels': 0.25,
      'water-area-labels-minor': 0.25
    }
  },
  // Visual inversion prototype: light paper and darkened rough terrain. The
  // inversion is a readability treatment only; hillshade remains relative
  // shading, not an absolute-elevation encoding.
  'classic-inverted': {
    ground: '#343434', forest: '#454545', water: '#274b5f', stream: '#6f9eb8',
    contour: '#c7c7c7', road: '#b8c1c7', minor: '#98a2a9', track: '#a3804f', trail: '#a3804f',
    ink: '#f5efdf', hydroInk: '#9fd0e7', campInk: '#9ed1a5', trailInk: '#e8cf9e',
    halo: '#242424', highlight: 'rgba(178, 178, 178, 0.38)', shadow: 'rgba(0, 0, 0, 0.50)', accent: 'rgba(92, 92, 92, 0.34)', relief: 0.72,
    placeFont: 'Open Sans SemiBold', networkFont: 'Open Sans Regular',
    zoomfadeFast: true, matchTerrainMask: true, prototypeIcons: true, indexContours: true,
    peakIconZoom: 8.3, peakLabelZoom: 10.25, campIconZoom: 9.2,
    labelZoomShift: {
      'transportation-labels-trails-major': 0.5,
      'transportation-labels-trails': 0.25,
      'transportation-labels-trails-ref': 0.25,
      'water-line-labels': 0.5,
      'service-labels-overnight': 0.5,
      'service-labels-facilities': 0.5,
      'place-labels': 0.25,
      'place-labels-towns': 0.25,
      'place-labels-landforms': 0.25,
      'place-labels-trailheads': 0.35,
      'place-labels-sources': 0.25,
      'water-area-labels': 0.25,
      'water-area-labels-minor': 0.25
    }
  }
});

compareStyles['field-atlas-pro'] = {
  ...compareStyles['field-atlas-depth'],
  zoomfadeFast: true, matchTerrainMask: true, prototypeIcons: true, orientationBoundaries: true,
  peakIconZoom: 8.3, peakLabelZoom: 10.25, campIconZoom: 9.2,
  labelZoomShift: {
    'transportation-labels-trails-major': 0.75,
    'transportation-labels-trails': 0.5,
    'transportation-labels-trails-ref': 0.5,
    'water-line-labels': 0.5,
    'service-labels-overnight': 0.5,
    'service-labels-facilities': 0.5,
    'place-labels': 0.25,
    'place-labels-towns': 0.25,
    'place-labels-landforms': 0.25,
    'place-labels-trailheads': 0.5,
    'place-labels-sources': 0.35,
    'water-area-labels': 0.25,
    'water-area-labels-minor': 0.5
  }
};

// Web-first no-DEM ultralight candidate. The palette stays close to Field
// Atlas Pro so the comparison isolates the loss of hillshade rather than
// testing a new saturated color system. The extra tokens are used only by the
// orientation compensation pass: contours, hydrology, major roads, boundaries,
// and low-zoom labels have to carry the terrain meaning explicitly.
compareStyles['ultralight-no-terrain'] = {
  ...compareStyles['field-atlas-pro'],
  ground: '#f4eddb', forest: '#c3d0ae', water: '#9cc6d1', stream: '#3f7a8c',
  contour: '#8a7050', contourIndex: '#755c3f', road: '#596064', majorRoad: '#4f575c',
  minor: '#7c776d', track: '#756552', trail: '#9e4127',
  ink: '#273027', hydroInk: '#25586a', majorHydroInk: '#174f60', campInk: '#315a3a', trailInk: '#74301f',
  halo: '#f7f0df', relief: 0, noTerrain: true,
  boundary: '#687765', stateBoundary: '#554a3e', nationalParkFill: '#6f8a68', interstateRoad: '#315f78', peakLabelZoom: 9.75,
  labelZoomShift: {
    ...compareStyles['field-atlas-pro'].labelZoomShift,
    'transportation-labels-roads-major': 0.75,
    'place-labels': 0.75,
    'place-labels-towns': 0.75,
    'place-labels-peaks': 0.75,
    'place-labels-peaks-ele': 0.75,
    'water-area-labels': 0.75,
    'water-line-labels': 0.75
  }
};

// Mirrors the current iPhone native 2D cartography's pack-specific relief tones.
function nativeReliefTones(region) {
  if (region === 'yosemite') return ['rgba(241, 231, 207, 0.72)', 'rgba(27, 36, 42, 0.46)', 'rgba(0, 0, 0, 0)'];
  if (region === 'glacier') return ['#eee8da', 'rgba(40, 49, 52, 0.62)', '#827b6d'];
  return ['#f1ebdd', '#2d373b', '#827b6d'];
}

const compareThemePaint = new Map();
const compareThemeMinZooms = new Map();
const compareThemeMaxZooms = new Map();

function cloneStyleValue(value) {
  return value === undefined ? undefined : JSON.parse(JSON.stringify(value));
}

function coverageBeforeId(map) {
  return typeof map.getLayer === 'function' && map.getLayer('coverage-outside-dim') ? 'coverage-outside-dim' : undefined;
}

function serializedLayer(map, id) {
  // map.getLayer is sufficient as an existence check, but it returns the
  // renderer's internal StyleLayer object. Style JSON needed for cloning,
  // minzoom/maxzoom, and authored paint expressions must come from getStyle().
  const layer = typeof map.getStyle === 'function'
    ? map.getStyle().layers.find(candidate => candidate.id === id)
    : undefined;
  return layer || (typeof map.getLayer === 'function' ? map.getLayer(id) : undefined);
}

function moveLayerBefore(map, id, preferredBefore) {
  if (typeof map.getLayer !== 'function' || typeof map.moveLayer !== 'function' || !map.getLayer(id)) return;
  let before = preferredBefore && preferredBefore !== id && map.getLayer(preferredBefore) ? preferredBefore : coverageBeforeId(map);
  if (before === id) before = undefined;
  if (before) map.moveLayer(id, before);
  else map.moveLayer(id);
}

function addLayerBefore(map, layer, preferredBefore) {
  const before = preferredBefore && preferredBefore !== layer.id && map.getLayer(preferredBefore)
    ? preferredBefore : coverageBeforeId(map);
  if (before) map.addLayer(layer, before);
  else map.addLayer(layer);
}

function authoredMinZoom(layer, id) {
  let cache = compareThemeMinZooms;
  try {
    // app.js owns the authoritative authored-minzoom cache used by the earlier
    // label probe. Use it when the Lab iframe has initialized it; the local
    // fallback keeps this theme module independently testable.
    if (typeof compareLabelMinZooms !== 'undefined') cache = compareLabelMinZooms;
  } catch {
    // A cross-script lexical binding can be in its temporal dead zone during
    // early startup. The fallback is replaced by the real cache on later runs.
  }
  if (!cache.has(id)) cache.set(id, typeof layer.minzoom === 'number' ? layer.minzoom : 0);
  return cache.get(id);
}

function authoredMaxZoom(layer, id) {
  if (!compareThemeMaxZooms.has(id)) {
    compareThemeMaxZooms.set(id, typeof layer.maxzoom === 'number' && layer.maxzoom < 24 ? layer.maxzoom : null);
  }
  return compareThemeMaxZooms.get(id);
}

function authoredPaint(layer, id, property) {
  const key = `${id}:${property}`;
  if (!compareThemePaint.has(key)) compareThemePaint.set(key, cloneStyleValue(layer.paint?.[property]));
  return cloneStyleValue(compareThemePaint.get(key));
}

function shiftZoomExpression(expression, shift) {
  if (!Array.isArray(expression) || expression[0] !== 'interpolate') return cloneStyleValue(expression);
  const shifted = cloneStyleValue(expression);
  if (!Array.isArray(shifted[2]) || shifted[2][0] !== 'zoom') return shifted;
  for (let index = 3; index < shifted.length; index += 2) {
    if (typeof shifted[index] === 'number') shifted[index] = Math.max(0, shifted[index] - shift);
  }
  return shifted;
}

function applyFastAccessFade(map, region) {
  if (typeof map.getLayer !== 'function' || typeof map.setPaintProperty !== 'function') return;
  const ramps = [
    [`${region}-roads-minor`, ['interpolate', ['linear'], ['zoom'], 10, 0.30, 11, 0.65, 12, 0.96]],
    [`${region}-tracks`, ['interpolate', ['linear'], ['zoom'], 10, 0.38, 11, 0.72, 12, 0.96]],
    // Track casing follows the same proportional recovery curve from its 0.55
    // authored baseline. Hiking trails and their casing remain full strength.
    [`${region}-track-casing`, ['interpolate', ['linear'], ['zoom'], 10, 0.209, 11, 0.396, 12, 0.55]]
  ];
  for (const [id, opacity] of ramps) if (map.getLayer(id)) map.setPaintProperty(id, 'line-opacity', opacity);
  for (const [id, opacity] of [[`${region}-trails`, 0.96], [`${region}-trail-casing`, 0.55]]) {
    if (map.getLayer(id)) map.setPaintProperty(id, 'line-opacity', opacity);
  }
}

function applyLabelZoomShifts(map, region, shifts) {
  if (!shifts || typeof map.getLayer !== 'function' || typeof map.setLayerZoomRange !== 'function') return;
  for (const [suffix, shift] of Object.entries(shifts)) {
    const id = `${region}-${suffix}`;
    if (!map.getLayer(id)) continue;
    const layer = serializedLayer(map, id);
    if (!layer) continue;
    const minzoom = Math.max(0, authoredMinZoom(layer, id) - shift);
    const authoredMax = authoredMaxZoom(layer, id);
    // Finite maxzooms move with the same shift. In particular, the regular
    // trail-label layer and its ref-bearing successor keep their authored
    // handoff instead of overlapping for the size of the shift.
    const maxzoom = authoredMax === null ? 24 : Math.max(minzoom + 0.1, authoredMax - shift);
    map.setLayerZoomRange(id, minzoom, maxzoom);
    // Opacity ramps are zoom expressions too. Shift the authored ramp with the
    // zoom range, otherwise an "earlier" label would still be transparent until
    // its original fade-in stop. Cached authored values make repeat application
    // idempotent when another comparison setting changes.
    const opacity = authoredPaint(layer, id, 'text-opacity');
    if (opacity !== undefined && typeof map.setPaintProperty === 'function') {
      map.setPaintProperty(id, 'text-opacity', shiftZoomExpression(opacity, shift));
    }
  }
}

function literalIncludesValue(node, value) {
  if (!Array.isArray(node)) return false;
  if (node[0] === 'literal' && Array.isArray(node[1]) && node[1].includes(value)) return true;
  return node.some(part => literalIncludesValue(part, value));
}

function removeKindLiteralValue(node, kind) {
  if (!Array.isArray(node)) return;
  if (node[0] === 'in'
      && Array.isArray(node[1]) && node[1][0] === 'get' && node[1][1] === 'kind'
      && Array.isArray(node[2]) && node[2][0] === 'literal' && Array.isArray(node[2][1])) {
    node[2][1] = node[2][1].filter(item => item !== kind);
  }
  for (const part of node) removeKindLiteralValue(part, kind);
}

function filterWithoutKind(filter, kind) {
  const clone = cloneStyleValue(filter);
  removeKindLiteralValue(clone, kind);
  return clone;
}

function peakLabelOpacity(zoom) {
  return ['interpolate', ['linear'], ['zoom'], zoom, 0, zoom + 0.75, 0.95];
}

function peakLabelSpec(baseLayer, region, p) {
  const spec = cloneStyleValue(baseLayer);
  spec.id = `${region}-place-labels-peaks`;
  spec.minzoom = p.peakLabelZoom;
  delete spec.maxzoom;
  spec.filter = ['all', ['has', 'name'], ['==', ['get', 'kind'], 'peak']];
  spec.layout = {
    ...(spec.layout || {}),
    'text-field': ['get', 'name'],
    'text-font': [p.placeFont],
    'text-offset': [0, 1],
    'text-anchor': 'top',
    'text-optional': true,
    'symbol-sort-key': 14
  };
  spec.paint = {
    ...(spec.paint || {}),
    'text-color': p.ink,
    'text-halo-color': p.halo,
    'text-halo-width': 1.45,
    'text-halo-blur': 0.15,
    'text-opacity': peakLabelOpacity(p.peakLabelZoom)
  };
  return spec;
}

const WASHINGTON_ORIENTATION_PEAK_NAMES = [
  'Mount Rainier', 'Mount Baker', 'Mount Adams', 'Glacier Peak',
  'Mount Saint Helens', 'Mount Olympus'
];

function highElevationPeakFilter() {
  // Washington ultralight tiles include real elevation-aware peaks at z5/z6/z8,
  // but not prominence or volcano classifications. Dense summit clusters such
  // as Rainier otherwise make every overlapping subpeak lose the collision
  // pass. Until the tiles carry a data-driven rank, limit the low-zoom
  // orientation layer to widely separated source peaks and keep the elevation
  // floor as a second guard. This is a validation fallback, not a production
  // peak hierarchy.
  return ['all',
    ['has', 'name'],
    ['==', ['get', 'kind'], 'peak'],
    ['in', ['get', 'name'], ['literal', WASHINGTON_ORIENTATION_PEAK_NAMES]],
    ['>=', ['case', ['has', 'ele'], ['to-number', ['get', 'ele']], 0], 2400]
  ];
}

function majorPeakLabelSpec(baseLayer, region, p) {
  const spec = cloneStyleValue(baseLayer);
  spec.id = `${region}-place-labels-peaks-major`;
  spec.minzoom = 5;
  spec.maxzoom = p.peakLabelZoom;
  spec.filter = highElevationPeakFilter();
  spec.layout = {
    ...(spec.layout || {}),
    'text-field': ['get', 'name'],
    'text-font': [p.placeFont],
    'text-size': zoomInterpolation([5, 10.5, 8, 11.5, 12, 12.8]),
    'text-offset': [0, 1],
    'text-anchor': 'top',
    'text-padding': 4,
    'text-optional': true,
    'symbol-sort-key': 6
  };
  spec.paint = {
    ...(spec.paint || {}),
    'text-color': p.ink,
    'text-halo-color': p.halo,
    'text-halo-width': 1.7,
    'text-halo-blur': 0.12,
    'text-opacity': zoomInterpolation([5, 0.45, 5.4, 0.95])
  };
  return spec;
}

function updateLayerSpec(map, id, spec) {
  if (spec.filter && typeof map.setFilter === 'function') map.setFilter(id, spec.filter);
  if (typeof spec.minzoom === 'number' && typeof map.setLayerZoomRange === 'function') {
    map.setLayerZoomRange(id, spec.minzoom, typeof spec.maxzoom === 'number' ? spec.maxzoom : 24);
  }
  if (spec.layout && typeof map.setLayoutProperty === 'function') {
    for (const [key, value] of Object.entries(spec.layout)) map.setLayoutProperty(id, key, value);
  }
  if (spec.paint && typeof map.setPaintProperty === 'function') {
    for (const [key, value] of Object.entries(spec.paint)) map.setPaintProperty(id, key, value);
  }
}

function upsertLayer(map, spec, beforeId) {
  if (map.getLayer(spec.id)) updateLayerSpec(map, spec.id, spec);
  else addLayerBefore(map, spec, beforeId);
  moveLayerBefore(map, spec.id, beforeId);
}

function configurePeakLabels(map, region, p) {
  const genericId = `${region}-place-labels`;
  const tahoePeakId = `${region}-place-labels-peaks`;
  if (map.getLayer(genericId)) {
    const generic = serializedLayer(map, genericId);
    if (!generic?.filter || typeof map.setFilter !== 'function') return null;
    if (literalIncludesValue(generic.filter, 'peak')) map.setFilter(genericId, filterWithoutKind(generic.filter, 'peak'));
    const spec = peakLabelSpec(generic, region, p);
    upsertLayer(map, spec, coverageBeforeId(map));
    if (region.startsWith('washington-ultralight')) {
      upsertLayer(map, majorPeakLabelSpec(generic, region, p), spec.id);
    }
    return spec.id;
  }
  if (!map.getLayer(tahoePeakId)) return null;
  const peakLayer = serializedLayer(map, tahoePeakId);
  const maxzoom = typeof peakLayer?.maxzoom === 'number' ? peakLayer.maxzoom : 24;
  if (typeof map.setLayerZoomRange === 'function') map.setLayerZoomRange(tahoePeakId, p.peakLabelZoom, maxzoom);
  if (typeof map.setPaintProperty === 'function') {
    map.setPaintProperty(tahoePeakId, 'text-opacity', peakLabelOpacity(p.peakLabelZoom));
    map.setPaintProperty(tahoePeakId, 'text-color', p.ink);
    map.setPaintProperty(tahoePeakId, 'text-halo-color', p.halo);
    map.setPaintProperty(tahoePeakId, 'text-halo-width', 1.45);
    map.setPaintProperty(tahoePeakId, 'text-halo-blur', 0.15);
  }
  if (typeof map.setLayoutProperty === 'function') {
    map.setLayoutProperty(tahoePeakId, 'text-font', [p.placeFont]);
    map.setLayoutProperty(tahoePeakId, 'text-offset', [0, 1]);
  }
  moveLayerBefore(map, tahoePeakId, coverageBeforeId(map));
  return tahoePeakId;
}

function createPrototypeIcon(kind, color, stroke, cutout) {
  if (typeof document === 'undefined' || typeof document.createElement !== 'function') return null;
  const size = 24;
  const pixelRatio = 2;
  const canvas = document.createElement('canvas');
  if (!canvas || typeof canvas.getContext !== 'function') return null;
  canvas.width = size * pixelRatio;
  canvas.height = size * pixelRatio;
  const context = canvas.getContext('2d');
  if (!context) return null;
  context.scale(pixelRatio, pixelRatio);
  context.lineJoin = 'round';
  context.lineCap = 'round';
  context.lineWidth = 2.2;
  context.strokeStyle = stroke;
  context.fillStyle = color;
  if (kind === 'peak') {
    // Two-lobed triangular summit silhouette: simple enough to remain crisp at
    // overview zooms, but clearly different from a waypoint or facility dot.
    context.beginPath();
    context.moveTo(3, 19.2);
    context.lineTo(9.6, 6.1);
    context.lineTo(12.2, 10.1);
    context.lineTo(14.8, 6.9);
    context.lineTo(21, 19.2);
    context.closePath();
    context.fill();
    context.stroke();
  } else {
    // A-frame tent with a cut-out door. The tent is drawn as pixels in memory;
    // no font glyph, sprite sheet, CDN, or pack asset is involved.
    context.beginPath();
    context.moveTo(3, 19.2);
    context.lineTo(12, 5.4);
    context.lineTo(21, 19.2);
    context.closePath();
    context.fill();
    context.stroke();
    context.fillStyle = cutout;
    context.beginPath();
    context.moveTo(9.6, 19.2);
    context.lineTo(12, 12.1);
    context.lineTo(14.4, 19.2);
    context.closePath();
    context.fill();
  }
  return {image: context.getImageData(0, 0, canvas.width, canvas.height), pixelRatio};
}

function ensurePrototypeImages(map, p, theme) {
  if (typeof map.hasImage !== 'function' || typeof map.addImage !== 'function') return null;
  const safeTheme = theme.replace(/[^a-z0-9-]/g, '');
  const names = {
    peak: `terrain-lab-${safeTheme}-peak`,
    camp: `terrain-lab-${safeTheme}-camp`
  };
  const specs = [
    ['peak', names.peak, p.ink],
    ['camp', names.camp, p.campInk]
  ];
  for (const [kind, name, color] of specs) {
    if (map.hasImage(name)) continue;
    const generated = createPrototypeIcon(kind, color, p.halo, p.halo);
    if (!generated) return null;
    map.addImage(name, generated.image, {pixelRatio: generated.pixelRatio});
  }
  return names;
}

function peakIconSpec(region, sourceId, image, zoom) {
  return {
    id: `${region}-peak-icons`,
    type: 'symbol',
    source: sourceId,
    'source-layer': 'place',
    minzoom: zoom,
    filter: ['all', ['has', 'name'], ['==', ['get', 'kind'], 'peak']],
    layout: {
      'icon-image': image,
      'icon-size': ['interpolate', ['linear'], ['zoom'], 8, 0.50, 12, 0.68, 15, 0.78],
      'icon-padding': 1.5,
      'icon-allow-overlap': true,
      'symbol-sort-key': 14
    },
    paint: {
      'icon-opacity': ['interpolate', ['linear'], ['zoom'], zoom, 0, zoom + 0.55, 0.95]
    }
  };
}

function campIconSpec(region, sourceId, image, zoom) {
  return {
    id: `${region}-camp-icons`,
    type: 'symbol',
    source: sourceId,
    'source-layer': 'place',
    minzoom: zoom,
    filter: ['all', ['has', 'name'], ['any',
      ['in', ['get', 'poi_class'], ['literal', ['campsite']]],
      ['in', ['get', 'tourism'], ['literal', ['camp_site', 'camp_pitch']]]
    ]],
    layout: {
      'icon-image': image,
      'icon-size': ['interpolate', ['linear'], ['zoom'], 9, 0.48, 12, 0.64, 15, 0.74],
      'icon-padding': 2,
      'icon-allow-overlap': true,
      'symbol-sort-key': 13
    },
    paint: {
      'icon-opacity': ['interpolate', ['linear'], ['zoom'], zoom, 0, zoom + 0.65, 0.95]
    }
  };
}

function applyPrototypeSymbols(map, region, theme, p) {
  if (typeof map.getLayer !== 'function') return;
  const sourceId = `${region}-base`;
  if (typeof map.getSource === 'function' && !map.getSource(sourceId)) return;
  const peakLabelId = configurePeakLabels(map, region, p);
  const images = ensurePrototypeImages(map, p, theme);
  if (!images) return;
  upsertLayer(map, peakIconSpec(region, sourceId, images.peak, p.peakIconZoom), peakLabelId || coverageBeforeId(map));
  upsertLayer(map, campIconSpec(region, sourceId, images.camp, p.campIconZoom), `${region}-service-labels-overnight`);
}

function zoomInterpolation(stops) {
  return ['interpolate', ['linear'], ['zoom'], ...stops];
}

function setLayerMinZoom(map, id, minzoom) {
  if (!map.getLayer(id) || typeof map.setLayerZoomRange !== 'function') return;
  const layer = serializedLayer(map, id);
  const maxzoom = typeof layer?.maxzoom === 'number' && layer.maxzoom < 24 ? layer.maxzoom : 24;
  map.setLayerZoomRange(id, minzoom, maxzoom);
}

function isInterstateFeature() {
  return ['==', ['get', 'interstate'], '1'];
}

function interstateWidth(width, emphasizedWidth) {
  return ['case', isInterstateFeature(), emphasizedWidth, width];
}

function majorRoadWidth(stops) {
  const expression = ['interpolate', ['linear'], ['zoom']];
  for (const [zoom, motorway, trunk, primary, fallback] of stops) {
    // Interstate emphasis matters most in the statewide handoff and tapers as
    // ordinary road geometry becomes large enough to carry itself. Older tiles
    // without the optional interstate property evaluate through the base arm.
    const scale = zoom <= 5 ? 1.35 : zoom <= 8 ? 1.25 : zoom <= 12 ? 1.15 : 1.08;
    const emphasize = width => Math.round(width * scale * 100) / 100;
    expression.push(zoom, ['match', ['get', 'highway'],
      'motorway', interstateWidth(motorway, emphasize(motorway)),
      'trunk', interstateWidth(trunk, emphasize(trunk)),
      'primary', interstateWidth(primary, emphasize(primary)),
      interstateWidth(fallback, emphasize(fallback))]);
  }
  return expression;
}

function orientationMajorRoadSpecs(region, sourceId, p) {
  const roadFilter = ['all',
    ['==', ['geometry-type'], 'LineString'],
    ['in', ['get', 'highway'], ['literal', ['motorway', 'trunk', 'primary']]]
  ];
  const labelFilter = ['all', ...roadFilter.slice(1), ['any', ['has', 'ref'], ['has', 'name']]];
  return [
    {
      id: `${region}-orientation-major-road-casing`,
      type: 'line', source: sourceId, 'source-layer': 'transportation', minzoom: 5,
      filter: roadFilter,
      layout: {'line-cap': 'round', 'line-join': 'round'},
      paint: {
        'line-color': p.halo,
        'line-width': majorRoadWidth([
          [5, 2.10, 1.80, 1.35, 1.25],
          [8, 2.75, 2.35, 1.75, 1.55],
          [12, 3.75, 3.25, 2.45, 2.15],
          [15, 5.00, 4.40, 3.30, 2.90]
        ]),
        'line-opacity': zoomInterpolation([5, 0.24, 7, 0.48, 10, 0.68, 13, 0.78])
      }
    },
    {
      id: `${region}-orientation-major-roads`,
      type: 'line', source: sourceId, 'source-layer': 'transportation', minzoom: 5,
      filter: roadFilter,
      layout: {'line-cap': 'round', 'line-join': 'round'},
      paint: {
        'line-color': ['case', isInterstateFeature(), p.interstateRoad ?? p.majorRoad, p.majorRoad],
        'line-width': majorRoadWidth([
          [5, 1.15, 0.95, 0.60, 0.55],
          [8, 1.65, 1.35, 0.90, 0.80],
          [12, 2.45, 2.05, 1.45, 1.25],
          [15, 3.45, 2.95, 2.10, 1.85]
        ]),
        'line-opacity': zoomInterpolation([5, 0.38, 7, 0.66, 10, 0.88, 13, 0.96])
      }
    },
    {
      // z5.4-z9.75 is the orientation handoff: refs carry the state-scale view,
      // then the inherited named-road label layer takes over at its shifted
      // z9.75 minimum instead of drawing duplicate labels.
      id: `${region}-orientation-major-road-labels`,
      type: 'symbol', source: sourceId, 'source-layer': 'transportation', minzoom: 5.4, maxzoom: 9.75,
      filter: labelFilter,
      layout: {
        'symbol-placement': 'line',
        'text-field': ['case', ['has', 'ref'], ['get', 'ref'], ['get', 'name']],
        'text-font': [p.networkFont],
        'text-size': zoomInterpolation([5, 8.2, 8, 9.2, 9.75, 10]),
        'symbol-spacing': 520,
        'text-keep-upright': true,
        'text-max-angle': 28,
        'text-padding': 3,
        'symbol-sort-key': ['case', isInterstateFeature(), 3, 7],
        'text-optional': true
      },
      paint: {
        'text-color': ['case', isInterstateFeature(), p.interstateRoad ?? p.majorRoad, p.majorRoad],
        'text-halo-color': p.halo,
        'text-halo-width': 1.35,
        'text-halo-blur': 0.15,
        'text-opacity': zoomInterpolation([5.4, 0, 6.5, 0.5, 9, 0.78, 9.75, 0.85])
      }
    }
  ];
}

function boundaryKind() {
  return ['coalesce', ['get', 'kind'], ['get', 'boundary'], ''];
}

function isNationalParkBoundary() {
  // OSM sometimes tags the same large NPS unit as either boundary=national_park
  // or boundary=protected_area + protect_class=2. protect_class=2 alone is not
  // sufficient in Washington because many state parks also carry that IUCN tag;
  // the name must independently identify the feature as a National Park.
  return ['any',
    ['==', boundaryKind(), 'national_park'],
    ['all',
      ['==', ['coalesce', ['get', 'protect_class'], ''], '2'],
      ['in', 'National Park', ['coalesce', ['get', 'name'], '']]
    ],
    ['==', ['coalesce', ['get', 'agency'], ''], 'National Park']
  ];
}

function isLegacyProtectedAgency() {
  return ['in', ['coalesce', ['get', 'agency'], ''],
    ['literal', ['National Park', 'National Forest', 'State Park', 'BLM']]];
}

function boundaryLineColor(fallback) {
  // Prefer the OSM protected-area schema emitted by the ultralight pipeline.
  // The agency match remains only for older standard-pack PAD-US/USFS/NPS
  // boundary layers; neither arm is a state-outline schema.
  return ['case',
    isNationalParkBoundary(), '#c47769',
    ['==', boundaryKind(), 'protected_area'], '#698c76',
    ['match', ['coalesce', ['get', 'agency'], ''],
      'National Park', '#c47769',
      'National Forest', '#698c76',
      'State Park', '#d39b58',
      'BLM', '#9c83ba',
      fallback]
  ];
}

function boundaryLineWidth() {
  const width = (nationalPark, protectedArea) => [
    'case', isNationalParkBoundary(), nationalPark, protectedArea
  ];
  return zoomInterpolation([
    4.5, width(0.85, 0.45),
    7, width(1.40, 0.80),
    10, width(2.00, 1.20),
    13, width(2.60, 1.65)
  ]);
}

function protectedBoundaryFilter() {
  // The supplemental Washington layer is only for OSM protected-land
  // polygons (plus legacy agency-protected layers elsewhere). In particular,
  // an administrative/state polygon must never be promoted into this visual
  // role merely because a source layer named "boundary" exists.
  return ['any',
    isNationalParkBoundary(),
    ['==', boundaryKind(), 'protected_area'],
    isLegacyProtectedAgency()
  ];
}

function orientationBoundarySpec(region, sourceId, p) {
  return {
    id: `${region}-orientation-boundaries`,
    type: 'line', source: sourceId, 'source-layer': 'boundary', minzoom: 4.5,
    filter: protectedBoundaryFilter(),
    layout: {'line-join': 'round'},
    paint: {
      'line-color': boundaryLineColor(p.boundary),
      'line-width': boundaryLineWidth(),
      'line-opacity': zoomInterpolation([4.5, 0, 5, 0.25, 5.5, 0.45, 8, 0.7, 12, 0.9]),
      'line-dasharray': [3, 2]
    }
  };
}

function orientationNationalParkFillSpec(region, sourceId, p) {
  return {
    id: `${region}-orientation-national-park-fill`,
    type: 'fill', source: sourceId, 'source-layer': 'boundary', minzoom: 4.5,
    filter: ['all',
      ['==', ['geometry-type'], 'Polygon'],
      isNationalParkBoundary()
    ],
    paint: {
      'fill-color': p.nationalParkFill ?? p.boundary,
      'fill-opacity': zoomInterpolation([4.5, 0, 5, 0.045, 8, 0.075, 12, 0.11])
    }
  };
}

function stateBoundaryEdgeSpecs(region, sourceId, p) {
  const filter = ['all',
    ['==', ['geometry-type'], 'LineString'],
    ['==', boundaryKind(), 'state_boundary']
  ];
  return [
    {
      id: `${region}-state-edge-casing`,
      type: 'line', source: sourceId, 'source-layer': 'boundary', minzoom: 4.5,
      filter,
      layout: {'line-cap': 'round', 'line-join': 'round'},
      paint: {
        'line-color': p.halo,
        'line-width': zoomInterpolation([4.5, 2.0, 7, 3.1, 10, 4.0, 13, 4.8]),
        'line-opacity': zoomInterpolation([4.5, 0.25, 5, 0.55, 8, 0.72, 12, 0.82])
      }
    },
    {
      id: `${region}-state-edge`,
      type: 'line', source: sourceId, 'source-layer': 'boundary', minzoom: 4.5,
      filter,
      layout: {'line-cap': 'round', 'line-join': 'round'},
      paint: {
        'line-color': p.stateBoundary ?? p.ink,
        'line-width': zoomInterpolation([4.5, 1.05, 7, 1.65, 10, 2.25, 13, 2.8]),
        'line-opacity': zoomInterpolation([4.5, 0.55, 5, 0.82, 8, 0.92, 12, 0.96])
      }
    }
  ];
}

function orientationBoundaryLabelSpec(region, sourceId, p) {
  return {
    id: `${region}-orientation-boundary-labels`,
    type: 'symbol', source: sourceId, 'source-layer': 'boundary', minzoom: 5.4,
    // Point placement on polygon features is MapLibre's polygon-centroid label
    // path. The filter remains limited to protected lands; it cannot become a
    // Washington/state outline label because administrative polygons are excluded.
    filter: ['all',
      ['has', 'name'],
      ['==', ['geometry-type'], 'Polygon'],
      protectedBoundaryFilter()
    ],
    layout: {
      'symbol-placement': 'point',
      'text-field': ['get', 'name'],
      'text-font': [p.placeFont],
      'text-size': zoomInterpolation([5.4, 9, 8, 10.5, 12, 12.2]),
      'text-padding': 5,
      'text-max-width': 10,
      'text-letter-spacing': 0.06,
      'symbol-sort-key': 12,
      'text-optional': true
    },
    paint: {
      'text-color': p.boundaryInk ?? p.ink,
      'text-halo-color': p.halo,
      'text-halo-width': 1.35,
      'text-halo-blur': 0.15,
      'text-opacity': zoomInterpolation([5.4, 0, 6.2, 0.55, 8, 0.78, 12, 0.9])
    }
  };
}

function vectorLayerAvailable(map, sourceId, sourceLayer, defaultWhenUnknown = true) {
  if (typeof map.getSource !== 'function') return false;
  const source = map.getSource(sourceId);
  if (!source) return false;
  // MapLibre exposes vectorLayerIds after TileJSON/PMTiles metadata is loaded.
  // Transportation/landcover are schema expectations, so unknown metadata keeps
  // the previous data-independent behavior there. Boundary is optional and more
  // sensitive: when metadata is unknown, do not add a speculative boundary layer.
  if (!Array.isArray(source.vectorLayerIds)) return defaultWhenUnknown;
  return source.vectorLayerIds.includes(sourceLayer);
}

function vectorLayerMetadataKnown(map, sourceId) {
  if (typeof map.getSource !== 'function') return false;
  return Array.isArray(map.getSource(sourceId)?.vectorLayerIds);
}

const pendingBoundaryMetadataRetries = new WeakMap();
const activeBoundaryOrientationThemes = new WeakMap();

function boundaryOrientationKey(region, sourceId) {
  return `${region}:${sourceId}`;
}

function activateBoundaryOrientationTheme(map, region, sourceId, p) {
  let active = activeBoundaryOrientationThemes.get(map);
  if (!active) {
    active = new Map();
    activeBoundaryOrientationThemes.set(map, active);
  }
  active.set(boundaryOrientationKey(region, sourceId), p);
}

function clearBoundaryOrientationTheme(map, region, sourceId) {
  activeBoundaryOrientationThemes.get(map)?.delete(boundaryOrientationKey(region, sourceId));
}

function boundaryOrientationThemeActive(map, region, sourceId, p) {
  return activeBoundaryOrientationThemes.get(map)?.get(boundaryOrientationKey(region, sourceId)) === p;
}

// PMTiles TileJSON arrives asynchronously after addSource. The first theme pass
// therefore cannot know whether an optional boundary layer exists. Keep exactly
// one lightweight metadata waiter per map/source and decide again when the
// source reports metadata instead of either guessing or permanently missing it.
function retryBoundaryWhenMetadataLoads(map, region, sourceId, p) {
  if (typeof map.on !== 'function' || typeof map.off !== 'function') return;
  let pending = pendingBoundaryMetadataRetries.get(map);
  if (!pending) {
    pending = new Map();
    pendingBoundaryMetadataRetries.set(map, pending);
  }
  const key = boundaryOrientationKey(region, sourceId);
  if (pending.has(key)) return;
  const source = typeof map.getSource === 'function' ? map.getSource(sourceId) : undefined;
  const events = ['sourcedata', 'data'];
  const cancel = () => {
    for (const type of events) map.off(type, retry);
    pending.delete(key);
  };
  const stale = () => !boundaryOrientationThemeActive(map, region, sourceId, p)
    || (source && map.getSource(sourceId) !== source);
  const retry = event => {
    if (!pending.has(key)) return;
    if (event?.sourceId !== undefined && event.sourceId !== sourceId) return;
    // A same-region style swap reloads all prefixed layers. If that happened
    // before metadata arrived, this stale waiter must not recreate supplemental
    // orientation layers under another theme.
    if (stale()) {
      cancel();
      return;
    }
    if (!vectorLayerMetadataKnown(map, sourceId)) return;
    cancel();
    applyOrientationBoundaries(map, region, p);
  };
  pending.set(key, retry);
  for (const type of events) map.on(type, retry);
}

function vegetationSpec(region, sourceId, p) {
  return {
    id: `${region}-landcover-fill`,
    type: 'fill', source: sourceId, 'source-layer': 'landcover',
    filter: ['any',
      ['in', ['get', 'natural'], ['literal', ['wood', 'forest', 'glacier', 'bare_rock', 'wetland', 'scree', 'talus']]],
      ['in', ['get', 'landuse'], ['literal', ['forest']]]
    ],
    paint: {
      // Keep the existing muted earth palette, but do not flatten every retained
      // ultralight landcover class into forest green. These are material cues,
      // not a saturation or elevation tint.
      'fill-color': ['match', ['coalesce', ['get', 'natural'], ['get', 'landuse'], ''],
        'glacier', '#d8e3e3',
        'bare_rock', '#cec5b4',
        'scree', '#cbc2b1',
        'talus', '#c8bdae',
        'wetland', '#b8c7b2',
        'wood', p.forest,
        'forest', p.forest,
        p.forest],
      'fill-opacity': zoomInterpolation([5, 0.12, 8, 0.20, 11, 0.27, 14, 0.32])
    }
  };
}

function applyUltralightContours(map, region, p) {
  const minor = `${region}-contours-minor`;
  const index = `${region}-contours-index`;
  if (map.getLayer(minor)) {
    map.setPaintProperty(minor, 'line-color', p.contour);
    map.setPaintProperty(minor, 'line-width', zoomInterpolation([11, 0.25, 13, 0.5, 15, 0.72]));
    map.setPaintProperty(minor, 'line-opacity', zoomInterpolation([11, 0, 12, 0.22, 13, 0.36, 15, 0.5]));
  }
  if (map.getLayer(index)) {
    map.setPaintProperty(index, 'line-color', p.contourIndex);
    map.setPaintProperty(index, 'line-width', zoomInterpolation([6, 0.45, 8, 0.68, 10, 0.98, 12, 1.32, 15, 1.82]));
    map.setPaintProperty(index, 'line-opacity', zoomInterpolation([6, 0, 7, 0.16, 9, 0.36, 11, 0.6, 13, 0.75, 15, 0.82]));
  }
  for (const suffix of ['contour-labels', 'contour-labels-index']) {
    const id = `${region}-${suffix}`;
    if (!map.getLayer(id)) continue;
    setLayerMinZoom(map, id, 9.5);
    map.setPaintProperty(id, 'text-color', p.contourIndex);
    map.setPaintProperty(id, 'text-halo-color', p.halo);
    map.setPaintProperty(id, 'text-halo-width', 1.35);
    map.setPaintProperty(id, 'text-opacity', zoomInterpolation([9.5, 0, 10.5, 0.55, 12, 0.75, 14, 0.88]));
    map.setLayoutProperty(id, 'text-size', zoomInterpolation([9, 8.5, 12, 9.5, 15, 10.5]));
    moveLayerBefore(map, id, coverageBeforeId(map));
  }
}

function applyUltralightWaterVegetation(map, region, p) {
  const sourceId = `${region}-base`;
  if (vectorLayerAvailable(map, sourceId, 'landcover')) {
    upsertLayer(map, vegetationSpec(region, sourceId, p), `${region}-water-fill`);
  }
  const waterFill = `${region}-water-fill`;
  if (map.getLayer(waterFill)) {
    map.setPaintProperty(waterFill, 'fill-color', p.water);
    map.setPaintProperty(waterFill, 'fill-opacity', zoomInterpolation([5, 0.42, 8, 0.58, 11, 0.7]));
  }
  const waterLineSpecs = [
    ['water-line-river', 6.5,
      zoomInterpolation([6, 0.7, 9, 1.55, 12, 2.25, 15, 3.1]),
      zoomInterpolation([6, 0, 7, 0.48, 9, 0.74, 12, 0.9])],
    ['water-line-stream', 10.5,
      zoomInterpolation([10, 0.45, 13, 1.05, 15, 1.65]),
      zoomInterpolation([10.5, 0, 12, 0.5, 14, 0.68])],
    ['water-line-intermittent', 12,
      zoomInterpolation([12, 0.5, 15, 1.35]),
      zoomInterpolation([12, 0, 13.5, 0.42, 15, 0.52])]
  ];
  for (const [suffix, minzoom, width, opacity] of waterLineSpecs) {
    const id = `${region}-${suffix}`;
    if (!map.getLayer(id)) continue;
    setLayerMinZoom(map, id, minzoom);
    map.setPaintProperty(id, 'line-color', p.stream);
    map.setPaintProperty(id, 'line-width', width);
    map.setPaintProperty(id, 'line-opacity', opacity);
  }
  const waterArea = `${region}-water-area-labels`;
  if (map.getLayer(waterArea)) {
    map.setLayoutProperty(waterArea, 'text-size', zoomInterpolation([5, 10, 9, 12, 14, 15.2]));
    map.setPaintProperty(waterArea, 'text-opacity', zoomInterpolation([5, 0, 6, 0.58, 9, 0.9, 12, 1]));
  }
  const waterLines = `${region}-water-line-labels`;
  if (map.getLayer(waterLines)) {
    map.setLayoutProperty(waterLines, 'text-size', zoomInterpolation([8, 8.5, 12, 10, 15, 12]));
    map.setPaintProperty(waterLines, 'text-opacity', zoomInterpolation([8, 0, 9.5, 0.65, 12, 0.9]));
  }
  for (const suffix of ['place-labels', 'place-labels-towns']) {
    const id = `${region}-${suffix}`;
    if (map.getLayer(id)) {
      map.setLayoutProperty(id, 'text-size', zoomInterpolation([5, 10, 8, 11.5, 12, 13, 15, 14.5]));
    }
  }
  for (const suffix of ['place-labels-peaks', 'place-labels-peaks-ele']) {
    const id = `${region}-${suffix}`;
    if (map.getLayer(id)) {
      map.setLayoutProperty(id, 'text-size', zoomInterpolation([9, 10, 12, 12, 15, 13.5]));
    }
  }
}

function applyWashingtonOrientationLabels(map, region, p) {
  // The staged water polygons already have an area-based tile minzoom. Older
  // exports may also carry label_rank; use it before falling back to the
  // source's water classes, and never introduce a name or anchor of our own.
  const water = `${region}-water-area-labels`;
  if (map.getLayer(water)) {
    const rank = ['to-number', ['get', 'label_rank'], 999999];
    const majorClass = ['any',
      ['==', ['get', 'natural'], 'strait'],
      ['in', ['get', 'water'], ['literal', ['sea', 'ocean', 'strait', 'sound', 'river', 'lake']]]
    ];
    const hasRank = ['has', 'label_rank'];
    const major = ['case', hasRank, ['<', rank, 1000], majorClass];
    const tier = (prominent, regular) => ['case', major, prominent, regular];
    map.setLayoutProperty(water, 'symbol-sort-key', ['case', hasRank, rank, ['case', majorClass, 100000, 999999]]);
    map.setLayoutProperty(water, 'text-size',
      zoomInterpolation([5, tier(12, 10), 9, tier(13.5, 12), 14, tier(15.5, 15.2)]));
    map.setPaintProperty(water, 'text-color', tier(p.majorHydroInk ?? p.hydroInk, p.hydroInk));
    map.setPaintProperty(water, 'text-halo-width', tier(1.75, 1.25));
    map.setPaintProperty(water, 'text-opacity', zoomInterpolation([
      5, tier(0.66, 0), 5.4, tier(0.85, 0.16), 6, tier(0.92, 0.5), 9, tier(1, 0.9), 12, 1
    ]));
    moveLayerBefore(map, water, coverageBeforeId(map));
  }

  const places = serializedLayer(map, `${region}-place-labels`);
  if (!places?.filter || typeof map.setFilter !== 'function') return;
  const cities = `${region}-place-labels-cities`;
  const city = ['all', ['==', ['get', 'kind'], 'place'], ['==', ['get', 'place'], 'city']];
  // Split cities out once; keep the authored settlement/landform layer's
  // existing zoom and opacity for towns, villages, hamlets, and other names.
  if (!map.getLayer(cities)) map.setFilter(places.id, ['all', places.filter, ['!', city]]);
  upsertLayer(map, {
    id: cities, type: 'symbol', source: places.source, 'source-layer': places['source-layer'], minzoom: 5,
    filter: ['all', ['has', 'name'], city],
    layout: {
      ...places.layout,
      'text-font': ['Open Sans SemiBold'],
      'text-size': zoomInterpolation([5, 12, 8, 13.2, 12, 14, 15, 15]),
      'text-padding': 4,
      'symbol-sort-key': ['to-number', ['get', 'label_rank'], 999999]
    },
    paint: {
      'text-color': p.ink, 'text-halo-color': p.halo, 'text-halo-width': 1.7, 'text-halo-blur': 0.15,
      'text-opacity': zoomInterpolation([5, 0.8, 5.4, 0.98, 8, 1])
    }
  }, coverageBeforeId(map));
}

function applyUltralightNetwork(map, region, p) {
  const roads = `${region}-roads`;
  if (map.getLayer(roads)) {
    // Primary roads move to the orientation casing/core pair so they are not
    // painted twice. The inherited local layer keeps secondary/tertiary access
    // context, while motorway/trunk/primary carry the low-zoom hierarchy.
    if (typeof map.setFilter === 'function') {
      map.setFilter(roads, ['in', ['get', 'highway'], ['literal', ['secondary', 'tertiary']]]);
    }
    map.setPaintProperty(roads, 'line-color', p.road);
    map.setPaintProperty(roads, 'line-width', [
      'interpolate', ['linear'], ['zoom'],
      5, ['match', ['get', 'highway'], 'secondary', 0.45, 'tertiary', 0.2, 0.35],
      9, ['match', ['get', 'highway'], 'secondary', 0.85, 'tertiary', 0.55, 0.7],
      12, ['match', ['get', 'highway'], 'secondary', 1.5, 'tertiary', 1.15, 1.3],
      15, ['match', ['get', 'highway'], 'secondary', 2.45, 'tertiary', 2.0, 2.2]
    ]);
    map.setPaintProperty(roads, 'line-opacity', zoomInterpolation([5, 0.1, 7, 0.3, 9, 0.75, 12, 0.96]));
  }
  const minor = `${region}-roads-minor`;
  if (map.getLayer(minor)) {
    map.setPaintProperty(minor, 'line-color', p.minor);
    map.setPaintProperty(minor, 'line-width', zoomInterpolation([9, 0.55, 12, 1.2, 15, 2.2]));
    map.setPaintProperty(minor, 'line-opacity', zoomInterpolation([9, 0.04, 11, 0.3, 13, 0.72, 15, 0.9]));
  }
  const networkWidths = [
    ['trails', zoomInterpolation([8, 1, 11, 1.5, 13, 2.2, 15, 3.1]), zoomInterpolation([8, 0.45, 10, 0.8, 12, 0.96]), [1.35, 1.25]],
    ['tracks', zoomInterpolation([8, 0.85, 11, 1.2, 13, 1.7, 15, 2.5]), zoomInterpolation([9, 0.25, 11, 0.55, 13, 0.9]), [3, 1.6]]
  ];
  for (const [suffix, width, opacity, dash] of networkWidths) {
    const id = `${region}-${suffix}`;
    if (!map.getLayer(id)) continue;
    map.setPaintProperty(id, 'line-color', suffix === 'trails' ? p.trail : p.track);
    map.setPaintProperty(id, 'line-width', width);
    map.setPaintProperty(id, 'line-opacity', opacity);
    map.setPaintProperty(id, 'line-dasharray', dash);
  }
  for (const [suffix, opacity] of [['trail-casing', 0.62], ['track-casing', 0.48]]) {
    const id = `${region}-${suffix}`;
    if (!map.getLayer(id)) continue;
    map.setPaintProperty(id, 'line-color', p.halo);
    map.setPaintProperty(id, 'line-opacity', opacity);
  }

  const sourceId = `${region}-base`;
  if (!vectorLayerAvailable(map, sourceId, 'transportation')) return;
  const networkBefore = map.getLayer(`${region}-trail-casing`) ? `${region}-trail-casing` : roads;
  const [casing, core, labels] = orientationMajorRoadSpecs(region, sourceId, p);
  upsertLayer(map, casing, networkBefore);
  upsertLayer(map, core, networkBefore);
  upsertLayer(map, labels, coverageBeforeId(map));
}

function applyOrientationBoundaries(map, region, p) {
  const fill = `${region}-boundary-fill`;
  const line = `${region}-boundary-line`;
  if (map.getLayer(fill)) {
    map.setPaintProperty(fill, 'fill-opacity', zoomInterpolation([5, 0.04, 8, 0.07, 12, 0.1]));
    moveLayerBefore(map, fill, `${region}-water-fill`);
  }
  const width = boundaryLineWidth();
  const opacity = zoomInterpolation([4.5, 0, 5, 0.25, 5.5, 0.45, 8, 0.7, 12, 0.9]);
  const sourceId = `${region}-base`;
  let boundaryVectorAvailable = false;
  let supplementalBoundaryVectorAvailable = false;
  if (map.getLayer(line)) {
    // Standard packs with authored PAD-US boundary layers already prove that
    // their boundary schema exists. Strengthen those layers in place rather
    // than duplicating them with the supplemental OSM-oriented layer.
    map.setPaintProperty(line, 'line-color', boundaryLineColor(p.boundary));
    map.setPaintProperty(line, 'line-width', width);
    map.setPaintProperty(line, 'line-opacity', opacity);
    map.setPaintProperty(line, 'line-dasharray', [3, 2]);
    moveLayerBefore(map, line, `${region}-roads`);
    boundaryVectorAvailable = true;
  } else {
    if (!vectorLayerMetadataKnown(map, sourceId)) {
      retryBoundaryWhenMetadataLoads(map, region, sourceId, p);
      return;
    }
    if (!vectorLayerAvailable(map, sourceId, 'boundary', false)) return;
    upsertLayer(map, orientationBoundarySpec(region, sourceId, p), `${region}-roads`);
    boundaryVectorAvailable = true;
    supplementalBoundaryVectorAvailable = true;
  }
  if (boundaryVectorAvailable) {
    // The state edge is a distinct authoritative administrative feature, not a
    // protected-area substitute. National-park fills stay underneath hydrology;
    // the Census edge and its casing sit above the road network but below text.
    if (supplementalBoundaryVectorAvailable) {
      upsertLayer(map, orientationNationalParkFillSpec(region, sourceId, p), `${region}-water-fill`);
      const [edgeCasing, edge] = stateBoundaryEdgeSpecs(region, sourceId, p);
      upsertLayer(map, edgeCasing, coverageBeforeId(map));
      upsertLayer(map, edge, coverageBeforeId(map));
    }
    upsertLayer(map, orientationBoundaryLabelSpec(region, sourceId, p), coverageBeforeId(map));
  }
}

function applyUltralightBoundaries(map, region, p) {
  applyOrientationBoundaries(map, region, p);
}

function applyUltralightNoTerrain(map, region, p) {
  // The candidate is intentionally terrainless. In addition to hiding the
  // hillshade layer, drop any live terrain mesh so an imported comparison cannot
  // accidentally reintroduce DEM meaning through 3D relief.
  if (typeof map.setTerrain === 'function') map.setTerrain(null);
  const prefix = `${region}-`;
  for (const layer of map.getStyle().layers) {
    if (!layer.id.startsWith(prefix)) continue;
    const role = layer.id.slice(prefix.length);
    if (layer.type === 'hillshade') {
      map.setPaintProperty(layer.id, 'hillshade-exaggeration', 0);
      map.setLayoutProperty(layer.id, 'visibility', 'none');
    } else if (role === 'terrain-mask') {
      map.setLayoutProperty(layer.id, 'visibility', 'none');
    }
  }
  applyUltralightContours(map, region, p);
  applyUltralightWaterVegetation(map, region, p);
  applyUltralightNetwork(map, region, p);
}

function applyCompareStyle(map, region, theme) {
  const p = compareStyles[theme];
  if (!p || !map || typeof map.getStyle !== 'function') return;
  const prefix = `${region}-`;
  for (const layer of map.getStyle().layers) {
    if (!layer.id.startsWith(prefix)) continue;
    const id = layer.id;
    const role = id.slice(prefix.length);
    const paint = (key, value) => map.setPaintProperty(id, key, value);
    if (layer.type === 'background') paint('background-color', p.ground);
    else if (layer.type === 'hillshade') {
      paint('hillshade-exaggeration', p.relief);
      const [highlight, shadow, accent] = p.nativeRelief ? nativeReliefTones(region)
        : [p.highlight, p.shadow, p.accent ?? p.shadow];
      paint('hillshade-highlight-color', highlight);
      paint('hillshade-shadow-color', shadow);
      paint('hillshade-accent-color', accent);
    } else if (layer.type === 'fill') {
      if (role === 'water-fill' || role === 'orientation-ocean-fill') paint('fill-color', p.water);
      if (role === 'landcover-fill') paint('fill-color', p.forest);
      if (role === 'terrain-mask' && p.matchTerrainMask) paint('fill-color', p.ground);
      if (role === 'state-outside-mask') {
        paint('fill-color', p.ground);
        paint('fill-opacity', zoomInterpolation([5, 0.34, 8, 0.42, 12, 0.5]));
      }
    } else if (layer.type === 'line') {
      if (role.startsWith('water-line-')) paint('line-color', p.stream);
      else if (role.startsWith('contours-')) {
        paint('line-color', p.contour);
        if (p.indexContours && role === 'contours-index') {
          paint('line-opacity', ['interpolate', ['linear'], ['zoom'], 9.5, 0, 10.5, 0.32, 12, 0.55, 14, 0.64]);
        }
      }
      else if (role === 'roads') paint('line-color', p.road);
      else if (role === 'roads-minor') paint('line-color', p.minor);
      else if (role === 'tracks' || role === 'trails') {
        paint('line-color', role === 'tracks' ? p.track : p.trail);
        // The line-type winner: hiking trails are a short dash, while tracks
        // use a distinct longer dash so dirt-road access is not mistaken for a
        // hiking trail. Steel/blue road hues are deliberately not used.
        paint('line-dasharray', role === 'tracks' ? [3, 1.6] : [1.35, 1.25]);
      } else if (role === 'trail-casing' || role === 'track-casing') paint('line-color', p.halo);
    } else if (layer.type === 'symbol' && layer.layout?.['text-field'] !== undefined) {
      const water = role.startsWith('water-') || role.startsWith('orientation-marine-labels');
      const camp = role.startsWith('service-labels-');
      const trail = role.startsWith('transportation-labels-trails');
      const place = role.startsWith('place-labels');
      paint('text-color', water ? p.hydroInk : camp ? p.campInk : trail ? p.trailInk : p.ink);
      if (p.indexContours && role === 'contour-labels') {
        paint('text-opacity', ['interpolate', ['linear'], ['zoom'], 10, 0, 11.5, 0.65, 13, 0.8]);
      }
      paint('text-halo-color', p.halo);
      paint('text-halo-width', 1.25);
      paint('text-halo-blur', 0.15);
      map.setLayoutProperty(id, 'text-font', [place || water ? p.placeFont : p.networkFont]);
      moveLayerBefore(map, id, coverageBeforeId(map));
    }
  }
  if (p.zoomfadeFast) applyFastAccessFade(map, region);
  applyLabelZoomShifts(map, region, p.labelZoomShift);
  if (p.prototypeIcons) applyPrototypeSymbols(map, region, theme, p);
  // The no-terrain compensation pass runs after the shared Pro label/icon
  // treatment. It owns the final network, contour, hydrology, and DEM-visibility
  // state instead of layering hidden hillshade tweaks on top.
  if (p.noTerrain) applyUltralightNoTerrain(map, region, p);
  const boundarySourceId = `${region}-base`;
  if (p.orientationBoundaries) {
    activateBoundaryOrientationTheme(map, region, boundarySourceId, p);
    applyOrientationBoundaries(map, region, p);
  } else {
    clearBoundaryOrientationTheme(map, region, boundarySourceId);
  }
  // Washington's statewide comparison uses the same city/water orientation
  // hierarchy in the terrain and no-terrain panels. The no-terrain pass above
  // remains B-specific; these labels do not reintroduce terrain or a state mask.
  if (region.startsWith('washington-ultralight')
      && (theme === 'field-atlas-pro' || theme === 'ultralight-no-terrain')) {
    applyWashingtonOrientationLabels(map, region, p);
    // The major summit layer is created before the shared water/city split.
    // Keep the tiny validation orientation set at the end of that label stack;
    // otherwise minor lake labels can win the cross-layer collision pass and
    // remove Mount Rainier from the statewide view entirely.
    moveLayerBefore(map, `${region}-place-labels-peaks-major`, coverageBeforeId(map));
  }
}
