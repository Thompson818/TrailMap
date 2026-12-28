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
      bridge.postMessage({operation: 'camera', longitude, latitude, zoom, bearing, metersPerPoint}).catch(() => {});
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
    type: 'raster-dem', url: `pmtiles://trailmap-${name}`, encoding: 'terrarium', tileSize: 256,
    attribution: 'Elevation © USGS 3DEP / Mapzen Terrarium'
  });

  function navigationLayers() {
    function routeLine(id, dashed, width, color) {
      return {id, type: 'line', source: 'navigate-lines', filter: ['==', ['get', 'dashed'], dashed],
        layout: {'line-cap': 'round', 'line-join': 'round'},
        paint: {'line-width': width, 'line-color': color, ...(dashed ? {'line-dasharray': [2, 2]} : {})}};
    }
    return [
      routeLine('navigate-line-outline', false, 7, '#1b2025'),
      routeLine('navigate-line-dashed-outline', true, 7, '#1b2025'),
      routeLine('navigate-line-fill', false, 4, ['get', 'color']),
      routeLine('navigate-line-dashed-fill', true, 4, ['get', 'color']),
      {id: 'navigate-pin-dot', type: 'circle', source: 'navigate-pins',
        paint: {'circle-radius': 6, 'circle-color': '#d96a42', 'circle-stroke-color': '#ffffff',
          'circle-stroke-width': 1.5, 'circle-pitch-alignment': 'map'}},
      {id: 'navigate-pin-icon', type: 'symbol', source: 'navigate-pins',
        layout: {'icon-image': ['get', 'image'], 'icon-size': 0.85, 'icon-offset': [0, -15], 'icon-allow-overlap': true,
          'text-font': ['Noto Sans Regular'], 'text-field': ['get', 'name'], 'text-size': 12,
          'text-offset': [0, 0.75], 'text-anchor': 'top', 'text-optional': true},
        paint: {'text-color': '#ffffff', 'text-halo-color': '#1b2025', 'text-halo-width': 1.5}},
      {id: 'navigate-location', type: 'circle', source: 'navigate-location',
        paint: {'circle-radius': 7, 'circle-color': '#3389ff', 'circle-stroke-color': '#ffffff',
          'circle-stroke-width': 2.5, 'circle-pitch-alignment': 'map'}},
      {id: 'navigate-cursor', type: 'circle', source: 'navigate-cursor',
        paint: {'circle-radius': 9, 'circle-color': '#ffffff', 'circle-stroke-color': '#20242a',
          'circle-stroke-width': 2.5}}
    ];
  }

  function style(assets) {
    const sources = {
      'region-base': {type: 'vector', url: 'pmtiles://trailmap-base',
        attribution: options.region === 'tahoe'
          ? 'Map data © OpenStreetMap contributors · Boundaries © USGS PAD-US · Federal names/water © USGS GNIS/NHD'
          : 'Map data © OpenStreetMap contributors'},
      'region-terrain': dem('hillshade'),
      [meshID]: dem('mesh'),
      'cartography-trails': {type: 'geojson', data: assets.trails || empty, tolerance: 0.15, buffer: 192},
      'cartography-boundaries': {type: 'geojson', data: assets.boundaries || empty, tolerance: 0.15, buffer: 192,
        attribution: 'Boundaries © USGS PAD-US · USDA Forest Service · National Park Service · OpenStreetMap contributors'},
      'offline-footprint': {type: 'geojson', data: TrailMapCartography.mask(options.bounds)},
      'navigate-lines': {type: 'geojson', data: empty},
      'navigate-pins': {type: 'geojson', data: empty},
      'navigate-location': {type: 'geojson', data: empty},
      'navigate-cursor': {type: 'geojson', data: empty}
    };
    if (options.contours) {
      sources['region-contours'] = {type: 'vector', url: 'pmtiles://trailmap-contours', attribution: 'Elevation © USGS 3DEP / Mapzen Terrarium'};
    }
    const layers = TrailMapCartography.layers(options.region).filter(layer => sources[layer.source]);
    if (assets.peaks?.type === 'FeatureCollection' && assets.peaks.features?.length) {
      // Dense vector tiles can drop peaks entirely at planning zooms.
      sources['cartography-peaks'] = {type: 'geojson', data: assets.peaks};
      for (const layer of layers) {
        if (!TrailMapCartography.layerGroups.peaks.includes(layer.id)) continue;
        layer.source = 'cartography-peaks';
        delete layer['source-layer'];
        layer.layout['symbol-sort-key'] = ['-', 0, ['to-number', ['get', 'ele'], 0]];
      }
    }
    return {
      version: 8,
      glyphs: 'trailglyph://{fontstack}/{range}.pbf',
      sources,
      layers: [
        {id: 'background', type: 'background', paint: {'background-color': TrailMapCartography.background}},
        ...layers,
        {id: 'offline-footprint-mask', type: 'fill', source: 'offline-footprint',
          paint: {'fill-color': TrailMapCartography.background, 'fill-opacity': 1, 'fill-antialias': false}},
        ...navigationLayers()
      ]
    };
  }

  function whollyInside(bounds) {
    return bounds.getWest() >= coverage.west && bounds.getEast() <= coverage.east &&
      bounds.getSouth() >= coverage.south && bounds.getNorth() <= coverage.north;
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

  function syncOverlay() {
    if (!ready || !overlay) return;
    const feature = (type, coordinates, properties = {}) =>
      ({type: 'Feature', geometry: {type, coordinates}, properties});
    const collection = features => ({type: 'FeatureCollection', features});
    map.getSource('navigate-lines').setData(collection(overlay.lines.map(line => feature('LineString', line.coordinates, {
      color: /^#[0-9a-f]{6}$/i.test(line.color) ? line.color : '#ce5f32', dashed: line.dashed
    }))));
    const {west, south, east, north} = options.bounds;
    const inside = ([lon, lat]) => lon >= west && lon <= east && lat >= south && lat <= north;
    const images = {campsite: 'icon-campsite', water: 'icon-drinking-water',
      trailhead: 'icon-trailhead', viewpoint: 'icon-viewpoint'};
    map.getSource('navigate-pins').setData(collection(overlay.pins.filter(pin => inside(pin.coordinates))
      .map(pin => feature('Point', pin.coordinates, {name: pin.name, image: images[pin.icon] || ''}))));
    map.getSource('navigate-location').setData(collection(overlay.location && inside(overlay.location)
      ? [feature('Point', overlay.location)] : []));
    map.getSource('navigate-cursor').setData(collection(validCoordinate(overlay.cursor) && inside(overlay.cursor)
      ? [feature('Point', overlay.cursor)] : []));
    const layers = overlay.layers ?? {labels: overlay.labels, contours: overlay.contours};
    const hidden = new Set(Object.entries(TrailMapCartography.layerGroups)
      .flatMap(([group, ids]) => layers[group] === false ? ids : []));
    for (const layer of map.getStyle().layers) {
      if (layer.id.startsWith('navigate-') || layer.id === 'offline-footprint-mask' || layer.type === 'background') continue;
      const visibility = hidden.has(layer.id) || (layer.type === 'symbol' && layers.labels === false)
        ? 'none' : 'visible';
      if ((map.getLayoutProperty(layer.id, 'visibility') || 'visible') !== visibility) {
        map.setLayoutProperty(layer.id, 'visibility', visibility);
      }
    }
  }

  async function start(config) {
    options = config;
    // Conservative interior inset in both axes, separate from the exact visual mask.
    const {west, south, east, north} = options.bounds;
    const dx = (east - west) * 0.025, dy = (north - south) * 0.025;
    coverage = {west: west + dx, south: south + dy, east: east - dx, north: north - dy};
    const [header, assets] = await Promise.all([
      installProtocols(),
      options.cartography
        ? bytes({operation: 'resource', key: 'cartography'}).then(data => JSON.parse(new TextDecoder().decode(data)))
        : {}
    ]);
    minZoom = header.minZoom;
    maxZoom = header.maxZoom + 2;
    const midpoint = [(west + east) / 2, (south + north) / 2];
    map = new maplibregl.Map({
      container: 'map', style: style(assets), center: options.center ?? midpoint,
      zoom: clampZoom(options.zoom ?? minZoom), bearing: options.bearing ?? 0,
      ...(options.center ? {} : {
        bounds: [[west, south], [east, north]],
        fitBoundsOptions: {padding: regionPadding, bearing: options.bearing ?? 0}
      }),
      minZoom, maxZoom, maxPitch: pitchLimit, pitch: 0, renderWorldCopies: false,
      touchPitch: true, transformCameraUpdate: approveCamera, hash: false,
      attributionControl: false, pixelRatio: Math.min(devicePixelRatio, 2)
    });
    map.getCanvas().addEventListener('webglcontextlost', () => fail('Graphics context lost'), {once: true});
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
    map.on('render', queueReconcile);
    map.once('style.load', () => {
      try {
        if (broken) return;
        ready = true;
        syncOverlay();
        flatten();
        queueCameraReport();
        void Promise.resolve().then(() => TrailMapCartography.loadIcons(map))
          .catch(error => console.warn('Offline map icons:', error));
      } catch (error) { fail(error); }
    });
  }

  window.navigationTerrain = {
    start: config => start(config).catch(fail),
    update: payload => { overlay = payload; syncOverlay(); },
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
