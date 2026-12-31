# TrailMap Phase 1 validation

Baseline: `9918a34` on local `devin/trailmap-phase1`, local `main` plus the recovered Explorer integration. This checkpoint covers Explorer, background download/replacement, pack contracts, route-editing model and visualization A/B. The separate Native UI changes are not included in the checkpoint IPA. Nothing was signed, installed, uploaded, or published.

## Verified checkpoints

- Explorer renderer contracts, browser comparison and Terrain Lab route editor: 26 Node tests passed. The browser A/B smoke also verified synchronized cameras, matched 3D meshes, candidate-only artifact URLs, and same-origin byte ranges.
- The included-routes Web API regression: four tests passed; on Windows the child process needs a real `python3` on its session PATH instead of the Microsoft Store alias.
- Route transforms/history: Windows Swift smoke passed with unchanged production leg type declarations extracted from `TahoeRouting.swift`; no rerouting or UI was exercised by this smoke.
- GeoPDF fixtures: Bear Lake and 10T41 passed geographic viewport/control point checks. Pack manifest byte lengths and SHA-256 match the corrected LF checkout for their coverage/cartography artifacts.
- xcross 2.4.3 with iPhoneOS 27.3 SDK: integrated checkpoint compiled and linked for arm64 iPhone, producing `build/xcross-ios/TrailMap.ipa` unsigned. Dependencies resolved to the existing MapLibre 7.1.0 pin. This compile is not equivalent to launching the app on a device.

## Windows build

```powershell
$local = $env:LOCALAPPDATA
$swift = "$local\Programs\Swift\Toolchains\6.4.4+Asserts\usr\bin"
$python = "$local\Programs\Python\Python313"
$env:PATH = "$swift;$python;$python\Scripts;C:\Program Files\Git\cmd;$env:PATH"
$xcross = "$local\xcross\bin\xcross.exe"
& $xcross swift doctor
& $xcross swift build --project=TrailMap.xcodeproj --scheme TrailMap --configuration debug --target-platform iphone --swift-backend native-legacy --ipa
```

Swift runtime on PATH is required for Windows SwiftPM manifest evaluation; Git is required to resolve Xcode package dependencies. The default backend was not rerun after fixing PATH. The legacy-backend and manifest option deprecation messages did not prevent the successful build. Signing and installation were not attempted.

## Remaining release evidence

- iPhone: Explorer discovery with included/custom routes, overlap and preview, selection/clearing, pack replacement, GeoPDF, VoiceOver, Dynamic Type, Reduce Motion, and offline behavior. Repeat representative browser A/B captures with the same pack revision in app DEBUG before claiming native visual fidelity.
- iPhone: background transfer with lock/suspension and network transitions; check app relaunch, explicit force-quit, progress restoration, resume/retry, insufficient storage, corrupt archive, a large pack, and replacement interrupted before index commit. Old maps/routes must remain usable. Force-quit may cancel system transfers; recovery on relaunch is the gate.
- macOS host: `python3 scripts/test-native.py fast --check route-explorer --check route-editing`; compile and run `Tests/PackTransferRecoverySmoke.swift` with the pack smoke app sources in `data-pipeline/NEW-MAP-RUNBOOK.md`, substituting it for `Tests/MapPackSourceSmoke.swift`.
- Xcode simulator/device: run the overlap, map picker, route editor and elevation UI tests, plus offline and performance validation against a baseline. The full Glacier contour research fixture is not present in this checkout; do not treat that generated-candidate gate as passing.

Production visualization and map releases are not part of this phase. User approval is still required before production visualization changes or pack regeneration.
