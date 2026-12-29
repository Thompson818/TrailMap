# TrailMap iOS update: build 24

## Battery Test

Retrieved the 20 retained reports before implementation. Build 23 contributed eight valid runs; none justified enabling a treatment. See `TrailMap-Build23-Battery-Results.md` for the raw aggregate comparisons and proposed experiments.

## App changes

- Create uses a larger, single-line route title within its existing row. Save retains its label/icon and 44-point target, with balanced internal padding. The adjacent dot reports `Saved` or `Unsaved changes` to VoiceOver; only a successful route write updates the saved baseline.
- On GeoPDF, the elevation and route-mode buttons are disabled and new legs are straight. The rest of Create remains usable. Supported vector maps retain profile and snap controls.
- Library moves the offline-map count into the list, adds subtle dash markers and opens Included Routes search from one dedicated button.
- Settings adds Map Repositories. The official source stays available and users can add or remove custom HTTPS catalogs. Updates are stable/manual, and downloaded pack updates are restricted to their source. Local Files import remains available.
- Offline road shields are built-in sprites. Significant labels use feature types and ranked lake data rather than region-specific names. Renderers also expose an OSM credit link for applicable vector packs.

## Map regeneration and quality

Independent workstreams used isolated temporary directories for Glacier, Tahoe, Yosemite, highway/label styling, and repository management.

| Region | Actual artifact evidence | Remaining release gates |
|---|---|---|
| Glacier | Staged fresh base, terrain, contours, routing graph, places, elevation and a cartography sidecar (3,779 trail lines, 4,028 search entries, 270 peaks) from the full NPS + 5 km candidate. All 50 existing route lines fit the candidate polygon. The pruned base and contours and corrected DEM passed rectangular-envelope parity; six probes on each base edge decoded successfully. An independent DEM check verified all 391 tiles and no missing pixels inside the bounds, and compared 13,762,560 z12 pixels to z13 source samples (max error one Terrarium encoding step). | Validate gateway continuity, case-by-case routing and contour coverage along the shape, and recalculate profiles and catalog dependencies against the new pack before advertising this footprint. The elevation grid's reference comparison differed by about 47 m at Logan Pass; investigate before replacement. |
| Tahoe | Rebuilt and structurally verified a staged z6–15 basemap with the existing envelope. Decoded z8–10 tiles now carry South Lake Tahoe and several other named places. | The park-only footprint loses South Lake Tahoe and most of the currently mapped lake, and the legacy graph and elevation extents do not match the base. Design a gateway-preserving footprint, rebuild its dependencies and package a license-reviewed vector-only public archive. |
| Yosemite | Rebuilt and structurally verified a staged z6–15 basemap with the existing envelope. Decoded z8–10 tiles now include Fish Camp; more gateways occur at z10. | NPS + 5 km fits all 50 hikes but cuts off the approaches into Lee Vining, Mariposa and Oakhurst. Preserve those approaches in the new footprint, generate a complete cartography sidecar and rebuild the remaining dependencies. |

The app already supports validated MultiPolygon pack coverage. The footprint producer now accepts gateway/approach geometry as input before buffering. Staged components do not replace the existing bundled maps, and a staged basemap is not a complete regenerated pack.

Candidate illustration (not a screenshot or evidence of installed coverage): `/tmp/trailmap24-coverage-candidates.svg`. Key staged outputs:

- Glacier: `/tmp/trailmap-glacier-padded-stage.pjk5oW/base-edge-pruned/`, `/tmp/trailmap24-glacier-terrain.5lsBx5/`, `/tmp/trailmap24-glacier-contours.xznBBd/contours-edge-pruned.pmtiles`, `/tmp/trailmap24-glacier-graph.sBa0W2/`, `/tmp/trailmap24-glacier-elevation.phnQTW/`, `/tmp/trailmap24-glacier-carto.nN8YLm/`.
- Tahoe: `/tmp/trailmap24-tahoe-base.EhCgOF/base.pmtiles`.
- Yosemite: `/tmp/trailmap24-yosemite-base.Fs2JNU/yosemite-national-park-base.pmtiles`.

## Device and Automated QA

Release build 24 succeeded and passed strict code-sign verification. CoreDevice confirmed an in-place install of version `0.9 (24)` on the paired iPhone 15 Pro. iOS reported the device was locked when asked to launch, so installation is verified but physical interaction is not.

The macOS host pack smoke passed (catalog state, repository validation and persistence, cross-source rejection, same-source update and production archive import). Swift parse and diff whitespace checks passed. The 33 Node contracts and terrain smoke passed. Two focused Python terrain projection regressions passed. Catalog source tests do not substitute for a live download, a download interruption, or an installed pack working offline.

Simulator evidence: Library grouping and direct Included Routes search passed. The GeoPDF and Map Repositories test passed after correcting an accessibility selector; it verifies disabled elevation/routing, `Line` as the route mode, an unsaved state, and the Settings destination. The mixed-route test verified `Saved` after the write and found the route in its Library group, but timed out waiting for the map picker after opening Navigate. Full save/edit/revert/failure coverage, physical workflows and multi-scale shield screenshots are not established by these checks.

Simulator captures: build-23 Library `/tmp/trailmap23-library-after.png`, build-24 Library `/tmp/trailmap24-attachments/48F69696-7090-4C0E-8739-E7D7AF5ADB6C.png`, GeoPDF disabled controls and unsaved indicator `/tmp/trailmap24-attachments/9A0577F5-9A1F-4DC2-A7EB-FBCAAE92562D.png`, Map Repositories `/tmp/trailmap24-verified-captures.LxsurS/0A62E98D-95E8-4D60-93F2-D5F0410C593A.png`.

## Distribution

The confirmed official location is `Thompson818/trailmap-region-packs`. The repository and raw catalog endpoint returned HTTP 404 from this session, and no authenticated GitHub integration was available. No repo or assets were published. Information on the producer contract, license gates, source pinning and safe catalog publication is in `data-pipeline/PACK-DISTRIBUTION.md`.

## Follow-up staging

- Yosemite now has a complete **local QA archive** at `/tmp/trailmap25-yosemite-qa.IkVgdw/yosemite-overview-qa.trailmappack`. It combines the staged overview basemap with a new sidecar generated from the same extracts and the repaired NPS boundary: 7,326 trail features, one boundary feature, 8,327 search entries, and 479 peaks. The QA revision keeps the existing coverage envelope and uses unchanged terrain, routing, and elevation files. The archive inventory and ZIP CRCs passed; the schema-v2 route validator accepted all 50 existing routes under the QA revision. It was not installed or published and does not claim a new footprint.
- Glacier: sampled the old grid, staged grid, and the native z13 Terrarium source at Logan Pass, Mount Cleveland and Lake McDonald. The staged grid was within 0.18 m of the source at all three sites. The Logan Pass discrepancy against the approximate reference was also present in the old grid; it was not introduced by the expanded-grid resampling. A 25 m sampling audit of all 50 included lines found no new graph proximity gaps across 27,498 points. Proximity is not proof of directed connectivity; routing and regenerated catalog QA remain open.

## Expanded Glacier QA

`/tmp/trailmap-expanded-glacier.xpQ6RU/glacier-expanded-qa.trailmappack`
assembles the rebuilt components with the 5 km MultiPolygon footprint.
The candidate covers the full NPS boundary. All 42,935 nonzero legs of
the 50 included routes match directed edges in the rebuilt graph. Profiles
were recomputed using the candidate elevation grid at 25 m spacing
(27,498 samples, none missing; largest gain change 9.6 m). The catalog
validator and current app importer smoke accepted the archive, and the
three PMTiles passed rectangular-envelope coverage parity.

The candidate is not an in-place upgrade yet. Its mask excludes areas
within the currently mapped rectangle, including approximate gateway
locations at Babb and Columbia Falls. Preserve the approaches before
offering the candidate as an update, and check the resulting shape,
route access, and map rendering in the app. The live Glacier release
still advertises existing coverage only.

The subsequent `glacier-expanded-gateways-qa.trailmappack` in that same
directory restores the tested US 2/MT 486 and US 89 approaches without
changing the acquisition envelope. It passed the importer and 50-route
catalog validation. The 693 road probes reached 86 base and 13 terrain
tiles, all present. Two of the 86 high-zoom contour tiles were absent;
confirm whether those tiles legitimately contain no contour lines. This
does not establish parity with every previously mapped area or visual
quality in the app. The QA archive was not published.

## Build 26 — transfer progress, pack icons, compressed v2 catalog

- Transfers are byte-progress tracked (delegate-based URLSession download)
  with downloading/verifying/installing phases. Library renders them as leaf
  rows in a Downloads list section: dash prefix, region icon, linear progress
  bar, status text, Cancel/Dismiss. The installer sheet rows show the same bar.
  Downloads continue after the sheet closes; cancellation removes the row.
- Packs now carry `icon.png` (non-required manifest artifact). The app renders
  the installed pack icon first, then bundled assets, then the generic symbol;
  cache invalidated on install/remove. New Shasta silhouette icon designed to
  match the existing set.
- v2 archives repacked with deflate level 6 (app extractor already supported
  method 8): Shasta 30→24 MiB, Tahoe 53→47, Yosemite 197→163, Glacier
  existing-coverage 118→103 MiB in test. Published Glacier is instead the
  expanded pack `glacier-expanded-v1-github1` (192 MiB deflated): full park
  coverage, padded irregular footprint, US 2/MT 486 and US 89 gateway
  approaches verified present, 693 road probes reach 86 base + 13 terrain
  tiles (all present), the two absent z15 contour tiles cover valley floor
  with 12.9 m relief so no contour line legitimately crosses them.
- Validation: all four v2 archives passed the real installer smoke path
  (deflate extraction, artifact sha256, footprint, catalog-driven install);
  route catalogs valid 19/50/50/50. Anonymous HEAD checks match catalog byte
  sizes; anonymous Shasta download sha256 matches catalog exactly.
- Build 26 signed and installed on iPhone 15 Pro; version verified on device.
