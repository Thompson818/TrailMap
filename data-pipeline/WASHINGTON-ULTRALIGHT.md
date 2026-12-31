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

A statewide Geofabrik/Mapterhorn staging tree and local recovery/no-terrain
build artifacts now exist under `build/washington-ultralight`, but that staged
OSM/base-vector output predates the protected-area orientation schema: its
`work/` directory has transportation, water, landcover, and place rows but no
`boundary.geojsonl`, and its base archive has no `boundary` vector layer or
`interstate`/`network` transportation properties. The orientation validation
below therefore used a tiny synthetic output only and did **not** rebuild,
replace, or publish the statewide artifacts.

The earlier lightweight remote PMTiles **directory metadata** measurement used
about 78 KB of compressed leaf-directory ranges and no terrain tile payloads:
the then-current source snapshot contained exactly 1,590 Washington-intersecting
z0–z11 tile entries (1,571 unique payload blobs) totaling 159,950,916 unique
tile-payload bytes (~160.0 MB) before small output archive overhead.

## Pack contract

| artifact in pack | source/staging file | zooms | required in manifest | notes |
| --- | --- | ---: | ---: | --- |
| `base.pmtiles` | `washington-ultralight-base.pmtiles` | z5–13 | yes | simplified OSM vector base; orientation schema adds optional protected-area `boundary` rows and Interstate tags |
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
  tracks start z11; service/pedestrian/steps start z12. Road-relation
  conflation preserves `network`; ways whose best matching relation network is
  `US:I` or a `US:I:*` variant also receive `interstate=1`. `US:ID` is an Idaho
  state-network value and is deliberately not marked as Interstate.
- **Water:** rivers z7, canals z9, perennial streams z11, intermittent streams
  one zoom later. Lakes/reservoirs/river polygons and coastal bay/sea/sound
  multipolygons use area-dependent minzooms. Ditches/drains are omitted.
- **Landcover:** forest/wood, glaciers, bare rock/scree/talus, wetlands. Scrub,
  grassland, agriculture, buildings, addresses, transit, and ordinary retail are
  omitted.
- **Protected-area orientation overlay:** the optional `boundary` vector layer
  is assembled only from OSM `boundary=national_park` and
  `boundary=protected_area` geometries. It keeps source `boundary`, derived
  `kind`, `name`, `protect_class`, `label`, and the extraction's existing
  `admin_level` field when present. Size-aware bbox-degree thresholds show large
  national parks at z5, smaller/named national parks at z7/z9, large protected
  areas at z7/z9, and named smaller protected areas at z11. Administrative,
  state/county/city, census, cadastral, small local-park, and small unnamed
  parcel boundaries are omitted. This is **not** PAD-US and **not** a Washington
  state-outline layer.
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
- **State-outline limitation:** the Census Washington polygon remains only the
  extraction clip, coverage footprint, and terrain-mask input. It is not emitted
  as a vector line feature, so a true state-outline render remains unavailable.
  The protected-area overlay must not be presented as a substitute for that
  missing state outline.

## Size plan

`python build_washington_ultralight.py plan` writes the current estimate. The
table below is the original pre-orientation planning estimate retained for
comparison. A pre-orientation recovery archive has since been built and measured
locally, but **no statewide artifact sizes are measured for the protected-area
orientation schema** because that statewide pack has not been re-extracted or
re-tiled.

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
downloading terrain. Treat the base/contour/search rows below as pre-build
planning estimates only; a future statewide orientation rebuild needs a fresh
measured size report before publication.

Zoom consequences:

- A z10-only terrain fallback drops the measured 98.66 MB z11 payload and gives
  a roughly 205 MB central total, at the cost of coarse hillshade.
- z12 terrain covers 5,369 bbox tiles before exact-region filtering. Even at a
  optimistic 90 KB/tile average it would add about 483 MB, so z12 is
  incompatible with the ultralight target.
- A spatially variable z11 west/z10 east terrain product is possible but is a
  follow-up merge design, not implemented here.

## Validation already performed in this workspace

- `data-pipeline/build/tools/python-washington-ultralight/Scripts/python.exe data-pipeline/test_washington_ultralight.py -v` (run from the repository root): **16/16 pass**. Coverage includes exact archive inventory, Census footprint validity, Puget Sound/strait water classification, road links/living streets, Taco Bell detection, volcano peaks, Hilbert tile IDs, raster PMTiles reading/contour generation, optional boundary-layer tiling, synthetic protected-boundary extraction, Interstate-vs-Idaho road-relation tagging, and the explicit profile contract.
- `python build_region.py build-region --config regions/washington-ultralight.json --output build`: default safe invocation succeeds, runs only `plan`, and skips optional heavyweight components.
- `python build_washington_ultralight.py plan --measure-remote-terrain`: succeeds using remote PMTiles directory metadata only; no tile payloads are downloaded.
- `node --check web/src/services/cartography.js` and `node --check TrailMap/navigation-terrain.js`: pass.
- `node --test Tests/map-layer-contract.cjs`: **21/21 pass**, including hydro water ranking and 512px terrain-tile renderer contracts.
- `node Tests/navigation-terrain-regression.js`: pass.
- `node --test Tests/web-built-regions.cjs`: **18/18 pass**.
- `node --test Tests/terrain-lab-ab.cjs`: **28/28 pass**, including the optional protected-boundary overlay, asynchronous PMTiles metadata availability, legacy agency-protected compatibility, administrative/state-boundary exclusion, and Interstate width/color/label emphasis.
- `python Tests/test_terrain_lab_washington.py -v`: **2/2 pass** against an ephemeral loopback server. This also confirms that the currently staged statewide comparison base archives still expose only `transportation`, `water`, `landcover`, and `place` vector layers; they were not rebuilt for the orientation schema.
- Synthetic orientation validation output: `build/ultralight-orientation-v1/validation-osm-boundaries/washington-ultralight-base.pmtiles` is a 3,142-byte, five-tile z5–z9 artifact verified by `pmtiles verify`. Its report is `validation-report.json` in the same directory. The decoded tiles contain `Synthetic National Park` at z5–z9, `Synthetic Protected Area` at z9, `interstate=1` on `US:I` and `US:I:Business:Loop` examples, and no `interstate` property on the `US:ID` or unverified examples. This output is synthetic validation data only.

Not yet performed for this orientation schema: statewide OSM re-extraction/re-tiling, statewide size measurement with the added boundary layer, pack assembly from that schema, publication/catalog changes, native `TrailMapApp` integration, `.trailmappack` installation, Swift/Xcode compilation, on-device rendering, or runtime/performance measurement. The existing statewide artifacts and small synthetic validation artifact must not be conflated.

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
- State clip/mask boundary: U.S. Census Bureau TIGERweb state boundary snapshot
  staged in `boundary-sources/`. Protected-area orientation boundaries come from
  OpenStreetMap and inherit the OSM attribution above; they are not Census or
  PAD-US data.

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
   layer. The optional ultralight `boundary` layer is a smaller OSM
   protected-area orientation overlay, not a PAD-US substitute. These omissions
   are intentional for ultralight size, not a regression in existing standard
   packs.
7. **Region identifier:** `washington-ultralight` is used as both the pilot ID
   and pack kind. If multiple Washington pack kinds are expected, a follow-up
   catalog may prefer `washington` plus `packKind: ultralight`.
8. **Boundary choice/state outline:** the Census TIGERweb polygon is
   authoritative enough for clipping/masking, but its coastal/water boundary
   semantics should be reviewed before final publication. It is only a clip,
   coverage footprint, and terrain-mask input in this pipeline; it is not
   emitted as a vector line, so a true Washington state-outline render remains
   unavailable. The OSM park/protected-area overlay must not be interpreted as
   that missing state outline.
9. **Build runtime:** statewide extraction/contouring has been exercised in the
   local recovery build, but a statewide re-extraction/re-tiling run with the
   protected-area and Interstate schema has not been measured. Measure runtime,
   memory, and artifact size before publication.
10. **Client route UX:** the existing app degrades missing `graph.sqlite` magnet
    routing to straight-line legs rather than hiding route creation.
    `MapPackKind.supportsRoutes` exists but is not currently consulted by the
    Create/Route Explorer UI, so product must decide whether manual direct-line
    route creation is acceptable or should be hard-hidden for ultralight packs.
