# Route management local handoff

**Audience:** the local model taking over this work on Thomas's machine.
**Branch:** `devin/1798490353-route-management-redesign`
**Cloud checkout:** `/Users/devin/repos/TrailMap`
**Intended local checkout:** `/Users/jlampertius/Developer/TrailMap`

Do not treat `~/Desktop/Offline Map App` as the git working copy. It was the original pre-migration project folder. Use the cloned GitHub checkout above so the local model can inspect branch history, diff, and continue without overwriting legacy files.

## Implemented in this branch

### Library route organization

- Offline maps remain top-level Library rows.
- Route content is hidden by default behind per-map disclosure controls.
- Custom package/user routes and package-included routes are separate labeled groups.
- Included routes do not render hundreds of rows directly in Library; they open a dedicated searchable/filterable browser.
- Supported included-route filters are backed by real metadata: name, distance, and elevation gain. Difficulty/area remain hidden.
- Custom routes with no installed or associated map appear in a collapsed `Unassigned Routes` section below the map list.
- Deleting an offline package removes package-owned included routes but preserves custom routes so they can relink after reinstall.
- Bundled Tahoe/Glacier development maps can be re-registered after deletion during tests.

### Navigate route selection

- With no route selected, Navigate shows only a compact `Search routes` control; no empty pull-up panel or grabber appears.
- Route selection uses a searchable/filterable sheet scoped to routes overlapping the active map.
- Custom and included routes are merged in the picker without copying package rows into user route storage.
- Selecting a route shows a compact summary; elevation details expand only through the explicit grabber/toggle.
- Replacing a route collapses details; clearing a route returns directly to the compact search control without opening another menu.

### Included-route package contract

- New schema-v2 SQLite reader: `TrailMap/IncludedRouteCatalog.swift`.
- Typed included IDs are `included:<regionID>:<routeID>`.
- List browsing uses hot metadata rows; geometry/profile details decode lazily only after selection.
- Package install validation now checks exact filename, checksum/bytes, schema version, region, catalog revision, exact compatible map revision, dependency metadata, SQLite integrity, published-only rows, and route/detail integrity before activation.
- Runtime SQLite catalog caches are cleared when packages install/remove/update.
- Web server endpoints expose the same SQLite artifact:
  - `GET /api/v1/regions/<regionID>/included-routes`
  - `GET /api/v1/regions/<regionID>/included-routes/<routeID>`

### Agent/package-generation documentation

Read these first:

1. `Plans/TrailMap-Route-Package-Contract.md` — authoritative artifact contract for agents generating updated maps with routes baked in.
2. `Plans/TrailMap-Route-Management-Implementation.md` — implementation and validation handoff.
3. `Plans/TrailMap-Route-Management-Design-Spec.md` — compact Apple-style UI research/spec used for the redesign.

Executable package validator:

```sh
scripts/validate-route-catalog.py --manifest <package>/manifest.json --pack-dir <package>
```

Fixture inputs:

- `TestFixtures/routes.sqlite`
- `TestFixtures/manifest-included-routes.json`

## Verification already run in the cloud

Passed:

```sh
./scripts/test-web.sh
python3 scripts/test-native.py fast
```

Also passed: Xcode simulator `build-for-testing` and focused UI coverage for:

- Library grouping/disclosure and `Unassigned Routes`
- Included-route browser search/filter/open-in-Navigate
- Compact Navigate selection, explicit expansion, replacement collapse, and clear behavior
- Distance/gain filters
- Custom route preservation and relinking after Tahoe map removal/re-registration
- Existing route visibility, replacement, persistence, overlap filtering, and route-block behavior

A full 30-test simulator lane completed with 26 passes and 4 failures. Those four were investigated and corrected after that run:

1. `testClosePromptOffersBulkDelete` — action-sheet accessibility duplication/flakiness; fixed by removing redundant SF Symbol attachments and adjusting synchronization. Focused rerun passed.
2. `testTahoeLocalRouteAndDraftSurviveRelaunch` — test still expected flat Library rows; updated for intentional collapsed route grouping/search semantics. Focused rerun passed.
3. `testEchoLakeMixedRoute` — search rows combined place names/kinds in accessibility; rows now expose exact place-name labels. The test progressed past search in the focused rerun.
4. `testContoursRenderEvidence` — the QA probe raced MapLibre accessibility and was too dependent on `fullyRendered`; probe exposure and partial-render publication were corrected.

At the time this handoff was written, a final focused rerun of contour/Echo probe tests was in progress. Check the transcript/session or rerun locally before making further changes.

## Local checkout bootstrap already performed

The cloud session cloned the branch to `/Users/jlampertius/Developer/TrailMap` without modifying `~/Desktop/Offline Map App`. Because the local Intel Mac did not have Git LFS or Homebrew, a user-local Git LFS binary was installed at `/Users/jlampertius/Developer/git-lfs`; no system directory was changed. The large map assets were copied from the original project after their SHA-256 hashes were verified against the Git LFS object IDs, then registered in the clone's local LFS object store. `git status` was clean after renormalization.

If a fresh clone is ever made instead, either install Git LFS normally or copy those same large assets before running tests. Do not commit the 130-byte LFS pointer files as if they were real `.pmtiles`/`.sqlite` payloads.

## Commands for the local model

Use a dedicated simulator UUID. The cloud QA simulator was `EDD9B083-63F1-44E6-9A7B-0A6964CC2561`; create or choose a local equivalent rather than using a personal simulator with important state.

```sh
cd /Users/jlampertius/Developer/TrailMap
git checkout devin/1798490353-route-management-redesign
./scripts/test-web.sh
python3 scripts/test-native.py fast
python3 scripts/test-native.py release --simulator <DEDICATED_SIMULATOR_UUID>
```

Useful focused lanes:

```sh
python3 scripts/test-native.py echo --simulator <DEDICATED_SIMULATOR_UUID>
python3 scripts/test-native.py render --simulator <DEDICATED_SIMULATOR_UUID>
```

If `xcodebuild test-without-building` remains running after the test suite prints its final result, compare process age against the lane timeout before terminating it; the cloud runner observed xcodebuild occasionally not exiting promptly after writing test results.

## Remaining work / caveats

- A full fresh simulator release lane has not yet passed after the final four legacy-test fixes. That is the first validation task for the local model.
- No PR has been opened and nothing has been merged.
- No phone build or phone install has been performed. The user explicitly redirected away from cloud-to-phone installation.
- Web server API support exists, but the main web UI has not yet been redesigned around included routes.
- Tapping an included route in the Library browser currently opens it in Navigate rather than showing a separate package-route details page first.
- The production schema-v1-draft-to-schema-v2-published catalog publisher still needs to be implemented by the package-generation agent; the validator and fixture define the expected output.
- Difficulty/area filtering must remain hidden unless source-backed metadata exists.
- Do not copy included routes into user custom-route storage.

## Phone install note if the user asks later

Thomas's iPhone is paired locally as `107506F8-3A9C-5055-9DA3-5774C2D0843D` and the local machine has an Apple Development signing identity. A practical path is to build/archive in the cloud or locally, sign/export locally with Xcode automatic development signing, then use `xcrun devicectl device install app`. This was not executed in the cloud session.
