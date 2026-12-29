# TrailMap iOS follow-up: build 22

Signed Release artifact: `/tmp/TrailMapDD-followup22-device/Build/Products/Release-iphoneos/TrailMap.app`, version 0.9 (22). This build was not installed on the physical iPhone. Build 21 was previously installed and verified; CoreDevice reported the phone unavailable during this follow-up's acceptance pass.

## Changes and acceptance

| Area | Implemented | Evidence and limits |
|---|---|---|
| Battery Test | Preserve a full measured phase after bounded schedule delays and suppress misleading partial control repeat spread; no production power switch changed. | Twelve phone reports retrieved first; none valid. Host timing/cancellation smoke checks pass. A fresh phone suite is required. See `TrailMap-Followup-Battery-and-Workflow.md`. |
| Library | Flat rows with separators, retained region icons and leading disclosure, no per-map cards or repeated status text. Search, grouping, map/route management and sorting are retained. | Focused Library test passed. Before: `/tmp/trailmap20-library-before.png` (simulator build 20, not build 21). After: `/tmp/trailmap22-library-after.png` (installed simulator build 22). |
| Create and Navigate | Full-width map selector with separate Close target in Create. Shared tools align consistently by orientation. Terrain mode toggle sits above the bottom panel, and the shared compact elevation control opens the existing full chart. Save uses a system icon with text when space permits. | Focused Create test passed via the native QA path. It caught two issues: the parent accessibility identifier overrode the child controls, and the width preference did not fire. Build 22 uses child IDs and measures the layout directly. Installed phone appearance, production WebKit editing and tilt are not verified. |
| Chevrons | Retained the open outline glyph; increased linear size 30% in the two vector renderers and GeoPDF drawing without changing route direction geometry or density. | Geometry and renderer tests cover direction behavior; device legibility still needs a visual check. |
| Geographic labels | Pack-title overview label and progressively revealed major, intermediate and local features. | Calculated 5/10/20-mile target scales for the three packs fall inside the overview label's zoom band. Appearance depends on viewport, user layers, source tiles and symbol collisions. No change can alter baked GeoPDF text. |
| Storage | Downloaded packs and storage-owner rows show name and file size, descending by size. Removal remains a separate action with a row-level confirmation. | Focused Settings/Storage push-navigation test passed. The exported screenshot is Settings, not the pack list. Manual acceptance still needs a cancellable removal test using a disposable pack. |
| Pack compatibility | Manifest-based sources provide names, coverage, zooms, style profile and optional artifact paths. Built-in sources and imported sources share the resolver. Legacy installed pack references keep their identities. | Verified 28 manifest-listed files and 150 in-coverage routes in the signed bundle; producer instructions are in `data-pipeline/NEW-MAP-RUNBOOK.md`. |

## Pack boundaries

The iOS renderers no longer need a new case for every new region or guessed sidecar filenames. The supported version-1 pack manifest and known schema/relief profiles are a constrained contract, not arbitrary MapLibre style execution. A legacy lookup remains for the two older hydro packs without profile metadata; it does not apply to new IDs. Bundled Library identities and region icons stay compatible, and Battery Test intentionally keeps its fixed Yosemite workload. Routing/elevation still use documented canonical filenames. Maps without optional terrain, routes or search data degrade to the supported features. Unknown base tile schemas are rejected rather than rendering a misleading map. The browser planner still has a curated registry; the shared cartography function accepts the profiles, but the browser does not import version-1 packs yet.

The host smoke used the production ZIP installer in an isolated directory to import and reopen `qa-new-pack-22`. It resolved the newly named base, DEM and cartography files, selected the manifest's soft relief, and left the omitted optional catalogs disabled. The test also resolved all three existing packs and checked the legacy profile fallback. This demonstrates import and source discovery, not physical rendering of the new pack.

## Verification

- Three focused simulator UI tests passed: Create elevation/editing controls (35.9 s), Library grouping (31.0 s), and Settings/Storage navigation (46.6 s). The renderer regression and all 28 map/web contract tests passed.
- The final Release build and strict code signing verification passed. No new multi-scale device screenshots, true 3D editing acceptance, or offline test on the physical phone.
- Cold dual-architecture simulator build-for-testing was interrupted after roughly six minutes. With `ONLY_ACTIVE_ARCH=YES`, the x86_64-only build-for-testing completed in 352.63 s. The stopped baseline does not give a valid percentage improvement. See `TrailMap-Followup-Battery-and-Workflow.md` for comparable completed host timings.

## Changed implementation surfaces

- `TrailMapApp.swift`, `OfflinePacks.swift`: Library, Storage, Downloads, toolbar, elevation and Save UI.
- `TileMapSurface.swift`, `NavigationTerrainView.swift`, `MapCanvas.swift`, `navigation-terrain.js`, `web/src/services/cartography.js`: shared profile use, overview labels, and chevrons.
- `RegionMap.swift`, `OfflinePacks.swift`, `Library.swift`, `TahoeRouting.swift`, bundled `manifest.json` files: role-based resolution and compatibility. No tile files regenerated.
- `TrailMap/BatteryTest/BatteryTestRunEngine.swift`, `BatteryTestModel.swift`, `BatteryTestReport.swift`, `Tests/BatteryTestCoreSmoke.swift`: run timing, versioning, summary and tests.
- `scripts/test-native.py` and three host smoke entrypoints: shared module compile cache, focused checks, active simulator architecture for rapid UI lanes.
- `Tests/MapPackSourceSmoke.swift`, `Tests/map-layer-contract.cjs`, `Tests/web-built-regions.cjs`, `data-pipeline/NEW-MAP-RUNBOOK.md`, Xcode version settings: import verification, contract checks and documentation.
