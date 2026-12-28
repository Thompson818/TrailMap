# TrailMap map and route editor UI

> Current route workflow: use [the Luna 6 redesign contract](TrailMap-Route-Workflow-Luna6.md), [active roadmap](TrailMap-Development-Roadmap.md), and [E2E cases](TrailMap-Route-Workflow-E2E.md). These supersede conflicting workflow and sequencing below.

The private web app is map-first. Keep the map visible while choosing layers, inspecting a boundary, editing a route or setting print bounds. Use the existing TrailMap family's charcoal, warm orange and off-white controls, with custom topographic cartography.

## 1. Screen layout

```text
Wide web layout
┌───────────────────────────────────────────────────────────────────────┐
│ TrailMap  California                 Layers   Plan route   Export PDF │
├─────────────────────────────────────────────────┬─────────────────────┤
│                                                 │ Route               │
│                                   Compass / +−  │ Route points        │
│                                                 │ A  Start            │
│         Topographic map and route              │ B  Via point        │
│         click terrain to inspect                │ C  Finish           │
│         click while planning to place a point   │ Undo     Save route │
│                                                 │ Distance    Gain    │
│                                                 │ Elevation profile   │
│ Scale                  Source credits           │    chart + cursor   │
└─────────────────────────────────────────────────┴─────────────────────┘

Compact web and native iPhone
┌─────────────────────────────┐
│ Explore             Layers  │
│                       ◇ +−  │
│     full-screen map         │
│           route             │
│ Scale         Source credits│
│ ┌─ collapsible sheet ─────┐ │
│ │ Route · Bike            │ │
│ │ Distance   Elevation    │ │
│ └─────────────────────────┘ │
│ Explore   Plan      Library │
└─────────────────────────────┘
```

- On desktop, fill the viewport. Defining the implementation target, use a 56 px top bar and a right panel about 340 px wide when needed. Collapse the right panel in Browse. With the panel open, adjust map padding so important points and the print preview are centered within the visible map. The reference layout is 1440×900.
- On web under about 800 px, use an overlay sheet with peek and expanded positions, visible close control, and scrollable contents. Keep map interaction available in the peek position. Use a compact toolbar with Layers, Plan and Export. The compact reference is 390×844 CSS px. The native app uses system safe areas and Explore, Plan and Library navigation. Explore and Plan share map state and show the correct route cues when switching.
- Place compass and zoom at the upper trailing map edge, with a visible scale and source attribution at the lower map edge. Keep them clear of the toolbar, sheet, viewport edges and phone home indicator. Respect touch and scroll gestures and avoid using fixed pixel positions on the physical screen.
- Use OS or system typography, an orange route with neutral outline, dark translucent or solid charcoal controls depending on contrast, and terrain labels in restrained neutrals. Show active selections with text or a checkmark. Use dashed segments and explicit labels for unknown access or manual geometry. Draw agency outlines thinner than route lines. Calibrate imagery style with a light and a dark test region.

## 2. Browse and inspect

The default opens on California with Topographic selected. If the user saved a valid camera, restore it. Pan, zoom, rotate and reset north. Clicking a visible feature opens a compact inspector with name, classification, source and date. When several land records overlap, show an ordered list and distinguish managed land, park/forest jurisdiction, and designations such as wilderness. Use current layer visibility to filter hit testing. An agency boundary should never claim that a particular trail is allowed. An empty map feature click closes the inspector in Browse.

Outside map coverage, keep the camera usable, show an in-map coverage hint and offer **Return to California**. If part of a layer fails, retain the working map and put a concise error and retry in Layers. The basic map should remain available while route or export services are unavailable.

## 3. Layers panel

1. **Basemap** is a radio choice for Topographic and, when available, Aerial imagery. Choose the base independently of overlays. Preserve camera, route and compatible overlay choices. Indicate when imagery is unavailable in the current area and allow switching to Topographic.
2. **Overlays** use labeled switches. Default to Trails, Contours, Hillshade, Water, Roads, and Labels on. Default to Agency trail inventory and Land Boundaries off to keep the starting view uncluttered. Treat these defaults as proposals subject to pilot visual review.
3. **Land Boundaries** expands to individually selectable BLM, National Park Service, National Forests and Grasslands, California State Parks, Regional and Local, Other Protected Lands, and Wilderness. The master switch disables fill, outlines, labels and feature inspection together. It restores the previous child selections when re-enabled. Show which children are enabled and provide each category's line/fill legend using pattern and text in addition to color.
4. Persist layer preferences across reload and between Plan and Browse. When a source is unsupported for a basemap, show the reason and retain the desired setting so it can return when compatible. Show source credits and dates for the visible map. PDF options show any layer excluded by its print capability.

## 4. Route editor

| State | Behavior |
| --- | --- |
| Empty | Map drag pans by default. Choose **Add point** to enter one-shot placement; the next map tap creates one point and returns to pan mode. |
| Draft | A route is a named saved journey containing ordered named segments. Each segment has a color from the TrailMap palette and its own point table. Segment rows show number/name/color and toggle visibility. Clicking/tapping a segment name or number hides/shows that segment's map geometry, point markers and elevation profile without deleting data or changing totals. Waypoint numbers follow one continuous creation order across all segments in a route. Clicking near a waypoint in another segment of the same route reuses its linked point ID and coordinate. Point rows have order, editable name, Move and Delete. Map markers show order and are draggable. **Move** enters a one-tap location selection. Panning never creates or moves a point. Double-click adds a point without zooming; Add point remains one-click option. Ordinary single map clicks are passive; Probe is explicit and includes coordinate copy. |
| Calculating | Show progress near the affected leg. Keep the last accepted route visible with a pending state. Cancel stale requests or ignore replies for earlier revisions. |
| Valid | Show per-segment and total distance, ascent/descent, and elevation chart. Use one cumulative distance axis across all segments: later segments start at the end distance of prior segments. Disconnected segment gaps are not connected or counted as fabricated distance. The chart has labeled axes, horizontal grid lines and a vertical pointer crosshair; hovering highlights the matching visible sample and map position. Cache profiles by normalized segment geometry and DEM source revision. A route can be saved, reopened and edited. Keyboard controls step between samples, and text summaries give an accessible equivalent. |
| No network connection | Draw a direct segment between the selected points when either point cannot snap to the available trail/road graph or the graph cannot connect them. Mark that geometry as direct/manual and distinguish it from snapped network geometry. |
| No path in graph | Keep the direct segment visible and show a concise explanation for the affected leg. Do not silently omit a waypoint or pretend that the direct segment follows a trail. |
| Elevation unavailable | Keep the usable route. Show missing chart samples as gaps and label estimates and partial totals. If the service fails, offer retry. |
| Saved/offline on iPhone | Show saved geometry and profile when packaged locally. Map layers and GPS remain available for downloaded coverage. Explain network availability when a fresh route calculation needs the API. |

On iPhone Create, the first screen is only a map chooser; selecting one opens a single full-screen map planner with one compact bottom editor. Map taps add points while drags pan; segment controls select a name and a TrailMap color, and point chips expose Move and Delete. Use the seven distinct preset colors Trail orange, River blue, Lake teal, Pine green, Wildflower, Sun gold, and Berry. The palette keeps orange as the app accent and separates other routes by hue. A separate pin row selects a predefined icon and places/deletes pins. Save stores the route and its segment geometry and pins in the phone Library. This GeoPDF path draws direct/manual legs and reports that trail snapping and elevation need an interactive pack. Keep the sheet short enough to preserve map context, and let it scroll on smaller phones.

Use a persistent **Metric / Imperial** preference for the map scale bar, route distance and elevation values. The waypoint order and route geometry are unit independent.

Export **TrailMap route JSON** for a full-fidelity route file, preserving all segments (including hidden ones), segment names/colors, control points, accepted GPS polylines, elevation samples and route-level pins. Include coordinates in elevation samples where present. Offer GPX as a compatibility option that exports accepted segment lines as tracks and named points as waypoints; label its lost styling/profile/pin fields. The versioned JSON contract is defined in the [implementation handoff](TrailMap-Implementation-Handoff.md#route-model-change-routes-contain-segments).

## 5. Export flow

Open Export from the toolbar, then drag the rectangle to move it or drag a corner to resize it. The move and resize controls also accept the arrow keys. Pan or zoom the map outside the rectangle to change the map under the selection. Choose Letter portrait or landscape. The selected area includes visible layers, route lines, and independent map pins in one geospatial PDF page with WGS 84 control points, a scale, a north arrow and source credits. Numbered editing waypoints stay on the web map. Print scale and editable extent fields are follow-up work.

Show queued/rendering, ready and failed states in the export panel. Provide **Download GeoPDF** only when the file is ready. Keep the editor state when the panel closes. Retry with the same request or adjust the bounds after failure. A later iPhone UI can save the result to Files or expose Share using system controls. Import into the existing TrailMap Library remains available.

## 6. Accessibility and design acceptance

- Label buttons, switches, chart controls, and dialog fields. Provide focus indicators and logical order. Escape closes an overlay and restores focus. Avoid trapping keyboard users inside map navigation. Provide button-based zoom and coordinate entry as equivalents to pointer-only interactions.
- Use at least 44×44 pt touch targets on iPhone and reserve comparable CSS space in compact web mode. Respect larger text, reduced motion, keyboard focus and safe-area insets. Use patterns, outlines and descriptions in addition to color.
- Review full-map Browse, open Layers with nested boundary filters, active route with chart and warning, PDF drawing/preview, and narrow viewport with expanded sheet. Review with topo and imagery against the same saved route. Capture desktop and mobile screenshots using fixture tiles and a frozen camera.
