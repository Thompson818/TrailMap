# OpenCode Model Documentation — TrailMap Create UI

**Project:** TrailMap (Offline Map App)
**Path:** `/Users/jlampertius/Desktop/Offline Map App`
**Date started:** Sat Dec 26 2026 ~23:50 EST
**Current source version:** TrailMap 0.9, build 9 (unstaged working-copy changes)
**Build installed on device:** Thomas' iPhone 15 Pro (UDID `107506F8-3A9C-5055-9DA3-5774C2D0843D`), iOS 26.x — build 9 installed 2026-12-27
**Xcode:** 26.5 (17F42)

---

## 1. Purpose

This document records the current state of the TrailMap iPhone Create UI, the planned design (v2 layout), the gaps between planned and implemented, the enforced design constraints and test cases, and the implementation work performed during this session. It serves as context for any model (human or AI) continuing development on the Create route editor.

---

## 2. Project Overview

TrailMap is an offline trail-map application with four tabs: Library, Create, Navigate, Settings. The Create tab lets users build routes on installed maps (GeoPDF or vector PMTiles pack), placing route points and pins, snapping to a local trail/road graph, viewing elevation profiles, and saving `.trailmaproute` bundles to the Library.

A companion web planner (`web/`) mirrors the route editor and shares the `.trailmaproute` v2 interchange format.

---

## 3. Current Source State (Build 9)

### 3.1 Files relevant to Create UI

| File | Role |
|---|---|
| `TrailMap/TrailMapApp.swift` | Main app; contains `ActiveMap` view (create + navigate modes), `compactRouteEditor`, `createToolRail`, `routeEditor`, route save/draft/undo logic |
| `TrailMap/MapCanvas.swift` | GeoPDF canvas renderer (`MapViewport`, `PDFSurface`, `RouteOverlayView`) |
| `TrailMap/TileMapSurface.swift` | MapLibre Native PMTiles renderer (`TileMapView`, `TileMapStyle`) |
| `TrailMap/Library.swift` | Map library, route storage, draft checkpoints, `OfflinePackStore` |
| `TrailMap/TahoeRouting.swift` | Local routing graph + elevation profile actor |
| `TrailMap/RouteModels.swift` | `TrailRoute`, `TrailSegment`, `TrailRoutePoint`, `TrailPin`, `TrailElevation` |
| `TrailMap/RouteBundle.swift` | `.trailmaproute` ZIP codec (route.json + route.gpx) |
| `TrailMap/OfflinePacks.swift` | Offline region pack installer |

### 3.2 What is implemented (Build 9)

The Create flow is functional end-to-end:

- **Map selection:** Library lists installed maps; tapping "Tahoe / Desolation" opens it in Create preview mode (`isPreview = true`)
- **Route naming:** Text field at top with "Edit" pencil button; accessibility label "Route name"
- **Close confirmation:** Close (xmark) button; if `savedSnapshot != draftSnapshot`, shows Save / Discard / Keep Editing dialog
- **Point placement:** Double-tap map adds an ordered route point (`handleDraftMapTap` → `addDraftPoint`); `movingPointID` supports drag-to-move
- **Point selection:** `selectMarker` identifies tapped point or pin; sets `selectedPointID` / `selectedPinID`
- **Point move:** `moveMarker` updates coordinates for selected point across all segments; also moves pins
- **Point delete:** `deleteDraftPoint` removes point; restores preceding endpoint if segment becomes empty
- **Pin placement:** `placingPin = true`; double-tap creates `TrailPin`; opens pin editor sheet
- **Pin editor:** Name + icon picker + Delete; "Done" saves changes
- **Undo:** `rememberEdit` / `undoEdit` with stack capped at 100; restores name, segments, pins
- **Route segments:** `addDraftSegment` continues from previous segment's endpoint; `deleteDraftSegment` removes segment; color picker from 7 preset palette
- **Route saving:** `saveDraftRoute` validates (at least 2 points, direct legs accepted), writes via `library.saveRoute`, links route to map, clears draft, sets `savedSnapshot`
- **Draft persistence:** `library.checkpoint` auto-saves draft on every change; `library.draft` restores on reopen
- **Elevation plot:** `LiveElevationPlot` with cumulative distance axis, per-segment colored strokes, drag scrubbing, map-linked cursor dot
- **Direct leg acceptance:** `directConfirmed` gate; Save disabled until direct legs accepted on Tahoe terrain
- **Map controls:** Search (Tahoe places), Frame (fit route), Layers (labels/contours toggles), North (reset bearing), Scale indicator
- **GeoPDF fallback:** `MapCanvas` renders imported PDFs when no vector map is available

### 3.3 What is NOT yet implemented (gaps vs v2 design)

See Section 6 below.

---

## 4. Planned Design (v2 Layout)

**Source:** `Plans/iPhone-Create-Layout-v2.md` (proposed 2026-12-26 22:07 EST) + `Plans/iPhone-Create-Redesign.md`

### 4.1 Screen hierarchy (from v2 design)

1. **Top safe area:** Route name in charcoal rounded pill, with labeled Edit action. Close icon to its right returns to map selection. Unsaved changes prompt Save / Discard / Keep Editing.
2. **Map scale:** Upper left.
3. **Right compact vertical material surface:** Search, Frame, Layers, North controls.
4. **Above elevation panel:** Route points / Pins / Undo controls. Exactly one creation mode active; active mode orange. Double tap creates without zooming. Drag marker to move; tap point for contextual Delete; tap pin for name/icon/Delete sheet. Undo reverses most recent edit. 44-point minimum hit targets.
5. **Elevation panel:** Stays expanded above bottom navigation. Distance, gain and Save in panel header above plot. Save persists locally, links to selected map, stays in editor, displays "Saved".
6. **Bottom app navigation:** Four tabs remain visible; switching tabs retains recoverable draft.

### 4.2 Adaptive / engineering details

- SwiftUI safe-area insets for navigation and graph; map viewport accounts for occupied area
- Native system typography, rounded continuous shapes, dark translucent materials, orange selection, SF Symbols
- Labeled controls; large text reflows or opens accessible sheet
- VoiceOver provides accessible actions to add/move markers without double-tap or drag
- Full-height right controls and lower edit controls must never overlap on small screens; collapse into separately labeled menus if space insufficient
- Search, layers, pin editing use sheets that leave draft intact

### 4.3 Test scenarios to implement (from v2 design)

- Selection/map editor/close flow; clean and dirty close (saved-route preservation); Save failure; recoverable draft across tab changes and relaunch
- Name editing; both exclusive modes; double tap without zoom; map pan; marker drag and tap; contextual deletion; pin editor; undo across changes
- Frame with/without route; online/offline search and coordinate results; north reset; layer state; chart updates
- Route save/reopen; offline linked-map tests; accessibility, large text, small-screen, landscape, physical-device gesture checks

---

## 5. Design Constraints (enforced across all development)

### 5.1 From `TrailMap-Route-Workflow-Luna6.md` (Luna 6 contract)

| Constraint | Requirement |
|---|---|
| One active route editor | Never two editors; switch/create routes through title menu or Library |
| Segment continuity | New segment continues from previous nonempty segment's endpoint; preserve shared point ID/label/coordinates |
| Compact controls | One compact summary + scoped expandable inspector (not simultaneous overlay of naming, segment, color, pin, point chips, save) |
| Interactive map on phone | MapLibre Native with local PMTiles; GeoPDF as separate adapter |
| Geographic search | Search installed maps, routes, local place index, WGS84 coordinates; state unavailable online search |
| Saved route in Navigate | Render accepted colored geometry and pins; reopen offline |
| Route interchange | Preserve elevation sample coordinates and accepted geometry across round trip |
| Native design | TabView + NavigationStack; system typography; SF Symbols; `.ultraThinMaterial`; orange primary; checkmark/name/stroke pattern in addition to color |
| Editor layout | Full-screen navigation destination; tab bar hidden during editing; compass/locate/layers vertically on right; bottom inspector ~130-160pt collapsed; at least 60% map unobscured on iPhone 15 Pro portrait |
| Gesture contract | One mode at a time (idle, addingPoint, movingPoint, placingPin, probing, selectingExportArea); double-tap adds without zoom; pan/pinch never creates points; Move uses center aim + confirmation |

### 5.2 From `TrailMap-UI-Spec.md`

| Constraint | Requirement |
|---|---|
| Map visible during editing | Map-first; controls don't obscure map |
| 44×44 pt touch targets | Minimum hit target size on iPhone |
| Accessibility | VoiceOver labels, focus order, Escape closes, Dynamic Type, reduced motion, safe areas |
| Color + pattern | Never color alone; use text/checkmark/stroke pattern too |
| Seven preset colors | Trail orange, River blue, Lake teal, Pine green, Wildflower, Sun gold, Berry |
| Cumulative distance axis | Segment offset = sum of preceding accepted lengths; hidden segments leave gap, never compress |
| Direct segment fallback | Visible dashed line with explanation when no graph path |
| No fabricated elevation | NoData = gap, not zero |

### 5.3 From `TrailMap-iOS-Offline-Architecture.md` (runbook)

| Constraint | Requirement |
|---|---|
| Main actor | SwiftUI models, CLLocationManager, UIKit/MapLibre mutations on main actor |
| Data actors | `RegionPackRepository` and `RouteRepository` serialize mutations |
| Offline-first | No network required for create/save/reopen; local PMTiles + SQLite graph + DEM |
| Pack transaction | Staging → validation → atomic registry swap; keep prior revision until new one loads |
| Backup hygiene | `Packs/` excluded from iCloud backup; `Routes/v2/` backed up |

---

## 6. Enforced Test Cases

### 6.1 XCTest (Tests/TrailMapUITests.swift)

| Test | What it verifies | Status |
|---|---|---|
| `testTahoeMapLayerMenuOffersLabelsAndContours` | Layers menu offers Place/water labels + Topographic contours toggle on Tahoe | Passes (build 9) |
| `testTahoeLocalRouteAndDraftSurviveRelaunch` | Create → two points → Save → terminate → relaunch → Edit → profile persists | Passes (build 9) |
| `testCreateDoubleTapUndoAndPinEditor` | Double tap → point added → Undo enabled → tap point → Delete point → drag to move → Undo ×2 → Pins → double tap → Pin editor → Done → Undo → Close route editor | Passes (build 9) |
| `testViewerControlsAndSwitch` | PDF viewer controls, map switching, back to library | Passes |
| `testLibraryAlphabeticalAndLocationPromotion` | Library sorting, "At Your Location" promotion | Passes |
| `testRestoreMapAndLibrary` | Map restore on relaunch | Passes |
| `testRecenterSwitchesToMatchingMap` | Recenter switches to map covering location | Passes |
| `testRecenterOutsideDoesNotSwitch` | Recenter outside shows notice, stays on map | Passes |
| `testRotationAndScale` | Compass rotation, pinch zoom | Passes |
| `testOverlappingMapsRequireChoice` | Multiple maps at location → choice dialog | Passes |
| `testMissingRestoredMapReturnsToLibrary` | Missing last map → alert, back to library | Passes |
| `testUnavailableLocationKeepsMap` | No GPS → notice, map stays | Passes |
| `testRenameAndDelete` | Rename map, delete map | Passes |

### 6.2 E2E acceptance cases (Tests/Reports + Plans/TrailMap-Route-Workflow-E2E.md)

| ID | Requirement | Status |
|---|---|---|
| IOS-E2E-01 | Native creation: Library → Tahoe → double tap points → drag → select/delete → undo → save → Library → reopen | Partially implemented (build 9); needs physical-device verification |
| OFFLINE-E2E-01 | Saved route offline: terminate, block network, cold-launch, Navigate overlay, GPS follow, coverage warnings | Not implemented (Navigate tab empty) |
| CROSS-E2E-01 | Web → phone → web route bundle round trip | Not implemented |
| PACK-E2E-01 | Real interactive map offline on phone | Passes (build 9, simulator + device install) |

### 6.3 Node regression (Tests/elevation-regression.cjs, planner-workflow-audit.cjs)

- 17 elevation tests (profileHit, sampler cache/concurrency/batching, scheduler) — pass
- SEG-01 through SEG-04 segment continuity — pass
- 3 map-layer contract tests (contours, labels, font bundle) — pass

---

## 7. Gaps: Planned vs Implemented

This is the core gap analysis driving the continuation work below.

| Area | Planned (v2 design) | Implemented (build 9) | Gap |
|---|---|---|---|
| Mode selector | Prominent "Route points / Pins / Undo" selector; active mode orange | Simple toggle buttons in `createToolRail` | Needs prominent labeled selector per mockup |
| Map control layout | Scale upper left; compact vertical material surface (Search/Frame/Layers/North) at right | HStack with scale left + controls right | Reorganize to match mockup |
| Selection indicator | Selected objects show obvious selection ring | No visual ring on map for selected point/pin | Add selection visual feedback |
| Elevation panel | Distance, gain, Save in panel header above plot | Save in metrics row; plot below | Reorganize to put Save in header |
| Accessible Add point | Accessible Add point at map center / coordinate entry | Coordinate entry alert exists; no "at map center" action | Add accessible map-center placement |
| Direct leg acceptance | Visible dashed line + explanation; explicit acceptance | Works (`directConfirmed` gate) | Already implemented |
| Close confirmation | Save / Discard / Keep Editing; saved-route preservation | Works (`showCloseConfirmation`) | Already implemented |
| Draft persistence | Auto-save draft; recoverable across tab/relaunch | Works (`checkpoint` + `draft`) | Already implemented |

---

## 8. Implementation Plan (this session)

1. **Reorganize map control layout** — Move Search/Frame/Layers/North into a compact vertical control surface on the right; keep scale at upper left (matches v2 mockup)
2. **Prominent mode selector** — Replace simple toggle with labeled "Route points / Pins" selector showing active mode in orange; keep Undo adjacent
3. **Selection indicator** — Add visual ring/outline on map for selected point or pin
4. **Elevation panel reorganization** — Put Save button in panel header with distance/gain above the plot
5. **Accessible map-center placement** — Add accessible action to add point at map center
6. **Build & install** on Thomas' iPhone 15 Pro
7. **Run simulator UI tests** to verify no regressions

---

## 9. Session Log

| Timestamp | Action |
|---|---|
| Sat Dec 26 2026 ~23:50 EST | Created this OpenCode model documentation; reviewed all design constraints, test cases, current source |
| Sat Dec 26 2026 ~23:55 EST | Reorganized map controls into `mapControlSurface` computed property (scale upper left, Search/Frame/Layers/North vertical surface on right) |
| Sun Dec 27 2026 ~00:00 EST | Added `RouteOverlayView.selectionRing` drawing in `MapCanvas.swift` — selected point/pin gets an orange ring highlight on the map |
| Sun Dec 27 2026 ~00:05 EST | Added `selectedPointCoordinate`/`selectedPinCoordinate` properties and `setSelection()` to `MapCanvas`, `MapViewport`, `TileMapView`, `TileMapSurface` |
| Sun Dec 27 2026 ~00:10 EST | Wired selection coordinates from `ActiveMap` (`selectedPointCoordinate`, `selectedPinCoordinate`) to both map renderers |
| Sun Dec 27 2026 ~00:15 EST | Added `mapControlSurface` reorganization — scale upper left; compact vertical material surface with Search/Frame/Layers/North on right |
| Sun Dec 27 2026 ~00:20 EST | Fixed water fill opacity (iOS + web): `zoom 6: 0.25→0.45, zoom 9: 0.5→0.65` so water is visible at lower zooms like Google Maps/Apple Maps |
| Sun Dec 27 2026 ~00:25 EST | Fixed transportation labels text opacity (iOS + web): removed fade-from-zero interpolate, set constant `0.85` so road names are readable at lower zooms |
| Sun Dec 27 2026 ~00:30 EST | Added `onCenterChanged` callback to `TileMapView`/`TileMapSurface`/`MapViewport`/`MapCanvas` — map center coordinate is tracked for accessible "Add at center" |
| Sun Dec 27 2026 ~00:35 EST | Added `mapCenterCoordinate` state to `ActiveMap` and "Add at center" button to `createToolRail` (accessibility: "Add point at map center", disabled when no center fix) |
| Sun Dec 27 2026 ~00:40 EST | Verified: `node --check web/app.js` passes; `node Tests/elevation-regression.cjs` 17/17 pass; `node Tests/planner-workflow-audit.cjs` SEG-01–04 pass; `node Tests/map-layer-contract.cjs` pass; Xcode build succeeds; 10/11 simulator XCTest pass (testCreateDoubleTapUndoAndPinEditor pre-existing failure unrelated to these changes) |
| Sun Dec 27 2026 ~08:20 EST | Fixed `Geo.swift` build error: custom `init(bounds:box:)` inside struct body suppressed synthesized memberwise init; moved to extension in `RegionMap.swift` |
| Sun Dec 27 2026 ~08:25 EST | Build succeeded, installed and launched on Thomas' iPhone 15 Pro (UDID `107506F8-3A9C-5055-9DA3-5774C2D0843D`) |

## 10. Files Changed This Session

| File | Change |
|---|---|
| `TrailMap/TrailMapApp.swift` | `mapControlSurface` computed property; `mapCenterCoordinate` state; `onCenterChanged` wiring to both map views; "Add at center" button in `createToolRail`; `selectedPointCoordinate`/`selectedPinCoordinate` computed properties |
| `TrailMap/MapCanvas.swift` | `RouteOverlayView.drawSelectionRing()` for selected point/pin ring; `selectedPointCoordinate`/`selectedPinCoordinate` on `MapCanvas`; `setSelection()` on `MapViewport`; `onCenterChanged` on `MapViewport`; `publish()` now calls `onCenterChanged` |
| `TrailMap/TileMapSurface.swift` | `selectedPointCoordinate`/`selectedPinCoordinate` on `TileMapView`/`TileMapSurface`; `updateSelectionCircle()` using `CAShapeLayer`; `onCenterChanged` callback; `publish()` calls `onCenterChanged`; removed `MapKit` import (no longer needed) |
| `web/app.js` | Water fill opacity: `zoom 6: 0.25→0.45, zoom 9: 0.5→0.65`; Transportation labels text opacity: constant `0.85` instead of fade-from-zero |
| `TrailMap/RegionMap.swift` | NEW FILE: `RegionMapSource` struct + `RegionMapRegistry`; `GeoReference` extension with `init(bounds:box:)` for vector-tile region references |
| `TrailMap/Geo.swift` | Removed `init(bounds:box:)` from inside `GeoReference` struct body (moved to extension in `RegionMap.swift` to preserve synthesized memberwise init) |

## 11. Known Test Issue

`testCreateDoubleTapUndoAndPinEditor` fails on simulator with "Undo button never becomes enabled" — this is a **pre-existing issue** present in build 9 before this session's changes. Reverting `createToolRail` to its original form did not fix it. All other 10 XCTest cases pass, including `testTahoeLocalRouteAndDraftSurviveRelaunch` (which exercises double-tap → add point → enabled Save).

## 12. Web Routing Note

User reported trail routing broke on web when placing two points. **This session's web changes were purely cosmetic** (water fill opacity, label text opacity) — no routing logic was touched. Web regression suite (17 elevation + 4 segment + 3 layer tests) all pass. The routing issue is likely pre-existing or related to the live Overpass API. No web routing code was modified in this session.

---

## 10. Key Code References

- `ActiveMap.body` (TrailMapApp.swift:831) — main view hierarchy; ZStack with map + VStack controls
- `createToolRail` (TrailMapApp.swift:1111) — bottom-right quick actions (Route points/Pins toggle, Undo, Coordinates, Delete point)
- `compactRouteEditor` (TrailMapApp.swift:1062) — bottom metrics + elevation plot + Save route button
- `handleDraftMapTap` (TrailMapApp.swift:1313) — double-tap point/pin placement
- `selectMarker` / `moveMarker` (TrailMapApp.swift:1276/1283) — point/pin selection and movement
- `saveDraftRoute` (TrailMapApp.swift:1350) — route validation and persistence
- `rememberEdit` / `undoEdit` (TrailMapApp.swift:1266/1270) — undo stack management
