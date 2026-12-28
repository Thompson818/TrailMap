# TrailMap Next Iteration Implementation Plan

**Status:** Implemented and verified (2026-12-27)  
**Started:** 2026-12-27 15:18 EST  
**Goal:** Restore reliable topo/terrain layers, expose only built web regions, improve route creation and storage management, and make named outdoor services visible on both clients.

## Workstreams and ownership

| Workstream | Owner | Files | Scope / contract |
| --- | --- | --- | --- |
| Regional map data | `map_data_packs` agent | `data-pipeline/**`, Tahoe/Glacier pack manifests and assets, dedicated data tests | Expand Tahoe contours to pack bounds. Add Glacier terrain and contours as manifest-declared resources. Expand named POI extraction using stable `poi_class` values and retain OSM source properties. Publish checksums, zoom ranges, bounds, and measured storage. No renderer edits. |
| Web renderer | `web_map_fixes` agent | `web/**`, dedicated web tests | Remove USGS fallback and unbuilt region cards. Use only locally built Tahoe and Glacier packs. Improve road contrast, show names/ref/trail-service POIs by zoom, support layer labels “Labels” and “Topo Lines,” and wire Glacier contours. Coordinate `poi_class` with data owner. No Swift or pack edits. |
| iOS editor and renderer | `ios_route_ui` agent | `TrailMap/**`, `Tests/TrailMapUITests.swift`, `Tests/TahoeRoutingSmoke.swift` | Fix Create controls, compass, dialogs, graph title, layer labels, storage page, endpoint snapping, direct-leg approval, per-point colors, and POI styling. Bundle-resource URLs must match the data-pack owner’s final filenames. Coordinate `poi_class` with data owner. No web or pipeline edits. |
| Integration and release QA | Primary agent | This plan, fix matrix, shared contract review, test orchestration | Reconcile schemas and archive filenames, run full web/iOS checks after agents finish, inspect fixed-zoom screenshots, resolve overlap/integration failures, update timestamped logs, and report install status. |

## Data and renderer contracts

1. Tahoe base, terrain, and contour artifacts share the intended region coverage. Contour features use source layer `contour`, `elevation_m`, and Boolean `index`.
2. Glacier region pack names are `glacier-national-park-base.pmtiles`, `glacier-terrain.pmtiles`, and `glacier-contours.pmtiles`; terrain is Terrarium encoded. The final data owner must either keep these names or notify iOS/web before changing the contract.
3. Named outdoor facilities use `place` layer properties: `name`, stable `poi_class`, and source tag properties (`tourism`, `amenity`, `information`, `shop`, `operator`, `ref` when present). Only named facilities get text labels. Unnamed toilets/water/parking may use a symbol at close zoom without a text label.
4. Trail names use actual OSM `name` or `ref` values. Don’t synthesize names. Missing route-relation tiers remain an explicit later data phase unless the data agent can safely include them in this iteration.
5. Roads and hiking trails are visually distinct at every zoom: brighter cool-neutral road stroke plus dark casing, muted amber/brown trail stroke, and stable bright user-route palette.
6. Point color is optional in route JSON for backwards compatibility. A point’s explicit color styles its marker and its incoming edge; absent point color inherits the segment color.

## Phases and completion gates

| Phase | Work | Completion gate |
| --- | --- | --- |
| I1 · Resource repair and POI schema | Build Tahoe contours at full coverage; package Glacier terrain + contours; extend Tahoe/Glacier named place extraction to campsites, lodges/huts/chalets, visitor centers, ranger stations, shelters and other trail services. | PMTiles structural verification, bounds/zoom checks, SHA/byte-consistent manifests, POI fixture mapping and attribution. |
| I2 · Web parity and built-only region selection | Remove USGS base source, keep only regions backed by bundled/local packs, brighten roads, render service POIs/trail labels, align layer names and contour behavior. | Web tests cover region registry, source/asset wiring, layer visibility, labels, POI tag mappings and route overlay. Fixed-zoom visual checks at z9/11/13/15. |
| I3 · iOS map and Create workflow | Register Glacier assets; hide native compass and correct custom bearing; reposition controls and swap Save/Close; separate map-switch and close prompts; remove Delete All and direct-leg acceptance; use partial trail snaps; per-point color; improve graph title and storage page. | iOS unit/UI tests cover all actions, map layers, route connectors/color persistence, storage manage/delete confirmations, and portrait/landscape frames. |
| I4 · Visualization data completion | Audit label hierarchy plan phases 2–4: wilderness/region label points, glyph stacks, shared style resource, route-relation trail tiers. Implement the pieces not safely covered by I1–I3. | Same fixed camera/zoom screenshots on iOS and web; labels backed by source tags and no repeated polygon labels; shared style parity test if Phase 3 lands. |
| I5 · Full verification and ship | Run all web suites, data fixtures, iOS unit/UI suites, PMTiles verify, and package manifest checks. Inspect Tahoe and Glacier screenshots and storage totals. | Zero failures; no overlap in phone portrait/landscape; both regions show their enabled topo/terrain layers offline; update work logs and publish the signed app only after tests pass. |

## Required regression tests

- `TAHOE-CONTOUR-COVERAGE-01`: bounds cover the Tahoe region manifest; layer displays at z10–15 and is toggleable in both clients.
- `GLACIER-TERRAIN-01` and `GLACIER-CONTOUR-01`: iOS bundle and web `/pack/` resources exist, hashes/bytes match manifests, and each renderer attaches the correct source/layer.
- `WEB-BUILT-REGIONS-01`: no USGS raster fallback and no selectable map without a built local archive.
- `POI-SOURCE-01` / `POI-RENDER-01`: campsites, lodges/huts/chalets, visitor centers, ranger stations, trail shelters and common services map to the intended class and appear only when named (except configured symbol-only facilities) at the intended zoom.
- `STYLE-ROAD-TRAIL-01`: road/trail colors are distinct and road contrast is visibly higher over dark hillshade.
- `COMPASS-01`: custom compass bearing follows map rotation; no native duplicate compass.
- `CREATE-MAP-CHANGE-01`: close and map-switch prompts differ and have only their intended actions.
- `ROUTE-SNAP-01`: retain usable trail path with either endpoint off the network; direct connectors terminate at points; no approval prompt blocks saving.
- `ROUTE-COLOR-01`: changing a point affects its marker and incoming edge only; route bundle import/export preserves it.
- `STORAGE-01` / `STORAGE-02`: meaningful names and grouped totals, correct navigation, confirmation before removal, and linked-route warning/retention when a map is removed.
- `CREATE-LAYOUT-01`: header/control ordering, chart name pill, map tools, graph, tabs, and editor rail do not overlap at supported phone sizes/orientations.

## Execution notes

- Three workstreams are running in parallel on disjoint file areas. The primary agent owns this document and cross-workstream integration.
- The storage design follows MediaShelf’s `StorageUsageView`: a pushed page, useful entry title, bytes, type/count, largest-first ordering, visual size bar and destructive swipe action with confirmation. TrailMap must route deletions through its existing map/route/pack owners, not remove arbitrary paths from a view.
- Before marking visualization phases 2–4 done, compare source attributes and rendered output. Existing style-layer presence alone is not proof that names or contours exist in the PMTiles source.

## Execution results · 2026-12-27

- I1 resource repair and named outdoor POI schema: complete. Tahoe and Glacier now carry named outdoor service/building features with stable `poi_class`, names, and retained source tags. Tahoe has 281 newly included named POIs. Tahoe contours span the region bounds. Glacier terrain and contours are packaged as optional resources.
- I2 web parity and built-only region selection: complete. The web app offers only local Tahoe and Glacier packs, has no USGS fallback, defaults contours on, and draws roads with a high-contrast cool neutral distinct from amber trails. Labels include trail names/refs and zoom-tiered named outdoor service POIs.
- I3 iOS map and Create workflow: complete for the iteration. The Create chrome, labels, layer controls, prompts, snapping, per-point colors, storage page, and native compass behavior are updated. Portrait and landscape UI checks passed.
- I4 visualization data completion: partially complete. Current source-backed POI labels and trail names/refs are available; the larger shared visual-style resource, wilderness/region label-point work, and richer route-relation name tiers remain planned follow-up work.
- I5 verification: complete for this iteration. `./scripts/test-web.sh` passed: 17 elevation, 4 segment continuity, 4 map contract, 5 built-region, 2 water-rank, plus 7 Python POI/contour contract tests. iOS simulator UI suite passed 15/15 in `/tmp/trailmap-next-final-ui.xcresult`. `pmtiles verify` passed for all five packaged PMTiles archives; Python compile checks passed for the three relevant pack/contour builders.

Final packaged archive sizes: Tahoe base 3,261,830 bytes; Tahoe contours 9,088,175 bytes; Glacier base 12,634,592 bytes; Glacier terrain 26,396,735 bytes; Glacier contours 24,217,428 bytes. Glacier terrain and contours are optional downloads; terrain is optimized through z12 and contours cover z10–14 in the app package. A full-resolution z8–15 Glacier contour candidate is retained in the pipeline build directory for future storage/quality review.

The iteration passed its full simulator suite, then was signed and installed on the paired iPhone 15 Pro as TrailMap 0.9 (build 10). The installed app launched successfully. Build 10 only changes the bundle build number from the simulator-tested build 9; application source and bundled map data are unchanged.
