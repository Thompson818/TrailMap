# Round 5 — Coverage Parity: Root-Cause Analysis, Fixes, Validation Gate

Date: 2026-12-27. Author: pipeline agent.
Footprints — Tahoe: `-120.455,38.710,-119.915,39.150` · Glacier: `-114.25,48.40,-113.12,49.02`.

## TL;DR

Two independent root causes, both confirmed with numbers:

1. **Terrain padding**: `tile_range()` in both terrain builders padded the output
   tile window by ±1 tile in every direction, so `terrain.pmtiles` covered a ring of
   tiles **wholly outside** the advertised footprint. Fixed in both builders; Tahoe
   terrain rebuilt and now exactly matches footprint tile coverage.
2. **Tahoe vector base built from the wrong (legacy, small) extraction** — the bigger
   one. The shipped `TrailMap/TahoeDevelopment/base.pmtiles` (3,261,830 bytes) was tiled
   from `data-pipeline/build/tahoe-pmtiles/work/*.geojson`, whose transportation/landcover
   data only spans **lon[−120.334,−120.036] lat[38.808,39.052]** — a box deep inside the
   advertised footprint (footprint lon −120.455..−119.915, lat 38.71..39.15). Trail/road
   vector data genuinely dies out up to ~13 km before the footprint edges while water lines
   (long ways crossing the clip) keep tiles technically non-empty. The corrected
   extraction and rebuilt base already exist in `data-pipeline/build/tahoe-pmtiles-expanded/`
   (transportation lon[−120.469,−119.901], 9,478 vs 1,992 features) — but the bundle was
   never updated. **This is the dominant user-visible cause of "terrain shading extends
   beyond where trail data ends."**

## 1. Root-cause analysis

### 1a. Terrain padding — confirmed

`tile_range()` in `build_tahoe_terrain_pmtiles.py` and `build_terrain_from_terrarium.py`
(both had the same code):

```python
x0 = max(0, x_of(west) - 1); x1 = min(n - 1, x_of(east) + 1)
y0 = max(0, y_of(north) - 1); y1 = min(n - 1, y_of(south) + 1)
```

Measured on the pre-fix `build/tahoe-terrain-expanded/terrain.pmtiles` (and the identical
bundle copy): every wholly-outside candidate tile in a ±1 ring was present at **every**
zoom — z8: 10/10, z9: 12/12, z10: 14/14, z11: 20/20, z12: 32/32, z13: 60/60. z13 column
coverage was x1353..1368 (16 columns) vs correct x1354..1367 (14). Because hillshade is
rendered wherever a terrain tile exists, the shading visibly extended past the vector data.

**Glacier terrain**: `build/glacier/glacier-terrain.pmtiles` (shipped copy identical,
sha256 798cb680…) shows **exact** coverage: z12 columns x748..760 = exactly the
footprint-intersecting range, zero outside tiles at z8..z12, zero holes inside. So glacier
terrain was not produced with the padding behaviour in effect (or was post-trimmed);
whatever the provenance, no rebuild was needed. The builder fix guarantees future rebuilds
keep this property. Padded tiles would NOT have silently failed download — rendering writes
a PNG even when the mosaic sample is all-NaN — so the clean glacier archive is evidence it
was built without padding, not evidence of download failure.

**Contours builders** (`build_region_contours_from_terrarium.py`, `build_tahoe_contours.py`):
no padding anywhere — tile windows are exact, and tippecanoe clips geometries with
`--clip-bounding-box` to the footprint. Verified empirically: Tahoe contours z9..z15 and
Glacier contours z10..z14 contain **zero** tiles wholly outside the footprint. No rebuild needed.

### 1b. Feature-level edge audit

**Glacier extraction ground truth** (`build/glacier/work/*.geojsonl`):

| layer | features | lon range | lat range |
|---|---|---|---|
| transportation | 3,831 | [−114.3771, −113.0261] | [48.3071, 49.1660] |
| water | 8,704 | [−114.3466, −113.0690] | [48.2749, 49.1604] |
| place | 682 | [−114.2494, −113.1406] | [48.4002, 49.0173] |

The glacier extraction **extends beyond the footprint on every side** (Overpass bbox plus
full-way geometries). Tippecanoe clips exactly at tiling time. Edge transects 1 km inside
the footprint (z13, 6 samples/edge): west transportation=38 water=101, east 31/116,
south 136/106, north 5/12 — vector data reaches the boundary. One missing tile on the
north edge (z13/1515/2812 @ lon −113.40, lat 49.01) — analyzed below.

**Tahoe**: the shipped bundle base was tiled from `build/tahoe-pmtiles/work` — the
*legacy pre-expansion extraction*:

| tahoe-pmtiles/work (SHIPPED) | features | lon range | lat range |
|---|---|---|---|
| transportation | 1,992 | **[−120.3340, −120.0360]** | **[38.8080, 39.0520]** |
| water | 1,033 | [−121.1041, −119.7706] | [38.6330, 39.2490] |
| landcover | 1,520 | [−120.3340, −120.0360] | [38.8080, 39.0520] |

vs footprint lon[−120.455,−119.915] lat[38.710,39.150]: transportation/landcover stop
**0.12° (~10 km) short of the west/east edges** and **0.098° (~11 km) short of north/south**.
Ground-truth example: the Rubicon Trail at (−120.4462, 38.9903), 0.76 km inside the west
edge, exists in the expanded extraction but its z13/z14/z15 tiles in the shipped bundle
contain only `boundary`+`water` — no transportation at all.

`build_tahoe_pmtiles.py` extraction config itself is correct: `BUFFER =
(−120.469, 38.698, −119.901, 39.162)` (footprint + ~1.2–1.3 km) and tippecanoe
`--clip-bounding-box` = exact footprint. The expanded extraction in
`build/tahoe-pmtiles-expanded/work` matches BUFFER exactly (lon[−120.469,−119.901]) with
9,478 transportation features; within 1 km inside each edge it contains transportation:
west 89, east 90, south 93, north 190 features. **The pipeline config was fixed at some
point, but the shipped bundle was re-tiled from the stale small work/ directory
(`build/tahoe-pmtiles/base.pmtiles`, Dec 27 16:01) instead of the expanded one
(`build/tahoe-pmtiles-expanded/base.pmtiles`, 5,747,486 bytes vs 3,261,830).**

## 2. Builder fixes

Both terrain builders now clip to tiles *intersecting* the footprint, no padding
(tiles straddling the boundary are kept — they legitimately intersect; only tiles wholly
outside are dropped):

- `data-pipeline/build_tahoe_terrain_pmtiles.py` (tile_range, lines ~36-42)
- `data-pipeline/build_terrain_from_terrarium.py` (tile_range, lines ~52-58)
- `build_region_contours_from_terrarium.py` — audited, already exact; `--clip-bounding-box`
  clips geometry; no change needed.

## 3. Rebuilds

| artifact | action | result |
|---|---|---|
| `build/tahoe-terrain-expanded/terrain.pmtiles` | **rebuilt** with fixed builder (cached Terrarium z13 mosaic reused) | 27,729,047 bytes, sha256 `f8235007a29f763a448a90e95f79fabdf20c1c4b85d1751ce43ec3936919315c`; 273 tiles; z13 coverage exactly x1354..1367/y3126..3139; 0 holes inside footprint; 0 tiles outside |
| glacier terrain | audited — already exact, **not rebuilt** (would have been needless) | sha256 798cb680… |
| glacier contours | audited — clean, not rebuilt | sha256 ba93967a… |
| tahoe contours | audited — clean, not rebuilt | — |
| glacier base re-extract | **not needed**: extraction already covers beyond footprint (see 1b) | — |

Note: `TrailMap/TahoeDevelopment/terrain.pmtiles` in the bundle is now byte-identical to
the rebuilt staging archive (md5 match; copied into the bundle by a process outside this
agent's scope at 22:43, after the 22:38 rebuild). The bundle **base.pmtiles is still the
stale small-extraction artifact** — swapping in `build/tahoe-pmtiles-expanded/base.pmtiles`
is the remaining action item (outside this agent's write scope).

## 4. Validation gate — `scripts/validate_coverage_parity.py`

Self-contained (stdlib + pmtiles lib; includes a minimal protobuf MVT decoder and a
one-pass cached PMTiles directory index — the stock Reader re-parses directories per
lookup and is unusably slow for scanning). Checks: (a) identical declared bounds across
components vs footprint; (b) zero terrain/contour/base tiles wholly outside the footprint;
(c) base edge transects 1 km inside each edge at z13 — tiles exist, decode non-empty, and
carry transportation features (the zero-transportation-along-an-entire-edge test is what
catches the dying-extraction failure mode even when water fragments keep tiles non-empty).
Isolated missing tiles in sparse wilderness are warnings; systematic edge failure (>50% of
samples or zero transportation) exits 1 with a diff-style report. `--max-bad-fraction 0`
gives strict mode.

### Results

| target | result |
|---|---|
| `TrailMap/TahoeDevelopment/` (current bundle) | **FAIL (exit 1)** — correctly detects the stale extraction: all four edges `transportation=0` ("NO transportation features along entire edge"). Tiles decode non-empty only because water ways cross the clip. Terrain/contours/base tile-footprint checks all pass. |
| `TrailMap/GlacierNationalPark/` bundle | **PASS** — all edges ok except north [warn]: 1 of 6 samples missing (see below) |
| Tahoe staging (`tahoe-pmtiles-expanded/base` + rebuilt terrain + bundle contours) | **PASS** — west 6/6 transportation=120, south 6/6 t=56, east [warn] 4/6 t=52 (2 missing tiles), north [warn] 5/6 t=86 (1 missing tile) |
| Glacier staging (`build/glacier/*`) | **PASS** — identical to bundle (same hashes) |

## 5. Remaining gaps — honest assessment

1. **Tahoe bundle base.pmtiles is stale** (the big one). Fix: ship
   `data-pipeline/build/tahoe-pmtiles-expanded/base.pmtiles` (5,747,482 bytes, sha256
   d48acf816875031a…). After the swap the Tahoe bundle should pass the gate with the same
   numbers as the staging row above.
2. **Tahoe expanded base: 3 missing edge-sample tiles** (z13/1367/3129, 13/1367/3127 east;
   z13/1364/3126 north). Verified against the extraction ground truth: the extraction itself
   contains *zero* transportation/water/landcover features in those tile∩footprint strips
   (1.2 km-wide slivers along the eastern Carson Range backcountry / northern edge), while
   coverage elsewhere along the same edges is dense (52–90 features). Assessed as **genuine
   OSM data sparsity**, not a pipeline gap — no linear features exist there to tile.
3. **Glacier north-edge missing tile** z13/1515/2812 (lon −113.42..−113.38, lat
   49.009..49.02 strip inside footprint): extraction contains zero features in the strip.
   Context evidence: Lee Creek (1,431-point geometry reaching lat 49.142) passes <100 m
   west of the tile; Highway 2 passes <100 m east; both were fully extracted — so extraction
   coverage is fine and the strip is genuinely near-empty in OSM *for linear features*.
   Caveat: `landcover.geojsonl` is **empty (0 lines)** — the landcover Overpass extract
   failed (504s) at build time and the 49-feature `landcover.refetch.geojsonl` was never
   used in the final tiling. Had landcover been present, tiles like this one might exist
   with forest/farmland cover. This is a **real but minor pipeline gap**: glacier base has
   essentially no landcover layer. A re-extract was attempted during this session but
   Overpass endpoints were refusing connections / returning 504 throughout — documented per
   instructions; recommend re-running the landcover fetch when Overpass recovers.
4. **Glacier terrain provenance**: current archive is exactly-clipped, but it was not
   produced by the current (previously-padding) builder logic — no rebuild needed; the fixed
   builder keeps this property going forward.

## Regression gate usage

```
python3 scripts/validate_coverage_parity.py --footprint=-120.455,38.710,-119.915,39.150 \
    --pack-dir TrailMap/TahoeDevelopment
python3 scripts/validate_coverage_parity.py --footprint=-114.25,48.40,-113.12,49.02 \
    --pack-dir TrailMap/GlacierNationalPark
```

Exit 0 = parity holds; exit 1 = diff-style report of violations. Run in CI after any
rebuild of base/terrain/contours artifacts.
