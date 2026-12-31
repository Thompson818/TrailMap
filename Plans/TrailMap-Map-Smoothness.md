# Map smoothness research

Status: hypotheses and test plan, not measured performance improvements.

## What to borrow

- [Apple Maps gestures](https://support.apple.com/guide/iphone/explore-maps-with-immersive-views-ipha937272d1/ios)
  provide the interaction reference: direct drag, pinch, rotation, and
  two-finger tilt. Match the feeling of the map staying attached to your
  fingers before tuning momentum or adding motion.
- [OsmAnd's performance guidance](https://osmand.net/docs/user/troubleshooting/maps-data/)
  identifies terrain, contours, POIs, and extra detail as separate workloads.
  For TrailMap, favor an outdoor hierarchy by default rather than asking the
  user to turn off useful content.
- [MapLibre's architecture](https://github.com/maplibre/maplibre-gl-js/blob/main/ARCHITECTURE.md)
  distinguishes tile parsing/layout on workers from layer-by-layer drawing.
  [Mapbox's performance model](https://docs.mapbox.com/help/troubleshooting/mapbox-gl-js-performance/)
  separately tracks render, source update, and layer update cost.
  Lower opacity alone may help legibility without reducing rendering work.
- [Apple's hitch guidance](https://developer.apple.com/videos/play/tech-talks/10855/)
  and [ProMotion documentation](https://developer.apple.com/documentation/quartzcore/optimizing-iphone-and-ipad-apps-to-support-promotion-displays)
  favor predictable frame delivery over targeting a fixed maximum refresh
  rate. A display-link or JavaScript callback is a timing proxy, not proof
  that a frame appeared on screen.

## Candidate experiments, in order

1. **Keep map gestures independent of UI work.** Audit camera callbacks and
   SwiftUI mutations during motion. Coalesce auxiliary HUD/readout updates
   while moving, flush the final camera on settle, and keep map rendering and
   live route/location feedback responsive. Count bridge and UI updates to
   verify work is reduced. Reuse the existing unchanged-overlay write guard;
   do not redesign the renderer to try this.
2. **Reduce layout and drawing where detail is not useful.** After the
   visual changes, A/B later activation zooms for residential streets,
   unnamed paths and low-priority symbols; this is different from dimming
   existing layers. Keep the followed route, important trails, peaks,
   trailheads and key orientation cues readable. Test detail returning in
   both zoom directions; do not hide and rebuild all labels on every drag.
3. **Avoid an empty map between tile sets.** Check whether blanking is
   caused by a cold pack range read, decode, missing coverage or renderer
   eviction. Only then test retaining coarse coverage or bounded
   adjacent-zoom cache tuning. Record memory and reads; no external tile
   requests or pack growth.
4. **Tune 3D separately.** If hitches cluster at pitch/terrain engagement,
   test retaining terrain through short pitch reversals or reducing only
   distant decorative detail, without relaxing offline coverage safety.
   Adjust ease/inertia only after pinches stay anchored and materially
   smoother frame delivery is demonstrated. Honor Reduce Motion.

## First device comparison

Use the same iPhone, pack, theme and camera in each A/B pair; alternate the
order. Run dense Tahoe shoreline and a quieter mountain view, including
short drag, flick, pinch, rotate, and tilt; separate cold from warm runs and
flat navigation from pitched navigation and native fallback. Keep the phone
offline for the core checks. Test with a route shown and repeat without a
route. Record input response, frame intervals/hitches, time until tiles and
labels settle, visible blanking, and map-anchor jumps; track memory and power
when comparing cache/terrain changes. Use existing battery diagnostics for
counters and a physical-device trace or recording for visible hitches. Do
not infer frame pacing from still screenshots.
