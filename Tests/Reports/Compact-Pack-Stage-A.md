# Stage-A compact Tahoe pack report

Date: 2026-12-26
Spec: `Plans/TrailMap-Compact-PMTiles-GitHub-Architecture.md` Phase 1 / Stage A

## Byte comparison

| Artifact | Before | After | Note |
| --- | ---: | ---: | --- |
| `Tahoe Desolation.pdf` | 2,763,319 | 2,763,319 | Legacy GeoPDF retained until MapLibre/PMTiles renderer lands |
| `graph.json` | 2,476,502 | — | Replaced by `graph.sqlite` |
| `graph.sqlite` | — | 3,112,960 | 46,876 nodes, 47,353 undirected edges, 59,912 `edgeCells` rows, micro-degree coordinates |
| `elevation.sqlite` | 17,391,616 | 4,550,656 | 132 raw-deflate blocks (`encoding='deflate'`) |
| `places.json` | 50,549 | — | Replaced by `places.sqlite` |
| `places.sqlite` | — | 110,592 | 760 normalized places |
| `coverage.json` | — | 201 | Bounds, cell size, component list |
| **Manifest artifact total** | **22,681,986** | **10,537,728** | ~53.5% smaller installed payload |
| `.trailmappack` archive | 22,160,896 stored | 8,522,884 deflate | `data-pipeline/build/Tahoe-Desolation-compact.trailmappack` |

`catalog.json` is generated beside `manifest.json` with per-component
`downloadBytes`, `installedBytes`, `sha256`, `encoding`, and `required` fields.
Asset URLs are intentionally blank until the GitHub Releases publish workflow
populates immutable release URLs.

## Verification

- `data-pipeline/compact_tahoe_pack.py --pack TrailMap/TahoeDevelopment` completed with `PRAGMA quick_check = ok` on all SQLite outputs.
- Host routing smoke: `xcrun swiftc -O TrailMap/RouteModels.swift TrailMap/TahoeRouting.swift Tests/TahoeRoutingSmoke.swift` → Glen Alpine legs `1970.94 m` / `1806.12 m`, `80`/`74` elevation samples, first load `126 ms`, warm repeat `0 ms`.
- Simulator UI: full `TrailMapUITests` suite passed 11/11 against the compact pack (`/tmp/trailmap-compact-full.xcresult`); Tahoe route/draft test also passed standalone (`/tmp/trailmap-compact-tahoe.xcresult`).
- Web dev server: `GET /api/v1/catalog` returns catalog JSON; `GET /pack/graph.sqlite` with `Range: bytes=0-99` returns `206 Partial Content`; `POST /api/v1/elevation-samples` decodes deflate blocks and returns elevations; `GET /api/v1/places` returns 760 places for planner search.

## Still open from the spec

- PMTiles `base.pmtiles` / `terrain.pmtiles` generation needs `tippecanoe`/`pmtiles`/GDAL tooling that is not installed in this environment.
- MapLibre Native iOS renderer and MapLibre GL JS `pmtiles://` protocol spike are not implemented; `MapCanvas.swift` still renders the legacy GeoPDF.
- GitHub Releases catalog download/`URLSession` background installer and publish workflow are not implemented; local `.trailmappack` import now accepts `.trailmappack`/ZIP and deflate entries.
