// Run from the project root with Node or the macOS JavaScriptCore shell.
(() => {
  'use strict';
  const assert = (condition, message) => { if (!condition) throw new Error(message); };
  const near = (a, b) => Math.abs(a - b) < 1e-8;
  const flush = async () => { for (let i = 0; i < 20; ++i) await Promise.resolve(); };
  const log = typeof print === 'function' ? print : console.log;
  const messages = [];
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
      this.touchPitch = {isActive: () => this.tilting};
      for (const id of Object.keys(options.style.sources)) {
        this.sources[id] = {setData(data) { this.data = data; }};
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
    setLayoutProperty(id, _property, value) { this.visibility[id] = value; }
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
  globalThis.TrailMapCartography = {
    mask: () => ({}), loadIcons: () => {
      iconsStarted = true;
      return new Promise(() => {}); // Deliberately never resolves.
    },
    layers: () => [{id: 'base-trail', type: 'line', source: 'region-base'},
      {id: 'base-label', type: 'symbol', source: 'region-base'}],
    layerGroups: {trails: ['base-trail']}
  };
  if (typeof require === 'function') require('../TrailMap/navigation-terrain.js');
  else load('TrailMap/navigation-terrain.js');

  async function run() {
    const api = window.navigationTerrain;
    await api.start({bounds});
    assert(map.options.touchPitch && map.options.pitch === 0, 'starts flat with touch pitch enabled');
    assert(map.options.bounds[0][0] === bounds.west && !map.getTerrain(), 'initial fit uses advertised bounds and no mesh');
    api.update({lines: [], pins: [], cursor: [1, 2]});
    assert(!map.sources['navigate-cursor'].data, 'overlay waits for the style');
    map.fire('style.load');
    await flush();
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
    assert(messages.some(m => m.operation === 'camera' && m.metersPerPoint === 3), 'camera is reported to bridge');
    assert(!messages.some(m => m.value === 'failed'), 'renderer remains healthy');
    log('PASS navigation terrain gesture, camera command, and overlay regression');
  }

  run().catch(error => {
    log(error.stack || error.message);
    if (typeof process !== 'undefined') process.exitCode = 1;
    else quit(1);
  });
})();
