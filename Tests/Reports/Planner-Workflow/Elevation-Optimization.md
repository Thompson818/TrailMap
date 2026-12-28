# Elevation and multi-segment cursor regression results

Implemented in the web prototype. Run the applicable automated web gate from the workspace root:

```sh
scripts/test-web.sh
```

Result: 12 elevation tests passed, four existing segment audit checks passed, both JS syntax checks passed. `python3 Tests/check_fixtures.py` also passed for both supplied PDFs. Native source was unchanged; iPhone tests are outside this change's affected scope.

## Behavior fixes

The graph now resolves one hit on the active route using cumulative route distance in metres. Negative local distances and points beyond a segment are rejected. Shared endpoints resolve once; the following nonempty segment owns the boundary. Hidden and NoData spans have no hover dot or map marker. Hiding a segment retains its axis offset. Map positioning follows the segment under the crosshair independent of which segment is selected for editing. Coordinates interpolate between samples instead of jumping to the nearest sample. Legacy profiles lacking sample coordinates use accepted route geometry as a fallback.

## Request optimization

- A 200 ms debounce avoids requesting every intermediate edit. Scheduled obsolete jobs and late responses cannot replace current geometry.
- Coordinate samples are reused across segments, overlapping profiles and reloads. The persistent cache holds at most 6,000 finite samples; missing values and failures remain retryable.
- Sample spacing is stable within each accepted leg, normally 75 m, with adaptive coarsening for long segments. Existing profile caches are preserved. Control-leg endpoints are retained, so this is a soft sample budget rather than a strict 180-point cap.
- New samples are fetched in batches of at most 40, with at most three active service requests globally. Concurrent requests for the same coordinate share work. Profiles remain segment-local; cached elevations never reuse a previous caller's distance values.
- Completed profiles are persisted into saved browser draft data immediately.

The network fixture proves 180 uncached samples form five batches with three concurrent calls. Re-requesting a cached profile makes zero new fetches; extending a two-sample profile by one new sample fetches only that new coordinate, including after cache serialization/reload. These are deterministic request-count/concurrency measurements, not a claimed wall-clock speedup against the live USGS service. First-time uncached elevation still depends on that remote service and retains the existing timeout/error/retry UI.

## Regression coverage

`Tests/elevation-regression.cjs` exercises the shared production service and actual app canvas/request scheduling functions:

1. Negative/out-of-range/NoData sampling.
2. One segment hit on the cumulative axis, including shared boundaries and hidden segments.
3. Interpolated coordinate on segment two.
4. Canvas produces one hover dot and one map-marker position with multiple segments and multiple routes; selected segment can differ from hovered segment; leaving clears the marker.
5. Overlapping sample cache and persistent reload reuse.
6. In-flight request deduplication and caller-local distances.
7. Bounded batch size and concurrency.
8. Retrying failed and NoData requests.
9. Repeating a request does not cancel its pending timer.
10. Old responses cannot replace a new geometry revision.
11. Empty trailing segment does not swallow the route-end cursor.
12. Rapid edits debounce earlier scheduled work.

Manual browser smoke: reloaded localhost with the new service script, observed the restored route/profile, used keyboard ArrowRight on the profile, inspected one visible dot/crosshair/readout and one map marker, and checked zero console errors. The restored browser route had data only in its first segment; second-segment and multi-route behavior was validated by the deterministic canvas integration test rather than claimed as a live-service E2E run.
