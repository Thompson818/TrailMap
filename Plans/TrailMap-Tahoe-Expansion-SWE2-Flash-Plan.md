# Tahoe expansion plan using SWE-2 Flash

This plan assumes “more Tahoe maps” means **more Tahoe hike routes in the offline route catalog**. It is not a plan to redraw or publish new basemap tiles. Expanding the physical Tahoe map footprint is included as a separate prerequisite lane when routes fall outside the existing effective bounds.

No agents are launched by this document. Execute only after explicit approval.

## Objective

Expand the Tahoe draft hike catalog while reducing the research bottlenecks found in trial-01:

- time to draft in trial-01: **~26.47 minutes total**, **~2.65 minutes per final draft route**
- machine generation: **1.99 seconds** for the final batch
- main cost: itinerary/endpoint research, invalid assignments, and serialized replacement rounds

Target for the next controlled batch:

- at least **20 prequalified route opportunities**
- at least **80% of selected assignments produce a generated draft** without a replacement round
- zero invalid or out-of-coverage assignments after preflight filtering
- zero agent writes outside assigned fragment directories
- machine build under 5 seconds per batch on the warm local pack
- editorial review time measured separately; do not claim publishable-route throughput until review is performed

## Lessons the plan must preserve

1. Do not assign routes before checking pack coverage and destination existence.
2. Do not let agents invent anchors or use lake/waterfall centroids as endpoints.
3. Use the preferred-source hierarchy in `data-pipeline/route_catalog/preferred-sources.json`.
4. Keep machine generation deterministic and local; agents research evidence only.
5. Preserve all attempted assignments and exceptions, including replacements.
6. Do not edit the bundled pack or shared recipe files from worker agents.
7. Keep output routes as `candidate-review-required` until a human verifies alignment and access.

## Parallel architecture

Use a small hierarchy rather than many independent agents writing directly to shared files.

```text
Coordinator / operator
├── Lane manager A: inventory + prequalification
├── Lane manager B: South/Desolation route research
├── Lane manager C: West Shore/Emerald Bay route research
├── Lane manager D: North/West Tahoe route research
├── Lane manager E: coverage/map-footprint prerequisites
└── Lane manager F: tooling + validation support
```

### Coordinator responsibilities

The coordinator is the single owner of shared state. It:

- freezes the batch manifest;
- assigns disjoint route IDs and output directories;
- starts and monitors lane managers;
- merges fragments;
- runs deterministic builds and validation;
- records timing and exceptions;
- decides whether a route is ready for editorial review;
- writes final reports.

Only the coordinator may write shared integrated recipes, final outputs, and reports.

### Lane manager responsibilities

A lane manager is a Flash agent with a bounded domain. It may:

- decompose its lane into worker assignments;
- launch or simulate parallel worker paths if the execution environment supports nested agents;
- inspect source material;
- verify that assigned routes are in coverage before worker research;
- consolidate lane-level exceptions;
- write only in its own lane directory.

A lane manager may not:

- edit shared input files;
- edit the pack;
- edit another lane’s directory;
- run the shared build;
- promote candidates beyond `candidate-review-required`;
- substitute easier routes without recording the original assignment.

### Worker responsibilities

Workers are narrow research units. Each worker handles one or two route opportunities and returns only:

- schema-v1 fragment rows;
- evidence notes;
- structured exceptions.

Workers do not generate geometry, run the shared build, or write shared files.

## Write boundaries

| Path or artifact | Owner |
|---|---|
| `batch-manifest.json` | Coordinator |
| `fragments/<lane>/<worker>/` | Assigned worker only |
| `lanes/<lane>/lane-report.json` | Lane manager only |
| `integrated/` | Coordinator only |
| `drafts/` | Coordinator/local builder only |
| `validation/` | Coordinator/local validation only |
| `report/` | Coordinator only |
| `TrailMap/TahoeDevelopment` | No agent writes |

This prevents the shared-file conflicts and silent substitutions that would otherwise appear with parallel agents.

## Work lanes

### Lane A — inventory and prequalification

Purpose: remove the largest trial-01 bottleneck before route research starts.

Tasks:

1. Read `data-pipeline/route_catalog/preferred-sources.json`. Inventory official Tahoe/Desolation route opportunities from tier-1 and tier-2 sources. Normalize each opportunity into a structured row:
   - stable candidate ID;
   - hike name;
   - managing agency;
   - source URL;
   - trip type or likely variant;
   - trailhead name and coordinates;
   - destination or turnaround description;
   - official mileage basis if available;
   - access/permit notes;
   - confidence;
   - coverage status.
4. Check every trailhead/destination coordinate against effective bounds. Mark each row as `ready`, `needs-research`, `out-of-coverage`, `ambiguous`, or `unsupported`.

Output contract:

```json
{
  "schemaVersion": 1,
  "generatedBy": "lane-a-inventory",
  "opportunities": []
}
```

Do not write recipes yet. This lane is the input to batch selection.

### Lane B — South/Desolation route research

Initial geographic scope:

- Glen Alpine
- Fallen Leaf Lake
- Lake Aloha corridor
- Grass/Heather/Susie/Half Moon lakes
- PCT/TRT corridors inside effective bounds
- Echo Lakes only after the coverage issue is resolved

Useful source anchors:

- USFS LTBMU Glen Alpine Trailhead
- Eldorado NF Desolation mileage table
- Desolation Wilderness Volunteers
- Tahoe Rim Trail Association

### Lane C — West Shore/Emerald Bay route research

Initial geographic scope:

- Bayview Trailhead
- Cascade Falls
- Granite Lake
- Eagle Falls / Upper Eagle Falls
- Middle/Upper/Lower Velma lakes
- Emerald Bay/State Park boundary areas where management authority differs
- Rubicon-adjacent hiking only where pedestrian use is documented

The lane manager must separate USFS and California State Parks authority. Do not assume one agency source governs both sides of Emerald Bay.

### Lane D — North/West Tahoe route research

Initial geographic scope:

- McKinney/Rubicon trailhead area
- Blackwood Canyon / Barker Pass approaches
- PCT/TRT segments inside effective bounds
- Page Meadows/Ward Creek only if covered and officially documented

This lane is likely to expose the limits of the current Tahoe Desolation pack. Its first job is coverage classification, not forced route generation.

### Lane E — coverage and footprint prerequisites

Purpose: determine whether “more Tahoe maps” requires a larger or additional pack rather than more agent research.

Tasks:

1. Compare desired route inventory against the current effective bounds `[-120.32, 38.82, -120.05, 39.04]`. Identify clusters that fail due to rectangular clipping even when the graph has geometry nearby. Determine whether the blocker is DEM extent, graph extent, coverage metadata, or a missing trail network. Propose one of:
   - expanded Tahoe pack;
   - separate south/west/north Tahoe packs;
   - no expansion, with explicit unsupported routes.
5. Define a source snapshot and output contract for any expanded pack.

Do not rebuild the pack inside this lane. Produce a coverage decision document for coordinator review.

### Lane F — tooling and validation support

Purpose: reduce repeated manual work before larger batches.

Prioritized tasks:

1. Add a coverage-aware opportunity-index schema/importer. Add a graph sidecar design preserving source OSM way IDs, relation membership, names, and access tags. Add a lollipop-loop or access-spur-loop route template. Add validation that reports nearest graph node and snap distance for every anchor before generation. Add batch-review metadata needed for a future review UI.

Lane F writes tools only when explicitly assigned; otherwise it produces implementation-ready recommendations.

## Execution phases

### Phase 0 — freeze scope and inputs

Coordinator actions:

1. Confirm whether the batch is limited to the existing Tahoe Desolation effective bounds. Save preflight output. Create a new trial directory, for example:
   `data-pipeline/build/tahoe-route-trials/trial-02/`
4. Create `batch-manifest.json` with lane IDs, write boundaries, and checkpoint rules. Decide whether Lane E must complete before B–D or can run in parallel.

Gate: do not launch route workers until the coordinator approves the scope.

### Phase 1 — parallel opportunity inventory

Launch Lane A and Lane E in parallel.

- Lane A inventories official hike opportunities.
- Lane E determines coverage constraints and whether a footprint expansion is required.

Output:

- lane-a opportunity index;
- lane-e coverage decision;
- shared list of candidates classified as `ready`, `needs-research`, or excluded.

Gate: coordinator selects 20–30 prequalified candidates plus a 20–30% buffer.

### Phase 2 — parallel lane research

Launch lane managers B, C, and D in parallel.

Each lane manager:

1. receives only prequalified opportunities for its geography;
2. splits them into small worker assignments;
3. instructs workers to use `preferred-sources.json`;
4. collects worker fragments and exceptions;
5. checks for duplicate anchors, ambiguous itinerary variants, and out-of-bounds anchors;
6. writes one lane-level fragment and report.

Gate: lane managers return all assignments accounted for. No silent drops or substitutions.

### Phase 3 — coordinator merge and deterministic build

Coordinator actions:

1. Merge lane fragments into one schema-v1 recipes file. Validate schema and duplicate IDs. Build into a new output directory. Record candidates and exceptions. Do not repair semantic endpoint problems silently; document coordinator corrections.

Gate: generated output counts and exception counts match the manifest accounting.

### Phase 4 — validation and editorial review preparation

Coordinator actions:

1. Validate SQLite integrity, geometry bounds, elevation completeness, snap distances, warning codes, and GeoJSON feature count. Produce `route-review.geojson`. Produce a review queue grouped by:
   - clean candidate;
   - reference-distance warning;
   - snap-distance concern;
   - loop/topology concern;
   - access/seasonality concern;
   - missing provenance.
4. Save machine and elapsed timing separately.

Gate: editorial review can begin without additional data cleanup.

## Parallel pathing rules for managing agents

Use these rules when lane managers create worker paths:

1. **Disjoint scope:** no two workers research the same route ID. **Small batches:** 1–2 routes per worker when routes are complex; up to 3 when routes are simple and nearby. **Single output directory:** each worker writes only its own fragment directory. **No shared mutation:** workers never edit lane fragments; lane managers consolidate. **Exception-first:** if evidence is missing, workers emit exceptions instead of guessing. **Escalate conflicts:** conflicting official mileage or variant definitions go to the lane manager, not into silent recipe edits. **Lane-level verification:** lane managers check coverage, schema shape, duplicate IDs, and obvious centroid misuse before returning results. **Coordinator authority:** only the coordinator merges across lanes.

## Batch composition for the next trial

Recommended shape:

| Category | Count | Purpose |
|---|---:|---|
| Simple out-and-back | 10–14 | High-confidence routine generation |
| Point-to-point connectors | 2–4 | Test named-trail connectors |
| True loops | 2–4 | Test ordered via anchors and no-reuse validation |
| Lollipop/access-spur loops | 1–3 | Only after template support exists |
| Longer wilderness routes | 2–4 | Test mileage/reference comparison |
| Buffer candidates | 20–30% of batch | Avoid serialized replacement rounds |

Avoid assigning known out-of-coverage Echo Lakes routes until Lane E resolves the footprint question.

## Validation gates

Before build:

- preflight passes;
- every candidate has a managing-agency or authoritative source;
- every anchor is inside effective bounds or explicitly marked for a footprint decision;
- no lake/waterfall centroid is used without trail evidence;
- schema-v1 validation passes before output creation.

After build:

- `routes.sqlite` integrity check passes;
- candidate count matches report;
- every geometry stays within effective bounds;
- elevation profiles have no missing samples;
- all candidates remain `candidate-review-required`;
- reference-distance warnings are listed but not auto-failed;
- no pack files changed.

## Metrics to report

Report these separately:

| Metric | Meaning |
|---|---|
| machine generation seconds | deterministic local build time |
| agent research elapsed time | wall-clock time for research rounds |
| summed agent work time | approximate worker effort when available |
| editorial review time | human review time, not currently measured |
| prequalified rate | opportunities passing coverage/source checks before assignment |
| first-pass generation rate | candidates generated without replacement rounds |
| exception rate | structured exceptions divided by assignments |
| coordinator correction rate | semantic repairs needed after agent return |
| reviewed-clean rate | percentage approved after editorial review |

Do not combine machine time and agent/human time into one misleading number.

## Success criteria for the next expansion

Proceed to a larger Tahoe batch only if:

- at least 80% of prequalified assignments generate drafts on the first build;
- no more than 10% of assignments are invalid due to preventable coverage/destination errors;
- machine build remains under 5 seconds warm;
- coordinator corrections are limited to small, documented evidence fixes;
- every exception has a structured reason code;
- the review queue is usable without re-querying agents.

If those criteria are not met, fix the opportunity index or graph provenance before adding more agents.

## First implementation decision

Before launching the next batch, choose one of these paths:

1. **Route-only expansion within current bounds:** fastest; uses the existing pack and tooling. **Coverage-first expansion:** slower initially; required if the desired Tahoe inventory includes Echo Lakes, eastern/southern Tahoe, or broader TRT coverage. **Parallel hybrid:** Lane A/B/C work within current bounds while Lane E prepares the footprint decision. This is the recommended default because it preserves momentum without forcing out-of-coverage routes.

## Recommended immediate next step

Execute Phase 1 with two parallel managing agents:

- Lane A: build the official Tahoe route-opportunity inventory.
- Lane E: classify coverage constraints and propose footprint expansion.

Then freeze a prequalified batch before launching route-research lanes. This directly attacks the dominant trial-01 bottleneck instead of scaling agent count blindly.
