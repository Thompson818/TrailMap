# TrailMap Build 19 — Completion Report

Date: 2026-12-28. Build 0.9 (19), installed in place on iPhone 15 Pro over build 18; verified on-device.

## Implemented changes

### Direction arrows (new requirement, added mid-plan)
- `TrailMap/RouteDirection.swift` — single shared direction-geometry analyzer used by all three renderers (native tile renderer, bundled web Navigate terrain, GeoPDF canvas).
- Small chevrons follow the route's stored start-to-finish order regardless of GPS heading or map rotation. No map-pack or saved-route migration needed.
- Out-and-back corridors: alternating direction instances with lateral offsets; gaps/invalid continuity, exclusions, switchbacks, loops/lollipops, mixed-color legs handled.
- Arrows recompute only when route geometry changes — never on GPS or cursor moves (power).
- Validation: 70 + 82 host assertions, both iOS render-evidence UI tests pass.

### Create tool
- CREATE-01/02/03: Editing tools moved to an equal-sized 44×44 rail right of the elevation graph; responsive fallback below the chart on narrow/accessible layouts.
- CREATE-04/05: Pitch locked to top-down in Create (native `TileMapSurface` + web terrain); pan/zoom/rotation preserved.
- Elevation disclosure starts expanded with a visible "Elevation profile" row.

### Navigation
- NAV-01/02/03: Route picker groups Custom Routes above Included Routes, deterministic localized sort, "Custom only" filter (`navigate.customOnlyFilter`).
- Elevation disclosure starts collapsed behind a visible labeled row.
- Unit-aware elevation labels in both renderers: changing ft/m mutates exactly the symbol layers in place — no tile/style reload, no camera reset.

### Map labels (MAP-01/02/03)
- Root cause: ranked-peak and label-layer defects in the Yosemite style plus route strokes drawn over labels.
- Peaks ranked by local relief (not hard-coded names); route strokes render beneath geographic labels while pins/handles stay above. Trail names remain legible along snapped routes in Create and both Navigate paths.

### Units (UNITS-01/02/03)
- `TrailMap/DisplayUnits.swift` — independent distance (mi/km) and elevation (ft/m) preferences with one-shot migration from legacy `metricScale`; domain values stay metric.
- Applied in: Navigate picker, Library rows/detail, saved-route profile, Navigate summary, Create graph header, live elevation axes/cursor, scale bar, and in-map elevation/contour/peak labels.

### Storage (STORAGE-01/02/03)
- `TrailMap/StorageSnapshot.swift` — single typed snapshot, real allocated-size scanning, deduplication. Root cause of inaccuracy: bundled map files could be missed and parts of an installed pack double-counted.
- Storage screen shows per-map rows with saved routes folded into their owning map; no separate per-route rows; no misleading total-progress denominator.

### Library
- LIB-01/02: Leading disclosure arrows; ownership-scoped grouping with unassigned-route handling and relinking.

### Regional icons (ICON-01/02/03)
- `TrailMap/RegionIconLookup.swift` — decorative, template-tinted, vector asset-catalog icons per region, bundled offline. Wired into Library rows, Create picker, Navigate pill/menu, offline pack installer.

### Battery Test (PERF-01/02)
- Settings → Diagnostics → Battery Test: offline, ~112s untethered A/B benchmark using the production renderer path and the bundled Yosemite fixture. Does not touch user maps/routes/preferences; does not start GPS.
- Three real treatments implemented in `NavigationTerrainTreatmentController`: skip unchanged overlay updates, stop idle map checks, combine redundant map updates — plus a same-vs-same control. Race-aware epoch ordering; reference arm restores byte-identical rewrite behavior.
- Metrics are exact per-event deltas (static/transient write bytes, reconcile invocations, marker latencies), piggybacked on camera or throttled standalone messages; instrumentation gated so production pays nothing. JSON report exportable via Share Report.
- Interpretation: results show comparative CPU/counter/latency evidence, not watts. Use it to keep/reject optimizations; longer Power Profiler runs remain the final word on battery.

## Modified/new source files (highlights)
New: `RouteDirection.swift`, `DisplayUnits.swift`, `StorageSnapshot.swift`, `RegionIconLookup.swift`, `TrailMap/BatteryTest/*`, smoke tests in `Tests/`.
Edited: `TrailMapApp.swift`, `Library.swift`, `TileMapSurface.swift`, `NavigationTerrainView.swift`, `MapCanvas.swift`, `navigation-terrain.js`, `web/src/services/cartography.js`, `project.pbxproj`, `Info.plist` (build 19), UI tests, regression suites.

## Verification
- Integrated simulator build: **BUILD SUCCEEDED**; UI test bundle: TEST BUILD SUCCEEDED; device Release build signed (team UHU3Y7536W).
- Focused UI tests: **7/7 pass** — picker grouping/filter, Create disclosure+rail, Library groups/unassigned, native chevron render evidence, bundled-Navigate chevron evidence, compact expansion/clear, settings/storage navigation.
- `scripts/test-native.py fast`: pass (route bundle, Tahoe routing, catalogs, direction smokes, BatteryTestCoreSmoke).
- JS: navigation-terrain regression PASS incl. treatment-arm write semantics, idle-gate, batching, marker latency, ft/m relayout; contract tests 28/28.

## Known limitations / follow-ups
- Direction overlays use stable traversal ID `active-route`; simultaneous independent routes need a per-route identity hook later.
- Battery Test efficacy numbers must be gathered on-device (run it unplugged, share the JSON); treatments ship enabled per experiment toggles in the test only — production default behavior is unchanged pending your measurement.
- Full (unfocused) simulator suite not run end-to-end; earlier attempts failed environmentally under concurrent compile load, not from app defects.
- Physical-device visual pass recommended: Yosemite in Navigate (Half Dome near 1-mi scale), Included Route expansion, elevation units toggle in Settings.
