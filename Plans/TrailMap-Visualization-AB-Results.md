# TrailMap visualization A/B results

## Round 1: web hillshade intensity

The reviewer moved and zoomed the synchronized maps in the first run. The
scored rerun used the preset views; keep the original votes as exploratory.

Both panels used the same regional pack and a synchronized flat camera.
A was the Terrain Lab's default zoom-dependent hillshade. B used the fixed
intensity shown below. This was a web comparison, not an iPhone validation.

| Test | Preset camera (lon, lat; zoom) | B intensity | Exploratory | Scored |
| --- | --- | --- | --- | --- |
| Tahoe / Desolation overview | -120.18, 38.93; 11.4 | 0.90 | B | A |
| Tahoe / Desolation close-up | -120.18, 38.93; 14 | 0.45 | B | B |
| Glacier / Logan Pass overview | -113.718, 48.696; 11.5 | 0.85 | A | A |
| Glacier / Logan Pass close-up | -113.718, 48.696; 14 | 0.45 | A | A |

User feedback: some shading options made mountains much too bright when fully
zoomed out. The feedback did not identify a specific panel, region, or zoom.

## Round 2: highlight tone

At preset zoom 9.8, both variants retained the default shading intensity.
A used the default highlight tone; B used muted highlights. The reviewer
preferred A in both Tahoe / Desolation and Glacier / Logan Pass. The muted
highlight tone did not win either view; this does not resolve the brightness
observation at wider zoom.

## Round 3: wide overview relief

Both regions used their previous centers at preset zoom 8.8.
A uses the default web shading, B reduces intensity to 0.20, and both use
the default highlight tone. The reviewer submitted notes rather than votes:

- Tahoe: "A looks better but its shading is too bright."
- Glacier: "A looks much better but its shading get a bit too bright"

## Round 4: moderate relief

Same wide cameras and highlight tone as round 3, with B at 0.35 instead
of 0.20. Tahoe preferred B. In Glacier the reviewer left a note: "B generally
looks better but darker regions get too dark."

## Round 5: lifted shadows

Both panels used the same wide cameras, intensity of 0.35 and default
highlight tone. A used the existing shadow color; B used a lighter shadow
color. Tahoe: no difference. Glacier: B.

## Round 6: overview candidate against the current default

The current web default (A) beat the combined candidate (B: intensity 0.35,
lighter shadows, unchanged highlights) in the wide Tahoe, wide Glacier, and
Desolation overviews. Logan Pass note: "A is slightly better but peaks are
getting too bright." Keep the baseline as the reference; do not adopt the
combined candidate. The bright-peak issue remains open.

## Round 7: local-road clutter

Santa Cruz Mountains Redwoods is the dense-map stress case from the
iPhone screenshots; Mount Shasta / Castle Crags is a mixed-density reference,
and Glacier is a sparse control. The first web test uses South Lake Tahoe as
a proxy for a developed area and Logan Pass as the sparse control, not as
validation of the Santa Cruz pack.

The test compared default local roads with quieter local roads, leaving
the rest unchanged. South Lake Tahoe: B. Logan Pass: no difference.

## Round 8: trail prominence at multiple zooms

Both arms kept the same road styling. B subdued trail lines at lower zoom
and restored full opacity at zoom 14.

| View | Preference |
| --- | --- |
| South Lake Tahoe overview | B |
| South Lake Tahoe detail | No difference |
| Echo Lakes trail network | A |
| Logan Pass overview | A |
| Logan Pass detail | No difference |
| Avalanche Creek trail network | A |

Do not apply a blanket trail fade: it helped the developed overview but
lost in three trail-focused views. Next, test whether de-emphasizing minor
roads and tracks while preserving hiking trails makes dense overviews
easier to read. Use Santa Cruz as the stress case when its pack is available,
and keep a trail-focused view as a control. Validate in the iPhone renderer
before making production changes.

## Round 9: quieter minor roads and tracks

A used the default map style. B reduced minor-road and track opacity while
retaining ordinary hiking trail and major-road opacity.

| View | Preference |
| --- | --- |
| South Lake Tahoe overview | B |
| South Lake Tahoe detail | B |
| Tahoe West Shore | B |
| Echo Lakes trail network | No difference |
| Logan Pass | No difference |

Keep B as a candidate: it was preferred in all three road-rich views and
neither trail-focused control showed a difference. The combined test does
not isolate the contribution of tracks. On Santa Cruz, compare quieter roads
alone against quieter roads and tracks using the same pack and camera. No
production approval yet.

## Round 10: access-context candidate on the real Santa Cruz pack

First test on the actual Santa Cruz Mountains Redwoods pack pulled from the
user's iPhone (all artifacts checksum-verified against the installed
manifest; read-only extraction). A used the default style. B reduced
minor-road and track opacity while retaining hiking trails and major roads
(the Round 9 candidate).

| View | Preference |
| --- | --- |
| Santa Cruz full region overview (z10.5) | B |
| Fall Creek / Felton dense trails (z12.5) | B |
| Boulder Creek town roads detail (z13) | B |
| Big Basin / Skyline-to-the-Sea (z12) | No difference |
| Castle Rock / Saratoga Gap (z12.5) | A |
| Glacier / Logan Pass control (z12) | No difference |

The candidate won every clutter-dominated view in the stress case and did
not overcorrect in the sparse control. However, the default won at Castle
Rock / Saratoga Gap, a trail-first view where tracks serve as access
routes. This mirrors Round 8, where subdued trails lost in trail-focused
views. Next: isolate the track variable - compare quieter minor roads alone
against quieter minor roads plus tracks on the same Santa Cruz cameras. If
the roads-only arm matches or beats the combined arm in trail-first views
without losing the clutter benefit, prefer roads-only. No production
approval yet; iPhone-renderer validation still required for any finalist.

## Round 11: track increment on Santa Cruz

Both arms quieted minor roads. A left tracks at full strength; B also
dimmed highway=track ways. Same cameras as Round 10.

| View | Preference |
| --- | --- |
| Santa Cruz full region overview (z10.5) | B |
| Fall Creek / Felton dense trails (z12.5) | No difference |
| Boulder Creek town roads detail (z13) | A |
| Big Basin / Skyline-to-the-Sea (z12) | B |
| Castle Rock / Saratoga Gap (z12.5) | B |
| Glacier / Logan Pass control (z12) | No difference |

Combined with Round 10, the pattern is zoom-dependent: dimming minor roads
and tracks helps at overview zooms (z10.5-12) but cost legibility at the
z13 town detail view, where roads-only was preferred. Castle Rock is
instructive: default beat roads+tracks (Round 10), yet roads+tracks beat
roads-only (Round 11) - partial dimming that singles out one class reads as
imbalance. A flat opacity reduction is the wrong shape. Next candidate:
zoom-adaptive de-emphasis, fading minor roads and tracks at overview zooms
and restoring full strength by z13-14. No production approval yet.

## Round 12: zoom-adaptive on Santa Cruz (valid re-run)

NOTE: the first zoom-adaptive run was invalidated - the zoom-inside-match
expression was silently rejected by MapLibre, so both panels rendered the
default. Fixed by restructuring to zoom-at-root composite expressions and
verified live in the browser before the re-run.

A was the default. B faded minor roads and tracks at overview zooms,
restoring full strength by z13.5.

| View | Preference |
| --- | --- |
| Santa Cruz full region overview (z10.5) | B |
| Fall Creek / Felton dense trails (z12.5) | Note |
| Boulder Creek town roads detail (z13) | B |
| Big Basin / Skyline-to-the-Sea (z12) | B |
| Castle Rock / Saratoga Gap (z12.5) | Note |
| Glacier / Logan Pass control (z12) | A |

User notes: downtown Santa Cruz has many irrelevant trails that look like
sidewalks. Near Uncle Billys cabin (Castle Rock) there are many short or
discontinuous garbage trail fragments that block the view and visually
overwhelm. Separately: the last test made trails in darker map regions
harder to see.

Interpretation: the clutter problem is partly a data-density problem -
urban footways that are really sidewalks, plus short/discontinuous trail
fragments - not just an opacity problem. Dimming trail-class lines costs
legibility in dark forest regions (Glacier control went to A). Next
candidate: zoomfade minor roads ONLY, leaving all trail classes at full
strength, tested across all four maps (Tahoe, Yosemite, Glacier, Santa
Cruz) at overview and detail zooms. User explicitly requested all four
maps in every subsequent test.

## Round 13: zoom-adaptive minor roads only, all four maps

A was the default. B faded ONLY minor roads at overview zooms (full strength
by z13.5); all trail classes stayed at full opacity at every zoom. First
all-four-maps round: Tahoe, Yosemite (newly added to the lab), Glacier,
Santa Cruz.

| View | Preference |
| --- | --- |
| Tahoe overview (z11) | Note: B looks better |
| South Lake Tahoe detail (z13) | No difference |
| Yosemite overview (z10.5) | No difference |
| Yosemite Valley detail (z13) | No difference |
| Glacier overview (z11) | No difference |
| Glacier Logan Pass detail (z13) | No difference |
| Santa Cruz overview (z10.5) | B |
| Santa Cruz Castle Rock detail (z12.5) | No difference |

User note: roads and trails are not gracefully fading in and out while
zooming; they should. Cause: the composite match-inside-interpolate
expressions step at zoom stops rather than interpolating. Fix implemented:
minor roads and tracks now render on their own dedicated layers
(${region}-roads-minor/-tracks/-track-casing), making every treatment a
pure zoom-driven interpolation with continuous fading. This is also the
production-shaped implementation.

Interpretation: roads-only zoomfade never lost anywhere and won both dense
overviews - the benefit scales with clutter density and costs nothing in
sparse maps. Removing track dimming eliminated the Glacier penalty seen in
Round 12, confirming dimmed tracks caused the dark-region legibility loss.

Round 14 tests whether tracks can rejoin the fade with a gentler curve
(full recovery by z12.5 instead of z13.5, higher mid-zoom opacity) now that
fading is smooth. Detail rounds moved to z12 so they sit inside the active
fade zone rather than trivially testing full-strength rendering.

## Round 14: smooth-fade roads and tracks, all four maps

First round with layer-split rendering (minor roads and tracks on dedicated
layers, pure zoom-interpolated opacity) and the gentler curve: full strength
by z12.5, higher mid-zoom opacity. B faded minor roads AND tracks; hiking
trails stayed full strength. A was the default.

| View | Preference |
| --- | --- |
| Tahoe overview (z11) | B |
| South Lake Tahoe detail (z12) | Note |
| Yosemite overview (z10.5) | Note |
| Yosemite Valley detail (z12) | No difference |
| Glacier overview (z11) | B |
| Glacier Logan Pass detail (z12) | No difference |
| Santa Cruz overview (z10.5) | B |
| Santa Cruz Castle Rock detail (z12) | No difference |

Notes: B preferred at South Lake Tahoe but the maximum brightness /
polarizing color of roads is still too bright. B preferred at Yosemite
overview but when zooming in, the darker trails do not get bright again
soon enough.

Breakthrough: B never lost a round and won every overview across all four
maps. The smooth-fade architecture eliminated both the stepping artifact
and the Glacier dark-region penalty. Two refinements requested: (1) road
color/brightness at full strength is too bright - a color question, not an
opacity question; (2) the fade curve should restore trail brightness sooner
when zooming in. Next iteration tunes the recovery curve and tests a dimmer
road color at detail zooms. Still no production approval; iPhone-renderer
validation required for any finalist.

## Testing track expansion (labels, line identity, color schemes)

User direction: extend A/B testing beyond terrain/clutter to (1) label fade-in/out behavior and fonts, (2) color schemes and line types for roads/highways/trails. Critical complaint: some roads are indistinguishable from trails at a glance — not acceptable.

New compare-lab probes (compare-only, strict protocol, B-only opt-ins):
- roadColor: 'steel' — roads/highways shift to cool steel blue-gray (#8ea3b5) vs warm brown trails
- trailLine: 'dashed' — trails/tracks get line-dasharray for identity independent of color
- roadTone: 'muted' — dimmer road color (#9aa4ad) for the detail-zoom brightness complaint
- roadDetail/trackDetail: 'zoomfade-fast' — full strength returns by z12 instead of z12.5
- labelFade: 'defer' — all label layers shift +1 zoom later (setLayerZoomRange), contour labels untouched

New guided modes:
- guided=refine-fade: A = round-14 winner (zoomfade), B = zoomfade-fast + muted roads — addresses "roads too bright at detail" and "trails don't brighten soon enough"
- guided=line-identity: A default, B = steel roads + dashed trails — the road/trail confusion test
- guided=label-defer: A default, B = deferred labels — the label clutter/timing test

Font exploration blocked on glyph assets: only Noto Sans Regular exists in web/fonts. Testing other fonts/weights requires generating signed-distance-field glyph PBFs (fontnik or similar). Queued as a build task.

Correction (user feedback): multi-variable bundles violate the one-variable-per-round protocol. The line-identity and refine-fade modes were split into isolated tests:
- guided=line-color: road hue only (steel vs default) — A pure default
- guided=line-type: trail line type only (dashed vs solid) — A pure default
- guided=fade-speed: fade recovery timing only — both panels zoom-fade; B recovers by z12 instead of z12.5
- guided=road-tone: road color brightness only — both panels zoom-fade identically; B mutes road color
- guided=label-defer: label timing only (unchanged, already single-variable)

## Round 15 — line-color: steel-blue roads vs default gray (single variable)

| View | Pick |
|---|---|
| Tahoe overview | A |
| Tahoe South Lake Tahoe detail | A |
| Yosemite overview | No difference |
| Yosemite Valley detail | No difference |
| Glacier overview | A |
| Glacier Logan Pass detail | No difference |
| Santa Cruz overview | No difference |
| Santa Cruz Castle Rock detail | No difference |

Result: steel-blue roads rejected — never won, actively lost 3 of 8. The road/trail confusion complaint is not solved by cooling the road hue; default gray roads preferred wherever a difference was visible. Hypothesis for follow-up: the actual confusion may be tracks (dirt roads) sharing the exact brown of hiking trails, not the gray paved roads. Line-type test and/or track-color isolation are the next probes.

## Round 16 — line-type: dashed trails vs solid (single variable)

| View | Pick |
|---|---|
| Tahoe overview | B |
| Tahoe South Lake Tahoe detail | B |
| Yosemite overview | B |
| Yosemite Valley detail | B |
| Glacier overview | B |
| Glacier Logan Pass detail | B |
| Santa Cruz overview | No difference |
| Santa Cruz Castle Rock detail | A |

Result: dashed trails strongly preferred — 6 of 8 wins, one tie, one loss (Castle Rock detail, dense rock-climbing fragments area the user previously flagged as garbage-trail clutter). Line type is a confirmed identity differentiator independent of color. The Castle Rock loss is consistent with the data-quality issue there (short fragments look worse when emphasized), not necessarily a dashes problem. Follow-up: track-identity probe and short-fragment filtering remain open questions.

## Round 17 — fade-speed: z12 recovery vs z12.5 recovery (single variable)

All 8 rounds: No difference. Interpretation: the half-zoom difference in fade recovery timing is imperceptible in practice. Decision: adopt the faster z12 recovery curve at zero perceptual cost, since the user originally reported trails brightening too late. The zoomfade-fast curve becomes the reference candidate.

## Baseline fix — label layer ordering bug

User observation confirmed: service labels (overnight/facilities: campsites, trailheads etc.) were added BEFORE road/trail line layers in the hydro renderer, so lines drew over label text. Fixed: both service label layers now sit in the label block above all line layers. Applies to both panels equally (baseline correction, not a test variable).

## Latent bug found — label-defer probe was broken

The compareLabelMinZooms declaration never landed in app.js (silent anchor miss in an earlier edit), so the label-defer test would have thrown at runtime. Fixed; the label-defer round must be treated as never-validly-run.

## Round 18 — label-color: cool-white labels vs warm cream (single variable)

| View | Pick |
|---|---|
| Tahoe overview | A |
| Tahoe South Lake Tahoe detail | A |
| Yosemite overview | A |
| Yosemite Valley detail | No difference |
| Glacier overview | A |
| Glacier Logan Pass detail | A |
| Santa Cruz overview | A |
| Santa Cruz Castle Rock detail | A |

Result: cool-white labels decisively rejected — 7 of 8 for default. The user prefers warm-toned labels; the confusion complaint is not solved by cooling label hue. Refinement hypothesis: the problem is brightness/saturation of the dim tan trail labels (#e4d4b8), not warmth. Next candidate: warm-white #faf5ea — same warm family, higher luminance, still distinct from the deeper trail brown.
