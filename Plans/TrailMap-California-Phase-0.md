# TrailMap California
## Phase 0 architecture and Luna 6 handoff

### Confirmed scope

Build a private web app with statewide California browsing and hands-on quality review in Yosemite, Tahoe/Desolation, and Mount Diablo/East Bay. Use National Map data for the topographic base. Let users switch layers, place successive waypoints, route along any connected mapped trail or road, and view elevation versus distance. If the selected points cannot connect on the available mapped network, draw a direct segment and identify it as direct geometry. Initial route creation does not split by activity type or filter paths by access tags.

Users select a map extent and export a geospatial PDF while online. They then open the PDF in iPhone TrailMap offline. The web app does not need offline tiles or offline routing in this phase. This document defines the implementation for Luna 6 after review.

### Implementation specifications

- [Architecture and code handoff](TrailMap-Implementation-Handoff.md) defines the native iPhone map and route editor, the configurable layer system, agency boundary sources, and the web repository and agent work packets.
- [Web and iPhone UI specification](TrailMap-UI-Spec.md) defines layout, interactions, layer controls, route editing, and print preview.
- [Build test matrix](TrailMap-Build-Test-Matrix.md) defines fixture, browser, data, GeoPDF, pilot, and native acceptance cases.

Phase 0 includes the **Land Boundaries** overlay with a master switch and agency filters. Future imagery and iPhone rendering reuse the same release catalog. The iPhone plan includes browsing the TrailMap basemap and creating routes with the shared API. Native area downloads and offline route calculation have separate milestones.

## 1. Where trail mapping products get their data

| Product | Publisher's description | Relevant lesson |
| --- | --- | --- |
| CalTopo | MapBuilder Topo combines USGS datasets, OpenStreetMap (OSM), and high-resolution lidar where available. CalTopo identifies OSM as the source of MapBuilder Overlay trail and road data. The route editor can snap to different source networks. | Combine USGS terrain with a navigable OSM graph. Keep source provenance and style trail detail by zoom. [CalTopo base layers](https://training.caltopo.com/all_users/base-layers/layers), [overlays](https://training.caltopo.com/all_users/overlays/overlay-desc), [snap tools](https://training.caltopo.com/all_users/objects/lines-and-polys) |
| AllTrails | Its map layer uses Mapbox, OSM and other sources. Dashed trail segments are from OSM. Its custom map tool uses a derived database of OSM ways split into segments. AllTrails separately hand-curates its verified routes and does not verify every OSM segment. | Treat a mapped segment, a permitted connection, and a reviewed itinerary as distinct. Matching source inputs does not reproduce the verified route catalog. [Map legend](https://support.alltrails.com/hc/en-us/articles/11555324555924-AllTrails-map-legend), [verified routes](https://support.alltrails.com/hc/en-us/articles/4410231246100-Verified-routes-vs-OSM-OpenStreetMap-segments), [segment methodology](https://support.alltrails.com/hc/en-us/articles/360019246411-OSM-derivative-database-derivation-methodology) |

Set a pilot benchmark for comparable quality. Compare route coverage, visible detail, geometry, connectivity and access against dated agency records and known routes. Use commercial maps as visual references during manual review. Build from the original licensed data sources.

## 2. Source catalog

Use the [National Map Downloader](https://apps.nationalmap.gov/downloader/) to explore datasets and [TNMAccess](https://tnmaccess.nationalmap.gov/api/v1/docs) to discover versions and staged download URLs. Use product-specific endpoints where needed. Build and serve TrailMap tiles from the actual GIS products. [National Map GIS downloads](https://www.usgs.gov/the-national-map-data-delivery/gis-data-download)

| Data | Recommended source and use | Initial refresh proposal |
| --- | --- | --- |
| Elevation, contours, hillshade | USGS **3DEP seamless 1/3 arc-second DEM**, roughly 10 m. Hold server-side as Cloud Optimized GeoTIFFs (COGs). Derive contour and hillshade tiles and sample elevations from the same dataset. Record CRS, vertical datum and resolution for each input. Evaluate 1 m bare-earth data after baseline benchmarking. [Elevation products](https://www.usgs.gov/faqs/what-types-elevation-datasets-are-available-what-formats-do-they-come-and-where-can-i-download), [DEM reference systems](https://www.usgs.gov/faqs/what-projection-horizontal-datum-vertical-datum-and-resolution-a-usgs-digital-elevation-model) | Monthly discovery. Rebuild affected terrain grids with a processing buffer. |
| Hydrography, labels, roads, boundaries | USGS **3DHP** for streams and water bodies where coverage is available. Use a pinned **NHD** fallback in uncovered areas and check watershed seams. Use **GNIS** for named features, and National Map transportation/administrative layers for base context. [3DHP and legacy products](https://www.usgs.gov/3d-hydrography-program/access-3dhp-data-products), [National Map themes](https://www.usgs.gov/the-national-map-data-delivery/gis-data-download) | Monthly check for revisions. Record source version by theme and region. |
| Connected trails and roads | **Geofabrik California OSM PBF**, with adjacent data if needed for a verified border buffer. Preserve way/node IDs, route relations, access tags, surface, barriers, bridges/tunnels and direction. [California extract](https://download.geofabrik.de/north-america/us/california.html), [regional snapshots and diffs](https://download.geofabrik.de/technical.html) | Weekly full rebuild from a pinned extract. Adopt diffs if measurements justify the complexity. |
| Agency trail inventory | **USGS National Digital Trails** in the National Transportation Dataset is the first comparison layer. It already aggregates federal, state and some local trails. Pull **NPS Public Trails**, **USFS National Forest System Trails** and **California State Parks Recreational Routes** for pilot gaps, access attributes and newer records. Evaluate BLM and local agency feeds where the pilot exposes gaps. [USGS trail origins](https://www.usgs.gov/national-digital-trails/qas-about-usgs-trail-data), [NPS service](https://mapservices.nps.gov/arcgis/rest/services/NationalDatasets/NPS_Public_Trails/FeatureServer), [USFS downloads](https://data.fs.usda.gov/geodata/edw/datasets.php?xmlKeyword=National+Forest+System+Trails), [California State Parks GIS](https://www.parks.ca.gov/?page_id=29682) | Monthly inventory check. Use source IDs and spatial review to prevent catalogs from double-counting the same trail. |
| Boundaries and management | Use **BLM SMA**, **NPS unit boundaries**, **USFS EDW forest boundaries**, and **California State Parks boundaries**, with **PAD-US** and selected **CPAD** coverage for additional protected lands. The prototype queries PAD-US Manager Name geometries per pilot for the four visible agency filters. Expose them as a Land Boundaries overlay with agency filters. See [boundary source and geometry rules](TrailMap-Implementation-Handoff.md#land-boundaries-is-a-phase-0-overlay). [PAD-US Web Services](https://www.usgs.gov/programs/gap-analysis-project/science/pad-us-web-services), [CPAD](https://calands.org/cpad/) | On published releases. |
| Restrictions and closures | Use managing agency notices and published rules. Start with reviewed pilot records tied to segments or applicable areas, source URL, activity, effective dates and last check. [Yosemite stock use](https://www.nps.gov/yose/planyourvisit/stock.htm), [Yosemite biking](https://www.nps.gov/yose/planyourvisit/biking.htm), [East Bay bicycle restrictions](https://www.ebparks.org/safety/biking/no-biking-areas) | Check at each pilot publication and when evaluating a known closure. The app exposes source age and coverage. |

Keep each source independently reproducible. Track original source IDs, URLs, release and retrieval dates, CRS, bounds, license, attribution, checksums, output counts and QA state. Build the initial routing topology from OSM. Route across any connected included road or trail; do not filter by activity/access tags in this initial product scope. Keep agency inventory as separate provenance/comparison data until conflation, IDs and data terms are reviewed. The browser prototype can query small pilot slices from Overpass for interactive evaluation, but production and statewide refreshes use pinned regional extracts and our own reproducible build pipeline.

Show credits on both the web map and PDFs. Keep raw agency data and OSM-derived data traceable and review per-dataset terms. OSM is distributed under ODbL. Document how to satisfy attribution and derived-database obligations before making the prototype public or sharing extractable map data. Keep any conflation edits versioned so their provenance can be audited. [OSMF attribution](https://osmfoundation.org/wiki/Licence/Attribution_Guidelines), [OSMF produced works](https://osmfoundation.org/wiki/Licence/Community_Guidelines/Produced_Work_-_Guideline), [USGS terms](https://www.usgs.gov/faqs/what-are-terms-uselicensing-map-services-and-data-national-map)

## 3. Application and storage architecture

    USGS products + OSM extract + agency data
                         |
          Ingest, normalize, validate and version
                         |
         +---------------+----------------+
         |               |                |
    PMTiles + style  Routing tables   DEM COGs
         |               |                |
    MapLibre web     Private API and export worker
         |               |                |
         +--------- Route, profile and GeoPDF
                                           |
                                 iPhone TrailMap offline

- **Web client.** TypeScript, Vite and MapLibre GL JS. Toggle trails, agency inventory, contours, hillshade, hydrography, roads, place names and public land individually. Render the editable route as a separate overlay. Provide a layer/source inspector with dates and provenance. Use an original TrailMap style, with zoom-dependent labeling and detailed trail geometry at hiking zooms. [MapLibre layer specification](https://maplibre.org/maplibre-style-spec/layers/)
- **Map delivery.** Use GDAL/PROJ for GIS conversion, Osmium or pyosmium for OSM, and Tippecanoe for vector PMTiles. Publish theme archives, optional hillshade, glyphs, style, and a release manifest behind HTTP range requests. Begin with a local range-capable server. Use object storage if hosting warrants it. Verify range requests, caching and authorization. Immutable theme files let a trail data refresh reuse unchanged terrain and hydrology. [PMTiles](https://docs.protomaps.com/pmtiles/), [creating PMTiles](https://docs.protomaps.com/pmtiles/create), [Osmium extraction](https://docs.osmcode.org/osmium/latest/osmium-extract.html)
- **Private API.** Python API, PostgreSQL/PostGIS and pgRouting, with one bounded PDF worker. A single Docker Compose deployment is enough to start. Protect both API and map artifacts if hosted. Use IndexedDB for local route drafts and preferences. A saved route keeps its geometry, waypoint order, profile, warnings and source release so a refresh does not silently change it.
- **Coordinates.** Use WGS84 longitude/latitude for the API and GeoJSON, Web Mercator for browser tiles, and geodesic calculations or a verified local projection for ground measurements. Keep the web and print layer IDs consistent so the iPhone can reuse the style and artifacts in a future phase.

### Data refresh and rollback

1. Discover revisions and stage inputs. Validate schema, coverage, CRS, layer counts, source fingerprints and paginated service completeness. Record upstream failures and source age. A failed fetch cannot replace a usable release.
2. Build normalized source tables, tiles, graph and terrain products from pinned snapshots. Keep buffer data at the state boundary, tile seams and terrain edges. Start with a repeatable weekly vector/graph build and a separate terrain build only when inputs change. Add diff ingestion and regional rebuilds when measurements demonstrate value.
3. Run pilot route, restriction, coverage, elevation and GeoPDF regressions before promotion. Treat major unexpected feature-count and geometry changes as review items. Publish release-specific artifacts before advancing a single active manifest pointer. Keep the previous release for rollback.
4. Pin each route calculation and export to a release. If an older release has been retired, preserve the saved route geometry and tell the user before rebuilding or exporting against newer data. Track peak RAM and scratch disk, download and build time, artifact bytes, and transfer per map session.

### Why pgRouting

Use a single routable graph containing included road and trail classes, with stable source-edge IDs and directed travel where source geometry requires it. Use PostGIS spatial indexes for bounded edge search and pgRouting for pathfinding. Start with an area-bounded edge search and expand it before returning a no-path result. Test long routes and dense metropolitan areas. If this is too slow for statewide use, benchmark prebuilt or partitioned routing behind the same API. Retain source access fields for display and future policy without splitting current routes by activity. [PostGIS radius search](https://postgis.net/docs/ST_DWithin.html), [pgRouting project](https://github.com/pgRouting/pgrouting)

- **Graph.** Split OSM ways at shared junctions and access changes. Preserve direction, grade separation, barriers, surface, trail class and route relations. Crossing geometries can trigger a review. They cannot silently create an intersection. Preserve complete ways as needed to connect adjacent extracts.
- **Editor.** Snap clicks to candidate positions along eligible edges within a bounded radius. Show each snapped point, let users move and undo it, and calculate the path between consecutive waypoints. On a disconnected leg, provide a clear explanation and preserve the prior route. If a manual segment is added, label it visibly and keep it distinct from a snapped route.
- **Route behavior.** The general planner routes over any connected road or trail in the selected release. It has no hiking/biking/horseback profiles. Keep source access tags and agency notices in provenance so an explicit, sourced closure can be represented and reviewed as the route-quality layer matures. If no connected path exists, return a direct leg with an explicit direct/manual classification instead of claiming it follows a mapped path.
- **Elevation.** Sample final route geometry by cumulative geodesic distance at an interval appropriate to the DEM, with a sample cap for long routes. Bilinearly interpolate from intersecting COG windows in the raster CRS. Keep elevations, distances and gain/loss internally in meters. Apply a documented filter before summing ascent/descent, label missing samples and partial totals, and expose the source resolution and datum. Link the elevation chart cursor to its map position. Test with synthetic profiles and reference points. Bare-earth samples at bridges or tunnels may differ from the travelled surface.

### API contract for the first build

| Interface | Minimum fields |
| --- | --- |
| Map release | Release ID, bounds, style URL, theme archives, attribution and dated input versions. |
| Route request and result | Ordered waypoint names and coordinates plus release ID. Return snapped positions, ordered per-leg geometry, network/direct classification, snap distance, source edge IDs and distance. Preserve restriction/source notes when present, without introducing activity profiles. |
| Elevation profile | Route geometry or route ID and DEM version. Return ordered distances and elevations, point coordinates, unit system, gain/loss, source resolution and any gaps. |
| PDF export | Release ID, map extent, page orientation, chosen layers, optional route geometry and warning status. Return a job status and a private, expiring download link. |

## 4. GeoPDF export and iPhone compatibility

1. Drag and resize a print rectangle. Preview portrait or landscape and map scale. Start with one north-up US Letter page and the chosen web layers, optional route, scale, north arrow, source credits and access warnings. Phase 0 web layer switches choose what appears in the PDF. Interactive layer switches inside the PDF are outside this initial acceptance target.
2. Render the map extent deterministically with pinned style and inputs. The first spike can use headless MapLibre, a calculated georeferenced extent and GDAL/PROJ for georeferencing and layout. Correctly account for the print projection, ground scale and page margins. Use GDAL's ISO 32000 encoding and one map viewport. Preserve vector text and linework where practical after verifying readability and size. [GDAL GeoPDF driver](https://gdal.org/en/stable/drivers/raster/pdf.html)
3. **Test interoperability before building out statewide styling.** The current iPhone importer expects one page, one PDF viewport, and GEO measure fields for the bounding box and control points. It fits an affine transform in latitude and longitude. A PDF that GDAL recognizes can still fail at import or place the location marker incorrectly. Test portrait and landscape, small and maximum planned extents, and independent control points at the center and near corners. If needed, scope a projection-aware importer correction before relying on the exports. [Current TrailMap importer](../TrailMap/Geo.swift)
4. Verify actual import and the location overlay with a known location in the exported area while offline. Validate print scale and north direction. A reasonable prototype target is at most 10 m of georeferencing error at the independent points, with live GPS uncertainty measured separately. A visually correct PDF alone does not pass.

### Storage targets

| Location | Target and measurement |
| --- | --- |
| Browser | Fetch visible tiles on demand. Cache ordinary HTTP requests. Store drafts and preferences locally. Keep statewide tiles, raw DEMs and the graph on the server. |
| iPhone | Aim for **10 MB or less** for a representative Letter topo PDF, starting around 220 dpi. Verify legibility and file sizes in each pilot before setting an export limit. Add a size estimate or a resolution option if measurements warrant it. |
| Build and hosting | Measure input bytes, scratch space, peak RAM, and published volume by theme, plus HTTP bytes for representative browsing. The California OSM input alone is on the order of a gigabyte. Apply zoom-based simplification, prune attributes used by neither UI nor routing, keep only useful releases, and test for missing trails before reducing tile sizes. [Geofabrik California listing](https://download.geofabrik.de/north-america/us/california.html) |
| Later native offline maps | Evaluate clipped regional packs with selected layers and zooms, advertised sizes, and shared styles. Keep interactive downloads out of Phase 0. |

## 5. Pilot acceptance and implementation order

| Pilot | Checks |
| --- | --- |
| Yosemite | Compare NPS and OSM trail coverage. Test a designated stock route, a posted stock exclusion such as the Mist Trail, a bike connection, and an elevation profile with steep terrain. [NPS stock rules](https://www.nps.gov/yose/planyourvisit/stock.htm), [NPS bike routes](https://www.nps.gov/yose/planyourvisit/biking.htm) |
| Tahoe/Desolation | Compare USFS inventories and trail geometry. Test a long route, valid connections at the edge of the visible area, steep profiles, and bike/horse restrictions confirmed by the managing unit. Include a border-buffer case near Tahoe and check a bicycle exclusion against the published Tahoe Rim Trail management plan. [Trail management plan](https://tahoerimtrail.org/wp-content/uploads/2017/03/Trail-Managment-Plan-Tahoe-Rim-Trail-System_Signed.pdf#page=45) |
| Mount Diablo/East Bay | Compare state and regional park coverage. Test multi-use, unknown-access and posted exclusion cases at dense junctions, and a route crossing jurisdictions. The California Riding and Hiking Trail is a candidate multi-use reference. [East Bay trail reference](https://www.ebparks.org/trails/interpark/california-riding-hiking) |

1. **Prove the critical path on a real pilot slice.** Build a TrailMap-readable GeoPDF and demonstrate connected network routing, direct fallback and a DEM-backed elevation profile. Use deterministic fixtures for connected, disconnected, and grade-separated cases. Complete both checkpoints before investing in statewide tile styling.
2. **Build source adapters and statewide browsing.** Publish the manifest and topo layers. Support zoom, toggles and trail inspection statewide. Label pilot validation coverage separately from statewide browsing. Provide a documented refresh command and local deployment.
3. **Build waypoint editing and elevation.** Test named points, move/delete, undo, unit changes, disconnected paths, and profile/chart agreement. Report comparable route latency across the pilots. Start with a warm p95 target under two seconds for ordinary pilot routes, subject to measurements.
4. **Finish export and refresh tests.** Verify map selection, layer choices, warnings, source credits, control points and offline use in iPhone TrailMap. Re-run regressions after a source refresh and verify rollback.
5. **Report trail quality and storage.** Build a named catalog of at least ten comparison cases per pilot. Across the cases, cover trail presence, length, lateral alignment, naming, junction continuity and access for all modes. Record missing and duplicate segments and unknown-access miles. As proposed pilot targets, account for at least 95% of the agreed reference trail length within a 20 m comparison corridor, manually review outliers and legitimate reroutes, and require zero forbidden edges in known restriction tests. These are engineering targets to review after baseline measurements, not claims of surveyed map accuracy. Report performance and measured map/PDF sizes. Use this evidence to decide whether to expand quality review beyond the pilot areas.

Luna 6 should deliver source code, reproducible data adapters and refresh instructions, a private web build, pilot fixtures/results, an example route and elevation chart, at least one verified GeoPDF, and measured build and storage costs. The initial review should focus on route access behavior, the hardest georeference fixture and data refresh reproducibility.
