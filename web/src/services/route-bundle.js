/*
 * TrailMap route-bundle reader.
 *
 * Classic browser script: exposes window.TrailMapRouteBundle rather than an
 * ES-module export. The reader understands the minimal ZIP container written
 * by the iPhone app: whitelisted route.json and route.gpx entries, stored
 * (method 0) or raw-deflate compressed (method 8) when DecompressionStream
 * supports 'deflate-raw'.
 *
 * API:
 *   read(arrayBuffer) -> Promise<{ 'route.json': Uint8Array, 'route.gpx': Uint8Array }>
 *     Low-level archive reader. Both required entries are validated for ZIP
 *     structure, size bounds, uniqueness, compression support, and CRC32.
 *   documentFrom(arrayBuffer) -> Promise<TrailRouteV2Document>
 *     Reads the archive, checks the GPX envelope, parses route.json, and
 *     structurally validates the format="trailmap-route", version=2 document.
 *   webRouteDataFrom(document, fallbackColor) -> plain object
 *     Converts a validated v2 document to the schema-v1-shaped data consumed
 *     by normalizeRouteData in web/app.js.
 */
(function exposeTrailMapRouteBundle(root) {
  'use strict';

  const MAX_ARCHIVE_BYTES = 50 * 1024 * 1024;
  const MAX_UNCOMPRESSED_TOTAL_BYTES = 100 * 1024 * 1024;
  const MAX_ENTRY_BYTES = 100 * 1024 * 1024;
  const MAX_ENTRIES = 2;
  const MAX_SEGMENTS = 500;
  const MAX_POINTS = 100000;
  const MAX_PINS = 5000;
  const MAX_PROFILE_SAMPLES = 100000;
  const MAX_POINT_IDS_PER_SEGMENT = 100000;
  const MAX_PARTS_PER_LEG = 1000;
  const MAX_COORDINATES_PER_PART = 100000;
  const MAX_PROVENANCE_ITEMS = 100;
  const ZIP_EOCD_SIGNATURE = 0x06054b50;
  const ZIP_CENTRAL_SIGNATURE = 0x02014b50;
  const ZIP_LOCAL_SIGNATURE = 0x04034b50;
  const ALLOWED_ENTRIES = new Set(['route.json', 'route.gpx']);
  const ALLOWED_PART_KINDS = new Set(['network', 'connector', 'direct', 'legacyUnknown']);
  const ALLOWED_PROFILE_STATUSES = new Set(['ready', 'partial', 'unavailable', 'pending', 'legacy']);
  const COLOR_PATTERN = /^#[0-9A-Fa-f]{6}$/;
  const TIMESTAMP_PATTERN = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$/;

  const crcTable = new Uint32Array(256);
  for (let index = 0; index < 256; index += 1) {
    let value = index;
    for (let bit = 0; bit < 8; bit += 1) {
      value = (value >>> 1) ^ ((value & 1) ? 0xedb88320 : 0);
    }
    crcTable[index] = value >>> 0;
  }

  function crc32(bytes) {
    let crc = 0xffffffff;
    for (let index = 0; index < bytes.length; index += 1) {
      crc = (crcTable[(crc ^ bytes[index]) & 0xff] ^ (crc >>> 8)) >>> 0;
    }
    return (crc ^ 0xffffffff) >>> 0;
  }

  function archiveError(message) {
    return new Error(`Invalid TrailMap route bundle: ${message}`);
  }

  function jsonError(message) {
    return new Error(`Invalid TrailMap route JSON: ${message}`);
  }

  function unsupportedCompressionError(message) {
    return new Error(`Unsupported compression in TrailMap route bundle: ${message}`);
  }

  function failArchive(message) {
    throw archiveError(message);
  }

  function failJSON(message) {
    throw jsonError(message);
  }

  function bytesFrom(input) {
    if (input && ArrayBuffer.isView(input)) {
      return new Uint8Array(input.buffer, input.byteOffset, input.byteLength);
    }
    const tag = Object.prototype.toString.call(input);
    if (tag === '[object ArrayBuffer]' || tag === '[object SharedArrayBuffer]') {
      return new Uint8Array(input);
    }
    throw new TypeError('TrailMapRouteBundle.read expects an ArrayBuffer, SharedArrayBuffer, or ArrayBuffer view');
  }

  function asciiName(bytes, start, length) {
    try {
      return new TextDecoder('utf-8', {fatal: true}).decode(bytes.subarray(start, start + length));
    } catch (error) {
      return null;
    }
  }

  function uint16(view, offset) {
    return view.getUint16(offset, true);
  }

  function uint32(view, offset) {
    return view.getUint32(offset, true);
  }

  async function inflateRaw(compressed, expectedSize) {
    if (typeof DecompressionStream !== 'function' || typeof ReadableStream !== 'function') {
      throw unsupportedCompressionError('deflate entries require DecompressionStream(\'deflate-raw\')');
    }

    let stream;
    try {
      const input = new ReadableStream({
        start(controller) {
          controller.enqueue(compressed);
          controller.close();
        }
      });
      stream = input.pipeThrough(new DecompressionStream('deflate-raw'));
    } catch (error) {
      throw unsupportedCompressionError(`deflate-raw is unavailable or rejected by this browser (${error && error.message ? error.message : error})`);
    }

    const output = new Uint8Array(expectedSize);
    const reader = stream.getReader();
    let offset = 0;
    try {
      while (true) {
        const {done, value} = await reader.read();
        if (done) break;
        if (!value || value.byteLength === 0) continue;
        if (offset + value.byteLength > expectedSize || offset + value.byteLength > MAX_ENTRY_BYTES) {
          try { await reader.cancel(); } catch (cancelError) { /* cancellation is best-effort */ }
          throw archiveError('deflated entry expands beyond its declared size');
        }
        output.set(value, offset);
        offset += value.byteLength;
      }
    } catch (error) {
      if (error && /^Invalid TrailMap route bundle:/.test(error.message || '')) throw error;
      throw archiveError(`deflated entry is corrupt or truncated (${error && error.message ? error.message : error})`);
    }
    if (offset !== expectedSize) {
      throw archiveError(`deflated entry size mismatch (expected ${expectedSize} bytes, received ${offset})`);
    }
    return output;
  }

  /**
   * Read and validate the whitelisted entries in a .trailmaproute ZIP archive.
   * Returns a plain object whose keys are exactly "route.json" and "route.gpx"
   * and whose values are uncompressed Uint8Array payloads.
   */
  async function read(arrayBuffer) {
    const bytes = bytesFrom(arrayBuffer);
    if (bytes.length < 22) failArchive('archive is truncated or too small to contain an end-of-central-directory record');
    if (bytes.length > MAX_ARCHIVE_BYTES) failArchive(`archive is larger than ${MAX_ARCHIVE_BYTES} bytes`);

    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const earliestEOCD = Math.max(0, bytes.length - 22 - 65535);
    let eocdOffset = -1;
    for (let offset = bytes.length - 22; offset >= earliestEOCD; offset -= 1) {
      if (uint32(view, offset) === ZIP_EOCD_SIGNATURE) {
        eocdOffset = offset;
        break;
      }
    }
    if (eocdOffset < 0) failArchive('end-of-central-directory record was not found');

    const commentLength = uint16(view, eocdOffset + 20);
    if (eocdOffset + 22 + commentLength !== bytes.length) {
      failArchive('end-of-central-directory comment length or trailing data is malformed');
    }
    if (uint16(view, eocdOffset + 4) !== 0 || uint16(view, eocdOffset + 6) !== 0) {
      failArchive('multi-disk ZIP archives are not valid route bundles');
    }

    const entriesOnDisk = uint16(view, eocdOffset + 8);
    const entryCount = uint16(view, eocdOffset + 10);
    const centralSize = uint32(view, eocdOffset + 12);
    const centralOffset = uint32(view, eocdOffset + 16);
    if (entriesOnDisk !== entryCount) failArchive('central-directory entry counts differ across disks');
    if (entryCount === 0 || entryCount > MAX_ENTRIES) failArchive(`archive must contain only route.json and route.gpx (received ${entryCount} entries)`);
    if (centralSize === 0 || centralOffset + centralSize > eocdOffset) failArchive('central directory is truncated or outside the archive');
    if (centralSize === 0xffffffff || centralOffset === 0xffffffff) failArchive('ZIP64 archives are not supported');

    const entries = {};
    let offset = centralOffset;
    let declaredUncompressedTotal = 0;
    let actualUncompressedTotal = 0;

    for (let entryIndex = 0; entryIndex < entryCount; entryIndex += 1) {
      if (offset + 46 > bytes.length || uint32(view, offset) !== ZIP_CENTRAL_SIGNATURE) {
        failArchive('central-directory entry is malformed or truncated');
      }
      const method = uint16(view, offset + 10);
      const expectedCRC = uint32(view, offset + 16);
      const compressedSize = uint32(view, offset + 20);
      const uncompressedSize = uint32(view, offset + 24);
      const nameLength = uint16(view, offset + 28);
      const extraLength = uint16(view, offset + 30);
      const centralCommentLength = uint16(view, offset + 32);
      const localOffset = uint32(view, offset + 42);
      const nameStart = offset + 46;
      const nameEnd = nameStart + nameLength;

      if (compressedSize === 0xffffffff || uncompressedSize === 0xffffffff || localOffset === 0xffffffff) {
        failArchive('ZIP64 entry metadata is not supported');
      }
      if (nameEnd > bytes.length) failArchive('central-directory entry name is truncated');
      const name = asciiName(bytes, nameStart, nameLength);
      if (name === null) failArchive('entry name is not valid UTF-8');
      if (!ALLOWED_ENTRIES.has(name)) failArchive(`unexpected entry "${name}"; only route.json and route.gpx are allowed`);
      if (Object.prototype.hasOwnProperty.call(entries, name)) failArchive(`duplicate entry "${name}"`);
      if (uncompressedSize > MAX_ENTRY_BYTES) failArchive(`entry "${name}" declares more than ${MAX_ENTRY_BYTES} uncompressed bytes`);
      declaredUncompressedTotal += uncompressedSize;
      if (declaredUncompressedTotal > MAX_UNCOMPRESSED_TOTAL_BYTES) failArchive(`entries declare more than ${MAX_UNCOMPRESSED_TOTAL_BYTES} total uncompressed bytes`);
      if (localOffset + 30 > bytes.length || uint32(view, localOffset) !== ZIP_LOCAL_SIGNATURE) {
        failArchive(`local header for "${name}" is missing or malformed`);
      }
      if (uint16(view, localOffset + 8) !== method) failArchive(`compression method mismatch for "${name}"`);

      const localNameLength = uint16(view, localOffset + 26);
      const localExtraLength = uint16(view, localOffset + 28);
      const payloadStart = localOffset + 30 + localNameLength + localExtraLength;
      if (payloadStart + compressedSize > bytes.length) failArchive(`compressed data for "${name}" is truncated`);
      const compressed = bytes.subarray(payloadStart, payloadStart + compressedSize);

      let payload;
      if (method === 0) {
        if (compressedSize !== uncompressedSize) failArchive(`stored entry "${name}" has mismatched compressed and uncompressed sizes`);
        payload = compressed.slice();
      } else if (method === 8) {
        payload = await inflateRaw(compressed, uncompressedSize);
      } else {
        throw unsupportedCompressionError(`entry "${name}" uses ZIP compression method ${method}; only methods 0 and 8 are supported`);
      }

      if (payload.length !== uncompressedSize) failArchive(`entry "${name}" uncompressed size mismatch`);
      const actualCRC = crc32(payload);
      if (actualCRC !== expectedCRC) {
        failArchive(`CRC32 mismatch for "${name}" (expected ${expectedCRC.toString(16)}, calculated ${actualCRC.toString(16)})`);
      }
      actualUncompressedTotal += payload.length;
      if (actualUncompressedTotal > MAX_UNCOMPRESSED_TOTAL_BYTES) failArchive(`entries expand beyond ${MAX_UNCOMPRESSED_TOTAL_BYTES} total bytes`);
      entries[name] = payload;
      offset = nameEnd + extraLength + centralCommentLength;
    }

    if (offset !== centralOffset + centralSize) failArchive('central directory size does not match its entries');
    if (!entries['route.json'] || !entries['route.gpx']) failArchive('archive must contain both route.json and route.gpx');
    return entries;
  }

  function decodeUTF8(bytes, description) {
    try {
      return new TextDecoder('utf-8', {fatal: true}).decode(bytes);
    } catch (error) {
      throw jsonError(`${description} is not valid UTF-8`);
    }
  }

  function validateGPXEnvelope(bytes) {
    if (bytes.length > MAX_ENTRY_BYTES) throw archiveError(`route.gpx is larger than ${MAX_ENTRY_BYTES} bytes`);
    let text;
    try {
      text = new TextDecoder('utf-8', {fatal: true}).decode(bytes);
    } catch (error) {
      throw archiveError('route.gpx is not valid UTF-8');
    }
    const lower = text.toLowerCase();
    if (!text.includes('<gpx') || !text.includes('</gpx>')) throw archiveError('route.gpx does not contain a complete GPX envelope');
    if (lower.includes('<!doctype') || lower.includes('<!entity')) throw archiveError('route.gpx must not contain DOCTYPE or ENTITY declarations');
  }

  function isObject(value) {
    return value !== null && typeof value === 'object' && !Array.isArray(value);
  }

  function isFiniteNumber(value) {
    return typeof value === 'number' && Number.isFinite(value);
  }

  function validCoordinate(value) {
    return Array.isArray(value) && value.length === 2 &&
      isFiniteNumber(value[0]) && isFiniteNumber(value[1]) &&
      value[0] >= -180 && value[0] <= 180 &&
      value[1] >= -90 && value[1] <= 90;
  }

  function requireString(value, path, maxLength, options) {
    const allowEmpty = !!(options && options.allowEmpty);
    if (typeof value !== 'string' || (!allowEmpty && value.length === 0) || value.length > maxLength) {
      failJSON(`${path} must be a ${allowEmpty ? '' : 'non-empty '}string of at most ${maxLength} characters`);
    }
  }

  function optionalString(value, path, maxLength, options) {
    if (value === undefined || value === null) return;
    requireString(value, path, maxLength, options);
  }

  function validTimestamp(value) {
    return typeof value === 'string' && value.length <= 64 && TIMESTAMP_PATTERN.test(value) && Number.isFinite(Date.parse(value));
  }

  function validateCoordinateArray(coordinates, path, minimumCount) {
    if (!Array.isArray(coordinates) || coordinates.length < minimumCount || coordinates.length > MAX_COORDINATES_PER_PART) {
      failJSON(`${path} must contain between ${minimumCount} and ${MAX_COORDINATES_PER_PART} coordinates`);
    }
    for (let index = 0; index < coordinates.length; index += 1) {
      if (!validCoordinate(coordinates[index])) failJSON(`${path}[${index}] must be [longitude, latitude] with finite in-range values`);
    }
  }

  function validatePart(part, path, enforceKind) {
    if (!isObject(part)) failJSON(`${path} must be an object`);
    if (enforceKind && !ALLOWED_PART_KINDS.has(part.kind)) failJSON(`${path}.kind must be network, connector, direct, or legacyUnknown`);
    if (!enforceKind) requireString(part.kind, `${path}.kind`, 80);
    validateCoordinateArray(part.coordinates, `${path}.coordinates`, 2);
  }

  function validateProfile(profile, path) {
    if (!isObject(profile)) failJSON(`${path} must be an object`);
    if (!ALLOWED_PROFILE_STATUSES.has(profile.status)) failJSON(`${path}.status is invalid`);
    if (!Array.isArray(profile.samples) || profile.samples.length > MAX_PROFILE_SAMPLES) {
      failJSON(`${path}.samples must be an array of at most ${MAX_PROFILE_SAMPLES} samples`);
    }
    let previousDistance = 0;
    for (let index = 0; index < profile.samples.length; index += 1) {
      const sample = profile.samples[index];
      const samplePath = `${path}.samples[${index}]`;
      if (!isObject(sample)) failJSON(`${samplePath} must be an object`);
      if (!isFiniteNumber(sample.distanceMeters) || sample.distanceMeters < 0) failJSON(`${samplePath}.distanceMeters must be a finite non-negative number`);
      if (index > 0 && sample.distanceMeters < previousDistance) failJSON(`${samplePath}.distanceMeters must be non-decreasing`);
      previousDistance = sample.distanceMeters;
      if (sample.elevationMeters !== undefined && sample.elevationMeters !== null &&
          (!isFiniteNumber(sample.elevationMeters) || sample.elevationMeters < -500 || sample.elevationMeters > 9000)) {
        failJSON(`${samplePath}.elevationMeters must be null or a finite elevation between -500 and 9000 meters`);
      }
      if (sample.coordinates !== undefined && sample.coordinates !== null && !validCoordinate(sample.coordinates)) {
        failJSON(`${samplePath}.coordinates must be a valid [longitude, latitude] pair`);
      }
    }
    for (const key of ['gainMeters', 'lossMeters']) {
      const value = profile[key];
      if (value !== undefined && value !== null && (!isFiniteNumber(value) || value < 0)) {
        failJSON(`${path}.${key} must be null or a finite non-negative number`);
      }
    }
    if (profile.source !== undefined && profile.source !== null) {
      if (!isObject(profile.source)) failJSON(`${path}.source must be an object when present`);
      optionalString(profile.source.regionID, `${path}.source.regionID`, 80);
      optionalString(profile.source.revision, `${path}.source.revision`, 80);
      optionalString(profile.source.verticalDatum, `${path}.source.verticalDatum`, 80);
      optionalString(profile.source.algorithm, `${path}.source.algorithm`, 120);
      if (profile.source.spacingMeters !== undefined && profile.source.spacingMeters !== null &&
          (!isFiniteNumber(profile.source.spacingMeters) || profile.source.spacingMeters <= 0)) {
        failJSON(`${path}.source.spacingMeters must be a positive finite number`);
      }
    }
  }

  function validateDocument(document) {
    if (!isObject(document)) failJSON('document must be an object');
    if (document.format !== 'trailmap-route') failJSON('format must be "trailmap-route"');
    if (document.version !== 2) failJSON('version must be 2');
    const route = document.route;
    if (!isObject(route)) failJSON('route must be an object');

    requireString(route.id, 'route.id', 128);
    requireString(route.name, 'route.name', 160);
    if (!Number.isInteger(route.revision) || route.revision <= 0) failJSON('route.revision must be a positive integer');
    if (!validTimestamp(route.createdAt)) failJSON('route.createdAt must be a valid ISO-8601 timestamp');
    if (!validTimestamp(route.updatedAt)) failJSON('route.updatedAt must be a valid ISO-8601 timestamp');
    optionalString(route.coordinateWorld, 'route.coordinateWorld', 80);

    if (!Array.isArray(route.points) || route.points.length > MAX_POINTS) failJSON(`route.points must be an array of at most ${MAX_POINTS} points`);
    if (!Array.isArray(route.segments) || route.segments.length > MAX_SEGMENTS) failJSON(`route.segments must be an array of at most ${MAX_SEGMENTS} segments`);
    if (!Array.isArray(route.pins) || route.pins.length > MAX_PINS) failJSON(`route.pins must be an array of at most ${MAX_PINS} pins`);

    const pointIDs = new Set();
    for (let index = 0; index < route.points.length; index += 1) {
      const point = route.points[index];
      const path = `route.points[${index}]`;
      if (!isObject(point)) failJSON(`${path} must be an object`);
      requireString(point.id, `${path}.id`, 128);
      if (pointIDs.has(point.id)) failJSON(`duplicate point id "${point.id}"`);
      pointIDs.add(point.id);
      requireString(point.name, `${path}.name`, 160, {allowEmpty: true});
      if (!Number.isInteger(point.order) || point.order <= 0) failJSON(`${path}.order must be a positive integer`);
      if (!validCoordinate(point.coordinates)) failJSON(`${path}.coordinates must be [longitude, latitude] with finite in-range values`);
      if (point.color !== undefined && point.color !== null && !COLOR_PATTERN.test(point.color)) failJSON(`${path}.color must be a #rrggbb color`);
    }

    const pinIDs = new Set();
    for (let index = 0; index < route.pins.length; index += 1) {
      const pin = route.pins[index];
      const path = `route.pins[${index}]`;
      if (!isObject(pin)) failJSON(`${path} must be an object`);
      requireString(pin.id, `${path}.id`, 128);
      if (pinIDs.has(pin.id)) failJSON(`duplicate pin id "${pin.id}"`);
      pinIDs.add(pin.id);
      requireString(pin.name, `${path}.name`, 160, {allowEmpty: true});
      requireString(pin.icon, `${path}.icon`, 80, {allowEmpty: true});
      if (!validCoordinate(pin.coordinates)) failJSON(`${path}.coordinates must be [longitude, latitude] with finite in-range values`);
    }

    const segmentIDs = new Set();
    for (let segmentIndex = 0; segmentIndex < route.segments.length; segmentIndex += 1) {
      const segment = route.segments[segmentIndex];
      const path = `route.segments[${segmentIndex}]`;
      if (!isObject(segment)) failJSON(`${path} must be an object`);
      requireString(segment.id, `${path}.id`, 128);
      if (segmentIDs.has(segment.id)) failJSON(`duplicate segment id "${segment.id}"`);
      segmentIDs.add(segment.id);
      requireString(segment.name, `${path}.name`, 160);
      if (!COLOR_PATTERN.test(segment.color)) failJSON(`${path}.color must be a #rrggbb color`);
      if (typeof segment.visible !== 'boolean') failJSON(`${path}.visible must be boolean`);
      if (!Array.isArray(segment.pointIDs) || segment.pointIDs.length > MAX_POINT_IDS_PER_SEGMENT) {
        failJSON(`${path}.pointIDs must be an array of at most ${MAX_POINT_IDS_PER_SEGMENT} point ids`);
      }
      for (let pointIndex = 0; pointIndex < segment.pointIDs.length; pointIndex += 1) {
        const id = segment.pointIDs[pointIndex];
        if (typeof id !== 'string' || !pointIDs.has(id)) failJSON(`${path}.pointIDs[${pointIndex}] references missing point "${id}"`);
      }
      if (!isFiniteNumber(segment.distanceMeters) || segment.distanceMeters < 0) failJSON(`${path}.distanceMeters must be a finite non-negative number`);
      if (segment.gapBefore !== undefined && segment.gapBefore !== null && typeof segment.gapBefore !== 'boolean') failJSON(`${path}.gapBefore must be boolean when present`);
      validateProfile(segment.profile, `${path}.profile`);

      const expectedLegs = Math.max(0, segment.pointIDs.length - 1);
      const hasLegacyGeometry = segment.legacyGeometry !== undefined && segment.legacyGeometry !== null;
      if (hasLegacyGeometry) {
        if (segment.legs !== undefined && segment.legs !== null && (!Array.isArray(segment.legs) || segment.legs.length !== 0)) {
          failJSON(`${path}.legs must be omitted or empty when legacyGeometry is present`);
        }
        const legacy = segment.legacyGeometry;
        if (!isObject(legacy)) failJSON(`${path}.legacyGeometry must be an object`);
        if (!Array.isArray(legacy.parts) || legacy.parts.length === 0 || legacy.parts.length > MAX_PARTS_PER_LEG) {
          failJSON(`${path}.legacyGeometry.parts must contain between 1 and ${MAX_PARTS_PER_LEG} parts`);
        }
        for (let partIndex = 0; partIndex < legacy.parts.length; partIndex += 1) {
          validatePart(legacy.parts[partIndex], `${path}.legacyGeometry.parts[${partIndex}]`, false);
        }
        if (!Array.isArray(legacy.warningCodes) || legacy.warningCodes.length > MAX_PROVENANCE_ITEMS) {
          failJSON(`${path}.legacyGeometry.warningCodes must be an array of at most ${MAX_PROVENANCE_ITEMS} strings`);
        }
        for (let warningIndex = 0; warningIndex < legacy.warningCodes.length; warningIndex += 1) {
          requireString(legacy.warningCodes[warningIndex], `${path}.legacyGeometry.warningCodes[${warningIndex}]`, 120);
        }
      } else {
        if (!Array.isArray(segment.legs)) failJSON(`${path}.legs must be an array when legacyGeometry is absent`);
        if (segment.legs.length !== expectedLegs) {
          failJSON(`${path}.legs has invalid leg count ${segment.legs.length}; expected ${expectedLegs}`);
        }
        for (let legIndex = 0; legIndex < segment.legs.length; legIndex += 1) {
          const leg = segment.legs[legIndex];
          const legPath = `${path}.legs[${legIndex}]`;
          if (!isObject(leg)) failJSON(`${legPath} must be an object`);
          requireString(leg.id, `${legPath}.id`, 160);
          if (leg.status !== 'accepted') failJSON(`${legPath}.status must be "accepted"`);
          if (leg.fromPointID !== segment.pointIDs[legIndex]) failJSON(`${legPath}.fromPointID does not match the adjacent control point`);
          if (leg.toPointID !== segment.pointIDs[legIndex + 1]) failJSON(`${legPath}.toPointID does not match the adjacent control point`);
          optionalString(leg.reason, `${legPath}.reason`, 200, {allowEmpty: true});
          optionalString(leg.graphRef, `${legPath}.graphRef`, 200, {allowEmpty: true});
          if (leg.routingMode !== undefined && leg.routingMode !== null && leg.routingMode !== 'magnet' && leg.routingMode !== 'line') {
            failJSON(`${legPath}.routingMode must be "magnet" or "line"`);
          }
          if (!isFiniteNumber(leg.distanceMeters) || leg.distanceMeters < 0) failJSON(`${legPath}.distanceMeters must be a finite non-negative number`);
          if (!Array.isArray(leg.parts) || leg.parts.length === 0 || leg.parts.length > MAX_PARTS_PER_LEG) {
            failJSON(`${legPath}.parts must contain between 1 and ${MAX_PARTS_PER_LEG} parts`);
          }
          for (let partIndex = 0; partIndex < leg.parts.length; partIndex += 1) {
            validatePart(leg.parts[partIndex], `${legPath}.parts[${partIndex}]`, true);
          }
        }
      }
    }

    const totals = route.totals;
    if (!isObject(totals)) failJSON('route.totals must be an object');
    if (!isFiniteNumber(totals.distanceMeters) || totals.distanceMeters < 0) failJSON('route.totals.distanceMeters must be a finite non-negative number');
    for (const key of ['gainMeters', 'lossMeters']) {
      const value = totals[key];
      if (value !== undefined && value !== null && (!isFiniteNumber(value) || value < 0)) failJSON(`route.totals.${key} must be null or a finite non-negative number`);
    }
    if (!ALLOWED_PROFILE_STATUSES.has(totals.profileStatus)) failJSON('route.totals.profileStatus is invalid');

    const provenance = route.provenance;
    if (!isObject(provenance)) failJSON('route.provenance must be an object');
    if (!Array.isArray(provenance.packRefs) || provenance.packRefs.length > MAX_PROVENANCE_ITEMS) {
      failJSON(`route.provenance.packRefs must be an array of at most ${MAX_PROVENANCE_ITEMS} entries`);
    }
    for (let index = 0; index < provenance.packRefs.length; index += 1) {
      const ref = provenance.packRefs[index];
      const path = `route.provenance.packRefs[${index}]`;
      if (!isObject(ref)) failJSON(`${path} must be an object`);
      requireString(ref.regionID, `${path}.regionID`, 80);
      requireString(ref.revision, `${path}.revision`, 80);
    }
    if (!Array.isArray(provenance.warningCodes) || provenance.warningCodes.length > MAX_PROVENANCE_ITEMS) {
      failJSON(`route.provenance.warningCodes must be an array of at most ${MAX_PROVENANCE_ITEMS} strings`);
    }
    for (let index = 0; index < provenance.warningCodes.length; index += 1) {
      requireString(provenance.warningCodes[index], `route.provenance.warningCodes[${index}]`, 120);
    }

    return document;
  }

  /** Parse route.json and return a structurally validated TrailRouteV2Document. */
  async function documentFrom(arrayBuffer) {
    const entries = await read(arrayBuffer);
    validateGPXEnvelope(entries['route.gpx']);
    const jsonText = decodeUTF8(entries['route.json'], 'route.json');
    let document;
    try {
      document = JSON.parse(jsonText);
    } catch (error) {
      throw jsonError(`route.json is not valid JSON (${error && error.message ? error.message : error})`);
    }
    return validateDocument(document);
  }

  function copyCoordinates(coordinates) {
    return coordinates.map((coordinate) => [coordinate[0], coordinate[1]]);
  }

  function sameCoordinate(a, b) {
    return !!a && !!b && a[0] === b[0] && a[1] === b[1];
  }

  function appendJoined(target, coordinates) {
    for (const coordinate of coordinates || []) {
      if (!target.length || !sameCoordinate(target[target.length - 1], coordinate)) {
        target.push([coordinate[0], coordinate[1]]);
      }
    }
    return target;
  }

  function joinParts(parts) {
    const result = [];
    for (const part of parts || []) appendJoined(result, part.coordinates);
    return result;
  }

  function joinLegs(legs) {
    const result = [];
    for (const leg of legs || []) appendJoined(result, leg.coordinates);
    return result;
  }

  function copyPart(part) {
    return {kind: part.kind, coordinates: copyCoordinates(part.coordinates)};
  }

  function copyPoint(point) {
    const copy = {
      id: point.id,
      name: point.name,
      order: point.order,
      coordinates: [point.coordinates[0], point.coordinates[1]]
    };
    if (typeof point.color === 'string') copy.color = point.color;
    return copy;
  }

  function copyPin(pin) {
    return {
      id: pin.id,
      name: pin.name,
      icon: pin.icon,
      coordinates: [pin.coordinates[0], pin.coordinates[1]]
    };
  }

  function copyElevation(profile) {
    return {
      samples: (profile.samples || []).map((sample) => {
        const copy = {
          distanceMeters: sample.distanceMeters,
          elevationMeters: sample.elevationMeters === undefined ? null : sample.elevationMeters
        };
        if (Array.isArray(sample.coordinates)) copy.coordinates = [sample.coordinates[0], sample.coordinates[1]];
        return copy;
      }),
      gainMeters: profile.gainMeters === undefined ? null : profile.gainMeters,
      lossMeters: profile.lossMeters === undefined ? null : profile.lossMeters
    };
  }

  function copyProvenance(provenance) {
    return {
      packRefs: (provenance.packRefs || []).map((ref) => ({regionID: ref.regionID, revision: ref.revision})),
      warningCodes: (provenance.warningCodes || []).slice()
    };
  }

  function legKey(from, to) {
    return `${from.id}->${to.id}`;
  }

  function webLegFromV2(leg) {
    const parts = leg.parts.map(copyPart);
    return {
      type: parts.some((part) => part.kind === 'network') ? 'network' : 'direct',
      coordinates: joinParts(parts),
      parts,
      routingMode: leg.routingMode || 'magnet'
    };
  }

  function legacyGeometryFromParts(parts) {
    return joinParts(parts.map(copyPart));
  }

  function synthesizeLegacyLeg(parts, geometry) {
    return {
      type: 'network',
      coordinates: copyCoordinates(geometry),
      parts: parts.map(copyPart),
      routingMode: 'magnet'
    };
  }

  /**
   * Convert a validated v2 document to the schema-v1-shaped plain object used
   * by the web planner. Route-level totals, per-segment distances, profile
   * status/source metadata, and gapBefore are intentionally omitted.
   */
  function webRouteDataFrom(document, fallbackColor) {
    const validated = validateDocument(document);
    const route = validated.route;
    const pointByID = new Map(route.points.map((point) => [point.id, point]));
    const defaultColor = typeof fallbackColor === 'string' && COLOR_PATTERN.test(fallbackColor) ? fallbackColor : '#ce5f32';

    const segments = route.segments.map((segment) => {
      const points = segment.pointIDs.map((id) => copyPoint(pointByID.get(id)));
      const draftLegModes = {};
      for (let index = 0; index < points.length - 1; index += 1) {
        const leg = Array.isArray(segment.legs) ? segment.legs[index] : null;
        draftLegModes[legKey(points[index], points[index + 1])] = leg && leg.routingMode === 'line' ? 'line' : 'magnet';
      }

      const output = {
        id: segment.id,
        name: segment.name,
        color: COLOR_PATTERN.test(segment.color) ? segment.color : defaultColor,
        visible: segment.visible,
        points,
        draftLegModes,
        elevation: copyElevation(segment.profile)
      };

      if (segment.legacyGeometry) {
        const legacyParts = segment.legacyGeometry.parts.map(copyPart);
        const geometry = legacyGeometryFromParts(legacyParts);
        output.geometry = geometry;
        if (points.length === 2) {
          output.localLegs = [synthesizeLegacyLeg(legacyParts, geometry)];
        }
      } else {
        const localLegs = segment.legs.map(webLegFromV2);
        output.localLegs = localLegs;
        output.geometry = joinLegs(localLegs);
      }
      return output;
    });

    return {
      id: route.id,
      name: route.name,
      revision: route.revision,
      createdAt: route.createdAt,
      updatedAt: route.updatedAt,
      provenance: copyProvenance(route.provenance),
      pins: route.pins.map(copyPin),
      segments
    };
  }

  const api = Object.freeze({
    read,
    documentFrom,
    webRouteDataFrom
  });

  Object.defineProperty(root, 'TrailMapRouteBundle', {
    value: api,
    enumerable: true,
    configurable: true,
    writable: false
  });
})(typeof globalThis !== 'undefined' ? globalThis : window);
