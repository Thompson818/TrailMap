# TrailMap build 22: iPhone Battery Test results

Copied 20 retained reports before starting follow-up work. Eight were from build 22, covering four experiments each in 2D and 3D. All eight were valid: every run completed 14 phases and all 96 scripted actions, verified renderer state restoration, and took about 112 seconds. Earlier build reports are not pooled with these results.

| Treatment | Mode | Reference -> candidate work counters | Host CPU ms / measured s (A -> B) | Host CPU change by adjacent pair |
|---|---|---|---:|---|
| A/A control | 2D | 4 identical control blocks | 103.62 overall | 7.5% control repeat spread |
| Skip unchanged overlays | 2D | Source writes 250 -> 103; bridge bytes 202907 -> 198677 | 100.83 -> 102.89 | +2.6%, +1.5% |
| Stop idle map checks | 2D | Idle callbacks 930 -> 70 | 170.70 -> 220.23 | +42.7%, -0.7% |
| Combine redundant updates | 2D | Source writes 250 -> 245; bridge bytes 202266 -> 198871 | 105.54 -> 103.97 | -3.6%, +0.6% |
| A/A control | 3D | 4 identical control blocks | 106.88 overall | 4.5% control repeat spread |
| Skip unchanged overlays | 3D | Source writes 250 -> 103; bridge bytes 202698 -> 198649 | 101.02 -> 105.14 | +0.0%, +8.0% |
| Stop idle map checks | 3D | Idle callbacks 940 -> 976 | 95.77 -> 98.08 | +4.9%, +0.0% |
| Combine redundant updates | 3D | Source writes 255 -> 240; bridge bytes 202959 -> 198791 | 148.18 -> 344.02 | +52.9%, +279.5% |

**Recommendation:** Don't enable a new power-saving switch on this evidence. The unchanged-overlay guard consistently eliminates 58.8% of source writes; retain the existing behavior. That did not lower host CPU, and the bridge still sent almost all bytes. Try a versioned delta or revision check before serialization so the host only sends route geometry when it changes. Keep the latest location independent; compare marker latency and confirm the last fix is never dropped.

The flat idle-check guard suppressed 92.5% of callbacks without a repeatable CPU improvement. Profile the actual callback work, separating stationary idle from camera reconciliation and reactivation, before changing its trigger. The 3D batching run is a regression signal, not proof of mechanism: capture separate app, WebContent and GPU activity and repeat with alternating order. Consider testing a lower 3D update cadence only if it preserves camera and marker responsiveness.

These are single-session app-work proxies, not watts or percentage of battery saved. `getrusage(RUSAGE_SELF)` excludes separate renderer/GPU processes and cannot attribute the observed spikes to a specific operation.
