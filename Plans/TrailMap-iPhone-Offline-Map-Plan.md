# TrailMap iPhone • Integrated maps and offline routing

> **Current native build.** Start with the [iPhone offline runbook](TrailMap-iOS-Offline-Architecture.md) and [pack and route contracts](TrailMap-iOS-Offline-Contracts.md). The first device milestone bundles the full Tahoe rectangle and includes native route creation, editing and foreground Navigate.

> Current route workflow: use [the Luna 6 redesign contract](TrailMap-Route-Workflow-Luna6.md), [active roadmap](TrailMap-Development-Roadmap.md), and [E2E cases](TrailMap-Route-Workflow-E2E.md). These supersede conflicting workflow and sequencing below.

**Luna 6 handoff.** The native source has four tabs, an early pack installer, a Library tap fix and a Create map preview. The web prototype uses live data for its pilot regions. Its GeoPDF exports provide offline viewing, while local route planning needs the interactive tiles and trail graph.

## Workflow review and target behavior

| Tab | Current behavior and next implementation |
| --- | --- |
| Library | Previously a map tap updated Navigate state behind the Library tab. The source now switches to Navigate and offers Open in Create in the row menu. Keep import, rename, details, location highlight and delete. Add a shared inventory for GeoPDFs and packs, plus Routes grouped by the installed maps they intersect. |
| Create | The chosen GeoPDF opens in a preview. Add persistent offline drafts, graph-backed editing on packs and manual legs on GeoPDFs. Save accepted geometry, distance and elevation when available. |
| Navigate | The current viewer opens a chosen PDF. Add automatic GPS-based map selection, a saved route picker and a Layers sheet. |
| Settings | Imperial is the default and saved preferences take precedence. Add Storage for all app-owned offline data and an option for local diagnostics. |

## Proposed phone UI

Keep the existing charcoal, soft white, and trail orange palette. Use the map's own light topo colors. Use SwiftUI tab navigation with system safe areas and Dynamic Type. The map extends behind the translucent chrome where legibility permits. Put map position controls in a vertical stack on the right with at least 44-point touch targets. Position the stack above the current sheet detent and reserve space for attribution and the scale.

```text
LIBRARY                   CREATE                        NAVIGATE
TrailMap        [Install] Tahoe / Desolation     [•••]  Tahoe / Desolation    [•••]
Installed maps            ┌───────────────────────────┐ ┌───────────────────────────┐
Tahoe / Desolation        │                       [N] │ │                       [N] │
  Covers your location    │         topo          [◎] │ │         topo          [◎] │
  Size • Map options      │          ①──②         [▱] │ │         ──●──         [▱] │
Imported PDFs             │ [Add point]               │ │                           │
  Bear Lake               │ Scale          Map credit │ │ Scale          Map credit │
Saved routes              ├───────────────────────────┤ ├───────────────────────────┤
  Lake Aloha Loop         │ Lake Aloha Loop    [Save] │ │ Route    Lake Aloha Loop ▾│
                          │ 4 points     [Edit route] │ │                           │
Library Create Nav Settings   Library Create Nav Settings   Library Create Nav Settings
```

- **Library** has Maps and Routes sections with a shared search. Map rows open Navigate, and the row menu offers Open in Create, Open in Navigate, Details, Rename where supported, and Remove. Group routes under each installed map they intersect. Sort map groups and route names alphabetically. Reuse the same route ID in all groups. Show **Partial coverage** on routes with uncovered sections and a **Map needed** group for routes without a corresponding map. Offer Install or Import from that status. Saved routes remain readable and shareable after map removal.
- **Create** has pan and pinch, explicit Add Point placement, and double tap to add in editing mode. A route contains ordered, independently named and colored segments; each segment contains ordered points and accepted geometry. Segment rows toggle visibility of that segment's map line/points and elevation profile. Chart distance is cumulative across segments; disconnected gaps remain explicit. The sheet shows route and segment summaries, point editing, distance, elevation and Save. Use the routing graph when present and distinguish direct legs with a dashed line. Save drafts on edit and accepted geometry on Save. Support full-fidelity TrailMap route JSON import/export plus GPX compatibility. Store independent pins with icon and name. Keep the Create map independent of GPS changes in Navigate.
- **Navigate** enters GPS follow on launch or when selected from the tab bar. Update the displayed map whenever a fresh fix moves outside its coverage. In overlaps keep the current covering map first, then prefer a covering map for the selected route, then an interactive pack, with a stable ID as the tie breaker. Require consistent fixes near coverage edges to prevent switching on GPS jitter. A Library action can open a specific map in an explicit preview with a visible Resume GPS action. With stale or denied GPS, retain the last map or selected preview with a location status. With a valid fix outside coverage, show No offline map here and offer Library or a route preview.
- **Route and Layers sheets** open separately in Navigate. List routes covering the GPS map first, then the remaining routes with their coverage status. Route selection controls the overlay and keeps the camera in GPS follow. The Layers sheet exposes available topo, trails, land boundaries, route and pins controls. GeoPDFs expose only overlays the app draws above the image.
- **Storage** groups maps, pack add-ons, imported PDFs, routes, and diagnostics. Display app-owned bytes and per-item size where measurable. Include database WAL and shared files in the total once. Route rows may show estimated size. Reuse Library actions and preview which routes lose coverage before removing maps. GPX exports outside the app remain managed through Files.
- **Diagnostics** is off by default in release. Add Enable Diagnostics, View, Share and Clear. Use a bounded local rotating log for pack install, navigation switch, routing failures and storage events. Include build number, category, pack ID, timing and outcome. Keep GPS coordinates, route geometry, paths and secrets out of logs. Turning the toggle off stops collection, and Share runs only after an explicit user action.
- **Restore** the last tab and Create draft when available. Re-evaluate Navigate from the first valid location fix. Preserve imported files, saved routes, names and preferences on updates.

## Data sources and package design

| Artifact | Build input and output | Availability |
| --- | --- | --- |
| Topo | USGS National Map topo inputs such as hydrography, place names and 3DEP-derived contours. Generate compact vector tiles into PMTiles and apply TrailMap style. Use a measured, rights-cleared raster archive only if the vector pilot cannot reach useful topo detail in time. | Standard |
| Trails and roads | Pinned OpenStreetMap extract. Export display vector tiles and a separate routing SQLite file from the same network snapshot. Keep source IDs through visual QA. Use agency trail inventories for comparison and document conflicts before merging anything. | Standard |
| Land boundaries | Download PAD-US and normalize names, agencies, designation and source dates. Keep it as a separate archive with toggleable logical layers. | Optional |
| Elevation | Clip pinned USGS 3DEP data and package a spatially indexed, compressed grid with declared horizontal and vertical references, NoData values and sampling resolution. Start with a measured comparison of ~30 m and ~10 m grids. | Optional |
| Style assets | Include style JSON, glyphs and sprites required at supported zooms. Use stable layer IDs shared with the release catalog. Resolve all paths locally for installed maps. | Standard |

Source references: [USGS National Map downloads](https://www.usgs.gov/tools/download-data-maps-national-map), [Protected Areas Database download](https://www.usgs.gov/programs/gap-analysis-project/science/pad-us-data-download), [OpenStreetMap database license and distribution FAQ](https://osmfoundation.org/wiki/License/Licence_and_Legal_FAQ), [OpenStreetMap public tile policy](https://operations.osmfoundation.org/policies/tiles/).

Ship immutable pack revisions. A `.trailmappack` ZIP is an import container with a manifest and files. A matching supplemental pack can add boundaries or elevation to a region already installed. Keep derived files generated on the Mac outside source control. Include only a small fixture pack with the Debug app. Pin MapLibre Native iOS at a version with local PMTiles support and prove MapLibre can render vector labels directly from an app-owned file in the first spike. The intended production path uses native disk reads and no loopback HTTP. [MapLibre Native iOS PMTiles](https://maplibre.org/maplibre-native/ios/latest/documentation/maplibre-native-for-ios/pmtiles/).

Manifest fields: `schemaVersion`, `regionId`, `revision`, `coverage` (WGS 84 polygon plus bbox), `minZoom`, `maxNativeZoom`, style version, routing graph version, optional terrain version, required and optional artifacts, license notices. Each artifact declares type, relative path, byte length, SHA-256, provenance and data date. The regional build has a defined coverage polygon and a routing edge buffer. Start with Desolation Wilderness and nearby Tahoe trailheads. Show the actual coverage before install and extend to the full Tahoe region in the next data milestone. Test connectivity across the California–Nevada boundary wherever the pack advertises coverage.

### Files and lifecycle

| Location | Content and retention |
| --- | --- |
| Application Support / TrailMap / Maps | Existing imported PDFs and index. Preserve successful v0.5 imports and their view state. |
| Application Support / TrailMap / Packs | Installed immutable pack files and registry. Mark regenerable map data as excluded from backup. Keep user-imported PDFs and route data eligible for backup. |
| Application Support / TrailMap / Routes.sqlite | User routes, drafts, accepted geometry, segment types, points, profile samples, and release metadata. Back up as user data. The route database owns no installed map bytes. |
| Caches / TrailMap | Later online tile cache and reusable elevation calculations with explicit capacity. Clear or evict these independently. |
| Temporary staging | Copy/stream imports from the security-scoped Files URL. Check free space for staging plus installed files. Validate schema, path containment, declared size and hashes before committing. Remove staging after cancel or failure. |

For the first release, use a versioned pack directory and an atomic registry write. Keep the previous active revision until the new revision validates and activates. Reconcile interrupted staging and unreferenced files on launch. Explicit installs stay available until removal. Display installed and temporary byte requirements separately. Prefer tile overzoom and clipped, compressed vector archives to shipping duplicate high zoom tiles. Add cross-region deduplication or chunking only if overlap measurements justify it. Use initial **targets** of up to 150 MB for the standard Tahoe / Desolation field pack, up to 50 MB total optional data, and a 64 MB future ambient cache. Measure pack contents and map legibility before finalizing limits. Report bytes from the actual manifests before install.

### Routing and saved routes

The pack builder emits graph nodes, directed edges, display geometry, stable source IDs, length and spatial indexes. Keep physical junctions and grade-separated crossings distinct. Route by shortest distance through routable trails and roads with a bounded snap distance and deterministic tie breakers. Apply explicit restrictions as defined by the project routing rules. If no connected path can be calculated, create a direct leg between selected points and record why (no nearby edge, disconnected network, or outside downloaded coverage). Do not imply that a direct leg follows a trail. Initially, route against one installed pack at a time and prompt for broader coverage when needed.

Use a route ID and name; each route owns ordered segment records with stable IDs, names, preset color keys, ordered waypoint references, accepted GPS geometry and elevation samples. Segment visibility is presentation state, never destructive editing. GPX imports preserve recorded geometry and waypoint metadata where present. Support both tracks and routes and distinguish imported geometry from computed legs. TrailMap JSON preserves segment colors, names, points, accepted geometry, elevation samples and pins; GPX export writes accepted lines as tracks and is explicitly lossy for TrailMap styling/profile/pins. Keep saved lines and profiles usable if the pack is removed or updated. Rebuild only on explicit edit or reroute.

Calculate route geometry and elevation off the main thread. Reject stale results by route revision. Sample the installed grid for the chosen geometry and cache by route geometry hash, terrain revision and sampling policy. Save the accepted profile alongside the route so it remains usable after add-on removal. Report missing data gaps and compute stats within continuous stretches. Store SI units internally and convert only for presentation.

## Architecture and state ownership

- **MapCatalog** adapts GeoPDFs and packs into a shared inventory with stable ID, revision, name, coverage, capabilities, bytes and backing asset. Retain each renderer for its own layers. Draw routes and pins as shared overlays. Use each PDF viewport polygon and a verified interactive pack coverage polygon to check visibility.
- **RouteRepository** owns durable drafts and routes in a versioned SQLite store. Save the route ID, title, control points, accepted legs, distance, optional elevation profile and summary, map provenance, and pins with stable icon IDs. Use WGS 84 coordinates and SI metrics. Keep the file inventory and routes independent so map eviction cannot cascade into route deletion.
- **CoverageIndex** narrows candidates by bounds, then intersects the entire route line with map coverage polygons. Build one association per matching map. Compare the route against the union of installed coverage to distinguish full, partial and absent coverage. Recompute after route edits and map install, revision change or removal. Retain preferred region IDs for install hints. A line can cross a map with both endpoints outside its boundary.
- **NavigationSession** separately owns the current GPS fix, active map and selected route. **CreateSession** owns its local viewport, chosen map and draft. Core Location feeds an injectable LocationService so tests can replay overlaps, stale fixes and boundary crossings.
- **StorageInventory and DiagnosticsStore** serve Settings and Library. Centralize import and removal in one actor. Stage and validate new revisions before atomically switching the registry. Keep the last good revision on interrupted updates. Surface errors even when logging is disabled.
- **Web handoff** uses browser storage for prototypes, TrailMap route JSON for full-fidelity editable routes, GPX for broad but lossy route interchange, and GeoPDF for downloadable viewing. Map coverage is resolved from actual assets after import.

### Suggested files

| Area | Files and responsibilities |
| --- | --- |
| App | AppShell and typed tab destinations, tab restoration, import dispatcher |
| Features | SwiftUI Library, Create, Navigate, Settings, Storage and Diagnostics views |
| Maps | MapCatalog, CoverageIndex, PDF and MapLibre renderer adapters, layers |
| Offline | PackManifest, PackSource, PackInstallService, StorageInventory |
| Routes and Terrain | RouteRepository, RouteEngine, GPX codec, pin types, local ElevationSampler |
| Support | LocationService and DiagnosticsStore |
| Data pipeline | Pinned region recipes for Tahoe, Yosemite and East Bay, with manifest, graph and terrain validators |

Preserve the existing PDF library and PDF renderer. Update the Xcode target and project generator together. Keep the present bundle ID and app data paths.

### Installed skills

| Skill | Apply when |
| --- | --- |
| mobile-ios-design | Review tabs, sheets, safe areas, Dynamic Type, VoiceOver, and navigation mode cues before the SwiftUI build. |
| web-design-guidelines | Audit label and focus behavior, chart keyboard access, pin placement on touch, small-screen reflow and export status. |
| supabase | Revisit for an approved hosted catalog or opt-in sync if that phase uses Supabase. Review the installed source before use. The current workflow uses local files and SQLite. |
| find-skills | Search for a specific capability gap such as GPX validation or native map rendering. Review candidates before installation. |
| pdf:pdf | Render exports, check the clipped route and pin placement, and verify geographic controls with independent points. |

## Later online browsing and downloads

Use one build pipeline for local packs and later hosting. The app can read a small versioned catalog, stream viewport tiles from a regional or low-zoom statewide PMTiles archive via HTTP Range requests, and install the full verified pack when the user requests offline access. Rendering prefers installed coverage when present. Store remote archives at immutable URLs so tiles from different revisions cannot get mixed. Route creation over an online map later can download a small regional graph on demand into a capped cache. A full install still includes that graph and works in airplane mode. MapLibre's PMTiles support streams remote archives and reads local archived files, while region installs are TrailMap's own file transfer and validation flow. [MapLibre iOS support and limitations](https://maplibre.org/maplibre-native/ios/latest/documentation/maplibre-native-for-ios/pmtiles/).

| Option | Proposed use |
| --- | --- |
| GitHub Pages | Small public catalog, style assets, and possibly one small test archive after verifying Range and CORS on the actual URL. Pages documents a 1 GB published site cap and a soft 100 GB monthly bandwidth limit. [GitHub Pages limits](https://docs.github.com/en/pages/getting-started-with-github-pages/github-pages-limits) |
| GitHub Releases | Whole region downloads for a small public pilot. GitHub documents a limit below 2 GiB per asset. Treat release URLs as whole-file downloads and validate transfer behavior before adoption. [GitHub release asset limits](https://docs.github.com/en/repositories/releasing-projects-on-github/about-releases) |
| Object storage and CDN | Preferred when browsing several regions or rolling out statewide. Cloudflare R2 or equivalent can serve ranged reads with CORS configured. Early personal usage may fit the R2 Standard free tier. Measure bytes, read requests, cache behavior, and cold-start latency. [PMTiles hosting requirements](https://docs.protomaps.com/pmtiles/cloud-storage), [R2 pricing](https://developers.cloudflare.com/r2/pricing/) |

Keep the initial developer loop local: build a pack from pinned source files on the Mac, copy it through Files or the simulator, and open it on the phone. Later add background URLSession transfers, conditional catalog refresh and versioned updates. Keep saved coordinates, GPX files and activity data on the phone. A public map host serves public map artifacts.

## Development phases and acceptance

| Phase | Build tasks | Acceptance before advancing |
| --- | --- | --- |
| Web 4.1 • route comparison and pins | Show per-route distance and gain, compare colored profiles, persist separate pins and update GeoPDF overlays. | Verify two routes, metric/imperial, stale results, no-data gaps, pin edit/reload, and PDF clipping without numbered waypoints. |
| Web 4.2 • segments and full-fidelity route handoff | Refactor the web route model to route → ordered segments → points; add segment visibility; make elevation distance cumulative across segment boundaries; export versioned TrailMap JSON. | Hide/show segments without changing route data or totals. Verify continuous axis offsets, profile gaps, segment colors/names/point order and pins through JSON round trip. Confirm GPX is clearly marked as lossy. |
| iOS 1 • shell and PDF navigation | Four tabs, Library destination fix, separate Create preview and PDF regression coverage. | Tap a row to open Navigate, open either destination through its menu, return to Library, restore a map on relaunch and preserve file management. |
| iOS 2 • Create tool and pilot transfer | Add map-tap route building on GeoPDFs, named/color segments, ordered point placement/move/delete, line overlays, local save and TrailMap JSON import. GeoPDF legs are marked as straight/manual; add the Tahoe interactive pack when its verified artifact is ready. | Create a multi-segment route on an offline GeoPDF, move/delete points, save and reopen it in Library with colors and geometry intact. Show unavailable elevation as unavailable, never as zero. Verify a route remains saved if its source map is removed. |
| iOS 3 • interactive offline routes and coverage | Add graph-backed editing, trail/road snapping, GPX and TrailMap JSON export, local elevation sampling, segment visibility in route view, Library map grouping, and missing/partial map warnings. | Save and reopen multi-segment routes without a network. Round-trip segment names/colors/points/profiles/pins. Import a crossing route, group it under intersecting maps, remove maps in sequence and verify Partial coverage and Map needed. Reinstall and verify the warning clears. |
| iOS 4 • GPS Navigate and Settings | Add GPS map selection, route and layers sheets, Storage management and opt-in diagnostics. | Exercise fresh, denied and stale GPS, overlaps, noisy boundaries, map removal, route selection, storage totals, and enabling and disabling logs. Verify on the iPhone in airplane mode. |
| iOS 5 • native map export | Select a visible extent from installed data and share it or save it to Files. | Check clipping, route lines, pins, absent numbered points and GPS alignment at known coordinates. |
| iOS 6 • hosted catalog and expansion | Add online browsing, background pack transfers, more California packs and source refresh. | Verify interrupted transfers, update rollback, coverage and storage before broadening the rollout. |

### Pilot transfer checklist for the next build

1. The workspace contains live web definitions for **Yosemite**, **Tahoe / Desolation** and **Mount Diablo / East Bay**, with no ready interactive pilot archives found. Prior Tahoe and Yosemite GeoPDF exports are available locally. Reopen and validate candidate PDFs. Generate an East Bay export if no usable local copy exists.
2. Build the Tahoe pack with pinned inputs and record region ID, coverage, revision, format, byte count, hashes and attribution. Use a validated GeoPDF preview for any pilot whose pack is pending. Track preview and interactive format separately.
3. Deliver the pilot files with the development build or copy them into its Files import location on the connected device. The current PDF path scans Documents/Import on foreground activation. For packs, use the validated import path and confirm the registry entry. Make transfers idempotent by pack revision or PDF checksum.
4. Record the build number and the transferred regions, formats, revisions and sizes. Open all three on the phone and confirm the Tahoe interactive map renders in airplane mode. Preserve user maps and routes, and run device checks before calling the phase complete.
