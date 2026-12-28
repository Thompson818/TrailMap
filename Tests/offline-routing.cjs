const {test} = require('node:test');
const assert = require('node:assert/strict');
const TrailRouting = require('../web/src/services/routing.js');

const bentData = {
  nodes: [[-120000000, 39000000], [-119998000, 39000000], [-119998000, 39002000], [-119996000, 39002000]],
  edges: [[0, 1, 3, 173], [1, 2, 3, 222], [2, 3, 3, 173]]
};
const bentGraph = TrailRouting.createGraph(bentData);

function assertPointAlmost(actual, expected, epsilon = 1e-9) {
  assert.ok(Math.abs(actual[0] - expected[0]) <= epsilon, `longitude ${actual[0]} != ${expected[0]}`);
  assert.ok(Math.abs(actual[1] - expected[1]) <= epsilon, `latitude ${actual[1]} != ${expected[1]}`);
}

function assertHasPoint(coordinates, expected) {
  assert.ok(coordinates.some(point =>
    Math.abs(point[0] - expected[0]) <= 1e-9 && Math.abs(point[1] - expected[1]) <= 1e-9),
    `missing ${expected}`);
}

test('routes along a bent local track and preserves requested endpoints', () => {
  const start = [-119.999, 39];
  const end = [-119.997, 39.002];
  const leg = TrailRouting.routeLeg(start, end, bentGraph);
  assert.equal(leg.type, 'network');
  assert.deepStrictEqual(leg.coordinates[0], start);
  assert.deepStrictEqual(leg.coordinates.at(-1), end);
  assertHasPoint(leg.coordinates, [-119.998, 39]);
  assertHasPoint(leg.coordinates, [-119.998, 39.002]);
});

test('same-edge routing does not overshoot either requested location', () => {
  const start = [-119.9995, 39];
  const end = [-119.999, 39];
  const leg = TrailRouting.routeLeg(start, end, bentGraph);
  assert.equal(leg.type, 'network');
  assert.equal(leg.coordinates.length, 4);
  assertPointAlmost(leg.coordinates[1], start);
  assertPointAlmost(leg.coordinates[2], end);
});

test('reversed travel on a one-way edge honestly falls back to direct', () => {
  const graph = TrailRouting.createGraph({
    nodes: [[-120000000, 39000000], [-119998000, 39000000]],
    edges: [[0, 1, 1, 173]]
  });
  const leg = TrailRouting.routeLeg([-119.9985, 39], [-119.9995, 39], graph);
  assert.deepStrictEqual(leg, {type: 'direct', coordinates: [[-119.9985, 39], [-119.9995, 39]]});
});

test('distant clicks do not snap to the network', () => {
  const start = [-119.999, 39.01];
  const end = [-119.997, 39.012];
  const leg = TrailRouting.routeLeg(start, end, bentGraph);
  assert.deepStrictEqual(leg, {type: 'direct', coordinates: [start, end]});
});

test('heap-ordered search selects the lower-cost branch', () => {
  const graph = TrailRouting.createGraph({
    nodes: [
      [-120001000, 39000000],
      [-120000000, 39000000],
      [-120000000, 39000500],
      [-119999500, 39000500],
      [-119999000, 39000000],
      [-119998000, 39000000]
    ],
    edges: [
      [0, 1, 3, 86],
      [1, 4, 3, 1000],
      [1, 2, 3, 100],
      [2, 3, 3, 100],
      [3, 4, 3, 100],
      [4, 5, 3, 86]
    ]
  });
  const leg = TrailRouting.routeLeg([-120.0005, 39], [-119.9985, 39], graph);
  assert.equal(leg.type, 'network');
  assertPointAlmost(leg.coordinates[2], [-120, 39]);
  assertPointAlmost(leg.coordinates[3], [-120, 39.0005]);
  assertPointAlmost(leg.coordinates[4], [-119.9995, 39.0005]);
  assertPointAlmost(leg.coordinates[5], [-119.999, 39]);
});
