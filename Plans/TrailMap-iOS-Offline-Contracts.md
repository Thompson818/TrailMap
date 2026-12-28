# TrailMap offline pack and route file contracts

> Follow the [merged development roadmap](TrailMap-Development-Roadmap.md) for phase status and dependencies. The [elevation delivery guide](TrailMap-Elevation-Delivery.md) specifies the shared Tahoe terrain build, local web endpoint, native reader and EL-01–05 acceptance cases.

This companion defines the boundaries for the [iPhone runbook](TrailMap-iOS-Offline-Architecture.md). Write JSON Schemas and golden fixtures as the first deliverables for their respective packets. Use the same fixtures for Swift, host validation and the narrow web interchange adapter.

## 1. Full Tahoe package

- Use the exact Tahoe rectangle from `web/app.js`, expressed here as `[west, south, east, north] = [-120.32, 38.82, -120.05, 39.04]`. Build display coverage across the rectangle, including verified empty tiles where appropriate. Add a 1 km source buffer for connected graph extraction and edge DEM interpolation. Publish only the promised display footprint. Include native zooms 10–15 for the first build and test overzoom through 17. Raise stored zoom if the linework or contours fail the web-detail comparison.
- `release-manifest.example.json` is an existing statewide catalog example. Define the **local container** separately as `format: "trailmap-region-pack", schemaVersion: 2`, with app schema and data version independent. Top-level fields are `format`, `schemaVersion`, `regionID`, `revision`, `name`, `styleID`, `bounds`, `minZoom`, `maxNativeZoom`, `coverageTileZoom`, `sources`, and `artifacts`. Each source has `id`, `title`, `version`, `sourceDate` (ISO calendar date), `url`, `attribution` and `license`. Every artifact declares `role`, `filename`, `bytes`, `sha256`, `formatVersion` and `sourceIDs`. Make `regionID` and `revision` 1–80 ASCII alphanumeric, underscore or hyphen, beginning with an alphanumeric. Require `tahoe-desolation` for this pilot and give each build output an immutable revision. Never reuse a revision for changed bytes.
- One root `manifest.json` and the exact manifest-listed files. Start with ZIP STORED for deterministic packaging and already-compressed assets. Use a pinned archive library with streaming entry reads such as ZIPFoundation after its extraction cases pass. Keep visual archives read-only and install an app-bundled `trailmap-topo-v1` native style template, bundled glyphs and the native icon set. The pack selects the allowlisted style ID. Resolve app-owned absolute file URLs at activation. Do not evaluate arbitrary style URLs from an imported file. [ZIPFoundation](https://github.com/weichsel/ZIPFoundation), [Apple Uniform Type Identifiers](https://developer.apple.com/documentation/uniformtypeidentifiers/defining-file-and-data-types-for-your-app)
- Validate every role once. `Offline ready for Tahoe` in the first test build requires all rows under **Bundled** plus a successful renderer open. A partially capable imported pack may advertise each validated capability separately. Never infer a capability from its filename.

| Role | Filename for PMTiles path | Bundled first build and contents |
| --- | --- | --- |
| `baseTiles` | `topo.pmtiles` | **Yes.** Source layers `land`, `water`, `waterway`, `contour`, `place`, `road`, `trail`. Include named lakes, streams, peaks and trailheads available in the source. Classify linework with explicit `class`, `name`, `osm_id` where applicable and apply the versioned style. |
| `reliefTiles` | `relief.pmtiles` | **Yes.** Local raster hillshade derived from the same USGS DEM as contours and profile. If the renderer spike prefers pre-colored topo relief integrated into the basemap, update the artifact definition and verify the equivalent visual evidence. |
| `boundaryTiles` | `land.pmtiles` | **Yes.** PAD-US Manager Name categories National Park, National Forest, State Park and BLM from the web map. Preserve source IDs, name, agency, designation, source date and published access field. Use the same four controls, with a details card for hits. Categories with no features in Tahoe remain honestly empty. |
| `terrain` | `elevation.sqlite` | **Yes.** Native elevation profile and map probe. Record source publication, horizontal CRS, vertical datum, units, sampling resolution and NoData. |
| `graph` | `graph.sqlite` | **Yes.** Road/trail graph from the same pinned OSM snapshot used to render linework. Include directed edges, stable IDs, access fields and the edge geometry. |
| `search` | `places.sqlite` | **Yes.** Offline names and trailheads, WGS84 locations and feature type. Derive from the same regional data, with aliases for known names. |
| `coverage` | `coverage.json` | **Yes.** Actual display footprint and renderable tile mask at qualification zoom. Drive partial-coverage detection and readiness. |

### Build and QA

1. Implement `data-pipeline/build-tahoe-pack.py` and `validate-tahoe-pack.py` with an explicit input directory, output directory, region config and pinned tool versions. Start with Osmium for OSM clipping, GDAL/PROJ for elevation and polygon conversion, Tippecanoe for vector tiles, and the PMTiles CLI for conversion and verification. Use GDAL for a local gridded hillshade tile archive. Store versions, original input hashes/URLs/dates and build commands in `tahoe.inputs.lock.json`. Downloaded inputs and full build outputs stay outside normal source tracking. Record their paths, sizes and reproduction steps. Prefer deterministic IDs, sorted canonical metadata and fixed ZIP entry timestamps. Compare normalized content when upstream tooling embeds mutable build metadata.
2. Acquire OSM from a pinned Geofabrik regional extract including all source geography covered by the build buffer or from explicitly pinned equivalent state extracts with deterministic OSM ID deduplication. Acquire 3DEP 1/3 arc-second downloadable DEM and a California PAD-US release. Make contours (start with 20 m minor, 100 m index) and hillshade from the DEM. Use OSM for hydrography and labels in the first build. Keep relief, boundaries and linework independently inspectable. Use the online prototype for visual comparison and downloadable source products for archives. Record source licenses and redistribution terms with the inputs. Show OSM contributor attribution and USGS data dates offline. [Geofabrik California](https://download.geofabrik.de/north-america/us/california.html), [OSM license FAQ](https://osmfoundation.org/wiki/Licence/Licence_and_Legal_FAQ), [USGS National Map downloads](https://www.usgs.gov/tools/download-data-maps-national-map), [PAD-US downloads](https://www.usgs.gov/programs/gap-analysis-project/science/pad-us-data-download)
3. Validate tile type, parent/overzoom behavior, local fonts/sprites, layer field names and a deliberately empty category. Check four corners, center, clip edges, a dense trail junction, an overlapped boundary and an elevation profile. Capture web and iPhone screenshots for matching extents. Reconcile missing named features or trails against the pinned source and report measurable differences. Store coverage as `bounds` plus `{z, rows: [{y, xRuns: [[fromX, throughX]]}]}` using XYZ coordinates, inclusive run endpoints and sorted rows. Emit only cells whose required topo layers and relief can be served at `z=15`, allowing explicitly verified empty vector cells. Clip each cell to the pilot bounds. Bad artifacts or rows fail validation. Track optional layer gaps separately if introduced in later packs.
4. Bundle the same verified, compact, full-rectangle real `.trailmappack` as a resource for the development app configuration. On first launch stage it through the normal installer. Verify the packaged app contains exactly the pinned revision from the report, including zipped, extracted and total app footprint. Use an install receipt for one-time seeding so explicit removal stays removed across relaunch. Keep the resource available for explicit reinstall from Settings. Exclude intentional Debug resources from public release builds unless a later release plan calls for them. Preserve the Files path for manual replacement and recovery.
5. Independently check a connected Glen Alpine trail fixture and one alternate branch with a known topology, distance range and expected edge IDs from the pinned data. Add synthetic no-path, grade separation, restricted access, same-edge snaps and coverage-hole cases. The synthetic archive tests failure paths and the real archive proves geography. [US Forest Service Glen Alpine reference](https://nfs.fs2c.usda.gov/r05/laketahoebasin/recreation/glen-alpine-trailhead)

### Proposed host commands to implement

The Phase 2 script validates the existing catalog. Build the new tools with the following CLI so a later agent can rebuild an identical input set and inspect the finished file. Document tool installation and pin exact versions in the input lock after the renderer spike.

```sh
python3 data-pipeline/build-tahoe-pack.py \
  --inputs /path/to/pinned-inputs --lock data-pipeline/tahoe.inputs.lock.json \
  --output /path/to/output
python3 data-pipeline/validate-tahoe-pack.py \
  --archive /path/to/output/tahoe-desolation.trailmappack \
  --report /path/to/output/tahoe-validation.json
```

Emit one manifest, coverage mask, pinned input lock reference, local validation report and archive per publishable build. Store small test fixture packs and expected data as test resources, and copy the real pack into the appropriate Xcode app resource configuration as a separate build step.

### Installer and storage transaction

Store packs as immutable revisions under `Application Support/TrailMap/Packs/<regionID>/<revision>/`, and stage within `Packs/.staging/<UUID>/` on the same volume. Store the active registry separately in that root and mark reproducible pack assets excluded from backup. Store saved route bundles and drafts under separate Application Support directories eligible for backup. Put recomputable caches in Caches. [Apple file system guidance](https://developer.apple.com/documentation/foundation/using-the-file-system-effectively)

1. A file import uses its security-scoped URL only through the copy/read interval, balances access in `defer`, and handles unavailable remote Files providers with a readable error. Register `com.jlampertius.trailmap.region-pack` for `.trailmappack` and offer generic ZIP only when explicitly importing a map pack. Bundled seeding uses an app-owned URL and the same validation/activation path. [Apple SwiftUI file importer](https://developer.apple.com/documentation/swiftui/view/fileimporter(ispresented:allowedcontenttypes:oncompletion:))
2. Check directory entries and manifest before writing large assets. Require flat ASCII root filenames, regular files, unique case-insensitive entry names, no links, no extra or missing entries, known versions and expected artifact roles. Baseline importer ceilings are 32 entries, 128 KiB manifest, 1 GiB per archive/artifact and 1 GiB extracted total. Keep these technical bounds distinct from cartography size targets. Use declared sizes and free-space checks with enough headroom for the staged archive, uncompressed assets and retained prior revision. Enforce streaming limits even for false declarations. Validate ZIP integrity and stream SHA-256 with CryptoKit. Run archive headers/SQLite `quick_check`, schema checks and artifact smoke validation before activation. Strip executable behavior from inputs by accepting only the known data types.
3. Move the fully validated stage to its unique revision directory. Atomically replace the registry pointer and publish it only after commit. Keep the prior usable revision until readers release it and the new revision has passed initial map load. If activation or initial load fails, restore the prior active pointer. Serialize concurrent operations; an identical installed pack is a no-op. A different file claiming the same revision is a collision. Cleanup after a crash uses the registry as authority and respects current map leases. A removal first deactivates the registry pointer, tells renderers to release the region, then garbage-collects its bytes. Keep saved routes.
4. The prototype v1 installer index describes assets without enough capability metadata. Keep its files visible as **Legacy pack · update required**, with remove/reinstall actions. Avoid destructive migration. Expose staging progress, cancel before activation, retry and typed errors for insufficient space, corrupt, unsupported, renderer failure and duplicate mismatch.

## 2. Routing, search, elevation and coverage

The Swift equivalents of the entry points below should be small Sendable value types. Reuse the algorithms and fixture vocabulary in planner tests. Treat map/saved-route access, network path availability and terrain availability as separate outputs.

| Service | Input → output |
| --- | --- |
| `PlaceSearchService.search` | Query and installed snapshot → typed route, map, place and coordinate hits, with a stable sort and display region. Coordinate entry is latitude, longitude in decimal degrees, and serialized geometry is longitude, latitude. |
| `RoutingService.solve` | Requested two waypoint coordinates, mode Auto/Direct, immutable graph key → accepted leg parts and reason, or a typed unresolved result. Both key and endpoint values travel with the response. |
| `ElevationService.profile` | Accepted legs, geometry generation and local DEM key → distance/elevation samples and gap, gain/loss and status. |
| `CoverageService.evaluate` | Complete accepted route geometry and installed render masks → full, partial or missing with uncovered stretches. Calculate per-capability coverage separately. |

**Place index** · Use read-only SQLite `places(id, name, normalizedName, kind, longitude, latitude, sourceID)` and `aliases(placeID, normalizedAlias)` with prefix indexes on normalized columns. Normalize with a shared case/diacritic folding fixture. Bind query values, cap results, then order exact match, prefix, kind priority and stable ID. Coordinates route to a preview with a coverage badge, retaining the precise selected point. The web prototype's limited pilot-name search is not the data source for this index.

**Graph and snapping** · Retain OSM node identity through topology construction, and connect only at true shared nodes. Keep bridges/tunnels, explicit barriers and grade-separated crossings distinct. Include visible excluded ways in display data where relevant. Apply documented pedestrian access rules and precedence for foot-specific access/direction and general access, excluding motorways, explicit restrictions and mapped barriers. A posted closure can be newer than the snapshot, so label the data date and any known source limitations. Store SQLite `nodes(id,lon,lat)`, `edges(id,fromNode,toNode,osmWayID,lengthMeters,shapeJSON,accessClass)` with a `fromNode` index. Index candidate pieces in `edgeCells(x,y,edgeID)` with a primary key over all three columns. Use 0.001° WGS84 buckets with origin [−180°, −90°] and index all cells traversed by the edge polyline. Query every bucket intersecting the 60 m search envelope. Compute snap distances and fractions for each line piece in a local tangent plane centered on the query. Calculate final connector and sliced geometry lengths in the common geodesic distance metric. Route distance is haversine using radius 6,371,008.8 m and stored distance is in metres. Use stable edge IDs and Dijkstra with length weights, deterministic ID tie-breaking and periodic cancellation. Start with a calibrated 60 m candidate snap radius. Sort projected positions by perpendicular distance then edge ID, keep up to three per endpoint, route between candidate edge positions with virtual splits including the same edge, and rank by connector length plus route length. Cap work and report `searchLimit` separately from `noPath`.

**Preserve useful web behavior with explicit failures** · Keep automatic shortest-path connections, continuous named/color segments, shared junctions and a dashed direct option. Replace the prototype's 250 m nearest-node jump with bounded nearest-edge snapping. Store requested waypoints unchanged. Any short off-network endpoint connector is a separately styled geometry part and its length is included. If no graph, eligible nearby edge, connected path or coverage exists, show a dashed candidate and require **Use direct leg** or **Move point** before saving that geometry. A direct leg is clearly labeled in the summary and Navigate. Graph errors never produce a committed inferred trail. Phase 1 routes each individual leg against a single covering pack revision. Existing routes can display across packs. If no pack covers an edited leg, retain unaffected accepted geometry and offer explicit Direct or reinstall coverage. Separate topology gaps remain legal between independently created segments.

**Elevation** · Use `elevation.sqlite` with `grid(id, west, north, stepLon, stepLat, columns, rows, encoding, horizontalCRS, verticalDatum, noData, sourceRevision)` and `blocks(gridID, blockX, blockY, data)`; blocks are 256×256 north-to-south little-endian signed Int16 metre cells, with −32768 reserved for NoData and padded edges. GDAL resamples the source to a documented WGS84 grid at approximately 10 m ground resolution for the clip while retaining the declared vertical datum. Use pixel centers, known horizontal control points and bilinear interpolation only when all needed non-zero-weight cells are valid. Budget open blocks and run sampling off the main actor. Sample at 25 m chainage plus endpoints, merge a shared junction at the same chainage, and split at NoData or geometry gaps. Apply a centered 3-sample median within each contiguous run, preserving the first/last samples. Track running extrema, confirm a change of direction after 3 m reversal, and count a terminal change only if at least 3 m. Use a single continuous run across a shared boundary and split the displayed chart into colored segment ranges. Once hysteresis confirms each monotonic excursion, allocate its signed net change across the segment boundaries it spans using interpolated change at the shared samples, clamped monotonically between excursion extrema. Segment gain/loss sum to the route totals. A split at NoData or a disconnected geometry break starts a separate run. Version the algorithm, maintain a configurable reference mode with no filtering, and verify `[100,110,105,120]` m produces gain 25 m and loss 5 m in reference mode. Persist samples, sample coordinates, local chainage, gain/loss, estimated status and source. Leave gain/loss nil when no valid run exists. Cross-section terrain gaps are visible. Ignore superseded computation using route geometry generation, pack revision and algorithm key.

**Coverage** · Convert geometry to the mask's Web Mercator XYZ space and traverse every cell intersected by each continuous line run. For an exact grid edge use the deterministic half-open XYZ convention and test it. Clip against actual footprint and union installed pack masks; test endpoints inside with a missing cell in between. Explicit gaps carry no artificial bridge or covered length. Use geodesic distance for covered/uncovered totals. For follow, retain a current covering region. When reliable accuracy is at most 50 m and two fresh fixes consistently fall beyond the former footprint by more than `max(25 m, reported accuracy)` and inside an alternative area, switch. Rank alternatives by coverage of the selected route nearby, then highest available native zoom, then stable ID. If none covers the fix, show missing coverage while keeping the selected route. Stale/approximate fixes preserve current camera context.

## 3. The editable saved route file

**User format** · `<route-name>.trailmaproute` is one ZIP with exactly `route.json` and `route.gpx` as top-level regular entries. Register `com.jlampertius.trailmap.route` with extension `.trailmaproute` separately from the map pack type. Users save and edit in the app, share or Save to Files as one document, and import that same document on either surface. Interpret “fpx” as GPX.

| Entry | Contract |
| --- | --- |
| `route.json` | Authoritative edit document, UTF‑8. Top-level `format: "trailmap-route"`, `version: 2`, `route`. Persist all segment names/colors/visibility, point identities, pins, accepted leg geometry, distances, elevation profiles and source/revision context. |
| `route.gpx` | Generated GPX 1.1 compatibility copy from the same saved revision. One named track per TrailMap segment, with `trkseg` breaks at true gaps. Export accepted track vertices, available elevation and route pins as `wpt`. Include segment style/ID as optional namespaced extensions for apps that preserve them. Use standard WGS84 and metre units. Never derive GPX geometry from an unrelated scene or latest unsaved draft. [GPX 1.1 schema](https://www.topografix.com/GPX/1/1/) |

### JSON v2 fields and invariants

| Object | Fields |
| --- | --- |
| Route | `id`, `revision` (positive integer), `name`, `createdAt`, `updatedAt` (RFC 3339 UTC, accept with or without fractional seconds), `points` (array), ordered `segments`, `pins`, `totals`, `provenance`. Use a UUID for new IDs and preserve valid legacy IDs. |
| Point | `id`, `order` (positive monotonic display number allocated only for new points), `name`, `coordinates: [longitude, latitude]`. Segment list order determines traversal. |
| Segment | `id`, `name`, `color` (`#RRGGBB`), `visible`, `pointIDs`, ordered `legs`, `distanceMeters`, `profile`, optional `gapBefore`, optional `legacyGeometry`. Continue an ordinary new segment from the previous nonempty segment's endpoint using the same point ID. A disconnected segment explicitly sets `gapBefore`. Reuse the seven palette presets after exhausting them. |
| Leg | `id`, `fromPointID`, `toPointID`, `status: 'accepted'`, `reason` (optional), `graphRef` (region/revision/policy when applicable), `parts`, `distanceMeters`. Normal legs match consecutive segment point IDs. Draft-only pending or unresolved legs live outside the committed bundle. Each ordered part has `kind` (`network`, `connector`, `direct`, `legacyUnknown`) and a coordinate array. Parts within a leg join exactly and cover its endpoints, with the legacy exception below. |
| Profile | `status` (`ready`, `partial`, `unavailable`, `pending`, `legacy`), `source` (DEM region/revision, spacing, vertical datum and algorithm when known), `samples` with `distanceMeters`, nullable `elevationMeters`, optional `coordinates`, and nullable nonnegative `gainMeters`/`lossMeters`. Samples have monotonic local distances. Use null elevation for NoData. |
| Pin | `id`, `name`, `icon` (stable marker, campsite, campfire, water, trailhead or viewpoint, with generic fallback), `coordinates`. Each route owns its pins. Copying a standalone map pin into a route creates independent route pin data. |
| Totals | `distanceMeters`, nullable `gainMeters` and `lossMeters`, `profileStatus`. Sum accepted leg distances including hidden segments. A shared endpoint adds zero length. Hiding a segment never changes totals, coverage or chainage. NoData and disconnected gaps stay explicit in profile rendering. |
| Provenance | `packRefs` lists referenced `{regionID, revision}` pairs. `warningCodes` lists known import warnings. Store coverage requirements only as hints. Calculate the current readiness badge from installed coverage. Bundles carry their own geometry and profile samples, so edits to names, pins, styles or visibility and reopening need no external pack. |

Validate bounded shapes, finite coordinates, references, unique IDs within their collections, positive revisions, consistent distance sums (allow 1 m or 0.1%, whichever is greater), monotonic profile distances and compatible endpoint topology. Represent a v1 flattened accepted line as `legacyGeometry: {parts: [{kind: 'legacyUnknown', coordinates: [[lon, lat], ...]}], warningCodes: [...]}` when the original legs cannot be mapped safely. Treat the received contiguous coordinate sequence as legacy evidence with unknown leg semantics and display the review warning. Legacy geometry is an allowed alternative to `legs` for imported data, uses `legacyUnknown` styling, and requires explicit replacement if the user changes that segment's waypoint geometry. Store the original validated v1 geometry and sample coordinates. A legacy record with points alone opens as an incomplete editable draft. A native save rejects an unresolved leg or an entirely empty route. An accepted route can save while elevation is unavailable or pending. A later profile update must match the saved geometry and schedule a new route revision.

A small synthetic direct-leg fixture shows the canonical shape. Use the same shape for web and Swift fixtures. Geographic and route metrics in this example are fixture values.

```json
{
  "format": "trailmap-route",
  "version": 2,
  "route": {
    "id": "fixture-route",
    "revision": 1,
    "name": "QA direct leg",
    "createdAt": "2026-12-26T20:00:00Z",
    "updatedAt": "2026-12-26T20:00:00Z",
    "points": [
      {"id": "p1", "order": 1, "name": "Start", "coordinates": [-120.1, 38.9]},
      {"id": "p2", "order": 2, "name": "End", "coordinates": [-120.1, 38.901]}
    ],
    "segments": [{
      "id": "s1",
      "name": "Approach",
      "color": "#CE5F32",
      "visible": true,
      "pointIDs": ["p1", "p2"],
      "legs": [{
        "id": "l1",
        "fromPointID": "p1",
        "toPointID": "p2",
        "status": "accepted",
        "reason": "userSelectedDirect",
        "parts": [{"kind": "direct", "coordinates": [[-120.1, 38.9], [-120.1, 38.901]]}],
        "distanceMeters": 111.195
      }],
      "distanceMeters": 111.195,
      "profile": {
        "status": "unavailable",
        "samples": [],
        "gainMeters": null,
        "lossMeters": null
      }
    }],
    "pins": [{"id": "pin1", "name": "Meet here", "icon": "trailhead", "coordinates": [-120.1, 38.9]}],
    "totals": {"distanceMeters": 111.195, "gainMeters": null, "lossMeters": null, "profileStatus": "unavailable"},
    "provenance": {"packRefs": [], "warningCodes": []}
  }
}
```

### One durable file and editing behavior

- Keep each committed route as an actual `.trailmaproute` file under `Application Support/TrailMap/Routes/v2/`, indexed by route ID. Use a filesystem-safe hash of the stable ID as the storage basename. A registry is a rebuildable projection of bundle headers. The route/draft repository actor reloads by ID and compares the expected saved revision before commit. A draft is a separate autosaved checkpoint with base revision, active segment, editor state and pending jobs. Keep a small independent point-order high-water counter. Reserve numbers durably and allow gaps after cancellation; never renumber saved points by display list order.
- A save writes both entries from the same snapshot into a staged bundle, validates it and atomically replaces that route's file. Then publish the updated Library/Navigate snapshot and retire the matching draft checkpoint. If the app terminates after replacement, use the committed revision and draft base revision to reconcile on launch. On failure surface the error and retain the existing file and draft. App startup rebuilds missing or stale index entries from bundles. Folder location and file identity never depend on the display title.
- Library → Routes → route detail offers **Edit**, **Open in Navigate** and **Share route**. Edit forks a draft linked to the saved revision, restores shared junctions and uses the same editor as Create. Renaming or styling preserves existing geometry/profile. Moving a shared waypoint recomputes both adjacent legs, invalidates only affected geometry and profile, and rejects late calculations. Moving from a draft with old pack data uses the selected installed revision or prompts for coverage/Direct. After Save, Navigate and the exported file represent the new committed revision. Import from Files copies into the editable Library. Export is a snapshot the user can share or save under a chosen name.
- On duplicate import, identical route ID, revision and content is a no-op with an “Already in Library” message. Different content with the same ID offers **Import as Copy** by default or explicit **Replace Route**, showing revision/date and any unsaved draft. Never overwrite implicitly. Allocate new IDs for the copy, remapping all point/leg references and colliding point numbers consistently. Validate ZIP entries, JSON and the parseable GPX envelope before publishing. GPX is regenerated from JSON on the next save or export. Strip external XML entities, reject DTDs and escape XML text through the serializer. Imported GPX extensions have no authority over the route JSON. Bound imports to 50 MiB compressed and 100 MiB total extracted, with at most two root regular files for the bundle.
- Migrate `Library.swift`'s existing `Routes/routes.json` via a compatibility decoder that reads optional legacy sample coordinates. Stage each v2 file, locally reopen it and mark migration only after all feasible items are verified. Retain the old index as a recovery source. Derive imported line type only from evidence. Keep explicit source geometry and visibility. Flag inconsistent shared point IDs or conflicting coordinates for review. Read standalone v1 JSON from the web for compatibility. The native route picker defaults to `.trailmaproute`; R4 adds a separate GPX import/export action for third-party tools.
- Add focused browser import/export for the same bundle. Keep current planner flow and wire only the shared schema and archive adapter. Export the active route's ordered typed legs, points, pins, metrics and available profile. Carry visible draft changes only after Save. On import preserve v2 geometry, gaps, provenance and samples even as map baselayers load. Existing prototype auto-recompute on map data arrival must not replace accepted imported legs until the user makes a geometry edit. Web must preserve unsupported metadata on a no-change round trip. Tests compare parsed JSON values, ignoring only explicitly changed fields and regenerated revision/date. Version-pin browser ZIP support, avoid a runtime CDN dependency in the interchange test, and generate GPX from the same snapshot as JSON on both platforms.

## 4. Qualification fixtures and failure table

| Case | Expected result |
| --- | --- |
| Bundled pack, first launch offline | Seed once using the same installer. Open actual Tahoe coverage, inspect trail, topo, boundary and elevation, and find a trailhead. Reopen after force-quit using the same revision. |
| Explicit remove and app relaunch | Show affected saved routes and missing coverage. Built-in pack stays removed until the user selects reinstall. Routes and bundle exports remain available. |
| Corrupt or interrupted region update | Truncated, oversized, duplicate, false hash, missing field and invalid database cases fail before activation. Interrupted writes never remove the last good revision. |
| Coverage hole and overlap | A crossing leg with both endpoints inside is partial if a required tile is missing. A sample near adjacent region edges does not cause camera thrash. |
| Access and snapping | Same-edge snap routes locally. Grade-separated paths stay unconnected. Private/no-foot edges never resolve as network. Large off-trail separation produces a labeled direct candidate with confirmation. |
| Route continuity and totals | Add segment shares point identity. Move junction updates both legs. Empty segment adds zero. Hide a segment and verify totals and exported data remain stable. Test elevation NoData and ignored late jobs. |
| `.trailmaproute` round trip | Build on web, import on iPhone, edit a segment name/color and pin, save, close, relaunch offline, edit a shared waypoint, re-export and import in web. Include Unicode and XML-escaped names, hidden/gapped segments, direct legs and NoData. Assert every required field, accepted route geometry and GPX 1.1 validity from both exporters. |
| Same test from pure iPhone entry | Create the route offline without web involvement, save and reopen offline, edit and save again, export one file, then restore into a clean test library. Result includes the last committed changes and the selected route remains visible in Navigate. |
| GPS denied, stale, reduced and coverage absent | Do not advance follow based on invalid fixes. Render route and clear status. Grant location on a physical iPhone and verify actual foreground position and follow. |
