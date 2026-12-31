# Reproduce a Terrain Lab A/B variant on iOS (DEBUG only)

This launch-time harness imports one arm of a browser Terrain Lab A/B JSON export into the app’s existing renderer. It does not change defaults, preferences, region selection, or the shipping style.

## Run it

1. Export the comparison’s schema-version-1 JSON. For the first smoke test, use the **same region** for A and B, put the camera well inside its offline footprint (zoom in to give the tilted view room), leave A at its defaults, and set B’s hillshade intensity to `0` or `1`. Keep the mesh off in both arms for this first pass.
2. Install/run a **Debug** build with the matching demo pack available. For the simulator, use an absolute path accessible to the simulator process, or copy the JSON into the app’s `Documents` and pass its basename. On a physical device, copy it directly to TrailMap’s `Documents` via Files or Finder File Sharing and pass only the basename, e.g. `compare.json`. In the Xcode Debug Run scheme, enter each flag and value as separate launch arguments.
3. Open the map that matches the selected arm: browser `tahoe` → app `tahoe-desolation`, browser `glacier` → app `glacier-national-park`. Open it normally, or use the existing `-debug-region <regionID>` shortcut. The snapshot does not pick/switch a pack; it is ignored on any other pack.

Example on a Mac with a booted simulator and the Debug app installed:

```sh
APP=com.jlampertius.TrailMap
xcrun simctl launch --terminate-running-process booted "$APP" \
  -debug-region tahoe-desolation \
  -debug-ab-snapshot "/absolute/path/to/compare.json" -debug-ab-variant a
# Relaunch with b (and change -debug-region if B uses Glacier).
```

## Quick validation

- Check the Debug console for `TrailMap A/B: loaded variant …; applies only to …`. Capture A and then B after tiles settle, without moving the camera. With matching region and viewport geometry, center/zoom/bearing should agree within renderer limits. The numeric hillshade override should change only the existing hillshade (zero removes its shading); `null` keeps the app’s normal zoom-dependent/style-specific paint. Keep the app’s Relief layer enabled in both runs.
- Export a second comparison with B’s mesh enabled and the shared camera pitched, e.g. **28°** at a well-inside location. Relaunch with B and confirm the app’s 3D control shows terrain. Try an edge view and confirm the renderer stays or returns to flat rather than bypassing offline coverage checks.
- For the native flat fallback, launch with the existing `-qa-map-probe` and open **Create** on the matching map; that flag routes Create to Native instead of WebKit. Confirm the same hillshade override and initial center/zoom/bearing at zero pitch. Native fallback cannot reproduce a mesh.
- Negative controls: launch without A/B flags, with the wrong region, or with an invalid snapshot (e.g. `schemaVersion: 2` or intensity `1.1`). Expect normal rendering with no imported settings. No flags or snapshot data are persisted. Release builds do not read the flags.

## Fidelity limits

- The snapshot provides only camera, mode, and numeric hillshade settings. It cannot supply URLs, source/style data, or artifacts. Use the same pack revision and layer settings for valid comparisons; the harness does not verify that browser and app pack bytes or styles match. `null` means the app baseline, not a copy of the browser baseline.
- Viewport width/height are validated as browser CSS dimensions (240–1600 per axis) but do not resize the app. Match orientation, visible map aspect/framing, and app UI as closely as practical. Device scale, tile zoom limits, masks, label placement, overlays, and normal application camera actions (e.g. route fit or recenter) can still differ. Use a fresh launch before moving the view.
- With the mesh off, iOS initializes at zero pitch even if the browser’s shared camera is pitched. To compare flat framing, export at pitch `0`. In WebKit, a terrain arm requests the snapshot pitch only if above the normal 5° release threshold and within the live coverage guard. If refused or dropped, move farther from the edge/zoom in and re-export; you can also engage 3D manually with the existing control for a qualitative comparison. Low-pitch mesh and pitched-without-mesh browser views are not reproduced.
- The import is a small local JSON file (up to 64 KiB); it is read once per process with both flags present. If no valid snapshot matches the current map, the existing startup camera behavior (including `-debug-camera`, if supplied) still applies.
