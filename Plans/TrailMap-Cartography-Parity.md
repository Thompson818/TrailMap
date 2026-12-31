# Terrain Lab to iPhone cartography parity

Device reference: Tahoe / Desolation, South Lake Tahoe shoreline, 0.5-mile
scale. The earlier QA build shows a bright residential grid in the dark theme
and thick charcoal casings, rust-on-dark trails, and low-contrast POI text in
Field Atlas Pro. Compare against the approved Lab theme at matched center and
scale rather than judging palette swatches alone.

The first correction is compiled and signed, but not device-accepted. Both
iPhone renderers now use muted small-road zoom ramps, lighter Pro casings,
distinct hiking and track dashes, improved Pro label colors, and an earlier
unranked peak-icon fade. Keeping the same installed pack is mandatory.

Separate the remaining work:

- Style and zoom parity: compare paint, layer ordering, icon/label timing,
  and ranked versus unranked sources. Derive a shared behavior contract rather
  than copying web layer IDs into Swift.
- The Field Atlas Pro port now shifts the authored label min/max zoom band
  and the opacity expression together; the JavaScript regression covers the
  Classic round trip. Lowering only minzoom did not show a label while its
  authored opacity was still zero. Native compilation and device review are
  separate gates.
- Keep ranked-peak thresholds. Add an earlier icon-only treatment where ranked
  packs omit the unranked layer, so names do not appear with the first icons.
  Compare campsite timing and index-contour treatment separately; do not
  disguise absent terrain or contour sources with placeholder content.
- Both adapters now match Classic Inverted's Lab relief blend (including alpha)
  and bring index contours forward for Inverted and Pro. Do not revert the
  muted urban-road hierarchy to match a lab layer with different source
  classes. This work is not yet accepted on device.
- Typography: measure available offline Lab glyph ranges and verify native
  and WKWebView resource paths. Missing glyphs must not blank a label. Font
  assets belong in the app, never in a map pack. The three Lab font stacks
  and their licenses add 941,701 raw app-bundle bytes. They are bundled but
  not selected: the glyph inventories show that even the basic ranges lack
  some characters currently rendered by Noto Sans. Require offline fallback
  before switching live labels.
- Acceptance: validate signed QA on the physical iPhone, first at the exact
  Tahoe reference view, then at an overview and a close view across the
  comparison regions. Cover both renderers, theme round trips and airplane
  mode. Check that route and GPS overlays remain legible. Do not present JS
  regression tests or static screenshots as frame-pacing evidence.
