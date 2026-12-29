# TrailMap

Offline-first iPhone trail maps: vector map packs, route creation and
navigation, elevation profiles, and a self-contained regional pack format
that works without cellular coverage.

## Layout

- `TrailMap/` — the iOS app (SwiftUI + MapLibre Native), bundled base map
  data for the built-in regions, and the app asset catalog.
- `TrailMap.xcodeproj` — Xcode project. Build the `TrailMap` scheme for a
  device or simulator; no external package resolution beyond the pinned
  MapLibre dependency.
- `data-pipeline/` — the map-pack production pipeline: region definitions,
  footprint planner, tile/terrain/contour/graph builders, validation
  tooling, and the producer contract (`NEW-MAP-RUNBOOK.md`,
  `PACK-DISTRIBUTION.md`).
- `scripts/` — validation and coverage-audit utilities.
- `web/` — browser-side rendering and cartography QA tooling.
- `Tests/` — host smoke tests, UI tests, and dated verification reports.
- `Plans/` — architecture and scaling design documents.

## Map pack distribution

Published regional packs live in the companion repository
[Thompson818/trailmap-region-packs](https://github.com/Thompson818/trailmap-region-packs),
which serves the catalog the app discovers in
Library → Import Offline Region Maps. Pack archives are intentionally not
part of this repository beyond the data bundled into the app itself.

## Data and licensing

Map data © OpenStreetMap contributors, available under the Open Database
License. Elevation, boundary, hydrography, and trail inputs come from
USGS 3DEP, NPS, USFS, PAD-US, GNIS/NHD, and Mapzen Terrarium sources as
documented in `data-pipeline/PACK-DISTRIBUTION.md`. Redistribution requires
preserving the notices shipped inside each pack.
