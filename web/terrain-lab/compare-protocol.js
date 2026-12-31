/* Shared by the comparison page and the opt-in Terrain Lab iframe. */
(() => {
  const READY = 'trailmap-ab-ready';
  const CAMERA = 'trailmap-ab-camera';
  const SETTINGS = 'trailmap-ab-settings';
  const MAP_STYLES = Object.freeze([
    'field-atlas', 'night-signal', 'field-atlas-depth', 'night-signal-native', 'alpine-blueprint',
    'classic-optimized', 'classic-inverted', 'field-atlas-pro', 'ultralight-no-terrain'
  ]);
  const LIMITS = Object.freeze({minSize: 240, maxSize: 1600, maxLatitude: 85.051129, minZoom: -2, maxZoom: 22, maxPitch: 55});
  const hasShape = (value, keys) => value !== null && typeof value === 'object' && !Array.isArray(value)
    && Object.keys(value).length === keys.length && keys.every(key => Object.hasOwn(value, key));
  const inRange = (value, min, max) => Number.isFinite(value) && value >= min && value <= max;
  const wrapAngle = angle => ((angle + 180) % 360 + 360) % 360 - 180;
  const cameraValid = camera => hasShape(camera, ['center', 'zoom', 'bearing', 'pitch'])
    && Array.isArray(camera.center) && camera.center.length === 2
    && inRange(camera.center[0], -180, 180)
    && inRange(camera.center[1], -LIMITS.maxLatitude, LIMITS.maxLatitude)
    && inRange(camera.zoom, LIMITS.minZoom, LIMITS.maxZoom)
    && inRange(camera.bearing, -180, 180) && inRange(camera.pitch, 0, LIMITS.maxPitch);
  function settingsValid(settings) {
    const keys = ['region', 'terrain', 'hillshadeIntensity'];
    const hasArtifactSet = settings != null && Object.hasOwn(settings, 'artifactSet');
    const hasHighlight = settings != null && Object.hasOwn(settings, 'hillshadeHighlight');
    const hasShadow = settings != null && Object.hasOwn(settings, 'hillshadeShadow');
    const hasRoadDetail = settings != null && Object.hasOwn(settings, 'roadDetail');
    const hasTrailDetail = settings != null && Object.hasOwn(settings, 'trailDetail');
    const hasTrackDetail = settings != null && Object.hasOwn(settings, 'trackDetail');
    const hasRoadTone = settings != null && Object.hasOwn(settings, 'roadTone');
    const hasRoadColor = settings != null && Object.hasOwn(settings, 'roadColor');
    const hasTrailLine = settings != null && Object.hasOwn(settings, 'trailLine');
    const hasLabelFade = settings != null && Object.hasOwn(settings, 'labelFade');
    const hasLabelColor = settings != null && Object.hasOwn(settings, 'labelColor');
    const hasLabelCrisp = settings != null && Object.hasOwn(settings, 'labelCrisp');
    const hasMapStyle = settings != null && Object.hasOwn(settings, 'mapStyle');
    if (hasArtifactSet) keys.push('artifactSet');
    if (hasHighlight) keys.push('hillshadeHighlight');
    if (hasShadow) keys.push('hillshadeShadow');
    if (hasRoadDetail) keys.push('roadDetail');
    if (hasTrailDetail) keys.push('trailDetail');
    if (hasTrackDetail) keys.push('trackDetail');
    if (hasRoadTone) keys.push('roadTone');
    if (hasRoadColor) keys.push('roadColor');
    if (hasTrailLine) keys.push('trailLine');
    if (hasLabelFade) keys.push('labelFade');
    if (hasLabelColor) keys.push('labelColor');
    if (hasLabelCrisp) keys.push('labelCrisp');
    if (hasMapStyle) keys.push('mapStyle');
    return hasShape(settings, keys)
      && (!hasArtifactSet || settings.artifactSet === 'candidate')
      && (!hasHighlight || settings.hillshadeHighlight === 'muted')
      && (!hasShadow || settings.hillshadeShadow === 'lifted')
      && (!hasRoadDetail || ['quiet', 'zoomfade', 'zoomfade-fast'].includes(settings.roadDetail))
      && (!hasTrailDetail || settings.trailDetail === 'quiet')
      && (!hasTrackDetail || ['quiet', 'zoomfade', 'zoomfade-fast'].includes(settings.trackDetail))
      && (!hasRoadTone || settings.roadTone === 'muted')
      && (!hasRoadColor || settings.roadColor === 'steel')
      && (!hasTrailLine || settings.trailLine === 'dashed')
      && (!hasLabelFade || settings.labelFade === 'defer')
      && (!hasLabelColor || ['cool-white', 'warm-white', 'lift'].includes(settings.labelColor))
      && (!hasLabelCrisp || settings.labelCrisp === 'strong')
      && (!hasMapStyle || MAP_STYLES.includes(settings.mapStyle))
      && ['tahoe', 'glacier', 'santa-cruz', 'yosemite', 'washington-ultralight', 'washington-ultralight-no-terrain'].includes(settings.region)
      && typeof settings.terrain === 'boolean'
      && (!settings.region.startsWith('washington-ultralight') || !hasArtifactSet)
      // The staged no-terrain Washington pack has no DEM or hillshade no matter
      // which visual theme a manual comparison selects. Keep that data constraint
      // explicit instead of coupling the pack to one particular theme.
      && (settings.region !== 'washington-ultralight-no-terrain'
        || (settings.terrain === false && settings.hillshadeIntensity === 0))
      && (settings.hillshadeIntensity === null || inRange(settings.hillshadeIntensity, 0, 1))
      // The ultralight candidate means no rendered DEM, not merely a very
      // faint hillshade. Zero is the explicit no-hillshade wire state; null
      // would mean the Lab's default relief ramp. Keep the contract aligned
      // so a snapshot cannot silently become a terrain/hillshade comparison.
      && (settings.mapStyle !== 'ultralight-no-terrain'
        || (settings.terrain === false && settings.hillshadeIntensity === 0));
  }
  const sameSettings = (a, b) => a.region === b.region && a.terrain === b.terrain
    && a.hillshadeIntensity === b.hillshadeIntensity && a.artifactSet === b.artifactSet
    && a.hillshadeHighlight === b.hillshadeHighlight && a.hillshadeShadow === b.hillshadeShadow
    && a.roadDetail === b.roadDetail && a.trailDetail === b.trailDetail && a.roadTone === b.roadTone
    && a.roadColor === b.roadColor && a.trailLine === b.trailLine && a.labelFade === b.labelFade
    && a.labelColor === b.labelColor && a.labelCrisp === b.labelCrisp
    && a.trackDetail === b.trackDetail && a.mapStyle === b.mapStyle;
  const sizeValid = value => Number.isInteger(value) && inRange(value, LIMITS.minSize, LIMITS.maxSize);
  const viewportValid = viewport => hasShape(viewport, ['width', 'height'])
    && sizeValid(viewport.width) && sizeValid(viewport.height);
  const nearZero = delta => Math.abs(delta) < 1e-7;
  const sameCamera = (a, b) => nearZero(wrapAngle(a.center[0] - b.center[0]))
    && nearZero(a.center[1] - b.center[1]) && nearZero(a.zoom - b.zoom)
    && nearZero(wrapAngle(a.bearing - b.bearing)) && nearZero(a.pitch - b.pitch);

  function parseSnapshot(json) {
    const snapshot = JSON.parse(json);
    if (!hasShape(snapshot, ['schemaVersion', 'viewport', 'camera', 'variants']) || snapshot.schemaVersion !== 1)
      throw new Error('Expected a Terrain Lab comparison with schemaVersion 1.');
    if (!viewportValid(snapshot.viewport)) throw new Error('Viewport width and height must be integers from 240 to 1600.');
    if (!cameraValid(snapshot.camera)) throw new Error('Invalid camera: check longitude, latitude, zoom, bearing, and pitch.');
    const {variants} = snapshot;
    if (!hasShape(variants, ['a', 'b']) || !settingsValid(variants.a) || !settingsValid(variants.b))
      throw new Error('Invalid variants: expected region, terrain, a hillshade intensity of null or 0–1, and optionally the candidate artifact slot.');
    // A normally keeps the null default intensity; the one exception is a
    // lifted-shadow pair where both arms share the same finite intensity.
    const liftedPair = variants.b.hillshadeShadow === 'lifted'
      && variants.a.hillshadeIntensity !== null
      && variants.a.hillshadeIntensity === variants.b.hillshadeIntensity;
    const aUltralightNoTerrain = variants.a.mapStyle === 'ultralight-no-terrain';
    if ((!liftedPair && !aUltralightNoTerrain && variants.a.hillshadeIntensity !== null) || Object.hasOwn(variants.a, 'artifactSet')
        || Object.hasOwn(variants.a, 'hillshadeHighlight') || Object.hasOwn(variants.a, 'hillshadeShadow')
        || Object.hasOwn(variants.a, 'roadDetail') || Object.hasOwn(variants.a, 'trailDetail')
        || Object.hasOwn(variants.a, 'trackDetail') || Object.hasOwn(variants.a, 'roadTone')
        || Object.hasOwn(variants.a, 'roadColor') || Object.hasOwn(variants.a, 'trailLine')
        || Object.hasOwn(variants.a, 'labelFade') || Object.hasOwn(variants.a, 'labelColor')
        || Object.hasOwn(variants.a, 'labelCrisp'))
      throw new Error('A must keep the default hillshade and shared artifacts.');
    return snapshot;
  }

  function readMessage(event, origin, source) {
    if (origin === 'null' || event.origin !== origin || !source || event.source !== source) return null;
    const {data} = event;
    if (hasShape(data, ['type']) && data.type === READY) return data;
    if (hasShape(data, ['type', 'camera']) && data.type === CAMERA && cameraValid(data.camera)) return data;
    if (hasShape(data, ['type', 'settings']) && data.type === SETTINGS && settingsValid(data.settings)) return data;
    return null;
  }

  function connectLab({host, map, initialSettings, applySettings}) {
    const origin = host.location.origin;
    const parent = host.parent;
    let settings = initialSettings;
    let lastCamera;
    let suppress = false;
    let queued = false;
    function localUpdate(fn) {
      suppress = true;
      try { fn(); } finally { suppress = false; }
    }
    function readCamera() {
      const {lng, lat} = map.getCenter();
      return {center: [wrapAngle(lng), Math.max(-LIMITS.maxLatitude, Math.min(LIMITS.maxLatitude, lat))],
        zoom: map.getZoom(), bearing: wrapAngle(map.getBearing()), pitch: map.getPitch()};
    }
    function reconcileCamera(camera) {
      if (!sameCamera(camera, readCamera()) || map.isMoving()) map.jumpTo(camera);
      lastCamera = readCamera();
    }
    lastCamera = readCamera();
    map.on('move', () => {
      if (suppress || queued) return;
      queued = true;
      host.requestAnimationFrame(() => {
        queued = false;
        const camera = readCamera();
        if (!cameraValid(camera) || sameCamera(camera, lastCamera)) return;
        lastCamera = camera;
        parent.postMessage({type: CAMERA, camera}, origin);
      });
    });
    host.addEventListener('message', event => {
      const message = readMessage(event, origin, parent);
      if (message?.type === CAMERA) {
        localUpdate(() => reconcileCamera(message.camera));
      } else if (message?.type === SETTINGS && !sameSettings(settings, message.settings)) {
        localUpdate(() => {
          const camera = readCamera();
          applySettings(message.settings, settings);
          settings = message.settings;
          reconcileCamera(camera);
        });
      }
    });
    // Observe the actual map rectangle, including iframe size changes triggered by an import.
    const observer = new host.ResizeObserver(() => localUpdate(() => {
      map.resize();
      lastCamera = readCamera();
    }));
    observer.observe(map.getContainer());
    parent.postMessage({type: READY}, origin);
  }

  const protocol = {READY, CAMERA, SETTINGS, LIMITS, MAP_STYLES, parseSnapshot, readMessage, sameCamera, viewportValid, connectLab};
  if (typeof module === 'object' && module.exports) module.exports = protocol;
  else globalThis.TrailMapAB = protocol;
})();
