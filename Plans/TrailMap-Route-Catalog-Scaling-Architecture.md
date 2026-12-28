# TrailMap route catalog: build from map data, review by exception

Build a separate, repeatable route-catalog stage on top of each region's existing map inputs. Automate candidate discovery, geometry assembly, and measurement. Keep the choice of what a hike actually is in a small reviewable recipe. Do not make GPX hunting, downloading tiles, or a new routing engine prerequisites.

Prototype implementation and measured Yosemite results are documented in `TrailMap-Route-Catalog-Prototype-Results.md`.

## Inputs and boundaries

- Reuse the pinned OSM PBF from the map build, including relations, member roles, and full-resolution ways. The existing California PBF is available for the prototype; record its snapshot and use refreshed pinned inputs for publication. Extract once per snapshot with complete relation dependencies, not one request per hike. Retain full geometries before selecting what belongs in the pack.
- Reuse the region graph for connectivity, legal direction, and assembling missing legs; use `places.sqlite` as a starting point for named trailheads, junctions, and destinations. Enrich these with agency sources when anchors are missing or ambiguous. Existing `graph.sqlite` stores endpoints, direction flags, and meters, not the source IDs/roles or full access metadata needed for curation. Add a build-time sidecar mapping source feature IDs to graph edges, with names and access tags. Graph row IDs are valid only within a graph revision; recipes use source anchors and coordinates, not row IDs. Do not extract routes from generalized display PMTiles.
- Reuse the region's elevation grid/DEM and the existing TrailMap profile behavior (`TrailMap/TahoeRouting.swift`: 25 m sampling, median smoothing, 3 m reversal threshold). Share or parity-test the offline batch implementation rather than inventing another ascent method. The Tahoe elevation grid does not cover Yosemite: use a Yosemite DEM built from the map pipeline inputs and report incomplete coverage rather than filling it with zeroes.
- Use agency hike lists for hike names, priority, trailheads, variants, and independent reference stats; use NPS/USFS geometry for checks and network gaps. Use license-vetted GPX only when it adds something the graph cannot supply. Track provenance and licensing per route/geometry, keep ODbL-derived assets separable, and resolve redistribution before public export. No commercial catalog scraping or production reliance on Waymarked.

## Build and review

1. **Index once.** For the region footprint and gateway/corridor context, index named trail relations, trailheads, destinations, existing recipes, and agency hike lists. Match by stable source IDs first, then aliases plus location/connectivity. Rank primarily by the agency's featured hikes, not how many OSM ways a name matches. Deduplicate candidate itineraries by start, route shape, destination, and shared geometry; keep deliberately different variants.
2. **Generate drafts.** Where a complete source route matches the trip, assemble ordered member geometry, checking directions, gaps, roles, and alternatives. Where a named trail is only part of the hike, route ordered required anchors over approved graph corridors. A version-controlled recipe contains `id`, `name`, `variant`, `tripType` (`out-and-back`, `loop`, `point-to-point`), stable start/end and ordered via anchors, allowed or required corridors, and published comparison references. Reverse a legal outbound leg for an out-and-back; specify distinct ascent/return legs for mixed variants. Never use unrestricted shortest path, add a straight-line gap, or infer an open trail from a line on a map. Flag no path, ambiguous snaps, or restrictions instead.
3. **Measure the exact trip.** Compute distance from the full resolved geometry, and cumulative gain/loss from the directed profile over the same complete itinerary. Store reported agency values separately with source, variant, and distance basis; compare like for like rather than averaging them. Queue broken continuity, large endpoint or summit elevation discrepancies, missing DEM coverage, access issues, and mismatched stats for review. Treat permits, seasonal cables, and closures as separate, dated agency metadata; never label a route open solely because it is present in the graph.
4. **Review once, then review changes.** Show draft geometry over the existing web map with labeled anchors, profile, provenance, agency comparison, and warnings. Approve, fix anchors/corridors, or reject. Only approved hikes enter the public hike catalog initially; source routes and drafts remain distinct. On an update, rerun affected recipes and retain approval only when the reviewed route, metrics, and relevant inputs are unchanged. Material changes go back to review.
5. **Publish separately.** Prototype build outputs `route-candidates.json`, `route-review.geojson`, and `routes.json` (approved versioned catalog with stable IDs, variant/trip shape, full geometry, metrics, and provenance). Use the region build convention in `data-pipeline/build_region.py`, but publish route-only revisions without rebuilding base, terrain, or contours and without overwriting the existing pack catalog with a partial build. Validate dependency revisions and pack coverage explicitly. Preserve full cross-region itineraries and mark partial map coverage; never show clipped geometry with full-trip stats as if they describe the same line. Defer `routes.sqlite` and native catalog UI until the workflow is proven; existing route bundles can verify app interoperability.

Cache by recipe and resolved dependencies: graph/corridor source versions, DEM/profile version, and relevant review inputs. Batch spatial lookups and parallelize independent regions/recipes after indexing. Start with conservative component-level invalidation if finer-grained dependencies are not yet reliable. A changed route name or anchor should not cause a new source download or map rebuild. Keep the review report and approved artifact deterministic for identical inputs.

## Sub-minute route-production plan

The Yosemite prototype demonstrates two different benchmarks that must not be conflated:

- **Machine generation:** already below one minute per route. Warm ten-route generation was 7.24 s total, or roughly 0.13–0.80 s per route, plus fixed network/catalog work.
- **End-to-end publishable-route development:** not yet below one minute. The expanded five-route batch took roughly 23 minutes of coarse wall-clock work for research/recipe authoring, generation/timing, validation/exception investigation, and documentation—about 4.6 minutes per added route, dominated by recipe definition and reconciliation rather than computation.

The three largest measured prototype time sinks were initial validation/debugging (18 min), expanded route research/recipe authoring (17 min), and initial tooling implementation (16 min). Tooling implementation amortizes toward zero across many routes. At scale, the recurring bottlenecks are therefore **recipe research/authoring**, **validation and exception reconciliation**, and **review/publish workflow**. Machine routing itself is not a meaningful bottleneck.

### Target operating budget

For routine auto-matched candidates, target this end-to-end budget:

| Step | Target routine time | How it is achieved |
| --- | ---: | --- |
| Candidate discovery and official reference matching | 0 s marginal | Prebuilt per-region opportunity index; no per-route web hunting. |
| Recipe synthesis | 0–5 s | Automatic trailhead/destination/junction/corridor proposal from the index. |
| Geometry generation and measurement | 1–5 s | Cached network, cached terrain, batch export. |
| Automated validation summary | 1–5 s | Validation risk score with only actionable exceptions shown. |
| Human scan/approval | 20–40 s | Batch review UI with map, profile, reference comparison, warnings, and keyboard approve/edit/reject. |
| Publish metadata/catalog update | 1–5 s | Incremental catalog writer. |
| **Routine total** | **about 25–60 s** | Applies to clean, auto-matched candidates, not exceptional routes. |

A strict guarantee that **every** route takes under a minute is not realistic because some official descriptions are ambiguous or inconsistent. The practical service-level objectives should be:

- machine generation p95 under 60 s per route even when measured independently;
- routine end-to-end median under 60 s per approved route;
- p80 under 90 s;
- ambiguous exception routes may take several minutes, but they must be a shrinking minority and should never block the clean batch.

### Eliminating the recurring time sinks

1. **Replace per-route research with a region opportunity index.** Build one structured `route-opportunities.json` per region from agency hike pages/tables, NPS/USFS centerlines, OSM relations, trailheads, peaks, lakes, waterfalls, and priority rankings. Store canonical names, aliases, variants, official stats, source URLs, trailhead coordinates, destination hints, and confidence. Route development then selects an indexed opportunity rather than searching the web.
2. **Synthesize recipes automatically.** Add a recipe synthesizer that proposes `tripType`, start/end anchors, required junctions, and allowed corridor relations. Use stable source IDs and a curated alias/gazetteer index. common cases should need no hand-written JSON: simple named trail, trailhead-to-destination out-and-back, loop with named ascent/return corridors, and point-to-point shuttle.
3. **Make endpoint ambiguity explicit before generation.** The synthesizer should rank candidate endpoints and show the chosen snap locations. If multiple plausible endpoints exist, require a single reviewer choice up front instead of letting the failure surface later as a mileage mismatch.
4. **Use risk-scored validation, not uniform validation.** Automatically separate clean candidates from exceptions using continuity, endpoint snap distance, access tags, relation-role anomalies, official distance ratio, elevation sanity, and NPS-centerline agreement. Auto-advance only low-risk routes; queue exceptions with a concise reason. Do not spend equal reviewer time on Sentinel Dome and Clouds Rest.
5. **Build the review UI for batch throughput.** One screen should show the route over the existing web map, anchor pins, elevation profile, generated vs official metrics, warnings, and provenance. Keyboard actions: approve, edit endpoint, choose alternate variant, reject, next. The reviewer should never edit raw JSON for routine corrections.
6. **Precompute and cache region inputs.** Terrain tiles, compiled routing network, anchor spatial index, relation geometry, and agency-centerline spatial indexes should be region artifacts. Route edits invalidate only dependent candidates, not the entire network or map pack.
7. **Parallelize machine work and batch file output.** Generate independent recipes concurrently after the shared network load. Write compact catalog records; GeoJSON/GPX can be optional review/export artifacts rather than mandatory per-route publication copies if export I/O becomes significant.
8. **Instrument wall-clock work directly.** Record timestamps for opportunity selection, recipe edit, generation, validation review, approval, and publish. Report median/p80/p95 per route separately from machine seconds. Do not reconstruct timing from file modification times.

### Implementation order

1. Structured Yosemite opportunity index for the top 25–50 hikes.
2. Recipe synthesizer for the four common trip shapes.
3. Risk-scored validation report.
4. Batch review UI.
5. Regional precomputation/caching and parallel generation.
6. Measured timing trial on 20 additional Yosemite routes before scaling to another region.

Success criterion for the timing trial: at least 70% of clean candidates move from selection to validated draft in under 60 seconds each, with exceptions clearly separated rather than silently forced through.

## Yosemite acceptance pilot

Use a small slice from the existing California snapshot and build only the graph/sidecar, places, and elevation coverage required for the trial. Compare Half Dome via JMT round trip (multi-leg, with an official benchmark), the Nevada Fall loop (different outbound and return legs), Cathedral Lakes (no single source relation; explicitly select the lake/spurs), and Four Mile Trail (simple one-way case). Add a separate John Muir Trail fixture for partial regional coverage, not a full-JMT build. Validate endpoint placement, trip shape, continuity, permissions, metrics conventions, elevation sanity, and missing-DEM behavior. Benchmark against the official reference for each matching itinerary; do not use a blanket distance/gain tolerance to auto-approve.

Measure cold index time separately from warm regeneration, reviewer minutes per approved hike, share of candidates needing manual geometry edits, and whether a one-recipe change avoids map rebuilds. Initial targets, not measured results: warm one-recipe regeneration under a minute and routine review under five minutes per hike. After Yosemite, exercise the same flow on an existing Tahoe pack before increasing coverage. If most drafts still need manual line edits, improve source/anchor matching before scaling the catalog.
