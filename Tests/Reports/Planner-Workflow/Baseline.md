# Route workflow baseline

Recorded against the current workspace on 2026-12-26. Scope: source audit, browser walkthrough of the local prototype, isolated execution of the actual web Add segment command, and one existing native viewer UI smoke test. No redesigned UI or native interactive map was shipped in this planning change.

| Check | Result | Evidence / limit |
| --- | --- | --- |
| Web segment continuation | **Failed** | Browser Add segment on a saved two-point route produced a new empty segment and an empty active point list. Source handler starts with `makeSegment(...)` and never seeds the previous endpoint. |
| Repeatable command regression | **2 failed, 2 passed** | `node Tests/planner-workflow-audit.cjs`: missing shared endpoint ID and full point data fail; different color and preservation of prior points pass. Script executes the actual current Add segment handler in an isolated VM; it is not a browser E2E test. Exit code 1 is intentional evidence of an unfixed regression. |
| Two web route sections | **Confirmed in UI/source** | A permanent editable route library plus a second ROUTE/segment/point editor compete for attention. Redesign replaces them with one route document and a title switcher. |
| Narrow web layout | **Observed usability issue** | At the browser's narrow viewport the map is above a long stacked control panel; route tools require substantial scrolling. No participant study conducted. |
| Native viewer smoke | **Passed, 1 test, 0 failures** | `TrailMapUITests.testViewerControlsAndSwitch` ran on iPhone 15 Pro simulator, iOS 26.5. Verifies existing PDF viewer controls and map switching only. Does not establish route creation, local interactive map, elevation or saved-route Navigate behavior. |
| Native interactive Tahoe | **Blocked / not implemented** | No actual regional tile/graph/DEM artifacts found. Existing pack store is not connected to a tile renderer. |
| Full web → phone → offline Navigate journey | **Not implemented; acceptance cases defined** | Native Navigate currently receives no saved-route overlay; geographic search and local terrain/routing integration are missing. |

Native test command:

```sh
xcodebuild -project TrailMap.xcodeproj -scheme TrailMap \
  -destination 'platform=iOS Simulator,id=F1A7347C-DC8F-4B61-B0E9-EEA4FEE6BC45' \
  -only-testing:TrailMapUITests/TrailMapUITests/testViewerControlsAndSwitch \
  -resultBundlePath /tmp/TrailMap-workflow-baseline.xcresult test
```

Session artifacts: `/tmp/TrailMap-workflow-baseline.xcresult` and `/tmp/TrailMap-workflow-baseline.log` (temporary; archive for long-term retention if needed). Existing test attaches viewer screenshots. Reproduce the segment test from workspace root with `node Tests/planner-workflow-audit.cjs`.

Implementation must turn the failing regression green and then run the full [E2E specification](../../../Plans/TrailMap-Route-Workflow-E2E.md). Do not relabel these blocked or future cases as passed based on the native smoke test.

## R1 implementation update

The route section now has one active-route editor, a route picker, one route-name field and an explicit Save route action. Search accepts pilot-region names/details, saved route names and decimal latitude/longitude. It accurately explains that arbitrary place-name search is limited to the pilot data available to this prototype. New segment carries the previous nonempty segment's terminal point into the next segment with the same ID/order/name/coordinates. The web UI was reloaded and inspected after implementation.

Current verification: `node --check web/app.js` passed; `node Tests/planner-workflow-audit.cjs` passed SEG-01 through SEG-04; localhost HTTP GET on port 4173 returned 200. The former two-failure baseline is historical and fixed for these four command checks. Full Playwright WEB-E2E and local data packs have not passed.

R2 remains blocked from qualification: there is no MapLibre Native package, routable Tahoe graph, local basemap/tile archive or terrain artifact. See `data-pipeline/README.md` for the concrete next build sequence and source constraints. No iPhone build was installed for this update.

## Broken route controls follow-up

Fixed the planner refresh crash by removing a stale `#active-route-label` lookup, removed a stale update loop/handler for deleted `#clear-active-route`, and corrected the New route handler's early-return syntax. Restored Delete route with a confirmation prompt; deleting the final route leaves one fresh editable route. Deleting a route also removes its saved snapshot. Route segments render after reload and New route.

Manual browser E2E checks on the local web app: created a new route; confirmed segment list appears; clicked Add segment on an empty route and verified no invalid empty chain is created; created a map pin by coordinate and deleted it through Delete pin; created then deleted a disposable new route and confirmed the previous route remained selected. Source control `node --check web/app.js`, segment audit SEG-01…04, and PDF fixture checks passed.

Full existing iOS UI suite passed: 10 tests, 0 failures on iPhone 15 Pro simulator, iOS 26.5. Command:

```sh
xcodebuild -project TrailMap.xcodeproj -scheme TrailMap \\
  -destination 'platform=iOS Simulator,id=F1A7347C-DC8F-4B61-B0E9-EEA4FEE6BC45' \\
  -resultBundlePath /tmp/TrailMap-full-ui-suite.xcresult test
```

The native suite covers the PDF viewer/library and does not exercise the changed web planner. No separate automated Playwright suite is configured; route create/segment/pin-delete/route-delete were verified interactively in the local browser. The actual iPhone app was not modified or installed in this follow-up.
