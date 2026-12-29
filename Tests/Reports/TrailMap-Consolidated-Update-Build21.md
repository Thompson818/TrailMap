# TrailMap consolidated update: build 21

Signed iPhone Release artifact: `/tmp/TrailMapDD-consolidated-device/Build/Products/Release-iphoneos/TrailMap.app`. Version 0.9 (21). Not installed; the paired iPhone still reports build 20.

## Acceptance evidence

| Requirements | Integrated | Verification and gaps |
|---|---|---|
| PACK-01/02 | Glacier, Tahoe, and Yosemite resources ship together. | Verified 28 manifest-listed files by size and SHA-256 in the signed app. Each SQLite catalog passes validation and has 50 fully in-coverage routes. Older build 18 contained 15 each; the retained build-20 app already contains 50 each. |
| PACK-03/04 | Existing offline loading and custom-route storage are retained; no data migration or deletion. | The three route pickers and an in-place upgrade preserving existing user routes still need an airplane-mode iPhone check. No old installed pack was listed on the paired device. |
| ROUTE-01/02/03 | Open, pale chevrons based on the web reference. Vector zoom tiers progressively reveal more existing traversal anchors; GeoPDF uses screen-space spacing. | Renderer and contract checks pass; density, contrast, retraced sections, and trail-name legibility need a phone visual pass. |
| CREATE-01 through 06, UI-01 | Labeled editing controls, compact chart block, bottom Save, revised top row, shared disclosure, matching Frame Route icon. | A native QA run opened Create, then failed one rail measurement assertion. Build 21 includes the layout follow-up; no passing rerun or new screenshot. |
| 3D-01/02/03 | Create uses Navigate's terrain renderer for eligible packs, with edit markers and hit testing. Unsupported tilt is rejected before applying visible pitch. | The JS camera and edit bridge regression passes. XCUITest on the WebKit Create path timed out in accessibility queries; some retries never entered the test case. Live 3D interaction, selection, and edit alignment on iPhone remain unverified. GeoPDFs remain planar. |
| MAP-01 through 05 | Lighter Glacier shading; broader place/park label priority, later minor-water labels and stronger overview park boundaries. | Cartography contracts pass. Glacier's unranked water schema was one label-priority defect; the cause of the observed east/west relief difference is not confirmed. No new before/after screenshots were captured. |
| PERF-01/02/03 | Adaptive-mesh feasibility documented separately. No unvalidated production optimization enabled. | No mesh prototype, power measurements, or new production settings. Independent comparisons remain in the diagnostics suite. |
| DIAG-01 | Run All Tests sequences the control and three comparisons for the selected mode, with progress, cancellation, and individual report history. | Build and renderer checks only. No valid on-device suite results yet; the last reviewed build-19 reports were all invalid. |
| LIB-01/02, STORAGE-01/02/03 | Library groups routes under their map while retaining icons and leading disclosure. Storage sorts by reported bytes and shows a row-level confirmation after a swipe. | Build verified. The focused simulator run did not complete Library and Storage tests. Confirm cancellation and removal using a disposable map, not personal data. |
| SIZE-01, EGG-01 | Storage research and three proposals documented separately. | No new Easter egg behavior, pack format, or quality changes. |

## Changed implementation surfaces

- `TrailMap/TrailMapApp.swift`: Create, shared controls, Library and Storage UI.
- `TrailMap/TileMapSurface.swift`, `TrailMap/MapCanvas.swift`, `TrailMap/NavigationTerrainView.swift`, `TrailMap/navigation-terrain.js`, `web/src/services/cartography.js`: chevrons, cartography, terrain camera behavior and editing bridge. The separate desktop web checkout was not changed.
- `TrailMap/BatteryTest/BatteryTestDiagnosticsView.swift`: suite UI and sequencing; individual workload, report schema and scoring unchanged.
- `TrailMap.xcodeproj/project.pbxproj`, `TrailMap/Info.plist`: build version. `Tests/TrailMapUITests.swift`, `Tests/navigation-terrain-regression.js`, `Tests/map-layer-contract.cjs`, `Tests/web-built-regions.cjs`: coverage around the updated behavior.

Passed: simulator app build, renderer regression, 28 map/web contract checks, signed Release build, strict signature verification, and signed-payload catalog validation. Do not treat the focused UI timeouts as a pass or assume their cause was purely the test environment.
