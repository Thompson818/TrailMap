const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {join} = require('node:path');
const {runInNewContext} = require('node:vm');
const lab = join(__dirname, '../web/terrain-lab');
const protocol = require(join(lab, 'compare-protocol.js'));
const {READY, CAMERA, SETTINGS, MAP_STYLES, connectLab, parseSnapshot, readMessage, sameCamera} = protocol;
const origin = 'http://127.0.0.1:4174';
const initialCamera = {center: [-120.18, 38.93], zoom: 11.4, bearing: 0, pitch: 0};
const camera = {center: [-113.42, 48.7], zoom: 13.25, bearing: -30, pitch: 47};
const baseline = {region: 'tahoe', terrain: false, hillshadeIntensity: null};
const variant = {region: 'glacier', terrain: true, hillshadeIntensity: 0};
const snapshot = {schemaVersion: 1, viewport: {width: 390, height: 844}, camera, variants: {a: baseline, b: variant}};

test('v1 snapshots round trip with or without the candidate slot and accept a mesh in A', () => {
  assert.deepEqual(parseSnapshot(JSON.stringify(snapshot)), snapshot);
  const candidate = {...snapshot, variants: {
    a: {...baseline, terrain: true}, b: {...variant, artifactSet: 'candidate'}
  }};
  assert.deepEqual(parseSnapshot(JSON.stringify(candidate)), candidate);
  assert.throws(() => parseSnapshot('{'), SyntaxError);
});

test('snapshot rejects unsupported versions, shapes, types, ranges and changes to the baseline', () => {
  const invalid = [
    {...snapshot, schemaVersion: 2}, {...snapshot, schemaVersion: '1'}, {...snapshot, extra: true},
    {...snapshot, viewport: {width: '390', height: 844}}, {...snapshot, viewport: {width: 390.5, height: 844}},
    {...snapshot, viewport: {width: 390, height: 10000}},
    ...[{center: [181, 0]}, {center: [-113, 89]}, {center: [0, 1, 2]}, {zoom: '14'},
      {bearing: -181}, {pitch: 56}, {padding: []}].map(change => ({...snapshot, camera: {...camera, ...change}})),
    ...[{region: 'shasta'}, {terrain: 1}, {hillshadeIntensity: -0.01}, {hillshadeIntensity: 1.01},
      {artifactSet: 'https://elsewhere.invalid'}, {artifactSet: 'baseline'}, {artifactSet: null},
      {hillshadeHighlight: 'bright'}, {hillshadeHighlight: true}, {hillshadeHighlight: 'muted '},
      {hillshadeShadow: 'dark'}, {hillshadeShadow: true}, {hillshadeShadow: 'Lifted'},
      {roadDetail: 'loud'}, {roadDetail: true}, {roadDetail: 'quiet '},
      {trailDetail: 'loud'}, {trailDetail: true}, {trailDetail: 'quiet '},
      {trackDetail: 'loud'}, {trackDetail: true}, {trackDetail: 'quiet '},
      {mapStyle: 'paper'}, {mapStyle: true}, {mapStyle: 'field-atlas '}, {mapStyle: 'classic-optimized '},
      {mapStyle: 'Classic-Optimized'}, {mapStyle: 'field-atlas-pro-plus'},
      {hillshadeIntensity: '0'}, {extra: true}].map(change => ({...snapshot, variants: {a: baseline, b: {...variant, ...change}}})),
    {...snapshot, variants: {a: {...baseline, artifactSet: 'candidate'}, b: variant}},
    {...snapshot, variants: {a: {...baseline, hillshadeHighlight: 'muted'}, b: variant}},
    {...snapshot, variants: {a: {...baseline, roadDetail: 'quiet'}, b: {...variant, roadDetail: 'quiet'}}},
    {...snapshot, variants: {a: {...baseline, trailDetail: 'quiet'}, b: {...variant, trailDetail: 'quiet'}}},
    {...snapshot, variants: {a: {...baseline, trackDetail: 'quiet'}, b: {...variant, trackDetail: 'quiet'}}},
    {...snapshot, variants: {a: {...baseline, hillshadeShadow: 'lifted'}, b: {...variant, hillshadeShadow: 'lifted'}}},
    {...snapshot, variants: {a: {...baseline, hillshadeIntensity: 0.35}, b: {...variant, hillshadeIntensity: 0.5, hillshadeShadow: 'lifted'}}},
    {...snapshot, variants: {a: {...baseline, hillshadeIntensity: 0.35}, b: {...variant, hillshadeIntensity: 0.35}}},
    {...snapshot, variants: {a: {...baseline, hillshadeIntensity: 0.45}, b: variant}},
    {...snapshot, variants: {a: baseline, b: null}}
  ];
  for (const entry of invalid) assert.throws(() => parseSnapshot(JSON.stringify(entry)), JSON.stringify(entry));
});

test('muted hillshade highlight round trips as a B-only opt-in with identical intensities', () => {
  const muted = {...snapshot, variants: {
    a: baseline,
    b: {...variant, hillshadeIntensity: null, hillshadeHighlight: 'muted'}
  }};
  const parsed = parseSnapshot(JSON.stringify(muted));
  assert.deepEqual(parsed, muted);
  assert.equal(parsed.variants.a.hillshadeIntensity, parsed.variants.b.hillshadeIntensity);
  assert.equal(parsed.variants.b.hillshadeHighlight, 'muted');
  const source = {};
  const message = readMessage({origin, source, data: {type: SETTINGS, settings: muted.variants.b}}, origin, source);
  assert.equal(message.settings.hillshadeHighlight, 'muted');
  assert.equal(readMessage({origin, source, data: {type: SETTINGS, settings: {...muted.variants.b, hillshadeHighlight: 'bright'}}}, origin, source), null);
});

test('lifted hillshade shadow round trips only as a matched-intensity pair with B carrying the knob', () => {
  const lifted = {...snapshot, variants: {
    a: {...baseline, hillshadeIntensity: 0.35},
    b: {...variant, hillshadeIntensity: 0.35, hillshadeShadow: 'lifted'}
  }};
  const parsed = parseSnapshot(JSON.stringify(lifted));
  assert.deepEqual(parsed, lifted);
  assert.equal(parsed.variants.a.hillshadeIntensity, parsed.variants.b.hillshadeIntensity);
  assert.equal(parsed.variants.b.hillshadeShadow, 'lifted');
  // A may still keep the null baseline intensity when B carries the lifted shadow.
  const baselineA = {...snapshot, variants: {a: baseline, b: {...variant, hillshadeShadow: 'lifted'}}};
  assert.deepEqual(parseSnapshot(JSON.stringify(baselineA)), baselineA);
  const source = {};
  const message = readMessage({origin, source, data: {type: SETTINGS, settings: lifted.variants.b}}, origin, source);
  assert.equal(message.settings.hillshadeShadow, 'lifted');
  assert.equal(readMessage({origin, source, data: {type: SETTINGS, settings: {...lifted.variants.b, hillshadeShadow: 'dark'}}}, origin, source), null);
});

test('quiet road detail round trips as a B-only opt-in', () => {
  const quiet = {...snapshot, variants: {a: baseline, b: {...variant, roadDetail: 'quiet'}}};
  assert.deepEqual(parseSnapshot(JSON.stringify(quiet)), quiet);
  assert.equal(parseSnapshot(JSON.stringify(quiet)).variants.b.roadDetail, 'quiet');
  const source = {};
  const message = readMessage({origin, source, data: {type: SETTINGS, settings: quiet.variants.b}}, origin, source);
  assert.equal(message.settings.roadDetail, 'quiet');
  assert.equal(readMessage({origin, source, data: {type: SETTINGS, settings: {...quiet.variants.b, roadDetail: 'loud'}}}, origin, source), null);
});

test('quiet trail detail round trips as a B-only opt-in', () => {
  const quiet = {...snapshot, variants: {a: baseline, b: {...variant, trailDetail: 'quiet'}}};
  assert.deepEqual(parseSnapshot(JSON.stringify(quiet)), quiet);
  const source = {};
  const message = readMessage({origin, source, data: {type: SETTINGS, settings: quiet.variants.b}}, origin, source);
  assert.equal(message.settings.trailDetail, 'quiet');
  assert.equal(readMessage({origin, source, data: {type: SETTINGS, settings: {...quiet.variants.b, trailDetail: 'loud'}}}, origin, source), null);
});

test('quiet track detail round trips as a B-only opt-in alongside quiet roads', () => {
  const quiet = {...snapshot, variants: {a: baseline, b: {...variant, roadDetail: 'quiet', trackDetail: 'quiet'}}};
  assert.deepEqual(parseSnapshot(JSON.stringify(quiet)), quiet);
  const source = {};
  const message = readMessage({origin, source, data: {type: SETTINGS, settings: quiet.variants.b}}, origin, source);
  assert.equal(message.settings.trackDetail, 'quiet');
  assert.equal(message.settings.roadDetail, 'quiet');
  assert.equal(readMessage({origin, source, data: {type: SETTINGS, settings: {...quiet.variants.b, trackDetail: 'loud'}}}, origin, source), null);
});

test('line-identity and label probes round trip as B-only opt-ins with strict values', () => {
  const probed = {...snapshot, variants: {a: baseline, b: {...variant,
    roadDetail: 'zoomfade-fast', trackDetail: 'zoomfade-fast', roadTone: 'muted',
    roadColor: 'steel', trailLine: 'dashed', labelFade: 'defer',
    labelColor: 'cool-white', labelCrisp: 'strong'}}};
  assert.deepEqual(parseSnapshot(JSON.stringify(probed)), probed);
  const source = {};
  const message = readMessage({origin, source, data: {type: SETTINGS, settings: probed.variants.b}}, origin, source);
  assert.equal(message.settings.roadDetail, 'zoomfade-fast');
  assert.equal(message.settings.roadTone, 'muted');
  assert.equal(message.settings.roadColor, 'steel');
  assert.equal(message.settings.trailLine, 'dashed');
  assert.equal(message.settings.labelFade, 'defer');
  assert.equal(message.settings.labelColor, 'cool-white');
  assert.equal(message.settings.labelCrisp, 'strong');
  for (const invalid of [
    {...probed.variants.b, roadDetail: 'zoomfade-fast '},
    {...probed.variants.b, roadTone: 'loud'},
    {...probed.variants.b, roadColor: 'red'},
    {...probed.variants.b, trailLine: 'dotted'},
    {...probed.variants.b, labelFade: 'never'},
    {...probed.variants.b, labelColor: 'beige'},
    {...probed.variants.b, labelCrisp: 'extra'}
  ]) {
    assert.equal(readMessage({origin, source, data: {type: SETTINGS, settings: invalid}}, origin, source), null);
  }
  // A must not carry the opt-in probes: the comparison requires a shared baseline.
  for (const key of ['roadDetail', 'trackDetail', 'roadTone', 'roadColor', 'trailLine', 'labelFade', 'labelColor', 'labelCrisp']) {
    const aProbed = {...probed, variants: {a: {...baseline, [key]: probed.variants.b[key]}, b: probed.variants.b}};
    assert.throws(() => parseSnapshot(JSON.stringify(aProbed)));
  }
});

test('mapStyle round trips on both arms as a paired style-system comparison', () => {
  const styled = {...snapshot, variants: {
    a: {...baseline, mapStyle: 'field-atlas'},
    b: {...variant, mapStyle: 'night-signal'}
  }};
  assert.deepEqual(parseSnapshot(JSON.stringify(styled)), styled);
  assert.equal(parseSnapshot(JSON.stringify(styled)).variants.a.mapStyle, 'field-atlas');
  const source = {};
  for (const arm of ['a', 'b']) {
    const message = readMessage({origin, source, data: {type: SETTINGS, settings: styled.variants[arm]}}, origin, source);
    assert.equal(message.settings.mapStyle, styled.variants[arm].mapStyle);
  }
  assert.equal(readMessage({origin, source, data: {type: SETTINGS, settings: {...styled.variants.b, mapStyle: 'paper'}}}, origin, source), null);
  for (const id of ['field-atlas-depth', 'night-signal-native', 'alpine-blueprint', 'classic-optimized', 'classic-inverted', 'field-atlas-pro']) {
    const revised = {...snapshot, variants: {a: {...baseline, mapStyle: 'field-atlas-depth'}, b: {...variant, mapStyle: id}}};
    assert.deepEqual(parseSnapshot(JSON.stringify(revised)), revised);
    const message = readMessage({origin, source, data: {type: SETTINGS, settings: revised.variants.b}}, origin, source);
    assert.equal(message.settings.mapStyle, id);
  }
});

test('manual controls expose every compare-style theme through the protocol allowlist', () => {
  const comparison = readFileSync(join(lab, 'compare.html'), 'utf8');
  const selects = [...comparison.matchAll(/<select id="map-style-[ab]"[\s\S]*?<\/select>/g)].map(([block]) => block);
  assert.equal(selects.length, 2);
  for (const block of selects) {
    assert.match(block, /aria-label="[AB] panel theme"/);
    assert.match(block, /aria-describedby="theme-help"/);
    assert.ok(block.includes('value=""'), 'expected the no-override default choice');
    for (const id of MAP_STYLES) assert.ok(block.includes(`value="${id}"`), `missing ${id}`);
  }
  const compareStyleIds = Array.from(runInNewContext(
    `${readFileSync(join(lab, 'compare-style.js'), 'utf8')}\nObject.keys(compareStyles)`, {}
  ));
  assert.deepEqual([...MAP_STYLES].sort(), compareStyleIds.sort());
});

test('ultralight no-terrain round trips as a strict no-DEM pair at state-scale zoom', () => {
  const overviewCamera = {...camera, center: [-120.18, 38.93], zoom: 5.4, pitch: 0};
  const ultralight = {...snapshot, camera: overviewCamera, variants: {
    a: {...baseline, mapStyle: 'field-atlas-pro'},
    b: {...baseline, hillshadeIntensity: 0, mapStyle: 'ultralight-no-terrain'}
  }};
  assert.deepEqual(parseSnapshot(JSON.stringify(ultralight)), ultralight);
  const source = {};
  const message = readMessage({origin, source, data: {type: SETTINGS, settings: ultralight.variants.b}}, origin, source);
  assert.equal(message.settings.mapStyle, 'ultralight-no-terrain');
  assert.equal(message.settings.terrain, false);
  assert.equal(message.settings.hillshadeIntensity, 0);
  for (const invalid of [
    {...ultralight.variants.b, terrain: true},
    {...ultralight.variants.b, hillshadeIntensity: null},
    {...ultralight.variants.b, hillshadeIntensity: 0.2}
  ]) {
    assert.equal(readMessage({origin, source, data: {type: SETTINGS, settings: invalid}}, origin, source), null);
    assert.throws(() => parseSnapshot(JSON.stringify({...ultralight, variants: {a: ultralight.variants.a, b: invalid}})));
  }
});

test('README ultralight snapshot is an importable strict no-DEM comparison', () => {
  const readme = readFileSync(join(lab, 'README.md'), 'utf8');
  const block = readme.match(/```json\r?\n([\s\S]*?)\r?\n```/);
  assert.ok(block, 'expected a documented JSON comparison snapshot');
  const documented = parseSnapshot(block[1]);
  assert.equal(documented.variants.a.mapStyle, 'field-atlas-pro');
  assert.equal(documented.variants.b.mapStyle, 'ultralight-no-terrain');
  assert.equal(documented.variants.b.terrain, false);
  assert.equal(documented.variants.b.hillshadeIntensity, 0);
  assert.equal(documented.camera.zoom, 8.8);
});

test('messages require the configured origin, expected source, and the exact contract', () => {
  const source = {};
  const event = {origin, source, data: {type: CAMERA, camera}};
  assert.equal(readMessage(event, origin, source), event.data);
  assert.equal(readMessage({...event, origin: 'https://elsewhere.invalid'}, origin, source), null);
  assert.equal(readMessage(event, origin, {}), null);
  assert.equal(readMessage({...event, origin: 'null'}, 'null', source), null);
  assert.equal(readMessage({...event, data: {type: READY, camera}}, origin, source), null);
  assert.equal(readMessage({...event, data: {type: CAMERA, camera: {...camera, zoom: Infinity}}}, origin, source), null);
  assert.equal(readMessage({...event, data: {type: SETTINGS, settings: {...variant, hillshadeIntensity: NaN}}}, origin, source), null);
  assert.equal(readMessage({...event, data: {type: SETTINGS, settings: {...variant, artifactSet: '../shared'}}}, origin, source), null);
  assert.equal(readMessage({...event, data: {type: SETTINGS, settings: {...variant, artifactSet: 'candidate'}}}, origin, source).settings.artifactSet, 'candidate');
  assert.ok(sameCamera({...camera, bearing: 180}, {...camera, bearing: -180}));
});

test('embedded handoff, camera sync, settings and resize do not echo programmatic moves', () => {
  let handler, observer, move;
  let current = initialCamera;
  let jumps = 0, resizes = 0, settingsChanges = 0;
  let currentSettings = baseline;
  const messages = [], pending = [], container = {};
  const parent = {postMessage(data, target) { messages.push({data, target}); }};
  const host = {
    parent, location: {origin},
    requestAnimationFrame(callback) { pending.push(callback); },
    addEventListener(type, callback) { assert.equal(type, 'message'); handler = callback; },
    ResizeObserver: class {
      constructor(callback) { observer = callback; }
      observe(node) { assert.equal(node, container); }
    }
  };
  const map = {
    on(type, callback) { assert.equal(type, 'move'); move = callback; },
    getCenter() { return {lng: current.center[0], lat: current.center[1]}; },
    getZoom() { return current.zoom; },
    getBearing() { return current.bearing; },
    getPitch() { return current.pitch; },
    isMoving() { return false; },
    jumpTo(next) { jumps++; current = next; move(); },
    getContainer() { return container; },
    resize() { resizes++; move(); }
  };
  connectLab({host, map, initialSettings: baseline, applySettings(next, prev) {
    assert.deepEqual(prev, currentSettings);
    currentSettings = next;
    settingsChanges++;
    current = initialCamera; // A setting helper may move the map.
    move();
  }});
  const receive = data => handler({origin, source: parent, data});
  const flush = () => { while (pending.length) pending.shift()(); };
  assert.deepEqual(messages.splice(0), [{data: {type: READY}, target: origin}]);
  handler({origin, source: {}, data: {type: CAMERA, camera}});
  assert.equal(jumps, 0);
  current = {...initialCamera, zoom: 12};
  move(); // Local frame queued, but an incoming camera wins before the send.
  receive({type: CAMERA, camera});
  receive({type: CAMERA, camera: {...camera}});
  assert.equal(jumps, 1);
  receive({type: SETTINGS, settings: variant});
  receive({type: SETTINGS, settings: {...variant}});
  assert.equal(settingsChanges, 1);
  receive({type: SETTINGS, settings: {...variant, artifactSet: 'candidate'}});
  assert.equal(settingsChanges, 2);
  assert.equal(currentSettings.artifactSet, 'candidate');
  receive({type: SETTINGS, settings: {...variant, artifactSet: 'candidate', mapStyle: 'classic-optimized'}});
  receive({type: SETTINGS, settings: {...variant, artifactSet: 'candidate', mapStyle: 'classic-optimized'}});
  assert.equal(settingsChanges, 3);
  assert.equal(currentSettings.mapStyle, 'classic-optimized');
  assert.ok(sameCamera(current, camera));
  observer();
  assert.equal(resizes, 1);
  flush();
  assert.deepEqual(messages, []);
  current = {...camera, zoom: 14};
  move();
  move();
  flush();
  assert.equal(messages.length, 1);
  assert.equal(messages[0].target, origin);
  assert.equal(messages[0].data.type, CAMERA);
  assert.ok(sameCamera(messages[0].data.camera, current));
});

test('comparison drives real Lab iframe URLs, relays only between ready peers and restores validated state', () => {
  const elements = new Map();
  const posted = [];
  const el = id => {
    if (!elements.has(id)) elements.set(id, {
      value: '', contentWindow: {postMessage(data, target) { posted.push({id, type: data.type, target}); }}
    });
    return elements.get(id);
  };
  let listener;
  const css = new Map();
  runInNewContext(readFileSync(join(lab, 'compare.js'), 'utf8'), {
    TrailMapAB: protocol, location: {origin}, window: {addEventListener(_, callback) { listener = callback; }},
    document: {getElementById: el, documentElement: {style: {setProperty: (key, value) => css.set(key, value)}}},
    URLSearchParams
  });
  for (const id of ['panel-a', 'panel-b']) assert.equal(el(id).src, './index.html?compare=1');
  function receive(id, data, senderOrigin = origin) {
    listener({origin: senderOrigin, source: el(id).contentWindow, data});
  }
  receive('unrelated', {type: READY});
  receive('panel-a', {type: READY}, 'https://elsewhere.invalid');
  assert.equal(posted.length, 0);
  receive('panel-a', {type: READY});
  receive('panel-b', {type: READY});
  assert.deepEqual(posted.splice(0), ['panel-a', 'panel-b'].flatMap(id =>
    [SETTINGS, CAMERA].map(type => ({id, type, target: origin}))));
  receive('panel-b', {type: CAMERA, camera});
  receive('panel-a', {type: CAMERA, camera});
  assert.deepEqual(posted.splice(0), [{id: 'panel-a', type: CAMERA, target: origin}]);
  el('snapshot-json').value = JSON.stringify(snapshot);
  el('import').onclick();
  assert.equal(css.get('--map-width'), '390px');
  assert.equal(css.get('--map-height'), '844px');
  assert.equal(el('intensity-b').value, 0);
  assert.equal(el('terrain-b').checked, true);
  assert.equal(el('terrain-a').checked, false);
  assert.equal(el('artifact-b').value, '');
  assert.equal(posted.length, 4);
  posted.length = 0;
  el('snapshot-json').value = '{}';
  el('import').onclick();
  assert.deepEqual(posted, []);
  el('export').onclick();
  assert.deepEqual(JSON.parse(el('snapshot-json').value), snapshot);
  el('terrain-a').checked = true;
  el('terrain-a').onchange();
  el('artifact-b').value = 'candidate';
  el('artifact-b').onchange();
  assert.deepEqual(posted.splice(0), ['panel-a', 'panel-b'].flatMap(id =>
    [SETTINGS, CAMERA].map(type => ({id, type, target: origin}))));
  el('export').onclick();
  const exported = JSON.parse(el('snapshot-json').value);
  assert.deepEqual(exported.variants, {a: {...baseline, terrain: true}, b: {...variant, artifactSet: 'candidate'}});
  el('artifact-b').value = '';
  el('artifact-b').onchange();
  el('export').onclick();
  assert.deepEqual(JSON.parse(el('snapshot-json').value).variants.b, variant);
});

test('normal Lab links to comparison without a parallel map style', () => {
  const html = readFileSync(join(lab, 'index.html'), 'utf8');
  const app = readFileSync(join(lab, 'app.js'), 'utf8');
  const comparison = readFileSync(join(lab, 'compare.html'), 'utf8');
  assert.match(html, /href="\.\/compare\.html"/);
  assert.match(app, /get\('compare'\) === '1'/);
  assert.match(app, /compareHillshadeIntensity \?\? intensity/);
  assert.equal((comparison.match(/<iframe /g) || []).length, 2);
  assert.doesNotMatch(comparison, /maplibre|pmtiles/);
});

test('candidate URLs only affect the six local render sources in embedded Lab mode', () => {
  const app = readFileSync(join(lab, 'app.js'), 'utf8');
  const fn = app.match(/function regionalArtifactURL\(file\) \{[\s\S]*?\n\}/)[0];
  const files = [...app.matchAll(/url:regionalArtifactURL\('([^']+)'\)/g)].map(([, file]) => file);
  const hydroFiles = [...app.matchAll(/^    (?:base|terrain|contours): '([^']+\.pmtiles)',$/gm)].map(([, file]) => file);
  assert.deepEqual(files, ['base.pmtiles', 'terrain.pmtiles', 'contours.pmtiles']);
  assert.deepEqual(hydroFiles, [
    'glacier-national-park-base.pmtiles', 'glacier-terrain.pmtiles', 'glacier-contours.pmtiles',
    'santa-cruz-mountains-base.pmtiles', 'santa-cruz-mountains-terrain.pmtiles', 'santa-cruz-mountains-contours.pmtiles',
    'yosemite-national-park-base.pmtiles', 'yosemite-terrain.pmtiles', 'yosemite-contours.pmtiles']);
  for (const [labCompareMode, compareArtifactSet, folder] of [
    [true, 'candidate', 'compare-pack'], [true, undefined, 'pack'], [false, 'candidate', 'pack']
  ]) {
    const url = runInNewContext(`${fn}\nregionalArtifactURL('terrain.pmtiles')`, {
      labCompareMode, compareArtifactSet, location: {origin}
    });
    assert.equal(url, `pmtiles://${origin}/${folder}/terrain.pmtiles`);
  }
});

test('embedded Lab loads PMTiles metadata and closes absent raster tile requests', () => {
  const app = readFileSync(join(lab, 'app.js'), 'utf8');
  assert.match(app, /new pmtiles\.Protocol\(\{metadata:true\}\)/);
  assert.match(app, /response\?\.data===null/);
  assert.match(app, /raster tile is absent/);
});

function loadCompareHarness(search = '', washingtonConfig = null) {
  const elements = new Map();
  const posted = [];
  const settingsPosted = [];
  const el = id => {
    if (!elements.has(id)) elements.set(id, {
      value: '', textContent: '', checked: false, disabled: false, hidden: false,
      options: [], add(option) { this.options.push(option); },
      contentWindow: {postMessage(data, target) {
        posted.push({id, type: data.type, target});
        if (data.type === SETTINGS) settingsPosted.push({id, settings: {...data.settings}});
      }}
    });
    return elements.get(id);
  };
  let listener;
  const css = new Map();
  const context = {
    TrailMapAB: protocol,
    location: {origin, search},
    window: {addEventListener(_, callback) { listener = callback; }},
    document: {
      getElementById: el,
      createElement: tag => ({tag, children: [], append(...children) { this.children.push(...children); }}),
      documentElement: {style: {setProperty: (key, value) => css.set(key, value)}}
    },
    URLSearchParams,
    Option: function Option(text, value) { return {text, value}; }
  };
  if (washingtonConfig) {
    context.fetch = () => Promise.resolve({
      ok: true,
      json: () => Promise.resolve(washingtonConfig)
    });
  }
  runInNewContext(readFileSync(join(lab, 'compare.js'), 'utf8'), context);
  return {
    el, posted, settingsPosted, css, listener,
    receive(id, data, senderOrigin = origin) {
      listener({origin: senderOrigin, source: el(id).contentWindow, data});
    }
  };
}

test('manual per-panel theme selectors update settings messages and snapshots', () => {
  const harness = loadCompareHarness();
  harness.receive('panel-a', {type: READY});
  harness.receive('panel-b', {type: READY});
  harness.settingsPosted.length = 0;

  harness.el('map-style-a').value = 'field-atlas-pro';
  harness.el('map-style-a').onchange();
  harness.el('map-style-b').value = 'classic-inverted';
  harness.el('map-style-b').onchange();

  assert.deepEqual(harness.settingsPosted.map(({id, settings}) => ({id, mapStyle: settings.mapStyle})), [
    {id: 'panel-a', mapStyle: 'field-atlas-pro'},
    {id: 'panel-b', mapStyle: 'classic-inverted'}
  ]);
  harness.el('export').onclick();
  const exported = JSON.parse(harness.el('snapshot-json').value);
  assert.equal(exported.variants.a.mapStyle, 'field-atlas-pro');
  assert.equal(exported.variants.b.mapStyle, 'classic-inverted');
  assert.doesNotThrow(() => parseSnapshot(JSON.stringify(exported)));

  const messageCount = harness.settingsPosted.length;
  harness.el('map-style-a').value = 'paper';
  harness.el('map-style-a').onchange();
  assert.equal(harness.settingsPosted.length, messageCount);
  assert.equal(harness.el('map-style-a').value, 'field-atlas-pro');
  assert.match(harness.el('action-status').textContent, /Unknown map theme/);

  const imported = {...exported, variants: {
    a: {...exported.variants.a, mapStyle: 'classic-optimized'},
    b: {...exported.variants.b, mapStyle: 'field-atlas'}
  }};
  harness.el('snapshot-json').value = JSON.stringify(imported);
  harness.el('import').onclick();
  assert.equal(harness.el('map-style-a').value, 'classic-optimized');
  assert.equal(harness.el('map-style-b').value, 'field-atlas');
  assert.deepEqual(harness.settingsPosted.slice(-2).map(({id, settings}) => ({id, mapStyle: settings.mapStyle})), [
    {id: 'panel-a', mapStyle: 'classic-optimized'},
    {id: 'panel-b', mapStyle: 'field-atlas'}
  ]);
  harness.el('export').onclick();
  assert.deepEqual(JSON.parse(harness.el('snapshot-json').value), imported);
});

test('manual ultralight theme selection enforces the no-DEM contract on either panel', () => {
  const harness = loadCompareHarness();
  harness.receive('panel-a', {type: READY});
  harness.receive('panel-b', {type: READY});

  harness.el('terrain-b').checked = true;
  harness.el('terrain-b').onchange();
  harness.el('map-style-b').value = 'ultralight-no-terrain';
  harness.el('map-style-b').onchange();
  harness.el('export').onclick();
  let exported = JSON.parse(harness.el('snapshot-json').value);
  assert.equal(exported.variants.b.mapStyle, 'ultralight-no-terrain');
  assert.equal(exported.variants.b.terrain, false);
  assert.equal(exported.variants.b.hillshadeIntensity, 0);
  assert.equal(harness.el('terrain-b').disabled, true);
  assert.equal(harness.el('default-hillshade').disabled, true);
  assert.equal(harness.el('intensity-b').disabled, true);
  assert.doesNotThrow(() => parseSnapshot(JSON.stringify(exported)));
  assert.equal(harness.settingsPosted.at(-1).settings.mapStyle, 'ultralight-no-terrain');
  assert.equal(harness.settingsPosted.at(-1).settings.terrain, false);
  assert.equal(harness.settingsPosted.at(-1).settings.hillshadeIntensity, 0);

  harness.el('map-style-b').value = 'field-atlas';
  harness.el('map-style-b').onchange();
  harness.el('export').onclick();
  exported = JSON.parse(harness.el('snapshot-json').value);
  assert.equal(exported.variants.b.mapStyle, 'field-atlas');
  assert.equal(exported.variants.b.hillshadeIntensity, null);
  assert.equal(exported.variants.b.terrain, false);
  assert.equal(harness.el('terrain-b').disabled, false);
  assert.equal(harness.el('default-hillshade').disabled, false);
  assert.equal(harness.el('intensity-b').disabled, true);
  assert.doesNotThrow(() => parseSnapshot(JSON.stringify(exported)));

  harness.el('terrain-a').checked = true;
  harness.el('terrain-a').onchange();
  harness.el('map-style-a').value = 'ultralight-no-terrain';
  harness.el('map-style-a').onchange();
  harness.el('export').onclick();
  exported = JSON.parse(harness.el('snapshot-json').value);
  assert.equal(exported.variants.a.mapStyle, 'ultralight-no-terrain');
  assert.equal(exported.variants.a.terrain, false);
  assert.equal(exported.variants.a.hillshadeIntensity, 0);
  assert.equal(harness.el('terrain-a').disabled, true);
  assert.doesNotThrow(() => parseSnapshot(JSON.stringify(exported)));

  harness.el('map-style-a').value = '';
  harness.el('map-style-a').onchange();
  harness.el('export').onclick();
  exported = JSON.parse(harness.el('snapshot-json').value);
  assert.equal(Object.hasOwn(exported.variants.a, 'mapStyle'), false);
  assert.equal(Object.hasOwn(harness.settingsPosted.at(-1).settings, 'mapStyle'), false);
  assert.equal(exported.variants.a.hillshadeIntensity, null);
  assert.equal(harness.el('terrain-a').disabled, false);
  assert.doesNotThrow(() => parseSnapshot(JSON.stringify(exported)));
});

test('guided style synthesis modes pair the requested themes, prompts, headings and shared cameras', () => {
  for (const [mode, headingA, headingB, styleA, styleB, prompt] of [
    ['style-next', 'A - Field Atlas Pro', 'B - Classic Optimized', 'field-atlas-pro', 'classic-optimized',
      'Which map is easier to use for finding labels, peaks, campsites, and following hiking trails?'],
    ['style-invert', 'A - Classic Optimized', 'B - Classic Inverted', 'classic-optimized', 'classic-inverted',
      'Which terrain treatment makes elevation and trail lines easier to read?']
  ]) {
    const harness = loadCompareHarness(`?guided=${mode}`);
    assert.equal(harness.el('panel-a-heading').textContent, headingA);
    assert.equal(harness.el('panel-b-heading').textContent, headingB);
    assert.equal(harness.el('guided-prompt').textContent, prompt);
    harness.el('export').onclick();
    const exported = JSON.parse(harness.el('snapshot-json').value);
    assert.equal(exported.variants.a.mapStyle, styleA);
    assert.equal(exported.variants.b.mapStyle, styleB);
    assert.deepEqual(exported.camera, {center: [-120.18, 38.93], zoom: 11, bearing: 0, pitch: 0});
    assert.doesNotThrow(() => parseSnapshot(JSON.stringify(exported)));
  }
});

test('existing guided style-system modes keep their established pairings and headings', () => {
  const depth = loadCompareHarness('?guided=style-depth');
  assert.equal(depth.el('panel-a-heading').textContent, 'A - Field Atlas (Depth)');
  assert.equal(depth.el('panel-b-heading').textContent, 'B - Night Signal (iPhone Relief)');
  depth.el('export').onclick();
  const depthExport = JSON.parse(depth.el('snapshot-json').value);
  assert.equal(depthExport.variants.a.mapStyle, 'field-atlas-depth');
  assert.equal(depthExport.variants.b.mapStyle, 'night-signal-native');

  const alpine = loadCompareHarness('?guided=style-alpine');
  assert.equal(alpine.el('panel-a-heading').textContent, 'A - Field Atlas (Depth)');
  assert.equal(alpine.el('panel-b-heading').textContent, 'B - Alpine Blueprint');
  alpine.el('export').onclick();
  const alpineExport = JSON.parse(alpine.el('snapshot-json').value);
  assert.equal(alpineExport.variants.a.mapStyle, 'field-atlas-depth');
  assert.equal(alpineExport.variants.b.mapStyle, 'alpine-blueprint');
});

test('guided Washington defaults to Field Atlas Pro versus no-terrain and accepts manual theme overrides', async () => {
  const washingtonConfig = {
    camera: {center: [-120.8825, 47.273], zoom: 5.4},
    variants: [
      {id: 'washington-ultralight', name: 'Washington Ultralight'},
      {id: 'washington-ultralight-no-terrain', name: 'Washington Ultralight (No Terrain)'}
    ]
  };
  const harness = loadCompareHarness('?guided=washington-ultralight', washingtonConfig);
  await new Promise(resolve => setImmediate(resolve));

  assert.equal(harness.el('map-style-a').value, 'field-atlas-pro');
  assert.equal(harness.el('map-style-b').value, 'ultralight-no-terrain');
  harness.el('export').onclick();
  let exported = JSON.parse(harness.el('snapshot-json').value);
  assert.equal(exported.variants.a.region, 'washington-ultralight');
  assert.equal(exported.variants.a.mapStyle, 'field-atlas-pro');
  assert.equal(exported.variants.b.region, 'washington-ultralight-no-terrain');
  assert.equal(exported.variants.b.mapStyle, 'ultralight-no-terrain');
  assert.equal(exported.variants.b.terrain, false);
  assert.equal(exported.variants.b.hillshadeIntensity, 0);
  assert.doesNotThrow(() => parseSnapshot(JSON.stringify(exported)));

  harness.receive('panel-a', {type: READY});
  harness.receive('panel-b', {type: READY});
  harness.settingsPosted.length = 0;
  harness.el('map-style-a').value = 'classic-optimized';
  harness.el('map-style-a').onchange();
  harness.el('map-style-b').value = 'classic-inverted';
  harness.el('map-style-b').onchange();

  assert.deepEqual(harness.settingsPosted.map(({id, settings}) => ({id, mapStyle: settings.mapStyle})), [
    {id: 'panel-a', mapStyle: 'classic-optimized'},
    {id: 'panel-b', mapStyle: 'classic-inverted'}
  ]);
  harness.el('export').onclick();
  exported = JSON.parse(harness.el('snapshot-json').value);
  assert.equal(exported.variants.a.mapStyle, 'classic-optimized');
  assert.equal(exported.variants.b.mapStyle, 'classic-inverted');
  // The B pack itself has no DEM, so overriding its visual theme does not
  // re-enable terrain or hillshade data.
  assert.equal(exported.variants.b.terrain, false);
  assert.equal(exported.variants.b.hillshadeIntensity, 0);
  assert.doesNotThrow(() => parseSnapshot(JSON.stringify(exported)));
});

function cloneTestValue(value) {
  return value === undefined ? undefined : JSON.parse(JSON.stringify(value));
}

function createMockStyleMap(region, layers, baseVectorLayers) {
  const layerMap = new Map();
  const order = [];
  const images = new Map();
  const sources = new Map();
  for (const id of [`${region}-base`, `${region}-terrain`, `${region}-terrain-mask`]) sources.set(id, {id});
  if (baseVectorLayers) sources.get(`${region}-base`).vectorLayerIds = baseVectorLayers;
  const listeners = new Map();
  const calls = {addLayer: [], moveLayer: [], setLayerZoomRange: [], setFilter: [], addImage: []};
  for (const layer of layers) {
    layerMap.set(layer.id, cloneTestValue(layer));
    order.push(layer.id);
  }
  const requireLayer = id => {
    const layer = layerMap.get(id);
    if (!layer) throw new Error(`missing mock layer ${id}`);
    return layer;
  };
  const map = {
    getStyle() {
      return {layers: order.map(id => cloneTestValue(layerMap.get(id))).filter(Boolean)};
    },
    getLayer(id) { return layerMap.get(id); },
    getSource(id) { return sources.get(id); },
    on(type, listener) {
      if (!listeners.has(type)) listeners.set(type, new Set());
      listeners.get(type).add(listener);
    },
    off(type, listener) { listeners.get(type)?.delete(listener); },
    setPaintProperty(id, key, value) {
      const layer = requireLayer(id);
      layer.paint ||= {};
      layer.paint[key] = cloneTestValue(value);
    },
    setLayoutProperty(id, key, value) {
      const layer = requireLayer(id);
      layer.layout ||= {};
      layer.layout[key] = cloneTestValue(value);
    },
    setLayerZoomRange(id, minzoom, maxzoom) {
      const layer = requireLayer(id);
      layer.minzoom = minzoom;
      layer.maxzoom = maxzoom;
      calls.setLayerZoomRange.push({id, minzoom, maxzoom});
    },
    setFilter(id, filter) {
      requireLayer(id).filter = cloneTestValue(filter);
      calls.setFilter.push({id, filter: cloneTestValue(filter)});
    },
    moveLayer(id, beforeId) {
      const from = order.indexOf(id);
      if (from < 0) throw new Error(`cannot move missing mock layer ${id}`);
      order.splice(from, 1);
      if (beforeId === undefined) order.push(id);
      else {
        const before = order.indexOf(beforeId);
        if (before < 0) throw new Error(`cannot move ${id} before missing mock layer ${beforeId}`);
        order.splice(before, 0, id);
      }
      calls.moveLayer.push({id, beforeId});
    },
    addLayer(layer, beforeId) {
      if (layerMap.has(layer.id)) throw new Error(`duplicate mock layer ${layer.id}`);
      layerMap.set(layer.id, cloneTestValue(layer));
      if (beforeId === undefined) order.push(layer.id);
      else {
        const before = order.indexOf(beforeId);
        if (before < 0) throw new Error(`cannot add ${layer.id} before missing mock layer ${beforeId}`);
        order.splice(before, 0, layer.id);
      }
      calls.addLayer.push({layer: cloneTestValue(layer), beforeId});
    },
    hasImage(id) { return images.has(id); },
    addImage(id, image, options) {
      if (images.has(id)) throw new Error(`duplicate mock image ${id}`);
      images.set(id, {image, options});
      calls.addImage.push({id, image, options});
    }
  };
  return {
    map, order, images, calls,
    fire(type, event = {}) {
      for (const listener of [...(listeners.get(type) || [])]) listener(event);
    },
    listenerCount(type) { return listeners.get(type)?.size || 0; },
    layer(id) { return cloneTestValue(layerMap.get(id)); }
  };
}

function textLayer(id, source, sourceLayer, minzoom, opacity, extra = {}) {
  return {
    id, type: 'symbol', source, 'source-layer': sourceLayer, minzoom, ...extra,
    layout: {'text-field': ['get', 'name'], ...(extra.layout || {})},
    paint: {
      'text-color': '#f0eadb', 'text-halo-color': '#20242a', 'text-halo-width': 1.5,
      'text-opacity': opacity, ...(extra.paint || {})
    }
  };
}

function hydroMockLayers(region) {
  const base = `${region}-base`;
  const terrain = `${region}-terrain`;
  const line = (id, paint = {}) => ({id: `${region}-${id}`, type: 'line', source: base, 'source-layer': 'transportation', paint});
  const zoomOpacity = (a, b, c, d) => ['interpolate', ['linear'], ['zoom'], a, b, c, d];
  return [
    {id: `${region}-background`, type: 'background', paint: {'background-color': '#20242a'}},
    {id: `${region}-hillshade`, type: 'hillshade', source: terrain, paint: {}},
    {id: `${region}-terrain-mask`, type: 'fill', source: `${region}-terrain-mask`, paint: {'fill-color': '#20242a'}},
    {id: `${region}-landcover-fill`, type: 'fill', source: base, 'source-layer': 'landcover', paint: {'fill-color': '#3a4a3a'}},
    {id: `${region}-water-fill`, type: 'fill', source: base, 'source-layer': 'water', paint: {'fill-color': '#274b5f'}},
    {id: `${region}-water-line-river`, type: 'line', source: base, 'source-layer': 'water', paint: {'line-color': '#4f7f9b'}},
    {id: `${region}-contours-minor`, type: 'line', source: `${region}-contours`, 'source-layer': 'contour', paint: {'line-color': '#b6aa8d'}},
    {id: `${region}-contours-index`, type: 'line', source: `${region}-contours`, 'source-layer': 'contour', paint: {'line-color': '#b6aa8d'}},
    line('roads', {'line-color': '#cbd3d8', 'line-opacity': 0.96}),
    line('roads-minor', {'line-color': '#cbd3d8', 'line-opacity': 0.96}),
    line('trail-casing', {'line-color': '#17191d', 'line-opacity': 0.55}),
    line('track-casing', {'line-color': '#17191d', 'line-opacity': 0.55}),
    line('trails', {'line-color': '#a3804f', 'line-opacity': 0.96}),
    line('tracks', {'line-color': '#a3804f', 'line-opacity': 0.96}),
    textLayer(`${region}-service-labels-overnight`, base, 'place', 10, zoomOpacity(10, 0, 11, 0.9)),
    textLayer(`${region}-service-labels-facilities`, base, 'place', 12, zoomOpacity(12, 0, 13, 0.85)),
    textLayer(`${region}-place-labels`, base, 'place', 8,
      ['interpolate', ['linear'], ['zoom'], 8, 0, 10, 0.85, 13, 1], {
      filter: ['all', ['has', 'name'], ['in', ['get', 'kind'], ['literal', ['peak', 'saddle', 'place', 'valley', 'ridge', 'basin', 'flat', 'range']]]]
    }),
    textLayer(`${region}-water-area-labels`, base, 'water', 5, ['interpolate', ['linear'], ['zoom'], 8, 0, 10, 1]),
    textLayer(`${region}-water-area-labels-minor`, base, 'water', 11.5, zoomOpacity(11.5, 0, 13, 0.9)),
    textLayer(`${region}-water-line-labels`, base, 'water', 9, zoomOpacity(9, 0, 10.5, 0.9)),
    textLayer(`${region}-transportation-labels-trails-major`, base, 'transportation', 10, zoomOpacity(10, 0, 11.5, 1)),
    textLayer(`${region}-transportation-labels-trails`, base, 'transportation', 11.5, zoomOpacity(11.5, 0, 13, 0.92), {maxzoom: 13.5}),
    textLayer(`${region}-transportation-labels-trails-ref`, base, 'transportation', 13.5, zoomOpacity(11.5, 0, 13, 0.92)),
    textLayer(`${region}-place-labels-trailheads`, base, 'place', 11.5, zoomOpacity(11.5, 0, 13, 0.95)),
    {id: 'coverage-outside-dim', type: 'fill', source: 'coverage-outside', paint: {}}
  ];
}

function fakeCanvasDocument() {
  return {
    createElement(tag) {
      assert.equal(tag, 'canvas');
      return {
        width: 0, height: 0,
        getContext(type) {
          assert.equal(type, '2d');
          return {
            scale() {}, beginPath() {}, moveTo() {}, lineTo() {}, closePath() {}, fill() {}, stroke() {},
            getImageData(x, y, width, height) {
              return {width, height, data: new Uint8ClampedArray(width * height * 4)};
            }
          };
        }
      };
    }
  };
}

function loadApplyCompareStyle(document) {
  const source = readFileSync(join(lab, 'compare-style.js'), 'utf8');
  return runInNewContext(`${source}\napplyCompareStyle`, {document});
}

test('classic-optimized applies native relief, winning dashes, fast fades, dense labels, and generated icons', () => {
  const region = 'glacier';
  const harness = createMockStyleMap(region, hydroMockLayers(region));
  const applyCompareStyle = loadApplyCompareStyle(fakeCanvasDocument());
  applyCompareStyle(harness.map, region, 'classic-optimized');
  const layer = harness.layer;

  assert.equal(layer(`${region}-background`).paint['background-color'], '#20242a');
  assert.equal(layer(`${region}-hillshade`).paint['hillshade-highlight-color'], '#eee8da');
  assert.equal(layer(`${region}-hillshade`).paint['hillshade-shadow-color'], 'rgba(40, 49, 52, 0.62)');
  assert.equal(layer(`${region}-hillshade`).paint['hillshade-accent-color'], '#827b6d');
  assert.equal(layer(`${region}-terrain-mask`).paint['fill-color'], '#20242a');
  assert.equal(layer(`${region}-roads`).paint['line-color'], '#b8c1c7');
  assert.equal(layer(`${region}-roads-minor`).paint['line-color'], '#98a2a9');
  assert.notEqual(layer(`${region}-roads`).paint['line-color'], '#8ea3b5');
  assert.deepEqual(layer(`${region}-trails`).paint['line-dasharray'], [1.35, 1.25]);
  assert.deepEqual(layer(`${region}-tracks`).paint['line-dasharray'], [3, 1.6]);
  assert.deepEqual(layer(`${region}-roads-minor`).paint['line-opacity'],
    ['interpolate', ['linear'], ['zoom'], 10, 0.30, 11, 0.65, 12, 0.96]);
  assert.deepEqual(layer(`${region}-tracks`).paint['line-opacity'],
    ['interpolate', ['linear'], ['zoom'], 10, 0.38, 11, 0.72, 12, 0.96]);
  assert.deepEqual(layer(`${region}-track-casing`).paint['line-opacity'],
    ['interpolate', ['linear'], ['zoom'], 10, 0.209, 11, 0.396, 12, 0.55]);
  assert.equal(layer(`${region}-trails`).paint['line-opacity'], 0.96);
  assert.equal(layer(`${region}-trail-casing`).paint['line-opacity'], 0.55);

  assert.equal(layer(`${region}-transportation-labels-trails-major`).minzoom, 9.5);
  assert.equal(layer(`${region}-transportation-labels-trails`).minzoom, 11.25);
  assert.equal(layer(`${region}-transportation-labels-trails`).maxzoom, 13.25);
  assert.equal(layer(`${region}-transportation-labels-trails-ref`).minzoom, 13.25);
  assert.equal(layer(`${region}-water-line-labels`).minzoom, 8.5);
  assert.equal(layer(`${region}-service-labels-overnight`).minzoom, 9.5);
  assert.equal(layer(`${region}-service-labels-facilities`).minzoom, 11.5);
  assert.deepEqual(layer(`${region}-transportation-labels-trails-major`).paint['text-opacity'],
    ['interpolate', ['linear'], ['zoom'], 9.5, 0, 11, 1]);
  assert.equal(layer(`${region}-service-labels-overnight`).paint['text-color'], '#9ed1a5');
  assert.equal(layer(`${region}-transportation-labels-trails`).paint['text-color'], '#e8cf9e');
  assert.deepEqual(layer(`${region}-place-labels`).layout['text-font'], ['Open Sans SemiBold']);

  const genericKinds = JSON.stringify(layer(`${region}-place-labels`).filter);
  assert.equal(genericKinds.includes('peak'), false);
  assert.equal(layer(`${region}-place-labels-peaks`).minzoom, 10.25);
  assert.deepEqual(layer(`${region}-place-labels-peaks`).filter,
    ['all', ['has', 'name'], ['==', ['get', 'kind'], 'peak']]);
  assert.equal(layer(`${region}-peak-icons`).minzoom, 8.3);
  assert.equal(layer(`${region}-camp-icons`).minzoom, 9.2);
  assert.ok(layer(`${region}-peak-icons`).minzoom < layer(`${region}-place-labels-peaks`).minzoom);
  assert.equal(layer(`${region}-peak-icons`).source, `${region}-base`);
  assert.equal(layer(`${region}-peak-icons`)['source-layer'], 'place');
  assert.equal(layer(`${region}-peak-icons`).layout['icon-image'], 'terrain-lab-classic-optimized-peak');
  assert.equal(layer(`${region}-camp-icons`).layout['icon-image'], 'terrain-lab-classic-optimized-camp');
  assert.equal(harness.images.get('terrain-lab-classic-optimized-peak').image.width, 48);
  assert.equal(harness.images.get('terrain-lab-classic-optimized-peak').options.pixelRatio, 2);
  assert.equal(harness.images.get('terrain-lab-classic-optimized-camp').image.height, 48);

  const peakIconOrder = harness.order.indexOf(`${region}-peak-icons`);
  const peakLabelOrder = harness.order.indexOf(`${region}-place-labels-peaks`);
  const trailLineOrder = harness.order.indexOf(`${region}-trails`);
  const trailLabelOrder = harness.order.indexOf(`${region}-transportation-labels-trails`);
  assert.ok(peakIconOrder >= 0 && peakLabelOrder >= 0 && peakIconOrder < peakLabelOrder);
  assert.ok(trailLabelOrder > trailLineOrder);

  // Theme application also runs for non-style settings changes. Reapplying it
  // must use the cached authored zoom/paint values rather than shifting again,
  // and must update rather than duplicate the generated symbol layers.
  applyCompareStyle(harness.map, region, 'classic-optimized');
  assert.equal(layer(`${region}-transportation-labels-trails-major`).minzoom, 9.5);
  assert.deepEqual(layer(`${region}-transportation-labels-trails-major`).paint['text-opacity'],
    ['interpolate', ['linear'], ['zoom'], 9.5, 0, 11, 1]);
  assert.equal(harness.order.filter(id => id === `${region}-peak-icons`).length, 1);
  assert.equal(harness.order.filter(id => id === `${region}-place-labels-peaks`).length, 1);
});

test('field-atlas-pro uses the denser zoom schedule and fast access fades without changing the Field Atlas palette', () => {
  const region = 'yosemite';
  const harness = createMockStyleMap(region, hydroMockLayers(region));
  const applyCompareStyle = loadApplyCompareStyle(fakeCanvasDocument());
  applyCompareStyle(harness.map, region, 'field-atlas-pro');
  const layer = harness.layer;

  assert.equal(layer(`${region}-background`).paint['background-color'], '#f2e8d3');
  assert.equal(layer(`${region}-terrain-mask`).paint['fill-color'], '#f2e8d3');
  assert.equal(layer(`${region}-trails`).paint['line-color'], '#a03f26');
  assert.deepEqual(layer(`${region}-roads-minor`).paint['line-opacity'],
    ['interpolate', ['linear'], ['zoom'], 10, 0.30, 11, 0.65, 12, 0.96]);
  assert.deepEqual(layer(`${region}-tracks`).paint['line-opacity'],
    ['interpolate', ['linear'], ['zoom'], 10, 0.38, 11, 0.72, 12, 0.96]);
  assert.equal(layer(`${region}-transportation-labels-trails-major`).minzoom, 9.25);
  assert.equal(layer(`${region}-transportation-labels-trails`).minzoom, 11);
  assert.equal(layer(`${region}-transportation-labels-trails`).maxzoom, 13);
  assert.equal(layer(`${region}-transportation-labels-trails-ref`).minzoom, 13);
  assert.equal(layer(`${region}-water-line-labels`).minzoom, 8.5);
  assert.equal(layer(`${region}-service-labels-overnight`).minzoom, 9.5);
  assert.equal(layer(`${region}-service-labels-facilities`).minzoom, 11.5);
  assert.deepEqual(layer(`${region}-transportation-labels-trails`).paint['text-opacity'],
    ['interpolate', ['linear'], ['zoom'], 11, 0, 12.5, 0.92]);
  assert.equal(JSON.stringify(layer(`${region}-place-labels`).filter).includes('peak'), false);
  assert.equal(layer(`${region}-place-labels-peaks`).minzoom, 10.25);
  assert.equal(layer(`${region}-peak-icons`).minzoom, 8.3);
  assert.ok(harness.images.has('terrain-lab-field-atlas-pro-peak'));
  assert.ok(harness.images.has('terrain-lab-field-atlas-pro-camp'));
});

test('classic-inverted uses neutral terrain, stronger index contours and Classic linework', () => {
  const region = 'santa-cruz';
  const layers = [
    ...hydroMockLayers(region),
    textLayer(`${region}-contour-labels`, `${region}-contours`, 'contour', 10,
      ['interpolate', ['linear'], ['zoom'], 10, 0, 12, 0.85])
  ];
  const harness = createMockStyleMap(region, layers);
  const applyCompareStyle = loadApplyCompareStyle(fakeCanvasDocument());
  applyCompareStyle(harness.map, region, 'classic-inverted');
  const layer = harness.layer;

  // Neutral gray terrain; water/navigation colors retained. Hillshade shows
  // shape and the numbered index contours show height — this is not a true
  // elevation tint.
  assert.equal(layer(`${region}-background`).paint['background-color'], '#343434');
  assert.equal(layer(`${region}-terrain-mask`).paint['fill-color'], '#343434');
  assert.equal(layer(`${region}-landcover-fill`).paint['fill-color'], '#454545');
  assert.equal(layer(`${region}-water-fill`).paint['fill-color'], '#274b5f');
  assert.equal(layer(`${region}-hillshade`).paint['hillshade-exaggeration'], 0.72);
  assert.equal(layer(`${region}-hillshade`).paint['hillshade-highlight-color'], 'rgba(178, 178, 178, 0.38)');
  assert.equal(layer(`${region}-hillshade`).paint['hillshade-shadow-color'], 'rgba(0, 0, 0, 0.50)');
  assert.equal(layer(`${region}-hillshade`).paint['hillshade-accent-color'], 'rgba(92, 92, 92, 0.34)');
  assert.equal(layer(`${region}-roads`).paint['line-color'], '#b8c1c7');
  assert.equal(layer(`${region}-trails`).paint['line-color'], '#a3804f');
  assert.deepEqual(layer(`${region}-trails`).paint['line-dasharray'], [1.35, 1.25]);
  assert.equal(layer(`${region}-place-labels`).paint['text-color'], '#f5efdf');
  assert.equal(layer(`${region}-place-labels`).paint['text-halo-color'], '#242424');
  assert.equal(layer(`${region}-contours-index`).paint['line-color'], '#c7c7c7');
  assert.deepEqual(layer(`${region}-contours-index`).paint['line-opacity'],
    ['interpolate', ['linear'], ['zoom'], 9.5, 0, 10.5, 0.32, 12, 0.55, 14, 0.64]);
  assert.deepEqual(layer(`${region}-contour-labels`).paint['text-opacity'],
    ['interpolate', ['linear'], ['zoom'], 10, 0, 11.5, 0.65, 13, 0.8]);
  assert.ok(harness.images.has('terrain-lab-classic-inverted-peak'));
  assert.ok(harness.images.has('terrain-lab-classic-inverted-camp'));
});

test('prototype symbol setup guards missing regional sources and label layers', () => {
  const region = 'glacier';
  const harness = createMockStyleMap(region, [
    {id: 'coverage-outside-dim', type: 'fill', source: 'coverage-outside', paint: {}}
  ]);
  harness.map.getSource = () => undefined;
  const applyCompareStyle = loadApplyCompareStyle(fakeCanvasDocument());
  assert.doesNotThrow(() => applyCompareStyle(harness.map, region, 'field-atlas-pro'));
  assert.equal(harness.layer(`${region}-peak-icons`), undefined);
  assert.equal(harness.layer(`${region}-camp-icons`), undefined);
  assert.equal(harness.layer(`${region}-place-labels-peaks`), undefined);
});

test('Tahoe dedicated peak labels are retimed and paired with earlier peak icons', () => {
  const region = 'tahoe';
  const base = `${region}-base`;
  const zoomOpacity = (a, b, c, d) => ['interpolate', ['linear'], ['zoom'], a, b, c, d];
  const layers = [
    {id: `${region}-background`, type: 'background', paint: {}},
    {id: `${region}-hillshade`, type: 'hillshade', source: `${region}-terrain`, paint: {}},
    {id: `${region}-terrain-mask`, type: 'fill', source: `${region}-terrain-mask`, paint: {}},
    {id: `${region}-roads`, type: 'line', source: base, 'source-layer': 'transportation', paint: {}},
    {id: `${region}-roads-minor`, type: 'line', source: base, 'source-layer': 'transportation', paint: {}},
    {id: `${region}-trail-casing`, type: 'line', source: base, 'source-layer': 'transportation', paint: {}},
    {id: `${region}-track-casing`, type: 'line', source: base, 'source-layer': 'transportation', paint: {}},
    {id: `${region}-trails`, type: 'line', source: base, 'source-layer': 'transportation', paint: {}},
    {id: `${region}-tracks`, type: 'line', source: base, 'source-layer': 'transportation', paint: {}},
    textLayer(`${region}-place-labels-peaks`, base, 'place', 9.5, zoomOpacity(9.5, 0, 11, 0.95), {
      maxzoom: 11.5,
      filter: ['all', ['has', 'name'], ['==', ['get', 'kind'], 'peak']]
    }),
    textLayer(`${region}-place-labels-peaks-ele`, base, 'place', 11.5, zoomOpacity(9.5, 0, 11, 0.95), {
      filter: ['all', ['has', 'name'], ['==', ['get', 'kind'], 'peak']]
    }),
    textLayer(`${region}-service-labels-overnight`, base, 'place', 10, zoomOpacity(10, 0, 11, 0.9)),
    {id: 'coverage-outside-dim', type: 'fill', source: 'coverage-outside', paint: {}}
  ];
  const harness = createMockStyleMap(region, layers);
  const applyCompareStyle = loadApplyCompareStyle(fakeCanvasDocument());
  applyCompareStyle(harness.map, region, 'classic-optimized');
  const layer = harness.layer;

  assert.equal(layer(`${region}-place-labels-peaks`).minzoom, 10.25);
  assert.equal(layer(`${region}-place-labels-peaks`).maxzoom, 11.5);
  assert.equal(layer(`${region}-place-labels-peaks-ele`).minzoom, 11.5);
  assert.equal(layer(`${region}-peak-icons`).minzoom, 8.3);
  assert.deepEqual(layer(`${region}-place-labels-peaks`).paint['text-opacity'],
    ['interpolate', ['linear'], ['zoom'], 10.25, 0, 11, 0.95]);
  assert.ok(harness.order.indexOf(`${region}-peak-icons`) < harness.order.indexOf(`${region}-place-labels-peaks`));
});

test('ultralight no-terrain hides DEM and builds deterministic contour, water, road, and label orientation', () => {
  // Exercise the generic no-terrain theme separately from the staged B panel.
  const region = 'generic-ultralight';
  const base = `${region}-base`;
  const layers = [
    ...hydroMockLayers(region),
    {id: `${region}-water-line-stream`, type: 'line', source: base, 'source-layer': 'water', minzoom: 11, paint: {}},
    {id: `${region}-water-line-intermittent`, type: 'line', source: base, 'source-layer': 'water', minzoom: 12.5, paint: {}},
    textLayer(`${region}-contour-labels`, `${region}-contours`, 'contour', 10,
      ['interpolate', ['linear'], ['zoom'], 10, 0, 12, 0.85]),
    textLayer(`${region}-transportation-labels-roads-major`, base, 'transportation', 10.5,
      ['interpolate', ['linear'], ['zoom'], 10.5, 0, 12, 0.85])
  ];
  const harness = createMockStyleMap(region, layers, ['transportation', 'water', 'landcover', 'place']);
  const terrainCalls = [];
  harness.map.setTerrain = value => terrainCalls.push(value);
  const applyCompareStyle = loadApplyCompareStyle(fakeCanvasDocument());
  applyCompareStyle(harness.map, region, 'ultralight-no-terrain');
  const layer = harness.layer;

  assert.deepEqual(terrainCalls, [null]);
  assert.equal(layer(`${region}-background`).paint['background-color'], '#f4eddb');
  assert.equal(layer(`${region}-hillshade`).layout.visibility, 'none');
  assert.equal(layer(`${region}-hillshade`).paint['hillshade-exaggeration'], 0);
  assert.equal(layer(`${region}-terrain-mask`).layout.visibility, 'none');

  assert.equal(layer(`${region}-contours-minor`).paint['line-color'], '#8a7050');
  assert.equal(layer(`${region}-contours-index`).paint['line-color'], '#755c3f');
  assert.deepEqual(layer(`${region}-contours-index`).paint['line-width'],
    ['interpolate', ['linear'], ['zoom'], 6, 0.45, 8, 0.68, 10, 0.98, 12, 1.32, 15, 1.82]);
  assert.deepEqual(layer(`${region}-contours-index`).paint['line-opacity'],
    ['interpolate', ['linear'], ['zoom'], 6, 0, 7, 0.16, 9, 0.36, 11, 0.6, 13, 0.75, 15, 0.82]);
  assert.equal(layer(`${region}-contour-labels`).minzoom, 9.5);
  assert.equal(layer(`${region}-contour-labels`).paint['text-color'], '#755c3f');
  assert.deepEqual(layer(`${region}-contour-labels`).paint['text-opacity'],
    ['interpolate', ['linear'], ['zoom'], 9.5, 0, 10.5, 0.55, 12, 0.75, 14, 0.88]);

  assert.equal(layer(`${region}-landcover-fill`).source, base);
  assert.equal(layer(`${region}-landcover-fill`)['source-layer'], 'landcover');
  assert.deepEqual(layer(`${region}-landcover-fill`).paint['fill-opacity'],
    ['interpolate', ['linear'], ['zoom'], 5, 0.12, 8, 0.2, 11, 0.27, 14, 0.32]);
  const landcoverColor = JSON.stringify(layer(`${region}-landcover-fill`).paint['fill-color']);
  assert.ok(landcoverColor.includes('glacier'));
  assert.ok(landcoverColor.includes('wetland'));
  assert.ok(landcoverColor.includes('#c3d0ae'));
  assert.deepEqual(layer(`${region}-water-fill`).paint['fill-opacity'],
    ['interpolate', ['linear'], ['zoom'], 5, 0.42, 8, 0.58, 11, 0.7]);
  assert.equal(layer(`${region}-water-line-river`).minzoom, 6.5);
  assert.deepEqual(layer(`${region}-water-line-river`).paint['line-opacity'],
    ['interpolate', ['linear'], ['zoom'], 6, 0, 7, 0.48, 9, 0.74, 12, 0.9]);
  assert.equal(layer(`${region}-water-line-stream`).minzoom, 10.5);

  const majorCore = layer(`${region}-orientation-major-roads`);
  const majorCasing = layer(`${region}-orientation-major-road-casing`);
  const majorLabels = layer(`${region}-orientation-major-road-labels`);
  for (const orientationLayer of [majorCore, majorCasing]) {
    assert.equal(orientationLayer.source, base);
    assert.equal(orientationLayer['source-layer'], 'transportation');
    assert.equal(orientationLayer.minzoom, 5);
    assert.deepEqual(orientationLayer.filter, ['all',
      ['==', ['geometry-type'], 'LineString'],
      ['in', ['get', 'highway'], ['literal', ['motorway', 'trunk', 'primary']]]]);
  }
  const interstate = ['==', ['get', 'interstate'], '1'];
  const interstateWidth = (emphasized, base) => ['case', interstate, emphasized, base];
  assert.deepEqual(majorCore.paint['line-color'], ['case', interstate, '#315f78', '#4f575c']);
  assert.deepEqual(majorCore.paint['line-width'][4], ['match', ['get', 'highway'],
    'motorway', interstateWidth(1.55, 1.15),
    'trunk', interstateWidth(1.28, 0.95),
    'primary', interstateWidth(0.81, 0.6),
    interstateWidth(0.74, 0.55)]);
  assert.deepEqual(majorCasing.paint['line-opacity'],
    ['interpolate', ['linear'], ['zoom'], 5, 0.24, 7, 0.48, 10, 0.68, 13, 0.78]);
  assert.equal(majorLabels.minzoom, 5.4);
  assert.equal(majorLabels.maxzoom, 9.75);
  assert.deepEqual(majorLabels.layout['text-field'], ['case', ['has', 'ref'], ['get', 'ref'], ['get', 'name']]);
  assert.deepEqual(majorLabels.layout['text-size'],
    ['interpolate', ['linear'], ['zoom'], 5, 8.2, 8, 9.2, 9.75, 10]);
  assert.equal(majorLabels.layout['symbol-spacing'], 520);
  assert.deepEqual(majorLabels.layout['symbol-sort-key'], ['case', interstate, 3, 7]);
  assert.deepEqual(majorLabels.paint['text-color'], ['case', interstate, '#315f78', '#4f575c']);
  assert.deepEqual(majorLabels.paint['text-opacity'],
    ['interpolate', ['linear'], ['zoom'], 5.4, 0, 6.5, 0.5, 9, 0.78, 9.75, 0.85]);

  assert.deepEqual(layer(`${region}-roads`).filter,
    ['in', ['get', 'highway'], ['literal', ['secondary', 'tertiary']]]);
  assert.deepEqual(layer(`${region}-roads`).paint['line-opacity'],
    ['interpolate', ['linear'], ['zoom'], 5, 0.1, 7, 0.3, 9, 0.75, 12, 0.96]);
  assert.deepEqual(layer(`${region}-roads-minor`).paint['line-opacity'],
    ['interpolate', ['linear'], ['zoom'], 9, 0.04, 11, 0.3, 13, 0.72, 15, 0.9]);
  assert.deepEqual(layer(`${region}-trails`).paint['line-dasharray'], [1.35, 1.25]);
  assert.deepEqual(layer(`${region}-tracks`).paint['line-dasharray'], [3, 1.6]);
  assert.deepEqual(layer(`${region}-trails`).paint['line-width'],
    ['interpolate', ['linear'], ['zoom'], 8, 1, 11, 1.5, 13, 2.2, 15, 3.1]);
  assert.equal(layer(`${region}-trail-casing`).paint['line-opacity'], 0.62);

  // Older Washington ultralight vector metadata has no boundary layer. The
  // style must leave it absent rather than inventing either a coverage outline
  // or a state outline from the terrain/coverage mask.
  assert.equal(layer(`${region}-orientation-boundaries`), undefined);

  assert.equal(layer(`${region}-place-labels`).minzoom, 7.25);
  assert.equal(layer(`${region}-water-area-labels`).minzoom, 4.25);
  assert.equal(layer(`${region}-water-line-labels`).minzoom, 8.25);
  assert.equal(layer(`${region}-transportation-labels-roads-major`).minzoom, 9.75);
  assert.deepEqual(layer(`${region}-place-labels`).paint['text-opacity'],
    ['interpolate', ['linear'], ['zoom'], 7.25, 0, 9.25, 0.85, 12.25, 1]);
  assert.deepEqual(layer(`${region}-water-area-labels`).layout['text-size'],
    ['interpolate', ['linear'], ['zoom'], 5, 10, 9, 12, 14, 15.2]);
  assert.equal(layer(`${region}-place-labels-peaks`).minzoom, 9.75);
  assert.equal(layer(`${region}-peak-icons`).minzoom, 8.3);
  assert.ok(harness.images.has(`terrain-lab-ultralight-no-terrain-peak`));
  assert.ok(harness.images.has(`terrain-lab-ultralight-no-terrain-camp`));

  const casingOrder = harness.order.indexOf(`${region}-orientation-major-road-casing`);
  const coreOrder = harness.order.indexOf(`${region}-orientation-major-roads`);
  const trailOrder = harness.order.indexOf(`${region}-trails`);
  assert.ok(casingOrder >= 0 && coreOrder > casingOrder && trailOrder > coreOrder);

  // Reapplication is deterministic: fixed expressions are replayed and the
  // supplemental orientation layers are updated rather than duplicated.
  applyCompareStyle(harness.map, region, 'ultralight-no-terrain');
  for (const id of [
    `${region}-orientation-major-road-casing`,
    `${region}-orientation-major-roads`,
    `${region}-orientation-major-road-labels`,
    `${region}-landcover-fill`
  ]) {
    assert.equal(harness.order.filter(candidate => candidate === id).length, 1, id);
  }
  assert.deepEqual(harness.layer(`${region}-contours-index`).paint['line-width'],
    ['interpolate', ['linear'], ['zoom'], 6, 0.45, 8, 0.68, 10, 0.98, 12, 1.32, 15, 1.82]);
});

test('staged Washington B boosts ranked water and city names without advancing minor labels or tracing a mask', () => {
  const region = 'washington-ultralight-no-terrain';
  const harness = createMockStyleMap(region, hydroMockLayers(region), ['transportation', 'water', 'landcover', 'place']);
  const applyCompareStyle = loadApplyCompareStyle(fakeCanvasDocument());
  applyCompareStyle(harness.map, region, 'ultralight-no-terrain');
  const layer = suffix => harness.layer(`${region}-${suffix}`);

  const cities = layer('place-labels-cities');
  const places = layer('place-labels');
  const city = ['all', ['==', ['get', 'kind'], 'place'], ['==', ['get', 'place'], 'city']];
  assert.equal(cities.minzoom, 5);
  assert.equal(cities.source, `${region}-base`);
  assert.equal(cities['source-layer'], 'place');
  assert.deepEqual(cities.filter, ['all', ['has', 'name'], city]);
  assert.deepEqual(cities.layout['text-field'], ['get', 'name']);
  assert.deepEqual(cities.layout['symbol-sort-key'], ['to-number', ['get', 'label_rank'], 999999]);
  assert.deepEqual(cities.layout['text-font'], ['Open Sans SemiBold']);
  assert.deepEqual(places.filter.at(-1), ['!', city]);
  assert.equal(places.minzoom, 7.25);
  assert.deepEqual(places.paint['text-opacity'],
    ['interpolate', ['linear'], ['zoom'], 7.25, 0, 9.25, 0.85, 12.25, 1]);
  assert.equal(layer('place-labels-peaks').minzoom, 9.75);
  const majorPeaks = layer('place-labels-peaks-major');
  assert.deepEqual(majorPeaks.filter[3], ['in', ['get', 'name'], ['literal', [
    'Mount Rainier', 'Mount Baker', 'Mount Adams', 'Glacier Peak',
    'Mount Saint Helens', 'Mount Olympus'
  ]]]);
  assert.deepEqual(majorPeaks.filter[4],
    ['>=', ['case', ['has', 'ele'], ['to-number', ['get', 'ele']], 0], 2400]);
  // The small orientation set must outlive the shared water/city collision
  // pass; otherwise the Rainier summit cluster suppresses the statewide label.
  assert.ok(harness.order.indexOf(majorPeaks.id) > harness.order.indexOf(cities.id));

  const water = layer('water-area-labels');
  assert.equal(water['source-layer'], 'water');
  assert.deepEqual(water.layout['text-field'], ['get', 'name']);
  const hasRank = ['has', 'label_rank'];
  const rank = ['to-number', ['get', 'label_rank'], 999999];
  const fallback = ['any', ['==', ['get', 'natural'], 'strait'],
    ['in', ['get', 'water'], ['literal', ['sea', 'ocean', 'strait', 'sound', 'river', 'lake']]]];
  assert.deepEqual(water.layout['symbol-sort-key'], ['case', hasRank, rank, ['case', fallback, 100000, 999999]]);
  const tier = ['case', hasRank, ['<', rank, 1000], fallback];
  assert.deepEqual(water.layout['text-size'], ['interpolate', ['linear'], ['zoom'],
    5, ['case', tier, 12, 10],
    9, ['case', tier, 13.5, 12],
    14, ['case', tier, 15.5, 15.2]]);
  const fade = water.paint['text-opacity'];
  assert.deepEqual(fade.slice(5, 7), [5.4, ['case', tier, 0.85, 0.16]]);
  assert.deepEqual(fade.slice(7, 11), [6, ['case', tier, 0.92, 0.5], 9, ['case', tier, 1, 0.9]]);
  assert.equal(layer('water-area-labels-minor').minzoom, 11);
  assert.equal(layer('water-line-labels').minzoom, 8.25);
  assert.equal(layer('orientation-boundaries'), undefined);
  assert.equal(harness.calls.addLayer.some(({layer}) => layer.type === 'line' &&
    (layer.source.startsWith('coverage-') || layer.source.endsWith('-terrain-mask'))), false);
  assert.ok(harness.order.indexOf(water.id) < harness.order.indexOf(cities.id));

  applyCompareStyle(harness.map, region, 'ultralight-no-terrain');
  assert.equal(harness.order.filter(id => id === cities.id).length, 1);
  assert.deepEqual(layer('place-labels').filter, places.filter);
  assert.deepEqual(layer('water-area-labels'), water);
});

test('ultralight no-terrain adds a supplemental boundary only when vector metadata declares one', () => {
  const region = 'synthetic-boundary';
  const base = `${region}-base`;
  const harness = createMockStyleMap(region, hydroMockLayers(region), ['transportation', 'water', 'landcover', 'place', 'boundary']);
  harness.map.setTerrain = () => {};
  const applyCompareStyle = loadApplyCompareStyle(fakeCanvasDocument());
  applyCompareStyle(harness.map, region, 'ultralight-no-terrain');
  const boundaries = harness.layer(`${region}-orientation-boundaries`);
  assert.equal(boundaries.source, base);
  assert.equal(boundaries['source-layer'], 'boundary');
  assert.equal(boundaries.minzoom, 4.5);
  const kind = ['coalesce', ['get', 'kind'], ['get', 'boundary'], ''];
  const nationalPark = ['any',
    ['==', kind, 'national_park'],
    ['all',
      ['==', ['coalesce', ['get', 'protect_class'], ''], '2'],
      ['in', 'National Park', ['coalesce', ['get', 'name'], '']]
    ],
    ['==', ['coalesce', ['get', 'agency'], ''], 'National Park']
  ];
  const protectedArea = ['==', kind, 'protected_area'];
  const width = (national, other) => ['case', nationalPark, national, other];
  assert.deepEqual(boundaries.filter, ['any', nationalPark, protectedArea,
    ['in', ['coalesce', ['get', 'agency'], ''],
      ['literal', ['National Park', 'National Forest', 'State Park', 'BLM']]]
  ]);
  assert.deepEqual(boundaries.paint['line-color'], ['case',
    nationalPark, '#c47769',
    protectedArea, '#698c76',
    ['match', ['coalesce', ['get', 'agency'], ''],
      'National Park', '#c47769',
      'National Forest', '#698c76',
      'State Park', '#d39b58',
      'BLM', '#9c83ba',
      '#687765']
  ]);
  assert.deepEqual(boundaries.paint['line-width'], ['interpolate', ['linear'], ['zoom'],
    4.5, width(0.85, 0.45),
    7, width(1.4, 0.8),
    10, width(2, 1.2),
    13, width(2.6, 1.65)
  ]);
  assert.deepEqual(boundaries.paint['line-dasharray'], [3, 2]);
  assert.deepEqual(boundaries.paint['line-opacity'],
    ['interpolate', ['linear'], ['zoom'], 4.5, 0, 5, 0.25, 5.5, 0.45, 8, 0.7, 12, 0.9]);

  const parkFill = harness.layer(`${region}-orientation-national-park-fill`);
  assert.equal(parkFill['source-layer'], 'boundary');
  assert.deepEqual(parkFill.filter, ['all',
    ['==', ['geometry-type'], 'Polygon'],
    nationalPark
  ]);
  assert.equal(parkFill.paint['fill-color'], '#6f8a68');
  assert.deepEqual(parkFill.paint['fill-opacity'],
    ['interpolate', ['linear'], ['zoom'], 4.5, 0, 5, 0.045, 8, 0.075, 12, 0.11]);

  const stateFilter = ['all',
    ['==', ['geometry-type'], 'LineString'],
    ['==', kind, 'state_boundary']
  ];
  const edgeCasing = harness.layer(`${region}-state-edge-casing`);
  const edge = harness.layer(`${region}-state-edge`);
  for (const stateLayer of [edgeCasing, edge]) {
    assert.equal(stateLayer['source-layer'], 'boundary');
    assert.equal(stateLayer.minzoom, 4.5);
    assert.deepEqual(stateLayer.filter, stateFilter);
  }
  assert.equal(edgeCasing.paint['line-color'], '#f7f0df');
  assert.equal(edge.paint['line-color'], '#554a3e');
  assert.deepEqual(edge.paint['line-width'],
    ['interpolate', ['linear'], ['zoom'], 4.5, 1.05, 7, 1.65, 10, 2.25, 13, 2.8]);
  assert.ok(harness.order.indexOf(`${region}-orientation-national-park-fill`) < harness.order.indexOf(`${region}-water-fill`));
  assert.ok(harness.order.indexOf(`${region}-state-edge-casing`) < harness.order.indexOf(`${region}-state-edge`));

  applyCompareStyle(harness.map, region, 'ultralight-no-terrain');
  for (const suffix of ['orientation-boundaries', 'orientation-national-park-fill', 'state-edge-casing', 'state-edge']) {
    assert.equal(harness.order.filter(id => id === `${region}-${suffix}`).length, 1, suffix);
  }

  const unknown = createMockStyleMap('unknown-boundary', hydroMockLayers('unknown-boundary'));
  unknown.map.setTerrain = () => {};
  applyCompareStyle(unknown.map, 'unknown-boundary', 'ultralight-no-terrain');
  assert.equal(unknown.layer('unknown-boundary-orientation-boundaries'), undefined);
});

test('ultralight boundary availability waits for asynchronous PMTiles metadata', () => {
  const region = 'async-boundary';
  const base = `${region}-base`;
  const harness = createMockStyleMap(region, hydroMockLayers(region));
  harness.map.setTerrain = () => {};
  const applyCompareStyle = loadApplyCompareStyle(fakeCanvasDocument());
  applyCompareStyle(harness.map, region, 'ultralight-no-terrain');

  assert.equal(harness.layer(`${region}-orientation-boundaries`), undefined);
  assert.equal(harness.listenerCount('sourcedata'), 1);
  assert.equal(harness.listenerCount('data'), 1);
  harness.fire('sourcedata', {sourceId: `${region}-contours`});
  assert.equal(harness.layer(`${region}-orientation-boundaries`), undefined);
  assert.equal(harness.listenerCount('sourcedata'), 1);

  harness.map.getSource(base).vectorLayerIds = ['transportation', 'water', 'landcover', 'place', 'boundary'];
  harness.fire('sourcedata', {sourceId: base});
  assert.equal(harness.layer(`${region}-orientation-boundaries`)?.['source-layer'], 'boundary');
  assert.equal(harness.listenerCount('sourcedata'), 0);
  assert.equal(harness.listenerCount('data'), 0);

  applyCompareStyle(harness.map, region, 'ultralight-no-terrain');
  assert.equal(harness.order.filter(id => id === `${region}-orientation-boundaries`).length, 1);
  assert.equal(harness.listenerCount('sourcedata'), 0);
});

test('ultralight no-terrain strengthens authored protected-area boundaries without duplicating them', () => {
  const region = 'tahoe';
  const base = `${region}-base`;
  const layers = hydroMockLayers(region);
  const coverage = layers.pop();
  layers.push(
    {id: `${region}-boundary-fill`, type: 'fill', source: base, 'source-layer': 'boundary', paint: {'fill-opacity': 0.1}},
    {id: `${region}-boundary-line`, type: 'line', source: base, 'source-layer': 'boundary', paint: {'line-dasharray': [3, 2]}},
    coverage
  );
  const harness = createMockStyleMap(region, layers);
  harness.map.setTerrain = () => {};
  const applyCompareStyle = loadApplyCompareStyle(fakeCanvasDocument());
  applyCompareStyle(harness.map, region, 'ultralight-no-terrain');
  const layer = harness.layer;

  assert.deepEqual(layer(`${region}-boundary-fill`).paint['fill-opacity'],
    ['interpolate', ['linear'], ['zoom'], 5, 0.04, 8, 0.07, 12, 0.1]);
  const kind = ['coalesce', ['get', 'kind'], ['get', 'boundary'], ''];
  const nationalPark = ['any',
    ['==', kind, 'national_park'],
    ['all',
      ['==', ['coalesce', ['get', 'protect_class'], ''], '2'],
      ['in', 'National Park', ['coalesce', ['get', 'name'], '']]
    ],
    ['==', ['coalesce', ['get', 'agency'], ''], 'National Park']
  ];
  const width = (national, other) => ['case', nationalPark, national, other];
  assert.deepEqual(layer(`${region}-boundary-line`).paint['line-width'],
    ['interpolate', ['linear'], ['zoom'],
      4.5, width(0.85, 0.45),
      7, width(1.4, 0.8),
      10, width(2, 1.2),
      13, width(2.6, 1.65)]);
  assert.deepEqual(layer(`${region}-boundary-line`).paint['line-opacity'],
    ['interpolate', ['linear'], ['zoom'], 4.5, 0, 5, 0.25, 5.5, 0.45, 8, 0.7, 12, 0.9]);
  assert.deepEqual(layer(`${region}-boundary-line`).paint['line-dasharray'], [3, 2]);
  assert.equal(layer(`${region}-orientation-boundaries`), undefined);
  assert.ok(harness.order.indexOf(`${region}-boundary-line`) < harness.order.indexOf(`${region}-roads`));
});
