# Route-bearing map pack expansion

Status: build preflight and source intake. This plan proposes the selection
policy; it does not declare any new pack or itinerary ready to publish.

## Rulebook at a glance

| Gate | Existing rule | Addition for this expansion |
| --- | --- | --- |
| Coverage | Use an authoritative polygon, a padded usable footprint, supported geometry, and gateway fixtures. | Test the advertised polygon against every relevant payload, not just the bounding box. Test route lines between vertices as well as the vertices. Keep current Tahoe approaches and test the Nevada side explicitly. |
| Inputs | Pin sources and credits. OSM requires attribution and applicable ODbL obligations. | Record source version/date, hash, terms, redistribution status and derivation per artifact. A publicly viewable route is not evidence that its track may be redistributed. |
| Itinerary | Use evidenced endpoints/anchors and graph geometry; validate reference distance, continuity, access and elevation; editorial approval before release. | Record dated closure, seasonal restriction, permit, land/access, and shuttle checks separately from popularity. Unknown or conflicting access means review, not automatic approval. Never imply live conditions offline. |
| Route selection | Existing batch sizes are trial/editorial scope; schema v2 has no fixed route count. | Rank eligible, distinct outings using reproducible evidence. Stop at the end of approved worthwhile routes or a measured pack/QA limit, not a per-park quota. |
| Format | Schema-1 map manifest; optional package-owned `routes.sqlite` schema v2; stable IDs and exactly one detail per published route. | **Gap:** the repo has consumers, fixtures, and a validator but no committed reproducible draft-to-approved schema-v2 producer or approval manifest. Add that producer before any route-bearing expansion; do not relabel v1 drafts. Keep user routes separate. |
| Compatibility | Exact map revision and declared graph/elevation dependencies; checksum/byte validation, atomic replacement. | Test new install, upgrade and rollback from the existing Tahoe revision. Revalidate previously included routes against new dependencies; don't carry forward old graph/DEM files because a visual map happens to load. |
| Distribution | Exact ZIP inventory, immutable tagged HTTPS asset, verify anonymous bytes and digest before updating the catalog. | Measure compressed and installed bytes by component, plus download, install and cold offline load. For route-bearing packs, generate the repository-wide schema-v2 compressed routes index from the exact shipped SQLite, verify its compressed digest, upload it as an immutable asset, and update the catalog last. Washington's 400,000,000 byte limit remains Washington-specific; record limits for new Standard packs before release. |
| Acceptance | Offline map/search/routing and included route verification on device. | Also test access gates, start/end and gap fixtures, route-list performance in dense regions, and attribution from the map. Never advertise routes merely because the draft generator exited successfully. |

Source of record: `data-pipeline/PACK-DISTRIBUTION.md`,
`Plans/TrailMap-Route-Package-Contract.md`,
`Plans/TrailMap-Tahoe-Route-Database-Runbook.md`, and
`Plans/TrailMap-Yosemite-Route-Expansion-Procedure.md`.

## Dynamic selection proposal

1. **Discover candidates.** Begin with official recommended hikes, maintained
   trailheads, and permitted agency/OSM hiking geometries. A named trail is not
   automatically a viable outing; capture the intended start, finish,
   direction, and variant. Retain separate provenance for the itinerary,
   centerline, popularity, and access evidence.
2. **Reject or defer unsuitable candidates.** Before ranking for release,
   exclude known prohibited or closed routes. Defer ambiguous legality,
   unverified geometry, missing compatible map coverage, and clear route
   quality failures. Permanent or seasonal permits do not inherently exclude
   a route if documented and reviewed. Merge reversed or renamed copies and
   near-identical itineraries by corridor, trailhead, destination, and trip
   type; retain a variant only when it changes the outing materially.
3. **Rank within each region.** Use a reproducible hierarchical sort rather
   than a falsely precise universal score: (a) evidence tier, (b) relative use
   within the same comparable source and season, (c) official itinerary
   prominence when no direct count exists, (d) uniqueness of gateway,
   destination and corridor coverage, then (e) stable route ID. Tiers are:
   route- or trailhead-specific measured use; official featured routes or
   demand evidence scoped to the actual outing; maintained documented local
   routes with no comparable use dataset. On shared counters use the result at
   trailhead/corridor level, not as an individual itinerary's count. Keep
   periods, operating days, direction and sampling limitations; don't compare
   raw counts from incompatible placements or treat missing evidence as zero
   use. Park counts and NVUM estimate regional demand only; permits issued can
   reflect caps, not actual demand. No commercial scraping, user location
   collection, or fabricated counts.
4. **Scale depth by supply and demand, not a fixed quota.** Region popularity
   controls review order and how much of the ranked queue is worth validating;
   network size and distinct candidate supply control how much there is to
   include. Large high-demand regions continue through deeper batches because
   additional outings remain popular and distinct. Small parks stop naturally
   when their few distinct qualified outings are approved. A region must not
   receive filler merely because it is large, and a popular small park must
   not be truncated merely because its footprint is small.
5. **Review and allocate coverage.** Review highest-ranked outings first.
   Give major gateways a meaningful set of distinct outings before adding
   closely overlapping variants. Allow documented overrides for trailhead
   coverage or a legitimate signature route, never to bypass access or
   provenance. Generate the suggested queue deterministically; keep the
   decision log (evidence tier, period, dedup group, approval, exclusion and
   override reason) outside the installable archive.
6. **Determine the count from measured stopping conditions.** Include
   approved, distinct outings until the useful candidate pool is exhausted or
   the next addition would exceed measured pack, browse/render, or review
   capacity. Additional candidates with little independent coverage and no
   material use evidence move to a ranked deferred queue. Zero approved outings
   means no included catalog, not generated filler. Record counts at each gate
   and incremental route payload bytes; reruns with frozen inputs should
   reproduce the same selection. Do not set production caps or numeric scoring
   weights until pilot measurements justify them.

Evidence references:
[NPS trail counter methods](https://home.nps.gov/articles/000/ips-visitor-use-modeling-lessons.htm),
[Yosemite visitor-use studies](https://www.nps.gov/yose/learn/nature/visitor-use.htm),
[NPS park visitation](https://www.nps.gov/subjects/socialscience/visitor-use-statistics-dashboard.htm),
[USFS NVUM](https://www.fs.usda.gov/about-agency/nvum),
[OSMF attribution](https://osmfoundation.org/wiki/Licence/Attribution_Guidelines).

## Pack workstreams

| Pack | Scope and first coverage gate |
| --- | --- |
| Tahoe / Desolation | Preserve existing usable coverage; union all authoritative Desolation Wilderness with the verified current Tahoe Rim Trail full loop and its gateway approaches. Use a **5 km metric buffer from the loop** as the initial build target, not a GPS accuracy claim; keep longer verified approach corridors as needed. Acquire reproducible inputs on **both** sides of the state line, validate each TRTA segment and real trailhead connectors, then regenerate and cross-check base, DEM, contours, places, graph, and route elevation. Plan in a metric CRS; serialize WGS84. No legacy compact graph/DEM reuse. |
| Marin County | Whole county hiking coverage including Point Reyes and Tam/Muir Woods; use an official county boundary, check coastal/island handling, and preserve useful trailhead approaches without silently substituting a Golden Gate NRA footprint. Split route review by land manager and gateway. |
| Pinnacles National Park | Official park polygon, trail networks and both entrance approaches. East and West are separate access gateways, not a through driving connection. Check agency advisories and closures before approving itineraries. |
| Banff National Park | Treat as a Canadian data pack, not a USFS/NPS adaptation. Use the official park boundary and Parks Canada trails under the applicable Open Government terms; verify attribution, accuracy disclaimers, elevation coverage, Alberta/BC clipping, and gateway approaches. Do not assume USGS 3DEP, PAD-US, or US-only OSM extract automation applies. |
| Huddart Park | San Mateo County park footprint and public approaches; verify connectors and preserve lawful access without claiming coverage of neighboring parks. A small catalog is expected if few itineraries qualify. |

Useful public sources identified for preflight include the
[Tahoe Rim Trail Association segment list](https://tahoerimtrail.org/maps-trail-info/),
[TRPA ReferenceTrails](https://maps.trpa.org/server/rest/services/ReferenceTrails/MapServer),
[NPS public trails](https://mapservices.nps.gov/arcgis/rest/services/NationalDatasets/NPS_Public_Trails/MapServer/0),
[Pinnacles official trail guide](https://www.nps.gov/pinn/planyourvisit/trails.htm),
[Pinnacles entrance warning](https://www.nps.gov/pinn/planyourvisit/directions.htm),
[California State Parks routes](https://data.ca.gov/@california-department-of-parks-and-recreation/recreational-routes),
[San Mateo County trails](https://data.smcgov.org/Environment/San-Mateo-County-trails/pap8-kg7r),
[Marin County GIS open data](https://share-open-data-marincounty.hub.arcgis.com/), and
[Parks Canada trails](https://open.canada.ca/data/en/dataset/64a90e8d-5bc0-4027-8645-b5881b4068d4).
Each source still requires pinned revision/date, terms, redistribution review,
and geometry inspection before use.

Compare the assembled Tahoe loop leg by leg against current segment descriptions;
do not use a single approximate mileage as proof of completeness. Keep
source/footprint preflight, local pack generation, and release verification
as separate stages. No publication is implied by this plan.
