import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdtemp, readFile, readdir, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { setTimeout as delay } from 'node:timers/promises';

const [address = 'http://127.0.0.1:4176/', exportPath] = process.argv.slice(2);
const bundleFixturePath = fileURLToPath(new URL('../Tests/Fixtures/tahoe-qa.trailmaproute', import.meta.url));
const url = new URL(address);
assert(['http:', 'https:'].includes(url.protocol) && ['127.0.0.1', 'localhost', '[::1]'].includes(url.hostname),
  'Pass the URL of a running local planner server');
const chrome = process.env.TRAILMAP_CHROME || (process.platform === 'darwin'
  ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome' : 'chromium');
const scratch = await mkdtemp(join(tmpdir(), 'trailmap-browser-'));
const browser = spawn(chrome, ['--headless=new', '--remote-debugging-port=0',
  `--user-data-dir=${join(scratch, 'profile')}`, '--no-first-run', '--window-size=1440,900', 'about:blank'],
{ stdio: 'ignore' });
let launchError;
let socket;
const stopped = new Promise(resolve => browser.once('close', resolve));
browser.on('error', error => { launchError = error; });

async function waitFor(label, probe, timeout = 15000) {
  const end = performance.now() + timeout;
  const start = performance.now();
  while (performance.now() < end) {
    if (launchError) throw launchError;
    const result = await probe();
    if (result) {
      console.log(`${label}: ${((performance.now() - start) / 1000).toFixed(2)}s`);
      return result;
    }
    await delay(100);
  }
  throw new Error(`Timed out waiting for ${label}`);
}

try {
  const port = await waitFor('Chrome ready', async () => {
    try {
      return (await readFile(join(scratch, 'profile', 'DevToolsActivePort'), 'utf8')).split('\n')[0];
    } catch (error) {
      if (error.code !== 'ENOENT') throw error;
    }
  });
  const targets = await fetch(`http://127.0.0.1:${port}/json/list`, {signal: AbortSignal.timeout(5000)});
  assert(targets.ok, 'Chrome returned its page targets');
  const tab = (await targets.json()).find(target => target.type === 'page');
  assert(tab?.webSocketDebuggerUrl, 'Chrome provided a page debugger');
  socket = new WebSocket(tab.webSocketDebuggerUrl);
  await waitFor('Chrome debugger connected', () => socket.readyState === WebSocket.OPEN, 5000);

  let id = 0;
  const pending = new Map();
  const errors = [];
  socket.addEventListener('message', ({data}) => {
    const message = JSON.parse(data);
    pending.get(message.id)?.(message);
    if (message.method === 'Runtime.exceptionThrown') errors.push(message.params.exceptionDetails);
    if (message.method === 'Runtime.consoleAPICalled' && message.params.type === 'error') {
      errors.push(message.params.args.map(arg => arg.value ?? arg.description));
    }
  });
  async function command(method, params = {}) {
    const request = ++id;
    try {
      const reply = await new Promise((resolve, reject) => {
        const timer = setTimeout(() => reject(new Error(`Chrome did not respond to ${method}`)), 5000);
        pending.set(request, message => { clearTimeout(timer); resolve(message); });
        socket.send(JSON.stringify({id: request, method, params}));
      });
      if (reply.error) throw new Error(`${method}: ${reply.error.message}`);
      return reply.result;
    } finally {
      pending.delete(request);
    }
  }
  async function evaluate(expression) {
    const result = await command('Runtime.evaluate', {expression, returnByValue: true});
    if (result.exceptionDetails) throw new Error(JSON.stringify(result.exceptionDetails));
    return result.result.value;
  }
  const until = (label, expression) => waitFor(label, () => evaluate(expression));
  const fillSearch = (id, value) => evaluate(`(() => {
    const input = document.getElementById(${JSON.stringify(id)});
    input.value = ${JSON.stringify(value)};
    input.dispatchEvent(new Event('input', {bubbles: true}));
  })()`);
  async function setFileInput(selector, path) {
    const documentNode = await command('DOM.getDocument', {depth: -1});
    const node = await command('DOM.querySelector', {nodeId: documentNode.root.nodeId, selector});
    assert(node.nodeId, `${selector} exists`);
    await command('DOM.setFileInputFiles', {files: [path], nodeId: node.nodeId});
  }
  const clickRegion = async name => {
    await evaluate(`document.querySelector('.cmc-action-maps').click()`);
    await fillSearch('cmc-picker-query', name);
    const choices = await evaluate(`[...document.querySelectorAll('#cmc-maps-panel .cmc-result-name')].map(el => el.textContent)`);
    assert.equal(choices.length, 1);
    assert(choices[0].includes(name));
    await evaluate(`document.querySelector('#cmc-maps-panel .cmc-result').click()`);
    await until(`${name} shown on map picker`, `document.querySelector('.cmc-action-maps').textContent.includes(${JSON.stringify(name)})
      && document.querySelector('#cmc-maps-panel').hidden`);
  };

  await command('Runtime.enable');
  await command('Browser.setDownloadBehavior', {behavior: 'allow', downloadPath: scratch});
  const navigation = await command('Page.navigate', {url: url.href});
  assert(!navigation.errorText, navigation.errorText);
  await until('planner and map style ready', `typeof map !== 'undefined' && map.isStyleLoaded?.()
    && document.querySelector('.cmc-action-maps')?.textContent.includes('Tahoe')`);
  assert.equal(await evaluate(`document.querySelectorAll('#region-list, #search, #layer-menu-button').length`), 0);
  assert.equal(await evaluate(`document.querySelectorAll('#new-segment, #segment-list, #active-segment-label').length`), 0,
    'segment management is not exposed in the planner UI');
  assert(await evaluate(`document.querySelector('#route-file-input').accept.includes('.trailmaproute')`),
    'route file input accepts iPhone route bundles');
  assert(await evaluate(`!!document.querySelector('.map-center-crosshair')`), 'center crosshair is present');
  assert.equal(await evaluate(`document.querySelectorAll('input[name="next-leg-mode"]').length`), 2,
    'next-leg mode exposes trail-following and straight-line choices');
  assert.equal(await evaluate(`document.querySelector('#save-route').disabled`), true,
    'save is unavailable before a route has two points');
  const visibleControls = () => evaluate(`[...document.querySelectorAll('.cmc-actions > button')].every(button => {
    const box = button.getBoundingClientRect();
    return box.width > 0 && box.height > 0 && box.left >= 0 && box.right <= innerWidth + 1;
  }) && document.querySelectorAll('.cmc-actions > button').length === 4`);
  assert(await visibleControls(), 'maps, search, layers and 3D fit on desktop');
  assert.equal(await evaluate(`document.querySelector('#included-routes-panel').hidden`), true);
  assert(await evaluate(`!!document.querySelector('#open-route-library')`), 'planner exposes an explicit Open route control');
  await evaluate(`document.querySelector('#open-route-library').click()`);
  await until('route browser lists saved and preloaded routes', `!document.querySelector('#route-browser').classList.contains('hidden')
    && [...document.querySelectorAll('#route-browser-saved-list .route-browser-item')].some(row => row.textContent.includes('Route 1'))
    && [...document.querySelectorAll('#route-browser-included-list .route-browser-item')].some(row => row.textContent.includes('Bridalveil Fall Trail'))`);
  await fillSearch('route-browser-search', 'bridalveil');
  await until('route browser search filters preloaded routes', `(() => {
    const rows = document.querySelectorAll('#route-browser-included-list .route-browser-item');
    return rows.length === 1 && rows[0].textContent.includes('Bridalveil Fall Trail');
  })()`);
  await evaluate(`document.querySelector('#route-browser-included-list .route-browser-item').click()`);
  await until('preloaded route opens from library and switches to Yosemite', `(() => {
    const selected = document.querySelector('#route-picker option:checked');
    return document.querySelector('#route-browser').classList.contains('hidden')
      && selected?.textContent.includes('Bridalveil Fall Trail')
      && document.querySelector('.cmc-action-maps').textContent.includes('Yosemite')
      && continuousActiveRoutePoints().length >= 2
      && document.querySelectorAll('.waypoint-row').length === continuousActiveRoutePoints().length;
  })()`);
  await until('Yosemite catalog visible', `!document.querySelector('#included-routes-panel').hidden
    && [...document.querySelectorAll('.included-route-option')].some(row => row.textContent.includes('Bridalveil Fall Trail'))`);
  await evaluate(`[...document.querySelectorAll('.included-route-option')]
    .find(row => row.textContent.includes('Bridalveil Fall Trail')).click()`);
  const layers = "['included-route-casing','included-route-line','included-route-chevron']";
  await until('Bridalveil detail and direction layer ready', `!document.querySelector('#included-route-detail').hidden
    && document.querySelector('#included-route-name').textContent === 'Bridalveil Fall Trail'
    && document.querySelector('#included-route-provenance').textContent.includes('National Park Service')
    && ${layers}.every(id => map.getLayer(id)) && map.hasImage('route-chevron')`);
  assert(await evaluate(`!!document.querySelector('#included-route-open')`), 'included routes can be opened in the planner');
  await evaluate(`document.querySelector('#included-route-open').click()`);
  await until('included route opened as editable planner route', `(() => {
    const selected = document.querySelector('#route-picker option:checked');
    return selected?.textContent.includes('Bridalveil Fall Trail')
      && continuousActiveRoutePoints().length >= 2
      && document.querySelectorAll('.waypoint-row').length === continuousActiveRoutePoints().length;
  })()`);
  await evaluate(`document.querySelector('#included-route-export').click()`);
  const downloaded = await waitFor('route export downloaded', async () => (
    await readdir(scratch)).find(file => file.endsWith('.trailmap-route.json')));
  const bytes = await readFile(join(scratch, downloaded));
  const exported = JSON.parse(bytes);
  assert.equal(exported.format, 'trailmap-route');
  assert.equal(exported.version, 1);
  const segment = exported.route.segments[0];
  assert.deepEqual(segment.localLegs[0].parts.map(part => part.kind), ['network']);
  assert.deepEqual(segment.localLegs[0].parts[0].coordinates, segment.geometry);
  assert(segment.elevation.samples.length > 1, 'baked elevation samples travel with the route');

  const copiedRouteText = bytes.toString().split(exported.route.id).join(`${exported.route.id}-copy`);
  const copiedRoute = JSON.parse(copiedRouteText);
  copiedRoute.route.name = `${copiedRoute.route.name} copy`;
  const copiedRoutePath = join(scratch, 'copied-route.trailmap-route.json');
  await writeFile(copiedRoutePath, JSON.stringify(copiedRoute));
  await setFileInput('#route-file-input', copiedRoutePath);
  await until('route file opened as editable planner route', `(() => {
    const selected = document.querySelector('#route-picker option:checked');
    return selected?.textContent.includes('Bridalveil Fall Trail copy')
      && continuousActiveRoutePoints().length >= 2
      && document.querySelectorAll('.waypoint-row').length === continuousActiveRoutePoints().length;
  })()`);
  assert.equal(await evaluate(`new Set(routes.map(route => route.id)).size`), await evaluate(`routes.length`),
    'opening a route file appends a distinct route instead of overwriting');
  await until('save becomes available for opened route', `!document.querySelector('#save-route').disabled`);
  await evaluate(`document.querySelector('#save-route').click()`);
  const savedRouteDebug = await evaluate(`({active: activeRoute().id, saved: JSON.parse(localStorage.getItem('trailmap.savedRoutes')||'[]').map(route => route.id)})`);
  assert(savedRouteDebug.saved.includes(savedRouteDebug.active),
    `Save writes the active route to the saved-route store (${JSON.stringify(savedRouteDebug)})`);
  await evaluate(`document.querySelector('#new-route').click()`);
  await until('new continuous route is empty', `document.querySelectorAll('.waypoint-row').length === 0`);
  await evaluate(`document.querySelector('#open-route-library').click()`);
  await until('saved route is visible in route browser', `(() => {
    const row = [...document.querySelectorAll('#route-browser-saved-list .route-browser-item')]
      .find(row => row.textContent.includes('Bridalveil Fall Trail copy'));
    return row?.textContent.includes('Saved on this device');
  })()`);
  await evaluate(`[...document.querySelectorAll('#route-browser-saved-list .route-browser-item')]
    .find(row => row.textContent.includes('Bridalveil Fall Trail copy')).click()`);
  await until('saved route reopens from route browser', `document.querySelector('#route-browser').classList.contains('hidden')
    && document.querySelectorAll('.waypoint-row').length === continuousActiveRoutePoints().length
    && continuousActiveRoutePoints().length >= 2`);
  await setFileInput('#route-file-input', bundleFixturePath);
  await until('iPhone route bundle opened as one continuous editable route', `(() => {
    return activeRoute().id === 'route-1'
      && activeRoute().segments.length === 2
      && continuousActiveRoutePoints().length === 3
      && document.querySelectorAll('.waypoint-row').length === 3;
  })()`);
  assert.equal(await evaluate(`activeRoute().segments[1].draftLegModes['p2->p3']`), 'line',
    'bundle import preserves the explicit straight-line leg intent');
  assert(await evaluate(`pins.some(pin => pin.id === 'pin-1' && pin.icon === 'trailhead')`),
    'bundle import merges valid route pins');
  const bundleRoundTrip = JSON.parse(await evaluate(`JSON.stringify(routeInterchange(activeRoute()))`));
  assert.equal(bundleRoundTrip.format, 'trailmap-route');
  assert.equal(bundleRoundTrip.version, 1);
  assert.deepEqual(bundleRoundTrip.route.segments.map(segment => segment.points.map(point => point.id)), [['p1', 'p2'], ['p2', 'p3']],
    'bundle-to-web export preserves segmented structure and shared point ids');
  assert.equal(bundleRoundTrip.route.segments[1].localLegs[0].routingMode, 'line',
    'bundle-to-web export preserves the straight-line routing mode');
  assert.equal(bundleRoundTrip.route.pins[0].id, 'pin-1',
    'bundle-to-web export carries the imported pin');
  await evaluate(`document.querySelector('#new-route').click()`);
  await until('empty draft selected for Tahoe editing', `document.querySelectorAll('.waypoint-row').length === 0`);

  await evaluate(`(() => {
    const input = document.querySelector('#included-route-search');
    input.value = 'half dome';
    input.dispatchEvent(new Event('input', {bubbles: true}));
  })()`);
  await until('search filters to Half Dome', `(() => {
    const rows = document.querySelectorAll('.included-route-option');
    return rows.length === 1 && rows[0].textContent.includes('Half Dome');
  })()`);
  await evaluate(`document.querySelector('.included-route-option').click()`);
  await until('filtered route highlighted before region switch',
    `document.querySelector('#included-route-name').textContent.includes('Half Dome')
    && ${layers}.every(id => map.getLayer(id))`);
  await clickRegion('Tahoe');
  await until('Tahoe clears included routes and highlight', `document.querySelector('#included-routes-panel').hidden
    && ${layers}.every(id => !map.getLayer(id))`);
  await until('Tahoe search data ready', `cartographyInstalledRegion === 'tahoe' && cartographySearch.length > 0`);
  await evaluate(`document.dispatchEvent(new KeyboardEvent('keydown', {key:'k', ctrlKey:true, bubbles:true}))`);
  assert.equal(await evaluate(`document.activeElement.id`), 'cmc-feature-query');
  await fillSearch('cmc-feature-query', 'Mount Tallac');
  await evaluate(`[...document.querySelectorAll('#cmc-search-panel .cmc-result')].find(el => el.textContent.includes('Mount Tallac')).click()`);
  assert(await evaluate(`!!document.querySelector('.cmc-search-marker[aria-label="Search result: Mount Tallac"]')`));
  assert(await evaluate(`(() => {
    const match = cartographySearch.find(entry => entry.name === 'Mount Tallac' &&
      Math.abs(entry.coordinate[0] - map.getCenter().lng) < 0.0001 &&
      Math.abs(entry.coordinate[1] - map.getCenter().lat) < 0.0001);
    return !!match && Math.abs(map.getZoom() - map.calculateCameraOptionsFromTo(match.coordinate, 1609.344, match.coordinate, 0).zoom) < .001;
  })()`), 'feature search centers the one-mile camera');
  await evaluate(`document.querySelector('.cmc-action-search').click()`);
  await fillSearch('cmc-feature-query', '38.90, -120.10');
  await evaluate(`document.querySelector('#cmc-search-panel .cmc-result').click()`);
  assert(await evaluate(`Math.abs(map.getCenter().lat - 38.90) < .0001 && Math.abs(map.getCenter().lng + 120.10) < .0001`));
  await evaluate(`document.querySelector('.cmc-action-layers').click()`);
  assert.equal(await evaluate(`document.querySelectorAll('#cmc-layers-panel input[type=checkbox]').length`), 11);
  const toggleContours = () => evaluate(`[...document.querySelectorAll('#cmc-layers-panel label')]
    .find(label => label.textContent === 'Contours').querySelector('input').click()`);
  await toggleContours();
  assert.equal(await evaluate(`map.getLayoutProperty('contours-index', 'visibility')`), 'none');
  await toggleContours();
  assert.notEqual(await evaluate(`map.getLayoutProperty('contours-index', 'visibility')`), 'none');
  await evaluate(`document.querySelector('#cmc-layers-panel .cmc-panel-close').click()`);
  await evaluate(`document.querySelector('#add-waypoint').click()`);
  await until('center-control point added', `continuousActiveRoutePoints().length === 1`);
  assert(await evaluate(`(() => {
    const point = continuousActiveRoutePoints()[0];
    return Math.abs(point.coordinates[0] - map.getCenter().lng) < 0.000001
      && Math.abs(point.coordinates[1] - map.getCenter().lat) < 0.000001
      && point.color === activeSegment().color;
  })()`), 'Add point at center uses the camera center and inherits the route color');
  await evaluate(`document.querySelector('input[name="next-leg-mode"][value="line"]').click()`);
  await evaluate(`void map.fire('dblclick', {lngLat:{lng:-120.096,lat:38.90}})`);
  await until('straight-line next leg added', `continuousActiveRoutePoints().length === 2
    && activeSegment().draftLegModes?.[routeLegKey(activeSegment().points[0], activeSegment().points[1])] === 'line'`);
  await evaluate(`document.querySelector('input[name="next-leg-mode"][value="magnet"]').click()`);
  assert.equal(await evaluate(`activeSegment().draftLegModes?.[routeLegKey(activeSegment().points[0], activeSegment().points[1])]`), 'line',
    'changing the next-leg mode does not rewrite existing legs');
  await evaluate(`void map.fire('dblclick', {lngLat:{lng:-120.092,lat:38.902}})`);
  await until('trail-following next leg added after switching modes', `continuousActiveRoutePoints().length === 3
    && activeSegment().draftLegModes?.[routeLegKey(activeSegment().points[1], activeSegment().points[2])] === 'magnet'
    && activeSegment().draftLegModes?.[routeLegKey(activeSegment().points[0], activeSegment().points[1])] === 'line'`);
  await until('straight-line leg rendered', `(() => {
    const prefix = 'route-' + activeRoute().id + '-' + activeSegment().id;
    return map.getSource(prefix + '-direct')?.serialize().data.features.length > 0;
  })()`);
  const editPointColor = value => evaluate(`(() => {
    const select = document.querySelectorAll('.waypoint-color')[1];
    select.value = ${JSON.stringify(value)};
    select.dispatchEvent(new Event('change',{bubbles:true}));
  })()`);
  const legHasColor = color => evaluate(`(() => {
    const prefix = 'route-' + activeRoute().id + '-' + activeSegment().id;
    return ['network', 'direct'].some(kind => map.getSource(prefix + '-' + kind)?.serialize().data.features
      .some(feature => feature.properties.color === ${JSON.stringify(color)}));
  })()`);
  await editPointColor('#4387d1');
  assert.equal(await evaluate(`JSON.parse(localStorage.getItem('trailmap.routes')).find(route => route.id === activeRoute().id).segments[0].points[1].color`), '#4387d1');
  assert.equal(await evaluate(`routeInterchange(activeRoute()).route.segments[0].points[1].color`), '#4387d1');
  assert(await legHasColor('#4387d1'), 'the destination point colors the incoming leg');
  await editPointColor('');
  assert.equal(await evaluate(`JSON.parse(localStorage.getItem('trailmap.routes')).find(route => route.id === activeRoute().id).segments[0].points[1].color`), undefined);
  assert(await legHasColor(await evaluate(`activeSegment().color`)), 'reset restores segment color on the leg');
  await evaluate(`document.querySelector('#undo-route').click()`);
  await until('undo removes the last continuous route point', `continuousActiveRoutePoints().length === 2
    && document.querySelectorAll('.waypoint-row').length === 2`);
  await evaluate(`document.querySelector('#undo-route').click()`);
  await until('undo can remove the continuous straight-line point', `continuousActiveRoutePoints().length === 1
    && document.querySelectorAll('.waypoint-row').length === 1`);
  await command('Emulation.setDeviceMetricsOverride', {width: 390, height: 844, mobile: true, deviceScaleFactor: 1});
  await until('mobile viewport ready', `innerWidth === 390`);
  assert(await visibleControls(), 'maps, search, layers and 3D fit on mobile');
  await clickRegion('Glacier');
  assert(await visibleControls(), 'the map toolbar still fits with Glacier selected');
  await evaluate(`document.querySelector('#open-route-library').click()`);
  await until('route browser opens on mobile', `!document.querySelector('#route-browser').classList.contains('hidden')`);
  assert(await evaluate(`(() => {
    const sheet = document.querySelector('.route-browser-sheet').getBoundingClientRect();
    const footer = document.querySelector('.route-browser-footer').getBoundingClientRect();
    return sheet.width <= innerWidth + 1 && sheet.height <= innerHeight + 1
      && footer.bottom <= innerHeight + 1 && footer.height > 0;
  })()`), 'route browser sheet and file action fit on mobile');
  await evaluate(`document.dispatchEvent(new KeyboardEvent('keydown', {key:'Escape', bubbles:true}))`);
  assert(await evaluate(`document.querySelector('#route-browser').classList.contains('hidden')`),
    'Escape closes the route browser');
  assert.deepEqual(errors, [], 'no uncaught page exceptions or console errors');
  if (exportPath) await writeFile(exportPath, bytes, {flag: 'wx'});
  console.log('Web route browser smoke passed');
} finally {
  socket?.close();
  if (browser.pid && browser.exitCode === null && browser.signalCode === null) browser.kill();
  await Promise.race([stopped, delay(3000, null, {ref: false})]);
  if (browser.pid && browser.exitCode === null && browser.signalCode === null) {
    browser.kill('SIGKILL');
    await stopped;
  }
  await rm(scratch, {recursive: true, force: true});
}
