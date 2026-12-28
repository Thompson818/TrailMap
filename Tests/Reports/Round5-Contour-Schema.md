# Round 5 — Contour tile schema report (decoded-tile evidence)

**Date:** 2026-12-27 · **Author:** PIPE agent · **Method:** tiles extracted with the Python
`pmtiles` reader (gzip-decompressed), MVT protobuf decoded by hand (layer/key/value/tag
walk), cross-checked against the tippecanoe `vector_layers` metadata embedded in each archive.

## TL;DR for the iOS agent

| Property | Tahoe `contours.pmtiles` | Glacier `glacier-contours.pmtiles` |
|---|---|---|
| **Source-layer name** | `contour` | `contour` |
| **Attribute keys** | `elevation_m`, `index` | `elevation_m`, `index` |
| **`elevation_m` type** | **integer** (MVT int64; whole meters, e.g. 1920, 2180) | **integer** (MVT int64; whole meters) |
| **`index` type** | **boolean** (MVT bool — NOT int, NOT string) | **boolean** (MVT bool — NOT int, NOT string) |
| **Header zooms** | z9–z15 | z10–z14 |
| **Interval** | 20 m minor / 100 m index ("five-tier" per generator metadata) | 20 m minor / 100 m index |

**Style filter implications:**
- The source-layer MUST be addressed as `contour` (singular).
- `index` is a real boolean. Correct filters: `["==", ["get","index"], true]` or the
  idiomatic `["has"/"get"]` boolean forms work in MapLibre expressions; do **not** compare
  against `1` or `"true"` (number/string equality against a boolean never matches in the
  MapLibre expression evaluator — this is very plausibly the contour-render bug).
- Elevation for labels: use `["get","elevation_m"]` (integer meters); convert units at render time.

## Tahoe — `TrailMap/TahoeDevelopment/contours.pmtiles`

- PMTiles v3, MVT, gzip tile compression, type overlay.
- Bounds: −120.455, 38.710 → −119.915, 39.150 (expanded footprint). Header minzoom 9, maxzoom 15.
- 3,212 tiles, clustered.
- `vector_layers` metadata: `[{"id": "contour", "fields": {"elevation_m": "Number", "index": "Boolean"}, "minzoom": 15, "maxzoom": 15}]` (sic — tippecanoe writes layer min/max zoom oddly; the archive header z9–15 is authoritative).
- Generator: `tippecanoe v2.79.0 ... --minimum-zoom=9 --maximum-zoom=15 --clip-bounding-box=-120.455,38.71,-119.915,39.15 --drop-densest-as-needed --extend-zooms-if-still-dropping --maximum-tile-bytes=500000 --simplification=1.5 --simplify-only-low-zooms --named-layer=contour:...`
- Description: "five-tier 20 m contours with 100 m index lines". Attribution: USGS 3DEP / Mapzen Terrarium.
- Decoded sample z12/681/1566 (33 KB gzipped, 207 features in one tile): every feature carries exactly two tags — `elevation_m` int64 (multiples of 20 observed: …1920, 1940, 1960…) and `index` bool.

### Tile presence per zoom (25-point grid sample across declared bounds)

| zoom | tile rect | present/sampled |
|---|---|---|
| z9 | x84–85 y195–196 | 4/4 |
| z10 | x169–170 y390–392 | 6/6 |
| z11 | x338–341 y781–784 | 16/16 |
| z12 | x677–683 y1563–1569 | 46/49 |
| z13 | x1354–1367 y3126–3139 | 179/196 |
| z14 | x2709–2734 y6252–6278 | 160/182 |
| z15 | x5419–5469 y12505–12557 | 158/182 |

Sparse misses at z12+ are expected in flat/water areas with no contour lines — but note
`--drop-densest-as-needed` was used, so low-zoom tiles are density-thinned rather than complete.

## Glacier — `data-pipeline/build/glacier/glacier-contours.pmtiles`

- PMTiles v3, MVT, gzip tile compression.
- Bounds: −114.25, 48.40 → −113.12, 49.02. Header minzoom 10, maxzoom 14.
- `vector_layers` metadata: `[{"id": "contour", "fields": {"elevation_m": "Number", "index": "Boolean"}, "minzoom": 10, "maxzoom": 14}]`
- Generator: `tippecanoe v2.79.0 ... --minimum-zoom=10 --maximum-zoom=14 ... --named-layer=contour:...` — identical pipeline/interval as Tahoe.
- Decoded sample z12/753/1410 (212 features): same schema — `elevation_m` int64 (multiples of 20), `index` bool.

### Tile presence per zoom

| zoom | tile rect | present/sampled |
|---|---|---|
| z10 | x187–190 y351–354 | 16/16 |
| z11 | x374–380 y703–708 | 42/42 |
| z12 | x748–760 y1406–1417 | 156/156 |
| z13 | x1496–1521 y2812–2834 | 156/156 |
| z14 | x2992–3043 y5625–5668 | 143/143 |

Dense coverage across the full park polygon at every advertised zoom.

## Notes / caveats

- Both archives were built from the same contour generator (`build_region_contours_from_terrarium.py` output through tippecanoe), so the schema is uniform: **one layer `contour`, fields `elevation_m` (Number=int64) + `index` (Boolean)**.
- There is NO separate "ele" / "height" / "level" field and no string attributes at all. Any style referencing other field names or comparing `index` to 1/"true" silently renders nothing.
- Zoom-range gap vs spec: spec standard is contours z10–14 for both regions; Tahoe ships z9–15 (superset — fine), Glacier matches exactly.
- Glacier ALSO has `glacier-contours-z8-15-full-resolution.pmtiles` in the build staging dir (larger, unclipped variant — not the shipped one).
