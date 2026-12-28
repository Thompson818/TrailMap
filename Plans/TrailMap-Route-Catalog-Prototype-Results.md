# Yosemite route-catalog prototype results

Date: 2026-12-28  
Status: working prototype; generated candidates are **not editorially approved production data**

## Summary

The recipe-driven route-catalog pipeline proposed in `TrailMap-Route-Catalog-Scaling-Architecture.md` has been implemented and exercised on ten Yosemite cases:

1. Half Dome via the John Muir Trail
2. Nevada Fall Mist Trail / John Muir Trail loop
3. Cathedral Lakes
4. Four Mile Trail
5. John Muir Trail Happy Isles → Tuolumne Meadows fixture
6. Vernal Fall via the Mist Trail
7. Yosemite Falls Trail to the top of Yosemite Falls
8. Clouds Rest from Tenaya Lake
9. Panorama Trail from Glacier Point to Happy Isles
10. Sentinel Dome

The expanded test supports the core scaling hypothesis: once a regional source index exists, hike candidates can be generated from trail-network geometry in seconds rather than by manually finding and cleaning one GPX file per hike.

Measured machine results on this computer:

- one bulk regional OSM extraction and conversion: **10.43 s**
- cold-terrain generation for all ten routes: **14.61 s**
- fully warm regeneration for all ten routes: **7.24 s**
- total graph routing time, warm: **0.44 s** for all ten routes
- structural validation: **pass**
- Swift TrailMap route-model compatibility: **10/10 pass**
- compressed app-compatible route JSON total: **234.6 KB** for all ten routes

Small timings vary with system load, but the order-of-magnitude result is consistent.

## Implemented prototype tools

| Path | Purpose |
| --- | --- |
| `data-pipeline/route_catalog/yosemite-pilot-recipes.json` | Version-controlled anchors, ordered legs, trip type, corridor constraints, snapping limits, and agency reference stats. |
| `data-pipeline/route_catalog/fetch_overpass_index.py` | Prototype extractor. Performs one bulk regional Overpass query and converts it to the cached index shape expected from a future pinned-PBF extractor. |
| `data-pipeline/route_catalog/router.py` | Builds a routable trail network from retained OSM ways, filters access/highway classes, snaps anchors, applies route-relation corridor constraints, and assembles directed legs. |
| `data-pipeline/route_catalog/terrain.py` | Terrarium tile cache/profile sampler using the same general elevation-processing family as the existing pipeline. |
| `data-pipeline/route_catalog/build_yosemite_pilot.py` | End-to-end candidate generation, metrics, GeoJSON/GPX/TrailMap JSON export, review artifacts, and timing instrumentation. |
| `data-pipeline/route_catalog/validate_yosemite_outputs.py` | Structural validation for continuity, topology, export consistency, elevation coverage, endpoint/landmark checks, and Swift-validation evidence. |
| `data-pipeline/route_catalog/osm_index.py` | Direct PBF extraction experiment retained for comparison/future compiled implementation. |

Main outputs live in `data-pipeline/build/yosemite-route-catalog/`:

- `routes.json` — machine-readable prototype catalog and metrics
- `route-candidates.json` — detailed generation/debug artifact
- `route-review.geojson` — review geometry and snapped endpoints
- `output-validation.json` — automated validation result
- `nps-overlay-validation.json` — spatial agreement checks against NPS centerlines for the two largest reference-distance exceptions
- `swift-interchange-validation.txt` — native Swift decode/validation evidence
- `process-time-summary.json` — machine-time breakdown by pipeline stage
- `build-metrics-expanded-cold-terrain.json` — expanded cold-terrain timing run
- `build-metrics.json` — latest warm-cache timing run
- `routes/*.geojson`, `routes/*.gpx`, `routes/*.trailmap-route.json`

## Input extraction and network build

### OSM extraction

Direct Python scanning of the 1.3 GB California PBF was too slow for interactive development: the initial sharded experiment had not completed after about nine minutes and was stopped. For the prototype I pivoted to a single bulk Overpass extraction of the Yosemite test envelope. This tests the downstream pipeline without one request per hike, but it is not the desired production dependency.

Bulk extraction result:

| Stage | Time |
| --- | ---: |
| Overpass query/download | 6.872 s |
| Conversion/cache write | 3.559 s |
| **Total extraction/index build** | **10.430 s** |
| Cached compressed index size | **2.0 MB** |
| Raw downloaded OSM JSON | **11.3 MB** |

Retained content:

- 111,147 nodes
- 1,740 ways
- 23 relevant route relations
- 857 POIs/anchor candidates
- OSM timestamp: `2026-12-28T15:01:26Z`
- License: ODbL-1.0, © OpenStreetMap contributors

### Routable network

The prototype network compiled from that index contains:

- 1,628 usable ways
- 106,096 graph segments/edges
- 30 ways skipped by permission/access logic
- 82 ways skipped by highway class
- 0 ways skipped for missing geometry

The network is rebuilt in memory on each run. Warm timing shows this is now a major fixed cost; it should be cached or compiled once per source revision before scaling.

## Route metrics and file sizes

Metric definitions matter. The catalog stores several elevation values rather than forcing them into one ambiguous number:

- **Distance**: length of the complete generated itinerary, including the return leg for out-and-back routes.
- **Full-trip cumulative gain**: cumulative climbing over the complete directed itinerary.
- **Primary-direction cumulative gain**: cumulative climbing from the trailhead/start to the destination/turnaround. For loops this is currently the full loop.
- **Primary-direction net elevation change**: elevation at the destination/turnaround minus elevation at the start. Negative values mean a net descent.

NPS “elevation gain” values often appear closer to net or simplified elevation change than to strict cumulative reversal gain. They remain useful independent checks, but they are not always the same measurement basis.

File sizes below use **KB = 1,024 bytes**. The raw `.trailmap-route.json` files contain full-resolution geometry plus sampled elevation profiles. Gzip size is the more relevant compressed-transfer approximation. A production binary or quantized polyline format should be smaller still.

| Route | Distance, measured vs reference | Reference ratio | Full-trip cumulative gain | Primary gain / net | TrailMap JSON raw | TrailMap JSON gzip | Status |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| Half Dome via JMT | 16.53 mi vs 16.2 mi | 1.020× | 6,108 ft | 5,446 ft / 4,806 ft | 398.9 KB | **41.7 KB** | review: permit/conditional access |
| Nevada Fall Mist/JMT loop | 6.41 mi vs 6.5 mi component sum | 0.986× | 2,627 ft | 2,627 ft / 0 ft loop | 164.8 KB | **18.6 KB** | validated candidate |
| Cathedral Lakes, upper lake | 8.11 mi vs 7.6 mi | 1.066× | 1,474 ft | 1,242 ft / 1,011 ft | 181.5 KB | **19.5 KB** | validated candidate |
| Four Mile Trail, one way | 4.79 mi vs 4.8 mi | 0.998× | 3,306 ft | 3,306 ft / 3,220 ft | 122.5 KB | **14.1 KB** | validated candidate |
| JMT Happy Isles → Tuolumne fixture | 21.90 mi vs 22.0 mi | 0.995× | 7,327 ft | 7,327 ft / 4,574 ft | 499.0 KB | **53.2 KB** | validated candidate |
| Vernal Fall via Mist | 2.93 mi vs 3.0 mi component sum | 0.976× | 1,246 ft | 1,132 ft / 1,019 ft | 75.4 KB | **8.2 KB** | validated candidate |
| Yosemite Falls | 6.43 mi vs 7.2 mi | 0.893× | 3,348 ft | 2,922 ft / 2,503 ft | 219.0 KB | **22.7 KB** | review: reference-distance mismatch |
| Clouds Rest | 12.13 mi vs 14.0 mi | 0.866× | 3,197 ft | 2,472 ft / 1,747 ft | 266.2 KB | **28.1 KB** | review: reference-distance mismatch |
| Panorama Trail, Glacier Point → Happy Isles | 8.80 mi vs 8.2 mi | 1.073× | 1,286 ft | 1,286 ft / -3,180 ft net descent | 204.0 KB | **22.8 KB** | validated candidate |
| Sentinel Dome | 2.16 mi vs 2.0 mi | 1.079× | 567 ft | 480 ft / 393 ft | 46.3 KB | **5.6 KB** | validated candidate |
| **Total** | — | — | — | — | **2,177.6 KB** | **234.6 KB** | — |

Distance agreement is strong for seven of ten routes. Yosemite Falls and Clouds Rest are deliberately flagged rather than auto-approved. Half Dome is flagged because physical trail existence does not establish permit/seasonal availability.

## Machine-time breakdown

### High-level process timing

Cold terrain means the regional OSM index exists but required Terrarium elevation tiles have not been downloaded. Warm means both index and terrain tiles are cached. This table is **machine execution time only**, not analyst/agent working time. An explicit orchestration row is included so the rows sum to each measured pipeline total.

| Process stage | Cold terrain, 10 routes | Warm, 10 routes | Interpretation |
| --- | ---: | ---: | --- |
| Terrain data gathering/downloads | **7.99 s / 54.7%** | 0.06 s / 0.8% | Dominant only when tiles are cold; 57 unique tiles in expanded cold run. |
| Cached OSM index load | 0.23 s / 1.6% | 0.20 s / 2.8% | Small. |
| Routable-network construction | **3.13 s / 21.4%** | **2.68 s / 37.0%** | Largest warm fixed cost. |
| Route generation/routing | 0.37 s / 2.6% | 0.44 s / 6.1% | Very small; not the scaling bottleneck. |
| Elevation profile computation | 0.41 s / 2.8% | 0.61 s / 8.4% | Moderate; scales with route length/sample count. |
| Route export writing | 1.11 s / 7.6% | **1.56 s / 21.5%** | Significant warm cost because verbose JSON/GPX/GeoJSON are written. |
| Catalog/review artifact writing | 0.70 s / 4.8% | 0.78 s / 10.8% | Moderate fixed cost. |
| Orchestration and unattributed machine overhead | 0.66 s / 4.5% | 0.91 s / 12.6% | Process startup, file/cache behavior, and route-loop time not assigned to the measured substages. |
| **Pipeline machine total** | **14.61 s / 100%** | **7.24 s / 100%** | Excludes one-time OSM extraction and separate validation. |
| Validation, measured separately | ~0.57 s | ~0.57 s | Python structural validation plus Swift decode validation. |

One-time OSM source gathering is another **10.43 s** in the prototype. Thus a mostly cold end-to-end prototype run is about **25 s** including extraction, terrain downloads, generation, and export for ten routes.

### Per-route cold/warm totals

| Route | Cold total | Warm total | Warm routing only |
| --- | ---: | ---: | ---: |
| Half Dome via JMT | 1.888 s | 0.570 s | 0.042 s |
| Nevada Fall loop | 0.210 s | 0.312 s | 0.058 s |
| Cathedral Lakes | 1.969 s | 0.480 s | 0.163 s |
| Four Mile Trail | 0.679 s | 0.252 s | 0.011 s |
| JMT fixture | 3.094 s | 0.800 s | 0.075 s |
| Vernal Fall | 0.106 s | 0.133 s | 0.006 s |
| Yosemite Falls | 0.766 s | 0.272 s | 0.014 s |
| Clouds Rest | 0.330 s | 0.312 s | 0.010 s |
| Panorama Trail | 0.984 s | 0.243 s | 0.026 s |
| Sentinel Dome | 0.446 s | 0.143 s | 0.034 s |

Some cold routes are fast because they reuse terrain tiles already needed by overlapping routes. Shared terrain caching is working as intended.

### Wall-clock development time

The machine table above must not be read as total working time. Retrospective reconstruction from file timestamps gives the following approximate wall-clock breakdown for the prototype implementation and ten-route expansion work. It is approximate because wall-clock task logging was not yet instrumented; future route-catalog sessions should record these intervals directly.

| Work category | Approximate elapsed time | What was included |
| --- | ---: | --- |
| Initial prototype tooling implementation | 16 min | OSM extraction experiments, cache format, network/router, terrain sampler, first builder, first generation run. |
| Initial validation and debugging | 18 min | Geometry checks, elevation-metric analysis, export-format failure, Swift compatibility failure/fix, permit warning logic, cold/warm timing iterations. |
| Initial methods/results documentation | 6 min | First results document, file-size table, timing table, limitations. |
| Expanded route research and recipe authoring | 17 min | Official NPS reference lookup, endpoint/anchor inspection, relation/corridor tests, adding Vernal/Yosemite Falls/Clouds Rest/Panorama/Sentinel recipes. |
| Expanded generation and timing runs | 2 min | Ten-route generation, clean cold-terrain run, warm run. |
| Expanded validation and exception investigation | 4 min | Structural validation, Swift validation, Yosemite Falls/Clouds Rest reference investigation, NPS overlay comparison. |
| Expanded documentation and time-summary artifacts | 3 min | Expanded tables, process-time summary, validation writeup. |
| Status/coordination and unallocated transitions | 1 min | Rounding and brief user/status interruptions. |
| **Approximate total wall-clock working time** | **67 min** | Covers this implementation/expansion session only; excludes the earlier route-source research pilot and architecture design. |

This breakdown explains the apparent mismatch: **machine execution is seconds, but developing trustworthy route recipes currently takes tens of minutes**. Most wall-clock effort goes into validation, debugging, endpoint/reference reconciliation, and documentation—not GPS geometry acquisition or shortest-path routing.

Operational conclusions:

1. **Route GPS/geometry gathering is no longer the main per-route cost.** One regional extraction serves all ten routes.
2. **Cold data gathering still matters.** First-time terrain downloads dominate cold machine generation, though overlapping hikes share tiles efficiently.
3. **Warm machine processing is dominated by fixed network compilation and export/profile serialization**, not shortest-path calculation.
4. **The largest human/agent cost is route-definition reconciliation and validation**: exact endpoints, route variants, mismatched official mileage, permit/seasonal metadata, and whether a published statistic describes the same itinerary.
5. **Reviewer minutes are still not measured independently.** That requires the graphical review interface; the wall-clock numbers above are agent development time, not a finished editorial-review benchmark.

## Validation results

Automated validation is recorded in `output-validation.json` and currently passes with no structural problems.

Checks performed:

- all expected output files exist and are non-empty
- GeoJSON parses and matches candidate geometry
- GPX XML parses and has the same point count as generated geometry
- TrailMap JSON geometry counts match generated geometry
- every exported elevation sample has an elevation value
- no generated geometry step exceeds 250 m
- out-and-back and loop routes return exactly to their start
- point-to-point routes have the expected nonzero endpoint separation
- unresolved anchor list is empty
- the Nevada Fall loop passes within **2.81 m** of Clark Point
- the Panorama route passes within **62.16 m** of Illilouette Fall
- the Yosemite Falls route reaches the Yosemite Falls Overlook exactly in the generated network geometry
- Half Dome, Clouds Rest, and Sentinel Dome endpoint elevations match their expected summit elevations within 6.4 m or less
- all ten `.trailmap-route.json` files decode and validate with TrailMap’s actual Swift route model

Geometry continuity summary:

| Route | Geometry points | Elevation samples | Max consecutive-coordinate spacing | Start/end separation |
| --- | ---: | ---: | ---: | ---: |
| Half Dome via JMT | 2,205 | 1,066 | 91.63 m | 0.0 m |
| Nevada Fall loop | 956 | 414 | 65.02 m | 0.0 m |
| Cathedral Lakes | 859 | 523 | 69.04 m | 0.0 m |
| Four Mile Trail | 692 | 310 | 91.00 m | 2,563.26 m |
| JMT fixture | 2,540 | 1,411 | 130.99 m | 22,790.46 m |
| Vernal Fall | 403 | 190 | 54.94 m | 0.0 m |
| Yosemite Falls | 1,707 | 415 | 56.62 m | 0.0 m |
| Clouds Rest | 1,243 | 782 | 88.35 m | 0.0 m |
| Panorama Trail | 1,041 | 568 | 66.19 m | 1,493.95 m |
| Sentinel Dome | 155 | 140 | 56.26 m | 0.0 m |

The larger spacing values are long source-geometry vertices in OSM ways, not routing jumps. There were no discontinuities over 250 m.

### Compatibility bug found and fixed

The first generated `.trailmap-route.json` files failed TrailMap's Swift decoder because generation metadata was placed in `route.provenance` using a catalog-specific shape. The production model expects `provenance.packRefs` and `provenance.warningCodes`. The exporter now:

- writes standards-compatible `route.provenance`
- moves detailed recipe/metrics provenance to a top-level `catalogProvenance` field ignored by the legacy decoder
- embeds the sampled elevation profile in the route segment

After the fix, all ten files pass native Swift decode/validation.

### Operational-access validation

Half Dome is intentionally marked `candidate-review-required`, not auto-approved: three generated OSM ways on the final Half Dome/Cables portion are tagged `foot=permit` and also carry conditional access tags. The router correctly treats the physical trail as present, but publication requires dated agency permit and seasonal-status metadata. Geometry existence is not operational availability.

### Nevada Fall reference correction

The initial recipe used a Yosemite Guide reference of 5.8 mi for the Mist/JMT loop. The generated route measured 6.41 mi and passed within 2.81 m of Clark Point, so the geometry appeared to be the intended variant. Reviewing the current NPS trail description showed that NPS describes the Mist Trail as approximately **2.5 mi one way** and the John Muir Trail return as approximately **4 mi one way**, implying roughly **6.5 mi** for the loop. The recipe now uses that same-variant component sum as the comparison reference.

### Yosemite Falls and Clouds Rest review cases

These two expanded cases are important because they show why reference comparison cannot be a simple pass/fail statistic.

**Yosemite Falls**

- Generated round trip: **6.43 mi**
- NPS published round trip: **7.2 mi**
- Ratio: **0.893×**, so the route is flagged for review
- However, spatial comparison against the exact NPS `Yosemite Falls Trail` centerline shows median sampled separation of **2.55 m** and **94.3%** of sampled OSM vertices within 15 m.
- The NPS named centerline itself measures about **3.01 mi one way** to its northern end, close to the generated network before the final overlook/spur portion.

Interpretation: the generated geometry is highly credible. The published mileage likely uses a different endpoint/trailhead basis, older alignment, or rounded conventional mileage. This should be resolved editorially rather than by distorting geometry to hit 7.2 mi.

**Clouds Rest**

- Generated round trip: **12.13 mi**
- NPS published round trip: **14.0 mi**
- Ratio: **0.866×**, so the route is flagged for review
- Spatial comparison against NPS centerlines in the Clouds Rest/Tenaya area shows median sampled separation of **3.84 m**, **90.6%** within 15 m, and **95.3%** within 30 m.
- NPS centerlines do include Clouds Rest-related descriptions, but not one clean named end-to-end route. Roughly summing the relevant NPS centerline components produces approximately **12.7–13.1 mi round trip**, depending on summit/bypass treatment, still below the published 14 mi.
- The final summit-area OSM alignment deviates more from the NPS summit/bypass centerlines than the approach alignment does.

Interpretation: the generated route is plausible and mostly agrees with NPS centerlines, but the summit-area variant and mileage basis need human review. This is exactly the kind of candidate that should enter a review queue rather than auto-publish.

## Elevation interpretation

The elevation numbers are plausible but should not yet be treated as final consumer copy. Important observations:

- Half Dome full-trip cumulative gain is 6,108 ft, outbound cumulative gain is 5,446 ft, and net start-to-summit change is 4,806 ft. NPS publishes 4,830 ft. The close net-value agreement validates the route and terrain endpoints; larger cumulative values additionally count descent/re-ascent.
- Cathedral Lakes shows the same pattern: full-trip cumulative 1,474 ft, outbound cumulative 1,242 ft, net 1,011 ft, compared with NPS 1,000 ft.
- Four Mile Trail is mostly monotonic, so its cumulative 3,306 ft is close to NPS 3,200 ft.
- Vernal Falls net change is 1,019 ft, close to the published 1,000 ft, while cumulative climbing is higher.
- Clouds Rest endpoint elevation is 3,021.6 m versus the tagged summit elevation of 3,028 m, a 6.4 m difference.
- The JMT fixture has substantial rolling terrain. Its cumulative 7,327 ft is materially above its 4,574 ft net change and above the simplified 5,900 ft reference.

Before public display, the product needs a deliberate convention. Recommended behavior:

1. store all three machine values;
2. display cumulative gain for the exact trip because it is more useful for effort estimation;
3. label it clearly as cumulative gain;
4. keep agency-published gain as comparison metadata rather than silently overwriting measured values;
5. use the final pinned Yosemite DEM, not only prototype Terrarium z13, before editorial approval.

## Licensing and provenance

- Route geometries are derived from OpenStreetMap ways/relations and are therefore ODbL-derived data. They must remain separable from proprietary/closed catalog metadata and carry correct attribution and share-alike handling.
- Overpass was only an extraction mechanism for the prototype; production inputs should be pinned OSM extracts or a versioned internal derivative.
- NPS values are used as reference metadata and validation checks, not as copied route geometry in this prototype.
- Terrarium elevation tiles are the same source family used by the existing terrain pipeline, but distribution terms and final DEM choice still need a release review.
- No AllTrails, Wikiloc, Strava, Gaia, onX, CalTopo, or other commercial catalog data was used.

## Limitations and next implementation steps

1. **Replace prototype Overpass extraction with pinned production input.** Live Overpass is acceptable for this pilot but not a scalable or reproducible production dependency. Implement a compiled/osmium-based regional extractor or preprocessed source bundle keyed to the same California snapshot used for map data.
2. **Cache the compiled network.** Warm generation currently spends roughly 37% of total time rebuilding 106k edges in memory. Persist the network or build it once per source revision and reuse it across recipes.
3. **Reduce export cost.** Verbose interchangeable JSON/GPX/GeoJSON is useful for validation but expensive relative to routing. Production should use quantized/binary geometry plus compressed elevation profiles while retaining a lossless/provenance artifact internally.
4. **Add a real review UI.** `route-review.geojson` is useful structurally, but reviewers need the existing web map plus profile, anchor labels, relation/way provenance, warnings, reference comparisons, and NPS overlay evidence.
5. **Measure reviewer minutes.** Machine generation is fast; the next bottleneck is human/editorial resolution of cases like Clouds Rest and Yosemite Falls.
6. **Extract and surface permit/access metadata.** Half Dome demonstrates the need. Geometry existence must not be interpreted as open or legal access.
7. **Resolve route-product variants.** Cathedral Lakes currently targets Upper Cathedral Lake only; Clouds Rest summit/bypass treatment and Yosemite Falls endpoint/mileage basis need editorial decisions.
8. **Finalize elevation methodology.** Compare Terrarium z13 with the production Yosemite DEM and decide how much smoothing/thresholding to expose in user-facing cumulative gain.
9. **Integrate route-only publication.** The catalog is not yet connected to `routes.sqlite`, pack catalogs, or native search UI. Route-only revisions should not force base-map rebuilds.
10. **Expand test coverage.** Add cases with missing relations, winter alternatives, one-way restrictions, closed/abandoned ways, cross-region long trails, and partial map coverage before scaling beyond Yosemite.

## Bottom line

The prototype meets the initial machine-time target by a wide margin: ten Yosemite routes regenerate in about **7.2 s warm**, and total graph routing is only about **0.44 s**. The main scaling work is not basic route generation. It is source indexing, review UX, endpoint/reference reconciliation, elevation-stat conventions, licensing/provenance, export optimization, and publication integration.
