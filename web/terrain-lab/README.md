# TrailMap Terrain Lab

An isolated fork of the web planner for comparing close-zoom hillshade, previewing 3D, and testing the next route-editing model. It shares the parent app's styles, glyphs, elevation helper, routing helper, and existing PMTiles served at `/pack/`, but uses separate `trailmap.terrainLab.*` browser storage. The route-editing prototype is confined to Terrain Lab: it has **not** been promoted to the main web planner or the iPhone app.

From the workspace root, run `python3 scripts/serve-tahoe-web.py --port 4174` if the pack server is not already running, then open `http://127.0.0.1:4174/terrain-lab/` (use the actual port if different).

## Browser A/B comparison

1. From the workspace root, run `python3 scripts/serve-tahoe-web.py --port 4174` (or `py -3 scripts/serve-tahoe-web.py --port 4174` on Windows with the Python launcher).
2. Open <http://127.0.0.1:4174/terrain-lab/compare.html>, or follow **Open Terrain Lab A/B comparison** from Terrain Lab. Use HTTP, not `file://`.
3. Choose Tahoe or Glacier in A to frame both panels, then pan, zoom, or rotate either panel. Set shared pitch and per-panel CSS pixel dimensions. The mesh can be enabled independently in A and B; enable both for a 3D-to-3D comparison. A always uses the balanced hillshade fade. In B, turn off **Use Lab default hillshade** to test a constant intensity from 0 to 1. `null` in JSON means use the Lab hillshade, not zero.
4. Use **Export JSON** to copy the schema version 1 snapshot from the text box, or paste it there and use **Import JSON**. A snapshot carries both variants (including mesh settings and B's optional `artifactSet: "candidate"` slot), one logical camera and one viewport size shared by the two iframes. Old snapshots without the slot use the shared pack. Invalid snapshots leave the comparison unchanged.

Both panels use the actual Terrain Lab renderer with route editing, route/pin overlays, and layer preference controls removed; labels and topo lines are on. A tilted camera is still flat ground when the mesh is off. Selecting a different region in B does not change the shared camera; **Frame B region** moves both cameras and may leave A outside its pack coverage. Large viewports or small browser windows require horizontal scrolling rather than shrinking the map.

### Optional local candidate artifacts in B

Start the loopback server with `python3 scripts/serve-tahoe-web.py --port 4174 --compare-pack "<generated pack folder>"`, then set B's **Render artifacts** to **Local candidate pack**. A stays on the shared `/pack/` artifacts. The candidate folder must contain the same region's three compatible render archives: Tahoe uses `base.pmtiles`, `terrain.pmtiles`, `contours.pmtiles`; Glacier uses `glacier-national-park-base.pmtiles`, `glacier-terrain.pmtiles`, `glacier-contours.pmtiles`. Missing or incompatible candidate archives can leave B incomplete or blank; the server does not fall back to shared artifacts. Reload the comparison after rebuilding files in place.

This replaces only the base, terrain (hillshade and mesh), and contour PMTiles in B; routing, catalogs, glyphs, and styles do not come from the candidate slot. The browser uses the same-origin `/compare-pack/` slot, never arbitrary web URLs. JSON records the slot label, not the folder or any artifact version.

This is a **web baseline**, not a pixel reference for the iPhone app. CSS viewport dimensions do not emulate iOS device scale, fonts, GPU, gestures, or the native renderer. The Lab still uses its normal CDN dependencies. The iOS loader continues to read installed artifacts; match the generated and installed artifact versions manually before comparing web and iPhone. Snapshots reproduce settings and camera, not tiles, app/pack versions, or screenshots. No shipping styles or packs are changed.

### Staged Washington Ultralight full vs no terrain

`ultralight-no-terrain` is a compare-only style arm for testing whether the existing ultralight visual language can remain legible when hillshade and the terrain mesh are absent. It intentionally stays close to Field Atlas Pro instead of using a global saturation or brightness treatment:

- **Before:** Field Atlas Pro carries terrain meaning primarily through hillshade, with contour, trail, road, water, and label styling layered over that relief.
- **After:** the candidate hides hillshade and clears any live mesh, then makes the same meaning explicit: darker/thicker index contours and contour labels where contour tiles exist, clearer water fills/rivers and muted landcover material fills, dashed hiking trails distinct from longer-dashed tracks, a motorway/trunk/primary casing-core-label hierarchy from z5, protected-area boundary emphasis where a `boundary` source layer exists, and earlier place/peak/water/major-road labels. The z5-z11 availability schedule is data-independent but intentionally compatible with the Washington ultralight profile's motorway/trunk, primary, river, water, landcover, settlement, and peak minzooms.

Run `python scripts/serve-tahoe-web.py --port 4174` from the repository root, then open [Washington Ultralight A/B](http://127.0.0.1:4174/terrain-lab/compare.html?guided=washington-ultralight). Use an already-running compatible loopback server if present. No `--pack` or `--compare-pack` overrides are needed. The server uses the unpacked, locally staged variants:

| Panel | Region ID | Pack directory under `data-pipeline/build/washington-ultralight/` |
| --- | --- | --- |
| A · Field Atlas Pro | `washington-ultralight` | `recovery-local-1/pack` |
| B · Ultralight no terrain | `washington-ultralight-no-terrain` | `ab-no-terrain-v1/pack` |

The guided comparison starts statewide at `[-120.8825, 47.273]`, z5.4, pitch 0, then visits Seattle / Puget Sound and Mount Rainier / Paradise. Both panels use the same linked camera. B loads its own staged base and contour PMTiles but has no DEM source, hillshade layer, or 3D mesh. A starts with hillshade and a flat camera; enable its mesh separately under **Manual lab controls**. Choose **Washington Ultralight** in the A selector to reopen the pair, or use **Export JSON** to save its exact settings. If either pack is missing, the Washington guide reports it as unavailable; it does not fall back to another region.

`/api/v1/terrain-lab/washington` reports the two local revisions, a shared camera and the matching exact footprint from the staged coverage files. Washington's DEM mask uses that polygon; legacy pilot rectangles are hidden for both Washington variants. The base archives do not declare a `boundary` source layer, so the comparison draws no substitute state or protected-area line. `/terrain-lab-pack/` supports byte ranges for named render artifacts in the two fixed staged pack directories. It does not expose the staged SQLite databases, directory listings, or arbitrary filesystem paths.

Run `python -m unittest Tests.test_terrain_lab_washington` to check the real staged configuration, PMTiles range responses, and restricted paths. Set `TERRAIN_LAB_TEST_ORIGIN` to a running loopback server to test that instance.

#### Optional Tahoe style-only control

The snapshot below tests the theme on Tahoe without requiring the Washington stages. It hides Tahoe's DEM for the B rendering but does not compare installed pack contents or represent Washington. Paste it into **Comparison JSON** and choose **Import JSON**.

```json
{
  "schemaVersion": 1,
  "viewport": {"width": 460, "height": 420},
  "camera": {"center": [-120.18, 38.93], "zoom": 8.8, "bearing": 0, "pitch": 0},
  "variants": {
    "a": {"region": "tahoe", "terrain": false, "hillshadeIntensity": null, "mapStyle": "field-atlas-pro"},
    "b": {"region": "tahoe", "terrain": false, "hillshadeIntensity": 0, "mapStyle": "ultralight-no-terrain"}
  }
}
```

The protocol rejects `ultralight-no-terrain` messages or snapshots that enable the mesh or use any hillshade intensity other than explicit zero. This keeps the wire state aligned with the no-DEM arm (`null` would mean the Lab's default relief ramp). The style also calls `setTerrain(null)` defensively when applied. For a dark Classic-derived control, replace A's `mapStyle` with `classic-optimized`; Field Atlas Pro is the cleaner first comparison because it shares the candidate's light-map visual language.

The Lab is a visual test, not a pack-size measurement or native pixel baseline. Contour availability still depends on each region's vector contour tiles.

Run the comparison and route-editor regressions with:

```powershell
& 'C:\Program Files\nodejs\node.exe' --test Tests/terrain-lab-ab.cjs Tests/terrain-lab-route-editor.cjs
```

## Route-editing prototype

- Each route is one continuous route. The user-facing segment workflow is removed; the internal/exported v1 shape still contains exactly one compatibility segment. On first launch, stored Terrain Lab multi-segment routes are flattened in order, duplicate junction points are collapsed, hidden segments and deliberate gaps are not preserved as separate workflow state, and point ids formerly shared within or across routes become independent copies.
- There is no crosshair. Double-click or double-tap the map to add a point, or use **Point** and then double-click/double-tap. Points are always independent; clicking or double-clicking near another route never reuses its point.
- **Magnet** follows the bundled trail/road network where possible. **Line** makes a straight connector. The rail toggle applies only to the next leg you append; existing legs keep their stored mode and are never globally rewritten. Missing legacy modes are treated as Magnet.
- **Undo** is snapshot-based for edits to the active route: add, move, delete, clear, route-name, point-name, coordinate, and color edits. It keeps up to 100 snapshots per route and does not implement redo.
- Select a point from its row or map marker to edit it in one place. The editor supports name, incoming-leg color, validated latitude/longitude entry, copy coordinates, Move, Delete, and Close. Dragging a marker still moves only that point in its owning route.
- A point's color is the color of the leg incoming to that point, matching iPhone semantics. New points inherit the previous point's color. Marker, list, map-line, and elevation-profile colors update immediately when a color changes; geometry is not recomputed for a color-only edit.
- TrailMap JSON export keeps the v1 one-segment compatibility shape and includes point colors, `draftLegModes`, and per-leg `routingMode` in `localLegs` so iPhone import can understand the intended mode. GPX and elevation export behavior are unchanged.

## Camera, terrain, and layers

- Use the **Rotate left** (↶) and **Rotate right** (↷) buttons next to the compass to turn the camera in 15° steps in 2D or 3D; the compass resets to north-up without locking further rotation. In 3D terrain preview you can also rotate with right-drag (or Ctrl-drag) and two-finger touch rotation. Use **Move map** for panning and framing the selected region. **Route editor** collapses the editor for a larger map.
- Open **Layers** and switch **Smooth close-zoom hillshade** off and on at the same camera position. It is on by default: hillshade intensity ramps from 0.45 to 0.07 over Glacier z12-15 and Tahoe z13-16. Topo lines are independent. This only hides coarse shading; it does not add elevation samples.
- Enable **3D terrain preview** and use the **Tilt** slider or touch pitch. It uses the active region's existing Terrarium source at 1x height. Region switches, waypoint/pin placement, and map export return to 2D; double-click does not place points in 3D. Waypoint markers cannot be dragged while the 3D mesh is active.
- Compare Logan Pass and a Tahoe ridge at overview and close zoom. Inspect the Glacier edge both flat and tilted. The visual hillshade mask does not clip the actual 3D mesh; do not treat this experimental view as a production boundary fix.

## Offline routing behavior

Terrain Lab loads the same bundled routing graphs for Tahoe and Glacier as the main planner. Routing does not use live Overpass requests. Magnet points snap to nearby graph edges within 250 m; when either endpoint cannot snap or no connected network path exists, that leg remains dashed. For a routed Magnet leg, the solid line is the snapped network portion and short dashed connectors show the requested endpoints honestly. A user-selected Line leg is dashed intentionally rather than treated as a routing failure.

## Close-up relief experiment

Use this quick comparison workflow at the same camera position:

1. Turn **Smooth close-zoom hillshade** off for the original appearance baseline.
2. Turn it on and compare **Close-up relief** styles. The select is disabled while the checkbox is off because the checkbox restores the original rendering.
3. Compare a steep close-up area with topo lines on, then switch regions and repeat. Region changes intentionally leave 3D mode.

Approximate close-zoom intensity curves:

- **Balanced fade:** hillshade intensity ramps from 0.45 to 0.07 over Glacier z12-15 and Tahoe z13-16.
- **Soft contrast:** intensity ramps from 0.45 to 0.20 over the same intervals, while the highlight color also shifts from `#f4efe4` toward `#898780`.
- **Contours first:** intensity ramps from 0.45 to 0 over the first two zooms after each fade start, approximately Glacier z12-14 and Tahoe z13-15, leaving contour lines dominant at close zoom.

These are display ramps only. They do not add elevation samples or recover detail absent from the source survey. Stronger filtering cannot recover actual elevation detail.

The existing Glacier z13 build adds 598 tiles and 65.6 MB of PNG payload before archive overhead, compared with the shipped 26.4 MB z8-12 PMTiles. Tile sample spacing near Glacier's center drops from about 25 m to 13 m, but that is not a claim about the underlying survey resolution.

A smaller optional high-detail area remains a field-test candidate and is not shipped. The current experiment therefore compares shading treatments using the existing archives rather than adding a regional z13 download.

## 3D boundary reminder

The 3D preview uses the active region's existing Terrarium source at 1x height. The visual hillshade mask does not clip the actual 3D mesh, and the mesh can still expose the padded tile edge. Inspect Glacier's edge flat and tilted only as an experiment; do not treat this view as a production boundary fix.
