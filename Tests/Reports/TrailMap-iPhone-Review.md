# iPhone Review Checklist

Review build: TrailMap **0.9 (14)**, installed in place on the paired iPhone 15 Pro. No uninstall or data reset was performed.

This build implements the Navigate map/route-header redesign. Use disposable routes for review; do not delete personal routes or map packs. Routes remain read-only in Navigate.

## Changes in this build

| Area | Exact change | Review note |
| --- | --- | --- |
| Navigate header | Removed the Navigate **Back** button and plain map-title header. The top control is now a compact pill containing the map icon and active map name, with an adjacent icon-only route pill. | Check balance, truncation, and reachability in portrait, landscape, and larger text sizes. |
| Map switching | Tapping the map pill opens the installed-map picker and switches maps directly in Navigate. The separate filing-cabinet **Choose map** control was removed. | This is now the only map-switching path in Navigate. |
| Route picker | Tapping the route icon opens a native medium/large bottom sheet listing saved routes that overlap the active map. It has an empty state when no routes overlap. | The sheet intentionally leaves map context visible. |
| Multiple routes | Routes are independently checked/unchecked. Every checked route renders as an equal overlay; there is no primary route. Route pins follow their route's visibility. | Verify that colors remain distinguishable when several routes are visible. |
| Partial overlap | Routes with any overlap are listed, including a route whose line crosses the map even when both endpoints are outside it. Partially covered routes are labeled **Extends beyond this map**. | This is broader than the old full-coverage-only behavior. |
| Route visibility persistence | Checked route IDs are stored per device in UserDefaults and survive relaunch. Visibility is global by route ID rather than stored separately for each map. Deleted/missing routes are pruned. | New routes default to hidden unless opened in Navigate or manually checked. |
| Frame Route | **Frame Route** frames the union of all visible route geometry and pins. Automatic framing happens only when a route is opened in Navigate or newly made visible; it does not reframe on every map open, pan, or relaunch. | Unchecking a route does not currently reframe the remaining routes. |
| Open in Navigate | The Library action still requires full map coverage, but now ensures that route is checked without unchecking other routes. | Partially covered routes can still be enabled manually from the Navigate sheet. |
| Restore behavior | Because Back was removed, launch restore is tab-driven: showing Library makes the next cold start open Library; showing a map in Navigate makes it restore that map. | Review whether this feels natural after switching tabs. |
| Accessibility | The map pill and route pill have identifiers/labels; the route pill exposes counts such as `1 shown`. Route rows expose `Shown`/`Hidden`, selected state, action hints, and metadata. Rows are at least 44 pt high. | VoiceOver review is still manual. |
| Test harness | Added a Debug-only `-seed-navigation-routes` fixture with overlapping, partial, crossing, and outside routes. It requires an explicit launch argument. | This fixture does not appear in normal use. |

## Manual review pass

| Order | What to try | Expected result |
| --- | --- | --- |
| 1 | Open **Navigate** with Tahoe or Glacier. | The old Back/title header and separate **Choose map** control are gone. The map-name pill and route-icon pill are legible and do not collide with scale or map controls. |
| 2 | Tap the map-name pill and switch between two installed maps. | The map changes in place. You are not sent back to Library. The same route-icon pill remains available. |
| 3 | On a map with no saved routes, tap the route icon. | The Routes sheet says there are no routes on this map and does not show unrelated routes. |
| 4 | On Tahoe, tap the route icon. | All routes overlapping the map appear. A partially covered route is marked **Extends beyond this map**. |
| 5 | Check two routes. | Both render as equal overlays. Pins appear only for checked routes. The icon-only pill does not visually add a count; its accessibility value changes, for example to `2 shown`. |
| 6 | Newly check a route. | The camera frames that route once. Subsequent pans, map opens, and relaunches should not keep resetting your viewport. |
| 7 | Tap **Frame Route** with multiple routes checked. | The camera frames the combined route geometry and pins, not just one route. |
| 8 | Uncheck one route, force-quit, and relaunch. | The unchecked route remains hidden and the checked route remains visible. |
| 9 | Open a saved route from **Library > Open in Navigate**. | That route becomes checked and frames once; other already checked routes are not unchecked. No Create/editing controls appear. |
| 10 | Switch away to a map that a checked route does not overlap, then switch back. | The route is hidden on the non-overlapping map because it is not applicable, but its checked state returns when you switch back. |
| 11 | Repeat on both a vector region and a PDF map. | Behavior is consistent across the two renderers. |
| 12 | Rotate to landscape and increase Dynamic Type. | Long map names may truncate, but both pills remain usable and the Routes sheet remains readable. Note any severe truncation. |
| 13 | If available, use VoiceOver. | The map pill, route pill, row state (`Shown`/`Hidden`), and route metadata are understandable. |
| 14 | Cold-launch in airplane mode with Wi-Fi off and repeat the core checks. | Route overlays and visibility persistence work offline. |

## Verification performed

| Check | Result | Limitation |
| --- | --- | --- |
| `python3 scripts/test-native.py fast` | Passed. Route-bundle check: **0.1 s**. Tahoe routing check: **0.6 s**, including mixed intent, missing-data, disconnected-trail, and warm-cache cases. | Host checks do not exercise SwiftUI rendering or the new Navigate coverage code. |
| Simulator compilation and targeted route UI test | **TEST SUCCEEDED**. `testNavigateRouteVisibilityFilteringAndPersistence` passed in **89.7 s** on the disposable iPhone 15 Pro simulator. | One targeted test, not the full suite. |
| What the passing route test covered | Empty route state on a non-overlapping map; direct map-pill switch; overlapping route list; exclusion of an outside route; inclusion of a route whose segment crosses the map with both endpoints outside; two independently checked routes; route-count value; Frame Route availability; unchecking; and persistence across terminate/relaunch. | It does not assert rendered pixels or multi-route color legibility. |
| Navigate chrome smoke test | `testViewerControlsAndSwitch` passed earlier in **62.5 s**: no Back/Choose-map control, route-control size, empty Routes sheet, and direct switching through the map pill. | It ran before the final crossing-coverage and test-fixture refinement; the final route test re-exercised the same Navigate controls. |
| Simulator visual inspection | A screenshot during the route test showed the medium Routes sheet, checked row state, partial-route metadata, route pin, and auto-framed route overlay. | Visual inspection by the agent is not a substitute for device review. |
| Signed iPhone build | `xcodebuild` finished with **BUILD SUCCEEDED** for the paired iPhone destination, using `CURRENT_PROJECT_VERSION=14`. | Existing actor-isolation warnings remain; they are not new in this batch. |
| Device install | `devicectl` installed the final app in place. Device inventory confirms TrailMap version **0.9**, bundle build **14**. | The agent did not manually exercise the app on the physical phone. |
| Echo Lake end-to-end UI test | **Did not pass.** It failed before route creation because the Tahoe vector QA map probe never reached its `ready` camera/render state. Cold and warm attempts failed at that same pre-route step. | This is currently a test/render-readiness issue to investigate separately; it did not exercise or falsify the Navigate route-visibility behavior. |
| Full UI suite | **Not run.** | Simulator instability and the slow serial suite remain reasons to use focused lanes first. |

## Rollback boundary

These snapshots represent the state after the build-12 UI cleanup but before this Navigate route-visibility redesign:

- `.trailmap-review/pre-navigate-routes/TrailMap/TrailMapApp.swift`
- `.trailmap-review/pre-navigate-routes/TrailMap/Library.swift`
- `.trailmap-review/pre-navigate-routes/TrailMap/RouteModels.swift`
- `.trailmap-review/pre-navigate-routes/Tests/TrailMapUITests.swift`

The meaningful rollback files are `TrailMapApp.swift`, `Library.swift`, and `TrailMapUITests.swift`; `RouteModels.swift` was captured for completeness. Restoring them would undo this Navigate batch while preserving the earlier build-12 UI cleanup. Do not restore them wholesale if newer unrelated edits have been made; diff first. Rebuild and install in place after any rollback.

## Known limitations and follow-ups

- The full UI suite has not been run on this batch.
- The Tahoe/Echo Lake QA map-probe readiness failure needs a separate test-infrastructure fix before the named Echo Lake journey can serve as a release gate.
- Route visibility defaults to hidden for existing/new routes unless the route is manually checked or opened in Navigate. Confirm this is the desired product behavior.
- Visibility is global by route ID, not a separate selection per map.
- Unchecking a route does not reframe the camera around the remaining visible routes.
- The map pill has a fixed maximum width and can truncate long names at large text sizes.
- There is no bulk show/hide action in the Routes sheet.
- Physical-device offline, landscape, Dynamic Type, and VoiceOver behavior remain manual review items.
