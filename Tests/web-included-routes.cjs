const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

// Contract tests for the included-route browser and route export. Most checks
// are static so they do not launch the web server; the export checks evaluate
// only the pure helper functions extracted from web/app.js.
const root = path.resolve(__dirname, '..');
const app = fs.readFileSync(path.join(root, 'web/app.js'), 'utf8');
const html = fs.readFileSync(path.join(root, 'web/index.html'), 'utf8');
const cartography = fs.readFileSync(path.join(root, 'web/src/services/cartography.js'), 'utf8');
// The endpoint contract lives in the development server. It is read as text only
// so the response shape can be pinned without starting a server.
const server = fs.readFileSync(path.join(root, 'scripts/serve-tahoe-web.py'), 'utf8');

function contextsAround(source, needle, radius = 1000) {
  const contexts = [];
  let position = 0;
  while ((position = source.indexOf(needle, position)) !== -1) {
    contexts.push(source.slice(Math.max(0, position - radius), Math.min(source.length, position + radius)));
    position += needle.length;
  }
  return contexts;
}

function tagWithId(source, id) {
  const match = source.match(new RegExp(`<[^>]+id=["']${id}["'][^>]*>`, 'i'));
  assert.ok(match, `index.html contains #${id}`);
  return match[0];
}

function assertAppUsesElement(id) {
  assert.match(
    app,
    new RegExp(`(?:querySelector\\(['\"]#${id}['\"]\\)|getElementById\\(['\"]${id}['\"]\\))`),
    `app.js wires #${id}`
  );
}

test('development server statically preserves the Yosemite included-routes response shape', () => {
  assert.match(server, /\/api\/v1\/regions\/\(\[\^\/\]\+\)\/included-routes\(\?:\/\(\[\^\/\]\+\)\)\?/,
    'server routes /api/v1/regions/:region/included-routes and optional detail IDs');
  assert.match(server, /'yosemite'\s*:\s*'yosemite-national-park'/,
    'the public yosemite region aliases to the yosemite-national-park catalog');

  assert.match(server,
    /payload\s*=\s*\{'regionID':\s*region_id,\s*'catalogRevision':\s*meta\.get\('catalogRevision'\),\s*'compatibleMapRevision':\s*meta\.get\('compatibleMapRevision'\),\s*'total':\s*total,\s*'limit':\s*limit,\s*'offset':\s*offset,\s*'routes':\s*routes\}/s,
    'list responses keep {regionID,catalogRevision,compatibleMapRevision,total,limit,offset,routes}');
  assert.match(server,
    /payload\s*=\s*\{'regionID':\s*region_id,\s*'catalogRevision':\s*meta\.get\('catalogRevision'\),\s*'compatibleMapRevision':\s*meta\.get\('compatibleMapRevision'\),\s*'route':\s*route\}/s,
    'detail responses keep {regionID,catalogRevision,compatibleMapRevision,route}');

  const listColumns = server.match(/cols\s*=\s*\[\s*'id',\s*'name',\s*'trip_type',\s*'distance_m'[\s\S]{0,500}?'updated_at'\s*\]/);
  assert.ok(listColumns, 'list query selects route summary columns');
  for (const column of ['id', 'name', 'trip_type', 'distance_m', 'gain_m', 'loss_m', 'difficulty', 'area',
                        'west', 'south', 'east', 'north', 'start_name', 'end_name', 'route_revision', 'updated_at']) {
    assert.ok(listColumns[0].includes(`'${column}'`), `list summary includes ${column}`);
  }

  for (const [key, decoder] of [['geometry', 'self\\.decode_detail_blob'], ['profile', 'self\\.decode_detail_blob'],
                                ['provenance', 'json\\.loads'], ['warnings', 'json\\.loads']]) {
    assert.match(server, new RegExp(`route\\['${key}'\\]\\s*=\\s*${decoder}`),
      `detail route decodes ${key}`);
  }
});

test('web client uses the versioned Yosemite included-route list and detail API contract', () => {
  assert.match(app, /id\s*:\s*['"]yosemite['"]/, 'Yosemite remains a selectable web region');
  assert.match(app, /\/api\/v1\/regions\/(?:yosemite|\$\{[^}\n]+\})\/included-routes/,
    'app.js builds the versioned per-region included-routes URL');
  assert.match(app, /URLSearchParams/, 'catalog queries are encoded with URLSearchParams');
  for (const parameter of ['query', 'limit', 'sort']) {
    assert.match(app, new RegExp(`['\"]${parameter}['\"]`), `catalog query supports ${parameter}`);
  }
  assert.match(app, /encodeURIComponent\([^)\n]*(?:routeId|route\.id|\bid\b)[^)\n]*\)/,
    'detail requests percent-encode the selected route ID in the path');

  // These are the schema-v2 list payload and summary fields consumed by the web UI.
  // Keeping their snake_case names in the client prevents a silent drift from the API.
  for (const key of ['catalogRevision', 'compatibleMapRevision', 'total', 'routes']) {
    assert.match(app, new RegExp(`\\b(?:payload|data)\\.${key}\\b`), `client reads list response key ${key}`);
  }
  for (const field of ['distance_m', 'gain_m', 'loss_m', 'trip_type',
                       'start_name', 'end_name', 'route_revision', 'updated_at']) {
    assert.ok(app.includes(field), `client understands route summary field ${field}`);
  }

  // Detail payloads carry the full geometry/profile plus provenance and warnings.
  assert.match(app, /\bpayload\.route\b/, 'client reads the detail response route object');
  for (const key of ['geometry', 'profile', 'provenance', 'warnings']) {
    assert.match(app, new RegExp(`\\b${key}\\b`), `client understands detail route key ${key}`);
  }
});

test('included route browser exposes searchable, selectable route options wired by app.js', () => {
  const panel = tagWithId(html, 'included-routes-panel');
  assert.match(panel, /^<(?:section|div)\b/i, 'included routes panel is a semantic container');
  assert.match(html, /<h[1-3][^>]*>\s*Included(?:\s+Yosemite)?\s+routes\s*<\/h[1-3]>/i,
    'panel has a visible Included routes heading');

  const search = tagWithId(html, 'included-route-search');
  assert.match(search, /^<input\b/i, 'included-route-search is an input');
  assert.match(search, /type=["']search["']/i, 'included-route-search uses type=search');
  assert.match(search, /(?:aria-label|placeholder)=/i, 'included-route-search is labelled');

  const list = tagWithId(html, 'included-route-list');
  assert.match(list, /^<(?:div|ol|ul)\b/i, 'included-route-list is a list container');
  assert.match(list, /role=["'](?:list|listbox)["']/i, 'included-route-list exposes list semantics');
  assert.match(list, /aria-label=/i, 'included-route-list is labelled');

  for (const id of ['included-route-search', 'included-route-list']) {
    assertAppUsesElement(id);
  }
  assert.match(app, /included-route-option/, 'app.js renders actionable route option buttons');
  assert.match(app, /aria-selected/, 'route options expose selected state');
  assert.match(app, /\brenderIncludedRouteList\s*\(/, 'app.js renders the included-route list');
  assert.match(app, /\bselectIncludedRoute\s*\(/, 'app.js has a selection path for an included route');
});

test('included route detail exposes Open in planner wired to the route import path', () => {
  const button = tagWithId(html, 'included-route-open');
  assert.match(button, /^<button\b/i, 'included-route-open is a button');
  assert.match(html, /<button id="included-route-open" type="button">Open in planner<\/button>/,
    'included-route-open has visible Open in planner copy');
  assert.match(html, /included-route-center[\s\S]{0,180}included-route-open[\s\S]{0,180}included-route-export/,
    'Open in planner sits beside Center and Export in the detail actions');
  assertAppUsesElement('included-route-open');

  const start = app.indexOf('function openIncludedRouteInPlanner(');
  assert.notEqual(start, -1, 'app.js defines openIncludedRouteInPlanner');
  const openSource = app.slice(start, start + 700);
  assert.match(openSource, /includedRouteInterchange\(\)/, 'Open in planner uses the existing interchange payload');
  assert.match(openSource, /openRoutePayload\(payload\)/, 'Open in planner uses the same import/open path as route files');
  assert.match(app, /addEventListener\('click',openIncludedRouteInPlanner\)/, 'the detail button is wired');
});

test('included-route direction chevrons use a chevron image on a line-placement symbol layer', () => {
  assert.match(cartography, /['\"]route-chevron['\"]\s*:\s*'<svg/,
    'shared cartography registers an SVG route-chevron image');

  const combined = `${cartography}\n${app}`;
  const contexts = contextsAround(combined, 'route-chevron', 1000);
  assert.ok(contexts.some(context =>
    /included-route/.test(context) &&
    /type\s*:\s*['"]symbol['"]/.test(context) &&
    /['"]?icon-image['"]?\s*:\s*['"]route-chevron['"]/.test(context) &&
    /['"]?symbol-placement['"]?\s*:\s*['"]line['"]/.test(context)
  ), 'an included-route chevron symbol layer uses route-chevron with symbol-placement line');
  assert.match(app, /addChevronLayer\(chevronId,sourceId,kind==='network'\?\.92:\.68/,
    'planner chevrons retain separate network/direct treatment');
  assert.match(app, /color='#f7f7f2'/,
    'chevrons use a high-contrast neutral fill rather than disappearing into the route line');
  assert.doesNotMatch(app, /route\.id===activeRouteId\?['"]visible['"]/,
    'chevrons remain per-route rather than appearing only on the active route');
  assert.match(app, /addChevronLayer\(['"]included-route-chevron['"],['"]included-route['"],\.95,\.5,10\.2\)/,
    'included-route chevrons use the shared high-contrast direction treatment');
});

test('TrailMap JSON export preserves routing compatibility fields', () => {
  const start = app.indexOf('function routeInterchange(');
  assert.notEqual(start, -1, 'app.js keeps routeInterchange as the export compatibility boundary');
  const exportSource = app.slice(start, start + 3500);
  assert.match(exportSource, /format\s*:\s*['"]trailmap-route['"]/, 'export format remains trailmap-route');
  assert.match(exportSource, /version\s*:\s*1\b/, 'schema-v1 consumers remain supported');

  assert.match(exportSource, /points\s*:\s*segment\.points\.map\([\s\S]{0,320}\bcolor\b/,
    'each exported route point carries its optional per-point color');

  assert.match(exportSource, /draftLegModes\s*:/, 'export includes draftLegModes');
  assert.match(exportSource, /localLegs\s*:/, 'export includes localLegs');

  const legStart = app.indexOf('function routeInterchangeLeg(');
  assert.notEqual(legStart, -1, 'app.js serializes local legs through routeInterchangeLeg');
  const legSource = app.slice(legStart, legStart + 1800);
  assert.match(legSource, /routingMode\s*:\s*normalizeRoutingMode\s*\(/,
    'exported local legs include normalized routingMode');
  assert.match(legSource, /parts\s*:/, 'exported local legs preserve network/direct parts');

  assert.match(app, /draftLegModes:\{\.\.\.\(segment\.draftLegModes\|\|\{\}\)\}/,
    'local planner persistence retains draftLegModes across reloads');
  assert.match(app, /legs:\(segment\.legs\?\?segment\.savedLegs\)\?\.map\(serializeStoredLeg\)/,
    'local planner persistence serializes legs without exporting web-only fields');
  assert.match(app, /restoreDraftLegModes\(data\.draftLegModes,points,savedLegs\|\|\[\]\)/,
    'restored segments rebuild draftLegModes from storage or legacy localLegs');
});

function extractFunction(name) {
  const start = app.indexOf(`function ${name}(`);
  assert.notEqual(start, -1, `app.js defines ${name}`);
  const open = app.indexOf('{', start);
  let depth = 0;
  for (let index = open; index < app.length; index++) {
    if (app[index] === '{') depth++;
    if (app[index] === '}') {
      depth--;
      if (!depth) return app.slice(start, index + 1);
    }
  }
  assert.fail(`could not extract ${name}`);
}

function plain(value) {
  return JSON.parse(JSON.stringify(value));
}

function evaluateExportHelpers() {
  const names = ['validCoordinate', 'sameCoordinate', 'copyLegCoordinates', 'normalizeLegPart', 'copyRouteCoordinates', 'normalizeRoutingMode',
    'routeLegKey', 'routeInterchangeLegParts', 'routeInterchangeLeg', 'segmentGeometry',
    'segmentDraftLegModes', 'routeInterchange', 'includedRouteElevation', 'includedRoutePayloadFromDetail', 'includedRouteInterchange'];
  const context = vm.createContext({
    pins: [],
    pinIcons: new Map(),
    includedRouteState: {selectedDetail: null, compatibleMapRevision: null}
  });
  vm.runInContext(names.map(extractFunction).join('\n'), context);
  return context;
}

test('planner interchange function emits iPhone v1 leg modes, colors, routing modes and parts', () => {
  const helpers = evaluateExportHelpers();
  const a = {id: 'a', name: 'A', order: 1, coordinates: [-120, 38], color: '#4387d1'};
  const b = {id: 'b', name: 'B', order: 2, coordinates: [-119.99, 38.01]};
  const c = {id: 'c', name: 'C', order: 3, coordinates: [-119.98, 38.02]};
  const networkLeg = {type: 'network', coordinates: [
    a.coordinates, [-119.999, 38.001], [-119.995, 38.005], [-119.991, 38.009], b.coordinates
  ]};
  const directLeg = {type: 'direct', coordinates: [b.coordinates, c.coordinates], routingMode: 'line'};
  const exported = helpers.routeInterchange({id: 'route-1', name: 'Compatibility', segments: [{
    id: 'segment-1', name: 'Segment 1', color: '#ce5f32', points: [a, b, c],
    draftLegModes: {'b->c': 'line', 'deleted->x': 'line'}, legs: [networkLeg, directLeg], hidden: false, distance: 1.25,
    profile: {samples: [{distance: 0, elevation: 1000, coordinate: a.coordinates}], stats: {gain: 12, loss: 3}}
  }]});

  assert.equal(exported.format, 'trailmap-route');
  assert.equal(exported.version, 1);
  const segment = exported.route.segments[0];
  assert.deepEqual(plain(segment.points.map(point => point.color)), ['#4387d1', '#ce5f32', '#ce5f32'],
    'custom point colors survive and missing colors inherit the segment color');
  assert.deepEqual(plain(segment.draftLegModes), {'a->b': 'magnet', 'b->c': 'line'});
  assert.equal(segment.localLegs.length, 2);
  assert.equal(segment.localLegs[0].followsTrail, true);
  assert.equal(segment.localLegs[0].routingMode, 'magnet');
  assert.deepEqual(plain(segment.localLegs[0].parts.map(part => part.kind)), ['connector', 'network', 'connector']);
  assert.equal(segment.localLegs[1].followsTrail, false);
  assert.equal(segment.localLegs[1].routingMode, 'line');
  assert.deepEqual(plain(segment.localLegs[1].parts.map(part => part.kind)), ['direct']);
  const explicit = helpers.routeInterchangeLeg({type: 'network', coordinates: [a.coordinates, b.coordinates], routingMode: 'line',
    parts: [{kind: 'legacyUnknown', coordinates: [a.coordinates, b.coordinates]}]});
  assert.equal(explicit.routingMode, 'line');
  assert.deepEqual(plain(explicit.parts), [{kind: 'legacyUnknown', coordinates: [a.coordinates, b.coordinates]}]);
  assert.equal(segment.elevation.gainMeters, 12);
  assert.equal(segment.elevation.distanceMeters, 1250);
});

test('included-route export treats baked geometry as one network leg part', () => {
  const helpers = evaluateExportHelpers();
  const geometry = [[-119.65, 37.716], [-119.649, 37.717], [-119.648, 37.718]];
  helpers.includedRouteState.selectedDetail = {
    id: 'test-route', name: 'Test Route', trip_type: 'loop',
    start_name: 'Trailhead', end_name: 'Trailhead', route_revision: 3, updated_at: '2026-01-01T00:00:00Z',
    geometry, distance_m: 200, gain_m: 20, loss_m: 20,
    profile: {samples: [[0, 1200, -119.65, 37.716], [25, 1204, -119.649, 37.717]], gainMeters: 20, lossMeters: 20, distanceMeters: 200},
    warnings: [{type: 'review-note'}]
  };
  helpers.includedRouteState.compatibleMapRevision = 'map-rev';
  const exported = helpers.includedRouteInterchange();
  const segment = exported.route.segments[0];
  assert.equal(exported.format, 'trailmap-route');
  assert.equal(segment.localLegs.length, 1);
  assert.equal(segment.localLegs[0].routingMode, 'magnet');
  assert.deepEqual(plain(segment.localLegs[0].parts), [{kind: 'network', coordinates: geometry}]);
  assert.deepEqual(plain(segment.geometry), geometry);
  assert.deepEqual(plain(segment.draftLegModes), {'test-route-start->test-route-end': 'magnet'});
  assert.deepEqual(plain(segment.elevation.samples[1].coordinates), [-119.649, 37.717]);
  assert.deepEqual(plain(exported.route.provenance.packRefs), [{regionID: 'yosemite-national-park', revision: 'map-rev'}]);
});

function evaluateRestoreHelpers() {
  const names = ['validCoordinate', 'sameCoordinate', 'copyLegCoordinates', 'normalizeLegPart', 'joinLegPartCoordinates',
    'normalizeRoutingMode', 'routeLegKey', 'exactRouteHexColor', 'incomingLegColor', 'normalizeStoredLeg', 'serializeStoredLeg', 'restoreDraftLegModes', 'restoreRouteLegs'];
  const context = vm.createContext({});
  vm.runInContext(names.map(extractFunction).join('\n'), context);
  return context;
}

test('restored local legs preserve iPhone parts, modes, coordinates and provisional fallback state', () => {
  const helpers = evaluateRestoreHelpers();
  const start = [-120, 38], snap = [-119.999, 38.001], end = [-119.99, 38.01], offtrail = [-119.98, 38.02];
  const restored = helpers.restoreRouteLegs([
    {followsTrail: true, routingMode: 'magnet', parts: [
      {kind: 'connector', coordinates: [start, snap]},
      {kind: 'network', coordinates: [snap, end]}
    ]},
    {type: 'direct', coordinates: [end, offtrail], routingMode: 'line', provisional: true}
  ]);
  assert.ok(restored, 'valid v1/internal legs restore');
  assert.equal(restored[0].type, 'network');
  assert.equal(restored[0].routingMode, 'magnet');
  assert.deepEqual(plain(restored[0].coordinates), [start, snap, end],
    'part-only legs rebuild their full endpoint-to-endpoint coordinate line');
  assert.deepEqual(plain(restored[0].parts.map(part => part.kind)), ['connector', 'network']);
  assert.equal(restored[1].type, 'direct');
  assert.equal(restored[1].routingMode, 'line');
  assert.equal(restored[1].provisional, true);

  const points = [
    {id: 'a', coordinates: start},
    {id: 'b', coordinates: end},
    {id: 'c', coordinates: offtrail}
  ];
  assert.deepEqual(plain(helpers.restoreDraftLegModes(undefined, points, restored)), {'b->c': 'line'});

  const copy = helpers.serializeStoredLeg(restored[0]);
  copy.parts[0].coordinates[0][0] = -121;
  assert.equal(restored[0].parts[0].coordinates[0][0], -120, 'persisted leg serialization deep-copies parts');
  assert.equal(helpers.restoreRouteLegs([{type: 'network', coordinates: [[0, 0]]}]), undefined,
    'truncated legs are rejected instead of being treated as authoritative geometry');
  assert.equal(helpers.exactRouteHexColor('#ABCDEF'), '#abcdef');
  assert.equal(helpers.incomingLegColor({color: '#ce5f32', points: [{}, {color: '#ABCDEF'}]}, 0), '#abcdef',
    'a leg uses its incoming destination point color exactly like the iPhone canvas');
  assert.equal(helpers.incomingLegColor({color: '#ce5f32', points: [{}, {}]}, 0), '#ce5f32');
});

function evaluateOpenRouteHelpers() {
  const names = ['validCoordinate', 'sameCoordinate', 'copyLegCoordinates', 'normalizeLegPart', 'joinLegPartCoordinates',
    'normalizeRoutingMode', 'routeLegKey', 'exactRouteHexColor', 'normalizeStoredLeg', 'restoreDraftLegModes',
    'restoreRouteLegs', 'summarizeElevation', 'restoreSavedElevation', 'pointFromData', 'makeSegment',
    'routeColorFromData', 'restoreSegmentFromData', 'normalizeRouteData', 'validRouteImportPayload',
    'normalizeImportedRouteData', 'openRoutePayload'];
  const calls = {selected: [], toasts: [], renumbered: 0, persisted: 0, pinsMerged: 0};
  const routes = [];
  const context = vm.createContext({
    crypto: require('node:crypto').webcrypto,
    routes,
    mergeImportedRoutePins() { calls.pinsMerged++; return 0; },
    renumberPointOrders() { calls.renumbered++; },
    persistRoutes() { calls.persisted++; },
    selectRoute(id) { calls.selected.push(id); },
    toastMessage(text) { calls.toasts.push(text); }
  });
  const palette = app.match(/^const ROUTE_PALETTE=.*$/m)[0];
  const legacy = app.match(/^const LEGACY_ROUTE_COLORS=.*$/m)[0];
  vm.runInContext([palette, legacy, ...names.map(extractFunction)].join('\n'), context);
  return {context, calls, routes};
}

test('route import opening appends a valid schema-v1 route and rejects duplicates without overwriting', () => {
  const {context, calls, routes} = evaluateOpenRouteHelpers();
  const a = [-119.65, 37.716], b = [-119.648, 37.718];
  const payload = {format: 'trailmap-route', version: 1, route: {
    id: 'included-test-route', name: 'Included test route', segments: [{
      id: 'included-test-segment', name: 'Included test segment', color: '#e3b341', visible: true,
      points: [
        {id: 'start', order: 1, name: 'Start', coordinates: a, color: '#e3b341'},
        {id: 'end', order: 2, name: 'End', coordinates: b, color: '#e3b341'}
      ],
      draftLegModes: {'start->end': 'magnet'},
      localLegs: [{followsTrail: true, routingMode: 'magnet', coordinates: [a, b],
        parts: [{kind: 'network', coordinates: [a, b]}]}],
      geometry: [a, b]
    }], pins: []
  }};

  const opened = context.openRoutePayload(payload);
  assert.equal(opened.duplicate, false);
  assert.equal(routes.length, 1, 'the normalized route is appended to the open-route library');
  assert.equal(routes[0].segments.length, 1, 'opening does not flatten segment structure');
  assert.equal(routes[0].segments[0].savedLegs.length, 1, 'schema localLegs survive as internal legs');
  assert.deepEqual(calls.selected, ['included-test-route']);
  assert.equal(calls.renumbered, 1, 'imported point orders are renumbered');
  assert.equal(calls.persisted, 1, 'the opened route is persisted');
  assert.match(calls.toasts.at(-1), /opened in the planner/);

  const duplicate = context.openRoutePayload(payload);
  assert.equal(duplicate.duplicate, true);
  assert.equal(routes.length, 1, 'a duplicate id selects the open route instead of overwriting it');
  assert.deepEqual(calls.selected, ['included-test-route', 'included-test-route']);
  assert.match(calls.toasts.at(-1), /already open/);
  assert.throws(() => context.openRoutePayload({format: 'trailmap-route', version: 1, route: {id: 'bad', segments: []}}),
    /Malformed TrailMap route file/, 'malformed imports are rejected');
});

test('recompute keys accepted legs by endpoints and mode while rerouting only provisional graph fallbacks', () => {
  const start = app.indexOf('function recomputeAllRoutes()');
  assert.notEqual(start, -1, 'app.js defines recomputeAllRoutes');
  const source = app.slice(start, start + 7000);
  assert.match(source, /const legModes=segment\.points\.slice\(1\)/,
    'the geometry key includes per-leg routing modes');
  assert.match(source, /pointKey\s*=\s*JSON\.stringify\(\{points,modes:legModes\}\)/,
    'mode changes invalidate the route geometry key');
  assert.match(source, /normalizeRoutingMode\(leg\.routingMode\)===legModes\[i\]/,
    'saved legs are authoritative only when their mode still matches the draft mode');
  assert.match(source, /const useSaved = matchesSaved && \(!data \|\| !saved\.some\(leg => leg\.provisional\)\)/,
    'accepted/baked legs survive graph load while provisional no-graph fallbacks reroute');
  assert.doesNotMatch(source, /matchesSaved\s*=\s*!data\s*&&/,
    'saved legs are not discarded merely because the bundled routing graph became available');
  assert.match(source, /routeInterchangeLegParts\(leg\)/,
    'rendering uses schema parts so connector/direct portions keep their off-trail treatment');
  assert.match(source, /segment\.networkLegs=\[\][\s\S]*segment\.directLegs=\[\]/,
    'part rendering tracks which incoming leg produced every network/direct line part');
  assert.match(app, /'line-color':\['get','color'\]/,
    'route line paint is data-driven so each leg can use its incoming point color');
  assert.match(app, /ctx\.strokeStyle = incomingLegColor\(segment,legIndex\)/,
    'the elevation profile also strokes each leg in its incoming point color');
});
