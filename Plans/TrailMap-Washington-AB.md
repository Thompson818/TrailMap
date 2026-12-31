# Washington Ultralight variants

The original proposal for a comparison screen in a separate app was superseded.
Use two independently installable packs in the normal Ultralight catalog instead.
No dedicated comparison button or separate iPhone install is needed.

## The pair

- A: published `washington-ultralight-recovery.local1`, with a DEM and contours.
- B: `washington-ultralight-no-terrain-ab.v1`, with no DEM, hillshade, or 3D
  terrain surface. Keep the same contour vectors, basemap, and search database
  bytes. Retain attribution for derived contours. A future no-contours test
  would be a separate experiment, not this B.

Use distinct region identifiers so both archives can be installed at once
through the normal manifest-validated installer. That duplicates common bytes
but permits measuring the actual independent install sizes. Select either
installed map from the standard map picker or Library.
Do not build new vector or contour data for this comparison.

The verified B archive is **215,034,298 compressed bytes** versus
**374,958,335** for A: a reduction of 159,924,037 bytes (42.65%).
The ZIP inventory, CRCs, and artifact hashes passed. Base PMTiles, contour
PMTiles, and places SQLite match A byte-for-byte. Both entries are live in
the Ultralight catalog at commit `1eab79e8fde3c50bd2805ad2a11ee624b93e548f`.
B was verified with a full anonymous download and matching SHA-256.

## Verification

- Measure B's compressed archive, compare unchanged artifact hashes against A,
  and verify exact ZIP inventory, coverage, and disabled hillshade capability.
- Verify both public catalog entries and the independently downloadable assets
  when B is released.
- Install both packs in regular TrailMap. In airplane mode pick each from the
  Library or Map picker and compare the same theme, scale and location on dense
  Washington and mountain views. Check contour visibility and absent hillshade
  for B. Compare 3D separately: only A includes a terrain surface.
