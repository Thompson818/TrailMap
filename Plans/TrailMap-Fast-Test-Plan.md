# TrailMap Fast Test Plan

## Why change the test architecture?

The Echo Lake walkthrough spent 8m 7s in one XCTest case and timed out waiting for Search after selecting Tahoe. The separate 16-test native run stopped at 8 passed, 3 failed, 1 interrupted, and 4 not run. The initial build also hit a locked shared Xcode build database. The host was under severe memory pressure; that is context, not proof of the cause of the Tahoe stall. The web regression script passed. None of those results qualify the native release.

Today the shared Xcode scheme only runs UI tests. Some cases drive map selection, keyboard typing, camera movement, route calculations, persistence, and layout in one sequence. There are fixed waits in `Tests/TrailMapUITests.swift`, but removing those alone will not address XCTest's much longer idle and accessibility snapshot timeouts. The objective is faster feedback on each edit, with fewer simulator steps, while keeping real maps and a signed phone in the release gate.

## Test Lanes

Runner: `python3 scripts/test-native.py fast` for simulator-free Swift checks.
Use `python3 scripts/test-native.py echo --simulator <QA-UUID>` for the named
journey, `render` for contour checks, and `release` for the whole simulator
suite. `release` does not replace the physical-device checklist. Pack changes
also run `python3 scripts/test-region-coverage.py` with `pmtiles` installed,
or `TRAILMAP_CHECK_PACKS=1 sh scripts/test-web.sh`.

| Lane | When to run | What it verifies | Initial target, not measured yet |
| --- | --- | --- | --- |
| Host logic and contracts | Every native behavior change | Real production route/draft code, route bundles, search ranking, geometry and elevation, plus focused pack checks when data changes. No app or simulator. | At most 30 seconds warm |
| Native integration | Planner, storage, or navigation changes | App coordination using a fake camera and controlled dependencies: viewport readiness, route state, tab transitions, save errors, and accessibility status presentation. No scripted pan or keyboard input. | At most 60 seconds with a warm build and simulator |
| Native Echo Lake smoke | Planner/map UX handoff and release candidate; manual-review entry point | Real SwiftUI screens, real Pack/MapLibre, offline place index, one pan and pinch, a mixed route, draft relaunch, save/reopen. | At most 2 minutes with a warm build and simulator; stop and report at 3 minutes |
| Extended and release | Nightly and release candidate | Other maps and renderer states, broader native regression, compact/landscape/accessibility layouts, and signed physical-device offline qualification. | Track simulator and physical-device timing separately |

Use the existing web runner for web changes. Run the existing data/release validator for pack changes and release candidates. While migrating, keep existing tests until equivalent assertions pass in the replacement lane; a lane moving out of the per-edit loop does not remove it from release coverage.

## Rollout

### 1. Stop paying for retries, rebuilds, and duplicate simulators

- Add one native runner with explicit `fast`, `echo`, and `release` entry points. Start with `echo` targeting just one journey; do not block its output on the full suite. Generate an `.xcresult`, a step log, and screenshots for failures and selected review states. Keep screenshot pipes and result paths separate from build caches.
- Separate `build-for-testing` from `test-without-building`. Use a dedicated, reusable simulator DerivedData path and an exclusive lock for jobs sharing it. Device signing and builds use a different path. Reuse the test products for repeated journeys only while the source, test code, Xcode/SDK and resources still match. Reuse the same project and scheme, not a scratch copy.
- On the current host, run one UI worker on one dedicated, already-booted QA simulator; disable simulator cloning for the interactive lane. Repeat the same scenario on a dedicated Apple silicon runner if the host still misses the target. Compare the same candidate, runtime and fixture; do not assume a faster host fixes app stalls.
- Apply a lane-level wall-clock watchdog so a stalled snapshot cannot consume the review. Log each step before issuing the corresponding UI action; capture the last step, latest simulator screenshot when available, and log on timeout. Stop only the runner's own process. Set separate build and test budgets; don't count a cold dependency download against a warm test. No automatic retries in the interactive lane. Keep `Passed`, `Failed`, `Blocked`, and `Not run` distinct.

### 2. Move combinations to faster tests

- Start with the existing host-compiled `TahoeRoutingSmoke.swift` and `RouteBundleSmoke.swift` in `Tests/`. Build a simulator-free test target around the existing Foundation/SQLite/Compression code. Extract planner state transitions and draft serialization incrementally from app views; use the same production code on host and iOS. Keep MapLibre, GPS, and UI in the iOS target.
- Use two versioned, local fixtures: a tiny independent graph/DEM with known outcomes, and a pinned real Tahoe pack for rendering and a known Echo Lake route. Assert ordered IDs, per-leg intent, resulting network/direct parts and fallback reason, distance and elevation tolerances, and saved geometry. Cover mixed mode through restart, moving/deleting a shared point and Undo, late results after an edit, missing terrain, and storage failure. Don't use a screenshot as proof of geometry or a synthetic fixture as proof of Tahoe pixels.
- Add instance-level seams at the existing library, search, routing and map command boundaries. Give fast native tests a temporary scenario-specific store, deterministic camera/clock and controlled service completion; keep the real services in the Echo lane. Extend the existing Debug test namespace rather than touching a personal simulator or installed phone data. Seed test state directly for tests that are not about library navigation or typing.

### 3. Make Echo Lake repeatable for humans and automation

- Keep one checked-in UI journey: **Create > Tahoe / Desolation > search "Echo Lake" by name > focus > pan and pinch > add three points > one Follow Trails leg and one Straight Line leg > relaunch draft > save and reopen**. Assert that search and gestures don't add points. Use known fixture coordinates for the remaining placements via a Debug-only camera fixture seam so the test doesn't type three coordinate strings. The real Add Point and mode controls place and calculate the route. Confirm saved leg semantics in host/integration checks and verify visible mode, point count, and route-ready state in the journey. Keep Navigate and physical offline verification as release requirements, not claims made by the smoke run.
- Publish semantic readiness for the requested camera revision and the current route revision. In `TileMapSurface.swift`, distinguish style loaded, camera settled, first rendered map for that camera, and load failure; style loaded alone is not proof of visible tiles. Use stable accessibility identifiers and wait on those states rather than sleeps or generic control existence. Verify actual map content at fixed cameras, including a known Tahoe trail and Glacier contours, in the renderer/release lane.
- Make the same scenario usable for an interactive design review: a Debug-only launch preset opens a seeded mixed draft at a fixed Echo Lake camera without typing or waiting for the full journey. Capture the map picker, search selection, first-point state, mixed route, and saved route. Always keep the separate unseeded entry path in the smoke; presets are for inspecting states quickly, not proving how a person reaches them.

### 4. Measure before changing the release policy

Record build, launch-to-interactive, map/camera, route-ready, save/reopen, and total times separately. Capture one cold run and at least five warm runs on the same benchmark candidate and host; report the warm median, slowest run, and timeouts alongside the device/OS/Xcode, pack revision, and source revision or snapshot. Include failed and interrupted runs when reporting reliability, not just successful timings. The first milestone is the repeatable Echo Lake run and reusable review preset; the second is hitting the warm targets without removing assertions. Keep physical iPhone qualification with airplane mode and Wi-Fi off, plus VoiceOver and large Dynamic Type, outside the per-edit loop but required before native release.

## UI Priorities

1. Keep the map-first layout and crosshair. Put **Add Point** within thumb reach, add a brief first-use cue ("Move the map to aim, then tap Add Point"), and show whether the action adds the start or the next point. Keep Save visible without making it compete with the primary editing action.
2. Replace **Magnet / Line** with a visible **Next Leg: Follow Trails / Straight Line** choice. Distinguish a chosen straight line from a failed trail connection with text and line style, not color alone. Persist the selected behavior per leg before polishing its presentation.
3. Collapse the elevation chart to distance and ascent until expanded; offer an accessible point list and elevation summary. Verify 44 pt primary targets, large text, VoiceOver order, and contrast outdoors. Use the space recovered for map detail rather than adding tools.
4. Make Tahoe search results easier to distinguish (place type or area and a clearly selected result marker). In the map picker, distinguish an interactive map with trail routing from a GeoPDF or other straight-line-only map. Give saved routes a clear **Open in Navigate** action and indicate missing offline coverage.

The map picker and earlier Tahoe route screenshots informed these recommendations. The requested Echo Lake flow did not finish, so its detailed touch behavior, leg readability around Echo Lake, and physical-device accessibility still need a run.
