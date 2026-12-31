(() => {
  'use strict';

  const bridge = window.webkit.messageHandlers.terrainOffline;
  const empty = {type: 'FeatureCollection', features: []};
  const meshID = 'region-terrain-mesh';
  const pitchLimit = 55;
  const engagePitch = 12, releasePitch = 5;
  let map, options, coverage, minZoom, maxZoom, overlay;
  let ready = false, broken = false;
  let reconcileQueued = false, dropRequested = false, tiltBlocked = false;
  let lastState;
  let cameraReportQueued = false;
  // Unit state is independent of camera/overlay state. `appliedElevationUnit`
  // records the expression baked into the constructed style; updates arriving
  // before style.load are applied once the style exists rather than dropped.
  let elevationUnit = 'ft', appliedElevationUnit = 'ft', styleLoaded = false;
  // Paint-only map theme state. `originalThemePaint` records [layerId,
  // property, originalValue] (or the 'zoomrange' pseudo-property) before the
  // first override of each property, so restoring Classic replays authored
  // values rather than re-deriving them. The style object is created exactly
  // once in start() and never reloaded, so captured originals cannot outlive
  // their layers.
  let appliedMapThemeKey;
  const originalThemePaint = [];

  const isPoiIconLayer = id => id === 'poi-icons' || id.startsWith('poi-icons-');
  function proLabelShift(id) {
    if (id === 'trail-labels-overview') return 0.75;
    if (id.startsWith('trail-labels') ||
        (id.startsWith('transport-labels-') && id.endsWith('-trails')) ||
        id.startsWith('water-line-labels') || id.startsWith('water-area-labels-minor') ||
        id === 'water-area-labels-glacier-detail' || isPoiIconLayer(id) ||
        id === 'place-labels-services') return 0.5;
    if (id.startsWith('water-area-labels') || id.startsWith('town-range-labels') ||
        (id.startsWith('place-labels-') && !id.startsWith('place-labels-peaks') &&
         id !== 'place-labels-pack-overview')) return 0.25;
    return 0;
  }

  function shiftZoomInterpolation(expression, delta) {
    if (!Array.isArray(expression) || expression[0] !== 'interpolate' ||
        !Array.isArray(expression[1]) || !Array.isArray(expression[2]) ||
        expression[2].length !== 1 || expression[2][0] !== 'zoom' ||
        expression.length < 7 || expression.length % 2 !== 1) return null;
    const shifted = expression.slice();
    for (let index = 3; index < expression.length; index += 2) {
      const stop = expression[index];
      if (!Number.isFinite(stop) || stop < delta) return null;
      shifted[index] = stop - delta;
    }
    return shifted;
  }

  function applyMapTheme(palette) {
    const key = JSON.stringify(palette ?? null);
    if (key === appliedMapThemeKey) return;
    for (const [id, prop, value] of originalThemePaint.splice(0)) {
      if (!map.getLayer(id)) continue;
      if (prop === 'zoomrange') {
        map.setLayerZoomRange(id, ...value);
      } else {
        map.setPaintProperty(id, prop, value ?? null);
      }
    }
    const hex = token => typeof token === 'string' && /^#[0-9a-f]{6}$/i.test(token) ? token : null;
    const hillshadeColor = token => {
      const hexColor = hex(token);
      if (hexColor) return hexColor;
      if (typeof token !== 'string' || !token.startsWith('rgba(') || !token.endsWith(')')) return null;
      const parts = token.slice(5, -1).split(',').map(part => part.trim());
      if (parts.length !== 4 || parts.some(part => !part)) return null;
      return parts.map(Number).every((value, index) =>
        Number.isFinite(value) && value >= 0 && value <= (index === 3 ? 1 : 255)) ? token : null;
    };
    const paint = (id, prop, value) => {
      if (value === null || value === undefined || !map.getLayer(id)) return;
      const original = map.getPaintProperty(id, prop);
      originalThemePaint.push([id, prop, original === undefined ? null : original]);
      map.setPaintProperty(id, prop, value);
    };
    const updateZoomRange = (id, transform) => {
      const layer = map.getLayer(id);
      if (!layer) return;
      const original = [layer.minzoom ?? 0, layer.maxzoom ?? 24];
      originalThemePaint.push([id, 'zoomrange', original]);
      map.setLayerZoomRange(id, ...transform(...original));
    };
    const zoomShift = (id, delta) => updateZoomRange(id, (min, max) =>
      [Math.max(0, min - delta), max < 24 ? Math.max(0, max - delta) : max]);
    const zoomTo = (id, zoom) => updateZoomRange(id, (_, max) => [zoom, max]);
    const shiftOpacity = (id, prop, delta) =>
      paint(id, prop, shiftZoomInterpolation(map.getPaintProperty(id, prop), delta));
    // Baseline local/service/minor street hierarchy. Smaller roads fade in
    // gradually instead of dominating close-in views; casings run the same
    // ramp at half strength. This is the production cartography baseline:
    // it applies in every theme including Classic, and because restoring
    // replays authored paint before these writes, switching themes never
    // accumulates ramp state.
    const roadRamps = {
      'road-local': [10, 0.02, 12, 0.25, 14, 0.5, 16, 0.72],
      'road-service': [10, 0, 12, 0.12, 14, 0.35, 16, 0.6],
      'road-minor': [9, 0.12, 11, 0.32, 12, 0.6, 14, 0.82]
    };
    const ramp = (stops, scale = 1) => {
      const expression = ['interpolate', ['linear'], ['zoom']];
      for (let index = 0; index < stops.length; index += 2) expression.push(stops[index], stops[index + 1] * scale);
      return expression;
    };
    for (const layer of map.getStyle().layers) {
      if (layer.type !== 'line') continue;
      const id = layer.id;
      const casing = id.endsWith('-casing');
      const base = casing ? id.slice(0, -'-casing'.length) : id;
      if (roadRamps[base]) paint(id, 'line-opacity', ramp(roadRamps[base], casing ? 0.5 : 1));
    }
    if (!palette) { appliedMapThemeKey = key; return; }
    for (const layer of map.getStyle().layers) {
      const id = layer.id;
      const casing = id.endsWith('-casing');
      const base = casing ? id.slice(0, -'-casing'.length) : id;
      const roadCore = (base.startsWith('road-') && !base.startsWith('road-labels')) || base === 'transportation-roads';
      const trackCore = base.startsWith('path-track');
      const trailCore = base.startsWith('path-solid') || base.startsWith('path-walk') || base === 'transportation-trails';
      if (layer.type === 'background') {
        if (id === 'background') paint(id, 'background-color', hex(palette.ground));
      } else if (layer.type === 'fill') {
        if (id === 'offline-footprint-mask') paint(id, 'fill-color', hex(palette.ground));
        else if (id.startsWith('water-fill')) paint(id, 'fill-color', hex(palette.water));
        else if (id === 'landcover-vegetation-fill') paint(id, 'fill-color', hex(palette.forest));
      } else if (layer.type === 'line') {
        if (casing) {
          // Pro replaces the dark authored casing with the paper halo tone
          // so roads and paths read as inked lines without a black outline.
          if (palette.proDetail === true && (roadCore || trackCore || trailCore)) paint(id, 'line-color', hex(palette.halo));
          continue;
        }
        if (base.startsWith('contours-') || base.startsWith('contour-')) paint(id, 'line-color', hex(palette.contour));
        else if (roadCore) {
          // Pro separates local access roads from highways: local, service
          // and minor cores use a muted warm gray while highway cores keep
          // the palette road tone.
          const proLocal = palette.proDetail === true &&
            (base === 'road-local' || base === 'road-service' || base === 'road-minor');
          paint(id, 'line-color', proLocal ? '#89847a' : hex(palette.road));
        }
        else if (trackCore) {
          paint(id, 'line-color', hex(palette.track));
          paint(id, 'line-dasharray', [3, 1.6]);
        } else if (trailCore) {
          paint(id, 'line-color', hex(palette.trail));
          // Hiking trails use the lab short dash; paved solid paths stay
          // solid so surface quality remains visible at a glance.
          if (base.startsWith('path-walk') || base === 'transportation-trails') paint(id, 'line-dasharray', [1.35, 1.25]);
        }
      } else if (layer.type === 'symbol') {
        if (layer.layout?.['text-field'] === undefined) continue;
        const ink = color => {
          if (!color) return;
          paint(id, 'text-color', color);
          const halo = hex(palette.halo);
          if (halo) paint(id, 'text-halo-color', halo);
        };
        if (id.startsWith('water-area-labels') || id.startsWith('water-line-labels')) ink(hex(palette.hydroInk));
        else if (id.startsWith('trail-labels')) ink(hex(palette.trailInk));
        else if (id === 'poi-icons' || id === 'poi-icons-access') {
          // Web facility tiers mix campsite with trailhead/parking in shared
          // layers, so camp ink goes through a feature match that keeps every
          // non-campsite POI labeled. The fallback uses the dark Pro ink
          // rather than the authored light text, because the light halo
          // would otherwise ghost white lettering.
          const camp = hex(palette.campInk);
          if (camp && map.getLayer(id)) {
            const original = map.getPaintProperty(id, 'text-color');
            if (typeof original === 'string') {
              originalThemePaint.push([id, 'text-color', original]);
              map.setPaintProperty(id, 'text-color',
                ['match', ['coalesce', ['get', 'poi_class'], ['get', 'kind']],
                  'campsite', camp, 'camp_site', camp, hex(palette.ink) ?? original]);
              const halo = hex(palette.halo);
              if (halo) paint(id, 'text-halo-color', halo);
            }
          }
        } else if ((id.startsWith('place-labels') && id !== 'place-labels-services') ||
                   id.startsWith('town-range-labels') || id.startsWith('peak-')) ink(hex(palette.ink));
      } else if (layer.type === 'hillshade') {
        paint(id, 'hillshade-highlight-color', hillshadeColor(palette.highlight));
        paint(id, 'hillshade-shadow-color', hillshadeColor(palette.shadow));
        paint(id, 'hillshade-accent-color', hillshadeColor(palette.accent));
        if (Number.isFinite(palette.relief)) paint(id, 'hillshade-exaggeration', palette.relief);
      }
    }
    if (palette.indexContours === true) {
      if (map.getLayer('contours-index')?.type === 'line') {
        zoomTo('contours-index', 9.5);
        paint('contours-index', 'line-opacity', ramp([9.5, 0, 10.5, 0.32, 12, 0.55, 14, 0.64]));
      }
      if (map.getLayer('contour-labels-index')?.type === 'symbol') {
        zoomTo('contour-labels-index', 10);
        paint('contour-labels-index', 'text-opacity', ramp([10, 0, 11.5, 0.65, 13, 0.8]));
      }
    }
    if (palette.proDetail === true) {
      // Move the visibility window and its authored fade together.
      for (const layer of map.getStyle().layers) {
        if (layer.type !== 'symbol') continue;
        const id = layer.id;
        const delta = proLabelShift(id);
        if (!delta) continue;
        zoomShift(id, delta);
        shiftOpacity(id, 'text-opacity', delta);
        if (isPoiIconLayer(id)) shiftOpacity(id, 'icon-opacity', delta);
      }
      // Peak icons arrive ahead of their authored zoom with a short fade, so
      // Pro terrain reading keeps summit landmarks while panning mid-zooms.
      // The named peak layer keeps its later authored appearance and no
      // ranked filter or icon artwork changes.
      if (map.getLayer('peak-symbols')) {
        zoomTo('peak-symbols', 8.3);
        paint('peak-symbols', 'icon-opacity', ['interpolate', ['linear'], ['zoom'], 8.3, 0, 9.2, 0.96]);
      }
    }
    appliedMapThemeKey = key;
  }

  // Battery-test experiment switches. skipUnchangedOverlayUpdates defaults on
  // only to preserve the production renderer's existing output-identical
  // memoization. A diagnostic renderer explicitly resets every switch off for
  // its reference arm before overlays are delivered; the treated arm then turns
  // exactly one switch back on. The other candidates default off everywhere.
  const treatments = {
    skipUnchangedOverlayUpdates: true,
    stopIdleMapChecks: false,
    combineRedundantMapUpdates: false
  };
  // Swift supplies a monotonic epoch so an asynchronous write that was already
  // in flight cannot reapply a treatment after reference behavior is restored.
  let treatmentEpoch = 0;
  const treatmentKeys = {
    'skip-unchanged-overlay-updates': 'skipUnchangedOverlayUpdates',
    'stop-idle-map-checks': 'stopIdleMapChecks',
    'combine-redundant-map-updates': 'combineRedundantMapUpdates'
  };
  const treatmentSnapshot = () => Object.fromEntries(Object.entries(treatmentKeys)
    .map(([name, key]) => [name, treatments[key]]));

  // Renderer instrumentation. Events are counted where they happen and carried
  // as exact deltas, either piggybacked on the next camera report or in one
  // throttled standalone metrics message. Both arms pay the same accounting and
  // transport cost for every message actually emitted; no display-link or
  // periodic timer is created while the renderer is idle.
  const monotonicNow = () => typeof performance !== 'undefined' && typeof performance.now === 'function'
    ? performance.now() : Date.now();
  const textEncoder = typeof TextEncoder === 'function' ? new TextEncoder() : null;
  const jsonByteCount = text => textEncoder ? textEncoder.encode(text).length : text.length;
  const emptyMetrics = () => ({
    staticWriteBytes: [], transientWriteBytes: [], reconcileInvocations: 0, markerLatencies: []
  });
  let pendingMetrics = emptyMetrics();
  let metricsPushQueued = false, lastMetricsPush = 0;
  let instrumentationEnabled = false;
  function hasPendingMetrics() {
    return pendingMetrics.staticWriteBytes.length + pendingMetrics.transientWriteBytes.length +
      pendingMetrics.markerLatencies.length > 0 || pendingMetrics.reconcileInvocations > 0;
  }
  function drainMetrics() {
    if (!hasPendingMetrics()) return null;
    const snapshot = pendingMetrics;
    pendingMetrics = emptyMetrics();
    return snapshot;
  }
  function restoreMetrics(snapshot) {
    if (!snapshot) return;
    pendingMetrics.staticWriteBytes.unshift(...snapshot.staticWriteBytes);
    pendingMetrics.transientWriteBytes.unshift(...snapshot.transientWriteBytes);
    pendingMetrics.reconcileInvocations += snapshot.reconcileInvocations;
    pendingMetrics.markerLatencies.unshift(...snapshot.markerLatencies);
  }
  function postWithMetrics(message) {
    const snapshot = drainMetrics();
    if (snapshot) {
      message.metrics = snapshot;
      lastMetricsPush = monotonicNow();
    }
    bridge.postMessage(message).catch(() => restoreMetrics(snapshot));
  }
  function maybePushMetrics() {
    if (!hasPendingMetrics() || broken || metricsPushQueued) return;
    metricsPushQueued = true;
    const delay = Math.max(0, 500 - (monotonicNow() - lastMetricsPush));
    const push = () => {
      metricsPushQueued = false;
      if (broken || !hasPendingMetrics()) return;
      postWithMetrics({operation: 'metrics'});
    };
    // The first sample may be sent immediately; subsequent standalone samples
    // are at least 500 ms apart and only exist after a counter changed.
    if (typeof setTimeout === 'function') setTimeout(push, lastMetricsPush ? delay : 0);
    else queueMicrotask(push); // JavaScriptCore-shell fallback; WebKit always has setTimeout.
  }
  function countStaticWrite(bytes) {
    if (!instrumentationEnabled) return;
    pendingMetrics.staticWriteBytes.push(bytes);
    maybePushMetrics();
  }
  function countTransientWrite(bytes) {
    if (!instrumentationEnabled) return;
    pendingMetrics.transientWriteBytes.push(bytes);
    maybePushMetrics();
  }
  function countReconcile() {
    if (!instrumentationEnabled) return;
    pendingMetrics.reconcileInvocations += 1;
    maybePushMetrics();
  }
  function countMarkerLatency(milliseconds) {
    if (!instrumentationEnabled) return;
    pendingMetrics.markerLatencies.push(milliseconds);
    maybePushMetrics();
  }

  function queueCameraReport() {
    if (!ready || broken || cameraReportQueued) return;
    // Resize and pitch corrections can synchronously produce nested moveend events.
    cameraReportQueued = true;
    queueMicrotask(() => {
      cameraReportQueued = false;
      if (broken) return;
      const {lng: longitude, lat: latitude} = map.getCenter().wrap();
      const zoom = map.getZoom(), bearing = map.getBearing();
      if (![longitude, latitude, zoom, bearing].every(Number.isFinite)) return;
      const {clientWidth: width, clientHeight: height} = map.getContainer();
      let metersPerPoint = null;
      if (width > 0 && height > 0) {
        const x = width / 2, y = height / 2, halfSpan = Math.min(x, 12);
        try {
          const left = map.unproject([x - halfSpan, y]);
          const right = map.unproject([x + halfSpan, y]);
          const meters = left.distanceTo(right) / (2 * halfSpan);
          if (Number.isFinite(meters) && meters > 0) metersPerPoint = meters;
        } catch { /* A missing scale sample should not discard the camera. */ }
      }
      postWithMetrics({operation: 'camera', longitude, latitude, zoom, bearing, metersPerPoint});
    });
  }

  function report(value, detail) {
    if (lastState === value) return;
    lastState = value;
    bridge.postMessage({operation: 'status', value, detail: detail || ''}).catch(() => {});
  }

  function fail(error) {
    if (broken) return;
    broken = true;
    console.error('Offline terrain:', error);
    report('failed', String(error).slice(0, 300));
  }

  async function bytes(request, signal) {
    signal?.throwIfAborted();
    const encoded = await bridge.postMessage(request);
    signal?.throwIfAborted();
    const data = atob(encoded);
    const result = new Uint8Array(data.length);
    for (let i = 0; i < data.length; i++) result[i] = data.charCodeAt(i);
    return result.buffer;
  }

  class LocalArchive {
    constructor(url, key) { this.url = url; this.key = key; }
    getKey() { return this.url; }
    async getBytes(offset, length, signal) {
      return {data: await bytes({operation: 'range', key: this.key, offset, length}, signal)};
    }
  }

  async function installProtocols() {
    const protocol = new pmtiles.Protocol();
    const archives = [
      ['base', 'base'],
      ['hillshade', 'dem'],
      ['mesh', 'dem'],
      ...(options.contours ? [['contours', 'contours']] : [])
    ];
    const headers = await Promise.all(archives.map(async ([name, key]) => {
      const archive = new pmtiles.PMTiles(new LocalArchive(`trailmap-${name}`, key));
      protocol.add(archive);
      return archive.getHeader();
    }));
    // Do not let the PMTiles adapter's default network source handle unknown URLs.
    maplibregl.addProtocol('pmtiles', (request, abort) => {
      const url = /^pmtiles:\/\/(trailmap-[a-z]+)(?:\/\d+\/\d+\/\d+)?$/.exec(request.url);
      if (!url || !protocol.get(url[1])) throw new Error('Unknown offline archive');
      return protocol.tile(request, abort);
    });
    maplibregl.addProtocol('trailglyph', async (request, abort) => {
      const url = /^trailglyph:\/\/[^/]+\/(\d+-\d+)\.pbf$/.exec(request.url);
      if (!url || decodeURIComponent(request.url.split('/')[2]) !== 'Noto Sans Regular') {
        throw new Error('Unknown offline font');
      }
      const range = url[1];
      const data = ['0-255', '256-511', '512-767', '768-1023'].includes(range)
        ? await bytes({operation: 'resource', key: `glyph-${range}`}, abort.signal)
        : new ArrayBuffer(0);
      return {data};
    });
    return headers[0];
  }

  const dem = name => ({
    type: 'raster-dem', url: `pmtiles://trailmap-${name}`, encoding: 'terrarium',
    tileSize: [256, 512].includes(options?.terrainTileSize) ? options.terrainTileSize : 256,
    attribution: options?.attribution || 'Elevation © USGS 3DEP / Mapzen Terrarium'
  });

  const routeStartKinds = [['route-start-preview', 0.75], ['route-start', 1]];

  function navigationLayers(editing = false) {
    function routeLine(id, dashed, width, color) {
      return {id, type: 'line', source: 'navigate-lines', filter: ['==', ['get', 'dashed'], dashed],
        layout: {'line-cap': 'round', 'line-join': 'round'},
        paint: {'line-width': width, 'line-color': color, ...(dashed ? {'line-dasharray': [2, 2]} : {})}};
    }
    return [
      {id: 'explorer-route-casing', type: 'line', source: 'explorer-routes',
        layout: {'line-cap': 'round', 'line-join': 'round'},
        paint: {'line-color': '#1b2025', 'line-width': ['case', ['==', ['get', 'emphasized'], true], 6.4, 5.2],
          'line-opacity': ['case', ['==', ['get', 'emphasized'], true], 0.92, 0.72]}},
      {id: 'explorer-route-core', type: 'line', source: 'explorer-routes',
        layout: {'line-cap': 'round', 'line-join': 'round'},
        paint: {'line-color': ['get', 'color'], 'line-width': ['case', ['==', ['get', 'emphasized'], true], 3.2, 2.1],
          'line-opacity': ['get', 'opacity']}},
      routeLine('navigate-line-outline', false, 7, '#1b2025'),
      routeLine('navigate-line-dashed-outline', true, 7, '#1b2025'),
      routeLine('navigate-line-fill', false, 4, ['get', 'color']),
      routeLine('navigate-line-dashed-fill', true, 4, ['get', 'color']),
      {id: 'navigate-direction-arrows', type: 'symbol', source: 'navigate-directions', minzoom: 9.2,
        layout: {'icon-image': 'navigate-direction-chevron', 'icon-size': 0.65,
          'icon-rotate': ['get', 'bearing'], 'icon-rotation-alignment': 'map',
          'icon-pitch-alignment': 'map', 'icon-allow-overlap': true,
          'icon-ignore-placement': true, 'icon-padding': 0},
        paint: {'icon-opacity': ['interpolate', ['linear'], ['zoom'],
          9.2, 0,
          9.9, ['case', ['<=', ['get', 'visibilityTier'], 0], 0.94, 0],
          11.5, ['case', ['<=', ['get', 'visibilityTier'], 0], 0.94, 0],
          12.1, ['case', ['<=', ['get', 'visibilityTier'], 1], 0.94, 0],
          12.8, ['case', ['<=', ['get', 'visibilityTier'], 1], 0.94, 0],
          13.4, ['case', ['<=', ['get', 'visibilityTier'], 2], 0.94, 0],
          14.0, ['case', ['<=', ['get', 'visibilityTier'], 2], 0.94, 0],
          14.6, 0.94]}},
      ...(editing ? [
        {id: 'navigate-edit-points', type: 'circle', source: 'navigate-edit-points',
          paint: {'circle-radius': ['case', ['==', ['get', 'selected'], true], 6.5, 4.5],
            'circle-color': ['get', 'color'], 'circle-stroke-color': ['case', ['==', ['get', 'selected'], true], '#ff9b62', '#ffffff'],
            'circle-stroke-width': ['case', ['==', ['get', 'selected'], true], 3, 1.7],
            'circle-pitch-alignment': 'map'}},
        {id: 'navigate-edit-point-labels', type: 'symbol', source: 'navigate-edit-points',
          layout: {'text-font': ['Noto Sans Regular'], 'text-field': ['get', 'label'], 'text-size': 10,
            'text-offset': [0, -1.15], 'text-anchor': 'bottom', 'text-allow-overlap': true},
          paint: {'text-color': '#ffffff', 'text-halo-color': '#20242a', 'text-halo-width': 1.2}}
      ] : []),
      {id: 'explorer-start-badge-circles', type: 'circle', source: 'explorer-badges',
        paint: {'circle-radius': ['case', ['>', ['get', 'count'], 1], 15, 12],
          'circle-color': '#313438', 'circle-stroke-color': '#f2f2ef',
          'circle-stroke-width': ['case', ['==', ['get', 'emphasized'], true], 2.2, 1.5]}},
      {id: 'explorer-start-badge-icons', type: 'symbol', source: 'explorer-badges',
        filter: ['==', ['get', 'count'], 1],
        layout: {'icon-image': 'explorer-start-badge', 'icon-size': 1, 'icon-allow-overlap': true,
          'icon-ignore-placement': true}},
      {id: 'explorer-start-badge-counts', type: 'symbol', source: 'explorer-badges',
        filter: ['>', ['get', 'count'], 1],
        layout: {'text-field': ['to-string', ['get', 'count']], 'text-font': ['Noto Sans Regular'],
          'text-size': 11, 'text-allow-overlap': true, 'icon-ignore-placement': true},
        paint: {'text-color': '#f2f2ef'}},
      {id: 'navigate-pin-dot', type: 'circle', source: 'navigate-pins',
        filter: ['==', ['get', 'kind'], 'pin'],
        paint: {'circle-radius': 6, 'circle-color': '#d96a42', 'circle-stroke-color': '#ffffff',
          'circle-stroke-width': 1.5, 'circle-pitch-alignment': 'map'}},
      {id: 'navigate-pin-icon', type: 'symbol', source: 'navigate-pins',
        filter: ['==', ['get', 'kind'], 'pin'],
        layout: {'icon-image': ['get', 'image'], 'icon-size': 0.85, 'icon-offset': [0, -15], 'icon-allow-overlap': true,
          'text-font': ['Noto Sans Regular'], 'text-field': ['get', 'name'], 'text-size': 12,
          'text-offset': [0, 0.75], 'text-anchor': 'top', 'text-optional': true},
        paint: {'text-color': '#ffffff', 'text-halo-color': '#1b2025', 'text-halo-width': 1.5}},
      ...routeStartKinds.map(([kind, size]) => ({
        id: `navigate-${kind}`, type: 'symbol', source: 'navigate-pins',
        filter: ['==', ['get', 'kind'], kind],
        layout: {'icon-image': 'navigate-route-start-diamond', 'icon-size': size,
          'icon-allow-overlap': true, 'icon-ignore-placement': true,
          'icon-rotation-alignment': 'viewport', 'icon-pitch-alignment': 'viewport'}
      })),
      {id: 'navigate-location', type: 'circle', source: 'navigate-location',
        paint: {'circle-radius': 7, 'circle-color': '#3389ff', 'circle-stroke-color': '#ffffff',
          'circle-stroke-width': 2.5, 'circle-pitch-alignment': 'map'}},
      {id: 'navigate-cursor', type: 'circle', source: 'navigate-cursor',
        paint: {'circle-radius': 9, 'circle-color': '#ffffff', 'circle-stroke-color': '#20242a',
          'circle-stroke-width': 2.5}}
    ];
  }

  function applyElevationUnitLabels() {
    if (!map || broken || elevationUnit === appliedElevationUnit) return;
    const fields = TrailMapCartography.elevationLabelFields(elevationUnit);
    if (map.getLayer('contour-labels-index')) {
      map.setLayoutProperty('contour-labels-index', 'text-field', fields.contour);
    }
    if (map.getLayer('peak-symbols-elevation')) {
      map.setLayoutProperty('peak-symbols-elevation', 'text-field', fields.peak);
    }
    appliedElevationUnit = elevationUnit;
  }

  function style(assets) {
    const bounds = options.bounds;
    const overview = {
      type: 'Feature',
      properties: {name: options.name || options.region},
      geometry: {type: 'Point', coordinates: [(bounds.west + bounds.east) / 2, (bounds.south + bounds.north) / 2]}
    };
    const sources = {
      'pack-overview': {type: 'geojson', data: overview},
      'region-base': {type: 'vector', url: 'pmtiles://trailmap-base',
        attribution: options.attribution || (options.region === 'tahoe'
          ? 'Map data © OpenStreetMap contributors · Boundaries © USGS PAD-US · Federal names/water © USGS GNIS/NHD'
          : 'Map data © OpenStreetMap contributors')},
      'region-terrain': dem('hillshade'),
      [meshID]: dem('mesh'),
      'cartography-trails': {type: 'geojson', data: assets.trails || empty, tolerance: 0.15, buffer: 192},
      'cartography-boundaries': {type: 'geojson', data: assets.boundaries || empty, tolerance: 0.15, buffer: 192,
        attribution: 'Boundaries © USGS PAD-US · USDA Forest Service · National Park Service · OpenStreetMap contributors'},
      'offline-footprint': {type: 'geojson', data: options.footprintMask
        ? {type: 'Feature', properties: {}, geometry: options.footprintMask}
        : TrailMapCartography.mask(options.bounds)},
      'navigate-lines': {type: 'geojson', data: empty},
      'navigate-directions': {type: 'geojson', data: empty},
      'explorer-routes': {type: 'geojson', data: empty},
      'explorer-badges': {type: 'geojson', data: empty},
      'navigate-pins': {type: 'geojson', data: empty},
      'navigate-location': {type: 'geojson', data: empty},
      'navigate-cursor': {type: 'geojson', data: empty},
      ...(options.editing ? {'navigate-edit-points': {type: 'geojson', data: empty}} : {})
    };
    if (options.contours) {
      sources['region-contours'] = {type: 'vector', url: 'pmtiles://trailmap-contours', attribution: 'Elevation © USGS 3DEP / Mapzen Terrarium'};
    }
    if (assets.peaks?.type === 'FeatureCollection' && assets.peaks.features?.length) {
      // Dense vector tiles can drop peaks entirely at planning zooms.
      sources['cartography-peaks'] = {type: 'geojson', data: assets.peaks};
    }
    const sidecarHasRankedPeaks = (assets.peaks?.features || []).some(feature =>
      typeof feature?.properties?.local_relief_m === 'number' && Number.isFinite(feature.properties.local_relief_m));
    const hasProfile = typeof options.tileSchema === 'string' || typeof options.relief === 'string';
    const rankedPeaks = !!sources['cartography-peaks'] &&
      (hasProfile ? sidecarHasRankedPeaks : options.region === 'yosemite');
    const layers = TrailMapCartography.layers(options.region, {
      tileSchema: options.tileSchema,
      relief: options.relief,
      yosemiteTerrain: hasProfile ? options.relief === 'high-detail' : options.region === 'yosemite',
      rankedPeaks,
      packOverview: options.name || options.region,
      elevationUnit
    }).filter(layer => sources[layer.source] &&
      (!rankedPeaks || (layer.id !== 'peak-symbols' && layer.id !== 'peak-symbols-named')));
    // Only a DEBUG Swift launch can seed this A/B option. Missing or null
    // leaves the active pack's original paint expression intact.
    const intensity = options.debugAB?.hillshadeIntensity;
    if (Number.isFinite(intensity) && intensity >= 0 && intensity <= 1) {
      for (const layer of layers) {
        if (layer.type === 'hillshade' && layer.source === 'region-terrain') {
          layer.paint = {...layer.paint, 'hillshade-exaggeration': intensity};
        }
      }
    }
    if (sources['cartography-peaks']) {
      for (const layer of layers) {
        if (!TrailMapCartography.layerGroups.peaks.includes(layer.id)) continue;
        // Ranked regions replace the low-zoom name handoff with peak-ranked-*,
        // but the z13 elevation handoff is still emitted against region-base.
        // Move every peak-group layer onto the same sidecar source; preserve
        // ranked local-relief ordering and use elevation ordering only for the
        // non-ranked handoff or final elevation layer.
        layer.source = 'cartography-peaks';
        delete layer['source-layer'];
        if (!rankedPeaks || layer.id === 'peak-symbols-elevation') {
          layer.layout['symbol-sort-key'] = ['-', 0, ['to-number', ['get', 'ele'], 0]];
        }
      }
    }
    // Match the native layer band: route strokes and decorative direction
    // arrows sit below geographic symbols and the opaque footprint clip, while
    // pins, GPS and the profile cursor remain above it. Partial routes are
    // therefore clipped outside the offline footprint rather than leaking into
    // neighboring basemap tiles.
    const navigation = navigationLayers(options.editing === true);
    const inkIDs = new Set(['explorer-route-casing', 'explorer-route-core',
      'navigate-line-outline', 'navigate-line-dashed-outline',
      'navigate-line-fill', 'navigate-line-dashed-fill', 'navigate-direction-arrows']);
    const routeInk = navigation.filter(layer => inkIDs.has(layer.id));
    const markers = navigation.filter(layer => !inkIDs.has(layer.id));
    // `TrailMapCartography.layers` currently emits contour labels before the
    // transportation linework. Recompose without reordering within either band:
    // every fill/hillshade/line layer first, then route ink, then every
    // geographic symbol in its original collision-priority order.
    const linework = layers.filter(layer => layer.type !== 'symbol');
    const geographicSymbols = layers.filter(layer => layer.type === 'symbol');
    const cartographyWithRouteInk = [
      ...linework,
      ...routeInk,
      ...geographicSymbols
    ];
    return {
      version: 8,
      name: `TrailMap ${options.name || options.region}`,
      glyphs: 'trailglyph://{fontstack}/{range}.pbf',
      sources,
      layers: [
        {id: 'background', type: 'background', paint: {'background-color': TrailMapCartography.background}},
        ...cartographyWithRouteInk,
        {id: 'offline-footprint-mask', type: 'fill', source: 'offline-footprint',
          paint: {'fill-color': TrailMapCartography.background, 'fill-opacity': 1, 'fill-antialias': false}},
        ...markers
      ]
    };
  }

  function ringPosition([x, y], ring) {
    let inside = false;
    const epsilon = 1e-10;
    for (let i = 1; i < ring.length; i++) {
      const [ax, ay] = ring[i - 1], [bx, by] = ring[i];
      const dx = bx - ax, dy = by - ay;
      if (Math.abs((x - ax) * dy - (y - ay) * dx) <= epsilon * Math.hypot(dx, dy) &&
          x >= Math.min(ax, bx) - epsilon && x <= Math.max(ax, bx) + epsilon &&
          y >= Math.min(ay, by) - epsilon && y <= Math.max(ay, by) + epsilon) return 0;
      if ((ay > y) !== (by > y) && x < ax + (y - ay) * dx / dy) inside = !inside;
    }
    return inside ? 1 : -1;
  }

  function insidePack(point) {
    if (!validCoordinate(point)) return false;
    const [x, y] = point, {west, south, east, north} = options.bounds;
    if (x < west || x > east || y < south || y > north) return false;
    return !options.footprint || options.footprint.coordinates.some(([shell, ...holes]) =>
      ringPosition(point, shell) >= 0 && !holes.some(hole => ringPosition(point, hole) === 1));
  }

  function whollyInside(bounds) {
    const w = bounds.getWest(), e = bounds.getEast(), s = bounds.getSouth(), n = bounds.getNorth();
    if (!(w >= coverage.west && e <= coverage.east && s >= coverage.south && n <= coverage.north)) return false;
    if (!options.footprint) return true;
    if (![[w,s], [w,n], [e,s], [e,n]].every(insidePack)) return false;
    // Corners alone miss enclosed holes and concave edges. Conservatively
    // reject terrain if any footprint edge's envelope crosses the viewport.
    return !options.footprint.coordinates.some(polygon => polygon.some(ring =>
      ring.some(([x, y], i) => {
        if (i === 0) return false;
        const [a, b] = ring[i - 1];
        return Math.min(a, x) <= e && Math.max(a, x) >= w &&
          Math.min(b, y) <= n && Math.max(b, y) >= s;
      })));
  }

  function flatTransform(transform) {
    const flat = transform.clone();
    flat.setElevation(0);
    flat.setMinElevationForCurrentTile(0);
    return flat;
  }

  function safe(transform) {
    // Check both the prospective camera and its sea-level projection. Terrain
    // must not widen the approved footprint by moving the center up/down.
    if (!whollyInside(transform.getBounds())) return false;
    const flat = flatTransform(transform);
    if (!whollyInside(flat.getBounds())) return false;
    flat.setPitch(0);
    return whollyInside(flat.getBounds());
  }

  function approveCamera(transform) {
    if (!ready) return {pitch: 0, elevation: 0};
    if (broken) return {};
    if (dropRequested || tiltBlocked) return {pitch: 0, elevation: 0};
    const tilt = map.touchPitch.isActive();
    const terrain = map.getTerrain();
    if (!terrain && tilt) {
      // The prospective terrain-entry camera is what can become visible first;
      // reject it before even a sub-engagement pitch frame can render.
      const entry = transform.clone();
      entry.setPitch(Math.max(18, transform.pitch));
      if (!safe(entry)) {
        tiltBlocked = true;
        return {pitch: 0, elevation: 0};
      }
    }
    if ((terrain || (tilt && transform.pitch >= engagePitch)) && !safe(transform)) {
      // Clamp the proposed camera without jumping from inside MapLibre's
      // handlers. The requested pitch may still accumulate in later frames.
      dropRequested = true;
      if (tilt) tiltBlocked = true;
      queueReconcile();
    }
    return dropRequested || (!terrain && !tilt && transform.pitch !== 0)
      ? {pitch: 0, elevation: 0} : {};
  }

  function flatten() {
    detachMesh();
    if (map.getPitch() !== 0) map.jumpTo({
      pitch: 0, center: map.getCenter(), bearing: map.getBearing(), zoom: map.getZoom()
    });
  }

  function detachMesh() {
    if (map.getTerrain()) map.setTerrain(null);
    report('flat');
  }

  function attachMesh() {
    map.setTerrain({source: meshID, exaggeration: 1});
    if (!safe(map.transform)) {
      if (map.touchPitch.isActive()) tiltBlocked = true;
      flatten();
      return false;
    }
    return true;
  }

  function queueReconcile() {
    if (!ready || broken || reconcileQueued) return;
    reconcileQueued = true;
    queueMicrotask(() => {
      reconcileQueued = false;
      if (broken) return;
      try { reconcileCamera(); } catch (error) { fail(error); }
    });
  }

  function reconcileCamera() {
    countReconcile();
    const tilt = map.touchPitch.isActive();
    const settled = !tilt && !map.isMoving();
    const pitch = map.getPitch();
    if (dropRequested || (map.getTerrain() && !safe(map.transform))) {
      dropRequested = false;
      if (tilt) tiltBlocked = true;
      // Usually the approval hook already clamped the pitch, so detaching
      // does not stop the current touch gesture or start another camera event.
      flatten();
    } else if (map.getTerrain()) {
      if (settled && pitch <= releasePitch) flatten();
    } else if (settled && pitch !== 0) {
      flatten();
    } else if (tilt && !tiltBlocked && pitch >= engagePitch) {
      // Only the actual two-finger pitch handler may activate terrain.
      if (safe(map.transform)) {
        if (attachMesh()) report('terrain');
      } else {
        tiltBlocked = true;
        flatten();
      }
    }
    // Keep the latch through the rejected tilt AND any following inertia.
    if (settled) tiltBlocked = false;
  }

  function candidatePitch() {
    const transform = map.transform.clone();
    return [38, 28, 18, engagePitch].find(pitch => {
      transform.setPitch(pitch);
      return safe(transform);
    });
  }

  function startDebugTerrain() {
    const settings = options.debugAB;
    if (settings?.terrain !== true) return false;
    const {pitch} = settings;
    // Use the same coverage checks and mesh as normal activation; leave the
    // existing low-pitch release behavior and live camera checks in force.
    if (Number.isFinite(pitch) && pitch > releasePitch && pitch <= pitchLimit) {
      const transform = map.transform.clone();
      transform.setPitch(pitch);
      if (safe(transform) && attachMesh()) {
        map.jumpTo({pitch});
        if (Math.abs(map.getPitch() - pitch) < 1e-7 && safe(map.transform)) {
          report('terrain');
          return true;
        }
      }
    }
    bridge.postMessage({operation: 'notice', value: 'A/B snapshot: 3D pitch or offline coverage is not supported at this view.'})
      .catch(() => {});
    return false;
  }

  function toggleTerrain() {
    const exiting = Boolean(map.getTerrain());
    map.stop();
    if (exiting) {
      map.easeTo({pitch: 0, duration: 220});
      return;
    }
    dropRequested = false;
    tiltBlocked = false;
    flatten();
    if (candidatePitch() !== undefined && attachMesh()) {
      // Recheck using the real mesh's camera elevation if tiles are already
      // available. Subsequent DEM changes still pass through the live guard.
      const pitch = candidatePitch();
      if (pitch !== undefined) {
        report('terrain');
        map.easeTo({center: map.getCenter(), pitch, duration: 220, essential: false});
        return;
      }
      flatten();
    }
    bridge.postMessage({operation: 'notice', value: 'Zoom in or move away from the offline map edge to use 3D.'})
      .catch(() => {});
  }

  const clampZoom = zoom => Math.max(minZoom, Math.min(maxZoom, zoom));
  const validCoordinate = value => Array.isArray(value) && value.length === 2 &&
    value.every(Number.isFinite) && Math.abs(value[1]) <= 90;
  const zoomForScale = (latitude, metersPerPoint) => clampZoom(Math.log2(
    40_075_016.686 * Math.max(0.01, Math.cos(latitude * Math.PI / 180)) / (512 * metersPerPoint)
  ));
  const regionPadding = 16;

  function frameRegion() {
    detachMesh();
    const {west, south, east, north} = options.bounds;
    const {center, zoom} = map.cameraForBounds([[west, south], [east, north]], {bearing: 0, padding: regionPadding})
      ?? {center: [(west + east) / 2, (south + north) / 2], zoom: minZoom};
    map.jumpTo({center, zoom: clampZoom(zoom), bearing: 0, pitch: 0});
  }

  function focus(coordinate, metersPerPoint) {
    if (!validCoordinate(coordinate) || !Number.isFinite(metersPerPoint) || metersPerPoint <= 0) return;
    const zoom = zoomForScale(coordinate[1], metersPerPoint);
    let pitch = map.getTerrain() ? map.getPitch() : 0;
    if (map.getTerrain()) {
      const candidate = map.transform.clone();
      candidate.setZoom(zoom);
      candidate.setCenter(maplibregl.LngLat.convert(coordinate));
      if (!safe(candidate)) {
        detachMesh();
        pitch = 0;
      }
    }
    map.jumpTo({center: coordinate, zoom, pitch});
  }

  function frameRoute(coordinates, bottomInset) {
    let west = Infinity, south = Infinity, east = -Infinity, north = -Infinity;
    for (const coordinate of Array.isArray(coordinates) ? coordinates : []) {
      if (!validCoordinate(coordinate)) continue;
      const [lon, lat] = coordinate;
      west = Math.min(west, lon); east = Math.max(east, lon);
      south = Math.min(south, lat); north = Math.max(north, lat);
    }
    if (!Number.isFinite(west)) { frameRegion(); return; }
    const {clientWidth: width, clientHeight: height} = map.getContainer();
    const top = Math.min(120, Math.max(0, height - 1));
    const bottom = Math.max(0, Math.min(Number.isFinite(bottomInset) ? bottomInset : 260, height - top - 1));
    const left = Math.min(48, Math.max(0, width - 1));
    const right = Math.min(100, Math.max(0, width - left - 1));
    const maxZoom = zoomForScale((south + north) / 2, 2_000 * 0.3048 / 100);
    const bearing = map.getBearing();
    // A degenerate box (one distinct point) is centered in the padded
    // viewport at maxZoom by cameraForBounds; no arbitrary buffer is needed.
    const camera = map.cameraForBounds([[west, south], [east, north]], {bearing, maxZoom, padding: {top, left, right, bottom}})
      ?? {center: [(west + east) / 2, (south + north) / 2], zoom: maxZoom};
    map.jumpTo({...camera, pitch: map.getTerrain() ? map.getPitch() : 0});
  }

  let directionImageRequested = false;
  let pendingMarkerStamp = null;
  let lastAppliedLocationKey = null;
  let overlaySyncQueued = false;
  function installDirectionChevron() {
    if (!map || directionImageRequested || typeof Image === 'undefined') return;
    directionImageRequested = true;
    const svg = '<svg xmlns="http://www.w3.org/2000/svg" width="72" height="72" viewBox="0 0 24 24">' +
      '<path d="M5 16 L12 9 L19 16" fill="none" stroke="#1b2025" stroke-width="5" ' +
      'stroke-linecap="round" stroke-linejoin="round"/>' +
      '<path d="M5 16 L12 9 L19 16" fill="none" stroke="#f7f7f2" stroke-opacity="0.97" ' +
      'stroke-width="3" stroke-linecap="round" stroke-linejoin="round"/></svg>';
    const image = new Image();
    image.onload = () => {
      try {
        if (!map.hasImage || !map.hasImage('navigate-direction-chevron')) {
          map.addImage('navigate-direction-chevron', image, {pixelRatio: 3});
        }
      } catch (error) { console.warn('Offline direction chevron:', error); }
    };
    image.onerror = () => console.warn('Offline direction chevron image did not decode');
    image.src = `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svg)}`;
  }

  let explorerBadgeRequested = false;
  function installExplorerBadge() {
    if (!map || explorerBadgeRequested || typeof Image === 'undefined') return;
    explorerBadgeRequested = true;
    const svg = '<svg xmlns="http://www.w3.org/2000/svg" width="72" height="72" viewBox="0 0 24 24">' +
      '<path d="M7 16.5 L10.3 11.8 L13.7 13.7 L17 8.3" fill="none" stroke="#f2f2ef" ' +
      'stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>';
    const image = new Image();
    image.onload = () => {
      try {
        if (!map.hasImage || !map.hasImage('explorer-start-badge')) {
          map.addImage('explorer-start-badge', image, {pixelRatio: 3});
        }
      } catch (error) { console.warn('Offline explorer badge:', error); }
    };
    image.onerror = () => console.warn('Offline explorer badge image did not decode');
    image.src = `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svg)}`;
  }

  function installRouteStartDiamond() {
    if (typeof Image === 'undefined') return;
    const svg = '<svg xmlns="http://www.w3.org/2000/svg" width="48" height="48" viewBox="0 0 16 16">' +
      '<path d="M8 1.25 L14.75 8 L8 14.75 L1.25 8 Z" fill="#F2B541" stroke="#382819" ' +
      'stroke-width="2" stroke-linejoin="round"/></svg>';
    const image = new Image();
    image.onload = () => {
      try {
        map.addImage('navigate-route-start-diamond', image, {pixelRatio: 3});
      } catch (error) { console.warn('Offline route start diamond:', error); }
    };
    image.onerror = () => console.warn('Offline route start diamond image did not decode');
    image.src = `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svg)}`;
  }

  // The skip-unchanged-overlay-updates experiment guards static GeoJSON writes
  // so GPS/cursor-only updates do not churn route/direction tile work. Normal
  // production preserves the already-shipped output-identical memoization; the
  // diagnostic reference arm explicitly disables it to reconstruct the older
  // write-every-update behavior being measured.
  const staticSourceWrites = new Map();
  function setStaticSourceData(id, data) {
    const source = map.getSource(id);
    if (!source) return;
    const encoded = JSON.stringify(data);
    if (treatments.skipUnchangedOverlayUpdates) {
      if (staticSourceWrites.get(id) === encoded) return;
      source.setData(data);
      staticSourceWrites.set(id, encoded);
    } else {
      source.setData(data);
    }
    countStaticWrite(jsonByteCount(encoded));
  }

  // High-frequency location/cursor writes are measured separately. In the
  // treated arm they reuse the same unchanged-payload guard; in the diagnostic
  // reference arm they write on every update even when the payload is identical.
  const transientSourceWrites = new Map();
  function setTransientSourceData(id, data) {
    const source = map.getSource(id);
    if (!source) return;
    const encoded = JSON.stringify(data);
    if (treatments.skipUnchangedOverlayUpdates) {
      if (transientSourceWrites.get(id) === encoded) return;
      source.setData(data);
      transientSourceWrites.set(id, encoded);
    } else {
      source.setData(data);
    }
    countTransientWrite(jsonByteCount(encoded));
  }

  function syncOverlay() {
    if (!ready || !overlay) return;
    try { applyMapTheme(overlay.mapThemePalette); }
    catch (error) { console.warn('Offline map theme:', error); }
    const feature = (type, coordinates, properties = {}) =>
      ({type: 'Feature', geometry: {type, coordinates}, properties});
    const collection = features => ({type: 'FeatureCollection', features});
    setStaticSourceData('navigate-lines', collection((overlay.lines || []).map(line => feature('LineString', line.coordinates, {
      color: /^#[0-9a-f]{6}$/i.test(line.color) ? line.color : '#ce5f32', dashed: line.dashed
    }))));
    const inside = insidePack;
    setStaticSourceData('navigate-directions', collection((overlay.directions || [])
      .filter(anchor => validCoordinate(anchor.coordinates) && inside(anchor.coordinates) && Number.isFinite(anchor.bearing))
      .map(anchor => feature('Point', anchor.coordinates, {
        bearing: ((anchor.bearing % 360) + 360) % 360,
        visibilityTier: Number.isInteger(anchor.visibilityTier) && anchor.visibilityTier >= 0 && anchor.visibilityTier <= 3
          ? anchor.visibilityTier : 3,
        color: /^#[0-9a-f]{6}$/i.test(anchor.color) ? anchor.color : '#ce5f32'
      }))));
    const explorer = overlay.explorer || {};
    setStaticSourceData('explorer-routes', collection((explorer.lines || [])
      .filter(line => Array.isArray(line.coordinates) && line.coordinates.length > 1 && line.coordinates.every(validCoordinate))
      .map(line => feature('LineString', line.coordinates, {
        routeID: line.routeID,
        routeIDs: Array.isArray(line.routeIDs) ? line.routeIDs : [line.routeID],
        color: /^#[0-9a-f]{6}$/i.test(line.color) ? line.color : '#ce5f32',
        opacity: Number.isFinite(line.opacity) ? Math.max(0, Math.min(1, line.opacity)) : 0.52,
        emphasized: line.emphasized === true
      }))));
    const showsExactPreviewStart = (overlay.pins || []).some(pin => pin.icon === 'route-start-preview' && inside(pin.coordinates));
    setStaticSourceData('explorer-badges', collection((explorer.badges || [])
      .filter(badge => validCoordinate(badge.coordinate) && inside(badge.coordinate) &&
        (!showsExactPreviewStart || badge.emphasized !== true))
      .map(badge => feature('Point', badge.coordinate, {
        count: Number.isFinite(badge.count) ? Math.max(1, Math.min(99, Math.round(badge.count))) : 1,
        emphasized: badge.emphasized === true,
        routeIDs: Array.isArray(badge.routeIDs) ? badge.routeIDs : []
      }))));
    const images = {campsite: 'icon-campsite', water: 'icon-drinking-water',
      trailhead: 'icon-trailhead', viewpoint: 'icon-viewpoint'};
    setStaticSourceData('navigate-pins', collection((overlay.pins || []).filter(pin => inside(pin.coordinates))
      .map(pin => {
        if (routeStartKinds.some(([kind]) => kind === pin.icon)) {
          return feature('Point', pin.coordinates, {kind: pin.icon});
        }
        const properties = {kind: 'pin', name: pin.name, image: images[pin.icon] || ''};
        if (pin.selected === true) properties.selected = true;
        return feature('Point', pin.coordinates, properties);
      })));
    if (map.getSource('navigate-edit-points')) {
      setStaticSourceData('navigate-edit-points', collection((overlay.editPoints || [])
        .filter(point => validCoordinate(point.coordinates) && inside(point.coordinates))
        .map(point => feature('Point', point.coordinates, {
          label: typeof point.label === 'string' ? point.label : '',
          color: /^#[0-9a-f]{6}$/i.test(point.color) ? point.color : '#ce5f32',
          selected: point.selected === true
        }))));
    }
    setTransientSourceData('navigate-location', collection(overlay.location && inside(overlay.location)
      ? [feature('Point', overlay.location)] : []));
    setTransientSourceData('navigate-cursor', collection(validCoordinate(overlay.cursor) && inside(overlay.cursor)
      ? [feature('Point', overlay.cursor)] : []));
    const layers = overlay.layers ?? {labels: overlay.labels, contours: overlay.contours};
    const hidden = new Set(Object.entries(TrailMapCartography.layerGroups)
      .flatMap(([group, ids]) => layers[group] === false ? ids : []));
    for (const layer of map.getStyle().layers) {
      if (layer.id.startsWith('navigate-') || layer.id.startsWith('explorer-') || layer.id === 'offline-footprint-mask' || layer.type === 'background') continue;
      const visibility = hidden.has(layer.id) || (layer.type === 'symbol' && layers.labels === false)
        ? 'none' : 'visible';
      if ((map.getLayoutProperty(layer.id, 'visibility') || 'visible') !== visibility) {
        map.setLayoutProperty(layer.id, 'visibility', visibility);
      }
    }
  }

  async function start(config) {
    options = config;
    // Production Swift seeds false; diagnostics seed true. Direct JS harnesses
    // that predate the flag remain instrumented so their counters are visible.
    instrumentationEnabled = options.instrumentation !== false;
    elevationUnit = options.elevationUnit === 'm' ? 'm' : 'ft';
    appliedElevationUnit = elevationUnit;
    styleLoaded = false;
    // Conservative interior inset in both axes, separate from the exact visual mask.
    const {west, south, east, north} = options.bounds;
    const dx = (east - west) * 0.025, dy = (north - south) * 0.025;
    coverage = {west: west + dx, south: south + dy, east: east - dx, north: north - dy};
    const [header, assets] = await Promise.all([
      installProtocols(),
      options.cartography
        ? bytes({operation: 'resource', key: 'cartography'})
          .then(data => JSON.parse(new TextDecoder().decode(data)))
          .catch(() => ({}))
        : {}
    ]);
    minZoom = header.minZoom;
    maxZoom = header.maxZoom + 2;
    const midpoint = [(west + east) / 2, (south + north) / 2];
    // The style object constructed below bakes in whatever unit is current at
    // this instant; only later changes need runtime relayout.
    appliedElevationUnit = elevationUnit;
    map = new maplibregl.Map({
      container: 'map', style: style(assets), center: options.center ?? midpoint,
      zoom: clampZoom(options.zoom ?? minZoom), bearing: options.debugAB?.bearing ?? options.bearing ?? 0,
      ...(options.center ? {} : {
        bounds: [[west, south], [east, north]],
        fitBoundsOptions: {padding: regionPadding, bearing: options.bearing ?? 0}
      }),
      minZoom, maxZoom, maxPitch: pitchLimit, pitch: 0, renderWorldCopies: false,
      touchPitch: true, transformCameraUpdate: approveCamera, hash: false,
      attributionControl: false, pixelRatio: Math.min(devicePixelRatio, 2)
    });
    map.getCanvas().addEventListener('webglcontextlost', () => fail('Graphics context lost'), {once: true});
    map.on('click', event => {
      if (!ready || broken) return;
      try {
        const screen = event?.point;
        if (!screen) return;
        const distance = coordinate => {
          if (!validCoordinate(coordinate)) return Infinity;
          const projected = map.project(coordinate);
          const x = Array.isArray(projected) ? projected[0] : projected?.x;
          const y = Array.isArray(projected) ? projected[1] : projected?.y;
          if (!Number.isFinite(x) || !Number.isFinite(y)) return Infinity;
          return Math.hypot(x - screen.x, y - screen.y);
        };
        const lineDistance = coordinates => {
          if (!Array.isArray(coordinates) || coordinates.length < 2) return Infinity;
          const projected = coordinates.map(coordinate => {
            if (!validCoordinate(coordinate)) return null;
            const point = map.project(coordinate);
            const x = Array.isArray(point) ? point[0] : point?.x;
            const y = Array.isArray(point) ? point[1] : point?.y;
            return Number.isFinite(x) && Number.isFinite(y) ? {x, y} : null;
          }).filter(Boolean);
          if (projected.length < 2) return Infinity;
          let best = Infinity;
          for (let index = 1; index < projected.length; index += 1) {
            const first = projected[index - 1], second = projected[index];
            const dx = second.x - first.x, dy = second.y - first.y;
            const lengthSquared = dx * dx + dy * dy;
            const fraction = lengthSquared === 0 ? 0 : Math.max(0, Math.min(1,
              ((screen.x - first.x) * dx + (screen.y - first.y) * dy) / lengthSquared));
            best = Math.min(best, Math.hypot(screen.x - (first.x + dx * fraction), screen.y - (first.y + dy * fraction)));
          }
          return best;
        };
        const startPin = (overlay?.pins || []).find(pin => (pin.icon === 'route-start' || pin.icon === 'route-start-preview') && insidePack(pin.coordinates) && distance(pin.coordinates) <= 22);
        if (startPin) {
          bridge.postMessage({operation: 'explorerTap', startCoordinate: startPin.coordinates}).catch(() => {});
          return;
        }
        if (overlay?.explorer) {
          const badges = (overlay.explorer.badges || []).map(badge => ({badge, distance: distance(badge.coordinate)}))
            .filter(hit => hit.distance <= (hit.badge.count > 1 ? 30 : 26))
            .sort((a, b) => a.distance - b.distance);
          if (badges.length) {
            bridge.postMessage({operation: 'explorerTap', routeIDs: [], badgeRouteIDs: badges[0].badge.routeIDs || []}).catch(() => {});
            return;
          }
          const lineHits = new Map();
          for (const line of overlay.explorer.lines || []) {
            const d = lineDistance(line.coordinates);
            if (d > 20) continue;
            const owners = Array.isArray(line.routeIDs) && line.routeIDs.length ? line.routeIDs : [line.routeID];
            for (const routeID of owners) {
              lineHits.set(routeID, Math.min(lineHits.get(routeID) ?? Infinity, d));
            }
          }
          const routeIDs = [...lineHits.entries()].sort((a, b) => a[1] === b[1] ? a[0].localeCompare(b[0]) : a[1] - b[1]).map(hit => hit[0]);
          bridge.postMessage({operation: 'explorerTap', routeIDs, badgeRouteIDs: []}).catch(() => {});
          return;
        }
        if (!Array.isArray(overlay?.editPoints)) return;
        const nearest = rows => rows.reduce((best, row) => {
          const d = insidePack(row.coordinates) ? distance(row.coordinates) : Infinity;
          return d < best.distance ? {row, distance: d} : best;
        }, {row: null, distance: 24}).row;
        const hitPin = nearest(overlay.pins || []);
        const hitPoint = hitPin ? null : nearest(overlay.editPoints);
        let coordinate, marker;
        if (hitPin) {
          coordinate = hitPin.coordinates;
          marker = true;
        } else if (hitPoint) {
          coordinate = hitPoint.coordinates;
          marker = true;
        } else {
          const lon = event.lngLat?.lng, lat = event.lngLat?.lat;
          coordinate = [lon, lat];
          marker = false;
        }
        if (!validCoordinate(coordinate) || !insidePack(coordinate)) return;
        bridge.postMessage({operation: 'editTap', longitude: coordinate[0], latitude: coordinate[1], marker})
          .catch(() => {});
      } catch (error) { console.warn('Offline edit tap:', error); }
    });
    map.on('error', event => fail(event.error));
    map.on('move', queueReconcile);
    map.on('resize', () => {
      queueReconcile();
      queueCameraReport();
    });
    map.on('moveend', () => {
      queueReconcile();
      queueCameraReport();
    });
    // DEM tile arrival may alter camera elevation without a user camera event.
    // The stop-idle-map-checks experiment skips that per-frame check on a
    // settled flat map; every path that can introduce pitch or terrain still
    // reconciles through move/moveend/resize or the terrain-active cases here.
    map.on('render', () => {
      if (pendingMarkerStamp !== null) {
        const latency = monotonicNow() - pendingMarkerStamp;
        pendingMarkerStamp = null;
        countMarkerLatency(latency);
      }
      if (treatments.stopIdleMapChecks &&
          !(dropRequested || map.getTerrain() || map.isMoving() || map.touchPitch.isActive())) {
        return;
      }
      queueReconcile();
    });
    map.once('style.load', () => {
      try {
        if (broken) return;
        styleLoaded = true;
        applyElevationUnitLabels();
        ready = true;
        installDirectionChevron();
        installExplorerBadge();
        installRouteStartDiamond();
        syncOverlay();
        if (!startDebugTerrain()) flatten();
        queueCameraReport();
        void Promise.resolve().then(() => TrailMapCartography.loadIcons(map))
          .catch(error => console.warn('Offline map icons:', error));
      } catch (error) { fail(error); }
    });
  }

  function applyUpdate(payload) {
    overlay = payload;
    const locationKey = JSON.stringify(payload && payload.location || null);
    if (locationKey !== lastAppliedLocationKey) {
      lastAppliedLocationKey = locationKey;
      if (ready && !broken) pendingMarkerStamp = monotonicNow();
    }
    if (treatments.combineRedundantMapUpdates) {
      // Collapse bursts of same-turn updates into one sync. A microtask — never
      // a frame — applies the final payload before the next frame. Production
      // updates usually arrive one bridge call at a time, so the expected effect
      // of this treatment is small; the experiment exists to measure that cost
      // honestly rather than assume a large win.
      if (!overlaySyncQueued) {
        overlaySyncQueued = true;
        queueMicrotask(() => { overlaySyncQueued = false; syncOverlay(); });
      }
    } else {
      syncOverlay();
    }
    maybePushMetrics();
  }

  window.navigationTerrain = {
    start: config => start(config).catch(fail),
    update: payload => applyUpdate(payload),
    setElevationUnit: unit => {
      if (broken || (unit !== 'ft' && unit !== 'm') || unit === elevationUnit) return;
      elevationUnit = unit;
      if (!styleLoaded) return;
      try { applyElevationUnitLabels(); }
      catch (error) { console.warn('Offline elevation unit update:', error); }
    },
    setTreatment: (name, enabled, epoch) => {
      const key = treatmentKeys[name];
      if (!key) throw new Error(`Unknown navigation terrain treatment: ${name}`);
      if (typeof epoch === 'number') {
        if (epoch < treatmentEpoch) return treatmentSnapshot();
        treatmentEpoch = epoch;
      }
      const next = !!enabled;
      const changed = treatments[key] !== next;
      treatments[key] = next;
      if (changed && key === 'skipUnchangedOverlayUpdates') {
        // Reference blocks do not maintain the memoization caches. Clearing on
        // a transition makes the first treated write authoritative instead of
        // trusting a stale value that the reference arm may have overwritten.
        staticSourceWrites.clear();
        transientSourceWrites.clear();
      }
      return treatmentSnapshot();
    },
    resetTreatments: epoch => {
      if (typeof epoch === 'number') {
        if (epoch < treatmentEpoch) return treatmentSnapshot();
        treatmentEpoch = epoch;
      }
      for (const key of Object.values(treatmentKeys)) treatments[key] = false;
      staticSourceWrites.clear();
      transientSourceWrites.clear();
      return treatmentSnapshot();
    },
    treatmentState: () => treatmentSnapshot(),
    command: command => {
      if (!ready || broken) return;
      try {
        switch (command?.action) {
        case 'toggle': toggleTerrain(); break;
        case 'north': map.jumpTo({bearing: 0}); break;
        case 'region': frameRegion(); break;
        case 'focus': focus(command.coordinate, command.metersPerPoint); break;
        case 'frame': frameRoute(command.coordinates, command.bottomInset); break;
        }
      } catch (error) { fail(error); }
    }
  };
})();
