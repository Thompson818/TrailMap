# Cross-repository route metadata and install-aware route search

**Status:** architecture proposal only. Do not edit production Swift or production catalogs from this plan. A machine-readable schema example is in `build/route-search-fixtures/`; it is test fixture data, not a catalog.

## Decision summary

Use a **small, immutable, compressed `routes-index` artifact per repository**, referenced once from that repository's existing `catalog.json`. Do **not** embed per-route rows directly in `catalog.json`, and do **not** require one network request per pack. Generate per-pack route metadata deterministically from the same validated `routes.sqlite` that ships in the immutable pack, merge those fragments into one repository-level artifact, compress it deterministically, hash the exact compressed bytes, upload it as an immutable release asset, and only then update the mutable latest-only catalog pointer.

The route index contains only public metadata needed for search, disambiguation, and install decisions. It never contains route geometry, elevation profiles, private custom routes, per-keystroke queries, user location, or authorization to change repositories/downloads. Search executes entirely on-device after the small artifact is fetched and validated. A large `.trailmappack` download starts only after the user explicitly chooses Install or Update, through the existing `OfflinePackStore.startDownload` path.

## Current constraints found in the implementation

- Repositories are already independent HTTPS catalog endpoints. `MapRepository` normalizes HTTPS URLs and its identity is the normalized catalog URL (`TrailMap/OfflinePacks.swift:436-461`). Multiple built-in repositories are configured in `TrailMap/Info.plist:97-126`; `MapRepositoryPreferences` concatenates officials and custom repositories (`OfflinePacks.swift:476-546`). Catalog loading is intentionally per-repository concurrent and isolated (`OfflinePacks.swift:681-714`).
- The online catalog already reserves a per-pack `routeIndex` descriptor (`OfflinePacks.swift:559-588`), validates its URL shape, and deliberately does not reject pack installation for an unknown positive index schema (`Tests/PackTransferRecoverySmoke.swift:596-631`). Phase 1 does not fetch it. `data-pipeline/PACK-DISTRIBUTION.md:78-111` defines only a minimal schema-v1 per-pack index with route IDs and names.
- Installed included routes live in package-owned `routes.sqlite`; summaries already carry name, normalized name, trip type, metrics, bounds, start coordinate, and route revision (`TrailMap/IncludedRouteCatalog.swift:5-27`). SQLite loading queries metadata without decoding geometry (`IncludedRouteCatalog.swift:117-173`), while install validation checks schema, region, catalog revision, compatible map revision, referential integrity, and `quick_check` (`IncludedRouteCatalog.swift:230-250`, `OfflinePacks.swift:1305-1345`).
- The package contract requires schema-v2 `routes.sqlite`, immutable `catalogRevision`, exact `compatibleMapRevision`, stable lowercase route IDs, atomic package replacement, and no user routes in the artifact (`Plans/TrailMap-Route-Package-Contract.md:19-43`, `45-115`, `149-163`).
- Library access is currently scoped to an installed map: `includedCatalog`, overlap filtering, typed IDs, and lazy detail resolution are in `TrailMap/Library.swift:603-636`.
- `NavigationRoutePickerSheet` receives a preassembled local `[NavigationRouteChoice]` list and filters only by name (`TrailMap/TrailMapApp.swift:339-565`). The choices are only custom routes owned by the current map plus included routes for that map (`TrailMapApp.swift:2595-2617`). `TahoePlacePicker` also searches only those current-map choices (`TrailMapApp.swift:1957-2097`, especially `1980-1986`). `presentSearchedRoute` assumes geometry is already locally resolvable (`TrailMapApp.swift:2925-2951`). There is no cross-repository or uninstalled-pack route result today.
- Existing pack install/update state already knows exact repository, catalog entry, installed revision, replacement consent, transfer state, and conflicts (`OfflinePacks.swift:599-637`, `1212-1228`, `1571-1601`). The new search should reuse those decisions rather than implementing a parallel install policy.

## Why not put rows in `catalog.json`?

| Option | Assessment |
| --- | --- |
| Embed route rows in `catalog.json` | Simplest first fetch, but it makes the mutable latest-only catalog grow without bound, rewrites every route row when any pack changes, confuses pack-catalog cache validation, and makes accidental geometry/large metadata more likely. It also forces clients to download all rows even when a repository malformed one pack entry. Not recommended beyond the descriptor itself. |
| One compressed index per pack revision | Strong immutable scoping, but N requests per repository and duplicate overlapping routes. A repository catalog refresh could require many small fetches; partial pack-index failures would be common. Useful as a build intermediate, not the primary client artifact. |
| **One compressed immutable index per repository catalog publication** | One small extra request per repository, atomic consistency for that repository's advertised pack revisions, independent digest/caching, and natural batch generation. Missing per-pack sections still preserve the tri-state indexed/empty/unknown semantics. Recommended. |

The pack catalog itself remains schema version 1. Add an optional top-level `routesIndex` field; older clients ignore it. Do not bump the pack-catalog schema merely for this additive optional field. The minimal schema-v1 per-pack `routeIndex` already documented remains reserved legacy compatibility; it is insufficient for the unified feature because it lacks digest/size, metrics, bounds, and repository-wide atomicity.

## Wire contract

### 1. Repository catalog extension

`catalog.json` may add one top-level field beside `schemaVersion` and `packs`:

```json
"routesIndex": {
  "url": "https://github.com/OWNER/REPO/releases/download/routes-index-2026-01/routes-index-7f3c....json.gz",
  "schemaVersion": 2,
  "encoding": "gzip",
  "bytes": 183442,
  "sha256": "<64 lowercase hex of exact compressed bytes>"
}
```

Validation rules for this descriptor:

| Field | Rule |
| --- | --- |
| `url` | Absolute HTTPS URL, at most 2048 bytes, no username/password or fragment. Normalize host lowercase and remove default port 443 using the same rules as repositories. The URL should be immutable/content-addressed or release-versioned. |
| `schemaVersion` | Positive integer at catalog decode time. Only `2` is consumable by this feature; unknown newer schemas make the index unavailable, never the map pack uninstallable. |
| `encoding` | Required nonempty compression token, at most 32 ASCII characters. For schema 2 it must be exactly `gzip`; unknown tokens in future schemas are merely unsupported. This is artifact compression, not HTTP `Content-Encoding`. |
| `bytes` | Exact compressed artifact byte count, `32...2_097_152`. |
| `sha256` | Exactly 64 lowercase hex characters. Digest is over the exact compressed artifact bytes as published, before decompression. |

A malformed or mismatched `routesIndex` must not make otherwise valid map packs unusable. Mark that repository's route-index status invalid/unavailable. Keep the stricter legacy per-pack `routeIndex` behavior unchanged for existing catalog entries.

### 2. `routes-index` artifact, schema version 2

Top-level JSON, UTF-8, no BOM:

```json
{
  "format": "trailmap-routes-index",
  "schemaVersion": 2,
  "indexRevision": "routes-index-2026-12-31.1",
  "generatedAt": "2026-12-31T00:00:00Z",
  "producer": {"name": "trailmap-data-pipeline", "version": "1"},
  "packs": []
}
```

Required top-level fields:

| Field | Rule |
| --- | --- |
| `format` | Exact string `trailmap-routes-index`. |
| `schemaVersion` | Exact integer `2`. |
| `indexRevision` | Opaque revision string, 1-128 characters, no control characters. Change it when content changes; display/debug only, never a substitute for the SHA-256. |
| `generatedAt` | RFC 3339 UTC timestamp ending in `Z`. |
| `producer` | Object with required `name` and `version`, each 1-80 characters without control characters. No personal names, machine paths, or secrets. |
| `packs` | Array, possibly empty, at most 512 pack sections. |

Each pack section:

| Field | Rule |
| --- | --- |
| `regionID` | Required; `^[A-Za-z0-9][A-Za-z0-9_-]{0,79}$`; unique within the artifact. |
| `packRevision` | Required exact immutable pack revision advertised by this repository catalog; 1-128 characters, no control characters. |
| `packName` | Required display name, 1-160 characters, no control characters. Must exactly match the catalog entry for cross-validation. |
| `packKind` | Required `standard`, `ultralight`, or `thru-hike`, matching the catalog entry/effective kind. `ultralight` sections must have no routes. |
| `routeCatalogRevision` | Optional/null. Required when `routes` is nonempty; 1-128 characters, no control characters. Must match the `includedRoutes` SQLite catalog revision. |
| `routeCatalogSha256` | Optional/null. Required when `routes` is nonempty; exactly 64 lowercase hex chars, the SHA-256 of the shipped `routes.sqlite` file. Null means absent; if either route-catalog field is non-null, both must be non-null. |
| `routes` | Required array. At most 2,000 routes in one pack and 20,000 routes in the whole artifact. An empty array is an authoritative statement that this indexed pack revision has no included routes. |

**Presence semantics:** a pack section means the publisher asserts a complete route list for that exact `(repository, regionID, packRevision)`. Absence means *unindexed/unknown*, not empty. This preserves the existing rule that only a validated empty index confirms no routes.

Each route object:

| Field | Rule |
| --- | --- |
| `id` | Required stable route ID, 1-128 chars, `^[a-z0-9]+(?:-[a-z0-9]+)*$`; unique within the pack. IDs must not be reused for a different route. |
| `name` | Required display name, 1-160 characters, no control characters. Duplicate names are legal. |
| `normalizedName` | Required search key, 1-256 characters, no control characters. Producer normalization is Unicode NFKC, case-folded, combining marks removed, whitespace trimmed/collapsed. |
| `tripType` | Required `out-and-back`, `loop`, or `point-to-point`. |
| `distanceMeters` | Required finite number, `0...10_000_000`. |
| `gainMeters` | Required finite number, `0...1_000_000`. |
| `lossMeters` | Optional/null finite number, `0...1_000_000`. |
| `bounds` | Required object `{west,south,east,north}`; finite WGS84 degrees; longitude `-180...180`, latitude `-85...85`, west < east, south < north. Dateline-crossing packs remain out of scope, consistent with current pack coverage. |
| `startCoordinate` | Optional/null `[longitude,latitude]`, finite and within longitude/latitude ranges. |
| `startName`, `endName` | Optional/null, each at most 160 characters, no control characters. |
| `routeRevision` | Required integer `1...2_147_483_647`; increments when route content changes while the stable ID is retained. |
| `updatedAt` | Required RFC 3339 UTC timestamp ending in `Z`. |
| `aliases` | Optional array of at most 8 unique alternative public names, each 1-120 characters, no control characters. |
| `difficulty`, `difficultySource` | Optional pair: either both absent/null or both nonempty; `difficulty` at most 80 chars and source at most 160 chars. Do not infer values. |
| `area`, `areaSource` | Optional pair: either both absent/null or both nonempty; `area` at most 120 chars and source at most 160 chars. Do not infer values. |

Forbidden in route objects and pack sections: `geometry`, `geometryBlob`, `profile`, `profileBlob`, `provenance`, `user`, `custom`, URLs, and HTML-bearing fields. Unknown non-forbidden fields are ignored by clients for forward-compatible minor additions; producers may use `x-` prefixed extension keys but must not depend on them for correctness. Any semantic change to identity, presence, integrity, units, or required fields requires schema version 3.

Artifact-wide caps:

- compressed bytes: `32...2_097_152` (2 MiB)
- decompressed JSON bytes: at most `8_388_608` (8 MiB)
- packs: at most 512
- total routes: at most 20,000
- routes per pack: at most 2,000
- repository catalog JSON: cap at 1 MiB when implementing the fetch path

These are security/resource caps, not product targets. If a real repository exceeds them, introduce a schema-v3 sharding plan rather than weakening validation ad hoc.

### 3. Compression and reproducibility

- The artifact is a gzip file whose compressed bytes are exactly `bytes` and whose SHA-256 is exactly `sha256` from the catalog descriptor. Producers must serve it as a binary artifact (`application/gzip` or `application/octet-stream`) without HTTP `Content-Encoding` transformation; if a client receives transformed bytes and the digest does not match, the artifact is invalid.
- Decompression is streaming or size-capped. Reject gzip trailing garbage, multi-member concatenation, decompressed output over 8 MiB, invalid UTF-8, JSON top-level non-object, wrong types, duplicate IDs, NaN/infinity, and cross-catalog mismatches.
- For reproducible output, serialize canonical JSON as UTF-8 without BOM, sorted object keys, compact separators, deterministic array ordering (`packs` by `regionID`, routes by `id`), no NaN/infinity, and one trailing newline. Use gzip level 9 with zero mtime and no stored filename. `generatedAt` is a publisher-supplied release timestamp passed as input for that publication, never the current clock captured independently by each build attempt. Validate by building twice from the same inputs and comparing SHA-256.
- The compressed artifact is immutable. Never overwrite a URL with different bytes. Prefer a release asset or object key containing the digest or `indexRevision`.

## Catalog/index consistency rules

The artifact is deliberately repository-neutral so it can be mirrored byte-for-byte. The binding to a repository is external and exact:

`(repository normalized catalog URL, artifact sha256, regionID, packRevision, routeID)`.

Validation requires:

1. Every artifact pack section has a catalog pack with exactly the same `regionID`, `revision`, `name`, and effective `packKind`.
2. No artifact section may reference an absent region or a different revision.
3. Missing sections are allowed and mean unindexed/unknown.
4. Any extra, duplicate, mismatched, or semantically invalid section invalidates the whole artifact, not just that row. The artifact is an atomic snapshot.
5. `routeCatalogSha256` is producer-consistency metadata. The whole pack archive SHA-256 already pins the exact manifest and `routes.sqlite`; after installation the local SQLite is authoritative. The search client should report/log inconsistency but must not block map installation solely because optional route-search metadata disagrees.
6. The index cannot add repositories, alter pack URLs, authorize updates, or override `replaces`/source pinning. It contains no URLs.

## Generation and publication flow

1. Build and validate the schema-v2 `routes.sqlite` exactly as required by the route-package contract.
2. Extract metadata rows from that validated SQLite, not from a divergent sidecar or hand-authored JSON. Verify bounds contain decoded geometry, distance/gain consistency, difficulty/area source pairs, stable IDs, and duplicate-name expectations in the existing route validator.
3. Produce a deterministic per-pack fragment containing the exact `regionID`, pack revision/name/kind, route catalog revision, and `routes.sqlite` SHA-256.
4. Merge fragments for the candidate repository catalog. Sort packs/routes deterministically. Include only packs that are actually indexed; do not emit placeholder sections for ungenerated indexes.
5. Validate the merged artifact against the candidate catalog and every cap/rule above. Build twice and require the same compressed SHA-256.
6. Upload pack archives and the routes-index artifact as immutable release assets. Anonymously download and verify bytes/digests.
7. Update `catalog.json` last with exact pack entries and the root `routesIndex` descriptor. Verify the public catalog and descriptor anonymously.
8. Never delete immutable index assets referenced by a published catalog. Because they are small, prefer retaining old release assets rather than imposing aggressive deletion; this improves offline/refresh recovery and auditability.

This preserves the existing model: pack archives and route SQLite contents are immutable/reproducible; the latest-only repository catalog is a mutable pointer updated atomically last. The index artifact itself is immutable even though the pointer changes. For audit reproducibility, the publisher should archive the exact candidate `catalog.json` bytes with the release/commit and record their SHA-256 in the release report. Clients can also hash each validated catalog snapshot locally for freshness diagnostics; neither use requires a catalog wire-schema change.

## iOS data-flow architecture

Add a production module such as `TrailMap/RepositoryRouteSearch.swift` in a later implementation; do not place all of this in `TrailMapApp.swift`.

```text
MapRepositoryPreferences.repositories
  -> existing per-repository catalog fetch/aggregator
  -> RepositoryRouteIndexStore refresh
       catalog validation + snapshot persistence
       descriptor selection/dedup by sha256
       small artifact fetch (never pack download)
       SHA-256 + gzip cap + schema validation + catalog cross-check off MainActor
       per-repository status published on MainActor
  -> UnifiedRouteSearchService
       custom routes from MapLibrary (private, local-only)
       installed included rows from MapLibrary/IncludedRouteCatalogLoader
       validated remote rows from RepositoryRouteIndexStore
       merged/deduped presentation results
  -> TahoePlacePicker and NavigationRoutePickerSheet
```

Implementation responsibilities:

- `RepositoryRouteIndexDescriptor`: new Codable type for the root descriptor. Decode it lossily/separately from the pack list: a wrong-type or malformed root value becomes an index-status error, never a catalog decode failure. Keep the existing pack-level `RouteIndexDescriptor` unchanged for compatibility.
- `RepositoryRouteIndexArtifact`, `RepositoryRouteIndexPack`, and `RepositoryRouteIndexRoute`: portable Codable models plus a non-UI validator. Codable alone is insufficient; validate ranges, strings, duplicate pack/route IDs, conditional pairs, forbidden fields, and catalog consistency.
- `RepositoryRouteIndexStore`: `@MainActor` state owner. Network/hash/decode work runs in detached tasks. It publishes `[repositoryID: RouteIndexRepositoryStatus]` and immutable snapshots. It never starts pack downloads.
- `UnifiedRouteSearchService`: query-time merger. It must not perform network IO per keystroke. Query matching is local over name, normalized name, aliases, area, start/end names, pack name, and repository name.
- Cache location: `Application Support/TrailMap/RouteSearch/v1/`, excluded from backup, with file protection complete-until-first-user-authentication where available. Store artifacts content-addressed as `artifacts/<sha256>.json.gz`. Store each validated raw catalog response as `catalogs/<sha256(repositoryID)>.json` plus an atomic sidecar `schemaVersion: 1` metadata object containing `repositoryID`, `fetchedAt`, `catalogSha256`, and `routesIndexSha256` when present. Validate bytes, digest, schema, and repository binding again on load. Corrupt cache deletion is always safe.

A SQLite search projection can be added later if measurements require it, but it is not required for the first implementation because artifact rows and input byte budgets are strictly capped. Initial performance targets: process one maximum-size artifact in under 1 second on the target phone, merge a 60,000-row synthetic corpus without dropping frames in the search UI, and keep local keystroke filtering p95 below 50 ms. If either target fails, add a schema-versioned SQLite projection without changing the wire format.

Global resource guardrails: project at most 60,000 remote rows and at most 24 MiB of validated uncompressed source JSON across all repositories. The byte budget is accounted from the validated artifact input size, before Swift object overhead; it is a security/resource bound, not a promise about heap use. Repositories beyond the deterministic budget are marked `overBudget` with a visible incomplete-results state; they must not crash or evict installed/local route access. Keep at most 32 MiB of compressed artifacts on disk. Evict unreferenced artifacts least-recently-used first. If even referenced artifacts exceed the disk budget, evict the least-recently-used referenced artifact and mark that repository cache-miss/stale; correctness never depends on cache retention because the digest can be fetched again.

## Identity, merge, and duplicate-name behavior

Use distinct identity layers:

- Custom route: existing custom route ID. Custom routes are never merged with included routes even when names match.
- Installed included route: existing typed identity `included:<regionID>:<routeID>`.
- Remote indexed route: `(repositoryID, regionID, packRevision, routeID)`.
- Mirror grouping key: `(regionID, packRevision, routeID)` across repositories.

Presentation model:

```text
UnifiedRouteSearchResult
  display metadata used for row rendering
  local: custom or installed-included reference, optional
  remoteCandidates: grouped remote references, possibly empty
  preferredRemote: selected official/installed-source/custom-source candidate
  alternateSourceCount
  availability/action state
```

Rules:

1. Never merge solely by route name or normalized name. Duplicate names remain separate unless their exact mirror grouping key matches.
2. Exact mirror copies across repositories may collapse into one row. Prefer a repository whose exact revision is installed, then official repositories in configured order, then custom repositories in insertion order, then normalized repository URL for determinism. The row still exposes the chosen repository exactly and an alternate-source count.
3. Different pack revisions are different candidates. Since revisions are opaque and cross-repository replacement authority is not transferable, do not guess which is newer.
4. If the route exists in an installed pack, show the installed local row as authoritative. Merge update information into that row when the advertised catalog revision explicitly replaces the installed revision; the user can still select the already-installed route offline and separately choose Update.
5. If a validated latest index has a section for the advertised pack revision and an installed route ID is absent there, badge the local row `Removed in latest update`. If the section is absent/unindexed, make no removal claim.
6. For duplicate names, row subtitles must show at least pack name plus area/start/endpoint or distance. Repository, exact pack revision, and route catalog revision must be available in the row detail/install confirmation and to accessibility in full, even if visually truncated.
7. Remote rows are not valid `activeRouteID` values. They become selectable included routes only after the exact pack is installed and its SQLite row loads locally.

## Install/update action flow

When a user chooses an uninstalled or updateable remote result:

1. Do not use a stale cached catalog as authorization. If online, revalidate that repository catalog immediately. If offline or revalidation fails, disable the action with `Connect to install` / `Availability couldn't be verified`.
2. Recompute state using the exact `OnlineRegionPack` and `MapRepository` through `OfflinePackStore.catalogState(for:from:)`.
3. `.download` shows an install confirmation with repository name, catalog URL host or detail, pack name, exact pack revision, download size, and a note that route geometry becomes available after installation. Confirming calls `OfflinePackStore.startDownload(_:from:)` once.
4. `.update` shows the same confirmation with installed revision -> replacement revision and preserves the existing source-pinning rules.
5. `.differentRevision` is disabled and explains that a different revision is installed; do not silently overwrite.
6. If a transfer for the region is active or failed, show the existing transfer progress/error state and use the existing cancel/retry behavior rather than queueing a duplicate.
7. After installation, pack registration and `syncInstalledPacks` make the local SQLite available. The row then becomes a normal installed included route; clear route-index/detail caches affected by the pack replacement as current install code already does for included catalogs.

Viewing a row, focusing a start coordinate, or opening the confirmation must not download the pack. There is no remote geometry preview in this phase; at most show metadata and a start-location focus.

## UX states and search behavior

Both route search surfaces should share one row/model implementation:

- `TahoePlacePicker` becomes a global search surface for places and routes. Keep its current rule that route results appear only after a nonempty query; require at least two non-whitespace characters before displaying remote repository rows.
- `NavigationRoutePickerSheet` remains the dedicated route picker. Add a scope control such as `This map` / `All maps`. `This map` preserves current behavior; `All maps` uses the unified service.
- Sections: `On this map`, `On other installed maps`, `Available in map packs`, and repository status/incomplete-results rows. Custom routes remain visually distinct from package-owned routes.

Required states:

| State | UX |
| --- | --- |
| Initial loading | Show local/custom/installed results immediately; a small `Checking route indexes…` status in the remote section. Never block search on network. |
| Fresh online ready | Remote rows show exact repository/pack identity and Install/Update state. |
| Offline with cache | Local rows normal. Cached remote rows are read-only, badged `Cached — availability not verified`; install/update disabled. |
| Offline without cache | Show `Remote routes unavailable offline`; local results unchanged. |
| One repository catalog fails | Show a per-repository warning only; other repositories and all local results continue. |
| Index fetch/integrity/schema failure | Mark only that repository's remote rows unavailable. Do not partially import rows from the bad artifact. |
| Unsupported future schema | `Route index format not supported by this app version`; packs still installable through the normal pack UI. |
| Stale cache after descriptor change | Do not mix the old artifact with the new catalog. Either suppress remote rows or present a clearly collapsed stale-read-only section backed by the matching old catalog snapshot. Prefer suppressing by default to avoid advertising revisions no longer published. |
| Empty result | Distinguish `No routes match` from `Some route indexes are unavailable`, and offer repository retry. |
| Route in ultralight/unsupported pack | Ultralight packs should normally be absent from the index. If present with routes, reject the artifact. No UI promise of routes based solely on pack kind. |
| VoiceOver | Every row label includes name, availability, repository, pack, distance/gain, and action; exact revision is included in the accessibility value/detail. |

## Offline behavior and partial failures

- Installed custom and included routes must work with no network and must not depend on remote-index cache validity.
- Cache validated catalog snapshots and immutable artifacts so a device that refreshed online can still answer `Does a route exist in a downloadable pack?` offline. Because installation is impossible offline, these rows are informational only.
- A catalog failure permits use of the matching last-good catalog+artifact snapshot as stale read-only data. An integrity or validation failure never permits use of the failed bytes.
- If the descriptor digest is unchanged and a validated artifact is already cached, it is current by content identity even if re-downloading it fails; no network copy is needed.
- If one repository is slow, malformed, offline, unsupported, or over budget, other repository results are unaffected. This mirrors `MapRepositoryCatalogAggregator`'s existing per-completion isolation.
- Cache/schema migrations are local-only and disposable. Namespace the cache as `RouteSearch/v1`; delete and rebuild it when local cache semantics change. User custom routes and installed packs are never migrated or invalidated by this cache.

## Route replacement, renaming, and removal

- Same logical route, changed content: retain route ID, increment `routeRevision`, publish a new immutable route-catalog revision and compatible map revision. Search dedupes by the stable ID within the pack identity and shows update state from the pack catalog.
- Renamed route: retain route ID; change `name` and `normalizedName`. Do not create a new route solely for a display-name edit.
- Removed route: omit it from the new `routes.sqlite` and from the new index. Atomic replacement of the repository snapshot prevents zombie remote rows. Existing install/update behavior must clear an active included route if its package update no longer contains that ID, without touching custom routes; add regression coverage around `IncludedRouteCatalogLoader.clearCache`, `syncInstalledPacks`, and `pruneActiveRoute`.
- Replaced identity: the current contract does not allow reusing an ID for a different route. If a publisher intentionally retires an ID and introduces another itinerary, it is a new route, not an upgrade of user data. Do not synthesize redirects in the client. A future schema may add explicit tombstones if a product need is demonstrated; they are not needed for correct search because snapshots replace atomically.
- Cross-pack itineraries such as a long trail overlapping a park pack remain separate rows when their pack identities differ. Do not merge by geometry or name.

## Privacy requirements

- Search text, location, viewport, selected routes, and custom route names are never sent to a repository. The client fetches the whole small index artifact independent of the query and filters locally.
- Repository/index fetching uses an ephemeral session with no persistent cookies or URLCache. Manual artifact/cache writes contain only public pack metadata and repository catalog snapshots.
- Route-index artifacts must not contain user routes, user identifiers, reviewer identities, local file paths, access tokens, or exact generation machine information.
- Custom repository names/URLs remain local user configuration. Results may display them on-device but exports/shares of routes must not silently include repository inventory.
- No analytics or per-result telemetry is part of this feature.

## Security and integrity requirements

- Reuse repository HTTPS normalization: no credentials, fragments, or non-HTTPS final URLs. Require HTTP 200.
- Enforce the byte cap while bytes arrive, not only after completion. A content-length larger than the cap fails immediately; chunked/unknown lengths fail when the cap is crossed.
- Hash exact compressed bytes before decompression. Send `Accept-Encoding: identity` for the artifact request where supported; even if a proxy/transform ignores it, the digest check fails closed. Reject size/hash mismatch before allocating the decompressed JSON budget.
- Decompress with an 8 MiB cap and parse with strict type/range validation. The JSON is data only; no dynamic links, code, or repository configuration may be consumed from it.
- Bind results to the repository that supplied the catalog descriptor. A mirrored byte-identical artifact does not transfer trust to another repository.
- Do not use route metadata as install authorization. Existing pack archive digest, byte count, HTTPS, replacement list, repository pinning, transfer ledger, and install journal remain authoritative.
- Treat malformed custom-repository input as untrusted data. One bad repository cannot mutate another repository's rows because storage keys include repository ID and artifact digest.
- Use atomic file writes for cache replacement. Delete corrupt cache entries rather than attempting repair.

## Migration path

1. **Contract first:** update `data-pipeline/PACK-DISTRIBUTION.md` in a later documentation change to describe root `routesIndex` schema v2 while leaving pack catalog `schemaVersion: 1` and legacy per-pack schema-v1 text as compatibility history.
2. **Producer/validator:** add `scripts/build-routes-index.py` and `scripts/validate-routes-index.py` (names indicative) plus golden fixtures. Validate against real candidate catalog JSON before any publication.
3. **Portable client core:** implement descriptor/artifact models, gzip/digest validation, consistency validation, cache, and unit smoke tests without UI. Preserve the current rule that an unsupported index schema does not block a pack install.
4. **Aggregation/store:** integrate root descriptor extraction into online catalog decoding and implement per-repository status/caching. Fault-inject independent repository failures.
5. **Unified service:** merge custom, installed included, and remote rows with the identity/dedup rules here. Keep remote rows non-navigable.
6. **UI integration:** share rows in `TahoePlacePicker` and scoped `NavigationRoutePickerSheet`; wire install/update confirmations to the existing pack store only.
7. **Publication backfill:** generate index assets for the existing route-bearing Tahoe/Yosemite/Glacier/Mount Shasta pack revisions from their shipped `routes.sqlite` files. JMT currently has no included route and can be omitted or represented as an explicitly empty indexed section only after that is validated. Ultralight Washington remains unindexed/no-routes. Publish assets first, then update each repository catalog.
8. **Legacy v1:** because no production client currently fetches schema-v1 indexes, do not build a long-term v1 search path. If a deployed repository later relies on one, either republish a v2 repository artifact or implement a read-only legacy fallback behind tests.

## Validation and regression tests

Producer-side tests:

1. Golden fixture (`build/route-search-fixtures/routes-index-v2.fixture.json`) passes validation and deterministic build/rebuild produces identical compressed SHA-256.
2. Reject wrong format/schema, duplicate pack sections, duplicate route IDs, invalid route ID/normalized name, bad enum, nonfinite/out-of-range metrics or coordinates, inverted bounds, bad timestamps, missing conditional difficulty/area pairs, oversized strings/arrays/counts, forbidden geometry/profile/user fields, nonempty ultralight routes, and inconsistent route-catalog revision/hash pairs.
3. Cross-check exact catalog `regionID`, revision, name, and kind. Missing sections are allowed; extra/mismatched sections fail.
4. Verify `routeCatalogSha256` against the actual `routes.sqlite` artifact and route count against published rows.

Client-side core tests:

5. Descriptor URL normalization rejects HTTP, credentials, fragments, oversized URLs, bad hash/size/encoding; unknown future positive schema is non-consumable but does not poison packs.
6. Artifact fetch tests cover exact success, HTTP non-200/non-HTTPS final URL, content-length over cap, streamed over-cap bytes, size mismatch, hash mismatch, invalid gzip, gzip bomb/over-8-MiB output, invalid UTF-8/JSON, and trailing garbage.
7. Cache tests cover content-addressed reuse, corrupt cache deletion, atomic replacement, offline use, stale descriptor separation, and no mixing of old artifact rows with a new catalog.
8. Aggregation fault injection: repository A catalog failure, repository B index failure, repository C success; local/installed rows remain in all cases.

Merge/UI tests:

9. Exact mirror duplicates collapse with correct repository preference; identical names in different packs/revisions do not collapse.
10. Update replacement, different-revision conflict, already-installed exact revision, active/failed transfer, offline-disabled install, and update-available local row all map to the correct action state.
11. Removed route inference appears only when the validated latest pack section exists; unindexed sections never claim removal.
12. No remote row can become `activeRouteID`; after install, the row resolves through local `IncludedRouteCatalogLoader` and can then be selected.
13. Network instrumentation proves typing search text performs no network request and no query/location/custom-route data appears in any request.
14. Accessibility tests assert exact repository/pack/revision and action state are exposed.

Device acceptance:

15. Refresh online, enter airplane mode, relaunch, and verify installed routes plus clearly labeled cached remote metadata. No large pack download occurs.
16. From a search result, explicitly install a small QA pack, interrupt/resume if possible, complete installation, then search again and select the route fully offline.
17. Update a pack where one route is renamed, one unchanged, and one removed. Verify the active removed route is cleared safely, custom routes are untouched, duplicate names remain distinct, and no stale remote rows survive.
18. Partial catalog failure on one repository while another succeeds on device; local navigation remains uninterrupted.

## Non-goals for the first implementation

- No remote geometry preview or simplified route lines in the index.
- No server-side personalized search/query endpoint.
- No signature scheme beyond the existing HTTPS-trusted catalog plus pinned SHA-256 chain. If cryptographic catalog signing is added later, sign both catalog and index descriptor as one policy decision; do not invent a second trust model here.
- No migration of custom routes, active route IDs, pack installation records, or existing `routes.sqlite` schema.
- No automatic background pack downloads. Install/update always requires explicit user action.
