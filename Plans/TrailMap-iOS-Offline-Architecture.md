# TrailMap iPhone offline architecture and Luna 6 runbook

> Follow the [merged development roadmap](TrailMap-Development-Roadmap.md) for phase status and dependencies. The [elevation delivery guide](TrailMap-Elevation-Delivery.md) specifies the shared Tahoe terrain build, local web endpoint, native reader and EL-01–05 acceptance cases.

**Status** · Implementation handoff incorporating the user's product decisions. The repository baseline is documented below. Physical offline qualification belongs to the implementation.

**Goal** · Deliver one development build on the user's iPhone 15 Pro that opens the full Tahoe pilot offline, creates and edits routes natively, and overlays a saved route and live location in foreground Navigate. The renderer spike is an engineering checkpoint. The first device deliverable includes the complete workflow and the bundled real map.

## 1. Scope and product decisions

| Decision | First device milestone |
| --- | --- |
| Map identity | The interactive **Tahoe / Desolation** map defined in `web/app.js`. Match the geographic features and useful topo detail with TrailMap styling. The current online USGS raster appearance is reference material. A separate GeoPDF workflow already exists. |
| Pilot extent | Full interactive Tahoe pilot rectangle from the web map. WGS84 west −120.32, south 38.82, east −120.05, north 39.04. Proposed QA route begins at Glen Alpine trailhead. Freeze both coordinates, expected topology and distance after inspecting the pinned dataset. [US Forest Service Glen Alpine reference](https://nfs.fs2c.usda.gov/r05/laketahoebasin/recreation/glen-alpine-trailhead) |
| Device | User's iPhone 15 Pro on iOS 27 with local Xcode signing. Preserve the current iOS 26 minimum during this work. The host selected Xcode 26.5 for this review. Start I0 with `xcodebuild -version` and `xcode-select -p`. Select an available iOS 27-capable toolchain for signing and qualification if the current selection cannot deploy reliably. Record the physical OS/build and verify signing/debugging on the actual phone, using an iOS 27-capable Xcode toolchain for final qualification. [Apple Xcode requirements](https://developer.apple.com/xcode/system-requirements/) |
| Transfer and release | Private locally signed development build. Bundle one compact real pack covering the full Tahoe rectangle and seed it through the normal installer. Bundle size follows map detail and coverage. Keep a tiny synthetic fixture for tests. Support Files for subsequent pack replacement. |
| Field navigation | Foreground GPS location with accuracy, compass, follow/recenter and saved route overlay. Restore saved route and last viewing context on cold launch. |
| Route creation | Native editor informed by the existing planner. Keep shortest-path road/trail snapping, colored segments, shared waypoints, pins and live distance/elevation. Improve snapping by using the nearest eligible edge and require confirmation for a direct fallback. Use one policy for walking across eligible roads/trails. |
| Data | Bring the actual data shown in the current web pilot into the bundled map. Include topo/relief and geographic detail, OSM trails/roads, local search, graph, 3DEP profiles and point elevation, and PAD-US manager/boundary details and filters. Render route/pin data stored by the user. The website labels satellite imagery as planned. |
| Budget | Prioritize full coverage and useful map detail. Report measured app, compressed pack, expanded pack and peak staging bytes. The older 150 MB base and 50 MB extras numbers serve as comparison figures. |
| Route interchange | One editable `.trailmaproute` per saved route. ZIP contains authoritative `route.json` and generated `route.gpx`. Use the same file in Files, the iPhone Library and the web prototype. |
| Later hosting | Use an immutable catalog and files on object storage when downloads are needed. The app installs a locally imported or downloaded file through the same validation path. |

Implementation decisions include a MapLibre renderer, pinned local source data, one map pack for the full pilot, nearest-edge walking routes, a distinct native planner and a small web import/export adapter. Scope web parity to the data available in Tahoe and route file transfer. The existing web GeoPDF printing workflow is an independent tool. The companion contracts specify the pack zooms, GPX interpretation of “fpx”, first QA trail and initial performance targets.

## 2. Review findings and specification precedence

| Finding | Evidence and impact |
| --- | --- |
| The prototype is an online map definition | `web/index.html` loads MapLibre GL JS through a CDN. `web/app.js` uses USGS topo tiles, Overpass road/trail data, PAD-US feature requests and 3DEP elevation samples. Reuse the pilot definition and cartographic intent. Create a local release artifact from pinned data. |
| The phone can already open local GeoPDFs | `Geo.swift`, `MapCanvas.swift` and `Library.swift` handle PDF georeferencing, drawing and location. Bear Lake and 10T41 are bundled examples. Home Offline Map is a separate georeferenced PDF in the workspace. |
| Installed packs have no route into the viewer | `OfflinePacks.swift` owns a separate store inside its installer view. It accepts ZIP only, reads each artifact whole for hashing, and deletes an old region before fully committing the revision. The app has neither MapLibre Native nor a local tile, graph or DEM consumer. The example release manifest declares zero assets. |
| Create and Navigate diverge | `TrailMapApp.swift` currently sends overlays only to the Create/preview path. `Library.swift` stores v1 route JSON. Native decoding drops optional elevation sample coordinates, and the current web export flattens segment geometry without leg types. |
| The project has two ways to be edited | `TrailMap.xcodeproj` is present in the workspace with explicit target membership. The legacy `make_project.py` hardcodes file membership and project settings and runs its writer at module scope. Make the Xcode project authoritative for this work and retire the generator from the build workflow. Record that decision beside its invocation instructions if the project later needs regeneration. |
| The prior test record is mixed | The current simulator build and `testViewerControlsAndSwitch` pass on iPhone 15 Pro/iOS 26.5. Both GeoPDF fixture checks, web JS syntax, SEG-01–04 and the release schema validator pass. The build reports an existing Core Location delegate actor-isolation warning relevant to Swift 6 migration. No real interactive pack or physical test was available in this review. The workspace has no Git metadata. |

Use this runbook for native implementation order and the [pack and route contracts](TrailMap-iOS-Offline-Contracts.md) for wire formats and storage. Use the [existing route workflow](TrailMap-Route-Workflow-Luna6.md) for visual and segment requirements after applying the explicit decisions here, and the [existing end-to-end cases](TrailMap-Route-Workflow-E2E.md) for scenario IDs. Retain earlier GeoPDF behavior such as source orientation and location-aware recenter in the PDF adapter. For interactive maps, use the foreground navigation, gesture and restore rules below. Historical Phase 4 and R1 terminology describes the web prototype. R2 is the native map gate.

## 3. Architecture

```mermaid
flowchart LR
    S["Pinned OSM, 3DEP and PAD-US inputs"] --> B["Mac pack builder and validator"]
    B --> P["Versioned .trailmappack"]
    P --> I["Bundle/Files installer and pack repository"]
    I --> V["Immutable installed revision"]
    V --> M["MapLibre Native map surface"]
    V --> Q["Local search, coverage, route and terrain readers"]
    D["Route and draft repository"] --> U["SwiftUI Library, Create and Navigate"]
    M <--> U
    Q <--> U
    L["Core Location service"] --> U
    G["GeoPDF adapter"] <--> U
```

- **App composition** · `TrailMapApp` creates one dependency container and one scoped `AppCoordinator`. The coordinator owns tab selection, typed destinations, current camera intent and the one active presentation. A single published installed-pack snapshot drives Library, Create, Navigate and Settings. Views consume snapshots and send actions to their feature model.
- **Main thread** · SwiftUI feature models, `CLLocationManager`, and UIKit/MapLibre view and style mutations run on the main actor. Host `MLNMapView` via `UIViewRepresentable`. A coordinator consumes delegate events, reports readiness and forwards camera/tap intent. Apply overlay changes by revision after every successful style load, and tear down observers and leases when the surface leaves. PDFKit/legacy rendering remains a separate adapter. [UIViewRepresentable](https://developer.apple.com/documentation/swiftui/uiviewrepresentable)
- **Data work** · A `RegionPackRepository` actor serializes stage/activate/remove operations. A `RouteRepository` actor serializes saves, draft checkpoints and route imports. Each durable route stores its entire editable state in one physical `.trailmaproute` file. Per-pack routing, place and elevation readers open immutable files off the main actor. Limit concurrent jobs and cancel superseded work. Use bounded worker execution for blocking SQLite, hashing and extraction. Publish small Sendable snapshots across boundaries.
- **Map surface** · Start with MapLibre Native Swift package exact **7.1.0** as the spike candidate, product `MapLibre`, and record the resolved version in the project. Local PMTiles is the primary transport. Prove vector and any selected raster resources from absolute sandbox URLs, including offline glyphs and symbols. If PMTiles fails an essential gate, reproduce the fault and try MapLibre's local MBTiles support with the same fixture. Freeze one archive transport before producing the field pack. Use app-owned pack files and compiled styles. The first offline release uses no on-device HTTP server or warm renderer cache. [MapLibre Swift package](https://github.com/maplibre/maplibre-gl-native-distribution/blob/7.1.0/Package.swift), [MapLibre PMTiles](https://maplibre.org/maplibre-native/ios/latest/documentation/maplibre-native-for-ios/pmtiles/), [MapLibre local MBTiles](https://maplibre.org/flutter-maplibre-gl/advanced/mbtiles/)
- **Map state** · Use `MapSelection.region(id)` and `MapSelection.geoPDF(id)`. Camera and scene restore store stable IDs, WGS84 center, zoom and bearing for the interactive surface. Keep the PDF viewport model per existing record. In `updateUIView`, apply only changed configuration or a new camera command token. A GPS fix updates the location overlay, and it moves the camera only in follow mode. A stale style callback cannot reapply an older pack or route.
- **Backend** · Build deterministic files on the Mac with version-pinned data inputs and tools. iPhone renders and computes entirely from installed files. Later optional hosting serves a versioned catalog and immutable files, with `URLSession` background download plus the same staged installer. Routable graph and terrain access stay local during the hiking workflow. [Apple background downloads](https://developer.apple.com/documentation/foundation/downloading-files-in-the-background)

### Native product behavior

| Surface | Behavior |
| --- | --- |
| Library → Maps | Use `.searchable` and a Maps/Routes scope. Find installed pack names, trailheads, named features, GeoPDF names and decimal coordinates. A result shows its source and availability. Map preview offers **Create route here** and **Open in Navigate**. Library → Routes can import or share a single `.trailmaproute` file. Settings and Library share the same pack install state. |
| Create | Show **Resume draft** when a draft exists. Use a full-screen `NavigationStack` destination with route title and Save. Map occupies the available canvas. Keep compact compass, recenter and layers controls on its right, above the inspector. Initially expose distance, gain/loss and compact profile. Route detail opens the saved file for editing and can share the latest saved revision. Expand into Segments, Points and Pins. Use a single system sheet for supplementary layers or Save UI. Back saves the draft. Discard asks explicitly. |
| Navigate | Open a saved route at route overview or a chosen map at preview. **Follow my location** is the explicit transition to GPS follow. Pan exits follow and preserves the selected route. Recenter re-enters follow. On relaunch restore route and map/overview first, then enable location only when the foreground view requests it. An active route remains visible through map replacement, pack removal and location errors. |
| Settings → Offline maps | Show pack name, actual coverage, revision, source dates, bytes and capabilities. Offer Reinstall bundled Tahoe and Import map pack. Before removal show which routes lose coverage. The same route remains openable, editable where coverage permits and shareable after removal. |

Use SF Symbols, semantic SwiftUI text styles, system materials and the current charcoal/orange accents. Give controls at least 44 × 44 pt hit targets. Use native gestures, coordinate entry and accessible **Add point at map center** and **Move here** actions. Show visible text and distinct patterns for network, direct and unknown legs. Place attribution and map scale clear of the bottom inspector and safe areas. Target at least 60% unobscured vertical map area in portrait at standard text size, and use a smaller layout or Minimize action when accessibility text or landscape needs room. Default north-up for the interactive map. Keep the compass and allow deliberate rotation where the interaction mode supports it. Keep pitch at zero in the pilot. [Apple Maps HIG](https://developer.apple.com/design/human-interface-guidelines/maps), [Apple Sheets HIG](https://developer.apple.com/design/human-interface-guidelines/sheets), [Apple Accessibility HIG](https://developer.apple.com/design/human-interface-guidelines/accessibility)

**Layers and map inspection** · Include Topographic, Trails & Roads and Land Boundaries. The boundaries toggle offers the four PAD-US filters, and feature selection offers name, agency, designation, source date and recorded access where present. Probe shows coordinate and local point elevation, makes missing DEM data explicit and leaves route placement idle. Include six native pin types and independently named route pins. Use one active route profile with segment color and a map-linked chart cursor. Format elevation and distance with the saved units preference, defaulting to Imperial.

**Planner action precedence** · Default to Browse, then enable Add Points explicitly. Existing point hits select before any edit placement. Single tap on empty map adds in Add Points. Use single-tap failure dependency on a custom double-tap placement recognizer in this mode so a double tap produces one add, and disable the renderer's double-tap zoom there. Allow regular double-tap zoom in Browse. Drag, pinch and chart scrub never add points. Moving a point uses camera aim plus confirmation. Every entry point dispatches the same editor command. Undo/redo use recorded accepted state, and async work applies only to its matching draft, generation, leg and pack revision.

**Location** · Request When In Use only after a user invokes follow or recenter. Reuse the legacy location manager through a shared service so it has one authorization and lifetime owner. Start high-accuracy updates only when an active foreground map needs them. End continuous updates when leaving that session. Track authorization, precision, freshness and horizontal accuracy independently. For initial QA, mark fixes older than 15 s stale, reject invalid coordinates/negative accuracy and ignore timestamp regressions. Show an accuracy halo and coarse status for reduced accuracy. Treat poor fixes as approximate for the marker and hold automatic map switching. Use `@MainActor` on location lifetime and UI state. Address the existing delegate isolation warning when extracting the adapter, and verify delegate callbacks and scene transitions without relaxing concurrency checks for the whole target. Preserve true heading, magnetic heading and course as separate values. Existing supported routing/layers remain usable while location is denied, stale, reduced or outside coverage. The foreground GPS gate exercises view transitions, active/inactive scene changes and cold launch. [Apple location authorization](https://developer.apple.com/documentation/bundleresources/choosing-the-location-services-authorization-to-request), [Apple background location](https://developer.apple.com/documentation/corelocation/handling-location-updates-in-the-background)

**Coverage and camera** · Distinguish route map coverage, GPS availability and route accuracy. Evaluate full stored geometry through real tiles, including intermediate holes and intersections across packs. At GPS pack boundaries use the deterministic ranking, accuracy and consecutive-fix policy in the contracts. If coverage is absent, show **No offline map here** with a route line on a neutral covered/uncovered canvas when available, plus links to the route overview and Library. The screen reader gets equivalent status and route identity.

## 4. Ordered work packets for Luna 6

For Luna 6, start with I0 and I1, use the contracts to lock a single archive format, and work through I2–I5 before calling the first device milestone complete. Complete each packet through its normal app entry point. After each, record exact versions, files touched, commands, pass/fail/block results and artifact paths in a new report under `Tests/Reports/`. Link existing scenario IDs instead of copying their definitions. Use only app/test fixture paths in reports.

| Packet | Implement in order | Exit gate |
| --- | --- | --- |
| **I0 · Baseline** | Build the existing iOS target. Run the existing PDF viewer smoke and the fixture/JS checks below. Capture screenshots and commit or archive project-file state where versioning is available. Inspect `project.pbxproj` and the shared scheme for target membership. | Baseline recorded with the simulator OS, project/target and differences from the historic report. |
| **I1 · Renderer spike** | Add exact SwiftPM MapLibre dependency and one Debug entry using a tiny local **vector** archive with a path, a labeled point, an icon and coverage edges. Generate the same archive on the host under a path with spaces. Load the style from a validated local file. Prove pan, zoom, scale, label/sprite, path overlay, coverage edge and clean cold open. Capture both local source load and style failure events. | Fresh simulator and signed physical-device opens in airplane mode with Wi-Fi restored to off, cache unprimed. Capture local tile load, labels, absence of remote URLs, and time to first useful frame. Use a Debug fixture, then remove the temporary navigation entry or route it through the normal screen. |
| **I2 · Real map end to end** | Build the exact pilot rectangle and provenance lock. Emit versioned topo, relief, visual trails, PAD-US boundaries, coverage, terrain, graph and local search. Replace installer activation and wire shared inventory. Bundle the real pack in the development app and open it through Library and Navigate. Deliver the archive and manifest/size report as evidence. | `PACK-E2E-01` map, search and crash/rollback checks pass. Record real terrain and graph fixture results before closing the full R2 capability gate. Show a loaded and rotated physical map from a clean offline install, with the actual pack name and footprint. Verify Files import independently. |
| **I3 · Create and save** | Introduce the route model/repository and legacy reader first. Wire the full-screen planner and commands. Connect the graph and terrain, move shared junctions, add segment continuation, save/relaunch, route draft restore and direct-leg review. Persist one editable `.trailmaproute` bundle per committed route. Keep GeoPDF manual creation available through its existing path. | `IOS-E2E-01` passes with accepted geometry and live metrics while disconnected. VoiceOver can add at center, review and save. Verify stale-job rejection and failed save recovery. |
| **I4 · Navigate and transfer** | Persist selected route and camera intent. Add shared foreground location service, accuracy display and safe follow behavior. Use the same route overlay model for Browse and Navigate. Add coverage and missing-pack actions. Implement the focused web and iPhone import/export bridge for the same `.trailmaproute` format. | `OFFLINE-E2E-01` and `CROSS-E2E-01` pass. Test cold restart, single-file offline export, web → iPhone edit → web, map update/remove/reinstall, no-fix and route overlay transitions. |
| **I5 · Qualify** | Run physical position at a real outdoor location with the map open. Check representative battery, performance, elevation, storage and accessibility. Include an interrupted pack import and OS restore scenario. | Publish a reproducible report with signed build identifier, hardware/OS, exact pack revision and QA route. Mark physical and geographic cases blocked if required hardware, signing or source inputs are unavailable. A simulator GPS playback proves app logic. The physical test establishes device GPS behavior. |

Initial performance budgets are test targets. Aim for a useful rendered frame within 2 s after opening a warm pack and 4 s cold on the reference phone, a same-pack routed leg within 500 ms at p95 on the fixture, and a visible loading state for longer terrain jobs. Run pan/zoom with Instruments and sample memory while opening two revisions and during import. Record starting and peak resident memory, map and graph bytes, and median/p95 with sample count and cold/warm conditions. Tune with reproducible data and document any changed threshold before qualification.

### File and code map for implementation

| Area | Start from | Add or extract |
| --- | --- | --- |
| Composition and navigation | `TrailMap/TrailMapApp.swift` | `AppCoordinator` and dependency container, one typed region destination, later editor/Navigate screens. Add new Swift files to the existing Xcode target and preserve scheme/test target membership. |
| Map surface | `TrailMap/MapCanvas.swift`, `TrailMap/Geo.swift` | `TileMapSurface`, style compiler, shared overlay snapshot, pack lease. Keep PDF-specific projection in the PDF adapter. |
| Pack data | `TrailMap/OfflinePacks.swift`, `TrailMap/Info.plist`, `data-pipeline/` | Pack schema and validator, `RegionPackRepository`, import view model, UTType registration, read-only graph/place/elevation adapters. |
| Routes and sensors | `TrailMap/Library.swift` | `RouteRepository`, legacy Codable adapter, `PlannerStore`, routing/terrain/coverage services, reusable location source and test source. |
| Interchange and QA | `web/app.js`, `Tests/TrailMapUITests.swift`, `Tests/planner-workflow-audit.cjs` | Lossless v2 bundle adapter and v1 migration, a domain/contract test target when needed, and UI tests driving actual import/view/create/save. Keep GPX and JSON verification independent of live web data. |

### Commands and evidence

Run these from the workspace root. Use a new result bundle path for each Xcode test run. For devices, use Xcode's device list and the approved signing team. Record identifiers locally only when needed for reproducing a run.

```sh
python3 Tests/check_fixtures.py
node --check web/app.js
node Tests/planner-workflow-audit.cjs
node scripts/validate-map-release.mjs
xcodebuild -list -project TrailMap.xcodeproj
xcrun simctl list devices booted
xcodebuild -project TrailMap.xcodeproj -scheme TrailMap \
  -destination 'platform=iOS Simulator,name=iPhone 15 Pro,OS=26.5' \
  -resultBundlePath "/tmp/TrailMap-offline-$(date +%Y%m%d-%H%M%S).xcresult" \
  -only-testing:TrailMapUITests/TrailMapUITests/testViewerControlsAndSwitch test
```

For each offline gate, use a fresh sandbox or documented cache reset, then cold-open the installed local pack with Airplane Mode on and Wi-Fi off. Exercise a labeled feature and an area that has never been on screen. Collect timestamped OSLog signposts for import/activation, style loaded, useful map drawn, routing and profile. Inspect the fully resolved style for local-only resource URLs and use a network monitor on a separate connected-but-blocked run to detect accidental remote traffic. Physical screenshots should show the real map, labels, coverage and route. Capture with test locations and fixtures. Keep personal fixes, filenames and route coordinates out of routine logs.

## 5. Definition of done

The user can install the private development app and let it seed the bundled Tahoe map with Airplane Mode on and Wi-Fi off. They can pan and zoom through the full rectangle, inspect land boundaries and elevation, find a trailhead, create a multi-segment route, save, force-quit, reopen and edit the route, and open it in Navigate. Sharing creates one editable `.trailmaproute` document that opens on the phone and web. The phone shows the saved accepted geometry with foreground GPS when available. Removal and reinstalls update coverage while preserving route data. Existing GeoPDF users can still open and recenter their maps. Evidence covers device results and any separately scoped features. The detailed failure cases, formats and migration rules are in the [companion contracts](TrailMap-iOS-Offline-Contracts.md).
