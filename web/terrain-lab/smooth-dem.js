/*
 * TrailMap Terrain Lab smooth-DEM prototype.
 *
 * This module synthesizes visually smoother overzoomed Terrarium raster-dem
 * tiles by bicubically interpolating decoded elevation values from the offline
 * PMTiles terrain archives. The output is interpolated visual relief only: it
 * is not new terrain truth, must not be treated as authoritative elevation
 * data, and is not connected to route geometry, elevation profiles, or the 3D
 * terrain mesh. Encoded RGB channels are never interpolated directly; every
 * sample is decoded to meters before interpolation and encoded only after the
 * continuous elevation sample has been computed.
 */
const TrailSmoothDem = (() => {
  'use strict';

  const TILE_SIZE = 256;
  const MAX_EXTRA_ZOOM = 2;
  const REGION_CONFIG = Object.freeze({
    glacier: Object.freeze({
      archivePath: '/pack/glacier-terrain.pmtiles',
      maxZoom: 12
    }),
    tahoe: Object.freeze({
      archivePath: '/pack/terrain.pmtiles',
      maxZoom: 13
    })
  });

  const clamp = (value, min, max) => Math.min(max, Math.max(min, value));

  function createLruCache(limit = 64) {
    const entries = new Map();
    return {
      get size() { return entries.size; },
      get(key) {
        if (!entries.has(key)) return undefined;
        const value = entries.get(key);
        entries.delete(key);
        entries.set(key, value);
        return value;
      },
      set(key, value) {
        if (entries.has(key)) entries.delete(key);
        entries.set(key, value);
        while (entries.size > limit) entries.delete(entries.keys().next().value);
        return value;
      },
      has(key) { return entries.has(key); },
      delete(key) { return entries.delete(key); },
      clear() { entries.clear(); }
    };
  }

  function parseSmoothDemUrl(url) {
    const match = String(url || '').match(/^smooth-dem:\/\/(glacier|tahoe)\/(\d+)\/(\d+)\/(\d+)(\.png)?(?:[?#].*)?$/);
    if (!match) return null;
    const z = Number(match[2]), x = Number(match[3]), y = Number(match[4]);
    if (!Number.isSafeInteger(z) || !Number.isSafeInteger(x) || !Number.isSafeInteger(y) || z < 0 || z > 30) return null;
    return {
      region: match[1], z, x, y,
      png: Boolean(match[5]),
      inBounds: x < 2 ** z && y < 2 ** z
    };
  }

  function parentTileForRequest(z, x, y, sourceMaxZoom, tileSize = TILE_SIZE) {
    const dz = z - sourceMaxZoom;
    if (!Number.isInteger(dz) || dz < 1) {
      throw new Error('parentTileForRequest expects an overzoomed child tile');
    }
    const scale = 2 ** dz;
    const parentX = Math.floor(x / scale), parentY = Math.floor(y / scale);
    return {
      z: sourceMaxZoom,
      x: parentX,
      y: parentY,
      dz,
      scale,
      childTileX: x - parentX * scale,
      childTileY: y - parentY * scale,
      tileSize
    };
  }

  /*
   * XYZ raster pixels are sampled at their centers. A child pixel center in
   * continuous parent-tile extent coordinates is:
   *
   *   (childTileOffset * tileSize + childPixel + 0.5) / 2^dz
   *
   * Thus the first z+1 pixel in the first child half lands at parent x=0.25,
   * not x=0; the next lands at 0.75. This quarter-sample phase is essential to
   * avoid a half-pixel directional shift in the generated relief.
   */
  function childPixelToParentContinuous(childPixel, childTileOffset, scale, tileSize = TILE_SIZE) {
    return (childTileOffset * tileSize + childPixel + 0.5) / scale;
  }

  /* Convert pixel-extent coordinates to center-relative sample coordinates. */
  function childPixelToParentSample(childPixel, childTileOffset, scale, tileSize = TILE_SIZE) {
    return childPixelToParentContinuous(childPixel, childTileOffset, scale, tileSize) - 0.5;
  }

  function decodeTerrariumElevation(r, g, b) {
    return r * 256 + g + b / 256 - 32768;
  }

  function encodeTerrariumElevation(elevation) {
    if (!Number.isFinite(elevation)) elevation = 0;
    /* Multiply the Terrarium meter scale by 256 so the three channels form a
       single unsigned 24-bit integer: q = R*65536 + G*256 + B. */
    const q = clamp(Math.round((elevation + 32768) * 256), 0, 0xffffff);
    return [(q >> 16) & 255, (q >> 8) & 255, q & 255];
  }

  function decodeTerrariumRGBA(rgba, width = TILE_SIZE, height = TILE_SIZE) {
    const count = width * height;
    if (!rgba || rgba.length < count * 4) throw new Error('Terrarium RGBA input has the wrong size');
    const elevations = new Float32Array(count);
    for (let i = 0, j = 0; i < count; i++, j += 4) {
      elevations[i] = decodeTerrariumElevation(rgba[j], rgba[j + 1], rgba[j + 2]);
    }
    return elevations;
  }

  function encodeTerrariumRGBA(elevations, width = TILE_SIZE, height = TILE_SIZE) {
    const count = width * height;
    if (!elevations || elevations.length < count) throw new Error('Terrarium elevation input has the wrong size');
    const rgba = new Uint8ClampedArray(count * 4);
    for (let i = 0, j = 0; i < count; i++, j += 4) {
      const [r, g, b] = encodeTerrariumElevation(elevations[i]);
      rgba[j] = r;
      rgba[j + 1] = g;
      rgba[j + 2] = b;
      rgba[j + 3] = 255;
    }
    return rgba;
  }

  /*
   * Cubic convolution kernel with a=-0.5 (the Catmull-Rom spline). It exactly
   * reproduces sample values at integer coordinates and exactly reproduces
   * linear slopes between samples. Sharp terrain steps can ring slightly;
   * bicubicSample below clamps the final value into the range of its sixteen
   * source samples by default, which avoids visible overshoot halos while
   * preserving the smooth kernel in ordinary terrain.
   */
  function cubicWeight(distance) {
    const x = Math.abs(distance);
    if (x < 1) return 1.5 * x * x * x - 2.5 * x * x + 1;
    if (x < 2) return -0.5 * x * x * x + 2.5 * x * x - 4 * x + 2;
    return 0;
  }

  function cubicConvolution4(values, fraction) {
    return values[0] * cubicWeight(fraction + 1)
      + values[1] * cubicWeight(fraction)
      + values[2] * cubicWeight(1 - fraction)
      + values[3] * cubicWeight(2 - fraction);
  }

  /*
   * Sample a regular grid whose pixel centers are at integer x/y coordinates.
   * Out-of-range kernel taps replicate the nearest edge sample. valueAt may be
   * a function (used by the sparse stitched neighborhood sampler) or omitted
   * in favor of a row-major grid array.
   */
  function bicubicSample(gridOrValueAt, width, height, x, y, options = {}) {
    const valueAt = typeof gridOrValueAt === 'function'
      ? gridOrValueAt
      : (px, py) => gridOrValueAt[py * width + px];
    const clampOvershoot = options.clampOvershoot !== false;
    const ix = Math.floor(x), iy = Math.floor(y);
    const fx = x - ix, fy = y - iy;
    const wx0 = cubicWeight(fx + 1), wx1 = cubicWeight(fx);
    const wx2 = cubicWeight(1 - fx), wx3 = cubicWeight(2 - fx);
    const wy0 = cubicWeight(fy + 1), wy1 = cubicWeight(fy);
    const wy2 = cubicWeight(1 - fy), wy3 = cubicWeight(2 - fy);
    const rows = [0, 0, 0, 0];
    let minimum = Infinity, maximum = -Infinity;
    for (let row = -1; row <= 2; row++) {
      const py = clamp(iy + row, 0, height - 1);
      const v0 = valueAt(clamp(ix - 1, 0, width - 1), py);
      const v1 = valueAt(clamp(ix, 0, width - 1), py);
      const v2 = valueAt(clamp(ix + 1, 0, width - 1), py);
      const v3 = valueAt(clamp(ix + 2, 0, width - 1), py);
      minimum = Math.min(minimum, v0, v1, v2, v3);
      maximum = Math.max(maximum, v0, v1, v2, v3);
      rows[row + 1] = v0 * wx0 + v1 * wx1 + v2 * wx2 + v3 * wx3;
    }
    const value = rows[0] * wy0 + rows[1] * wy1 + rows[2] * wy2 + rows[3] * wy3;
    return clampOvershoot ? clamp(value, minimum, maximum) : value;
  }

  /*
   * Create a sparse 3x3 tile-neighborhood sampler. Cells are row-major in the
   * order (dx=-1,0,1) x (dy=-1,0,1), with the authoritative parent tile at
   * index 4. Present tiles contribute exact decoded elevations. Missing tiles
   * replicate the nearest available tile edge; this deliberately simple clamp
   * prevents hard black seams at archive boundaries, while remaining clearly
   * interpolated visual relief rather than measured terrain.
   */
  function createNeighborhoodSampler(cells, tileSize = TILE_SIZE) {
    if (!Array.isArray(cells) || cells.length !== 9) throw new Error('A 3x3 neighborhood requires exactly nine cells');
    const normalized = cells.map(cell => {
      if (!cell) return null;
      const data = cell.data || cell;
      const width = cell.width || tileSize;
      const height = cell.height || tileSize;
      if (width !== tileSize || height !== tileSize || !data || data.length < width * height) {
        throw new Error('Neighborhood DEM tile has the wrong dimensions');
      }
      return {data, width, height};
    });
    const loaded = [];
    normalized.forEach((cell, index) => { if (cell) loaded.push(index); });

    function fallbackIndex(tx, ty) {
      let best = null, bestScore = Infinity;
      for (const index of loaded) {
        const cx = index % 3, cy = Math.floor(index / 3);
        const dx = Math.abs(cx - tx), dy = Math.abs(cy - ty);
        /* Manhattan distance with a tiny diagonal penalty: straight edge
           replication is preferable to corner replication when both exist. */
        const score = dx + dy + (dx && dy ? 0.2 : 0);
        if (score < bestScore) {
          bestScore = score;
          best = index;
        }
      }
      return best;
    }

    function valueAt(x, y) {
      if (!loaded.length) return 0;
      const mosaicWidth = tileSize * 3, mosaicHeight = tileSize * 3;
      const xi = clamp(Math.floor(x), 0, mosaicWidth - 1);
      const yi = clamp(Math.floor(y), 0, mosaicHeight - 1);
      const tx = Math.floor(xi / tileSize), ty = Math.floor(yi / tileSize);
      const lx = xi - tx * tileSize, ly = yi - ty * tileSize;
      let index = ty * 3 + tx;
      let cell = normalized[index];
      let sx = lx, sy = ly;
      if (!cell) {
        index = fallbackIndex(tx, ty);
        if (index == null) return 0;
        const fx = index % 3, fy = Math.floor(index / 3);
        sx = fx === tx ? lx : (fx > tx ? 0 : tileSize - 1);
        sy = fy === ty ? ly : (fy > ty ? 0 : tileSize - 1);
        cell = normalized[index];
      }
      return cell.data[sy * tileSize + sx];
    }

    return {
      valueAt,
      width: tileSize * 3,
      height: tileSize * 3,
      hasAnyData: loaded.length > 0,
      loadedCount: loaded.length
    };
  }

  /* Resample one child tile from the center tile of a stitched 3x3 sampler. */
  function resampleParentNeighborhood(sampler, parent, options = {}) {
    const tileSize = options.tileSize || parent.tileSize || TILE_SIZE;
    const output = new Float32Array(tileSize * tileSize);
    for (let py = 0; py < tileSize; py++) {
      const sy = childPixelToParentSample(py, parent.childTileY, parent.scale, tileSize) + tileSize;
      for (let px = 0; px < tileSize; px++) {
        const sx = childPixelToParentSample(px, parent.childTileX, parent.scale, tileSize) + tileSize;
        output[py * tileSize + px] = bicubicSample(
          sampler.valueAt,
          sampler.width,
          sampler.height,
          sx,
          sy,
          {clampOvershoot: options.clampOvershoot !== false}
        );
      }
    }
    return output;
  }

  function asUint8Array(data) {
    if (data == null) return null;
    if (data instanceof Uint8Array) return data;
    if (data instanceof ArrayBuffer) return new Uint8Array(data);
    if (ArrayBuffer.isView(data)) return new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
    return new Uint8Array(data);
  }

  function abortError() {
    const error = new Error('The operation was aborted');
    error.name = 'AbortError';
    return error;
  }

  function throwIfAborted(signal) {
    if (!signal || !signal.aborted) return;
    if (typeof signal.throwIfAborted === 'function') signal.throwIfAborted();
    throw abortError();
  }

  function isAbortError(error) {
    return error && error.name === 'AbortError';
  }

  /*
   * Cached tiles commonly have overlapping consumers. A request-specific
   * AbortSignal must not cancel work that another consumer still needs, so a
   * small reference-counted pool aborts shared work only after every consumer
   * has either finished or aborted.
   */
  function createAbortPool() {
    if (typeof AbortController !== 'function') {
      return {signal: null, acquire: () => () => {}};
    }
    const controller = new AbortController();
    let references = 0;
    return {
      signal: controller.signal,
      acquire(signal) {
        if (controller.signal.aborted) return () => {};
        references++;
        let released = false;
        const release = () => {
          if (released) return;
          released = true;
          references--;
          if (signal) signal.removeEventListener('abort', release);
          if (references === 0) controller.abort();
        };
        if (signal) {
          if (signal.aborted) release();
          else signal.addEventListener('abort', release, {once: true});
        }
        return release;
      }
    };
  }

  function releaseWhenSettled(promise, release) {
    /* The second callback intentionally handles rejection: releasing a consumer
       reference must never create an unhandled rejection of its own. */
    promise.then(release, release);
  }

  /* Await shared work without letting one caller's abort cancel that work for
     other consumers. The caller still receives a prompt AbortError. */
  function waitWithAbort(promise, signal) {
    if (!signal) return promise;
    return new Promise((resolve, reject) => {
      const cleanup = () => signal.removeEventListener('abort', onAbort);
      const onAbort = () => {
        cleanup();
        reject(signal.reason || abortError());
      };
      signal.addEventListener('abort', onAbort, {once: true});
      promise.then(
        value => { cleanup(); resolve(value); },
        error => { cleanup(); reject(error); }
      );
    });
  }

  function makeCanvas(width, height, forEncoding = false) {
    const offscreenCanEncode = !forEncoding
      || (typeof OffscreenCanvas === 'function' && typeof OffscreenCanvas.prototype?.convertToBlob === 'function');
    if (typeof OffscreenCanvas === 'function' && offscreenCanEncode) return new OffscreenCanvas(width, height);
    if (typeof document !== 'undefined' && document.createElement) {
      const canvas = document.createElement('canvas');
      canvas.width = width;
      canvas.height = height;
      return canvas;
    }
    if (typeof OffscreenCanvas === 'function') return new OffscreenCanvas(width, height);
    throw new Error('No canvas implementation is available');
  }

  function imageElementFromBlob(blob) {
    return new Promise((resolve, reject) => {
      const url = URL.createObjectURL(blob);
      const image = new Image();
      image.onload = () => {
        URL.revokeObjectURL(url);
        resolve(image);
      };
      image.onerror = () => {
        URL.revokeObjectURL(url);
        reject(new Error('Could not decode PNG tile'));
      };
      image.src = url;
    });
  }

  async function decodePngToImageSource(bytes) {
    const blob = new Blob([bytes], {type: 'image/png'});
    if (typeof createImageBitmap === 'function') return createImageBitmap(blob);
    if (typeof Image === 'function' && typeof URL !== 'undefined') return imageElementFromBlob(blob);
    throw new Error('No browser PNG decoder is available');
  }

  async function decodeTerrariumPng(bytes, signal) {
    throwIfAborted(signal);
    const image = await decodePngToImageSource(asUint8Array(bytes));
    throwIfAborted(signal);
    const width = image.width || image.naturalWidth;
    const height = image.height || image.naturalHeight;
    if (width !== TILE_SIZE || height !== TILE_SIZE) {
      if (typeof image.close === 'function') image.close();
      throw new Error(`Expected a ${TILE_SIZE}x${TILE_SIZE} Terrarium tile, got ${width}x${height}`);
    }
    const canvas = makeCanvas(width, height);
    const context = canvas.getContext('2d', {willReadFrequently: true});
    if (!context) throw new Error('Could not create a 2D canvas context');
    context.drawImage(image, 0, 0);
    if (typeof image.close === 'function') image.close();
    const pixels = context.getImageData(0, 0, width, height).data;
    throwIfAborted(signal);
    return decodeTerrariumRGBA(pixels, width, height);
  }

  async function blobToUint8Array(blob) {
    if (blob.arrayBuffer) return new Uint8Array(await blob.arrayBuffer());
    if (typeof Response === 'function') return new Uint8Array(await new Response(blob).arrayBuffer());
    return new Promise((resolve, reject) => {
      const reader = new FileReader();
      reader.onload = () => resolve(new Uint8Array(reader.result));
      reader.onerror = () => reject(reader.error || new Error('Could not read PNG blob'));
      reader.readAsArrayBuffer(blob);
    });
  }

  async function encodeTerrariumPng(elevations, width = TILE_SIZE, height = TILE_SIZE, signal) {
    throwIfAborted(signal);
    const canvas = makeCanvas(width, height, true);
    const context = canvas.getContext('2d');
    if (!context) throw new Error('Could not create a 2D canvas context');
    const rgba = encodeTerrariumRGBA(elevations, width, height);
    let imageData;
    if (typeof ImageData === 'function') {
      imageData = new ImageData(rgba, width, height);
    } else {
      imageData = context.createImageData(width, height);
      imageData.data.set(rgba);
    }
    context.putImageData(imageData, 0, 0);
    throwIfAborted(signal);
    const blob = await new Promise((resolve, reject) => {
      if (typeof canvas.convertToBlob === 'function') {
        canvas.convertToBlob({type: 'image/png'}).then(resolve, reject);
      } else if (typeof canvas.toBlob === 'function') {
        canvas.toBlob(result => result ? resolve(result) : reject(new Error('Could not encode PNG tile')), 'image/png');
      } else {
        reject(new Error('No browser PNG encoder is available'));
      }
    });
    throwIfAborted(signal);
    return blobToUint8Array(blob);
  }

  function mergedRegionConfig(overrides) {
    const merged = {};
    for (const [region, config] of Object.entries(REGION_CONFIG)) merged[region] = {...config};
    if (overrides) {
      for (const [region, config] of Object.entries(overrides)) {
        merged[region] = {...(merged[region] || {}), ...config};
      }
    }
    return merged;
  }

  function createRuntime(options = {}) {
    const regions = mergedRegionConfig(options.regions);
    const origin = options.origin || (typeof location !== 'undefined' ? location.origin : 'http://localhost');
    const pmtilesGlobal = options.pmtiles || (typeof globalThis !== 'undefined' ? globalThis.pmtiles : null);
    const PMTilesClass = options.PMTiles || pmtilesGlobal?.PMTiles;
    const injectedArchives = options.archives || {};
    const decodePng = options.decodePng || decodeTerrariumPng;
    const encodePng = options.encodePng || encodeTerrariumPng;
    const decodedParentTiles = createLruCache(options.decodedCacheSize || 96);
    const outputTiles = createLruCache(options.outputCacheSize || 64);
    const archives = new Map();

    function archiveUrl(region) {
      const config = regions[region];
      if (!config) throw new Error(`Unknown smooth-dem region: ${region}`);
      if (config.url) return config.url;
      return new URL(config.archivePath, origin).href;
    }

    function archiveFor(region) {
      if (injectedArchives[region]) return injectedArchives[region];
      if (!archives.has(region)) {
        if (!PMTilesClass) throw new Error('The pmtiles browser global is not available');
        archives.set(region, new PMTilesClass(archiveUrl(region)));
      }
      return archives.get(region);
    }

    async function getDecodedParent(region, coordinate, signal) {
      const key = `${region}/${coordinate.z}/${coordinate.x}/${coordinate.y}`;
      let entry = decodedParentTiles.get(key);
      if (!entry) {
        const abortPool = createAbortPool();
        const promise = (async () => {
          const result = await archiveFor(region).getZxy(coordinate.z, coordinate.x, coordinate.y, abortPool.signal);
          if (!result) return null;
          const bytes = asUint8Array(result.data);
          if (!bytes) return null;
          return decodePng(bytes, abortPool.signal);
        })();
        entry = {promise, abortPool};
        decodedParentTiles.set(key, entry);
        promise.catch(() => {
          if (decodedParentTiles.get(key) === entry) decodedParentTiles.delete(key);
        });
      }
      const release = entry.abortPool.acquire(signal);
      releaseWhenSettled(entry.promise, release);
      return entry.promise;
    }

    function neighborhoodCoordinates(parent) {
      const coordinates = [];
      const limit = 2 ** parent.z;
      for (let dy = -1; dy <= 1; dy++) {
        for (let dx = -1; dx <= 1; dx++) {
          const x = parent.x + dx, y = parent.y + dy;
          coordinates.push(x >= 0 && y >= 0 && x < limit && y < limit ? {z: parent.z, x, y} : null);
        }
      }
      return coordinates;
    }

    async function loadNeighborhood(region, parent, signal) {
      const coordinates = neighborhoodCoordinates(parent);
      return Promise.all(coordinates.map(async coordinate => {
        if (!coordinate) return null;
        try {
          const elevations = await getDecodedParent(region, coordinate, signal);
          return elevations ? {data: elevations, width: TILE_SIZE, height: TILE_SIZE} : null;
        } catch (error) {
          if (isAbortError(error)) throw error;
          /* A corrupt or temporarily unavailable neighbor should not black out
             the whole visual tile. Treat it as missing and use edge replication. */
          return null;
        }
      }));
    }

    async function synthesizeTile(region, z, x, y, signal) {
      const config = regions[region];
      const parent = parentTileForRequest(z, x, y, config.maxZoom, TILE_SIZE);
      const cells = await loadNeighborhood(region, parent, signal);
      throwIfAborted(signal);
      /* Missing archives tiles are normal near the irregular regional coverage
         boundary. Only a wholly empty 3x3 neighborhood is treated as absent;
         otherwise the sampler's edge replication produces a soft visual edge
         rather than a hard hole. This is intentional for the prototype, and it
         is still interpolation/replication rather than recovered terrain truth. */
      if (!cells.some(Boolean)) return null;
      const sampler = createNeighborhoodSampler(cells, TILE_SIZE);
      const elevations = resampleParentNeighborhood(sampler, parent, {tileSize: TILE_SIZE, clampOvershoot: true});
      throwIfAborted(signal);
      return asUint8Array(await encodePng(elevations, TILE_SIZE, TILE_SIZE, signal));
    }

    function synthesizeTileCached(region, z, x, y, signal) {
      const key = `${region}/${z}/${x}/${y}`;
      let entry = outputTiles.get(key);
      if (!entry) {
        const abortPool = createAbortPool();
        const promise = synthesizeTile(region, z, x, y, abortPool.signal);
        entry = {promise, abortPool};
        outputTiles.set(key, entry);
        promise.catch(() => {
          if (outputTiles.get(key) === entry) outputTiles.delete(key);
        });
      }
      const release = entry.abortPool.acquire(signal);
      releaseWhenSettled(entry.promise, release);
      return entry.promise;
    }

    async function passThrough(region, z, x, y, signal) {
      const result = await archiveFor(region).getZxy(z, x, y, signal);
      throwIfAborted(signal);
      if (!result) return {data: null};
      const response = {data: asUint8Array(result.data)};
      if (result.cacheControl) response.cacheControl = result.cacheControl;
      if (result.expires) response.expires = result.expires;
      return response;
    }

    async function tile(params = {}, abortController) {
      const signal = abortController?.signal || (abortController && typeof abortController.aborted === 'boolean' ? abortController : null);
      throwIfAborted(signal);
      const parsed = parseSmoothDemUrl(params.url);
      if (!parsed || !parsed.inBounds || !regions[parsed.region]) return {data: null};
      const config = regions[parsed.region];
      if (parsed.z <= config.maxZoom) return waitWithAbort(passThrough(parsed.region, parsed.z, parsed.x, parsed.y, signal), signal);
      if (parsed.z > config.maxZoom + MAX_EXTRA_ZOOM) return {data: null};
      const data = await waitWithAbort(synthesizeTileCached(parsed.region, parsed.z, parsed.x, parsed.y, signal), signal);
      throwIfAborted(signal);
      return {data: data || null};
    }

    return {
      tile,
      archiveFor,
      archiveUrl,
      regions,
      caches: {decodedParentTiles, outputTiles}
    };
  }

  let sharedRuntime = null;
  function getSharedRuntime() {
    if (!sharedRuntime) sharedRuntime = createRuntime();
    return sharedRuntime;
  }

  async function protocolTile(params, abortController) {
    return getSharedRuntime().tile(params, abortController);
  }

  function autoRegister(maplibre) {
    const target = maplibre || (typeof globalThis !== 'undefined' ? globalThis.maplibregl : null);
    if (!target || typeof target.addProtocol !== 'function') return false;
    target.addProtocol('smooth-dem', protocolTile);
    return true;
  }

  const api = {
    TILE_SIZE,
    MAX_EXTRA_ZOOM,
    REGION_CONFIG,
    createLruCache,
    parseSmoothDemUrl,
    parentTileForRequest,
    childPixelToParentContinuous,
    childPixelToParentSample,
    decodeTerrariumElevation,
    encodeTerrariumElevation,
    decodeTerrariumPixel: decodeTerrariumElevation,
    encodeTerrariumPixel: encodeTerrariumElevation,
    decodeTerrariumRGBA,
    encodeTerrariumRGBA,
    cubicWeight,
    cubicConvolution4,
    bicubicSample,
    createNeighborhoodSampler,
    resampleParentNeighborhood,
    decodeTerrariumPng,
    encodeTerrariumPng,
    createRuntime,
    getSharedRuntime,
    protocolTile,
    tile: protocolTile,
    autoRegister,
    registered: false
  };

  if (typeof window !== 'undefined') {
    window.TrailSmoothDem = api;
    if (window.maplibregl?.addProtocol && window.pmtiles?.PMTiles) {
      try {
        api.registered = autoRegister(window.maplibregl);
      } catch (error) {
        api.registrationError = error;
        if (window.console?.warn) console.warn('TrailSmoothDem protocol registration failed', error);
      }
    }
  }

  return api;
})();
if (typeof module !== 'undefined') module.exports = TrailSmoothDem;
