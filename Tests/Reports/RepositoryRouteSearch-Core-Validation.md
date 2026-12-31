# Repository route-search portable core validation

Date: 2026-12-31T20:40:38Z

## Scope

Implemented the portable, non-UI client core described in `Plans/TrailMap-Repository-Route-Search.md` in `TrailMap/RepositoryRouteSearch.swift`. The implementation is module-internal and does not edit `TrailMap/OfflinePacks.swift`, UI files, production catalogs, or publication inputs.

Covered core behavior:

- root `routesIndex` descriptor decoding/validation, including HTTPS normalization, byte/digest/token caps, and isolated unsupported-schema status;
- schema-v2 artifact Codable models and strict semantic validation;
- exact compressed size and SHA-256 validation before decompression;
- a bounded pure-Swift gzip/DEFLATE decoder rejecting trailing garbage, concatenated members, bad checksums, invalid trees, and output over 8 MiB;
- schema/type/range/string/duplicate/conditional-pair/forbidden-field validation, including artifact-wide URL and HTML rejection;
- exact artifact-to-catalog region/revision/name/kind consistency validation;
- content-addressed artifact cache, repository-bound catalog snapshot cache, atomic writes, corrupt-entry deletion, backup/protection attributes where available, and LRU eviction;
- injectable async artifact transport plus an ephemeral `URLSession` implementation;
- deterministic remote route identity, exact mirror grouping, source preference, merge, pure local query matching, and projection budget primitives.

## Validation performed on Windows

Environment: Swift 6.4.4 (`x86_64-unknown-windows-msvc`), Python 3.13.17, xcross 2.4.3.

```text
python scripts/test-route-search-core.py
RepositoryRouteSearchSmoke: PASS
route-search-core: PASS
```

The script creates all gzip members and catalogs in a fresh system temporary directory. It uses `build/route-search-fixtures/routes-index-v2.fixture.json` byte-for-byte and never writes production catalog data. Covered cases include exact fixture validation, gzip round-trips, trailing garbage, concatenated gzip members, invalid gzip, an over-8-MiB gzip bomb, digest/size mismatch, wrong types, invalid ranges/strings/timestamps, duplicate pack/route IDs, forbidden keys/URLs/HTML, missing conditional source pairs, nonempty ultralight sections, catalog mismatches, cache reuse/corruption/stale-content separation, unsupported future schema behavior, query purity, mirror merging, and budget isolation.

A direct Swift 6 language-mode compile also passed:

```text
swiftc -swift-version 6 -Onone TrailMap/RepositoryRouteSearch.swift Tests/RepositoryRouteSearchSmoke.swift
```

Additional ad hoc gzip validation on Windows round-tripped 24 empty/tiny/random/text/binary cases up to 70,000 bytes. A Huffman-heavy 4 MiB sample decompressed in about 0.16 s in an optimized Windows build; device performance still must be measured separately.

## xcross validation

The file reference and build-file entry were added to `TrailMap.xcodeproj`. During validation xcross initially compiled far enough to diagnose an Apple-platform-only `URL.setResourceValues` mutability error in `RepositoryRouteSearch.swift`, confirming the new file is genuinely in the target. After that correction, the final command passed:

```text
xcross swift build --project TrailMap.xcodeproj --scheme TrailMap --target-platform simulator
XCrossExit:0
```

xcross wrote an unsigned simulator `TrailMap.app`. It emitted a non-fatal Windows symbolic-link warning in its own SwiftPM scratch cache; the command exit status was zero.

## Still required on macOS/device

Windows validation cannot prove Apple SDK behavior completely. Before integration or release, run on macOS:

1. `python scripts/test-route-search-core.py` using `xcrun swiftc` on macOS;
2. `xcodebuild -project TrailMap.xcodeproj -scheme TrailMap -destination 'platform=iOS Simulator' build`;
3. the normal `scripts/test-native.py fast` lane after integrating this smoke check into that harness if desired;
4. device measurement for a maximum-size artifact, especially the Apple `URLSession.AsyncBytes` streaming path that Windows cannot compile;
5. cache attribute verification on iOS (`Application Support/TrailMap/RouteSearch/v1`, backup exclusion, and file protection).

No UI integration, production catalog update, release asset generation, or publication was performed.
