const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const zlib = require('node:zlib');

const root = path.resolve(__dirname, '..');
const servicePath = path.join(root, 'web/src/services/route-bundle.js');
const serviceSource = fs.readFileSync(servicePath, 'utf8');

function loadService() {
  const context = vm.createContext({
    console,
    TextDecoder,
    DecompressionStream: globalThis.DecompressionStream,
    ReadableStream: globalThis.ReadableStream
  });
  vm.runInContext(serviceSource, context, {filename: servicePath});
  assert.ok(context.TrailMapRouteBundle, 'service exposes the TrailMapRouteBundle global');
  return context.TrailMapRouteBundle;
}

function hostify(value) {
  if (Array.isArray(value)) {
    const output = [];
    for (let index = 0; index < value.length; index += 1) output[index] = hostify(value[index]);
    return output;
  }
  if (value && typeof value === 'object') {
    const output = {};
    for (const key of Object.keys(value)) output[key] = hostify(value[key]);
    return output;
  }
  return value;
}

function assertDeepEqual(actual, expected) {
  // vm-created arrays have a different realm prototype; compare plain host-realm copies.
  assert.deepEqual(hostify(actual), hostify(expected));
}

function crc32(buffer) {
  let crc = 0xffffffff;
  for (const byte of buffer) {
    crc ^= byte;
    for (let bit = 0; bit < 8; bit += 1) {
      crc = (crc >>> 1) ^ ((crc & 1) ? 0xedb88320 : 0);
    }
  }
  return (crc ^ 0xffffffff) >>> 0;
}

function zipEntries(entries) {
  const localParts = [];
  const centralParts = [];
  let offset = 0;

  for (const entry of entries) {
    const name = Buffer.from(entry.name, 'utf8');
    const uncompressed = Buffer.from(entry.data);
    const compressed = entry.compressedData ? Buffer.from(entry.compressedData) : uncompressed;
    const method = entry.method || 0;
    const crc = crc32(uncompressed);

    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50, 0);
    local.writeUInt16LE(20, 4);
    local.writeUInt16LE(0x0800, 6);
    local.writeUInt16LE(method, 8);
    local.writeUInt16LE(0, 10);
    local.writeUInt16LE(33, 12);
    local.writeUInt32LE(crc, 14);
    local.writeUInt32LE(compressed.length, 18);
    local.writeUInt32LE(uncompressed.length, 22);
    local.writeUInt16LE(name.length, 26);
    local.writeUInt16LE(0, 28);
    localParts.push(local, name, compressed);

    const central = Buffer.alloc(46);
    central.writeUInt32LE(0x02014b50, 0);
    central.writeUInt16LE(20, 4);
    central.writeUInt16LE(20, 6);
    central.writeUInt16LE(0x0800, 8);
    central.writeUInt16LE(method, 10);
    central.writeUInt16LE(0, 12);
    central.writeUInt16LE(33, 14);
    central.writeUInt32LE(crc, 16);
    central.writeUInt32LE(compressed.length, 20);
    central.writeUInt32LE(uncompressed.length, 24);
    central.writeUInt16LE(name.length, 28);
    central.writeUInt16LE(0, 30);
    central.writeUInt16LE(0, 32);
    central.writeUInt16LE(0, 34);
    central.writeUInt16LE(0, 36);
    central.writeUInt32LE(0, 38);
    central.writeUInt32LE(offset, 42);
    centralParts.push(central, name);

    offset += local.length + name.length + compressed.length;
  }

  const centralDirectory = Buffer.concat(centralParts);
  const end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50, 0);
  end.writeUInt16LE(0, 4);
  end.writeUInt16LE(0, 6);
  end.writeUInt16LE(entries.length, 8);
  end.writeUInt16LE(entries.length, 10);
  end.writeUInt32LE(centralDirectory.length, 12);
  end.writeUInt32LE(offset, 16);
  end.writeUInt16LE(0, 20);
  return Buffer.concat([...localParts, centralDirectory, end]);
}

function toArrayBuffer(buffer) {
  return buffer.buffer.slice(buffer.byteOffset, buffer.byteOffset + buffer.byteLength);
}

const gpxPayload = Buffer.from('<?xml version="1.0" encoding="UTF-8"?><gpx version="1.1" creator="test"></gpx>', 'utf8');

function zipDocument(document, options = {}) {
  const json = Buffer.from(JSON.stringify(document), 'utf8');
  const method = options.method || 0;
  const compress = (data) => method === 8 ? zlib.deflateRawSync(data) : data;
  return zipEntries([
    {name: 'route.json', data: json, compressedData: compress(json), method},
    {name: 'route.gpx', data: gpxPayload, compressedData: compress(gpxPayload), method}
  ]);
}

const p1 = [-120.1000, 38.9000];
const p2 = [-120.0990, 38.9000];
const p3 = [-120.0980, 38.9010];
const p4 = [-120.0970, 38.9010];
const snap = [-120.0995, 38.9001];
const networkMid = [-120.0992, 38.90005];
const directMid = [-120.0985, 38.9004];

function happyDocument() {
  return {
    format: 'trailmap-route',
    version: 2,
    route: {
      id: 'route-1',
      revision: 3,
      name: 'Tahoe QA import',
      createdAt: '2025-12-28T12:00:00Z',
      updatedAt: '2025-12-28T12:30:00.000Z',
      points: [
        {id: 'p1', name: 'Start', order: 1, coordinates: p1},
        {id: 'p2', name: 'Junction', order: 2, coordinates: p2},
        {id: 'p3', name: 'Shared saddle', order: 3, coordinates: p3},
        {id: 'p4', name: 'End', order: 4, coordinates: p4}
      ],
      segments: [
        {
          id: 's1',
          name: 'Approach',
          color: '#CE5F32',
          visible: true,
          pointIDs: ['p1', 'p2', 'p3'],
          legs: [
            {
              id: 's1-leg-1',
              fromPointID: 'p1',
              toPointID: 'p2',
              status: 'accepted',
              graphRef: 'tahoe-development/rev-1',
              parts: [
                {kind: 'connector', coordinates: [p1, snap]},
                {kind: 'network', coordinates: [snap, networkMid, p2]}
              ],
              distanceMeters: 150,
              routingMode: 'magnet'
            },
            {
              id: 's1-leg-2',
              fromPointID: 'p2',
              toPointID: 'p3',
              status: 'accepted',
              reason: 'userSelectedDirect',
              parts: [
                {kind: 'direct', coordinates: [p2, directMid, p3]}
              ],
              distanceMeters: 100,
              routingMode: 'line'
            }
          ],
          gapBefore: false,
          distanceMeters: 250,
          profile: {
            status: 'ready',
            source: {regionID: 'tahoe-development', revision: 'rev-1', spacingMeters: 25, verticalDatum: 'NAVD88', algorithm: 'test'},
            samples: [
              {distanceMeters: 0, elevationMeters: 1000, coordinates: p1},
              {distanceMeters: 125, elevationMeters: 1012, coordinates: p2},
              {distanceMeters: 250, elevationMeters: 1020, coordinates: p3}
            ],
            gainMeters: 20,
            lossMeters: 0
          }
        },
        {
          id: 's2',
          name: 'Hidden ridge',
          color: '#4387D1',
          visible: false,
          pointIDs: ['p3', 'p4'],
          legs: [
            {
              id: 's2-leg-1',
              fromPointID: 'p3',
              toPointID: 'p4',
              status: 'accepted',
              parts: [
                {kind: 'network', coordinates: [p3, p4]}
              ],
              distanceMeters: 80
            }
          ],
          gapBefore: true,
          distanceMeters: 80,
          profile: {
            status: 'unavailable',
            samples: [],
            gainMeters: null,
            lossMeters: null
          }
        }
      ],
      pins: [
        {id: 'pin-1', name: 'Meet here', icon: 'trailhead', coordinates: p3}
      ],
      totals: {
        distanceMeters: 330,
        gainMeters: 20,
        lossMeters: 0,
        profileStatus: 'partial'
      },
      provenance: {
        packRefs: [{regionID: 'tahoe-development', revision: 'rev-1'}],
        warningCodes: ['fixtureWarning']
      }
    }
  };
}

function legacyDocument(pointCount) {
  const usePoints = pointCount === 2 ? ['p1', 'p3'] : ['p1', 'p2', 'p3'];
  const legacyGeometry = [p1, [-120.0991, 38.9008], p3];
  return {
    format: 'trailmap-route',
    version: 2,
    route: {
      id: `legacy-${pointCount}`,
      revision: 1,
      name: 'Imported legacy route',
      createdAt: '2025-12-28T12:00:00Z',
      updatedAt: '2025-12-28T12:00:00Z',
      points: [
        {id: 'p1', name: 'Start', order: 1, coordinates: p1},
        {id: 'p2', name: 'Middle control', order: 2, coordinates: p2},
        {id: 'p3', name: 'End', order: 3, coordinates: p3}
      ],
      segments: [
        {
          id: 'legacy-segment',
          name: 'Imported geometry',
          color: '#30AFA3',
          visible: true,
          pointIDs: usePoints,
          legacyGeometry: {
            parts: [{kind: 'legacyUnknown', coordinates: legacyGeometry}],
            warningCodes: ['legacyGeometry']
          },
          distanceMeters: 200,
          profile: {status: 'unavailable', samples: [], gainMeters: null, lossMeters: null}
        }
      ],
      pins: [],
      totals: {distanceMeters: 200, gainMeters: null, lossMeters: null, profileStatus: 'unavailable'},
      provenance: {packRefs: [], warningCodes: ['legacyGeometry']}
    }
  };
}

async function assertDocumentRejects(api, document, pattern) {
  const archive = zipDocument(document);
  await assert.rejects(
    api.documentFrom(toArrayBuffer(archive)),
    pattern
  );
}

test('service is a classic-script global and does not use eval', () => {
  const api = loadService();
  assert.equal(typeof api.read, 'function');
  assert.equal(typeof api.documentFrom, 'function');
  assert.equal(typeof api.webRouteDataFrom, 'function');
  assert.doesNotMatch(serviceSource, /\beval\s*\(/, 'service must not call eval');
});

test('happy path converts two segments, shared point ids, mixed parts, line mode, hidden state, elevation, and pins', async () => {
  const api = loadService();
  const archive = zipDocument(happyDocument());

  const entries = await api.read(toArrayBuffer(archive));
  assert.ok(ArrayBuffer.isView(entries['route.json']), 'read() returns uncompressed route.json bytes');
  assert.ok(ArrayBuffer.isView(entries['route.gpx']), 'read() returns uncompressed route.gpx bytes');

  const document = await api.documentFrom(toArrayBuffer(archive));
  assert.equal(document.format, 'trailmap-route');
  assert.equal(document.version, 2);
  assert.equal(document.route.segments.length, 2);

  const web = api.webRouteDataFrom(document, '#ce5f32');
  assert.equal(web.id, 'route-1');
  assert.equal(web.name, 'Tahoe QA import');
  assert.equal(web.revision, 3);
  assert.equal(web.createdAt, '2025-12-28T12:00:00Z');
  assert.equal(web.updatedAt, '2025-12-28T12:30:00.000Z');
  assertDeepEqual(web.pins, [{id: 'pin-1', name: 'Meet here', icon: 'trailhead', coordinates: p3}]);
  assertDeepEqual(web.provenance, {
    packRefs: [{regionID: 'tahoe-development', revision: 'rev-1'}],
    warningCodes: ['fixtureWarning']
  });
  assert.equal(web.totals, undefined, 'v2 totals are dropped');

  assert.equal(web.segments.length, 2);
  const [first, second] = web.segments;
  assertDeepEqual(first.points.map((point) => point.id), ['p1', 'p2', 'p3']);
  assertDeepEqual(second.points.map((point) => point.id), ['p3', 'p4']);
  assert.equal(first.points[2].id, second.points[0].id, 'the shared point id is preserved across segments');

  assert.equal(first.localLegs.length, 2);
  assert.equal(first.localLegs[0].type, 'network', 'any network part makes the web leg network');
  assertDeepEqual(first.localLegs[0].coordinates, [p1, snap, networkMid, p2]);
  assertDeepEqual(first.localLegs[0].parts.map((part) => part.kind), ['connector', 'network']);
  assert.equal(first.localLegs[0].routingMode, 'magnet');
  assert.equal(first.localLegs[1].type, 'direct');
  assertDeepEqual(first.localLegs[1].coordinates, [p2, directMid, p3]);
  assertDeepEqual(first.localLegs[1].parts.map((part) => part.kind), ['direct']);
  assert.equal(first.localLegs[1].routingMode, 'line', 'explicit line mode is preserved');
  assertDeepEqual(first.geometry, [p1, snap, networkMid, p2, directMid, p3]);
  assertDeepEqual(first.draftLegModes, {
    'p1->p2': 'magnet',
    'p2->p3': 'line'
  });

  assert.equal(second.visible, false, 'visible false remains visible false for normalizeRouteData');
  assert.equal(second.hidden, undefined, 'hidden normalization belongs to the parent web app');
  assert.equal(second.localLegs.length, 1);
  assert.equal(second.localLegs[0].routingMode, 'magnet', 'missing routingMode falls back to magnet');
  assertDeepEqual(second.draftLegModes, {'p3->p4': 'magnet'});

  assertDeepEqual(first.elevation, {
    samples: [
      {distanceMeters: 0, elevationMeters: 1000, coordinates: p1},
      {distanceMeters: 125, elevationMeters: 1012, coordinates: p2},
      {distanceMeters: 250, elevationMeters: 1020, coordinates: p3}
    ],
    gainMeters: 20,
    lossMeters: 0
  });
  assert.equal(Object.hasOwn(first.elevation, 'distanceMeters'), false, 'segment distance metadata is dropped');
  for (const key of ['distanceMeters', 'gapBefore']) assert.equal(Object.hasOwn(first, key), false, `${key} is dropped`);
  for (const key of ['status', 'source', 'reason']) {
    assert.equal(Object.hasOwn(first.localLegs[0], key), false, `leg ${key} is not copied into web data`);
  }
});

test('legacy geometry is preserved and synthesizes one local leg only for exactly two control points', async () => {
  const api = loadService();

  const twoPointDocument = await api.documentFrom(toArrayBuffer(zipDocument(legacyDocument(2))));
  const twoPointSegment = api.webRouteDataFrom(twoPointDocument).segments[0];
  const expectedGeometry = [p1, [-120.0991, 38.9008], p3];
  assertDeepEqual(twoPointSegment.geometry, expectedGeometry);
  assert.equal(twoPointSegment.localLegs.length, 1, 'exactly two control points produce one local leg');
  assert.equal(twoPointSegment.localLegs[0].type, 'network');
  assert.equal(twoPointSegment.localLegs[0].routingMode, 'magnet');
  assertDeepEqual(twoPointSegment.localLegs[0].coordinates, expectedGeometry);
  assertDeepEqual(twoPointSegment.localLegs[0].parts.map((part) => part.kind), ['legacyUnknown']);
  assertDeepEqual(twoPointSegment.draftLegModes, {'p1->p3': 'magnet'});

  const threePointDocument = await api.documentFrom(toArrayBuffer(zipDocument(legacyDocument(3))));
  const threePointSegment = api.webRouteDataFrom(threePointDocument).segments[0];
  assertDeepEqual(threePointSegment.geometry, expectedGeometry);
  assert.equal(Object.hasOwn(threePointSegment, 'localLegs'), false, 'more than two control points leave localLegs absent');
  assertDeepEqual(threePointSegment.draftLegModes, {
    'p1->p2': 'magnet',
    'p2->p3': 'magnet'
  });
});

test('method-8 deflate entries are read when DecompressionStream deflate-raw is available', async () => {
  const api = loadService();
  if (typeof DecompressionStream !== 'function') {
    await assert.rejects(
      api.documentFrom(toArrayBuffer(zipDocument(happyDocument(), {method: 8}))),
      /Unsupported compression/i
    );
    return;
  }
  const document = await api.documentFrom(toArrayBuffer(zipDocument(happyDocument(), {method: 8})));
  assert.equal(document.route.id, 'route-1');
  assert.equal(document.route.segments[1].visible, false);
});

test('rejects duplicate point ids, missing point references, and invalid leg counts', async () => {
  const api = loadService();

  const duplicatePoint = happyDocument();
  duplicatePoint.route.points[1].id = 'p1';
  await assertDocumentRejects(api, duplicatePoint, /duplicate point id/i);

  const missingPoint = happyDocument();
  missingPoint.route.points.splice(1, 1);
  await assertDocumentRejects(api, missingPoint, /missing point/i);

  const wrongLegCount = happyDocument();
  wrongLegCount.route.segments[0].legs.pop();
  await assertDocumentRejects(api, wrongLegCount, /leg count/i);

  const duplicateSegment = happyDocument();
  duplicateSegment.route.segments[1].id = duplicateSegment.route.segments[0].id;
  await assertDocumentRejects(api, duplicateSegment, /duplicate segment id/i);

  const duplicatePin = happyDocument();
  duplicatePin.route.pins.push({...duplicatePin.route.pins[0]});
  await assertDocumentRejects(api, duplicatePin, /duplicate pin id/i);
});

test('rejects wrong version, malformed structural values, and invalid coordinate ranges', async () => {
  const api = loadService();

  const wrongVersion = happyDocument();
  wrongVersion.version = 1;
  await assertDocumentRejects(api, wrongVersion, /version must be 2/i);

  const wrongFormat = happyDocument();
  wrongFormat.format = 'other-format';
  await assertDocumentRejects(api, wrongFormat, /format must be "trailmap-route"/i);

  const badCoordinate = happyDocument();
  badCoordinate.route.points[0].coordinates = [-181, 38.9];
  await assertDocumentRejects(api, badCoordinate, /coordinates/i);

  const badPartKind = happyDocument();
  badPartKind.route.segments[0].legs[0].parts[0].kind = 'aerial';
  await assertDocumentRejects(api, badPartKind, /kind/i);

  const badStatus = happyDocument();
  badStatus.route.segments[0].legs[0].status = 'pending';
  await assertDocumentRejects(api, badStatus, /status/i);
});

test('rejects duplicate ZIP entries, corrupt CRC32, and truncated archives', async () => {
  const api = loadService();
  const document = happyDocument();
  const json = Buffer.from(JSON.stringify(document), 'utf8');

  const duplicateEntries = zipEntries([
    {name: 'route.json', data: json},
    {name: 'route.json', data: json}
  ]);
  await assert.rejects(api.documentFrom(toArrayBuffer(duplicateEntries)), /duplicate entry/i);

  const corrupt = Buffer.from(zipDocument(document));
  const payloadOffset = 30 + Buffer.byteLength('route.json', 'utf8');
  corrupt[payloadOffset] ^= 0x01;
  await assert.rejects(api.documentFrom(toArrayBuffer(corrupt)), /CRC32 mismatch/i);

  const valid = zipDocument(document);
  const truncated = valid.subarray(0, valid.length - 7);
  await assert.rejects(api.documentFrom(toArrayBuffer(Buffer.from(truncated))), /Invalid TrailMap route bundle/i);
});
