# TrailMap Map Theming

Status: initial QA implementation in the app; device validation pending.

The Maps section of Settings now offers Classic, Classic Optimized, Field
Atlas Pro, and Classic Inverted. The first implementation stores typed palette
values in `MapTheme` and sends the same values to the native and web renderers.
Both apply changes in place and restore authored paint when switching back to
Classic. GeoPDF artwork and offline-pack contents are not modified.

This QA implementation is not pixel parity with Terrain Lab. Field Atlas Pro
uses the Pro palette and existing app symbols, with earlier minimum zooms for
selected label layers. It keeps the app's bundled font and the existing label
fade ramps. Classic Inverted uses gray relief tones and brighter contours, not
an absolute elevation tint. The remaining design and verification items below
describe the full target.

## Product Contract

- Add **Settings > Map > Map Theme** with a preview, name, and short description for each shipped theme. Start with **Classic** (the current iPhone appearance); add only candidates approved in on-device QA. This is a basemap preference, separate from app Light/Dark appearance, units, and layer visibility.
- Store one app-wide stable ID, e.g. `classic`, `field-atlas`, `night-signal`, or `alpine-blueprint`, in `@AppStorage("mapThemeID")`. Default and fallback to Classic for an absent, unknown, or unavailable ID. Do not derive persisted values from localized display names.
- Apply the selection to offline vector maps in Map, Create, and route previews, including navigation and the native 2D fallback. Preserve camera, selection, route progress, draft and undo history, enabled layers, and user-selected route colors. Use theme-aware overlay outlines for contrast without changing stored colors.
- GeoPDF artwork stays as published. Do not recolor it or imply a vector theme is applied to it. Keep the app-wide selection ready for the next vector map.

## Pack Boundary

Themes are presentation only. Keep existing vector, Terrarium DEM, contour, search/routing databases, and GeoPDF bytes as-is. No changes to pack manifests, catalogs, revisions, download URLs, artifact roles, or the pack builder. Each installed pack is shared by all themes, without duplication or redownload. The incremental map-pack size is **0 bytes**.

Treat the existing resolved tile schema and pack relief profile as inputs, not theme choices. The schema still controls source-layer names, filters and available feature classes. Capability checks decide whether a source or layer exists. A missing DEM, contours, or optional landcover layer omits only that feature; do not fabricate depth or elevation cues. Typography glyphs, sprites if needed, and style definitions live in the app bundle (a separately measured app-size cost), never in individual packs and never fetched at runtime.

## Rendering Design

1. **Shared semantic tokens.** Bundle one versioned `map-themes.json` with allow-listed semantic roles: ground, landcover, water, highway, minor road, drivable track, hiking trail, minor/index contours, separate road/trail/place/water/camp label roles, halos, dash patterns, type stacks, and terrain treatment. Classic delegates to authored renderer defaults to avoid changing the current appearance. Use pure data, not renderer-specific layer IDs, asset URLs, scripts, filters, or tile references.
2. **Explicit composition.** Resolve pack schema and capabilities first, then apply the pack's app-defined relief tuning, then overlay theme tokens, then apply user layer visibility and units. Model relief as separable tone and strength/zoom overrides: Night Signal can inherit the Classic relief tones without inheriting the Classic roads or typography. Existing schema gates, source identities, contour interval and elevation data stay independent of theme.
3. **One typed boundary, two adapters.** Swift resolves the selected ID to a validated `MapTheme` once and passes it through the shared `ActiveMap` in `TrailMapApp.swift`. `TileMapStyle`/`TileMapSurface` translate semantic roles to the native MapLibre layers. `NavigationTerrainView` sends the same resolved token payload to the bundled navigation renderer via the existing Swift-to-WKWebView bridge; `navigation-terrain.js` and its cartography layer builder map it to WebGL layers and terrain presentation. The Terrain Lab remains a prototype, not a third shipping style source.
4. **Appearance updates do not replace sources.** Apply changed paint/layout properties to the existing layers after style load, using current theme and map-generation identity to ignore stale callbacks. Compare resolved theme identity in updates; do not key the map view on the theme ID. On a pack replacement or renderer transition, reapply the latest theme after the new layers are ready. If native layout changes require a style rebuild, restore camera and overlays explicitly, and leave downloads, routing caches, and editor state untouched.
5. **Fixed draw order and readable hierarchy.** Relief and contours are under transportation ink; baseline labels draw above basemap lines, with collision priorities maintained. Keep trail and track legibility independent of color through line patterns, and keep campsite text distinguishable from trails. Active route strokes, pins, alerts, and accessibility controls keep their own overlay priority. Preview theme samples are app assets and do not download a map.

## Delivery and Verification

1. Lift current behavior into the Classic path and verify screenshots before adding any production choices. Add schema validation and tests for missing role values, unknown IDs, and safe Classic fallback.
2. Wire the picker and both renderers. Test changing settings, relaunch, pack replacement, 2D/3D switching, offline operation, and fallback with absent terrain or contours. Check Create drafts, active route, map location, units and layer preferences stay intact.
3. Qualify every candidate on Tahoe, Yosemite, Glacier and Santa Cruz, at overview and detail scales in flat 2D and where supported in 3D. Include bright terrain, dark forest, busy trail crossings, campground labels, glyph coverage, and chosen route colors. Use VoiceOver and large text for the picker. Verify controls remain usable without reading hue alone.
4. Compare byte counts and SHA-256 digests of representative pack archives before and after app theming is introduced; require identical archives and unchanged catalog revisions. In airplane mode, switch themes on an installed legacy pack while checking for no downloads or pack writes. Measure app-bundle glyph growth separately and reuse each approved glyph stack across all themes.

Rollout: ship Classic as the unchanged default. Gate additional themes on native device QA; if a theme is withdrawn, return to Classic without modifying any pack, route, or layer preference.
