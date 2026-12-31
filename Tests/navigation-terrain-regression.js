// Run from the project root with Node or the macOS JavaScriptCore shell.
(() => {
  'use strict';
  const assert = (condition, message) => { if (!condition) throw new Error(message); };
  const near = (a, b) => Math.abs(a - b) < 1e-8;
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
    setLayerZoomRange(id, min, max) { this.zoomRanges[id] = [min, max]; }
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
  globalThis.window = {webkit: {messageHandlers: {terrainOffline: {
    postMessage: async message => { messages.push(message); }
  }}}};
  globalThis.maplibregl = {Map: StubMap, LngLat: {convert: lngLat}, addProtocol() {}};
  globalThis.pmtiles = {Protocol: class { add() {} }, PMTiles: class {
    async getHeader() { return {minZoom: 4, maxZoom: 14}; }
  }};
  let iconsStarted = false;
  let cartographyOptions = null;
  globalThis.TrailMapCartography = {
    mask: () => ({}), loadIcons: () => {
      iconsStarted = true;
      return new Promise(() => {}); // Deliberately never resolves.
    },
    layers: (region, options) => {
      cartographyOptions = {region, ...options};
      return [{id: 'base-trail', type: 'line', source: 'region-base'},
        {id: 'base-label', type: 'symbol', source: 'region-base'},
        {id: 'contour-labels-index', type: 'symbol', source: 'region-contours'},
        {id: 'peak-symbols-elevation', type: 'symbol', source: 'region-base'},
        {id: 'water-fill', type: 'fill', source: 'region-base', paint: {'fill-color': '#224455'}},
        {id: 'road-local', type: 'line', source: 'region-base', paint: {'line-color': '#aeb8ba'}},
        {id: 'road-local-casing', type: 'line', source: 'region-base', paint: {'line-color': '#171b1e'}},
        {id: 'path-walk', type: 'line', source: 'region-base', paint: {'line-color': '#d0a05c'}},
        {id: 'contours-index', type: 'line', source: 'region-contours', paint: {'line-color': '#beb08e'}},
        {id: 'hillshade', type: 'hillshade', source: 'region-terrain',
          paint: {'hillshade-shadow-color': '#1c2126', 'hillshade-exaggeration': 0.45}},
        {id: 'trail-labels-z14', type: 'symbol', source: 'region-base', minzoom: 9.7,
          layout: {'text-field': ['get', 'name']}, paint: {'text-color': '#f4d7a5', 'text-halo-color': '#20242a'}}];
    },
    layerGroups: {trails: ['base-trail']},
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

    // Paint-only map theme: a Pro palette recolors the allowlisted cartography
    // in place, shifts pro-detail minimum zooms, never writes casing or
    // navigation paint, and restoring Classic replays the authored values.
    const proTheme = {ground: '#f2e8d3', water: '#a8cdd5', road: '#606467', trail: '#a03f26', track: '#786855',
      ink: '#282f27', halo: '#f5efdf', highlight: '#fff9eb', shadow: '#61594c', accent: '#958473', relief: 0.49,
      forest: '#c9d4b6', contour: '#987651', hydroInk: '#245769', trailInk: '#752c1d', campInk: '#345a3a', proDetail: true};
    api.update({lines: [], pins: [], cursor: [8, 9], location: [0.010, 0], layers: {labels: false, trails: false}, mapThemePalette: proTheme});
    assert(map.paint['water-fill']['fill-color'] === '#a8cdd5' &&
      map.paint['road-local']['line-color'] === '#606467' &&
      map.paint['path-walk']['line-color'] === '#a03f26' &&
      map.paint['contours-index']['line-color'] === '#987651' &&
      map.paint['hillshade']['hillshade-shadow-color'] === '#61594c' &&
      map.paint['hillshade']['hillshade-exaggeration'] === 0.49 &&
      map.paint['trail-labels-z14']['text-color'] === '#752c1d' &&
      map.paint['trail-labels-z14']['text-halo-color'] === '#f5efdf',
    'pro palette recolors water, road, trail, contour, hillshade, and trail label paint in place');
    assert(map.paint['road-local-casing']['line-color'] === '#171b1e' &&
      !map.paintWrites.some(write => write.id.startsWith('navigate-') || write.id.startsWith('explorer-')),
    'theme never writes casing, route, explorer, or navigation paint');
    assert(map.zoomRanges['trail-labels-z14'] && near(map.zoomRanges['trail-labels-z14'][0], 9.2),
    'pro detail shifts trail label minimum zoom half a zoom earlier');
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
    assert(map.zoomRanges['trail-labels-z14'] && near(map.zoomRanges['trail-labels-z14'][0], 9.7),
    'classic restoration replays the authored minimum zoom');
    assert(!messages.some(m => m.value === 'failed'), 'renderer remains healthy after theme round trips');
    log('PASS navigation terrain gesture, camera command, and overlay regression');
  }

  run().catch(error => {
    log(error.stack || error.message);
    if (typeof process !== 'undefined') process.exitCode = 1;
    else quit(1);
  });
})();
