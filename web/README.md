# TrailMap California · Phase 4 web prototype

## Run locally

From the repository root:

```sh
python3 scripts/serve-tahoe-web.py --port 4173
```

Open the main planner at <http://localhost:4173>. The development server serves HTML, JavaScript and CSS with `Cache-Control: no-store`. The map libraries, glyphs, regional PMTiles, cartography sidecars and routing graphs are served locally.

For map builds and release verification, see the [pack procedure](../data-pipeline/README.md#new-map-and-cartography-release-procedure). [Terrain Lab](terrain-lab/README.md) and the [cartography preview](tahoe-cartography/README.md) remain separate experiments. Restart the pack server after updating its Python code.

## Current implementation

- Tahoe and Glacier render the locally served PMTiles basemaps. The development server exposes each bundled SQLite routing graph as JSON; trail routing does not depend on the public Overpass API.
- Use the map toolbar to switch regions, search the selected offline map by feature name or reference, and choose layers. Search frames a result from one mile above. Opt-in 3D uses the local elevation pack and returns to 2D at the coverage edge; route placement and GeoPDF export stay flat.
- Drag to pan. **Add point** arms the next double-click or double-tap, then returns to pan mode. Waypoints have editable names, delete and move controls, and numbered markers. Route and point lists are separate. Double-click near another route's waypoint to reuse it.
- Ordinary map clicks are passive. Use **Probe** to inspect a location and copy its latitude/longitude coordinates.
- Double-click or double-tap the map to add a waypoint without arming **Add point**. Double-click zoom is disabled.
- Each route contains one or more named segments. Add a segment to continue a route with an independent line color. Click the segment number or name to hide/show its map line, point markers, and elevation line; double-click the name to rename. Shared point labels remain continuous across segments and routes.
- Segment waypoints snap to the nearest walkable trail or road edge within 250 m. A shortest path is calculated on the bundled regional graph. If either point is farther from the graph or the graph has no connected path, that segment leg is drawn directly between selected points with a dashed style. Short joins between clicked points and the snapped network are dashed too. Route mode is general and has no hike/bike/horse split.
- Each route lists total distance and sampled elevation gain across its segments. Segment elevation samples are stored with local distance; the comparison chart offsets each profile by earlier segment distances so the route draws as one continuous profile. Every visible profile uses its map segment color. Hover or use the arrow keys to read the profiles at the same distance. The selected segment shows a corresponding marker on the map.
- **Export TrailMap route · JSON** downloads version 1 `trailmap-route` data. Each segment retains its name, color, ordered points, accepted/snapped geometry, per-segment elevation samples, gain/loss and distance. Map pins and visibility state are included; hidden segments remain in the file. The iPhone app can import this format while GPX remains available for other mapping tools.
- **Export GPS track · GPX** writes a track segment for every route segment, elevation samples when available, and independent map pins as GPX waypoints. Segment colors are carried in a TrailMap extension for tools that preserve extensions; ordinary GPX consumers still receive track geometry and elevation.
- The app requests explicit USGS 3DEP sample locations at roughly 75 m intervals, with a cap of 180 points that increases spacing on longer routes. Gain and loss sum consecutive valid changes and leave gaps where elevation is missing. Up to 16 profiles are cached in browser storage.
- Imperial is the default. The saved unit preference applies to route and profile metrics and the map scale.
- Boundary lines and repeated names come from the bundled cartography sidecar. Administrative outlines use USFS/NPS sources and selected PAD-US data, not every ownership parcel. Use Probe to inspect feature attributes and coordinates; verify important boundaries against agency records.
- Use **Map pins** to pick an icon and optionally name a pin. Place it by double-clicking or double-tapping the map or entering coordinates. Pins persist in this browser and can be edited or moved separately from route waypoints.
- Export a selected map area as a single-page GeoPDF. Drag the box or its corners, or focus a control and use the arrow keys. Pan or zoom the map outside the box. Choose Letter portrait or landscape. The PDF includes route lines and standalone pins inside the selection, source credits and WGS 84 geographic control points. Numbered editing waypoints stay in the route planner.

OSM data attribution: [© OpenStreetMap contributors](https://www.openstreetmap.org/copyright), licensed under ODbL.

Protected-area source: [USGS PAD-US Web Services](https://www.usgs.gov/programs/gap-analysis-project/science/pad-us-web-services), using its Manager Name feature layer for the selected pilot extent.

Elevation uses the [USGS 3DEP ImageServer](https://elevation.nationalmap.gov/arcgis/rest/services/3DEPElevation/ImageServer) sample operation. Elevation is interpolated from source DEMs, and source resolution varies spatially; see the [USGS accuracy note](https://www.usgs.gov/faqs/how-accurate-are-elevations-generated-elevation-point-query-service-national-map).

## Next implementation slices

1. Build reproducible source adapters, versioned manifests and pilot validation for USGS 3DEP, trail inventories, OSM and agency boundaries.
2. Validate the bundled regional graphs against agency data and known routes, with a reproducible refresh command.
3. Replace direct source calls with a release API and deterministic vector/graph/elevation artifacts.
4. Replace pilot live-service calls with versioned regional data artifacts. Phase 2's source catalog and manifest contract are in [`data-pipeline/`](../data-pipeline/README.md).
5. Validate the GeoPDF with the existing iPhone importer, then build out print extent controls and native/offline milestones tracked in [the development roadmap](../Plans/TrailMap-Development-Roadmap.md).

Architecture, source catalog, UI specification and acceptance cases are in `../Plans/`.

## Coverage boundary and parity fixtures

The web map draws a dashed outline and a translucent outside dim layer at the advertised footprints in `COVERAGE_FOOTPRINTS` (`app.js`). Dimming is a visual cue, not a terrain clip. Glacier also uses an opaque, region-specific hillshade mask at its footprint. Keep `coverage-fixtures.json` and the advertised bounds in sync; the archive parity validator takes the bbox as a CLI argument and does not read that fixture file. Follow the [terrain edge release gate](../data-pipeline/README.md#region-release-gate-terrain-at-the-offline-edge) when generating a pack; it covers checks that matching metadata cannot replace.

## Elevation regression gate

Run `scripts/test-web.sh` from the repository root before handing off a web build. It checks both JavaScript files, elevation cache/request scheduling, cumulative segment hovering, single graph/map cursor behavior, and existing segment continuity. See `Tests/Reports/Planner-Workflow/Elevation-Optimization.md` for exact coverage and browser evidence. This gate is deterministic and does not require live USGS requests.

Elevation now reuses a persistent coordinate cache, samples accepted legs with stable spacing, debounces edits by 200 ms, and requests at most 40 new samples per batch with three concurrent batches. First-time profiles still depend on USGS availability. Graph hovering selects one point on the active route, using cumulative chainage across its visible segments, regardless of the segment selected for editing.

## Offline named labels and contours

The Tahoe local vector map draws USGS GNIS summit and stream names and named USGS NHD waterbodies, including lake labels, with the shared bundled Noto Sans glyphs. `Map layers` controls these symbols and the optional `contours.pmtiles` overlay. Contours default on; this pilot archive is about 8.7 MB at 20 m intervals with 100 m index lines. The browser obtains all regional tiles and glyphs locally through the Tahoe development server. Run `python3 scripts/serve-tahoe-web.py --port 4173` from the project root to serve the page, local pack files and range requests together.

The Tahoe NHD polygons are a legacy pilot snapshot: USGS stopped maintaining the NHD in 2023. The California refresh pipeline should use the current 3D Hydrography Program products and refresh GNIS data by its upstream schedule. See [`data-pipeline/README.md`](../data-pipeline/README.md) for the reproducible artifact build and size policy.
