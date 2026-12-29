# TrailMap battery results — build 26 suite (2026-12-29)

Source: 20 reports pulled from iPhone 15 Pro after reconnect
(`Library/Application Support/TrailMap/Diagnostics/BatteryTests`), covering
build 22 (4 runs), build 23 (8 runs), and a complete fresh build-26 suite
(8 runs, 2 per treatment). **Every build-26 run completed with zero
invalidation reasons** — the first fully valid suite.

## Build-26 paired within-run results (B = treatment, A = control)

| Treatment | CPU Δ run 1 | CPU Δ run 2 | Source writes | Bridge bytes | Verdict |
|---|---|---|---|---|---|
| skip-unchanged-overlay-updates | +0.9% | +2.8% | 250 → 103 (−59%) | 202 → 197 KB | inconclusive |
| combine-redundant-map-updates | −2.6% | −0.1% | 250 → 245 | 202 → 198 KB | inconclusive |
| stop-idle-map-checks | +2.5% | +0.9% | 245 → 250 | 198 → 202 KB | inconclusive |

Control-aa runs (harness sanity) are not scored; baseline CPU varied
96–167 ms/s across runs, so deltas under ±5% are noise.

## Interpretation (now consistent across builds 22, 23, and 26)

1. **skip-unchanged-overlay-updates reliably eliminates 59% of renderer
   source writes but does not reduce measured app CPU** — CPU actually rose
   slightly (within noise) in both build-26 repetitions. Bridge traffic
   barely moves (~2.5%) because route/pin overlays are small. The cost of
   overlay updates is upstream in Swift-side serialization, not the write
   or the bridge transfer.
2. combine-redundant-map-updates and stop-idle-map-checks show no effect
   in any build. Neither should ship.
3. Host CPU during active scripted navigation is ~95–103 ms/s (~10% of one
   core). The harness drives 50 camera commands per 48 s block; continuous
   tile re-rendering from camera motion is the likely power driver, not
   overlay bookkeeping.

## Recommendation

- Keep all three treatments **off** (current shipping state). No further
  iterations of overlay-write reduction are justified.
- If power work continues, the only evidence-backed experiment left is
  skipping unchanged overlays **before Swift serialization** and measuring
  app CPU + WebContent/GPU separately — expected value is low given the
  bridge byte counts.
- Bigger lever, unmeasured so far: camera-update cost during navigation
  (tile re-render frequency). That is a rendering-venue experiment, not an
  overlay one, and would need GPU-side measurement to evaluate honestly.
