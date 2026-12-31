const compareStyles = {
  'field-atlas': {
    ground: '#f2e8d3', forest: '#c9d4b6', water: '#a8cdd5', stream: '#4c8294',
    contour: '#987651', road: '#606467', minor: '#89847a', track: '#786855', trail: '#a03f26',
    ink: '#282f27', hydroInk: '#245769', campInk: '#345a3a', trailInk: '#752c1d',
    halo: '#f5efdf', highlight: '#fff9e8', shadow: '#8d8a76', relief: 0.31,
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
  zoomfadeFast: true, matchTerrainMask: true, prototypeIcons: true,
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
      if (role === 'water-fill') paint('fill-color', p.water);
      if (role === 'landcover-fill') paint('fill-color', p.forest);
      if (role === 'terrain-mask' && p.matchTerrainMask) paint('fill-color', p.ground);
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
      const water = role.startsWith('water-');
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
}
