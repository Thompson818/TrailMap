# Tahoe trail route database

This is the operator runbook for a **draft hike catalog**, not a replacement for Tahoe's existing offline trail network. The first trial reuses the shipped Tahoe Desolation pack and writes a separate `routes.sqlite`. It does not edit the pack, register a new app component, build a California graph, or publish routes.

## Architecture

| Stage | Input | Output and owner |
| --- | --- | --- |
| Pack preflight | `coverage.json`, `graph.sqlite`, `places.sqlite`, `elevation.sqlite` | Local tool verifies inputs, determines the shared footprint and fingerprints the pack. |
| Itinerary intake | Agency hike lists, trailhead descriptions, dated access guidance | Import structured rows when available. Flash agents fill gaps in evidence, not trace or generate paths. |
| Generation | Explicit ordered anchors and the existing directed graph | Local tool snaps, routes, measures and samples the pack's USGS 3DEP elevation. It writes a draft SQLite catalog, review geometry and exceptions. No model or live service is needed. |
| Review | Route line, pack provenance, reference, snap evidence and warnings | Editor decides whether the line is the intended hike, checks access, and records corrections separately. No automatic publication. |

The draft database contains stable hike IDs, names, trip types, distance/gain/loss in meters, and JSON for the itinerary definition, geometry, profile and warnings. It does not contain a new routing graph. `places.sqlite` helps find anchors, but the name returned by search is never used as a routing key. Graph row IDs belong to this pack revision; recipes store coordinates and evidence, not graph row IDs.

The bundled map spans a larger area than its routing graph and DEM. For this trial the graph metadata bounds are approximately `[-120.32, 38.82, -120.05, 39.04]` (west, south, east, north); use the live preflight's `effectiveBounds`, not the basemap or county outline. Even inside that rectangle, missing links or elevation can prevent a draft. Do not assume this is a whole-Tahoe pack, or that it covers the full Tahoe Rim Trail.

The compact graph does not preserve source way IDs, corridor memberships or complete access tags. Ordered via anchors constrain the draft but do not prove which named trail was followed. Every successful result remains review-required. In a later statewide build, preserve those source IDs/access tags in a sidecar keyed to the graph revision and add corridor-constrained matching before considering automatic advancement. Keep the pack exporter and catalog builder independent so a route-only update does not rebuild tiles or terrain.

## 1. Preflight and select the batch

From the repository root, use a Python environment with `data-pipeline/route_catalog/requirements.txt` installed. The tool reads only local pack assets. Use `--pack /absolute/path/to/pack` before the subcommand if the chosen pack is not the bundled one.

```sh
PY=/tmp/trailmap-gis/bin/python
"$PY" data-pipeline/route_catalog/build_tahoe_routes.py preflight
"$PY" data-pipeline/route_catalog/build_tahoe_routes.py locate --name 'Echo Lake'
```

If the interpreter is missing, create a venv and install the requirements before starting the timed trial. Save the preflight output with the trial records. Do not launch agents if preflight fails or the selected trails require a larger footprint.

Use the source hierarchy in `data-pipeline/route_catalog/preferred-sources.json` before broad web search. Tier-1 managing-agency sources establish the itinerary and access facts; tier-2 long-trail/local authorities corroborate variants; tier-3 map/gazetteer data supplies geometry evidence; commercial catalogs are discovery leads only.

Start with a small batch of 6-10 distinct itineraries sourced from official USFS or other managing-agency material. Prefer straightforward out-and-backs with clearly documented trailheads and turnarounds; add a well-documented loop and point-to-point only if the full paths fit in coverage. Assign disjoint IDs. Do not substitute easier routes after generation without recording the original attempts.

## 2. Prepare inputs

The following is a **schema example only**; the coordinates and reference do not identify a real route:

```json
{
  "schemaVersion": 1,
  "routes": [{
    "id": "example-out-and-back",
    "name": "Example out-and-back",
    "tripType": "out-and-back",
    "anchors": [
      {"label": "Signed trailhead", "coordinates": [-120.20, 38.90], "evidence": "Source identifying the entrance, not the parking lot centroid"},
      {"label": "Trail turnaround", "coordinates": [-120.21, 38.92], "evidence": "Source identifying the trail arrival, not the lake centroid"}
    ],
    "reference": {"url": "https://example.org/hike", "basis": "Mileage for this exact round-trip itinerary", "distanceMeters": 6000},
    "notes": "Record relevant access questions here; do not infer an open trail."
  }]
}
```

- `coordinates` are WGS84 `[longitude, latitude]`. Use the trail entrance or accessible destination point, never a lake center, waterfall pin, or similarly named road junction without evidence.
- `out-and-back`: list outbound anchors only. The builder checks that the return can legally retrace the same edges; it does not substitute a detour. `point-to-point`: distinct endpoints. `loop`: at least four entries including the first anchor repeated at the end; include evidence-backed via points on both sides of the loop.
- Skip `distanceMeters` if no comparable official statistic exists. Use full itinerary meters, not one-way mileage for a round trip. Keep conflicting figures in the evidence rather than choosing a number to fit the draft.
- A 50 m snap limit is intentional. When a route fails, fix the evidence, select the appropriate pack, or defer the route. Do not add artificial geometry or widen the limit to get a pass.

**Flash handoff.** Give each agent only its assigned itinerary IDs, the preflight result, the input contract, and `data-pipeline/route_catalog/preferred-sources.json`. Ask it to return one schema-v1 fragment in its own directory and, separately, a short list of unrepresentable or ambiguous assignments. Ask for the official itinerary variant, evidence-backed trail endpoints and necessary via points, comparable reference distance when available, and dated access caveats. Agents should search the preferred tier-1/tier-2 resources before broad web search. Use `locate` for leads, not final proof. No commercial tracks, no edits to the pack or shared inputs, no agent-generated geometry, and no agent running the shared build. The operator merges fragment `routes` arrays into a single schema-v1 file, without silently dropping or replacing assignments. The build command checks the contract and duplicate IDs.

## 3. Build and review

Run only when ready to start the actual trial. Use a new trial directory and a new output subdirectory each time:

```sh
TRIAL=data-pipeline/build/tahoe-route-trials/trial-01
"$PY" data-pipeline/route_catalog/build_tahoe_routes.py build \
  --recipes "$TRIAL/recipes.json" --output "$TRIAL/drafts"
```

| Artifact | Use |
| --- | --- |
| `routes.sqlite` | The draft catalog (`PRAGMA user_version=1`, `meta`, `routes`). `meta` records the input pack provenance. No app installation implied. |
| `review.json` | Route dispositions, snaps, warnings and exceptions. Inspect counts even when the command succeeds; a valid batch can contain zero routable candidates. |
| `route-review.geojson` | Overlay successful drafts against the map to verify the intended route. |

Review the first batch against official alignments where available, especially road/footpath transitions, Lake Tahoe shoreline access and wilderness trailheads. Check out-and-backs retrace the intended corridor, verify that a loop is a real loop, and check current closures/permits independently. Do not copy review-required output into the bundled pack. For a future published artifact, review ODbL attribution and redistribution obligations, and add a separate approval/export step. Rebuild from corrected inputs into another new directory so the original trial evidence is retained.

## 4. Measure the scaling result

Use actual timestamps for selection, source/anchor research, intake, machine build and editorial triage. Report elapsed batch time separately from summed agent time when assignments run in parallel. Keep attempted, drafted, rejected and edited counts. For the sub-minute goal, measure from an imported itinerary record to a reviewable draft, and report source research and editorial review separately; a fast draft is not a publishable route. Report file sizes in KB or larger.

The next scale step depends on what fails: source-list adapters if research dominates; source-aware graph/corridor sidecars if alignment corrections dominate; a larger pack if good routes routinely fail coverage. Do not add more agents to compensate for missing graph or terrain coverage.
