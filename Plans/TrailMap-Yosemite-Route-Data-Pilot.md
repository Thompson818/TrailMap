# TrailMap Yosemite route-data pilot

**Status:** research pilot only; no production Yosemite route database has been built.  
**Target region:** rank 1, Yosemite National Park, from `data-pipeline/inventory/california-region-candidates.json`.  
**Evidence artifacts:** [`data-pipeline/research/yosemite-route-pilot/`](../data-pipeline/research/yosemite-route-pilot/)  
**Reproducibility script:** [`run_pilot.py`](../data-pipeline/research/yosemite-route-pilot/run_pilot.py)

## Executive answer

A useful public route foundation exists, but there is **no single comprehensive, legally reusable database of Yosemite hiking itineraries with GPX geometry** that TrailMap can simply copy.

The practical foundation is a hybrid database:

1. **NPS Yosemite open trail centerlines** — authoritative, current, machine-readable, and strongly reusable as federal public data, but they are physical trail segments, not user-facing hikes. The live pilot query found 1,394 trail features and 701.2 raw `YOSE_GIS_mi` miles before filtering. Only 655 features carry one of 150 non-null `TRLNAME` values; many physical segments are unnamed.
2. **OpenStreetMap route relations** — 41 `route=hiking|foot` relations intersect the Yosemite park area. These include many important named trails and long-distance routes, and their geometry can be redistributed under ODbL with attribution/share-alike. They are closer to routes, but still are not complete consumer hiking products.
3. **Long Hikes** — the closest existing public “database of hiking routes” found. It has stable records, licenses, verification metadata, GPX/GeoJSON downloads, and 11 records associated with Yosemite. However, only 2 of those 11 currently include redistributable line geometry: the John Muir Trail (ODbL) and Pacific Crest Trail (CC BY 4.0). Most Yosemite records are route concepts without reusable tracks.
4. **Commercial and user-track catalogs** — AllTrails, Wikiloc, Strava, Gaia, Hiking Project/onX, CalTopo, and similar services have broad Yosemite coverage, but their terms generally limit use to personal/non-commercial access or prohibit bulk copying/re-hosting. They should not seed TrailMap's database without a license or partnership.
5. **TrailMap must create its own curated hike layer.** Consumer products such as “Half Dome day hike,” “Cathedral Lakes,” or a specific backpacking loop are compositions of official centerlines, OSM relations, trail-network ways, junction choices, trailheads, and metadata. That editorial layer is the missing piece.

## Pilot scope and method

The pilot intentionally sampled representative cases instead of building the full database:

| Case | Why it was chosen |
| --- | --- |
| Mist Trail | short signature day route; tests alternatives and mixed member names |
| Half Dome Trail | destination spur with an exact NPS named-centerline counterpart |
| Clouds Rest Trail | longer backcountry route present as an OSM relation but absent as an exact NPS trail name |
| Upper Yosemite Fall Trail | steep valley route with NPS/OSM naming differences |
| John Muir Trail | long-distance route crossing far beyond the region boundary |
| Cathedral Lakes | negative control: a popular hike with no one-to-one route object in the pilot indexes |

Artifacts produced:

- `osm-relation-index.json` — 41 OSM route relations intersecting the Yosemite OSM area.
- `nps-trail-samples.geojson` — sampled named NPS centerline features and rich attributes.
- `waymarked-route-samples.geojson` — normalized WGS84 geometry for the five sampled OSM relations.
- `trailmap-interchange/*.trailmap-route.json` — five trial conversions into TrailMap v1 route interchange.
- `gpx-derived/*.gpx` — derived GPX conversions for the same five samples; these are conversion evidence, not original source GPX files.
- `longhikes-yosemite-index.json` — filtered Yosemite records from the public Long Hikes dataset.
- `external-samples/longhikes/john-muir.gpx` plus `release.txt` and `trail.toml` — an actual existing public GPX sample with provenance.
- `route-metrics.json` — distance and research-estimated elevation gain/loss for the five validated sample routes.
- `pilot-validation.json` — machine-readable metrics and validation results.
- `swift-interchange-validation.txt` — native Swift decode/archive/validate/restore results.

## What public route data already exists

| Source | What exists for Yosemite | Format/access | Redistribution suitability | Main limitation |
| --- | --- | --- | --- | --- |
| [Yosemite NPS Trails open data](https://www.arcgis.com/home/item.html?id=d9b51b4e011d4ebda836ce3a356b9b8d) | Authoritative park-maintained trail segment centerlines, trail attributes, bridges/tunnels | ArcGIS FeatureServer; GeoJSON/PBF query; export metadata includes shapefile, GeoJSON, KML, GeoPackage, file GDB, CSV/Excel | Strong: federal public data/public-domain basis, but retain NPS disclaimer and check for third-party contributions | Centerlines, not curated hikes; many segments unnamed; operational status not equivalent to open/safe/legal access |
| [NPS trail descriptions](https://www.nps.gov/yose/planyourvisit/trails.htm) and trailhead mileage PDF | Official narrative descriptions, trailhead regions, mileage/permit context | HTML/PDF | Public information; scrape/extract manually or with care | Not machine-readable geometry or GPX |
| NPS Public Trails national FeatureServer | Normalized servicewide public trail centerlines | ArcGIS FeatureServer/MapServer | Strong in principle | The endpoint returned HTTP 502 during this pilot, so it was not validated live; use as a secondary source after availability checks |
| [USGS National Digital Trails](https://www.usgs.gov/national-digital-trails) | Aggregated official trail centerlines from federal land managers | National/state downloads and ArcGIS services | Strong: USGS/National Map public-domain framing | Aggregation lag; normalized schema; large extracts; still centerlines rather than hikes |
| OpenStreetMap route relations | 41 hiking/foot relations intersect Yosemite, including JMT/PCT sections and many local trails | Overpass, OSM API, Geofabrik PBF | Reusable under ODbL with attribution/share-alike | Coverage is mapper-driven; roles/alternatives/superroutes must be validated; not every popular hike has a relation |
| [Waymarked Trails](https://hiking.waymarkedtrails.org/) | Ordered/assembled displays of OSM relations; detail API embeds geometry; elevation endpoint exists | Public JSON detail API; historically per-route GPX | Data is ODbL, but the site's usage terms say GPX is for visitor convenience and mass download is not allowed | Not a bulk production source; `/geometry/gpx` returned 404 in the pilot; use OSM extracts or replicate the open backend instead |
| [Long Hikes](https://longhikes.org/data/) | 11 Yosemite-associated records; JMT and PCT have downloadable tracks; excellent provenance schema | Bulk JSON/CSV/GeoJSON/GPX and stable per-trail files | Records CC0; each track keeps its source license (JMT ODbL, PCT CC BY 4.0) | Long trails/routes rather than comprehensive day-hike catalog; most Yosemite entries lack redistributable tracks |
| AllTrails | Extensive curated Yosemite hike pages and geometry | GPX export for some users/routes; no public bulk API | **Not suitable without license/partnership**; terms grant personal, non-commercial use and restrict copying/republication | Strong coverage but proprietary |
| Wikiloc | Many user GPX tracks | Per-track downloads | Generally personal-use/no bulk/rehosting without permission | User-track copyright and inconsistent route quality |
| Strava | User routes/activities and heat information | Own-route export/API | Not suitable; restrictive API/storage/redistribution rules | Not a reusable trail database |
| Gaia GPS / Outside | User tracks/routes and map layers | User exports | No general third-party catalog redistribution right | User/generated or licensed content |
| Hiking Project / onX | Curated trail pages, historically a public API | API deprecated; current access controlled | No lawful bulk path identified without onX permission | Partnership/licensing required |
| CalTopo | User/shared map geometry and high-quality planning tools | GPX/KML/GeoJSON export | Commercial redistribution requires licensing/consent | Not a free bulk catalog |
| Outdooractive | Tour database and real B2B API | API by approval | Possible partnership or open-data-flagged subsets | Not open by default |
| Blogs/independent GPX posts | Often high-quality curated exact itineraries | GPX downloads | Use only with author permission when no license is stated | Rights are ambiguous; scaling requires many permissions |

## Live pilot results

### OSM relation inventory

The Overpass area query returned **41** `type=route` relations with `route=hiking` or `route=foot` intersecting the Yosemite park area. “Intersecting” is important: long routes such as the JMT, PCT sections, Theodore Solomons Trail, and Huckleberry Trail extend beyond the park and must be clipped or modeled as cross-region routes.

The inventory includes signature local trails (Mist, Panorama, Pohono, Four Mile, Snow Creek, Half Dome, Clouds Rest, Sentinel Dome, Yosemite Valley Loop, Upper/Lower Yosemite Fall), Tuolumne-area trails (Dog Lake, Lembert Dome, Sunrise Lakes, Ten Lakes), Wawona/Mariposa Grove trails, and regional/long-distance routes. The full list is in the appendix and `osm-relation-index.json`.

### NPS centerline inventory statistics

Live queries against the Yosemite NPS FeatureServer found:

| Filter | Features | `YOSE_GIS_mi` |
| --- | ---: | ---: |
| All features | 1,394 | 701.2 |
| `YOSE_InPark='Yes'` | 1,205 | 675.5 |
| `YOSE_Hike='Yes'` | 828 | 603.7 |
| `YOSE_InPark='Yes' AND YOSE_Hike='Yes'` | 758 | 590.9 |
| `OPENTOPUBLIC='Yes'` | 539 | 517.3 |

Important attribute-quality findings:

- 150 distinct non-null `TRLNAME` values cover 655 features; **739 of 1,394 features have no trail name**.
- `DATAACCESS` is `Unrestricted` for all 1,394 features.
- `PUBLICDISPLAY` is `Public Map Display` for 1,329 features and `No Public Map Display` for 65.
- `YOSE_Hike` is `Yes` for 828, `No` for 64, `Unknown` for 499, and null for 3.
- `OPENTOPUBLIC` is null for 854 features, so it cannot be used as the sole public-access filter.
- The layer exposes useful Yosemite-specific fields including `YOSE_Hike`, `YOSE_InPark`, `YOSE_ADA`, `YOSE_PackOrSaddle`, `YOSE_Avg_Slope`, `YOSE_Description`, `YOSE_GIS_mi`, `PUBLICDISPLAY`, `DATAACCESS`, source dates, accuracy, and asset/feature IDs.
- The layer metadata reported a recent data edit date in December 2026, while sample Mist Trail features cite 2019 parkwide LiDAR as a map source. Preserve both edit and source dates.

The official NPS trail-description page says the Yosemite Wilderness has over 750 miles of trail. The GIS mileage totals depend on filters and inventory semantics; do not treat any one raw total as the canonical public trail mileage without a definition.

### Route-by-route trial metrics

The NPS coverage column is a **vertex-based comparison within 15 m against exact queried NPS trail names**. It is a cross-source agreement/composition signal, not an accuracy score. For the JMT, only OSM vertices inside the Yosemite planning bbox were considered.

| Route | OSM/Waymarked result | NPS exact-name result | Pilot interpretation |
| --- | --- | --- | --- |
| Mist Trail, relation 6451906 | 8 main ways; 4.250 km API / 4.253 km computed; one continuous assembled line; no main gaps; 64 m `alternative` appendix | 4 features named `Mist Trail`; 2.536 km; 72.9% of OSM vertices matched within 15 m | The relation is usable but composite: 5 member ways are named `Mist Trail` and 3 are named `John Muir Trail`. Exact-name NPS matching therefore misses the approach/return portion. The alternative appendix is tagged as an abandoned/blocked reroute and must not be naively imported. |
| Half Dome Trail, relation 16315186 | 4 ways; 3.225 km API / 3.225 km computed; one continuous line; no appendices | 1 feature named `Half Dome Trail`; 3.220 km; 96.6% matched within 15 m | Strong OSM/NPS geometric agreement. The OSM composition includes `The Cables`. This is only the final trail/spur, not a complete valley-to-Half-Dome day-hike product, and permit/cable status is external operational metadata. |
| Clouds Rest Trail, relation 16759394 | 4 ways; 15.177 km API / 15.177 km computed; one continuous line | 0 exact NPS features named `Clouds Rest Trail` | OSM has a continuous route relation even though exact NPS name lookup fails. The physical NPS geometry may still exist under null/other names; production matching must use spatial conflation rather than names alone. |
| Upper Yosemite Fall Trail, relation 14418361 | 5 main ways; 5.295 km API / 5.296 km computed; one continuous line; 226 m `alternative` appendix | 1 feature named `Yosemite Falls Trail`; 4.849 km; 94.3% matched within 15 m | Good agreement despite naming differences (`Upper Yosemite Fall Trail` vs `Yosemite Falls Trail`). The relation extends beyond the single NPS named feature and has an alternative requiring review. |
| John Muir Trail, relation 1244828 | 94 ways; 336.554 km API / 336.600 km computed; one continuous assembled line | 36 NPS features named either `John Muir Trail` or `Pacific Crest Trail/John Muir Trail`; 66.066 km in Yosemite; 90.7% of in-bbox OSM vertices matched within 15 m | The relation is continuous and complete as a long-distance trail, but it extends far beyond Yosemite. Production use needs region clipping or cross-region references. NPS naming splits overlapping JMT/PCT sections. |
| Cathedral Lakes | No exact OSM relation in the 41-relation index | No NPS `TRLNAME` match containing `Cathedral` | Negative control confirmed. A user-facing Cathedral Lakes hike must be assembled from JMT/PCT network geometry plus explicit lake-spur junction choices. |

Waymarked API length and pilot-computed geodesic length differed by only **0.003–0.06%** across the five samples, which validates the EPSG:3857-to-WGS84 conversion and endpoint chaining used in the trial.

### Pilot route distance and elevation table

These are **one-way source-route metrics**, not finished consumer hike products. Distances are the validated geodesic lengths of the assembled OSM/Waymarked main geometry. Elevation gain is a research estimate from the Waymarked `way-elevation` endpoint at `simplify=100`, assembled in route order and smoothed with a centered three-sample moving average. Cumulative gain is direction- and methodology-dependent; reversing a route swaps gain and loss. Production profiles should be generated from TrailMap's pinned terrain/DEM data rather than copied from this research endpoint. Machine-readable values are in `route-metrics.json`.

| Route | Direction used for elevation gain | Distance | Estimated elevation gain | Important scope note |
| --- | --- | ---: | ---: | --- |
| Mist Trail | Happy Isles → Nevada Fall area | 4.25 km / 2.64 mi | ~626 m / ~2,053 ft | Source relation only; composite with John Muir Trail member ways. |
| Half Dome Trail (source spur) | JMT junction → Half Dome summit area | 3.23 km / 2.00 mi | Withheld: elevation profile failed summit sanity check | Final spur only, not the complete valley-to-Half-Dome hike. |
| Clouds Rest Trail | Tenaya Lake → JMT/Sunrise Creek junction | 15.18 km / 9.43 mi | ~624 m / ~2,046 ft | Full OSM relation crosses Clouds Rest and descends beyond it; not the same as the popular Tenaya Lake out-and-back hike. |
| Upper Yosemite Fall Trail | Valley floor → upper trail endpoint | 5.30 km / 3.29 mi | ~808 m / ~2,649 ft | Full relation extends beyond the exact NPS `Yosemite Falls Trail` feature. |
| John Muir Trail | Happy Isles/Yosemite → Mount Whitney | 336.60 km / 209.15 mi | ~14,983 m / ~49,156 ft | Entire long-distance route, most of it outside Yosemite. |
| Cathedral Lakes | No one-to-one source route found | — | — | Must be curated from JMT/PCT network geometry plus lake spurs before metrics can be assigned. |

For the [NPS Half Dome via the John Muir Trail itinerary](https://www.nps.gov/yose/planyourvisit/yosemite-valley-trails.htm), NPS lists 16.2 mi round trip and 4,830 ft of gain from Happy Isles. The pilot's 2.00 mi describes only the source spur. The spur's Waymarked profile peaked at 2,385 m, versus the known summit at about 2,694 m; the previous gain estimate is not suitable for use. See the [route catalog scaling architecture](TrailMap-Route-Catalog-Scaling-Architecture.md) for the proposed validation workflow.

The Waymarked elevation service generalized Mount Whitney to about 4,345 m in this sample even though its actual elevation is about 4,421 m, illustrating why these are planning estimates rather than authoritative elevation profiles.

### Existing public GPX trial: Long Hikes JMT

The pilot downloaded the real public JMT GPX, record, and release files from Long Hikes. Findings:

- 6,874 track points in **94 separate GPX `trkseg` fragments**, corresponding to OSM way fragments.
- Within-fragment length measured from the downloaded GPX: 328.98 km; the record reports 335.8 km, so simplification/rounding and measurement methodology must be preserved rather than assumed.
- Endpoint connectivity: all 94 fragments form one connected component, with two degree-one endpoints and no branch endpoints.
- File order: only 25 of 93 consecutive fragment boundaries touch within 1 m; the largest file-order jump is about 168 km.

This is a crucial ingestion lesson: the GPX is a valid connected fragment set, but **not a single ordered navigation track**. A GPX importer must chain and orient fragments before treating it as a route. Merely concatenating `trkpt` elements would create large false jumps.

Long Hikes is still the best existing public model for metadata and provenance: its records are CC0, each track retains source terms, downloads carry `release.txt`, verification compares measured and published lengths, and missing tracks are explicitly explained rather than guessed.

One caution remains: even this high-quality dataset distinguishes publisher, line source, license, and verification in ways that must be normalized carefully. Its High Sierra Camp Loop record currently has no redistributable track, while OSM now has a relation of that name; that is not proof the OSM loop is correct, only a candidate requiring continuity and editorial validation.

## TrailMap compatibility trial

Five Waymarked/OSM routes were converted to TrailMap v1 `trailmap-route` JSON with endpoint control points and full legacy geometry. All five passed structural validation. They were then decoded by the app's actual Swift models, archived through `RouteBundleCodec`, strictly validated, and restored:

```text
clouds-rest-trail.trailmap-route.json: decoded, archived, validated, restored; segments=1 points=2
half-dome-trail.trailmap-route.json: decoded, archived, validated, restored; segments=1 points=2
john-muir-trail.trailmap-route.json: decoded, archived, validated, restored; segments=1 points=2
mist-trail.trailmap-route.json: decoded, archived, validated, restored; segments=1 points=2
upper-yosemite-fall-trail.trailmap-route.json: decoded, archived, validated, restored; segments=1 points=2
```

This proves that external route geometry can use the existing v1/v2 interchange path as **legacy geometry**. It does not yet make the routes graph-native or editable as snapped legs.

Current ingestion gaps:

- iOS imports `.trailmaproute` and TrailMap v1 `.json`, but not `.gpx` (`TrailMap/Library.swift`). GPX is export-only in both clients.
- The web planner exports v1 JSON and GPX (`web/app.js`) but has no route-import flow.
- A route with only `geometry` becomes `legacyGeometry` in v2; it is renderable/exportable but not graph-native.
- Graph edges do not currently carry stable source route names/relation IDs needed to reference a route as graph-native legs.
- There is no pack-side route catalog or route search index analogous to `places.sqlite`/`places.json`.
- Route geometry from these sources is 2D. Elevation should be sampled from TrailMap's pinned terrain/DEM component rather than copied from an unrelated elevation API.
- Route geometry does not encode current closures, permit requirements, cable status, snow/stream hazards, or whether a trail is open.

## Licensing and reuse assessment

| Source class | Practical conclusion |
| --- | --- |
| NPS Yosemite / USGS federal data | Best legal foundation. Federal data is generally public domain, but preserve disclaimers, attribution, source dates, and check for third-party contributions or dataset-specific exceptions. |
| OSM geometry and relations | Reusable under ODbL 1.0 with clear attribution. A redistributed derived database triggers share-alike obligations for the OSM-derived layer. Keep OSM-derived records logically separable and obtain legal review before mixing licensing claims in a proprietary pack. |
| Waymarked Trails | Useful research/validation API. Do not bulk-download from the service; its own usage terms disallow mass download. For production, derive the same relations from pinned OSM extracts or deploy/replicate the open backend. |
| Long Hikes | Metadata/index records are CC0; individual tracks retain source licenses. Suitable for license-aware seed data where a track exists and its license permits redistribution. It is a model to emulate, not comprehensive coverage. |
| Commercial catalogs | Do not scrape or seed the database from AllTrails, Wikiloc, Strava, Gaia, Hiking Project/onX, CalTopo, or TrailLink. Use only through explicit licensing, partnership, or user-initiated import of their own data where terms permit. |
| Independent blogs/creators | Potentially valuable curated hike semantics, but require per-author permission when no license is stated. |

## Recommended route-database architecture

Do not store “a trail,” “an OSM route relation,” and “a user-facing hike” as the same entity. Use three linked layers.

### 1. Canonical trail-network segment layer

Physical centerline segments with provenance:

- stable TrailMap segment ID
- geometry and length
- source feature references: NPS `OBJECTID`/`FEATUREID`/`GlobalID`, OSM way ID, USGS permanent identifier
- names/alt names/descriptions
- surface, trail class/use, slope/ADA/pack-stock/bike fields where available
- public-display/data-access flags
- source edit date, source date, accuracy, license, attribution
- conflation confidence and review status

Sources: NPS Yosemite layer first, OSM ways second, USGS NDT as comparison/gap filler.

### 2. Source-route registry

Machine-readable routes exactly as published by a source:

- OSM relation ID/version/timestamp, name, network, operator, roles, members, superroute parent/child links
- continuity, gaps, branches, alternatives, appendix roles, member-name composition
- license/attribution/source timestamp
- relation geometry either assembled or stored as validated ordered parts

Do not silently promote named ways into routes. If a relation does not exist, record that fact.

### 3. Curated hike-product layer

User-facing routes created and versioned by TrailMap:

```json
{
  "id": "yose-half-dome-day-hike",
  "regionID": "yosemite-national-park",
  "name": "Half Dome via Mist Trail",
  "kind": "day-hike",
  "status": "draft",
  "summary": {
    "distanceMeters": null,
    "gainMeters": null,
    "lossMeters": null,
    "bounds": null,
    "trailheads": []
  },
  "composition": [
    {"type": "osmRelationPart", "ref": "relation/6451906", "role": "main"},
    {"type": "networkSegmentRange", "ref": "trailmap-network/..."},
    {"type": "osmRelationPart", "ref": "relation/16315186", "role": "main"}
  ],
  "geometryParts": [],
  "operational": {
    "permits": [],
    "seasonalNotes": [],
    "closureSource": null,
    "lastReviewedAt": null
  },
  "provenance": [
    {"source": "osm", "license": "ODbL-1.0", "attribution": "© OpenStreetMap contributors"},
    {"source": "nps-yosemite-trails", "license": "us-gov-public-domain", "attribution": "National Park Service"}
  ],
  "validation": {
    "continuity": "unknown",
    "licenseReview": "required",
    "editorReview": "required"
  }
}
```

Examples:

- “Half Dome day hike” is not just relation 16315186; it is a composition of valley approach choices, Mist/JMT segments, Half Dome Trail/cables, plus permit and seasonal metadata.
- “Cathedral Lakes” is a curated composition from the JMT/PCT network plus lake spurs; there is no exact source route object to copy.
- “Yosemite Falls” needs a naming crosswalk between `Upper Yosemite Fall Trail` and NPS `Yosemite Falls Trail`, plus a decision about whether the valley-floor Lower Yosemite Fall walk is part of the product.

## Recommended pack integration

Near-term compatible path:

1. Add a pack-side `routes.sqlite` or compact `routes.json` sidecar beside `places.sqlite` with normalized route names, IDs, bounds, distances, trailhead coordinates, tags, source licenses, and artifact references.
2. Ship initial curated geometry as v1/v2 legacy geometry. This is already proven compatible.
3. Add route-catalog search as an additive endpoint/index rather than overloading the place index.
4. Add a GPX importer that preserves multiple `trkseg` parts, chains/orients fragments only after validation, and exposes discontinuities to the user instead of silently connecting them.
5. Once graph edges carry stable source IDs/relation memberships, convert high-value curated routes from legacy geometry to graph-native legs and pin them to graph revisions through existing `packRefs` provenance.
6. Sample elevation from the region's pinned terrain artifact and store profiles using the existing `TrailElevation`/v2 profile shape.

## Recommended production build sequence

1. **Build a pinned OSM relation extractor** from the existing Geofabrik California PBF rather than scraping Overpass or Waymarked. Preserve relation IDs, member way IDs, roles, tags, and extract timestamps.
2. **Ingest the Yosemite NPS FeatureServer** into a canonical segment table. Record edit date, feature IDs, all public/usage attributes, license/disclaimer, and raw geometry.
3. **Conflate NPS and OSM spatially**, not by names alone. Use exact names as hints; handle overlaps such as JMT/PCT and unnamed NPS segments.
4. **Validate the 41 OSM relations**: continuity, roles, alternatives, superroutes, branch endpoints, park-boundary clipping, member names, surface/SAC tags, and length agreement.
5. **Curate the top Yosemite hike products manually/editorially** over that validated foundation. Start with the valley and Tuolumne high-demand routes rather than trying to auto-generate every possible hike.
6. **Use Long Hikes as a provenance/schema model** and import only license-clean tracks that add value, starting with JMT/PCT if needed.
7. **Separate operational data** (closures, permits, cable status, snow, stream crossings) from geometry and refresh it independently.
8. **Legal review before distribution**, especially ODbL share-alike scope and the boundary between OSM-derived geometry, federal public-domain geometry, and proprietary app data.

## Appendix: OSM hiking/foot relations intersecting Yosemite

| Relation | Name | Network | Tagged distance |
| ---: | --- | --- | --- |
| 19098869 | Alder Creek Trail | lwn | — |
| 17415666 | Big Trees Loop Trail | lwn | — |
| 21006383 | Boundary Lake Trail | lwn | — |
| 19098871 | Chilnualna Falls Trail | lwn | — |
| 16759394 | Clouds Rest Trail | lwn | — |
| 19099682 | Cottonwood Meadow Trail | lwn | — |
| 17909957 | Dog Lake Trail | lwn | — |
| 19100196 | El Capitan Trail | lwn | — |
| 4137055 | Four Mile Trail | lwn | — |
| 19099681 | Grand Canyon of the Tuolumne Trail | rwn | — |
| 17415667 | Grizzly Giant Loop Trail | lwn | — |
| 17415669 | Guardians Loop Trail | lwn | — |
| 16315186 | Half Dome Trail | rwn | — |
| 16490843 | High Sierra Camp Loop | rwn | — |
| 19086357 | Huckleberry Trail | rwn | — |
| 19053828 | Isberg Trail | lwn | — |
| 1244828 | John Muir Trail | rwn | 343.9 km |
| 19086356 | Kibbie Lake Trail | lwn | — |
| 17909958 | Lembert Dome Trail | lwn | — |
| 7157966 | Lower Yosemite Fall Trail | lwn | — |
| 21006382 | Lunch Meadow Trail | lwn | — |
| 17415668 | Mariposa Grove Trail | lwn | — |
| 6451906 | Mist Trail | lwn | — |
| 19100194 | Old Big Oak Flat Road Trail | lwn | — |
| 1244686 | PCT - California Section H | nwn | — |
| 1245492 | PCT - California Section I | nwn | — |
| 6451907 | Panorama Trail | lwn | — |
| 17415670 | Perimeter Trail | lwn | — |
| 6451908 | Pohono Trail | lwn | 19.5 |
| 19053408 | Post Peak Trail | lwn | — |
| 19100193 | Rockslides Trail | lwn | — |
| 20627277 | Sentinel Dome Trail | lwn | — |
| 19099683 | Smith Peak Trail | lwn | — |
| 13695105 | Snow Creek Trail | lwn | — |
| 16759395 | Sunrise Lakes Trail | lwn | — |
| 19098870 | Swinging Bridge Trail | lwn | — |
| 19100195 | Tamarack Flat Trail | lwn | — |
| 16759396 | Ten Lakes Trail | lwn | — |
| 5549623 | Theodore Solomons Trail | rwn | — |
| 14418361 | Upper Yosemite Fall Trail | lwn | — |
| 7709657 | Yosemite Valley Loop Trail | lwn | — |

## Primary source links

- Yosemite NPS Trails open-data item: <https://www.arcgis.com/home/item.html?id=d9b51b4e011d4ebda836ce3a356b9b8d>
- Yosemite NPS FeatureServer: <https://services1.arcgis.com/fBc8EJBxQRMcHlei/arcgis/rest/services/YOSE_Trails/FeatureServer>
- Yosemite Geoportal: <https://yose-nps.opendata.arcgis.com/>
- NPS trail descriptions: <https://www.nps.gov/yose/planyourvisit/trails.htm>
- NPS GIS data disclaimers: <https://www.nps.gov/subjects/gisandmapping/data-disclaimers.htm>
- OSM copyright/ODbL summary: <https://www.openstreetmap.org/copyright>
- Waymarked Trails hiking map: <https://hiking.waymarkedtrails.org/>
- Waymarked usage text source: <https://github.com/waymarkedtrails/waymarked-trails-site/blob/master/django/locale/en-gb/helppages.yaml>
- Waymarked API source: <https://github.com/waymarkedtrails/waymarkedtrails-api>
- Long Hikes data/downloads: <https://longhikes.org/data/>
- Long Hikes JMT page: <https://longhikes.org/trails/john-muir/>
- USGS National Digital Trails: <https://www.usgs.gov/national-digital-trails>
- AllTrails terms: <https://www.alltrails.com/terms>
