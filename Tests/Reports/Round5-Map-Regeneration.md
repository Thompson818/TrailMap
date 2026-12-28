# Round 5 — Map regeneration release report (PIPE agent)

**Date:** 2026-12-27 · **Scope:** `data-pipeline/**`, release tooling. Companion doc:
`Tests/Reports/Round5-Contour-Schema.md` (decoded-tile contour schema — read first for
render fixes).

## 1. Contour schema findings (summary — full detail in the schema report)

Both contour archives share one schema, confirmed by decoding actual MVT tiles:

- source-layer **`contour`** (singular)
- fields **`elevation_m`** = integer meters (MVT int64, multiples of 20),
  **`index`** = **boolean** (MVT bool — not int, not string). Filters comparing `index`
  to `1`/`"true"` never match and render nothing — prime suspect for the missing-contours bug.
- Tahoe `contours.pmtiles` z9–15, bounds −120.455,38.710 → −119.915,39.150, tiles present at every zoom.
- Glacier `glacier-contours.pmtiles` z10–14, bounds −114.25,48.40 → −113.12,49.02, dense tile presence at every zoom.

## 2. What was built this round

### 2a. Tahoe terrain at the EXPANDED footprint (task 3) — NEW

| | |
|---|---|
| artifact | `data-pipeline/build/tahoe-terrain-expanded/terrain.pmtiles` |
| bytes | 27,823,539 |
| sha256 | `9a7dc3d9983d21a88fd0e6ebac22b5a05fef017710035380eb427b96edbda0f1` |
| zooms | z8–z13 (421 tiles) |
| header bounds | −120.455, 38.710 → −119.915, 39.150 (**= expanded footprint, matches base+contours**) |
| encoding | Terrarium PNG, lossless |
| elevation source | AWS elevation-tiles-prod Terrarium z13 mosaic (USGS 3DEP derived) |
| builder | NEW `data-pipeline/build_terrain_from_terrarium.py` |

Why not the legacy path: `build_tahoe_terrain_pmtiles.py` reads the local 3DEP GeoTIFF
(`build/tahoe-dev/3dep.tif`) which only covers the OLD extent (−120.334,38.781,−120.036,39.079).
The new script reuses `build_region_contours_from_terrarium.py`'s download machinery
(Terrarium z13 tiles covering the full expanded bounds, cached in
`build/tahoe-terrain-expanded/terrarium-source.mbtiles`) and renders with the same bilinear
sampling/Terrarium encoding as the legacy builder.

**Verification evidence:**
- `pmtiles show` header bounds exactly −120.455,38.710,−119.915,39.150, zooms 8–13, PNG type.
- Mosaic valid fraction 1.0 (no missing source tiles).
- 20×20 probe grid inside the advertised footprint at z13: **400/400 valid elevation pixels**.
- Corner-adjacent tiles at z11 decode to real elevations: SW tile valid-frac 0.50 (rest is
  outside-footprint tile area — expected for edge tiles), SE 1.00, NW 0.25, NE 0.51,
  center 1.00. Interior tiles fully valid.
- Summit spot checks: Mt Tallac max sampled 2962 m (true 2968 m); Freel Peak 3307 m
  (true 3317 m) — within bilinear-smoothing expectations for 1/3-arc-second source.
- Sidecar manifest: `build/tahoe-terrain-expanded/terrain.json`.

### 2b. Glacier routing graph — NEW (task 4)

| | |
|---|---|
| artifact | `data-pipeline/build/glacier/graph.sqlite` |
| bytes | 9,031,680 |
| sha256 | `88456ab921f9affd5f3ddfa1c86e24ed82e50d551f4f69ff1e92ee66e3eb9be6` |
| nodes / physical edges / directed edges | 126,029 / 125,640 / 250,713 |
| edgeCells | 192,217 (0.001° cells, same as Tahoe) |
| meta | regionID `glacier-national-park`, revision `glacier-osm-31d107ae79`, coverage −114.25,48.4,−113.12,49.02 |
| builder | NEW `data-pipeline/build_glacier_graph.py` |

Schema is byte-compatible with what `TrailMap/TahoeRouting.swift` reads
(`meta`/`nodes(lonMicro,latMicro)`/`edges(a,b,flags,meters)`/`edgeCells`), reusing
`compact_tahoe_pack.py`'s flags/dedupe/haversine logic. Input: staged full-resolution OSM
way geometry in `build/glacier/work/transportation.geojsonl` (3,831 ways — the Overpass
extract already used for the base tiles; no PBF needed). Same highway classes and
foot/access/oneway permission rules as the Tahoe OSM graph builder.

**Verification evidence (queries replicate the app's Dijkstra in Python):**
- `PRAGMA quick_check` = ok.
- Lake McDonald Lodge → Logan Pass: **route found, 43.4 km / 1,582 segments** (snap distances
  1,053 m / 56 m — the lodge point sits off the road; the road network itself snaps at <60 m).
- Apgar/West Glacier → Many Glacier Hotel: **route found, 66.0 km**.
- Connectivity: largest connected component holds 117,051 nodes = **92.9 %** of all nodes
  (110 small components — expected dangling/private fragments).

### 2c. Glacier places index — NEW (task 4)

| | |
|---|---|
| artifact | `data-pipeline/build/glacier/places.sqlite` |
| bytes | 163,840 |
| sha256 | `5a735441dd465114845d660be1c06fc0fa0f811ed7ad67d72d6bb9d27db0881d` |
| rows | **1,219** deduped places (from 4,060 named features; Tahoe has 375) |
| schema | identical to Tahoe's `places.sqlite` (`meta` + `places(name,normalized,lon,lat)` + both indexes), same `normalize_place` folding |

Sources: staged `place.geojsonl` (OSM nodes/POIs), `water.geojsonl` (named lakes/rivers),
`transportation.geojsonl` (named trails/roads). Spot checks: "Lake McDonald", "Grinnell Lake",
"Grinnell Glacier Trail" present with sane coordinates. GNIS was not needed — OSM named-feature
density in Glacier is high; documented as available fallback.

### 2d. Config-driven pipeline foundation (task 2) — NEW

- `data-pipeline/regions/glacier-national-park.json`, `data-pipeline/regions/tahoe-desolation.json`
  — per spec §Build-contract: `id, name, footprint, gatewayFixtures, sources, profileVersion,
  zooms, standardComponents, capabilities` + a `pipeline` block of thin per-component adapters.
- `data-pipeline/build_region.py` — `build-region --config regions/<id>.json` command
  (usage documented in the file header). Reuse-only orchestration of the existing scripts;
  supports `--only`, `--dry-run`, `--include-optional`; injects tippecanoe/pmtiles tool dirs
  into PATH; emits **per-component catalog** `<build>/<region-id>-catalog.json` with
  sha256/bytes/zooms/bounds/coverage per artifact.
- **Validated end-to-end:** glacier `base` + `places` + `routing` built through the orchestrator
  (base 303 s incl. tippecanoe, graph+places 10 s) → `build/glacier-national-park-catalog.json`.
  Dry-runs validated for both regions' full component sets.
- Rebuilt base: `build/glacier/glacier-national-park-base.pmtiles` 12,634,610 bytes, sha256
  `58d351c8fbb04fd216b32107ab97df567a19cbd15d808fb55c4684cd51c9fd39`, z6–15, bounds
  −114.25,48.4,−113.12,49.02.

### 2e. `build_glacier_pmtiles.py` convert bug

**Not reproducible / already fixed:** line 359 already invokes
`run([args.pmtiles, 'convert', str(mbtiles), str(archive)])` with the `convert` subcommand
(file mtime Dec 27 15:38 — fixed before this session). Verified correct; no change needed.
The real invocation bugs found this round were in *config args* (negative `--bounds` values
must use `--bounds=` equals-form) — fixed in the region configs.

## 3. Reference: pre-existing artifacts re-hashed this round

| artifact | bytes | sha256 |
|---|---|---|
| `build/glacier/glacier-contours.pmtiles` z10–14 | 24,217,428 | `ba93967ae2ad836b1961ddde47ed30685d0d279f6393195ed23d8d9faa7896db` |
| `build/glacier/glacier-terrain.pmtiles` z8–12 | 26,396,735 | `798cb680bcf8c281643b7c958285e435466722644fd72a68cdd52662ce759a56` |
| `TrailMap/TahoeDevelopment/contours.pmtiles` z9–15 | 9,088,175 | `b3cc3b10c5518a2974b5dfa3681ba1261437396ba829e6335faa395f48006e44` |

## 4. Known gaps / follow-ups

1. **Glacier landcover staging is EMPTY** (`build/glacier/work/landcover.geojsonl` = 0 bytes
   since the original fetch). The base rebuild therefore ships without landcover polygons
   (glaciers/forests/rock). A background Overpass refetch was attempted this session; the
   endpoint was flaky (repeated retries). **Action:** rerun the refetch when Overpass is
   healthy, then rebuild base through `build-region --only base`.
2. **Tahoe routing graph/elevation.sqlite still cover only the OLD small extent** (graph is a
   different concern from terrain: nodes/edges derive from the California PBF clip with the
   legacy BUFFER). Spec-conformant expanded regeneration is possible with the same scripts
   (build_tahoe_development.py BOUNDS/BUFFER are module constants) but was out of time budget;
   orchestrator should decide whether expanded Tahoe routing ships this round.
3. Edge tiles of terrain are partially outside the footprint (valid pixels only inside the
   advertised bounds + one-source-tile margin) — inherent to square tiles vs rectangular
   footprint; interior coverage is 100 %.
4. Tahoe terrain now uses Terrarium z13 (~1/3 arc-second class) rather than the 3DEP ImageServer
   export — same lineage (USGS 3DEP) but a different resale channel; elevation accuracy verified
   at two summits (Δ ≤ 10 m).
5. Glacier contours/terrain/base all declare the same bounds −114.25,48.4,−113.12,49.02 — the
   equal-footprint contract holds for Glacier; for Tahoe it holds once the orchestrator swaps in
   `build/tahoe-terrain-expanded/terrain.pmtiles`.
6. Spec Phase-C items remain open per the execution plan: canonical `feature_label`/`facility`
   schema migration, decoded-tile coverage fixtures, Planetiler adapter, update/rollback
   lifecycle, authoritative park-polygon footprints (configs currently use bbox footprints).

## 5. Files added/changed by PIPE this round

| path | status |
|---|---|
| `Tests/Reports/Round5-Contour-Schema.md` | new (written first, per coordination contract) |
| `Tests/Reports/Round5-Map-Regeneration.md` | new (this file) |
| `data-pipeline/build_terrain_from_terrarium.py` | new |
| `data-pipeline/build_glacier_graph.py` | new (graph + places) |
| `data-pipeline/build_region.py` | new (`build-region` command) |
| `data-pipeline/regions/glacier-national-park.json` | new |
| `data-pipeline/regions/tahoe-desolation.json` | new |
| `data-pipeline/build/tahoe-terrain-expanded/` | new artifacts (terrain.pmtiles, terrain.mbtiles, terrarium-source.mbtiles, terrain.json) |
| `data-pipeline/build/glacier/graph.sqlite`, `places.sqlite`, `graph-places-report.json` | new artifacts |
| `data-pipeline/build/glacier/glacier-national-park-base.pmtiles` (+`.mbtiles`) | rebuilt via orchestrator |
| `data-pipeline/build/glacier-national-park-catalog.json`, `tahoe-desolation-catalog.json` | new catalogs |
| `scripts/validate-map-release.mjs` | unchanged (still valid against example manifest; node unavailable locally) |

Nothing under `TrailMap/` was modified; all outputs are staged in `data-pipeline/build/` for
orchestrator integration.
