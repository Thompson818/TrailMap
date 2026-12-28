# Route management implementation handoff

**Status:** implemented on the route-management branch; not merged. This document tells package-generation and client agents what is now consumed by the app and where the executable contracts live.

## Implemented behavior

### iPhone Library

- Offline maps remain the only top-level Library rows.
- Route content is hidden by default behind a per-map disclosure control.
- Expanded map content separates `Custom Routes` from `Included Routes`.
- Custom routes remain user-owned and keep share/details/delete actions.
- Included routes are package-owned/read-only and never render hundreds of rows directly in Library.
- `Included Routes` opens a dedicated searchable/filterable browser.
- Browser filters are limited to real metadata: name search, distance, and elevation gain.
- Difficulty and area are intentionally absent from the UI.
- Custom routes with no installed/associated map appear in collapsed `Unassigned Routes` below the map list.
- Library search keeps linked routes under their parent map and does not reclassify them as unassigned.
- Package deletion removes package-owned included routes while preserving custom route files/associations for relinking.

### iPhone Navigate

- With no selection, Navigate shows only a compact Apple-style `Search routes` control; there is no empty pull-up panel, grabber, or elevation placeholder.
- The route picker is one searchable/filterable list scoped to routes overlapping the active map.
- It merges custom routes and included package metadata without copying package rows into user storage.
- Selecting a route shows a compact summary with distance/gain; full elevation details require explicit expansion.
- Selecting a replacement route collapses details back to the compact summary.
- Clearing a route uses the summary close control, collapses directly to `Search routes`, and never automatically reopens the picker or another menu.
- Included routes are addressed as `included:<regionID>:<routeID>` and their geometry/profile are decoded lazily from SQLite only after selection.

### Package install/update validation

The native installer now validates an `includedRoutes` artifact before activation:

- Filename must be exactly `routes.sqlite`.
- Encoding must be `identity`.
- `schemaVersion` must be `2`.
- Artifact `regionID` must equal the manifest region.
- `catalogRevision` must be nonempty.
- `compatibleMapRevision` must exactly equal the manifest revision.
- Dependency metadata must be present; recognized dependency fingerprints are checked against matching sibling artifact checksums when those artifacts are present.
- A declared but missing routes artifact fails installation even though the artifact itself is optional.
- SQLite `quick_check`, `user_version`, required metadata, published-only rows, route/detail one-to-one integrity, and foreign-key integrity must pass.
- Validation happens in staging before the installed package directory is replaced.

### Web/server contract

`scripts/serve-tahoe-web.py` now exposes read-only SQLite-backed endpoints:

- `GET /api/v1/regions/<regionID>/included-routes`
- `GET /api/v1/regions/<regionID>/included-routes/<routeID>`

Supported list query parameters: `query`, `tripType`, `minDistanceM`, `maxDistanceM`, `minGainM`, `maxGainM`, `difficulty`, `area`, `limit`, and `offset`. Difficulty/area parameters exist for contract compatibility but return no rows unless trustworthy source metadata exists. Detail responses decode geometry/profile on demand.

## Executable fixtures and tests

- `TestFixtures/routes.sqlite`: schema-v2 fixture with three published routes.
- `TestFixtures/manifest-included-routes.json`: matching manifest artifact example.
- `Tests/IncludedRouteCatalogSmoke.swift`: native SQLite validation, metadata loading, lazy detail decode, namespaced identity, and provenance.
- `scripts/validate-route-catalog.py`: package-generation validator CLI.
- `Tests/test_routes_pack_contract.py`: manifest/checksum/schema/publication/geometry contract, including the validator CLI.
- `Tests/test_web_routes_api.py`: web list/detail/search/filter/error API contract.
- New UI tests cover Library grouping, collapsed `Unassigned Routes`, included-route browsing, compact Navigate summary, explicit expansion, clear behavior, and distance/gain filters.

Regression commands:

```sh
./scripts/test-web.sh
python3 scripts/test-native.py fast
python3 scripts/test-native.py release --simulator EDD9B083-63F1-44E6-9A7B-0A6964CC2561
```

## Required reading for package-generation agents

Use `Plans/TrailMap-Route-Package-Contract.md` as the authoritative artifact-generation contract. Do not ship output from the existing schema-v1 review builder directly; publish only validated schema-v2 rows with `status='published'`.

Important production rules:

- Never write included routes into user custom-route storage.
- Never infer difficulty or area.
- Keep review evidence outside the shipped package unless required by the client contract.
- Revalidate/reissue the route catalog when the compatible map revision changes.
- Include exact `bytes`, lowercase `sha256`, `catalogRevision`, `compatibleMapRevision`, and dependency fingerprints in the manifest.
