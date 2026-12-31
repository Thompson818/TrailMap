# Washington ultralight offline map pilot

This document is the implementation and operations handoff for the
`washington-ultralight` pack. It is intentionally a **small, simplified** pack:
no routing graph, no route catalog, no `elevation.sqlite` sidecar, no detailed
urban cartography, and no z14+ vector tiles.

## Current status

Implemented and lightly validated locally:

- `regions/washington-ultralight.json` — region-pack configuration for
  `build_region.py`.
- `washington-ultralight-profile.json` — zoom, simplification, layer, Taco Bell,
  and byte-budget contract.
- `build_washington_ultralight.py` — offline-safe planner and build scaffold.
- `test_washington_ultralight.py` — synthetic OSM/PMTiles/contour/search tests.
- iOS/shared-renderer compatibility for manifest terrain `tileSize`, optional
  search kind/alias tables, and hydro-schema large-water classification
  (`natural=strait`/`sound`/bay classes, including Puget Sound). JavaScript
  syntax/regression checks pass with a temporary Node runtime.
- `requirements-washington-ultralight.txt` — Python dependency pins.
- `boundary-sources/washington-ultralight-state-census-2026.geojson` — exact
  Census TIGERweb Washington polygon used as the manifest footprint and clip
  mask. It has one polygon, 7,946 ring vertices, and fits the iOS 12,000-point
  footprint limit.

No statewide Geofabrik download, Mapterhorn tile extraction, or full artifact
build has been run in this workspace. A lightweight remote PMTiles **directory
metadata** measurement has been run (about 78 KB of compressed leaf-directory
ranges, no terrain tile payloads): the current source snapshot contains exactly
1,590 Washington-intersecting z0–z11 tile entries (1,571 unique payload blobs)
totaling 159,950,916 unique tile-payload bytes (~160.0 MB) before small output
archive overhead.

## Pack contract

| artifact in pack | source/staging file | zooms | required in manifest | notes |
| --- | --- | ---: | ---: | --- |
| `base.pmtiles` | `washington-ultralight-base.pmtiles` | z5–13 | yes | simplified OSM vector base |
| `terrain.pmtiles` | `washington-ultralight-terrain.pmtiles` | z0–11 archive; detailed regional coverage z8–11 | yes | Mapterhorn lossless WebP Terrarium, 512px |
| `contours.pmtiles` | `washington-ultralight-contours.pmtiles` | z11–13 | core build input; manifest runtime flag remains optional | 50 m minor, 250 m index contours |
| `places.sqlite` | `places.sqlite` | n/a | yes | current client-compatible five-column schema plus optional kind/alias side tables |
| `coverage.json` | generated | n/a | optional | bbox + exact footprint |
| `manifest.json` | generated | n/a | n/a | schema v1, `packKind: ultralight`, `tileSchema: hydro-v1` |
| `mapterhorn-attribution.json` | fetched during real terrain extraction | n/a | optional uninterpreted artifact | upstream source-attribution snapshot; declared so exact archive inventory validation accepts it |

The following standard-pack artifacts are deliberately omitted: `graph.sqlite`,
`routes.sqlite`, `routeIndex`, `elevation.sqlite`, `includedRoutes`, and a
cartography sidecar. Temporary pins are client-side data and do not require a
routing graph.

## Vector simplification contract

The profile file is authoritative; this is the summary:

- **Transportation:** trails/path/footway/bridleway/track/steps/cycleway,
  pedestrian/service/local roads, major roads, and highway link ramps. Drop construction, private
  access without a foot override, sidewalks/crossings, and unnamed
  driveways/parking aisles. Named trails start z10; most unnamed trails and
  tracks start z11; service/pedestrian/steps start z12.
- **Water:** rivers z7, canals z9, perennial streams z11, intermittent streams
  one zoom later. Lakes/reservoirs/river polygons and coastal bay/sea/sound
  multipolygons use area-dependent minzooms. Ditches/drains are omitted.
- **Landcover:** forest/wood, glaciers, bare rock/scree/talus, wetlands. Scrub,
  grassland, agriculture, buildings, addresses, transit, and ordinary retail are
  omitted.
- **Places:** cities/towns/villages/hamlets, peaks including volcanos,
  trailheads, campsites, shelters/lodges, visitor/ranger/outdoor shops,
  toilets/drinking water/parking/viewpoints/picnic/spring/waterfall, and Taco
  Bell.
- **Taco Bell:** `brand:wikidata=Q752941` first, then normalized
  name/brand fallback with a restaurant/fast-food amenity. The vector/search
  class is `taco_bell`. Every branch is preserved as a separate search row;
  unnamed but branded branches are emitted as `Taco Bell`.
- **Terrain:** Mapterhorn `planet.pmtiles` z0–11, 512px Terrarium WebP. The
  complete z0…z11 subpyramid is extracted because partial-minzoom PMTiles
  extraction is inefficient and the z0–7 overview tiles are only about 26 bbox
  tiles for Washington; detailed regional coverage effectively starts at z8.
  z11 512px is roughly z12 256px ground sampling. The iOS manifest/renderer now
  carries `tileSize: 512` instead of assuming every terrain tile is 256px.
- **Contours:** generated directly from the clipped local terrain PMTiles. Do
  **not** use `tile-join`: it is a vector-tile tool and does not support raster
  WebP tiles. The builder includes a small read-only PMTiles v3 raster reader.
  Zero/negative marine contours are skipped because the Census footprint
  includes Puget Sound and Washington has no below-sea-level land.
- **Zoom cap:** Tippecanoe's `--extend-zooms-if-still-dropping` is deliberately
  not used. Dense base/contour tiles may shed low-priority detail at z13, but
  the builder will not silently violate the no-z14+ ultralight contract.

## Size plan

`python build_washington_ultralight.py plan` writes the current estimate. The
terrain payload rows are measured source bytes for the current Mapterhorn
snapshot, but **no final artifact sizes are measured yet** because the pack has
not been built.

| component | conservative bbox model / budget | central/measured planning value |
| --- | ---: | ---: |
| terrain z0–7 | 24 region-intersecting tiles total | **4.81 MB measured payload** |
| terrain z8 | 28 region-intersecting tiles | **5.46 MB measured payload** |
| terrain z9 | 89 region-intersecting tiles | **13.80 MB measured payload** |
| terrain z10 | 313 region-intersecting tiles | **37.21 MB measured payload** |
| terrain z11 | 1,136 region-intersecting tiles | **98.66 MB measured payload** |
| terrain total | ≤170 MB budget | **160.0 MB measured payload** for the current snapshot, plus small archive metadata/directory overhead; ~193.6 MB rectangular bbox upper model |
| base vectors | ≤130 MB budget | ~95 MB placeholder, still unmeasured |
| contours | ≤55 MB budget | ~40 MB placeholder, still unmeasured |
| places/search | ≤15 MB budget | ~8 MB placeholder, still unmeasured |
| manifest/coverage/icon | ≤3 MB budget | ~1 MB or less |
| **total** | **380 MB hard ceiling** | **~304.0 MB central planning estimate** using measured terrain and placeholder non-terrain artifacts |

The tile counts use the exact Census polygon when `shapely` is installed. The
terrain payload bytes were measured exactly from the current remote PMTiles
directories without downloading tile data. Re-run `plan --measure-remote-terrain`
after a Mapterhorn republication, and/or run `pmtiles extract --dry-run` before
downloading terrain. Base, contour, and search sizes remain estimates until the
first real build.

Zoom consequences:

- A z10-only terrain fallback drops the measured 98.66 MB z11 payload and gives
  a roughly 205 MB central total, at the cost of coarse hillshade.
- z12 terrain covers 5,369 bbox tiles before exact-region filtering. Even at a
  optimistic 90 KB/tile average it would add about 483 MB, so z12 is
  incompatible with the ultralight target.
- A spatially variable z11 west/z10 east terrain product is possible but is a
  follow-up merge design, not implemented here.

## Validation already performed in this workspace

- `python test_washington_ultralight.py`: **10/10 pass**. Coverage includes exact archive inventory, Census footprint validity, Puget Sound/strait water classification, road links/living streets, Taco Bell detection, volcano peaks, Hilbert tile IDs, raster PMTiles reading/contour generation, and a synthetic OSM extraction.
- `python build_region.py build-region --config regions/washington-ultralight.json --output build`: default safe invocation succeeds, runs only `plan`, and skips optional heavyweight components.
- `python build_washington_ultralight.py plan --measure-remote-terrain`: succeeds using remote PMTiles directory metadata only; no tile payloads are downloaded.
- `node --check web/src/services/cartography.js` and `node --check TrailMap/navigation-terrain.js`: pass.
- `node --test Tests/map-layer-contract.cjs`: **21/21 pass**, including hydro water ranking and 512px terrain-tile renderer contracts.
- `node Tests/navigation-terrain-regression.js`: pass.
- `node --test Tests/web-built-regions.cjs`: **18/18 pass**.

Not yet performed: real statewide OSM download/extraction, Mapterhorn extraction, contour generation, pack assembly from real data, `.trailmappack` installation, Swift/Xcode compilation, on-device rendering, or runtime/performance measurement.

## Prerequisites

Use Linux or macOS for the full build. The Python extraction/contour logic was
exercised on Windows through a transient embedded interpreter, but
Tippecanoe/PMTiles are normally available in the existing Unix-style
`/tmp/trailmap-tools` toolchain. On this Windows host `pmtiles`, `tippecanoe`,
`swift`, and `xcodebuild` are absent from `PATH`, so real tiling, Swift
compilation, and on-device installation remain unexecuted here. `node` is also
absent from `PATH`, but a temporary Node v22.14.0 validation copy was used for
the JavaScript regression suites; it is not a project dependency.

```sh
cd data-pipeline
# Use Python 3.12+; the pinned scientific wheels were validated with 3.12.
python3 -m venv .venv-washington-ultralight
. .venv-washington-ultralight/bin/activate
pip install -r requirements-washington-ultralight.txt

# Install or reuse pinned tippecanoe and go-pmtiles binaries. The existing
# project convention stores them in these nested tool directories.
export PATH=/tmp/trailmap-tools/opt/local/bin:/tmp/trailmap-tools/pmtiles:$PATH
tippecanoe --version
pmtiles --help
```

## Exact remaining build commands

Run from `data-pipeline/`. Do not start the bulk OSM or Mapterhorn downloads
until the download is approved.

### 1. Stage the OSM extract (~351 MB)

```sh
mkdir -p build/washington-ultralight/sources
curl -fL --retry 3 \
  -o build/washington-ultralight/sources/washington-latest.osm.pbf \
  https://download.geofabrik.de/north-america/us/washington-latest.osm.pbf
```

Record the `Last-Modified`/`ETag` or SHA-256 of the staged file in the release
notes. Do not substitute the multi-GB full United States extract.

### 2. Offline-safe validation and plan

```sh
python test_washington_ultralight.py -v
python build_region.py build-region \
  --config regions/washington-ultralight.json \
  --output build --dry-run
python build_washington_ultralight.py plan \
  --report build/washington-ultralight/washington-ultralight-plan.json
```

### 3. Measure terrain transfer size without downloading tile data

Preferred lightweight check: read only the remote PMTiles header/root/leaf
metadata needed for the Washington tile IDs. This does not download terrain
payloads and normally uses only tens of kilobytes of directory ranges:

```sh
python build_washington_ultralight.py plan \
  --measure-remote-terrain \
  --report build/washington-ultralight/washington-ultralight-plan.json
```

Optional independent CLI check (contacts remote metadata/directories and passes
`--dry-run` to `pmtiles extract`):

```sh
python build_washington_ultralight.py terrain \
  --output build/washington-ultralight/washington-ultralight-terrain.pmtiles \
  --download-threads 4 \
  --dry-run --execute
```

### 4. Build each artifact

```sh
python build_washington_ultralight.py terrain \
  --output build/washington-ultralight/washington-ultralight-terrain.pmtiles \
  --download-threads 4 \
  --execute --force

python build_washington_ultralight.py extract-osm \
  --osm build/washington-ultralight/sources/washington-latest.osm.pbf \
  --output build/washington-ultralight

python build_washington_ultralight.py places \
  --output build/washington-ultralight \
  --places build/washington-ultralight/places.sqlite

python build_washington_ultralight.py tile-base \
  --output build/washington-ultralight \
  --tippecanoe /tmp/trailmap-tools/opt/local/bin/tippecanoe \
  --pmtiles /tmp/trailmap-tools/pmtiles/pmtiles

python build_washington_ultralight.py contours \
  --source-pmtiles build/washington-ultralight/washington-ultralight-terrain.pmtiles \
  --output build/washington-ultralight/washington-ultralight-contours.pmtiles \
  --workers 8 \
  --tippecanoe /tmp/trailmap-tools/opt/local/bin/tippecanoe \
  --pmtiles /tmp/trailmap-tools/pmtiles/pmtiles
```

The terrain step fetches the small upstream
`https://download.mapterhorn.com/attribution.json` snapshot before starting a
real (non-dry-run) extraction, so an attribution endpoint failure does not
strand a completed large download in a failed component state. The assembler
declares that snapshot in the manifest
when present because installable `.trailmappack` archives use exact file
inventory validation; the human/build catalog is therefore written outside the
pack as `washington-ultralight-pack-catalog.json`.

### 5. Assemble and archive

Choose a publication revision before running this:

```sh
python build_washington_ultralight.py assemble \
  --staging build/washington-ultralight \
  --pack build/washington-ultralight/pack \
  --revision washington-ultralight-YYYY-MM-DD.v1 \
  --force

python build_washington_ultralight.py archive \
  --pack build/washington-ultralight/pack \
  --output build/washington-ultralight/washington-ultralight.trailmappack
```

### 6. Verify final artifacts

Before uploading a release asset or adding it to the public catalog, check the
exact compressed archive and save its size breakdown:

```sh
python check_washington_release_size.py \
  build/washington-ultralight/washington-ultralight.trailmappack \
  --report build/washington-ultralight/release-size.json
```

Do not publish if the command fails. The publication limit is 400,000,000
bytes; it is separate from the tighter build-planning budget. The report lists
compressed download contribution, uncompressed member size, and ZIP overhead.

```sh
pmtiles verify build/washington-ultralight/pack/base.pmtiles
pmtiles verify build/washington-ultralight/pack/terrain.pmtiles
pmtiles verify build/washington-ultralight/pack/contours.pmtiles
python - <<'PY'
import json, sqlite3
pack='build/washington-ultralight/pack'
manifest=json.load(open(pack + '/manifest.json'))
print('packKind', manifest['packKind'], 'artifacts', len(manifest['artifacts']))
db=sqlite3.connect(pack + '/places.sqlite')
print('places', db.execute('select count(*) from places').fetchone()[0])
print('taco_bell', db.execute("select count(*) from place_categories where kind='taco_bell'").fetchone()[0])
print('quick_check', db.execute('pragma quick_check').fetchone()[0])
PY
```

Then inspect the installed map at Seattle/Puget Sound, Tacoma, Olympia,
Spokane, Mount Rainier, the Columbia River Gorge, and a contour-tile boundary.
The minimum visual checks are Puget Sound water fill/label continuity, highway
and trail class hierarchy, contour continuity across source DEM tile edges,
512px hillshade alignment, settlement/peak labels, and branch-level Taco Bell
search. Record real byte sizes and replace the placeholder non-terrain estimates
in the profile/runbook before publication.

## Optional config-driven invocation

The region config mirrors the same commands. A default invocation is safe and
runs only the offline `plan` component:

```sh
python build_region.py build-region \
  --config regions/washington-ultralight.json \
  --output build \
  --tippecanoe /tmp/trailmap-tools/opt/local/bin/tippecanoe \
  --pmtiles-cli /tmp/trailmap-tools/pmtiles/pmtiles
```

A full optional build is:

```sh
python build_region.py build-region \
  --config regions/washington-ultralight.json \
  --output build \
  --tippecanoe /tmp/trailmap-tools/opt/local/bin/tippecanoe \
  --pmtiles-cli /tmp/trailmap-tools/pmtiles/pmtiles \
  --include-optional
```

`--include-optional` intentionally permits the large terrain extraction and all
heavy processing. Inspect `build/washington-ultralight-build.log` and
`build/washington-ultralight-catalog.json`; the existing generic orchestrator
records component failures rather than acting as a full dependency-aware build
system. Because the region config has no publication revision field, its
`assemble` component uses the date-based `.dev1` fallback; for release,
rerun `assemble`/`archive` manually with an explicit `--revision`.

## Attribution and redistribution

- OSM: `Map data © OpenStreetMap contributors`, ODbL-1.0.
- Terrain: Mapterhorn adds no license of its own. Washington land elevation is
  primarily USGS 3DEP (`usgs3dep13`, 1/3 arc-second, public domain U.S.
  government work, access year 2025); ocean/edge pixels can come from other
  Mapterhorn global sources. Ship `mapterhorn-attribution.json` and/or link
  `https://mapterhorn.com/attribution` in product credits.
- Boundary: U.S. Census Bureau TIGERweb state boundary snapshot staged in
  `boundary-sources/`.

## Known limitations and open product decisions

1. **Terrain zoom:** default is z11. Choose z11 for detail, z10 for a much
   smaller pack, or fund a follow-up variable-zoom merge.
2. **Contours:** default is 50 m minor/250 m index at z11–13. If the first
   measured archive exceeds budget, first try minor contours only at z13 and/or
   a 100 m minor interval before dropping contours entirely.
3. **Taco Bell rendering:** Taco Bell is searchable and present in vector tiles
   as `poi_class=taco_bell`, but the current icon set has no Taco Bell/fast-food
   glyph, so it is not yet a visible branded map icon. Product must choose a
   generic food icon/design before adding one.
4. **Kind/alias search:** the iOS SQLite loader now reads the optional
   `place_categories`/`place_aliases` side tables when present while retaining
   compatibility with the original five-column `places` table. Kind display and
   category/alias matching therefore work for this pack; the search UI remains a
   simple local substring matcher rather than a ranked geocoder. Searching
   `Taco Bell` also works because every branch has that name.
5. **Ocean/coastline fill:** OSM `natural=coastline` ways are not assembled
   into ocean polygons by this builder. Puget Sound is OSM relation 13316229
   tagged `natural=strait`, and bay/strait multipolygons are retained and
   rendered as major water; open-ocean blue fill outside those multipolygons
   may still require a follow-up OSM-coastline or water-polygons adapter.
6. **Regional water ranks/cartography:** the base is compatible with the
   existing `hydro-v1` style, but it does not include Tahoe's ranked
   `water_label` layer, merged-trail cartography sidecar, or PAD-US boundary
   layer. This is intentional for ultralight size, not a regression in existing
   standard packs.
7. **Region identifier:** `washington-ultralight` is used as both the pilot ID
   and pack kind. If multiple Washington pack kinds are expected, a follow-up
   catalog may prefer `washington` plus `packKind: ultralight`.
8. **Boundary choice:** the Census TIGERweb polygon is authoritative enough for
   clipping/masking, but its coastal/water boundary semantics should be reviewed
   before final publication.
9. **Build runtime:** statewide extraction/contouring performance is untested.
   The contour path is streaming and parallel, but measure runtime and memory on
   CI before parallelizing further.
10. **Client route UX:** the existing app degrades missing `graph.sqlite` magnet
    routing to straight-line legs rather than hiding route creation.
    `MapPackKind.supportsRoutes` exists but is not currently consulted by the
    Create/Route Explorer UI, so product must decide whether manual direct-line
    route creation is acceptable or should be hard-hidden for ultralight packs.
