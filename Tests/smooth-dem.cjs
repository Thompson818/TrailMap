const {test} = require('node:test');
const assert = require('node:assert/strict');
const dem = require('../web/terrain-lab/smooth-dem.js');

test('Terrarium channel encoding and decoding round trips within quantization', () => {
  assert.deepEqual(dem.encodeTerrariumElevation(0), [128, 0, 0]);
  assert.equal(dem.decodeTerrariumElevation(128, 0, 0), 0);
  for (const elevation of [-32768, -120.5, -1 / 256, 0, 1 / 256, 100.25, 2400.5, 32767.99609375]) {
    const encoded = dem.encodeTerrariumElevation(elevation);
    const decoded = dem.decodeTerrariumElevation(...encoded);
    const quantized = Math.round((elevation + 32768) * 256) / 256 - 32768;
    assert.ok(Math.abs(decoded - quantized) < 1e-7, `${elevation} decoded as ${decoded}`);
    assert.deepEqual(dem.encodeTerrariumElevation(decoded), encoded);
  }
});

test('Terrarium RGBA helpers preserve elevation values rather than interpolating channels', () => {
  const input = Float32Array.from([-10.5, 0, 12.75, 2400.5]);
  const rgba = dem.encodeTerrariumRGBA(input, 2, 2);
  assert.equal(rgba.length, 16);
  assert.equal(rgba[3], 255);
  const decoded = dem.decodeTerrariumRGBA(rgba, 2, 2);
  for (let i = 0; i < input.length; i++) assert.ok(Math.abs(decoded[i] - input[i]) < 1e-7);
});

test('smooth-dem URLs parse region and XYZ coordinates with optional png suffix', () => {
  assert.deepEqual(dem.parseSmoothDemUrl('smooth-dem://glacier/14/100/200'), {
    region: 'glacier', z: 14, x: 100, y: 200, png: false, inBounds: true
  });
  const png = dem.parseSmoothDemUrl('smooth-dem://tahoe/15/1200/1300.png?cache=1');
  assert.equal(png.region, 'tahoe');
  assert.equal(png.png, true);
  assert.equal(png.inBounds, true);
  assert.equal(dem.parseSmoothDemUrl('https://example.com/tahoe/15/1/1'), null);
  assert.equal(dem.parseSmoothDemUrl('smooth-dem://unknown/15/1/1'), null);
  assert.equal(dem.parseSmoothDemUrl('smooth-dem://tahoe/15/1'), null);
  assert.equal(dem.parseSmoothDemUrl('smooth-dem://tahoe/15/-1/1'), null);
  assert.equal(dem.parseSmoothDemUrl('smooth-dem://tahoe/2/4/0').inBounds, false);
});

test('overzoomed child tiles select the authoritative parent tile and local child cell', () => {
  assert.deepEqual(dem.parentTileForRequest(14, 201, 165, 13), {
    z: 13, x: 100, y: 82, dz: 1, scale: 2, childTileX: 1, childTileY: 1, tileSize: 256
  });
  assert.deepEqual(dem.parentTileForRequest(15, 403, 331, 13), {
    z: 13, x: 100, y: 82, dz: 2, scale: 4, childTileX: 3, childTileY: 3, tileSize: 256
  });
  assert.throws(() => dem.parentTileForRequest(13, 100, 82, 13), /overzoomed/);
});

test('child pixel centers map to continuous parent coordinates at the correct fractional phase', () => {
  assert.equal(dem.childPixelToParentContinuous(0, 0, 2), 0.25);
  assert.equal(dem.childPixelToParentContinuous(1, 0, 2), 0.75);
  assert.equal(dem.childPixelToParentContinuous(2, 0, 2), 1.25);
  assert.equal(dem.childPixelToParentContinuous(0, 1, 2), 128.25);
  assert.equal(dem.childPixelToParentContinuous(0, 0, 4), 0.125);
  assert.equal(dem.childPixelToParentContinuous(1, 0, 4), 0.375);
  assert.equal(dem.childPixelToParentSample(0, 0, 2), -0.25);
  assert.equal(dem.childPixelToParentSample(1, 0, 2), 0.25);
});

test('Catmull-Rom cubic convolution hits samples exactly and reproduces linear ramps', () => {
  assert.equal(dem.cubicWeight(0), 1);
  assert.equal(dem.cubicConvolution4([10, 20, 30, 40], 0), 20);
  assert.ok(Math.abs(dem.cubicConvolution4([0, 1, 2, 3], 0.25) - 1.25) < 1e-12);
  assert.ok(Math.abs(dem.cubicConvolution4([0, 1, 2, 3], 0.5) - 1.5) < 1e-12);
  assert.ok(Math.abs(dem.cubicConvolution4([-3, 5, 9, 17], 0) - 5) < 1e-12);
});

test('bicubic interpolation reproduces a planar elevation field at fractional coordinates', () => {
  const width = 4, height = 4;
  const grid = new Float32Array(width * height);
  for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) grid[y * width + x] = x + 10 * y;
  assert.equal(dem.bicubicSample(grid, width, height, 2, 3), 32);
  // Use an interior fractional position so the 4x4 kernel does not depend on
  // intentionally non-linear edge replication outside this tiny test fixture.
  assert.ok(Math.abs(dem.bicubicSample(grid, width, height, 1.5, 1.5) - 16.5) < 1e-6);
});

test('missing neighborhood tiles replicate the nearest available tile edge', () => {
  const size = 256;
  const center = new Float32Array(size * size);
  for (let y = 0; y < size; y++) for (let x = 0; x < size; x++) center[y * size + x] = 1000 + x + y / 1000;
  const cells = Array.from({length: 9}, () => null);
  cells[4] = {data: center, width: size, height: size};
  const sampler = dem.createNeighborhoodSampler(cells, size);
  assert.equal(sampler.hasAnyData, true);
  assert.equal(sampler.loadedCount, 1);
  const leftEdgeValue = center[44 * size];
  assert.equal(sampler.valueAt(256, 300), leftEdgeValue);
  assert.equal(sampler.valueAt(255, 300), leftEdgeValue, 'missing west tile clamps to center west edge');
  assert.equal(sampler.valueAt(0, 300), leftEdgeValue, 'replication is stable across the missing tile');
  const topEdgeValue = center[44];
  assert.equal(sampler.valueAt(300, 256), topEdgeValue);
  assert.equal(sampler.valueAt(300, 255), topEdgeValue, 'missing north tile clamps to center north edge');

  const empty = dem.createNeighborhoodSampler(Array.from({length: 9}, () => null), size);
  assert.equal(empty.hasAnyData, false);
  assert.equal(empty.valueAt(300, 300), 0);
});

test('resampling at scale one reads exact center-tile elevation samples', () => {
  const size = 256;
  const center = new Float32Array(size * size);
  for (let y = 0; y < size; y++) for (let x = 0; x < size; x++) center[y * size + x] = 2000 + x * 0.5 + y;
  const cells = Array.from({length: 9}, () => null);
  cells[4] = {data: center, width: size, height: size};
  const sampler = dem.createNeighborhoodSampler(cells, size);
  const parent = {scale: 1, childTileX: 0, childTileY: 0, tileSize: size};
  const output = dem.resampleParentNeighborhood(sampler, parent, {tileSize: size});
  assert.equal(output.length, size * size);
  assert.ok(Math.abs(output[44 * size + 17] - center[44 * size + 17]) < 1e-5);
  assert.ok(Math.abs(output[0] - center[0]) < 1e-5);
});

test('z+1 resampling follows a continuous plane across stitched parent tile seams', () => {
  const size = 256;
  const cells = [];
  for (let dy = -1; dy <= 1; dy++) {
    for (let dx = -1; dx <= 1; dx++) {
      const data = new Float32Array(size * size);
      const originX = (dx + 1) * size, originY = (dy + 1) * size;
      for (let y = 0; y < size; y++) {
        for (let x = 0; x < size; x++) data[y * size + x] = originX + x + (originY + y) * 0.1;
      }
      cells.push({data, width: size, height: size});
    }
  }
  const sampler = dem.createNeighborhoodSampler(cells, size);
  for (const childTileX of [0, 1]) {
    const output = dem.resampleParentNeighborhood(sampler, {
      scale: 2, childTileX, childTileY: 1, tileSize: size
    }, {tileSize: size});
    for (const [px, py] of [[0, 0], [1, 0], [17, 44], [255, 255]]) {
      const sx = dem.childPixelToParentSample(px, childTileX, 2, size) + size;
      const sy = dem.childPixelToParentSample(py, 1, 2, size) + size;
      assert.ok(Math.abs(output[py * size + px] - (sx + sy * 0.1)) < 1e-4,
        `child cell ${childTileX} pixel ${px},${py}`);
    }
  }
});

test('bounded LRU cache evicts the least recently used entry', () => {
  const cache = dem.createLruCache(2);
  cache.set('a', 1);
  cache.set('b', 2);
  assert.equal(cache.get('a'), 1);
  cache.set('c', 3);
  assert.equal(cache.has('b'), false);
  assert.equal(cache.get('a'), 1);
  assert.equal(cache.get('c'), 3);
});

test('shared overzoom work aborts only after every consumer aborts', async () => {
  const parentSignals = [];
  const archive = {
    getZxy(z, x, y, signal) {
      parentSignals.push(signal);
      return new Promise(() => {});
    }
  };
  const runtime = dem.createRuntime({
    archives: {tahoe: archive},
    decodePng: async () => null,
    encodePng: async () => new Uint8Array()
  });
  const params = {url: 'smooth-dem://tahoe/14/201/165'};
  const first = new AbortController(), second = new AbortController();
  const firstOutcome = runtime.tile(params, first).then(
    () => 'unexpectedly resolved',
    error => error.name
  );
  const secondOutcome = runtime.tile(params, second).then(
    () => 'unexpectedly resolved',
    error => error.name
  );
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(parentSignals.length, 9);
  first.abort();
  assert.equal(await firstOutcome, 'AbortError');
  assert.ok(parentSignals.every(signal => !signal.aborted), 'second consumer keeps shared fetches alive');
  second.abort();
  assert.equal(await secondOutcome, 'AbortError');
  await new Promise(resolve => setImmediate(resolve));
  assert.ok(parentSignals.every(signal => signal.aborted), 'last abort stops shared fetches');
});

test('runtime passes through source-zoom bytes and returns null when no neighborhood exists', async () => {
  const bytes = new Uint8Array([1, 2, 3, 4]);
  const requests = [];
  const archive = {
    async getZxy(z, x, y) {
      requests.push([z, x, y]);
      return z === 13 ? {data: bytes, cacheControl: 'test-cache'} : undefined;
    }
  };
  const runtime = dem.createRuntime({
    archives: {tahoe: archive},
    decodePng: async () => null,
    encodePng: async () => new Uint8Array()
  });
  const pass = await runtime.tile({url: 'smooth-dem://tahoe/13/0/0'}, new AbortController());
  assert.equal(pass.data, bytes);
  assert.equal(pass.cacheControl, 'test-cache');
  const missing = await runtime.tile({url: 'smooth-dem://tahoe/14/0/0'}, new AbortController());
  assert.equal(missing.data, null);
  assert.ok(requests.some(([z]) => z === 13));
});
