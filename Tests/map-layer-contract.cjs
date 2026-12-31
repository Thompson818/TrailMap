const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const vm = require('node:vm');
const root = path.resolve(__dirname, '..');
const pack = path.join(root, 'TrailMap/TahoeDevelopment');
const manifest = JSON.parse(fs.readFileSync(path.join(pack, 'manifest.json')));
const catalog = JSON.parse(fs.readFileSync(path.join(pack, 'catalog.json')));
const coverage = JSON.parse(fs.readFileSync(path.join(pack, 'coverage.json')));
const swift = fs.readFileSync(path.join(root, 'TrailMap/TileMapSurface.swift'), 'utf8');
const iosApp = fs.readFileSync(path.join(root, 'TrailMap/TrailMapApp.swift'), 'utf8');
const librarySwift = fs.readFileSync(path.join(root, 'TrailMap/Library.swift'), 'utf8');
const offlinePacksSwift = fs.readFileSync(path.join(root, 'TrailMap/OfflinePacks.swift'), 'utf8');
const infoPlist = fs.readFileSync(path.join(root, 'TrailMap/Info.plist'), 'utf8');
const routeBundleSwift = fs.readFileSync(path.join(root, 'TrailMap/RouteBundle.swift'), 'utf8');
const navigationSwift = fs.readFileSync(path.join(root, 'TrailMap/NavigationTerrainView.swift'), 'utf8');
const navigationTerrainJS = fs.readFileSync(path.join(root, 'TrailMap/navigation-terrain.js'), 'utf8');
const app = fs.readFileSync(path.join(root, 'web/app.js'), 'utf8');
const html = fs.readFileSync(path.join(root, 'web/index.html'), 'utf8');
const sha256 = data => crypto.createHash('sha256').update(data).digest('hex');

test('optional contour PMTiles agrees with pack manifest and catalog', () => {
  const item = manifest.artifacts.find(a => a.id === 'contours');
  const listed = catalog.regions[0].components.find(a => a.role === 'contours');
  assert.ok(item && listed);
  assert.equal(item.required, false);
  assert.equal(listed.required, false);
  for (const entry of [item, listed]) {
    const data = fs.readFileSync(path.join(pack, entry.filename));
    assert.equal(entry.bytes, data.length);
    assert.equal(entry.installedBytes, data.length);
    assert.equal(entry.sha256, sha256(data));
    assert.ok(data.subarray(0, 7).toString().startsWith('PMTiles'));
  }
  for (const artifact of manifest.artifacts) {
    // The optional cartography sidecar can live in the build output instead
    // of the packaged directory. Its integrity is checked in web-built-regions.
    if (artifact.id === 'cartography' && artifact.required === false) continue;
    const data = fs.readFileSync(path.join(pack, artifact.filename));
    assert.equal(artifact.bytes, data.length, `${artifact.filename} byte count`);
    assert.equal(artifact.sha256, sha256(data), `${artifact.filename} checksum`);
  }
  const manifestCoverage = Array.isArray(manifest.coverage)
    ? manifest.coverage
    : [manifest.coverage.west, manifest.coverage.south, manifest.coverage.east, manifest.coverage.north];
  assert.deepEqual(manifestCoverage, coverage.bounds);
  assert.deepEqual(catalog.regions[0].bounds, coverage.bounds);
  assert.ok(coverage.components.includes('contours'));
});

test('multiple built-in map pack repositories are versioned, ordered, and backwards compatible', () => {
  const expected = [
    ['TrailMap Official', 'https://raw.githubusercontent.com/Thompson818/trailmap-region-packs/main/catalog.json'],
    ['TrailMap Thru-Hike', 'https://raw.githubusercontent.com/Thompson818/trailmap-thruhike-packs/main/catalog.json'],
    ['TrailMap Ultralight', 'https://raw.githubusercontent.com/Thompson818/trailmap-ultralight-packs/main/catalog.json']
  ];
  assert.match(infoPlist, /<key>TrailMapPackCatalogRepositoriesVersion<\/key>\s*<integer>1<\/integer>/,
    'Info.plist declares version 1 of the multi-repository array');
  const array = infoPlist.match(/<key>TrailMapPackCatalogRepositories<\/key>\s*<array>([\s\S]*?)<\/array>/);
  assert.ok(array, 'Info.plist declares the ordered repository array');
  const entries = [...array[1].matchAll(
    /<key>name<\/key>\s*<string>([^<]+)<\/string>\s*<key>catalogURL<\/key>\s*<string>([^<]+)<\/string>/g
  )].map(match => [match[1], match[2]]);
  assert.deepEqual(entries, expected, 'built-in repository names and catalog URLs keep shipping priority order');
  const legacy = infoPlist.match(/<key>TrailMapPackCatalogURL<\/key>\s*<string>([^<]+)<\/string>/);
  assert.ok(legacy, 'legacy single-catalog key remains present');
  assert.equal(legacy[1], expected[0][1], 'legacy single-catalog key remains the first/default official catalog');

  for (const snippet of [
    'repositoriesInfoDictionaryKey = "TrailMapPackCatalogRepositories"',
    'repositoriesVersionInfoDictionaryKey = "TrailMapPackCatalogRepositoriesVersion"',
    'integerValue(versionValue) == supportedRepositoriesVersion',
    'legacyCatalogURLValue: Bundle.main.object(forInfoDictionaryKey: infoDictionaryKey)',
    'seen.insert(repository.id).inserted',
    'var repositories: [MapRepository] { officials + custom }',
    'guard !record.isOfficial',
    '!officials.contains(where: { $0.id == repository.id })',
    'JSONEncoder().encode(custom)'
  ]) assert.ok(offlinePacksSwift.includes(snippet), `multi-repository implementation includes ${snippet}`);
});

test('online catalog UI loads repositories independently and reports per-source failures', () => {
  for (const snippet of [
    'await withTaskGroup(of: Completion.self)',
    'result = .failure(error)',
    'for await completion in group',
    'await update(completion.repository, completion.result)',
    'catalogResults[repository.id] = result',
    'catalogRows(for: repository)',
    'ForEach(preferences.repositories) { repository in',
    'One section per source keeps a missing future catalog visibly'
  ]) assert.ok(offlinePacksSwift.includes(snippet), `independent catalog loading includes ${snippet}`);
  assert.ok(!offlinePacksSwift.includes('selectedRepositoryID'),
    'the offline installer no longer serializes catalog discovery behind one selected repository');
});

test('installed pack refresh owns built-in registry rebuild ordering', () => {
  const refresh = extractSwiftFunction(offlinePacksSwift, 'func refreshRegisteredSources()');
  assert.ok(refresh, 'refreshRegisteredSources source exists');
  assert.ok(refresh.includes('rebuildRegisteredSourcesFromCurrentState()'),
    'public refresh centralizes the complete registry rebuild');
  const rebuild = extractSwiftFunction(offlinePacksSwift, 'private func rebuildRegisteredSourcesFromCurrentState()');
  assert.ok(rebuild, 'registry rebuild source exists');
  assert.ok(rebuild.indexOf('RegionMapRegistry.registerBuiltIns()') >= 0 &&
    rebuild.indexOf('RegionMapRegistry.registerBuiltIns()') < rebuild.indexOf('for pack in packs'),
    'built-in discovery is always followed by installed pack re-registration');
  assert.ok(!iosApp.includes('RegionMapRegistry.registerBuiltIns()'),
    'app call sites cannot re-register built-ins without the owned installed-pack follow-up');
});

test('iOS renders local names and distinct index and minor contours', () => {
  for (const id of ['place-labels-towns', 'place-labels-peaks', 'place-labels-landforms',
                    'water-area-labels-major', 'water-line-labels-rivers', 'contour-lines'])
    assert.ok(swift.includes(id), `iOS style defines ${id}`);
  assert.match(swift, /let regularPaint: \[String: Any\] = \[[\s\S]{0,350}"line-opacity": regionalCartography \? z\(11\.4, 0,[^)]+\) : z\(12, 0, 13\.5, 0\.32, 15, 0\.45\)/);
  assert.match(swift, /let indexPaint: \[String: Any\] = \[[\s\S]{0,350}"line-opacity": regionalCartography \? z\(10, 0,[^)]+\) : z\(10, 0, 11\.5, 0\.4, 13\.5, 0\.6\)/);
  assert.match(swift, /"id": "contour-lines"[\s\S]{0,180}"filter": \["!=", \["get", "index"\], true\]/);
  assert.match(swift, /"id": "contour-lines-index"[\s\S]{0,180}"filter": \["==", \["get", "index"\], true\]/);
  assert.match(swift, /asset:\/\/Fonts\/\{fontstack\}\/\{range\}\.pbf/);
});

test('iOS regional cartography emits shared vegetation for Glacier and registers textures once', () => {
  const regional = swift.match(/private static func regionalLayers[\s\S]*?\n    \/\/\/ Curated Tahoe\/Desolation schema/);
  assert.ok(regional, 'regionalLayers source exists');
  const body = regional[0];
  const vegetation = body.match(/let vegetationKind[\s\S]*?\n        layers \+= relief/);
  assert.ok(vegetation, 'shared vegetation block precedes relief');
  const block = vegetation[0];
  assert.doesNotMatch(block, /if\s*!glacier/, 'Glacier no longer suppresses vegetation layers');
  for (const id of ['landcover-fill', 'landcover-vegetation-fill']) {
    assert.equal(block.split(`add("${id}"`).length - 1, 1, `${id} is emitted exactly once`);
  }
  assert.equal(block.split('add("landcover-texture-').length - 1, 1,
    'texture fill layers are emitted by one loop');
  for (const texture of ['forest', 'scrub', 'meadow']) {
    assert.ok(block.includes(`("${texture}", ${texture},`), `${texture} texture class remains registered`);
  }
  assert.ok(block.includes('"fill-pattern": "pattern-vegetation-\\(texture)"'));
  assert.ok(block.includes('"fill-opacity": z(6.8, 0, 7.7, 0.18, 12, 0.20, 15, 0.25)'),
    'the existing Tahoe vegetation fill ramp is unchanged');
  assert.match(body, /let waterBands[\s\S]{0,180}glacier\s*\n\s*\? \[\("", "", 6, largeLake\), \("-detail", "", 9, not\(largeLake\)\)\] : bands/,
    'Glacier water banding remains region-specific');
  assert.match(body, /\("road-service", \["service"\], "#87959a", 1\.15, glacier \? 10\.7 : 12, nil\)/,
    'Glacier road zooms remain region-specific');

  const registration = swift.match(/private static func registerCartographyImages[\s\S]*?\n    private static func cartographyIcon/);
  assert.ok(registration, 'registerCartographyImages source exists');
  assert.ok(registration[0].includes('if style.layer(withIdentifier: "landcover-vegetation-fill") != nil'),
    'vegetation patterns are registered when the shared vegetation layer exists');
  assert.ok(registration[0].includes('style.setImage(image, forName: "pattern-vegetation-\\(kind)")'),
    'each generated vegetation pattern is registered under its loop-unique image name');
});

test('iOS registers the offline highway sprites and applies both label and road toggles', () => {
  const nativeShield = swift.match(/let shieldSystems:[\s\S]*?let shieldOnlyName/)[0];
  assert.ok(nativeShield.includes('let shieldHighway = transport(major + ["secondary"])'));
  assert.match(nativeShield, /text\("road-labels-shield-\\\(id\)", "transportation", 7\.8, all\(shieldHighway, recognized\)/);
  assert.match(nativeShield, /"symbol-placement": "line", "symbol-spacing": 420/);
  assert.match(nativeShield, /"icon-image": "cartography-icon-shield-\\\(id\)"/);
  for (const part of ['icon', 'text']) {
    assert.ok(nativeShield.includes(`"${part}-rotation-alignment": "viewport"`));
    assert.ok(nativeShield.includes(`"${part}-allow-overlap": false`));
  }
  const registration = swift.match(/private static func registerCartographyImages[\s\S]*?\n    private static func cartographyIcon/)[0];
  for (const id of ['shield-interstate', 'shield-us', 'shield-state']) {
    assert.ok(registration.includes(`"${id}"`));
    assert.ok(swift.includes(`case "${id}":`));
  }
  assert.ok(registration.includes('style.setImage(cartographyIcon(icon), forName: "cartography-icon-\\(icon)")'));
  assert.match(swift, /\("roads", \["road-",/);
  assert.match(swift, /mapLabelPrefixes[\s\S]{0,190}"road-labels"/);
});

test('iOS elevation units seed the style and update only the three text expressions in place', () => {
  assert.match(swift, /static func elevationField\([\s\S]{0,240}unit == \.feet \? 3\.28084 : 1\.0/,
    'one shared native elevation expression owns the conversion factor');
  assert.ok(swift.includes('" \\(unit.symbol)"'),
    'the shared native elevation expression owns the display-unit suffix');
  assert.match(swift, /static func json\([\s\S]*?elevationUnit: DisplayElevationUnit = \.feet/,
    'style construction accepts the independent elevation unit');
  assert.match(swift, /TileMapStyle\.json\([\s\S]*?elevationUnit: elevationUnit[\s\S]{0,160}\),\s*pitchPolicy: pitchPolicy, elevationUnit: elevationUnit\)/,
    'the initial native style and view are seeded with the same unit');
  assert.match(swift, /if view\.elevationUnit != elevationUnit \{ view\.elevationUnit = elevationUnit \}/,
    'coordinator updates diff the elevation unit like the pitch policy');

  const apply = swift.match(/private func applyElevationUnit\(\) \{[\s\S]*?\n    \}/);
  assert.ok(apply, 'TileMapView exposes an in-place elevation-unit updater');
  const body = apply[0];
  for (const id of ['peak-symbols-elevation', 'contour-labels-index', 'place-labels-peaks-ele']) {
    assert.ok(body.includes(`("${id}"`), `runtime updater covers ${id}`);
  }
  assert.equal((body.match(/withIdentifier: identifier/g) || []).length, 1,
    'the updater loops over exactly its three-entry field table');
  assert.ok(body.includes('layer.text = NSExpression(mglJSONObject: expression)'),
    'runtime updates mutate MLNSymbolStyleLayer.text in place');
  assert.doesNotMatch(body, /styleURL|setCenter|setZoom|reload|camera/i,
    'runtime updates cannot reload the style, refetch tiles, or reset the camera');
  assert.match(swift, /applyElevationUnit\(\)\s*\n\s*applyOverlay\(\)/,
    'freshly loaded styles receive the current unit before overlays');
});

test('iOS native fallback identity invalidates the renderer for same-region pack replacement', () => {
  const identity = swift.match(/static func identity\(for source: RegionMapSource\) -> String \{[\s\S]*?\n    \}/);
  assert.ok(identity, 'TileMapSurface exposes a pack-renderer identity');
  for (const token of ['source.regionID', 'source.revision', 'source.pmtilesURL', 'source.terrainURL',
                       'source.contoursURL', 'source.cartographyURL']) {
    assert.ok(identity[0].includes(token), `native fallback identity includes ${token}`);
  }
  assert.ok(iosApp.includes('.id(TileMapSurface.identity(for: source))'),
    'ActiveMap keys the native fallback by that pack identity');
});

test('iOS route editor suppresses no-op undo entries', () => {
  assert.ok(iosApp.includes('if matches.contains(where: { $0.coordinates != coordinate }) { rememberEdit() }'),
    'move-point-to-center records history only when a coordinate changes');
  assert.ok(iosApp.includes('if draftPins[index].coordinates != coordinate { rememberEdit() }'),
    'move-pin-to-center records history only when a coordinate changes');
  assert.ok(iosApp.includes('parsedCoordinate(latitude: currentFields.lat, longitude: currentFields.lon) == coordinate'),
    'point editor compares parsed coordinates rather than text');
});

test('custom route packages reserve the included-route ID namespace', () => {
  assert.ok(librarySwift.includes('!package.route.id.hasPrefix("included:")'),
    'v1 route package validation rejects the reserved included: prefix');
  assert.ok(routeBundleSwift.includes('!route.id.hasPrefix("included:")'),
    'v2 route bundle validation rejects the reserved included: prefix');
});

test('web displays separate index and minor contour ramps from the optional tile source', () => {
  const source = fs.readFileSync(path.join(root, 'web/src/services/cartography.js'), 'utf8');
  for (const region of ['tahoe', 'glacier']) {
    const {layers, groups} = JSON.parse(vm.runInNewContext(`${source}
      JSON.stringify({layers: TrailMapCartography.layers(region), groups: TrailMapCartography.layerGroups})`, {region}));
    const minor = layers.find(layer => layer.id === 'contours-minor');
    const index = layers.find(layer => layer.id === 'contours-index');
    const label = layers.find(layer => layer.id === 'contour-labels-index');
    for (const layer of [minor, index, label]) {
      assert.ok(layer, `${region} includes the contour layer`);
      assert.equal(layer.source, 'region-contours');
      assert.equal(layer['source-layer'], 'contour');
      assert.ok(groups.contours.includes(layer.id));
    }
    assert.equal(minor.type, 'line');
    assert.equal(index.type, 'line');
    assert.deepEqual(index.filter, ['==', ['get', 'index'], true]);
    assert.deepEqual(minor.filter, ['!', index.filter]);
    assert.deepEqual(minor.paint['line-opacity'], ['interpolate', ['linear'], ['zoom'], 11.4, 0, 12.2, .24, 13.5, .36, 15, .46]);
    assert.deepEqual(index.paint['line-opacity'], ['interpolate', ['linear'], ['zoom'], 10, 0, 10.9, .34, 12, .48, 14, .58, 15, .62]);
    assert.equal(label.type, 'symbol');
    assert.deepEqual(label.filter, index.filter);
    assert.equal(label.layout['symbol-placement'], 'line');
    for (const unit of ['ft', 'm']) {
      const factor = unit === 'm' ? 1 : 3.28084;
      const generated = JSON.parse(vm.runInNewContext(`${source}
        JSON.stringify(TrailMapCartography.layers(region, {elevationUnit: unit}))`, {region, unit}));
      const unitLabel = generated.find(layer => layer.id === 'contour-labels-index');
      assert.deepEqual(unitLabel.layout['text-field'],
        ['concat', ['to-string', ['round', ['*', ['to-number', ['get', 'elevation_m']], factor]]], ` ${unit}`],
        `${region} contour label uses the ${unit} expression`);
    }
  }
  assert.match(app, /fonts\/\{fontstack\}\/\{range\}\.pbf/);
  assert.match(html, /id="labels-layer-toggle"/);
  assert.match(html, /id="contours-layer-toggle"/);
});

test('web hydro water rendering does not coerce missing ranks into universal low-zoom fill', () => {
  const source = fs.readFileSync(path.join(root, 'web/src/services/cartography.js'), 'utf8');
  const layers = JSON.parse(vm.runInNewContext(`${source}
    JSON.stringify(TrailMapCartography.layers('glacier'))`));
  const major = layers.find(layer => layer.id === 'water-fill');
  const detail = layers.find(layer => layer.id === 'water-fill-detail');
  assert.ok(major && detail, 'hydro style emits major and detail water fills');
  assert.ok(!layers.some(layer => layer.id === 'water-fill-medium' || layer.id === 'water-fill-tiny'),
    'hydro style does not emit Tahoe rank-band fills');
  const serialized = JSON.stringify(major.filter);
  for (const token of ['strait', 'sound', 'bay', 'natural', 'NHD:FCode']) {
    assert.ok(serialized.includes(token), `major hydro water filter recognizes ${token}`);
  }
  assert.equal(major.minzoom, 5.7);
  assert.equal(detail.minzoom, 8.7);
});

test('small open font glyph bundle is included identically in web and iOS', () => {
  for (const range of ['0-255', '256-511', '512-767', '768-1023']) {
    const web = fs.readFileSync(path.join(root, 'web/fonts/Noto Sans Regular', `${range}.pbf`));
    const ios = fs.readFileSync(path.join(root, 'TrailMap/Fonts/Noto Sans Regular', `${range}.pbf`));
    assert.ok(web.length > 1000);
    assert.deepEqual(ios, web);
  }
  assert.ok(fs.statSync(path.join(root, 'TrailMap/Fonts/LICENSE-Noto-Sans.txt')).size > 1000);
});

test('Glacier National Park is a selectable web region', () => {
  // Glacier is a registered pilot region with center + bounds inside Montana
  assert.ok(app.includes("{id:'glacier'"), 'app.js registers glacier region');
  assert.ok(app.includes("'Glacier National Park'"), 'app.js names Glacier National Park');
  assert.ok(app.includes("center:[-113.44,48.75]"), 'app.js centers glacier in Montana');
  assert.ok(app.includes("bbox:[48.40,-114.25,49.02,-113.12]"), 'app.js defines glacier bounds');

  // Glacier vector source and pmtiles are defined
  assert.ok(app.includes("glacier-national-park-base.pmtiles"), 'app.js references glacier pmtiles archive');

  // Glacier region card button exists in the pilot region list
  assert.ok(html.includes("id=\"region-list\""), 'html has region list container');
  assert.ok(app.includes("regionList.append(button)"), 'app.js appends region cards including glacier');
});

test('iOS Glacier registry connects packaged terrain and contour archives to renderer sources', () => {
  const regionMap = fs.readFileSync(path.join(root, 'TrailMap/RegionMap.swift'), 'utf8');
  const glacierDir = path.join(root, 'TrailMap/GlacierNationalPark');
  const glacierManifest = JSON.parse(fs.readFileSync(path.join(glacierDir, 'manifest.json')));
  const glacierArtifacts = new Map(glacierManifest.artifacts.map(item => [item.id, item]));
  const terrain = glacierArtifacts.get('terrainTiles');
  const contours = glacierArtifacts.get('contours');
  assert.ok(terrain && contours, 'Glacier manifest declares both optional resources');
  assert.equal(terrain.filename, 'glacier-terrain.pmtiles', 'Glacier terrain artifact filename');
  assert.equal(contours.filename, 'glacier-contours.pmtiles', 'Glacier contour artifact filename');
  assert.match(regionMap, /appendingPathComponent\("manifest\.json"/,
    'iOS registry discovers bundled packs from manifest.json');
  assert.match(regionMap, /manifest\.mapSource\(in: directory\)/,
    'iOS registry resolves bundled packs through the manifest source resolver');
  assert.match(regionMap, /artifactFile\(ids: \["terrainTiles", "terrain"\], extensions: \["pmtiles"\]\)/,
    'iOS resolver maps terrain roles to PMTiles');
  assert.match(regionMap, /artifactFile\(ids: \["contours"\], extensions: \["pmtiles"\]\)/,
    'iOS resolver maps contour roles to PMTiles');
  assert.equal(terrain.encoding, 'terrarium');
  assert.equal(contours.sourceLayer, 'contour');
  for (const artifact of [terrain, contours]) {
    const data = fs.readFileSync(path.join(glacierDir, artifact.filename));
    assert.equal(data.length, artifact.bytes, `${artifact.filename} byte count`);
    assert.equal(sha256(data), artifact.sha256, `${artifact.filename} checksum`);
    assert.ok(data.subarray(0, 7).toString().startsWith('PMTiles'));
  }

  assert.match(swift, /sources\["terrain"\] = \[/, 'MapLibre style registers a raster DEM source');
  assert.match(swift, /"encoding": "terrarium"/, 'MapLibre decodes the Glacier DEM encoding');
  assert.match(swift, /"id": "terrain-hillshade"[\s\S]{0,180}"type": "hillshade"/,
    'MapLibre style draws hillshade from the registered DEM');
  assert.match(swift, /sources\["contours"\] = \["type": "vector", "url": "pmtiles:\/\/" \+ contoursURL\.absoluteString\]/,
    'MapLibre style opens the local contour PMTiles archive');
  assert.match(swift, /"id": "contour-lines"[\s\S]{0,180}"source-layer": "contour"/,
    'MapLibre style draws the contour source layer');
});

async function loadTerrainStyle({region = 'tahoe', contours = false, useSharedCartography = false,
                                 cartographyModule = null, cartographyAssets = null, elevationUnit = 'ft',
                                 terrainTileSize = 256} = {}) {
  const terrainSource = fs.readFileSync(path.join(root, 'TrailMap/navigation-terrain.js'), 'utf8');
  let createdMap;
  class StubMap {
    constructor(options) {
      this.options = options;
      createdMap = this;
    }
    getCanvas() { return {addEventListener() {}}; }
    on() {}
    once() {}
  }
  const cartographyPayload = cartographyAssets && Buffer.from(JSON.stringify(cartographyAssets)).toString('base64');
  const context = {
    console,
    devicePixelRatio: 2,
    TextDecoder,
    atob: value => Buffer.from(value, 'base64').toString('binary'),
    queueMicrotask: callback => Promise.resolve().then(callback),
    window: {webkit: {messageHandlers: {terrainOffline: {
      postMessage: async message => message.operation === 'resource' && message.key === 'cartography' ? cartographyPayload || '' : ''
    }}}},
    maplibregl: {Map: StubMap, LngLat: {convert: value => value}, addProtocol() {}},
    pmtiles: {
      Protocol: class {
        add() {}
        get() { return true; }
      },
      PMTiles: class {
        async getHeader() { return {minZoom: 4, maxZoom: 14}; }
      }
    }
  };
  vm.createContext(context);
  if (useSharedCartography) {
    vm.runInContext(fs.readFileSync(path.join(root, 'web/src/services/cartography.js'), 'utf8'), context);
  } else {
    context.TrailMapCartography = cartographyModule;
  }
  vm.runInContext(terrainSource, context);
  await context.window.navigationTerrain.start({
    bounds: {west: -10, south: -10, east: 10, north: 10},
    region, contours, cartography: Boolean(cartographyAssets), elevationUnit, terrainTileSize
  });
  assert.ok(createdMap, 'offline terrain map is constructed');
  return createdMap.options.style;
}

test('terrain renderer honors manifest terrain tile sizes and rejects invalid values', async () => {
  const cartographyModule = {
    mask: () => ({}),
    loadIcons: async () => {},
    layerGroups: {},
    layers: () => []
  };
  const large = await loadTerrainStyle({terrainTileSize: 512, cartographyModule});
  assert.equal(large.sources['region-terrain'].tileSize, 512);
  assert.equal(large.sources['region-terrain-mesh'].tileSize, 512);
  const invalid = await loadTerrainStyle({terrainTileSize: 384, cartographyModule});
  assert.equal(invalid.sources['region-terrain'].tileSize, 256);
  assert.equal(invalid.sources['region-terrain-mesh'].tileSize, 256);
});

test('terrain renderer recomposes route ink between linework and geographic labels', async () => {
  const cartographyModule = {
    mask: () => ({}),
    loadIcons: async () => {},
    layerGroups: {trails: ['path-walk', 'trail-labels-merged']},
    layers: () => [
      {id: 'landcover-fill', type: 'fill', source: 'region-base'},
      {id: 'contours-minor', type: 'line', source: 'region-contours'},
      {id: 'contour-labels-index', type: 'symbol', source: 'region-contours'},
      {id: 'path-walk', type: 'line', source: 'region-base'},
      {id: 'transportation-tunnels', type: 'line', source: 'region-base'},
      {id: 'trail-labels-merged', type: 'symbol', source: 'cartography-trails'}
    ]
  };
  const style = await loadTerrainStyle({contours: true, cartographyModule});
  const ids = style.layers.map(layer => layer.id);
  const index = id => {
    const value = ids.indexOf(id);
    assert.notEqual(value, -1, `${id} is present`);
    return value;
  };
  assert.ok(index('transportation-tunnels') < index('navigate-line-outline'),
    'transportation strokes remain below route strokes');
  assert.deepEqual(
    Array.from(ids.slice(index('navigate-line-outline'), index('navigate-direction-arrows') + 1)),
    ['navigate-line-outline', 'navigate-line-dashed-outline', 'navigate-line-fill',
     'navigate-line-dashed-fill', 'navigate-direction-arrows'],
    'route strokes and the direction layer form one ordered ink band');
  assert.ok(index('navigate-direction-arrows') < index('contour-labels-index'),
    'route ink is below even the earliest contour symbol');
  assert.ok(index('contour-labels-index') < index('trail-labels-merged'),
    'geographic symbols retain their relative collision order');
  assert.ok(index('trail-labels-merged') < index('offline-footprint-mask'),
    'the footprint mask remains above geographic labels');
  assert.ok(index('offline-footprint-mask') < index('navigate-pin-dot') &&
    index('offline-footprint-mask') < index('navigate-location') &&
    index('offline-footprint-mask') < index('navigate-cursor'),
    'pins, GPS and cursor remain above the footprint mask');
});

test('terrain Yosemite elevation peak handoff uses cartography peaks without feature hardcoding', async () => {
  const cartographyAssets = {
    peaks: {type: 'FeatureCollection', features: [{
      type: 'Feature',
      properties: {kind: 'peak', name: 'Relief Fixture Peak', ele: '3000', local_relief_m: 900},
      geometry: {type: 'Point', coordinates: [0, 0]}
    }]}
  };
  const style = await loadTerrainStyle({
    region: 'yosemite', useSharedCartography: true, cartographyAssets
  });
  const byID = new Map(style.layers.map(layer => [layer.id, layer]));
  assert.ok(!byID.has('peak-symbols') && !byID.has('peak-symbols-named'),
    'ranked Yosemite replaces the two low-zoom peak handoff layers');
  const elevation = byID.get('peak-symbols-elevation');
  assert.ok(elevation, 'the elevation handoff layer exists');
  assert.equal(elevation.source, 'cartography-peaks');
  assert.equal(elevation['source-layer'], undefined);
  assert.deepEqual(JSON.parse(JSON.stringify(elevation.layout['symbol-sort-key'])),
    ['-', 0, ['to-number', ['get', 'ele'], 0]],
    'the elevation handoff keeps elevation ordering after moving to the sidecar');
  for (const id of ['peak-ranked-overview', 'peak-ranked-regional', 'peak-ranked-local']) {
    const layer = byID.get(id);
    assert.ok(layer, `${id} exists`);
    assert.equal(layer.source, 'cartography-peaks');
    assert.equal(layer['source-layer'], undefined);
    assert.match(JSON.stringify(layer.layout['symbol-sort-key']), /local_relief_m/,
      `${id} keeps local-relief ranking`);
  }
});

test('terrain renderer seeds contour and peak elevation expressions in the requested unit', async () => {
  const cartographyAssets = {
    peaks: {type: 'FeatureCollection', features: [{
      type: 'Feature',
      properties: {kind: 'peak', name: 'Unit Fixture Peak', ele: '3000', local_relief_m: 900},
      geometry: {type: 'Point', coordinates: [0, 0]}
    }]}
  };
  for (const unit of ['ft', 'm']) {
    const style = await loadTerrainStyle({region: 'yosemite', contours: true, useSharedCartography: true,
      cartographyAssets, elevationUnit: unit});
    const byID = new Map(style.layers.map(layer => [layer.id, layer]));
    const factor = unit === 'm' ? 1 : 3.28084;
    assert.deepEqual(JSON.parse(JSON.stringify(byID.get('contour-labels-index').layout['text-field'])),
      ['concat', ['to-string', ['round', ['*', ['to-number', ['get', 'elevation_m']], factor]]], ` ${unit}`],
      `terrain contour labels are seeded in ${unit}`);
    assert.deepEqual(JSON.parse(JSON.stringify(byID.get('peak-symbols-elevation').layout['text-field'])),
      ['case', ['>', ['coalesce', ['to-number', ['get', 'ele']], 0], 0],
       ['concat', ['get', 'name'], ' · ',
        ['to-string', ['round', ['*', ['to-number', ['get', 'ele']], factor]]], ` ${unit}`],
       ['get', 'name']],
      `terrain peak labels are seeded in ${unit}`);
  }
});

test('terrain treatment controller is diagnostic-only, ordered, and instrumentation-forwarding', () => {
  for (const snippet of [
    'final class NavigationTerrainTreatmentController: BatteryTestTreatmentController',
    'private weak var renderer: TerrainRenderer?',
    '.skipUnchangedOverlayUpdates',
    '.stopIdleMapChecks',
    '.combineRedundantMapUpdates',
    'try await renderer.clearAllTreatments()',
    'window.navigationTerrain.treatmentState()',
    'window.navigationTerrain.resetTreatments(epoch)',
    'window.navigationTerrain.setTreatment(name, enabled, epoch)'
  ]) assert.ok(navigationSwift.includes(snippet), `treatment controller includes ${snippet}`);
  assert.ok(!navigationSwift.includes('supportedTreatments: [.controlAA'),
    'control A/A is not exposed as a treatment capability');
  assert.ok(navigationSwift.includes('self.renderer?.detachTreatmentBinding()'),
    'rebinding detaches the single previous diagnostic renderer');

  const initialized = navigationSwift.indexOf('self.initialized = true');
  const applyPending = navigationSwift.indexOf('try await self.applyPendingTreatments()');
  const firstFlush = navigationSwift.indexOf('self.flush()', initialized);
  assert.ok(initialized >= 0 && applyPending > initialized && firstFlush > applyPending,
    'explicit diagnostic treatment state is applied before overlays can flush');

  const cameraMetrics = navigationSwift.indexOf('forwardRendererMetrics(body["metrics"])');
  const metricsOperation = navigationSwift.indexOf('if operation == "metrics"');
  const keyGuard = navigationSwift.indexOf('guard let key = body["key"] as? String');
  assert.ok(cameraMetrics >= 0 && metricsOperation > cameraMetrics && keyGuard > metricsOperation,
    'camera piggyback and standalone metrics are consumed before file-key validation');
  assert.ok(navigationSwift.includes('instrumentation: treatmentController != nil'),
    'production Swift explicitly disables renderer-only metric emission');
  assert.ok(navigationTerrainJS.includes('options.instrumentation !== false'),
    'diagnostics opt in while legacy direct-JS harnesses remain instrumented');
  for (const snippet of [
    'recordRendererSourceWrite(staticBytes: bytes, transientBytes: nil)',
    'recordRendererSourceWrite(staticBytes: nil, transientBytes: bytes)',
    'sink.recordRendererIdleCallback()',
    'sink.recordMarkerLatency(milliseconds: milliseconds)',
    'readMetricsSink?.recordRendererLocalRead(bytes: UInt64(actualReadBytes))',
    'sink.recordRendererBridgeMessage(bytes: bytes)'
  ]) assert.ok(navigationSwift.includes(snippet), `metrics forwarding includes ${snippet}`);
});

// Extract a Swift function from its signature line up to the function's own
// closing line at matching four-space indentation, without assuming the
// enclosing type also ends there. Tolerates CRLF line endings.
function extractSwiftFunction(source, signature) {
  const start = source.indexOf(signature);
  if (start < 0) return null;
  const lines = source.slice(start).split('\n');
  const out = [lines[0]];
  for (const line of lines.slice(1)) {
    out.push(line);
    if (line.replace(/\r$/, '') === '    }') break;
  }
  return out.join('\n');
}

test('iOS route composition, ranked cartography images, and flat pitch policy are explicit', () => {
  const overlay = extractSwiftFunction(swift, 'private static func overlayLayers()');
  assert.ok(overlay, 'overlayLayers source exists');
  assert.ok(overlay.replace(/\r/g, '').endsWith('    }'), 'overlayLayers extraction reached the function closing line');
  const overlayIDs = ['route-lines', 'route-direct-lines', 'route-direction-arrows', 'route-points', 'pin-points', 'cursor-point'];
  const positions = overlayIDs.map(id => overlay.indexOf(`"id": "${id}"`));
  assert.ok(positions.every(position => position >= 0), 'overlay layer IDs exist');
  assert.deepEqual([...positions].sort((a, b) => a - b), positions,
    'route strokes and direction arrows precede edit points, pins and cursor');

  for (const snippet of [
    'let inkIDs: Set<String> = ["route-lines", "route-direct-lines", "route-direction-arrows"]',
    'let firstSymbolIndex = cartographyAndMask.firstIndex',
    'cartographyAndMask.insert(contentsOf: explorerInk + routeInk, at: insertionIndex)',
    'style["layers"] = cartographyAndMask + explorerMarkers + markers',
    'A partial route is therefore clipped outside'
  ]) assert.ok(swift.includes(snippet), `native composition includes ${snippet}`);

  const registration = swift.match(/private static func registerCartographyImages[\s\S]*?\n    private static func cartographyIcon/);
  assert.ok(registration, 'registerCartographyImages source exists');
  assert.ok(!registration[0].includes('guard style.layer(withIdentifier: "peak-symbols") != nil'),
    'cartography image registration is not gated on the unranked low-zoom peak layer');
  assert.ok(registration[0].includes('Ranked regions'), 'ranked peak registration is documented');

  for (const snippet of [
    'enum TileMapPitchPolicy',
    'case flat',
    'var pitchPolicy: TileMapPitchPolicy = .unrestricted',
    'isPitchEnabled = !flat',
    'maximumPitch = flat ? 0 : 60',
    'setCamera(cameraEnforcingPitchPolicy(camera), animated: animated)',
    'setCamera(cameraEnforcingPitchPolicy(fitted), animated: true)',
    'pitchPolicy: pitchPolicy'
  ]) assert.ok(swift.includes(snippet), `flat pitch policy includes ${snippet}`);
});

test('route explorer renderer contracts use separate static sources without animated shimmer', () => {
  for (const snippet of [
    '"explorer-routes": ["type": "geojson", "data": empty]',
    '"explorer-badges": ["type": "geojson", "data": empty]',
    'private static func explorerLayers()',
    'cartographyAndMask.insert(contentsOf: explorerInk + routeInk, at: insertionIndex)',
    'style["layers"] = cartographyAndMask + explorerMarkers + markers',
    'onExplorerTap?(explorer)'
  ]) assert.ok(swift.includes(snippet), `native explorer contract includes ${snippet}`);

  for (const snippet of [
    "'explorer-routes': {type: 'geojson', data: empty}",
    "'explorer-badges': {type: 'geojson', data: empty}",
    "id: 'explorer-route-casing'",
    "id: 'explorer-start-badge-circles'",
    "operation: 'explorerTap'",
    'badgeRouteIDs: badges[0].badge.routeIDs'
  ]) assert.ok(navigationTerrainJS.includes(snippet), `terrain explorer contract includes ${snippet}`);

  for (const snippet of [
    'let explorer: RouteExplorerRenderModel?',
    'if operation == "explorerTap"',
    'callbacks?.explorerTap?(RouteExplorerTap'
  ]) assert.ok(navigationSwift.includes(snippet), `terrain bridge contract includes ${snippet}`);

  const explorerSwift = fs.readFileSync(path.join(root, 'TrailMap/RouteExplorer.swift'), 'utf8');
  const canvasSwift = fs.readFileSync(path.join(root, 'TrailMap/MapCanvas.swift'), 'utf8');
  for (const [name, source] of [['RouteExplorer', explorerSwift], ['TileMapSurface', swift],
                                ['MapCanvas', canvasSwift], ['navigation-terrain', navigationTerrainJS]]) {
    assert.ok(!/shimmer|glint/i.test(source), `${name} carries no shimmer or glint machinery`);
  }
  assert.ok(!explorerSwift.includes('reduceMotion'),
    'the explorer render model no longer carries a motion parameter without an animated effect');
});

test('native UI batch contracts hold for explorer control, preview panel, search routes, and control cluster', () => {
  assert.ok(!iosApp.includes('Toggle("Route Explorer"'),
    'Route Explorer is a dedicated map control, not a layers-menu toggle');
  for (const snippet of [
    'private var routeExplorerControl: some View',
    '.accessibilityIdentifier("mapControl.routeExplorer")',
    'if !isPreview { items.append(AnyView(routeExplorerControl)) }',
    'Button("Select", action: onSelect)',
    '.accessibilityIdentifier("routeExplorer.elevationDisclosure")',
    '.accessibilityIdentifier("routeExplorer.elevationProfile")',
    'elevationRouteFor: explorerElevationRoute',
    'private func presentSearchedRoute(_ choice: NavigationRouteChoice)',
    'routes: isPreview ? [] : navigationRouteChoices',
    '.accessibilityIdentifier("search.route.\\(route.id)")',
    'private struct ControlClusterGlass: ViewModifier',
    '.controlClusterGlass()'
  ]) assert.ok(iosApp.includes(snippet), `native UI contract includes ${snippet}`);
  assert.ok(!iosApp.includes('Use This Route'), 'the preview CTA reads Select');
  assert.ok(!iosApp.includes('no route catalog yet'),
    'catalog-less maps never surface an explorer empty-state notification');
  assert.ok(!iosApp.includes('routeExplorer.emptyState'),
    'the explorer empty-state surface is removed entirely');
  assert.match(iosApp, /HStack\(spacing: 12\) \{\r?\n\s+mapKindIcon\(map\)/,
    'the library row keeps clear spacing between the type icon and the map name');
});
