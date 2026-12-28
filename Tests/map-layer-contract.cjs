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
  assert.deepEqual(manifest.coverage, coverage.bounds);
  assert.deepEqual(catalog.regions[0].bounds, coverage.bounds);
  assert.ok(coverage.components.includes('contours'));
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
    assert.match(JSON.stringify(label.layout['text-field']), /"elevation_m".*" ft"/);
  }
  assert.match(app, /fonts\/\{fontstack\}\/\{range\}\.pbf/);
  assert.match(html, /id="labels-layer-toggle"/);
  assert.match(html, /id="contours-layer-toggle"/);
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
  assert.match(regionMap, /appendingPathComponent\("glacier-terrain\.pmtiles"\)/,
    'iOS registry resolves the packaged terrain URL');
  assert.match(regionMap, /appendingPathComponent\("glacier-contours\.pmtiles"\)/,
    'iOS registry resolves the packaged contour URL');
  assert.match(regionMap, /terrainURL: FileManager\.default\.fileExists\(atPath: terrainURL\.path\) \? terrainURL : nil/);
  assert.match(regionMap, /contoursURL: FileManager\.default\.fileExists\(atPath: contoursURL\.path\) \? contoursURL : nil/);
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
