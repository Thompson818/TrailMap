((start) => {
  const configURL = '/api/v1/terrain-lab/washington';
  if (location.origin === 'null' || typeof fetch !== 'function') start(null);
  else fetch(configURL).then(response => response.ok ? response.json() : null)
    .catch(() => null).then(start);
})(function start(washington) {
  const {READY, SETTINGS, CAMERA, MAP_STYLES, sameCamera, readMessage, parseSnapshot, viewportValid} = TrailMapAB;
  const el = id => document.getElementById(id);
  const origin = location.origin;
  const guidedMode = new URLSearchParams(location.search).get('guided');
  const washingtonMode = guidedMode === 'washington-ultralight';
  const washingtonFull = 'washington-ultralight';
  const washingtonFlat = 'washington-ultralight-no-terrain';
  const isWashington = region => region === washingtonFull || region === washingtonFlat;
  if (washingtonMode && !washington) {
    el('guided').hidden = true;
    el('manual-controls').hidden = true;
    el('panel-status').textContent = 'Staged Washington comparison packs are unavailable. Run the local TrailMap pack server with both staged pack folders present.';
    return;
  }
  const washingtonVariant = region => ({
    region, terrain: false, hillshadeIntensity: region === washingtonFlat ? 0 : null,
    mapStyle: region === washingtonFlat ? 'ultralight-no-terrain' : 'field-atlas-pro'
  });
  const frames = {a: el('panel-a'), b: el('panel-b')};
  const ready = new Set();
  const landmarks = {
    tahoe: {center: [-120.18, 38.93], zoom: 11.4},
    glacier: {center: [-113.44, 48.75], zoom: 10.2},
    'santa-cruz': {center: [-122.15, 37.15], zoom: 10.5},
    yosemite: {center: [-119.54, 37.79], zoom: 10.5}
  };
  if (washington) {
    for (const {id, name} of washington.variants) {
      landmarks[id] = washington.camera;
      if (id === washingtonFull) el('region-a').add(new Option(name, id));
      el('region-b').add(new Option(name, id));
    }
    if (!washingtonMode) {
      const link = document.createElement('a');
      link.href = './compare.html?guided=washington-ultralight';
      link.textContent = 'Washington Ultralight full vs no terrain';
      document.querySelector('.guided-alt').append(' · ', link);
    }
  }
  let state = {
    schemaVersion: 1,
    viewport: {width: 460, height: 420},
    camera: {...landmarks.tahoe, bearing: 0, pitch: 0},
    variants: {
      a: {region: 'tahoe', terrain: false, hillshadeIntensity: null},
      b: {region: 'tahoe', terrain: false, hillshadeIntensity: null}
    }
  };

  function send(key, message) {
    if (ready.has(key)) frames[key].contentWindow.postMessage(message, origin);
  }
  function sendCamera(key) {
    send(key, {type: CAMERA, camera: state.camera});
  }
  function sendVariant(key) {
    send(key, {type: SETTINGS, settings: state.variants[key]});
    sendCamera(key);
  }
  function renderViewport() {
    for (const dim of ['width', 'height']) {
      el(dim).value = state.viewport[dim];
      document.documentElement.style.setProperty(`--map-${dim}`, `${state.viewport[dim]}px`);
    }
  }
  function renderPitch() {
    el('pitch').value = state.camera.pitch;
    el('pitch-value').value = `${Number(state.camera.pitch.toFixed(1))}Â°`;
  }
  function renderSettings() {
    const {a, b} = state.variants;
    const aNoTerrain = a.mapStyle === 'ultralight-no-terrain';
    const bNoTerrain = b.mapStyle === 'ultralight-no-terrain';
    el('region-a').value = a.region;
    el('region-b').value = b.region;
    el('map-style-a').value = a.mapStyle ?? '';
    el('map-style-b').value = b.mapStyle ?? '';
    el('terrain-a').checked = a.terrain;
    el('terrain-b').checked = b.terrain;
    el('terrain-a').disabled = aNoTerrain;
    el('terrain-b').disabled = b.region === washingtonFlat || bNoTerrain;
    el('default-hillshade').checked = b.hillshadeIntensity === null;
    el('default-hillshade').disabled = isWashington(b.region) || bNoTerrain;
    el('intensity-b').disabled = isWashington(b.region) || bNoTerrain || b.hillshadeIntensity === null;
    el('intensity-b').value = b.hillshadeIntensity ?? 0.45;
    el('artifact-b').value = b.artifactSet ?? '';
    el('artifact-b').disabled = isWashington(b.region);
    el('artifact-status').hidden = b.artifactSet !== 'candidate';
    el('panel-b-artifacts').textContent = isWashington(b.region) ? '(staged Washington pack)'
      : b.artifactSet === 'candidate' ? '(local candidate pack)' : '(shared pack)';
    if (washingtonMode) {
      for (const [key, variant] of Object.entries({a, b})) {
        const name = washington.variants.find(pack => pack.id === variant.region)?.name
          ?? el(`region-${key}`).selectedOptions[0]?.textContent;
        el(`panel-${key}-heading`).textContent = `${key.toUpperCase()} · ${name}`;
        frames[key].title = `${key.toUpperCase()}: ${name}`;
      }
    }
    if (styleSystemsMode) {
      el('panel-a-heading').textContent = styleNextMode ? 'A - Field Atlas Pro'
        : styleInvertMode ? 'A - Classic Optimized'
        : revisedStyleMode ? 'A - Field Atlas (Depth)' : 'A - Field Atlas';
      el('panel-b-heading').textContent = styleNextMode ? 'B - Classic Optimized'
        : styleInvertMode ? 'B - Classic Inverted'
        : guidedMode === 'style-alpine' ? 'B - Alpine Blueprint'
        : revisedStyleMode ? 'B - Night Signal (iPhone Relief)' : 'B - Night Signal';
    }
  }
  function frameRegion(region) {
    state.camera = {...state.camera, ...landmarks[region]};
  }
  function actionStatus(text = '') { el('action-status').textContent = text; }

  // Guided A/B mode: fixed rounds over the shared pack, flat camera, A kept at
  // the current web defaults and B at a stronger fixed hillshade intensity.
  // The opt-in ?guided=highlights variation instead compares identical default
  // intensities with B's hillshade highlight tone muted.
  const highlightsMode = guidedMode === 'highlights';
  const wideReliefMode = guidedMode === 'wide-relief';
  const moderateReliefMode = guidedMode === 'moderate-relief';
  const shadowLiftMode = guidedMode === 'shadow-lift';
  const overviewFinalMode = guidedMode === 'overview-final';
  const roadClutterMode = guidedMode === 'road-clutter';
  const trailClutterMode = guidedMode === 'trail-clutter';
  const accessContextMode = guidedMode === 'access-context';
  const santaCruzMode = guidedMode === 'santa-cruz';
  const trackIncrementMode = guidedMode === 'track-increment';
  const zoomAdaptiveMode = guidedMode === 'zoom-adaptive';
  const allMapsMode = guidedMode === 'all-maps';
  const fadeSpeedMode = guidedMode === 'fade-speed';
  const roadToneMode = guidedMode === 'road-tone';
  const lineColorMode = guidedMode === 'line-color';
  const lineTypeMode = guidedMode === 'line-type';
  const labelDeferMode = guidedMode === 'label-defer';
  const labelColorMode = guidedMode === 'label-color';
  const labelWarmMode = guidedMode === 'label-warm';
  const labelLiftMode = guidedMode === 'label-lift';
  const labelCrispMode = guidedMode === 'label-crisp';
  const styleNextMode = guidedMode === 'style-next';
  const styleInvertMode = guidedMode === 'style-invert';
  const revisedStyleMode = guidedMode === 'style-depth' || guidedMode === 'style-alpine';
  const styleSystemsMode = guidedMode === 'style-systems' || revisedStyleMode || styleNextMode || styleInvertMode;
  const allMapsStyleMode = allMapsMode || fadeSpeedMode || roadToneMode || lineColorMode || lineTypeMode || labelDeferMode || labelColorMode || labelCrispMode || labelWarmMode || labelLiftMode || styleSystemsMode;
  const reliefOverviewMode = wideReliefMode || moderateReliefMode || shadowLiftMode;
  const overviewIntensity = moderateReliefMode || shadowLiftMode ? 0.35 : 0.20;
  const rounds = washingtonMode ? [
    [washingtonFull, washington.camera.center, washington.camera.zoom],
    [washingtonFull, [-122.3321, 47.6062], 10.5],
    [washingtonFull, [-121.7400, 46.7860], 12.5]
  ] : allMapsStyleMode ? [
    ['tahoe', [-120.18, 38.93], 11, null],
    ['tahoe', [-120.032, 38.932], 12, null],
    ['yosemite', [-119.54, 37.79], 10.5, null],
    ['yosemite', [-119.59, 37.745], 12, null],
    ['glacier', [-113.718, 48.696], 11, null],
    ['glacier', [-113.718, 48.696], 12, null],
    ['santa-cruz', [-122.15, 37.15], 10.5, null],
    ['santa-cruz', [-122.098, 37.232], 12.5, null]
  ] : zoomAdaptiveMode ? [
    ['santa-cruz', [-122.15, 37.15], 10.5, null],
    ['santa-cruz', [-122.085, 37.052], 12.5, null],
    ['santa-cruz', [-122.122, 37.126], 13, null],
    ['santa-cruz', [-122.277, 37.107], 12, null],
    ['santa-cruz', [-122.098, 37.232], 12.5, null],
    ['glacier', [-113.718, 48.696], 12, null]
  ] : trackIncrementMode ? [
    ['santa-cruz', [-122.15, 37.15], 10.5, null],
    ['santa-cruz', [-122.085, 37.052], 12.5, null],
    ['santa-cruz', [-122.122, 37.126], 13, null],
    ['santa-cruz', [-122.277, 37.107], 12, null],
    ['santa-cruz', [-122.098, 37.232], 12.5, null],
    ['glacier', [-113.718, 48.696], 12, null]
  ] : santaCruzMode ? [
    ['santa-cruz', [-122.15, 37.15], 10.5, null],
    ['santa-cruz', [-122.085, 37.052], 12.5, null],
    ['santa-cruz', [-122.122, 37.126], 13, null],
    ['santa-cruz', [-122.277, 37.107], 12, null],
    ['santa-cruz', [-122.098, 37.232], 12.5, null],
    ['glacier', [-113.718, 48.696], 12, null]
  ] : accessContextMode ? [
    ['tahoe', [-120.032, 38.932], 11.3, null],
    ['tahoe', [-120.032, 38.932], 13, null],
    ['tahoe', [-120.163, 39.068], 12, null],
    ['tahoe', [-120.155, 38.835], 12, null],
    ['glacier', [-113.718, 48.696], 12, null]
  ] : trailClutterMode ? [
    ['tahoe', [-120.032, 38.932], 10.8, null],
    ['tahoe', [-120.032, 38.932], 13.5, null],
    ['tahoe', [-120.155, 38.835], 12, null],
    ['glacier', [-113.718, 48.696], 11, null],
    ['glacier', [-113.718, 48.696], 13.5, null],
    ['glacier', [-113.817, 48.679], 12, null]
  ] : roadClutterMode ? [
    ['tahoe', [-120.032, 38.932], 12, null],
    ['glacier', [-113.718, 48.696], 12, null]
  ] : overviewFinalMode ? [
    ['tahoe', [-120.18, 38.93], 8.8, 0.35],
    ['glacier', [-113.718, 48.696], 8.8, 0.35],
    ['tahoe', [-120.18, 38.93], 11.4, 0.35],
    ['glacier', [-113.718, 48.696], 11.5, 0.35]
  ] : reliefOverviewMode ? [
    ['tahoe', [-120.18, 38.93], 8.8, overviewIntensity],
    ['glacier', [-113.718, 48.696], 8.8, overviewIntensity]
  ] : highlightsMode ? [
    ['tahoe', [-120.18, 38.93], 9.8, null],
    ['glacier', [-113.718, 48.696], 9.8, null]
  ] : [
    ['tahoe', [-120.18, 38.93], 11.4, 0.9],
    ['tahoe', [-120.18, 38.93], 14, 0.45],
    ['glacier', [-113.718, 48.696], 11.5, 0.85],
    ['glacier', [-113.718, 48.696], 14, 0.45]
  ];
  const roundTitles = washingtonMode ? [
    'Washington · Statewide orientation',
    'Seattle / Puget Sound · Dense urban context',
    'Mount Rainier / Paradise · Mountain and contour detail'
  ] : allMapsStyleMode ? [
    'Tahoe - overview',
    'Tahoe - South Lake Tahoe detail',
    'Yosemite - overview',
    'Yosemite - Valley detail',
    'Glacier - overview',
    'Glacier - Logan Pass detail',
    'Santa Cruz - overview',
    'Santa Cruz - Castle Rock detail'
  ] : zoomAdaptiveMode ? [
    'Santa Cruz - full region overview',
    'Fall Creek / Felton - dense trails',
    'Boulder Creek - town roads detail',
    'Big Basin - Skyline-to-the-Sea',
    'Castle Rock / Saratoga Gap',
    'Glacier - Logan Pass control'
  ] : trackIncrementMode ? [
    'Santa Cruz - full region overview',
    'Fall Creek / Felton - dense trails',
    'Boulder Creek - town roads detail',
    'Big Basin - Skyline-to-the-Sea',
    'Castle Rock / Saratoga Gap',
    'Glacier - Logan Pass control'
  ] : santaCruzMode ? [
    'Santa Cruz - full region overview',
    'Fall Creek / Felton - dense trails',
    'Boulder Creek - town roads detail',
    'Big Basin - Skyline-to-the-Sea',
    'Castle Rock / Saratoga Gap',
    'Glacier - Logan Pass control'
  ] : accessContextMode ? [
    'South Lake Tahoe - overview',
    'South Lake Tahoe - detail',
    'Tahoe West Shore',
    'Echo Lakes - trail network',
    'Logan Pass'
  ] : trailClutterMode ? [
    'South Lake Tahoe - overview',
    'South Lake Tahoe - detail',
    'Echo Lakes - trail network',
    'Logan Pass - overview',
    'Logan Pass - detail',
    'Avalanche Creek - trail network'
  ] : roadClutterMode ? [
    'Tahoe · South Lake Tahoe',
    'Glacier · Logan Pass'
  ] : overviewFinalMode ? [
    'Tahoe · Wide overview',
    'Glacier · Wide overview',
    'Tahoe · Desolation overview',
    'Glacier · Logan Pass overview'
  ] : reliefOverviewMode ? [
    'Tahoe Â· Wide overview',
    'Glacier Â· Wide overview'
  ] : highlightsMode ? [
    'Tahoe Â· Desolation overview',
    'Glacier Â· Logan Pass overview'
  ] : [
    'Tahoe Â· Desolation overview',
    'Tahoe Â· Desolation close-up',
    'Glacier Â· Logan Pass overview',
    'Glacier Â· Logan Pass close-up'
  ];
  const guidedPrompt = washingtonMode
    ? 'How well do the contours, water, roads and labels communicate the landscape without hillshade?'
    : styleNextMode
    ? 'Which map is easier to use for finding labels, peaks, campsites, and following hiking trails?'
    : styleInvertMode
      ? 'Which terrain treatment makes elevation and trail lines easier to read?'
    : revisedStyleMode
    ? 'Which map makes ridges, valleys, and relative elevation easier to read without obscuring trails?'
    : styleSystemsMode
      ? 'Which style helps you find a place name, follow a hiking trail, and distinguish it from road access fastest?'
    : fadeSpeedMode
      ? 'Which fade timing keeps trails and tracks legible as you zoom in?'
    : roadToneMode
      ? 'Which road brightness reads better without losing the road network?'
    : lineColorMode
      ? 'Which makes roads and trails easier to tell apart at a glance?'
    : lineTypeMode
      ? 'Which makes roads and trails easier to tell apart at a glance?'
    : labelColorMode || labelWarmMode || labelLiftMode
      ? 'Which label color is easier to read and impossible to confuse with trails?'
    : labelCrispMode
      ? 'Which label rendering looks cleaner and crisper?'
    : labelDeferMode
      ? 'Which balances useful orientation labels against visual clutter?'
    : allMapsMode
    ? 'Which is easier to scan without losing the trails and roads you need?'
    : zoomAdaptiveMode
      ? 'Which is easier to scan without losing the trails and roads you need?'
    : trackIncrementMode
      ? 'Both panels quiet minor roads. Which better balances clutter reduction and access-track legibility?'
    : santaCruzMode
      ? 'Which is easier to scan without losing the trails and roads you need?'
      : accessContextMode
    ? 'Which makes hiking trails and major access roads easier to spot without losing useful local context?'
    : trailClutterMode
      ? 'Which makes the trail network easier to read without losing useful paths?'
    : roadClutterMode
      ? 'Which makes trails and main roads easier to pick out?'
    : overviewFinalMode
      ? 'Which makes the terrain easier to read without overly bright peaks or dark valleys?'
    : shadowLiftMode
      ? 'Which keeps shadowed valleys readable without washing out the terrain?'
      : highlightsMode || reliefOverviewMode
        ? 'Which keeps the mountains legible without looking too bright?'
        : 'Which makes ridges and valleys easier to read without obscuring trails?';
  let guidedIndex = 0;
  let guidedDone = false;
  let releaseGate = false;
  const picks = [];
  const voteButtons = {a: el('vote-a'), b: el('vote-b'), none: el('vote-none')};
  const roundNote = el('round-note');
  const submitNote = el('submit-note');
  const guidedNoteDetails = el('guided-note');

  function updateVoteButtons() {
    const enabled = ready.size === 2 && !guidedDone && !releaseGate;
    for (const button of Object.values(voteButtons)) button.disabled = !enabled;
    submitNote.disabled = !enabled || !roundNote.value.trim();
  }

  function applyRound(index) {
    const [region, center, zoom, intensity] = rounds[index];
    state.variants = washingtonMode ? {
      a: washingtonVariant(washingtonFull), b: washingtonVariant(washingtonFlat)
    } : {
      a: {region, terrain: false, hillshadeIntensity: shadowLiftMode ? intensity : null},
      b: {region, terrain: false, hillshadeIntensity: intensity}
    };
    if (highlightsMode) state.variants.b.hillshadeHighlight = 'muted';
    if (shadowLiftMode || overviewFinalMode) state.variants.b.hillshadeShadow = 'lifted';
    if (roadClutterMode) state.variants.b.roadDetail = 'quiet';
    if (trailClutterMode) state.variants.b.trailDetail = 'quiet';
    if (accessContextMode || santaCruzMode) {
      state.variants.b.roadDetail = 'quiet';
      state.variants.b.trackDetail = 'quiet';
    }
    if (trackIncrementMode) {
      state.variants.a.roadDetail = 'quiet';
      state.variants.b.roadDetail = 'quiet';
      state.variants.b.trackDetail = 'quiet';
    }
    if (zoomAdaptiveMode) {
      state.variants.b.roadDetail = 'zoomfade';
      state.variants.b.trackDetail = 'zoomfade';
    }
    if (allMapsMode) {
      state.variants.b.roadDetail = 'zoomfade';
      state.variants.b.trackDetail = 'zoomfade';
    }
    if (fadeSpeedMode) {
      // Single variable: fade recovery timing. Both panels zoom-fade minor
      // roads and tracks; B returns to full strength by z12 instead of z12.5.
      state.variants.a.roadDetail = 'zoomfade';
      state.variants.a.trackDetail = 'zoomfade';
      state.variants.b.roadDetail = 'zoomfade-fast';
      state.variants.b.trackDetail = 'zoomfade-fast';
    }
    if (roadToneMode) {
      // Single variable: road color brightness. Both panels zoom-fade
      // identically; only B mutes the road color.
      state.variants.a.roadDetail = 'zoomfade';
      state.variants.a.trackDetail = 'zoomfade';
      state.variants.b.roadDetail = 'zoomfade';
      state.variants.b.trackDetail = 'zoomfade';
      state.variants.b.roadTone = 'muted';
    }
    if (lineColorMode) {
      // Single variable: road hue. Roads shift to a cool steel tone that
      // cannot be confused with the warm brown trail network.
      state.variants.b.roadColor = 'steel';
    }
    if (lineTypeMode) {
      // Single variable: trail line type. Trails and tracks become dashed so
      // they read differently from solid road lines even in dim light.
      state.variants.b.trailLine = 'dashed';
    }
    if (labelDeferMode) {
      state.variants.b.labelFade = 'defer';
    }
    if (labelColorMode) {
      state.variants.b.labelColor = 'cool-white';
    }
    if (labelWarmMode) {
      state.variants.b.labelColor = 'warm-white';
    }
    if (labelLiftMode) {
      state.variants.b.labelColor = 'lift';
    }
    if (labelCrispMode) {
      state.variants.b.labelCrisp = 'strong';
    }
    if (styleSystemsMode) {
      state.variants.a.mapStyle = styleNextMode ? 'field-atlas-pro'
        : styleInvertMode ? 'classic-optimized'
        : revisedStyleMode ? 'field-atlas-depth' : 'field-atlas';
      state.variants.b.mapStyle = styleNextMode ? 'classic-optimized'
        : styleInvertMode ? 'classic-inverted'
        : guidedMode === 'style-alpine' ? 'alpine-blueprint'
        : revisedStyleMode ? 'night-signal-native' : 'night-signal';
    }
    state.camera = {center: [...center], zoom, bearing: 0, pitch: 0};
    el('guided-scene').textContent = roundTitles[index];
    el('guided-progress').textContent = `Test ${index + 1} of ${rounds.length}`;
    el('guided-prompt').textContent = guidedPrompt;
    renderSettings();
    renderPitch();
    sendVariant('a');
    sendVariant('b');
  }

  function finishGuided() {
    guidedDone = true;
    updateVoteButtons();
    el('guided').hidden = true;
    const list = el('guided-picks');
    list.textContent = '';
    for (const pick of picks) {
      const item = document.createElement('li');
      item.textContent = `Test ${pick.round} Â· ${roundTitles[pick.round - 1]} â€” ${pick.choice === 'note' ? `Note: ${pick.note}` : pick.choice === 'none' ? 'No difference' : pick.choice.toUpperCase()}`;
      list.append(item);
    }
    el('results-json').value = JSON.stringify(picks, null, 2);
    el('guided-results').hidden = false;
  }

  function vote(choice, keyboardDriven, note) {
    if (guidedDone || releaseGate || ready.size !== 2) return;
    if (choice === 'note' && !note) return;
    picks.push({round: guidedIndex + 1, choice, comparison: structuredClone(state), ...(note ? {note} : {})});
    roundNote.value = '';
    guidedNoteDetails.open = false;
    if (keyboardDriven) {
      // Require the held key to be released before the next round's buttons
      // arm, so a single deliberate press can never repeat into two votes.
      releaseGate = true;
      updateVoteButtons();
      document.addEventListener('keyup', () => {
        releaseGate = false;
        updateVoteButtons();
      }, {once: true});
    }
    guidedIndex += 1;
    if (guidedIndex >= rounds.length) finishGuided();
    else {
      applyRound(guidedIndex);
      updateVoteButtons();
    }
  }

  for (const [choice, button] of Object.entries(voteButtons)) {
    button.onclick = event => vote(choice, event.detail === 0);
  }
  roundNote.oninput = updateVoteButtons;
  submitNote.onclick = event => vote('note', event.detail === 0, roundNote.value.trim());
  el('restart').onclick = () => {
    picks.length = 0;
    guidedIndex = 0;
    guidedDone = false;
    releaseGate = false;
    roundNote.value = '';
    guidedNoteDetails.open = false;
    el('guided-results').hidden = true;
    el('guided').hidden = false;
    applyRound(0);
    updateVoteButtons();
  };

  window.addEventListener('message', event => {
    const key = Object.keys(frames).find(id => event.source === frames[id].contentWindow);
    if (!key) return;
    const message = readMessage(event, origin, frames[key].contentWindow);
    if (message?.type === READY) {
      ready.add(key);
      sendVariant(key);
      el('panel-status').textContent = ready.size === 2 ? 'Both panels ready. Camera linked.'
        : `Panel ${key.toUpperCase()} ready. Waiting for the other Terrain Lab panelâ€¦`;
      updateVoteButtons();
    } else if (message?.type === CAMERA && ready.has(key) && !sameCamera(state.camera, message.camera)) {
      state.camera = message.camera;
      renderPitch();
      sendCamera(key === 'a' ? 'b' : 'a');
    }
  });

  el('region-a').onchange = () => {
    const region = el('region-a').value;
    if (region === washingtonFull) {
      state.variants = {a: washingtonVariant(washingtonFull), b: washingtonVariant(washingtonFlat)};
    } else {
      for (const key of ['a', 'b']) {
        if (isWashington(state.variants[key].region)) {
          state.variants[key] = {region, terrain: false, hillshadeIntensity: null};
        } else state.variants[key].region = region;
      }
    }
    frameRegion(region);
    renderSettings();
    sendVariant('a');
    sendVariant('b');
  };
  el('region-b').onchange = () => {
    const region = el('region-b').value;
    if (isWashington(region)) state.variants.b = washingtonVariant(region);
    else if (isWashington(state.variants.b.region)) state.variants.b = {region, terrain: false, hillshadeIntensity: null};
    else state.variants.b.region = region;
    renderSettings();
    sendVariant('b');
  };
  el('frame-b').onclick = () => {
    frameRegion(state.variants.b.region);
    sendCamera('a');
    sendCamera('b');
  };
  for (const key of ['a', 'b']) {
    const input = el(`terrain-${key}`);
    input.onchange = () => {
      state.variants[key].terrain = input.checked;
      sendVariant(key);
    };
  }
  for (const key of ['a', 'b']) {
    const select = el(`map-style-${key}`);
    select.onchange = () => {
      const style = select.value;
      if (style && !MAP_STYLES.includes(style)) {
        renderSettings();
        actionStatus('Unknown map theme. No change applied.');
        return;
      }
      const variant = state.variants[key];
      const wasNoTerrain = variant.mapStyle === 'ultralight-no-terrain';
      if (style) variant.mapStyle = style;
      else delete variant.mapStyle;
      if (style === 'ultralight-no-terrain') {
        // The no-DEM theme has a strict wire contract: it must not ask the
        // iframe for a terrain mesh or the Lab's default relief ramp.
        variant.terrain = false;
        variant.hillshadeIntensity = 0;
      } else if (wasNoTerrain && variant.region !== washingtonFlat) {
        // Theme selection is the only hillshade control A has, and the fixed
        // zero was imposed by the no-DEM theme rather than chosen directly.
        // Returning to the Lab default keeps the reversal explicit for both
        // panels; the mesh stays off until the user re-enables it.
        variant.hillshadeIntensity = null;
      }
      if (variant.region === washingtonFlat) {
        // The staged no-terrain Washington pack has no DEM regardless of the
        // visual theme chosen for it.
        variant.terrain = false;
        variant.hillshadeIntensity = 0;
      }
      renderSettings();
      sendVariant(key);
      actionStatus();
    };
  }
  el('artifact-b').onchange = () => {
    if (el('artifact-b').value === 'candidate') state.variants.b.artifactSet = 'candidate';
    else delete state.variants.b.artifactSet;
    renderSettings();
    sendVariant('b');
  };
  el('default-hillshade').onchange = () => {
    state.variants.b.hillshadeIntensity = el('default-hillshade').checked ? null : 0.45;
    renderSettings();
    sendVariant('b');
  };
  el('intensity-b').onchange = () => {
    const input = el('intensity-b');
    if (!input.value || !input.reportValidity()) {
      input.value = state.variants.b.hillshadeIntensity;
      actionStatus('Hillshade intensity must be a number from 0 to 1. No change applied.');
      return;
    }
    state.variants.b.hillshadeIntensity = input.valueAsNumber;
    sendVariant('b');
    actionStatus();
  };
  el('pitch').oninput = () => {
    state.camera.pitch = el('pitch').valueAsNumber;
    renderPitch();
    sendCamera('a');
    sendCamera('b');
  };
  for (const dim of ['width', 'height']) {
    el(dim).onchange = () => {
      const viewport = {...state.viewport, [dim]: el(dim).valueAsNumber};
      if (viewportValid(viewport)) {
        state.viewport = viewport;
        actionStatus();
      } else {
        actionStatus('Viewport dimensions must be whole numbers from 240 to 1600. No change applied.');
      }
      renderViewport();
    };
  }
  el('export').onclick = () => {
    el('snapshot-json').value = JSON.stringify(state, null, 2);
    actionStatus('Comparison exported to the JSON text box.');
  };
  el('import').onclick = () => {
    try {
      const snapshot = parseSnapshot(el('snapshot-json').value);
      if (!washington && Object.values(snapshot.variants).some(variant => isWashington(variant.region))) {
        throw new Error('Staged Washington comparison packs are unavailable.');
      }
      state = snapshot;
    } catch (error) {
      actionStatus(`Import failed: ${error.message} No change applied.`);
      return;
    }
    renderViewport();
    renderPitch();
    renderSettings();
    sendVariant('a');
    sendVariant('b');
    actionStatus('Comparison imported.');
  };

  renderViewport();
  if (shadowLiftMode) {
    el('panel-a-heading').textContent = 'A · Default shadow';
    el('panel-b-heading').textContent = 'B · Lifted shadow';
  }
  if (overviewFinalMode) {
    el('panel-b-heading').textContent = 'B · Overview candidate';
  }
  if (roadClutterMode) {
    el('panel-b-heading').textContent = 'B · Quieter local roads';
  }
  if (trailClutterMode) {
    el('panel-b-heading').textContent = 'B · Quieter trail network';
  }
  if (accessContextMode) {
    el('panel-b-heading').textContent = 'B · Quieter roads and tracks';
  }
  applyRound(0);
  if (origin === 'null') {
    el('panel-status').textContent = 'Open this page through the local TrailMap pack server, not as a file.';
  } else {
    // Attach the message listener before navigating either same-origin iframe.
    for (const frame of Object.values(frames)) frame.src = `./index.html?compare=1${washington ? '&washington=1' : ''}`;
  }
});
