// Run from the project root with Node or the macOS JavaScriptCore shell.
(() => {
  'use strict';
  const assert = (condition, message) => { if (!condition) throw new Error(message); };
  const near = (a, b) => Math.abs(a - b) < 1e-8;
  const ramp = stops => ['interpolate', ['linear'], ['zoom'], ...stops];
  const flush = async () => { for (let i = 0; i < 20; ++i) await Promise.resolve(); };
  const log = typeof print === 'function' ? print : console.log;
  const utf8Length = value => {
    let length = 0;
    for (const char of value) {
      const code = char.codePointAt(0);
      length += code < 0x80 ? 1 : code < 0x800 ? 2 : code < 0x10000 ? 3 : 4;
    }
    return length;
  };
  const messages = [];
  const scheduledTimers = [];
  globalThis.setTimeout = (callback, delay) => {
    const timer = {callback, delay, fired: false};
    scheduledTimers.push(timer);
    return timer;
  };
  globalThis.clearTimeout = timer => { if (timer) timer.cancelled = true; };
  const fireScheduledTimers = () => {
    for (const timer of scheduledTimers.splice(0)) {
      if (!timer.cancelled && !timer.fired) {
        timer.fired = true;
        timer.callback();
      }
    }
  };
  const bounds = {west: -10, south: -10, east: 10, north: 10};
  const lngLat = ([lng, lat]) => ({lng, lat, wrap() { return this; }});
  let map;

  class Transform {
    constructor() {
      Object.assign(this, {pitch: 0, elevation: 0, zoom: 8, bearing: 0, center: lngLat([0, 0])});
    }
    clone() { return Object.assign(new Transform(), this); }
    setElevation(value) { this.elevation = value; }
    setMinElevationForCurrentTile() {}
    setPitch(value) { this.pitch = value; }
    setZoom(value) { this.zoom = value; }
    setCenter(value) { this.center = value; }
    getBounds() {
      const half = 8 / 2 ** (this.zoom - 5) + this.pitch / 10 + this.elevation;
      const {lng, lat} = this.center;
      return {getWest: () => lng - half, getSouth: () => lat - half,
        getEast: () => lng + half, getNorth: () => lat + half};
    }
  }

  class StubMap {
    constructor(options) {
      map = this;
      this.options = options;
      this.transform = new Transform();
      this.handlers = {};
      this.requested = null;
      this.terrain = null;
      this.jumps = 0;
      this.attachments = 0;
      this.moving = false;
      this.tilting = false;
      this.sources = {};
      this.images = {};
      this.visibility = {};
      this.layoutWrites = [];
      this.layoutUpdates = {};
      this.paintWrites = [];
      this.zoomRanges = {};
      this.paint = {};
      for (const layer of options.style.layers) {
        if (layer.paint) this.paint[layer.id] = {...layer.paint};
      }
      this.touchPitch = {isActive: () => this.tilting};
      for (const id of Object.keys(options.style.sources)) {
        this.sources[id] = {writes: 0, setData(data) { this.data = data; this.writes += 1; }};
      }
    }
    on(event, listener) { (this.handlers[event] ??= []).push(listener); }
    once(event, listener) { this.on(event, listener); }
    fire(event) { for (const listener of this.handlers[event] ?? []) listener(); }
    getCanvas() { return {addEventListener() {}}; }
    getContainer() { return {clientWidth: 360, clientHeight: 600}; }
    getTerrain() { return this.terrain; }
    setTerrain(value) {
      this.terrain = value;
      if (value) ++this.attachments;
      else this.transform.elevation = 0;
    }
    getPitch() { return this.transform.pitch; }
    getZoom() { return this.transform.zoom; }
    getCenter() { return this.transform.center; }
    getBearing() { return this.transform.bearing; }
    getStyle() { return this.options.style; }
    getSource(id) { return this.sources[id]; }
    hasImage(id) { return id in this.images; }
    addImage(id, image, options) { this.images[id] = {image, options}; }
    getLayoutProperty(id) { return this.visibility[id]; }
    setLayoutProperty(id, property, value) {
      this.layoutWrites.push({id, property, value});
      if (property === 'visibility') this.visibility[id] = value;
      else this.layoutUpdates[id] = value;
    }
    getLayer(id) { return this.options.style.layers.find(layer => layer.id === id); }
    getPaintProperty(id, property) { return this.paint[id]?.[property]; }
    setPaintProperty(id, property, value) {
      this.paintWrites.push({id, property, value});
      (this.paint[id] ??= {});
      if (value === null || value === undefined) delete this.paint[id][property];
      else this.paint[id][property] = value;
    }
    setLayerZoomRange(id, min, max) {
      this.zoomRanges[id] = [min, max];
      Object.assign(this.getLayer(id), {minzoom: min, maxzoom: max});
    }
    unproject() { return {distanceTo: () => 72}; }
    isMoving() { return this.moving; }
    stop() {
      if (!this.moving) return;
      this.tilting = false;
      this.settle();
    }
    settle() {
      this.moving = false;
      this.requested = null;
      this.fire('moveend');
    }
    step(camera, tilt = false) {
      this.moving = true;
      this.tilting = tilt;
      this.apply(camera);
      this.fire('move');
      this.fire('render');
    }
    apply({center, ...camera}) {
      const requested = (this.requested ?? this.transform).clone();
      Object.assign(requested, camera);
      if (center) requested.setCenter(Array.isArray(center) ? lngLat(center) : center);
      this.requested = requested;
      this.transform = Object.assign(requested.clone(), this.options.transformCameraUpdate(requested.clone()));
    }
    jumpTo(camera) {
      ++this.jumps;
      this.stop();
      this.apply(camera);
      this.fire('move');
      this.settle();
    }
    easeTo(camera) {
      this.lastEase = camera;
      this.apply(camera);
      this.fire('move');
      this.settle();
    }
    project(coordinate) {
      return {x: 180 + coordinate[0] * 10000, y: 300 - coordinate[1] * 10000};
    }
    cameraForBounds(box, options) {
      this.lastFit = {box, options};
      return {center: box[0], zoom: options.maxZoom ?? 5, bearing: options.bearing};
    }
  }

  if (!globalThis.queueMicrotask) globalThis.queueMicrotask = callback => Promise.resolve().then(callback);
  globalThis.devicePixelRatio = 2;
  globalThis.Image = class {
    set src(value) {
      this.url = value;
      this.onload?.();
    }
  };
  globalThis.window = {webkit: {messageHandlers: {terrainOffline: {
    postMessage: async message => { messages.push(message); }
  }}}};
  globalThis.maplibregl = {Map: StubMap, LngLat: {convert: lngLat}, addProtocol() {}};
  globalThis.pmtiles = {Protocol: class { add() {} }, PMTiles: class {
    async getHeader() { return {minZoom: 4, maxZoom: 14}; }
  }};
  let iconsStarted = false;
  let cartographyOptions = null;
  const nestedOpacity = ['case', true, ramp([10, 0, 11, 1]), 0.5];
  globalThis.TrailMapCartography = {
    mask: () => ({}), loadIcons: () => {
      iconsStarted = true;
      return new Promise(() => {}); // Deliberately never resolves.
    },
    layers: (region, options) => {
      cartographyOptions = {region, ...options};
      return [{id: 'base-trail', type: 'line', source: 'region-base'},
        {id: 'base-label', type: 'symbol', source: 'region-base'},
        {id: 'contour-labels-index', type: 'symbol', source: 'region-contours', minzoom: 11, maxzoom: 17,
          layout: {'text-field': ['contour', options.elevationUnit]}, paint: {'text-opacity': 0.9}},
        {id: 'peak-symbols-elevation', type: 'symbol', source: 'region-base'},
        {id: 'water-fill', type: 'fill', source: 'region-base', paint: {'fill-color': '#224455'}},
        {id: 'road-local', type: 'line', source: 'region-base', paint: {'line-color': '#aeb8ba', 'line-opacity': 0.95}},
        {id: 'road-local-casing', type: 'line', source: 'region-base', paint: {'line-color': '#171b1e', 'line-opacity': 0.82}},
        {id: 'road-service', type: 'line', source: 'region-base', paint: {'line-color': '#87959a', 'line-opacity': 0.95}},
        {id: 'road-minor', type: 'line', source: 'region-base', paint: {'line-color': '#c8c0ab', 'line-opacity': 0.95}},
        {id: 'road-major', type: 'line', source: 'region-base', paint: {'line-color': '#ddc98f', 'line-opacity': 0.9}},
        {id: 'path-track', type: 'line', source: 'region-base', paint: {'line-color': '#b8894e'}},
        {id: 'town-range-labels', type: 'symbol', source: 'region-base', minzoom: 8, maxzoom: 24,
          layout: {'text-field': ['get', 'name']},
          paint: {'text-color': '#e8e4da', 'text-halo-color': '#20242a', 'text-opacity': 0.7}},
        {id: 'place-labels-services', type: 'symbol', source: 'region-base', minzoom: 11,
          layout: {'text-field': ['get', 'name']}, paint: {'text-opacity': nestedOpacity}},
        {id: 'place-labels-landforms', type: 'symbol', source: 'region-base', minzoom: 11,
          layout: {'text-field': ['get', 'name']}, paint: {'text-opacity': ramp([11, 0.8])}},
        {id: 'poi-icons-access', type: 'symbol', source: 'region-base', minzoom: 12,
          layout: {'icon-image': 'parking'}, paint: {'icon-opacity': ramp([12.5, 0, 13.5, 1])}},
        {id: 'peak-symbols', type: 'symbol', source: 'region-base', minzoom: 9.7, maxzoom: 13,
          layout: {'icon-image': 'peak'}, paint: {'icon-opacity': 0.8}},
        {id: 'path-walk', type: 'line', source: 'region-base', paint: {'line-color': '#d0a05c'}},
        {id: 'contours-index', type: 'line', source: 'region-contours', minzoom: 10, maxzoom: 16,
          paint: {'line-color': '#beb08e', 'line-opacity': 0.5}},
        {id: 'hillshade', type: 'hillshade', source: 'region-terrain',
          paint: {'hillshade-highlight-color': '#e1dccc', 'hillshade-shadow-color': '#1c2126',
            'hillshade-exaggeration': 0.45}},
        {id: 'trail-labels-z14', type: 'symbol', source: 'region-base', minzoom: 9.7, maxzoom: 14,
          layout: {'text-field': ['get', 'name']},
          paint: {'text-color': '#f4d7a5', 'text-halo-color': '#20242a', 'text-opacity': ramp([10, 0, 11, 0.8])}}];
    },
    layerGroups: {trails: ['base-trail'], contours: ['contours-index', 'contour-labels-index']},
    contourElevationField: unit => ['contour', unit],
    peakElevationField: unit => ['peak', unit],
    elevationLabelFields: unit => ({contour: ['contour', unit], peak: ['peak', unit]})
  };
  if (typeof require === 'function') require('../TrailMap/navigation-terrain.js');
  else load('TrailMap/navigation-terrain.js');

  async function run() {
    const api = window.navigationTerrain;
    await api.start({bounds, contours: true, elevationUnit: 'ft', instrumentation: true, editing: true});
    assert(cartographyOptions && cartographyOptions.elevationUnit === 'ft',
      'start seeds the display elevation unit into shared cartography');
    assert(map.options.touchPitch && map.options.pitch === 0, 'starts flat with touch pitch enabled');
    assert(map.options.bounds[0][0] === bounds.west && !map.getTerrain(), 'initial fit uses advertised bounds and no mesh');
    api.update({lines: [], pins: [], cursor: [1, 2]});
    assert(!map.sources['navigate-cursor'].data, 'overlay waits for the style');
    // A coordinator update can arrive after start() resolves but before the
    // style exists. It must be deferred and applied when style.load fires.
    api.setElevationUnit('m');
    map.fire('style.load');
    await flush();
    assert(map.layoutWrites.slice(0, 2).every(write => write.property === 'text-field' && write.value[1] === 'm'),
      'a pre-style elevation-unit update is applied when the style loads');
    assert(iconsStarted && messages.some(m => m.operation === 'status' && m.value === 'flat'),
      'style load publishes flat status while icons are still pending');
    assert(map.sources['navigate-cursor'].data.features.length === 1 &&
      messages.some(m => m.operation === 'camera'), 'style load syncs the overlay and reports the camera');
    const beforeNorth = map.jumps;
    api.command({action: 'north'});
    assert(map.jumps === beforeNorth + 1, 'camera commands work before icons or the first full render');
    map.step({bearing: 27});
    map.settle();
    await flush();
    assert(map.getBearing() === 27 && !map.getTerrain(), 'bearing-only rotation does not attach mesh');

    map.step({pitch: 11}, true);
    await flush();
    assert(!map.getTerrain(), '11 degrees alone does not engage');
    map.step({pitch: 12}, true);
    await flush();
    assert(map.getTerrain() && map.attachments === 1, '12-degree safe tilt attaches terrain');
    map.step({pitch: 5}, true);
    await flush();
    assert(map.getTerrain(), 'low pitch does not detach during ongoing tilt');
    map.tilting = false;
    map.settle();
    await flush();
    assert(!map.getTerrain() && map.getPitch() === 0 && map.getBearing() === 27, 'settled low pitch flattens without changing bearing');

    const beforeEdge = map.jumps;
    map.step({center: [9, 0], pitch: 4}, true);
    await flush();
    assert(map.getPitch() === 0 && !map.getTerrain(), 'unsafe prospective terrain entry does not transiently render sub-engagement pitch');
    map.tilting = false;
    map.settle();
    await flush();
    map.step({center: [9, 0], pitch: 20}, true);
    await flush();
    assert(map.getPitch() === 0 && !map.getTerrain(), 'out-of-coverage tilt is immediately clamped without mesh');
    map.step({center: [0, 0], pitch: 40}, true);
    await flush();
    assert(map.getPitch() === 0 && !map.getTerrain() && map.jumps === beforeEdge, 'same rejected tilt remains blocked even back in coverage, with no jumps');
    map.tilting = false;
    map.step({pitch: 39});
    await flush();
    assert(map.getPitch() === 0 && !map.getTerrain(), 'rejected tilt does not activate during inertia');
    map.settle();
    await flush();
    map.step({pitch: 19}, true);
    await flush();
    assert(map.getTerrain(), 'fresh safe tilt can activate');
    map.step({center: [9, 0]}, true);
    await flush();
    assert(!map.getTerrain() && map.getPitch() === 0 && map.getCenter().lng === 9, 'active mesh drops at edge but preserves new center');
    map.tilting = false;
    map.settle();
    await flush();
    api.command({action: 'toggle'});
    assert(messages.some(m => m.operation === 'notice' && m.value.startsWith('Zoom in')), 'unsafe button sends actionable notice');

    map.step({center: [5, 0], zoom: 7});
    map.settle();
    await flush();
    assert(!map.getTerrain(), 'later pan and zoom do not auto-enable');
    api.command({action: 'toggle'});
    await flush();
    assert(map.getTerrain() && map.lastEase.pitch === 18 && map.lastEase.duration === 220 &&
      !map.lastEase.essential && map.getCenter().lng === 5, 'button picks the first safe pitch with a nonessential ease and no recenter');
    api.command({action: 'north'});
    await flush();
    assert(map.getBearing() === 0 && map.getPitch() === 18 && map.getTerrain(), 'north changes only bearing in a safe viewport');
    api.command({action: 'focus', coordinate: [0, 0], metersPerPoint: 300});
    await flush();
    assert(map.getTerrain() && near(map.getZoom(), Math.log2(40_075_016.686 / (512 * 300))), 'safe focus preserves mesh at computed scale');
    const framedMesh = map.getTerrain();
    const framedPitch = map.getPitch();
    api.command({action: 'frame', coordinates: [[1, 2], [2, 3]], bottomInset: 200});
    await flush();
    assert(map.getTerrain() === framedMesh && map.getPitch() === framedPitch && map.getCenter().lng === 1,
      'safe route fit preserves the active mesh and pitch at the fitted center');
    const beforeDem = map.jumps;
    map.transform.setElevation(10);
    map.fire('render');
    await flush();
    map.fire('render');
    await flush();
    assert(!map.getTerrain() && map.getPitch() === 0 && map.jumps === beforeDem + 1,
      'an unsafe DEM change flattens once without recurring render corrections');
    api.command({action: 'toggle'});
    assert(map.getTerrain(), 'button can activate again after DEM guard');
    map.step({bearing: 27});
    map.settle();
    await flush();
    const exitCenter = map.getCenter();
    const exitBearing = map.getBearing();
    api.command({action: 'toggle'});
    await flush();
    assert(map.lastEase.pitch === 0 && map.lastEase.duration === 220 && !map.lastEase.essential &&
      !map.getTerrain() && map.getPitch() === 0, 'button exit eases to flat and detaches on settle');
    assert(map.getCenter().lng === exitCenter.lng && map.getCenter().lat === exitCenter.lat &&
      map.getBearing() === exitBearing, 'button exit preserves center and bearing');
    api.command({action: 'frame', coordinates: [[0, 0]], bottomInset: 490});
    assert(near(map.getZoom(), Math.log2(40_075_016.686 / (512 * 6.096))), 'singleton frame honors 2,000 ft scale cap');
    assert(map.lastFit.options.padding.bottom === 479 && map.lastFit.options.padding.top === 120 &&
      map.lastFit.options.padding.left === 48 && map.lastFit.options.padding.right === 100, 'route fit uses bounded padding');
    api.command({action: 'region'});
    assert(map.lastFit.box[1][0] === bounds.east && !map.getTerrain(), 'region command uses advertised bounds without attaching mesh');

    api.update({lines: [], pins: [], cursor: [1, 2], layers: {labels: false, trails: false}});
    assert(map.sources['navigate-cursor'].data.features[0].geometry.coordinates[1] === 2, 'profile cursor remains visible');
    assert(map.visibility['base-trail'] === 'none' && map.visibility['base-label'] === 'none' &&
      map.visibility['navigate-pin-icon'] === undefined && map.visibility['offline-footprint-mask'] === undefined,
    'cartographic switches do not hide navigation symbols or footprint');

    // Direction contract evidence: ordered point anchors carry local bearings,
    // so eastbound and westbound/reverse anchors remain distinct instead of
    // depending on engine-specific line-symbol ordering or upright flipping.
    const directionAnchors = [
      {coordinates: [0, 0], bearing: 90, color: '#ce5f32', visibilityTier: 0},
      {coordinates: [0.001, 0], bearing: 270, color: '#ce5f32', visibilityTier: 3}
    ];
    api.update({lines: [], pins: [], directions: directionAnchors, cursor: [1, 2], location: [0, 0],
      layers: {labels: false, trails: false}});
    const directionFeatures = map.sources['navigate-directions'].data.features;
    assert(directionFeatures.length === 2 && directionFeatures[0].properties.bearing === 90 &&
      directionFeatures[1].properties.bearing === 270 && directionFeatures[0].properties.visibilityTier === 0 &&
      directionFeatures[1].properties.visibilityTier === 3,
    'forward/east and reverse/west direction anchors keep bearings and visibility tiers');
    const directionLayer = map.getStyle().layers.find(layer => layer.id === 'navigate-direction-arrows');
    assert(directionLayer && directionLayer.minzoom === 9.2 &&
      directionLayer.layout['icon-rotate'][0] === 'get' && directionLayer.layout['icon-rotate'][1] === 'bearing' &&
      directionLayer.layout['icon-rotation-alignment'] === 'map' &&
      directionLayer.layout['icon-pitch-alignment'] === 'map' &&
      directionLayer.layout['icon-allow-overlap'] === true &&
      directionLayer.layout['icon-ignore-placement'] === true,
    'direction symbols are map-aligned under rotation and pitch without consuming label placement');
    assert(JSON.stringify(directionLayer.paint['icon-opacity']) === JSON.stringify(['interpolate', ['linear'], ['zoom'],
        9.2, 0,
        9.9, ['case', ['<=', ['get', 'visibilityTier'], 0], 0.94, 0],
        11.5, ['case', ['<=', ['get', 'visibilityTier'], 0], 0.94, 0],
        12.1, ['case', ['<=', ['get', 'visibilityTier'], 1], 0.94, 0],
        12.8, ['case', ['<=', ['get', 'visibilityTier'], 1], 0.94, 0],
        13.4, ['case', ['<=', ['get', 'visibilityTier'], 2], 0.94, 0],
        14.0, ['case', ['<=', ['get', 'visibilityTier'], 2], 0.94, 0],
        14.6, 0.94]),
      'direction symbols reveal sparser alternating anchor tiers before full density');
    const layerIDs = map.getStyle().layers.map(layer => layer.id);
    assert(layerIDs.indexOf('navigate-direction-arrows') > layerIDs.indexOf('navigate-line-fill') &&
      layerIDs.indexOf('navigate-direction-arrows') < layerIDs.indexOf('base-label') &&
      layerIDs.indexOf('base-label') < layerIDs.indexOf('offline-footprint-mask') &&
      layerIDs.indexOf('offline-footprint-mask') < layerIDs.indexOf('navigate-pin-dot'),
    'direction arrows preserve the route-label-footprint-marker layer band');
    let directionWrites = map.sources['navigate-directions'].writes;
    let lineWrites = map.sources['navigate-lines'].writes;
    api.update({lines: [], pins: [], directions: directionAnchors, cursor: [1, 2], location: [0.002, 0],
      layers: {labels: false, trails: false}});
    assert(map.sources['navigate-directions'].writes === directionWrites &&
      map.sources['navigate-lines'].writes === lineWrites,
    'GPS-only overlay updates do not resend static direction or route sources');
    assert(messages.some(m => m.operation === 'camera' && m.metersPerPoint === 3), 'camera is reported to bridge');
    assert(!messages.some(m => m.value === 'failed'), 'renderer remains healthy');

    // Route starts keep their exact coordinates, but never use the generic
    // pin dot/icon/text or the transient blue GPS path.
    const previewStart = {coordinates: [0.003, 0], name: 'Preview', icon: 'route-start-preview'};
    const selectedStart = {coordinates: [0.004, 0], name: 'Selected', icon: 'route-start'};
    const camp = {coordinates: [0.005, 0], name: 'Camp', icon: 'campsite'};
    const locationSource = map.sources['navigate-location'];
    const pinSource = map.sources['navigate-pins'];
    const unchangedLocationWrites = locationSource.writes;
    const withStarts = {lines: [], pins: [previewStart, selectedStart, camp], location: [0.002, 0],
      layers: {labels: false, trails: false}};
    api.update(withStarts);
    const matchingPins = layer => {
      const [operator, [getter, property], expected] = layer.filter;
      assert(operator === '==' && getter === 'get' && property === 'kind', 'pin layers select one marker kind');
      return pinSource.data.features.filter(feature => feature.properties[property] === expected);
    };
    const previewLayer = map.getLayer('navigate-route-start-preview');
    const selectedLayer = map.getLayer('navigate-route-start');
    for (const [layer, pin, size] of [[previewLayer, previewStart, 0.75], [selectedLayer, selectedStart, 1]]) {
      const matching = matchingPins(layer);
      assert(layer.type === 'symbol' && layer.source === 'navigate-pins' &&
        layer.layout['icon-image'] === 'navigate-route-start-diamond' && layer.layout['icon-size'] === size &&
        !layer.layout['icon-offset'] && !layer.layout['text-field'] &&
        matching.length === 1 && JSON.stringify(matching[0].geometry.coordinates) === JSON.stringify(pin.coordinates),
      'each route start uses a compact centered diamond symbol at its own coordinate');
    }
    const sprite = map.images['navigate-route-start-diamond'];
    const svg = decodeURIComponent(sprite.image.url.split(',')[1]);
    assert(sprite.options.pixelRatio === 3 && svg.includes('viewBox="0 0 16 16"') &&
      svg.includes('M8 1.25 L14.75 8 L8 14.75 L1.25 8 Z') &&
      svg.includes('fill="#F2B541" stroke="#382819"'),
    'route diamond sprite is amber with a dark outline and 12/16px display sizes');
    for (const id of ['navigate-pin-dot', 'navigate-pin-icon']) {
      const matching = matchingPins(map.getLayer(id));
      assert(matching.length === 1 && matching[0].properties.image === 'icon-campsite',
        'only the standard POI uses the generic pin layers');
    }
    const locationLayer = map.getLayer('navigate-location');
    assert(locationLayer.type === 'circle' && locationLayer.source === 'navigate-location' &&
      locationLayer.paint['circle-color'] === '#3389ff' && locationSource.writes === unchangedLocationWrites &&
      locationSource.data.features.length === 1 && locationSource.data.features[0].geometry.coordinates[0] === 0.002,
    'adding route starts leaves the real GPS fix, source writes, and blue styling unchanged');
    const pinWrites = pinSource.writes;
    api.update({...withStarts, location: [0.006, 0]});
    assert(pinSource.writes === pinWrites && locationSource.data.features[0].geometry.coordinates[0] === 0.006,
      'GPS movement updates the fix without rewriting route-start pins');

    const previewBadge = {coordinate: previewStart.coordinates, count: 1, emphasized: true, routeIDs: ['preview']};
    const clusterBadge = {coordinate: [0.02, 0], count: 2, emphasized: false, routeIDs: ['ambient', 'other']};
    const withBadges = {...withStarts, explorer: {badges: [previewBadge, clusterBadge]}};
    const badgeSource = map.sources['explorer-badges'];
    api.update(withBadges);
    assert(badgeSource.data.features.length === 1 && badgeSource.data.features[0].properties.count === 2,
      'the preview pin replaces the rendered emphasized badge but leaves the ambient cluster visible');
    api.update({...withBadges, pins: [selectedStart, camp]});
    assert(badgeSource.data.features.length === 2 &&
      badgeSource.data.features.some(feature => feature.properties.emphasized === true),
    'removing the exact preview pin restores the emphasized badge without changing the explorer model');

    // Swift supplies preview anchors separately from the explorer strokes.
    // Verify the bridge consumes them without adding duplicate normal lines.
    const explorerLine = {routeID: 'preview', coordinates: [[0.003, 0], [0.008, 0]],
      color: '#ce5f32', opacity: 1, emphasized: true};
    const ambientLine = {...explorerLine, routeID: 'ambient', emphasized: false};
    const previewAnchor = {coordinates: [0.007, 0], bearing: 90, color: '#ce5f32', visibilityTier: 0};
    api.update({...withStarts, explorer: {lines: [explorerLine, ambientLine]}, directions: [previewAnchor]});
    assert(map.sources['explorer-routes'].data.features.length === 2 &&
      map.sources['navigate-lines'].data.features.length === 0 &&
      map.sources['navigate-directions'].data.features[0].geometry.coordinates[0] === 0.007,
    'explorer preview arrows appear without adding duplicate route strokes');
    api.update({...withStarts, explorer: {lines: [ambientLine]}, directions: []});
    assert(map.sources['explorer-routes'].data.features.length === 1 &&
      map.sources['navigate-directions'].data.features.length === 0,
    'clearing preview anchors leaves ambient lines visible without arrows');

    // Route-start pins are visual only: even a tap exactly on the pin falls
    // through to normal explorer badge resolution instead of reporting a
    // privileged start-coordinate action.
    api.update({lines: [], pins: [previewStart, camp], cursor: [1, 2],
      explorer: {badges: [{coordinate: previewStart.coordinates, count: 1, emphasized: true, routeIDs: ['preview']}]},
      layers: {labels: false, trails: false}});
    const explorerTapsBefore = messages.filter(m => m.operation === 'explorerTap').length;
    for (const listener of map.handlers.click ?? []) {
      listener({point: {x: 213, y: 300}, lngLat: {lng: 0.003, lat: 0}});
      listener({point: {x: 234, y: 300}, lngLat: {lng: 0.003, lat: 0}});
    }
    const startTaps = messages.filter(m => m.operation === 'explorerTap');
    assert(startTaps.length === explorerTapsBefore + 2 &&
      startTaps.at(-2).startCoordinate === undefined &&
      JSON.stringify(startTaps.at(-2).badgeRouteIDs) === JSON.stringify(['preview']) &&
      startTaps.at(-1).startCoordinate === undefined &&
      JSON.stringify(startTaps.at(-1).badgeRouteIDs) === JSON.stringify(['preview']),
    'a route-start pin no longer outranks or blocks normal overlapping badge hit testing');

    // Editing payloads gate tap emission and exact marker selection. Plain map
    // taps report validated click coordinates; a nearby pin wins before a point.
    const editMessagesBefore = messages.filter(m => m.operation === 'editTap').length;
    for (const listener of map.handlers.click ?? []) {
      listener({point: {x: 180, y: 300}, lngLat: {lng: 0, lat: 0}});
    }
    assert(messages.filter(m => m.operation === 'editTap').length === editMessagesBefore,
      'edit taps are not emitted without an editing payload');
    api.update({lines: [], pins: [{coordinates: [0, 0], name: 'Camp', icon: 'campsite'}, {coordinates: [0.001, 0], name: 'Near camp', icon: 'campsite', selected: true}],
      editPoints: [{coordinates: [0.01, 0], label: '1', color: '#ce5f32', selected: false}],
      cursor: [1, 2], layers: {labels: false, trails: false}});
    for (const listener of map.handlers.click ?? []) {
      listener({point: {x: 181, y: 301}, lngLat: {lng: 5, lat: 5}});
      listener({point: {x: 190, y: 300}, lngLat: {lng: 5, lat: 5}});
      listener({point: {x: 280, y: 300}, lngLat: {lng: 5, lat: 5}});
      listener({point: {x: 500, y: 300}, lngLat: {lng: 2, lat: 2}});
      listener({point: {x: 500, y: 300}, lngLat: {lng: 100, lat: 80}});
    }
    const editMessages = messages.filter(m => m.operation === 'editTap');
    assert(editMessages.length === editMessagesBefore + 4 &&
      editMessages.at(-4).marker === true && editMessages.at(-4).longitude === 0 && editMessages.at(-4).latitude === 0 &&
      editMessages.at(-3).marker === true && editMessages.at(-3).longitude === 0.001 && editMessages.at(-3).latitude === 0 &&
      editMessages.at(-2).marker === true && editMessages.at(-2).longitude === 0.01 && editMessages.at(-2).latitude === 0 &&
      editMessages.at(-1).marker === false && editMessages.at(-1).longitude === 2 && editMessages.at(-1).latitude === 2,
      'edit taps select nearest exact pins, then points, before reporting plain in-pack map coordinates');
    assert(map.sources['navigate-edit-points']?.data.features.length === 1,
      'editing points use their dedicated GeoJSON source');
    assert(map.sources['navigate-pins'].data.features.filter(feature => feature.properties.selected === true).length === 1,
      'editing pin selection state reaches the dedicated pin features');

    // Battery-test treatment contract: the reference arm explicitly disables
    // the skip-unchanged memoization, restoring write-every-update behavior.
    directionWrites = map.sources['navigate-directions'].writes;
    lineWrites = map.sources['navigate-lines'].writes;
    api.setTreatment('skip-unchanged-overlay-updates', false);
    const referenceLocationWrites = map.sources['navigate-location'].writes;
    api.update({lines: [], pins: [], directions: directionAnchors, cursor: [1, 2], location: [0.004, 0],
      layers: {labels: false, trails: false}});
    assert(map.sources['navigate-directions'].writes === directionWrites + 1 &&
      map.sources['navigate-lines'].writes === lineWrites + 1 &&
      map.sources['navigate-location'].writes === referenceLocationWrites + 1,
    'reference arm resends static and transient sources on GPS-only updates');
    api.update({lines: [], pins: [], directions: directionAnchors, cursor: [1, 2], location: [0.004, 0],
      layers: {labels: false, trails: false}});
    assert(map.sources['navigate-directions'].writes === directionWrites + 2 &&
      map.sources['navigate-location'].writes === referenceLocationWrites + 2,
    'reference arm does not dedup even byte-identical repeated writes');

    api.setTreatment('skip-unchanged-overlay-updates', true);
    const treatedDirectionWrites = map.sources['navigate-directions'].writes;
    const treatedLocationWrites = map.sources['navigate-location'].writes;
    // The pre-reference memoization cache still contains 0.002, but the source
    // now contains 0.004. Transitioning arms must not trust that stale cache.
    api.update({lines: [], pins: [], directions: directionAnchors, cursor: [1, 2], location: [0.002, 0],
      layers: {labels: false, trails: false}});
    assert(map.sources['navigate-directions'].writes === treatedDirectionWrites + 1 &&
      map.sources['navigate-location'].writes === treatedLocationWrites + 1 &&
      map.sources['navigate-location'].data.features[0].geometry.coordinates[0] === 0.002,
    'treatment transitions clear stale skip caches before trusting them');
    api.update({lines: [], pins: [], directions: directionAnchors, cursor: [1, 2], location: [0.006, 0],
      layers: {labels: false, trails: false}});
    assert(map.sources['navigate-directions'].writes === treatedDirectionWrites + 1 &&
      map.sources['navigate-location'].writes === treatedLocationWrites + 2,
    'treated arm skips unchanged static writes but applies a changed marker');
    api.update({lines: [], pins: [], directions: directionAnchors, cursor: [1, 2], location: [0.006, 0],
      layers: {labels: false, trails: false}});
    assert(map.sources['navigate-directions'].writes === treatedDirectionWrites + 1 &&
      map.sources['navigate-location'].writes === treatedLocationWrites + 2,
    'treated arm dedups repeated navigate-location and static rewrites');
    assert(api.treatmentState()['skip-unchanged-overlay-updates'] === true, 'treatment state is observable');

    // combine-redundant-map-updates: two same-turn updates collapse into one
    // sync, and the final marker value is the one applied.
    api.setTreatment('combine-redundant-map-updates', true);
    const cursorWritesBefore = map.sources['navigate-cursor'].writes;
    api.update({lines: [], pins: [], cursor: [2, 3], location: [0.006, 0], layers: {labels: false, trails: false}});
    api.update({lines: [], pins: [], cursor: [4, 5], location: [0.006, 0], layers: {labels: false, trails: false}});
    await flush();
    assert(map.sources['navigate-cursor'].writes === cursorWritesBefore + 1,
    'same-turn update bursts collapse into one overlay sync');
    assert(map.sources['navigate-cursor'].data.features[0].geometry.coordinates[0] === 4,
    'the final same-turn payload is the one applied');
    api.setTreatment('combine-redundant-map-updates', false);
    const cursorWritesUnbatched = map.sources['navigate-cursor'].writes;
    api.update({lines: [], pins: [], cursor: [6, 7], location: [0.006, 0], layers: {labels: false, trails: false}});
    api.update({lines: [], pins: [], cursor: [8, 9], location: [0.006, 0], layers: {labels: false, trails: false}});
    assert(map.sources['navigate-cursor'].writes === cursorWritesUnbatched + 2,
    'reference arm syncs every update immediately');

    // stop-idle-map-checks: a settled flat map skips render-driven reconcile,
    // but terrain-active renders still reconcile for DEM arrival safety.
    api.setTreatment('stop-idle-map-checks', true);
    map.setTerrain(null);
    map.transform.pitch = 7;
    const jumpsBeforeIdle = map.jumps;
    map.fire('render');
    await flush();
    assert(map.jumps === jumpsBeforeIdle, 'settled flat render skips the idle reconcile when treated');

    // Required corrections are not part of the skipped idle path. Return to a
    // known safe viewport, activate mesh, then make its DEM unsafe. The next
    // render must still flatten even though the treatment is enabled.
    api.command({action: 'focus', coordinate: [0, 0], metersPerPoint: 300});
    await flush();
    api.command({action: 'toggle'});
    await flush();
    assert(map.getTerrain(), 'mesh is active before the treated drop-request check');

    // An unsafe active-mesh tilt sets dropRequested. Even with idle render
    // checks suppressed, that required correction must still run and detach.
    map.step({center: [9, 0], pitch: 20}, true);
    await flush();
    assert(!map.getTerrain() && map.getPitch() === 0,
      'dropRequested corrections still reconcile when idle checks are treated');
    map.settle();
    await flush();

    api.command({action: 'focus', coordinate: [0, 0], metersPerPoint: 300});
    await flush();
    api.command({action: 'toggle'});
    await flush();
    assert(map.getTerrain(), 'mesh is active before the treated DEM guard check');
    map.transform.setElevation(10);
    const jumpsBeforeDemGuard = map.jumps;
    map.fire('render');
    await flush();
    assert(!map.getTerrain() && map.getPitch() === 0 && map.jumps === jumpsBeforeDemGuard + 1,
      'terrain-active renders still reconcile DEM arrival when treated');
    api.setTreatment('stop-idle-map-checks', false);

    // Marker latency instrumentation observes the first render commit after a
    // location change. A correctness moveend posts camera state, proving that
    // exact per-event counters piggyback on the existing camera bridge message.
    api.update({lines: [], pins: [], cursor: [8, 9], location: [0.008, 0], layers: {labels: false, trails: false}});
    await flush();
    map.fire('render');
    map.fire('moveend');
    await flush();
    const metricsMessage = [...messages].reverse().find(m => m.operation === 'camera' && m.metrics);
    assert(metricsMessage && Array.isArray(metricsMessage.metrics.markerLatencies) &&
      metricsMessage.metrics.markerLatencies.length > 0 &&
      metricsMessage.metrics.markerLatencies.every(value => Number.isFinite(value) && value >= 0),
    'marker latency is measured on the render after a location change');
    assert(Array.isArray(metricsMessage.metrics.transientWriteBytes) &&
      metricsMessage.metrics.transientWriteBytes.length > 0 &&
      metricsMessage.metrics.reconcileInvocations > 0,
    'exact renderer counters are reported through the bridge');
    const exactLocationBytes = utf8Length(JSON.stringify(map.sources['navigate-location'].data));
    assert(metricsMessage.metrics.transientWriteBytes.at(-1) === exactLocationBytes &&
      metricsMessage.metrics.transientWriteBytes.every(value => Number.isSafeInteger(value) && value > 0),
    'transient GeoJSON byte events are exact rather than cumulative estimates');
    assert(!('staticWrites' in metricsMessage.metrics) && !('transientWrites' in metricsMessage.metrics),
    'renderer does not reintroduce cumulative source counters');

    // Without a camera report, the same exact deltas use a dirty-only
    // standalone metrics message scheduled no more often than every 500 ms.
    fireScheduledTimers();
    const standaloneMetricsBefore = messages.filter(message => message.operation === 'metrics').length;
    api.update({lines: [], pins: [], cursor: [8, 9], location: [0.009, 0], layers: {labels: false, trails: false}});
    await flush();
    const standaloneTimer = scheduledTimers.at(-1);
    assert(standaloneTimer && standaloneTimer.delay >= 0 && standaloneTimer.delay <= 500,
      'standalone metrics push is scheduled within the 500 ms throttle window');
    standaloneTimer.callback();
    await flush();
    assert(messages.filter(message => message.operation === 'metrics').length === standaloneMetricsBefore + 1,
      'standalone metrics message is emitted only after a counter changed');
    api.update({lines: [], pins: [], cursor: [8, 9], location: [0.010, 0], layers: {labels: false, trails: false}});
    await flush();
    const throttledTimer = scheduledTimers.at(-1);
    assert(throttledTimer && throttledTimer !== standaloneTimer && throttledTimer.delay > 250,
      'a second immediate metrics push is throttled rather than emitted continuously');

    // Elevation-unit relayout touches exactly the two unit-bearing symbol
    // layers. It is a layout-property update only: no visibility write, tile
    // source replacement, style reload, or camera mutation is involved.
    const cameraBeforeUnit = JSON.stringify({
      pitch: map.getPitch(), zoom: map.getZoom(), bearing: map.getBearing(),
      center: [map.getCenter().lng, map.getCenter().lat]
    });
    const sourceWritesBeforeUnit = JSON.stringify(Object.entries(map.sources)
      .map(([id, source]) => [id, source.writes]));
    let writeStart = map.layoutWrites.length;
    api.setElevationUnit('ft');
    let unitWrites = map.layoutWrites.slice(writeStart);
    assert(unitWrites.length === 2 &&
      unitWrites.every(write => write.property === 'text-field') &&
      JSON.stringify(unitWrites.map(write => write.id)) ===
        JSON.stringify(['contour-labels-index', 'peak-symbols-elevation']) &&
      unitWrites[0].value[1] === 'ft' && unitWrites[1].value[1] === 'ft',
    'setElevationUnit updates exactly contour and peak text fields for feet');
    assert(JSON.stringify({
      pitch: map.getPitch(), zoom: map.getZoom(), bearing: map.getBearing(),
      center: [map.getCenter().lng, map.getCenter().lat]
    }) === cameraBeforeUnit, 'elevation-unit relayout preserves the camera exactly');

    writeStart = map.layoutWrites.length;
    api.setElevationUnit('m');
    unitWrites = map.layoutWrites.slice(writeStart);
    assert(unitWrites.length === 2 &&
      unitWrites.every(write => write.property === 'text-field') &&
      unitWrites.every(write => write.value[1] === 'm'),
    'setElevationUnit touches only the same two text fields when restoring meters');
    writeStart = map.layoutWrites.length;
    api.setElevationUnit('m');
    assert(map.layoutWrites.length === writeStart, 'reselecting the current unit writes nothing');
    assert(JSON.stringify(Object.entries(map.sources).map(([id, source]) => [id, source.writes])) ===
      sourceWritesBeforeUnit, 'elevation-unit relayout does not rewrite or refetch tile sources');

    // Treatment epochs invalidate asynchronous writes that were already in
    // flight when Swift restored reference behavior.
    api.setTreatment('skip-unchanged-overlay-updates', true, 1);
    api.resetTreatments(2);
    api.setTreatment('skip-unchanged-overlay-updates', true, 1);
    assert(api.treatmentState()['skip-unchanged-overlay-updates'] === false,
      'stale treatment writes cannot reapply after reference restore');
    assert(!messages.some(m => m.value === 'failed'), 'renderer remains healthy after treatment round trips');

    // Production street hierarchy plus paint-only map themes: the baseline
    // local/service/minor ramps apply in every theme, a Pro palette recolors
    // the allowlisted cartography in place, recolors casings to the paper
    // halo, dashes tracks and hiking paths, shifts pro-detail zoom ranges and fades,
    // never writes navigation paint, and restoring Classic replays authored
    // values while keeping the baseline hierarchy.
    const proTheme = {ground: '#f2e8d3', water: '#a8cdd5', road: '#606467', trail: '#a03f26', track: '#786855',
      ink: '#282f27', halo: '#f5efdf', highlight: '#fff9eb', shadow: '#61594c', accent: '#958473', relief: 0.49,
      forest: '#c9d4b6', contour: '#987651', hydroInk: '#245769', trailInk: '#752c1d', campInk: '#345a3a', proDetail: true};
    const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
    const authoredTrailOpacity = map.paint['trail-labels-z14']['text-opacity'];
    const visibleOpacityAt = (zoom, [min, max], [, , , z0, v0, z1, v1]) =>
      zoom < min || zoom >= max ? 0 : v0 + (v1 - v0) * Math.max(0, Math.min(1, (zoom - z0) / (z1 - z0)));
    const opacityWriteStart = map.paintWrites.length;
    api.update({lines: [], pins: [], cursor: [8, 9], location: [0.010, 0], layers: {labels: false, trails: false}, mapThemePalette: proTheme});
    assert(map.paint['water-fill']['fill-color'] === '#a8cdd5' &&
      map.paint['path-walk']['line-color'] === '#a03f26' &&
      map.paint['contours-index']['line-color'] === '#987651' &&
      map.paint['hillshade']['hillshade-shadow-color'] === '#61594c' &&
      map.paint['hillshade']['hillshade-exaggeration'] === 0.49 &&
      map.paint['trail-labels-z14']['text-color'] === '#752c1d' &&
      map.paint['trail-labels-z14']['text-halo-color'] === '#f5efdf',
    'pro palette recolors water, trail, contour, hillshade, and trail label paint in place');
    assert(map.paint['road-local']['line-color'] === '#89847a' &&
      map.paint['road-service']['line-color'] === '#89847a' &&
      map.paint['road-minor']['line-color'] === '#89847a' &&
      map.paint['road-major']['line-color'] === '#606467',
    'pro mutes local, service and minor road cores while highway cores keep the palette road tone');
    assert(same(map.paint['road-local']['line-opacity'], ramp([10, 0.02, 12, 0.25, 14, 0.5, 16, 0.72])) &&
      same(map.paint['road-service']['line-opacity'], ramp([10, 0, 12, 0.12, 14, 0.35, 16, 0.6])) &&
      same(map.paint['road-minor']['line-opacity'], ramp([9, 0.12, 11, 0.32, 12, 0.6, 14, 0.82])),
    'local and access road cores use the baseline zoom opacity ramps');
    assert(same(map.paint['road-local-casing']['line-opacity'],
      ramp([10, 0.01, 12, 0.125, 14, 0.25, 16, 0.36])),
    'road casings run the same ramp at half strength');
    assert(map.paint['road-major']['line-opacity'] === 0.9 &&
      !map.paintWrites.some(write => write.id === 'road-major' && write.property === 'line-opacity'),
    'highway opacity is never rewritten');
    assert(map.paint['road-local-casing']['line-color'] === '#f5efdf',
    'pro casings take the paper halo tone instead of the dark authored outline');
    assert(same(map.paint['path-track']['line-dasharray'], [3, 1.6]) &&
      same(map.paint['path-walk']['line-dasharray'], [1.35, 1.25]),
    'non-classic themes use the lab track and hiking dash patterns');
    assert(map.paint['town-range-labels']['text-color'] === '#282f27' &&
      map.paint['town-range-labels']['text-halo-color'] === '#f5efdf',
    'pro ink and halo extend to town range labels');
    assert(same(map.zoomRanges['peak-symbols'], [8.3, 13]) &&
      same(map.paint['peak-symbols']['icon-opacity'], ramp([8.3, 0, 9.2, 0.96])),
    'pro detail surfaces peak icons at 8.3 with a short fade and their authored maximum');
    assert(!map.paintWrites.some(write => write.id.startsWith('navigate-') || write.id.startsWith('explorer-')),
    'theme never writes route, explorer, or navigation paint');
    const proTrailRange = map.zoomRanges['trail-labels-z14'];
    const proTrailOpacity = map.paint['trail-labels-z14']['text-opacity'];
    assert(same(proTrailRange, [9.2, 13.5]) && same(proTrailOpacity, ramp([9.5, 0, 10.5, 0.8])),
    'pro detail shifts both trail label bounds and the authored fade half a zoom earlier');
    assert(visibleOpacityAt(9.9, [9.7, 14], authoredTrailOpacity) === 0 &&
      near(visibleOpacityAt(9.9, proTrailRange, proTrailOpacity), 0.32),
    'pro trail labels are already fading in where Classic is still transparent');
    assert(same(map.zoomRanges['poi-icons-access'], [11.5, 24]) &&
      same(map.paint['poi-icons-access']['icon-opacity'], ramp([12, 0, 13, 1])),
    'pro shifts the fade on icon-only POIs without shifting the implicit maximum');
    assert(same(map.zoomRanges['town-range-labels'], [7.75, 24]) &&
      same(map.zoomRanges['place-labels-services'], [10.5, 24]) &&
      map.paint['town-range-labels']['text-opacity'] === 0.7 &&
      same(map.paint['place-labels-services']['text-opacity'], ['case', true, ramp([10, 0, 11, 1]), 0.5]) &&
      same(map.paint['place-labels-landforms']['text-opacity'], ramp([11, 0.8])) &&
      !map.paintWrites.slice(opacityWriteStart).some(write => write.property === 'text-opacity' &&
        ['town-range-labels', 'place-labels-services', 'place-labels-landforms'].includes(write.id)),
    'pro keeps the explicit default maximum and never rewrites constant, nested or single-stop fades');
    const contourIDs = ['contours-index', 'contour-labels-index'];
    assert(contourIDs.every(id => !(id in map.zoomRanges)) &&
      !map.paintWrites.slice(opacityWriteStart).some(write =>
        contourIDs.includes(write.id) && write.property.endsWith('-opacity')),
    'a palette without indexContours does not override contour zooms or opacity');
    assert(!messages.some(m => m.value === 'failed'), 'renderer remains healthy while themed');

    api.update({lines: [], pins: [], cursor: [8, 9], location: [0.011, 0], layers: {labels: false, trails: false}, mapThemePalette: proTheme});
    const themedPaintWrites = map.paintWrites.length;
    api.update({lines: [], pins: [], cursor: [8, 9], location: [0.012, 0], layers: {labels: false, trails: false}, mapThemePalette: proTheme});
    assert(map.paintWrites.length === themedPaintWrites, 'redelivering the same palette writes no paint');

    api.update({lines: [], pins: [], cursor: [8, 9], location: [0.012, 0], layers: {labels: false, trails: false}});
    assert(map.paint['water-fill']['fill-color'] === '#224455' &&
      map.paint['road-local']['line-color'] === '#aeb8ba' &&
      map.paint['path-walk']['line-color'] === '#d0a05c' &&
      map.paint['contours-index']['line-color'] === '#beb08e' &&
      map.paint['hillshade']['hillshade-shadow-color'] === '#1c2126' &&
      map.paint['hillshade']['hillshade-exaggeration'] === 0.45 &&
      map.paint['trail-labels-z14']['text-color'] === '#f4d7a5' &&
      map.paint['trail-labels-z14']['text-halo-color'] === '#20242a',
    'classic restoration replays the authored paint values exactly');
    assert(map.paint['road-local-casing']['line-color'] === '#171b1e' &&
      map.paint['town-range-labels']['text-color'] === '#e8e4da',
    'classic restoration replays authored casing and town label colors');
    assert(!('line-dasharray' in (map.paint['path-track'] ?? {})) ||
      map.paintWrites.some(write => write.id === 'path-track' && write.property === 'line-dasharray' && write.value === null),
    'classic restoration removes the themed dash patterns');
    assert(same(map.paint['road-local']['line-opacity'], ramp([10, 0.02, 12, 0.25, 14, 0.5, 16, 0.72])) &&
      same(map.paint['road-local-casing']['line-opacity'], ramp([10, 0.01, 12, 0.125, 14, 0.25, 16, 0.36])),
    'classic keeps the baseline street hierarchy after restoring themed paint');
    assert(same(map.zoomRanges['trail-labels-z14'], [9.7, 14]) &&
      same(map.paint['trail-labels-z14']['text-opacity'], ramp([10, 0, 11, 0.8])) &&
      same(map.zoomRanges['poi-icons-access'], [12, 24]) &&
      same(map.paint['poi-icons-access']['icon-opacity'], ramp([12.5, 0, 13.5, 1])) &&
      same(map.zoomRanges['town-range-labels'], [8, 24]) &&
      same(map.zoomRanges['place-labels-services'], [11, 24]),
    'classic restoration replays both effective bounds and the full authored trail and POI fades');
    assert(same(map.zoomRanges['peak-symbols'], [9.7, 13]) &&
      map.paint['peak-symbols']['icon-opacity'] === 0.8,
    'classic restoration replays the authored peak icon zoom and opacity');

    const invertedTheme = {indexContours: true, highlight: 'rgba(178,178,178,0.38)',
      shadow: 'rgba(0,0,0,0.50)', accent: 'rgba(92,92,92,0.34)', relief: 0.72};
    const themedContours = {lines: [], pins: [], layers: {contours: false}};
    api.update(themedContours);
    const contourLayoutStart = map.layoutWrites.length;
    // A valid RGBA token still must not be accepted by other palette consumers.
    api.update({...themedContours, mapThemePalette: {...invertedTheme, water: invertedTheme.highlight}});
    const hillshade = map.paint.hillshade;
    assert(hillshade['hillshade-highlight-color'] === 'rgba(178,178,178,0.38)' &&
      hillshade['hillshade-shadow-color'] === 'rgba(0,0,0,0.50)' &&
      hillshade['hillshade-accent-color'] === 'rgba(92,92,92,0.34)' &&
      hillshade['hillshade-exaggeration'] === 0.72 &&
      map.paint['water-fill']['fill-color'] === '#224455',
    'Inverted applies the exact RGBA and relief values only to hillshade');
    assert(same(map.zoomRanges['contours-index'], [9.5, 16]) &&
      same(map.paint['contours-index']['line-opacity'], ramp([9.5, 0, 10.5, 0.32, 12, 0.55, 14, 0.64])) &&
      same(map.zoomRanges['contour-labels-index'], [10, 17]) &&
      same(map.paint['contour-labels-index']['text-opacity'], ramp([10, 0, 11.5, 0.65, 13, 0.8])),
    'Inverted applies index contour zoom minimums and opacity ramps without changing maximums');
    assert(map.layoutWrites.length === contourLayoutStart &&
      contourIDs.every(id => map.visibility[id] === 'none') &&
      same(map.layoutUpdates['contour-labels-index'], ['contour', 'm']),
    'Inverted leaves contour visibility and the current elevation unit untouched');
    api.update({...themedContours, layers: {contours: true},
      mapThemePalette: {...invertedTheme, water: invertedTheme.highlight}});
    assert(contourIDs.every(id => map.visibility[id] === 'visible'),
      'the contour visibility toggle still works while Inverted is active');

    api.update({...themedContours, layers: {contours: true}});
    assert(hillshade['hillshade-highlight-color'] === '#e1dccc' &&
      hillshade['hillshade-shadow-color'] === '#1c2126' &&
      !('hillshade-accent-color' in hillshade) && hillshade['hillshade-exaggeration'] === 0.45 &&
      same(map.zoomRanges['contours-index'], [10, 16]) && map.paint['contours-index']['line-opacity'] === 0.5 &&
      same(map.zoomRanges['contour-labels-index'], [11, 17]) && map.paint['contour-labels-index']['text-opacity'] === 0.9,
    'Classic restores authored hillshade and contour paint and both contour zoom intervals');
    const invalidColorWriteStart = map.paintWrites.length;
    for (const [highlight, shadow, accent] of [
      ['RGBA(0,0,0,1)', 'rgba(0,0,0,1) ', 'rgba(0,0,1)'],
      ['rgba(0, ,0,1)', 'rgba(0,Infinity,0,1)', 'rgba(256,0,0,1)'],
      ['rgba(-1,0,0,1)', 'rgba(0,0,0,1.1)', 'rgba(0,0,0,-0.1)']
    ]) api.update({...themedContours, mapThemePalette: {highlight, shadow, accent}});
    assert(!map.paintWrites.slice(invalidColorWriteStart).some(write => write.id === 'hillshade'),
      'malformed RGBA, nonfinite components, and out-of-range components never write hillshade paint');
    assert(!messages.some(m => m.value === 'failed'), 'renderer remains healthy after theme round trips');
        log('PASS navigation terrain gesture, camera command, and overlay regression');
  }

  run().catch(error => {
    log(error.stack || error.message);
    if (typeof process !== 'undefined') process.exitCode = 1;
    else quit(1);
  });
})();
