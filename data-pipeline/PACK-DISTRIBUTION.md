# Online region pack distribution

Contract for the iOS "Available to download" lane in `TrailMap/OfflinePacks.swift`.
This document covers the wire format and client behavior only; licensing and
publishing policy are owned separately.

## Catalog endpoint

- The official HTTPS URL comes from `TrailMapPackCatalogURL` in `TrailMap/Info.plist`.
  The chosen public owner and repository is `Thompson818/trailmap-region-packs`.
  Use stable releases and manual downloads/updates.
- DEBUG builds additionally honor a `-qa-pack-catalog-url <https-url>` launch
  argument for QA fixtures. Users can explicitly add custom HTTPS catalogs
  in Settings; do not silently import sources from links in catalog bodies.
- The catalog is a single latest-only JSON document. There is no delta feed;
  clients re-fetch the whole document.

## Catalog document (schemaVersion 1)

```json
{
  "schemaVersion": 1,
  "packs": [
    {
      "regionID": "glacier-national-park",
      "name": "Glacier National Park",
      "revision": "2026-12-29.1",
      "replaces": ["2026-06-01.3"],
      "generationDate": "2026-12-29T18:30:00Z",
      "packKind": "standard",
      "routeIndex": {"url": "https://example.org/glacier-route-index.json", "schemaVersion": 1},
      "bytes": 41234567,
      "sha256": "<64 lowercase-or-uppercase hex chars>",
      "downloadURL": "https://github.com/OWNER/trailmap-region-packs/releases/download/TAG/file.trailmappack"
    }
  ]
}
```

Client-side validation rejects the whole catalog when any entry has:

- `schemaVersion` other than `1`
- a duplicate `regionID`, or a `regionID` outside `^[A-Za-z0-9_-]+$`
- `bytes` outside `22...1_073_741_824` (same bounds as archive validation)
- a `sha256` that is not exactly 64 hex characters
- a `downloadURL` that is not HTTPS

`regionID` is the stable pack ID across revisions and display-name changes;
`id` on the client mirrors it. `revision` identifies the pack contents and is
an opaque string matched literally, never sorted or interpreted as a date.
`replaces` is an ordered, explicit list of revisions of that region superseded
by the new revision. An update requires a literal match in this list and obeys
repository pinning; neither a different revision nor a later generation date
implies replacement. `schemaVersion` indicates wire-format compatibility, not
content age: catalogs and archive manifests remain at version 1, and a new
content revision does not require a schema bump.

### Optional pack metadata

Both the archive manifest and the catalog entry may carry `generationDate`
(an RFC 3339 UTC timestamp string, e.g. `2026-12-29T18:30:00Z`) and `packKind`.
The generation date describes when the pack was generated; it is not used to
order revisions or decide upgrades. Legacy manifests and catalog entries may
omit either field: the generation date is then unknown and the effective kind
is `standard`.

| `packKind` | Supports routes |
| --- | --- |
| `standard` | Yes |
| `ultralight` | No |
| `thru-hike` | Yes |

Route capability does not guarantee that routes are included or indexed. An
explicit unknown kind is a decode error, not a fallback to `standard` that
could enable routes for an unsupported kind. GeoPDF remains a separate import
type, not a pack kind.

### Optional remote route index (schemaVersion 1)

An entry's optional `routeIndex` descriptor contains an HTTPS `url` and the
`schemaVersion` of the separate index document. The index lists only routes
distributed with that pack revision; it must never include private custom
routes or other user data. It contains route IDs and display names, not
geometry:

```json
{
  "schemaVersion": 1,
  "regionID": "glacier-national-park",
  "revision": "2026-12-29.1",
  "routes": [{"id": "highline-trail", "name": "Highline Trail"}]
}
```

Keep route IDs unique within a pack and stable across revisions for the same
route, including when its display name changes. Do not reuse an ID for a
different route. Fetch the index only from a descriptor in the selected
repository's trusted catalog. Apply the repository's HTTPS trust rules
(absolute HTTPS URL without credentials or fragments; HTTP 200 on an HTTPS
final URL). A descriptor is not authorization to add or change a repository.
Before using the index, require a supported schema version matching the
descriptor and an exact `(regionID, revision)` match with that catalog entry.
Scope the result to that repository and pack tuple; do not apply it to another
source or revision.

A missing descriptor means the pack is unindexed, not that it has no routes.
An unavailable, invalid, or mismatched index also cannot confirm that a pack
has no routes. Only a validated index with an empty `routes` array confirms an
empty index for that pack revision.

Phase 1 implements manifest decoding only. The catalog and index examples
describe the contract for later integration; no production catalogs, archives,
endpoints, or publishing settings change.

## Download and install flow

1. The installer fetches the catalog with an ephemeral `URLSession`. HTTP 200
   on an HTTPS final URL is required; HTTP 404 maps to the actionable
   "Online map packs aren't available yet." message while Files import stays
   available.
2. Row state is derived only from catalog + installed/bundled revisions:
   `Installed` when the installed or bundled revision equals the catalog
   revision; `Update` only when `replaces` contains the installed revision
   and the repository is allowed to replace it;
   `Different revision installed` (disabled) on any other installed revision
   conflict; otherwise `Download`.
3. Different regions can download concurrently, with one active transfer
   per region. Transfers are owned by the app's pack store and remain visible
   in Library after the catalog sheet closes. `URLSession.download` verifies
   HTTP 200, HTTPS final URL, exact byte count, and SHA-256 — hashing runs off
   the main actor — before the archive is handed to the installer.
4. `OfflinePackStore.install(from:expectedPack:)` requires the archive
   manifest's `regionID` and `revision` to match the catalog entry before any
   destination mutation. The catalog-driven row state is re-checked after the
   download completes so a concurrent Files import cannot be silently
   overwritten.
5. Install commits are serialized. Install moves the previous revision to a unique sibling backup, moves the
   staged revision into place, saves `packs.json`, then registers the source.
   On failure the backup is restored; if the restore itself fails the backup
   is kept on disk and `PackError.rollback` is reported. This is recoverable
   in-process behavior, not crash-atomic.

An installed online pack is pinned to its catalog URL. Only that source can
offer updates to it, and only the official source can update a bundled or
legacy unpinned region. Exact revisions are still duplicates across sources.
Removing a repository does not remove installed maps; adding the same URL back
restores its eligibility to offer updates. Local Files import remains separate
and preserves an already recorded source pin.

## Publishing

Publish immutable `.trailmappack` archives as Release assets, not normal Git
blobs. Publish the catalog last, after downloading each asset anonymously and
verifying its byte count and digest. Before publication:

- Apply the [OSM credit and license](https://www.openstreetmap.org/copyright)
  and follow ODbL source/derivative data obligations; retain reproducible
  source information, notices, and legible map attribution.
  Create and Navigate no longer show the standalone credit overlay. Settings
  > Data sources and licenses retains the credit and copyright link. Before
  publishing, verify that attribution is discoverable from the map under the
  applicable guidance; the presence of a Settings entry alone is not release
  clearance.
- Record the actual USGS, NPS, USFS, PAD-US and Terrarium sources, revisions
  and credits. Tile encoding alone does not identify the license of a DEM.
- Audit curated route geometry provenance and exclude user files. For Tahoe,
  stage a vector-only export without the legacy GeoPDF bytes or manifest
  entry unless its exact layers and distribution rights are documented.
  Do not remove the bundled PDF as a shortcut: legacy iOS registration uses it.
- Assign a new revision to modified packs. Regenerate the included catalog's
  compatible-map revision and dependency digests, update the manifest and
  verify the actual archive inventory.

For the first-device trial, leave the target region uninstalled on the test
phone. In Library > Import Offline Region Maps, select the official source,
download the new region, confirm the row switches to Installed, and open the
map from Library. Repeat with network unavailable after relaunch: verify map
tiles, search and the included route picker. A Files import is a separate
test and cannot prove the GitHub download path.

## Archive compression and icons

Region archives are zip files deflate-compressed at level 6. The app's
extractor verifies CRC-32 and supports both stored and deflated members;
compression saves roughly 7-13% on the wire because PMTiles and SQLite
payloads are already compressed internally. Producers must not require
newer zip features (zip64-only structures, encryption, or methods other
than 0/8).

Every pack carries `icon.png`: a 128x128 black-on-transparent silhouette
glyph, registered in the manifest as a non-required `icon` artifact. The
app renders it as a template image in Library and transfer rows; packs
without one fall back to bundled assets and the generic map symbol.
When the icon or any other byte changes, bump the revision and extend
`replaces` in the catalog so existing installs update cleanly.

## Coverage release gate

Generate a padded, version-1 MultiPolygon plan from authoritative GeoJSON
with `plan_pack_footprint.py` (`shapely>=2`, `pyproj`). Keep the rectangular
`coverage` envelope for acquisition and framing, and use optional `footprint`
for the usable polygon. Validate topology, all components and holes; this
contract does not support dateline-crossing regions.

Pass `--access-corridors PATH` for each authoritative gateway/approach
fixture to preserve it before applying the metric buffer. Do not substitute a
park-only polygon for an existing area if it removes useful approaches:
Yosemite's 5 km park-only candidate drops the connection into Lee Vining,
and Tahoe's wilderness-only candidate drops South Lake Tahoe.

Glacier's current rectangle covers about 85.57% of the NPS park polygon. The
5 km candidate envelope is approximately `[-114.54329, 48.18874, -113.17439,
49.04606]`; 43 of its 172 highest-detail intersecting DEM tiles were absent in
the existing archive. **Do not advertise this as coverage** until verifying the
rebuilt base, DEM, routing/elevation, contours, labels, places, and included
routes at the new extent. Test the actual installed pack offline.
