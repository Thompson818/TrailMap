# TrailMap Navigate Single-Route Review

Review build: TrailMap **0.9 (15)**, installed in place on the paired iPhone 15 Pro. Device inventory confirms version `0.9`, bundle version `15`. No uninstall or data reset was performed.

This build replaces the build-14 multi-route overlay model with the requested single-active-route Navigate interface.

## Changes in this build

| Area | Change | Review note |
| --- | --- | --- |
| Single active route | Navigate now stores one `activeRouteID` (`navigateActiveRouteID`) instead of the old multi-route visibility set. Selecting another route replaces the overlay, route name, framing target, pins, and elevation content. | The old `navigateVisibleRouteIDs` selection is not migrated; upgrading clears prior multi-route checks. |
| Route picker | The bottom Route Block contains a route pill matching the map-pill styling. It lists only routes overlapping the current map, including partial overlap. There is no explicit “No route” row. | Empty maps show `No route selected` / `Select route`. |
| Route overlay and pins | Only the active route renders. Route pins, framing coordinates, and elevation data derive from that same route. Switching maps clears the route when it does not overlap the destination map. | Verify that no stale overlay remains after switching routes or maps. |
| Full-width map pill | The Navigate map pill spans the available width with horizontal margins and tail truncation for long names. Map controls are positioned below it. | Create keeps its narrower map picker. |
| Current location | The control uses `location.fill`, label `Current location`, and never switches maps. If GPS is unavailable it shows `GPS location is unavailable.`; if outside the map it shows `Your current location is not on the selected map.` | Physical-device GPS behavior still needs manual review. |
| Route frame | The control uses `arrow.up.left.and.arrow.down.right`, label `Frame route`, and is visually distinct from Current location. It frames only the active route and respects the expanded/collapsed Route Block bottom inset. | PDF and vector framing paths were both updated. |
| Route Block | A floating bottom block contains a drag handle, route picker, route name, and expandable elevation content. It is collapsed by default; vertical drags and the 44-pt toggle expand/collapse it. | Gestures inside the block do not pan/zoom the map. |
| Elevation graph | Expanded state reuses the existing `LiveElevationPlot`; collapsed state removes the graph rather than reserving blank space. Routes without valid elevation show `Elevation unavailable`. | Scrubbing now works on vector maps as well as PDF maps. |
| Persistence | The active route survives relaunch only while it still overlaps the restored map. Deleting an invalid route prunes the selection. | Non-overlapping map switches clear the active route. |
| Open in Navigate | Library still requires full route coverage. Opening a route activates it and requests framing. | Partially covered routes can still be selected from the Navigate picker. |
| Create tool | Shared changes are gated so Create route editing, point placement, elevation graph, and map picker behavior remain unchanged. | Full Create regression testing was not run. |
| Tests | Navigate UI tests were rewritten for the single-route model, Route Block, overlap filtering, persistence, and no-auto-switch location behavior. | Full UI suite was not run. |

## Reused components

- `LiveElevationPlot` for the expanded elevation graph.
- Existing route/library models and overlap calculations in `Library.swift`.
- Existing map picker/menu presentation and pill styling.
- Existing route overlay and pin rendering path, now driven by a single active route.
- Existing PDF/vector viewport framing path, extended with a dynamic bottom inset.

## Architectural changes

| Change | Reason |
| --- | --- |
| `MapLibrary.activeRouteID` persisted as `navigateActiveRouteID` | Gives Navigate one synchronized route selection without changing route files or Library storage. |
| Removed `navigateVisibleRouteIDs` at startup | Prevents stale build-14 multi-select state from influencing the new single-route UI. |
| `activeNavigationRoute` resolves only when the route overlaps the displayed map | Keeps route state, overlay, name, pins, elevation, and framing target synchronized. |
| `MapViewportCommands.frameRoute(_:bottomInset:)` | Lets framing avoid the expanded/collapsed Route Block without duplicating route geometry logic. |
| Navigate-only conditional layout in shared `ActiveMap` | `ActiveMap` still backs Create (`isPreview == true`) and Navigate (`isPreview == false`), so shared components had to preserve Create behavior. |

## Acceptance matrix

| ID | Expected result | Result |
| --- | --- | --- |
| NAV-01 | Route Block collapsed by default | Pass — automated UI tests |
| NAV-02 | Selected route appears on map | Implemented; selection state passed automated tests; rendered overlay still needs device review |
| NAV-03 | Second route replaces first | Implemented; automated route-selection test passed; visual replacement needs device review |
| NAV-04 | Map pill spans available width | Pass — automated geometry assertions |
| NAV-05 | Controls appear below map pill | Pass — automated geometry assertions |
| NAV-06 | Location and frame icons are distinct | Implemented; automated checks verify separate controls; visual review pending |
| NAV-07 | Swipe up expands Route Block and graph | Pass — automated UI test |
| NAV-08 | Swipe down collapses and hides graph | Pass — automated UI test |
| NAV-09 | Route change while expanded updates name/overlay/elevation | Pass for picker/elevation state; rendered overlay needs device review |
| NAV-10 | Route change while collapsed updates overlay/name | Pass for picker/state; rendered overlay needs device review |
| NAV-11 | Location inside selected map recenters | Manual pending — no positive in-map location UI test was run |
| NAV-12 | Location outside selected map shows notice | Pass — automated UI test |
| NAV-13 | Another installed map containing user does not auto-switch | Pass — automated UI test |
| NAV-14 | Frame Route frames selected route | Implemented; automated tests verify availability, framing pixels pending |
| NAV-15 | Exposed map remains pannable/zoomable in both states | Manual pending |
| NAV-16 | Route without elevation shows empty state | Pass — automated UI test |
| NAV-17 | Navigate works with no selected route | Pass — automated UI test |
| NAV-18 | Unavailable location does not crash or switch | Pass — automated UI test |
| NAV-19 | Supported screen sizes have no clipped UI | Manual pending |
| NAV-20 | Create route creation/elevation remains unaffected | Partial — compile and native checks passed; focused Create UI regression not run |

## Automated verification

| Check | Result |
| --- | --- |
| `python3 scripts/test-native.py fast` | Passed. Route-bundle and Tahoe routing host checks completed using cached binaries. |
| Simulator test build after corrective changes | `TEST BUILD SUCCEEDED`. |
| `testViewerControlsAndSwitch` | Passed in 81.3 s. Covered full-width map pill, controls below it, collapsed Route Block, no legacy Routes UI, no Choose map/Back controls, and direct map switching. |
| `testNavigateRouteVisibilityFilteringAndPersistence` | Passed in 132.6 s. Covered empty route state, overlap filtering, partial/crossing routes, single-route replacement, persistence across relaunch, and clearing when switching to a non-overlapping map. |
| `testRouteBlockExpandCollapseAndElevationStates` | Passed in 57.0 s, then passed again in 77.3 s for screenshot capture. Covered swipe expansion, elevation visibility, collapse hiding, route switching while expanded, no-elevation empty state, and stale-graph removal. |
| `testCurrentLocationDoesNotAutoSwitchToMatchingMap` | Passed in the 4-test location batch. |
| `testCurrentLocationOutsideDoesNotSwitch` | Passed in 15.8 s. |
| `testOverlappingMapsDoNotRequireChoice` | Passed in 49.9 s. |
| `testUnavailableLocationKeepsMap` | Passed in 16.4 s. |
| Signed iPhone build | `BUILD SUCCEEDED` with `CURRENT_PROJECT_VERSION=15`. |
| Device install | `devicectl` installed in place; device inventory confirms `0.9 (15)`. |
| Full UI suite | Not run. |

## Screenshots

- Collapsed Route Block: `Tests/Reports/navigate-route-block-collapsed.png`
- Expanded Route Block with elevation graph: `Tests/Reports/navigate-route-block-expanded.png`

## Manual review checklist

| Order | What to try | Expected result |
| --- | --- | --- |
| 1 | Open Navigate and select a route from the bottom pill. | Only that route appears; the route name updates in the pill. |
| 2 | Select a different route. | The first route disappears completely; no duplicate overlays, stale pins, or stale elevation remain. |
| 3 | Select no route by dismissing the picker. | The map remains usable and the Route Block still shows `No route selected`. |
| 4 | Drag the Route Block upward and downward. | Up expands the elevation graph; down collapses it without losing the selected route. |
| 5 | Expand the block, switch routes, and switch maps. | Name, overlay, graph, empty state, and framing target stay synchronized. |
| 6 | Tap Current location while on the selected map. | The map recenters without switching maps or changing the route. |
| 7 | Tap Current location while outside the selected map. | A temporary notice appears; map, route, and viewport remain appropriate. |
| 8 | Tap Frame route with the block collapsed and expanded. | The active route frames correctly and remains visible above the Route Block. |
| 9 | Pan/zoom the exposed map with the block collapsed and expanded. | Map gestures work normally and do not accidentally expand/collapse the block. |
| 10 | Repeat key checks on a vector map and a PDF map. | Behavior and elevation scrubbing are consistent across both renderers. |
| 11 | Rotate, use larger text, and try VoiceOver if available. | Pills, controls, and Route Block remain reachable and understandable. |
| 12 | Cold-launch offline and reopen Navigate. | Active-route persistence behaves correctly when the route still overlaps the restored map. |

## Known limitations

- Positive in-map GPS recentering was not exercised by the focused UI tests; verify NAV-11 manually.
- Route overlay pixels and multi-state visual replacement were not screenshot-diffed; verify NAV-02/03/09/10 visually.
- Screen-size and Dynamic Type coverage is manual only.
- The full UI suite was not run.
- `openSavedRouteInNavigate` still requires full route coverage by an installed map; this pre-existing rule was intentionally unchanged.
- If no installed map overlaps a saved route, it does not appear in the Navigate route picker.
- Existing actor-isolation warnings remain and are unrelated to this batch.

## Rollback boundary

Pre-change snapshots are in `.trailmap-review/pre-navigation-single-route/`:

- `TrailMapApp.swift` → restore to `TrailMap/TrailMapApp.swift`
- `Library.swift` → restore to `TrailMap/Library.swift`
- `MapCanvas.swift` → restore to `TrailMap/MapCanvas.swift`
- `TileMapSurface.swift` → restore to `TrailMap/TileMapSurface.swift`
- `TrailMapUITests.swift` → restore to `Tests/TrailMapUITests.swift`

Those snapshots represent the build-14 multi-route implementation. Restoring them would undo this single-route batch. Diff before restoring if any later unrelated edits exist, then rebuild and install in place.
