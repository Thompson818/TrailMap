# Font glyph sources and licenses

The `.pbf` glyph range files in these directories are pre-rendered signed-distance-field
font glyphs in the MapLibre/Mapbox fontstack format, served locally so the Terrain Lab
has no runtime CDN dependency.

## Provenance

- Glyph PBFs retrieved 2026-12-30 from the openstreetmap.us public font service:
  `https://tiles.openstreetmap.us/fonts/<Font Name>/<range>.pbf`
  (ranges 0-255, 256-511, 512-767, 768-1023 matching the originally shipped
  Noto Sans set, plus general punctuation 8192-8447).
- `Noto Sans Regular` was already shipped with this repository.
- `Noto Serif Regular`, `Open Sans Regular`, and `Open Sans SemiBold` were added for the
  Terrain Lab style-system comparison. Their upstream font sources are the Google Fonts
  versions of Noto Serif and Open Sans.

## Licenses

All three families are licensed under the SIL Open Font License 1.1. The upstream OFL
texts are included as `OFL.txt` inside each added font directory, retrieved from:

- Noto Serif: https://github.com/google/fonts/tree/main/ofl/notoserif/OFL.txt
- Open Sans: https://github.com/google/fonts/tree/main/ofl/opensans/OFL.txt

The OFL permits use, study, modification, and redistribution, including bundling with
software, provided the fonts are not sold by themselves and any modified versions use
different reserved font names.
