const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const nodeCrypto = require('node:crypto');

const root = path.join(__dirname, '..');
const labSource = fs.readFileSync(path.join(root, 'web/terrain-lab/app.js'), 'utf8');
const labHtml = fs.readFileSync(path.join(root, 'web/terrain-lab/index.html'), 'utf8');

function sourceBetween(start, end) {
  const from = labSource.indexOf(start);
  assert.notEqual(from, -1, `missing ${start}`);
  const to = labSource.indexOf(end, from);
  assert.notEqual(to, -1, `missing ${end}`);
  return labSource.slice(from, to);
}

function singleLineFunction(name) {
  const match = labSource.match(new RegExp(`function ${name}\\([^\\n]*\\n`));
  assert.ok(match, `missing ${name}`);
  return match[0];
}

test('Terrain Lab HTML removes segment workflow and exposes routing/point editor controls', () => {
  assert.equal(htmlIncludes('id="new-segment"'), false);
  assert.equal(htmlIncludes('id="segment-list"'), false);
  assert.equal(htmlIncludes('active-segment-label'), false);
  assert.equal(htmlIncludes('SEGMENTS'), false);
  assert.ok(htmlIncludes('id="routing-mode"'));
  assert.ok(htmlIncludes('aria-label="Routing mode: Magnet"'));
  assert.ok(htmlIncludes('id="selected-point-editor"'));
  assert.ok(htmlIncludes('id="selected-point-colors"'));
  assert.ok(htmlIncludes('id="selected-point-coordinate-error"'));
});

function htmlIncludes(text) {
  return labHtml.includes(text);
}

test('route editor source keeps migration, per-leg modes, point colors, and no Overpass dependency', () => {
  assert.ok(labSource.includes('const usedPointIds=new Set()'));
  assert.ok(labSource.includes('flattenedLegs'));
  assert.ok(labSource.includes('draftLegModes'));
  assert.ok(labSource.includes('routingMode:normalizeRoutingMode(leg.routingMode)'));
  assert.ok(labSource.includes('localLegs:(segment.legs||[]).map(routeInterchangeLeg)'));
  assert.ok(labSource.includes('parts:routeInterchangeLegParts(leg)'));
  assert.ok(labSource.includes('coordinates:[...coordinates],color'));
  assert.ok(!/overpass/i.test(labSource));
  assert.equal(labSource.includes('function findNearbyPoint'), false);
  assert.equal(labSource.includes('renderSegments'), false);
});

test('restore migration flattens segments, copies shared ids, remaps leg modes, and preserves colors', () => {
  const a = [-120.1, 39.0], b = [-120.101, 39.001], c = [-120.102, 39.002];
  const saved = [{
    id: 'route-1', name: 'Migrated route', segments: [
      {
        id: 'segment-1', name: 'First', color: '#ce5f32',
        points: [
          {id: 'a', order: 1, name: 'A', coordinates: a},
          {id: 'b', order: 2, name: 'B', coordinates: b}
        ],
        legs: [{type: 'direct', coordinates: [a, b], routingMode: 'line'}],
        draftLegModes: {'a->b': 'line'}
      },
      {
        id: 'segment-2', name: 'Second', color: '#4387d1', hidden: true,
        points: [
          {id: 'b', order: 2, name: 'B copy', coordinates: [...b]},
          {id: 'c', order: 3, name: 'C', coordinates: c}
        ],
        legs: [{type: 'direct', coordinates: [b, c]}],
        draftLegModes: {'b->c': 'magnet'}
      }
    ]
  }, {
    id: 'route-2', name: 'Other route', segments: [{
      id: 'other-segment', color: '#30afa3',
      points: [
        {id: 'b', order: 1, name: 'Independent B', coordinates: [-119.9, 38.9]},
        {id: 'a', order: 2, name: 'Independent A', coordinates: [-119.899, 38.901]}
      ],
      legs: [{type: 'direct', coordinates: [[-119.9, 38.9], [-119.899, 38.901]], routingMode: 'line'}],
      draftLegModes: {'b->a': 'line'}
    }]
  }];

  const migrationCode = [
    labSource.match(/const ROUTE_PALETTE=[^\n]+\n/)[0],
    labSource.match(/const LEGACY_ROUTE_COLORS=[^\n]+\n/)[0],
    singleLineFunction('routeColorFromData'),
    singleLineFunction('makeSegment'),
    singleLineFunction('pointFromData'),
    singleLineFunction('normalizeRoutingMode'),
    singleLineFunction('legKey'),
    singleLineFunction('copyLegCoordinates'),
    `function validCoordinate(coordinate) {
      return Array.isArray(coordinate) && coordinate.length === 2 &&
        coordinate.every(Number.isFinite) && Math.abs(coordinate[0]) <= 180 && Math.abs(coordinate[1]) <= 90;
    }`,
    `function sameCoordinate(a, b) {
      return !!a && !!b && Math.abs(a[0] - b[0]) < 1e-8 && Math.abs(a[1] - b[1]) < 1e-8;
    }`,
    `function summarizeElevation() { return null; }`,
    sourceBetween('function restoreSavedElevation', 'function restoreRoutes()'),
    sourceBetween('function restoreRouteLegs', 'function modeForLeg'),
    sourceBetween('function restoreRoutes()', 'let routes=restoreRoutes();'),
    'return restoreRoutes();'
  ].join('\n');
  const storage = {
    getItem(key) {
      return key === 'trailmap.terrainLab.routes' ? JSON.stringify(saved) : null;
    }
  };
  const restored = new Function('localStorage', 'crypto', migrationCode)(storage, nodeCrypto);

  assert.equal(restored.length, 2);
  const route = restored[0];
  assert.equal(route.segments.length, 1);
  const segment = route.segments[0];
  assert.equal(segment.id, 'segment-1');
  assert.equal(segment.hidden, false);
  assert.equal(route.activeSegmentId, segment.id);
  assert.equal(segment.points.length, 3, 'duplicate junction point is collapsed');
  assert.deepEqual(segment.points.map(point => point.id), ['a', 'b', 'c']);
  assert.equal(segment.points[0].color, '#ce5f32');
  assert.equal(segment.points[1].color, '#ce5f32');
  assert.equal(segment.points[2].color, '#4387d1');
  assert.notEqual(segment.points[0].coordinates, a, 'migration deep-copies coordinates');
  assert.equal(segment.draftLegModes['a->b'], 'line');
  assert.equal(segment.draftLegModes['b->c'], 'magnet');
  assert.equal(segment.savedLegs.length, 2);
  for (let i = 1; i < segment.points.length; i++) {
    const previous = segment.points[i - 1].coordinates;
    const current = segment.points[i].coordinates;
    assert.notDeepEqual(current, previous, 'flattening does not create zero-length control legs');
  }

  const copied = restored[1].segments[0].points[0];
  const copiedSecond = restored[1].segments[0].points[1];
  assert.notEqual(copied.id, 'b', 'a shared id in another route becomes an independent copy');
  assert.notEqual(copiedSecond.id, 'a', 'the second shared id is copied too');
  assert.match(copied.id, /^[0-9a-f-]{36}$/i);
  assert.equal(restored[1].segments[0].draftLegModes[`${copied.id}->${copiedSecond.id}`], 'line',
    'draft leg-mode keys are remapped when point ids change');
  assert.equal(restored[1].segments[0].draftLegModes['b->a'], undefined);
});


test('routing toggle is session-scoped and undo snapshots stay route-scoped', () => {
  assert.equal(labSource.includes('trailmap.terrainLab.routingMode'), false,
    'routing mode deliberately resets each lab session');
  const toggleBlock = labSource.match(/document\.querySelector\('#routing-mode'\)\?\.addEventListener\('click',[\s\S]*?\}\);/);
  assert.ok(toggleBlock, 'missing routing-mode click handler');
  assert.equal(toggleBlock[0].includes('draftLegModes'), false,
    'the routing toggle must not rewrite existing leg modes');
  assert.equal(toggleBlock[0].includes('pushUndoSnapshot'), false,
    'changing the next-leg mode is not itself a route edit');
  assert.ok(labSource.includes('const undoStacks=new Map()'));
  assert.ok(labSource.includes('function routeEditSnapshot'));
  assert.ok(labSource.includes('undoStacks.get(activeRouteId)'));
  assert.ok(labSource.includes('endUndoTransaction();\n  activeRouteId=id;'),
    'route switches close in-progress undo transactions');
  assert.ok(labSource.includes('suppressMarkerClickUntil'));
  assert.ok(labSource.includes('renderSelectedPointEditor({forceCoordinates:true})'));
});
