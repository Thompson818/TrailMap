# TrailMap consolidated update: evidence and proposals

## Bundled route packs

The retained signed build-18 artifact contains 15 routes for each region.
The retained signed build-20 artifact and the current project each contain
50 Glacier, 50 Tahoe, and 50 Yosemite routes. All six manifests match their
artifacts' sizes and SHA-256 checksums. The release catalog validator passed
on the project copies. Each catalog has 50 detail rows and 50 route bounds
fully contained within its corresponding manifest coverage.

CoreDevice reported version 0.9 (20) on the paired iPhone and zero files in
its downloaded-pack directory. An installed pack can shadow the bundle by
region ID in general, but this phone's listing does not support that as the
cause. The 15-route build-18 payload is a confirmed historical packaging
gap. The cause of the reported symptom on build 20 remains unconfirmed:
the version check does not enumerate the live app's route picker and the
retained signed artifact is not a readback of the installed bundle. Verify
all three pickers in airplane mode, with Custom only off, before closing
physical-device acceptance.

## Adaptive terrain mesh: research only

The bundled MapLibre GL JS 5.6.2 renderer constructs a uniform 128-cell-wide
terrain grid internally and caches mesh buffers. TrailMap calls the public
`setTerrain` API with a DEM source and exaggeration; it does not control
grid density per tile through that API. Replacing the constant is not an
adaptive implementation. Using undocumented runtime properties would also
couple TrailMap to mesh-cache and seam behavior.

A prototype would need a supported upstream extension or a maintained
renderer patch, and a cached per-tile estimate of interpolation error, not
just slope (a steep planar slope can be represented cheaply). Compare
bounded grid sizes against the stock grid over flat, glaciated, and cliff
fixtures. Preserve shared edge samples or stitch different levels; check
terrain cracks, depth/pick accuracy, draped route alignment, and visible
popping during pan and zoom. Measure GPU/frame time, long frames, memory,
and DEM work before measuring untethered energy. Dropping triangles may
help only if geometry is a bottleneck; texture fill, DEM uploads and
WebKit rendering may dominate. No mesh patch or production toggle is
recommended without that evidence.

## Pack size: research only

Logical sizes of the current bundled region directories, rounded in MiB;
these are not the allocated-byte totals shown in Settings.

| Pack | Total | Main contributors |
|---|---:|---|
| Glacier | 112.8 | Elevation SQLite 40.4; terrain tiles 25.2; contours 23.1 |
| Tahoe | 53.2 | Terrain tiles 26.4; contours 8.7; base tiles 5.9 |
| Yosemite | 184.5 | Elevation SQLite 61.1; base tiles 34.5; graph 30.0; contours 29.3; terrain tiles 28.5 |

- **Investigate shared elevation storage first.** Terrain tiles and offline
  route elevation serve different read paths. A shared sampler could avoid
  part of this overlap, but needs parity testing for vertical datum,
  coverage, gain/loss and random reads. The combined sizes are not a
  savings estimate.
- **Profile archives before thinning.** Measure each zoom band and check
  PMTiles tile deduplication and lossless encoding first. Selective
  overview contour simplification may save bytes, but can affect visible
  landforms or tile-edge continuity. Keep detailed contours unchanged in
  a pilot unless separately approved.
- **Inspect SQLite page use and access patterns.** Compaction and removing
  redundant indexes can retain fidelity; compare cold query latency and
  migration cost. Don't remove references needed by offline routing.
- **Offer optional layers only after product review.** Moving 3D or
  contours to an optional download can shrink the initial install but
  risks a hiker discovering missing data offline. Keep complete packs as
  the default in any such evaluation. Each route catalog is under 1 MiB,
  so cutting routes is not a useful first lever.

## Optional Easter eggs: proposals only

- **Trail stamp:** Long-press a region icon in the Library to reveal a
  static stamp drawn from its existing icon and region title.
- **Cartographer's note:** Tap the version in About to reveal a short
  rotation of offline mapmaking trivia. No trivia appears on a live map.
- **A quiet summit:** Tap the existing route detail finish symbol twice
  to uncover a playful, text-only field note. Don't imply a hike was
  completed or request location.

None requires background activity, new pack assets, or changes to map data.
