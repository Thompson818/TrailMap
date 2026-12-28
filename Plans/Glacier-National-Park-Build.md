# Glacier National Park Map — Build Documentation

**Region:** Glacier National Park, Montana  
**Region ID:** `glacier-national-park`  
**Date built:** 2026-12-27  
**Map format:** PMTiles (vector tiles), zoom z8–z15  
**On-disk size:** ~11.14 MB (base.pmtiles: 11,681,067 bytes; manifest: 818 bytes)

---

## 1. What was built

A complete offline vector basemap for all of Glacier National Park, consumable by the TrailMap iOS app and web planner without any backend server.

### Output files

| Path | Purpose |
|------|---------|
| `TrailMap/GlacierNationalPark/glacier-national-park-base.pmtiles` | Bundled vector basemap (shipped in app bundle) |
| `TrailMap/GlacierNationalPark/manifest.json` | Pack manifest: region ID, revision, bounds, SHA-256, byte size |
| `data-pipeline/build_glacier_pmtiles.py` | Reusable region builder (parameterized — works for any park/state) |
| `data-pipeline/build/glacier/glacier-national-park-base.pmtiles` | Built archive (source of truth for distribution) |
| `data-pipeline/build/glacier/glacier-national-park-catalog.json` | Catalog entry for hosted distribution |
| `data-pipeline/build/glacier/work/*.geojsonl` | Per-layer source features retained for auditing |
| `TrailMap/RegionMap.swift` | Region registry so any registered region loads via `TileMapSurface` |
| `Plans/TrailMap-Map-Scaling-Proposal.md` | Full scaling architecture proposal |

### Coverage

- **Bounds:** `-114.25, 48.40 → -113.12, 49.02` (west, south, east, north)
- **Center:** `-113.439, 48.753` (near Logan Pass)
- **Zoom range:** z8–z15 (native); overzooms smoothly to z17+ on device
- **Tile count:** ~10,700 addressed tiles across z8–z15
- **Layers in tiles:** `transportation` (roads + trails), `water` (waterways + named water areas), `place` (peaks, trailheads, campsites, viewpoints, springs)

### Attribution

- Map data © OpenStreetMap contributors (ODbL-1.0)
- Sourced via Overpass API bounding-box extract (no whole-state PBF parse)

---

## 2. How it was built (reproducible pipeline)

The build uses **Overpass API → per-layer GeoJSONL → tippecanoe → `pmtiles convert`**. This avoids parsing the entire California OSM PBF (the old Tahoe pipeline took 20–30+ minutes just to clip Tahoe). The Glacier build completes in a few minutes.

### Prerequisites

```bash
pip3 install tippecanoe pmtiles   # provides tippecanoe and the PMTiles CLI
export PATH="$PATH:~/Library/Python/3.9/bin"
```

### Run the build

```bash
cd /Users/jlampertius/Desktop/Offline\ Map\ App

python3 data-pipeline/build_glacier_pmtiles.py \
  --region-id glacier-national-park \
  --name "Glacier National Park" \
  --bounds=-114.25,48.40,-113.12,49.02 \
  --output data-pipeline/build/glacier
```

Then copy the archive into the app bundle:

```bash
mkdir -p TrailMap/GlacierNationalPark
cp data-pipeline/build/glacier/glacier-national-park-base.pmtiles TrailMap/GlacierNationalPark/
```

### Reusability

`build_glacier_pmtiles.py` is parameterized by `--region-id`, `--name`, and `--bounds`, so it can build **any** park, forest, or state region. It runs `pmtiles convert` and defaults to zoom 6 so whole-region fit views have tiles. For statewide scaling (California, etc.), the recommended path per `TrailMap-US-Scaling-Architecture.md` is:

1. Build a **state base.pmtiles once** in CI via Planetiler (reads `.osm.pbf` directly, ~2–6 min for California) OR slice from a prebuilt global PMTiles (Protomaps) via `pmtiles extract` in seconds.
2. Slice each park from the state archive with `pmtiles extract --bbox=...` (seconds).
3. Publish per-region components to a GitHub Release tag (`us-mt-2026-12`, `us-ca-2026-12`, etc.) and register URLs in `catalog.json`.

---

## 3. Trail names

Trail names are included **at near-zero burden**:

- OSM `name` tags on transportation ways are carried as attributes in the `transportation` vector layer.
- The **existing** `transportation-labels` symbol layer (already in `TileMapSurface.swift` for iOS and `web/app.js` for the web) renders them — no style change, no tile change, negligible file-size impact.
- Glacier names present include: *Avalanche Lake Trail*, *Apgar Bike Trail*, *Akokala Creek Trail*, *Apikuni Creek Trail*, *Arnoux Trail*, *Apgar Lookout Trailhead Road*, *Forest Road 10325*, etc.

No separate "names layer" or per-map name database is needed.

---

## 4. App integration

Glacier NP loads through the same `TileMapSurface` (MapLibre Native) path as Tahoe, via the new `RegionMapRegistry`:

- **`TrailMap/RegionMap.swift`** — `RegionMapSource` + `RegionMapRegistry`. Regions register themselves; the registry is the single place a new map name/source is added.
- **`TrailMap/Geo.swift`** — added `GeoReference.init(bounds:)` for vector regions (lightweight synthetic reference for location matching and viewport storage).
- **`TrailMap/Library.swift`** — `url(_:)` returns the pmtiles URL for vector regions; `open(_:)` skips the PDF page check; added `registerBundledGlacier()`; migration skips vector regions.
- **`TrailMap/TrailMapApp.swift` (`ActiveMap`)** — vector-map detection keys off the registry (any region with a `base.pmtiles`), not a hardcoded Tahoe check. The Layers menu (place/water labels, topographic contours) shows for any vector map.
- **`TrailMap.xcodeproj/project.pbxproj`** — registers `RegionMap.swift` and the `GlacierNationalPark` bundle folder.

**Usage:** Once registered (happens automatically at app launch via `Library.init()` → `RegionMapRegistry.registerBuiltIns()` → `registerBundledGlacier()`), Glacier National Park appears in the Library like any other map and can be opened, used for route planning, and used offline with zero network access.

---

## 5. Scaling to California and beyond (per the architecture proposal)

The guiding rule is **"build once, slice many, reuse what exists"** — never rebuild the entire map when adding a layer, changing graphics, or adding map names.

| Change | What must be rebuilt | What is reused | Client impact |
|--------|---------------------|----------------|---------------|
| Restyle colors/labels/widths | Nothing (style JSON only) | All tiles, terrain, graph | New style JSON only |
| Add a map name | Nothing (catalog JSON entry) | All tiles | `catalog.json` (~50 KB) |
| Add a new layer (e.g. refreshed boundaries) | That component artifact only | base/terrain/graph untouched | Download the new layer component only |
| Update OSM for one state | State `base.pmtiles` once (Planetiler/CI) | Other states untouched | Re-download only changed regions |
| Refresh terrain | Changed terrain cells only | base/graph untouched | Re-download only changed terrain cells |
| Add a new park (e.g. Yosemite, Glacier) | Slice park pack from state archive in seconds | Style, fonts, glyphs shared | Download that park's `base.pmtiles` |

**Distribution:** Release tag per state + date (e.g. `us-mt-2026-12`), hierarchical `catalog.json` (< 100 KB) → `states/{state}.json` → per-region component list with `downloadBytes`, `installedBytes`, `sha256`. GitHub Releases hosts binaries (2 GiB/file, 1,000 assets/tag); Cloudflare R2 is a zero-code-change URL swap if traffic grows.

---

## 6. Verification performed

- PMTiles archive validates (version 3, MVT tile type, z8–z15, GZIP compression, ~10,700 tiles, correct bounds).
- All Swift files (`RegionMap.swift`, `TrailMapApp.swift`, `Library.swift`, `Geo.swift`) parse cleanly with `swiftc -parse`.
- Xcode project `project.pbxproj` brace balance and reference counts verified.
- Manifest SHA-256 (`e192c403...`) matches the actual built `base.pmtiles`.
- Trail names confirmed present in the `transportation` layer (e.g. *Avalanche Lake Trail*).

---

## 7. Known gaps / future work

- **On-demand download:** Glacier NP is currently bundled in the app bundle. To make it downloadable via the catalog, publish its pmtiles to a GitHub Release and add its URL/component to `catalog.json` → `states/mt.json` — no app code change required (the `OfflinePacks.swift` installer already supports `.trailmappack` imports with SHA-256 validation and atomic swaps).
- **Terrain:** No `terrain.pmtiles` (hillshade/elevation) is bundled yet. Add via Mapterhorn/3DEP lossless WebP extract when needed.
- **Contours:** Optional `contours.pmtiles` can be built separately per region from the DEM (opt-in download).
- **Routing graph:** Compact binary grid-sharded graph (`graph.sqlite`/`.tmg`) not yet built for Glacier; trail snapping/routing falls back to direct legs until added.
