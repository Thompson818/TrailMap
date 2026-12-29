const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const vm = require('node:vm');
const root = path.resolve(__dirname, '..');
const app = fs.readFileSync(path.join(root, 'web/app.js'), 'utf8');
const html = fs.readFileSync(path.join(root, 'web/index.html'), 'utf8');
const server = fs.readFileSync(path.join(root, 'scripts/serve-tahoe-web.py'), 'utf8');
const fixtures = JSON.parse(fs.readFileSync(path.join(root, 'web/coverage-fixtures.json')));
const source = fs.readFileSync(path.join(root, 'web/src/services/cartography.js'), 'utf8');
const styles = Object.fromEntries(['tahoe', 'glacier'].map(region => [
  region, JSON.parse(vm.runInNewContext(`${source}
    JSON.stringify({
      layers: TrailMapCartography.layers(region),
      groups: TrailMapCartography.layerGroups,
      background: TrailMapCartography.background,
      mask: TrailMapCartography.mask(bounds)
    })`, {region, bounds: fixtures.footprints[region]}))
]));

function layer(style, id) {
  const result = style.layers.find(item => item.id === id);
  assert.ok(result, `shared cartography creates ${id}`);
  return result;
}

// Evaluate the subset of style expressions used by the filters and label fields
// below. Unknown operators fail rather than silently passing the filter.
function evaluate(expression, properties, geometry = 'LineString') {
  if (!Array.isArray(expression)) return expression;
  const [operator, ...args] = expression;
  const value = arg => evaluate(arg, properties, geometry);
  switch (operator) {
    case 'get': return properties[args[0]] ?? null;
    case 'slice': return value(args[0]).slice(args[1], args[2]);
    case 'length': return value(args[0]).length;
    case 'has': return Object.hasOwn(properties, args[0]);
    case 'geometry-type': return geometry;
    case 'literal': return args[0];
    case 'all': return args.every(value);
    case 'any': return args.some(value);
    case '!': return !value(args[0]);
    case '==': return value(args[0]) === value(args[1]);
    case '!=': return value(args[0]) !== value(args[1]);
    case '<': return value(args[0]) < value(args[1]);
    case '<=': return value(args[0]) <= value(args[1]);
    case '>': return value(args[0]) > value(args[1]);
    case '>=': return value(args[0]) >= value(args[1]);
    case '*': return args.map(value).reduce((product, item) => product * item, 1);
    case 'round': return Math.round(value(args[0]));
    case 'in': return value(args[1]).includes(value(args[0]));
    case 'coalesce': return args.map(value).find(result => result !== null);
    case 'to-number': return Number(value(args[0]));
    case 'concat': return args.map(value).join('');
    case 'to-string': return String(value(args[0]));
    case 'downcase': return String(value(args[0])).toLowerCase();
    case 'case': {
      for (let i = 0; i < args.length - 1; i += 2) {
        if (value(args[i])) return value(args[i + 1]);
      }
      return value(args.at(-1));
    }
    case 'resolved-locale': return 'en-US';
    case 'number-format': {
      const options = {};
      for (const [key, raw] of Object.entries(args[1] ?? {})) {
        const optionKey = key.replace(/-([a-z])/g, (_, letter) => letter.toUpperCase());
        options[optionKey] = value(raw);
      }
      return new Intl.NumberFormat('en-US', options).format(value(args[0]));
    }
    default: assert.fail(`Unhandled style expression: ${operator}`);
  }
}

function zoomValue(expr, zoom) {
  assert.deepEqual(expr.slice(0, 3), ['interpolate', ['linear'], ['zoom']]);
  const stops = expr.slice(3);
  if (zoom <= stops[0]) return stops[1];
  for (let i = 2; i < stops.length; i += 2) {
    assert.ok(stops[i] > stops[i - 2], 'zoom stops are strictly ordered');
    if (zoom <= stops[i]) return stops[i - 1] +
      (stops[i + 1] - stops[i - 1]) * (zoom - stops[i - 2]) / (stops[i] - stops[i - 2]);
  }
  return stops.at(-1);
}

function assertFade(item, property, cutoff) {
  const ramp = item.paint[property];
  assert.ok(item.minzoom <= cutoff, `${item.id} is present at the start of its fade`);
  assert.equal(zoomValue(ramp, cutoff - .25), 0, `${item.id} is transparent before z${cutoff}`);
  assert.equal(zoomValue(ramp, cutoff), 0, `${item.id} starts at zero at z${cutoff}`);
  assert.ok(zoomValue(ramp, cutoff + .5) > 0, `${item.id} fades in after z${cutoff}`);
}

test('major and secondary transportation refs select exactly one offline highway shield in each shared style', () => {
  const yosemite = JSON.parse(vm.runInNewContext(`${source}
    JSON.stringify({layers: TrailMapCartography.layers('yosemite'), groups: TrailMapCartography.layerGroups})`));
  for (const style of [...Object.values(styles), yosemite]) {
    const shields = ['interstate', 'us', 'state'].map(id => layer(style, `road-labels-shield-${id}`));
    for (const shield of shields) {
      assert.equal(shield.type, 'symbol');
      assert.equal(shield.source, 'region-base');
      assert.equal(shield['source-layer'], 'transportation');
      assert.equal(shield.minzoom, 7.8);
      assert.ok(style.groups.roads.includes(shield.id));
      assert.equal(shield.layout['icon-image'], shield.id.replace('road-labels-', 'icon-'));
      assert.deepEqual(shield.layout['text-font'], ['Noto Sans Regular']);
      assert.equal(shield.layout['symbol-placement'], 'line');
      assert.ok(shield.layout['symbol-spacing'] >= 350);
      for (const part of ['icon', 'text']) {
        assert.equal(shield.layout[`${part}-rotation-alignment`], 'viewport');
        assert.equal(shield.layout[`${part}-pitch-alignment`], 'viewport');
        assert.equal(shield.layout[`${part}-allow-overlap`], false);
        assert.equal(shield.layout[`${part}-optional`], false);
      }
    }

    for (const [ref, highway, system, number] of [
      // Exact tags observed in pack transportation data, not screenshots.
      ['US 89', 'primary', 'us', '89'], ['US 50', 'trunk', 'us', '50'],
      ...['88', '89', '41', '49', '120', '140'].map(n => [`CA ${n}`, 'primary', 'state', n]),
      ['CA 120', 'secondary', 'state', '120'],
      ['I 5', 'motorway', 'interstate', '5'], ['SR 520', 'primary', 'state', '520'],
      ['WA 1234', 'primary', 'state', '1234']
    ]) {
      const properties = {ref, highway};
      const matches = shields.filter(shield => evaluate(shield.filter, properties));
      assert.deepEqual(matches.map(shield => shield.id), [`road-labels-shield-${system}`], ref);
      assert.equal(evaluate(matches[0].layout['text-field'], properties), number);
      assert.ok(shields.every(shield => !evaluate(shield.filter, properties, 'Point')));
    }
    for (const ref of [null, 89, '', '89', 'CR 89', 'FS 89', 'FR 89', 'NF 89',
      'ZZ 89', 'I-5', 'US ', 'US 0', 'US A9', 'US 9A', 'US 8.9', 'US 8e9', 'US  89',
      'US 89 ', 'US 89012', 'US 89;US 2']) {
      assert.ok(shields.every(shield => !evaluate(shield.filter, {ref, highway: 'primary'})), String(ref));
    }
    for (const highway of ['path', 'track', 'footway', 'service', 'secondary_link', 'tertiary', 'tertiary_link']) {
      assert.ok(shields.every(shield => !evaluate(shield.filter, {ref: 'US 89', highway})), highway);
    }
    const labels = layer(style, 'road-labels-major');
    const road = {highway: 'primary', name: 'Named Highway', ref: 'US 89'};
    assert.equal(evaluate(labels.filter, road), true);
    assert.equal(evaluate(labels.layout['text-field'], road), road.name);
    assert.equal(evaluate(labels.layout['text-field'], {...road, ref: 'FS 89'}), road.name);
    assert.equal(evaluate(labels.filter, {...road, name: road.ref}), false);
    const minor = layer(style, 'road-labels-minor');
    const secondary = {...road, highway: 'secondary', ref: 'CA 120'};
    assert.equal(evaluate(labels.filter, secondary), false);
    assert.equal(evaluate(minor.filter, secondary), true);
    assert.equal(evaluate(minor.layout['text-field'], secondary), road.name);
    assert.equal(evaluate(minor.filter, {...secondary, name: secondary.ref}), false);
    const tertiary = {...secondary, highway: 'tertiary'};
    assert.equal(evaluate(minor.layout['text-field'], tertiary), 'Named Highway · CA 120');
    assert.equal(evaluate(minor.filter, {...tertiary, name: tertiary.ref}), true);
    assert.equal(evaluate(minor.layout['text-field'], {...secondary, ref: 'FS 89'}), road.name);
  }
});

test('named villages use the intermediate place tier without appearing in high or detail tiers', () => {
  for (const style of Object.values(styles)) {
    const village = {name: 'Example Village', place: 'village'};
    const intermediate = layer(style, 'town-range-labels-intermediate');
    assert.equal(intermediate.minzoom, 8.2);
    assert.equal(evaluate(intermediate.filter, village, 'Point'), true);
    assert.equal(evaluate(intermediate.filter, {place: 'village'}, 'Point'), false);
    assert.equal(evaluate(layer(style, 'town-range-labels').filter, village, 'Point'), false);
    assert.equal(evaluate(layer(style, 'town-range-labels-detail').filter, village, 'Point'), false);
  }
});

test('loadIcons registers three built-in high contrast shield SVGs under their style IDs', async () => {
  const images = new Map();
  const canvas = {getContext: () => new Proxy({}, {get: () => () => {}})};
  class Image {
    set src(url) {
      this.url = url;
      this.onload();
    }
  }
  await vm.runInNewContext(`${source}\nTrailMapCartography.loadIcons(map)`, {
    Image, document: {createElement: () => canvas}, map: {addImage: (id, image) => images.set(id, image)}
  });
  const svg = id => {
    const url = images.get(`icon-shield-${id}`).url;
    assert.ok(url.startsWith('data:image/svg+xml;charset=utf-8,'));
    const markup = decodeURIComponent(url.split(',')[1]);
    assert.doesNotMatch(markup, /href=|<image\b/);
    assert.match(markup, /width="24" height="24"/);
    return markup;
  };
  assert.match(svg('us'), /<path .*fill="#fff" stroke="#17202a"/);
  assert.match(svg('interstate'), /fill="#164382".*fill="#b82538".*stroke="#fff"/);
  assert.match(svg('state'), /<rect .*fill="#fff" stroke="#17202a"/);
});

test('web map opens a built region without a legacy raster basemap', () => {
  assert.match(app, /id:'tahoe'/);
  assert.match(app, /id:'glacier'/);
  assert.doesNotMatch(app, /id:'yosemite'|id:'diablo'/);
  assert.doesNotMatch(app, /USGSTopo|usgs-topo|sources:\{usgs:/);
  assert.match(app, /center:regions\[0\]\.center,zoom:regions\[0\]\.zoom/);
  assert.match(app, /const regions = \[\s*\{id:'tahoe'/);
  assert.match(app, /function selectRegion\([^\n]+installCartography\(region\)/);
  assert.match(app, /selectedRegion=regions\[0\];\s*installCartography\(selectedRegion\)/);
  assert.match(html, /Built map regions/);
  assert.match(html, /id="area-name">Tahoe \/ Desolation/);
  assert.doesNotMatch(html, /Explore California|Map of California|id="area-name">California/);
});

test('Tahoe and Glacier use an always-on-by-default topo line preference and matching layers', () => {
  assert.match(app, /contours:localStorage\.getItem\('trailmap\.layer\.contours'\)!=='false'/);
  assert.match(html, /<b>Topo Lines<\/b>[\s\S]*id="contours-layer-toggle" type="checkbox" checked/);
  assert.match(html, /<b>Labels<\/b>/);
  assert.match(app, /['"`/]contours\.pmtiles/);
  assert.match(app, /['"`/]glacier-contours\.pmtiles/);
  assert.match(app, /contourToggle\.onchange=[^\n]+mapLayerPrefs\.contours=contourToggle\.checked[^\n]+updateCartographyVector\(\)/);
  assert.deepEqual(styles.tahoe.groups.contours, styles.glacier.groups.contours);
});

test('the main map loads and uses shared cartography', () => {
  assert.match(html, /<script src="\.\/src\/services\/cartography\.js"><\/script>[\s\S]*<script src="\.\/app\.js"><\/script>/);
  for (const api of ['layers', 'layerGroups', 'mask', 'background']) {
    assert.match(app, new RegExp(`TrailMapCartography\\.${api}\\b`), `main map uses shared ${api}`);
  }
});

test('roads read above amber trails with cased hierarchy and class-specific zoom ramps', () => {
  assert.match(app, /id:'pilot-roads'[^\n]+'line-color':'#cbd3d8'/);
  assert.match(app, /id:'pilot-trails'[^\n]+'line-color':'#a3804f'/);
  for (const [region, style] of Object.entries(styles)) {
    const glacier = region === 'glacier';
    const roads = [
      ['road-major', 'primary', '#ddc98f', 7],
      ['road-minor', 'secondary', '#c8c0ab', glacier ? 8.2 : 9],
      ['road-local', 'residential', '#aeb8ba', glacier ? 9.8 : 11],
      ['road-service', 'service', '#87959a', glacier ? 10.7 : 12]
    ];
    const trailCutoff = glacier ? 9.2 : 10;
    const paths = [['path-track', 'track', '#b8894e'], ['path-solid', 'cycleway', '#c69a5c'],
      ['path-walk', 'path', '#d0a05c']];
    for (const [id, highway, color, cutoff] of [...roads, ...paths.map(item => [...item, trailCutoff])]) {
      const stroke = layer(style, id);
      const casing = layer(style, `${id}-casing`);
      assert.equal(stroke['source-layer'], 'transportation');
      assert.equal(stroke.paint['line-color'], color);
      assert.deepEqual(casing.filter, stroke.filter);
      assert.ok(style.layers.indexOf(casing) < style.layers.indexOf(stroke));
      assert.ok(evaluate(stroke.filter, {highway, name: 'Named route'}));
      assert.equal(evaluate(stroke.filter, {highway: 'construction', name: 'Named route'}), false);
      assert.ok(zoomValue(casing.paint['line-width'], 14) > zoomValue(stroke.paint['line-width'], 14));
      assertFade(stroke, 'line-opacity', cutoff);
      assertFade(casing, 'line-opacity', cutoff);
    }
    const widths = roads.map(([id]) => zoomValue(layer(style, id).paint['line-width'], 14));
    assert.ok(widths.every((width, i) => !i || width < widths[i - 1]), `${region}: major roads are widest`);
    assert.ok(widths[1] > zoomValue(layer(style, 'path-walk').paint['line-width'], 14));
    assert.ok(layer(style, 'path-walk').paint['line-dasharray']);
    assert.equal(layer(style, 'path-solid').paint['line-dasharray'], undefined);
    for (const [id, highway] of paths) {
      const named = layer(style, id);
      const unnamed = layer(style, `${id}-unnamed`);
      assert.equal(evaluate(named.filter, {highway}), false);
      assert.equal(evaluate(unnamed.filter, {highway, name: 'Named route'}), false);
      assert.ok(evaluate(unnamed.filter, {highway, name: ''}));
      assertFade(unnamed, 'line-opacity', trailCutoff + (glacier ? 0 : 1));
    }
  }
});

test('park and trail-service icons retain names, omit unnamed text, and use bundled glyphs', () => {
  const classes = [['poi-icons', ['trailhead', 'campsite']], ['poi-icons-access', ['parking', 'viewpoint', 'waterfall']],
    ['poi-icons-services', ['lodge', 'shelter', 'visitor_center', 'ranger_station', 'toilets', 'drinking_water', 'outdoor_shop']]];
  for (const [region, style] of Object.entries(styles)) {
    for (const [[id, supported], cutoff] of classes.map((entry, i) => [entry, region === 'tahoe' ? 11.5 + i : 11])) {
      const poi = layer(style, id);
      assert.equal(poi['source-layer'], 'place');
      assert.deepEqual(poi.layout['text-font'], ['Noto Sans Regular']);
      for (const poi_class of supported) assert.ok(evaluate(poi.filter, {poi_class}));
      assert.ok(evaluate(poi.filter, {kind: supported[0]}), 'older tiles fall back to kind');
      assert.equal(evaluate(poi.filter, {poi_class: 'unrelated'}), false);
      assert.equal(evaluate(poi.layout['text-field'], {}), '');
      assert.equal(evaluate(poi.layout['text-field'], {name: 'Ranger station'}), 'Ranger station');
      assertFade(poi, 'text-opacity', cutoff);
    }
    for (const item of style.layers.filter(candidate => candidate.type === 'symbol')) {
      const text = JSON.stringify(item.layout['text-field']);
      assert.doesNotMatch(text, /◉|⌂/);
      assert.doesNotMatch(text, /\["zoom"\]/, 'text-field cannot nest zoom inside a label expression');
    }
    const peaks = layer(style, 'peak-symbols-elevation');
    assert.equal(peaks.minzoom, 13);
    assertFade(peaks, 'text-opacity', 13);
    for (const unit of ['ft', 'm']) {
      const unitLayers = JSON.parse(vm.runInNewContext(`${source}
        JSON.stringify(TrailMapCartography.layers(region, {elevationUnit: unit}))`, {region, unit}));
      const unitPeaks = layer({layers: unitLayers}, 'peak-symbols-elevation');
      const factor = unit === 'm' ? 1 : 3.28084;
      const expectedValue = Math.round(100 * factor);
      assert.equal(evaluate(unitPeaks.layout['text-field'], {name: 'Peak', ele: 100}, 'Point'),
        `Peak · ${expectedValue} ${unit}`, `${region} peak elevation evaluates in ${unit}`);
    }
  }
});

const trailTiers = [['trail-labels-merged', 'z14', 10], ['trail-labels-z15', 'z15', 14.5],
  ['trail-labels-fallback', 'fallback', 15.5]];

const significantClasses = ['primary', 'wilderness', 'state-park'];

test('boundary stroke and named line labels filter out local boundaries', () => {
  for (const style of Object.values(styles)) {
    const stroke = layer(style, 'boundary-cartography-line');
    const parkStroke = layer(style, 'boundary-cartography-line-park');
    const label = layer(style, 'boundary-cartography-labels');
    const strokes = [stroke, parkStroke];
    const visible = properties => strokes.some(item => evaluate(item.filter, properties));
    assert.equal(stroke.source, 'cartography-boundaries');
    assert.equal(parkStroke.source, stroke.source);
    assert.equal(label.source, stroke.source);
    assert.equal(label.layout['symbol-placement'], 'line');
    for (const boundary_class of [...significantClasses, 'local']) {
      const properties = {name: 'Park boundary', boundary_class};
      assert.equal(visible(properties), boundary_class !== 'local');
      assert.equal(evaluate(label.filter, properties), boundary_class !== 'local');
    }
    assert.ok(visible({}), 'legacy sidecars do not require boundary_class');
    assert.ok(evaluate(parkStroke.filter, {boundary_class: 'primary', agency: 'National Park Service'}));
    assert.equal(evaluate(stroke.filter, {boundary_class: 'primary', agency: 'National Park Service'}), false);
    assert.deepEqual(parkStroke.paint['line-width'].slice(3), [7, 1.8, 10, 1.55, 13, .9, 15, .75]);
    assert.equal(evaluate(label.filter, {boundary_class: 'primary', name: ''}), false);
    assertFade(stroke, 'line-opacity', 6.7);
    assertFade(label, 'text-opacity', 7.2);
  }
});

test('trail name and ref tiers match sidecar metadata, with a base-tile overview as fallback', () => {
  for (const style of Object.values(styles)) {
    const fallback = layer(style, 'trail-labels-overview');
    assert.equal(fallback.source, 'region-base');
    assert.equal(fallback['source-layer'], 'transportation');
    assert.ok(evaluate(fallback.filter, {highway: 'path', name: 'Local trail'}));
    assert.equal(evaluate(fallback.filter, {highway: 'path'}), false);
    assert.equal(evaluate(fallback.filter, {highway: 'primary', name: 'Highway'}), false);
    assert.equal(evaluate(fallback.layout['text-field'], {name: 'Local trail'}), 'Local trail');
    assertFade(fallback, 'text-opacity', 10.5);
    for (const [id, label_tier, cutoff] of trailTiers) {
      const trail = layer(style, id);
      assert.equal(trail.source, 'cartography-trails');
      assert.equal(trail.layout['symbol-placement'], 'line');
      assert.ok(evaluate(trail.filter, {ref: 'PCT', label_tier}));
      assert.equal(evaluate(trail.filter, {name: '', ref: '', label_tier}), false);
      assert.equal(evaluate(trail.filter, {name: 'Trail', label_tier: 'unexpected-tier'}), false);
      assert.equal(evaluate(trail.layout['text-field'], {ref: 'PCT'}), 'PCT');
      assert.equal(evaluate(trail.layout['text-field'], {name: 'Local trail', ref: 'PCT'}), 'Local trail');
      assertFade(trail, 'text-opacity', cutoff);
    }
    assert.ok(evaluate(layer(style, 'trail-labels-merged').filter, {name: 'Older sidecar trail'}));
  }
});

test('vegetation is beneath relief, while water, contours and line labels stay readable above it', () => {
  for (const style of Object.values(styles)) {
    const shade = layer(style, 'hillshade');
    const hillshade = style.layers.indexOf(shade);
    assert.equal(shade.type, 'hillshade');
    assert.equal(shade.source, 'region-terrain');
    assertFade(shade, 'hillshade-exaggeration', 6.2);
    for (const id of style.groups.vegetation) {
      assert.ok(style.layers.indexOf(layer(style, id)) < hillshade, `${id} is below hillshade`);
    }
    for (const kind of ['forest', 'scrub', 'meadow']) {
      const texture = layer(style, `landcover-texture-${kind}`);
      assert.equal(texture.paint['fill-pattern'], `pattern-vegetation-${kind}`);
      assertFade(texture, 'fill-opacity', 7.2);
    }
    for (const item of style.layers.filter(item => style.groups.water.includes(item.id) ||
      style.groups.contours.includes(item.id) || item.layout?.['symbol-placement'] === 'line')) {
      assert.ok(style.layers.indexOf(item) > hillshade, `${item.id} renders above hillshade`);
    }
  }
});

test('perennial river and stream flows are separated from intermittent flows and label tiers', () => {
  for (const [region, style] of Object.entries(styles)) {
    const flows = [['water-river', {waterway: 'river'}, 8], ['water-stream', {waterway: 'stream'}, 11],
      ['water-intermittent', {waterway: 'stream', intermittent: 'yes'}, 13]];
    for (const [id, properties, cutoff] of flows) {
      const item = layer(style, id);
      assert.equal(item['source-layer'], 'water');
      assert.deepEqual(flows.map(([candidate]) => evaluate(layer(style, candidate).filter, properties)),
        flows.map(([candidate]) => candidate === id));
      assert.equal(evaluate(item.filter, properties, 'Polygon'), false);
      assertFade(item, 'line-opacity', cutoff);
    }
    assert.ok(evaluate(layer(style, 'water-intermittent').filter, {waterway: 'ditch'}));
    assert.ok(layer(style, 'water-intermittent').paint['line-dasharray']);
    assert.ok(zoomValue(layer(style, 'water-river').paint['line-width'], 14) >
      zoomValue(layer(style, 'water-stream').paint['line-width'], 14));
    for (const [id, waterway, cutoff] of [
      ['water-line-labels', 'river', 8.5],
      ['water-line-labels-stream', 'stream', region === 'tahoe' ? 11 : 8.5]
    ]) {
      const label = layer(style, id);
      assert.equal(label.layout['symbol-placement'], 'line');
      assert.ok(evaluate(label.filter, {name: 'Creek', waterway}));
      assert.equal(evaluate(label.filter, {waterway}), false);
      assert.equal(evaluate(label.filter, {name: 'Creek', waterway, intermittent: 'yes'}), false);
      assertFade(label, 'text-opacity', cutoff);
    }
    const labels = style.layers.filter(item => item.id.startsWith('water-area-labels-'));
    const fills = style.layers.filter(item => item.id.startsWith('water-fill'));
    if (region === 'glacier') {
      assert.equal(labels.length, 2);
      const broad = layer(style, 'water-area-labels-glacier');
      const detail = layer(style, 'water-area-labels-glacier-detail');
      for (const properties of [
        {name: 'Lake', water: 'lake'},
        {'NHD:GNIS_Name': 'Federal Lake', 'NHD:FCode': '39009', water: 'unknown'}
      ]) {
        assert.equal(evaluate(broad.filter, properties, 'Polygon'), true);
        assert.equal(evaluate(detail.filter, properties, 'Polygon'), false);
      }
      for (const properties of [
        {name: 'Pond', water: 'pond'},
        {name: 'Wetland', water: 'wetland'}
      ]) {
        assert.equal(evaluate(broad.filter, properties, 'Polygon'), false);
        assert.equal(evaluate(detail.filter, properties, 'Polygon'), true);
      }
      assert.equal(evaluate(broad.layout['text-field'], {'NHD:GNIS_Name': 'Federal Lake'}), 'Federal Lake');
      assert.equal(evaluate(broad.filter, {water: 'lake'}, 'Polygon'), false);
      assertFade(broad, 'text-opacity', 7.8);
      assert.ok(zoomValue(broad.paint['text-opacity'], 8.4) >= .8);
      assertFade(detail, 'text-opacity', 13);
    } else {
      assert.equal(labels.length, 5);
      for (const [i, [rank, tier, cutoff]] of [
        [99, 'major', 6], [100, 'major', 8], [1000, 'medium', 10], [10000, 'minor', 12], [50000, 'minor', 13]
      ].entries()) {
        const properties = {name: 'Lake', label_rank: rank, label_tier: tier};
        assert.deepEqual(fills.filter(item => evaluate(item.filter, properties, 'Polygon')), [fills[i]]);
        assertFade(fills[i], 'fill-opacity', cutoff);
        assert.deepEqual(labels.filter(item => evaluate(item.filter, properties, 'Polygon')), [labels[i]]);
        assert.equal(evaluate(labels[i].filter, {...properties, name: ''}, 'Polygon'), false);
        assert.equal(evaluate(labels[i].layout['text-field'], properties), 'Lake');
        if (cutoff === 8 || cutoff === 10) {
          assert.equal(labels[i].minzoom, cutoff);
          assert.ok(zoomValue(labels[i].paint['text-opacity'], cutoff) >= .65);
        } else {
          assertFade(labels[i], 'text-opacity', cutoff);
        }
      }
    }
  }
});

test('the shared background and mask cut out exactly the advertised coverage footprint', () => {
  for (const [region, style] of Object.entries(styles)) {
    const {west, south, east, north} = fixtures.footprints[region];
    assert.deepEqual(fixtures.regions[region].footprint, [west, south, east, north]);
    assert.equal(style.mask.type, 'Feature');
    assert.equal(style.mask.geometry.type, 'Polygon');
    const [exterior, hole, ...extra] = style.mask.geometry.coordinates;
    assert.equal(extra.length, 0);
    assert.deepEqual(exterior, [[-179.9, -85], [179.9, -85], [179.9, 85], [-179.9, 85], [-179.9, -85]]);
    assert.deepEqual(hole, [[west, south], [west, north], [east, north], [east, south], [west, south]]);
    assert.deepEqual(style.background.slice(0, 3), ['interpolate', ['linear'], ['zoom']]);
    assert.notEqual(style.background[4], style.background.at(-1), 'background changes color with zoom');
  }
});

for (const [region, directory] of [['tahoe', 'TahoeDevelopment'], ['glacier', 'GlacierNationalPark']]) {
  test(`${region} optional cartography sidecars match the pack and feed the shared layers`, t => {
    const pack = path.join(root, 'TrailMap', directory);
    const manifest = JSON.parse(fs.readFileSync(path.join(pack, 'manifest.json')));
    const artifact = manifest.artifacts.find(item => item.id === 'cartography');
    assert.ok(artifact, `${region} declares its sidecar`);
    assert.equal(artifact.required, false);
    assert.equal(artifact.filename, `cartography-${region}.json`);
    const bounds = fixtures.footprints[region];
    const manifestCoverage = Array.isArray(manifest.coverage)
      ? manifest.coverage
      : [manifest.coverage.west, manifest.coverage.south, manifest.coverage.east, manifest.coverage.north];
    assert.deepEqual(manifestCoverage, [bounds.west, bounds.south, bounds.east, bounds.north]);
    const files = [pack, path.join(root, 'data-pipeline/build/tahoe-cartography'),
      ...(region === 'glacier' ? [path.join(root, 'data-pipeline/build/glacier')] : [])]
      .map(dir => path.join(dir, artifact.filename)).filter(file => fs.existsSync(file));
    if (!files.length) return t.skip('optional sidecar not installed or built');
    const {west, south, east, north} = bounds;
    const covered = ([lon, lat]) =>
      Number.isFinite(lon) && lon >= west && lon <= east && Number.isFinite(lat) && lat >= south && lat <= north;
    const style = styles[region];
    const stroke = layer(style, 'boundary-cartography-line');
    const parkStroke = layer(style, 'boundary-cartography-line-park');
    const label = layer(style, 'boundary-cartography-labels');
    for (const file of files) {
      const bytes = fs.readFileSync(file);
      for (const size of [artifact.bytes, artifact.installedBytes, artifact.downloadBytes]) {
        assert.equal(bytes.length, size, `${file} byte count`);
      }
      assert.equal(crypto.createHash('sha256').update(bytes).digest('hex'), artifact.sha256, `${file} checksum`);
      const data = JSON.parse(bytes);
      for (const collection of [data.trails, data.boundaries]) {
        assert.equal(collection.type, 'FeatureCollection');
        assert.ok(collection.features.length > 0);
        for (const feature of collection.features) {
          assert.equal(feature.type, 'Feature');
          assert.equal(feature.geometry.type, 'LineString');
          assert.ok(feature.geometry.coordinates.length >= 2 && feature.geometry.coordinates.every(covered),
            `${file}: ${feature.properties.name} stays inside coverage`);
        }
      }
      const seenTiers = new Set();
      for (const {properties} of data.trails.features) {
        const matches = trailTiers.filter(([id]) => evaluate(layer(style, id).filter, properties));
        assert.deepEqual(matches.map(([, tier]) => tier), [properties.label_tier]);
        seenTiers.add(properties.label_tier);
      }
      assert.deepEqual(seenTiers, new Set(trailTiers.map(([, tier]) => tier)));
      for (const {properties} of data.boundaries.features) {
        const significant = significantClasses.includes(properties.boundary_class);
        assert.equal(evaluate(stroke.filter, properties) || evaluate(parkStroke.filter, properties), significant);
        assert.equal(evaluate(label.filter, properties), significant && !!properties.name);
      }
      assert.ok(data.search.length > 0 && data.search.every(hit => hit.name && covered(hit.coordinate)),
        `${file}: named search hits stay inside coverage`);
    }
  });
}

test('region installation keeps PMTiles, contours and base labels working when the optional sidecar is missing', async () => {
  const registry = app.slice(app.indexOf('const regions ='), app.indexOf('function footprintRing'));
  const integration = app.slice(app.indexOf('const mapLayerPrefs='), app.indexOf('const layerMenu='));
  const sources = new Map();
  const layers = new Map();
  const requests = [];
  const map = {
    addSource(id, spec) {
      assert.ok(!sources.has(id), `removes the old ${id} source before a region switch`);
      sources.set(id, {...spec, setData(data) { this.data = data; }});
    },
    getSource: id => sources.get(id),
    removeSource: id => sources.delete(id),
    addLayer(item) {
      assert.ok(!layers.has(item.id), `removes the old ${item.id} layer before a region switch`);
      assert.ok(sources.has(item.source), `registers ${item.source} before adding ${item.id}`);
      layers.set(item.id, item);
    },
    getLayer: id => layers.get(id),
    removeLayer: id => layers.delete(id),
    setLayoutProperty(id, key, value) {
      const item = layers.get(id);
      item.layout = {...item.layout, [key]: value};
    }
  };
  const overlay = {trails: {type: 'FeatureCollection', features: []}, boundaries: {type: 'FeatureCollection', features: []}, search: []};
  const runner = vm.runInNewContext(`${source}\n${registry}\n${integration}
    let selectedRegion;
    ({
      install(id) { selectedRegion = regions.find(region => region.id === id); installCartography(selectedRegion); },
      setPreferences(contours, labels) { Object.assign(mapLayerPrefs, {contours, labels}); Object.assign(cartographyLayerPrefs, {contours, labels}); updateCartographyVector(); }
    })`, {
    map, location: {origin: 'http://localhost'}, localStorage: {getItem: () => null},
    fetch: async url => {
      requests.push(url);
      if (url === '/pack/cartography-glacier.json') return {ok: true, json: async () => overlay};
      return {ok: false, status: 404};
    }
  });
  const visibility = id => layers.get(id)?.layout?.visibility;
  const settled = () => new Promise(resolve => setImmediate(resolve));
  runner.install('tahoe');
  await settled();
  assert.equal(sources.get('region-base').url, 'pmtiles://http://localhost/pack/base.pmtiles');
  assert.equal(sources.get('region-contours').url, 'pmtiles://http://localhost/pack/contours.pmtiles');
  assert.equal(sources.get('cartography-trails').data.features.length, 0);
  const fallback = layers.get('trail-labels-base-fallback');
  assert.equal(fallback.source, 'region-base');
  assert.equal(fallback['source-layer'], 'transportation');
  assert.ok(evaluate(fallback.filter, {name: 'Trail', highway: 'path'}));
  assert.ok(evaluate(fallback.filter, {name: 'Trail', highway: 'cycleway'}));
  assert.equal(fallback.minzoom, 14.2);
  assert.equal(visibility(fallback.id), 'visible');
  assert.equal(visibility('trail-labels-overview'), 'visible');
  assert.equal(visibility('contours-index'), 'visible');
  runner.setPreferences(false, false);
  assert.equal(visibility(fallback.id), 'none');
  assert.equal(visibility('contours-index'), 'none');
  assert.equal(visibility('road-major'), 'visible');
  runner.setPreferences(true, true);
  runner.install('glacier');
  await settled();
  assert.equal(sources.get('region-base').url, 'pmtiles://http://localhost/pack/glacier-national-park-base.pmtiles');
  assert.equal(sources.get('region-contours').url, 'pmtiles://http://localhost/pack/glacier-contours.pmtiles');
  assert.equal(sources.get('cartography-trails').data, overlay.trails);
  assert.equal(sources.get('cartography-boundaries').data, overlay.boundaries);
  assert.equal(visibility(fallback.id), 'none');
  assert.equal(visibility('trail-labels-merged'), 'visible');
  assert.deepEqual(JSON.parse(JSON.stringify(sources.get('offline-footprint').data)), styles.glacier.mask);
  assert.equal(layers.get('offline-footprint-mask').source, 'offline-footprint');
  assert.deepEqual(requests, ['/pack/cartography-tahoe.json', '/pack/cartography-glacier.json']);
});

test('stable local preview URL never needs a manual script cache-buster', () => {
  assert.match(html, /<script src="\.\/app\.js"><\/script>/);
  assert.doesNotMatch(html, /app\.js\?v=/);
  assert.match(server, /path in \('\/', '\/index\.html'\)[\s\S]*'Cache-Control', 'no-store'/);
});

test('elevation labels follow the independent display unit in both unit-bearing layers', () => {
  for (const region of ['tahoe', 'glacier']) {
    for (const unit of ['ft', 'm']) {
      const layers = JSON.parse(vm.runInNewContext(`${source}
        JSON.stringify(TrailMapCartography.layers(region, {elevationUnit: unit}))`, {region, unit}));
      const contour = layers.find(item => item.id === 'contour-labels-index');
      const peak = layers.find(item => item.id === 'peak-symbols-elevation');
      assert.ok(contour && peak, `${region} exposes both unit-bearing layers`);
      const factor = unit === 'm' ? 1 : 3.28084;
      const expectedValue = Math.round(100 * factor);
      assert.equal(evaluate(contour.layout['text-field'], {elevation_m: 100}, 'LineString'),
        `${expectedValue} ${unit}`, `${region} contour label evaluates in ${unit}`);
      assert.equal(evaluate(peak.layout['text-field'], {name: 'Peak', ele: 100}, 'Point'),
        `Peak · ${expectedValue} ${unit}`, `${region} peak label evaluates in ${unit}`);

      // Runtime relayout reuses exactly the same shared expressions as style
      // construction, so there is no divergence between seeded and updated labels.
      const helpers = JSON.parse(vm.runInNewContext(`${source}
        JSON.stringify({contour: TrailMapCartography.contourElevationField(unit),
          peak: TrailMapCartography.peakElevationField(unit)})`, {unit}));
      assert.deepEqual(helpers.contour, contour.layout['text-field']);
      assert.deepEqual(helpers.peak, peak.layout['text-field']);
    }
  }
});
