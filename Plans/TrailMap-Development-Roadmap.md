# TrailMap development roadmap

**Current phase · R3, native Create integration and qualification.** SWE-2 implemented the Tahoe PMTiles renderer, local route and terrain services, v2 route bundles, and the Create layout with a right rail and an interactive elevation chart. The core Tahoe Create journey passes on the simulator. R2 remains open as a release gate for pack integrity and physical offline verification. The expanded Tahoe basemap is a separate candidate and can proceed independently of Create qualification on the original Tahoe extent.

## Verified handoff

| Area | What the workspace supports | Evidence and limits |
| --- | --- | --- |
| Compact Tahoe pack | MapLibre Native 7.1.0 renders bundled vector PMTiles and Terrarium hillshade. The existing GeoPDF canvas serves imported PDFs and the development fallback. Native routing uses indexed SQLite, local place lookup uses SQLite, and elevation profiles use compressed 3DEP blocks. | The bundled revision is `dev-da909ff1-b1f02cc5-a57df3ec`, covering west −120.32, south 38.82, east −120.05, north 39.04. The entire resource directory is 20,817,276 bytes. Six of seven listed artifacts match the manifest. `coverage.json` is 239 bytes and its manifest/catalog entry still records 201 bytes and the old checksum. |
| Native Create and saved routes | Full map, compact metric/Save bar, sheet for segment/point/pin management, and a right rail for coordinates, pins, undo, and tools. A cumulative colored chart with drag scrubbing, one cursor, and a linked MapLibre marker is in the current source. Routes save as v2 editable bundles, reopen from Library and support native sharing and import. | The prior post-refactor suite passed 11/11. The later `trailmap-ui-rail6.xcresult` passed the single Tahoe create/draft/save/reopen test. That test exercises profile appearance and persistence. It does not exercise scrubbing every segment, accessibility layouts or native-to-web round trips. SWE-2 recorded a signed install after the earlier refactor. A launch of the latest right-rail build and a physical airplane-mode run are unverified. |
| Expanded Tahoe candidate | A completed 5,747,486-byte `base.pmtiles` exists under `data-pipeline/build/tahoe-pmtiles-expanded/` for west −120.455, south 38.71, east −119.915, north 39.15. | The app bundle still uses the original extent and basemap. The expanded file is display data. Relief, routing, numerical elevation, place search and coverage metadata have yet to qualify for the expanded extent. |
| Web | Tahoe basemap and hillshade use local PMTiles through the browser protocol. The loopback endpoint reads the same compressed elevation SQLite blocks as iOS. | Tahoe routing still uses live Overpass. The web prototype removed the layers panel while changing basemaps. An accessible Layers control for boundaries remains required. The shared v2 editor round trip, full browser workflow, and static-host runtime remain open. |

## Active phase sequence

| Phase | Status | Deliverable and exit gate |
| --- | --- | --- |
| R0 · Baseline and design | Recorded | Preserve the compact pack size report, SWE-2 log, earlier full simulator result, and focused right-rail result as distinct baselines. |
| R1 · Web planner reliability | Core working, end-to-end gate open | Keep local Tahoe tiles and terrain. Verify multi-segment create → sample → save → reopen in the browser, including an unavailable middle segment. Restore layer visibility controls in a compact menu. Add shared v2 interchange and adopt the versioned local graph as the Tahoe routing provider before claiming offline routing parity. |
| R2 · Offline Tahoe pack | Renderer spike passed, release gate open | Generate coverage, manifest and catalog from the final artifact bytes. Validate checksums, bounds, required roles, per-capability coverage and rendering before bundling. Qualify the original pack first with a clean physical cold open in airplane mode and Wi-Fi off. Keep the expanded basemap in a separate candidate revision until matching capability coverage and probe tests pass. |
| **R3 · Native Create and save** | **Current. Core implementation and focused simulator flow pass.** | Finish right-rail and chart qualification on the original Tahoe pack. Resolve scrub gap/boundary behavior, adaptive layout and gesture handling. Run the full simulator suite against one pinned candidate, then qualify the normal Create → Save → relaunch → Edit flow offline on the phone. |
| R4 · Saved route navigation, transfer and storage | Native bundle ready, integration open | Show selected saved route lines and pins in Navigate. Add foreground GPS follow, deterministic covering-map selection, layer/route controls, route grouping and missing-map warnings. Implement one shared pack repository with staged validation, atomic revision activation and rollback. Test Files and web → iPhone → web transfer, interrupted updates and route retention after pack removal. |
| R5 · Field qualification and regional scale | Planned | Measure physical launch, routing/profile latency, memory, GPS and accessibility on Tahoe. Use one reproducible state build and slice regional artifacts for Yosemite and East Bay. Qualify each region with its own coverage, size, offline routing and terrain checks. |
| R6 · Catalog and distribution | Architecture defined, hosting pending | Publish immutable artifacts through the proposed GitHub Releases flow and a small catalog through Pages after local installer qualification. Verify Range/CORS, exact download sizes, URLs, interruption/retry and real downloads of Tahoe plus a second region. Keep the catalog interface independent of the host. |

R2 pack integrity and the compact architecture's installer work serve different gates. Fix the bundled pack metadata now. Implement shared install/update/remove operations in R4 before using the same repository for remote downloads in R6. The existing one-off Tahoe Python tiler stays a pilot tool. Use a pinned PMTiles extract for rapid evaluation and a state build with Planetiler for the custom production profile. Reuse regional slices rather than rescanning a statewide PBF for every park. Evaluate routing format replacements against the working indexed SQLite reader and measured routes before changing the phone contract.

## Next implementation packet · finish Create on the original Tahoe extent

1. **Freeze one reproducible candidate.** Keep the current original extent for Create QA. Generate the coverage manifest and catalog from the same pack revision and verify every entry against the bytes. Produce a pack summary with map, relief, graph, DEM and place coverage, size, and checksum. Preserve the expanded candidate outside the signed bundle. Confirm the bundled tile renderer, style and glyph/sprite resources work without remote URLs. Log source revisions and app build identity independently.
2. **Lock the Create interaction.** Keep the map visible during ordinary route building. The rail handles quick actions. One inspector sheet owns Segments, Points and Pins. Show the active segment and mode in the compact strip, with real-time distance, gain/loss and one Save button. Make Add Coordinates, Undo, Move, Place Pin, and Cancel reachable. Keep map panning and pinching separate from point placement. Verify a 44 pt target, readable Dynamic Type and VoiceOver labels, safe-area behavior, a reachable Save action, and deliberate map scale/compass placement on compact screens and in landscape.
3. **Unify elevation chart hit testing.** Use one result for the line, dot, readout and map marker. The current chart skips null samples while interpolating the readout, and the map marker lookup uses geometry independently. This can report a height and show a marker across a NoData interval. Accumulate accepted segment distances exactly once. Keep hidden and missing intervals on the horizontal axis. Resolve a shared junction once, handle empty tails and disconnected segments explicitly, and clear the linked point when there is no usable elevation. Preserve numeric SQLite profiles through this packet. The terrain tile comparison measured 2.73 m RMSE and 8.9 m maximum difference on 60 Tahoe points, so use the Terrarium tiles for hillshade until a replacement numeric source passes the elevation contract.
4. **Verify the normal user flow.** Use Library → Find in Tahoe → Create → short two- or three-segment route → Save → terminate → reopen → Edit. Verify point order and shared junctions; edit, undo and delete; colors and visibility; pin creation and deletion; accepted dashed fallback; chart distances and marker position on every segment; and a saved reopen using stored samples. Exercise an empty draft, a legacy route, an unavailable terrain span, and the largest supported text layout. Run the full simulator suite and capture the matching iPhone build and physical offline evidence. Carry the existing E2E IDs forward and add explicit chart-scrub cases.
5. **Keep expansion behind a separate gate.** Match the published display footprint to real tile availability. Build or clip compatible relief, routing, elevation and search, and derive capability masks from those assets. If releasing a display-only outer ring, label it as such and prohibit silent path or elevation claims there. Qualify several routes near and across the old boundary, update size and timing budgets from measured numbers, then promote the new revision.

Use the [SWE-2 implementation log](TrailMap-PMTiles-Implementation-Log.md) for history and [compact pack architecture](TrailMap-Compact-PMTiles-GitHub-Architecture.md) for artifact roles and delivery. Use the [iOS offline contracts](TrailMap-iOS-Offline-Contracts.md) and [E2E scenarios](TrailMap-Route-Workflow-E2E.md) for persistence and qualification. The [scaling proposal](TrailMap-US-Scaling-Architecture.md) contains candidates and estimates that require regional benchmarks before release.

## Historical feature roadmap

The sections below retain prior implementation history. Use the R-roadmap and linked contract when they conflict with older screen names, phase order, warm-only color palettes, or claims of native coverage.

This roadmap tracks the private California web prototype and the later iPhone work. The current app is a prototype: selected pilot areas load live OpenStreetMap features and PAD-US boundaries, and elevation samples come from the USGS 3DEP service. It is not yet a statewide packaged map release.

## Historical delivery snapshot

**Earlier prototype delivery:** Web single route editor with visible segments, route selection/name/save/delete, and working pin delete. Segment continuation regression is green. Existing iPhone UI suite has 10/10 passes. Tahoe interactive iPhone map pack remains unbuilt. See the [route workflow handoff](TrailMap-Route-Workflow-Luna6.md).

| Phase | Scope | Status |
| --- | --- | --- |
| 0 · Architecture and prototype foundation | California pilot regions, USGS topo basemap, switchable pilot layers and boundaries, live OSM trail/road data, general routing with direct fallback, USGS 3DEP elevation, metric/imperial settings, web first | Prototype implemented; source release and production data pipeline remain |
| 1 · Web map and route editing | Full map interaction, point placement/edit table, multiple named routes, explicit probe mode, elevation graph and pins | **Segment model and JSON/GPX handoff implemented; cumulative profile unit bug fixed and browser-checked** |
| 2 · California data release pipeline | Build reproducible statewide OSM trail/road extracts and routable graph; ingest and version elevation data; normalize land boundaries from authoritative agency/PAD-US sources; publish regional vector and raster artifacts with refresh metadata | Source catalog and manifest validator started; statewide data work remains |
| 3 · Route and terrain quality | Validate network connectivity and turn-by-turn geometry in Yosemite, Tahoe/Desolation and East Bay pilots; confirm direct-segment handling; improve elevation sampling, gaps, gain/loss and profile/map cursor synchronization; automate quality checks | Planned |
| 4 · GeoPDF export | Export a movable and resizable selection with visible layers, route lines and map pins, WGS 84 control points, credits and Letter orientation. | **Current · browser export implemented. iPhone field validation pending.** |
| 5 · iPhone integration | Library, Create, Navigate and Settings with offline routes, GPS map selection, coverage warnings, shared storage and diagnostics | Create now supports GeoPDF manual multi-segment route drawing, point move/delete and local save; JSON import is available. Graph snapping, native elevation and coverage-aware route rendering remain planned. |
| 6 · Offline regional maps | Deliver local Tahoe / Desolation rendering and routing data, transfer all three pilot regions, then add hosted downloads and versioned updates | Pack installer started. Pilot assets and field checks follow in the next phone build. |

## Phase 1 tasks

- [x] Keep normal map clicks passive; make map inspection opt-in with Probe.
- [x] Show coordinates and the nearest rendered trail, road or boundary in Probe; offer copy in latitude, longitude order.
- [x] Support more than one route, each with editable name, color and ordered point list.
- [x] Keep Add point as a one-shot tool so map drags continue to pan.
- [x] Add elevation plot axes, horizontal grid lines and a mouse-follow vertical crosshair with elevation/distance readout and linked map position.
- [x] Persist routes, route colors, point names and active route in browser local storage.
- [x] Smoke-test multi-route editing, point placement, passive map clicks, Probe coordinate copy, live elevation sampling and crosshair at the narrow viewport.
- [x] Disable map pitch/rotation gestures and lock the viewer to a flat north-up map.
- [x] Assign new routes a distinct color from a small, warm preset palette.
- [x] Visually separate route selection from the active route point list.
- [x] Reuse a nearby point from another route and keep labels in one creation-order sequence.
- [x] Cache computed 3DEP profiles in browser storage for route revisit/reload.
- [x] Compare all route profiles on shared axes and show distance and gain by route.
- [x] Save independent map pins with icon choices, including campsite and campfire.
- [x] Add the route → ordered segments → points model, per-segment colors and hide/show controls on the web prototype.
- [x] Offset segment elevation samples on a shared cumulative route-distance axis.
- [x] Keep route-wide distance and per-segment chart distances in consistent metres; join profile strokes at shared segment endpoints and preserve gaps for unavailable/disconnected portions.
- [x] Define the versioned TrailMap route JSON handoff and add JSON plus GPX export to the web prototype.
- [x] Add iPhone JSON import and local storage for segment names, colors, points, profiles and pins.
- [x] Add iPhone Create mode with tap-to-place route points, segment color/name controls, move/delete, route line overlay and local save.
- [x] Keep the iPhone GeoPDF editor explicit that it creates manual straight-line legs and has no elevation unless a terrain source is present.
- [ ] Complete the browser-to-iPhone route round trip with accepted geometry, real profiles and imported route visibility.
- [ ] Add native route rendering and route-to-map coverage grouping before marking iPhone route support complete.
- [ ] Test service failure recovery, deletion and reload persistence in a repeatable automated browser suite.

## Phase 2 tasks

- [x] Centralize the source inventory, source role, attribution, licensing note and refresh expectation in `data-pipeline/source-catalog.json`.
- [x] Define an immutable release manifest contract and validate source/layer references, unique identifiers and asset checksum formatting.
- [ ] Benchmark a California OSM extract plus replication-diff workflow and build the first routable graph artifact.
- [ ] Package versioned 3DEP elevation windows and measure regional storage for tested resolutions/derivatives.
- [ ] Reconcile PAD-US with agency boundary supplements and publish dated regional boundary assets.
- [ ] Host release assets and switch the web app from live pilot service calls to manifest-driven releases.

## Phase 4 tasks

- [x] Export the selected area with visible layers and routes into a single-page PDF with WGS 84 controls, source credits and Letter orientation choice.
- [x] Add a movable and resizable export rectangle.
- [x] Show route lines and independent pins and omit numbered editing waypoints.
- [ ] Verify geographic alignment against known map points on the iPhone.
- [ ] Add print scale and optional layer and route selection.
- [ ] Render from pinned release assets once Phase 2 publishes regional artifacts.

## Earlier implementation sequence (superseded by R0–R6)

1. **Continue Phase 2 data pipeline:** the source catalog and manifest contract are now in place. Replace direct browser Overpass queries with scheduled, versioned statewide releases. Build road/trail vectors and the routable graph from OSM, retain provenance and ODbL attribution, and expose a stable app-facing API. Package source DEMs and derived elevation/contour products as versioned regional assets. Merge and validate BLM, NPS, USFS and California State Parks boundary sources with source date and access caveats. See [the Phase 2 starter](../data-pipeline/README.md).
2. **Phase 3 quality:** assemble known-route fixtures and pilot checks, record graph coverage and route fallback cases, test DEM profile error and NoData handling, and add automated refresh diffs and release validation.
3. **Continue Phase 4 export:** validate the selected-area GeoPDFs on the iPhone and add a print scale readout and richer page layout. Keep Phase 2 and 3 data quality as prerequisites for statewide production exports.
4. **Phase 5/6 native and offline:** after review, execute the [local-first iPhone build plan](TrailMap-iPhone-Offline-Map-Plan.md). Start with the Tahoe / Desolation pack and transfer all three pilot region entries on the next device build. Add hosting after the offline workflow is qualified.

## Acceptance checks for this build

- With no tool active, map clicks do not create a popup or route point.
- Probe clicks show coordinates and feature detail when available; Copy coordinates puts a decimal latitude/longitude pair on the clipboard.
- Add point adds exactly one point per click and map drags pan; dragging an existing marker moves that point. The ordered point table supports renaming, moving and deleting.
- Two routes can be visible at once and keep independent points, names and colors after switching routes or reloading the page.
- The elevation plot shows labeled horizontal and vertical axes, horizontal grid lines, and a vertical cursor line that follows pointer position; the matching sample is highlighted and its location appears on the map.
- Metric and imperial selections keep route distance, elevation and map scale consistent.
- The map stays flat and cannot be tilted or rotated with pointer or touch gestures.
- Pilot source failures leave the basemap and route editor usable and show a clear status.


## R3 follow-up · named map labels and contour layer

The Tahoe MapLibre map now has dedicated summit/place, named lake, and named river/stream symbol layers. The web and iPhone styles load the same local open font glyph bundle so symbol text works without a glyph network request. The Tahoe pack pipeline adds USGS GNIS names and USGS NHD named waterbodies to the existing tile layers. NHD maintenance is retired; it is a pilot snapshot only. New California regions should use 3DHP water features and the refreshed GNIS data.

The first generated contour component comes from the regional 3DEP DEM. Tahoe uses 20 m contours and 100 m index lines; the 3.1 MB archive is optional and independent of the vector base, profile DEM, routing graph and hillshade tiles. The same PMTiles asset is used by web and iOS. Labels are on by default; contours are off by default and available in the Map layers menu. R3 is open pending the iOS layer UI test, offline map visual verification and signed device install.
