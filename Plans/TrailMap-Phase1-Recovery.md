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
  Automatic launch timed out. The personal app was not replaced. The next
  integrated build is still pending.
- Route-start pin, startup cover timing, compact overlap picker and history
  edits are present locally; the searchable layer panel is being completed.
- Built-in repository configuration and client loader are present locally.
  Verify on a clean install and distinguish default repository presence from
  actual catalog entries.
- The Lab has three prototypes; the latest requested Classic Inverted
  correction and app theme wiring still need verification. Lab tests are not
  evidence of native rendering parity.
- Washington and JMT have intermediate artifacts. Local archive validation is
  separate from publication. Device checks still include offline rendering,
  interrupted downloads and replacement, accessibility, and theme changes
  without resetting camera or active route.

The Windows host Swift compiler requires the MSVC developer environment and the
Windows Swift `SDKROOT` for SwiftPM manifest compilation. Build and sign the
integrated candidate only after reviewing the changes, then install to the QA
bundle ID, not the personal app.
