# TrailMap New Map Generation and Release Runbook

Distilled from the work that made **Tahoe Desolation** and **Glacier National Park** functional. Use this when adding a third region or rebuilding an existing pack. It is a process contract, not a replacement for the source specs in `Plans/`.

Related contracts:

- Coverage and label contract: `Plans/TrailMap-Map-Architecture-and-Label-Handoff.md`
- Pipeline overview and coverage gates: `data-pipeline/README.md`
- Source catalog/release-manifest prototype: `data-pipeline/source-catalog.json`, `data-pipeline/release-manifest.example.json`

## 1. What made the shipped maps work

| Region | Data path that worked | Pack artifacts | Client registration | Known gaps to avoid repeating |
|---|---|---|---|---|
| Tahoe Desolation | California OSM PBF + PAD-US/GNIS/NHD caches → `build_tahoe_pmtiles.py --cartography-preview` → `base.pmtiles`; Terrarium/3DEP terrain → `terrain.pmtiles`; contours → `contours.pmtiles`; dev pack → PDF/`graph.json`/`elevation.sqlite`/`places.json` → `compact_tahoe_pack.py` → `graph.sqlite`/`places.sqlite`/catalog/coverage/manifest; `build_cartography_preview_features.py` → `cartography-tahoe.json` | `TrailMap/TahoeDevelopment/` | iOS `RegionMapRegistry` + `Library.registerBundledTahoe()`; web `regions[]` id `tahoe` | Legacy Tahoe builders are region-specific (`build_tahoe_*`, hardcoded bounds/PBF). Terrain is smaller than base in the legacy extent. `elevation.sqlite` is a separate profile grid, not the Terrarium DEM. |
| Glacier National Park | `regions/glacier-national-park.json` → `build_region.py` orchestrator → `build_glacier_pmtiles.py` staged Overpass `work/*.geojsonl` → `base.pmtiles`; `build_terrain_from_terrarium.py` → `terrain.pmtiles` + `terrain.json`; `build_region_contours_from_terrarium.py` → `contours.pmtiles`; `build_glacier_graph.py` → `graph.sqlite` + `places.sqlite`; `build_glacier_elevation.py` → `elevation.sqlite`; cartography sidecar → `cartography-glacier.json` | `TrailMap/GlacierNationalPark/` | iOS `RegionMapRegistry` + `Library.registerBundledGlacier()` + `NavigationTerrainPack.resolve` tuple; web `regions[]` id `glacier` | Catalog emitted by `build_region.py` only reflects the components run in that invocation. Manifest has no `catalog.json`/`coverage.json`/PDF. Cartography builder, style variants, web serve routes and iOS terrain resolver are still partly hardcoded. |

The repeatable path is now mostly config-driven on the **data** side (`build_region.py` + generic Terrarium/Overpass builders), but a new region still requires explicit client registration and renderer/style decisions.

## 2. Non-negotiable contracts

1. **Advertised footprint vs processing buffer.** Define the user-facing footprint once as `[west, south, east, north]` and keep the larger processing/clip buffer separate. Every component — base PMTiles, terrain PMTiles, contour PMTiles, graph/places/elevation SQLite, cartography sidecar, web coverage fixtures, iOS `coverageBounds`, pack `manifest.json` — must use the same advertised bounds. Do not let a processing buffer become advertised coverage.
2. **Mask, don’t trust header bounds.** A PMTiles header is an index hint, not pixel clipping. The Glacier bug was unmasked Terrarium pixels outside the footprint even though headers were correct. Both web and iOS need an effective outside-footprint mask for terrain/hillshade, and vectors must be clipped to the advertised footprint.
3. **Artifacts are independent.** Base vectors, Terrarium DEM, contour vectors, routing graph, places index, elevation profile grid, cartography sidecar, catalog, coverage report and manifest are separate artifacts with their own checksums. Do not derive one from another as a shortcut.
4. **Capability flags must match files.** If `capabilities.elevationProfile` is true, ship a readable `elevation.sqlite`; if `routing`/`search` are true, ship `graph.sqlite`/`places.sqlite`. Optional components may be absent, but then the flag must be false or the client must degrade cleanly.
5. **No silent region fallback.** A new region must be registered explicitly. Tahoe and Glacier style/layer assumptions are not automatically correct for a different schema or coverage shape.
6. **Attribution and licenses are part of the release.** Record OSM, USGS 3DEP/Terrarium, GNIS/NHD/PAD-US or agency boundary sources, dates, licenses and any redistribution limits in the pack manifest/catalog and in-app Sources/Map Info.

## 3. Preflight

Run from the repo root:

```sh
cd "/Users/jlampertius/Desktop/Offline Map App"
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
   web/app.js web/src/services/cartography.js web/coverage-fixtures.json \
   project.pbxproj .trailmap-review/pre-<region>-pack/ 2>/dev/null || true
```

## 4. Inputs to lock before building

| Input | Required value | Notes |
|---|---|---|
| `id` | Stable slug, e.g. `yosemite-national-park` | Use the same `regionID` in iOS registry, pack manifest, graph/places meta, catalog and web coverage fixtures. Web may use a shorter display id (`tahoe`, `glacier`); document the mapping. |
| `name` | Display name | Used in Library, Navigate pill, catalog and manifest. |
| `footprint.bounds` | `[west, south, east, north]` | Advertised coverage. Confirm against authoritative park/forest boundary or product decision; a bbox is only an index. |
| `footprint.bufferKm` | Processing buffer, e.g. `2` | Fetch/clip buffer only; do not advertise it. |
| `gatewayFixtures` | Named interior/edge approach points | At least one gateway, one interior, one edge and one outside fixture set for coverage tests. |
| `zooms` | base/terrain/contours min/max | Current pilots: base z6–15, terrain z8–13 (Tahoe) or z8–12 (Glacier), contours z9–15 (Tahoe) or z10–14 (Glacier). |
| `standardComponents` | base, terrain, contours, places, routing, elevationProfile | `elevationProfile` is a capability, not always a standard component. |
| `capabilities` | routing/search/hillshade/contours/elevationProfile | Must match shipped files and client UI. |
| `sources` | OSM type (`overpass` or `pbf`), elevation (`terrarium` or `3dep-image-server`), boundary sources | Record endpoint/snapshot, attribution, license, date. |
| `filenames` | Prefer generic pack names | Recommended inside a pack dir: `base.pmtiles`, `terrain.pmtiles`, `contours.pmtiles`, `graph.sqlite`, `places.sqlite`, `elevation.sqlite`, `cartography-<region>.json`, `manifest.json`, `catalog.json`, `coverage.json`. |
| `cartography/style key` | `cartography-<key>.json` and style variant | Decide whether the base schema matches Tahoe (`water_label`, `boundary`) or Glacier/Overpass (`transportation`, `water`, `landcover`, `place`) before registering. |

## 5. Build sequence

### 5.1 Region config and dry run

Create `data-pipeline/regions/<region-id>.json` using `glacier-national-park.json` as the template for the generic Overpass/Terrarium path, or `tahoe-desolation.json` only for a Tahoe-style PBF refresh.

```sh
python3 data-pipeline/build_region.py build-region \
  --config regions/<region-id>.json \
  --output build --dry-run
```

Verify the dry run expands `{build}`, `{boundsCsv}` and `{regionId}` correctly and lists every intended component. For a first Overpass build, do **not** keep `--skip-fetch` in the base component until `build/<region>/work/*.geojsonl` exists; `--skip-fetch` reuses staged extracts and will fail or produce empty layers if staging is absent.

### 5.2 Base vectors

Preferred generic path: `build_glacier_pmtiles.py` despite the name — it is the reusable Overpass builder.

```sh
python3 data-pipeline/build_glacier_pmtiles.py \
  --region-id <region-id> --name "<region-id>-base" \
  --bounds <west>,<south>,<east>,<north> \
  --output data-pipeline/build/<region-id> \
  --tippecanoe /tmp/trailmap-tools/opt/local/bin/tippecanoe \
  --pmtiles /tmp/trailmap-tools/pmtiles/pmtiles
```

First run fetches per-layer Overpass extracts into `work/*.geojsonl`; later runs can add `--skip-fetch`. The script degrades per-layer failures to empty layers with warnings — inspect the log and staged counts before continuing. `transportation.geojsonl` must be non-empty or routing/search will be meaningless.

For Glacier landcover, keep both tagged ways and assembled multipolygon relations, including inner holes. Preserve the `natural` and `landuse` tags in `work/landcover.geojsonl` and retain `work/landcover-report.json` with the staging inputs. Before publishing, check actual `landcover` vector tiles for `natural=wood` or `landuse=forest` near the Going-to-the-Sun Road valleys, not just for the presence of the layer (ice and rock alone can populate it). Inspect the Vegetation toggle around Logan Pass and the lower valleys in both iPhone map modes.

Tahoe legacy path (`build_tahoe_pmtiles.py`) requires `python-osmium`, a pinned PBF, PAD-US/GNIS/NHD caches and emits the Tahoe schema (`water_label`, `boundary`, different label properties). Do not use it for a new region unless deliberately matching Tahoe’s schema.

### 5.3 Routing graph and places index

For the Overpass path:

```sh
python3 data-pipeline/build_glacier_graph.py \
  --work data-pipeline/build/<region-id>/work \
  --output data-pipeline/build/<region-id> \
  --bounds <west>,<south>,<east>,<north> \
  --region-id <region-id>
```

Outputs `graph.sqlite` and `places.sqlite` plus `graph-places-report.json`. Verify `meta` counts, place count, and that routable ways were found. For Tahoe-style packs, the legacy path is `build_tahoe_development.py` + `compact_tahoe_pack.py`; that contract is region-specific.

### 5.4 Terrain DEM

```sh
python3 data-pipeline/build_terrain_from_terrarium.py \
  --bounds <west>,<south>,<east>,<north> \
  --output data-pipeline/build/<region-id>-terrain \
  --min-zoom 8 --max-zoom 13 \
  --name "TrailMap <region> terrain"
```

Outputs `terrain.pmtiles` and `terrain.json`. Terrarium source is z13; package zooms are a product decision. Keep lossless Terrarium encoding; do not derive DEM from contours or use black/transparent pixels as a mask.

### 5.5 Contours

```sh
python3 data-pipeline/build_region_contours_from_terrarium.py \
  --download --bounds <west>,<south>,<east>,<north> \
  --output data-pipeline/build/<region-id>-contours/<region-id>-contours.pmtiles \
  --interval 20 --min-zoom 10 --max-zoom 14
```

Outputs a PMTiles archive with source layer `contour`, `elevation_m`, and index booleans every fifth interval. Record `effectivePixelSizeMetersApprox`, interval, index interval and overzoom notes in the manifest.

### 5.6 Elevation profile sidecar (optional)

`build_glacier_elevation.py --bounds <west>,<south>,<east>,<north> --output ...` produces the `elevation.sqlite` profile grid used by Tahoe-style elevation profiles. It is Glacier-named and its built-in validation references are Glacier-specific; for a new region, verify sampled elevations manually or generalize the validation points. Only set `elevationProfile: true` after decoding checks pass.

### 5.7 Cartography sidecar

`build_cartography_preview_features.py` has Tahoe/Glacier branches and hardcoded inputs. For a new region, reuse `preview_features`, `peak_features` and `federal_boundaries` with that region’s staged extracts and footprint, or generalize the script first. Output `cartography-<key>.json` with:

- `trails`: label-only LineStrings inside the footprint with `label_tier`, `label_width_m`, `carrier_length_m`, `label_rank`, `source_distance_m`, `ref`, `name`.
- `boundaries`: clipped administrative boundary lines with `name`, `agency`, `boundary_class`; prefer USFS/NPS/PAD-US authoritative boundaries over ownership parcels; never turn a rectangular clip seam into a named boundary.
- `search`: point features with `name`, `kind`, `coordinate` for map search.
- optional `peaks`: clipped named peaks with source elevation when vector-tile thinning would drop them.

Use the same source snapshot for base and sidecar so labels do not point at removed features.

### 5.8 Assemble pack, catalog, coverage and manifest

Create the final pack directory (bundled `TrailMap/<PackDir>/` or staging `data-pipeline/build/<region-id>/pack/`) and copy artifacts with the chosen filenames. Then write:

- `catalog.json` — build report/catalog consumed by web `/api/v1/catalog`; include components, artifacts, checksums, zooms, bounds, sources and capabilities.
- `coverage.json` — advertised footprint and edge transects for diagnostics.
- `manifest.json` — installer contract. For downloadable `.trailmappack`, use the Glacier-style object coverage `{ "west": ..., "south": ..., "east": ..., "north": ... }` and artifact entries with `id`, `filename`, `bytes`, `sha256`, `required`, plus zoom/coverage/encoding notes where applicable. Do **not** copy Tahoe’s legacy array coverage into a downloadable pack manifest; `OfflinePacks` expects the object form.

`build_region.py` emits `<region-id>-catalog.json`, but it is a build report for the components run in that invocation — not the final pack manifest. Assemble and verify the final manifest separately.

## 6. Client registration

### iOS

| File | Required change |
|---|---|
| `TrailMap/RegionMap.swift` | Add `RegionMapSource` in `RegionMapRegistry.registerBuiltIns()` with `pmtilesURL`, `terrainURL`, `contoursURL`, `coverageBounds`, `styleVariant`, `minNativeZoom`, `maxNativeZoom`. `RegionResources` already derives sidecar filenames generically. |
| `TrailMap/Library.swift` | Add `registerBundled<Region>()` with a new stable UUID, defaults key, name, `regionID`, kind, source URLs, coverage and capability flags; call it during app region registration. |
| `project.pbxproj` | Add the pack folder as a folder reference/resource so files bundle. |
| `TrailMap/TileMapSurface.swift` | Extend the `cartographyRegion` switch and choose the correct `styleVariant`/layer schema. Tahoe and Glacier variants are not interchangeable; a new schema needs new layer logic, not a forced variant. |
| `TrailMap/NavigationTerrainView.swift` | Extend `NavigationTerrainPack.resolve` with the new `(region, directory, base, dem, contours)` tuple or generalize it to resolve from pack metadata. Without this, Navigate 3D returns nil for the new region. |
| `TrailMap/RegionMap.swift` `RegionResources.places` | Optional: extend the cartography-sidecar switch if `search` should override `places.sqlite`; otherwise `places.sqlite` works generically. |

### Web

| File | Required change |
|---|---|
| `web/app.js` | Add a `regions[]` entry (`id`, `name`, `detail`, `icon`, `center`, `zoom`, `bbox`, `base`, `baseUrl`, `dem`, `contours`) and add the same bounds to `COVERAGE_FOOTPRINTS`. |
| `web/coverage-fixtures.json` | Add `footprints.<id>` and `edgeTransects` for the new region. |
| `web/src/services/cartography.js` | `layers(regionId)` currently special-cases `regionId === 'glacier'` for fade starts/water-label tiers. Extend it for the new region or drive it from a region schema/variant instead of hardcoding Glacier. |
| `TrailMap/navigation-terrain.js` | Same issue: `TrailMapCartography.layers` uses `options.region === 'glacier'`. Update for renderer parity with web. |
| `scripts/serve-tahoe-web.py` | Add the new pack directory/routes or generalize `packs`, `/api/v1/routing-graph/<id>`, `/api/v1/places`, `/api/v1/catalog` and `/pack/*` fallbacks. |
| Tests | Update/add `Tests/web-built-regions.cjs`, `Tests/map-layer-contract.cjs`, `Tests/test-region-coverage.py`, `Tests/test_contour_pack_contract.py` and any hardcoded region lists. |

## 7. Validation gates

### 7.1 Automated fast checks

```sh
python3 scripts/test-native.py fast
scripts/test-web.sh
TRAILMAP_CHECK_PACKS=1 scripts/test-web.sh   # includes archive edge gate; slower
node --check web/app.js
node --test Tests/map-layer-contract.cjs Tests/web-built-regions.cjs Tests/elevation-regression.cjs
python3 -m unittest Tests.test_contour_pack_contract Tests.test_poi_classification -v
```

`scripts/test-web.sh` runs Node checks plus Python unittests; the pack gate additionally runs `scripts/test-region-coverage.py`. Use `TRAILMAP_PYTHON` if the needed modules live in a different interpreter.

### 7.2 Archive and coverage parity

For the final pack files used by both clients:

```sh
python3 scripts/validate_coverage_parity.py \
  --footprint=<west>,<south>,<east>,<north> \
  --pack-dir <pack-dir>
# or explicit names:
python3 scripts/validate_coverage_parity.py \
  --footprint=<west>,<south>,<east>,<north> \
  --base <pack-dir>/base.pmtiles \
  --terrain <pack-dir>/terrain.pmtiles \
  --contours <pack-dir>/contours.pmtiles
```

Also run `pmtiles verify` on each PMTiles archive and decode-check `graph.sqlite`, `places.sqlite`, `elevation.sqlite` schemas/meta. This gate rejects wholly-outside terrain/contour tiles and checks header bounds/vector edge samples; it does not prove DEM pixel masking or visual quality.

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
- [ ] Pack manifest/catalog/coverage checksums match files.
- [ ] iOS registry/library/terrain/style/cartography registration complete.
- [ ] Web regions/footprints/fixtures/cartography/service routes complete.
- [ ] Automated gates pass; manual web/iOS edge and feature gates pass.
- [ ] Attribution/licenses recorded in manifest, catalog and in-app Sources.
- [ ] Rollback snapshots preserved before client/pack changes.

## 8. Test-case matrix for a new map

| ID | Gate | What to check | Evidence/command | Pass criteria |
|---|---|---|---|---|
| MAP-01 | Config | Region JSON valid and complete | `python3 data-pipeline/build_region.py build-region --config regions/<id>.json --output build --dry-run` | Dry run lists intended components; no missing placeholders. |
| MAP-02 | Footprint | Advertised bounds identical everywhere | Compare config, manifest, catalog, `COVERAGE_FOOTPRINTS`, `coverage-fixtures.json`, iOS `coverageBounds` | Same `[w,s,e,n]`; buffer not advertised. |
| MAP-03 | Base build | Staged Overpass extracts non-empty | Inspect `build/<region>/work/*.geojsonl` counts/log | `transportation.geojsonl` non-empty; no silent empty critical layer. |
| MAP-04 | Base archive | PMTiles header/schema | `pmtiles verify`, header min/max zoom/bounds, layer list | Expected zooms/bounds; `transportation`, `water`, `landcover`, `place` present for Overpass schema. |
| MAP-05 | Terrain archive | Terrarium PMTiles + `terrain.json` | `pmtiles verify`, header bounds/zooms, pixel decode spot check | Lossless Terrarium; no contour-derived DEM; no false NoData mask. |
| MAP-06 | Contours archive | Contour PMTiles contract | Header zooms; layer `contour`; properties `elevation_m`, index flag | 20 m minor / 100 m index; no lines wholly outside footprint. |
| MAP-07 | Graph | `graph.sqlite` schema/meta | SQLite `meta`, node/edge counts, cell index | Nodes/edges/places non-zero; flags/oneway/access logic sane. |
| MAP-08 | Places | `places.sqlite` schema/count | SQLite `places` count, normalized names, coordinates inside footprint | Known gateway/interior names searchable; no bulk outside points. |
| MAP-09 | Elevation | `elevation.sqlite` decode | Grid/block decode; sample known elevations | Matches terrain/3DEP within tolerance; absent ⇒ capability false. |
| MAP-10 | Cartography | Sidecar schema/coverage | JSON validate; trails/boundaries/search/peaks inside footprint | Label-only trails; authoritative boundaries; no rectangular seam named as boundary. |
| MAP-11 | Manifest | Installer contract | JSON validate; sha256/bytes match; coverage object; filenames safe | Downloadable pack uses object coverage; required artifacts present. |
| MAP-12 | Catalog | Build report consistency | `<id>-catalog.json` artifacts/zooms/bounds/capabilities | Matches final files; stale partial catalogs not shipped as manifest. |
| MAP-13 | Coverage parity | Archive edge gate | `scripts/validate_coverage_parity.py --footprint=... --pack-dir ...` | Pass; tiles straddling edge allowed, wholly-outside rejected. |
| MAP-14 | Web region | Registration and fixtures | `node --test Tests/web-built-regions.cjs Tests/map-layer-contract.cjs` | Region appears, switches, mask does not leak. |
| MAP-15 | Web render | Visual edge/feature review | Local serve + blocked-network inspection | No shaded terrain outside; labels/routes/search work offline. |
| MAP-16 | iOS region | Registration and pack resolution | `python3 scripts/test-native.py fast`; app launch | Library/Create/Navigate open map offline. |
| MAP-17 | iOS render | Visual edge/feature review | Simulator/device screenshots at edge zooms | Same coverage behavior as web; no blank strips/seams. |
| MAP-18 | Routing | Route create/navigate offline | TahoeRouting-style smoke or manual QA route | Graph routes inside footprint; outside snap fails gracefully. |
| MAP-19 | Search | Places/cartography search | Web `/api/v1/places`; iOS search | Known names found; aliases/refs behave; no network needed. |
| MAP-20 | Elevation profile | Profile graph accuracy | Route with known elevation; compare terrain samples | Correct units/distance; empty state when unsupported. |
| MAP-21 | 3D terrain | Navigate terrain mesh | Pitch/tilt on device; edge inspection | Mesh engages only when supported; no raised terrain outside footprint. |
| MAP-22 | Layer toggles | Hillshade/contours/trails/boundaries/peaks | UI toggles on both clients | Independent visibility; defaults sensible; no stale layers. |
| MAP-23 | Attribution | Sources/licenses | Manifest/catalog/in-app Sources | OSM/USGS/agency credits present and accurate. |
| MAP-24 | Regression | Existing maps unaffected | `scripts/test-web.sh`, `scripts/test-native.py fast`, targeted UI tests | Tahoe/Glacier behavior unchanged. |
| MAP-25 | Release | Immutable revision | Manifest revision, checksums, catalog, reports | Reproducible from pinned inputs; rollback boundary documented. |

## 9. Known gaps to generalize before calling the process “config-only”

- `build_cartography_preview_features.py` main still hardcodes Tahoe/Glacier inputs; reuse its functions or refactor before adding regions repeatedly.
- `TileMapSurface`/`TileMapStyle` and `web/src/services/cartography.js`/`navigation-terrain.js` still special-case `glacier`; add a region schema/variant field instead of per-region booleans.
- `NavigationTerrainPack.resolve` and `scripts/serve-tahoe-web.py` have hardcoded region routes/tuples.
- `build_region.py` catalog is per-run; final pack manifest/catalog assembly is still manual.
- `build_glacier_elevation.py` validation references are Glacier-specific.
- Coverage fixtures and several tests hardcode `tahoe`/`glacier`; extend them when adding the third region.
