# TrailMap build 23: iPhone Battery Test results

Retrieved 20 retained reports from the paired iPhone before implementation. Eight were from build 23; all were valid, observed all 96 scripted actions per run and verified renderer restoration. The table uses build-23 data only.

| Treatment | Mode | Host CPU ms per measured s, reference -> treatment | Adjacent-pair CPU change | Renderer signal |
|---|---|---:|---|---|
| Control | 2D | 52.06 overall | 14.0% repeat spread | 495 source writes across four control blocks |
| Skip unchanged overlays | 2D | 57.69 -> 52.24 | -24.6%, +7.1% | Source writes 250 -> 103 |
| Stop idle map checks | 2D | 50.79 -> 52.62 | +8.8%, -0.9% | Idle callbacks 907 -> 76 |
| Combine redundant updates | 2D | 51.87 -> 49.46 | -13.8%, +4.8% | Source writes 250 -> 245 |
| Control | 3D | 47.60 overall | 19.2% repeat spread | 495 source writes across four control blocks |
| Skip unchanged overlays | 3D | 46.39 -> 42.89 | -9.4%, -5.8% | Source writes 250 -> 103 |
| Stop idle map checks | 3D | 46.64 -> 47.05 | -2.0%, +3.6% | Idle callbacks 998 -> 1024 |
| Combine redundant updates | 3D | 48.01 -> 44.00 | -9.2%, -7.6% | Source writes 250 -> 245 |

All six comparisons are inconclusive. Source writes fell 58.8% in both modes with the unchanged-overlay treatment, while bridge bytes fell only about 2%. Flat idle callbacks fell 91.6% without a repeatable host CPU improvement. The large 3D batching CPU increase observed on build 22 did not repeat; this run does not justify enabling batching either. No treatment settings were changed based on these results.

The host CPU counter excludes the separate WebContent process and GPU. These results identify avoidable app work, not a measured power draw or a demonstrated cause of battery drain. Session-to-session differences in the absolute CPU readings should not be treated as build speedups.

Recommended next experiments:

1. Assign revisions to static route geometry and layers; suppress unchanged serialization on the Swift side. Send location and the elevation cursor separately. Verify final-fix delivery, route edit latency and cancellation before comparing power.
2. Separate true stationary idle from camera and terrain reconciliation. Instrument reasons for reactivation and keep offscreen/background map work paused; preserve rendering wakeups on state changes.
3. Capture several alternating-order runs with matched brightness, thermal state and route/camera timing. Profile app CPU, WebContent and GPU together and judge the power/latency tradeoff before changing baselines.
