# TrailMap Route Explorer architecture

Implementation branch note. Route Explorer is a discovery layer inside the user-facing **Map** tab. It is not a separate mode and is never exposed in Create.

## Eligibility and state machine

`ActiveMap` derives the effective state in `routeExplorerEffectiveState`:

- `off`: Create/preview, no eligible map context, an active route exists, or the per-map layer preference is disabled.
- `browsing`: ambient discovery lines, clustered start badges, and sparse shimmer are available.
- `previewing(routeID)`: one tapped route is highlighted; unrelated Explorer candidates are hidden.
- `choosingOverlap(routeIDs, previewRouteID)`: multiple routes from a line or start-badge hit are resolved in the bottom wheel/list; scrolling changes only the previewed route.

The stored layer preference is independent of transient interaction state. Selecting **Use This Route** calls the existing active-route selection path, writes `library.activeRouteID`, and therefore makes Explorer ineligible. Clearing the active route returns to `browsing` while preserving the prior per-map preference. Tapping empty map space cancels only the transient preview.

## Data flow

1. Custom candidates come from `library.routesOverlapping(map)`, preserving the existing ownership-scoping rules.
2. Included candidates come from schema-v2 `routes.sqlite` summaries. `IncludedRouteSummary` reads `start_lon/start_lat` directly, so start badges do not require geometry decoding.
3. Custom line extraction uses visible rendered line geometry only: saved geometry first, resolved local legs when present, then control-point fallback. Pins are excluded.
4. Viewport-intersecting included routes are geometry-loaded lazily through `IncludedRouteCatalogLoader.geometryRoutes`. This reads only `geometry_encoding/geometry_blob`; profile, warning, and provenance payloads remain on the full-detail committed-route path.
5. Loaded geometry is accumulated in `explorerDetails` and keyed by quantized camera center/scale plus visible included IDs. Decode work is detached and cancellation follows SwiftUI task lifetime.
6. `RouteExplorerEngine.renderModel` converts candidates, geometry, interaction state, center, meters/point, and motion policy into a renderer-neutral `RouteExplorerRenderModel`.
7. Renderers return `RouteExplorerTap` values. Central state resolution filters stale/duplicate IDs, uses one-route preview for a single hit, and opens overlap resolution for multiple hits.

## Clustering and overlap algorithms

Start badges use deterministic greedy density clustering in the pure engine:

- radius is `max(8 m, 36 × metersPerPoint)`, so consolidation grows linearly as the user zooms out;
- all map candidates are clustered independently of pan, then badges are viewport-filtered;
- each iteration chooses the unassigned start with the most unassigned neighbors and assigns exactly that neighborhood;
- transitive chaining is deliberately avoided so accidental chains do not merge distant trailheads;
- ties are deterministic, output rows are name/ID ordered, and multi-route badges carry the full member ID set.

Ambient lines use exact microdegree-canonical edge deduplication. Direction does not matter. Each edge is emitted once, contiguous edges with the same owner set are chained, and every emitted feature retains all owner route IDs. This prevents additive opacity on shared corridors and out-and-back self-retracing while preserving correct multi-route hit grouping. It is intentionally exact-geometric rather than a general corridor-conflation system.

Hit resolution is renderer-neutral in behavior but uses screen-space geometry in each surface because the three renderers use different projections. Start badges win over lines. Line hits are aggregated by route owner, nearest first, with stable ID tie-breaks. Empty hits are meaningful cancellation events.

## Renderer abstraction

`RouteExplorerRenderModel` contains only immutable line features, start badges, and shimmer-route IDs. It contains no SwiftUI, UIKit, MapLibre, or WebKit types.

- `TileMapSurface` converts the model to separate `explorer-routes`, `explorer-glints`, and `explorer-badges` GeoJSON sources. Explorer line ink sits in the route-ink band below labels/footprint mask; start badges sit in the marker band.
- `navigation-terrain.js` uses the same three source families. The WebKit payload is static; shimmer is computed locally in JavaScript rather than sending animation frames across the bridge.
- `MapCanvas` draws the same casing/core/badge language in CoreGraphics for GeoPDF maps.

The active-route overlay remains separate. Explorer does not reuse the direction-arrow adapter and does not make package routes editable or mutable.

## Shimmer and motion policy

The shared pure helper `RouteExplorerEngine.glint` extracts a short geographic subpath moving start-to-end. At most 12 visible routes are nominated for simultaneous shimmer.

Animation is renderer-local:

- native vector and GeoPDF advance a 10 Hz phase in the view layer and pause briefly after camera activity;
- terrain advances the equivalent phase in JavaScript and pauses while MapLibre reports camera movement;
- Reduce Motion, background/inactive scene phase, or Low Power Mode removes shimmer-route IDs from the model, so all renderers settle to static discovery ink. Low-power changes are observed while the Map page remains open.

This moving-glint implementation was chosen over a line-gradient spike because it uses one consistent geographic effect across MapLibre Native, WebKit MapLibre, and CoreGraphics without depending on renderer-specific line-metrics behavior. The visual target remains a calm warm off-white glint rather than a continuous pulse.

## Bottom UI and accessibility

During `previewing` or `choosingOverlap`, the bottom route picker is replaced by `RouteExplorerPreviewPanel`; no second floating surface is stacked. Multiple overlaps use a native snapping, non-looping wheel in standard portrait/text contexts. Compact height, VoiceOver, or larger Dynamic Type uses explicit 44 pt rows with the same route content.

Rows and the preview detail expose route name, source (`Included`/`Custom`), distance, and elevation gain. Ownership is never color-only: included routes use `map.fill` plus text; custom routes use the route-curve glyph plus text. **Use This Route** is the only committing action.

A visually hidden accessibility summary exposes the number of discoverable routes and rotor actions for the first 20 candidates, including name, source, distance, and gain. This supplies a non-motion discovery path; the full accessible route picker remains available for complete catalogs. VoiceOver announcements are posted when a preview begins.

## Performance constraints and cache behavior

- Shimmer never rewrites full route geometry and does not drive per-frame SwiftUI geometry recomputation.
- Vector/WebKit source writes are keyed by payload equality; glint writes contain only short subpaths.
- GeoJSON/source updates occur when the static render model changes; renderer-local timers update only the small glint source or redraw the lightweight GeoPDF overlay.
- Start metadata load remains cheap and catalog-cached. Ambient geometry decoding is incremental, off-main-thread, and profile-free.
- Meters/point is quantized to about 10% buckets, and the viewport anchor is quantized well inside the conservative render/loading padding. Geographic overlay features continue to pan with the renderer; SwiftUI reconsiders membership only after meaningful viewport movement.
- `RouteExplorerRenderModelCache` memoizes the pure render model against interaction state, motion policy, quantized viewport, candidate metadata, and detail revision/shape fingerprints. Shimmer never invalidates this cache.
- Viewport filtering uses a conservative padded radius so rotation/pitch, quantization, and screen-shape differences do not cause edge pop-in.

Known v1 bounds: geometry remains nested `[[Double]]` rather than flat interleaved storage, there is no RDP LOD index or fixed spatial grid, and GeoPDF shimmer redraws its overlay rather than using independent CAShapeLayers. Current 50-route catalogs are small enough for this first implementation, but those are the first scaling seams to strengthen if catalogs or custom routes grow substantially.

## Test seams

`Tests/RouteExplorerSmoke.swift` is the pure host-test seam. It covers:

- radius growth, deterministic near/far clustering, mixed ownership flags, and badge hit resolution;
- one-hit preview and multi-hit overlap state;
- custom geometry/source/start extraction;
- exact reverse-direction shared-corridor deduplication and owner retention;
- out-and-back self-overlap deduplication;
- browsing/preview render emphasis and shimmer suppression in Reduce Motion;
- glint direction and short-subpath behavior;
- viewport filtering;
- schema-v2 start-coordinate loading and geometry-only included-route decoding without elevation decode.

Renderer contract validation should focus on separate explorer source families, correct line/marker band ordering, empty-tap cancellation, and local shimmer behavior. UI validation should use the DEBUG overlapping included routes (`qa-included-echo` / `qa-included-loop`) for count-2 start clustering, wheel preview, selection, clear-route restoration, layer disabling, and Create exclusion.
