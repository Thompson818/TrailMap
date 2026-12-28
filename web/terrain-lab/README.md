# TrailMap Terrain Lab

An isolated fork of the web planner for comparing close-zoom hillshade, previewing 3D, and testing the next route-editing model. It shares the parent app's styles, glyphs, elevation helper, routing helper, and existing PMTiles served at `/pack/`, but uses separate `trailmap.terrainLab.*` browser storage. The route-editing prototype is confined to Terrain Lab: it has **not** been promoted to the main web planner or the iPhone app.

From the workspace root, run `python3 scripts/serve-tahoe-web.py --port 4174` if the pack server is not already running, then open `http://127.0.0.1:4174/terrain-lab/` (use the actual port if different).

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
