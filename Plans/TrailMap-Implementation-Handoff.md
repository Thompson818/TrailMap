# TrailMap implementation handoff

> Current route workflow: use [the Luna 6 redesign contract](TrailMap-Route-Workflow-Luna6.md), [active roadmap](TrailMap-Development-Roadmap.md), and [E2E cases](TrailMap-Route-Workflow-E2E.md). These supersede conflicting workflow and sequencing below.

This guide extends the [California Phase 0 plan](TrailMap-California-Phase-0.md). It defines the shared map contracts, the web app code layout, and the path to the existing SwiftUI iPhone app. The [UI specification](TrailMap-UI-Spec.md) and [build test matrix](TrailMap-Build-Test-Matrix.md) define acceptance behavior.

## 1. Build sequence

| Stage | Deliverable |
| --- | --- |
| Phase 0A | Private California web app. Topographic map, layer controls including land boundaries, general trail/road route editor, elevation chart, and GeoPDF export. Route along any connected mapped trail or road; use a clearly marked direct segment when no connected path is available. Run pilots in Yosemite, Tahoe/Desolation, and Mount Diablo/East Bay. Verify a generated PDF in the existing iPhone app. |
| Phase 0B | Add an independent imagery basemap in a pilot area to prove the layer system. Expand coverage after measuring tile size, inspecting capture dates, and clearing source terms. |
| Phase 1A | Add **Explore** and **Plan** to SwiftUI TrailMap. Render the same release and layer catalog with MapLibre Native. Create and edit routes using the shared API. Keep imported PDFs available under **Library**. |
| Phase 1B | Download selected native map regions and saved routes. View independent offline layers, GPS position, saved route and elevation profile in airplane mode. An on-device route engine is a later milestone with its own graph, storage and access validation. |

Phase 1A provides route creation directly in the app with a network connection. The current offline deliverable is a GeoPDF. Interactive native downloads and offline route calculation have separate milestones so the latter does not constrain the Phase 0 design.

### Route model change: routes contain segments

The web editor is the first implementation target for the revised route model. A **route** is the named saved journey; it contains one or more ordered **segments**. Each segment owns its own name, preset color, ordered control points, accepted/snapped geometry, and elevation profile. Pins are independent route-associated map annotations stored once at route level. Segment numbering is stable within a route and distinct from waypoint order. Shared control points may be referenced by multiple segments without duplicating coordinates.

The elevation chart uses one continuous route-distance axis. Segment 1 begins at distance 0; every subsequent segment starts at the accumulated length of preceding segments. Gaps between segments remain explicit: do not draw a connecting line or invent distance between disjoint segments. Clicking a segment number/name toggles both its map geometry and chart profile without deleting data, changing route totals, or changing the active segment. Hidden segments remain in saved geometry and exports.

The portable interchange is UTF-8 JSON, format trailmap-route, version 1. It is the canonical editable format for web export and native import/export. GPX remains available for compatibility but cannot represent all TrailMap styling/profile/pin data, so it must not be presented as a complete TrailMap backup. Coordinates are WGS 84 [longitude, latitude]; stored distances and elevations are SI metres; display units are presentation-only. Geometry and profile arrays are ordered.

```json
{
  "format": "trailmap-route",
  "version": 1,
  "route": {
    "id": "stable-route-id",
    "name": "Example route",
    "createdAt": "2026-01-01T00:00:00Z",
    "segments": [{
      "id": "stable-segment-id",
      "name": "Approach",
      "color": "#E87932",
      "points": [{"id": "stable-point-id", "name": "Trailhead", "order": 1, "coordinates": [-120.1, 38.9]}],
      "geometry": [[-120.1, 38.9], [-120.095, 38.905], [-120.09, 38.91]],
      "elevation": {"samples": [{"distanceMeters": 0, "elevationMeters": 2100, "coordinates": [-120.1, 38.9]}, {"distanceMeters": 120, "elevationMeters": 2125, "coordinates": [-120.09, 38.91]}], "gainMeters": 25, "lossMeters": 0, "distanceMeters": 120}
    }],
    "pins": [{"id": "stable-pin-id", "name": "Camp", "icon": "campsite", "coordinates": [-120.08, 38.92]}]
  }
}
```

Segments are ordered by array position; segment IDs are unique within a route. Segment color is a validated TrailMap palette value; unsupported values are rejected or mapped with an import warning, never silently discarded. Points are user control points with unique stable IDs and explicit order. Segment geometry is the accepted GPS polyline as ordered WGS 84 coordinate pairs; it preserves snapped/network paths independently from the editable control points. GPX export writes each accepted segment geometry as a track and writes named control points as waypoints. The elevation object carries accepted distance, gain/loss and ordered samples for that segment; sample distance is segment-local starting at zero. The chart computes each segment's displayed start by adding prior segments' distanceMeters. Sample coordinates are optional and identify the sampled path position when present. An absent elevation object means profile unavailable. Pin icons use stable catalog keys. Import validates finite coordinates, IDs, lengths and schema version before committing atomically. Unknown optional fields are ignored; unsupported format/version is refused with an actionable message. Round-trip import/export preserves IDs, segment order/names/colors, points, accepted geometry, elevation samples and pins.

**Web workflow:** create/select a route, add or rename segments, choose each segment's palette color, then add ordered points to the active segment. Segment rows show order/name, color, visibility toggle and hidden state. Point tools affect only the active segment. Route summary reports total distance and aggregate elevation gain/loss from valid segment profiles; per-segment summaries remain visible. Export offers **TrailMap route JSON** (full fidelity) and **GPX** (interoperable geometry). Hidden segments remain in export because hiding is not deletion.

**iPhone workflow:** the route file importer uses the system document picker/share sheet. Import creates a route in the local RouteRepository and shows a review summary before commit. Library lists the route under every map its path intersects and identifies missing or partial map coverage. Create/Navigate preserve segment colors and visibility controls. Save/export can emit the same JSON format; route deletion is independent of map deletion. Stored geometry and elevation work offline, while the UI warns when no corresponding map is installed.

## 2. Layer contract and source adapters

Use three separate records in the versioned catalog. Source records describe what to fetch. Layer records describe logical controls and ordered render bindings. Basemap records describe presets such as Topographic and Imagery. An overlay keeps the same ID across basemaps, web, export and iPhone.

| Record | Required fields |
| --- | --- |
| Release | Schema version, release ID, bounds, layer catalog, client style URLs, attribution registry, source revisions, graph revision, DEM revision. All artifacts are addressed under the pinned release. |
| Source | Stable source ID, type (vector, raster, raster-dem), transport (PMTiles or XYZ/TileJSON), versioned URI, bounds and zoom range, source-layer names where relevant, byte size where known, credits, license reference, source date and health. |
| Layer | Stable ID, label, section, supported basemaps, default visibility, render IDs in each client style, source IDs, legend, interaction type, and capability flags for web, iPhone, print and offline. An unsupported capability requires a human-readable reason. |
| Basemap | Stable ID, label, background/base source IDs, ordered style variant and common compatible overlays. Topographic is the initial default. |

IDs such as **contours**, **hillshade**, **hydrography**, **trails**, **agency-trails**, **land-boundaries**, and **labels** remain stable. The Land Boundaries registry entry maps to fill, outline, text, and hit-testing bindings. Its child filters use agency classes **blm**, **nps**, **usfs**, **state-parks**, **regional-local**, and **other-protected**, plus **wilderness** as a designation. A parent toggle hides all its bindings and restores the last child selection. A basemap switch changes the base style and reapplies supported overlay preferences without resetting the camera, route draft, or selected viewport. Shared route and location layers are runtime overlays.

**How to add a layer**

1. Add a source registration and a download adapter only if the source format requires it. Reuse GeoPackage, ArcGIS service or raster adapters where possible.
2. Normalize source fields in the pipeline, build an immutable tile product, and extend the manifest. Keep provider-specific data, authorization and terms in that source configuration.
3. Add the layer registry entry, legend and style bindings. Declare capabilities for web, native, PDF and offline. Unsupported layers remain disabled with an explanation where relevant.
4. Add a small fixture and contract tests. Prove the layer toggles cleanly, survives basemap changes, and is included in exports only if selected and permitted. Routing and elevation code require no changes for a display-only layer.

Clients receive the same logical IDs, normalized feature attributes and style intent. The compiler emits a validated web and native style variant rather than assuming identical renderer support. Render route overlays through the client adapters. Treat legends and attributions as catalog data. Use the same selection in the PDF worker, with explicit print styling. Draw route lines and warnings above imagery and boundary fills. [MapLibre sources](https://maplibre.org/maplibre-style-spec/sources/), [iPhone style support](https://maplibre.org/maplibre-native/ios/latest/documentation/maplibre-native-for-ios/for_style_authors/)

### Native and offline transport

- Stream web tiles from owned PMTiles via range requests. Expose versioned XYZ/TileJSON from the same archives as a native-compatible transport and test it in a thin iOS spike. Alternatively, use remote PMTiles when the pinned iOS SDK and private authentication work together.
- MapLibre iOS documents remote and local PMTiles in SDK 6.10.0 and later. PMTiles sources do not participate in its built-in offline pack downloads or caching. For Phase 1B, have TrailMap download explicitly clipped regional PMTiles files and load local URLs. Verify local raster and vector decoding in the chosen SDK. If that spike fails, use supported XYZ offline packs with a measured byte budget. Avoid committing the client to both systems. [MapLibre iOS PMTiles](https://maplibre.org/maplibre-native/ios/latest/documentation/maplibre-native-for-ios/pmtiles/), [PMTiles extract and XYZ](https://docs.protomaps.com/pmtiles/cli)
- A native region package manifest lists bounds, zooms, layers, expected bytes, checksums, release, style, glyphs, sprites, licenses, and any selected saved routes and chart samples. Quantify bytes before download, verify in staging, then atomically activate. Resume when supported. Preserve the active package on failure or cancel. In airplane mode every packaged dependency resolves locally. Download imagery only when selected. The app can list, update and delete packages without touching imported GeoPDFs or saved routes.
- Share versioned JSON/OpenAPI contracts, fixtures, design tokens, style manifests and test vectors between TypeScript and Swift. Native UI and persistence remain SwiftUI. Reuse the existing location service boundary or extract a reusable Core Location adapter when Explore is introduced. Keep GeoPDF viewing and tile-map viewing on distinct renderer types.

### Land Boundaries is a Phase 0 overlay

| Geometry | Source and precedence |
| --- | --- |
| BLM-managed surface land | BLM Surface Management Agency area polygons for BLM management. Use PAD-US fee classes as contextual fallback where the meaning matches. Label it **BLM-managed surface**. [BLM SMA metadata](https://www.arcgis.com/sharing/rest/content/items/6bf2e737c59d4111be92420ee5ab0b46/info/metadata/metadata.xml?format=default&output=html) |
| National park system units | NPS Land Resources Division **Administrative Boundaries of National Park System Units**. Keep unit designation from the source, such as park, monument, recreation area or preserve. [NPS dataset](https://irma.nps.gov/DataStore/Reference/Profile/2321443), [NPS boundary guidance](https://www.nps.gov/subjects/gisandmapping/npmap.htm) |
| National forests and grasslands | USFS EDW Forest System Boundaries and related proclaimed boundary records. Style management or proclamation outlines separately from land managed in fee. [USFS service](https://apps.fs.usda.gov/arcx/rest/services/EDW/EDW_ForestSystemBoundaries_01/MapServer), [USFS proclaimed forests](https://data.fs.usda.gov/geodata/edw/datasets.php?xmlKeyword=Original+Proclaimed+National+Forests) |
| State parks and recreation areas | California State Parks **Park Boundaries**. Retain unit type and labels. [California State Parks data](https://www.parks.ca.gov/?page_id=29682) |
| Regional parks, refuges, wilderness, other protected areas | PAD-US California fee, designation and proclamation classes. Use CPAD or verified district data as a targeted update when useful. Prefer same-purpose agency data by unit; keep overlapping records of different legal or administrative meaning. [PAD-US layers](https://www.usgs.gov/programs/gap-analysis-project/science/pad-us-web-services), [CPAD](https://calands.org/cpad/) |

Normalize to MultiPolygon and expose stable feature ID, name, manager class, manager name, designation, boundary kind, source ID and source date. Keep original geometry and source ID in the ingestion archive. Preserve inholdings, islands and holes where included in source geography. Clip against the processing region with a buffer, validate simplified geometry and tile seams, and suppress duplicate records only within equivalent kinds. Draw thin outlines for administrative extents, restrained fills for managed land, and dashed outlines for designated areas such as wilderness. A tap lists overlapping records with their boundary types. A forest outline can contain an inholding. Keep trail-access rules in the routing policy with explicit supporting evidence. Generic boundary membership cannot grant or deny access.

### Imagery

Register **Imagery** as a raster basemap with its own tiles, source dates, zooms and coverage. Use USDA **NAIP aerial orthoimagery** delivered via the National Map/EarthExplorer as the first California candidate. Label this source **Aerial imagery**. The same slot can accept a satellite source in a later release after confirming online display, print and offline terms for that provider. Start with one pilot clip, produce a compressed raster archive separately from terrain and vector tiles, and display vintage and credits. If a tile is unavailable, retain an appropriate background and offer Topographic. A failed imagery fetch must leave vector overlays and the route editor usable. [USGS orthoimagery products](https://www.usgs.gov/faqs/how-do-i-download-orthoimagery-products-and-what-are-available-formats)

## 3. Repository structure for the web implementers

Use **web/** at workspace root for the new tool. Existing iPhone source is under **TrailMap/**. The structure below is a build plan; create the modules as their work packets land.

```text
web/
  README.md                       # setup, build/test commands and local URLs
  Makefile                        # deterministic commands consumed by CI and agents
  compose.yaml                    # app, API, PostGIS/pgRouting, PDF worker, tile gateway
  contracts/
    api.openapi.yaml              # v1 requests, responses and typed errors
    release.schema.json           # source, basemap, layer and release definitions
    fixtures/                     # valid and rejected contract documents
  catalog/
    sources.yaml                  # products, adapter type, attribution and permissions
    layers.yaml                   # IDs, groups, order, capabilities, legends and bindings
    regions.yaml                  # California bounds and three pilot extents
    styles/
      tokens.json                 # common drawing styles
      topo.json                   # default style template
      imagery.json                # template used only with an enabled raster source
  apps/web/
    src/app/                      # composition, navigation and error boundary
    src/map/                      # MapLibre instance, camera, feature query, runtime layers
    src/layers/                   # catalog validation, preferences, control panel
    src/route/                    # waypoint state/reducer, request sequencing, route panel
    src/elevation/                # chart, keyboard cursor and linked map cursor
    src/export/                   # area selection, preview and PDF job UI
    src/storage/                  # IndexedDB and preference migrations
    src/api/                      # typed API client, no direct agency requests
    src/ui/                       # focus, sheet, popover, typography and shared controls
  services/
    api/trailmap_api/             # FastAPI endpoints, validation and response assembly
      routing/                    # access policy, snapping, path search, leg reconstruction
      elevation/                  # DEM lookup, profile, gain/loss and missing-data handling
      exports/                    # job submission, ownership, status and retrieval
    worker/trailmap_worker/       # leased jobs, style render, GDAL write and artifact validation
  pipeline/trailmap_ingest/
    adapters/                     # TNM products, OSM, ArcGIS, vector and raster files
    normalize/                    # schema and CRS conversion, agency boundary crosswalk
    products/                     # tile builds, styles, graph and DEM index
    qa/                           # topology, coverage, completeness, release regressions
    publish/                      # staging, immutable versions, switch pointer, rollback
  db/migrations/                  # source revisions, boundaries, graph, jobs, releases
  tests/
    fixtures/                     # tiny network, polygons, synthetic DEM and geospatial PDF
    contract/                     # release, OpenAPI, coordinate and compatibility cases
    integration/                  # real PostGIS/pgRouting, pipeline/gateway and PDF worker
    browser/                      # Playwright flows, interaction, accessibility and snapshots
    pilot/                        # versioned checks by area with reference source and date
```

### Interfaces and boundaries

| Interface | Contract to implement |
| --- | --- |
| **GET /v1/releases/active** | Returns the complete active release manifest or link plus revision; old versions still available by ID for saved items and exports. Client rejects an unsupported schema version and handles a missing optional source. |
| **POST /v1/routes** | Release ID and ordered waypoint IDs/coordinates. Response echoes release and waypoint IDs, includes per-leg geometry, route type (`network` or `direct`), snap distance, source edge IDs and route distance. A connected graph path uses any included road/trail class; no snap or no connected path returns a direct segment for that leg. Distinguish bad coordinates, retired release and routing timeout. |
| **POST /v1/elevation-profiles** | Release ID and an accepted route geometry/reference. Return distance/elevation samples, datum, resolution and named units, gaps and partial stats. Bind results to the route revision so an older chart cannot replace a newer one. |
| **POST /v1/exports**, **GET /v1/exports/{id}** | Release ID, exact extent and orientation, basemap ID, layer IDs, boundary filters, optional accepted route/warnings. Server checks capabilities, valid bounds and size. Worker progresses queued, rendering, ready or failed. Own downloads belong to the requesting session and expire. |
| **Map and style gateway** | Same private auth boundary as API. Immutable data paths with range or XYZ support. No credentials or private upstream URLs in manifests, tiles or logs. Use the same pinned resources for a renderer job. |

Persist route drafts, map position and preferences independently. Store explicit coordinate order and units in the APIs and fixtures. Keep ingestion outside request paths. The worker owns file rendering and staging; the API owns validation and job visibility. Use a single bounded queue with claim, retry and expiry semantics backed by Postgres to avoid adding infrastructure for the prototype.

### Work packets for implementation agents

| Packet and dependency | Scope and acceptance |
| --- | --- |
| **A. Contracts and fixture harness** | Own contracts, tiny synthetic datasets, toolchain pins and Compose. Implement fixture startup with no live GIS calls. Deliver checked schemas and one repeatable test command before expanding features. |
| **B. Map and agency data**, after A | Own source catalog, pipeline, tiles and boundary normalization. Publish a fixture and one real pilot release. Compare all required agency classes, overlaps, holes, seam behavior and revision publishing. Keep routing out of visual layer logic. |
| **C. Route graph and profile**, after A | Own route/elevation services and graph migrations. Use the synthetic graph and DEM to test trail/road connectivity, directions, snap fractions, direct fallback, stale responses and profiles before real data. Keep user-facing editor state in the web client. |
| **D. Web UI**, after A and first fixture endpoints | Own map, common controls and route/chart/export panels. Use the UI spec and screenshots at 1440×900 and 390×844. Connect mocks only in fixture tests. Real user actions call the typed API. |
| **E. GeoPDF interop**, after A, with minimal B artifacts | Own export jobs and the PDF worker. Produce an early real map export, independently verify coordinates, and import it in current TrailMap. Surface an iPhone parser incompatibility as a deliverable issue before broad styling or statewide export work. |
| **F. Release and pilot QA**, after B–E | Run complete test matrix on pinned pilot data. Measure storage, CPU and latency, validate rollback, and publish report. Keep imagery changes behind a capability flag until the optional raster slice passes. |
| **G. Native client**, later, after contracts stabilize | Add Explore and Plan to the iPhone workspace using the shared API, manifests and fixtures. Preserve PDF library flows. Verify streaming and offline pack transport on iPhone before selecting the production packaging approach. |

Review rule for every work packet. Implement against the agreed contract, add the named tests, run the relevant commands and attach results. If implementation requires a contract change, update the schema, fixture, and consumers together. Surface blocked tests with evidence and owners. Use the full suite before declaring a build ready.
