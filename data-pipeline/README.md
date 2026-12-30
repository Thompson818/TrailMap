# California data release pipeline · Phase 2 starter

> **Tahoe build target.** Use the [iPhone offline runbook](../Plans/TrailMap-iOS-Offline-Architecture.md) and [full Tahoe package contract](../Plans/TrailMap-iOS-Offline-Contracts.md#1-full-tahoe-package) for the bundled native release. The older statewide example manifest remains a catalog prototype.

This directory begins the refreshable map-data phase. `source-catalog.json` centralizes source roles, links, attribution, licensing notes, and refresh expectations. `release-manifest.example.json` defines the app-facing release contract. It is deliberately marked `prototype` and contains no packaged statewide assets.

## Validate the contract

From the workspace root, run:

```sh
node scripts/validate-map-release.mjs
```

The validator checks required source and layer metadata, unique IDs, catalog references and SHA-256 formatting for any declared assets. A production publishing workflow should populate each asset's immutable URL, byte count, hash, CRS, bounds, resolution/zoom range and source version, then validate before publication.

## Planned release build stages

1. Fetch a dated OSM extract and applicable replication diffs. Build display features and a routable graph, retain OSM IDs and tags needed for attribution and route provenance, then run topology and coverage checks.
2. Acquire USGS 3DEP DEM coverage, preserve original metadata, convert to compressed cloud-optimized windows and derive only needed contours/hillshade. Rebuild changed windows, not the entire state.
3. Import PAD-US and agency supplements. Keep agency, designation, access fields, original IDs and source dates; validate geometry and boundary differences against the prior release.
4. Produce regional vector/tile and raster assets with checksums. Keep a manifest immutable by release ID and publish a small `latest` pointer only after validations pass.
5. Have the web app read the manifest and layer registry. Keep basemap, overlays, route graph and elevation assets independent so imagery or additional boundaries can be added without changing route geometry.

## Storage and refresh policy

Keep compressed source/derived assets in the build store and ship only regional, zoom-bounded artifacts to clients. Calculate download size from actual compressed asset bytes in the manifest. Use content hashes for deduplication and re-download only changed assets. Do not promise a complete offline California package until the selected layer and zoom combinations have been measured.

## Open decisions for production operations

- Choose the OSM extract/diff host and processing runtime after a small California benchmark.
- Establish the retained historical release window and hosting budget.
- Measure which 3DEP resolution and derivatives meet trail-planning needs in each pilot.
- Decide imagery provider only after checking coverage dates, redistribution and offline caching rights.

## Tahoe R2 pack status

The web app now has the first R1 single-route-editor slice and endpoint-continuation regression. R2 interactive iPhone map work is not yet implemented. The repository currently has no regional tile archive, routable graph, terrain artifact, or MapLibre Native dependency. The example manifest has no assets. Do not copy the live USGS tile URL into an offline pack or claim offline map support from a ZIP manifest alone.

R2 work begins with a renderer spike and a small, reproducible Tahoe fixture. OSM source access is available through the Geofabrik California extract (`https://download.geofabrik.de/north-america/us/california-latest.osm.pbf`); clip to the tested pack bounds and retain ODbL attribution and source date. This extract is not itself a ready-to-render or routing-ready phone pack. No `osmium`, `tippecanoe`, `gdalinfo`, or `ogr2ogr` executable is present in the current build environment, so the pack build must declare/install pinned build tools or use an existing reproducible hosted artifact process. Before bundling USGS topo/elevation, verify the source product/terms and build local artifacts; do not crawl public map tile services into an offline cache.

R2 sequence: (1) pin and integrate MapLibre Native in Xcode, (2) prove the SDK renders a local test archive on iPhone Simulator and physical iPhone with network blocked, (3) add a clipped OSM Tahoe graph and path display artifact with an independently checked route fixture, (4) add a local place index and a documented DEM/profile artifact, (5) expand to the Tahoe coverage the pack actually supports, (6) import through the atomic pack installer and report measured bytes and checksums. The installed pack capability flags must match artifacts actually present. `PACK-E2E-01` in `Plans/TrailMap-Route-Workflow-E2E.md` is the completion gate.

## Tahoe development build

The development app uses the existing offline map canvas with a shaded, georeferenced
map, an independent trail graph, a 3DEP elevation database and a named-feature index.
This lets the native editor exercise local trail routing and profiles while the
MapLibre tile release is developed. The manifest records source snapshots and
SHA-256 digests. The PDF has geographic control points and can also be opened by
the existing viewer.

Build from local copies of the Geofabrik California PBF, a buffered Tahoe 3DEP
floating-point GeoTIFF and the ImageServer JSON response that describes the export.
The builder also accepts the USFS trail GeoJSON as a prototype input with
`--usfs`. The sources are archived under `data-pipeline/build/tahoe-dev`.

```sh
python3 -m venv /tmp/trailmap-gis
/tmp/trailmap-gis/bin/pip install -r data-pipeline/requirements-tahoe.txt
/tmp/trailmap-gis/bin/python data-pipeline/build_tahoe_development.py \
  --osm data-pipeline/build/tahoe-dev/california.osm.pbf \
  --dem data-pipeline/build/tahoe-dev/3dep.tif \
  --dem-metadata data-pipeline/build/tahoe-dev/3dep-source.json \
  --output TrailMap/TahoeDevelopment
/tmp/trailmap-gis/bin/python data-pipeline/compact_tahoe_pack.py \
  --pack TrailMap/TahoeDevelopment
```

`compact_tahoe_pack.py` is the Stage-A compact pass from the PMTiles/GitHub
architecture spec: it rewrites `elevation.sqlite` with raw-deflate blocks,
replaces `graph.json`/`places.json` with `graph.sqlite` (deduplicated
undirected edges + `0.001°` `edgeCells`) and `places.sqlite`, and writes
`coverage.json`, `catalog.json`, and updated `manifest.json` artifact sizes
and SHA-256 digests. The Tahoe development pack drops from about 22.7 MB to
about 10.5 MB before the later PMTiles/MapLibre renderer work.

The output directory is an Xcode folder resource. The sibling archive is for
inspection or transfer. Use the built-in Tahoe entry in Library or Create to
exercise the graph and terrain in the current app.

```sh
xcrun swiftc -O TrailMap/RouteModels.swift TrailMap/TahoeRouting.swift \
  Tests/TahoeRoutingSmoke.swift -o /tmp/trailmap-tahoe-smoke
/tmp/trailmap-tahoe-smoke TrailMap/TahoeDevelopment
python3 scripts/serve-tahoe-web.py --port 4174
```

The web server uses the same read-only data as the app bundle. It serves the
catalog, PMTiles over HTTP Range, local places and routing graphs, and the
localhost-only bulk elevation endpoint.

## Tahoe draft route catalog

Use the [Tahoe route database runbook](../Plans/TrailMap-Tahoe-Route-Database-Runbook.md) to prepare and run a catalog trial. It reuses the existing offline graph and elevation database, and writes a separate draft `routes.sqlite` and review artifacts without changing the pack.

## Tahoe named features and contours

The Tahoe vector tile build puts names into the existing `place` and `water` tile layers. It supplements OSM with USGS GNIS summit and named-stream geometries and named lake/reservoir polygons from the USGS NHD service. The NHD source is retained as a legacy Tahoe pilot snapshot; USGS retired NHD maintenance in 2023, so statewide refreshes should migrate the water adapter to 3DHP. GNIS is refreshed every other month. Sources are public domain/USGS and their attribution is included in the tile metadata.

Build the optional 20 m contour layer from the same pinned 3DEP DEM and coverage used by a region:

```sh
/tmp/trailmap-gis/bin/python data-pipeline/build_tahoe_contours.py \
  --dem data-pipeline/build/tahoe-dev/3dep.tif \
  --coverage TrailMap/TahoeDevelopment/coverage.json \
  --output TrailMap/TahoeDevelopment/contours.pmtiles \
  --tippecanoe /path/to/tippecanoe --pmtiles /path/to/pmtiles
```

The contour builder samples the DEM at approximately 20 m, clips to pack coverage, makes 20 m minor contours and 100 m index contours, then uses Tippecanoe to simplify lower zoom geometry. The resulting 8.7 MB Tahoe PMTiles file is a separately versioned, optional component. Keep it out of required base-map downloads and let users download or remove it independently. Labels themselves add only small feature properties to the base vector tiles; the four Latin Noto Sans glyph ranges are bundled once with the clients (about 375 KB), not repeated for every map.

Use the same contour archive in iOS and web for offline parity. For broad statewide or national distribution, do not blindly bake contours for every cell: benchmark dynamic contours from the local terrain tiles in the web client, and keep the native contour asset optional until MapLibre Native has a supported dynamic contour source. Build this archive per pilot region from pinned inputs with exact bounds and list bytes, interval, vertical units, source revision and checksum in its manifest.

## Regional terrain, contours, and service POIs

The TrailMap vector `place` layer uses the stable `poi_class` values
`campsite`, `lodge`, `shelter`, `visitor_center`, `ranger_station`, `toilets`,
`drinking_water`, `parking`, `outdoor_shop`, `trailhead`, `viewpoint`, and
`peak`. Keep `kind` for broader map labels such as saddles and settlements.
Named OSM service nodes and named service/building ways are retained as place
points; raw OSM tags, `name`, `operator`, `ref`, `osm_id`, and `osm_type` remain
properties. Do not label unnamed services; clients can still draw a symbol for
them if the pack contains one.

The current Tahoe basemap adds 281 named service/building POIs from a regional
Overpass extract. Glacier uses the same extraction rules. Rebuild these data
with the OSM refresh, then verify the base PMTiles metadata still exposes the
`place` layer and its `poi_class` field. The shared parsing fixtures run with:

```sh
python3 -m unittest Tests.test_poi_classification -v
```

For complete pilot-pack contour coverage, use the Terrarium raster builder.
It can read an existing Terrarium MBTiles archive or fetch the requested z13
tile window from `elevation-tiles-prod` before contouring:

```sh
python3 data-pipeline/build_region_contours_from_terrarium.py \
  --download --bounds=-120.455,38.71,-119.915,39.15 \
  --output /tmp/tahoe-contours.pmtiles --min-zoom 9 --max-zoom 15 \
  --pixel-stride 2 --tippecanoe /path/to/tippecanoe --pmtiles /path/to/pmtiles
```

The builder decodes z13 Terrarium elevation into a temporary DEM, samples at
every second source pixel, generates 20 m contours and 100 m index contours,
then clips and simplifies low zoom vectors with Tippecanoe. The effective
horizontal sampling is about 30 m for Tahoe and 25 m for Glacier. Tahoe's
packaged contour archive covers its complete declared bbox and is 9,088,175
bytes at z9–15. Glacier contours are packaged at z10–14 (24,217,428 bytes);
the z8–15 full-resolution candidate is retained under
`data-pipeline/build/glacier/` for visual comparison. The separately optional
Glacier Terrarium hillshade source is 26,396,735 bytes at z8–12; it overzooms
above z12. Source rasters remain in `data-pipeline/build/` for refreshes.
Manifests and catalogs record coverage, checksums, zoom range, contour interval,
and source sampling. Verify packaged assets and contracts with:

```sh
/path/to/pmtiles verify TrailMap/TahoeDevelopment/base.pmtiles
/path/to/pmtiles verify TrailMap/TahoeDevelopment/contours.pmtiles
/path/to/pmtiles verify TrailMap/GlacierNationalPark/glacier-terrain.pmtiles
/path/to/pmtiles verify TrailMap/GlacierNationalPark/glacier-contours.pmtiles
python3 -m unittest Tests.test_contour_pack_contract Tests.test_poi_classification -v
```

## New Map and Cartography Release Procedure

For the end-to-end repeatable process and release test matrix distilled from the Tahoe and Glacier packs, see [NEW-MAP-RUNBOOK.md](NEW-MAP-RUNBOOK.md).

1. **Pin coverage and inputs.** Record the advertised `[west, south, east, north]` footprint, buffered input extent, source revisions/licenses, and tool versions. Keep the advertised bounds aligned across base, DEM, contours, search, routing, web coverage fixtures and iPhone region registration. Retain a source buffer for edge interpolation; do not expose it as downloadable map coverage.
2. **Build the base and its companion data in a staging pack.** Clip the output vectors, not the input download. Keep major lakes and roads at overview scales; retain local roads, trails and watercourses with their classification, names and refs. Keep peak elevation and `poi_class`, including unnamed public facilities for icon-only display. A spring or waterfall is not drinking water. The Tahoe adapter emits `transportation`, `water`, `water_label`, `landcover`, `place`, and a legacy `boundary` layer. Document schema exceptions for other regions instead of assuming these layers exist.
3. **Build cartography from the same extract.** Create `cartography-<region>.json` with `trails`, `boundaries` and `search`. Generate label-only geometry from endpoint-connected named/ref trail components; don't alter the visible paths or route graph and don't bridge gaps. Sample readable windows at the intended zooms and retain shorter carriers for closer zoom. Prefer authoritative USFS administrative forest/wilderness and NPS park outlines to ownership parcels. Dissolve matching administrative features and clip their real edges to the footprint; never turn a rectangular clip seam into a named boundary. Keep the longest edge when a length filter would otherwise erase a small park.
4. **Build terrain and contours as separate assets.** Keep real Terrarium elevation samples for hillshade and 3D, and vector contours for sharp linework. Never derive the DEM from contours or treat black/transparent RGB as a portable elevation mask. Place textured or shaded vegetation beneath relief and keep contours, trails and labels above it. Tune close-zoom shadow color and intensity where the map gets dark; fading coarse shading can make artifacts less visible, but only higher-resolution elevation adds detail. Compare a sharper local DEM slice against the existing pack before increasing the entire pack size.
5. **Verify, then publish the same artifacts to both clients.** Run the archive and visual gates below. Copy the candidate base and sidecar beside the shipped terrain/contours, update artifact bytes, SHA-256, attribution and revision, and recheck the served web pack and installed iPhone bundle. Do not swap the routing or elevation lookup database for a style-only change. If a region is new, register its coverage and assets explicitly; Tahoe/Glacier pilot builders are not generic region builders.

### Tahoe Rebuild Example

Use pinned copies of the California PBF, PAD-US snapshot and line-delimited
federal `place.geojson`/`water.geojson` cache. The existing pilot sidecar tool
expects the Tahoe and Glacier extraction caches at their workspace build paths.
Use a staging tree or back up the existing extraction cache before rebuilding it.

```sh
python3 data-pipeline/build_tahoe_pmtiles.py \
  --osm data-pipeline/build/tahoe-dev/california.osm.pbf \
  --output data-pipeline/build/tahoe-cartography \
  --padus data-pipeline/build/tahoe-pmtiles-expanded/padus.geojson \
  --federal-cache /path/to/pinned/federal-cache \
  --cartography-preview \
  --tippecanoe /path/to/tippecanoe --pmtiles /path/to/pmtiles

python3 data-pipeline/build_cartography_preview_features.py \
  --output data-pipeline/build/tahoe-cartography

python3 data-pipeline/validate_tahoe_cartography_tiles.py \
  data-pipeline/build/tahoe-cartography/base.pmtiles --pmtiles /path/to/pmtiles
python3 -m unittest Tests.test_cartography_preview_features
```

The sidecar builder defaults to the pinned USFS/NPS sources in
`data-pipeline/boundary-sources/`. For a different region, reuse
`preview_features` with that region's extracts and footprint instead of
renaming a Tahoe or Glacier output. Use the same source snapshot for base and
sidecar to avoid labels pointing at removed or renamed features.

### Coverage and Render Gates

**Glacier failure:** The advertised bbox was `[-114.25, 48.40, -113.12, 49.02]` in west, south, east, north order. Tippecanoe clipped the vectors to that rectangle. The Terrarium builder selected tiles that intersected it but sampled full 256 x 256 elevation images, including pixels beyond the edge. At z8 the four intersecting tiles span roughly `[-115.31, 47.99, -112.50, 49.84]`. The PMTiles header still declared the correct bbox. Bounds metadata and tile selection do not clip pixels inside a tile. The web's translucent outside fill only dimmed the excess; iOS did not mask it. Use an opaque inverse-footprint mask above regional map content and below user route/pin overlays. This is a display fix, not a change to the elevation archive.

For every new region or revision:

1. Define the authoritative ROI/access-corridor inputs once, generate the Glacier-style padded MultiPolygon footprint, and carry that footprint through the pack metadata and both clients. The rectangular `coverage` value is only the acquisition/framing envelope. Fetch enough surrounding data for interpolation and seam-free shading without presenting that margin as usable coverage. A bbox is a tile index hint, not clipping geometry. See the [coverage contract](../Plans/TrailMap-Map-Architecture-and-Label-Handoff.md#coverage-contract).
2. Clip vector geometry to the advertised footprint. For tile-based DEM, keep valid edge samples where the renderer needs them and explicitly enforce the visible footprint in both clients. Reuse or generalize the Glacier mask rather than assuming a new region inherits it. If changing DEM encoding or NoData handling, test it in both renderers; transparent or zero-filled RGB is not a portable elevation mask and can create false relief.
3. Run the archive parity gate on the final files used by both clients (requires the Python `pmtiles` package). For packs carrying `coverage.json`/`manifest.json` footprints, point it at the pack directory; `coverage.json footprint` is the authoritative usable polygon shared with footprint-aware route generation. Use `--footprint-plan` for staged artifacts or the legacy `--footprint` rectangle for old packs:

   ```sh
   python3 scripts/validate_coverage_parity.py \
     --footprint=-114.25,48.40,-113.12,49.02 \
     --pack-dir TrailMap/GlacierNationalPark
   ```

   In polygon mode this checks footprint/acquisition-envelope metadata consistency, requires terrain tiles for positive-area usable-footprint intersections, samples base/contour vector tiles along interior scanline transects, and decodes boundary MVT geometry into acquisition-margin clipping diagnostics. PMTiles headers are validated as sane data extents rather than required to match the envelope exactly. Tiles or geometry inside the rectangular envelope but outside the polygon are allowed because clients mask them; publication fails only for missing interior coverage, tiles/vector geometry outside the envelope, or artifact integrity problems. Invisible graph/places/elevation overshoot inside the acquisition envelope is likewise reported as a diagnostic/warning rather than failed merely for existing; footprint-aware route generation independently rejects use of outside-footprint geometry. The gate does not pixel-mask-audit terrain inside straddling tiles or inspect visual quality; a pass alone would not have caught the Glacier display bug. See `NEW-MAP-RUNBOOK.md` section 7.2 for exact semantics and limitations.
4. On web and iPhone, load the actual release assets and inspect every edge and corner at the lowest terrain zoom, a typical trail zoom, and one level above native terrain max zoom. Probe just inside, just outside (in the same edge tile), and farther outside. Confirm expected trail/label coverage and continuous relief inside, no shaded terrain outside, and no blank strip, seam, or artificial cliff at the edge. Check region switching on web so the previous mask does not leak. Keep screenshots with the pack revision; do not rely on a tight default camera fit to hide the edge.
5. Verify the same pack at overview, planning and trailhead scales. Pan and zoom slowly in both directions to catch full-strength layer pop-in; use interpolated opacity ramps and allow room before hard zoom cutoffs. Check that longer trail names appear at planning zooms, short switchback labels appear when they fit, and trail and boundary lines remain distinguishable. Review wet areas, dense forest and steep terrain (Camp Richardson and Glen Alpine for Tahoe). Test map search, layer visibility, route placement and export using only local data.

Check peak retention in the **packaged tiles** at planning zooms, not just in the raw extracts or search index. Glacier's tile density limits deferred major summits around Logan Pass to higher zooms. Its cartography sidecar carries clipped peak points with names and source elevations so the iPhone can place them independently of vector-tile thinning. Verify the Peaks and Trails toggles separately at Logan Pass.

## 3D terrain with the current packs

The existing Terrarium PMTiles are digital elevation models: pixels encode heights, not pre-rendered shading. Tahoe ships z8-13 and Glacier z8-12. Those are sufficient to prototype real terrain relief without new elevation downloads, mesh assets, contours, or vector rebuilds. Overzoom reuses native samples; it does not add surface detail. Routes, trails, and water can use the existing vector data, but their placement on the terrain must be verified. A pitched flat map or building extrusions are not the same as terrain relief.

- **Web:** The pinned MapLibre GL JS supports [`setTerrain`](https://maplibre.org/maplibre-gl-js/docs/API/classes/Map/#setterrain). Separate the mesh and hillshade renderer sources while reading the same local DEM archive. Check trail and route draping, pins and labels offline. Keep route editing and print/export flat.
- **iPhone:** The pinned MapLibre Native SDK has hillshade but no terrain mesh API. For supported packs, Navigate uses one offline WebKit map that starts flat and mounts the mesh only when requested. Verify the 2D/3D button and two-finger tilt in both directions, that rotation alone does not enable the mesh, and that the map controls, route, pins, location and layer settings remain in place across both modes. Create and unsupported packs retain the native flat map. Check memory, frame rate and thermal behavior on a physical iPhone before release.
- **3D edge gate:** The 2D fill mask hides shading but does not clip the elevation mesh. Inspect the footprint at pitch and from multiple directions for raised ground outside the pack, hard drops, and missing tiles. If needed, constrain the preview camera to keep the edge out of view, or plan an explicit terrain mesh clip or a separately identified context buffer before releasing full-footprint 3D. Keep measurement and elevation profiles on the existing data path, independent of visual exaggeration.
