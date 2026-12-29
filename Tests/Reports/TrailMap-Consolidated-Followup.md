# TrailMap iOS consolidated follow-up

## Installation

Signed Release build `0.9 (23)` passed strict code-signing verification, installed in place, and launched on the paired iPhone 15 Pro. Verified the installed version from the phone. All 28 manifest-listed files in the signed bundle match their sizes and digests; Yosemite, Glacier, and Tahoe still carry 50 included routes each. This verifies installation and payload, not every interactive flow on the physical phone.

The host pack tests passed against both the legacy rectangular installer fixture and an otherwise identical fixture declaring a concave polygon and a hole. Separately, Swift geometry checks passed for point and route containment and the inverse mask, including an island inside an interior hole. Catalog tests cover decoding, install state, manifest identity mismatch, and an import through the production installer with the expected identity. They do not exercise a live GitHub asset, restart recovery, or a shape rendered on the phone. The terrain regression and 28 map/web contracts also passed.

Three focused build-23 simulator tests passed: Create elevation and editing controls (52.4 s), Library route grouping (37.8 s), and Navigate sorting (53.8 s). Library screenshots: `/tmp/trailmap22-library-after.png` (before this request) and `/tmp/trailmap23-library-after.png` (after). The after screenshot confirms format badges and the offline-map-only count; its sample location does not exercise the location highlight. No new physical-device captures or multi-scale label/chevron captures were made.

## Battery Test

Retrieved the 20 retained reports from the connected iPhone before editing. All eight build-22 runs completed and were valid, including both control runs and the six treatment comparisons. See `TrailMap-Build22-Battery-Results.md` for phase completion, counters, pair-level CPU results and recommended follow-up. Left production power settings unchanged.

## Product changes

- Create keeps the editing controls below a full-width expanded chart (a single row at standard text sizes; two rows for accessibility text sizes). The route name and the icon-plus-text Save button share a row. The shared elevation disclosure keeps its existing label/icon sizes and 44-point target while using less visible padding.
- Native and terrain vector chevrons fade in earlier at overview zooms without changing the glyph or size. GeoPDF supports the same glyph slightly farther out, subject to the PDF scale gate.
- Library highlights at-location maps, labels the format as Pack or GeoPDF, indents each successive level, and shows the offline map count only. Navigate replaces distance/gain ranges with sort options, retaining search and Custom only.
- Both vector renderers can mask packs with a version-1 nonrectangular MultiPolygon footprint. Library location and route geometry checks use the shape if provided. Terrain rejects viewports that may cross a shape edge or a hole; the conservative guard can block tilt near a diagonal edge. Old manifests still use their rectangular behavior. Existing artifact binaries and footprints have not been changed.
- Earlier protected-area and town label styling uses data already encoded in each pack. Future Overpass extracts request additional city and region types. Current artifacts have limited place data at overview zooms, so changing styles doesn't prove major city/range visibility on all three packs. Road route references exist in current tiles; highway shields have not been implemented in build 23.
- Library's Import Offline Region Maps supports a dynamic HTTPS catalog, archive verification, compatible-version detection and updates, and a Files fallback. Catalog entries advertise source revisions they can update from. Local import remains available without a connection. A failed install replaces neither the index nor the Library source; restore on an update failure is best-effort in-process, not crash recovery.

## Coverage and public release

The checked-in NPS Glacier boundary extends west and south of the advertised pack, which covers approximately 85.57% of its polygon area. Padded candidates were generated for Glacier, Yosemite and Desolation Wilderness. Existing Tahoe and Yosemite envelopes contain the respective candidates, but that does not establish actual artifact or access corridor coverage. The Glacier candidate needs rebuilt base/terrain/routing and other files before shipping; the existing DEM lacks 43 of the 172 top-zoom tiles intersecting that candidate. See `data-pipeline/PACK-DISTRIBUTION.md` for measurements, the producer contract and the license checklist.

The proposed GitHub catalog endpoint returned HTTP 404. No public data was uploaded. The legacy Tahoe GeoPDF has not been cleared for redistribution, and public release also needs exact source notices and visible in-view attribution. There is no published repository URL to report. Public discovery/download and offline use of a downloaded update are not live-verified.
