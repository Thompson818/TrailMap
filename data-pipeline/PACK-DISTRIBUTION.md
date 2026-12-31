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
  ],
  "routesIndex": {
    "url": "https://github.com/OWNER/trailmap-region-packs/releases/download/routes-index-2026-01/routes-index-7f3c.example.json.gz",
    "schemaVersion": 2,
    "encoding": "gzip",
    "bytes": 183442,
    "sha256": "<64 lowercase hex of exact compressed bytes>"
  }
}
```

The top-level `routesIndex` descriptor is optional. Older clients ignore it.
A malformed or unsupported route index must never make an otherwise valid map
pack uninstallable; it only makes repository-wide route search unavailable.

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
  "routes": [{"id": "highline-trail", "name": "Highline Trail", "distanceMeters": 17700, "gainMeters": 1200}]
}
```

`distanceMeters` and `gainMeters` are optional, non-negative finite JSON
numbers in meters. Either or both may be omitted when unknown; consumers must
treat absence as unknown rather than zero. They are scalar summary metadata
for search rows, not geometry, and are compatible with row consumers that use
only `id` and `name`. No other route-level fields are part of schemaVersion 1
yet: coordinates, geometry or profile blobs, bounding boxes, provenance blobs,
and user data must remain in the pack or its private build records.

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

#### Producing and validating the artifact

`scripts/build-route-index.py` is the producer-side reference implementation.
It reads a schema-v2 `routes.sqlite`, requires `PRAGMA user_version=2`, checks
the database `regionID` and `compatibleMapRevision` literally against the
public catalog tuple, requires every row to be `published`, requires unique
lowercase slug IDs and non-empty names, and emits no geometry or profile data.
Rows are sorted by ascending route ID because IDs are stable even when display
names change. The canonical artifact is UTF-8 compact JSON with one trailing
newline, fixed key order, no timestamps, and integral metric values emitted
without a fractional suffix. Its default cap is 1 MiB; the CLI report always
includes the route count, actual byte count, and cap.

```sh
python scripts/build-route-index.py build \
  --database path/to/routes.sqlite \
  --region-id glacier-national-park \
  --revision 2026-12-29.1 \
  --output glacier-route-index.json \
  --json

python scripts/build-route-index.py validate \
  --index glacier-route-index.json \
  --region-id glacier-national-park \
  --revision 2026-12-29.1 \
  --json
```

The producer includes documented `distanceMeters`/`gainMeters` metrics by
default for useful search rows; `--no-metrics` emits the minimal `id`/`name`
rows. The positional input form and flat `--mode build`/`--mode validate`
spellings are also accepted for release-script compatibility. Validate mode
checks the schema version, exact region/revision strings, byte cap, required
and allowed keys, unique IDs, canonical ordering, non-empty names, and metric
types. It rejects duplicate IDs and revision mismatches with exit status 1.
Checksums and byte counts are useful local release evidence, but they are not
fields in the schemaVersion-1 index or its catalog descriptor; do not invent
them there.

If any producer or index validation step fails, leave `routeIndex` absent.
That means the pack is unindexed; do not represent the routes as searchable
from remote index data and do not treat the failure as approval.

Phase 1 implements manifest decoding only. The catalog and index examples
describe the contract for later integration; no production catalogs, archives,
endpoints, or publishing settings change.

### Repository-wide routes index (schemaVersion 2)

For unified cross-repository route search, the preferred artifact is one
small immutable gzip-compressed index per repository, referenced by the
optional top-level `routesIndex` descriptor shown in the catalog example.
The descriptor is additive to catalog schemaVersion 1; it does not replace or
alter per-pack install validation. Its compressed artifact is validated by
exact byte count and SHA-256 before decompression. Unsupported or invalid
index data affects only route search, never pack installation.

The schema-v2 artifact is repository-neutral JSON with format
`trailmap-routes-index`; pack sections are keyed by exact `regionID` and
`packRevision` and contain public route metadata only: stable route IDs,
names/normalized names, trip type, summary metrics, bounds, endpoints,
revisions, and source-qualified difficulty/area metadata. It must not contain
geometry, elevation profiles, provenance payloads, custom/user data, URLs,
or executable content. Absence of a pack section means unindexed/unknown;
only a validated empty `routes` array means no routes for that exact indexed
pack revision.

The artifact is bound externally by `(repository catalog URL, artifact sha256,
regionID, packRevision, routeID)`. Every indexed section must exactly match
the candidate catalog's region ID, revision, name, and pack kind. Missing
sections are allowed; extra or mismatched sections invalidate the whole
artifact. Resource caps are release gates, not targets: at most 2 MiB
compressed, 8 MiB decompressed, 512 packs, 20,000 routes per artifact, and
2,000 routes per pack. `ultralight` sections must not contain routes.

Generate the artifact deterministically from validated schema-v2
`routes.sqlite` files, never from divergent hand-written route rows. Use
canonical JSON, sorted packs/routes, gzip level 9 with zero modification time,
no stored filename, and a publisher-supplied frozen release timestamp. Build
twice from the same inputs and require the same compressed SHA-256. Publish
immutable pack and index assets first, verify them anonymously, and update
`catalog.json` last. See `Plans/TrailMap-Repository-Route-Search.md` for the
full client cache, privacy, merge, install-action, and validation contract.
The legacy per-pack schemaVersion-1 form above remains compatibility history;
new unified search implementations should use the repository-wide schema-v2
artifact.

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

For a pack that will advertise the per-pack schemaVersion-1 compatibility
index, generate the catalog `routeIndex` descriptor only in the
verified-release flow:

1. Validate the exact staged archive inventory and schema-v2
   `routes.sqlite` locally, then upload the immutable `.trailmappack` release
   asset.
2. Download that pack asset anonymously, without GitHub credentials or a
   browser session, and verify the expected byte count and SHA-256 before
   trusting the revision for publication.
3. After that anonymous pack verification, run
   `scripts/build-route-index.py build` against the same retained
   `routes.sqlite`, using the exact public `regionID` and pack `revision`.
   Run the tool's `validate` mode on the resulting JSON. Publish that small
   index as its own immutable HTTPS release asset, download it anonymously,
   and validate the downloaded copy against the same tuple and byte cap.
4. Only then materialize the catalog field as
   `"routeIndex": {"url": "<final anonymous HTTPS asset URL>", "schemaVersion": 1}`.
   The schemaVersion-1 descriptor has no digest or byte-count fields; record
   those only as external release evidence if desired. Publish the catalog
   last. If any verification fails, omit `routeIndex` rather than marking the
   revision searchable from an invalid index.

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
