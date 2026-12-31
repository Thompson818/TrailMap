import Foundation

@main
struct RepositoryRouteSearchSmoke {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ message: String) { description = message }
    }

    static func require(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String) throws {
        if !condition() { throw Failure(message()) }
    }

    static func expectFailure<T>(_ label: String, _ body: () throws -> T) {
        do {
            _ = try body()
            fatalError("\(label) unexpectedly passed")
        } catch {
            // Expected. The positive and exact-error tests below pin the cases
            // where a specific failure kind matters.
        }
    }

    static func fixtureObject(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure("fixture top level was not an object")
        }
        return object
    }

    static func mutatedFixture(_ data: Data, _ mutate: (inout [String: Any]) throws -> Void) throws -> Data {
        var object = try fixtureObject(data)
        try mutate(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }

    static func packs(in object: inout [String: Any]) throws -> [[String: Any]] {
        guard let packs = object["packs"] as? [[String: Any]] else { throw Failure("fixture packs missing") }
        return packs
    }

    static func main() async throws {
        let arguments = CommandLine.arguments
        guard arguments.count >= 3 else {
            throw Failure("usage: RepositoryRouteSearchSmoke <generated-fixture-dir> <source-fixture-json>")
        }
        let generatedRoot = URL(fileURLWithPath: arguments[1], isDirectory: true)
        let sourceFixtureURL = URL(fileURLWithPath: arguments[2])
        let fixtureData = try Data(contentsOf: generatedRoot.appendingPathComponent("artifact.json"))
        let sourceFixtureData = try Data(contentsOf: sourceFixtureURL)
        try require(fixtureData == sourceFixtureData,
                    "generated artifact bytes diverged from build/route-search-fixtures/routes-index-v2.fixture.json")
        let compressed = try Data(contentsOf: generatedRoot.appendingPathComponent("valid.json.gz"))
        let catalogData = try Data(contentsOf: generatedRoot.appendingPathComponent("catalog.json"))
        let updatedCompressed = try Data(contentsOf: generatedRoot.appendingPathComponent("updated.json.gz"))
        let updatedCatalogData = try Data(contentsOf: generatedRoot.appendingPathComponent("updated-catalog.json"))
        let workRoot = generatedRoot.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: workRoot, withIntermediateDirectories: true)

        // Portable SHA-256 and gzip primitives: known digest, exact fixture
        // round-trip, deterministic digest input, and no dependency on CryptoKit/zlib.
        try require(RepositoryRouteSearchSHA256.hexDigest(Data("abc".utf8)) ==
                    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
                    "portable SHA-256 failed the abc known-answer test")
        let decompressed = try RepositoryRouteSearchGzip.decompress(
            compressed,
            maximumOutputBytes: RepositoryRouteSearchLimits.decompressedMaximumBytes
        )
        try require(decompressed == fixtureData, "gzip fixture did not round-trip exactly")
        for name in ["empty", "tiny", "binary"] {
            let member = try Data(contentsOf: generatedRoot.appendingPathComponent("\(name).gz"))
            let expected = try Data(contentsOf: generatedRoot.appendingPathComponent("\(name).bin"))
            let plain = try RepositoryRouteSearchGzip.decompress(member, maximumOutputBytes: 8_388_608)
            try require(plain == expected, "gzip round-trip failed for \(name)")
        }

        // Catalog decoding stays pack-safe while exposing the root descriptor.
        let catalog = try RepositoryRouteSearchCatalog.decode(catalogData)
        try require(catalog.schemaVersion == 1 && catalog.packs.count == 3,
                    "portable catalog projection did not decode the three fixture packs")
        guard case .usable(let descriptor) = catalog.routesIndex else {
            throw Failure("valid root routesIndex descriptor was not consumable")
        }
        try require(descriptor.bytes == compressed.count,
                    "descriptor byte count did not match generated gzip bytes")
        try require(descriptor.sha256 == RepositoryRouteSearchSHA256.hexDigest(compressed),
                    "descriptor digest did not match generated gzip bytes")

        let validated = try RepositoryRouteSearchPipeline.validateCompressedArtifact(compressed,
                                                                                     descriptor: descriptor,
                                                                                     catalog: catalog)
        try require(validated.artifact.packs.count == 3 && validated.routeCount == 3,
                    "fixture artifact did not validate with three packs/three routes")
        try require(validated.decompressedBytes == fixtureData.count,
                    "validated decompressed byte accounting is wrong")
        try require(validated.artifact.packs.first(where: { $0.packKind == .ultralight })?.routes.isEmpty == true,
                    "authoritative empty ultralight section was not preserved")
        _ = try RepositoryRouteSearchPipeline.validateArtifactJSON(fixtureData, catalog: catalog)

        // Unknown future positive schemas are non-consumable but do not poison packs.
        let futureCatalogData = Data(String(decoding: catalogData, as: UTF8.self)
            .replacingOccurrences(of: "\"schemaVersion\": 2", with: "\"schemaVersion\": 3").utf8)
        let futureCatalog = try RepositoryRouteSearchCatalog.decode(futureCatalogData)
        guard case .unsupported(let futureVersion) = futureCatalog.routesIndex else {
            throw Failure("future descriptor schema was not reported as unsupported")
        }
        try require(futureVersion == 3 && futureCatalog.packs.count == 3,
                    "unsupported future schema poisoned otherwise valid pack rows")
        expectFailure("future schema artifact consumption") {
            try RepositoryRouteSearchPipeline.validateCompressedArtifact(compressed,
                                                                         descriptor: RepositoryRouteIndexDescriptor(
                                                                            url: descriptor.url,
                                                                            schemaVersion: 3,
                                                                            encoding: "gzip",
                                                                            bytes: descriptor.bytes,
                                                                            sha256: descriptor.sha256),
                                                                         catalog: futureCatalog)
        }

        // A wrong-type root descriptor is an index status error only.
        var catalogObject = try fixtureObject(catalogData)
        catalogObject["routesIndex"] = "not an object"
        let malformedDescriptorCatalogData = try JSONSerialization.data(withJSONObject: catalogObject)
        let malformedDescriptorCatalog = try RepositoryRouteSearchCatalog.decode(malformedDescriptorCatalogData)
        guard case .invalid = malformedDescriptorCatalog.routesIndex else {
            throw Failure("wrong-type root descriptor was not invalid")
        }
        try require(malformedDescriptorCatalog.packs.count == 3,
                    "wrong-type root descriptor poisoned catalog packs")

        // Descriptor URL/digest/size/encoding rules.
        func descriptorStatus(url: String,
                              schemaVersion: Int = 2,
                              encoding: String = "gzip",
                              bytes: Int = 32,
                              sha256: String = String(repeating: "0", count: 64)) -> RepositoryRouteIndexDescriptorStatus {
            RepositoryRouteIndexDescriptorValidator.status(for: RepositoryRouteIndexDescriptor(
                url: URL(string: url)!, schemaVersion: schemaVersion, encoding: encoding, bytes: bytes, sha256: sha256))
        }
        for badURL in [
            "http://example.invalid/index.json.gz",
            "https://user@example.invalid/index.json.gz",
            "https://user:pass@example.invalid/index.json.gz",
            "https://example.invalid/index.json.gz#fragment",
            "https://example.invalid/" + String(repeating: "a", count: 2_100)
        ] {
            guard case .invalid = descriptorStatus(url: badURL) else {
                throw Failure("bad descriptor URL accepted: \(badURL.prefix(60))")
            }
        }
        if case .usable(let normalized) = descriptorStatus(url: "https://EXAMPLE.invalid:443/index.json.gz") {
            try require(normalized.url.absoluteString == "https://example.invalid/index.json.gz",
                        "descriptor URL did not normalize host/default port")
        } else {
            throw Failure("valid descriptor URL was rejected")
        }
        guard case .invalid = descriptorStatus(url: "https://example.invalid/i.gz", bytes: 31) else {
            throw Failure("undersized descriptor byte count accepted")
        }
        guard case .invalid = descriptorStatus(url: "https://example.invalid/i.gz",
                                               sha256: String(repeating: "A", count: 64)) else {
            throw Failure("uppercase descriptor digest accepted")
        }
        guard case .invalid = descriptorStatus(url: "https://example.invalid/i.gz", encoding: "GZIP") else {
            throw Failure("schema-v2 nonexact gzip token accepted")
        }
        guard case .unsupported(let tokenSchema) = descriptorStatus(url: "https://example.invalid/i.gz",
                                                                    schemaVersion: 99,
                                                                    encoding: "zstd") else {
            throw Failure("future schema with unknown encoding was not isolated as unsupported")
        }
        try require(tokenSchema == 99, "future schema number was not preserved")

        // Exact compressed-byte integrity failures.
        let sizeMismatchDescriptor = RepositoryRouteIndexDescriptor(url: descriptor.url,
                                                                    schemaVersion: 2,
                                                                    encoding: "gzip",
                                                                    bytes: descriptor.bytes + 1,
                                                                    sha256: descriptor.sha256)
        do {
            _ = try RepositoryRouteSearchPipeline.validateCompressedArtifact(compressed,
                                                                             descriptor: sizeMismatchDescriptor,
                                                                             catalog: catalog)
            throw Failure("compressed size mismatch was accepted")
        } catch RepositoryRouteSearchError.compressedSizeMismatch {}
        let digestMismatchDescriptor = RepositoryRouteIndexDescriptor(url: descriptor.url,
                                                                      schemaVersion: 2,
                                                                      encoding: "gzip",
                                                                      bytes: descriptor.bytes,
                                                                      sha256: String(repeating: "0", count: 64))
        do {
            _ = try RepositoryRouteSearchPipeline.validateCompressedArtifact(compressed,
                                                                             descriptor: digestMismatchDescriptor,
                                                                             catalog: catalog)
            throw Failure("compressed digest mismatch was accepted")
        } catch RepositoryRouteSearchError.digestMismatch {}

        for name in ["trailing.gz", "concatenated.gz", "invalid.gz"] {
            let badBytes = try Data(contentsOf: generatedRoot.appendingPathComponent(name))
            expectFailure(name) {
                try RepositoryRouteSearchGzip.decompress(badBytes,
                                                         maximumOutputBytes: RepositoryRouteSearchLimits.decompressedMaximumBytes)
            }
        }
        let bomb = try Data(contentsOf: generatedRoot.appendingPathComponent("bomb.gz"))
        do {
            _ = try RepositoryRouteSearchGzip.decompress(bomb,
                                                         maximumOutputBytes: RepositoryRouteSearchLimits.decompressedMaximumBytes)
            throw Failure("gzip bomb exceeded the decompression cap")
        } catch RepositoryRouteSearchError.decompressedTooLarge {}

        // Strict uncompressed schema validation. JSON mutations exercise wrong
        // types, ranges, strings, duplicates, forbidden fields, conditional pairs,
        // ultralight semantics, timestamps, and exact catalog cross-checks.
        func expectInvalidMutation(_ label: String, _ mutate: (inout [String: Any]) throws -> Void) throws {
            let mutated = try mutatedFixture(fixtureData, mutate)
            expectFailure(label) {
                try RepositoryRouteSearchPipeline.validateArtifactJSON(mutated, catalog: catalog)
            }
        }

        try expectInvalidMutation("wrong artifact schema") { object in
            object["schemaVersion"] = 3
        }
        try expectInvalidMutation("wrong field type") { object in
            var packs = try self.packs(in: &object)
            var routes = packs[0]["routes"] as? [[String: Any]] ?? []
            routes[0]["distanceMeters"] = "fast"
            packs[0]["routes"] = routes
            object["packs"] = packs
        }
        try expectInvalidMutation("duplicate pack section") { object in
            var packs = try self.packs(in: &object)
            packs.append(packs[0])
            object["packs"] = packs
        }
        try expectInvalidMutation("duplicate route id") { object in
            var packs = try self.packs(in: &object)
            var routes = packs[0]["routes"] as? [[String: Any]] ?? []
            routes[1]["id"] = routes[0]["id"]
            packs[0]["routes"] = routes
            object["packs"] = packs
        }
        try expectInvalidMutation("bad route id") { object in
            var packs = try self.packs(in: &object)
            var routes = packs[0]["routes"] as? [[String: Any]] ?? []
            routes[0]["id"] = "Uppercase-Invalid"
            packs[0]["routes"] = routes
            object["packs"] = packs
        }
        try expectInvalidMutation("inverted bounds") { object in
            var packs = try self.packs(in: &object)
            var routes = packs[0]["routes"] as? [[String: Any]] ?? []
            var bounds = routes[0]["bounds"] as? [String: Any] ?? [:]
            bounds["west"] = -120.0
            routes[0]["bounds"] = bounds
            packs[0]["routes"] = routes
            object["packs"] = packs
        }
        try expectInvalidMutation("out-of-range metric") { object in
            var packs = try self.packs(in: &object)
            var routes = packs[0]["routes"] as? [[String: Any]] ?? []
            routes[0]["gainMeters"] = 1_000_001.0
            packs[0]["routes"] = routes
            object["packs"] = packs
        }
        try expectInvalidMutation("bad timestamp") { object in
            var packs = try self.packs(in: &object)
            var routes = packs[0]["routes"] as? [[String: Any]] ?? []
            routes[0]["updatedAt"] = "2026-12-31T00:00:00+00:00"
            packs[0]["routes"] = routes
            object["packs"] = packs
        }
        try expectInvalidMutation("missing difficulty source") { object in
            var packs = try self.packs(in: &object)
            var routes = packs[0]["routes"] as? [[String: Any]] ?? []
            routes[0].removeValue(forKey: "difficultySource")
            packs[0]["routes"] = routes
            object["packs"] = packs
        }
        try expectInvalidMutation("inconsistent route-catalog pair") { object in
            var packs = try self.packs(in: &object)
            packs[0].removeValue(forKey: "routeCatalogSha256")
            object["packs"] = packs
        }
        try expectInvalidMutation("forbidden geometry key") { object in
            var packs = try self.packs(in: &object)
            var routes = packs[0]["routes"] as? [[String: Any]] ?? []
            routes[0]["geometry"] = []
            packs[0]["routes"] = routes
            object["packs"] = packs
        }
        try expectInvalidMutation("nested forbidden URL key") { object in
            var packs = try self.packs(in: &object)
            packs[0]["x-extension"] = ["nestedURL": "not even a URL value"]
            object["packs"] = packs
        }
        try expectInvalidMutation("URL-bearing string") { object in
            var packs = try self.packs(in: &object)
            var routes = packs[0]["routes"] as? [[String: Any]] ?? []
            routes[0]["x-note"] = "see https://example.invalid"
            packs[0]["routes"] = routes
            object["packs"] = packs
        }
        try expectInvalidMutation("producer URL string") { object in
            var producer = object["producer"] as? [String: Any] ?? [:]
            producer["name"] = "https://example.invalid/producer"
            object["producer"] = producer
        }
        try expectInvalidMutation("HTML-bearing string") { object in
            var packs = try self.packs(in: &object)
            packs[0]["x-note"] = "<b>markup</b>"
            object["packs"] = packs
        }
        try expectInvalidMutation("nonempty ultralight section") { object in
            var packs = try self.packs(in: &object)
            let firstRoutes = packs[0]["routes"] as? [[String: Any]] ?? []
            packs[2]["routes"] = [firstRoutes[0]]
            object["packs"] = packs
        }
        try expectInvalidMutation("catalog name mismatch") { object in
            var packs = try self.packs(in: &object)
            packs[0]["packName"] = "Not Fixture Alpine"
            object["packs"] = packs
        }
        try expectInvalidMutation("too many routes in one pack") { object in
            var packs = try self.packs(in: &object)
            let firstRoutes = packs[0]["routes"] as? [[String: Any]] ?? []
            packs[0]["routes"] = Array(repeating: firstRoutes[0], count: 2_001)
            object["packs"] = packs
        }

        // Unknown non-forbidden x- extension keys remain forward-compatible.
        let extensionData = try mutatedFixture(fixtureData) { object in
            var packs = try self.packs(in: &object)
            packs[0]["x-publisher-note"] = "plain extension metadata"
            object["packs"] = packs
        }
        _ = try RepositoryRouteSearchPipeline.validateArtifactJSON(extensionData, catalog: catalog)
        expectFailure("UTF-8 BOM artifact") {
            try RepositoryRouteSearchPipeline.validateArtifactJSON(Data([0xef, 0xbb, 0xbf]) + fixtureData,
                                                                   catalog: catalog)
        }
        expectFailure("non-object JSON artifact") {
            try RepositoryRouteSearchPipeline.validateArtifactJSON(Data("[]".utf8), catalog: catalog)
        }

        // Store refresh uses injected transport. First refresh fetches once; a
        // second offline/failing transport succeeds from exact content-addressed
        // cache bytes without network.
        final class FakeTransport: RepositoryRouteSearchArtifactTransport, @unchecked Sendable {
            var artifact: Data?
            var failure: Error?
            private(set) var requests = 0
            init(artifact: Data? = nil, failure: Error? = nil) {
                self.artifact = artifact
                self.failure = failure
            }
            func fetchArtifact(url: URL, maximumBytes: Int) async throws -> Data {
                requests += 1
                if let failure { throw failure }
                guard let artifact else { throw RepositoryRouteSearchError.invalidHTTPStatus(503) }
                return artifact
            }
        }

        let cache = RepositoryRouteSearchCache(rootDirectory: workRoot.appendingPathComponent("cache", isDirectory: true))
        let onlineTransport = FakeTransport(artifact: compressed)
        let onlineStore = RepositoryRouteSearchStore(cache: cache, transport: onlineTransport)
        await onlineStore.refresh(repositoryID: "https://example.invalid/catalog.json",
                                  repositoryOrder: 0,
                                  catalogData: catalogData)
        guard case .ready(_, _, let onlineRouteCount, let onlineUsedCache) = onlineStore.statuses["https://example.invalid/catalog.json"] else {
            throw Failure("online refresh did not become ready")
        }
        try require(onlineRouteCount == 3 && !onlineUsedCache && onlineTransport.requests == 1,
                    "online refresh count/cache/request accounting is wrong")
        guard let snapshot = onlineStore.snapshots["https://example.invalid/catalog.json"] else {
            throw Failure("online snapshot missing")
        }

        let offlineTransport = FakeTransport(failure: RepositoryRouteSearchError.invalidHTTPStatus(503))
        let offlineStore = RepositoryRouteSearchStore(cache: cache, transport: offlineTransport)
        await offlineStore.refresh(repositoryID: "https://example.invalid/catalog.json",
                                   repositoryOrder: 0,
                                   catalogData: catalogData)
        guard case .ready(_, _, _, let offlineUsedCache) = offlineStore.statuses["https://example.invalid/catalog.json"] else {
            throw Failure("offline cached refresh did not become ready")
        }
        try require(offlineUsedCache && offlineTransport.requests == 0,
                    "unchanged cached digest did not avoid network")

        // Corrupt cache bytes are deleted and never partially consumed.
        let artifactURL = try cache.artifactURL(sha256: descriptor.sha256)
        try Data(repeating: 0xaa, count: compressed.count).write(to: artifactURL, options: .atomic)
        let corruptLoad = try cache.loadValidArtifact(sha256: descriptor.sha256)
        try require(corruptLoad == nil && !FileManager.default.fileExists(atPath: artifactURL.path),
                    "corrupt content-addressed cache object was not deleted")
        _ = try cache.storeArtifact(compressed, sha256: descriptor.sha256)

        // Catalog cache sidecars re-bind repository ID and digest. Corruption is
        // disposable and removes the pair rather than poisoning a later load.
        let catalogRecord = try cache.storeCatalogSnapshot(catalogData,
                                                           repositoryID: "https://example.invalid/catalog.json",
                                                           routesIndexSha256: descriptor.sha256,
                                                           fetchedAt: Date(timeIntervalSince1970: 1_000))
        guard case .valid(let loadedCatalogRecord) = cache.loadCatalogSnapshot(repositoryID: "https://example.invalid/catalog.json") else {
            throw Failure("catalog cache round-trip missing")
        }
        try require(loadedCatalogRecord == catalogRecord, "catalog cache round-trip changed metadata or bytes")
        let cacheKey = RepositoryRouteSearchSHA256.hexDigest(Data("https://example.invalid/catalog.json".utf8))
        let catalogCacheURL = workRoot.appendingPathComponent("cache/catalogs/\(cacheKey).json")
        try Data("corrupt".utf8).write(to: catalogCacheURL, options: .atomic)
        guard case .missing = cache.loadCatalogSnapshot(repositoryID: "https://example.invalid/catalog.json") else {
            throw Failure("corrupt catalog cache was returned")
        }
        try require(!FileManager.default.fileExists(atPath: catalogCacheURL.path),
                    "corrupt catalog cache file was not deleted")

        // A descriptor/content change gets a distinct cache key. Returning to an
        // old catalog uses the old matching artifact only; rows from the updated
        // immutable artifact are never mixed into the old catalog snapshot.
        let updatedTransport = FakeTransport(artifact: updatedCompressed)
        let updatedStore = RepositoryRouteSearchStore(cache: cache, transport: updatedTransport)
        await updatedStore.refresh(repositoryID: "https://example.invalid/catalog.json",
                                   repositoryOrder: 0,
                                   catalogData: updatedCatalogData)
        guard let updatedSnapshot = updatedStore.snapshots["https://example.invalid/catalog.json"] else {
            throw Failure("updated artifact snapshot missing")
        }
        try require(updatedSnapshot.validatedArtifact.compressedSHA256 != snapshot.validatedArtifact.compressedSHA256,
                    "updated descriptor did not produce a distinct content identity")
        try require(updatedSnapshot.validatedArtifact.artifact.indexRevision.hasSuffix(".2"),
                    "updated fixture revision was not consumed")

        let staleTransport = FakeTransport(failure: RepositoryRouteSearchError.invalidHTTPStatus(503))
        let staleStore = RepositoryRouteSearchStore(cache: cache, transport: staleTransport)
        await staleStore.refresh(repositoryID: "https://example.invalid/catalog.json",
                                 repositoryOrder: 0,
                                 catalogData: catalogData)
        guard let staleSnapshot = staleStore.snapshots["https://example.invalid/catalog.json"] else {
            throw Failure("stale exact catalog snapshot missing")
        }
        try require(staleSnapshot.validatedArtifact.artifact.indexRevision.hasSuffix(".1"),
                    "old catalog was mixed with the updated artifact")
        try require(staleTransport.requests == 0,
                    "old exact artifact was not cache-reused offline")

        // Identity/merge: fixture's duplicate display names do not collapse across
        // different regions/revisions. Exact mirror keys collapse deterministically.
        let candidates = RepositoryRouteSearchMerge.candidates(for: snapshot,
                                                               repositoryName: "Fixture Official",
                                                               repositoryIsOfficial: true)
        try require(candidates.count == 3, "candidate projection did not include all fixture routes")
        let unmergedRows = RepositoryRouteSearchMerge.mergeMirrors(candidates)
        try require(unmergedRows.count == 3,
                    "same-name routes in different packs collapsed illegally")
        guard let base = candidates.first(where: { $0.reference.routeID == "fixture-lake-loop" && $0.reference.regionID == "fixture-alpine" }) else {
            throw Failure("base mirror candidate missing")
        }
        func mirror(repositoryID: String, order: Int, official: Bool) -> RepositoryRouteSearchRemoteCandidate {
            RepositoryRouteSearchRemoteCandidate(
                reference: RepositoryRouteSearchRouteReference(repositoryID: repositoryID,
                                                               regionID: base.reference.regionID,
                                                               packRevision: base.reference.packRevision,
                                                               routeID: base.reference.routeID),
                repositoryName: repositoryID,
                repositoryIsOfficial: official,
                repositoryOrder: order,
                packName: base.packName,
                routeCatalogRevision: base.routeCatalogRevision,
                name: base.name,
                normalizedName: base.normalizedName,
                aliases: base.aliases,
                area: base.area,
                startName: base.startName,
                endName: base.endName,
                distanceMeters: base.distanceMeters,
                gainMeters: base.gainMeters)
        }
        let officialA = mirror(repositoryID: "https://official-a.example/catalog.json", order: 0, official: true)
        let officialB = mirror(repositoryID: "https://official-b.example/catalog.json", order: 1, official: true)
        let custom = mirror(repositoryID: "https://custom.example/catalog.json", order: 0, official: false)
        var mirrorRows = RepositoryRouteSearchMerge.mergeMirrors([custom, officialB, officialA])
        try require(mirrorRows.count == 1 && mirrorRows[0].alternateSourceCount == 2,
                    "exact mirrors did not collapse into one row")
        try require(mirrorRows[0].primary == officialA,
                    "official repository configured order was not preferred")
        mirrorRows = RepositoryRouteSearchMerge.mergeMirrors([officialA, officialB],
                                                             installedPacks: [officialB.packIdentity])
        try require(mirrorRows[0].primary == officialB,
                    "installed exact pack source was not preferred")
        let differentRevision = RepositoryRouteSearchRemoteCandidate(
            reference: RepositoryRouteSearchRouteReference(repositoryID: officialA.reference.repositoryID,
                                                           regionID: officialA.reference.regionID,
                                                           packRevision: officialA.reference.packRevision + "-newer",
                                                           routeID: officialA.reference.routeID),
            repositoryName: officialA.repositoryName,
            repositoryIsOfficial: officialA.repositoryIsOfficial,
            repositoryOrder: officialA.repositoryOrder,
            packName: officialA.packName,
            routeCatalogRevision: officialA.routeCatalogRevision,
            name: officialA.name,
            normalizedName: officialA.normalizedName,
            aliases: officialA.aliases,
            area: officialA.area,
            startName: officialA.startName,
            endName: officialA.endName,
            distanceMeters: officialA.distanceMeters,
            gainMeters: officialA.gainMeters)
        try require(RepositoryRouteSearchMerge.mergeMirrors([officialA, differentRevision]).count == 2,
                    "different pack revisions collapsed illegally")

        // Local pure query matching covers aliases/area/endpoints/pack/repository
        // and proves query evaluation does not touch the injected transport.
        let requestsBeforeQuery = onlineTransport.requests
        let foldedQuery = RepositoryRouteSearchMerge.normalizedSearchText("  Alpine   Fixture  ")
        try require(RepositoryRouteSearchMerge.matches(base, normalizedQuery: foldedQuery),
                    "normalized alias query did not match")
        try require(RepositoryRouteSearchMerge.matches(base, normalizedQuery: "fixture alpine north"),
                    "area query did not match")
        try require(RepositoryRouteSearchMerge.matches(base, normalizedQuery: "fixture official"),
                    "repository query did not match")
        try require(onlineTransport.requests == requestsBeforeQuery,
                    "pure query matching performed network IO")

        // Global projection budget is deterministic and isolates over-budget repos.
        let secondSnapshot = RepositoryRouteSearchSnapshot(repositoryID: "https://example.invalid/other-catalog.json",
                                                           repositoryOrder: 1,
                                                           catalogSha256: snapshot.catalogSha256,
                                                           validatedArtifact: snapshot.validatedArtifact)
        let overBudget = RepositoryRouteSearchBudget.overBudgetRepositoryIDs(snapshots: [snapshot, secondSnapshot],
                                                                             rowLimit: 3,
                                                                             byteLimit: Int.max)
        try require(overBudget == ["https://example.invalid/other-catalog.json"],
                    "deterministic projection budget did not isolate the second repository")

        print("RepositoryRouteSearchSmoke: PASS")
    }
}
