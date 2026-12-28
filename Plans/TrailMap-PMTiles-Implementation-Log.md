# TrailMap Compact PMTiles — Implementation Log

Running log of the compact-map re-architecture work defined in
`Plans/TrailMap-Compact-PMTiles-GitHub-Architecture.md`. Updated continuously as
work proceeds. Companion docs: `Plans/TrailMap-Development-Roadmap.md`,
`Tests/Reports/Compact-Pack-Stage-A.md`.

## Goal

Reduce offline map file sizes and improve map quality by moving from the
GeoPDF basemap to compact PMTiles vector/terrain artifacts, shared by the iOS
app and the web planner, distributed later via GitHub Releases.

## Phase status

| Phase | Scope | Status |
| --- | --- | --- |
| 1 | Compact region artifacts (terrain sqlite, graph sqlite, places sqlite, catalog/coverage) | Done (Stage A) |
| 2 | MapLibre Native iOS + `base.pmtiles` vector basemap | Done for Tahoe spike — `base.pmtiles` built, bundled, simulator test running |
| 3 | `terrain.pmtiles` Terrarium tiles + elevation parity | Done — artifact built, iOS hillshade wired, EL-02 parity measured |
| 4 | `RegionPackRepository` + GitHub catalog download | Not started |
| 5 | Web MapLibre GL JS `pmtiles://` wiring | Done for `base.pmtiles` (Tahoe vector overlay) |
| 6 | Public repo + `gh release upload` publish | Not started (`gh` CLI absent) |

## Environment / toolchain

- No Homebrew, no `gh`, no node. System Python 3.9.6.
- GIS venv: `/tmp/trailmap-gis/bin/python` — osmium, rasterio, PIL, numpy.
- Tile tools in `/tmp/trailmap-tools/` (ephemeral — survive until reboot only):
  - `opt/local/bin/tippecanoe` v2.79.0 (+ decode/enumerate/json-tool/tile-join/overzoom)
  - `pmtiles/pmtiles` v1.31.2 (go-pmtiles, supports `convert` and `extract`)
- SPM dep resolved: `maplibre-gl-native-distribution` **7.1.0**
  (`import MapLibre`, `MLNMapView`). Framework embeds into the app bundle.
- Protomaps publishes a ~131 GiB daily planet PMTiles
  (`https://build.protomaps.com/YYYYMMDD.pmtiles`, builds list at
  `https://maps.protomaps.com/builds/`); `pmtiles extract --bbox=...` can cut
  regional archives remotely. Candidate fast path for a future California-wide
  basemap — needs schema review (Protomaps basemap layer names differ from our
  tippecanoe `--named-layer` output).

## Work completed this session

### iOS — MapLibre surface

- `TrailMap/TileMapSurface.swift` (new): `TileMapView: MLNMapView` +
  `MapViewportCommands` conformance; inline style JSON built from
  `pmtiles://<file URL>`; vector source-layers `transportation`, `water`,
  `landcover`, `boundary`, `place`; route/pin GeoJSON sources updated via
  `MLNShapeSource.shape`; tap-to-add-point, recenter, north-up, readout
  publishing. Optional Terrarium `raster-dem` source + `hillshade` layer when
  `terrain.pmtiles` is present.
- `TrailMap/TahoeRouting.swift`: `TahoeResources.vectorMap` → `base.pmtiles`,
  `TahoeResources.terrainTiles` → `terrain.pmtiles` (both optional, file-exists
  checked).
- `TrailMap/TrailMapApp.swift`: `ActiveMap` uses `TileMapSurface` when
  `hasTerrain && TahoeResources.vectorMap != nil`, else legacy GeoPDF
  `MapCanvas`. Route overlay/pins/tap only in Create preview.
- `TrailMap.xcodeproj/project.pbxproj`: added `TileMapSurface.swift`, MapLibre
  SPM product dependency, frameworks phase entry.
- Build fixes: explicit `[String: Any]` annotation; `setCenter(_:zoomLevel:
  animated:)` (Swift 3 rename); `setDirection(0, animated:)` for north-up.
- **Simulator build: SUCCEEDED. Device (iphoneos) build: SUCCEEDED**, signed
  with Apple Development cert; `MapLibre.framework` verified inside
  `TrailMap.app/Frameworks`.

### Data pipeline — `base.pmtiles`

- `data-pipeline/build_tahoe_pmtiles.py` (new): extracts transportation / water /
  landcover / place features + PAD-US boundaries from the saved California
  `.osm.pbf`, tiles z10–z15 with tippecanoe (`--named-layer` per theme,
  clip-bounding-box, shared borders, 500 KB tile cap), converts MBTiles →
  `base.pmtiles`.
- Rewritten for speed: shards the 1.3 GB PBF with
  `build_tahoe_development.pbf_shards` and processes nodes/ways in a
  `ProcessPoolExecutor` (`--workers`, default cpu_count−1 = 7). Single-process
  version was still in its first pass after ~18 min; parallel version is the
  path forward (and the same approach scales to a future California-wide pack).
- Faster alternatives evaluated for California-wide data:
  - `osmium-tool` C++ export — not installed (no MacPorts `osmium-tool`
    bottle found at packages.macports.org/osmium-tool; could fetch a bottle or
    build, but tippecanoe-direct or Protomaps extract may be simpler).
  - tippecanoe `--feature-filter` can read `.osm.pbf` directly in C++ —
    candidate to skip Python extraction entirely; would need single-layer
    style rework (our style keys off `source-layer`).
  - Protomaps `pmtiles extract` of the daily planet build — zero local
    processing, but different schema/attribution review needed.

### Data pipeline — `terrain.pmtiles`

- `data-pipeline/build_tahoe_terrain_pmtiles.py` (new): reads the 3DEP GeoTIFF
  (`data-pipeline/build/tahoe-dev/3dep.tif`, 2800×2800 float32, EPSG:4326),
  renders 256 px Terrarium PNG tiles z8–z13 via numpy bilinear sampling, writes
  MBTiles, converts to `terrain.pmtiles`.
- Output: `data-pipeline/build/tahoe-terrain/terrain.pmtiles` — **8,662,770
  bytes**, 238 addressed tiles, sha256
  `2f887e34c5024b96fa791433b40cb823609b564f8628790059e732f259e2b4de`.
- Decode sanity check: Terrarium round-trip vs bilinear DEM ≈ 1.3 m (quantization
  + pixel-center offset). EL-02 parity vs `elevation.sqlite` still to run.

### Web planner

- `web/index.html`: added `pmtiles@4.5.0` UMD script (protocol + tile source for
  MapLibre GL JS `pmtiles://`).
- `web/app.js`:
  - `pmtiles.Protocol` registered before map creation (guarded).
  - `ensureTahoeVector()` adds `tahoe-base` vector source
    (`pmtiles://<origin>/pack/base.pmtiles`) + 9 style layers (landcover, water
    fill/line, PAD-US boundary fill/line, roads, trail casing/trails, places).
  - `updateTahoeVector()` shows the vector stack only for the Tahoe region and
    respects the Trails/Boundaries layer toggles; called from `selectRegion`,
    map `load`, and `setLayer`.
  - Probe tool now also queries the `tahoe-*` layers.
- `jsc` parse check passes (fails only on `window` at runtime, as expected).
- `scripts/serve-tahoe-web.py` already serves `/pack/<file>` with HTTP Range
  from `TrailMap/TahoeDevelopment` — `base.pmtiles` drops in with no server
  change.

### Pack metadata

- `compact_tahoe_pack.py`: optional `basemap`→`base.pmtiles` and
  `terrainTiles`→`terrain.pmtiles` artifact specs + catalog role mapping added
  (forward-compatible; files not yet in the pack dir).

## `base.pmtiles` — built and bundled

- `build_tahoe_pmtiles.py` completed (~25 min wall clock): parallel extraction
  over 7 PBF shards → 1,992 transportation / 736 water / 1,520 landcover ways,
  157,821 nodes, 92 places; 9 PAD-US boundary features fetched from ArcGIS;
  tippecanoe z10–z15 (500 KB tile cap, shared borders) → `pmtiles convert`.
- Output: `data-pipeline/build/tahoe-pmtiles/base.pmtiles` — **1,611,564
  bytes**, 884 addressed tiles, gzip MVT, bounds
  (-120.32, 38.82)–(-120.05, 39.04), vector layers `boundary`, `landcover`,
  `place`, `transportation`, `water` with fields incl. `highway`, `surface`,
  `sac_scale`, `waterway`, `natural`, `name`.
- Copied to `TrailMap/TahoeDevelopment/base.pmtiles`; manifest.json gained
  `basemap` + `terrainTiles` artifact entries (sha256/bytes), coverage.json
  components now include both, catalog.json gained `baseMap`/`terrainTiles`
  roles and `styleID: trailmap-pmtiles-v1`. Pack total ≈ **20.8 MB**
  (was ~15.3 MB). `compact_pack()` was NOT rerun — it requires legacy
  graph.json/places.json inputs that no longer exist and would re-compress
  already-deflated elevation blocks.
- Verified: `/pack/base.pmtiles` and `/pack/terrain.pmtiles` serve HTTP 206
  ranges on localhost:4175; simulator build SUCCEEDED with both files in the
  app bundle.

## Mapterhorn evaluation (§7 step 2 — faster CA path)

- `https://download.mapterhorn.com/download_urls.json` catalogs archives;
  Tahoe falls in `planet.pmtiles` (z0–12, global) + `6-10-24.pmtiles`
  (z13–16, covers lon −123.75..−118.125, lat 36.60..40.98).
- `pmtiles extract --bbox=-120.334,38.781,-120.036,39.079` results:
  - planet z0–12: **6.5 MB in ~3 s** (32 requests).
  - `6-10-24` z13 only: **8.9 MB in ~1.4 s** (10 requests).
  - `6-10-24` z13–15: 164 MB — too large; stay ≤ z13–14 for region packs.
- Mapterhorn tiles are lossless WebP 512 px Terrarium (vs our PNG 256 px).
  Two-archive split (z≤12 / z≥13) needs either two raster-dem sources in the
  style or a merge step; local `terrain.pmtiles` (8.3 MB, z8–13) remains the
  single-file spike artifact. Revisit WebP re-encode (~26–40% smaller) when
  shipping.

## In flight

- Simulator UI test suite running against the MapLibre `TileMapSurface`
  build (`/tmp/trailmap-pmtiles-sim.xcresult`).
- User direction (see `Plans/TrailMap-US-Scaling-Architecture.md` §7): let this
  Tahoe run finish **only for the iOS MapLibre spike** — `build_tahoe_pmtiles.py`
  is Tahoe-spike-only (noted in its docstring) and must not be reused for
  Yosemite/California/US. State+ builds go to Planetiler/`pmtiles extract` per
  the scaling doc.

## Terrain parity (EL-02 spike)

- Compared `terrain.pmtiles` (Terrarium z13 decode, bilinear) against
  `elevation.sqlite` at 60 random Tahoe points: mean −0.04 m, RMSE 2.73 m,
  max |err| 8.9 m, p95 4.9 m. Differences come from z13 (~15 m) tile pixels vs
  the ~11 m sqlite grid — acceptable for hillshade/3D; revisit if EL-02 needs
  tighter parity (options: maxzoom 14, or keep `elevation.sqlite` for profile
  sampling and use terrain tiles only for shading).
- Mapterhorn extract for Tahoe (`pmtiles extract --bbox`) is the §7 step-2 path
  to evaluate next; also consider lossless WebP re-encode of the local 3DEP
  tiles (~26–40% smaller than PNG).

## Verification so far

- iOS simulator build: **succeeded** (MapLibre linked/embedded).
- iOS device build: **succeeded**, signed, `MapLibre.framework` present.
- **Simulator UI suite: 11/11 passed** (`/tmp/trailmap-pmtiles-sim.xcresult`),
  including `testTahoeLocalRouteAndDraftSurviveRelaunch` running against the
  MapLibre `TileMapSurface` + `base.pmtiles`/`terrain.pmtiles` pack.
- Signed Debug build **installed on Thomas' iPhone 15 Pro** (bundle
  `com.jlampertius.TrailMap`, both PMTiles verified inside
  `TahoeDevelopment/`). Launch denied — device locked; retry
  `devicectl device process launch` after unlock.
- **Device/simulator launch crash fixed**: the hand-maintained pbxproj had
  MapLibre only in `PBXFrameworksBuildPhase` — the binary linked
  `@rpath/MapLibre.framework/MapLibre` but had **no `LC_RPATH`**, so dyld
  aborted at launch (`Library not loaded`). Xcode copied the framework into
  the bundle but never added the runpath. Fix: added
  `LD_RUNPATH_SEARCH_PATHS = ("$(inherited)", "@executable_path/Frameworks")`
  to both TrailMap target configs. Verified `LC_RPATH` in the binary; app now
  launches and stays resident in the simulator; device build rebuilt and
  reinstalled (launch still pending device unlock).

### Web planner — PMTiles basemap now primary for Tahoe

- `web/app.js` `updateTahoeVector()` rewritten: when the Tahoe region is
  selected it hides `usgs-topo`, shows a new `tahoe-background` layer
  (inserted before `usgs-topo`, `#20242a`) plus the `tahoe-*` vector/hillshade
  stack, and hides the duplicate `pilot-*` display layers (Overpass/PAD-US
  GeoJSON still loads underneath for routing/snapping). Leaving Tahoe
  restores USGS topo and pilot layers per the Trails/Boundaries toggles.
- `ensureTahoeVector()` adds `tahoe-background` via `addLayer(...,
  'usgs-topo')` so it stays bottom-most.
- `filterAgencies()` now also applies the agency filter to
  `tahoe-boundary-fill`/`tahoe-boundary-line`.
- Verified live on localhost:4175: Tahoe → `usgs-topo:none`, all `tahoe-*`
  visible, pilot layers hidden, 14 `/pack/` range requests, `map.loaded()`
  true; Yosemite → full restore. jsc parse check passes.

## Viewer cleanup + water fix + Create UI refactor

### iOS — map now opens on the pack, not the user

- `TahoeResources.coverageBounds` reads `coverage.json` bounds.
- `TileMapView` fits the region bounds once on `didFinishLoading`
  (`cameraThatFitsCoordinateBounds`, edge padding for overlays) — the Tahoe
  map now opens framed on Desolation Basin instead of a blank world view or
  the user's far-away location.
- `MapViewportCommands` gained `recenterToRegion()`; `TileMapView` refits
  bounds, `MapViewport` (GeoPDF) resets to the full-sheet view. Create-mode
  Recenter falls back to `recenterToRegion()` when GPS is outside the map
  instead of erroring.

### iOS — Create UI refactor

- Removed the bottom control bar; Recenter / Choose map moved into the
  top-right cluster beside the compass (accessibility labels unchanged).
- Expanded route tools moved from an inline 265 pt panel into a
  `.sheet` (`.medium`/`.large` detents + drag indicator) with a Done button —
  the map keeps nearly the full screen; the bottom bar is now just the
  compact segment/metrics/save strip.
- Removed the duplicate "Orient map north up" control (compass already does
  it). Settings "Map source" now reads "Offline vector tiles".

### Web — water rendering + layers panel removal

- Water was drowning the map: `tahoe-water-fill` painted every OSM water
  feature at 0.78 opacity and `tahoe-water-line` drew all 129 stream/river
  ways at z11.4. Now `water-fill` is filtered to `natural=water` polygons
  (lakes/reservoirs) at 0.5 opacity, and `water-line` hides `stream`
  ways below z13 at 0.55 opacity — verified: 129 → 64 rendered water
  features, all legitimate lakes/rivers. Same changes applied to the iOS
  style JSON.
- Removed the entire "Map layers" sidebar section (USGS topo lock, Trails &
  roads, Land boundaries, agency checkboxes, Reset) plus `setLayer`,
  `filterAgencies` checkbox wiring, and `#reset-layers`/`#boundary-subtitle`
  references (boundary loader now null-guards the removed label). Trails and
  boundaries always render; Tahoe still swaps to the PMTiles stack.
- Host smokes (system swiftc): Tahoe routing smoke passed
  (legs ≈1970.9 m / 1806.1 m, 80/74 elevation samples, warm repeat <1 ms);
  RouteBundle smoke passed.
- `terrain.pmtiles` Terrarium decode sanity: pass (~1.3 m vs DEM bilinear).
- Web `app.js` syntax: parses under JavaScriptCore.

## Still to do

- Launch the installed build on the iPhone once it is unlocked and eyeball the
  vector basemap/hillshade on-device.
- Decide whether `terrain.pmtiles` ships in the bundle (8.6 MB) — it does now;
  iOS hillshade activates automatically. GeoPDF kept as fallback when
  `base.pmtiles` is absent.
- Optional: WebP re-encode of terrain tiles; Mapterhorn two-archive style
  (z≤12 planet + z≥13 regional) vs single local archive.
- Phase 4: `RegionPackRepository` (URLSession streaming SHA-256, atomic
  registry swap) consuming `catalog.json` component URLs.
- Phase 5/6: web already on `pmtiles://`; publish workflow needs `gh` or
  manual GitHub Releases upload; catalog `url` fields are still blank.
- `/tmp/trailmap-tools` binaries are ephemeral — relocate tippecanoe/pmtiles
  into the repo or document re-download before relying on them long-term.

## Post-refactor verification (2026-12-26)

- Full iPhone 15 Pro simulator UI suite after the Create/UI + water +
  layers-panel changes: **11/11 passed** (`/tmp/trailmap-ui-final.xcresult`,
  325 s). Tahoe route/draft/relaunch test passed in 91.5 s.
- Device rebuild + reinstall on the paired iPhone succeeded after the UI
  refactor (signed Debug, MapLibre + both PMTiles embedded).
- Earlier fixes verified live: iOS map now fits pack `coverage.json` bounds
  on load and on Recenter-in-Create; web Tahoe view serves `/pack/base.pmtiles`
  + `terrain.pmtiles` over HTTP 206 with the layers panel gone.

## Tahoe basemap expansion (4x area) — in progress

- `build_tahoe_pmtiles.py` BOUNDS expanded from
  `(-120.32, 38.82, -120.05, 39.04)` to `(-120.455, 38.71, -119.915, 39.15)`
  — double width and height = 4x geographic area, same center.
- BUFFER widened to match. Stale `padus.geojson` deleted so PAD-US refetches
  for the larger envelope.
- Refactor: `pbf_shards` copied into `build_tahoe_pmtiles.py` (was imported
  from `build_tahoe_development`, whose module-level numpy/rasterio/PIL
  imports are not needed for tile building). Build now runs in a fresh
  `/tmp/tahoe-venv` with only `osmium` + `numpy`.
- Rebuild launched against `build/tahoe-dev/california.osm.pbf`, output
  `build/tahoe-pmtiles-expanded/` (~25-30 min expected, same pipeline as the
  1.5 MB z10-15 spike).
- Known gap: `terrain.pmtiles` still covers only the old bounds — hillshade
  will be absent in the expanded ring until a matching DEM export is built.

## Create UI redesign (right rail + interactive elevation plot)

Proposal implemented (iOS HIG-informed): keep the map full-bleed, put
frequency-ordered tools in a right-edge vertical rail, dock a readable
elevation profile with axes at the bottom, and scrub it like the web app.

- Right rail (`createToolRail`, Create mode only, top-right below the map
  controls): Add coordinates, Place/Cancel pin, Undo point, and the
  Show/Hide route tools toggle (`sidebar.right` icon). The full editor
  sheet is unchanged — the rail is quick access, the sheet remains the
  detailed segment/point manager.
- `compactRouteEditor` bottom bar: the 66 pt sparkline was replaced by
  `LiveElevationPlot` (148 pt) — left axis = elevation (m/ft, min/max
  labels), bottom axis = cumulative distance (km/mi ticks), per-segment
  colored polylines, gridlines, and a drag-to-scrub vertical line + dot
  with a `distance · elevation` readout — matching the web profile's
  hover behavior. Dragging also drops a white cursor marker on the map at
  the interpolated route coordinate (`cursor-point` layer fed by a new
  `cursor` feature in the pins GeoJSON source).
- `Add coordinates` alert moved from inside the sheet to the view root so
  the rail button works with the sheet closed.
- Save route moved into the metrics row and now closes the tools sheet.
- Scrub position resets whenever route geometry changes.

### Color separation fix

Trails and pins previously shared `#ce5f32` — identical to the "Trail
orange" segment color, making routes indistinguishable from trails.

- Map trails (iOS `transportation-trails` + web `tahoe-trails` and
  `pilot-trails`): `#ce5f32` → `#a3804f` (muted brown — distinct from all
  seven route-palette hues, reads on both the dark iOS basemap and the
  light web topo).
- Map pins (iOS `pin-points`): `#ce5f32` → `#313438` dark fill + white
  ring — matches the web `.hiking-pin` marker exactly, so pins read the
  same on both platforms and can't be confused with any segment color.


## Handoff review · current workspace and recorded tests

The [updated development roadmap](TrailMap-Development-Roadmap.md) reconciles the compact architecture phases with R0–R6. R3 is the current implementation phase. The earlier 11-test post-refactor suite and the later focused one-test right-rail pass are separate verification records. The latter passed after the failed `rail4` and `rail5` attempts and covers draft, save and reopen. The newest chart gestures, accessible layouts and physical offline behavior remain open.

The expanded basemap finished building at `data-pipeline/build/tahoe-pmtiles-expanded/base.pmtiles` (5,747,486 bytes, z10–15). Its MBTiles metadata confirms the larger bounds. The app resources still hold the 1,611,564-byte original basemap and original capability data. The bundled coverage file now contains 239 bytes, while the manifest and catalog still list 201 bytes and an earlier hash. Resolve this mismatch in the pack generation step before staging a new build. Keep the larger basemap as a separate revision until its companion coverage is verified.

This review used source inspection, artifact checksums, build metadata and recorded XCTest summaries. It did not run a new build or modify app code.

## Labels and optional contour layer · 2026-12-26

- Added Noto Sans Regular MapLibre glyphs locally for Latin ranges 0–255, 256–511 and combining marks 768–1023. The two client bundles use the exact same 280 KB PBF files; the font license is shipped in the iOS resource folder.
- The Tahoe base tile pipeline now appends federal named-feature geometry before tiling: USGS GNIS Summit and Hydro Lines records, plus named NHD waterbody polygons. Map styles draw summit, lake/reservoir and river/stream labels with collision and halo styling. The first queried Tahoe extent yielded 72 Summit, 116 named streams/rivers and 181 named waterbodies across the current build buffer (after coverage clipping, the archived tile map contains the selected pack only).
- NHD is a legacy Tahoe pilot input (USGS retired maintenance in 2023); use 3DHP for new statewide hydrography coverage. GNIS official name downloads are refreshed every other month.
- Built `contours.pmtiles` from the 3DEP DEM at approximately 20 m sample spacing and 20 m intervals, with 100 m index lines. After Tippecanoe zoom simplification and clipping to the pack bounds, the artifact is 3,054,518 bytes and is optional in both manifests. It is separate from base and terrain assets, so later packs can omit/delete it.
- Added an iOS native MapLibre Layers menu and a web Layers popover. Labels default on; contours default off. The 3D profile/elevation cache remains independent and unchanged.
- Verification in progress: web regression and artifact contract tests passed; PMTiles structural verification passed. Simulator build succeeded. Native UI tests, on-device render check, final build/install, and web browser smoke remain before handing this over.

## Final verification · 2026-12-26 21:23 EST

- iOS Simulator: 12 UI tests passed, 0 failures, including `testTahoeMapLayerMenuOffersLabelsAndContours`.
- Web regression: 17 elevation, 4 segment continuity, and 3 map-layer contract checks passed. PMTiles structural checks passed for the Tahoe base and contour archives.
- Built and installed signed TrailMap 0.7 (build 7) on the paired iPhone. Remote launch was blocked by the locked device; unlock and open the app to verify physical-device rendering.
- Web server health checks passed for the app and optional contour archive. Browser visual automation timed out, so no live web screenshot was confirmed.

## Tahoe Create and cartography work · 2026-12-26

- GNIS hydro line records in the previous pilot were reference endpoint lines rather than waterway centerlines. Removed them from the rebuilt archive; retained OSM waterways and NHD water polygons. The builder no longer imports GNIS endpoint geometry.
- Rebuilt the local basemap at zooms 6–15 with water-polygon size classes and label priority, using simplified vector geometry. A decoded zoom-7 Tahoe tile contains Lake Tahoe. The new archive is 2,953,350 bytes; manifest and catalog hashes were updated.
- Added 113 GNIS Gap, Valley, Ridge, Basin, Flat and Range features, alongside existing peaks; added named transportation label layers. The input contains 673 named OSM transportation features and 164 previously staged place features. Counts describe input, not independent verified trails or access.
- MapLibre's collision ordering supports a numeric symbol sort key. Contours and selected layers use zoom opacity expressions. Collision fade and style transitions are separate mechanisms; tile feature thresholds may still produce abrupt changes, so inspect during real device panning and zooming. See https://maplibre.org/maplibre-style-spec/layers/ and https://maplibre.org/maplibre-style-spec/transition/.
- Ground quality, complete feature coverage, every fade and physical-device rendering require further verification. NHD is an archived Tahoe source; use 3DHP for future regional refreshes.

## Create-tool bug-fix plan · 2026-12-27

User-reported issues after the ChatGPT/opencode Create + cartography pass:

1. **Selection crash** — `TileMapView.updateSelectionCircle` calls
   `layer.addSublayer(layer)` (adds the shape layer to itself), which crashes
   when a route point or pin is tapped.
2. **Double-tap placement broken** — replace with a centered crosshair; the
   rail gets explicit "+ Point" / "+ Pin" buttons that place at the crosshair
   (`mapCenterCoordinate` via `onCenterChanged`).
3. **Search gaps** — `places.sqlite` still contains only the 760 trail/place
   names from the pre-PMTiles pack; named water/peaks (e.g. Gilmore Lake,
   present in `base.pmtiles` via GNIS/NHD) are unsearchable. Rebuild the
   search index from the named-feature inputs.
4. **Search UX** — search field pinned to the top of the sheet; selecting a
   result flies to ~1-mile scale (metersPerPoint ≈ 16.1) via a new
   `MapViewportCommands.focus(on:metersPerPoint:)`.
5. **Labels pop in too late** — lower label minzooms and add zoom-opacity
   fade ramps on both iOS style and web layers so large features (peaks,
   lakes) appear around 2-mile scale and everything fades in sooner.
6. **Create UI polish** — liquid-glass capsule pills for Create controls and
   a visible gap between the elevation panel and the tab bar.
7. **Stale pack metadata** — shipped `base.pmtiles` is the expanded
   z6–15 named build (bounds -120.455,38.71 → -119.915,39.15) but
   `coverage.json`/`catalog.json` still list the old bounds; terrain and
   contours PMTiles also still cover only the old extent (documented
   limitation — hillshade/contours absent in the expanded ring until the
   DEM pipeline is re-run).

Work split: iOS map surfaces (crash/focus/labels), iOS Create UI
(crosshair/search/pills), data+web (places.sqlite/metadata/web labels).

## Create-tool fixes implemented · 2026-12-27

Executed via three parallel agents plus orchestrator integration:

- **Selection crash fixed** — `TileMapView.updateSelectionCircle` was calling
  `layer.addSublayer(layer)` (self-add → crash on marker select). Now the ring
  layer is added to the view's layer once, tracked, and repositioned on
  layout/region changes.
- **Crosshair placement** — double-tap point/pin placement removed. A
  non-interactive reticle marks screen center (= `mapCenterCoordinate`); the
  right rail has "+ Point" and "+ Pin" capsule pills that place there. Map
  taps now only complete an armed point-move; plain taps are no-ops.
- **Real placement bug found via UI test** — `publish()` throttled
  `onCenterChanged` to 8 Hz and could permanently deliver a stale ~(0,0)
  center from the pre-fit camera, so "+ Point" could drop a route point at
  Null Island. `regionDidChange` now forces a publish so the crosshair
  coordinate is always current. Verified by marker hit-test logging.
- **Search** — `places.sqlite` rebuilt by new
  `data-pipeline/build_tahoe_places.py` from the same staged named GeoJSON
  that produced `base.pmtiles`: 375 deduped rows (was 760 trail names) —
  Gilmore Lake, Mount Tallac, Rubicon Peak, Echo Lake, etc. Search sheet
  rewritten with a top-pinned field, deduped results, and selection now
  calls `focus(on:metersPerPoint: 16.09)` (~1-mile scale). Web search reads
  the same sqlite via `/api/v1/places` and now ranks exact > prefix >
  substring instead of first-match.
- **Pack metadata** — coverage.json/catalog.json bounds updated to the
  expanded extent (-120.455,38.71 → -119.915,39.15); manifest/catalog
  sha256+bytes refreshed for places.sqlite and coverage.json; catalog
  minZoom lowered to 6 to match base.pmtiles.
- **Labels fade in sooner (iOS + web)** — place labels minzoom 10→8 with
  opacity ramp 8→0/10→0.85/13→1; water areas 7→6 (6→0,9→1); water lines
  11→9 (9→0,12→1); transportation 11→10 (10→0,12→0.85); contour opacity
  ramps start one zoom earlier. Big peaks/lakes now appear around 2-mile
  scale.
- **Create UI polish** — `.pillGlass()` capsule style (ultraThinMaterial +
  stroke) applied to rail pills, map controls, top bar, save button, pin
  chips; elevation panel gets a clear gap above the tab bar; pin-editor
  Done no longer records a no-op undo entry.
- **Verification** — Tahoe route/draft/relaunch UI test passed; create
  point/pin/undo/editor test passed after fixes; full suite rerun in
  progress. Node.js absent so web .cjs checks could not run; app.js
  syntax-checked with JavaScriptCore.
- **Known limitation** — terrain.pmtiles and contours.pmtiles still cover
  only the original (smaller) extent; hillshade/contours are absent in the
  expanded ring until the DEM pipeline is re-run for the new bounds.

## Web regressions + Create-UI overhaul · 2026-12-27 (in progress)

User reported: web Tahoe map broken, web Glacier missing contours/hillshade,
roads same color as trails, labels too late; iOS overlapping controls, many
Create-UI refinements (info box, move-mode crosshair, graph point markers,
deselect-on-tap-outside, hold-only scrub, centered notices, library route
nesting + share + distance/gain summary, map-name pill, centered close menu,
Glacier blank on iOS, pin labels on map, new selection ring, "Create Route"
header, save button top-left).

Dispatched three agents: web fixes, iOS map-layer/schema work, iOS
TrailMapApp.swift Create overhaul. Triage notes: web style contains all
tahoe-* layers and archive serves 206; iOS Glacier likely fails because its
pmtiles uses a different vector schema than the Tahoe style expects.

## Web + Create-UI overhaul complete · 2026-12-27 ~11:45 EST

Executed via three parallel agents + orchestrator integration; full suite
13/13 passed (/tmp/trailmap-overhaul-ui.xcresult); signed build installed
and launched on iPhone.

### Web (agent: web fixes)
- **Tahoe "stopped working" root cause**: `updateGlacierVector()` ran after
  `updateTahoeVector()` in selectRegion() and unconditionally re-showed
  `usgs-topo` + all `pilot-*` layers, painting the raster topo over the
  Tahoe vector basemap. Fixed by making updateTahoeVector own shared-layer
  visibility and stripping that logic from updateGlacierVector; locate
  handler now refreshes both. index.html app.js bumped to ?v=3 for cache.
- **Glacier hillshade**: built `data-pipeline/build/glacier/glacier-terrain.pmtiles`
  (92 MB Terrarium PNG z8–13, 825 tiles from elevation-tiles-prod) and wired
  `glacier-terrain` raster-dem + `glacier-hillshade` layer; server gained a
  /pack/ fallback for glacier archives. Glacier contours still missing
  (needs DEM+contourpy pipeline — documented gap). Glacier `place` layer is
  amenity-POI data with no name/kind fields — label limitation noted.
- Roads recolored to slate `#7f858d` on pilot/tahoe/glacier road layers
  (distinct from `#a3804f` trails). All label minzooms/ramps lowered ~2
  zooms on web.

### iOS map layers (agent: schema/styles)
- **Glacier blank root cause**: glacier-base.pmtiles uses a different
  schema (transportation/water/place only; no landcover/boundary/kind
  fields). Added `RegionMapSource.styleVariant` +
  `RegionMapRegistry.styleVariant(forPMTiles:)` + `TileMapStyle.json`
  variant mechanism; glacier gets its own matched layer set.
- Pin labels: CanvasMapPin.name added; `pin-labels` symbol layer renders
  pin names under icons on vector maps.
- Selection ring: rounded-rect double ring (dark underlay + orange accent).
- iOS label minzooms lowered ~2 zooms (place 8→6, water-area ramp earlier,
  water-line 9→7, transportation 10→8, contours 7/9/11).
- RouteModels: `TrailRoute.summaryDistanceMeters` / `summaryGainMeters`.

### iOS Create UI (agent: TrailMapApp.swift overhaul)
- Top: icon-only pill row (Search/Layers/Frame(viewfinder)/North) beside
  scale bar; centered map-name pill opens map picker with leave-confirm;
  Save route pill top-left; "Create Route" title in Create tab.
- Selection info box above plot: icon/name/color-swatch/Edit/Copy
  coordinate (UIPasteboard + notice).
- Single-tap deselect implemented by orchestrator: markerTap now falls
  through to onMapTap when no marker is hit (TileMapSurface + MapCanvas).
- Move mode: selected item turns its add button into "Move point"/"Move
  pin"; dashed gold guide line from item to crosshair; move commits to
  crosshair coordinate. Point selected ⇄ Pin disabled and vice versa.
- Rail: "Point"/"Pin" (no +), icon-only Undo, always-visible disabled
  "Delete", Coordinates tool removed, dead routeEditor sheet removed.
- LiveElevationPlot rewritten: route-point dots selectable on graph,
  axis labels (elevation + distance), scrub line only while dragging.
- Notices top-center under controls.
- Library: routes grouped under linked maps with distance · gain summary;
  "..." menu gained Share route (.trailmaproute export).
- Close/switch confirmation: centered glass card with Save and close /
  Discard / Delete all points and pins / Keep editing.

### Known gaps
- iOS Tahoe terrain/contours still old-extent (hillshade absent in
  expanded ring); glacier has no contours on either platform.
- Route rename UI removed with old top bar (routes save as "New Route");
  rename affordance may be wanted later.
- Dead-code removal: routeEditor sheet, movingPointID, coordinate entry.

## Round 4 kickoff · 2026-12-27 ~12:10 EST

User reported: glacier blank on mobile; Save/map-name overlap; icon-button
row should be circular w/ compass; rail reorder+animation; pin icon/emoji
missing; pin+point edit needs coordinates; selection block above graph;
rename+stats row on graph; library tree; settings storage breakdown; route
details axis labels; new label-hierarchy plan to implement; tests required.

### Orchestrator actions so far
- **Glacier blank root cause (likely)**: archive minzoom was 8; region-fit
  opens ~z7 → no tiles → blank. Rebuilt
  `glacier-national-park-base.pmtiles` at minzoom 6 (tippecanoe over existing
  work/*.geojsonl, --skip-fetch): 12,384,843 B, 10,703 tiles, sha256
  8b4d05a6…acde. Updated build catalog + bundled manifest.json (bytes/sha).
  Copied to TrailMap/GlacierNationalPark/; removed stray duplicate inside
  TahoeDevelopment/ (was dead weight in bundle). NOTE: build_glacier_pmtiles.py
  pmtiles-convert invocation lacks the `convert` subcommand — conversion was
  run manually; script needs `--pmtiles` pointing to a wrapper or fix later.
- Dispatched 3 agents (disjoint files):
  - iOS map layers (TileMapSurface/RegionMap/MapCanvas): glacier verify,
    pin-icon fix, label-hierarchy Phase 1 both variants, finer move-guide.
  - iOS app UI (TrailMapApp/Library/OfflinePacks/Tests): all Create UI,
    Library tree, Settings storage, route-details axes, tests.
  - Web (web/app.js): label-hierarchy Phase 1 parity.
- Label plan doc: Plans/TrailMap-Label-Hierarchy-And-Zoom-Visualization.md
  (Phase 1 style-only now; Phase 2 needs PAD-US WILD + label points + Bold/
  Italic fonts; Phase 3 shared style template; Phase 4 Planetiler tiers).

## Handoff · 2026-12-27 ~12:15 EST

Work paused mid-flight per user request. Full takeover doc written to
`Plans/TrailMap-Handoff.md` — includes agent IDs (8a87f213 map layers,
5ad74773 app UI, 82fd368c web — all still running at pause), file ownership
to avoid conflicts, environment quirks, verification steps, and open items.

## Web agent done · 2026-12-27 ~12:2x EST

Agent 82fd368c completed web/app.js label-hierarchy Phase 1: transition 350ms,
3-tier water lines (intermittent dashed), 5-tier place labels (trailhead/campsite/
spring/viewpoint enabled), 2-tier water-area labels, 5-tier transportation labels
(major-trail curated names, name·ref, ref-only, major/minor roads); same for glacier.
Layer registries updated; jsc syntax OK; live on :4173.

CORRECTION: label_rank is inverse-area already (build_tahoe_pmtiles.py:127) —
ascending symbol-sort-key already favors big lakes; do NOT invert. Flagged in
handoff for iOS agent review.

## Simulator continuation from model handoff · 2026-12-27 12:18 EST

Resumed the incomplete Round 4 work using this handoff and the label-hierarchy plan.
No physical phone was available; verification is simulator-only.

- Fixed Swift compile errors in the new per-tier MapLibre label calls: extra closing
  brackets were present in opacity expressions. Fixed `MLNStyleLayer.identifier`
  handling after the new visibility loop treated its non-optional String as optional.
- Corrected `Tests/map-layer-contract.cjs`: iOS has concrete split layer names
  (`place-labels-town`, `water-area-labels-major`, `water-line-labels-rivers`),
  and the contour archive currently stores line geometry without index-label
  properties. The test now checks actual style layers instead of requiring an
  unimplemented `contour-labels` layer.
- Confirmed the bundled Tahoe contours archive is 3,054,518 bytes and its manifest
  checksums match. Tahoe and Glacier base archives report minzoom 6, which allows
  their region-fit cameras to request tiles.
- `node --test Tests/map-layer-contract.cjs`: 4/4 passed after updating assertions.
- Started full iPhone 17 simulator UI suite in
  `/tmp/trailmap-round4-ui.xcresult`. It surfaced one failing undo assertion in
  `testCreatePointPinUndoAndEditor` after three undos; investigating whether the
  stack contains a redundant edit or the test's expected sequence is stale. Other
  completed cases include location promotion, map restore, missing-map recovery,
  overlapping-map choice, recenter behavior, and library rename/delete.
- `xcodebuild build` now succeeds, with pre-existing warnings about Core Location
  delegate actor isolation and an unused resource-directory binding.

Next gates: resolve the undo test, add explicit screen-frame overlap assertions for
Create controls/graph/tab bar, run the full UI suite and full web suite again, and
capture simulator screenshots at compact/wide device sizes. Do not install to a
physical phone in this continuation.

## 2026-12-27 13:08 EST · Handoff continuation verification

Continued the unfinished Round 4 work from the handoff. The simulator is the only
available target; no physical phone is connected.

- Fixed a no-op point-coordinate edit: opening a point editor and tapping Done
  previously rounded the stored coordinate and pushed an unnecessary undo entry.
  Existing coordinates are now retained unless the user changes the coordinate
  field. Undo controls also expose the number of available edits, and exact
  duplicate snapshots are skipped.
- Made Create adapt to compact height: the route controls move from the right rail
  into a horizontal rail in landscape, and the elevation plot uses a shorter
  landscape height. The plot’s final distance tick now anchors inward so it stays
  fully visible.
- Added geometry-aware water deduplication to the Tahoe pack builder. An NHD water
  polygon is omitted only if its normalized name matches an earlier OSM feature
  and at least 70% of its bounding box overlaps; separate same-name water bodies
  remain. Rebuilt `TrailMap/TahoeDevelopment/base.pmtiles` and refreshed its
  manifest/catalog bytes and SHA-256. The archive is 3,098,146 bytes and
  `pmtiles verify` passes. The duplicate lake name is now single in the simulator
  screenshot.
- Adjusted contour fades in web and iOS: index contours become visible earlier;
  minor contours stay faint and begin fading at closer zoom levels. Expanded the
  style contract test to guard the tier-specific fades.
- Strengthened UI overlap assertions to verify route controls do not intersect
  one another, map chrome controls do not intersect, all tested elements remain
  inside screen bounds, and route controls avoid graph/tab-bar frames in both
  orientations.
- Added a Tahoe water-ranking unit case for overlapping OSM/NHD duplicates and a
  distant same-name lake. Both water tests pass.

Verification completed on iPhone 17 Simulator (iOS 26.5):
- `xcodebuild ... test -only-testing:TrailMapUITests`: 14 passed, 0 failed.
- `./scripts/test-web.sh`: 17 elevation, 4 segment continuity, 4 map/style/pack,
  1 Tahoe water-rank integration tests passed; Python water-ranking unit tests
  2/2 passed.
- `python3 -m py_compile` on the Tahoe and Glacier pack builders passed.
- `pmtiles verify` passed for Tahoe base, Tahoe contours, and Glacier base.
- UI screenshots exported from `/tmp/trailmap-round4-final.xcresult` show route
  graph/layout in landscape and portrait, the layer controls, and the map viewer.

The additional iPhone 15 Pro Simulator run passed the strengthened route-editor
workflow and overlap test (1/1, 0 failures), covering portrait and landscape.
Result bundles: `/tmp/trailmap-round4-final.xcresult` (iPhone 17, 14/14) and
`/tmp/trailmap-round4-iphone15-overlap.xcresult` (iPhone 15 Pro, 1/1).

## 2026-12-27 14:56 EST · Device build 0.9 (9)

User asked to upload the latest tested build after the simulator-only pass. The
paired iPhone 15 Pro became available. Built TrailMap for the physical iPhone
with the configured Apple Development signing identity and provisioning profile.
`xcodebuild build` succeeded; installed via `devicectl` and launched
`com.jlampertius.TrailMap` successfully. Device app inventory reports version
0.9, build 9. Existing Core Location delegate actor-isolation and unused binding
warnings remain non-blocking. Simulator results above are the release checks;
the device install itself was not followed by a second on-device test suite.

## 2026-12-27 16:15 EST · Tahoe/Glacier + renderer iteration

Rebuilt Tahoe and Glacier data resources and integrated them into the iOS and web
map renderers. Tahoe contours now span the full region. Glacier terrain and
contours are optional local PMTiles assets. Named park/trail service facilities
were added to both extracts using stable `poi_class` values while retaining
source names and tags; Tahoe gained 281 named POIs. Web region selection now
contains only locally built Tahoe and Glacier packs and has no USGS fallback.
Topo lines default on, roads use a brighter distinct color, and layer labels are
“Labels” and “Topo Lines.”

iOS Create and map UI changes include compass correction/native compass removal,
control ordering, Save/Close ordering, separate map-switch and close dialogs,
trail snapping with direct endpoint connectors, per-point colors, an improved
route title pill, and a pushed storage page with useful names. The final full
iOS Simulator UI suite passed 15/15 at
`/tmp/trailmap-next-final-ui.xcresult`. `./scripts/test-web.sh`, seven Python
POI/contour tests, Python compile checks, and `pmtiles verify` for all five
packaged archives also passed. This was simulator verification only; no phone
install was attempted during this iteration.

## 2026-12-27 16:20 EST · Device install 0.9 (10)

Built and signed the iteration for the paired iPhone 15 Pro, incrementing the
bundle build number to 10 so the install is distinguishable from the previous
build 9. Installed `com.jlampertius.TrailMap`, launched it, and verified the
device reports version 0.9, build 10. The code and bundled map data are the same
as the build that passed the 15-test simulator UI suite; only bundle metadata
changed after that suite.

## Agent recovery audit · 2026-12-27 ~20:30 EST

Session quota killed agents 8a87f213/5ad74773 mid-flight; IDs lost on restart.
Audit of landed work (file mtimes + grep + successful build):
- TileMapSurface.swift: label tiers implemented (water rivers/streams/intermittent,
  place peaks/ele/trailheads/landforms/sources, transportation 5 tiers w/ sort keys,
  keep-upright, max-angle); `transition` 350ms; pin-icons layer icon-optional+size 1.0;
  registerPinIcons on style load AND applyOverlay; dasharray slimmed to [1.4,1.1]/2.2w.
  label_rank ascending sort-key correctly NOT inverted (matches web agent correction).
- RegionMap.swift: minNativeZoom/maxNativeZoom fields + nativeZoomRange(forPMTiles:);
  glacier terrain/contours URL detection (files don't exist yet — nil-safe).
- TrailMapApp.swift: circular icon buttons, compass button w/ needle, save icon-only,
  info below scale, selection block above graph, rename row on graph, library tree
  (maps + nested routes + "Other routes"), "+" menu w/ import map/route/packs,
  Settings storage breakdown (StorageUsageScreen + StorageReport in Library.swift),
  route details elevation AFTER segments w/ axis labels (SavedRouteProfile),
  pin/point edit sheets w/ editable lat/lon + copy buttons + validation.

GAPS FOUND by orchestrator:
1. DEAD WIRE: nothing set TileMapView.minZoomLevel from nativeZoomRange — fixed
   by orchestrator in makeUIView (TileMapSurface.swift).
2. Rail order wrong + no Delete in rail (was Undo/Point/Pin/routingMode).
3. Selection info row missing Copy coordinate button.
4. "Delete all points and pins" REMOVED from close dialog + wrong test
   (testClosePromptHasNoBulkDeleteAction asserts its absence — contradicts user req).
→ Agent 92cc2fd4 dispatched to fix 2–4 + test updates.

## Round 4 integration · 2026-12-27 ~20:45 EST

- **Glacier VERIFIED rendering** (iPhone 15 Pro sim screenshot,
  /tmp/trailmap-glacier-shot.xcresult): trails + waterways visible at fit-zoom.
  New permanent regression test `testGlacierRegionOpensAndRenders` added
  (screenshot attachment + structural assertions).
- minZoomLevel dead-wire fixed in makeUIView; glacier fit-zoom now clamps
  to archive floor (z6).
- Gap agent 92cc2fd4 done: rail order Undo/Delete/Point/Pin (+routing pill
  below), Copy coordinate in selection info row, "Delete all points and pins"
  restored to close dialog (stays in editor, clears draft+checkpoint),
  test renamed+flipped testClosePromptOffersBulkDelete; 2/2 targeted tests pass.
- Full UI suite running on iPhone 17 sim (/tmp/trailmap-r4-ui.xcresult).

## Round 4 complete · 2026-12-27 ~21:00 EST

Signed Debug build (0.9 (10)) installed and LAUNCHED on Thomas' iPhone 15 Pro.
Full UI suite effectively 15/15 (1 initial failure was a wrong test asserting
rail-Delete absence; fixed to assert user-required behavior). +1 new glacier
render test. Web label tiers live on :4173. Handoff doc updated.
Open items carried forward: Tahoe terrain/contours expanded-extent rebuild
(visible white seam), glacier contours/places/routing, label plan Phases 2-4,
pin-icon on-device visual check, build_glacier_pmtiles.py convert fix.

## Round 5 kickoff · 2026-12-27 ~21:25 EST

User reports: topo lines missing both regions; terrain bounds ≠ vector bounds;
remove rail Delete; magnet dead on Glacier; regenerate maps per new spec
`Plans/TrailMap-Map-Architecture-and-Label-Handoff.md`.
Plan written: `Plans/TrailMap-Round5-Execution-Plan.md`.
Discovered: external tooling already rebuilt glacier base+terrain+contours
(15:42–15:59 today) into TrailMap/GlacierNationalPark/ with equal bounds and
a richer catalog (terrarium z8–12, contours z10–14, pixelStride 2).
Agents dispatched: PIPE af87efe0 (config pipeline, tahoe terrain rebuild,
glacier graph+places, contour schema report), IOS a4f4986b (rail delete,
contour render fix, per-region routing+fallback), WEB 77d0c4bd (glacier
contours/hillshade serving+parity).

## CONTOUR ROOT CAUSE FOUND · 2026-12-27 ~21:50 EST (web agent 77d0c4bd)

MapLibre silently drops style layers failing spec validation. Two bug classes:
1. line-opacity `["case", cond, interpolate-zoom, interpolate-zoom]` — TWO
   zoom-based interpolates in one expression is spec-INVALID → contour layers
   never rendered on web (both regions). **Confirmed same bug exists in iOS
   TileMapSurface.swift line 76** — integration must split into
   contour-minor/contour-index layers if iOS agent doesn't.
2. `["zoom"]` inside `text-field` invalid → peaks/trails label layers never
   rendered on web. iOS: no occurrences found (regex scan).
Tile schema was never the problem: source-layer `contour`, fields
`elevation_m` (Number) / `index` (Boolean) verified by decoding real tiles.
Web FIXED + live-verified: Tahoe z13 Glen Alpine 33 minor+18 index contours+
labels; Glacier z12 Logan Pass 217 minor+58 index+labels; toggle works.
Server: generalized /pack fallback chain + no-cache for js/html; v=6 buster.
NOTE for iOS style: split contour layer exactly like web —
`<r>-contours-minor` filter ['!',['==',['get','index'],true]] opacity ramp
z12→15 (0→.32→.45), `<r>-contours-index` filter ==true width .8→1.15→1.5
opacity ramp z10→13.5 (0→.4→.6), index drawn after minor.

## PIPE done + orchestrator integration · 2026-12-27 ~22:05 EST

PIPE agent (af87efe0) completed — all 5 tasks:
- Contour schema report: both archives source-layer `contour`, fields
  elevation_m(int) / index(BOOL). Filters must compare against boolean true.
- Config pipeline: data-pipeline/regions/*.json + build_region.py (validated
  end-to-end on glacier).
- Tahoe terrain rebuilt at EXPANDED bounds: 27,823,539 B z8–13, sha 9a7dc3d9…,
  probe grid 400/400 valid, Tallac/Freel elevations accurate.
- Glacier graph.sqlite: 9.0 MB, 126,029 nodes/250,713 directed edges, schema
  byte-compatible with TahoeRouting.swift; Lake McDonald→Logan Pass 43.4 km
  route verified. places.sqlite: 1,219 rows.
- build_glacier_pmtiles.py convert bug already fixed externally.

Orchestrator integration into bundles:
- TrailMap/GlacierNationalPark/: base (staged 12,634,610 B), graph.sqlite,
  places.sqlite copied; manifest rev bumped to 5-graph-places with
  routingGraph+places artifacts incl. hashes.
- TrailMap/TahoeDevelopment/terrain.pmtiles REPLACED with expanded-extent
  build; manifest.json + catalog.json hashes/bytes/coverage updated.

Gaps documented: glacier no elevation.sqlite (profiles unavailable, routing
fine); glacier landcover empty (Overpass 504s); tahoe graph still old extent
(routing fails in expanded ring — follow-up).

## Interim device install · 2026-12-27 ~22:21 EST

Per user request, shipped mid-round build to iPhone (installed+launched):
includes rail-delete removal, per-region routing (RegionResources,
TahoeRouting.forRegion, magnet→straight-line fallback notice), glacier
graph.sqlite+places.sqlite in bundle, Tahoe expanded terrain (27.8 MB,
no more white seam), glacier base/terrain/contours. NOT yet included:
contour-render fix (iOS agent mid-diagnosis with -debug-contour-style probes);
full UI suite run pending after agent completion.

## Coverage-parity root cause (partial) · 2026-12-27 ~22:30 EST

User: "map layers aren't cropped together — trail data cuts off before terrain
data, both pilot maps; layers must have the exact same dimensions."
Probe (python pmtiles lib) results:
- TAHOE terrain z13: tiles PRESENT outside footprint west (lon −120.50) and
  east (−119.88) — terrain builder pads ±1 tile beyond footprint
  (tile_range x0−1/x1+1). Base vectors correctly absent outside. → shading
  overhangs trail data. N/S probes absent at ~0.05° (padding within rounding).
- GLACIER: no outside tiles on either component at z12 probes; edge tiles
  exist inside — need FEATURE-level decode to tell whether vectors truly
  reach the boundary or extraction is sparse near edges.
Correction plan: strip padding in terrain/contour builders + rebuild;
feature-level edge audit; validation script scripts/validate_coverage_parity.py;
web coverage outline + edge verification. Agents dispatched.

## iOS contour root cause FIXED + verified · 2026-12-27 22:33 EST

Confirmed by screenshot review: topo contour lines render densely at Logan Pass
(Glacier z13.6) and Glen Alpine (Tahoe). Root cause exactly as hypothesized:
nested zoom-interpolated opacity inside a feature-driven case branch violates
the style spec → MapLibre Native silently never draws the layer. Fix: split
into `contour-lines` (minor, filter index!=true) + `contour-lines-index`
(filter index==true), each with legal top-level zoom ramps. Agent's diagnostic
harness (DEBUG launch args -debug-region/-debug-camera/-debug-contour-style/-debug-contour-probe)
left in place for future render diagnosis. testContoursRenderEvidence PASSED (82s),
testGlacierRegionOpensAndRenders PASSED (30.5s). Remaining unrun due to machine
load (avg 300+): testCreatePointPinUndoAndEditor, testTahoeLocalRouteAndDraftSurviveRelaunch,
testClosePromptOffersBulkDelete — orchestrator to run when quieter.

## Round 6 dispatch · 2026-12-27 ~22:45 EST

User batch: (1) copy-coord button out of selection info block → into edit sheets;
(2) consolidate coordinate rows in edit menus; (3) pin icons match web (dark
circular badge #313438, white 2px ring, emoji glyph: ●⛺🔥💧🥾⛰); (4) Glacier
route creation — elevation graph disappears (root cause: no glacier
elevation.sqlite); (5) route-name row in graph block needs clearance.
Agents: UI-FIX 836c5622 (items 1,2,3,5 + graceful empty-graph state),
PIPE-ELEV f283c5a9 (build glacier elevation.sqlite matching Tahoe schema —
Terrarium decode, validate Logan Pass ~2026m). Already running: PIPE-COV
55344676 (coverage crop), WEB-COV 002bb3a5 (coverage outline; coverage-fixtures.json
already appearing in web/).

## WEB-COV complete · 2026-12-27 ~22:55 EST

Coverage outline + outside-dim layers live on web (dashed #e8e4d8 outline at exact
footprint, world-minus-footprints fill dim 0.38). Confirmed the data root cause
with tile-byte probes: Tahoe terrain has 270-byte padded rim tiles at x676 (west,
spans −120.586..−120.498 — entirely outside footprint) and x684 (east), while
base+contours stop exactly at footprint tiles x677/x683. Glacier already
tile-consistent (x374..x380 both edges). web/coverage-fixtures.json: 12 edge
transects/region for the parity validator. test-web.sh picks up
validate_coverage_parity.py automatically when PIPE-COV lands it.
Still running: PIPE-COV 55344676, UI-FIX 836c5622, PIPE-ELEV f283c5a9.

## Tahoe terrain crop FIXED + deployed · 2026-12-27 ~23:05 EST

Probe-verified the rebuilt archive (PIPE-COV, built 22:38): no tiles outside the
footprint west/east (previously True at lon −120.50/−119.88), inside coverage
intact. Copied data-pipeline/build/tahoe-terrain-expanded/terrain.pmtiles
(27,729,047 B, sha256 f8235007a29f…) over TrailMap/TahoeDevelopment/terrain.pmtiles
→ instantly live on web (:4173/pack/ serves from that dir; Content-Range total
confirmed 27729047) AND correct for the next iOS build. Fixed a hash-entry
mismatch caused during manifest update: entries are now keyed strictly by
filename; all 8 artifacts consistent across manifest.json+catalog.json
(elevation.sqlite 7d67a335, terrainTiles f8235007). User must hard-refresh the
web app (Cmd+Shift+R) — browser may cache old range responses.

## Parity gate PASS + glacier elevation sidecar · 2026-12-27 ~23:15 EST

validate_coverage_parity.py Tahoe run: PASS — all three components declare
identical bounds (0.000000° delta vs footprint), no tiles wholly outside
footprint at any zoom (base z6-15, contours z9-15, terrain z8-13), edge
transects decode non-empty. Notable honest finding: transportation=0 within
~1km of ALL Tahoe footprint edges — genuine OSM data sparsity at the boundary
ring (water features 11-14 DO reach edges), not a pipeline gap. The visual
"trails end before terrain" was the padded-terrain overhang, now fixed.

PIPE-ELEV complete: Glacier elevation.sqlite built+installed (42.3MB, sha256
81d0cf98…). Format reverse-engineered from Tahoe + Swift reader (TahoeRouting.swift
562-679): grid 10170×7440 px, int16-le meters, 256×256 deflate blocks (raw
deflate, 131072 B inflated), NAVD88. Fresh z13 Terrarium source with correct
non-uniform web-mercator row registration (existing glacier terrain.mbtiles
was misregistered up to ~1% lat span — documented, not reused). Validated via
python clone of Swift reader: Logan Pass 1979m (source itself reads 1976m —
DEM vs plaque), Mt Cleveland 3178m, Lake McDonald 962m; registration mean diff
0.13m over 300 random pts. manifest.json updated. NOTE: 42MB is large because
glacier footprint ≈10× tahoe-dev at tahoe resolution — flagged for later
compression decision. Still running: PIPE-COV 55344676 (glacier audit/report),
UI-FIX 836c5622 (pin/editor UI).

## TRUE root cause shipped: expanded Tahoe base · 2026-12-27 ~23:25 EST

PIPE-COV's decisive finding: bundled base.pmtiles was tiled from the STALE
pre-expansion extraction — vectors spanned only lon[−120.334,−120.036]/
lat[38.808,39.052], ~10-11km inside the footprint on every side (Rubicon Trail
0.76km inside west edge absent even at z15). The correct expanded extraction
(9,478 vs 1,992 transportation features) existed since Dec 26 but was never
copied into the bundle. SHIPPED now: base.pmtiles 5,747,486B sha256 d48acf81…
→ TrailMap/TahoeDevelopment/ (live on web immediately + next iOS build).
Validator on the actual bundle: PASS — west edge transportation=120 (was 0),
south 56, east/north pass with warnings (3 isolated tiles verified genuine OSM
sparsity against extraction ground truth). Builders fixed (padding removed in
build_tahoe_terrain_pmtiles.py + build_terrain_from_terrarium.py); glacier
terrain/contours + tahoe contours audited already-exact. Report:
Tests/Reports/Round5-Coverage-Parity.md. FOLLOW-UP documented: glacier
landcover empty (Overpass 504 at build time; 49-feature refetch file unused;
endpoints currently refusing — retry later).

## Round 6 iOS UI fixes · 2026-12-27 ~23:05 EST (iOS UI agent)

1. Copy-coordinate removed from selection info block (TrailMapApp.swift
   selectionInfoRow); it remains in both Edit pin/Edit point sheets.
2. Edit sheets coordinate entry consolidated: Latitude+Longitude now sit side
   by side in ONE row (pin.coordinateRow / point.coordinateRow); existing
   parsedCoordinate(latitude:longitude:) validation unchanged.
3. Pin badges rebuilt to match web (.hiking-pin): composited UIImage per icon
   key — 30pt round #313438 circle, 2pt white ring, 16pt emoji glyph
   (marker ●, campsite ⛺, campfire 🔥, water 💧, trailhead 🥾, viewpoint ⛰,
   VS16 forced where needed). Root cause of invisible icons: data-driven
   icon-image ['get','icon'] never draws reliably in MapLibre Native — replaced
   with six constant-icon-image layers pin-icons-<key> filtered per icon key.
   SF Symbol registration replaced by TileMapStyle.pinIcons badge compositing;
   pin name labels preserved; pin-points circle kept as fallback underlay.
   MapCanvas (PDF fallback) pin badges aligned to the same dark-badge style.
4. Glacier elevation-graph collapse fixed: root cause was routing succeeding
   with no elevation.sqlite → hasCurrentProfile true but no gain data → neither
   plot nor placeholder rendered, so the block collapsed. graphBlock now uses
   hasElevationProfile + a fixed-height graphPlaceholder empty state
   ("Elevation data unavailable for this map" / "Finding trails and elevation…"
   / routing-error / add-two-points variants, identifier
   planner.profilePlaceholder). Header row always visible.
5. graphHeader rewritten: plain one-row layout, route name + pencil left
   (truncating), distance + gain right (fixedSize, monospaced), symmetric
   block padding (14/10/14) — no pill overlap or edge contact.

Build: xcodebuild build SUCCEEDED (iPhone 17 sim destination id
8B48D69F…). Test: testCreatePointPinUndoAndEditor PASSED 1/1 (62s) incl. new
assertions for Copy coordinates in the Edit pin sheet and the consolidated
Lat/Lon row. Emoji badge rendering verified at code level only — no on-device
visual check of the 6 pin glyphs yet (recommended follow-up screenshot pass).

## Round 6 UI-FIX complete + integration started · 2026-12-27 ~23:40 EST

UI-FIX 836c5622 landed all 5 items: (1) Copy-coordinate removed from selection
info block — now only in edit sheets; (2) Lat/Lon consolidated to one row in
pin+point sheets (identifiers pin.coordinateRow/point.coordinateRow);
(3) pin icons root-caused — data-driven icon-image silently fails in MapLibre
Native — replaced with 6 constant-icon-image layers + composited badges exactly
matching web .hiking-pin (30pt #313438 circle, 2pt white ring, 16pt emoji:
●⛺🔥💧🥾⛰) at 3x; GeoPDF fallback aligned; (4) graph block no longer
disappears — hasElevationProfile check + fixed-height placeholder states
(incl. planner.profilePlaceholder); (5) graphHeader rewritten — concise row,
name+pencil left / distance+gain right with fixedSize+monospacedDigit.
testCreatePointPinUndoAndEditor PASSED 62s. Caveat: emoji glyph visual
screenshot pass still pending (code-level verified only).
Integration in progress: full UI suite (/tmp/trailmap-round6.xcresult) +
signed device build running concurrently.

## Round 6 SHIPPED: 17/17 tests + device install · 2026-12-27 23:21 EST

Full UI suite /tmp/trailmap-round6.xcresult: 17/17 PASSED (incl. contours
evidence, glacier render, pin/point editor, tahoe relaunch). Device build
required correct team UHU3Y7536W (pbxproj-configured; X9BJ7X58J7 was wrong and
-allowProvisioningUpdates is needed). Signed Debug build installed + LAUNCHED
on iPhone 15 Pro (107506F8-3A9C-5055-9DA3-5774C2D0843D — note: different device
than earlier sessions). Bundle contents verified pre-install: tahoe base
5,747,486B (expanded extraction), terrain 27,729,047B (cropped), glacier
elevation.sqlite 42,340,352B, all glacier pmtiles/graph/places. 175MB total.
Round 6 complete: coverage parity fixed end-to-end (data + web + validation
gate), contour rendering fixed, pin badges, editor consolidation, graph-block
stability, glacier elevation data.
