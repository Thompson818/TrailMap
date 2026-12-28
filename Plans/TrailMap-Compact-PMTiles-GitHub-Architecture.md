# TrailMap Compact Offline Architecture & Free GitHub Distribution Spec (SWE-2 Handoff)

**Status:** Recommended target architecture for implementation.  
**Audience:** SWE-2 (iOS, web, and data pipeline).  
**Related docs:** [iPhone Offline Runbook](TrailMap-iOS-Offline-Architecture.md), [Offline Contracts](TrailMap-iOS-Offline-Contracts.md), [Development Roadmap](TrailMap-Development-Roadmap.md), [Elevation Delivery](TrailMap-Elevation-Delivery.md).

This document defines the optimal architecture to achieve **high-detail offline trail maps, elevation profiles, and trail routing** with **minimal phone storage**, **shared assets across the web planner (`web/`) and iPhone app (`TrailMap/`)**, and **$0 hosting on a free public GitHub account**.

---

## 1. Executive Summary & Key Decisions

| Concern | Decision | Rationale |
| --- | --- | --- |
| **Shared map format** | **PMTiles** (vector `base.pmtiles` + unified `terrain.pmtiles`) | Single-file Hilbert-ordered archive usable natively by both **MapLibre GL JS** (web via HTTP Range requests) and **MapLibre Native iOS ≥ 6.10** (local `pmtiles://file://...` with zero HTTP server). |
| **Renderer** | **MapLibre Native iOS** (`7.1.0` candidate, Metal GPU) + **MapLibre GL JS** (web) | Shared style JSON, smooth GPU zoom/rotation, vector sharpness at all zooms, and real-time hillshading. Keep `MapCanvas.swift` solely for legacy GeoPDF viewing/printing. |
| **Terrain & hillshade** | **One unified `terrain.pmtiles`** (Terrain-RGB / Terrarium, lossless WebP or PNG) *after* spike; **zlib-compressed `elevation.sqlite`** as immediate low-risk step | Eliminates duplicating the DEM across a separate baked `relief.pmtiles` and raw `elevation.sqlite`. Immediate zlib block compression cuts existing Tahoe DEM from **17.39 MB → 4.32 MB**. |
| **Routing graph** | **Compact deduplicated binary or SQLite graph + `0.001°` spatial cell index** | Display tiles clip at tile borders and cannot route reliably. Deduplicating undirected pairs + `int32` micro-degree quantization shrinks Tahoe `graph.json` from **2.48 MB → ~0.4 MB compressed (~1.1 MB raw binary)**. |
| **Place search** | **SQLite `places.sqlite`** (FTS5 prefix / normalized index) | Built into iOS (`SQLite3`), fast offline prefix lookup, tiny (~10–50 KB for Tahoe). |
| **Hosting (free GitHub)** | **GitHub Pages** for `catalog.json` (+ optional web viewer) **+ GitHub Releases** for binary map assets | Pages is capped at 1 GB site / 100 GB mo soft bandwidth and has Fastly Range-request quirks. Releases supports **2 GiB per file**, up to **1,000 assets/release**, no total release cap, and unmetered public downloads. |
| **Modular downloads** | **Split per region by layer** (`base`, `terrain`, `routing`) | OsmAnd-style optional downloads so users only store terrain/routing for regions they hike. Shared styles, sprites, and glyphs live once inside the app bundle. |
| **Why not MapKit?** | Use Apple platform primitives (`CoreLocation`, `Compression`, `CryptoKit`, `SQLite3`, `URLSession`, Metal via MapLibre), **not** `MKMapView` for offline maps | Third-party apps have no API access to Apple Maps offline downloads, `MKMapView` has no offline region API, and `MKTileOverlay` is 2D raster only (cannot load vector tiles or drive `.realistic` 3D terrain). |

### Baseline Measurements (Current Tahoe / Desolation Pack)

Measured directly on `TrailMap/TahoeDevelopment/` (bounds `[-120.32, 38.82, -120.05, 39.04]`, ~570 km²):

| Artifact | Current Raw | gzip-6 | lzma-6 | Notes |
| --- | ---: | ---: | ---: | --- |
| `Tahoe Desolation.pdf` | 2.76 MB | 2.75 MB (99.7%) | 2.75 MB (99.6%) | Already FlateDecode; baked 1600×1680 raster blurs on deep zoom. Replace with vector `base.pmtiles`. |
| `elevation.sqlite` | 17.39 MB | **4.36 MB (25.1%)** | **2.69 MB (15.5%)** | 132 × 256×256 raw `int16-le` blocks (zlib per-block = **4.32 MB**). Actual grid is 2,682×2,928 (15.71 MB unpadded). |
| `graph.json` | 2.48 MB | **0.69 MB (27.9%)** | **0.40 MB (16.1%)** | 46,876 nodes, 94,706 directed edges for only **47,353** unique undirected pairs. Delta `i32`/`u32` binary + zlib-6 = **0.41 MB**. |
| `places.json` | 0.05 MB | **0.01 MB (21.7%)** | **0.01 MB (17.1%)** | Named peaks, saddles, trailheads, places, campsites. |
| **Total** | **22.68 MB** | **7.81 MB** | **5.85 MB** | Before replacing raster PDF with vector tiles. |

---

## 2. Why Re-Architect the Mapping Tool & File System

The current v0.6 build proved the end-to-end Tahoe workflow, but its underlying rendering engine, data formats, and storage layout will **not scale** past a single small pilot area or support free GitHub distribution.

### 2.1. Why Re-Architect the Mapping Tool

| Current Limitation | Concrete Impact | How the New Architecture Fixes It |
| --- | --- | --- |
| **Raster PDF canvas (`MapCanvas.swift`)** | `Tahoe Desolation.pdf` is a baked 1600×1680 relief image + PDF strokes. Deep zooms blur, labels rotate awkwardly or stay fixed, dark mode/dynamic styling is impossible, and the file won't compress (2.76 MB → 2.75 MB gzip). | **MapLibre Native (Metal GPU)** + stripped vector `base.pmtiles` renders razor-sharp trails, contours, boundaries, and upright labels at any zoom, rotation, or theme. |
| **Web & iOS use completely different stacks** | `web/` depends on CDN MapLibre + live Overpass, PAD-US, USGS topo tiles, and ImageServer. iOS reads a separate local PDF + JSON + SQLite stack. Every map or styling change must be built and debugged twice. | **One shared asset set (`base.pmtiles`, `terrain.pmtiles`, `routing`, `places`) and style JSON** power both MapLibre GL JS (web) and MapLibre Native (iOS). |
| **Duplicate elevation storage** | Existing contracts plan both a baked `relief.pmtiles` raster hillshade *and* a separate `elevation.sqlite` DEM grid—storing the same terrain data twice for every region. | **Unified `terrain.pmtiles`** (Stage B) drives both GPU hillshading and elevation profiles/probes from one compressed archive. |
| **O(N) routing snaps & naive cache eviction (`TahoeRouting.swift`)** | `nearest(_:)` scans all ~47,353 physical edges linearly on every snap. `TahoeTerrain` evicts `blocks.keys.first` arbitrarily, and `legCache` wipes completely at 256 entries. | **`0.001°` `edgeCells` spatial index** makes snapping instant regardless of region size, paired with bounded **LRU caches** for terrain blocks and legs. |
| **Cannot lean on Apple MapKit offline** | Third-party apps cannot read Apple Maps offline downloads; `MKMapView` has no offline region API; `MKTileOverlay` is 2D raster only and incompatible with `.realistic` 3D terrain. | **MapLibre Native + Apple system primitives** (`CoreLocation`, `Compression`, `CryptoKit`, `SQLite3`, `URLSession`, Metal GPU) delivers Apple-Maps-like efficiency while owning our offline data. |

### 2.2. Why Re-Architect the File System & Packaging

| Current Limitation | Concrete Impact | How the New Architecture Fixes It |
| --- | --- | --- |
| **Uncompressed monolithic packs** | `build_tahoe_development.py` uses `ZIP_STORED`, raw 128 KB `int16` SQLite blocks, and verbose `graph.json` with ~2× duplicate directed edges. Scaling that across California would consume **hundreds of MB to multiple GB** on-device and bloat downloads. | Stripped vector tiles, zlib-compressed DEM blocks (or lossless `terrain.pmtiles`), and deduplicated quantized binary/SQLite graphs shrink the Tahoe pack **4×–6×** immediately before removing the raster PDF. |
| **All-or-nothing downloads & app bloat** | Bundling a full pack directly inside the app inflates the `.ipa`, and shipping one monolithic ZIP forces users to re-download everything (base map, terrain, graph, PDF) for any update or region. Unused duplicate `TrailMap/Tahoe-Desolation-development.trailmappack` (21.56 MB) also sits in the repo. | **Modular per-component assets** (`base`, `terrain`, `routing`, `places`) let users download only what they need and update single layers. Styles, fonts, and sprites are stored **once** in the app bundle. |
| **Unsafe, memory-heavy installer (`OfflinePacks.swift`)** | `LocalZipArchive` rejects compressed ZIPs (`method == 0`), maps the entire archive into RAM, hashes whole files via `Data(contentsOf:)`, uses a slow bit-by-bit CRC32 loop, and **deletes the old region before moving the new one in** (leaving a crash window). It is also isolated inside a view `@StateObject`. | App-wide **`RegionPackRepository` actor** streams downloads (`URLSession`), SHA-256 (`CryptoKit`), and decompression (`Compression` / streaming ZIP), validates before activation, and **atomically swaps `registry.json`** with reader leases and rollback. |
| **No backup / storage separation** | Without explicit `Application Support` partitioning and `isExcludedFromBackup = true`, multi-hundred-MB map packs bloat users' iCloud backups and risk entangling user routes with replaceable map files. | **Immutable `Packs/` (excluded from backup)**, **user `Routes/v2/` (backed up)**, and **purgeable `Caches/`**. Deleting or updating a map never touches saved `.trailmaproute` documents. |
| **Incompatible with free GitHub hosting** | Committing map binaries to a Git repo or GitHub Pages breaks the **1 GB repo/site cap**, eats the **100 GB/mo Pages bandwidth soft limit**, and hits Fastly Range-request quirks. | **GitHub Pages hosts only `catalog.json` (< 100 KB)** while **immutable GitHub Releases** host binary assets (up to **2 GiB/file**, 1,000 assets/release, unmetered downloads)—with URLs abstracted so Cloudflare R2 is a zero-code-change upgrade later. |
| **Missing system integration** | `TrailMap/Info.plist` exports `.trailmaproute` but not `.trailmappack`, and `OfflinePacks.swift` isn't connected to Library, Viewer, Create, or Navigate. | Register `.trailmappack` alongside `.trailmaproute` and feed both **Files imports** and **GitHub Release downloads** through the exact same validated installer pipeline. |

---

## 3. System Architecture

```mermaid
flowchart LR
    subgraph Build["Mac / CI Data Pipeline (data-pipeline/)"]
        SRC["Pinned Inputs<br/>Geofabrik OSM PBF<br/>USGS 3DEP DEM<br/>PAD-US Boundaries"]
        B["osmium + tippecanoe +<br/>gdal + pmtiles CLI"]
        SRC --> B
    end

    subgraph GH["Free Public GitHub Repo"]
        PAGES["GitHub Pages<br/>catalog.json (&lt; 100 KB)<br/>Optional web planner"]
        REL["GitHub Releases (immutable tag)<br/>{region}-{rev}-base.pmtiles<br/>{region}-{rev}-terrain.pmtiles<br/>{region}-{rev}-routing.pack.gz<br/>{region}-{rev}-places.sqlite.gz"]
    end

    subgraph Clients["Clients (Shared Style + Data Contract)"]
        WEB["Web Planner (web/)<br/>MapLibre GL JS + pmtiles JS<br/>HTTP Range or local asset"]
        IOS["iPhone App (TrailMap/)<br/>MapLibre Native (Metal)<br/>pmtiles://file:// + SQLite3<br/>Compression + CryptoKit"]
    end

    B -->|"gh release upload"| REL
    B -->|"deploy index"| PAGES
    PAGES -->|"fetch catalog"| WEB
    PAGES -->|"fetch catalog"| IOS
    REL -->|"stream / fetch"| WEB
    REL -->|"URLSession background dl<br/>+ SHA-256 + atomic swap"| IOS
```

---

## 4. Data Formats & Storage Optimizations

### 4.1. Vector Basemap (`{region}-base.pmtiles`)

Produced from OSM + PAD-US + DEM contours using `osmium` → `tippecanoe` → `pmtiles optimize`.

**Aggressive trail-map stripping (required):**

| Action | Tags / Layers |
| --- | --- |
| **DROP completely** | `building=*`, `addr:*`, `highway=motorway*` (or simplify only major access roads if needed), `service=parking_aisle`, commercial POIs (shops, restaurants, ATMs, offices, streetlights, traffic signals, benches), indoor features, turn restrictions, transit schedules, lanes/maxspeed/sidewalks, `source`, `operator`, `tiger:*`, `gnis:*`, `note`, `fixme`, `created_by`, non-English `name:*` |
| **KEEP · `trail` / `road`** | `highway=path, footway, track, bridleway, steps, cycleway, unclassified, tertiary, secondary, primary, residential`. Keep tags: `class`, `name`, `ref`, `surface`, `sac_scale`, `trail_visibility`, `access`, `foot`. |
| **KEEP · `water` / `waterway`** | `natural=water, spring`, `waterway=river, stream`. Keep tags: `class`, `name`, `intermittent`. |
| **KEEP · `land` / `boundary`** | Forest/park/glacier/scree/cliff cues (coarse `z8–z12` for landcover polygons). PAD-US categories: National Park, National Forest, State Park, BLM, Wilderness. Keep tags: `name`, `agency`, `designation`, `access`, `source_date`. |
| **KEEP · `place` / `poi`** | Named peaks (`natural=peak`), saddles, trailheads (`highway=trailhead`), campsites, shelters/alpine huts, water sources, toilets, viewpoints, towns. Keep tags: `class`, `name`, `ele`. |
| **KEEP · `contour`** | Derived from pinned 3DEP DEM at **20 m minor / 100 m index** (or **40 ft / 200 ft**; match one consistent unit in metadata and convert labels dynamically). Keep tags: `ele`, `index`. Omit minor contours below `z12`–`z13`. |

**Zoom & Tippecanoe settings:**
- Bounds: exact region footprint (e.g., Tahoe `[-120.32, 38.82, -120.05, 39.04]`).
- Native zoom range: **`-Z 10 -z 15`** (overzoom smoothly to `z17+` in MapLibre). Do **not** build `z16+` vector tiles—each zoom level multiplies tile count by ~4×.
- Flags: `--detect-shared-borders --drop-densest-as-needed --extend-zooms-if-still-dropping --maximum-tile-bytes=500000` plus `--include` allowlists so unwanted tags never enter the tiles.
- Run `pmtiles optimize` as the final step for clean HTTP Range clustering.
- **Keep styles, fonts (glyphs), and sprite sheets inside the app bundle**, not duplicated in every downloaded region pack.
- **Do not duplicate `osm_id`** in display tiles unless needed for debugging; keep IDs inside the routing graph only.

*Note on existing contract:* In [TrailMap-iOS-Offline-Contracts.md](TrailMap-iOS-Offline-Contracts.md), `baseTiles` (`topo.pmtiles`) and `boundaryTiles` (`land.pmtiles`) are separate files. Combining PAD-US as a `boundary` source layer inside `base.pmtiles` reduces file count and download complexity while keeping the four boundary filters independently toggleable in the MapLibre style. Keep them split only if you want boundaries refreshed independently without rebuilding trails/contours.

### 4.2. Terrain & Elevation

**Recommended staged path (lowest risk → smallest storage):**

1. **Stage A (Immediate, minimal Swift changes — 4× reduction):**
   - Keep `elevation.sqlite` schema (`grid` + `blocks`), but add a `compression` column (`'zlib'` or `'none'`, defaulting to `'none'` for backward compatibility) and compress each 256×256 `int16-le` block with `zlib` level 6.
   - Measure: Tahoe shrinks from **17.39 MB → ~4.32 MB on disk** with sub-millisecond per-block decompression using Apple's built-in `Compression` framework (no third-party dependencies).
   - Optional further reduction: apply a 1D horizontal or 2D planar delta predictor before `zlib` inside each 256×256 block (benchmark actual bytes against raw `zlib` before committing to the extra code).
   - Fix `TahoeTerrain` cache eviction in [TahoeRouting.swift](../TrailMap/TahoeRouting.swift) from arbitrary `blocks.keys.first` to **true LRU** (e.g., 32–64 decompressed blocks ≈ 4–8 MB RAM peak).
   - Store the downloadable release artifact gzip/lzma-compressed; decompress into the immutable region directory during install.

2. **Stage B (Target unified format — eliminates duplicate `relief.pmtiles`):**
   - Build a single **`{region}-terrain.pmtiles`** encoded as **Mapzen Terrarium** (`height_m = (R * 256 + G + B / 256) - 32768`) or **Mapbox Terrain-RGB**, compressed with **lossless WebP** (or PNG), zoom range `z10–z14` (~10–20 m ground resolution at Sierra latitudes).
   - **Never use lossy compression** for elevation data—compression artifacts break height decoding and invent fake elevation gain/loss.
   - **MapLibre usage:** Attach as `raster-dem` source (`MLNRasterDEMSource` on iOS, `raster-dem` in GL JS) driving `hillshade` layer directly on the GPU. Verify exact encoding support in your pinned MapLibre Native 7.1.0 build during the spike (Terrain-RGB is universally supported; confirm Terrarium flag).
   - **Profile/probe usage:** Decode the same `terrain.pmtiles` pixels for route elevation sampling and map probe (replacing `elevation.sqlite` only after passing `EL-02` parity: within 0.1 m on synthetic plane, matching NoData handling and `[100, 110, 105, 120]` → `+25/−5 m` reference fixture).
   - **Important:** Do not retain both a baked `relief.pmtiles` *and* a separate `elevation.sqlite` in the final release—store DEM heights once.

### 4.3. Compact Routing Graph (`graph.sqlite` or `graph.bin`)

Replace `graph.json` (2.48 MB raw) with a compact, spatially indexed graph:

- **Deduplicate bidirectional edges:** Store each physical trail/road edge **once** with a 1-byte bitmask: `forwardAllowed (0x1)`, `reverseAllowed (0x2)`, `surface/class` flags. (Halves Tahoe's 94,706 directed records to 47,353 physical edges.)
- **Quantize coordinates:** Store `lon`/`lat` as `int32` micro-degrees (`round(deg * 1e6)` ≈ 11 cm resolution) — 8 bytes per node instead of ~24 bytes of JSON text.
- **Add spatial cell index:** `0.001° × 0.001°` WGS84 buckets (`edgeCells(x, y, edgeID)` or compact CSR bucket array in binary) covering every cell traversed by each edge polyline.
  - Replaces the current O(N) scan of all 47k edges in `TahoeRouting.nearest(_:)` with an O(k) local lookup inside the 60 m–120 m snap envelope.
- **Size target (Tahoe):** **~0.4–0.6 MB compressed download**, **~1.1–1.5 MB uncompressed** on disk (down from 2.48 MB JSON).
- **Web reuse:** Because a regional compressed graph is < 1 MB, the web planner can either load it directly into browser memory (static hosting, no backend required) or keep using [serve-tahoe-web.py](../scripts/serve-tahoe-web.py) for parity tests.
- **Graph determinism & access rules:** Preserve pedestrian access checks (`foot=no/private`, `access=no/private` unless `foot=yes/designated/permissive`, `construction`), `oneway:foot`, and deterministic edge-ID tie-breaking as defined in [TrailMap-iOS-Offline-Contracts.md](TrailMap-iOS-Offline-Contracts.md). Retain a `revision` hash matching the OSM extract snapshot used to build `base.pmtiles`.

### 4.4. Place Search Index (`places.sqlite`)

- Replace `places.json` with read-only SQLite `places` table + normalized ASCII/diacritic-folded column (and optional `FTS5` prefix table, built into iOS `SQLite3`).
- Keep `name`, `kind` (peak, saddle, trailhead, campsite, water, place), `lon`, `lat`, optional `aliases`.
- Size target (Tahoe): **~10–30 KB compressed**, **~60–150 KB** on disk.

### 4.5. Coverage Mask (`coverage.json`)

- Keep the compact XYZ tile run-length mask defined in [TrailMap-iOS-Offline-Contracts.md](TrailMap-iOS-Offline-Contracts.md) (a few KB) to detect partial route coverage, gaps, and GPS pack switching without opening every PMTiles archive.

---

## 5. Free GitHub Hosting & Catalog Design

### 5.1. GitHub Free Tier Limits (Design Constraints)

| Surface | Hard / Soft Limits | Role in TrailMap |
| --- | --- | --- |
| **GitHub Pages** (public repo) | **1 GB max site size** (hard), **1 GB recommended repo size**, **100 GB/month bandwidth** (soft), Fastly CDN Range-request quirks | Host **only** `catalog.json` (< 100 KB), JSON schema, docs, and optionally the static web app. **Do NOT commit `.pmtiles` or `.trailmappack` binaries to the Git repo or Pages.** |
| **GitHub Releases** (public repo) | **2 GiB per file**, **1,000 assets per release**, **no total release cap**, **unmetered downloads** (normal open-source/project distribution) | Host **all immutable regional map assets** uploaded via `gh release upload` (not the browser UI, which caps lower). Tag immutably (e.g., `maps-2026-12`). |

**Acceptable-use & scaling note:** Free GitHub Releases works cleanly for personal projects, beta testing, and modest community distribution. Do **not** monetize as a commercial SaaS or abuse it as a general-purpose CDN. Keep download URLs abstracted behind `catalog.json` so moving to **Cloudflare R2** (10 GB/mo free storage, $0 egress, first-class Range requests) later requires **zero iOS or web code changes**—only updating URLs in `catalog.json`.

### 5.2. Release Asset Naming (Modular, OsmAnd-style)

Each region publishes separate immutable assets under a release tag (e.g., `https://github.com/<owner>/<repo>/releases/download/maps-2026-12/...`):

- `{regionID}-{revision}-base.pmtiles` *(required for map viewing)*
- `{regionID}-{revision}-terrain.pmtiles` *(optional: enables hillshade, elevation profiles, point probes)*
- `{regionID}-{revision}-elevation.sqlite.gz` *(Stage A fallback until `terrain.pmtiles` replaces it)*
- `{regionID}-{revision}-routing.sqlite.gz` *(optional: enables on-trail snapping/routing)*
- `{regionID}-{revision}-places.sqlite.gz` *(bundled with base or optional)*
- `{regionID}-{revision}-coverage.json` *(tiny footprint/tile mask)*

### 5.3. `catalog.json` Schema (Served on GitHub Pages)

```json
{
  "catalogVersion": 1,
  "generatedAt": "2026-12-26T22:00:00Z",
  "regions": [
    {
      "id": "tahoe-desolation",
      "name": "Tahoe / Desolation",
      "revision": "2026-12-a1b2c3d4",
      "bounds": [-120.32, 38.82, -120.05, 39.04],
      "minZoom": 10,
      "maxNativeZoom": 15,
      "styleID": "trailmap-topo-v1",
      "sources": [
        { "id": "osm", "date": "2026-12-20", "attribution": "© OpenStreetMap contributors", "license": "ODbL-1.0" },
        { "id": "3dep", "date": "2026-01-01", "attribution": "USGS 3DEP", "license": "Public Domain" },
        { "id": "pad-us", "date": "2026-01-01", "attribution": "USGS GAP PAD-US", "license": "Public Domain" }
      ],
      "components": [
        {
          "role": "baseTiles",
          "filename": "tahoe-desolation-2026-12-a1b2c3d4-base.pmtiles",
          "url": "https://github.com/<owner>/<repo>/releases/download/maps-2026-12/tahoe-desolation-2026-12-a1b2c3d4-base.pmtiles",
          "downloadBytes": 0,
          "installedBytes": 0,
          "encoding": "identity",
          "sha256": "<64-hex>",
          "required": true
        },
        {
          "role": "terrainTiles",
          "filename": "tahoe-desolation-2026-12-a1b2c3d4-terrain.pmtiles",
          "url": "https://github.com/<owner>/<repo>/releases/download/maps-2026-12/tahoe-desolation-2026-12-a1b2c3d4-terrain.pmtiles",
          "downloadBytes": 0,
          "installedBytes": 0,
          "encoding": "identity",
          "sha256": "<64-hex>",
          "required": false
        },
        {
          "role": "routing",
          "filename": "tahoe-desolation-2026-12-a1b2c3d4-routing.sqlite.gz",
          "url": "https://github.com/<owner>/<repo>/releases/download/maps-2026-12/tahoe-desolation-2026-12-a1b2c3d4-routing.sqlite.gz",
          "downloadBytes": 0,
          "installedBytes": 0,
          "encoding": "gzip",
          "sha256": "<64-hex>",
          "required": false
        }
      ]
    }
  ]
}
```

Populate `downloadBytes`, `installedBytes`, and `sha256` from the actual built files via a validator script before publishing. Display `downloadBytes` and `installedBytes` before download (like Apple Maps does).

---

## 6. iOS App Implementation Requirements (`TrailMap/`)

### 6.1. On-Device Storage Layout & Backup Hygiene

```text
Application Support/TrailMap/
├── Packs/                          # isExcludedFromBackup = true
│   ├── registry.json               # atomic active revision pointers + capabilities
│   ├── .staging/<UUID>/            # temp downloads/extraction; swept on launch
│   └── <regionID>/<revision>/      # immutable installed revision files
│       ├── base.pmtiles
│       ├── terrain.pmtiles         # (or elevation.sqlite in Stage A)
│       ├── routing.sqlite
│       ├── places.sqlite
│       └── coverage.json
└── Routes/v2/                      # backed up (small user .trailmaproute files)
Caches/TrailMap/                    # purgeable catalog cache & derived previews
```

- **Never bundle large packs in production builds.** Ship only styles, glyphs, sprites, and optionally a single tiny starter pack (or prompt to download on launch). Remove unused `TrailMap/Tahoe-Desolation-development.trailmappack` from the source tree once verified.
- **Mark `Packs/` with `URLResourceValues.isExcludedFromBackup = true`** so iCloud backups remain small while saved `.trailmaproute` bundles stay backed up.
- Register both `.trailmaproute` (already in [TrailMap/Info.plist](../TrailMap/Info.plist)) and `.trailmappack` (`com.jlampertius.trailmap.region-pack`) for Files import parity.

### 6.2. Installer & Downloader Fixes ([OfflinePacks.swift](../TrailMap/OfflinePacks.swift))

Refactor `OfflinePackStore` into an app-wide `RegionPackRepository` actor driving Library, Map Viewer, Create, Navigate, and Settings:

1. **Streaming I/O & native frameworks (remove whole-file memory loads):**
   - Stream downloads with `URLSession` background configuration (handles app backgrounding, interruptions, resume data).
   - Stream `CryptoKit.SHA256` chunk-by-chunk (64 KB–1 MB buffer) instead of `Data(contentsOf:)`.
   - Use Apple's built-in `Compression` framework (already imported, currently unused!) for `.gz` / `deflate` decompression. For `.trailmappack` ZIP imports from Files, adopt a streaming reader (e.g., `ZIPFoundation`) instead of `LocalZipArchive`'s `method == 0` / pure-Swift CRC32 loop.
2. **Atomic revision swaps (fix crash window):**
   - Stage into `Packs/.staging/<UUID>/`.
   - Validate file sizes, SHA-256 checksums, PMTiles magic/header (`PMTiles\x03`), and SQLite `PRAGMA quick_check` + schema versions.
   - Move staged folder to `Packs/<regionID>/<revision>/`.
   - **Atomically update `registry.json` first** (write temp + replace). Keep the prior active revision directory until active `MLNMapView` / routing readers release their lease, then delete the old revision.
   - If validation or initial map load fails, roll back the registry pointer.
3. **Deduplication & per-component installs:**
   - Allow downloading `baseTiles` alone, then adding `terrainTiles` or `routing` later into the same revision without re-downloading `base.pmtiles`.
   - Show per-region and per-component disk usage plus affected saved routes before deletion.
   - Note: `pmtiles://` sources **do not use `MLNOfflineStorage`**. Delete/manage `.pmtiles` files directly through `RegionPackRepository`.

### 6.3. Map Surface (`TileMapSurface` + MapLibre Native iOS)

- Add MapLibre Native Swift package (exact pinned version, spike candidate `7.1.0` per runbook) to `TrailMap.xcodeproj`.
- Load local archives via `pmtiles://file://<absolute-percent-encoded-path>` (double-check spaces in paths during spike).
- Compile the allowlisted `trailmap-topo-v1` style JSON pointing at app-bundled glyphs/sprites and local `pmtiles://` URLs — **zero remote URLs** in offline mode.
- Retain `MapCanvas.swift` strictly as the GeoPDF adapter (`MapSelection.geoPDF(id)` vs `MapSelection.region(id)`).
- Keep all `MLNMapView` mutations on `@MainActor`; keep routing, elevation decoding, search, hashing, and decompression off the main actor.

### 6.4. Routing & Elevation Fixes ([TahoeRouting.swift](../TrailMap/TahoeRouting.swift))

- Replace the full linear scan in `nearest(_:)` with the `0.001°` `edgeCells` spatial lookup.
- Replace `blocks.keys.first` eviction in `TahoeTerrain` with a proper LRU cache.
- Support `compression='zlib'` block decoding in `elevation.sqlite` (Stage A) via Apple `Compression`, then add a `PMTilesTerrainReader` behind the same `ElevationProviding` protocol for Stage B (`terrain.pmtiles`).
- Keep `legCache` bounded with LRU instead of calling `removeAll()` at 256 entries.

---

## 7. Web Planner Integration (`web/`)

- Load `pmtiles` JS protocol handler alongside MapLibre GL JS: `maplibregl.addProtocol('pmtiles', protocol.tile)`.
- Point the shared style JSON at either:
  - Remote GitHub Release URLs (test Range request headers explicitly—verify `206 Partial Content` and no `Content-Encoding: gzip` breakage on the exact host!), **or**
  - Local files served by `scripts/serve-tahoe-web.py` during offline development (ensure `Range` header support in the Python dev server).
- Load the compact `routing` and `places` artifacts lazily per selected region.
- Reuse the exact same `.trailmaproute` v2 import/export contract and `EL-01–05` elevation sampling rules across web and iOS.

---

## 8. Phased Implementation Plan for SWE-2

Execute sequentially; record measured bytes, timings, and verification logs under `Tests/Reports/`.

| Phase | Scope | Exit Gate |
| --- | --- | --- |
| **1 · Build Stripped Tahoe PMTiles + Benchmark** | Add `data-pipeline/build_region_pack.py` (using `osmium`, `gdal`, `tippecanoe`, `pmtiles`). Generate `base.pmtiles` (stripped OSM + PAD-US + 20 m/100 m contours, `z10–z15`), Stage A zlib-compressed `elevation.sqlite`, deduplicated `graph.sqlite` with `edgeCells`, `places.sqlite`, `coverage.json`. Produce a byte-comparison table vs current 22.68 MB Tahoe bundle. | Reproducible script + pinned input lock + measured bytes report. Total Tahoe pack substantially smaller than 22.68 MB with full visual detail verified. |
| **2 · MapLibre Native + `pmtiles://` Spike (iOS)** | Pin MapLibre Native in `TrailMap.xcodeproj`. Load local Tahoe `base.pmtiles` with bundled style, glyphs, and sprites (spaces in path tested). Verify zero remote network calls, Airplane Mode + Wi-Fi off cold open on Simulator & physical iPhone 15 Pro, crisp trails/contours/labels/boundaries, and pan/zoom FPS. | Offline cold open < 4 s, warm < 2 s; screenshots confirming full Tahoe detail & no network traffic. |
| **3 · Unified `terrain.pmtiles` Spike (Stage B)** | Generate lossless WebP (or PNG) Terrarium/Terrain-RGB `terrain.pmtiles` for Tahoe. Prove `MLNHillshadeStyleLayer` on GPU + Swift RGB pixel decoder. Compare file size, decode speed, and `EL-02` numerical accuracy against zlib-compressed `elevation.sqlite`. Keep whichever wins on size + reliability (avoid shipping both). | Exact byte & latency comparison + `EL-02` parity pass (≤ 0.1 m on synthetic plane). |
| **4 · `RegionPackRepository` + GitHub Catalog Download** | Refactor `OfflinePacks.swift`: streaming SHA-256, native `Compression` / streaming ZIP, atomic `registry.json` swap with reader leases, `isExcludedFromBackup`, `.trailmappack` UTType, `URLSession` background downloader reading `catalog.json`. Remove unused bundled dev pack duplicate. | Interrupted download, corrupt hash, low-space, rollback, update-with-active-map, and route-retention tests all pass. |
| **5 · Spatial Routing & Search Upgrades** | Wire `graph.sqlite` (`edgeCells` index + undirected deduplication) and `places.sqlite` into `TahoeRouting.swift` / `PlaceSearchService` with LRU caches. Update `web/` MapLibre GL JS to read the same `base.pmtiles` and test Range requests against a real GitHub Release asset. | Same-pack leg routing ≤ 500 ms p95; `EL-01–05`, `PACK-E2E-01`, `CROSS-E2E-01` green; verified Range requests from GitHub Releases in browser. |
| **6 · Public Map-Data Repo & CI Publish Workflow** | Create a dedicated public GitHub repo for map releases. Add `scripts/publish-map-release.sh` (or GitHub Action) that validates checksums/sizes, uploads assets via `gh release upload` to an immutable tag, and deploys only `catalog.json` to GitHub Pages. Test end-to-end phone download of a second region (e.g., Yosemite or Mount Diablo). | Fresh app install downloads Tahoe + a second region from GitHub Releases with progress UI, accurate size preview, and offline airplane-mode open. |

---

## 9. Verification Checklist & Known Risks

**Acceptance checks**
- [ ] Zero bytes of `.pmtiles` / `.sqlite` / `.trailmappack` committed to Git history or GitHub Pages.
- [ ] Every asset URL in `catalog.json` resolves to an immutable GitHub Release tag and matches its declared `sha256`, `downloadBytes`, and `installedBytes`.
- [ ] iOS cold-opens downloaded `base.pmtiles` + `terrain` + `routing` with **Airplane Mode ON and Wi-Fi OFF**, zero network requests, and unprimed cache.
- [ ] MapLibre Native `pmtiles://file://...` verified with spaces in sandbox/bundle path and after app restart / pack update.
- [ ] GitHub Releases `Range: bytes=0-127` returns `206 Partial Content` cleanly for web streaming (no `Content-Encoding: gzip` corruption); fallback plan documented (Cloudflare R2 URL swap in `catalog.json`) if CDN behavior degrades.
- [ ] `Packs/` directory confirmed excluded from iCloud backup; saved `.trailmaproute` files confirmed preserved across pack update/removal.
- [ ] `EL-02` elevation accuracy verified on synthetic plane, block seams, NoData voids, and `[100, 110, 105, 120]` → `+25/−5 m` reference fixture.
- [ ] OSM (`ODbL-1.0`), USGS 3DEP, and PAD-US attributions + snapshot dates displayed cleanly offline.
