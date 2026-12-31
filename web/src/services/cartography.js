/* Shared offline cartography style and layer definitions for TrailMap regions. */
const TrailMapCartography = (() => {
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

const majorRoads = ['motorway', 'trunk', 'primary', 'motorway_link', 'trunk_link', 'primary_link'];
const minorRoads = ['secondary', 'tertiary', 'secondary_link', 'tertiary_link'];
// Match explicit OSM route-system prefixes, never the region or a bare route number.
const shieldSystems = [
  ['interstate', ['I '], 2, '#ffffff', [0, .22]],
  ['us', ['US '], 3, '#17202a', [0, -.08]],
  ['state', ('AL AK AZ AR CA CO CT DE FL GA HI ID IL IN IA KS KY LA ME MD MA MI MN MS MO MT NE NV NH NJ NM NY NC ND OH OK OR PA RI SC SD TN TX UT VT VA WA WV WI WY DC SR')
    .split(' ').map(code => `${code} `), 3, '#17202a', [0, 0]]
];
const localRoads = ['living_street', 'residential', 'unclassified', 'road'];
const walkPaths = ['path', 'footway', 'steps', 'bridleway'];
const solidPaths = ['pedestrian', 'cycleway'];
const primaryPlaceClasses = ['trailhead', 'campsite'];
const accessPlaceClasses = ['parking', 'viewpoint', 'waterfall'];
const servicePlaceClasses = ['picnic_site', 'spring', 'drinking_water', 'toilets', 'toilet',
  'visitor_center', 'ranger_station', 'lodge', 'shelter', 'outdoor_shop'];

const svgIcon = body => `<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24"><g fill="none" stroke="#202327" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"><g fill="#f4efe4">${body}</g></g></svg>`;
const shieldIcon = body => `<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24"><g stroke-linejoin="round">${body}</g></svg>`;
const icons = {
  'icon-shield-us': shieldIcon('<path d="M1.4 6.5 4 3.4Q8 5.9 12 3.4 16 5.9 20 3.4l2.6 3.1c-3.4 3.8.4 5.5-.5 9.2-.4 2.7-3.2 3.7-5.8 4.2-2 .4-3.4 1.4-4.3 2.6-.9-1.2-2.3-2.2-4.3-2.6-2.6-.5-5.4-1.5-5.8-4.2-.9-3.7 2.9-5.4-.5-9.2Z" fill="#fff" stroke="#17202a" stroke-width="1.4"/>'),
  'icon-shield-interstate': shieldIcon('<path d="M1.4 4.2 4.7 2.5Q8.3 4.3 12 2.5 15.7 4.3 19.3 2.5l3.3 1.7C22.6 14 19.3 19.6 12 22.3 4.7 19.6 1.4 14 1.4 4.2Z" fill="#164382"/><path d="M1.4 4.2 4.7 2.5Q8.3 4.3 12 2.5 15.7 4.3 19.3 2.5l3.3 1.7c0 1.9-.1 3.4-.4 4.7H1.8c-.3-1.3-.4-2.8-.4-4.7Z" fill="#b82538"/><path d="M1.4 4.2 4.7 2.5Q8.3 4.3 12 2.5 15.7 4.3 19.3 2.5l3.3 1.7C22.6 14 19.3 19.6 12 22.3 4.7 19.6 1.4 14 1.4 4.2ZM1.8 8.9h20.4" fill="none" stroke="#fff" stroke-width="1.2"/>'),
  'icon-shield-state': shieldIcon('<rect x="1.4" y="4.5" width="21.2" height="15" rx="4" fill="#fff" stroke="#17202a" stroke-width="1.5"/>'),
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


// Elevation presentation is the only place labels carry units. Source data is
// always meters; the display factor/suffix is chosen by the user's independent
// elevation-unit preference (ft or m) and baked into the expression as a
// literal so runtime relayout needs no tile reload.
function elevationUnitSpec(unit) {
  return unit === 'm' ? {factor: 1, suffix: ' m'} : {factor: 3.28084, suffix: ' ft'};
}

function contourElevationField(unit) {
  const spec = elevationUnitSpec(unit);
  return ['concat', ['to-string', ['round', ['*', ['to-number', ['get', 'elevation_m']], spec.factor]]], spec.suffix];
}

function peakElevationField(unit) {
  const spec = elevationUnitSpec(unit);
  return ['case', ['>', ['coalesce', ['to-number', ['get', 'ele']], 0], 0],
    ['concat', ['get', 'name'], ' · ', ['to-string', ['round', ['*', ['to-number', ['get', 'ele']], spec.factor]]], spec.suffix],
    ['get', 'name']];
}

function elevationLabelFields(unit) {
  return {contour: contourElevationField(unit), peak: peakElevationField(unit)};
}

function layers(regionId, {yosemiteTerrain = false, rankedPeaks = false, elevationUnit = 'ft',
                           tileSchema, relief, packOverview} = {}) {
  const result = [];
  const addManagedLayer = layer => result.push(layer);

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

  const hasTileProfile = typeof tileSchema === 'string' || typeof relief === 'string';
  const glacier = hasTileProfile ? tileSchema === 'hydro-v1' : regionId === 'glacier' || regionId === 'yosemite';
  const reliefProfile = relief ?? (yosemiteTerrain || regionId === 'yosemite' ? 'high-detail'
    : regionId === 'glacier' ? 'soft' : 'balanced');
  const detailedTerrain = reliefProfile === 'high-detail';
  const softTerrain = reliefProfile === 'soft';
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
    'hillshade-accent-color': '#827b6d',
    ...(softTerrain ? {
      'hillshade-exaggeration': z(6.2, 0, 8, .23, 10, .25, 12, .24, 15, .19),
      'hillshade-shadow-color': 'rgba(40, 49, 52, 0.62)',
      'hillshade-highlight-color': '#eee8da',
      'hillshade-illumination-direction': 315,
      'hillshade-illumination-anchor': 'map'
    } : {}),
    ...(detailedTerrain ? {
      'hillshade-method': 'igor',
      'hillshade-illumination-direction': 315,
      'hillshade-illumination-anchor': 'map',
      'hillshade-exaggeration': z(6.2, 0, 8, .32, 10, .52, 12, .58, 15, .52),
      'hillshade-shadow-color': 'rgba(27, 36, 42, 0.46)',
      'hillshade-highlight-color': 'rgba(241, 231, 207, 0.72)'
    } : {})
  }});

  // label_rank is inverse water bbox area; these bands mirror the tile builder's z6/8/10/12/13 water tiers.
  const waterRank = ['coalesce', ['to-number', ['get', 'label_rank']], 0];
  const waterPolygon = ['==', ['geometry-type'], 'Polygon'];
  // Hydro-schema tiles do not carry Tahoe label_rank. Treat established large
  // water classes (including Puget Sound's natural=strait multipolygon) as
  // early water and defer unknown/small polygons instead of letting a missing
  // rank coerce every polygon into the lowest rank band.
  const largeLake = ['any',
    ['in', ['get', 'water'], ['literal', ['lake', 'reservoir', 'sea', 'ocean', 'strait', 'sound', 'bay', 'channel', 'inlet']]],
    ['in', ['get', 'natural'], ['literal', ['bay', 'strait']]],
    ['in', ['to-string', ['get', 'NHD:FCode']], ['literal', ['39009', '43600']]]
  ];
  const broadLake = ['all', ['!=', ['get', 'water'], 'pond'], largeLake];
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
  if (glacier) {
    addWaterFill('water-fill', largeLake, 6, 5.7);
    addWaterFill('water-fill-detail', ['!', largeLake], 9, 8.7);
  } else {
    addWaterFill('water-fill', waterRankBelow(100), 6, 5.7);
    addWaterFill('water-fill-medium', waterRankBetween(100, 1000), 8, 7.7);
    addWaterFill('water-fill-minor', waterRankBetween(1000, 10000), 10, 9.7);
    addWaterFill('water-fill-detail', waterRankBetween(10000, 50000), 12, 11.7);
    addWaterFill('water-fill-tiny', waterRankAtLeast(50000), 13, 12.7);
  }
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
    'text-field': contourElevationField(elevationUnit),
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
  const parkBoundary = ['any',
    ['in', 'national park', agencyText],
    ['in', 'nps', agencyText],
    ['==', ['get', 'designation'], 'NP']
  ];
  const boundaryLinePaint = width => ({
    'line-color': boundaryColor,
    'line-width': width,
    'line-opacity': z(6.7, 0, 7.7, .9, 11, .78, 15, .48),
    'line-dasharray': [.55, 1.6]
  });
  lineLayer('boundary-cartography-line', 'cartography-boundaries', null,
    ['all', significantBoundary, ['!', parkBoundary]], boundaryLinePaint(z(7, .75, 12, 1.15, 15, 1.5)),
    {'line-cap': 'round', 'line-join': 'round'}, 6.7);
  lineLayer('boundary-cartography-line-park', 'cartography-boundaries', null,
    ['all', significantBoundary, parkBoundary], boundaryLinePaint(z(7, 1.8, 10, 1.55, 13, .9, 15, .75)),
    {'line-cap': 'round', 'line-join': 'round'}, 6.7);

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
    const waterDisplayName = ['case', named, ['get', 'name'], ['coalesce', ['get', 'NHD:GNIS_Name'], '']];
    const waterDisplayNamed = ['any',
      ['all', ['has', 'name'], ['!=', ['get', 'name'], '']],
      ['all', ['has', 'NHD:GNIS_Name'], ['!=', ['get', 'NHD:GNIS_Name'], '']]
    ];
    const glacierLayout = {...waterLabelLayout(z(8, 11, 10, 12.8, 14, 14.5)),
      'text-field': waterDisplayName, 'text-padding': 6};
    symbolLayer('water-area-labels-glacier', 'region-base', 'water',
      ['all', waterDisplayNamed, waterPolygon, broadLake], glacierLayout,
      waterLabelPaint(z(7.8, 0, 8.4, .84, 10, .96), 1.7), 7.8);
    symbolLayer('water-area-labels-glacier-detail', 'region-base', 'water',
      ['all', waterDisplayNamed, waterPolygon, ['!', broadLake]],
      {...waterLabelLayout(z(6, 9.5, 10, 11.5, 14, 13.5)), 'text-field': waterDisplayName},
      waterLabelPaint(z(13, 0, 14.3, .82), 1.55), 12.7);
  } else {
    const waterTier = (tier, rankFilter) => ['all', named, ['==', ['get', 'label_tier'], tier], rankFilter];
    symbolLayer('water-area-labels-major', 'region-base', 'water_label', waterTier('major', waterRankBelow(100)),
      waterLabelLayout(z(6, 10.5, 10, 12.5, 14, 15)), waterLabelPaint(z(6, 0, 6.9, .82, 10, .96), 1.7), 5.7);
    symbolLayer('water-area-labels-major-z8', 'region-base', 'water_label', waterTier('major', waterRankBetween(100, 1000)),
      {...waterLabelLayout(z(8, 11.5, 10, 13, 14, 15)), 'text-padding': 6},
      waterLabelPaint(z(8, .72, 8.6, .94, 10, .96), 1.7), 8);
    symbolLayer('water-area-labels-medium', 'region-base', 'water_label', waterTier('medium', waterRankBetween(1000, 10000)),
      waterLabelLayout(z(10, 10.5, 13, 12, 15, 13.5)), waterLabelPaint(z(10, .68, 10.7, .9), 1.55), 10);
    symbolLayer('water-area-labels-minor', 'region-base', 'water_label', waterTier('minor', waterRankBetween(10000, 50000)),
      waterLabelLayout(z(12, 8.5, 14, 10, 15, 11)), waterLabelPaint(z(12, 0, 13, .78), 1.35), 11.7);
    symbolLayer('water-area-labels-minor-z13', 'region-base', 'water_label', waterTier('minor', waterRankAtLeast(50000)),
      waterLabelLayout(z(12, 8.5, 14, 10, 15, 11)), waterLabelPaint(z(13, 0, 14, .78), 1.35), 12.7);
  }

  const ref = ['to-string', ['get', 'ref']];
  const majorHighway = ['all', ['==', ['geometry-type'], 'LineString'], roadFilter(majorRoads)];
  const shieldHighway = ['all', ['==', ['geometry-type'], 'LineString'], roadFilter([...majorRoads, 'secondary'])];
  const shieldRefs = [];
  for (const [id, prefixes, start, ink, offset] of shieldSystems) {
    const number = ['slice', ref, start];
    // Only a simple, positive 1–4 digit route number fits the fixed-width shield.
    // Do not turn concurrency lists, trailers, or non-highway IDs into shields.
    const recognized = ['all', ['in', ['slice', ref, 0, start], ['literal', prefixes]],
      ['in', ['slice', number, 0, 1], '123456789'], ['>=', ['length', number], 1],
      ['<=', ['length', number], 4],
      ...[1, 2, 3].map(index => ['in', ['slice', number, index, index + 1], '0123456789'])];
    shieldRefs.push(recognized);
    symbolLayer(`road-labels-shield-${id}`, 'region-base', 'transportation', ['all', shieldHighway, recognized], {
      'symbol-placement': 'line', 'symbol-spacing': 420,
      'icon-image': `icon-shield-${id}`, 'icon-size': z(8, 1, 12, 1.1), 'icon-padding': 4,
      'text-field': number, 'text-font': ['Noto Sans Regular'], 'text-size': z(8, 8.5, 12, 9.5),
      'text-offset': offset, 'text-padding': 2,
      'icon-rotation-alignment': 'viewport', 'text-rotation-alignment': 'viewport',
      'icon-pitch-alignment': 'viewport', 'text-pitch-alignment': 'viewport',
      'icon-allow-overlap': false, 'text-allow-overlap': false, 'icon-optional': false, 'text-optional': false
    }, {'text-color': ink}, 7.8);
  }
  const recognizedRef = ['any', ...shieldRefs];
  const nameIsRef = ['==', ['get', 'name'], ref];
  const shieldOnlyName = ['all', nameIsRef, recognizedRef];
  symbolLayer('road-labels-major', 'region-base', 'transportation',
    ['all', named, majorHighway, ['!', shieldOnlyName]], {
    ...lineLayout, 'text-field': ['get', 'name'], 'text-size': z(8, 9.5, 12, 11.5, 15, 13),
    'symbol-spacing': 500, 'symbol-sort-key': 5, 'text-optional': true
  }, {'text-color': '#eadcae', 'text-halo-color': '#1d2226', 'text-halo-width': 1.5, 'text-opacity': z(7.9, 0, 8.8, .92)}, 7.7);
  symbolLayer('road-labels-minor', 'region-base', 'transportation',
    ['all', named, roadFilter(minorRoads), ['!', ['all', shieldHighway, shieldOnlyName]]], {
    ...lineLayout, 'text-field': ['case', ['all', recognizedRef, ['!', nameIsRef], ['!', shieldHighway]],
      ['concat', ['get', 'name'], ' · ', ref], ['get', 'name']], 'text-size': z(9, 9, 13, 11, 15, 12),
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
    'text-opacity': z(7.2, 0, 9, .62, 10.8, .82, 12, .82, 13.2, .35, 14.5, 0)}, 6.8);

  symbolLayer('trail-labels-overview', 'region-base', 'transportation', ['all', named, ['in', ['get', 'highway'], ['literal', ['path', 'footway', 'bridleway', 'track']]]], {
    ...lineLayout, 'text-field': ['get', 'name'], 'text-size': z(10, 8.6, 14, 10.5),
    'symbol-spacing': 430, 'text-max-angle': 60, 'text-padding': 4, 'text-optional': true
  }, {'text-color': '#f4d7a5', 'text-halo-color': '#1d2226', 'text-halo-width': 1.65,
    'text-opacity': z(10.5, 0, 11.8, .82, 13, .82, 14, 0)}, 10, 14);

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

  const elevationLabel = peakElevationField(elevationUnit);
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
  }, {...peakPaintBase, 'icon-opacity': .96,
    'text-opacity': rankedPeaks ? .95 : z(13, 0, 13.8, .95)}, 13);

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
    'place', 11, 'city', 11, 'region', 11, 'state', 11, 'country', 11,
    'town', 11, 'village', 10.5, 'hamlet', 10.5,
    'locality', 10, 'neighbourhood', 10, 'range', 11,
    'wilderness', 11, 'national_park', 11, 'national_forest', 11, 9.5];
  const townKindLargeMatch = ['match', placeKind,
    'place', 13, 'city', 13, 'region', 13, 'state', 13, 'country', 13,
    'town', 13, 'village', 12, 'hamlet', 12,
    'locality', 11.5, 'neighbourhood', 11.5, 'range', 14,
    'wilderness', 14, 'national_park', 14, 'national_forest', 14, 11];
  const townLayout = {
    'symbol-placement': 'point', 'text-field': ['get', 'name'], 'text-font': ['Noto Sans Regular'],
    'text-size': z(9, townKindMatch, 13, townKindLargeMatch),
    'text-padding': 7, 'symbol-sort-key': ['match', placeKind,
      'place', 8, 'city', 8, 'region', 7, 'state', 6, 'country', 6, 'town', 8,
      'range', 7, 'wilderness', 7, 'national_park', 7, 'national_forest', 7, 24],
    'text-optional': true
  };
  const townPaint = opacity => ({'text-color': '#d8d0be', 'text-halo-color': '#1d2226', 'text-halo-width': 1.45,
    'text-opacity': opacity});
  const highTierTownKind = ['any',
    ['in', ['get', 'place'], ['literal', ['city', 'region', 'state', 'country', 'range']]],
    ['in', ['get', 'kind'], ['literal', ['range', 'wilderness', 'national_park', 'national_forest']]]
  ];
  const intermediateTownKind = ['all',
    ['any',
      ['in', ['get', 'place'], ['literal', ['town', 'village']]],
      ['in', ['get', 'kind'], ['literal', ['valley', 'basin', 'saddle']]]
    ],
    ['!', highTierTownKind]
  ];
  const anyTownKind = ['any',
    ['in', ['get', 'kind'], ['literal', ['place', 'valley', 'ridge', 'basin', 'flat', 'range', 'saddle']]],
    ['in', ['get', 'place'], ['literal', ['city', 'town', 'village', 'hamlet', 'locality', 'neighbourhood']]]
  ];
  symbolLayer('town-range-labels', 'region-base', 'place', ['all', named, highTierTownKind], townLayout,
    townPaint(z(5, .82, 7, .96, 10.5, .93, 12.3, .88)), 5);
  symbolLayer('town-range-labels-intermediate', 'region-base', 'place',
    ['all', named, intermediateTownKind], {...townLayout, 'text-size': z(8, 10.5, 10, 12, 13, 12.5)},
    townPaint(z(8.2, .74, 9.1, .94, 12.3, .88)), 8.2);
  symbolLayer('town-range-labels-detail', 'region-base', 'place',
    ['all', named, anyTownKind, ['!', highTierTownKind], ['!', intermediateTownKind]], townLayout,
    townPaint(z(10.5, 0, 11.6, .88)), 10.5);
  if (packOverview) {
    symbolLayer('place-labels-pack-overview', 'pack-overview', null, named, {
      'symbol-placement': 'point', 'text-field': ['get', 'name'], 'text-font': ['Noto Sans Regular'],
      'text-size': 14, 'text-padding': 8, 'symbol-sort-key': 4, 'text-optional': true
    }, {
      'text-color': '#e8e2d4', 'text-halo-color': '#1d2226', 'text-halo-width': 1.35,
      'text-opacity': z(0, .97, 7.7, .97, 9.4, .84, 10.8, 0)
    }, 0, 10.8);
  }

  if (rankedPeaks) {
    const relief = ['to-number', ['get', 'local_relief_m'], 0];
    const rankedLayout = {
      ...peakBaseLayout,
      'text-field': ['get', 'name'],
      'text-variable-anchor': ['top', 'bottom', 'left', 'right'],
      'text-radial-offset': .8,
      'symbol-sort-key': ['-', 0, relief]
    };
    delete rankedLayout['text-offset'];
    delete rankedLayout['text-anchor'];
    for (const [id, minimum, start, end] of [
      ['peak-ranked-overview', 800, 9.7, 10.7],
      ['peak-ranked-regional', 600, 10.7, 11.8],
      ['peak-ranked-local', 0, 11.8, 13]
    ]) {
      symbolLayer(id, 'cartography-peaks', null, ['all', named, ['>=', relief, minimum]], rankedLayout,
        {...peakPaintBase, 'icon-opacity': .96, 'text-opacity': .95}, start, end);
    }
  }

  const priorityIds = ['town-range-labels', 'place-labels-pack-overview',
    'water-area-labels-glacier', 'water-area-labels-major', 'water-area-labels-major-z8',
    'town-range-labels-intermediate', 'water-area-labels-medium',
    'trail-labels-merged', 'trail-labels-z15', 'trail-labels-fallback', 'town-range-labels-detail'];
  const moved = priorityIds.map(id => result.find(layer => layer.id === id)).filter(Boolean);
  const priorityIndex = result.findIndex(layer => layer.id.startsWith('water-area-labels'));
  const remaining = result.filter(layer => !priorityIds.includes(layer.id));
  remaining.splice(priorityIndex < 0 ? remaining.length : priorityIndex, 0, ...moved);
  return remaining;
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
    'water-area-labels-glacier-tiny', 'water-area-labels-glacier-detail'],
  roads: ['road-service-casing', 'road-service', 'road-local-casing', 'road-local',
    'road-minor-casing', 'road-minor', 'road-major-casing', 'road-major', 'transportation-tunnels',
    ...shieldSystems.map(([id]) => `road-labels-shield-${id}`),
    'road-labels-major', 'road-labels-minor', 'road-labels-local'],
  trails: ['path-track-casing', 'path-track', 'path-track-unnamed-casing', 'path-track-unnamed',
    'path-solid-casing', 'path-solid', 'path-solid-unnamed-casing', 'path-solid-unnamed',
    'path-walk-casing', 'path-walk', 'path-walk-unnamed-casing', 'path-walk-unnamed',
    'trail-labels-overview', 'trail-labels-merged', 'trail-labels-z15', 'trail-labels-fallback'],
  peaks: ['peak-symbols', 'peak-symbols-named', 'peak-symbols-elevation',
    'peak-ranked-overview', 'peak-ranked-regional', 'peak-ranked-local'],
  facilities: ['poi-icons', 'poi-icons-access', 'poi-icons-services'],
  boundaries: ['boundary-cartography-line', 'boundary-cartography-line-park', 'boundary-cartography-labels'],
  places: ['town-range-labels', 'town-range-labels-intermediate', 'town-range-labels-detail',
    'place-labels-pack-overview']
};


const background = z(7, '#1d2226', 12, '#22292c', 15, '#2d363a');

function mask(bounds) {
  const {west, south, east, north} = bounds;
  const outline = [[west, south], [west, north], [east, north], [east, south], [west, south]];
  const exterior = [[-179.9, -85], [179.9, -85], [179.9, 85], [-179.9, 85], [-179.9, -85]];
  return {
    type: 'Feature',
    properties: {},
    geometry: {type: 'Polygon', coordinates: [exterior, outline]}
  };
}


  return {layers, loadIcons, layerGroups, background, mask,
    contourElevationField, peakElevationField, elevationLabelFields, elevationUnitSpec};
})();
