# TrailMap Fast Scaling Architecture Proposal (Tahoe → California → United States)

**Status:** Proposal & engineering plan.  
**Context:** Written in response to [TrailMap-PMTiles-Implementation-Log.md](TrailMap-PMTiles-Implementation-Log.md), where SWE-2's Stage A Tahoe work succeeded, but pure-Python `base.pmtiles` generation is taking 20+ minutes for a single 23 × 24 km region.  
**Companion docs:** [Compact PMTiles & GitHub Architecture](TrailMap-Compact-PMTiles-GitHub-Architecture.md), [Stage-A Compact Report](../Tests/Reports/Compact-Pack-Stage-A.md).

---

## 1. Root Cause: Why the Current Tahoe Build Is So Slow

Inspecting [build_tahoe_pmtiles.py](../data-pipeline/build_tahoe_pmtiles.py), [build_tahoe_terrain_pmtiles.py](../data-pipeline/build_tahoe_terrain_pmtiles.py), and the running build processes reveals five bottlenecks that make the current pipeline **unscalable** past Tahoe:

1. **Parsing the entire 1.3 GB `california.osm.pbf` twice in pure Python:** `osmium.FileProcessor` scans every node and way in California just to clip a tiny ~570 km² box. On top of that, macOS uses `spawn` multiprocessing, so the full `coordinates` Python dict is serialized and copied into all 7 worker subprocesses during `way_worker`.
2. **Re-parsing per region instead of building once per state:** If Yosemite, East Bay, Shasta, and 50+ US regions each ran `build_tahoe_pmtiles.py`, you would re-parse raw multi-GB PBFs hundreds of times.
3. **Slow text serialization double-work:** Writing GeoJSON lines in Python only for `tippecanoe` (C++) to immediately re-parse text wastes both CPU and disk I/O.
4. **Unnecessary PNG terrain bloat & Python tiling loop:** [build_tahoe_terrain_pmtiles.py](../data-pipeline/build_tahoe_terrain_pmtiles.py) wrote **8.3 MB of Terrarium PNG** (`z8–z13`) in a single-threaded Python loop from a local 3DEP export. Switching to **lossless WebP** cuts terrain size ~26%–40% with zero elevation error—and **Mapterhorn** already pre-builds these exact tiles for the entire US.
5. **SQLite `graph.sqlite` disk overhead:** Per [Compact-Pack-Stage-A.md](../Tests/Reports/Compact-Pack-Stage-A.md), `graph.sqlite` is **3.11 MB** raw (larger than the original **2.48 MB** `graph.json`!) due to SQLite row/index overhead for `59,912` `edgeCells` rows. (It downloads smaller compressed, but we can shrink both download *and* on-disk size dramatically with a compact binary grid/CSR format or compressed tiles.)

---

## 2. How Others Scale Mapping to States, Countries & the Planet

Industry and open-source mapping projects avoid slow local per-region builds by following five core patterns:

| Pattern | Real-World Projects | Why It Scales |
| --- | --- | --- |
| **1. Extract from prebuilt global PMTiles (Zero local processing)** | **Protomaps** (~131 GiB daily global `.pmtiles`), **Mapterhorn** (~9.8 TiB global Terrarium **lossless WebP** PMTiles using **USGS 3DEP 1 m LiDAR** for ~79% of CONUS + 10 m fallback) | `pmtiles extract --bbox=...` uses HTTP Range requests to slice any region in **seconds**—no PBF parsing, no DEM reprojecting, no tippecanoe. |
| **2. Build once with Planetiler, not Python + Tippecanoe** | **Planetiler** (Java, memory-mapped, multi-threaded), **OpenFreeMap**, **Overture Maps** | Reads `.osm.pbf` **directly** and writes `.pmtiles` in one pass. Builds the **entire planet in ~42 min** (64 cores) and a state like **California in ~2–6 min** locally (or ~20–45 min on a free 2-core GitHub Actions runner)—often **10×+ faster** than PBF → GeoJSON → Tippecanoe. |
| **3. Never pre-bake contour vector tiles for a whole country** | **OpenFreeMap (outdoor initiative)**, **`maplibre-contour`** | Vector contours explode tile counts and file sizes. Generating contours **on the fly** from the exact same Terrarium terrain pixels (`maplibre-contour` Web Worker) adds **0 bytes** of extra map storage and lets users toggle ft/m instantly. |
| **4. Tile the routing graph on a regular grid (No park overlaps)** | **BRouter** (`.rd5` 5°×5° cells, ~5–10 GB total for US), **Valhalla** (hierarchical spatial tiles, US build in ~30–60 min), **Organic Maps** (`.mwm` per state/region) | Avoids OSRM (which struggles with dense disconnected trail networks) and avoids rebuilding overlapping park graphs. Routes crossing two regions work seamlessly, and updating one cell doesn't force re-downloading a whole state. |
| **5. Compress terrain with Lossless WebP (not PNG)** | **Mapterhorn** (512×512 Terrarium WebP), MapTiler benchmarks | **26%–40% smaller** than PNG on continuous elevation gradients while preserving **100% bit-exact** RGB heights. Never use lossy WebP (corrupts elevation math). |

---

## 3. Recommended Scaling Architecture: "Build Once, Slice Many, Reuse What Exists"

### Guiding Rule
**Never run raw PBF/DEM parsing on a developer Mac per park.** Separate heavy global/state builds (done **once** via prebuilt archives or free GitHub Actions CI) from lightweight region slicing (**seconds**, repeatable anytime).

```mermaid
flowchart TB
    subgraph External["Zero-Compute Upstream Sources"]
        PM["Protomaps Global PMTiles<br/>(fast prototype / fallback)"]
        MH["Mapterhorn Terrain PMTiles<br/>(USGS 3DEP 1m/10m Terrarium WebP)"]
        GF["Geofabrik US State Extracts<br/>us/{state}-latest.osm.pbf"]
        PD["USGS PAD-US Bulk GeoParquet/GDB<br/>(one download per release)"]
    end

    subgraph CI["Free GitHub Actions Matrix (ubuntu-latest, per state)"]
        PL["Planetiler Custom Trail Profile<br/>(reads .osm.pbf directly → state-base.pmtiles)<br/>Strips buildings, addresses, urban clutter"]
        RT["Compiled Trail Graph Builder (C++/Rust/Java)<br/>→ 1°×1° compact binary/CSR routing tiles<br/>+ state places.sqlite"]
        SL["pmtiles extract --bbox=...<br/>(slices region packs in seconds)"]
    end

    subgraph GH["Free Public GitHub Hosting"]
        REL["GitHub Releases (1 tag per state/release)<br/>e.g. us-ca-2026-12, us-co-2026-12<br/>(≤ 2 GiB/file, 1,000 assets/tag)"]
        PAGES["GitHub Pages (hierarchical JSON index)<br/>catalog.json (&lt; 50 KB) → states/ca.json, states/co.json"]
    end

    subgraph Apps["Clients (Same Files, Zero Backend)"]
        WEB["Web Planner (MapLibre GL JS)<br/>pmtiles:// + maplibre-contour"]
        IOS["iPhone App (MapLibre Native)<br/>pmtiles://file:// + GPU hillshade"]
    end

    GF --> PL
    PD --> PL
    GF --> RT
    PL --> SL
    MH -->|"pmtiles extract (seconds!)"| SL
    PM -.->|"optional instant fallback"| SL
    SL --> REL
    RT --> REL
    REL --> PAGES
    PAGES --> WEB
    PAGES --> IOS
    REL --> WEB
    REL --> IOS
```

---

## 4. Layer-by-Layer Scaling Decisions

### 4.1. Vector Basemap (`base.pmtiles`)

**Two-speed strategy:**
1. **Immediate (Fastest path to California today):** Use `pmtiles extract` against **Protomaps daily planet PMTiles** (`https://build.protomaps.com/YYYYMMDD.pmtiles`) to slice California or any US region in **seconds–minutes** with zero CPU parsing.
   - *Tradeoff:* Protomaps uses its own layer names (v4 schema) and trims some trail metadata like `sac_scale` / `trail_visibility`—so it is ideal to ship fast while building the custom trail profile in parallel.
2. **Long-term custom trail map (California → US):** Build a **custom Planetiler Java profile** (`trailmap-outdoor`):
   - Reads Geofabrik `us/{state}-latest.osm.pbf` **directly** (no Python, no GeoJSON intermediate, no Tippecanoe bottleneck).
   - Strips **buildings, addresses, parking aisles, shops, transit, lanes, multilingual names**.
   - Keeps **trails + `sac_scale`/`trail_visibility`/`surface`/`ref`, access roads, water/springs, peaks + `ele`, saddles, trailheads, campsites, huts, toilets, viewpoints, and PAD-US boundaries**.
   - Zoom range: **`z0–z14`** (or `z15` only for trail-dense states; overzoom to `z17+` on device).
   - Runs as a **GitHub Actions matrix job** across US states (free on public repos, 6-hour limit per job, `-Xmx6g` fits inside free 7 GB runners).
   - *Optional:* Keep **Tippecanoe** *only* for non-OSM GIS overlays like PAD-US boundaries if updated separately from OSM.

### 4.2. Terrain & Elevation (`terrain.pmtiles`)

**Stop processing raw USGS 3DEP GeoTIFFs per region.**
- **Primary source:** Extract directly from **Mapterhorn** (`https://download.mapterhorn.com/planet.pmtiles` for `z0–z12`, plus Mapterhorn's US `z13+` regional archives covering USGS 3DEP **1 m LiDAR / 10 m fallback**).
  - Format: **512×512 Terrarium-encoded lossless WebP** — already compatible with MapLibre `raster-dem`, hillshading, and exact elevation decoding.
  - Datum: **NAVD88 meters** (same as current USGS 3DEP!).
- **Fallback (if you must process a local GeoTIFF):** Update [build_tahoe_terrain_pmtiles.py](../data-pipeline/build_tahoe_terrain_pmtiles.py) to encode **lossless WebP** instead of PNG (~26%–40% smaller immediately) and parallelize across CPU cores.
- **Unify terrain storage:** Once `EL-02` parity passes against `elevation.sqlite`, **drop `elevation.sqlite` and `relief.pmtiles` entirely** so every region stores elevation **once**.
- **Contours (updated after the Tahoe native/web pilot):**
  - Generate clipped, zoom-generalized vector contour PMTiles per region from the versioned 3DEP DEM. This is a separate optional component so base maps, route graphs, profile DEMs and contour display can be downloaded or refreshed independently.
  - The Tahoe fixture has 20 m contours and 100 m index lines; its optional archive is 3.1 MB at the current extent. This measurement is acceptable for a pilot and must be measured again per region and interval before state-wide rollout.
  - Use the same PMTiles archive and shared style in web and iOS for deterministic offline parity. Keep font glyphs as one app-level, licensed bundle (about 280 KB), not in each map pack.
  - Do not generate one national contour archive blindly. Benchmark web `maplibre-contour` from local terrain for display-only/online use and revisit a shared dynamic path if MapLibre Native gains supported contour sources. Continue offering the region archive as an opt-in offline layer until device profiling and native support demonstrate an equally reliable alternative.

### 4.3. Routing Graph (Grid-Sharded, Built Once per State)

Replace per-park Python graph builds and bulky `graph.sqlite` with a **regular spatial grid** (BRouter-style):
- **Grid size:** **`1° × 1°` (or `0.5° × 0.5°`) cells** (~111 km × 90 km at 38°N).
  - No duplicated border geometry between neighboring parks (e.g., Tahoe and Yosemite share cell edges seamlessly).
  - Cross-region routes work across any downloaded adjacent cells.
  - Each cell is small enough to load into memory or cache cleanly on mobile and in the browser.
- **Format:** Compact **binary CSR** (Compressed Sparse Row) with:
  - `int32` micro-degree delta-encoded nodes (~11 cm precision)
  - Deduplicated undirected edges + 1-byte direction/access/surface bitmask
  - Precomputed `0.001°` spatial bucket offsets (instant O(k) snapping, no SQLite row overhead)
  - Distributed **gzip/zstd compressed** (measured Tahoe equivalent: **~0.41 MB** vs **3.11 MB** `graph.sqlite` raw!)
- **Builder toolchain:** Move extraction out of pure Python into a **compiled tool** (C++ `libosmium`, Rust `osmpbf`, or **BRouter/Valhalla** pipeline) running in GitHub Actions once per state.
  - *Alternative if you want turn-key hiking difficulty costing later:* **BRouter** (handles `sac_scale`, `trail_visibility`, `surface` via editable profiles; whole US ≈ 5–10 GB before trail-only stripping) or **Valhalla** (native tile hierarchy + built-in elevation costing).

### 4.4. Place Search Index (`places.sqlite`)

- Build once per state during the same Planetiler/C++ graph pass (`name`, `normalized_name`, `kind`, `ele`, `lon`, `lat`, `aliases`).
- Keep either **one per state** (tiny—typically a few hundred KB to a few MB compressed) or sliced by `1°×1°` bbox alongside routing cells.

---

## 5. Free GitHub Hosting at California & US Scale

### Release Tagging & Catalog Strategy (Staying Within Free Limits)

A single GitHub Release caps at **1,000 assets** and **2 GiB per file**—so do **not** put all US regions in one release tag.

- **Release tag per state + snapshot date:** e.g., `us-ca-2026-12`, `us-or-2026-12`, `us-co-2026-12`.
  - Every state easily stays well under 1,000 assets and well under 2 GiB per file.
  - Updating one state never invalidates or duplicates other states' immutable URLs.
- **Hierarchical catalog on GitHub Pages (< 100 KB total):**
  - `catalog.json` (root index): lists countries/states with bounds, version tag, total sizes, and URL to `states/{state}.json`.
  - `states/ca.json`: lists California's downloadable regions/cells (`base.pmtiles`, `terrain.pmtiles`, `routing/{lat}_{lon}.tmg.gz`, `places.sqlite.gz`), exact `downloadBytes`, `installedBytes`, and `sha256`.
  - The app fetches only `catalog.json` on launch and loads `states/{state}.json` lazily when the user browses a state.
- **Never commit `.pmtiles`, `.sqlite`, `.tmg`, or `.osm.pbf` into Git history or GitHub Pages.**
- **Upgrade trigger (Zero code change):** GitHub Releases works great for free personal/open-source distribution. If community traffic grows heavy or you commercialize, mirror the exact same immutable state files to **Cloudflare R2** (10 GB/mo free storage, **$0 egress**, tuned Range requests) and update only the base URLs in `states/*.json`.

---

## 6. Estimated Build Time & Storage Comparison

| Scale | Current Pipeline (Pure Python + PNG + `graph.sqlite`) | Proposed Scaled Pipeline (Planetiler / Extract + Mapterhorn WebP + Binary Grid) |
| --- | --- | --- |
| **Tahoe (~570 km²)** | **20–30+ min** (`base.pmtiles` still running at 22 min); `terrain.pmtiles` PNG **8.3 MB**; `graph.sqlite` **3.1 MB** raw; total **~20+ MB** | **< 10 sec** via `pmtiles extract` (or ~1 min from state build); terrain WebP **~5–6 MB** *(est. 26%–40% below PNG)*; binary graph **~0.41 MB** *(measured)* |
| **California (~424k km²)** | **Days** of local Python CPU; multi-GB intermediate GeoJSON; unworkable | **~2–6 min local / ~20–45 min free GH Actions** (Planetiler, once per state); slicing any sub-region takes **seconds**; zero local DEM crunching via Mapterhorn |
| **Entire US (50 states)** | Completely unfeasible on a single Mac | **Parallel 50-job GH Actions matrix** (completes in ~1–2 hrs wall-clock, **$0** on public repo); phones still download **only the regions/cells they hike** |

*Note: Exact California and US byte totals should be measured during Phase 1 before promising final sizes. Terrain WebP savings reflect published 26%–40% lossless WebP vs PNG benchmarks on DEM tiles.*

---

## 7. Immediate Action Plan (Stop-the-Bleeding → US Scale)

| Step | Action | Why First |
| --- | --- | --- |
| **1 · Stop scaling the Python PBF loop** | Let or stop SWE-2's current Tahoe run once `base.pmtiles` is verified for the MapLibre spike—**do not** reuse `build_tahoe_pmtiles.py` for Yosemite, California, or the US. | Saves hours immediately; keeps SWE-2 moving forward on iOS/web rendering instead of waiting on Python. |
| **2 · Switch terrain to Mapterhorn (or lossless WebP)** | Test `pmtiles extract --bbox=-120.32,38.82,-120.05,39.04` from Mapterhorn (and check US `z13+` coverage/accuracy against Tahoe `3dep.tif`). If sticking to 3DEP locally, switch PNG → **lossless WebP**. | Eliminates slow DEM rendering and cuts terrain size by ~26%–40%. |
| **3 · Prototype Planetiler on California once** | Add `.github/workflows/build-state-map.yml` running **Planetiler** (`-Xmx6g`) on Geofabrik `california`. Compare build time, file size, and trail detail against Protomaps `pmtiles extract`. | Proves whole-state build in minutes on free GitHub infrastructure before writing custom profiles. |
| **4 · Add custom `trailmap-outdoor` Planetiler profile** | Strip urban clutter (buildings, addresses, shops) while keeping trail attributes (`sac_scale`, `trail_visibility`, `surface`, `ref`, peaks, springs, huts, campsites, PAD-US). | Delivers higher trail fidelity than generic basemaps in a fraction of the bytes. |
| **5 · Replace Python graph builder with compiled grid builder** | Build `1° × 1°` (or `0.5° × 0.5°`) compact binary routing cells (`int32` deltas + undirected edge flags + spatial bucket index) once per state in CI. | Fixes the 3.11 MB `graph.sqlite` bloat, eliminates park border duplicates, and enables cross-region routing. |
| **6 · Adopt `maplibre-contour` on web + hierarchical `catalog.json`** | Remove pre-baked contour tiles from the web archive; wire `catalog.json` → `states/{state}.json` pointing to `us-{state}-{yyyymm}` GitHub Release tags. | Zero extra storage for contours; catalog stays tiny even at 500+ US regions. |

---

## 8. Key Risks & Mitigations

- **Protomaps schema mismatch:** Extracting from Protomaps global PMTiles is instant, but uses Protomaps v4 layer names (different from `transportation` / `water` / `landcover` / `boundary` / `place` in `TileMapSurface.swift`). Either add a lightweight style adapter for prototyping or standardize on our **custom Planetiler profile** matching TrailMap's schema.
- **Mapterhorn zoom & attribution:** Mapterhorn `planet.pmtiles` covers `z0–z12` globally (~19 m); verify the exact US `z13+` 1 m/10 m archive URLs and include USGS 3DEP / Copernicus / Mapterhorn attribution in offline metadata.
- **GitHub Actions disk/RAM limits for huge states (CA, TX):** Use `-Xmx6g` and Planetiler's `--nodemap-type=array` / disk-backed sparse storage (`--storage=mmap`) plus `--maxzoom=14` so California never OOMs on free 7 GB runners.
- **Ephemeral `/tmp/trailmap-tools`:** Move reproducible tool versions into GitHub Actions (Docker/pinned releases) instead of relying on `/tmp` binaries on a developer Mac.
