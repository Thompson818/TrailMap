/* Planner map toolbar. The planner owns region installation, layers and route editing. */
const TrailMapMapControls = (() => {
  const groups = ['Relief', 'Contours', 'Vegetation', 'Water', 'Roads', 'Trails', 'Peaks',
    'Facilities', 'Boundaries', 'Places', 'Labels'];
  const meshSourceId = 'region-terrain-mesh';
  const maxPitch = 60;
  const footprintInset = .025;
  const resultLimit = 20;
  const iconPaths = {
    maps: 'M3 5l6-2 6 2 6-2v16l-6 2-6-2-6 2zM9 3v16M15 5v16',
    search: 'M21 21l-5-5M18 10.5a7.5 7.5 0 1 1-15 0 7.5 7.5 0 0 1 15 0z',
    layers: 'm12 3 9 5-9 5-9-5zM3 12l9 5 9-5M3 16l9 5 9-5'
  };

  function node(tag, className, text) {
    const element = document.createElement(tag);
    if (className) element.className = className;
    if (text !== undefined) element.textContent = text;
    return element;
  }

  function button(className, text, label) {
    const element = node('button', className, text);
    element.type = 'button';
    if (label) element.setAttribute('aria-label', label);
    return element;
  }

  function icon(name) {
    const ns = 'http://www.w3.org/2000/svg';
    const svg = document.createElementNS(ns, 'svg');
    const path = document.createElementNS(ns, 'path');
    svg.setAttribute('class', 'cmc-icon');
    svg.setAttribute('viewBox', '0 0 24 24');
    svg.setAttribute('aria-hidden', 'true');
    path.setAttribute('d', iconPaths[name]);
    svg.append(path);
    return svg;
  }

  const fold = value => String(value ?? '').normalize('NFKD').replace(/\p{M}/gu, '')
    .toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ' ').trim();
  const displayKind = value => String(value || 'Place').replace(/[_-]+/g, ' ');
  const validCoordinate = value => Array.isArray(value) && value.length === 2 &&
    value.every(Number.isFinite) && Math.abs(value[0]) <= 180 && Math.abs(value[1]) <= 90;

  function matchRank(fields, query) {
    let best = Infinity;
    for (const value of fields) {
      const text = fold(value);
      if (text === query) return 0;
      if (text.startsWith(query)) best = Math.min(best, 1);
      else if (text.includes(query)) best = Math.min(best, 2);
    }
    return best;
  }

  function mount({map, regions, selectRegion, getRegionId, getFootprint, getSearchEntries,
    onLayerChange, preferredLayers, canEnterTerrain = () => true}) {
    const root = document.querySelector('.map-top-left');
    const actions = node('div', 'cmc-actions');
    actions.setAttribute('role', 'group');
    actions.setAttribute('aria-label', 'Map navigation');
    const panelStack = node('div', 'cmc-panel-stack');
    const cameraStatus = node('p', 'cmc-camera-status');
    cameraStatus.setAttribute('role', 'status');
    root.replaceChildren(actions, panelStack, cameraStatus);
    root.classList.add('cmc');

    let openPanel = null;
    let marker = null;
    let lastRegionId;
    let terrainActive = false;
    let evaluatingTerrain = false;

    function closePanel(restoreFocus = false) {
      if (!openPanel) return;
      const {panel, toggle} = openPanel;
      openPanel = null;
      panel.hidden = true;
      toggle.setAttribute('aria-expanded', 'false');
      syncTerrain();
      if (restoreFocus) toggle.focus({preventScroll: true});
    }

    function disclosure(key, title, label, render, focus) {
      const toggle = button(`cmc-action cmc-action-${key}`, undefined, label);
      const text = node('span', 'cmc-action-label', title);
      toggle.title = label;
      toggle.append(icon(key), text);
      const panel = node('section', 'cmc-panel');
      panel.id = `cmc-${key}-panel`;
      panel.hidden = true;
      const header = node('div', 'cmc-panel-heading');
      const heading = node('h2', '', title);
      heading.id = `${panel.id}-heading`;
      const close = button('cmc-panel-close', '×', `Close ${title.toLowerCase()}`);
      header.append(heading, close);
      panel.append(header);
      panel.setAttribute('aria-labelledby', heading.id);
      toggle.setAttribute('aria-controls', panel.id);
      toggle.setAttribute('aria-expanded', 'false');
      close.addEventListener('click', () => closePanel(true));
      const item = {panel, toggle, text};
      toggle.addEventListener('click', () => {
        const opening = openPanel !== item;
        closePanel();
        if (!opening) return;
        openPanel = item;
        panel.hidden = false;
        toggle.setAttribute('aria-expanded', 'true');
        syncTerrain();
        render();
        (focus() || close).focus({preventScroll: true});
      });
      actions.append(toggle);
      panelStack.append(panel);
      return item;
    }

    function searchField(panel, id, labelText, placeholder, render) {
      const label = node('label', 'cmc-field-label', labelText);
      label.htmlFor = id;
      const input = node('input', 'cmc-query');
      input.type = 'search';
      input.id = id;
      input.placeholder = placeholder;
      input.autocomplete = 'off';
      const feedback = node('p', 'cmc-caption');
      feedback.setAttribute('role', 'status');
      const list = node('ul', 'cmc-results');
      input.addEventListener('input', render);
      input.addEventListener('keydown', event => {
        if (event.key !== 'Enter' || event.isComposing) return;
        const first = list.querySelector('button');
        if (first) {
          event.preventDefault();
          first.click();
        }
      });
      panel.append(label, input, feedback, list);
      return {input, feedback, list};
    }

    function result(list, title, detail, activate, current = false) {
      const item = node('li');
      const control = button('cmc-result');
      if (current) control.setAttribute('aria-current', 'true');
      control.append(node('span', 'cmc-result-name', title), node('span', 'cmc-result-detail', detail));
      control.addEventListener('click', activate);
      item.append(control);
      list.append(item);
    }

    function clearMarker() {
      marker?.remove();
      marker = null;
    }

    const picker = disclosure('maps', 'Offline maps', 'Choose offline map', renderPicker,
      () => pickerField.input);
    const pickerField = searchField(picker.panel, 'cmc-picker-query', 'Find an offline map',
      'Search maps', renderPicker);
    const search = disclosure('search', 'Map search', 'Search offline map features', renderSearch,
      () => searchFieldControls.input);
    search.text.textContent = 'Search';
    const searchFieldControls = searchField(search.panel, 'cmc-feature-query', 'Find a map feature',
      'Trail, peak, lake…', renderSearch);
    const layers = disclosure('layers', 'Map layers', 'Choose map layer groups', syncLayers,
      () => layerInputs.values().next().value);
    layers.text.textContent = 'Layers';
    const layerList = node('div', 'cmc-layer-list');
    const layerInputs = new Map();
    for (const name of groups) {
      const group = name.toLowerCase();
      const label = node('label', 'cmc-layer-choice');
      const checkbox = node('input');
      checkbox.type = 'checkbox';
      checkbox.addEventListener('change', () => {
        onLayerChange(group, checkbox.checked);
        syncLayers();
      });
      label.append(checkbox, node('span', '', name));
      layerList.append(label);
      layerInputs.set(group, checkbox);
    }
    layers.panel.append(layerList);

    function syncLayers() {
      for (const [group, checkbox] of layerInputs) checkbox.checked = preferredLayers[group] === true;
    }

    function renderPicker() {
      const currentId = getRegionId();
      const name = regions.find(region => region.id === currentId)?.name;
      picker.text.textContent = name || 'Maps';
      const label = name ? `Choose offline map. Current map: ${name}` : 'Choose offline map';
      picker.toggle.setAttribute('aria-label', label);
      picker.toggle.title = label;
      const query = fold(pickerField.input.value);
      pickerField.list.replaceChildren();
      for (const region of regions) {
        if (query && !Number.isFinite(matchRank([region.name, region.id, region.detail], query))) continue;
        const current = region.id === currentId;
        result(pickerField.list, region.name, current ? 'Current map · reset overview' :
          (region.detail || 'Switch to this map'), () => {
          closePanel(true);
          resetTerrain();
          clearMarker();
          searchFieldControls.input.value = '';
          selectRegion(region);
          refresh();
        }, current);
      }
      pickerField.feedback.textContent = pickerField.list.children.length ? '' : 'No offline maps match.';
    }

    function renderSearch() {
      const entries = getSearchEntries();
      const {input, list, feedback} = searchFieldControls;
      const currentName = regions.find(region => region.id === getRegionId())?.name;
      const query = fold(input.value);
      list.replaceChildren();
      if (!Array.isArray(entries)) {
        feedback.textContent = 'Search data is not available yet.';
        return;
      }
      if (!query) {
        feedback.textContent = `Search ${currentName || 'the selected map'} offline.`;
        return;
      }
      const matches = entries.filter(entry => validCoordinate(entry?.coordinate))
        .map(entry => ({
          entry,
          rank: matchRank([entry.name, entry.kind, ...(Array.isArray(entry.aliases) ? entry.aliases : [])], query)
        }))
        .filter(({rank}) => Number.isFinite(rank))
        .sort((a, b) => a.rank - b.rank || String(a.entry.name ?? '').localeCompare(String(b.entry.name ?? '')));
      const count = matches.length;
      feedback.textContent = count > resultLimit ? `Showing ${resultLimit} of ${count} results.` :
        count ? `${count} result${count === 1 ? '' : 's'}.` : 'No results in this offline map.';
      for (const {entry} of matches.slice(0, resultLimit)) {
        result(list, entry.name || displayKind(entry.kind), displayKind(entry.kind), () => {
          resetTerrain();
          const {zoom} = map.calculateCameraOptionsFromTo(entry.coordinate, 1609.344, entry.coordinate, 0);
          map.jumpTo({center: entry.coordinate, zoom});
          clearMarker();
          const element = node('div', 'cmc-search-marker');
          element.setAttribute('role', 'img');
          element.setAttribute('aria-label', `Search result: ${entry.name || displayKind(entry.kind)}`);
          element.append(node('span'));
          marker = new maplibregl.Marker({element}).setLngLat(entry.coordinate).addTo(map);
          closePanel(true);
        });
      }
    }

    const terrainToggle = button('cmc-action cmc-terrain-toggle', '3D', '3D terrain preview');
    terrainToggle.title = '3D terrain preview';
    terrainToggle.setAttribute('aria-controls', 'cmc-camera');
    terrainToggle.setAttribute('aria-describedby', 'cmc-camera-status');
    cameraStatus.id = 'cmc-camera-status';
    const camera = node('section', 'cmc-panel cmc-camera');
    camera.id = 'cmc-camera';
    camera.setAttribute('aria-label', '3D camera controls');
    const rotateLeft = button('cmc-action', '↶', 'Rotate left');
    const rotateRight = button('cmc-action', '↷', 'Rotate right');
    const north = button('cmc-action', '↑', 'Reset north');
    for (const control of [rotateLeft, rotateRight, north]) control.title = control.getAttribute('aria-label');
    const tiltLabel = node('label', 'cmc-tilt', 'Tilt');
    const tilt = node('input');
    tilt.type = 'range';
    tilt.min = '0';
    tilt.max = String(maxPitch);
    const tiltValue = node('span', 'cmc-tilt-value');
    tiltValue.setAttribute('aria-hidden', 'true');
    tiltLabel.append(tilt, tiltValue);
    camera.append(rotateLeft, rotateRight, north, tiltLabel);
    actions.append(terrainToggle);
    panelStack.append(camera);

    function syncTilt() {
      tilt.value = String(Math.round(map.getPitch()));
      tiltValue.textContent = `${tilt.value}°`;
      tilt.setAttribute('aria-valuetext', `${tilt.value} degrees`);
    }

    function syncTerrain() {
      terrainToggle.setAttribute('aria-pressed', String(terrainActive));
      camera.hidden = !terrainActive || !!openPanel;
      syncTilt();
    }

    function resetTerrain() {
      cameraStatus.textContent = '';
      if (!terrainActive && !map.getSource(meshSourceId)) return;
      if (camera.contains(document.activeElement)) terrainToggle.focus({preventScroll: true});
      terrainActive = false;
      syncTerrain();
      map.stop();
      if (map.getTerrain()?.source === meshSourceId) map.setTerrain(null);
      if (map.getSource(meshSourceId)) map.removeSource(meshSourceId);
      map.dragRotate?.disable();
      map.touchPitch?.disable();
      map.touchZoomRotate?.disableRotation?.();
      map.jumpTo({pitch: 0, bearing: 0});
      map.setMaxPitch(0);
    }

    function footprintAllowsTerrain() {
      const footprint = getFootprint();
      if (!Array.isArray(footprint) || footprint.length !== 4 || !footprint.every(Number.isFinite)) return false;
      const [west, south, east, north] = footprint;
      const bounds = map.getBounds();
      return bounds.getWest() > west + footprintInset && bounds.getEast() < east - footprintInset &&
        bounds.getSouth() > south + footprintInset && bounds.getNorth() < north - footprintInset;
    }

    function outsideTerrain() {
      resetTerrain();
      cameraStatus.textContent = 'Zoom in farther inside the offline map to use 3D.';
    }

    function startTerrain() {
      if (!canEnterTerrain()) {
        cameraStatus.textContent = 'Finish editing or exporting to use 3D.';
        return;
      }
      const regionId = getRegionId();
      const sources = map.getStyle()?.sources;
      const definition = sources?.[`${regionId}-terrain`] ?? sources?.['region-terrain'];
      if (!regionId || !getFootprint() || definition?.type !== 'raster-dem') {
        cameraStatus.textContent = '3D is unavailable until the offline map finishes loading.';
        return;
      }
      if (!footprintAllowsTerrain()) {
        outsideTerrain();
        return;
      }
      cameraStatus.textContent = '';
      terrainActive = true;
      evaluatingTerrain = true;
      try {
        // Check the pitched view before attaching a DEM, then recheck with terrain applied.
        map.setMaxPitch(maxPitch);
        map.jumpTo({pitch: 40});
        if (!footprintAllowsTerrain()) {
          outsideTerrain();
          return;
        }
        map.addSource(meshSourceId, {...definition});
        map.setTerrain({source: meshSourceId, exaggeration: 1});
        if (!footprintAllowsTerrain()) {
          outsideTerrain();
          return;
        }
        map.dragRotate?.enable();
        map.touchPitch?.enable();
        map.touchZoomRotate?.enableRotation?.();
        syncTerrain();
      } catch {
        resetTerrain();
        cameraStatus.textContent = '3D is unavailable for this map.';
      } finally {
        evaluatingTerrain = false;
      }
    }

    function guardTerrain() {
      if (terrainActive && !evaluatingTerrain && !footprintAllowsTerrain()) outsideTerrain();
    }

    terrainToggle.addEventListener('click', () => {
      closePanel();
      if (terrainActive) resetTerrain();
      else startTerrain();
    });
    function rotate(delta) {
      if (terrainActive) map.jumpTo({bearing: map.getBearing() + delta});
    }
    rotateLeft.addEventListener('click', () => rotate(-15));
    rotateRight.addEventListener('click', () => rotate(15));
    north.addEventListener('click', () => {
      if (terrainActive) map.jumpTo({bearing: 0});
    });
    tilt.addEventListener('input', () => {
      if (terrainActive) map.jumpTo({pitch: Number(tilt.value)});
    });
    map.on('move', guardTerrain);
    map.on('resize', guardTerrain);
    map.on('pitch', syncTilt);
    document.addEventListener('click', event => {
      if (!root.contains(event.target)) closePanel();
    });
    document.addEventListener('focusin', event => {
      if (!root.contains(event.target)) closePanel();
    });
    document.addEventListener('keydown', event => {
      if (event.key !== 'Escape' || event.defaultPrevented || event.isComposing) return;
      if (openPanel) closePanel(true);
      else if (terrainActive && root.contains(document.activeElement)) {
        resetTerrain();
        terrainToggle.focus({preventScroll: true});
      } else return;
      event.preventDefault();
      event.stopPropagation();
    }, true);

    function refresh() {
      const regionId = getRegionId();
      if (regionId !== lastRegionId) {
        resetTerrain();
        clearMarker();
        searchFieldControls.input.value = '';
        lastRegionId = regionId;
      }
      if (terrainActive && map.getTerrain()?.source !== meshSourceId) resetTerrain();
      renderPicker();
      renderSearch();
      syncLayers();
      syncTerrain();
      guardTerrain();
    }

    refresh();
    return {resetTerrain, refresh};
  }

  return {mount};
})();
