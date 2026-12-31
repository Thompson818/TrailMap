# John Muir Trail thru-hike corridor pilot

**Status: implementation scaffold, not a built or published pack.** This
directory contains the namespaced corridor definition, source pin, build
scripts, assembly logic, and validation gate for the adaptive JMT pilot. No
network download has been run and no artifact in this directory is ready for
installation.

## Design in one paragraph

A thru-hike pack cannot be truthful if its rectangular tile envelope is treated
as exact coverage. The pilot therefore uses two different geometries:

1. **Processing/acquisition envelope** — a padded rectangle used only to fetch
   enough OSM and Terrarium source data for seam-free clipping/interpolation.
2. **Advertised corridor footprint** — a polygonal MultiPolygon produced by
   buffering the pinned JMT centerline (default half-width 8 km) plus any
   explicitly approved access/resupply approach lines. This polygon is copied
   into `manifest.footprint` and `coverage.json`; it governs coverage
   membership, route usability, and the app's opaque inverse-footprint mask.

Tiles remain rectangular because PMTiles/MBTiles are tile matrices. Adaptivity
is achieved before/in the artifact:

- Overpass vector layers are geometrically clipped to the corridor before
  Tippecanoe, so empty rectangular corners never become populated tiles.
- Terrain-RGB output emits only tiles intersecting the polygon and encodes
  pixels outside it as the existing Terrarium no-data value. The client mask is
  still mandatory because edge tiles are rectangular.
- Contours are generated from the full DEM, then line-clipped to the polygon
  before tiling. Clipping after contouring avoids false contour lines along a
  NaN mask boundary.
- `elevation.sqlite` remains a rectangular grid because that is its storage
  format, but pixels outside the polygon are nodata before deflate compression.
- graph/search inputs are the already corridor-clipped vector work files.

`manifest.coverage` remains the footprint envelope as required by the existing
version-1 installer. It is an index/framing hint only, not the coverage truth.

## Directory layout

| Path | Purpose |
| --- | --- |
| `corridor/jmt-corridor-definition.json` | Version-controlled product/source decision record: source relation, default/candidate widths, validation fixtures, resupply questions, zoom plan. |
| `source-pin/john-muir-osm-rel1244828.gpx` | Pinned JMT way fragments derived from OSM relation 1244828. SHA-256 `3a5f9f0d6990aa33f79f4beb7231ea61fc34ca94850ad20354dab9f7f60b60a5`; local input, no fetch required. |
| `source-pin/john-muir-release.txt` / `john-muir-trail-record.toml` | Pin provenance and metadata. |
| `jmt-thru-hike.region.json` | Namespaced region/build contract. It is descriptive scaffolding, not registered in `data-pipeline/regions/`. |
| `scripts/build_jmt_corridor.py` | Offline GPX/Overpass geometry -> buffered corridor footprint, coverage envelope, processing envelope, tile estimates. |
| `scripts/chain_jmt_route.py` | Offline unordered GPX fragments -> hiking-order audit LineString. Does not publish `routes.sqlite`. |
| `scripts/fetch_jmt_overpass.py` | Explicit-network rectangular Overpass acquisition using the proven Glacier layer queries. |
| `scripts/filter_geojsonl_to_corridor.py` | Offline corridor clipping of transportation/water/landcover/place GeoJSONL. |
| `scripts/fetch_jmt_terrarium.py` | Explicit-network shared z13 Terrarium source cache. |
| `scripts/build_jmt_corridor_terrain.py` | Corridor-pruned, footprint-masked terrain PMTiles. |
| `scripts/build_jmt_corridor_contours.py` | DEM -> 20 m contours -> polygon-clipped contour PMTiles. |
| `scripts/build_jmt_graph_places.py` | `graph.sqlite` and `places.sqlite` from clipped vectors using the proven Glacier schema. |
| `scripts/build_jmt_corridor_elevation.py` | Footprint-masked deflate-block `elevation.sqlite`. |
| `scripts/build_jmt_cartography.py` | Optional cartography/search preview artifact from the clipped layers. |
| `scripts/assemble_jmt_pack.py` | Copies artifacts, writes `coverage.json` and final schema-v1 manifest with `packKind: thru-hike`. |
| `scripts/validate_jmt_corridor_pack.py` | Polygon-aware pack validation gate. |
| `scripts/run_jmt_build.py` | Ordered thin driver that reads exact generated bounds and invokes the scripts above. |

## Build environment requirements

Use the existing Linux build environment/toolchain (the Windows host used for
this scaffold does not have Python/Node/Tippecanoe available):

- Python 3.10+
- Python packages: `shapely>=2`, `pyproj`, `numpy`, `Pillow`, `contourpy`,
  `pmtiles` (also listed in `requirements.txt`)
- CLI tools: Tippecanoe and the PMTiles CLI. Existing builds used
  `/tmp/trailmap-tools/opt/local/bin/tippecanoe` and
  `/tmp/trailmap-tools/pmtiles/pmtiles`; override both flags if needed.
- Enough memory for a rectangular z13 Terrarium mosaic. The padded JMT
  processing mosaic is expected to be roughly 90–110 million pixels, or about
  360–440 MB as float32 before temporary arrays. Contour generation is the
  largest CPU/memory step because it contours the full processing mosaic before
  vector clipping. Treat **4 GB free RAM** as a conservative first-run floor;
  reduce memory pressure with the driver's `--contour-pixel-stride 3` only after
  inspecting output quality.

## Exact build commands

Run from `data-pipeline/` in the Linux toolchain environment.

### 1. Offline smoke/scaffold step (no network)

```sh
cd /path/to/TrailMap-Phase1/data-pipeline
python3 jmt-thru-hike/scripts/run_jmt_build.py \
  --build-root build/jmt-thru-hike \
  --width-km 8 \
  --revision jmt-thru-hike-v1-candidate1 \
  --steps corridor,chain
```

Inspect these outputs before network use:

- `build/jmt-thru-hike/corridor/jmt-corridor-plan-8km.json`
  - exact `coverage` and `processingBounds` CSV values
  - polygon count and `ringVertexCount` (must be <= 12,000)
  - tile intersection counts by zoom
- `build/jmt-thru-hike/corridor/jmt-corridor-footprint-8km.geojson`
- `build/jmt-thru-hike/route-audit/jmt-chain-report.json`
  - segment count, unused fragments, length, endpoint distance checks

For a preview without executing anything:

```sh
python3 jmt-thru-hike/scripts/run_jmt_build.py \
  --build-root build/jmt-thru-hike \
  --width-km 8 \
  --steps corridor,chain \
  --dry-run
```

If the plan has not been generated yet, later dry-run commands necessarily show
`<coverageCsv/processingBoundsCsv unavailable>` placeholders. Run the offline
`corridor` step first to obtain exact values.

When access/resupply approaches are approved, pin them as WGS84 GeoJSON
LineString/MultiLineString files and regenerate the corridor before any network
acquisition, repeating `--include-geometry` once per file:

```sh
python3 jmt-thru-hike/scripts/run_jmt_build.py \
  --build-root build/jmt-thru-hike \
  --width-km 8 \
  --steps corridor \
  --include-geometry jmt-thru-hike/access/whitney-portal-exit.geojson
```

Those example access files are intentionally absent until the product/source
review in the open questions below is completed.

### 2. Network acquisition + vector build

This explicitly uses Overpass. `--reuse` means re-running does not refetch
non-empty staged files, but the first run is a network step.

```sh
python3 jmt-thru-hike/scripts/run_jmt_build.py \
  --build-root build/jmt-thru-hike \
  --width-km 8 \
  --revision jmt-thru-hike-v1-candidate1 \
  --steps overpass,filter,base \
  --tippecanoe /tmp/trailmap-tools/opt/local/bin/tippecanoe \
  --pmtiles /tmp/trailmap-tools/pmtiles/pmtiles
```

### 3. Terrarium acquisition + raster/sqlite build

The first Terrarium run downloads the shared rectangular processing cache;
later terrain/contour/elevation components reuse it. Both the Terrarium cache
and the staged Overpass files validate their recorded acquisition bounds before
reuse. If `--width-km` or `--include-geometry` changes, move/delete the cache
or stage it under a width-specific build root before rebuilding.

```sh
python3 jmt-thru-hike/scripts/run_jmt_build.py \
  --build-root build/jmt-thru-hike \
  --width-km 8 \
  --revision jmt-thru-hike-v1-candidate1 \
  --steps terrarium,terrain,contours,routing,elevation,cartography,assemble,validate \
  --tippecanoe /tmp/trailmap-tools/opt/local/bin/tippecanoe \
  --pmtiles /tmp/trailmap-tools/pmtiles/pmtiles
```

### 4. Or run everything after reviewing the offline step

```sh
python3 jmt-thru-hike/scripts/run_jmt_build.py \
  --build-root build/jmt-thru-hike \
  --width-km 8 \
  --revision jmt-thru-hike-v1-candidate1 \
  --tippecanoe /tmp/trailmap-tools/opt/local/bin/tippecanoe \
  --pmtiles /tmp/trailmap-tools/pmtiles/pmtiles
```

The ordered report is `build/jmt-thru-hike/jmt-build-report.json`. The final
candidate package is `build/jmt-thru-hike/pack/` and the validation gate is the
last default step.

## Source acquisition estimates

The exact counts are written into `jmt-corridor-plan-8km.json`; these are
planning estimates:

- Terrarium z13 processing cache: about **1,400–1,600 PNG tiles** for the
  default 8 km corridor plus 2 km processing margin. At typical mountain PNG
  sizes this is likely **40–120 MB**, not multi-GB.
- Overpass rectangular acquisition: four GeoJSONL layers over the processing
  bbox. Size depends on OSM density; expect tens of MB rather than GB.
- Build intermediates: contour GeoJSONL and MBTiles can be large. Keep at
  least **5–10 GB** of free working space for a safe first pilot build even
  though the shipped pack should be far smaller.

## Approximate adaptive tile counts

These counts came from a capsule/corridor approximation and are **estimates**;
the generated corridor plan is authoritative. “Half-width” is the distance on
either side of the centerline.

| zoom | rectangular full JMT envelope (approx.) | 6 km half-width | 8 km half-width | 10 km half-width |
| --- | ---: | ---: | ---: | ---: |
| z8 | 6 | 5 | 5 | 5 |
| z9 | 12 | 8 | 8 | 8 |
| z10 | 30 | 14 | 16 | 16 |
| z11 | 99 | 34 | 38 | 44 |
| z12 | 320 | 98 | 117 | 135 |
| z13 | 1,170 | 307 | 398 | 470 |
| z14 | 4,484 | 1,095 | 1,415 | 1,735 |
| z15 | 17,516 | 4,075 | 5,338 | 6,617 |

At z13–z15 the corridor avoids roughly **60–75%** of the rectangular tile
matrix. Low zooms have less savings because tiles are large and the long thin
corridor touches most tiles in its envelope.

## Shipped artifact size estimates

No artifact has been built here, so these are heuristic ranges. They scale the
existing Yosemite/Santa Cruz artifact sizes by corridor tile counts and valid
terrain area, then allow for compression uncertainty. Use them as budgets to
measure, not promises.

| artifact | 8 km-halfwidth estimate | sizing note |
| --- | ---: | --- |
| `jmt-thru-hike-base.pmtiles` | **12–20 MB** | OSM density is lower than Yosemite valley floor but the corridor is long. Vector clipping should save more than tile count alone. |
| `jmt-thru-hike-terrain.pmtiles` | **12–20 MB** | z8–z12; Yosemite terrain is 28.5 MB over a full rectangle. No-data masking inside edge tiles compresses well. |
| `jmt-thru-hike-contours.pmtiles` | **12–22 MB** | z10–z14, 20 m/100 m. Sierra relief is dense; z15 would increase this sharply. |
| `graph.sqlite` | **8–15 MB** | Yosemite graph is ~30 MB for a full rectangle. |
| `places.sqlite` | **0.3–0.8 MB** | Search rows are relatively cheap. |
| `elevation.sqlite` | **28–42 MB** | Largest artifact. Estimate scales Yosemite's ~61 MB by valid corridor area; nodata outside the polygon compresses well. |
| `cartography-jmt-thru-hike.json` | **0.2–1.5 MB** | Depends on label/search geometry retention. |
| manifest + coverage | **<1 MB** | Mostly footprint vertices. |
| **total** | **about 75–120 MB** | 6 km might be roughly 60–95 MB; 10 km roughly 90–140 MB. |

The most important measurement goal of the pilot is to replace these ranges
with actual component sizes and decide whether `elevation.sqlite` resolution or
encoding needs a thru-hike-specific optimization.

## Source provenance and licensing

The authoritative pinned line source is **OpenStreetMap relation 1244828**,
exported in the pinned GPX and licensed ODbL 1.0 with attribution to
OpenStreetMap contributors. Although `source-pin/john-muir-release.txt` and the
trail record also mention the NPS public-trails ArcGIS endpoint, the TOML
record is explicit that this URL was discovery/agency context and that the
published whole-trail line is `osm-only`; no NPS line geometry is used by this
pipeline. Live Overpass vector data is likewise OpenStreetMap/ODbL.
`john-muir-release.txt` appears to be upstream publication metadata rather than
a description of this repackaged GPX container (its “compact JSON” sentence
does not describe the local `.gpx` file), so the corridor definition and TOML
record are the clearer provenance sources.

An independent offline measurement of the pinned GPX in this workspace gives
about **329.0 km** (6,874 points in 94 connected fragments). The upstream trail
record reports 335.8 km for the OSM relation and the published trail length is
about 340 km. This does not affect corridor buffering materially, but it must be
reconciled before producing a production included route or route elevation
profile; the GPX may have been simplified during export.

Elevation is acquired from the public Mapzen Terrarium terrain-tile endpoint
already used by the existing regional builders. Generated artifacts carry the
same attribution string as the proven contour pipeline: `Elevation data © USGS
3DEP / Mapzen Terrarium`. No wilderness, national-park, or other agency
boundary dataset has been acquired yet; boundary cartography richness is an
open design question below.

## Validation contract

`validate_jmt_corridor_pack.py` intentionally differs from the rectangular
`validate_coverage_parity.py` gate. For a corridor pack, PMTiles header bounds
may shrink inside the manifest coverage envelope because empty corner tiles do
not exist. The new gate checks what matters:

1. footprint polygon count <= 64 and ring vertices <= 12,000;
2. every footprint vertex is inside `manifest.coverage` and the coverage object
   matches the polygon envelope;
3. all artifact sizes/SHA-256 values match the manifest;
4. every terrain/contour tile intersects the corridor polygon (no wholly
   outside tiles);
5. base/terrain/contour tiles exist at sampled points along the ordered JMT
   centerline;
6. graph/places SQLite files pass structural checks;
7. elevation lookups succeed at representative centerline probes.

Run it directly after assembly if needed:

```sh
python3 jmt-thru-hike/scripts/validate_jmt_corridor_pack.py \
  --pack-dir build/jmt-thru-hike/pack \
  --footprint build/jmt-thru-hike/corridor/jmt-corridor-footprint-8km.geojson \
  --centerline build/jmt-thru-hike/route-audit/jmt-ordered-centerline.geojson
```

## Included-route position

`chain_jmt_route.py` creates only an ordered audit centerline. It deliberately
does not create a schema-v2 `routes.sqlite` because publication requires:

- final graph/elevation sibling checksums;
- elevation profile generation and validation;
- route metadata/revision decisions;
- editorial/source approval of the OSM-derived geometry;
- a decision on whether the Mount Whitney finish also includes the Whitney
  Portal exit line.

Custom route creation/loading does **not** require `routes.sqlite`; it uses the
standard routing graph, elevation artifact, and polygon coverage. The app
already treats `thru-hike` differently from `ultralight` and keeps route
support enabled.

## Open product/design questions

1. **Corridor half-width.** Default is 8 km. 6 km is meaningfully smaller but
   can clip common side trips; 10 km is safer but adds roughly 15–25% more
   valid terrain area and high-zoom tiles. Explicit access lines are preferable
   to widening the whole corridor just for resupply.
2. **Whitney Portal exit.** The official JMT ends at the Whitney summit, but
   most hikers still need the Whitney Portal descent. Recommend including that
   trail as explicit access geometry in the first usable pilot; needs user
   approval and pinned geometry.
3. **Resupply/bailout geometry.** Candidates needing line-by-line decisions:
   Reds Meadow/Devils Postpile/Mammoth, Vermilion Valley Resort/Lake Edison,
   Muir Trail Ranch/Florence Lake, Bishop Pass/South Lake, Kearsarge
   Pass/Onion Valley, Tuolumne services, and possibly Lone Pine/Independence
   road access. Do not include towns as large circular blobs.
4. **Happy Isles to Tuolumne.** The pinned official relation includes the
   Yosemite Valley start and the Tuolumne section. Keeping it is recommended
   for a truthful JMT pack even though it overlaps Yosemite coverage; removing
   it would be a product truncation, not a data problem.
5. **Terrain max zoom.** Current pilot uses z8–z12 like the existing standard
   packs. z13 terrain would roughly quadruple high-zoom terrain tile count and
   is not recommended before measuring z12 overzoom quality.
6. **Contour max zoom.** Current pilot uses z10–z14. z15 adds thousands of
   tiles and is not recommended for v1.
7. **Relief profile.** Assembly currently declares `hydro-v1` + `high-detail`,
   mirroring Yosemite's mountainous presentation. Compare against `balanced`
   after visual review.
8. **Vertex budget.** The corridor builder starts with 25 m simplification and
   doubles tolerance only if the 12,000 ring-vertex app budget is exceeded.
   Inspect the generated plan before accepting the footprint.
9. **PMTiles header semantics.** Existing rectangular gates expect header
   bounds equal to coverage. Corridor archives may legitimately have smaller
   header envelopes. Validate with the polygon-aware gate and, if necessary,
   update the written coverage contract to state this explicitly.
10. **Contour build performance.** Correctness is prioritized by contouring the
    full rectangular processing mosaic and clipping vectors afterward. A later
    optimization can process source tiles/windows adaptively, but boundary-safe
    contour stitching must be designed carefully.
11. **Included JMT route.** Decide whether the first pack ships only custom
    route support or also a reviewed schema-v2 included route. The scaffold is
    ready for the audit geometry but intentionally does not publish it.
12. **Elevation artifact cost.** If `elevation.sqlite` lands near or above the
    high end of its estimate, evaluate a thru-hike-specific resolution,
    block-level sparse indexing, or eventual migration to terrain-RGB sampling
    only after app parity tests.
13. **Pinned GPX length audit.** The pinned file measures about 329.0 km while
    the upstream record says 335.8 km and public material says about 340 km.
    Determine whether this is export simplification, relation drift, or missing
    geometry before approving any schema-v2 included route.

## Safety constraints preserved

- Everything is namespaced under `data-pipeline/jmt-thru-hike/`.
- No files in `web/`, `Tests/`, or `TrailMap/` were modified.
- No network download is implicit in offline validation; fetch scripts are
  explicit steps.
- No commit was made.
