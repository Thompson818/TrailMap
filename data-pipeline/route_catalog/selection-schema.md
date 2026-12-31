# Dynamic route-selection input and decision-report schema v1

Status: deterministic selection-engine contract. This document does **not**
approve any real trail, itinerary, access state, or redistribution right.
Fixture approvals are synthetic inputs used only to test the mechanics of an
explicit approval handoff.

`selection.py` is a pure evidence-gating and ordering stage. It does not build
geometry, validate graph routing, infer duplicates from coordinates, scrape
commercial popularity, or publish a map pack. Its output is a review/decision
report outside the installable archive.

## Public API and CLI

Python:

```python
from selection import select_routes, SelectionInputError

report = select_routes(document)
```

CLI:

```bash
python data-pipeline/route_catalog/selection.py input.json --output report.json
```

The CLI exits with status 2 for fatal input validation errors or an existing
output path. With no `--output`, the report is written to stdout. Reports are
canonical UTF-8 JSON with sorted keys. The engine reads no wall clock,
environment, network, or filesystem state beyond the explicit input document;
frozen input bytes therefore produce the same report bytes.

## Input document

Root object:

| Field | Required | Meaning |
| --- | --- | --- |
| `schemaVersion` | yes | integer `1` |
| `region` | yes | object with nonblank `id`; optional `name` and JSON `metadata` |
| `candidates` | yes | array of candidate objects, in any order |
| `demandContext` | no | region-level demand evidence/metadata, copied to the report |
| `networkSupply` | no | network/supply evidence/metadata, copied to the report |
| `stoppingConditions` | no | array of explicit measured stopping constraints |
| `metadata` | no | JSON metadata copied to the report |

Unknown fields are validation errors in v1. This is deliberate: a misspelled
evidence or approval field must not be silently ignored. `demandContext` and
`networkSupply` may be nested JSON objects, but every value must be finite JSON.
They are report context only. The engine does not derive a universal cap,
quota, weight, score, or approval depth from them.

## Candidate object

Required immutable identity and itinerary fields:

| Field | Requirement |
| --- | --- |
| `id` | stable lowercase hyphenated ID matching `^[a-z0-9]+(?:-[a-z0-9]+)*$`; unique in the input |
| `name` | nonblank display name |
| `tripType` | `out-and-back`, `loop`, or `point-to-point` |
| `dedupeGroup` | nonblank explicit outing identity used for duplicate collapse |
| `itinerary` | object with nonblank `startName`, `endName`, `direction`, and `variant` |
| `editorialReview` | explicit review state and provenance; see below |
| `itineraryEvidence` | separate itinerary evidence object |
| `centerlineEvidence` | separate centerline/geometry evidence object |
| `accessEvidence` | separate access evidence object |
| `coverage` | explicit gateway/destination/corridor keys |

Optional fields:

- `popularityEvidence`: object or `null`; omitting it is not zero use.
- `quality`: `{ "status": "pass" | "fail", "reason": "..." }`.
- `incrementalPayloadBytes`: nonnegative integer measured outside this engine.
- `metadata`: finite JSON values.

The engine treats input as immutable. It does not repair strings, coerce types,
infer missing evidence, synthesize zero counts, or merge fields across copies.
Malformed immutable identity/evidence fields are fatal input errors rather than
silent candidate drops.

### Editorial review

`editorialReview.state` must be one of:

- `approved`: the row is explicitly approved in the input. `reviewer`,
  `decisionDate`, and `reason` are required.
- `unreviewed`: the row may be ranked in the review queue but is never emitted
  as a publishable approval.
- `rejected`: the row is excluded before ranking.

Optional handoff fields mirror the approval input accepted by
`publish_schema_v2.py`: `routeRevision`, `candidateFingerprint`, `warnings`,
`difficulty`/`difficultySource`, `area`/`areaSource`, `startName`, `endName`,
and `updatedAt`. When present, `updatedAt` must use the exact UTC timestamp
form required by the schema-v2 publisher (`YYYY-MM-DDTHH:MM:SSZ`). These fields
are copied only for rows explicitly marked `approved` and selected into the
approved queue. The selection engine never creates these fields or upgrades
`unreviewed` rows.

All candidates in the same `dedupeGroup` must have the same editorial state.
This prevents reversed copies of one outing from receiving conflicting editorial
meaning.

## Evidence objects

Every evidence object keeps provenance separate. Common fields are:

| Field | Requirement |
| --- | --- |
| `source` | required nonblank source identifier |
| `sourceDate` | required ISO date (`YYYY-MM-DD`) or UTC timestamp |
| `period` | measurement/applicability period; required for popularity evidence, otherwise optional but always reported |
| `url` | optional text |
| `notes` | optional text |

### Itinerary evidence

Additional fields:

- `officialFeatured`: boolean.
- `prominenceRank`: positive integer ordering supplied by the source; lower is
  more prominent. This is explicit source ordering, not an engine-generated
  weight.
- `maintained`: boolean.

### Centerline evidence

Additional required fields:

- `geometryApproval`: `approved`, `unverified`, or `failed`.
- `redistributionStatus`: `cleared`, `review-required`, or `prohibited`.
- `compatibleCoverage`: explicit boolean.

`revision` is optional text. The selection engine does not inspect coordinates.
A geometry approval value is evidence metadata supplied by the upstream
geometry/review pipeline.

### Popularity evidence

Additional fields:

- `kind`: `measured-use`, `official-featured`, `outing-demand`, or
  `documented-local`.
- `measurementScope`: `route`, `trailhead`, `corridor`, `outing`, or `region`.
- `comparisonKey`: exact comparison cohort key. Required for route/trailhead
  measured use.
- `season`: season label. Required for route/trailhead measured use.
- `normalizedUse`: finite nonnegative number explicitly supplied by the input.
  Required for route/trailhead measured use. Missing popularity remains absent
  or `null`; the engine never converts it to zero.
- `rawCount`: optional finite nonnegative count retained as evidence context;
  raw counts are not compared by the ranking engine.
- `operatingDays`, `direction`, and `samplingLimitations`: optional reporting
  fields.

Corridor- and region-level evidence is retained in the log but is not treated
as a route- or trailhead-specific count.

### Access evidence

`accessEvidence.status` must be one of:

- `open`
- `permit-required`
- `seasonally-restricted`
- `closed`
- `prohibited`
- `unknown`
- `conflicting`

`reviewed` is an optional boolean. Permit-required and seasonally restricted
routes are eligible only when `reviewed` is exactly `true`; otherwise they are
deferred before ranking. This encodes the policy that permits and seasonal
restrictions do not inherently exclude a documented, reviewed route.

### Coverage keys

`coverage.gateway`, `coverage.destination`, and `coverage.corridor` are
explicit nonblank strings or null. At least one is required. These are coverage
identity keys supplied by the input; they are not geometric overlap analysis.

## Gates before ranking

Hard gates run before dedupe and ranking in this deterministic order:

1. editorial rejection;
2. prohibited or closed access (rejected);
3. unknown or conflicting access (deferred);
4. permit/seasonal access without explicit access review (deferred);
5. prohibited centerline redistribution (rejected);
6. redistribution requiring review (deferred);
7. unverified or failed geometry approval (deferred);
8. missing compatible map coverage (deferred);
9. explicit route quality failure (deferred).

The report has only the required `approved`, `review`, and `deferred` queues.
Rows rejected by policy are placed in `deferred` with `decision: "rejected"`
and a specific reason; they are not ranked and are not publishable.

## Dedupe

Only `dedupeGroup` collapses candidates. Reversed direction, renamed copies,
and near-identical outings must therefore carry the same explicit group if they
are meant to dedupe. Candidates with identical names, coverage keys, or
coordinates but different `dedupeGroup` values remain distinct. In particular,
v1 performs no geometry inference and does not even require coordinates.

For each explicit group, one representative is retained using evidence tier,
comparable measured use, official prominence, and stable ID. Other members are
deferred with reason `duplicate-explicit-dedupe-group` and a `duplicateOf`
field. Coverage uniqueness is not used inside a duplicate group because the
group represents the same outing.

## Ranking

Canonical distinct candidates are ranked hierarchically:

1. categorical evidence tier:
   1. `measured-route-or-trailhead-use`;
   2. `official-or-outing-demand`;
   3. `documented-local-no-comparable-use`;
2. normalized use only inside the exact same `(source, season, comparisonKey)`
   cohort, with higher explicit normalized use first;
3. official `prominenceRank` only when the candidates do not have direct
   route/trailhead measured use;
4. unique gateway coverage, then unique destination coverage, then unique
   corridor coverage;
5. stable route ID.

Measured use across incompatible sources/seasons/cohorts is a partial ordering,
not a universal score. The implementation builds precedence edges only for
evidence tier and same-cohort normalized-use comparisons, then serializes the
acyclic partial order deterministically using the remaining hierarchical
criteria. Prominence is neutral in the direct measured-use tier, so it cannot
become a substitute cross-cohort use comparison. A serialized position across
two incompatible measurement cohorts is therefore not a claim that one raw
count is comparable to the other.

No numeric scoring weights are assigned to evidence tier, prominence, coverage,
region demand, network size, or supply.

## Explicit stopping conditions

There are no default caps. If `stoppingConditions` is omitted or empty, every
distinct eligible explicitly approved candidate enters the approved queue;
large high-supply regions are not truncated by a hidden quota and small parks
stop naturally when their qualified supply is exhausted.

When present, each constraint must be explicitly measured and fully identified:

```json
{
  "id": "pilot-route-bytes-2026-01",
  "kind": "maxApprovedIncrementalPayloadBytes",
  "limit": 500000,
  "unit": "bytes",
  "measuredBy": "fixture byte audit",
  "measuredAt": "2026-01-15",
  "reason": "synthetic fixture constraint"
}
```

Supported kinds:

| Kind | Unit | Effect |
| --- | --- | --- |
| `maxApprovedIncrementalPayloadBytes` | `bytes` | stop approved inclusion before the next row would exceed the sum of explicit `incrementalPayloadBytes` |
| `maxApprovedForQa` | `routes` | stop approved inclusion at the explicit measured QA capacity |
| `maxReviewForQa` | `routes` | stop the suggested unreviewed review queue at the explicit measured review capacity |

The engine does not measure bytes or QA cost itself. If a byte constraint is
present and the next approved candidate lacks `incrementalPayloadBytes`, that
row cannot be checked and approved inclusion stops with reason
`approved-incremental-payload-bytes-missing`. The engine stops rather than
skipping ahead, matching the "next addition would exceed" rule. Rows after a
stop are deferred with their rank and the constraint metadata.

## Decision report

Important top-level fields:

- `inputFingerprintSha256`: canonical SHA-256 of the input document.
- `regionContext`: verbatim demand/supply context plus an explicit note that
  it was not used as a cap or weight.
- `counts`: counts at input, hard-gate, dedupe, ranking, queue, and byte gates.
  `approvedIncrementalPayloadBytes` is `null` when any approved row lacks an
  explicit byte measurement; `approvedIncrementalPayloadBytesComplete` records
  whether the sum is complete.
- `approved`: ranked, capacity-selected rows with explicit editorial approval.
- `review`: ranked eligible rows that still require editorial approval.
- `deferred`: unranked hard-gated rows, explicit duplicates, and ranked rows
  deferred by explicit stopping conditions.
- `decisionLog`: one deterministic entry per input candidate, sorted by route
  ID, containing decision reason, evidence tier, rank when ranked, access and
  geometry states, normalized use when present, editorial state/provenance,
  and complete source/date/period evidence records for itinerary, centerline,
  popularity, and access evidence
  (including operating days, direction, and sampling limitations when supplied).
- `publishSchemaV2ApprovalHandoff`: exactly `{ "schemaVersion": 1, "routes": [...] }`.

`publishSchemaV2ApprovalHandoff.routes` contains only rows from the `approved`
queue. Every row carries `decision: "approved"` copied from explicit input
approval state. It deliberately excludes review and deferred rows. The nested
object uses only the keys accepted by `publish_schema_v2.py`; extracting that
object as JSON is the intended handoff. Zero approved rows produces an empty
handoff and `includedCatalog: false`; the engine does not create filler.

## Limitations in v1

- No geometry or coordinate inference, including duplicate detection.
- No live access/closure lookup; access is only as current as dated input
  evidence and must never be presented as live offline conditions.
- No comparison of raw counts across incompatible counter placements.
- No automatic editorial approval, legal review, geometry review, or
  redistribution clearance.
- No measured pack-size accounting beyond explicitly supplied incremental
  route payload bytes.
- Demand and network/supply context is reported but does not algorithmically
  control depth; production caps or weights require separately measured pilot
  evidence.
- No coverage/signature-route override channel is implemented in v1; an
  override model needs an explicit audited schema extension and must never
  bypass access, provenance, or geometry gates.
- The selection output is not itself a schema-v2 database or an installable
  map-pack artifact.
