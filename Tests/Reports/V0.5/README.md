# TrailMap 0.5 build 5

Environment: iPhone 15 Pro simulator, iOS 26.5 (23F77). UI tests run against the app using isolated test storage and simulated location inputs. Production device sensors require separate field validation.

## Automated evidence

- `summary.json` records the XCTest result.
- `attachments/` contains screenshots and a manifest mapping screenshots to tests.
- `Tests/TrailMapUITests.swift` contains the executable UI cases.
- `python3 Tests/check_fixtures.py` passed for both supplied PDFs.

## V0.5 acceptance matrix

| IDs | Status | Evidence or follow-up |
| --- | --- | --- |
| UI-01, UI-02, UI-04, UI-05 | Pass, portrait visual review | Viewer screenshots show map behind system areas and floating controls. |
| UI-03, A11Y-01 | Blocked | Owner to review landscape, large Dynamic Type and VoiceOver on a device. |
| NAV-01, NAV-02, NAV-03 | Pass | Restore map/library and missing-map UI tests. |
| LIB-01 | Partial | Rename and sorted library exercised. Owner to verify larger locale-sensitive lists. |
| LIB-02, LIB-03, LIB-04 | Pass | Location promotion, overlapping maps, and no-location UI cases. |
| LIB-05, LIB-06 | Pass | Rename/delete UI case; source metadata is kept separately. |
| LIB-07 | Blocked | Deleting an open map has no viewer action. Owner to exercise deletion during an open session if a viewer delete action is introduced. |
| MAP-01, MAP-02 | Partial | Both supplied PDF orientations render; fixture control points pass. Owner to verify geographic accuracy against known ground points. |
| MAP-03, MAP-04, MAP-05 | Partial | Zoom and scale display exercised; owner to check numerical scale across units, pan and rotation. |
| MAP-06, MAP-07, MAP-08 | Pass | Rotation and north-up UI test; compass accessible value checked after reset. |
| MAP-09 | Partial | Map restoration tested; owner to verify persisted rotation and viewport visually. |
| LOC-01, LOC-02, LOC-03, LOC-04 | Blocked | Owner to test real GPS, compass quality, denied permissions and poor accuracy outdoors. Simulator location inputs cover matching only. |
| REC-01 | Blocked | Owner to verify centering and unchanged rotation with a live fix on the current map. |
| REC-02, REC-03, REC-04 | Pass | Simulated location switching, overlapping chooser and outside-map UI tests. |
| SEL-01, SEL-02 | Pass | Viewer controls and switching UI test. |
| ERR-01 | Partial | Missing restored map falls back to library. Owner to verify a failed switch keeps the current viewer. |

To rerun the UI suite, select the TrailMap scheme and an iPhone 15 Pro simulator in Xcode, then run Test. The debug-only test arguments use a separate library and never alter the normal library.
