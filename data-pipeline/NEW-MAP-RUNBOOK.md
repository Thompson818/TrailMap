# TrailMap New Map Generation and Release Runbook

Distilled from the work that made **Tahoe Desolation**, **Glacier National Park**, and **Yosemite National Park** functional. Use this when adding a region or rebuilding an existing pack. It is a process contract, not a replacement for the source specs in `Plans/`.

Related contracts:

- Coverage and label contract: `Plans/TrailMap-Map-Architecture-and-Label-Handoff.md`
- Pipeline overview and coverage gates: `data-pipeline/README.md`
- Source catalog/release-manifest prototype: `data-pipeline/source-catalog.json`, `data-pipeline/release-manifest.example.json`
- Padded footprint planning, license checks and downloadable catalog publishing: `data-pipeline/PACK-DISTRIBUTION.md`

## 1. What made the shipped maps work

| Region | Data path that worked | Pack artifacts | Client registration | Known gaps to avoid repeating |
|---|---|---|---|---|
| Tahoe Desolation | California OSM PBF + PAD-US/GNIS/NHD caches → `build_tahoe_pmtiles.py --cartography-preview` → `base.pmtiles`; Terrarium/3DEP terrain → `terrain.pmtiles`; contours → `contours.pmtiles`; dev pack → PDF/`graph.json`/`elevation.sqlite`/`places.json` → `compact_tahoe_pack.py` → `graph.sqlite`/`places.sqlite`/catalog/coverage/manifest; `build_cartography_preview_features.py` → `cartography-tahoe.json` | `TrailMap/TahoeDevelopment/` | iOS manifest discovery in `RegionMapRegistry.registerBuiltIns()` + legacy `Library.registerBundledTahoe()` fixed UUID; web `regions[]` id `tahoe` | Legacy Tahoe builders are region-specific (`build_tahoe_*`, hardcoded bounds/PBF). Terrain is smaller than base in the legacy extent. `elevation.sqlite` is a separate profile grid, not the Terrarium DEM. |
| Glacier National Park | `regions/glacier-national-park.json` → `build_region.py` orchestrator → `build_glacier_pmtiles.py` staged Overpass `work/*.geojsonl` → `base.pmtiles`; `build_terrain_from_terrarium.py` → `terrain.pmtiles` + `terrain.json`; `build_region_contours_from_terrarium.py` → `contours.pmtiles`; `build_glacier_graph.py` → `graph.sqlite` + `places.sqlite`; `build_glacier_elevation.py` → `elevation.sqlite`; cartography sidecar → `cartography-glacier.json` | `TrailMap/GlacierNationalPark/` | iOS manifest discovery + legacy `Library.registerBundledGlacier()` fixed UUID; web `regions[]` id `glacier` | Catalog emitted by `build_region.py` only reflects the components run in that invocation. Cartography builder and web serve routes are still partly curated/legacy. |
| Yosemite National Park | Same generic Overpass/Terrarium path as Glacier with Yosemite staged extracts and `cartography-yosemite.json` | `TrailMap/YosemiteNationalPark/` | iOS manifest discovery + legacy `Library.registerBundledYosemite()` fixed UUID; diagnostic/web seams intentionally keep some Tahoe/Glacier assumptions | Diagnostic Yosemite paths intentionally retain legacy seams for QA; do not treat them as the model for new packs. |

The repeatable path is now mostly config-driven on the **data** side (`build_region.py` + generic Terrarium/Overpass builders). On iOS, rendering resolves any registered `RegionMapSource`; downloadable packs are installed through `OfflinePackStore`, while the three legacy bundled maps keep their fixed library IDs/flags. The **web planner is still curated/legacy**: it does not consume `.trailmappack` manifests and still needs explicit `web/app.js` region entries and serve routes.

## 2. Non-negotiable contracts

1. **ROI, usable footprint, and acquisition envelope are distinct.** Define the authoritative region-of-interest polygons and gateway/access corridors once. The user-facing `footprint` is that union after a metric buffer (Glacier-style default: 5 km) and must be stored as a valid MultiPolygon. The manifest `coverage` object is only the rectangular envelope of that footprint for acquisition, framing, indexing, and installer compatibility. Every component must cover the envelope; clients must present and mask the usable MultiPolygon, not the rectangle.
2. **Mask, don’t trust header bounds.** A PMTiles header is an index hint, not pixel clipping. Both web and iOS need an effective outside-footprint mask for terrain/hillshade, and vectors must be clipped or visually constrained to the usable footprint.
3. **Artifacts are independent.** Base vectors, Terrarium DEM, contour vectors, routing graph, places index, elevation profile grid, cartography sidecar, catalog, coverage report and manifest are separate artifacts with their own checksums. Do not derive one from another as a shortcut.
4. **Capability flags must match files.** If routing/search/elevationProfile/cartography are advertised, ship readable `graph.sqlite`/`places.sqlite`/`elevation.sqlite`/the declared cartography JSON. Optional components may be absent; omit their manifest artifacts rather than shipping placeholders.
5. **No silent schema fallback.** A new downloadable region uses its manifest to register; it does not get a new app code entry. A new tile schema needs explicit renderer support. Tahoe/Glacier/Yosemite legacy settings are not a template for another pack.
6. **Attribution and licenses are part of the release.** Record OSM, USGS 3DEP/Terrarium, GNIS/NHD/PAD-US or agency boundary sources, dates, licenses and any redistribution limits in the pack manifest/catalog and in-app Sources/Map Info.
7. **Version-1 manifest only.** iOS accepts `schemaVersion: 1`. Reject a new major version; tolerate unknown optional metadata fields. Manifests declare files and metadata only — never executable assets, script URLs, or remote references.

## 3. Preflight

Run from the repo root:

```sh
cd "/Users/jlampertius/Developer/TrailMap"
python3 --version
xcrun swiftc --version
node --version
which tippecanoe pmtiles || ls /tmp/trailmap-tools/opt/local/bin/tippecanoe /tmp/trailmap-tools/pmtiles/pmtiles
python3 - <<'PY'
import importlib.util
for module in ['numpy', 'PIL', 'contourpy', 'shapely', 'pmtiles']:
    print(module, bool(importlib.util.find_spec(module)))
PY
```

Generic Overpass/Terrarium path needs `numpy`, `Pillow`, `contourpy`, `shapely`, the Python `pmtiles` reader, `tippecanoe`, and the `pmtiles` CLI. Tahoe legacy PBF/PDF paths additionally need `osmium` and `rasterio` (`data-pipeline/requirements-tahoe.txt`).

Create a rollback boundary before changing client registration or pack manifests:

```sh
mkdir -p .trailmap-review/pre-<region>-pack
cp TrailMap/RegionMap.swift TrailMap/Library.swift TrailMap/TileMapSurface.swift \
   TrailMap/NavigationTerrainView.swift TrailMap/navigation-terrain.js \
   TrailMap/OfflinePacks.swift web/app.js web/src/services/cartography.js web/coverage-fixtures.json \
   project.pbxproj .trailmap-review/pre-<region>-pack/ 2>/dev/null || true
```

## 4. Inputs to lock before building

| Input | Required value | Notes |
|---|---|---|
| `id` / `regionID` | Stable slug, e.g. `yosemite-national-park` | iOS registry, pack manifest, graph/places meta, catalog and web coverage fixtures must agree. Web may use a shorter display id (`tahoe`, `glacier`); document the mapping. |
| `name` | Display name | Used in Library, Navigate pill, catalog, manifest and the low-zoom pack overview label. |
| `coverage` | `{ "west": ..., "south": ..., "east": ..., "north": ... }` | Rectangular envelope of the padded MultiPolygon, required by the version-1 installer. It is an acquisition/index envelope, not the usable map shape. |
| `footprint` | Valid GeoJSON MultiPolygon | Required for new packs. Generated from the authoritative ROI plus access corridors after metric buffering; copied into the manifest for masking and coverage checks. |
| `boundarySource` / `footprintPlan` | Version-controlled GeoJSON/JSON paths | Preserve exact PAD-US or agency inputs and the generated plan so the pack can be reproduced without relying on mutable service object IDs. |
| `footprint.bufferKm` | Usable-footprint buffer, normally `5` | Part of the advertised footprint in the Glacier-style contract, not a hidden processing buffer. Increase or add corridors where gateways/trailheads require it. |
| `gatewayFixtures` | Named interior/edge approach points | At least one gateway, one interior, one edge and one outside fixture set for coverage tests. Freeze names into coordinates before publication. |
| `zooms` | base/terrain/contours min/max | Put `minZoom`/`maxZoom` on the base artifact for the native camera clamp. These are presentation thresholds, not guarantees that every feature exists at every zoom. |
| `standardComponents` | base, terrain, contours, places, routing, elevationProfile | `elevationProfile` is a capability, not always a standard component. |
| `capabilities` | routing/search/hillshade/contours/elevationProfile/cartography | Must match shipped files and client UI. |
| `sources` | OSM type (`overpass` or `pbf`), elevation (`terrarium` or `3dep-image-server`), boundary sources | Record endpoint/snapshot, attribution, license, date. |
| `filenames` | Prefer generic pack names | Recommended inside a pack dir: `base.pmtiles`, `terrain.pmtiles`, `contours.pmtiles`, `graph.sqlite`, `places.sqlite`, `elevation.sqlite`, `cartography-<region>.json`, `manifest.json`, `catalog.json`, `coverage.json`. Declared manifest roles may rename files (for example `custom-base.pmtiles`); fixed routing/elevation fallback filenames below still apply. |
| `cartography/style key` | `cartography-<key>.json` and rendering profile | Decide whether the base schema matches Tahoe ranked tiles (`ranked-v1`) or the OSM/NHD hydro schema (`hydro-v1`) before registering. |

### Fixed runtime fallback filenames

The manifest resolver honors declared roles and filenames for base/DEM/contours/cartography/included routes, but several Tahoe-style capabilities still read fixed names next to the base archive:

- Routing graph: `graph.sqlite` (legacy `graph.json` fallback).
- Elevation profile grid: `elevation.sqlite`.
- Places index: `places.sqlite` (legacy `places.json` fallback), unless the declared cartography sidecar provides a non-empty `search` array.
- Included route catalog: `routes.sqlite` with installer schemaVersion 2 metadata.

If a pack advertises those capabilities, keep those exact filenames in the pack directory even when the manifest uses role ids such as `routing`, `routingGraph`, `search`, `places`, or `terrain` for the elevation grid.

## 5. Build sequence

### 5.1 Materialize authoritative boundaries and padded footprint

For inventory candidates with PAD-US object IDs, materialize exact source polygons before planning:

```sh
python3 data-pipeline/fetch_padus_boundaries.py \
  --region-id <region-id> \
  --output data-pipeline/boundary-sources/<region-id>-padus.geojson
python3 data-pipeline/plan_pack_footprint.py \
  data-pipeline/boundary-sources/<region-id>-padus.geojson \
  --padding-km 5 \
  [--access-corridors data-pipeline/access-corridors/<name>.geojson] \
  > data-pipeline/footprints/<region-id>-plan.json
```

Commit both files. PAD-US object IDs are snapshot references, not stable API keys. `plan_pack_footprint.py` explicitly normalizes invalid source topology with Shapely `make_valid`; inspect the stderr count and spot-check large area deltas rather than silently accepting service geometry. For wilderness and multi-park clusters, add verified gateway/trailhead connector corridors before buffering. If connectors are not yet inventoried, mark the pack plan provisional instead of treating a raw polygon buffer as authoritative access coverage.

### 5.2 Region config and dry run

Create `data-pipeline/regions/<region-id>.json` using `glacier-national-park.json` as the template for the generic Overpass/Terrarium path, or `tahoe-desolation.json` only for a Tahoe-style PBF refresh.

```sh
python3 data-pipeline/build_region.py build-region \
  --config regions/<region-id>.json \
  --output build --dry-run
```

Verify the dry run expands `{build}`, `{boundsCsv}` and `{regionId}` correctly and lists every intended component. For a first Overpass build, do **not** keep `--skip-fetch` in the base component until `build/<region>/work/*.geojsonl` exists; `--skip-fetch` reuses staged extracts and will fail or produce empty layers if staging is absent.

### 5.3 Base vectors

Preferred generic path: `build_glacier_pmtiles.py` despite the name — it is the reusable Overpass builder.

```sh
python3 data-pipeline/build_glacier_pmtiles.py \
  --region-id <region-id> --name "<region-id>-base" \
  --bounds <west>,<south>,<east>,<north> \
  --output data-pipeline/build/<region-id> \
  --tippecanoe /tmp/trailmap-tools/opt/local/bin/tippecanoe \
  --pmtiles /tmp/trailmap-tools/pmtiles/pmtiles
```

New Glacier-style configs pass `--footprint-plan`. Overpass still uses the rectangular acquisition envelope because public-server polygon filters are slow and can miss boundary-crossing ways, but the builder retains unclipped extracts in `work/raw/*.geojsonl` and exact-clips the shipped staged layers to the usable footprint in `work/*.geojsonl`. This distinction matters most for urban-adjacent regions such as San Gabriel: the rectangular acquisition envelope may cross cities, but city roads/POIs outside the usable footprint must not bloat or leak into the offline pack. Place extraction is split into smaller unions because one large multi-selector query can exceed public Overpass timeouts. Place ways/relations must be reduced to center-point features (`out center tags`), not shipped as polygons in the `place` source layer; named national-park/protected-area/nature-reserve objects are part of that extract so wilderness and state-park fixture names render and index even when the authoritative PAD-US boundary is stored separately. Later runs can add `--skip-fetch` to reuse `work/raw` while reclipping. Missing or empty layer files now fail the build rather than silently producing a hollow map — inspect the log, staged counts, and `*-clip-report.json` before continuing. `transportation.geojsonl` must be non-empty or routing/search will be meaningless.

Balance access context against visual clutter in the vector tiles. Do not delete local roads from the staged routing/search extract merely because they are visually minor. Instead use feature-level Tippecanoe zoom metadata so motorways/major connectors and trails remain continuous while dense urban `service`, `residential`, `unclassified`, `living_street`, and `road` features appear only at close zooms. City/town/village place nodes must carry explicit low-zoom metadata; validate named city labels in actual vector tiles, especially when a footprint is deliberately corridor-shaped and includes gateway cities.

Check region-defining natural feature types explicitly. OSM volcanic high points use `natural=volcano`, not `natural=peak`; the extractor must classify them as peak POIs when they are part of the hiking geography. A positive tile/search fixture for the defining summit is required before publication.

Tippecanoe's normal MVT buffers can emit a few tile containers just beyond a fractional rectangular clip envelope even after the geometry itself is clipped. Those containers violate the acquisition-envelope archive gate without adding usable coverage. The generic base/contour builders prune them from the intermediate MBTiles with `mbtiles_spatial_filter.py` before PMTiles conversion; if an existing archive fails this gate, prune its retained `.mbtiles`, reconvert, copy the result into the pack, and rerun coverage parity rather than weakening validation.

For Glacier landcover, keep both tagged ways and assembled multipolygon relations, including inner holes. Preserve the `natural` and `landuse` tags in `work/landcover.geojsonl` and retain `work/landcover-report.json` with the staging inputs. Before publishing, check actual `landcover` vector tiles for `natural=wood` or `landuse=forest` near the Going-to-the-Sun Road valleys, not just for the presence of the layer (ice and rock alone can populate it). Inspect the Vegetation toggle around Logan Pass and the lower valleys in both iPhone map modes.

Tahoe legacy path (`build_tahoe_pmtiles.py`) requires `python-osmium`, a pinned PBF, PAD-US/GNIS/NHD caches and emits the Tahoe schema (`water_label`, `boundary`, different label properties). Do not use it for a new region unless deliberately matching Tahoe’s schema.

### 5.4 Routing graph and places index

For the Overpass path:

```sh
python3 data-pipeline/build_glacier_graph.py \
  --work data-pipeline/build/<region-id>/work \
  --output data-pipeline/build/<region-id> \
  --bounds <west>,<south>,<east>,<north> \
  --region-id <region-id>
```

Outputs `graph.sqlite` and `places.sqlite` plus `graph-places-report.json`. Verify `meta` counts, place count, and that routable ways were found. For Tahoe-style packs, the legacy path is `build_tahoe_development.py` + `compact_tahoe_pack.py`; that contract is region-specific. Keep the fixed filenames above; the manifest may declare them under `routing`/`routingGraph`/`search`/`places` ids for cataloging, but the runtime lookup is filename-based.

### 5.5 Terrain DEM

```sh
python3 data-pipeline/build_terrain_from_terrarium.py \
  --bounds <west>,<south>,<east>,<north> \
  --output data-pipeline/build/<region-id>-terrain \
  --min-zoom 8 --max-zoom 13 \
  --name "TrailMap <region> terrain"
```

Outputs `terrain.pmtiles` and `terrain.json`. Terrarium source is z13; package zooms are a product decision. Keep lossless Terrarium encoding; do not derive DEM from contours or use black/transparent pixels as a mask.

### 5.6 Contours

```sh
python3 data-pipeline/build_region_contours_from_terrarium.py \
  --bounds <west>,<south>,<east>,<north> \
  --source-mbtiles data-pipeline/build/<region-id>-terrain/terrarium-source.mbtiles \
  --output data-pipeline/build/<region-id>-contours/<region-id>-contours.pmtiles \
  --interval 20 --min-zoom 10 --max-zoom 14
```

Outputs a PMTiles archive with source layer `contour`, `elevation_m`, and index booleans every fifth interval. Record `effectivePixelSizeMetersApprox`, interval, index interval and overzoom notes in the manifest. Contours are optional; omit the artifact when absent.

### 5.7 Elevation profile sidecar (optional)

`build_glacier_elevation.py --bounds <west>,<south>,<east>,<north> --output ... --source-mbtiles <shared-terrarium-cache> --source-revision <region-id>-terrarium --footprint-plan <plan>` produces the `elevation.sqlite` profile grid used by Tahoe-style elevation profiles. Its grid envelope remains rectangular, but blocks wholly outside the usable footprint are omitted; the iOS reader already treats missing blocks as no-data. It is still Glacier-named and its built-in validation references are Glacier-specific; for a new region, verify sampled elevations manually or generalize the validation points. Only advertise elevationProfile after decoding checks pass, and keep the file named `elevation.sqlite` beside the base archive.

### 5.8 Cartography sidecar

Use the generic driver for Overpass regions:

```sh
python3 data-pipeline/build_region_cartography.py \
  --region-id <region-id> \
  --work data-pipeline/build/<region-id>/work \
  --boundary data-pipeline/boundary-sources/<region-id>-padus.geojson \
  --footprint-plan data-pipeline/footprints/<region-id>-plan.json \
  --output data-pipeline/build/<region-id>/cartography-<region-id>.json
```

The older `build_cartography_preview_features.py` remains a Tahoe/Glacier-specific driver; new regions should use the generic script, which reuses `preview_features` and `peak_features` with the same staged extracts and padded MultiPolygon. Output `cartography-<key>.json` with:

- `trails`: label-only LineStrings inside the footprint with `label_tier`, `label_width_m`, `carrier_length_m`, `label_rank`, `source_distance_m`, `ref`, `name`.
- `boundaries`: clipped administrative boundary lines with `name`, `agency`, `boundary_class`; prefer USFS/NPS/PAD-US authoritative boundaries over ownership parcels; never turn a rectangular clip seam into a named boundary.
- `search`: point features with `name`, `kind`, `coordinate` for map search.
- optional `peaks`: clipped named peaks with source elevation when vector-tile thinning would drop them; include numeric `local_relief_m` for ranked peak ordering.

Use the same source snapshot for base and sidecar so labels do not point at removed features. The iOS resolver loads this file only through the declared `cartography` manifest role (`.json`); it never treats sidecar contents as executable or remote resources.

### 5.9 Assemble pack, catalog, coverage and manifest

Never leave stale artifacts in the final pack directory. The assembler must copy or regenerate every rebuilt artifact from the current staging outputs before hashing; do not rely on files left behind by a prior candidate. Preserve superseded candidates outside the pack directory.

Use `assemble_region_pack.py` for the standard Overpass/Terrarium path:

```sh
python3 data-pipeline/assemble_region_pack.py \
  --config data-pipeline/regions/<region-id>.json \
  --revision <immutable-revision>
```

It recreates `data-pipeline/build/<region-id>/pack/` from current staging outputs, copies base/terrain/contours/graph/places/elevation/cartography/icon artifacts, writes metadata, hashes final bytes, validates the zip, and emits `data-pipeline/build/<region-id>/<region-id>.trailmappack`. Never leave stale artifacts in the final pack directory. Preserve superseded candidates outside the pack directory. The generated files are:

- `catalog.json` — build report/catalog consumed by web `/api/v1/catalog`; include components, artifacts, checksums, zooms, bounds, sources and capabilities.
- `coverage.json` — rectangular acquisition envelope plus the authoritative usable Polygon/MultiPolygon footprint consumed by route generation, masking, diagnostics, and coverage validation.
- `manifest.json` — installer contract, schemaVersion 1.

### 5.10 Production included-route requirement

A region pack is not production-complete until it ships a reviewed schema-v2 `routes.sqlite` containing **at least 50 of the most popular hikes in the region**. “Popular” must be justified from managing-agency use data, official trail guides, agency-recommended hike lists, or another documented regional-source hierarchy; do not fill the count with obscure or redundant micro-routes merely to reach 50. Prefer a geographically balanced mix of day hikes, signature loops, and important point-to-point/backpacking corridors when those are part of the region’s normal hiking demand.

Every shipped route must satisfy the production contract in `Plans/TrailMap-Route-Package-Contract.md`: authoritative itinerary evidence, explicit evidence-backed anchors, machine-generated geometry constrained by the pack graph and usable footprint, sampled pack elevation, provenance, warnings, editorial approval, and `status='published'`. Review-required or candidate rows do not count toward the 50-route minimum. Difficulty and area remain absent unless trustworthy sourced values exist.

Temporary or seasonal closure does not by itself disqualify an otherwise popular route: these catalogs are offline reference data, not live closure feeds. Carry exact closure, permit, seasonal-access, or hazard facts forward as machine-readable production warnings and human-readable provenance/notes. Permanently closed, non-routable, redundant, outside-footprint, or ambiguous routes must be rejected rather than padded into the catalog.

Document any exception before publication. A small or highly constrained region may ship fewer than 50 only when the coordinator records why the region cannot support 50 distinct authoritative popular hikes and the user explicitly approves that exception. Never ship an empty, synthetic, duplicated, or unreviewed catalog merely to satisfy the artifact contract.

#### Production route pipeline

Use a reviewed multi-stage pipeline; do not hand-edit production geometry or approvals:

1. **Research inventory and recipes** with authoritative popularity evidence. Inventory agents rank candidates; recipe agents convert them to schema-v1 recipes with evidence-backed WGS84 anchors. Reject outside-footprint, permanently non-routable, redundant, or ambiguous routes rather than guessing.
2. **Merge mechanically** with `route_catalog/merge_workflow_recipes.py`. The merger validates schema and detects duplicates but does not editorially approve anything.
3. **Build schema-v1 drafts** with `route_catalog/build_region_route_drafts.py` against the exact pack directory that will be assembled. Inspect `draft-build-report.json`, each `review.json`, snap failures, footprint exceptions, false loops, and distance mismatches.
4. **Repair and supplement** before editorial review. Repair stale lollipop/access-stem recipes, correct evidence-backed snap failures, and replace out-of-scope or defective routes with the next most popular in-footprint candidates. Apply judgment-based agent output only through `route_catalog/apply_route_recipe_repairs.py`, then regenerate drafts because recipe or graph bytes invalidate prior candidates.
5. **Prepare independent review inputs** with `route_catalog/prepare_route_review_inputs.py`. Editorial agents must independently verify managing-agency evidence, popularity, distance consistency, anchor order, closure/permit facts, and production warnings. Generation exceptions and undrafted routes cannot be approved.
6. **Extract reconciliation output** with `route_catalog/extract_editorial_approvals.py`, then fingerprint selected candidates with `route_catalog/prepare_route_approvals.py`. These tools are mechanical; they are not a substitute for editorial review.
7. **Publish schema v2** with `route_catalog/publish_route_catalog.py`. It refuses fewer than 50 approved routes unless `--route-count-exception` documents explicit user approval. Production warnings must be objects with stable lowercase-hyphen codes and must not ship internal review codes such as `alignment-access-review` or `loop-reuses-edges`.
8. **Assemble after publication** with `assemble_region_pack.py --routes <published>/routes.sqlite`. The assembler verifies schema v2, published status, compatible map revision, graph/elevation dependency hashes, and the 50-route minimum. Rebuild the pack archive and validate coverage parity before any upload.

If a popular gateway/trailhead route falls just outside the usable footprint, do not silently include it. Either reject/replace it, or deliberately revise the footprint plan with authoritative access corridors and rebuild every dependent layer before restarting route generation. Rectangular acquisition-envelope coverage alone never makes a route in scope.

#### Version-1 manifest contract

Required top-level fields: `schemaVersion: 1`, `regionID`, `revision`, `name`, object `coverage` `{west,south,east,north}`, and `artifacts[]`. New Glacier-style packs also require a valid top-level `footprint` MultiPolygon; legacy rectangular packs may omit it. Each artifact declares `id`, `filename`, `bytes`, `sha256`, `required`, plus optional `downloadBytes`, `installedBytes`, `encoding`, `schemaVersion`, `regionID`, `catalogRevision`, `compatibleMapRevision`, `dependencies`, `minZoom`, `maxZoom`. Unknown optional fields are ignored; a new `schemaVersion` major is rejected.

Role ids the iOS resolver understands:

- Base: `map`, `basemap`, `baseTiles`. PMTiles (`.pmtiles`) is preferred over PDF (`.pdf`) regardless of artifact order; PDF remains available for `Library.url`/fallback paths. Put `minZoom`/`maxZoom` on the vector base artifact.
- Terrain DEM: `terrainTiles`, `terrain` with `.pmtiles`.
- Contours: `contours` with `.pmtiles`.
- Included routes: `includedRoutes` with `.sqlite` (installer enforces schemaVersion 2 metadata and `routes.sqlite` filename).
- Cartography: `cartography` with `.json`.
- Icon: `icon` with `icon.png`, a 128×128 black-on-transparent silhouette.

Optional rendering metadata:

```json
"rendering": {
  "tileSchema": "hydro-v1",
  "relief": "soft",
  "attribution": "Map data © OpenStreetMap contributors · NHD · Elevation © USGS 3DEP / Mapzen Terrarium"
}
```

Recognized `tileSchema` values are `ranked-v1` (default) and `hydro-v1` (OSM/NHD). Recognized `relief` values are `balanced` (default), `soft`, and `high-detail`; unknown optional relief normalizes to `balanced`, while an unknown `tileSchema` rejects the pack. Omit `rendering` only for legacy/default ranked balanced packs. `attribution` is optional; the app falls back to legacy regional strings and then a generic OSM credit.

Legacy migration is deliberately narrow: only the two pre-`rendering` hydro IDs fall back when `rendering` is absent — `glacier-national-park` resolves as `hydro-v1`/`soft` and `yosemite-national-park` as `hydro-v1`/`high-detail`. Tahoe-style packs without `rendering` keep the `ranked-v1`/`balanced` default. New region IDs must declare `rendering` explicitly when they need a non-default schema or relief; there are no per-region renderer switches.

Style variants, layer fades and zoom thresholds are presentation hints. They are not guarantees that a feature exists at a given zoom; honest maps cannot render absent tiles, so keep advertised coverage, optional artifacts and capability flags truthful.

`build_region.py` emits `<region-id>-catalog.json`, but it is a build report for the components run in that invocation — not the final pack manifest. Assemble and verify the final manifest separately.

## 6. Client registration

### iOS

Rendering is manifest-driven through `RegionMapRegistry.registerBuiltIns()` and `OfflinePackStore`; do not fork `NavigationTerrainView` or `TileMapSurface` per region.

| File | Required change |
|---|---|
| `TrailMap/RegionMap.swift` | No per-region code for supported schemas. `RegionPackManifest.mapSource(in:)` resolves declared roles/files into `RegionMapSource`; bundled resource directories containing `manifest.json` are discovered automatically. |
| `TrailMap/OfflinePacks.swift` | No per-region code. `OfflinePackStore` validates schemaVersion 1, coverage, artifact size/SHA-256, supported base via `mapSource`, and the included-routes contract before installing. |
| `TrailMap/Library.swift` | Installed packs get deterministic pack-owned library rows through `syncInstalledPacks`. The three legacy bundled maps keep `registerBundledTahoe/Glacier/Yosemite` fixed UUIDs/defaults flags; a new bundled-only region needs an equivalent library row or should ship as a downloadable pack. |
| `project.pbxproj` | Add the pack folder as a folder reference/resource so files bundle. |
| `TrailMap/TileMapSurface.swift` | No per-region code for supported schemas. It consumes `RegionMapSource.resolvedTileSchema/resolvedRelief/resolvedAttribution/cartographyURL/coverageBounds`; sidecar cartography is loaded by declared URL. |
| `TrailMap/NavigationTerrainView.swift` | No per-region code. `NavigationTerrainPack.resolve` uses `pmtilesURL`/`terrainURL`/`contoursURL`/`cartographyURL` and bundle fonts only; `.id` includes revision/file identity so replaced packs do not reuse stale WebViews. |
| `TrailMap/TahoeRouting.swift` | No per-region code for supported filenames. `RegionResources.directory` follows the base PMTiles directory; routing/elevation/places use the fixed fallback filenames above, and `places(for:)` prefers declared cartography `search` before `places.sqlite`/`places.json`. |

For a downloadable pack, the producer contract is the version-1 manifest plus truthful optional artifacts. For a bundled-only experiment, keep the same manifest and add a library registration path; do not hardcode renderer tuples.

### Web

The web planner remains curated/legacy and does **not** read `.trailmappack` manifests.

| File | Required change |
|---|---|
| `web/app.js` | Add a `regions[]` entry (`id`, `name`, `detail`, `icon`, `center`, `zoom`, `bbox`, `base`, `baseUrl`, `dem`, `contours`) and add the same bounds to `COVERAGE_FOOTPRINTS`. |
| `web/coverage-fixtures.json` | Add `footprints.<id>` and `edgeTransects` for the new region. |
| `web/src/services/cartography.js` | `layers(regionId, options)` accepts `tileSchema`/`relief`/`packOverview` for the shared iOS terrain path, but desktop web callers still rely on the legacy `regionId` switch when no profile is supplied. Extend curated web regions explicitly. |
| `TrailMap/navigation-terrain.js` | Consumes `options.tileSchema`/`options.relief`/`options.name`/`options.attribution` from the native bridge; keep the region fallback only for old JS harnesses/desktop consumers. |
| `scripts/serve-tahoe-web.py` | Add the new pack directory/routes or generalize `packs`, `/api/v1/routing-graph/<id>`, `/api/v1/places`, `/api/v1/catalog` and `/pack/*` fallbacks. |
| Tests | Update/add `Tests/web-built-regions.cjs`, `Tests/map-layer-contract.cjs`, `Tests/test-region-coverage.py`, `Tests/test_contour_pack_contract.py`, `Tests/MapPackSourceSmoke.swift` and any hardcoded region lists. |

## 7. Validation gates

### 7.1 Automated fast checks

```sh
python3 scripts/test-native.py fast
scripts/test-web.sh
TRAILMAP_CHECK_PACKS=1 scripts/test-web.sh   # includes archive edge gate; slower
node --check web/app.js
node --test Tests/map-layer-contract.cjs Tests/web-built-regions.cjs Tests/elevation-regression.cjs
python3 -m unittest Tests.test_contour_pack_contract Tests.test_poi_classification Tests.test_polygon_coverage -v
```

`scripts/test-web.sh` runs Node checks plus Python unittests; the pack gate additionally runs `scripts/test-region-coverage.py`. Use `TRAILMAP_PYTHON` if the needed modules live in a different interpreter.

Focused iOS pack resolver smoke (host-side, no simulator):

```sh
xcrun swiftc -Onone \
  TrailMap/Geo.swift TrailMap/RegionMap.swift TrailMap/RouteModels.swift \
  TrailMap/TahoeRouting.swift TrailMap/RouteBundle.swift TrailMap/IncludedRouteCatalog.swift \
  TrailMap/OfflinePacks.swift Tests/MapPackSourceSmoke.swift \
  -o /tmp/trailmap22-pack-smoke
/tmp/trailmap22-pack-smoke /tmp/trailmap22-sample.trailmappack
```

This covers the three bundled manifests, a synthetic unknown-ID pack with renamed roles/missing optionals/unsupported schema, and a real `.trailmappack` install into an isolated store root when the archive path is supplied.

### 7.2 Archive and coverage parity

For final Glacier-style pack files, point the gate at the pack directory. It reads the rectangular acquisition envelope and usable Polygon/MultiPolygon footprint from `coverage.json`/`manifest.json` automatically. `coverage.json footprint` is authoritative and is the same usable polygon contract enforced by footprint-aware route generation:

```sh
python3 scripts/validate_coverage_parity.py --pack-dir <pack-dir>
```

Before assembly, or when validating staged artifacts without pack metadata, supply the committed footprint plan:

```sh
python3 scripts/validate_coverage_parity.py \
  --footprint-plan data-pipeline/footprints/<region-id>-plan.json \
  --base <build>/<region>/<region>-base.pmtiles \
  --terrain <build>/<region>-terrain/terrain.pmtiles \
  --contours <build>/<region>-contours/<region>-contours.pmtiles \
  --graph <build>/<region>/graph.sqlite \
  --places <build>/<region>/places.sqlite \
  --elevation <build>/<region>-elevation/elevation.sqlite
```

Legacy rectangular packs can still use `--footprint=<west>,<south>,<east>,<north>`; they keep the older rectangle-edge transect behavior. In polygon mode the gate:

- verifies that `coverage.json`, `manifest.json`, and any supplied footprint plan share the same rectangular acquisition envelope and usable footprint; graph SQLite metadata and the elevation grid must still match that acquisition envelope. PMTiles header bounds are data extents/index hints, not coverage contracts: they must be internally sane and must not materially exceed the acquisition envelope, but smaller exact-clipped vector extents are valid and headers do not need to agree with one another;
- requires every terrain PMTiles cell with positive-area intersection with the usable footprint at each native zoom;
- fails any tile wholly outside the rectangular acquisition envelope. Tiles or MVT/raster content outside the usable polygon but inside that envelope are acquisition margin: report counts, examples, and approximate vector outside-extent severity as diagnostics because web/iOS mask rendering to the footprint. Vector geometry is a failure only when it materially crosses outside the rectangular acquisition envelope;
- samples base and contour MVTs at deterministic interior horizontal/vertical scanline transects, including concave corridors, holes, and disconnected MultiPolygon members, and fails systematic missing/empty tiles or zero `transportation`/`contour` features;
- checks graph/places SQLite integrity, non-empty content, and scanline-proximity dispersion diagnostics. Outside-footprint nodes/rows inside the rectangular acquisition envelope are invisible internal overshoot: report them as diagnostics/warnings, not automatic coverage failures, because footprint-aware route generation independently rejects use of outside-footprint geometry. `--strict-outside-usable` remains an opt-in exact-clip experiment, not the publication gate;
- decodes `elevation.sqlite` with the client-compatible deflate/int16 block lookup, requires interior footprint samples to return data, and reports outside-footprint elevation blocks as the same kind of invisible internal overshoot diagnostic.

Also run `pmtiles verify` on each PMTiles archive and decode-check `graph.sqlite`, `places.sqlite`, `elevation.sqlite`, and `routes.sqlite` schemas/meta. The validator is intentionally practical rather than a geometric proof: sparse vector/routing/place data cannot be required at every interior point, so those checks use representative transects and dispersion thresholds. Vector clipping diagnostics decode exact geometry and estimate outside-footprint extent, but deterministically cap straddling tiles at high tile counts and use a small quantization tolerance; terrain raster pixels inside footprint-straddling tiles are not pixel-mask-audited. The checks do not prove DEM pixel masking, visual quality, attribute correctness, or that every individual trail/place survived extraction. Geometry is planar lon/lat for regional non-antimeridian packs.

### 7.3 Manual/web gates

Serve the web app locally and inspect the new region with network blocked after load:

- Region card appears, switches correctly, and does not leak the previous region’s mask.
- Base, hillshade, contours, trails/boundaries/search sidecar load or degrade intentionally.
- Edge/corner transects at lowest terrain zoom, typical trail zoom and above native terrain max show inside coverage and no shaded terrain outside.
- Routing graph and places endpoints respond; elevation profile behaves per capability.

### 7.4 Manual/iOS gates

Install/run on device or simulator and verify:

- Library shows the map offline; Create and Navigate open it.
- Map pill, route picker, layer toggles, search, routing, elevation profile (if enabled) and 3D terrain (if supported) behave.
- Outside-footprint location never auto-switches maps; notice appears instead.
- Edge inspection at the same zooms as web; check pitch/tilt for terrain mesh clipping.
- Physical-device offline launch, memory/thermal and gesture checks before release.

### 7.5 Release checklist

- [ ] Region config, footprint, fixtures and sources pinned.
- [ ] All intended components built from the same source snapshot/revision.
- [ ] Pack manifest/catalog/coverage checksums match files; optional artifacts omitted when absent.
- [ ] Rendering profile uses only `ranked-v1`/`hydro-v1` and `balanced`/`soft`/`high-detail`.
- [ ] iOS manifest discovery/install resolution verified with `Tests/MapPackSourceSmoke.swift`.
- [ ] Web regions/footprints/fixtures/cartography/service routes complete (curated path).
- [ ] Automated gates pass; manual web/iOS edge and feature gates pass.
- [ ] Attribution/licenses recorded in manifest, catalog and in-app Sources.
- [ ] Rollback snapshots preserved before client/pack changes.

## 8. Test-case matrix for a new map

| ID | Gate | What to check | Evidence/command | Pass criteria |
|---|---|---|---|---|
| MAP-01 | Config | Region JSON valid and complete | `python3 data-pipeline/build_region.py build-region --config regions/<id>.json --output build --dry-run` | Dry run lists intended components; no missing placeholders. |
| MAP-02 | Footprint | Envelope and usable polygon identical everywhere | Compare config, manifest, catalog, `COVERAGE_FOOTPRINTS`, `coverage-fixtures.json`, iOS `coverageBounds` and top-level footprint | Same rectangular envelope and same MultiPolygon; hidden processing margin not advertised. |
| MAP-03 | Base build | Staged Overpass extracts non-empty | Inspect `build/<region>/work/*.geojsonl` counts/log | `transportation.geojsonl` non-empty; no silent empty critical layer. |
| MAP-04 | Base archive | PMTiles header/schema | `pmtiles verify`, header min/max zoom/bounds, layer list | Expected zooms/bounds; `transportation`, `water`, `landcover`, `place` present for Overpass schema; positive fixtures prove region-defining peaks/trailheads survive tiling. |
| MAP-05 | Terrain archive | Terrarium PMTiles + `terrain.json` | `pmtiles verify`, header bounds/zooms, pixel decode spot check | Lossless Terrarium; no contour-derived DEM; no false NoData mask. |
| MAP-06 | Contours archive | Contour PMTiles contract | Header zooms; layer `contour`; properties `elevation_m`, index flag | 20 m minor / 100 m index; masked display shows no lines outside footprint. |
| MAP-07 | Graph | `graph.sqlite` schema/meta | SQLite `meta`, node/edge counts, cell index | Nodes/edges/places non-zero; flags/oneway/access logic sane. |
| MAP-08 | Places | `places.sqlite` schema/count | SQLite `places` count, normalized names, coordinates inside footprint | Known gateway/interior names searchable; no bulk outside points. |
| MAP-09 | Elevation | `elevation.sqlite` decode | Grid/block decode; sample known elevations | Matches terrain/3DEP within tolerance; absent ⇒ capability false. |
| MAP-10 | Cartography | Sidecar schema/coverage | JSON validate; trails/boundaries/search/peaks inside footprint | Label-only trails; authoritative boundaries; no rectangular seam named as boundary. |
| MAP-11 | Manifest | Installer contract | JSON validate; schemaVersion 1; sha256/bytes match; coverage object; footprint polygon; filenames safe; rendering recognized | Downloadable pack uses object coverage; new packs carry footprint; required artifacts present; unknown optional metadata tolerated. |
| MAP-12 | Catalog | Build report consistency | `<id>-catalog.json` artifacts/zooms/bounds/capabilities | Matches final files; stale partial catalogs not shipped as manifest. |
| MAP-13 | Coverage parity | Polygon-aware archive gate | `scripts/validate_coverage_parity.py --pack-dir ...` (or `--footprint-plan ...` before assembly) | Pass; positive-area usable-footprint tile intersections covered; acquisition-margin coverage outside the polygon allowed but reported. |
| MAP-14 | Web region | Registration and fixtures | `node --test Tests/web-built-regions.cjs Tests/map-layer-contract.cjs` | Region appears, switches, mask does not leak. |
| MAP-15 | Web render | Visual edge/feature review | Local serve + blocked-network inspection | No shaded terrain outside; labels/routes/search work offline. |
| MAP-16 | iOS region | Registration and pack resolution | `Tests/MapPackSourceSmoke.swift`; `python3 scripts/test-native.py fast`; app launch | Manifest resolves; Library/Create/Navigate open map offline. |
| MAP-17 | iOS render | Visual edge/feature review | Simulator/device screenshots at edge zooms | Same coverage behavior as web; no blank strips/seams. |
| MAP-18 | Routing | Route create/navigate offline | TahoeRouting-style smoke or manual QA route | Graph routes inside footprint; outside snap fails gracefully. |
| MAP-19 | Search | Places/cartography search | Web `/api/v1/places`; iOS search | Known names found; aliases/refs behave; no network needed. |
| MAP-20 | Elevation profile | Profile graph accuracy | Route with known elevation; compare terrain samples | Correct units/distance; empty state when unsupported. |
| MAP-21 | 3D terrain | Navigate terrain mesh | Pitch/tilt on device; edge inspection | Mesh engages only when supported; no raised terrain outside footprint. |
| MAP-22 | Layer toggles | Hillshade/contours/trails/boundaries/peaks | UI toggles on both clients | Independent visibility; defaults sensible; no stale layers. |
| MAP-23 | Attribution | Sources/licenses | Manifest/catalog/in-app Sources | OSM/USGS/agency credits present and accurate. |
| MAP-24 | Regression | Existing maps unaffected | `scripts/test-web.sh`, `scripts/test-native.py fast`, targeted UI tests | Tahoe/Glacier/Yosemite behavior unchanged. |
| MAP-25 | Release | Immutable revision | Manifest revision, checksums, catalog, reports | Reproducible from pinned inputs; rollback boundary documented. |

## 9. Known gaps to generalize before calling the process “config-only”

- `build_cartography_preview_features.py` main remains a legacy Tahoe/Glacier driver; new regions should use `build_region_cartography.py` instead of adding more branches.
- The **web planner is still curated/legacy**: `web/app.js` regions, `web/coverage-fixtures.json`, and `scripts/serve-tahoe-web.py` do not consume `.trailmappack` manifests.
- Built-in library IDs/icon assets for Tahoe/Glacier/Yosemite remain legacy fixed registrations; installed packs use deterministic pack-owned rows instead.
- Diagnostic Yosemite paths intentionally retain some legacy seams for QA; do not copy them into new producer contracts.
- `build_region.py` catalog is per-run; use `assemble_region_pack.py` for final manifest/catalog/archive assembly rather than treating that report as a release manifest.
- Production schema-v2 route generation remains recipe/review-driven; packs are incomplete until the 50-popular-hike requirement in section 5.10 is met or an explicit user-approved exception is recorded. Do not ship empty or unreviewed `routes.sqlite` files merely to fill the package contract.
- `build_glacier_elevation.py` validation references are Glacier-specific.
- Coverage fixtures and several tests still hardcode `tahoe`/`glacier`/`yosemite`; extend them when adding regions to the curated web path.
- `Tests/MapPackSourceSmoke.swift` installation expectations are fixture-specific; use or generalize a dynamic archive-ID harness when qualifying a new `.trailmappack`.
