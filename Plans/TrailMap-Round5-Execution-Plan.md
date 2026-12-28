# TrailMap Round 5 — Execution Plan

**Created:** 2026-12-27 ~21:20 EST
**Inputs:** user report + `Plans/TrailMap-Map-Architecture-and-Label-Handoff.md` (the re-architecture spec)

## User-reported issues (P0 acceptance)

1. **Topo lines (contours) not showing** — on both regions. Glacier now ships
   `glacier-contours.pmtiles` (24.2 MB, z10–14) + `glacier-terrain.pmtiles` (26.4 MB, z8–12)
   in the bundle (built 15:42–15:59 today by external tooling). Tahoe ships
   `contours.pmtiles` z9–15 + `terrain.pmtiles` z8–13. Something in the render path
   (style source-layer/index-field mismatch, visibility wiring, or zoom ramp) suppresses them.
2. **Terrain/shading bounds ≠ trails/labels bounds** — Tahoe terrain declares the OLD small
   extent (−120.334,38.781,−120.036,39.079) vs base/contours expanded extent
   (−120.455,38.710,−119.915,39.150). Spec coverage contract: all components share the
   advertised footprint (+processing buffer). Rebuild Tahoe terrain for the expanded footprint.
   Glacier's three components already declare equal bounds.
3. **Remove the rail Delete button** — user reversed the earlier requirement; Delete stays
   available in the selection info row/edit sheets only.
4. **Magnet routing dead on Glacier** — routing is hardwired to TahoeResources
   (`graph.sqlite` only exists for Tahoe). Need per-region resource resolution +
   glacier routing graph, plus graceful fallback (line mode + notice) when a region
   has no graph.
5. **Regenerate maps to spec** — config-driven pipeline (`data-pipeline/regions/<id>.json`
   + `build-region` command), canonical schema layers, equal-footprint components,
   per-component versions in catalog/manifest, release reports in `Tests/Reports/`.

## Spec realities (scoping honestly)

The full spec (canonical schema `feature_label`/`facility` layers, coverage fixtures
with decoded-tile audits, Planetiler migration, shared style template, update/rollback
lifecycle) is a multi-phase program. This round delivers:

- **Phase A — correctness now:** items 1–4 above, with tests.
- **Phase B — regeneration foundation:** config-driven `build-region` pipeline used to
  (re)produce BOTH regions' standard component sets (base z6–15, DEM z8–12, contours
  z10–14, 20 m minor / 100 m index, places index, routing graph where advertised) at
  EQUAL footprints; per-component catalog entries with hashes; release report.
- **Phase C — documented remainder:** canonical `feature_label`/`facility` schema migration,
  coverage-fixture decoded-tile audits, Planetiler adapter, update/rollback — logged as
  follow-ups with spec section references (they require pipeline time beyond this session).

## Agent assignments (disjoint file ownership)

| Agent | Owns | Tasks |
|---|---|---|
| **PIPE** | `data-pipeline/**`, `scripts/validate-map-release.mjs`, `Tests/Reports/` | Config-driven `regions/*.json` + `build-region`; rebuild Tahoe terrain at expanded bounds; build glacier `graph.sqlite` + `places.sqlite`; decode-verify contour schema (source-layer name, `index` field type, zooms) for BOTH contour archives and report exactly; fix `build_glacier_pmtiles.py` convert bug; write release report. |
| **IOS** | `TrailMap/*.swift`, `Tests/*.swift` | Remove rail Delete + update tests; fix contour rendering end-to-end (style filters vs actual tile schema, visibility default ON per spec, zoom ramps per spec: index z10→ minor z12); per-region resource resolution (graph/places per regionID, not Tahoe hardcode); magnet fallback when graph absent; validate with sim screenshots incl. rendered-contour evidence. |
| **WEB** | `web/**`, `scripts/serve-tahoe-web.py` | Serve glacier contours/terrain; wire topo-lines + hillshade for glacier; parity fixes so web shows contours with same zoom ramps; verify live on :4173. |

Orchestrator (me): integrate pack files into `TrailMap/` bundles, manifests/catalogs,
build, full UI suite, device install, docs.

## Coordination contract

PIPE reports exact contour tile schema first (fast: `pmtiles`/`tippecanoe-decode` inspect)
— IOS uses it for filter correctness. PIPE outputs to `data-pipeline/build/…` staging;
orchestrator copies into bundles at integration (no agent touches `TrailMap/GlacierNationalPark/`
or `TrailMap/TahoeDevelopment/` except IOS reading them).

## Verification gates

- iOS UI suite green incl. new/updated tests; screenshot evidence of contours on BOTH regions
  (spec VIS-04 wants rendered-feature evidence — best effort this round: screenshots at fixed
  cameras z11/z13 over Glen Alpine (Tahoe) and Logan Pass (Glacier)).
- Web serves all archives with 206 ranges; jsc syntax check.
- Signed device build installed+launched.
