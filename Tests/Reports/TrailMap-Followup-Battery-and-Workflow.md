# TrailMap follow-up: Battery Test and development timing

## iPhone Battery Test evidence

Copied 12 reports from the paired iPhone before starting implementation. These are app-work diagnostics, not measurements of device power; host CPU does not include the WebContent or GPU processes.

| Build | Reports | Valid | Findings |
|---|---:|---:|---|
| 19 | 8 | 0 | Older failures included treatment-restore reporting errors, brightness changes and incomplete work. |
| 20 | 1 | 0 | Control, flat: first script finished; the second stationary window was 8.508 s and the second script did not start. Restoration verified. |
| 21 | 3 | 0 | Control only: two flat runs and one 3D run. All three stopped before the first script. Restoration verified; no renderer fallback. |

Build 21's first settle plus stationary windows took 12.425 s, 12.430 s and 12.492 s against a 12 s schedule. The benchmark allowed only 250 ms of lateness against the original phase schedule. Delay at consecutive boundaries was cumulative, even though the next script had not yet emitted an action. The reports also misleadingly displayed 0% repeat spread from one partial block. No report established a noise floor or justifies enabling a new power-saving treatment.

The runner now requests a zero-tolerance clock wakeup and starts each measured window from its actual boundary. It keeps each script's action deadlines fixed relative to that script's start and preserves the 250 ms per-action allowance. A measured window overrun above 550 ms is invalid; the original 115 s hard stop still applies to the whole run. The report keeps the true initial timestamp and won't report repeat spread unless it has four valid control blocks. This is workload version 2; don't pool it with version 1. Host smoke verifies a deliberately delayed stationary wakeup, full script duration, cancellation, and hard-stop teardown. The fix still needs a completed on-phone suite.

## Development workflow

Measured six host checks on the same Intel Mac. The baseline used the existing runner with an empty compiled-check cache; the comparison used a separate empty cache with the new runner and the same check set. Both passed. These are single wall-clock samples on a shared machine; one geometry check in the comparison had a 55 s wall-clock outlier despite passing, so the exact percentages aren't guaranteed.

| Measure | Before | After |
|---|---:|---:|
| Full host lane (cold) | 244.38 s | 201.70 s (17.5% lower) |
| Compiling the three shared-source host checks, including library compilation | 151.7 s | 62.9 s (58.5% lower) |
| Battery-only run with a warm cache | No targeted mode | 6.15 s |

The runner builds its common Swift sources as one cacheable test support module. Independent geometry and battery checks remain separate, and a cached binary still reruns its assertions. `python3 scripts/test-native.py fast --check battery-core` is the targeted iteration loop; omit `--check` for all host checks. Focused UI lanes build only the simulator's active architecture; the release UI lane retains its original settings. The single simulator UI lane remains serial to avoid contention and lifecycle races. Build-for-testing and test-without-building remain separate, and phone deployment is reserved for acceptance. These host timings are not Xcode iPhone build or UI runtime timings.
