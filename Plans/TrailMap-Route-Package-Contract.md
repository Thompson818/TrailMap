# TrailMap route-package contract

**Status:** implementation contract for agents generating offline map packages with routes baked in. This is not a public route-content approval workflow; publication still requires separate itinerary review.

## Goal

Deliver routes as a versioned, package-owned data artifact consumed by both the iPhone app and web application. The package owns included routes and replaces/removes them as a unit. User-created routes remain separate user data and must never be written into this artifact.

The existing `build_tahoe_routes.py` `user_version=1` output is a draft review schema, not this production contract. Production route packages use schema version 2.

## Artifact contract

A route-bearing map package contains:

1. `manifest.json`, already required for `.trailmappack` installation.
2. `routes.sqlite`, an optional sidecar artifact whose filename is exactly `routes.sqlite`.
3. Review/provenance material retained outside the shipped package when it is not needed by clients.

`routes.sqlite` must be declared in `manifest.artifacts` exactly once with these values:

| Field | Required value or rule |
| --- | --- |
| `id` | `includedRoutes` |
| `filename` | `routes.sqlite` |
| `encoding` | `identity` |
| `required` | `false` |
| `bytes` | Exact shipped byte count |
| `sha256` | Lowercase SHA-256 of the exact shipped file |
| `schemaVersion` | `2` |
| `regionID` | Exact match to manifest `regionID` |
| `catalogRevision` | Immutable route-catalog revision string |
| `compatibleMapRevision` | Exact map revision this route database was generated and validated against |
| `dependencies` | Routing/elevation revision, checksums, profile algorithm, spacing, and vertical datum |

The installer must checksum the file like every other artifact. The app must reject the package update when the artifact is present but invalid. It must reject or hide the catalog when `schemaVersion` is unsupported, `regionID` differs from the owning map, dependency fingerprints do not match sibling artifacts, or integrity validation fails.

### Compatibility semantics

- `compatibleMapRevision` identifies the immutable base-map/routing/elevation inputs used for generation.
- Exact-match validation is required initially. If a tile-only map update does not affect graph or elevation inputs, reissue or revalidate the route catalog against the new map revision rather than assuming compatibility.
- Deleting the package removes `routes.sqlite` with the package. Included routes disappear because they are package-owned.
- Package replacement is atomic at the installed package directory level: validate first, then replace; never edit `routes.sqlite` in place.
- If the artifact is absent, the package simply has no Included Routes.

## `routes.sqlite` schema version 2

Use SQLite with `PRAGMA user_version=2`. Required tables:

```sql
CREATE TABLE meta(
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL
);

CREATE TABLE routes(
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  normalized_name TEXT NOT NULL,
  trip_type TEXT NOT NULL CHECK (trip_type IN ('out-and-back','loop','point-to-point')),
  status TEXT NOT NULL CHECK (status = 'published'),
  distance_m REAL NOT NULL CHECK (distance_m >= 0),
  gain_m REAL NOT NULL CHECK (gain_m >= 0),
  loss_m REAL CHECK (loss_m >= 0),
  difficulty TEXT NULL,
  difficulty_source TEXT NULL,
  area TEXT NULL,
  area_source TEXT NULL,
  west REAL NOT NULL,
  south REAL NOT NULL,
  east REAL NOT NULL,
  north REAL NOT NULL,
  start_name TEXT NULL,
  end_name TEXT NULL,
  start_lon REAL NULL,
  start_lat REAL NULL,
  end_lon REAL NULL,
  end_lat REAL NULL,
  route_revision INTEGER NOT NULL CHECK (route_revision > 0),
  updated_at TEXT NOT NULL
);

CREATE TABLE route_details(
  route_id TEXT PRIMARY KEY REFERENCES routes(id) ON DELETE CASCADE,
  geometry_encoding TEXT NOT NULL CHECK (geometry_encoding IN ('zlib-json','identity-json')),
  geometry_blob BLOB NOT NULL,
  profile_encoding TEXT NOT NULL CHECK (profile_encoding IN ('zlib-json','identity-json')),
  profile_blob BLOB NOT NULL,
  provenance_json TEXT NOT NULL,
  warnings_json TEXT NOT NULL
);

CREATE INDEX routes_normalized_name ON routes(normalized_name);
CREATE INDEX routes_trip_type ON routes(trip_type);
CREATE INDEX routes_distance ON routes(distance_m);
CREATE INDEX routes_gain ON routes(gain_m);
CREATE INDEX routes_difficulty ON routes(difficulty) WHERE difficulty IS NOT NULL;
CREATE INDEX routes_area ON routes(area) WHERE area IS NOT NULL;
CREATE INDEX routes_bounds ON routes(west, south, east, north);
```

Required semantics:

- IDs are stable lowercase slugs matching `^[a-z0-9]+(?:-[a-z0-9]+)*$` and remain stable across catalog revisions when the route is unchanged.
- Every row must be `published`; candidate or review-required rows are forbidden in a shipped package.
- Coordinates are WGS84 `[longitude, latitude]` decimal degrees.
- Decoded `geometry_blob` is the approved route line as a JSON array of coordinates.
- Decoded `profile_blob` follows the existing route-catalog profile shape and includes `distanceMeters`, `gainMeters`, `lossMeters`, and `samples` when elevation is available.
- Bounds are valid and contain every decoded geometry coordinate.
- `warnings_json` is a homogeneous JSON array: either stable non-empty warning-code strings or warning objects with stable `code`/`type` values. Object `message` values must be text; do not mix strings and objects in one route.
- `provenance_json` carries generation provenance and source evidence. Clients must not need it for fast route browsing.
- `difficulty`/`difficulty_source` and `area`/`area_source` are either both null or both non-null. Do not infer or synthesize either field.
- `meta` includes `schemaVersion`, `regionID`, `catalogRevision`, `compatibleMapRevision`, `generatedAt`, `producer`, `license`, `attribution`, `profileAlgorithm`, `profileSpacingMeters`, `verticalDatum`, and `dependenciesJson`.
- Use `zlib-json` for substantial production geometry/profile payloads; `identity-json` is acceptable for small fixtures and early packages.

Distance and elevation gain are supported filter metadata. Difficulty and area stay hidden in clients unless trustworthy sourced values exist.

## Generation workflow

Start route research and candidate generation with the existing builder:

```sh
python3 data-pipeline/route_catalog/build_tahoe_routes.py \
  --pack <assembled-pack-directory> build \
  --recipes <validated-recipes.json> \
  --output <new-empty-output-directory>
```

Loop recipes must describe the complete evidence-backed itinerary. A lollipop loop may intentionally repeat its trailhead-access stem; draft generation marks that shape with a `loop-reuses-edges` review warning rather than rejecting it. A route whose entire geometry exactly retraces itself is not a loop and is rejected as a false loop. Out-and-back recipes intentionally retrace the generated outbound geometry; if explicit foot-direction restrictions make that impossible, generation rejects the candidate rather than substituting a different return alignment.

Routing graphs are pedestrian graphs. OSM vehicle `oneway` tags on roads do not constrain foot routing; only explicit `oneway:foot` directionality does. OSM `access=private` and explicit `foot=no/private` remain hard routing exclusions. A bare `access=no` on non-motorized trail infrastructure (`path`, `footway`, `track`, `bridleway`, `steps`, `pedestrian`, or `cycleway`) is preserved as physical connectivity because land managers and OSM contributors often use that tag for dynamic closures; evidence-backed route warnings must carry the closure facts. Bare `access=no` roads remain excluded unless an explicit permissive foot override exists. Closed OSM highway ways exported as Polygon/MultiPolygon geometry without `area=yes` are treated as linear rings for routing; true areas tagged `area=yes` are not. MultiLineString highway geometry is routable. Graph revisions include a pedestrian model suffix so a routing-semantics correction is not hidden behind an unchanged OSM input digest.

Use the draft `routes.sqlite`, `review.json`, and `route-review.geojson` only for review. Publish approved candidates with the schema-v2 publisher, which writes a new output directory atomically and never mutates the source pack:

```sh
python3 data-pipeline/route_catalog/publish_route_catalog.py \
  --draft-output <draft-output-directory> \
  --pack <source-pack-directory> \
  --region-id <region-id> \
  --catalog-revision <immutable-route-catalog-revision> \
  --approvals <approvals.json> \
  --license <license-string> \
  --attribution <attribution-string> \
  --output <new-empty-output-directory>
```

The publisher refuses to ship fewer than 50 approved routes by default. A documented exception requires `--route-count-exception <explicit user-approved reason>`; do not use that escape hatch for normal region packs. `--minimum-routes` exists for contract/tests, not as a way to weaken the production rule.

For packs whose geometry is generated from the pack OSM routing graph, use license `ODbL-1.0` and attribution `Map data © OpenStreetMap contributors; route itinerary evidence from managing agencies cited per route`. Do not copy commercial narrative text into the catalog; per-route evidence URLs and factual access caveats belong in provenance/warnings.

The approval file may be a JSON array of route IDs or an object with `approvedRouteIds`, `approved`, or `routes`. Object entries support `id`, optional `routeRevision`, optional `candidateFingerprint`, optional provenance metadata, and optional `warnings`:

```json
{
  "schemaVersion": 1,
  "approver": "user:example",
  "approvalProcess": "documented editorial review",
  "approvedAt": "2026-12-29T00:00:00Z",
  "approvedRouteIds": [
    {
      "id": "example-route",
      "routeRevision": 1,
      "candidateFingerprint": "optional-draft-candidate-sha256",
      "warnings": [
        {
          "code": "seasonal-closure",
          "message": "Access is typically closed during winter snow conditions."
        }
      ]
    }
  ]
}
```

Approval `warnings` are the complete production warning set for that route and default to `[]`. Entries use the production warning validation shape: either stable non-empty code strings or warning objects with stable `code`/`type` values, not a mixture of both in one route; object `message` values must be text. Draft `warnings_json` is generation/review evidence, not production copy: internal editorial codes such as `alignment-access-review` never ship, a generation caveat such as `reference-distance` ships only when the reviewer deliberately carries it forward in approval `warnings`, and evidence-backed closure/permit/seasonal/access caveats are attached deliberately through the same field. The publisher preserves draft warnings in approval provenance as generation/accepted caveats and records which warnings were carried forward.

After editorial review, `data-pipeline/route_catalog/prepare_route_approvals.py` can mechanically revalidate selected candidates and write fingerprinted approval JSON. It requires an explicit approver and review-process description; it does not itself perform or replace editorial approval. Persistent warning assignments may be supplied as a JSON object keyed by route ID.

The draft and source pack fingerprints for `coverage.json`, `graph.sqlite`, `places.sqlite`, and `elevation.sqlite` must match exactly; footprint or search-content changes invalidate the draft and require regeneration or re-review. When `coverage.json` declares a usable Polygon/MultiPolygon footprint, both draft generation and publication must verify that approved geometry remains inside it.

Validate the final package directory with:

```sh
scripts/validate-route-catalog.py --manifest <package>/manifest.json --pack-dir <package>
```

Before shipping, verify:

1. Every row is approved and has `status='published'`.
2. Every route ID has exactly one detail row.
3. Geometry is within the effective map/routing/elevation bounds and any usable coverage footprint, and is not silently clipped.
4. The database checksum and byte count match the manifest entry.
5. `regionID`, `catalogRevision`, `compatibleMapRevision`, graph checksum/revision, elevation checksum/revision, profile algorithm, spacing, and datum match the sibling package artifacts and metadata.
6. Profile distances are monotonic and totals agree with row metrics within tolerance.
7. Bounds contain all geometry coordinates.
8. Difficulty and area source-pair rules pass.
9. Package installation is atomic and does not mutate user route storage.

Do not copy review-required rows into a public package. Do not use commercial tracks or agent-generated unverified geometry. Do not mutate the source pack while generating routes.

## iPhone consumption contract

The native app must:

- Treat rows in `routes.sqlite` as read-only package-owned included routes.
- Address them internally as `included:<regionID>:<routeID>` so they cannot collide with custom route IDs.
- Query metadata columns for search and supported filters rather than decoding geometry/profile payloads.
- Decode detail lazily only when a route is opened, navigated, or visibly rendered.
- Hide edit, rename, and delete actions for included routes.
- Surface them under the owning offline map in a collapsed `Included Routes` group and in a dedicated searchable/filterable browser.
- Remove them automatically when the owning package is removed.
- Clear an active included-route selection if that package or route disappears, without touching custom data.
- Preserve user-created custom routes separately when the package is removed; custom routes may be unavailable while their map is missing and relink when it returns.

Custom routes are keyed durably by region/package identity, not merely a random imported-map UUID. Region-pack association keys on `regionID`, so package updates do not orphan custom routes. GeoPDF association should prefer file checksum so deleting/reimporting the same PDF can relink.

## Web consumption contract

The web application must consume the exact same `routes.sqlite` artifact rather than maintaining a divergent route export. The web server should expose read-only endpoints directly from SQLite:

- `GET /api/v1/regions/<regionID>/included-routes?query=&tripType=&minDistanceM=&maxDistanceM=&minGainM=&maxGainM=&difficulty=&area=&limit=&offset=`
- `GET /api/v1/regions/<regionID>/included-routes/<routeID>`

Use canonical long region IDs such as `tahoe-desolation` and `glacier-national-park`; keep short aliases only for backward compatibility. Responses should include catalog revision/checksum cache validators. The web UI must use the same metadata fields as native and must not invent difficulty or area values.

## Agent handoff checklist

An agent generating a route-bearing map update must deliver:

- Updated `manifest.json` with one valid `includedRoutes` artifact entry.
- Schema-v2 `routes.sqlite` matching the checksum/bytes in the manifest.
- A short validation report with row count, approved/rejected counts, catalog revision, schema version, checksum, region ID, compatible map revision, dependency fingerprints, and generation/publish commands.
- Any review evidence required by the route-data workflow, retained outside the shipped package when appropriate.
- No modifications to user custom-route storage or unrelated map artifacts.
