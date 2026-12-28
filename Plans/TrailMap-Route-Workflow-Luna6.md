# TrailMap route workflow redesign — Luna 6 implementation contract

> Follow the [merged development roadmap](TrailMap-Development-Roadmap.md) for phase status and dependencies. The [elevation delivery guide](TrailMap-Elevation-Delivery.md) specifies the shared Tahoe terrain build, local web endpoint, native reader and EL-01–05 acceptance cases.

> **Native execution handoff.** The [iPhone offline runbook](TrailMap-iOS-Offline-Architecture.md) and [pack and route contracts](TrailMap-iOS-Offline-Contracts.md) govern scope, ordering, pack delivery and `.trailmaproute` interchange. Use the workflow below for compatible interaction and segment requirements.

Status: implementation in progress. R1 single-editor and segment-continuity slice has been built and verified in the web prototype. Geographic search is currently limited to pilot regions, saved route names and coordinates. R2 native interactive pack is not yet implemented; see the data pipeline status. This document supersedes conflicting workflow and phase sequencing in earlier plans. Keep the existing Library / Create / Navigate / Settings tabs, Imperial default, charcoal surfaces, orange accent and seven distinct segment presets.

## 1. What is currently broken

| Finding | Evidence | Required outcome |
| --- | --- | --- |
| Two apparent route editors on web | `web/index.html` has a route library with editable names followed by another ROUTE header and the segment/point editor. Both remain visible with layers, pins and export. | One active route editor. Switch/create other routes through its title menu or Library, never a second editor. |
| New segment is disconnected | Fixed in R1: Add segment carries the previous nonempty segment endpoint forward. The regression audit now passes. | Continue from the previous nonempty segment endpoint by default, preserving the shared point ID, label and coordinates. |
| Native controls overwhelm the map | `ActiveMap.routeEditor` simultaneously displays route naming, segment naming, color, visibility, pin fields, point chips, messages and save. | One compact summary and a scoped expandable inspector. |
| Phone lacks our interactive map | `MapCanvas` renders PDFs. `OfflinePackStore` only installs files; no tile renderer, routing graph or local DEM consumer is connected. No `.pmtiles`, `.mbtiles`, `.geojson`, `.trailmappack` or DEM artifacts were found in the workspace audit. Example release manifest has an empty assets array. | Ship verified Tahoe data and renderer before claiming phone route workflow qualification. A region list entry or GeoPDF is insufficient. |
| Search is not geographic search | Web search only filters three pilot names/descriptions despite its places/coordinates placeholder. iPhone Create only lists GeoPDFs. | Search installed maps, routes, local place index and WGS84 coordinates; clearly state unavailable online search. |
| Saved route is not a Navigate overlay | `ActiveMap` passes draft overlays only when `isPreview`; Navigate passes empty route arrays. | Select a saved route, render its accepted colored geometry and pins, and reopen offline. |
| Route interchange loses sample location | Swift `TrailElevationSample` retains distance/elevation but not optional sample coordinates exported by web. | Preserve profile coordinates and all accepted geometry across a complete round trip. |

This is a heuristic/source review plus browser reproduction, not a usability study with participants. Prior build/install success did not establish the requested create-to-offline-navigation workflow.

## 2. Research and design decisions

Strava puts route creation on its map, connects each new point to the last, exposes point move/delete contextually, and offers naming/offline use at Save. Adopt that progressive flow, with our general road/trail routing policy. [Strava mobile route builder](https://support.strava.com/en-us/articles/15401660-how-do-i-create-a-route-on-the-strava-mobile-app)

Ride with GPS supports starting from search or the map, editing a Library route in its planner, updating elevation while planning, and completing the route before naming/saving. Adopt live feedback and a single route document. [Mobile route planner](https://support.ridewithgps.com/hc/en-us/articles/4415456909339-Mobile-Route-Planner)

Its web planner distinguishes adding to a route from other click actions and provides direct lines for unroutable connections. Keep our requested automatic road/trail routing with a clearly marked direct fallback; do not reintroduce hike/bike/horse modes. [Web route planning](https://support.ridewithgps.com/hc/en-us/articles/4415462488475-Route-Planning-101)

Ride with GPS explicitly downloads offline routes/maps and supports opening them from an offline library. TrailMap will distinguish saving a route from having its entire map coverage available, and keep the route when a map is removed. [Offline routes](https://support.ridewithgps.com/hc/en-us/articles/4419560659355-Offline-Routes)

Apple recommends alternatives to sheets for prolonged editing and nonmodal sheets for supplementary controls. Use a full-screen native editor destination with a nonmodal inspector, one presented sheet at a time. [Apple HIG: Sheets](https://developer.apple.com/design/human-interface-guidelines/sheets)

## 3. Proposed user journey

1. **Find:** Library has a native search field and Maps / Routes scope. Search “Tahoe”, an installed trailhead, a route name, or decimal latitude/longitude. Results show Installed, Available locally, or Map needed. Local results work without networking. Selecting a result opens a map/route preview and preserves the selected viewport.
2. **Start:** Preview offers **Create route here** and **Open in Navigate**. Create carries the selected map, place, camera and optional start coordinate. Searching or previewing alone never inserts a route point. A place preview may offer **Start here**, which explicitly commits the first point.
3. **Build:** The map dominates. Show an empty-state hint “Choose your starting point.” After the first point: “Add your next point.” Each addition routes along the installed road/trail graph; no connected path uses a dashed direct leg with an explanation. Distance updates with accepted geometry; ascent/descent update from local terrain data. Route naming, colors and pins are optional inspector tasks.
4. **Review and save:** Save opens a short native form: route name, distance/gain/loss, map coverage and warnings. **Save route** writes a durable local route independently from any map. Missing map coverage never prevents saving; it prevents an “Offline ready” claim. Offer Install missing maps from local Files or Save anyway. Success opens Route detail with Edit and Open in Navigate.
5. **Use later:** Library > Routes lists saved routes under intersecting maps and a Needs maps group. Open a route > **Open in Navigate**. Navigate follows fresh GPS coverage and overlays the selected route, even when route geometry spans multiple regions. Without a valid fix, show route overview with “Waiting for location.” Current scope is location and route overlay, not turn instructions or activity recording.
6. **Manage:** Removing a map preserves routes and updates coverage warnings. Settings > Storage lists shared map components once and routes separately. Reinstalling coverage clears warnings. App relaunch restores the selected route and map context without discarding a draft.

## 4. Native iPhone design

Use `TabView` for the four existing tabs and a `NavigationStack` within each. One application coordinator carries typed destinations; Library must not directly manipulate an unrelated active map. Use system type styles, SF Symbols, primary/secondary label colors, continuous rounded corners and `.ultraThinMaterial` for compact overlays. Keep orange for primary actions. Distinct colors belong to segment geometry and swatches. Use a checkmark, name and stroke pattern as well as color.

### Find and preview

Library uses `.searchable` with Maps / Routes scopes. Results are native list rows with name, map type, storage/offline status and concise summary. A selected map has a preview with **Create route here** and **Open in Navigate**; file rename/delete stays in the overflow menu. The Create tab opens the same search/map preview when there is no draft. If a draft exists, show Resume draft and New route; never silently replace it. No separate permanent map-selection form remains above the active route editor.

### Full-screen editor layout

```text
< Back               New route ▾           Save
┌────────────────────────────────────────────┐
│                                            │
│                interactive map     Compass │
│                                    Locate  │
│                                    Layers  │
│                                            │
│                + optional aim              │
│                                            │
│ [Undo] [Redo]            [Build ▾]          │
│ ───────────── grabber ───────────────────── │
│ 3.4 mi     ↑ 820 ft     ↓ 240 ft        ˄   │
│ small continuous colored profile           │
└────────────────────────────────────────────┘
```

This is a component sketch, not a fixed pixel layout. The editor is a full-screen navigation destination; the tab bar is hidden during active editing and returns when leaving. This intentionally reserves vertical space for the map. Back autosaves the draft; destructive Discard requires an explicit action. Route title menu switches documents or starts a new one after preserving the current draft.

Keep only compass, locate and layers vertically on the right, above safe-area/inspector bounds. No bottom map-position toolbar. No 3D pitch gestures. A compact Build menu offers Add points, Browse, Move point and Add pin with a visible current mode. Layers, Search, route details and Save reuse one presentation coordinator rather than stacked sheets.

The bottom inspector initially shows distance, gain/loss, status and a small profile. Target about 130–160 pt at standard text size, with at least 60% of the usable content height unobscured on iPhone 15 Pro portrait. These are acceptance targets to measure, not guaranteed results. Use a custom collapsed detent plus medium/large detents and background interaction for the map at collapsed/medium sizes. At accessibility type sizes allow a larger summary and a Minimize control; never shrink text to force the target. Compact landscape uses a minimal metrics strip; full details open on request.

Expanded inspector has **Segments / Points / Pins** using a native segmented Picker. Route identity appears once in the navigation bar; this is not another route library. Segments show number, name, color, distance and visibility. Tapping the name/number toggles visibility as previously requested; an explicit Edit button selects the active segment for further additions and exposes rename/color. Points use a vertical List with one row per point, order/name, Move and swipe Delete. The shared junction appears once in the global point list with its participating segments identified. Pins use native icon selection and placement. Keep point editing fields out of the collapsed inspector.

### Gesture contract

- Add points is explicit and stays active while building. On phone a deliberate map tap adds one point; drag/pinch always move/zoom the map. Double-tap zoom remains disabled while editing to preserve the previously requested double-tap placement shortcut; recognize it as one add action with no preceding single-tap insertion. Define recognizer precedence and test one physical gesture produces one command.
- Browse mode never creates points. Probe is opt-in and never competes with point/pin placement.
- Tap a point to select it, then Move/Delete in its contextual controls. Move uses a center aim and **Move here** confirmation, so panning never accidentally changes a waypoint. Provide Cancel. This same aim can be an optional precise placement method for touch users.
- Web retains double-click to add and no double-click zoom. Ordinary clicks stay passive unless one-shot Add point, Move, Pin or Probe is explicitly active. Keyboard/screen reader users have Add point at map center or coordinate entry alternatives.
- One interaction mode at a time: idle, addingPoint, movingPoint(id), placingPin, probing, selectingExportArea. Entering one exits the previous mode. Chart scrubbing never adds map points.

## 5. Web layout

Use one active route title/menu and one Save action. Put location search above the map, and Layers, Probe and Export in contextual controls. A single route inspector (about 320–360 px wide on desktop, collapsible) contains active route metrics, Segments / Points / Pins and the profile. The route title menu opens saved routes/new route; remove the permanently displayed ROUTES library and repeated ROUTE header. Optional comparison is a separate view, not the default route-building screen. Other routes may remain as muted overlays without receiving active edit commands.

Below 800 px, use a map-first compact summary with expandable inspector instead of stacking the entire map above a long form. Define explicit Browse, Build and Review states, consistent with phone vocabulary. Local draft autosave is separate from a named durable saved route. Use IndexedDB repositories, migrate current localStorage route data, and offer TrailMap JSON and GPX from saved route details. Migration must be idempotent and preserve source data until verified.

## 6. Route and terrain contracts

**One route contains ordered segments.** New segment continues from the last nonempty segment of that route, even if hidden; never continue from another route. If all segments are empty, keep/select the existing empty segment. If the current final segment has only its shared start and no added leg, select it rather than create more empty segments. A deliberate New disconnected segment is an advanced action and produces an explicit gap.

Reuse the previous terminal control point ID and order with exactly matching coordinates; do not allocate a second number. A route-level point registry is authoritative; segments reference point IDs in order. Moving a shared junction updates both adjacent geometries and invalidates both profiles. Delete shared point requires a stated choice to update all references or detach one occurrence. Junction duplicates in v1 imports must resolve to one canonical coordinate or produce an import warning. Do not silently propagate an unrelated edit across different route documents; inter-route reuse takes an independent coordinate snapshot with a new point identity and the next global display number; it does not establish live editing links across saved route documents. Offer this as “Use this location” and test it separately from shared junctions inside one route.

Preserve the existing global unique point numbering requirement: persist the next order counter, allocate numbers only for genuinely new points, retain shared boundary numbers and never renumber on segment creation. Existing duplicates in imported data require a deterministic migration and visible review. Point ID, not display number, determines identity.

Each leg stores control-point endpoints, accepted ordered geometry, network/direct kind, reason, graph revision and computation status. Do not derive Navigate geometry from control-point straight lines. New colors prefer unused palette entries; after seven distinct colors, reuse in a documented cycle rather than disabling route creation. Color changes affect segment lines, editing markers and profile immediately; they never change geometry. Preserve imported valid styling, or show an explicit migration warning.

Use metres in storage, presentation-only Imperial/metric conversion, and one cumulative distance axis: segment offset = sum of all preceding accepted segment lengths including hidden ones. A hidden segment leaves an axis gap; it never compresses distance or changes route totals. Shared endpoint occurs at one chainage and contributes zero extra distance. Disconnected segments have no invented bridge and are marked at the common chainage break. NoData is a gap, not zero elevation. Profiles use their segment colors; axes, grid, crosshair and map-linked sample remain available.

Terrain job keys include accepted geometry hash, DEM release/resolution, sample spacing and gain algorithm version. Debounce updates, cancel superseded jobs, and reject late results for older geometry revisions. Display Calculating, Partial, Unavailable or Ready; never show an old gain as current. Save geometry immediately even if elevation is pending, with a visible status; completion updates only the matching revision. Cache on disk/IndexedDB across relaunch, with budgeted eviction of recomputable cache only. Saved profiles are route data and survive cache eviction.

Gain/loss algorithm v1: sample by arc length at a declared fixed spacing (start with 25 m in the small Tahoe fixture), preserve endpoints, split at NoData, smooth within each valid run using a declared small distance window, then accumulate confirmed rises/falls with a documented 3 m hysteresis threshold. Calibrate spacing/window/threshold against Tahoe reference profiles before release. Never bridge gaps or segment boundaries with arbitrary elevation differences; use shared boundary samples consistently. Report DEM-derived estimates, partial coverage and algorithm version. Fixture [100,110,105,120] m with smoothing disabled and zero threshold must yield +25/−5 m, not the net +20 m. This verifies arithmetic independently from the production filtering policy.

## 7. Put our map on the phone first

Use MapLibre Native inside a `UIViewRepresentable`; keep SwiftUI responsible for navigation, sheets and forms. Keep GeoPDF rendering as a separate adapter for existing imported files. Do not embed the current web sidebar in a phone WebView as the final UI.

First run a renderer spike using a locally packaged Tahoe subset. Preferred transport is a local PMTiles archive if the pinned MapLibre Native version supports the required raster/vector types and local URL path; prove that before committing. Otherwise use a supported local tile-source adapter with an on-device reader. Store a single archive per layer, never thousands of loose files. The spike must resolve style, glyphs, sprites, tiles and terrain without external URLs. Pin the tested SDK/version and record its license, binary size and measured cold-open cost.

The real pack must contain our topo styling, visible road/trail linework, routable graph and local place search. Use the existing source catalog: OSM roads/trails, USGS-derived terrain/topography and PAD-US/agency boundaries. Verify redistribution/caching terms before bundling service tiles; prefer downloadable source data and derived assets over bulk crawling public tile services. Record source dates, credits, extent, zoom/resolution, sizes and hashes. Extent must match the actual artifact, never claim all Tahoe from a small pilot subset.

Default downloads remain topo + trails + graph + local place index. Terrain and boundaries are optional components. For this test build, install Tahoe terrain too so live elevation can be qualified. Show actual installed bytes before import; do not promise an unmeasured package size. Keep graph adjacency and snapped feature geometry in a versioned SQLite/compact binary artifact with shared routing fixtures. Implement local Dijkstra/A* consistently on Swift and web first; a Rust shared core is an optional later consolidation, not a prerequisite. No server is required: build once locally and import/copy the same immutable artifacts to phone and web test harness. Add Yosemite/East Bay after Tahoe passes, retaining honest data-availability badges.

Manifest capabilities must distinguish renderable map, routable graph, terrain, boundaries and search. Installed is not synonymous with all capabilities ready. Installer uses checksum validation, bounded extraction, staging and atomic activation; keep the prior usable revision if update or index commit fails. Existing installer deletes the old destination before activation, so rollback requires repair. Tie duplicate region IDs to revisions. Provide supported `.trailmappack` and ZIP UTTypes instead of assuming the current ZIP-only document filter handles a renamed custom extension.

## 8. Code ownership and interfaces

Keep platform UI native; share contracts, fixtures, palette tokens, style catalog and algorithms' input/output examples. Split the current monolithic app and web files incrementally behind adapters. Each work packet must list touched files, migration effects and its acceptance test IDs.

```text
shared/
  contracts/{route-v1.schema.json,region-pack.schema.json,layer-catalog.schema.json}
  fixtures/{tahoe-small,route-connected,route-gap,terrain-nodata,coverage-crossing}/
  design/{palette.json,icons.json}
web/src/
  app/{navigation,dependency-container}
  features/{search,planner,library,navigate-preview,export}/
  planner/{store,commands,selectors,interaction-mode}
  services/{routing,elevation,coverage,search}
  data/{indexeddb-route-repository,pack-repository,migrations}
  map/{maplibre-adapter,layer-registry,route-overlays}
TrailMap/
  App/{AppCoordinator,AppDependencies,TabRoot}
  Features/Search/{SearchScreen,SearchViewModel,PlacePreview}
  Features/Create/{PlannerScreen,PlannerViewModel,PlannerSummary,PlannerInspector,
                   SegmentList,PointList,PinList,SaveRouteSheet}
  Features/Library/{LibraryScreen,RouteDetailScreen}
  Features/Navigate/{NavigateScreen,NavigateViewModel,RoutePicker,LayerPicker}
  Domain/{RouteDocument,RouteDraft,RouteCommand,InteractionMode,RegionCapabilities}
  Services/{RoutingService,ElevationService,CoverageService,PlaceSearchService,LocationService}
  Data/{RouteRepository,DraftRepository,RegionPackRepository,CacheStore,Migrations}
  Maps/{MapSurface,TileMapAdapter,GeoPDFAdapter,LayerRegistry}
data-pipeline/
  builders/{tahoe-pack,graph,place-index,terrain,styles}
  validation/{pack-integrity,pilot-routes,coverage,terrain}
Tests/{Workflow,Contract,Fixtures}/
```

Required interfaces:

- `SearchService.search(query, installedCoverage)` returns typed place/map/route/coordinate results with extent and local availability. Installed search and coordinate parsing work offline; remote adapter is optional later.
- `PlannerStore.send(command)` is the single writer for draft mutations, history and invalidation. Both screen and map actions dispatch commands; views do not mutate nested point arrays independently.
- `RoutingService.route(start,end,packRevision)` returns accepted geometry, distance, kind and fallback reason. A failed service is not silently labelled a mapped trail.
- `ElevationService.profile(geometry,demRevision,algorithmVersion)` returns samples, gaps, totals, coverage and provenance.
- `CoverageService.evaluate(routeGeometry,installedArtifacts)` computes full path coverage against actual tile/zoom masks, not endpoint inclusion or a region bounding box alone; returns missing extents and per-capability results.
- `RouteRepository.save(document,expectedRevision)` atomically writes a new/edit revision and emits updates to Library/Navigate. Draft and saved version remain distinct. iPhone stores durable routes/drafts under Application Support; web uses IndexedDB. Map caches are separately evictable. Shared pack components are counted once.
- `AppCoordinator.startPlanning(context)` / `openNavigation(routeID)` preserves map camera, route identity and tab intent. `NavigateViewModel` chooses covering installed map from fresh GPS, with boundary hysteresis and deterministic overlap ranking; route overlays do not disappear at pack transitions.

Preserve v1 JSON import/export including optional elevation sample coordinates. Add internal metadata/revisions without breaking old files; bump interchange only when necessary and supply migration fixtures. GPX carries accepted geometry and standard elevation, with declared styling limitations. Pins and segment styles must survive the TrailMap JSON round trip.

## 9. Delivery sequence and stopping rules

| Phase | Work | Gate |
| --- | --- | --- |
| R0 — audit and design | Reproduce regressions; specify screens, commands, contracts, fixture and E2E cases. | Complete. |
| R1 — web continuity and editor | Single editor, endpoint continuation, route selection/name/save, pilot/route/coordinate search. | **In progress:** core slice built; SEG-01…04 and JS syntax pass. Full WEB-E2E and IndexedDB migration remain. |
| R2 — real Tahoe map on iPhone | Local pack builder, MapLibre spike, graph/place/terrain readers, installer rollback, transfer real assets. | **Not started:** renderer dependency and real local artifacts absent. See `data-pipeline/README.md`. |
| R3 — native planner | Full-screen editor, compact summary, inspector, live distance/gain/profile, shared commands/history and local save. | IOS-E2E-01 and accessible layout gates pass using R2 data. |
| R4 — later offline navigation | Saved route overlay and picker, coverage-aware Library, GPS map switching, storage/warnings. | OFFLINE-E2E-01 and CROSS-E2E-01 pass after cold restart and map removal/reinstall. |
| R5 — field qualification | Pilot trail/elevation review, interrupted updates, performance and accessibility checks; add Yosemite/East Bay. | Signed candidate plus test evidence and all pilot availability stated accurately. |
| R6 — distribution and expansion | Hosted catalog, resumable downloads, additional layers/imagery and California coverage. | Refresh, rollback, storage and source-rights gates. No server work blocks R1–R5. |

R1 and the R2 renderer/data spike can proceed independently. R3 needs R2 for meaningful testing; R4 requires R3 persistence and R2 coverage. Do not mark R2 complete after merely copying a manifest or PDF. Do not upload a release described as interactive/offline capable until its relevant physical-device gates pass. Implement according to this plan after user review; do not silently substitute a narrower GeoPDF workflow.

Test definitions, expected data, automation responsibilities and baseline results are in [the E2E specification](TrailMap-Route-Workflow-E2E.md) and [audit report](../Tests/Reports/Planner-Workflow/Baseline.md).
