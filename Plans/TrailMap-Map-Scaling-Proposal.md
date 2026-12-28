# TrailMap Map Scaling Proposal

**Goal:** Scale from a single small map (Tahoe pilot) to all of Glacier National Park, then California, other US states, and beyond — **without rebuilding the entire map** every time we add a layer, change graphics, or add map names.

**Status:** Proposed target architecture. Builds on the existing `TrailMap-US-Scaling-Architecture.md` and `TrailMap-Compact-PMTiles-GitHub-Architecture.md` plans.

---

## 1. Current Architecture (and why it doesn't scale)

| Component | Today (Tahoe pilot) | Scaling problem |
|-----------|---------------------|-----------------|
| Map format | Raster GeoPDF (`MapCanvas.swift` + PDFKit) + experimental PMTiles (`TileMapSurface.swift` + MapLibre Native) | PDFs are baked rasters: blur on deep zoom, can't restyle, can't add layers, ~2.7 MB each and incompressible |
| Map data source | Python (`osmium`) parses the whole 1.3 GB California PBF **per region**, twice | Re-parsing multi-GB PBFs per park is ~20–30 min for Tahoe and **days** for California; unworkable for 50+ parks |
| Terrain | Python loop renders PNG Terrarium tiles, stored in `elevation.sqlite` | Single-threaded DEM crunching per region; PNG is 26–40% larger than necessary |
| Routing graph | `graph.json` → `graph.sqlite`, linear O(N) edge scan on every snap | Graph doesn't share edges across park borders; updating one park risks touching neighbors |
| Graphics | Hard-coded in Python/tippecanoe and in Swift style JSON | Any color/label/width change means re-tiling |
| Map names | Baked into tiles / PDF | Adding a map name requires a tile rebuild |
| Packaging | Monolithic `.trailmappack` ZIP, whole-file memory load, delete-old-then-install crash window | Any update forces re-download of the entire pack |

**Root cause:** The pilot conflates *data* (tiles), *style* (graphics), *names* (catalog), and *terrain/graph* into one monolithic, per-region Python build. To scale, we must separate these so each can be built once and reused.

---

## 2. Recommended Scaling Architecture: "Build Once, Slice Many, Reuse What Exists"

**Guiding rule:** Never run raw PBF/DEM parsing on a developer machine per park. Separate heavy state-level builds (done once in CI) from lightweight region slicing (seconds, repeatable anytime).

### 2.1. Vector basemap — PMTiles, one archive per region per layer

- **Format:** PMTiles (single Hilbert-ordered archive). Read natively by MapLibre GL JS (web, HTTP Range requests) and MapLibre Native iOS (local `pmtiles://file://`). One file, zero server, works fully offline.
- **Build once per state:** Use **Planetiler** (Java, reads `.osm.pbf` directly, ~2–6 min for California in CI) OR slice from a **prebuilt global PMTiles** (Protomaps) with `pmtiles extract` in seconds — no PBF parsing, no GeoJSON intermediate, no Tippecanoe bottleneck.
- **Slice per park:** `pmtiles extract --bbox=...` cuts a park pack from the state archive in seconds. Updating Glacier NP never touches Tahoe, Yosemite, or California.
- **Layers are independent artifacts:** `base.pmtiles` (roads/trails/water/landcover/boundary/place), `terrain.pmtiles` (raster-dem hillshade + elevation), `routing` (compact binary graph), `places` (search index), `contours` (optional opt-in). Each has its own URL + SHA-256 in the catalog.

### 2.2. Graphics and styling — style JSON, not tiles

**All graphics live in the shared MapLibre style JSON** (colors, line widths, dash patterns, label placement, halos, hillshade exaggeration), **not** in the vector tiles. The tiles carry only geometry + attributes (e.g. `highway`, `name`, `sac_scale`, `ele`).

Consequence: **Changing graphics = replace the style JSON only. No tile rebuild, no re-download of base.pmtiles.** The iOS app and web planner share one style, so a styling change is made once and applies everywhere.

### 2.3. Map names — catalog JSON, not tiles

Region names (`"Glacier National Park"`, `"Tahoe / Desolation"`, …) live in a small `catalog.json` (and per-state `states/{state}.json`), not in the tiles.

Consequence: **Adding a map name = append one JSON entry to the catalog. Zero tile work, zero graphics work, ~50 KB file.**

### 2.4. Terrain — build once, reuse everywhere

- **Primary:** Extract Terrarium-encoded, **lossless WebP** terrain tiles directly from **Mapterhorn** (USGS 3DEP 1 m LiDAR / 10 m fallback, ~79% of CONUS) via `pmtiles extract`. Zero local DEM processing.
- **Fallback:** Process a local 3DEP GeoTIFF to lossless WebP (never PNG, never lossy — lossy corrupts elevation math).
- **One terrain store:** Terrain drives both GPU hillshading and elevation profiles/probes from a single `terrain.pmtiles`. Do not keep a separate `elevation.sqlite` + baked relief.

### 2.5. Routing graph — grid-sharded binary tiles, built once per state

Replace per-park graphs with **BRouter-style `1°×1°` (or `0.5°×0.5°`) compact binary CSR cells**:
- No duplicated border geometry between neighboring parks (Tahoe/Yosemite/Glacier share cell edges).
- Cross-park routes work across any downloaded adjacent cells.
- Each cell is small enough to load into memory on mobile.
- Format: `int32` micro-degree delta-encoded nodes, deduplicated undirected edges with a 1-byte direction/access/surface bitmask, `0.001°` spatial bucket index (instant O(k) snapping, no SQLite overhead).
- Built once per state in CI (compiled tool, not Python). Updating one cell doesn't force re-downloading a whole state.

### 2.6. Trail names — near-zero burden, already supported

Trail names flow through OSM `name` tags → the `transportation` source layer → the **already-present `transportation-labels` symbol layer** in both the iOS (`TileMapSurface.swift`) and web (`web/app.js`) styles. No style change, no tile change, and negligible file-size impact (names are short string attributes already in the tiles). For Glacier NP the built map already carries names like *Avalanche Lake Trail*, *Apgar Bike Trail*, *Akokala Creek Trail*, *Apikuni Creek Trail*.

### 2.7. Distribution & updates — immutable catalog + GitHub Releases (or R2)

- **Release tag per state + date:** e.g. `us-mt-2026-12`, `us-ca-2026-12`. Each tag holds that state's region packs (`{region}-{rev}-base.pmtiles`, `-terrain.pmtiles`, `-routing.sqlite.gz`, `-places.sqlite.gz`, `coverage.json`). Well under GitHub's 2 GiB/file and 1,000-asset limits.
- **Hierarchical catalog (< 100 KB):** `catalog.json` → `states/{state}.json` → per-region component list with `downloadBytes`, `installedBytes`, `sha256`, bounds, zoom range. The app fetches only `catalog.json` on launch and loads a state's JSON lazily.
- **Zero-code-change updates:** Updating one region publishes a new immutable URL; other regions' URLs are untouched. Clients re-download only the changed component (e.g. just `base.pmtiles`), not the whole map.
- **Escape hatch:** If GitHub traffic grows, mirror the same immutable files to Cloudflare R2 (10 GB/mo free, $0 egress, first-class Range requests) and update only the base URLs in `catalog.json` — no iOS/web code change.

---

## 3. What Others Have Done (research basis)

| Pattern | Projects | Relevance to TrailMap |
|---------|----------|-----------------------|
| Extract from prebuilt global PMTiles (zero local processing) | **Protomaps** (~131 GiB daily planet), **Mapterhorn** (~9.8 TiB Terrarium lossless WebP) | `pmtiles extract` slices any region in seconds via HTTP Range — no PBF/DEM parsing. |
| Build once with Planetiler, not Python+Tippecanoe | **Planetiler**, **OpenFreeMap**, **Overture Maps** | Reads `.osm.pbf` directly → `.pmtiles` in one pass; entire planet ~42 min, a state like California ~2–6 min. |
| Don't pre-bake contour vector tiles for a whole country | **OpenFreeMap (outdoor)**, **`maplibre-contour`** | Generate contours on the fly from the same Terrarium terrain pixels (0 extra bytes) or keep them as a separate optional region archive. |
| Tile the routing graph on a regular grid | **BRouter** (`.rd5` cells), **Valhalla** (hierarchical tiles), **Organic Maps** (`.mwm` per state) | Avoids OSRM's trail-network limits and park-border duplicates; updating one cell never touches neighbors. |
| Compress terrain with lossless WebP | **Mapterhorn**, MapTiler benchmarks | 26–40% smaller than PNG, bit-exact elevation decoding. Never lossy for DEM data. |

---

## 4. Efficient Update & Expansion Matrix

| Change | What must be rebuilt | What is reused | Client impact |
|--------|---------------------|----------------|---------------|
| Restyle colors/widths/labels | Nothing (style JSON only) | All tiles, terrain, graph | Download new style JSON only |
| Add a map name | Nothing (catalog JSON entry) | All tiles | Download catalog.json (~50 KB) |
| Add a new layer (e.g. boundaries refreshed separately) | New component artifact only | base/terrain/graph untouched | Download the new layer component only |
| Update OSM for one state | State base.pmtiles once (Planetiler/CI) | Other states untouched | Re-download only that state's changed regions |
| Refresh terrain (new 3DEP) | `terrain.pmtiles` for changed cells only | base/graph untouched | Re-download only changed terrain cells |
| Add contours to a region | Optional `contours.pmtiles` for that region | base/terrain/graph untouched | Opt-in download |
| Add a whole new park (Glacier NP) | Slice park pack from state archive in seconds | Style, fonts, glyphs shared | Download `base.pmtiles` (+ optional terrain) |

---

## 5. What Was Built: Glacier National Park (Montana)

A complete Glacier National Park vector basemap was built to validate the pipeline:

- **Region ID:** `glacier-national-park`
- **Bounds:** `-114.25, 48.40, -113.12, 49.02` (covers the full park, centered near Logan Pass)
- **Source:** OpenStreetMap via Overpass API (bounding-box clip — no whole-state PBF parse), ODbL attribution
- **Layers in tiles:** `transportation` (roads + trails, incl. `name`, `highway`, `sac_scale`, `trail_visibility`, `surface`, `ref`, `ele`), `water` (waterways + named water areas), `place` (peaks, trailheads, campsites, viewpoints)
- **Trail names included:** *Avalanche Lake Trail*, *Apgar Bike Trail*, *Akokala Creek Trail*, *Apikuni Creek Trail*, *Arnoux Trail*, etc. — rendered by the existing `transportation-labels` style layer with **no additional burden**
- **Output:** `glacier-national-park-base.pmtiles` — 11.7 MB, PMTiles v3, MVT tiles, zoom z8–z15, GZIP-compressed, ~10,700 tiles
- **Files:**
  - `data-pipeline/build_glacier_pmtiles.py` — reusable region builder (parameterized by `--region-id`, `--name`, `--bounds`; works for any park/state)
  - `data-pipeline/build/glacier/glacier-national-park-base.pmtiles` — built archive
  - `data-pipeline/build/glacier/glacier-national-park-catalog.json` — catalog entry
  - `TrailMap/GlacierNationalPark/glacier-national-park-base.pmtiles` — bundled app resource
  - `TrailMap/GlacierNationalPark/manifest.json` — pack manifest (SHA-256, bytes, coverage)
  - `TrailMap/RegionMap.swift` — region registry so any registered region loads via `TileMapSurface` without touching the PDF canvas
  - `TrailMap.xcodeproj/project.pbxproj` — registers `RegionMap.swift` and the `GlacierNationalPark` bundle folder

**Build time:** a few minutes (Overpass fetch + tippecanoe + pmtiles-convert) vs. 20–30+ minutes for the old per-park Python PBF pipeline — and California/other states slice from a state build in seconds.

---

## 6. App Changes Made (to load region vector maps generically)

1. **`TrailMap/RegionMap.swift` (new):** `RegionMapSource` + `RegionMapRegistry`. Regions register themselves (built-ins at launch, downloadable packs on install). The registry is the single place a new map name/source is added.
2. **`TrailMap/Geo.swift`:** Added `GeoReference.init(bounds:)` so vector regions get a lightweight synthetic reference for location matching and viewport storage (they're rendered by MapLibre, not the PDF transform).
3. **`TrailMap/Library.swift`:** `url(_:)` returns the pmtiles URL for vector regions; `open(_:)` skips the PDF page check for vector regions; `registerBundledGlacier()` adds Glacier NP to the library; migration skips vector regions.
4. **`TrailMap/TrailMapApp.swift` (`ActiveMap`):** Vector-map detection now keys off `RegionMapRegistry` (any region with a `base.pmtiles`), not a hardcoded Tahoe check. The Layers menu (labels/contours) shows for any vector map. Glacier NP renders through `TileMapSurface` with trail names visible by default.

**Not yet wired (future work):** On-demand download from the GitHub catalog via `RegionPackRepository` (the `OfflinePacks.swift` installer already supports `.trailmappack` imports with SHA-256 validation and atomic swaps). Glacier NP is currently bundled; to make it downloadable, publish its pmtiles to a GitHub Release and add its URL/component to `catalog.json` — no app code change required.

---

## 7. Immediate Next Steps

1. **Publish Glacier NP** to a GitHub Release tag (e.g. `us-mt-2026-12`) and add its entry to `catalog.json` → `states/mt.json`.
2. **Build a California state archive once** in CI (Planetiler or `pmtiles extract` from Protomaps), then slice Yosemite, Tahoe, Mount Diablo, etc. in seconds — proving the "build once, slice many" rule.
3. **Switch terrain to Mapterhorn/lossless WebP** to remove per-region DEM processing.
4. **Replace the Python graph builder** with a compiled grid-sharded binary graph (BRouter/Valhalla-style cells) so cross-park routing works and no park overlaps another.
5. **Add `RegionPackRepository` download flow** so users can download Glacier NP (and other regions) on demand instead of bundling them.
