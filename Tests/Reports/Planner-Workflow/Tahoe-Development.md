# Tahoe development verification

TrailMap 0.6 build 6 is a native development build for testing local Tahoe route creation. The current display adapter is the offline PDF canvas. The new shaded Tahoe map is generated from source terrain and mapped features. Routing, elevation and place lookup use separate local files. The full release still needs the planned tile renderer, boundaries, interchange bundle and physical offline qualification.

## Reproduction

See [data build and local server commands](../../../data-pipeline/README.md). The pilot bounds are west −120.32, south 38.82, east −120.05 and north 39.04. The terrain grid contains 2,682 × 2,928 cells. SQLite reported `ok` on `quick_check`. The web server samples those same blocks at `http://localhost:4173`.

## Verified results

- The 17 elevation regressions, 4 segment checks and both supplied GeoPDF fixture checks passed.
- The initial focused iPhone 15 Pro simulator run passed the Tahoe Create workflow with the USDA Forest Service pilot pack. It created two legs, calculated elevation, restarted with a durable draft and saved the route.
- The host Swift smoke used the production graph and terrain readers under a network-denying sandbox. The Forest Service test followed 1,772.90 m and 1,777.72 m legs at Glen Alpine and generated 72 and 73 samples. The 1.12 s cold measurement includes data load under concurrent development work. The warm repeat took less than 1 ms at the report precision. Neither measurement is a device percentile.
- The local bulk web endpoint returned heights for three independent Glen Alpine coordinates. A timed loopback request took about 15 ms.
- The bundled pack is now the parallel OSM candidate `dev-da909ff1-b1f02cc5-a57df3ec` (46,876 nodes, 94,706 directed edges). The earlier USDA Forest Service pack remains under `data-pipeline/build/tahoe-usfs-pack`.
- The host Swift routing smoke against the bundled OSM pack followed 1,970.86 m and 1,805.97 m Glen Alpine legs and generated 80 and 74 samples; the warm repeat was under 1 ms at report precision.
- The iPhone 15 Pro simulator suite passed 11/11, including the Tahoe local route draft/save/reopen/edit workflow. A follow-up Tahoe-only run against the OSM pack also passed.
- The simulator Library contained a hashed `Routes/v2/*.trailmaproute` document after save; `unzip` showed authoritative `route.json` and `route.gpx`, two segments, ready profile and nonzero totals.
- A `.trailmaproute` opened through the simulator was imported into `Application Support/TrailMap/Routes/v2` and decoded as `import-test-route` with a ready profile.
- Route bundle host smoke covered network/direct leg kinds, legacy geometry, GPX escaping, invalid archives, deflate-compressed archives and empty segment-name normalization.
- A simulator launch at `accessibility-extra-large` content size completed without a crash; full Dynamic Type layout audit remains open.
- The signed Debug build `0.6 (6)` was installed and launched on Thomas' paired iPhone 15 Pro.

Record the pack revision and exact simulator and install outcomes below when qualification finishes.
