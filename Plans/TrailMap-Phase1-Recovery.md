# Phase 1 recovery checkpoint

This is a source backup and workstream checkpoint, not a release. The local
workspace remains the working copy. The separate GitHub backup branch excludes
new generated map packs, datasets, signing outputs, caches, and build products.
It retains the app's existing tracked assets and small reproducibility inputs.

## Product decisions recovered

- Map: a selected or previewed route gets a pin at its exact start. Reduce the
  overlapping-route wheel height and text padding without shrinking the
  accessible list fallback. Keep Route Explorer outside Layers.
- Create: align Undo and Redo, preserve redo invalidation after a new edit, and
  verify the history behavior on device. Keep the startup cover visible long
  enough to read without adding delay on a slow startup.
- Layers: a searchable panel with persistent layer toggles; retain existing
  layer availability checks.
- Themes: keep Classic as the default. Include the latest Field Atlas Pro
  (not the earlier light prototype), Classic Optimized, and the revised Classic
  Inverted in the first selectable implementation. Classic Inverted needs
  lighter neutral-gray relief and clearer elevation cues, not Field Atlas
  colors. Themes are app-owned and do not change installed pack bytes or
  GeoPDF artwork.
- Pack sources: keep the standard, thru-hike, and ultralight catalogs separate
  and built in on a fresh install. Do not publish Washington if the compressed
  archive exceeds 400,000,000 bytes; report compressed bytes per member and ZIP
  overhead from the completed archive. JMT's pinned route-length discrepancy
  remains a publication review item, not an implicitly accepted change.

## Implementation and verification state

- Previous iPhone QA build installed as `com.jlampertius.TrailMap.Phase1QA`.
  Automatic launch timed out. The personal app was not replaced. The fresh
  integrated IPA compiled and signed for the same QA bundle ID; its bundled
  plist contains all three catalog URLs and its executable includes searchable
  Layers. Device behavior is not yet verified.
- Route-start pin, startup cover timing, compact overlap picker, history
  edits, and the searchable layer panel are present locally. The panel and
  focused UI tests parse with Swift; on-device UI verification is pending.
- Built-in repository configuration and client loader are present locally.
  Verify on a clean install and distinguish default repository presence from
  actual catalog entries.
- The Lab has three prototypes, including corrected neutral-gray Classic
  Inverted. The app now has a theme picker and both renderer adapters. Swift
  parsing, the web renderer regression, and 21 Lab tests passed. Native
  compilation and on-device rendering are separate gates; the first version
  uses the bundled font and does not port the Lab fade ramps.
- Washington and JMT are published in their respective built-in catalogs.
  Both public assets were downloaded anonymously and verified against the
  recorded archive sizes and SHA-256 hashes. Device acceptance is still open.
  Device checks still include offline rendering, interrupted downloads and
  replacement, accessibility, and theme changes without resetting camera or
  active route.

### Washington ultralight archive size

Local `recovery-local-1` candidate: **374,958,335 compressed bytes** (374.96
MB), 25,041,665 bytes below the publication limit. Uncompressed ZIP members
total 386,612,967 bytes. The verified public catalog commit is
`7358d7fb8da2d7edac3738cf19ccf5e41fe2078d`.

| Member | Compressed bytes | Share of download |
| --- | ---: | ---: |
| Terrain | 159,909,218 | 42.65% |
| Base vectors | 130,560,573 | 34.82% |
| Contours | 76,997,328 | 20.53% |
| Places search index | 7,367,204 | 1.96% |
| Manifest, coverage, attribution | 123,240 | 0.03% |
| ZIP overhead | 772 | <0.01% |

### JMT thru-hike recovery

Rebuilt the crash-corrupted basemap from the existing clipped source inputs in
a separate build directory. The recovered basemap has 5,888 tiles and usable
z13 tiles at all 40 sampled centerline locations. The pack assembler now
preserves original corridor precision rather than rounding vertices before
computing the envelope. The unchanged validator reports zero envelope error.
Its remaining geometry warning is a Polygon versus MultiPolygon wrapper;
the coordinates match exactly after wrapping.

The published archive `jmt-thru-hike-recovery.precision1.trailmappack` is
**81,647,318 bytes**. ZIP inventory, CRCs, sizes, and manifest artifact hashes
passed. It contains no included route; the pinned centerline still measures
328.98 km versus 335.8 km upstream and approximately 340 km published.
The verified public catalog commit is `edbf75dba6a14817125eb619671f01dbd571e799`.

The Windows host Swift compiler requires the MSVC developer environment and the
Windows Swift `SDKROOT` for SwiftPM manifest compilation. The integrated
`ActiveMap` compiled after separating the map content, lifecycle handlers, and
presentations into distinct view properties. During that refactor,
`TrailMapApp.swift` was restored from the source backup after a write failure;
the searchable Layers block was reapplied and confirmed in the subsequent IPA.
Install only to the QA bundle ID, not the personal app.
