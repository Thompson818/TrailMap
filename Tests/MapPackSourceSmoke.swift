import Foundation

@main
struct MapPackSourceSmoke {
    @MainActor
    static func main() async throws {
        try checkLegacyPacks()
        try checkSyntheticPacks()
        try checkCatalog()
        try await checkRepositories()
        if CommandLine.arguments.count > 1 {
            try checkInstall(archive: URL(fileURLWithPath: CommandLine.arguments[1]))
        } else {
            print("pack source smoke ok (no archive argument; install check skipped)")
        }
    }

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
        exit(1)
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() { fail(message) }
    }

    private static func manifest(in directory: URL) throws -> RegionPackManifest {
        try JSONDecoder().decode(RegionPackManifest.self,
                                 from: Data(contentsOf: directory.appendingPathComponent("manifest.json")))
    }

    private static func checkLegacyPacks() throws {
        struct Legacy {
            let directory: String
            let regionID: String
            let name: String
            let base: String
            let pdf: String?
            let terrain: String?
            let contours: String?
            let cartography: String?
            let routes: String?
            let tileSchema: String
            let relief: String
            let minZoom: Double
            let maxZoom: Double
        }
        let packs = [
            Legacy(directory: "TahoeDevelopment", regionID: "tahoe-desolation", name: "Tahoe / Desolation",
                   base: "base.pmtiles", pdf: "Tahoe Desolation.pdf", terrain: "terrain.pmtiles",
                   contours: "contours.pmtiles", cartography: "cartography-tahoe.json", routes: "routes.sqlite",
                   tileSchema: "ranked-v1", relief: "balanced", minZoom: 6, maxZoom: 15),
            Legacy(directory: "GlacierNationalPark", regionID: "glacier-national-park", name: "Glacier National Park",
                   base: "glacier-national-park-base.pmtiles", pdf: nil, terrain: "glacier-terrain.pmtiles",
                   contours: "glacier-contours.pmtiles", cartography: "cartography-glacier.json", routes: "routes.sqlite",
                   tileSchema: "hydro-v1", relief: "soft", minZoom: 6, maxZoom: 15),
            Legacy(directory: "YosemiteNationalPark", regionID: "yosemite-national-park", name: "Yosemite National Park",
                   base: "yosemite-national-park-base.pmtiles", pdf: nil, terrain: "yosemite-terrain.pmtiles",
                   contours: "yosemite-contours.pmtiles", cartography: "cartography-yosemite.json", routes: "routes.sqlite",
                   tileSchema: "hydro-v1", relief: "high-detail", minZoom: 6, maxZoom: 15)
        ]
        for pack in packs {
            let directory = repoRoot.appendingPathComponent("TrailMap/\(pack.directory)")
            let manifest = try manifest(in: directory)
            guard let source = manifest.mapSource(in: directory) else {
                fail("\(pack.regionID) manifest did not resolve to a map source")
            }
            require(source.regionID == pack.regionID, "\(pack.regionID) region id")
            require(source.name == pack.name, "\(pack.regionID) name")
            require(source.pmtilesURL?.lastPathComponent == pack.base, "\(pack.regionID) base URL")
            require(source.pdfURL?.lastPathComponent == pack.pdf, "\(pack.regionID) PDF URL")
            require(source.terrainURL?.lastPathComponent == pack.terrain, "\(pack.regionID) terrain URL")
            require(source.contoursURL?.lastPathComponent == pack.contours, "\(pack.regionID) contours URL")
            require(source.cartographyURL?.lastPathComponent == pack.cartography, "\(pack.regionID) cartography URL")
            require(source.routesCatalogURL?.lastPathComponent == pack.routes, "\(pack.regionID) routes URL")
            require(source.resolvedTileSchema == pack.tileSchema, "\(pack.regionID) tile schema")
            require(source.resolvedRelief == pack.relief, "\(pack.regionID) relief")
            require(source.minNativeZoom == pack.minZoom, "\(pack.regionID) min zoom")
            require(source.maxNativeZoom == pack.maxZoom, "\(pack.regionID) max zoom")
            require(source.coverageBounds?.west == manifest.coverage.west &&
                    source.coverageBounds?.south == manifest.coverage.south &&
                    source.coverageBounds?.east == manifest.coverage.east &&
                    source.coverageBounds?.north == manifest.coverage.north,
                    "\(pack.regionID) coverage bounds")
            if let pmtiles = source.pmtilesURL {
                require(FileManager.default.fileExists(atPath: pmtiles.path), "\(pack.regionID) base file exists")
            }
        }
        print("legacy pack sources ok")
    }

    private static func write(_ name: String, _ contents: String, in directory: URL) throws {
        try contents.write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private static func artifact(_ id: String, _ filename: String) -> [String: Any] {
        ["id": id, "filename": filename, "bytes": 4, "sha256": String(repeating: "0", count: 64), "required": true]
    }

    private static func checkSyntheticPacks() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("trailmap-pack-source-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let valid = root.appendingPathComponent("valid", isDirectory: true)
        try fileManager.createDirectory(at: valid, withIntermediateDirectories: true)
        for name in ["overview.pdf", "renamed-base.pmtiles", "dem.pmtiles", "lines.pmtiles", "routes.sqlite"] {
            try write(name, "synthetic", in: valid)
        }
        var baseArtifact = artifact("baseTiles", "renamed-base.pmtiles")
        baseArtifact["minZoom"] = 7
        baseArtifact["maxZoom"] = 14
        var routesArtifact = artifact("includedRoutes", "routes.sqlite")
        routesArtifact["required"] = false
        var terrainArtifact = artifact("terrain", "dem.pmtiles")
        terrainArtifact["tileSize"] = 512
        let manifestObject: [String: Any] = [
            "schemaVersion": 1,
            "regionID": "qa-synthetic-pack",
            "revision": "r1",
            "name": "QA Synthetic",
            "coverage": ["west": -120.0, "south": 38.0, "east": -119.0, "north": 39.0],
            "rendering": ["tileSchema": "hydro-v1", "relief": "extreme", "attribution": "QA attribution"],
            "artifacts": [
                artifact("map", "overview.pdf"),
                terrainArtifact,
                artifact("contours", "lines.pmtiles"),
                routesArtifact,
                baseArtifact
            ]
        ]
        let manifestData = try JSONSerialization.data(withJSONObject: manifestObject, options: [.sortedKeys])
        try manifestData.write(to: valid.appendingPathComponent("manifest.json"))
        let manifest = try JSONDecoder().decode(RegionPackManifest.self, from: manifestData)
        guard let source = manifest.mapSource(in: valid) else {
            fail("synthetic manifest did not resolve to a map source")
        }
        require(source.regionID == "qa-synthetic-pack", "synthetic region id")
        require(source.pmtilesURL?.lastPathComponent == "renamed-base.pmtiles", "synthetic prefers pmtiles over PDF")
        require(source.pdfURL?.lastPathComponent == "overview.pdf", "synthetic keeps declared PDF")
        require(source.terrainURL?.lastPathComponent == "dem.pmtiles", "synthetic terrain role")
        require(source.terrainTileSize == 512, "synthetic terrain tile size")
        require(source.contoursURL?.lastPathComponent == "lines.pmtiles", "synthetic contours role")
        require(source.routesCatalogURL?.lastPathComponent == "routes.sqlite", "synthetic routes role")
        require(source.cartographyURL == nil, "synthetic missing optional cartography")
        require(source.resolvedTileSchema == "hydro-v1", "synthetic tile schema")
        require(source.resolvedRelief == "balanced", "synthetic unknown relief normalizes")
        require(source.resolvedAttribution == "QA attribution", "synthetic attribution")
        require(source.minNativeZoom == 7 && source.maxNativeZoom == 14, "synthetic zoom range")

        let unsupported = root.appendingPathComponent("unsupported", isDirectory: true)
        try fileManager.createDirectory(at: unsupported, withIntermediateDirectories: true)
        try write("base.pmtiles", "synthetic", in: unsupported)
        let unsupportedObject: [String: Any] = [
            "schemaVersion": 1,
            "regionID": "qa-unsupported-schema",
            "revision": "r1",
            "name": "QA Unsupported",
            "coverage": ["west": -120.0, "south": 38.0, "east": -119.0, "north": 39.0],
            "rendering": ["tileSchema": "mystery-v1"],
            "artifacts": [artifact("baseTiles", "base.pmtiles")]
        ]
        let unsupportedData = try JSONSerialization.data(withJSONObject: unsupportedObject, options: [.sortedKeys])
        try unsupportedData.write(to: unsupported.appendingPathComponent("manifest.json"))
        let unsupportedManifest = try JSONDecoder().decode(RegionPackManifest.self, from: unsupportedData)
        require(unsupportedManifest.mapSource(in: unsupported) == nil, "unsupported tile schema rejected")

        let invalidTerrain = root.appendingPathComponent("invalid-terrain", isDirectory: true)
        try fileManager.createDirectory(at: invalidTerrain, withIntermediateDirectories: true)
        try write("base.pmtiles", "synthetic", in: invalidTerrain)
        try write("dem.pmtiles", "synthetic", in: invalidTerrain)
        var invalidTerrainArtifact = artifact("terrain", "dem.pmtiles")
        invalidTerrainArtifact["tileSize"] = 384
        let invalidTerrainObject: [String: Any] = [
            "schemaVersion": 1,
            "regionID": "qa-invalid-terrain-tile-size",
            "revision": "r1",
            "name": "QA Invalid Terrain",
            "coverage": ["west": -120.0, "south": 38.0, "east": -119.0, "north": 39.0],
            "artifacts": [artifact("baseTiles", "base.pmtiles"), invalidTerrainArtifact]
        ]
        let invalidTerrainData = try JSONSerialization.data(withJSONObject: invalidTerrainObject, options: [.sortedKeys])
        try invalidTerrainData.write(to: invalidTerrain.appendingPathComponent("manifest.json"))
        let invalidTerrainManifest = try JSONDecoder().decode(RegionPackManifest.self, from: invalidTerrainData)
        require(invalidTerrainManifest.mapSource(in: invalidTerrain) == nil, "unsupported terrain tile size rejected")

        for (regionID, relief) in [("glacier-national-park", "soft"), ("yosemite-national-park", "high-detail")] {
            let legacy = root.appendingPathComponent("legacy-\(regionID)", isDirectory: true)
            try fileManager.createDirectory(at: legacy, withIntermediateDirectories: true)
            try write("base.pmtiles", "synthetic", in: legacy)
            let legacyObject: [String: Any] = [
                "schemaVersion": 1,
                "regionID": regionID,
                "revision": "legacy-r1",
                "name": "Legacy \(regionID)",
                "coverage": ["west": -120.0, "south": 38.0, "east": -119.0, "north": 39.0],
                "artifacts": [artifact("baseTiles", "base.pmtiles")]
            ]
            let legacyData = try JSONSerialization.data(withJSONObject: legacyObject, options: [.sortedKeys])
            try legacyData.write(to: legacy.appendingPathComponent("manifest.json"))
            let legacyManifest = try JSONDecoder().decode(RegionPackManifest.self, from: legacyData)
            guard let legacySource = legacyManifest.mapSource(in: legacy) else {
                fail("legacy \(regionID) manifest did not resolve")
            }
            require(legacySource.resolvedTileSchema == "hydro-v1", "legacy \(regionID) tile schema")
            require(legacySource.resolvedRelief == relief, "legacy \(regionID) relief")
        }
        print("synthetic pack sources ok")
    }

    private static func catalogJSON(_ packs: [[String: Any]], schemaVersion: Int = 1) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["schemaVersion": schemaVersion, "packs": packs],
                                   options: [.sortedKeys])
    }

    private static func catalogPackJSON(regionID: String = "qa-catalog-pack",
                                        name: String = "QA Catalog Pack",
                                        revision: String = "r1",
                                        bytes: Int64 = 1024,
                                        sha256: String? = nil,
                                        downloadURL: String = "https://example.com/qa-catalog-pack.trailmappack",
                                        replaces: [String]? = nil) -> [String: Any] {
        var pack: [String: Any] = [
            "regionID": regionID, "name": name, "revision": revision,
            "bytes": bytes, "sha256": sha256 ?? String(repeating: "a", count: 64),
            "downloadURL": downloadURL
        ]
        if let replaces { pack["replaces"] = replaces }
        return pack
    }

    private static func expectCatalogRejection(_ packs: [[String: Any]], schemaVersion: Int = 1,
                                               _ message: String) {
        do {
            _ = try OnlineRegionPackCatalog.decode(try catalogJSON(packs, schemaVersion: schemaVersion))
            fail(message)
        } catch is OnlinePackCatalogError {
            // expected rejection
        } catch {
            fail("\(message) (unexpected error: \(error))")
        }
    }

    private static func checkCatalog() throws {
        let data = try catalogJSON([
            catalogPackJSON(replaces: ["r0", "legacy-9"]),
            catalogPackJSON(regionID: "qa-catalog-pack-2", revision: "r2")
        ])
        let catalog = try OnlineRegionPackCatalog.decode(data)
        require(catalog.schemaVersion == 1, "catalog schema version")
        require(catalog.packs.count == 2, "catalog pack count")
        require(catalog.packs[0].id == catalog.packs[0].regionID, "catalog id mirrors regionID")
        require(catalog.packs[0].replaces == ["r0", "legacy-9"], "catalog replaces order preserved")
        require(catalog.packs[1].replaces == nil, "catalog replaces optional")

        expectCatalogRejection([catalogPackJSON(), catalogPackJSON()], "duplicate catalog IDs rejected")
        expectCatalogRejection([catalogPackJSON(sha256: String(repeating: "a", count: 63))],
                               "short catalog digest rejected")
        expectCatalogRejection([catalogPackJSON(sha256: String(repeating: "g", count: 64))],
                               "non-hex catalog digest rejected")
        expectCatalogRejection([catalogPackJSON(bytes: 21)], "undersized catalog entry rejected")
        expectCatalogRejection([catalogPackJSON(bytes: 1_073_741_825)], "oversized catalog entry rejected")
        expectCatalogRejection([catalogPackJSON(downloadURL: "http://example.com/pack.trailmappack")],
                               "non-HTTPS catalog download rejected")
        expectCatalogRejection([catalogPackJSON(regionID: "bad id!")], "invalid catalog region ID rejected")
        expectCatalogRejection([catalogPackJSON(name: "   ")], "blank catalog name rejected")
        expectCatalogRejection([catalogPackJSON(revision: "")], "blank catalog revision rejected")
        expectCatalogRejection([catalogPackJSON(downloadURL: "https:garbage")],
                               "hostless HTTPS catalog download rejected")
        expectCatalogRejection([catalogPackJSON()], schemaVersion: 2, "unsupported catalog schema rejected")
        require(OnlinePackCatalogSource.catalogURL == nil,
                "smoke binary has no bundled catalog URL")
        require(OnlinePackCatalogSource.officialRepositories.isEmpty,
                "smoke binary has no bundled official repositories")

        // installState: absent, exact, explicit replacement, conflict.
        let statePack = OnlineRegionPack(regionID: "qa-state-pack", name: "State", revision: "r2",
                                       replaces: ["r1", "legacy-7"], bytes: 22,
                                       sha256: String(repeating: "b", count: 64),
                                       downloadURL: URL(string: "https://example.com/state.trailmappack")!)
        require(statePack.installState(effectiveRevision: nil) == .download, "installState absent")
        require(statePack.installState(effectiveRevision: "r2") == .installed, "installState exact")
        require(statePack.installState(effectiveRevision: "r1") == .update, "installState explicit replacement")
        require(statePack.installState(effectiveRevision: "legacy-7") == .update, "installState listed legacy")
        require(statePack.installState(effectiveRevision: "r9") == .differentRevision, "installState conflict")
        print("online pack catalog ok")
    }

    private static let fileManager = FileManager.default

    @MainActor
    private final class RepositoryCatalogRecorder {
        var completionOrder: [String] = []
        var failedRepositories: [String] = []
        var successfulRepositories: [String] = []

        func record(_ repository: MapRepository, _ result: MapRepositoryCatalogAggregator.CatalogResult) {
            completionOrder.append(repository.id)
            switch result {
            case .success:
                successfulRepositories.append(repository.id)
            case .failure:
                failedRepositories.append(repository.id)
            }
        }
    }

    @MainActor
    private static func checkRepositories() async throws {
        let regionCatalog = "https://raw.githubusercontent.com/Thompson818/trailmap-region-packs/main/catalog.json"
        let thruHikeCatalog = "https://raw.githubusercontent.com/Thompson818/trailmap-thruhike-packs/main/catalog.json"
        let ultralightCatalog = "https://raw.githubusercontent.com/Thompson818/trailmap-ultralight-packs/main/catalog.json"
        let versionedEntries: [Any] = [
            ["name": "TrailMap Official", "catalogURL": regionCatalog],
            ["name": "TrailMap Thru-Hike", "catalogURL": thruHikeCatalog],
            ["name": "TrailMap Ultralight", "catalogURL": ultralightCatalog],
            ["name": "Duplicate Thru-Hike",
             "catalogURL": "HTTPS://RAW.GITHUBUSERCONTENT.COM:443/Thompson818/trailmap-thruhike-packs/main/catalog.json"],
            ["name": "Plain HTTP", "catalogURL": "http://example.com/catalog.json"],
            ["catalogURL": "https://example.com/missing-name.json"],
            "not a repository dictionary"
        ]
        let definitions = OnlinePackCatalogSource.repositoryDefinitions(
            repositoriesValue: versionedEntries,
            versionValue: OnlinePackCatalogSource.supportedRepositoriesVersion,
            legacyCatalogURLValue: "https://example.com/legacy.json")
        require(definitions.count == 5, "versioned repository parser dropped malformed entries but preserved invalid URL candidates")
        let configured = OnlinePackCatalogSource.makeOfficialRepositories(from: definitions)
        require(configured.map(\.name) == ["TrailMap Official", "TrailMap Thru-Hike", "TrailMap Ultralight"],
                "versioned built-in repository names and order")
        require(configured.map(\.id) == [regionCatalog, thruHikeCatalog, ultralightCatalog],
                "versioned built-in repository URLs, normalization, and first-wins dedupe")
        require(configured.allSatisfy(\.isOfficial), "versioned built-ins are marked official")

        // Regression: real bundles deliver the version through plist bridging,
        // where an integer NSNumber can satisfy `is Bool` on Darwin. Round-trip
        // a binary plist so the parser sees bridged values, not Swift literals.
        let roundTrip = try PropertyListSerialization.data(
            fromPropertyList: ["version": 1, "repositories": Array(versionedEntries.prefix(3))],
            format: .binary, options: 0)
        let bridged = try PropertyListSerialization.propertyList(from: roundTrip, format: nil) as? [String: Any]
        let bridgedDefinitions = OnlinePackCatalogSource.repositoryDefinitions(
            repositoriesValue: bridged?["repositories"],
            versionValue: bridged?["version"],
            legacyCatalogURLValue: "https://example.com/legacy.json")
        require(OnlinePackCatalogSource.makeOfficialRepositories(from: bridgedDefinitions).map(\.id) ==
                [regionCatalog, thruHikeCatalog, ultralightCatalog],
                "binary-plist bridged integer version keeps all three configured repositories")
        for rejected in [NSNumber(value: true), NSNumber(value: 1.5)] {
            let fallback = OnlinePackCatalogSource.repositoryDefinitions(
                repositoriesValue: Array(versionedEntries.prefix(3)),
                versionValue: rejected,
                legacyCatalogURLValue: "https://example.com/legacy.json")
            require(fallback.count == 1 && fallback[0].catalogURL == "https://example.com/legacy.json",
                    "boolean or non-integer version \(rejected) falls back to the legacy catalog")
        }

        let legacyDefinitions = OnlinePackCatalogSource.repositoryDefinitions(
            repositoriesValue: versionedEntries, versionValue: 2,
            legacyCatalogURLValue: "HTTPS://EXAMPLE.COM:443/Legacy.json")
        let legacyRepositories = OnlinePackCatalogSource.makeOfficialRepositories(from: legacyDefinitions)
        require(legacyRepositories.count == 1 &&
                legacyRepositories[0].name == OnlinePackCatalogSource.defaultOfficialRepositoryName &&
                legacyRepositories[0].id == "https://example.com/Legacy.json",
                "unsupported repository array version falls back to normalized legacy single key")
        let malformedArrayDefinitions = OnlinePackCatalogSource.repositoryDefinitions(
            repositoriesValue: "not an array", versionValue: OnlinePackCatalogSource.supportedRepositoriesVersion,
            legacyCatalogURLValue: "https://example.com/malformed-array-legacy.json")
        require(malformedArrayDefinitions.count == 1 &&
                malformedArrayDefinitions[0].catalogURL == "https://example.com/malformed-array-legacy.json",
                "malformed repository array falls back to legacy single key")
        require(OnlinePackCatalogSource.repositoryDefinitions(
            repositoriesValue: [Any](), versionValue: OnlinePackCatalogSource.supportedRepositoriesVersion,
            legacyCatalogURLValue: "https://example.com/ignored-legacy.json").isEmpty,
                "empty versioned repository array is authoritative")

        let suite = "TrailMap.MapPackSourceSmoke.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let officialURL = URL(string: "https://example.com/official.json")!
        let preferences = MapRepositoryPreferences(defaults: defaults, officialURL: officialURL)
        try preferences.add(name: "  Test Repository \n", url: "  HTTPS://EXAMPLE.COM:443/Catalog.json?channel=stable \n")
        let custom = preferences.custom[0]
        require(custom.name == "Test Repository", "repository name trimmed")
        require(custom.id == "https://example.com/Catalog.json?channel=stable",
                "repository normalization trims input and canonicalizes only scheme, host and default port")
        for invalid in ["http://example.com/catalog.json", "https://example.com/catalog.json#fragment",
                        "https://user:password@example.com/catalog.json", "https://user@example.com/catalog.json",
                        "https:///catalog.json", "https:catalog.json"] {
            require(MapRepository.normalizedCatalogURL(invalid) == nil, "invalid catalog URL accepted: \(invalid)")
        }
        for duplicate in ["https://example.com:443/Catalog.json?channel=stable", "HTTPS://EXAMPLE.COM:443/official.json"] {
            do {
                try preferences.add(name: "Duplicate", url: duplicate)
                fail("duplicate repository URL accepted")
            } catch MapRepositoryError.duplicate {}
        }
        let reopened = MapRepositoryPreferences(defaults: defaults, officialURL: officialURL)
        let official = reopened.official!
        require(reopened.repositories == [official, custom], "official first and custom persistence")
        require(MapRepositoryPreferences(defaults: defaults, officialURL: nil).repositories == [custom],
                "official configuration never persisted as custom")
        reopened.remove(official)
        require(reopened.official == official, "official repository cannot be removed")
        reopened.remove(custom)
        require(MapRepositoryPreferences(defaults: defaults, officialURL: officialURL).repositories == [official],
                "custom removal persisted")

        let multiSuite = "TrailMap.MapPackSourceSmoke.Multi.\(UUID().uuidString)"
        let multiDefaults = UserDefaults(suiteName: multiSuite)!
        defer { multiDefaults.removePersistentDomain(forName: multiSuite) }
        let regionOfficial = try MapRepository(name: "TrailMap Official",
                                               url: "HTTPS://EXAMPLE.COM:443/official.json",
                                               isOfficial: true)
        let thruHikeOfficial = try MapRepository(name: "TrailMap Thru-Hike",
                                                 url: "https://example.com/thruhike.json",
                                                 isOfficial: true)
        let duplicateThruHike = try MapRepository(name: "Duplicate Thru-Hike",
                                                  url: "HTTPS://EXAMPLE.COM:443/thruhike.json",
                                                  isOfficial: true)
        let ultralightOfficial = try MapRepository(name: "TrailMap Ultralight",
                                                   url: "https://example.com/ultralight.json",
                                                   isOfficial: true)
        let multiPreferences = MapRepositoryPreferences(
            defaults: multiDefaults,
            officialRepositories: [regionOfficial, thruHikeOfficial, duplicateThruHike, ultralightOfficial])
        require(multiPreferences.officials == [regionOfficial, thruHikeOfficial, ultralightOfficial],
                "multiple built-ins preserve configured order and drop normalized duplicates")
        require(multiPreferences.official == regionOfficial,
                "first built-in remains the backwards-compatible default official repository")
        try multiPreferences.add(name: "Multi Custom", url: "https://example.com/multi-custom.json")
        let multiCustom = multiPreferences.custom[0]
        require(multiPreferences.repositories == [regionOfficial, thruHikeOfficial, ultralightOfficial, multiCustom],
                "repository aggregation orders all built-ins before custom repositories")
        guard let persistedCustomData = multiDefaults.data(forKey: "TrailMapCustomMapRepositories") else {
            fail("missing custom repository defaults payload")
        }
        let persistedCustom = try JSONDecoder().decode([MapRepository].self, from: persistedCustomData)
        require(persistedCustom == [multiCustom] && persistedCustom.allSatisfy { !$0.isOfficial },
                "only custom repositories are persisted; built-ins are not written as custom rows")
        for duplicate in ["HTTPS://EXAMPLE.COM:443/official.json",
                          "https://example.com:443/thruhike.json",
                          "https://example.com/ultralight.json"] {
            do {
                try multiPreferences.add(name: "Duplicate built-in", url: duplicate)
                fail("duplicate built-in repository URL accepted: \(duplicate)")
            } catch MapRepositoryError.duplicate {}
        }
        for builtIn in multiPreferences.officials {
            multiPreferences.remove(builtIn)
        }
        require(multiPreferences.officials == [regionOfficial, thruHikeOfficial, ultralightOfficial],
                "no built-in repository can be removed")
        let multiReopened = MapRepositoryPreferences(
            defaults: multiDefaults,
            officialRepositories: [regionOfficial, thruHikeOfficial, duplicateThruHike, ultralightOfficial])
        require(multiReopened.repositories == multiPreferences.repositories,
                "multiple built-in ordering and custom persistence survive reopening")

        let persistedOfficial = try MapRepository(name: "Persisted Official",
                                                  url: "https://example.com/persisted-official.json",
                                                  isOfficial: true)
        let disguisedBuiltIn = try MapRepository(name: "Disguised built-in", url: thruHikeOfficial.id)
        let laterCustom = try MapRepository(name: "Later Custom", url: "https://example.com/later-custom.json")
        multiDefaults.set(try JSONEncoder().encode([persistedOfficial, disguisedBuiltIn, laterCustom]),
                          forKey: "TrailMapCustomMapRepositories")
        let filtered = MapRepositoryPreferences(
            defaults: multiDefaults,
            officialRepositories: [regionOfficial, thruHikeOfficial, ultralightOfficial])
        require(filtered.custom == [laterCustom],
                "persistence filters official-marked rows and custom rows duplicating a built-in URL")

        let pack = OnlineRegionPack(regionID: "qa-pack", name: "State", revision: "r2",
                                    replaces: ["r1"], bytes: 22, sha256: String(repeating: "b", count: 64),
                                    downloadURL: URL(string: "https://example.com/state.trailmappack")!)

        // Aggregated loading publishes independent per-repository results. The
        // deliberately slow success must not prevent either the fast success or
        // the missing-future-catalog failure from being published first.
        let slowRepository = try MapRepository(name: "Slow", url: "https://slow.example.com/catalog.json")
        let missingRepository = try MapRepository(name: "Missing future", url: "https://missing.example.com/catalog.json")
        let fastRepository = try MapRepository(name: "Fast", url: "https://fast.example.com/catalog.json")
        let loadedCatalog = OnlineRegionPackCatalog(schemaVersion: 1, packs: [pack])
        let recorder = RepositoryCatalogRecorder()
        await MapRepositoryCatalogAggregator.load(
            repositories: [slowRepository, missingRepository, fastRepository],
            fetch: { url in
                if url.host == "missing.example.com" { throw OnlinePackCatalogError.unavailable }
                if url.host == "slow.example.com" { try await Task.sleep(nanoseconds: 100_000_000) }
                return loadedCatalog
            },
            update: { repository, result in
                recorder.record(repository, result)
            }
        )
        require(recorder.completionOrder.count == 3, "aggregated catalog load did not publish every repository result")
        require(recorder.completionOrder.first != slowRepository.id,
                "slow first repository serialized independent catalog results")
        require(recorder.failedRepositories == [missingRepository.id],
                "missing future catalog failed as its own unavailable repository")
        require(Set(recorder.successfulRepositories) == Set([slowRepository.id, fastRepository.id]),
                "one repository failure prevented successful catalogs from loading")

        let other = try MapRepository(name: "Other", url: "https://example.com/other.json")
        require(pack.installState(effectiveRevision: nil, catalogSourceID: nil, repository: custom) == .download,
                "custom can install new regions")
        require(pack.installState(effectiveRevision: "r1", catalogSourceID: nil, repository: custom) == .differentRevision,
                "custom cannot replace legacy or bundled packs")
        require(pack.installState(effectiveRevision: "r1", catalogSourceID: nil, repository: official) == .update,
                "official can explicitly replace legacy or bundled packs")
        require(pack.installState(effectiveRevision: "r1", catalogSourceID: custom.id, repository: custom) == .update,
                "custom can explicitly replace its own pinned revision")
        require(pack.installState(effectiveRevision: "r0", catalogSourceID: custom.id, repository: custom) == .differentRevision,
                "same source still needs explicit replacement")
        for source in [official, other] {
            require(pack.installState(effectiveRevision: "r1", catalogSourceID: custom.id, repository: source) == .differentRevision,
                    "different repository cannot replace a pinned pack")
            require(pack.installState(effectiveRevision: "r2", catalogSourceID: custom.id, repository: source) == .installed,
                    "same revision is already installed across sources")
        }
        print("map repositories and source policy ok")
    }

    @MainActor
    private static func checkInstall(archive: URL) throws {
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("trailmap-pack-install-\(UUID().uuidString)", isDirectory: true)
        defer {
            RegionMapRegistry.unregister(regionID: "qa-new-pack-22")
            try? fileManager.removeItem(at: root)
        }
        let store = OfflinePackStore(root: root)
        let archiveSize = (try fileManager.attributesOfItem(atPath: archive.path)[.size] as? NSNumber)?.int64Value ?? 0
        let archiveDigest = try OfflinePackStore.sha256(of: archive)
        let downloadURL = URL(string: "https://example.com/qa-new-pack-22.trailmappack")!
        let expected = OnlineRegionPack(regionID: "qa-new-pack-22", name: "Tahoe QA — unknown pack",
                                        revision: "test-1", replaces: nil, bytes: archiveSize,
                                        sha256: archiveDigest, downloadURL: downloadURL)

        // A catalog entry that does not match the archive manifest must fail
        // before any destination mutation.
        for (label, candidate) in [
            ("revision", OnlineRegionPack(regionID: "qa-new-pack-22", name: "Wrong", revision: "other",
                                          replaces: nil, bytes: archiveSize, sha256: archiveDigest,
                                          downloadURL: downloadURL)),
            ("region", OnlineRegionPack(regionID: "qa-other-pack", name: "Wrong", revision: "test-1",
                                        replaces: nil, bytes: archiveSize, sha256: archiveDigest,
                                        downloadURL: downloadURL))
        ] {
            do {
                try store.install(from: archive, expectedPack: candidate)
                fail("expectedPack \(label) mismatch was accepted")
            } catch PackError.invalidManifest {
                // expected rejection
            } catch {
                fail("expectedPack \(label) mismatch threw unexpected error: \(error)")
            }
            require(store.packs.isEmpty, "rejected expectedPack install left a pack record")
            require(!fileManager.fileExists(atPath: root.appendingPathComponent("qa-new-pack-22", isDirectory: true).path),
                    "rejected expectedPack install left a destination directory")
            require(!fileManager.fileExists(atPath: root.appendingPathComponent(".staging", isDirectory: true).path),
                    "rejected expectedPack install left staging behind")
        }

        try store.install(from: archive, expectedPack: expected)
        require(store.packs.count == 1, "expected exactly one installed pack, got \(store.packs.count)")
        let pack = store.packs[0]
        require(pack.id == "qa-new-pack-22", "unexpected installed pack id \(pack.id)")

        RegionMapRegistry.unregister(regionID: pack.id)
        let reopened = OfflinePackStore(root: root)
        require(reopened.packs.count == 1, "reopened store lost the installed pack")
        require(reopened.packs[0].catalogSourceID == nil, "legacy index decodes without a source ID")
        guard let source = RegionMapRegistry.source(for: pack.id) else {
            fail("reopened store did not register \(pack.id)")
        }
        require(source.regionID == pack.id, "installed source region id")
        let directory = root.appendingPathComponent(pack.id, isDirectory: true)
        require(directory.path.hasPrefix(root.path), "installed directory stays inside the isolated root")
        require(source.pmtilesURL?.lastPathComponent == "custom-base.pmtiles", "installed base filename")
        require(source.pmtilesURL?.path.hasPrefix(directory.path) == true, "installed base lives in pack directory")
        require(source.terrainURL?.lastPathComponent == "custom-dem.pmtiles", "installed DEM filename")
        require(source.terrainURL?.path.hasPrefix(directory.path) == true, "installed DEM lives in pack directory")
        require(source.cartographyURL?.lastPathComponent == "custom-style.json", "installed cartography filename")
        require(source.cartographyURL?.path.hasPrefix(directory.path) == true, "installed cartography lives in pack directory")
        require(source.contoursURL == nil, "fixture has no contour artifact")
        require(source.routesCatalogURL == nil, "fixture has no included-route artifact")
        require(source.resolvedTileSchema == "ranked-v1", "installed tile schema")
        require(source.resolvedRelief == "soft", "installed relief")
        #if os(macOS)
        try checkInstallSourcePin(store: reopened, root: root, installed: pack, original: archive, expected: expected)
        #endif
        print("installed pack source ok")
    }

    #if os(macOS)
    @MainActor
    private static func checkInstallSourcePin(store: OfflinePackStore, root: URL, installed: InstalledRegionPack,
                                              original: URL, expected: OnlineRegionPack) throws {
        let revision = "test-2"
        let fixture = root.appendingPathComponent(".source-pin-fixture", isDirectory: true)
        try fileManager.createDirectory(at: fixture, withIntermediateDirectories: true)
        try write("base.pmtiles", "fixture", in: fixture)
        let digest = try OfflinePackStore.sha256(of: fixture.appendingPathComponent("base.pmtiles"))
        let manifest: [String: Any] = [
            "schemaVersion": 1, "regionID": installed.id, "name": installed.name, "revision": revision,
            "coverage": ["west": -120.0, "south": 38.0, "east": -119.0, "north": 39.0],
            "artifacts": [["id": "baseTiles", "filename": "base.pmtiles", "bytes": 7, "sha256": digest, "required": true]]
        ]
        try JSONSerialization.data(withJSONObject: manifest).write(to: fixture.appendingPathComponent("manifest.json"))
        let archive = fixture.appendingPathComponent("update.trailmappack")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = fixture
        zip.arguments = ["-q", "-0", "-X", archive.path, "manifest.json", "base.pmtiles"]
        try zip.run()
        zip.waitUntilExit()
        require(zip.terminationStatus == 0, "could not create source pin smoke archive")
        let size = (try fileManager.attributesOfItem(atPath: archive.path)[.size] as? NSNumber)?.int64Value ?? 0
        let update = OnlineRegionPack(regionID: installed.id, name: installed.name, revision: revision,
                                      replaces: [installed.revision], bytes: size,
                                      sha256: try OfflinePackStore.sha256(of: archive), downloadURL: expected.downloadURL)
        let custom = try MapRepository(name: "Own source", url: "HTTPS://EXAMPLE.COM:443/pack.json")
        let same = try MapRepository(name: "Renamed", url: "https://example.com/pack.json")
        let other = try MapRepository(name: "Other", url: "https://example.com/other.json")
        let official = try MapRepository(name: "Official", url: "https://example.com/official.json", isOfficial: true)

        do {
            try store.install(from: archive, expectedPack: update, repository: custom)
            fail("custom repository overwrote unpinned install")
        } catch PackError.conflict {}
        try store.install(from: archive, expectedPack: update, repository: official)
        require(store.packs.first?.catalogSourceID == official.id, "official replacement of legacy install pins source")
        store.remove(store.packs[0])
        try store.install(from: original, expectedPack: expected, repository: custom)
        let reopened = OfflinePackStore(root: root)
        require(reopened.packs.first?.catalogSourceID == custom.id, "network install persisted normalized source ID")
        for repository in [other, official] {
            do {
                try reopened.install(from: archive, expectedPack: update, repository: repository)
                fail("different repository overwrote pinned pack")
            } catch PackError.conflict {}
            require(reopened.packs.first?.revision == installed.revision, "conflict changed installed revision")
        }
        do {
            try reopened.install(from: original, expectedPack: expected, repository: other)
            fail("different repository installed an already installed revision")
        } catch PackError.duplicate {}
        try reopened.install(from: archive, expectedPack: update, repository: same)
        require(reopened.packs.first?.revision == revision && reopened.packs.first?.catalogSourceID == custom.id,
                "same normalized repository updated pinned pack")
        try reopened.install(from: original)
        require(reopened.packs.first?.revision == installed.revision && reopened.packs.first?.catalogSourceID == custom.id,
                "Files import remains user-controlled and preserves the existing pin")
    }
    #endif
}
