# TrailMap — Handoff for Next Model

**Written:** 2026-12-27 ~12:15 EST, mid-flight. Three background agents were still
running when work paused; their IDs and file ownership are listed below so you can
collect their results (`read_subagent`) or resume them instead of redoing work.

Repo: `/Users/jlampertius/Desktop/Offline Map App` — **NOT a git repo**. Do not run
git commands. All progress is documented in `Plans/TrailMap-PMTiles-Implementation-Log.md`
(append with timestamps as you work).

---

## 1. What the user asked for this round (2026-12-27, latest message)

1. Glacier map doesn't work on mobile.
2. Save button overlaps map name → fix; remove "Save" text (icon only).
3. Move info/layers icon below map scale, left-aligned.
4. Nav buttons circular; replace North button with existing CompassNeedle graphic.
5. Right create-tool rail moves out of the way (animated) when other UI appears.
6. Rail order top→bottom: Undo, Delete, Add point, Add pin. Undo icon-only; Point/Pin no "+"; Delete always visible, greyed until selection.
7. Pins still don't show selected icon/emoji on map.
8. Pin edit menu: show coordinate + allow typing coordinates. Point edit: color, name, coordinates.
9. Selection info+buttons in a SEPARATE block ABOVE the elevation graph.
10. Pin/point selection UI very similar (pin=icon/emoji, point=color swatch; both Edit + Copy coordinate).
11. Move-guide dashed line finer + smoother tracking.
12. Graph block top: one row = route name + rename + total distance + elevation gain.
13. Library = list/tree: maps top-level, routes nested under their map.
14. Remove metric-scale toggle from Library; remove Import route + Offline region packs buttons → put in a "+" menu.
15. Settings: app info + total storage used; tapping storage shows per-file/directory breakdown.
16. Route details: elevation graph needs axis labels, placed AFTER segment info.
17. Test cases for the fixes.
18. Review & implement `Plans/TrailMap-Label-Hierarchy-And-Zoom-Visualization.md`.
19. Document as you go with timestamps.

## 2. Already completed by orchestrator this round

- **Glacier blank — probable root cause found & fixed at data level:**
  `glacier-national-park-base.pmtiles` had `minzoom 8`; the app opens fitted to the
  whole park at ~z7 → zero tiles → blank. Rebuilt at **minzoom 6**:
  - New archive: `data-pipeline/build/glacier/glacier-national-park-base.pmtiles`
    12,384,843 B, 10,703 tiles, sha256 `8b4d05a63af4e326939f0ff2281f93f119a3ce705f687c89f5ff85d4201eacde`
  - Copied to `TrailMap/GlacierNationalPark/glacier-national-park-base.pmtiles`
  - `TrailMap/GlacierNationalPark/manifest.json` + `data-pipeline/build/glacier/glacier-national-park-catalog.json`
    updated (bytes/sha256/minZoom=6)
  - Removed stray duplicate `TrailMap/TahoeDevelopment/glacier-national-park-base.pmtiles`
    (dead 12 MB weight; nothing referenced it).
- **Builder conversion bug FIXED 2026-12-27:** it now defaults `--pmtiles` to
  the PMTiles CLI, invokes `pmtiles convert <in> <out>`, and defaults to
  minzoom 6 so fit-to-region views have tiles. `Plans/Glacier-National-Park-Build.md`
  documents the CLI prerequisite.
- Dispatched 3 background agents (see §3).

## 3. In-flight background agents (collect or resume)

| Agent ID | Scope / files owned | Status at handoff |
|---|---|---|
| `8a87f213` | iOS map layers: `TrailMap/TileMapSurface.swift`, `TrailMap/RegionMap.swift`, `TrailMap/MapCanvas.swift` — glacier verify, pin-icon fix, label-hierarchy Phase 1 (both style variants), finer move-guide dash | still running |
| `5ad74773` | iOS app UI: `TrailMap/TrailMapApp.swift`, `Library.swift`, `OfflinePacks.swift`, `RouteModels.swift`, `RouteBundle.swift`, `TahoeRouting.swift`, `Geo.swift`, `Tests/` — ALL items 2–16 + tests | still running |
| `82fd368c` | Web: `web/app.js`, `web/index.html`, `scripts/serve-tahoe-web.py` — label-hierarchy Phase 1 parity | **COMPLETED** — see §3a |

Use `read_subagent` with `block=true` to collect; if a session restarted and IDs are
gone, check file mtimes / re-dispatch with the same prompts (they're in this session's
history — the task text above §1 maps 1:1 to agent prompts).

### 3a. Web agent result (82fd368c — DONE)

`web/app.js` only; jsc syntax check OK; served live on :4173. Implemented:
`transition:{duration:350}`; Tahoe water lines → river/perennial/intermittent(dashed);
place labels → 5 tiers (trailhead/campsite/spring/viewpoint/toilet now enabled);
water-area labels → major/minor tiers; transportation labels → 5 tiers (major curated
trail names, named trails w/ `name · ref`, ref-only USFS numbers, major/minor roads);
same water+transportation splits for glacier. Layer registry arrays updated.

**Correction to plan doc:** `label_rank` is NOT raw area —
`build_tahoe_pmtiles.py:127` stores `round(1/bbox_area_deg²,2)` (inverse area; Tahoe=13.11,
ponds≈1e6), so the existing ascending `symbol-sort-key` ALREADY favors big lakes. Do
NOT "fix" it by inverting — that would regress. iOS agent A was told to invert it;
**check its water-area-labels change and revert if it inverted the sort-key.**

Caveats: no browser verification; T1 major-trail detection uses a curated name list
(no `network`/`route` fields in tiles — Phase 4 upstream fix); glacier `place-labels`
is a dead layer (amenity POI fields only, no name/kind) — pre-existing.

## 4. Environment quirks (important)

- `node` NOT installed → web `.cjs` tests can't run; syntax-check `app.js` via `xcrun jsc`.
- Build: `xcodebuild -project TrailMap.xcodeproj -scheme TrailMap -destination 'platform=iOS Simulator,name=iPhone 17' build`
  (iPhone 17 sim is booted; iPhone 15 Pro also booted). UI tests:
  `... test -only-testing:TrailMapUITests` (~10+ min, 13 tests last green run).
- Device: paired iPhone installs via `xcrun devicectl device install app --device <id>`;
  launch needs phone UNLOCKED. Last install was build with crosshair/rail overhaul.
- Tools in `/tmp/trailmap-tools/` are EPHEMERAL: `tippecanoe` at
  `/tmp/trailmap-tools/opt/local/bin/tippecanoe`, `pmtiles` at
  `/tmp/trailmap-tools/pmtiles/pmtiles`. If gone, reinstall or document.
- Web server: `scripts/serve-tahoe-web.py` on **localhost:4173** (not 4175).
- PMTiles inspection: `/tmp/trailmap-tools/pmtiles/pmtiles show <file>` prints
  minzoom/maxzoom/vector_layers fields — ALWAYS verify filter field names against
  this before writing style expressions (silent-empty-filter is the #1 bug).

## 5. Architecture state (what exists now)

- iOS rendering: `TileMapSurface.swift` = MapLibre + PMTiles (`pmtiles://` protocol,
  file URLs); `MapCanvas.swift` = GeoPDF fallback renderer. `RegionMap.swift` =
  region registry; `styleVariant` "glacier" vs default Tahoe schema inside
  `TileMapStyle.json(variant:)`.
- Tahoe pack `TrailMap/TahoeDevelopment/`: base.pmtiles (expanded bounds
  -120.455,38.71,-119.915,39.15, z6–15, 5.75 MB), terrain.pmtiles, contours.pmtiles,
  graph.sqlite, places.sqlite (375 rows), elevation.sqlite, coverage/manifest/catalog.
  **terrain.pmtiles & contours.pmtiles still cover the OLD smaller extent** —
  hillshade/contours missing in expanded ring (documented follow-up).
- Glacier pack `TrailMap/GlacierNationalPark/`: base.pmtiles (now z6–15) + manifest;
  NO terrain/contours/places/routing — basemap only. landcover.geojsonl was empty
  (0 bytes) in the Overpass extract → no landcover layer content.
- Web: `web/app.js` + `index.html` (`app.js?v=3`), served by
  `scripts/serve-tahoe-web.py` :4173; `/api/v1/places` reads places.sqlite;
  `/pack/` serves pmtiles with HTTP 206 ranges.
- Create UI (TrailMapApp.swift ~1820 lines, all-in-one file): crosshair +
  right rail pills, move-mode dashed guide, LiveElevationPlot w/ markers+axes,
  selection info box, map-name pill w/ MapSelector, LibraryScreen tree-pending,
  SettingsScreen, routeDetails sheet.
- Routing: `TahoeRouting.swift` + `graph.sqlite` (OSM pack, 46,876 nodes /
  94,706 edges, rev dev-da909ff1-…); USFS fallback pack preserved.
- Routes persist as v2 `.trailmaproute` ZIP bundles under
  `Application Support/TrailMap/Routes/v2/` (`RouteBundle.swift`, `Library.swift`).

## 6. Label-hierarchy plan status

`Plans/TrailMap-Label-Hierarchy-And-Zoom-Visualization.md` phases:
- **Phase 1 (style-only, iOS+web)** — IN FLIGHT via agents A & C.
- **Phase 2 (needs data rebuild)**: PAD-US query must add `Des_Tp='WILD'` etc. +
  emit `boundary_label` centroid points; fix `label_rank`→ascending `water_tier`;
  add `Noto Sans Bold` + `Noto Sans Italic` PBFs (~560 KB) to `TrailMap/Fonts/`
  and `web/fonts/`. Build script: `data-pipeline/build_tahoe_pmtiles.py`.
- **Phase 3**: shared style template `styles/trailmap-topo-v1.json` for iOS+web.
- **Phase 4**: Planetiler trail_tier/route-relation parsing (CA→US scaling).

## 7. Verification status / next steps after agents finish

1. Collect agent results; resolve any file conflicts (they own disjoint files).
2. `xcodebuild ... build` for iPhone 17 sim; fix errors.
3. Full UI suite `test -only-testing:TrailMapUITests` — update tests for renamed/
   moved controls (Save icon-only, Import/Pack buttons moved to "+" menu,
   Metric toggle removed from Library).
4. Manually verify on simulator: Glacier renders at fit-zoom (now possible at z6+),
   pin icon visible, rail order Undo/Delete/Point/Pin, selection block above graph,
   library tree, settings storage breakdown, route details axes.
5. Signed device build + `devicectl install` + launch (phone must be unlocked).
6. Append completion entry to `Plans/TrailMap-PMTiles-Implementation-Log.md`.

### Continuation update · 2026-12-27 13:08 EST

The build and full UI suite steps above were resumed on iPhone 17 Simulator:
14 UI tests passed, 0 failed. The focused iPhone 15 Pro route editor workflow and
strict pairwise overlap test also passed (1/1). Web suite and archive checks pass.
Specific fixes are recorded in `TrailMap-PMTiles-Implementation-Log.md`. Physical
device deployment was not attempted because no phone is connected. This update
supersedes the in-flight suite status in the earlier continuation note.

### Device deployment · 2026-12-27 14:56 EST

The phone connected after the simulator pass. TrailMap 0.9 (build 9) built and
signed successfully, installed on the paired iPhone 15 Pro, launched, and appears
in the device app inventory. Simulator test results are recorded above; no
automated suite was run on the physical phone.

## 8. Known open items / risks

- Tahoe terrain/contours old extent (rebuild via `build_tahoe_terrain_pmtiles.py` /
  contours pipeline for expanded bounds).
- Glacier has no contours, no places.sqlite, no routing graph — basemap only.
- `data-pipeline/build/glacier/terrain.mbtiles` (92 MB intermediate) still on disk;
  `glacier-terrain.pmtiles` (92 MB) used by web only — iOS glacier has no terrain.
- Route rename UI was lost in earlier overhaul — agent B is restoring it (item 12).
- Web label tiers must match actual tile fields — agent C told to verify via
  `pmtiles show`; spot-check its filters before shipping.
- iOS `icon-image` pin fix (agent A) — if SF-symbol approach stays flaky, fallback
  is emoji `text-field` mapped from pin.icon keys.
- `build_glacier_pmtiles.py` PMTiles conversion and minzoom defaults are fixed.

---

## UPDATE · 2026-12-27 ~21:00 EST — Round 4 nearly complete

The in-flight agents' work was recovered and integrated. Status:

**DONE + VERIFIED:**
- Glacier renders (screenshot-verified in sim; permanent test `testGlacierRegionOpensAndRenders`)
- Rail order Undo/Delete/Point/Pin + routing pill; Delete always-visible disabled
- Copy coordinate in selection info row; close dialog "Delete all points and pins" restored
- Label-hierarchy Phase 1 on iOS (TileMapSurface) + web (app.js); transition 350ms
- Circular nav buttons, compass, icon-only save, info below scale, rename row, library tree,
  "+" menu, settings storage breakdown, route-details axes after segments — screenshot-verified
- Full UI suite: 14/15 passed initially; the 1 failure was a WRONG test asserting rail Delete
  must not exist — test fixed to assert correct behavior (disabled-without-selection);
  Tahoe rerun green → effectively 15/15 (+ new glacier test).
- minNativeZoom wired to TileMapView (was dead code in agent A's work).

**IN FLIGHT:** signed device build for iPhone 15 Pro (paired, available) → install + launch.

**STILL OPEN (next round candidates):**
- Tahoe terrain.pmtiles/contours.pmtiles old extent → visible white rectangle seam
  where hillshade ends inside expanded basemap (confirmed in Create screenshot).
  Rebuild terrain+contours for expanded bounds.
- No pin-icon visual verification yet (code path solid; needs on-device look).
- Glacier: no contours/places/routing; landcover.geojsonl empty in extract.
- Web: no visual browser verification of new label tiers.
- Label plan Phase 2 (PAD-US WILD + boundary_label points + Bold/Italic fonts),
  Phase 3 shared style template, Phase 4 Planetiler tiers.
- build_glacier_pmtiles.py missing `convert` subcommand in pmtiles invocation.
