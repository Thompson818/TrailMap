# Yosemite route expansion trial procedure using SWE-2 Flash agents

Status: **procedure documented only**. Do not select the batch, assign agents, modify recipes, or generate routes until the user explicitly approves execution.

This procedure tests whether route finding, recipe creation, generation, validation, and exception triage can become a repeatable sub-minute-per-routine-route workflow. It uses the existing Yosemite prototype pipeline and parallel SWE-2 Flash agents for route research/recipe drafting. A coordinator remains responsible for integration, validation, and final reporting.

## 1. Trial objective

Expand the current ten-route Yosemite candidate catalog with a new controlled batch of routes while measuring both machine time and wall-clock work.

The trial answers:

1. Can SWE-2 Flash agents produce accurate route recipes from authoritative references plus OSM evidence?
2. What fraction of routes become clean validated drafts without coordinator intervention?
3. What is the median/p80/p95 wall-clock time per route by work category?
4. Which failure modes remain common enough to automate next?
5. Does parallel agent work reduce elapsed batch time without increasing integration errors?

The trial does **not** approve routes for public release. Outputs remain `candidate-validated` or `candidate-review-required` until editorial review.

## 2. Success targets

Separate machine generation from end-to-end route development.

| Measure | Target |
| --- | ---: |
| Machine generation per route, warm cache | under 60 s, expected under 2 s |
| Routine end-to-end median time per route | under 60 s |
| Routine end-to-end p80 time per route | under 90 s |
| Clean candidates requiring no coordinator recipe repair | at least 70% |
| Structural validation failures entering final report | 0 |
| Unresolved anchors in final merged build | 0 |
| Swift decode/validation passes | 100% of exported `.trailmap-route.json` files |
| Review-required cases | explicitly classified, never silently forced clean |

A strict under-one-minute guarantee for every route is not a valid acceptance criterion because some authoritative route descriptions are ambiguous. The target applies to routine clean candidates; exceptions must be isolated and measured separately.

## 3. Fixed trial scope

- Region: Yosemite planning extract already used by the prototype.
- Existing baseline: ten routes in `data-pipeline/route_catalog/yosemite-pilot-recipes.json`.
- Expansion batch size: **20 additional routes**.
- Route IDs must not duplicate existing IDs.
- All route sizes in final reporting must use **KB or larger**, never bytes as the displayed unit.

Batch composition should be deliberate rather than simply the twenty easiest trails:

| Type | Target count | Purpose |
| --- | ---: | --- |
| Simple out-and-back | 10–12 | Tests the common high-volume case. |
| Loop | 2–4 | Tests distinct outbound/return legs and closure topology. |
| Point-to-point | 2–3 | Tests nonzero endpoint separation and shuttle-style routes. |
| Multi-leg composite summit/destination | 2–3 | Tests corridor chaining. |
| No exact one-to-one OSM relation | at least 2 | Tests anchor/snapping and graph assembly. |
| Known ambiguous official mileage/endpoints | at most 2 | Includes realistic exceptions without letting them dominate. |
| Geographic diversity | Yosemite Valley, Glacier Point area, and Tuolumne/Tioga area within the current extract | Prevents a Valley-only result. |

Do not use commercial catalog data as geometry or copied descriptions. NPS/USFS sources may supply names, official reference statistics, endpoints, and operational notes. OSM supplies geometry and network structure.

The current cached extract covers approximately `[-119.66, 37.69, -119.27, 37.94]`. That supports Yosemite Valley, Glacier Point, and much of the Tuolumne/Tioga corridor, but generally excludes Wawona, Mariposa Grove, and Hetch Hetchy. Those districts are out of scope for this first Flash trial unless the source index is deliberately expanded and re-cached as a separate preflight experiment.

## 4. Roles and write boundaries

### Coordinator

The coordinator may be a higher-capability model or the main session agent. It is responsible for:

- freezing the batch manifest;
- assigning disjoint route sets;
- integrating recipe fragments;
- resolving duplicate IDs/anchors;
- running generation and validation;
- exception triage;
- timing analysis;
- final report.

Only the coordinator writes the merged recipe file, runs the shared builder, or edits shared validation tooling during the trial.

### SWE-2 Flash route agents

Use four parallel Flash agents, five assigned routes each. If elapsed-time comparison is desired, use two waves of two agents rather than more than four concurrent agents; do not exceed four without explicit approval.

Each route agent:

- receives a disjoint list of route candidates;
- researches authoritative references;
- inspects OSM evidence;
- writes exactly one route-fragment JSON file and one notes file in its own agent directory;
- records timing events;
- does not edit shared files;
- does not run the full generator;
- does not mark a route editorially approved.

### Optional validation reviewer

A separate read-only Flash agent may review integrated fragments before generation. It must not edit files. It returns a list of schema, uniqueness, endpoint, and obvious corridor concerns.

## 5. Inputs and existing tools

| Path/tool | Role |
| --- | --- |
| `data-pipeline/route_catalog/yosemite-pilot-recipes.json` | Existing ten-route baseline and schema examples. |
| `data-pipeline/route_catalog/build_yosemite_pilot.py` | Candidate generation, elevation, metrics, exports, timing. |
| `data-pipeline/route_catalog/router.py` | Routable network and relation-constrained routing. |
| `data-pipeline/route_catalog/validate_yosemite_outputs.py` | Structural validation; currently hardcodes the default output directory. |
| `data-pipeline/build/yosemite-route-catalog/yosemite-osm-index.pkl.gz` | Cached prototype OSM index. |
| `data-pipeline/research/yosemite-route-pilot/nps-trail-samples.geojson` | Cached NPS centerline evidence for comparison/investigation. |
| `data-pipeline/research/yosemite-route-pilot/osm-relation-index.json` | Prior route-relation inventory; useful but not exhaustive. |
| `data-pipeline/build/yosemite-route-catalog/terrarium/` | Cached terrain tiles when present. |

### Required preflight tooling fixes before execution

These are small prerequisites, not part of route research:

1. Refactor `validate_yosemite_outputs.py` to accept `--generation-dir`, `--output`, and optional `--swift-evidence` arguments. It currently hardcodes `data-pipeline/build/yosemite-route-catalog`, which prevents clean isolated trial validation.
2. Use the stable Swift harness wrapper `data-pipeline/route_catalog/validate_route_package.sh`, which compiles `TrailMap/RouteModels.swift` with the route-package prelude/main sources under `data-pipeline/route_catalog/swift/`. Do not rely on `/tmp` harnesses.
3. Use `data-pipeline/route_catalog/timing_log.py` to append wall-clock timing events to JSONL files. Do not reconstruct trial timing primarily from file modification times.
4. Confirm the Python environment has `osmium`, `numpy`, and Pillow. On this machine `/tmp/trailmap-gis/bin/python` currently satisfies that requirement, but `/tmp` is ephemeral. If absent, create a trial venv from `data-pipeline/route_catalog/requirements.txt`.

No other pipeline feature work is required for the first Flash trial.

## 6. Trial artifact layout

Use a fresh directory per trial, for example:

```text
data-pipeline/build/yosemite-route-expansion-trials/2026-xx-xx-flash-01/
  batch-manifest.json
  timing-events.jsonl
  preflight/
  agents/
    agent-1/routes-fragment.json
    agent-1/notes.md
    agent-1/timing-events.jsonl
    agent-2/...
    agent-3/...
    agent-4/...
  integrated/
    yosemite-expanded-recipes.json
    integration-report.json
  generation/
    routes.json
    route-candidates.json
    route-review.geojson
    build-metrics.json
    routes/...
  validation/
    swift-interchange-validation.txt
    output-validation.json
    validation-summary.json
  report/
    expansion-trial-report.md
    process-time-summary.json
```

Do not overwrite the existing ten-route prototype output. The merged recipe file is a trial artifact until the process is accepted.

## 7. Timing protocol

Every agent and the coordinator writes JSONL timing events. One line per event:

```json
{"actor":"agent-1","routeId":"example-route","category":"officialResearch","startUtc":"2026-01-01T00:00:00Z","endUtc":"2026-01-01T00:01:20Z","notes":"NPS trail page and trailheads PDF checked"}
```

Allowed categories:

- `batchSelection`
- `officialResearch`
- `osmInspection`
- `recipeAuthoring`
- `fragmentReview`
- `integration`
- `generation`
- `structuralValidation`
- `swiftValidation`
- `exceptionInvestigation`
- `documentation`
- `coordination`

Rules:

1. Use UTC ISO-8601 timestamps.
2. Record waiting/idle time separately as `coordination`, not as route work.
3. If work spans multiple routes, split time approximately and state that it is estimated in `notes`.
4. Machine builder timings remain authoritative for machine execution; JSONL is for wall-clock work.
5. Final reporting must show median, mean, p80, p95, and total by category, plus per-route end-to-end time.

## 8. Route-fragment contract

Each Flash agent emits one JSON object containing only its assigned routes:

```json
{
  "schemaVersion": 1,
  "agent": "agent-1",
  "anchors": [
    {
      "id": "example-trailhead",
      "name": "Example Trailhead",
      "kind": "trailhead",
      "coordinates": [-119.6, 37.7],
      "note": "Coordinate evidence/source note"
    }
  ],
  "routes": [
    {
      "id": "example-route",
      "name": "Example Route",
      "tripType": "out-and-back",
      "startName": "Example Trailhead",
      "endName": "Example Trailhead",
      "return": "reverse",
      "legs": [
        {
          "label": "Example Trail to Example Destination",
          "start": "example-trailhead",
          "end": "example-destination",
          "corridorRelation": 123456,
          "snapMeters": 250
        }
      ],
      "reference": {
        "distanceMi": 4.0,
        "gainFt": 900,
        "publisher": "National Park Service",
        "url": "https://www.nps.gov/...",
        "basis": "Exact sentence or table row basis, including whether distance is one-way or round trip"
      },
      "research": {
        "status": "candidate",
        "confidence": "high",
        "osmEvidence": "Relation/way/node IDs inspected and why they match",
        "ambiguities": [],
        "operationalNotes": []
      }
    }
  ]
}
```

Required rules:

- `id` uses lowercase alphanumeric words separated by hyphens.
- anchor IDs are stable lowercase hyphenated strings.
- coordinates are WGS84 `[longitude, latitude]`.
- `coordinates` are hints/evidence, not permission to guess; every named anchor should be checked against OSM objects when possible.
- use `corridorRelation` when a verified OSM relation matches a required trail corridor.
- use `preferRelation` only when the corridor is helpful but should not hard-constrain routing.
- use `snapMeters` above 250 only with a written reason.
- use `return: "reverse"` only for true out-and-back routes.
- loop routes need explicit distinct legs where the outbound and return paths differ.
- point-to-point routes must not declare `return: "reverse"`.
- reference distance/gain must include exact basis and source URL.
- if authoritative references conflict, record both in `research.ambiguities`; do not average them.
- if a route cannot be represented confidently, omit it from `routes` and document it in notes as `unsuitable` or `needs-coordinator-decision`.

## 9. Detailed execution procedure

### Phase 0 — coordinator preflight

1. Create the trial directory structure.
2. Verify the Python environment:

   ```sh
   PY=/tmp/trailmap-gis/bin/python
   "$PY" - <<'PY'
   import osmium, numpy, PIL
   print('route-catalog python environment ok')
   PY
   ```

   If `/tmp/trailmap-gis/bin/python` is missing, create a fresh venv and install `data-pipeline/route_catalog/requirements.txt`; record the exact interpreter path in `batch-manifest.json`.
3. Implement or verify the two tooling prerequisites: configurable validator output and stable Swift harness location.
4. Copy the baseline recipes into `integrated/yosemite-expanded-recipes.json` without yet adding new routes.
5. Seed the preflight output with the existing cached source index and terrain tiles. The builder stores both caches inside its output directory, so a fresh directory would otherwise repeat Overpass and terrain downloads:

   ```sh
   cp data-pipeline/build/yosemite-route-catalog/yosemite-osm-index.pkl.gz \
     data-pipeline/build/yosemite-route-expansion-trials/<trial>/preflight/
   cp -R data-pipeline/build/yosemite-route-catalog/terrarium \
     data-pipeline/build/yosemite-route-expansion-trials/<trial>/preflight/
   ```

6. Run a preflight generation into `preflight/`:

   ```sh
   "$PY" data-pipeline/route_catalog/build_yosemite_pilot.py \
     --recipes data-pipeline/build/yosemite-route-expansion-trials/<trial>/integrated/yosemite-expanded-recipes.json \
     --output data-pipeline/build/yosemite-route-expansion-trials/<trial>/preflight \
     --workers 8
   ```

   Do not use `--refresh-index` unless the trial is specifically testing source extraction; refreshing adds network variability.
7. Confirm preflight produces ten routes with no unresolved anchors.
8. Record preflight machine time separately from expansion-route time.

### Phase 1 — batch selection and assignment

1. Build a candidate pool from official NPS/USFS hike lists and the existing research artifacts.
2. Remove the ten already-generated baseline routes.
3. Select 20 routes matching the composition table above.
4. For each selected route, record in `batch-manifest.json`:

   ```json
   {
     "routeId": "proposed-id",
     "name": "Official or working name",
     "assignedAgent": "agent-1",
     "typeTarget": "simple-out-and-back",
     "district": "Yosemite Valley",
     "officialSourceUrls": [],
     "selectionReason": "popular/day-hiking priority"
   }
   ```

5. Freeze the manifest before launching agents. Route additions after freeze require coordinator note and must not silently replace failures.
6. Assign disjoint routes to agents. Never assign the same route to two agents as a race; duplicated effort would contaminate timing.

### Phase 2 — Flash-agent route research and recipe drafting

Launch four parallel SWE-2 Flash agents. Each agent follows this sequence for every assigned route:

1. **Authoritative definition.** Find the official NPS/USFS hike description or table row. Determine trailhead, destination, route variant, whether mileage is one-way or round trip, and any permit/seasonal caveat.
2. **OSM evidence inspection.** Inspect the cached OSM index/relation evidence. Identify exact route relations, constituent ways, trailhead nodes, destination nodes/ways, and relevant access tags. Record source IDs.
3. **Endpoint selection.** Choose anchors that represent the hike endpoints, not merely centroids of waterfalls/lakes when the trail endpoint is elsewhere. Add a note whenever the endpoint is approximate.
4. **Corridor design.** Use exact relation constraints where verified. For composite hikes, use ordered legs. For routes without an exact relation, use graph routing with conservative snap limits and document why.
5. **Reference metadata.** Copy only statistics and factual metadata needed for comparison; do not copy prose descriptions wholesale.
6. **Fragment writing.** Write `routes-fragment.json` matching the contract.
7. **Notes writing.** Write `notes.md` with one section per route: official basis, OSM evidence, ambiguity, expected validation risks.
8. **Timing.** Write timing events continuously.
9. **Self-check.** Validate JSON syntax locally and confirm route/anchor references resolve textually. Do not run the full shared generator.

### Phase 3 — fragment intake and integration

Coordinator only:

1. Parse every `routes-fragment.json` with Python JSON, not ad hoc text extraction.
2. Check:
   - unique route IDs across agents and baseline;
   - unique or intentionally shared anchor IDs;
   - every leg start/end references an anchor;
   - trip type and return behavior agree;
   - coordinates are inside or near the Yosemite extract bbox;
   - relation IDs are numeric where present;
   - reference URLs exist in the fragment;
   - `research.status` is present.
3. Reject malformed fragments back to the responsible agent with a focused correction prompt. Do not silently rewrite substantive route choices.
4. Merge accepted anchors/routes into `integrated/yosemite-expanded-recipes.json` after the baseline ten.
5. Write `integration-report.json` listing accepted, corrected, rejected, and needs-decision routes.
6. Optionally have the read-only validation reviewer inspect the merged file before generation.

### Phase 4 — generation

Seed the generation cache, then run the existing builder once for the merged file:

```sh
cp data-pipeline/build/yosemite-route-catalog/yosemite-osm-index.pkl.gz \
  data-pipeline/build/yosemite-route-expansion-trials/<trial>/generation/
cp -R data-pipeline/build/yosemite-route-catalog/terrarium \
  data-pipeline/build/yosemite-route-expansion-trials/<trial>/generation/

"$PY" data-pipeline/route_catalog/build_yosemite_pilot.py \
  --recipes data-pipeline/build/yosemite-route-expansion-trials/<trial>/integrated/yosemite-expanded-recipes.json \
  --output data-pipeline/build/yosemite-route-expansion-trials/<trial>/generation \
  --workers 8
```

Capture stdout to `generation/build-run.log`.

Generation outcomes:

- unresolved anchors: integration failure; return to the owning agent or fix as coordinator with timing recorded;
- no-path errors: inspect corridor constraints, access filters, endpoint snaps, and missing OSM connectivity;
- warnings: do not treat as automatic failure; classify as review evidence;
- reference mismatch: do not alter geometry merely to match a published number.

If individual routes require recipe iteration, run the full builder again after edits. The prototype does not yet support single-route incremental generation; record this overhead in machine timing.

### Phase 5 — validation

#### Swift interchange validation

Compile or reuse the stable harness prepared in preflight. The harness must decode `TrailRoutePackage` using the real `TrailMap/RouteModels.swift` model definitions and validate coordinate/format constraints. Run it over every generated `.trailmap-route.json` and save output as `validation/swift-interchange-validation.txt`.

Every file must print `decoded and validated`. Any failure stops final acceptance until fixed.

#### Structural validation

Run the configurable validator against the trial generation directory, for example after the preflight fix:

```sh
"$PY" data-pipeline/route_catalog/validate_yosemite_outputs.py \
  --generation-dir data-pipeline/build/yosemite-route-expansion-trials/<trial>/generation \
  --output data-pipeline/build/yosemite-route-expansion-trials/<trial>/validation/output-validation.json \
  --swift-evidence data-pipeline/build/yosemite-route-expansion-trials/<trial>/validation/swift-interchange-validation.txt
```

Current validator checks include:

- all files exist and are non-empty;
- GeoJSON/candidate geometry equality;
- GPX parse and point-count equality;
- TrailMap JSON geometry and elevation consistency;
- coordinate validity;
- maximum step length;
- topology/start-end behavior;
- summit/landmark spot checks where configured;
- Swift pass count.

The current hardcoded spot checks apply only to existing routes. New-route-specific checks must be added sparingly and only where independent evidence exists; do not invent circular checks that merely compare the output to itself.

### Phase 6 — exception triage

Classify every expansion route into exactly one state:

| State | Meaning |
| --- | --- |
| `clean-candidate` | No warnings or only low-risk metadata warnings; structural validation passes; reference comparison is coherent. |
| `review-required-reference` | Geometry appears credible but official distance/gain/endpoint basis conflicts or is ambiguous. |
| `review-required-access` | Permit, seasonal, conditional, or access metadata affects operational availability. |
| `review-required-geometry` | Snap, continuity, relation, or centerline evidence suggests a real geometry issue. |
| `unsuitable-current-data` | Cannot represent confidently with current sources. |

For each non-clean route write a short exception card:

```json
{
  "routeId": "example",
  "state": "review-required-reference",
  "primaryIssue": "official distance mismatch",
  "evidence": ["generated 6.4 mi", "NPS page says 7.2 mi", "NPS centerline supports generated endpoint"],
  "recommendedDecision": "keep generated geometry; editor must choose endpoint basis",
  "agentMinutes": 0.0,
  "coordinatorMinutes": 0.0
}
```

Do not use distance ratio alone to declare bad geometry. Yosemite Falls and Clouds Rest demonstrated that published mileage can be inconsistent while generated geometry closely follows authoritative centerlines.

### Phase 7 — timing analysis and report

Produce `report/process-time-summary.json` and `report/expansion-trial-report.md`.

Required tables:

1. Route summary: name, distance, full cumulative gain, primary gain/net, raw KB, gzip KB, status.
2. Machine timing: source extraction, index load, network build, routing, terrain downloads, elevation, export, catalog writing, orchestration, validation. Rows must sum to the relevant totals or explicitly state exclusions.
3. Wall-clock timing: selection, official research, OSM inspection, recipe authoring, integration, generation, validation, exception investigation, documentation, coordination. Rows must sum to total measured working time.
4. Per-route timing: median/mean/p80/p95 and route count by clean/review/unsuitable state.
5. Agent quality: number of fragments accepted without correction, corrected, rejected, and common error types.
6. Bottleneck analysis: top three recurring sinks and specific automation recommended next.

File sizes must be displayed in KB or larger.

## 10. Flash-agent prompt template

Use one prompt per agent, substituting the assigned route list and paths:

```text
You are agent-N in a controlled Yosemite route-catalog expansion trial. You are running as SWE-2 Flash: be fast, but do not guess.

Workspace: /Users/jlampertius/Desktop/Offline Map App
Trial directory: data-pipeline/build/yosemite-route-expansion-trials/<trial>/agents/agent-N
Assigned routes: <exact five route names/IDs>

Task:
For each assigned route, research authoritative NPS/USFS route definitions and inspect existing OSM evidence. Produce a route recipe fragment for the existing TrailMap Yosemite pipeline. Do not edit shared files and do not run the full route builder.

Required outputs:
1. <trial>/agents/agent-N/routes-fragment.json
2. <trial>/agents/agent-N/notes.md
3. <trial>/agents/agent-N/timing-events.jsonl

Read first:
- data-pipeline/route_catalog/yosemite-pilot-recipes.json
- data-pipeline/research/yosemite-route-pilot/osm-relation-index.json
- relevant cached NPS evidence under data-pipeline/research/yosemite-route-pilot/

Rules:
- Coordinates are WGS84 [longitude, latitude].
- Use official NPS/USFS sources for reference stats and operational caveats.
- Use OSM relations/ways/nodes for geometry evidence; record exact IDs.
- Do not use AllTrails, Wikiloc, Strava, Gaia, onX, CalTopo, or other commercial catalog data.
- Do not average conflicting official distances; record ambiguity.
- Do not invent endpoints. If the endpoint is uncertain, mark the route needs-coordinator-decision.
- Use corridorRelation only for verified matching relations.
- Use return reverse only for true out-and-back routes.
- Follow the fragment schema in Plans/TrailMap-Yosemite-Route-Expansion-Procedure.md exactly.
- Validate JSON syntax before finishing.
- Record timing events using categories officialResearch, osmInspection, recipeAuthoring, and coordination.

Return a concise summary listing routes completed, routes needing decision, and files written.
```

## 11. Coordinator correction prompt template

When a fragment fails intake:

```text
Your fragment for <route-id> failed intake for this specific reason: <reason>.
Correct only that issue. Do not change unrelated routes or substantive endpoint/corridor choices unless the failure evidence requires it.
Rewrite <path>/routes-fragment.json and append a timing event with category recipeAuthoring.
Reply with what changed.
```

## 12. Stop conditions

Stop and ask the user before proceeding if any of these occur:

- more than 30% of agent fragments are malformed or substantively unusable;
- repeated agents use commercial catalog geometry or copied descriptions;
- the cached OSM index lacks a major district needed for most of the batch;
- generation produces systemic no-path failures unrelated to individual recipe mistakes;
- structural validator or Swift harness fails on baseline routes before expansion;
- licensing/provenance requirements cannot be represented accurately.

## 13. Trial decision criteria

After the report, choose one of three outcomes:

1. **Adopt procedure:** at least 70% of clean candidates meet the sub-minute routine target, validation is clean, and integration corrections are minor.
2. **Iterate procedure:** quality is acceptable but timing is dominated by correctable integration or research friction.
3. **Do not scale with Flash alone:** geometry/endpoint errors or hallucinated evidence require too much coordinator repair.

The decision should be based on measured evidence, not agent confidence.

## 14. Immediate next action when approved

When the user says to execute, perform only these first steps initially:

1. implement/verify the preflight tooling fixes;
2. create the trial directory;
3. build and freeze the 20-route manifest;
4. report the manifest and agent assignments for approval before launching the Flash agents.

This extra checkpoint prevents a poorly chosen batch from contaminating the timing trial.
