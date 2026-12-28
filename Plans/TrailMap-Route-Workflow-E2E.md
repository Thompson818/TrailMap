# TrailMap map → create → save → offline Navigate acceptance cases

> **Current native acceptance.** Apply the [iPhone offline runbook](TrailMap-iOS-Offline-Architecture.md) and [qualification fixtures](TrailMap-iOS-Offline-Contracts.md#4-qualification-fixtures-and-failure-table). Run PACK-E2E-01 with the bundled real Tahoe pack on first launch offline. Run CROSS-E2E-01 with the single `.trailmaproute` bundle and include an iPhone edit before export. Legacy standalone v1 JSON is a compatibility fixture.

These are executable acceptance specifications for Luna 6 to implement in Playwright (Chromium and WebKit) and XCUITest. They are not claims of passing future functionality. The current command-level audit is `node Tests/planner-workflow-audit.cjs`; its four continuation checks pass at this review. Existing XCTest viewer cases do not cover the new journey.

## Deterministic data and setup

Build and check in a small, licensed, immutable Tahoe fixture with actual trails/topo, a connected trail junction, a disconnected spur, local place names and known terrain. A small synthetic graph/DEM is a separate arithmetic fixture, never represented to the user as real Tahoe. Full Tahoe/Desolation is a separate measured package, not required to download for every CI job. Manifest includes exact source revisions, area polygon/tile mask, zoom range, artifacts, bytes and SHA256. Hash all fixture artifacts. Pin clocks, camera, fonts and initial state for image comparisons.

The graph fixture has known control points A → B → C and an unavailable connection C → D. Store expected accepted edge IDs, geometry and lengths in a reference JSON computed independently of the app under test. Route 1 has segment Approach (A→B), segment Ridge (shared B→C), pin Camp. B is the same point ID/order across its two segment references. DEM fixture [100,110,105,120] m with zero smoothing/threshold yields +25 m/−5 m; a separate production-policy fixture records smoothed expected totals. Include a NoData run, a shared endpoint and a route crossing two nonrectangular coverage masks with both endpoints outside the first mask.

Use an isolated web origin/storage profile and an isolated simulator app container. Never reset personal phone data. Device testing imports uniquely named QA packs/routes and removes them only through an explicitly disposable QA scope. Fixtures must be usable without Overpass, USGS, a CDN or any remote geocoder. Record actual source service failures separately in exploratory testing.

## WEB-E2E-01 — find, build a continuous route, save, reopen

Precondition: clean isolated storage, Tahoe fixture catalog available locally; API calls intercepted to fixed fixture artifacts.

1. Open Library/Find, search “Tahoe”, choose the installed region and search a known indexed trailhead. Verify result map/availability and camera. Search has not created a point.
2. Choose Create route here, then Start here. Verify exactly one planner document title and Save action, one point A, Imperial defaults, and no second route library/editor in the inspector.
3. Double-click B. Verify one new point, no zoom delta, accepted A→B trail geometry (not the straight chord), expected distance within 1% or 1 m, whichever is larger, and a completed terrain status with fixture gain/loss.
4. Add segment. Assert segment 2 begins at B with identical point ID, order, name and coordinates; adding the segment adds zero distance and zero gain. Its default color differs. The global point table has no duplicate junction row.
5. Double-click C. Assert only one added point; its order is next allocated number. Segment 2 geometry starts at B. Total length is length(A→B)+length(B→C), not length(A→B)+length(A→C). The second profile begins at the first segment's terminal chainage. Check profile selector data and a screenshot; a screenshot alone cannot prove distance arithmetic.
6. Hide Approach by its name/number. Its map/profile disappears but distance, gain and the Ridge x-offset remain unchanged. Unhide. Select Ridge for editing using its Edit control, independent of visibility.
7. Move B using its contextual Move control. Pan without committing; assert B is unchanged until Move here. Confirm and assert both adjacent geometries update and both old profile cache keys become stale. Undo restores B and accepted geometry. Delete an unshared extra point and undo it.
8. Add a campsite pin. Enter Browse and click elsewhere; assert no point or pin is created and no info popup appears. Enable Probe, copy coordinates and verify latitude/longitude text; exit Probe.
9. Save as “Tahoe QA ridge”, verify full offline coverage and a local route ID, close/reopen browser storage session, and reopen the saved route. Compare names, segment colors/order, points, accepted geometry, profiles and pins to the saved snapshot.
10. Export the v2 .trailmaproute bundle and standalone GPX. Inspect route.json inside the bundle. Validate JSON schema and exact semantic values, including optional profile coordinates and visibility. Parse GPX independently: accepted geometry and elevations, segment boundaries and pin waypoints exist; warn about unsupported styling. Verify point editing markers are excluded from a separate GeoPDF export.

Pass: all assertions hold with no application errors; browser trace, screenshot and exported files retained. Also run keyboard-only point creation and chart cursor checks.

## PACK-E2E-01 — real interactive map on the phone

1. Build a signed app pinned to the tested MapLibre SDK and copy/import the exact Tahoe QA pack by local transfer. Installer shows real bytes, bounds, revision and component capabilities.
2. Cold-launch with all app network requests blocked. On a physical iPhone additionally enable airplane mode and disable Wi-Fi manually. Do not mistake simulator fixture mode for evidence of device offline behavior.
3. Find Tahoe and open it. Verify known trail label, landmark, local topo detail and boundary if installed at low and high supported zooms. Pan to four extent edges and inspect tile presence. Style/glyphs/sprites must all be local. Assert no tile/source network requests in instrumented test mode; inspect device network evidence separately.
4. Add A→B. Accepted line follows the expected trail; distance and local DEM profile are available without any external service call.
5. Repeat install: no duplicate region/storage inflation. Interrupt update, corrupt an artifact and simulate insufficient disk. Previous revision remains openable and no partial revision is activated. Reinstall terrain/boundaries independently and verify capability changes.

Pass: physical device evidence plus manifest/checksum report and recorded actual map pixels/route outputs. An installed list row, blank map or PDF screenshot fails this case.

## IOS-E2E-01 — native creation with live metrics

Precondition: PACK-E2E-01 passed, clean isolated QA route namespace, deterministic location or location denied (search must still work).

1. Library search → installed Tahoe → place preview → Create route here. Map/camera are carried into the editor. Start here inserts A only when requested.
2. Confirm collapsed inspector, one active route title, Save and compact distance/gain summary. Capture the accessibility tree and screenshot. At default type, unobscured map area is at least 60% of usable content height on iPhone 15 Pro portrait. All tap targets are at least 44×44 pt.
3. Tap B once: one point, accepted trail geometry and live distance. Wait on semantic routing/terrain status, never a fixed sleep. Gain/loss match fixture policy. Pan/pinch creates zero points. Double-tap adds once and does not zoom during editing.
4. Expand inspector > Segments > Add segment. New segment reuses B and chooses a different preset. Collapse and tap C. Confirm cumulative colored profile, route totals and small map-linked cursor. No profile segment restarts at zero.
5. Expand Points, rename a point, Move it with center aim confirmation, cancel another move, delete/undo an extra point. Add Camp in Pins. Colors change lines, markers and graph. Hide/unhide a segment without changing totals or active edit target.
6. Save → name “Tahoe QA ridge” → verify summary and coverage → Save route. Library shows the saved route under Tahoe with correct distance/gain. Save success must correspond to a persisted revision, not a transient toast.
7. Terminate app, cold-launch, reopen route detail, Edit it and save a revision. Verify data survived, there is only one route ID, and accepted geometry was not replaced by straight control-point links. Reopen profile without recomputing unchanged terrain (assert cache hit/job count).

Required accessibility: rerun small screen and landscape; largest Accessibility Dynamic Type has scrollable controls and no clipped Save/Cancel, Minimize retains map access. VoiceOver announces distance/gain, current interaction mode, point order, segment color name and selected state. Reduce Transparency uses a legible solid surface. Color alone is insufficient. Keyboard avoids covering the active name field and can be dismissed.

## OFFLINE-E2E-01 — use the saved route later

1. Save from IOS-E2E-01, terminate the app, block networking and cold-launch. Open Library > Routes > Tahoe QA ridge > Open in Navigate.
2. Assert accepted segment geometry/colors and Camp render above the installed topo. No editing waypoints or route-building controls are visible. Choose the route from Navigate's route menu after switching away and back.
3. Replay GPS within Tahoe, then a second installed coverage area. Map switches with the same selected route overlay and deterministic overlap policy. Replay stale/denied GPS and jitter at the boundary: no false location following or rapid map oscillation. Without a fix show route overview, not an unexplained blank screen.
4. Delete Tahoe's map component from Storage; retain the route ID, geometry, profile and pins. Route becomes Map needed/Partial coverage with exact missing capabilities. Save and route overview still work; user is warned before relying on an unavailable offline basemap.
5. Reinstall map locally. Coverage warning clears. Optional terrain removal prevents fresh elevation computation but preserves already saved profile; optional boundaries removal does not remove routing or map readiness.

Pass: no network required; route data remain intact after relaunch and map deletion; no “Offline ready” if any accepted path portion lacks map coverage at required zoom. Verify crossed path geometry, not just its endpoints.

## CROSS-E2E-01 — web to phone to web

Export the WEB-E2E-01 .trailmaproute bundle, import through the native document picker, save, cold-launch offline and Navigate. Export again from the native route details, import into isolated web storage and compare normalized semantic data: route/segment IDs, names/order, point IDs/coordinates, colors, accepted geometry, gaps, samples including coordinates, provenance where supported, pins and hidden flags. Ignore permitted ordering of JSON keys and nonsemantic timestamps. Require explicit warnings for unsupported versions/colors, and no partial persisted route after malformed imports. Verify normal GPX import is useful while declaring its fidelity limits.

## Additional release checks

| Case | Expected result |
| --- | --- |
| No graph connection | Direct dashed leg with reason, no false trail assertion; distance/profile reflect its accepted geometry. |
| No terrain / partial DEM | Gain is Unavailable/Partial; no fabricated zero, spike or interpolation across NoData. |
| Geometry changes during computation | Late profile response never overwrites the latest revision. |
| Seven colors already used | More routes/segments remain creatable; documented palette cycle is used. |
| Repeated Add segment on empty tail | No empty-segment chain or duplicate number. |
| Cancel Save / app background | Draft survives; saved route remains unchanged until commit. |
| Disk full during save/update | Actionable status, no false success; previous route/pack revision opens. |
| Map layers / basemap change | Route, active tool, camera and draft survive; optional unavailable layers are labelled. |
| Cache eviction / pack refresh | Saved profiles survive; recomputable profiles invalidate by revision; route does not silently reroute. |
| Search no result / offline external place | Clear local coverage limit; coordinates still parse; no silent network dependency. |

## Automation and evidence contract

Web: Playwright tests in `web/tests/e2e/route-workflow.spec.ts`, fixed local source adapters, Chromium and WebKit projects; implement accessible test IDs only where labels are insufficient. Native: `Tests/Workflow/RouteWorkflowUITests.swift`, launch arguments selecting the immutable pack, GPS replay and isolated storage. Add new test files to the authoritative Xcode project and test target as the native runbook specifies. Inject repositories/routing/terrain services through dependencies. Use real local renderer/data in the acceptance lane; mocks are only for specific error lanes. Physical iPhone offline qualification remains a separate manual gate.

Suggested stable IDs: `search.field`, `search.result.<id>`, `preview.create`, `planner.map`, `planner.title`, `planner.save`, `planner.metrics`, `planner.terrainStatus`, `planner.inspector`, `planner.segment.add`, `planner.point.<id>`, `route.detail.navigate`, `navigate.routePicker`, `library.route.<id>`, `coverage.status`.

CI order: contracts/algorithm tests → artifact integrity → web E2E → native fixture E2E → physical device gate for candidate. Add documented runnable scripts with bounded timeouts as part of R1/R2; the repository does not currently contain a complete runner for these future tests. Failures retain traces/screenshots, accessibility dumps, app/SDK/OS revision, manifest hashes and exact commands. Report Passed, Failed, Blocked and Not implemented separately. No milestone advances because its app compiles alone. Use the native runbook budgets for map opening and graph routing. Use [EL-01–05 and the elevation timing protocol](TrailMap-Elevation-Delivery.md#release-evidence-for-the-elevation-work) for the profile, including edits and saved reopen.
