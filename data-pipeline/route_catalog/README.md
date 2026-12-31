# Route catalog schema-v2 publisher

`publish_schema_v2.py` is the reproducible production step that transforms explicitly approved schema-v1 route drafts into the contract schema-v2 `routes.sqlite`. The review-only builder remains `build_tahoe_routes.py`; its `candidate-review-required` output is never relabeled directly as production data.

The fixture files under `fixtures/` are synthetic contract fixtures only. Their `decision: "approved"` rows exercise the publisher interface; they are not real-world route approvals and must not be treated as evidence that the named Tahoe itineraries are approved or publishable.

## Production workflow

1. Build and review draft candidates with the existing draft builder. Keep `review.json`, reviewer notes, source evidence, and other editorial material outside the shipped package.
2. Assemble or stage the base map package enough that it has a schema-v1 manifest, exact sibling routing/elevation/cartography artifact entries, and the referenced artifact files. The publisher reads this package but never mutates it.
3. Create an approval JSON document through the separate editorial approval workflow. Only rows with exact lowercase IDs and exact `decision: "approved"` are publishable.
4. Run a dry run and inspect every rejected row:

```sh
python data-pipeline/route_catalog/publish_schema_v2.py \
  --draft-output <draft-output-directory> \
  --pack-dir <base-package-directory> \
  --pack-manifest <base-package-directory>/manifest.json \
  --region-id <region-id> \
  --catalog-revision <immutable-route-catalog-revision> \
  --generated-at <YYYY-MM-DDTHH:MM:SSZ> \
  --approvals <approvals.json> \
  --license <license-string> \
  --attribution <attribution-string> \
  --output <new-output-directory> \
  --dry-run
```

5. If the dry run is clean, omit `--dry-run`. The output directory must not already exist. The publisher writes into a temporary sibling directory, runs `scripts/validate-route-catalog.py`, and atomically renames the completed directory into place. Failures remove the temporary directory.

Dry runs print the full JSON row report to stdout and do not create the output path. They exit 0 when at least one explicitly approved row is publishable and no approved row blocks publication, 1 when row validation rejects publication, and 2 for malformed inputs or infrastructure/dependency failures. A nonapproved row is reported but does not by itself make a dry run fail when another row is validly approved.

A successful output directory contains:

- `routes.sqlite` with `PRAGMA user_version=2`, exactly one detail row per route, zlib-compressed JSON geometry/profile payloads, contract metadata, bounds, metrics, provenance, and approval-controlled warnings;
- `included-routes-artifact.json`, the exact manifest artifact fragment including exact `bytes` and lowercase `sha256`;
- `validation-manifest.json`, the input manifest with prior `includedRoutes` entries replaced by that exact artifact;
- `publish-report.json`, including approved/publishable/rejected counts, rejected row details, dependency fingerprints, checksums, and commands.

## Approval input

Approval input is JSON with exactly this top-level shape:

```json
{
  "schemaVersion": 1,
  "routes": [
    {
      "id": "example-route",
      "decision": "approved",
      "routeRevision": 1,
      "updatedAt": "2026-12-28T00:00:00Z",
      "warnings": []
    }
  ]
}
```

Required row fields are `id` and `decision`. Only the exact string `approved` is published; every other decision is excluded and reported as `not-approved`. Optional row fields are:

- `routeRevision` (positive integer, default 1);
- `candidateFingerprint` (a SHA-256 pin of the complete draft candidate; mismatch rejects the row);
- `warnings` (the complete production warning list; draft review warnings are never copied implicitly);
- `difficulty` with `difficultySource`, and `area` with `areaSource` (each pair must be wholly present or wholly omitted; the publisher never infers values);
- `startName`, `endName`, and `updatedAt`.

Unsupported approval fields are rejected so reviewer notes or internal evidence cannot accidentally flow into the payload. `provenance_json` is limited to contract provenance: whitelisted source reference data, generation/input fingerprints, producer identity, approval decision, and route revision. It does not copy recipe notes, snap details, draft warning messages, reviewer identity, review comments, `review.json`, or GeoJSON review evidence.

## Dependency and integrity checks

Before publishing, the producer requires the manifest `regionID` and `revision` to match the requested region and the generated catalog compatibility. It locates sibling routing (`routing` or `routingGraph`), elevation (`terrain` or `elevation`), and cartography artifacts, verifies that each referenced file exists, and requires exact byte-count and SHA-256 equality with the manifest. The emitted dependency metadata contains exact `routingSha256` and `elevationSha256` fingerprints plus routing/elevation revisions, cartography fingerprint, profile algorithm, spacing, and vertical datum. Legacy role keys are also emitted when the sibling artifact IDs are exactly `routing` or `terrain` and no aliased sibling (`routingGraph` or `terrainTiles`) makes those broad keys ambiguous, preserving compatibility with the original fixture/consumer shape without risking an inexact fingerprint comparison.

Every approved row is checked for lowercase stable IDs, publishable draft status, recipe consistency, WGS84 coordinate ranges, effective dependency bounds, endpoint/trip-type consistency, out-and-back turnaround/retrace consistency, valid nonempty bounds, monotonic profile distances, profile endpoint agreement, metric/profile total agreement, source-pair rules, and production warning shape. Rows that fail are reported by stable rejection code. A normal publish refuses to silently drop an approved row that fails validation; use `--dry-run` to inspect all such rows.

## Frozen JSON draft input

`--draft-json` accepts a schema-v1 JSON serialization of draft rows. It exists for small reviewable text fixtures and frozen handoffs. Production publication should normally use `--draft-output` pointing at the real builder output because that mode also verifies the draft SQLite provenance against the live coverage, graph, places, and elevation inputs. The frozen JSON mode still requires explicit approvals and exact routing/elevation source fingerprints, but it cannot independently parse those binary inputs.

The frozen form contains `schemaVersion: 1`, `pack`, `routes`, and optional `exceptions`. `pack` declares `effectiveBounds`, region revision/datum metadata, and `sources.routing.sha256` plus `sources.elevation.sha256`. Each route uses the same logical fields as a schema-v1 row: `id`, `name`, `tripType`, `status`, `distanceMeters`, `gainMeters`, `lossMeters`, `geometry`, `profile`, `recipe`, and `warnings`. These are draft inputs, not production rows; approval status and production warnings come only from the separate approval document.

## Regenerating the committed contract fixture

From the repository root, remove any prior output directory and run:

```sh
python data-pipeline/route_catalog/publish_schema_v2.py \
  --draft-json data-pipeline/route_catalog/fixtures/schema-v2-fixture-draft.json \
  --pack-dir data-pipeline/route_catalog/fixtures/pack \
  --region-id tahoe-desolation \
  --catalog-revision fixture-routes-1 \
  --generated-at 2026-12-28T00:00:00Z \
  --approvals data-pipeline/route_catalog/fixtures/schema-v2-fixture-approvals.json \
  --license ODbL \
  --attribution "Fixture data" \
  --output build/schema-v2-fixture-publish
```

Validate it with:

```sh
python scripts/validate-route-catalog.py \
  --manifest build/schema-v2-fixture-publish/validation-manifest.json \
  --pack-dir build/schema-v2-fixture-publish
```

To refresh the golden files after an intentional fixture/input change, copy `build/schema-v2-fixture-publish/routes.sqlite` over `TestFixtures/routes.sqlite` and `build/schema-v2-fixture-publish/validation-manifest.json` over `TestFixtures/manifest-included-routes.json`. The small `TestFixtures/fixture-*.txt` files are byte fingerprint stand-ins for sibling package artifacts; they are not routable graph, elevation, or cartography payloads. If those stand-ins are intentionally changed, copy the updated `fixture-*.txt` files from `data-pipeline/route_catalog/fixtures/pack/` as well so the TestFixtures directory remains self-contained.

The publisher uses a required fixed `--generated-at`, sorted route insertion, canonical JSON, deterministic zlib compression, fixed schema creation order, and exact artifact emission. The contract test verifies byte-for-byte reproduction of the committed fixture in the same Python/SQLite/zlib environment. SQLite file bytes can theoretically differ across SQLite library versions, and compressed payload bytes can theoretically differ across zlib implementations, even when logical content is identical; validate cross-version reproducibility before relying on a golden digest outside that environment.
