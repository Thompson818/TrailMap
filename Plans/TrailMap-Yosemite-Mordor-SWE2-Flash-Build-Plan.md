# Yosemite and Mordor Map Build Plan

Status: planning only. No agents have been launched and no map has been built
or released under this plan.

## Objective and decisions

Build two offline maps using the contracts in
`data-pipeline/NEW-MAP-RUNBOOK.md`, `data-pipeline/README.md` (especially
Coverage and Render Gates), and `Plans/TrailMap-Map-Architecture-and-Label-Handoff.md`.
Where this plan identifies a limitation in current code, treat the rulebook as
the release target, not as a claim that the capability is already implemented.

| Map | Scope | User-facing outcome |
|---|---|---|
| Yosemite National Park | Full park and practical access corridors, including Wawona, Mariposa Grove, Hetch Hetchy and eastern gateways. Derive the final footprint from authoritative park geometry and verified gateway fixtures. | A real-world offline hiking map with the standard terrain, contours, search and routing capabilities, subject to the gates below. |
| Mordor and Minas Tirith | Fictional Mordor and sufficient neighboring territory to include Minas Tirith in its appropriate position west of Mordor. | A visibly fictional map in the Library with offline pan, zoom, landmark search and creation, saving and reopening of fictional routes. |

The user chose **research sources** for Mordor rather than specifying artwork.
Research candidate geography, visual references, data and their terms before
selecting an implementation; do not assume a map found online can be copied or
redistributed. The user chose a visible Library entry, not a hidden unlock.
This plan does not require online distribution, device installation, or
replacing existing maps.

## What exists today

- Tahoe and Glacier are the two registered bundled vector maps. There is no
  Yosemite region config in `data-pipeline/regions/` or registered Yosemite
  basemap in `TrailMap/RegionMap.swift` and `web/app.js`.
- `data-pipeline/build/yosemite-route-catalog/` and
  `data-pipeline/build/yosemite-route-expansion-trials/` contain a Yosemite
  **route-catalog prototype**, not a complete offline map. The latest recorded
  trial has 29 structurally validated route candidates; that is not editorial
  approval or proof of full-park coverage. Its planning extract principally
  covers the Valley, Glacier Point and the Tuolumne/Tioga corridor, not all
  requested districts. Read the trial report and
  `Plans/TrailMap-Route-Catalog-Prototype-Results.md` before reusing anything.
- `build_glacier_pmtiles.py` can accept another bbox, but fetches per-layer
  Overpass data and continues on individual layer failures. The orchestrator
  passes `footprint.bounds` to adapters; a configured `bufferKm` does not by
  itself prove buffered fetching, exact polygon clipping, or source
  completeness. A per-run build catalog is not a complete installer manifest.
- Mordor has no real WGS84 location. Current map coverage, GPS matching, route
  overlap, and route persistence assume real geographic coordinates.
  `TrailMap/RouteBundle.swift` currently requires both `route.json` and a
  WGS84 GPX entry for stored route archives. Merely assigning Mordor an
  arbitrary latitude/longitude and setting a flag is not safe or sufficient.
- Both clients have region-specific style and asset registration. In
  particular, `NavigationTerrainPack.resolve` explicitly recognizes only the
  existing two bundled regions. The new-map rulebook describes the intended
  common contracts; a third map is not yet config-only.

## Non-negotiable boundaries

1. **No map building during planning.** Execution is a separate assignment.
   In execution, build into a fresh, uniquely named staging directory; never
   overwrite shipped Tahoe/Glacier packs, Yosemite trial inputs, existing
   routes, or the user's working files.
2. Keep advertised coverage separate from processing extent; inspect the
   sources and final products, not just metadata. Reuse only source snapshots
   whose revision, coverage and permissions are known.
3. The Yosemite standard release contains base, lossless DEM/hillshade,
   contours, search and a validated routing graph. Elevation profiles and
   3D terrain are enabled only when actually integrated and verified. An
   unsupported capability must not be presented as working.
4. Mordor is a **documented fictional exception** to the rulebook's real-world
   GIS source, GPS and georeferencing requirements, not a simulated real
   park. Do not query OSM, USGS, geocoders or live elevation for fictional
   coordinates or credit imaginary data to real-world providers. Its
   components, formats, capabilities and omissions must still be recorded and
   verified. Add terrain/contours only if based on an identified fictional
   source and verified; do not imply that they are required for the selected
   explore-and-routes scope.
5. Never let a fictional route or map participate in real GPS matching,
   automatic map selection, overlap-based route selection, or a GPX export as
   though its coordinates were real. Persist the world identity, not just a
   map label or screen state.
6. Research sources and document rights, attributions and distribution
   constraints. Do not copy or ship third-party artwork, maps, logos, fonts or
   data without appropriate permission. Record unresolved rights/name issues
   for the owner; a source found on a website is not automatically reusable.
7. No worker edits a shared client, project, manifest or existing pack file.
   The coordinator alone integrates shared changes, reviews conflicts and
   decides whether a gate passes. Never silently replace user changes.

## Execution architecture for SWE2-Flash

Run lanes in parallel only where inputs and writes do not overlap. Assign each
agent a fresh lane directory under
`data-pipeline/build/map-projects/<run-id>/lanes/<lane>/`. Record each agent's
task, output paths, status and exceptions in a coordinator-owned run manifest.
Nested agents are optional; do not assume the execution environment supports
them. Lane outputs are proposals or isolated staging artifacts, not releases.

| Lane / owner | Work and exclusive outputs | Depends on |
|---|---|---|
| Coordinator | Run manifest, decisions, integrated config and shared-file edits; acceptance report under `Tests/Reports/`. Owns merging and all promotion decisions. | User scope above |
| A: Yosemite sources and coverage | Research official park boundary, gateways, source dates/rights; proposed footprint, buffered-processing specification, representative fixtures, coverage gaps and source lock in lane A. | None |
| B: Yosemite pipeline | Inspect existing adapters and Yosemite route prototypes; propose runnable config/adapter changes and build/QA procedure in lane B. Do not claim full-park coverage from the small cached extract. | A's footprint and source lock before building |
| C: Mordor sources and design | Compare sourced candidates and permissions; produce a cited source/rights matrix, landmark and geography proposal, visual direction and data-acquisition or original-art fallback in lane C. | None |
| D: fictional-world architecture | Propose minimally invasive map/route world identity, storage/migration, export and GPS-isolation changes, with exact affected files and tests, in lane D. | None; integrate after C's source decision |
| E: renderer and QA | Inventory shared iOS/web renderer, coverage and registration assumptions; provide tests and device/browser fixture plan in lane E. | A and C for final fixtures |

After these independent lanes, the coordinator freezes the decision and
interface contracts. Assign implementation lanes **disjoint files or patch
proposals**. In particular, `TrailMap/Library.swift`,
`TrailMap/TrailMapApp.swift`, `TrailMap/RegionMap.swift`,
`TrailMap/RouteBundle.swift`, `TrailMap/TileMapSurface.swift`,
`TrailMap/NavigationTerrainView.swift`, `web/app.js`, shared tests and
`TrailMap.xcodeproj/project.pbxproj` need a single integration owner.
Parallel workers may supply patches for those files, but must not apply them
concurrently.

Every lane returns: inputs and version/date, files proposed or produced, exact
commands, exit codes, evidence, assumptions, open questions and a clear
pass/fail/blocked result. Failed work remains visible in the run report.

## Phase 0: freeze inputs and define acceptance

Coordinator:

1. Read the rulebook, coverage handoff and current code rather than assuming
   that an older report describes the current shipped pack. Inventory and
   preserve existing files and any out-of-band edits. Record tool paths,
   versions, Python dependencies, disk space and network assumptions.
2. Set a unique run ID and create separate `inputs/`, `lanes/`, `staging/`,
   `validation/` and `reports/` directories for the execution run. Retain
   original source snapshots and their checksums; never modify or delete them.
3. For Yosemite, obtain current official NPS boundary geometry and identify
   named entrance/gateway points and approach corridors. Explicitly include
   Hetch Hetchy, Wawona/Mariposa Grove, Yosemite Valley, Glacier Point,
   Tuolumne Meadows and the eastern Tioga approach. Validate coordinates and
   road access from dated sources. Define interior, all-edge/corner, outside,
   gateway, water, steep terrain and route fixtures.
4. Select a supported advertised rectangle enclosing the approved polygon and
   approaches for the current bbox-based client; retain the true boundary
   separately. Record the distinction: a rectangular display footprint does
   not enforce irregular-polygon membership. If exact polygon membership is
   desired, implement and test it explicitly rather than claim it exists.
   Describe the processing buffer and how each adapter actually obtains it.
5. For Mordor, make a landmark inventory and proposed map extent covering
   Minas Tirith and Mordor. Confirm orientation from the selected sources;
   candidate landmarks include the Anduin, Osgiliath, Minas Morgul, Cirith
   Ungol, the Black Gate, Mount Doom and Barad-dur. These are review fixtures,
   not invented coordinates or a requirement to copy a particular map.
6. Freeze the candidate source, rights matrix, chosen representation and
   exclusions before creating Mordor assets. If usable source geography or
   artwork cannot be established, report the block and propose independently
   authored data for user review; do not substitute real-world terrain.

**Gate 0:** approved coverage and fixture sets; reproducible source plan;
Mordor source decision and fictional-world/storage design reviewed. No pack
is promoted on the strength of a draft bbox or undocumented artwork.

## Phase 1: Yosemite data and pack

Lane B and coordinator:

1. Create an isolated `regions/yosemite-national-park.json` proposal with
   footprint, fixtures, source lock, capabilities, zooms and component
   adapters. Use the Glacier configuration as an interface example, not as
   proof of suitability at Yosemite scale. The Tahoe PBF builder is explicitly
   Tahoe-specific and must not be reused unchanged for Yosemite.
2. Evaluate a pinned California PBF extract or another reproducible regional
   source against a controlled Overpass pilot. A live Overpass result alone is
   not an immutable production source. Retain source version/date, licensing,
   checksums and fetch logs. Fetch the full processing footprint, including
   geometries crossing the edge; explicitly implement a buffered extract and
   clipping where adapters do not support them.
3. Build and inspect vector base, lossless Terrarium DEM, contours, searchable
   places and routing graph in isolated staging. Verify source-layer names and
   properties against the intended web/iOS style. Preserve landcover polygons
   and multipolygon holes; retain meaningful trails, roads, water, landmarks
   and administrative boundaries. Investigate every failed fetch, empty
   critical layer, missing source, out-of-coverage gateway and dropped known
   feature; do not treat exit code zero as sufficient.
4. Generate cartography/search sidecars from the same pinned data revision;
   adapt the Tahoe/Glacier-only sidecar builder as necessary. Prefer NPS/USFS
   administrative boundaries and no artificial rectangular boundary labels.
   Check peaks and trail labels in **packaged** tiles/sidecars at actual zooms.
5. Build `elevation.sqlite` only if the intended profile capability is enabled
   and verified. Record native zooms, contour interval and data source; do not
   claim overzoom adds detail. Run sample checks against independent known
   Yosemite elevations. Any 3D release requires separate edge and device QA.
6. Compare the existing Yosemite route-catalog candidates with the new source
   revision and footprint. The 29-route trial is reference material only:
   inspect its validation and review status, access and closure issues, and
   license/provenance. Do not automatically publish or import candidates as
   user routes. Route-catalog expansion is not a prerequisite for a usable
   basemap and graph.
7. Assemble a staging pack and release evidence: source lock, unique revision,
   attribution, component filenames, bytes, SHA-256, coverage, zooms, encoding
   and capabilities. The orchestrator catalog reports only the components run
   and may record missing artifacts; it is not the final pack manifest.
   Compare actual files and schemas against the consumers, including
   `TrailMap/OfflinePacks.swift` if an importable pack is produced.

**Gate 1:** all required components pass artifact and coverage tests, each
mandatory fixture is explained, and unresolved source gaps prevent release.

## Phase 2: Mordor fictional map and route domain

### Source and cartography

1. Lane C compares available candidates by provenance, geographic detail,
   required permissions, reproducibility, style and suitability for offline
   distribution. Record URLs, author/publisher, access date, evidence of
   terms, attribution and unresolved questions. Recommend a source or
   independently authored depiction; do not use unverified copied art.
2. Author or transform only approved inputs into a consistent, versioned
   fictional geography. Use a coherent, documented local coordinate system;
   record extent and landmark positions. If MapLibre/PMTiles requires a
   synthetic WGS84-compatible projection internally, document the reversible
   transform and isolate it as **rendering coordinates only**. Numeric
   longitude/latitude validity must never imply real-world identity.
3. Compose an original map design with the established TrailMap hierarchy,
   legible routes/labels and a distinctive Middle-earth atmosphere. Check
   contrast and label collision at overview, planning and close zooms. Minas
   Tirith must be clearly readable and correctly positioned relative to the
   Anduin and Mordor. Keep a visible, accessible **Fictional map** indication
   in the Library and when the map is open; choose the precise presentation
   during UI review.
4. Package searchable fictional landmarks and a visual base offline. Route
   creation must work at least as manually drawn Line segments with pins and
   save/reopen. Offer Magnet only if a fictional graph is actually authored,
   packaged and tested; otherwise disable/explain it rather than silently
   routing on real data. Do not present uncalibrated distances, elevations or
   profiles as real measurements.

### Required architecture work

Lane D proposes the following; coordinator chooses the smallest compatible
implementation and owns shared-file integration:

- Persist an explicit coordinate-world/domain identity on map **and route**,
  with a stable fictional-world ID. Existing records without that field
  migrate as real-world; unknown or mismatched domains fail closed. A
  device-local `routeMapLinks` entry alone is insufficient for durable route
  identity, restore, or interchange.
- Make map matching, location/heading overlays, location permission requests,
  recenter commands and automatic map selection domain-aware. Mordor never
  matches a live location even when the rendering bbox numerically overlaps a
  real location. Switching back restores normal real-map behavior.
- Update route selection, overlap filtering, framing, Create/Save, Navigate,
  relaunch and map switching to require matching world identity before spatial
  tests. Route pins and geometry remain in the same world. Clear stale
  selections and overlays when switching worlds without deleting saved data.
- Resolve the current mandatory-GPX storage contract before saving a fictional
  route. Design a versioned native route representation that persists its
  world identity **without encoding synthetic points as real GPX**, and retain
  the ability to read existing route archives. Until there is a safe
  interoperable fictional export format, disable fictional GPX/export and
  explain why; don't let a share path or legacy migration produce a plausible
  real-world file. Specify import, unknown-world and downgrade behavior.
- Advertise only implemented capabilities and give empty/disabled states for
  GPS, profile, terrain or routing features that do not apply. Search remains
  fictional and offline. Never let fictional requests fall through to live
  real-world services.

**Gate 2:** a fictional route survives save, relaunch and map switching; it
cannot contaminate real-map routing, GPS, search, exports or selection.

## Phase 3: integrate both clients

Coordinator integrates only after isolated pack/contract review:

- **iOS:** follow the actual current code in `TrailMap/RegionMap.swift`,
  `TrailMap/Library.swift`, `TrailMap/TrailMapApp.swift`,
  `TrailMap/TileMapSurface.swift`, `TrailMap/NavigationTerrainView.swift` and
  `TrailMap.xcodeproj/project.pbxproj`. Register Yosemite resources, Library
  identity, correct style/layer variant, coverage and capabilities; add the
  folder resource if bundling. Implement/test terrain resolver support only
  when 3D is enabled. Integrate Mordor's explicit fictional domain and
  Library presentation without changing Tahoe/Glacier behavior.
- **Web:** add Yosemite region, footprint/edge fixtures, asset serving,
  sidecar and schema-appropriate style in `web/app.js`,
  `web/coverage-fixtures.json`, `web/src/services/cartography.js` and
  `scripts/serve-tahoe-web.py`, generalizing hardcoded switches as needed.
  Mordor must have the same fictional-world isolation if exposed on web;
  otherwise document it as iOS-only rather than claiming web parity.
- Add appropriate source credits to the actual Sources/Map Info paths. Do not
  claim that `scripts/validate-map-release.mjs` validates new shipped packs:
  it checks the example release contract, not arbitrary pack assets.
- Verify that archives loaded by web and iOS are the intended same revisions
  and hashes. A local staging path, HTTP fallback or generated catalog does
  not establish parity. Any bundled/app promotion or deployment occurs only
  after the candidate and its evidence have been reviewed.

## Phase 4: validation and acceptance matrix

Record result **pass / fail / blocked / not run**, date, candidate revision,
fixture, platform, command, logs and screenshots. A screenshot alone does not
prove rendered features or hillshade; query actual rendered content and
compare a settled same-camera hillshade on/off image where applicable.

| ID | Test and evidence | Pass condition |
|---|---|---|
| YOS-01 | Official polygon, gateway fixtures and approved rectangle | Entire requested park and verified approaches fit; documented exclusions are not advertised as covered. |
| YOS-02 | Buffered source and crossing-feature audit | Boundary-crossing roads, water and trails survive clipping; sources cover processing extent; no silently failed critical layers. |
| YOS-03 | Archive integrity, manifest, SHA/bytes, SQLite schema and counts | Every advertised component exists, decodes, matches its metadata and the same candidate revision. |
| YOS-04 | `validate_coverage_parity.py` plus decoded edge/interior and DEM validity fixtures | Bbox/header checks pass; real coverage and NoData gaps are explained; mask/pixel visibility is separately verified. |
| YOS-05 | Valley, Wawona/Mariposa, Hetch Hetchy, Glacier Point, Tuolumne and east approach; overview/trail/close zoom on both clients | Known features and labels remain readable, expected trails/water/vegetation survive; no prior-region layer leak. |
| YOS-06 | All edges/corners, lowest DEM zoom, trail zoom, above native max, web and iPhone | No shaded outside pixels, blank strips, seams or artificial cliffs; route overlays stay above the mask. |
| YOS-07 | Known slope contour rendered-feature query; controlled hillshade-on/off same-camera image | Contour data actually renders; relief visibly changes offline, not just source/layer presence. |
| YOS-08 | Offline search and routes from representative districts; missing data/access cases | Results and graph routing use the packaged revision; direct connectors/access limitations are honest; no network needed. |
| YOS-09 | Profile samples vs independent elevations; 3D pitch/edge and performance where enabled | Units, NoData and profile behavior are correct; no 3D outside-footprint terrain or unreviewed device regressions. Otherwise capability is disabled. |
| MOR-01 | Rights/source matrix, landmark/extent review | Approved source or approved original work with recorded constraints; Minas Tirith and Mordor both present in coherent geography. |
| MOR-02 | Library/open map, pan/zoom and landmark search offline | Map is explicitly fictional, clear and usable; search returns fictional results without network. |
| MOR-03 | Draw route and pin, save, terminate/relaunch, reopen in Create/Navigate | Geometry, name, pins, world ID and selection persist; only the selected fictional route appears. |
| MOR-04 | Simulated GPS inside synthetic bbox, outside bbox, denied/unavailable permission | No live location or heading appears, no permission is requested solely for Mordor, no map match/auto-switch/recenter; real maps continue to work. |
| MOR-05 | Fictional/real maps with deliberately overlapping numeric coordinates; switch both ways | No route, pin, search result, or overlay crosses world domains; no stale route remains. |
| MOR-06 | Inspect internal route save, legacy/unknown-world import, share/export paths | No synthetic coordinate appears as WGS84 GPX; unsupported export fails explicitly; legacy real routes load without modification; unknown domains fail closed. |
| MOR-07 | Missing graph, elevation, terrain and offline network | Line creation works; unsupported controls/profile/measurements are disabled or clearly explained, with no real-data fallback. |
| BOTH-01 | Pack install/import, corrupt file, interruption, low disk, rollback if those workflows change | No loss of prior maps/routes; verify actual installer behavior and fix or explicitly block a release that cannot meet this gate. |
| BOTH-02 | Existing Tahoe/Glacier Create, Navigate, layers, routing, search and saved-route regressions | No change to existing behavior or user data; route world migration defaults correctly. |
| BOTH-03 | Portrait, landscape, small phone, Dynamic Type, VoiceOver and physical-device offline | Controls and labels are accessible; interactions work; performance and memory baselines recorded. |

Existing baseline commands from the repository root:

```sh
python3 scripts/test-native.py fast
scripts/test-web.sh
python3 -m unittest Tests.test_contour_pack_contract Tests.test_poi_classification -v
node --test Tests/map-layer-contract.cjs Tests/web-built-regions.cjs
```

Add candidate-specific pack, fictional-domain, storage/migration and UI tests;
the existing suites alone do not cover either new map. Update
`Tests/web-built-regions.cjs` deliberately: it currently asserts that
Yosemite is absent. `scripts/test-region-coverage.py` currently loops over
Tahoe/Glacier only; extend it or invoke the parity validator directly for the
candidate. Example, after defining the actual bbox and paths:

```sh
python3 scripts/validate_coverage_parity.py \
  --footprint="$YOSEMITE_BOUNDS" \
  --base "$CANDIDATE/base.pmtiles" \
  --terrain "$CANDIDATE/terrain.pmtiles" \
  --contours "$CANDIDATE/contours.pmtiles"
```

Use `--bounds="$YOSEMITE_BOUNDS"` for negative-west bbox values when invoking
the component builders. Verify their current `--help` and dependencies before
running. `build_region.py --dry-run` still writes a log and catalog, so point
it at the unique staging directory; neither dry-run nor `--only` demonstrates
a complete pack. The rulebook's sample rollback command references
`project.pbxproj` at the root; the actual file is
`TrailMap.xcodeproj/project.pbxproj`. Do not suppress backup errors.

## Release and handoff

The coordinator produces one report per candidate with source and permissions
decisions, coverage and capability matrix, file hashes, actual agent
assignments, modified files, tests and screenshots, performance, known gaps,
and the rollback/promotion boundary. Separate evidence for simulator, web,
physical device and offline operation. Mark all unrun manual gates as not run.
Do not label the maps production-ready until the required gates pass.
Install or publish only when that action is authorized; report any incomplete
gates rather than representing them as passed.

Suggested first agent assignment:

> Read this plan and the map rulebook. Work only in your assigned lane
> directory. Return a concise source/contract report with concrete evidence,
> warnings and a pass/fail/blocked decision. Do not build, install, publish,
> change shared files or invent missing facts. The coordinator will integrate
> your results and authorize the next stage.
