# TrailMap Label Hierarchy, Zoom Fading & Hydrography Visualization Plan

**Status:** Recommended design & implementation plan for SWE-2.  
**Scope:** Both **iOS (`TrailMap/TileMapSurface.swift`)** and **Web (`web/app.js`)**, plus upstream tile-tag additions in the data pipeline.  
**Related docs:** [Compact PMTiles Architecture](TrailMap-Compact-PMTiles-GitHub-Architecture.md), [US Scaling Architecture](TrailMap-US-Scaling-Architecture.md), [PMTiles Implementation Log](TrailMap-PMTiles-Implementation-Log.md).

---

## 1. Current Bugs & Gaps Found in the Workspace

Inspecting [TileMapSurface.swift](../TrailMap/TileMapSurface.swift), [web/app.js](../web/app.js), [build_tahoe_pmtiles.py](../data-pipeline/build_tahoe_pmtiles.py), and the live metadata of `TrailMap/TahoeDevelopment/base.pmtiles` uncovered **five concrete issues** causing flat hierarchy, missing region names, and poor zoom progression:

| # | Issue | Evidence in Current Repo | Impact |
| --- | --- | --- | --- |
| 1 | **No boundary/wilderness labels & Wilderness dropped from PAD-US** | `TileMapSurface.swift` has `boundary-fill`/`boundary-line` only (no symbol layer). `PADUS_QUERY` in `build_tahoe_pmtiles.py` filters strictly to `NP`, `NF`, `SP`, and `BLM` — excluding **`Des_Tp='WILD'`** (Designated Wilderness). | **"Desolation Wilderness"** doesn't appear at any zoom level. |
| 2 | **`symbol-sort-key` on lakes is inverted** | `water-area-labels` uses `["coalesce", ["get", "label_rank"], 999999]` where `label_rank` stores **raw area** (`1,000,000` for Lake Tahoe down to `~19,000` for small ponds). MapLibre places **lower** sort keys first! | Small ponds outrank Lake Tahoe during label collisions. |
| 3 | **All waterways & streams share one style** | `water-line` and `water-line-labels` lump `river`, perennial `stream`, `intermittent=yes` `stream`, and `canal` into identical opacity/zoom rules. | Creeks clutter mid-zooms identically to major rivers; intermittent streams aren't dashed. |
| 4 | **One flat `place-labels` layer (and key hiking POIs excluded)** | `place-labels` filters out `trailhead`, `campsite`, `spring`, and `viewpoint`, even though they exist in `base.pmtiles`. Ranges, peaks, saddles, and neighborhoods share one zoom ramp and size. | No progressive reveal from region → mountain/valley → trailhead/camp; key trail POIs invisible. |
| 5 | **One flat `transportation-labels` layer** | No `symbol-sort-key`, no `text-keep-upright`, no `text-max-angle`, no separation of scenic trails (`PCT`, `TRT`), local trails, USFS `ref` numbers (`16E01`, etc. already present in tiles!), highways, and residential streets. | Cluttered/upside-down trail names and street names competing with major hiking trails. |

---

## 2. How Leading Mapping Tools Handle Multi-Tier Labels & Fading

| Tool | Multi-Tier Label Pattern | Visual & Fade Behavior | Hydrology & Trail Treatment |
| --- | --- | --- | --- |
| **CalTopo** | Wilderness/Park → Forest/BLM → Range/Peak (with `ele`) → Named Lakes/Rivers → Trail Names + **USFS Trail Numbers (`#16E01`)** → Springs/Camps/Creeks | Drops minor features aggressively when zoomed out; uses distinct uppercase/tracked region text and muted colors so labels never fight your drawn route. | Perennial streams = solid blue; intermittent = dashed; creeks only appear at close topo zooms (`z13–14+`). |
| **Gaia GPS** | Vector thinning + polygon area ranking for parks/wilderness and lakes. | Smooth opacity fade-ins per tier; caps total visible labels via collision priority so trail junctions stay readable. | Major rivers labeled early along curved linework; minor tributaries hidden until trail zoom. |
| **Apple Maps** | Strict **5–6 zoom tiers** with dynamic Metal collision cross-fades (~300 ms). Large region labels **fade out** once you zoom deep into street/trail detail so they don't obscure foreground labels. | Generous `text-padding`, crisp halos, subtle weight/size jumps between tiers (`Bold` major → `Medium` mid → `Regular` minor). | Color-coded land tints + wide-spaced muted water names. |
| **Google Maps** | Aggressive priority ranking (`symbol-sort-key` equivalent); only top-ranked lakes/peaks/parks show at regional zoom; POIs fade in incrementally. | Continuous zoom interpolation for line widths and opacity; avoids sudden "pop-in" by starting opacity at `0` one zoom level before full visibility. | Major waterbodies and rivers persist across zooms; tiny creeks fade in very late. |

### Key MapLibre Mechanics (Use Both Together)
1. **Smooth zoom opacity ramps (`interpolate`):** Never turn a layer on at full opacity at `minzoom`. Start opacity at `0` at `minzoom` and ramp to target opacity over **1–2 zoom levels** (`z7: 0 → z8.5: 0.9`).
2. **Fade-OUT for broad regions:** Big region labels (*Desolation Wilderness*, *Eldorado National Forest*, *Sierra Nevada*) should **fade back out** when zoomed deep into trail level (`z13 → z14.5: 0`) so they never sit across a trail junction you're routing.
3. **Collision cross-fading (`fadeDuration`):** MapLibre automatically fades colliding labels over `transition.duration` (set **300–400 ms** on the style root: `"transition": {"duration": 350, "delay": 0}`).
4. **Priority ordering (`symbol-sort-key`):** Lower numeric value = placed first (wins collisions). Use ascending tier integers (`1` = Wilderness/Park, `2` = Major Lake, `3` = Peak, …, `50` = small creek / residential road).
5. **Layer stacking order:** In MapLibre, **later symbol layers have higher collision priority** (Wait — verify per MapLibre version: keep high-priority layers drawn last or use consistent `symbol-sort-key` across tiers).

---

## 3. Complete Multi-Tier Label & Feature Zoom Matrix

Scale reference at Sierra latitudes (~39°N, 512 px vector tiles):  
`z6–7` ≈ state/regional · `z8–9` ≈ basin/park overview (~2–5 mi/in) · `z10–11` ≈ trail planning (~1–2 mi/in) · `z12–13` ≈ hike detail · `z14–16` ≈ trailhead/junction zoom.

### 3.1. Region, Boundary & Land Labels (Point Centroids!)

> **Critical:** Emit **one representative point (`ST_PointOnSurface` / pole-of-inaccessibility)** per polygon into a `boundary_label` (or `label_point`) layer—do **not** label raw polygon geometries directly, or MapLibre repeats "Eldorado National Forest" inside every tile shard!

| Tier | Feature Examples | Fade-IN → Hold → Fade-OUT (Opacity) | `minzoom`–`maxzoom` | Style (Dark Topo Theme) | Priority |
| --- | --- | --- | --- | --- | --- |
| **R1 · Major Park / Forest** | *Eldorado National Forest*, *Lake Tahoe Basin* | `z6:0 → z7.5:0.85 → z11:0.85 → z13:0` | `6–13` | Uppercase, `Noto Sans Bold`, tracked (`0.22`), `12→16 px`, `#8fb89d` (NF) / `#d89688` (NP) | `5` |
| **R2 · Wilderness / State Park** | ***Desolation Wilderness***, *D.L. Bliss State Park* | `z7:0 → z8.5:0.95 → z12.5:0.95 → z14.5:0` | `7–14.5` | Uppercase, `Noto Sans Bold`, tracked (`0.18`), `11→15 px`, `#e2b678` (Wilderness/SP) | `8` |
| **R3 · Ranges & Basins** | *Crystal Range*, *Sierra Nevada*, *Desolation Valley* | `z8:0 → z9.5:0.8 → z12.5:0.8 → z14:0` | `8–14` | Uppercase, `Noto Sans Regular`, tracked (`0.20`), `10→13 px`, `#cfc8b8` | `12` |

*Style note:* **Border lines** stay subtle at low zooms and fade stronger as you zoom in (`z6: 0.25 → z10: 0.7 → z14: 0.85`), with a distinct heavier dash/color for Wilderness boundaries (e.g., `#e2b678` or CalTopo-style double tint).

### 3.2. Hydrography: Lakes, Reservoirs, Rivers & Streams

**Fix `label_rank` upstream** (or invert it in the style until rebuilt): compute an **ascending integer `water_tier`** (`1` = huge lake ≥ 5 km², `2` = medium ≥ 0.5 km², `3` = small ≥ 0.05 km², `4` = alpine tarn/pond < 0.05 km²).

| Feature | Line / Fill Fade | Label Fade-IN | `minzoom` | Style |
| --- | --- | --- | --- | --- |
| **Tier 1 Lakes** (*Lake Tahoe*) | Fill `z5:0.35 → z8:0.65` | `z6:0 → z7.5:1.0` | `6` | `Noto Sans Italic`, `12→16 px`, `#9fc8dc`, tracked `0.08`, sort `2` |
| **Tier 2 Lakes** (*Fallen Leaf, Lake Aloha, Loon Lake*) | Fill `z8:0.25 → z10:0.65` | `z9:0 → z10.5:0.95` | `9` | `Noto Sans Italic`, `10→13 px`, `#9fc8dc`, sort `10` |
| **Tier 3–4 Ponds & Tarns** (*Gilmore, Heather, Grouse*) | Fill `z10:0 → z12:0.60` | `z11.5:0 → z13:0.90` | `11.5` | `Noto Sans Italic`, `9→11 px`, `#9fc8dc`, sort `20` |
| **Major Rivers** (`waterway=river`) | Line `z8:0 → z9.5:0.75` (`w: 0.8→2.6`) | `z9:0 → z10.5:0.90` | `9` | Curved `symbol-placement: line`, `spacing: 380`, `Noto Sans Italic`, `#8ec2dc`, sort `14` |
| **Perennial Streams** (`waterway=stream`, `intermittent!=yes`) | Line `z11:0 → z12.5:0.60` (`w: 0.6→1.5`) | `z12.5:0 → z14:0.85` | `12.5` | Curved line, solid stroke, `9→11 px`, `#7fb2cc`, sort `30` |
| **Intermittent Streams / Canals** (`intermittent=yes`) | Line `z12.5:0 → z14:0.45`, **dashed `[3, 2]`** | `z13.5:0 → z14.5:0.70` | `13.5` | Dashed blue-slate line; faint smaller label only when zoomed in, sort `45` |

### 3.3. Landforms, Peaks & Trail POIs (`place`)

| Tier | `kind` | Fade-IN | `minzoom` | Label Format & Icon | Priority |
| --- | --- | --- | --- | --- | --- |
| **P1 · Towns / Major Places** | `place` (town/village) | `z7:0 → z8.5:0.95` | `7` | `Noto Sans Medium`, `11→14 px`, dot halo | `6` |
| **P2 · Peaks** (*Mt. Tallac, Pyramid Peak*) | `peak` | `z9.5:0 → z11:0.95` | `9.5` | Triangle glyph + `Name` (`\n9,735 ft` at `z11.5+`, unit-aware!) | `15` |
| **P3 · Ridges, Valleys, Flats, Saddles** | `ridge`, `valley`, `flat`, `basin`, `saddle` | `z11:0 → z12.5:0.85` | `11` | `Noto Sans Regular`, subtle muted cream `#dfd9ca` | `25` |
| **P4 · Trailheads & Campgrounds** | `trailhead`, `campsite` | `z11.5:0 → z13:0.95` | `11.5` | Tiny SF/sprite icon + name (`10→11 px`, `#f0e4ce`) | `18` |
| **P5 · Water Sources, Viewpoints, Toilets** | `spring`, `viewpoint`, `toilet` | `z13:0 → z14:0.90` | `13` | Tiny icon + name (`9→10.5 px`) | `35` |

### 3.4. Trail Names, Trail Numbers & Roads (`transportation`)

Make trail names **crisp, readable, upright, and hierarchical** — never upside-down or duplicated every 50 pixels!

| Tier | Features | Line Fade & Width | Label Fade-IN | `minzoom` | Label Format |
| --- | --- | --- | --- | --- | --- |
| **T1 · Major Scenic / Thru-Trails** (*PCT, Tahoe Rim Trail*) | `network=nwn/rwn` or curated major names (or `route=hiking` relation!) | `z8.5:0 → z10:0.95` (`w: 1.3→3.2`) | `z10:0 → z11.5:1.0` | `10` | `Noto Sans Bold`, `#ecd8b2`, `spacing: 450`, `max-angle: 35`, `keep-upright: true`, sort `11` |
| **T2 · Named Primary Trails** (*Rubicon Trail, Glen Alpine, Velma Lakes*) | `highway=path, footway, track, bridleway` with `name` | `z10:0 → z11.5:0.95` (`w: 1.0→2.6`) | `z11.5:0 → z13:0.92` | `11.5` | `name` (or `name · ref` at `z13.5+`), `Noto Sans Regular`, `#e4d4b8`, `spacing: 380`, `max-angle: 30`, sort `22` |
| **T3 · Unnamed Trails w/ USFS `ref`** | `ref` present (e.g., `16E01`), no `name` | Same as T2 | `z12.5:0 → z14:0.85` | `12.5` | Compact pill/label `["get", "ref"]` (CalTopo style!), `9.5 px`, sort `32` |
| **T4 · Major Access Roads** | `primary`, `secondary`, `tertiary` | `z8:0 → z9.5:0.85` (`w: 0.7→2.8`) | `z10.5:0 → z12:0.85` | `10.5` | `#c8c3b8`, `spacing: 400`, sort `24` |
| **T5 · Minor / Service Roads** | `unclassified`, `residential`, `service` | `z11.5:0 → z13:0.75` (`w: 0.5→1.8`) | `z13.5:0 → z14.5:0.75` | `13.5` | `#aba69c`, `9→10.5 px`, sort `48` |

*Trail readability rule:* Keep **trails distinctly brown/amber (`#a3804f`)** with subtle dark casing, **roads cool gray (`#8f8a80`)**, and **user routes bright palette hues** so active routes always pop off the background. Also ensure `symbol-placement: "line"`, `text-rotation-alignment: "map"`, `text-keep-upright: true`, `text-max-angle: 35`, and **coalescing/merging adjacent OSM trail way segments with identical `name`** upstream in Planetiler (or `tippecanoe --coalesce-densest-as-needed`) so short segments don't prevent long trail names from fitting!

### 3.5. Contour Lines & Labels (Optional Toggle)

- **Index contours (100 m / 500 ft):** Fade `z10: 0 → z11.5: 0.40 → z13.5: 0.65`, width `1.1–1.25 px`. Labels fade `z11.5: 0 → z13: 0.70`, `spacing: 420`.
- **Minor contours (20 m / 100 ft):** Fade `z12: 0 → z13.5: 0.32 → z15: 0.45`, width `0.55 px`. No labels.
- **Unit-aware labels:** Format from `elevation_m` according to the user's Imperial/Metric setting (`ft` vs `m`) when compiling the style JSON.

---

## 4. Exact Pipeline & Asset Changes Needed

### 4.1. Data Pipeline (`base.pmtiles` — for Planetiler & Tahoe Rebuild)
1. **Include Wilderness & National Recreation Areas in PAD-US query:**
   Add `Des_Tp='WILD'` (Designated Wilderness — brings in **Desolation Wilderness**, **Granite Chief Wilderness**, etc.!), plus `'NM'`, `'NCA'`, `'NRA'`, `'WMA'`, and OSM `boundary=protected_area` / `leisure=nature_reserve` polygons.
2. **Emit representative polygon label points (`label_point` or `boundary_label` layer):**
   For every `boundary` polygon and major `water` polygon, compute a single interior point (`point-on-surface` / centroid) with `name`, `kind`, `agency`, `designation`, `area_m2`, and **`tier` (1–4 ascending)**.
3. **Fix water ranking:**
   Replace raw `label_rank` area sorting with ascending integer `water_tier` (or in the style expression immediately, use `["-", 0, ["coalesce", ["get", "label_rank"], 0]]` so Lake Tahoe gets the *lowest* sort key and wins collisions!).
4. **Capture hiking route relations & trail tiers:**
   In the custom **Planetiler** profile (per [TrailMap-US-Scaling-Architecture.md](TrailMap-US-Scaling-Architecture.md)):
   - Parse OSM `type=route` + `route=hiking` relations (`network=nwn`/`rwn`/`lwn`) to tag `trail_tier` (`1` = National Scenic like PCT/AT, `2` = Regional like Tahoe Rim Trail, `3` = Local named trail, `4` = USFS ref-only).
   - Merge contiguous trail segments sharing the same `name`/`ref` so MapLibre can curve long trail names cleanly.
5. **Normalize `peak` elevation (`ele_m` numeric):**
   Parse string `ele` into numeric meters so the style can cleanly format ft/m without failing on bad strings.

### 4.2. Bundled Fonts (Tiny, High Visual Impact)
Right now only `Noto Sans Regular` (~280 KB) is bundled for glyphs. Add two more PBF font stacks once into the app bundle (and web `Fonts/`):
- `Noto Sans Bold` (~280 KB) — major parks, wilderness areas, scenic trails, towns
- `Noto Sans Italic` (~280 KB) — lakes, rivers, creeks, streams (instant cartographic recognition!)

Total added app size: **~560 KB once** (reused by every region in the US!).

### 4.3. Shared Style JSON (`styles/trailmap-topo-v1.json`)
Stop maintaining two hand-copied style definitions in `TileMapSurface.swift` and `web/app.js`.
- Extract **one canonical style template JSON** (with placeholders for `baseURL`, `terrainURL`, `contoursURL`, `glyphsURL`, `units`) used by **both iOS and web**.
- Add root `"transition": { "duration": 350, "delay": 0 }` for smooth collision cross-fading.
- Implement the exact zoom opacity ramps, fade-outs, `symbol-sort-key`, `text-letter-spacing`, `text-keep-upright`, `text-max-angle`, and `intermittent` dashed streams defined in Section 3.

---

## 5. Phased Implementation Plan for SWE-2

| Phase | Scope | Verification Gate |
| --- | --- | --- |
| **1 · Zero-rebuild style fixes (Immediate — iOS + Web)** | In [TileMapSurface.swift](../TrailMap/TileMapSurface.swift) and [web/app.js](../web/app.js): fix inverted `water-area-labels` `symbol-sort-key` (`["-", 0, area]`), split `water-line` into `river` / perennial `stream` / dashed `intermittent`, split `place-labels` into P1–P5 (enabling `trailhead`/`campsite`/`spring`/`viewpoint`!), split `transportation-labels` into T1–T5 with `text-keep-upright`, `text-max-angle: 35`, `ref` fallback, and smooth fade ramps + root `transition: 350 ms`. | Lake Tahoe beats small ponds at `z7–9`; trailheads & campsites appear at `z12+`; intermittent streams render dashed; trail names stay upright and readable with no abrupt pop-in. |
| **2 · Add Wilderness & Region Labels (`Desolation Wilderness`)** | Update PAD-US filter to include `Des_Tp='WILD'` (and `NM`/`NCA`/`NRA`), emit one centroid point per polygon (`boundary_label`), add R1–R3 uppercase tracked label layers with **fade-OUT** at `z13–14.5`. Include `Noto Sans Bold` + `Noto Sans Italic` PBFs (~560 KB total). | Zoomed out over Tahoe (`z8–11`), **DESOLATION WILDERNESS** and **ELDORADO NATIONAL FOREST** appear cleanly; zooming into Glen Alpine (`z14+`), they fade out so trails/junctions stay unobstructed. |
| **3 · Shared Style Template (iOS + Web Parity)** | Move style JSON into a single shared resource template (`styles/trailmap-topo-v1.json`) loaded by both `TileMapSurface.swift` and `web/app.js` with unit-aware peak/contour labels (`ft` vs `m`). | Tahoe looks identical on iPhone and web at `z8`, `z10`, `z12`, and `z14`. |
| **4 · Custom Planetiler Trail-Tier Pipeline (CA → US)** | Add `route=hiking` relation parsing (`trail_tier`), `water_tier`, numeric `ele_m`, and line merging into the Planetiler profile from [TrailMap-US-Scaling-Architecture.md](TrailMap-US-Scaling-Architecture.md). | PCT / Tahoe Rim Trail persist clearly at `z10–11` with zero clutter from minor connector segments. |

---

## 6. Visual QA Checklist (Test on Real iPhone + Web)

Capture screenshots at **`z7`, `z9`, `z11`, `z13`, `z15`** centered on Desolation Wilderness / Glen Alpine:
- [ ] **`z7–9`:** *Lake Tahoe*, *Eldorado National Forest*, and *Desolation Wilderness* visible; **zero** minor pond/stream/street clutter.
- [ ] **`z10–11`:** *Fallen Leaf Lake*, *Lake Aloha*, major peaks (*Mt. Tallac* with elevation), major rivers, and scenic trails (*PCT*, *Tahoe Rim Trail*) fade in cleanly; tiny creeks still hidden.
- [ ] **`z12–13`:** Named trails, trailheads, campsites, alpine lakes (*Gilmore*, *Heather*), and perennial streams visible; *Desolation Wilderness* starting to fade out.
- [ ] **`z14–15`:** Region labels gone; intermittent streams dashed; USFS trail numbers (`ref`) fill in unnamed trails; zero overlapping/upside-down trail names; user's active route remains the highest-contrast element on screen.
- [ ] Smooth pan/zoom test on iPhone 15 Pro confirming collision cross-fades feel fluid (no flashing/popping labels).
