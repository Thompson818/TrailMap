import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(SQLite3)
import SQLite3
#endif

/// Apple-host smoke test using isolated roots; never contacts a server.
/// Compile in place of MapPackSourceSmoke.swift with the same app sources.
/// With -D TRAILMAP_PORTABLE_CORE, only the platform-neutral policy and
/// structural-validation regression checks are compiled.
@main
struct PackTransferRecoverySmoke {
    private static let fm = FileManager.default
    private static let region = "qa-pack-crash-recovery"
    private static let coverage = RegionPackManifest.Coverage(west: -120, south: 38, east: -119, north: 39)

    @MainActor
    static func main() async throws {
        try checkCatalogMetadata()
        try checkRetryPolicy()
        try checkTransferByteBudget()
        try checkArchiveInventoryCore()
        try checkPayloadStructure()
        try checkRegionIconLookupCore()
        #if !TRAILMAP_PORTABLE_CORE
        for scenario in Scenario.allCases { try checkInstallRecovery(scenario) }
        try await checkCorruptStagedTransfer()
        try checkCanceledTransfer()
        try checkScopedRecoveryKeepsHealthyPack()
        #if os(macOS)
        try checkCatalogManifestMetadata()
        try checkArchiveInventoryInstall()
        try checkStructuralPayloadInstall()
        try checkRegistryRebuildAfterUnrelatedRemoval()
        try await checkStagedUpdate(stale: false)
        try await checkStagedUpdate(stale: true)
        #endif
        #endif
        print("pack transfer recovery smoke ok")
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ description: String) { errorDescription = description }
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ description: String) throws {
        if !condition() { throw Failure(description) }
    }

    private static func temporaryRoot() throws -> URL {
        let root = fm.temporaryDirectory.appendingPathComponent("pack-recovery-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private static func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

    private static func writeUInt64LE(_ value: UInt64, at offset: Int, into data: inout Data) {
        for index in 0..<8 { data[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
    }

    private static func varint(_ input: UInt64) -> Data {
        var value = input
        var bytes: [UInt8] = []
        repeat {
            var byte = UInt8(value & 0x7f)
            value >>= 7
            if value != 0 { byte |= 0x80 }
            bytes.append(byte)
        } while value != 0
        return Data(bytes)
    }

    /// Smallest structurally valid uncompressed PMTiles v3 archive: one
    /// tile-directory entry and one byte of tile data. It keeps install-recovery
    /// fixtures honest now that activation validates container structure.
    private static func minimalPMTiles() -> Data {
        var root = Data()
        root.append(varint(1)) // entry count
        root.append(varint(0)) // first tile ID delta (tile 0)
        root.append(varint(1)) // run length
        root.append(varint(1)) // tile length
        root.append(varint(1)) // offset + 1
        let metadata = Data("{}".utf8)
        var header = Data(count: 127)
        header.replaceSubrange(0..<7, with: [0x50, 0x4d, 0x54, 0x69, 0x6c, 0x65, 0x73])
        header[7] = 3
        let rootOffset = UInt64(127)
        let metadataOffset = rootOffset + UInt64(root.count)
        let tileOffset = metadataOffset + UInt64(metadata.count)
        writeUInt64LE(rootOffset, at: 8, into: &header)
        writeUInt64LE(UInt64(root.count), at: 16, into: &header)
        writeUInt64LE(metadataOffset, at: 24, into: &header)
        writeUInt64LE(UInt64(metadata.count), at: 32, into: &header)
        writeUInt64LE(tileOffset, at: 40, into: &header) // empty leaf section starts here
        writeUInt64LE(0, at: 48, into: &header)
        writeUInt64LE(tileOffset, at: 56, into: &header)
        writeUInt64LE(1, at: 64, into: &header)
        writeUInt64LE(1, at: 72, into: &header)
        writeUInt64LE(1, at: 80, into: &header)
        writeUInt64LE(1, at: 88, into: &header)
        header[96] = 1 // clustered
        header[97] = 1 // no internal compression
        header[98] = 1 // no tile compression
        header[99] = 1 // MVT
        header[100] = 0
        header[101] = 0
        var archive = header
        archive.append(root)
        archive.append(metadata)
        archive.append(0)
        return archive
    }

    private static func record(_ revision: String, source: String? = nil, regionID: String = region) -> InstalledRegionPack {
        InstalledRegionPack(id: regionID, name: "Recovery test pack", revision: revision, coverage: coverage,
                            installedAt: Date(timeIntervalSinceReferenceDate: 100),
                            bytes: Int64(minimalPMTiles().count), catalogSourceID: source)
    }

    #if !TRAILMAP_PORTABLE_CORE
    private static func writePack(_ pack: InstalledRegionPack, at directory: URL, generationDate: String? = nil,
                                  kind: MapPackKind? = nil) throws {
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let base = directory.appendingPathComponent("recovery.pmtiles")
        try minimalPMTiles().write(to: base)
        var manifest: [String: Any] = [
            "schemaVersion": 1, "regionID": pack.id, "name": pack.name, "revision": pack.revision,
            "coverage": ["west": -120, "south": 38, "east": -119, "north": 39],
            "artifacts": [["id": "baseTiles", "filename": base.lastPathComponent, "bytes": Int64(minimalPMTiles().count),
                           "sha256": try OfflinePackStore.sha256(of: base), "required": true]]
        ]
        if let generationDate { manifest["generationDate"] = generationDate }
        if let kind { manifest["packKind"] = kind.rawValue }
        try JSONSerialization.data(withJSONObject: manifest).write(to: directory.appendingPathComponent("manifest.json"))
    }
    #endif

    private static func checkCatalogMetadata() throws {
        let base: [String: Any] = [
            "regionID": region, "name": "Recovery test pack", "revision": "new", "bytes": 64,
            "downloadURL": "https://example.invalid/map.trailmappack", "sha256": String(repeating: "0", count: 64)
        ]
        func decode(_ pack: [String: Any]) throws -> OnlineRegionPack {
            let data = try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "packs": [pack]])
            guard let result = try OnlineRegionPackCatalog.decode(data).packs.first else { throw Failure("missing pack") }
            return result
        }
        let legacy = try decode(base)
        try require(legacy.generationDate == nil && legacy.packKind == nil && legacy.routeIndex == nil
                    && legacy.effectivePackKind == .standard, "legacy catalog metadata did not default correctly")
        let date = "2026-10-12T00:00:00Z"
        let indexURL = URL(string: "https://example.invalid/routes.json")!
        for schema in [1, 999] {
            var metadata = base
            metadata["generationDate"] = date
            metadata["packKind"] = "ultralight"
            metadata["routeIndex"] = ["url": indexURL.absoluteString, "schemaVersion": schema]
            let pack = try decode(metadata)
            try require(pack.generationDate == date && pack.packKind == .ultralight && pack.effectivePackKind == .ultralight
                        && pack.routeIndex == RouteIndexDescriptor(url: indexURL, schemaVersion: schema),
                        "catalog did not preserve metadata (route index schema \(schema))")
            let roundTrip = try JSONDecoder().decode(OnlineRegionPack.self, from: JSONEncoder().encode(pack))
            try require(roundTrip == pack, "persisted job metadata did not round-trip")
        }
        for (url, schema) in [
            ("routes.json", 1), ("//example.invalid/routes.json", 1), ("https:routes.json", 1),
            ("http://example.invalid/routes.json", 1), ("https://user@example.invalid/routes.json", 1),
            ("https://user:pass@example.invalid/routes.json", 1), ("https://example.invalid/routes.json#tail", 1),
            (indexURL.absoluteString, 0)
        ] {
            var invalid = base
            invalid["routeIndex"] = ["url": url, "schemaVersion": schema]
            do {
                _ = try decode(invalid)
                throw Failure("invalid route index descriptor was accepted: \(url) (schema \(schema))")
            } catch OnlinePackCatalogError.invalidCatalog {}
        }
    }

    private static func checkRetryPolicy() throws {
        var job = try makeJob(revision: "new", bytes: 64, digest: String(repeating: "0", count: 64))
        job.attempts = 1
        let resumeData = Data([1, 2, 3])
#if TRAILMAP_PORTABLE_CORE
        let resumeDataKey = "NSURLSessionDownloadTaskResumeData"
#else
        let resumeDataKey = NSURLSessionDownloadTaskResumeData
#endif
        let lost = URLError(.networkConnectionLost, userInfo: [resumeDataKey: resumeData])
        let recovery = job.recovery(after: lost, response: nil)
        try require(recovery.retry?.requestID == job.requestID && recovery.retry?.attempts == 1
                    && recovery.retry?.resumeData == resumeData, "network loss didn't queue a durable resume")
        let retryFresh = job.recovery(after: URLError(.timedOut), response: nil)
        try require(retryFresh.retry != nil && retryFresh.retry?.resumeData == nil, "timeout didn't queue a fresh retry")
        job.usedResumeData = true
        let noRepeatedResume = job.recovery(after: lost, response: nil)
        try require(noRepeatedResume.retry != nil && noRepeatedResume.retry?.resumeData == nil,
                    "used resume data prevented a fresh retry or was reused")
        for code: URLError.Code in [.cancelled, .badServerResponse, .serverCertificateUntrusted] {
            let result = job.recovery(after: URLError(code), response: nil)
            try require(result.retry == nil && result.resumeData == nil, "terminal URL error queued a retry: \(code)")
        }
        let badResponse = HTTPURLResponse(url: job.pack.downloadURL, statusCode: 404, httpVersion: nil, headerFields: nil)!
        try require(job.recovery(after: lost, response: badResponse).retry == nil,
                    "network loss while reading an HTTP error made it retryable")

        func response(_ status: Int) -> HTTPURLResponse {
            HTTPURLResponse(url: job.pack.downloadURL, statusCode: status, httpVersion: nil, headerFields: nil)!
        }
        job.attempts = 1
        job.usedResumeData = false
        try require(job.recovery(after: lost, response: response(200)).retry != nil,
                    "fresh transfer did not retry a network loss after HTTP 200")
        try require(job.recovery(after: lost, response: response(206)).retry == nil,
                    "fresh transfer accepted an unexpected HTTP 206")
        job.usedResumeData = true
        try require(job.recovery(after: lost, response: response(206)).retry != nil,
                    "resumed transfer did not retry a network loss after HTTP 206")
        try require(job.recovery(after: lost, response: response(200)).retry == nil,
                    "resumed transfer accepted an unexpected HTTP 200")
        try require(PackTransferResponsePolicy.accepts(response: response(206), usedResumeData: true)
                    && !PackTransferResponsePolicy.accepts(response: response(206), usedResumeData: false),
                    "shared response policy does not encode 206-only-for-resume")
        job.attempts = PackTransferJob.maximumAttempts
        try require(job.recovery(after: lost, response: nil).retry == nil, "network retry budget was exceeded")
    }

    private static func checkTransferByteBudget() throws {
        try require(!PackTransferByteBudget.exceeds(totalBytesWritten: 64, expectedBytes: 64),
                    "exactly complete transfer tripped the byte cap")
        try require(PackTransferByteBudget.exceeds(totalBytesWritten: 65, expectedBytes: 64),
                    "first byte beyond the manifest expectation did not trip the byte cap")
        try require(!PackTransferByteBudget.exceeds(totalBytesWritten: 0, expectedBytes: 64),
                    "zero bytes tripped the byte cap")
        try require(PackTransferByteBudget.cap(expectedBytes: 0) == PackTransferByteBudget.maximumExpectedBytes,
                    "missing expected size did not fall back to the schema upper bound")
    }

    private static func expectInventoryError(_ expected: PackArchiveInventoryError,
                                             archive: [String], artifacts: [String], _ description: String) throws {
        var actual: PackArchiveInventoryError?
        do {
            try PackArchiveInventory.validate(archiveEntries: archive, artifactFilenames: artifacts)
        } catch let error as PackArchiveInventoryError {
            actual = error
        } catch {
            throw error
        }
        try require(actual == expected, description)
    }

    private static func checkArchiveInventoryCore() throws {
        let artifacts = ["recovery.pmtiles", "icon.png"]
        try PackArchiveInventory.validate(archiveEntries: ["manifest.json", "recovery.pmtiles", "icon.png"],
                                          artifactFilenames: artifacts)
        try expectInventoryError(.missingArtifact("icon.png"),
                                 archive: ["manifest.json", "recovery.pmtiles"], artifacts: artifacts,
                                 "missing declared optional artifact was accepted")
        try expectInventoryError(.extraArchiveEntry("extra.txt"),
                                 archive: ["manifest.json", "recovery.pmtiles", "icon.png", "extra.txt"], artifacts: artifacts,
                                 "extra archive entry was accepted")
        try expectInventoryError(.duplicateArtifactFilename("icon.png"),
                                 archive: ["manifest.json", "recovery.pmtiles", "icon.png"], artifacts: artifacts + ["icon.png"],
                                 "duplicate manifest filename was accepted")
        try expectInventoryError(.artifactUsesManifestFilename("manifest.json"),
                                 archive: ["manifest.json", "recovery.pmtiles"], artifacts: ["recovery.pmtiles", "manifest.json"],
                                 "artifact was allowed to occupy manifest.json")
    }

    private static func requireInvalidManifest(_ description: String, _ operation: () throws -> Void) throws {
        var rejected = false
        do {
            try operation()
        } catch PackError.invalidManifest {
            rejected = true
        } catch {
            throw error
        }
        try require(rejected, description)
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc = UInt32.max
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0xedb88320 : 0) }
        }
        return crc ^ UInt32.max
    }

    private static func appendUInt32LE(_ value: UInt32, to data: inout Data) {
        for index in 0..<4 { data.append(UInt8(truncatingIfNeeded: value >> (index * 8))) }
    }

    /// gzip member containing one final stored DEFLATE block. This keeps the
    /// fixture independent of the host zip/deflate implementation while still
    /// exercising the production gzip wrapper, CRC, ISIZE, and directory parse.
    private static func gzipCompressStored(_ plain: Data) -> Data {
        precondition(plain.count <= Int(UInt16.max))
        var member = Data([0x1f, 0x8b, 0x08, 0, 0, 0, 0, 0, 0, 0x03])
        member.append(0x01) // final stored block, zero padding bits
        let length = UInt16(plain.count)
        for index in 0..<2 { member.append(UInt8(truncatingIfNeeded: length >> (index * 8))) }
        for index in 0..<2 { member.append(UInt8(truncatingIfNeeded: (~length) >> (index * 8))) }
        member.append(plain)
        appendUInt32LE(crc32(plain), to: &member)
        appendUInt32LE(UInt32(plain.count), to: &member)
        return member
    }

    private static func sqliteHeader(pageSizeBytes: (UInt8, UInt8) = (0x10, 0x00)) -> Data {
        var header = Data(count: 100)
        header.replaceSubrange(0..<16, with: [0x53, 0x51, 0x4c, 0x69, 0x74, 0x65, 0x20,
                                               0x66, 0x6f, 0x72, 0x6d, 0x61, 0x74, 0x20, 0x33, 0x00])
        header[16] = pageSizeBytes.0
        header[17] = pageSizeBytes.1
        header[18] = 1
        header[19] = 1
        return header
    }

    private static func checkPayloadStructure() throws {
        let archive = minimalPMTiles()
        let headerData = Data(archive.prefix(127))
        guard let parsed = PackPayloadStructure.parsePMTilesHeader(headerData, fileSize: UInt64(archive.count)) else {
            throw Failure("minimal PMTiles fixture header was rejected")
        }
        try require(parsed.rootOffset == 127 && parsed.rootLength == 5 && parsed.internalCompression == 1,
                    "PMTiles header fields did not round-trip")
        let root = archive.subdata(in: 127..<(127 + Int(parsed.rootLength)))
        try PackPayloadStructure.validatePMTilesRootDirectory(root, internalCompression: 1,
                                                              tileDataLength: 1, leafDirectoryLength: 0)

        var badMagic = headerData
        badMagic[0] = 0
        try require(PackPayloadStructure.parsePMTilesHeader(badMagic, fileSize: UInt64(archive.count)) == nil,
                    "PMTiles bad magic was accepted")
        var badVersion = headerData
        badVersion[7] = 2
        try require(PackPayloadStructure.parsePMTilesHeader(badVersion, fileSize: UInt64(archive.count)) == nil,
                    "PMTiles unsupported spec version was accepted")
        var badRoot = headerData
        writeUInt64LE(UInt64(archive.count + 1), at: 8, into: &badRoot)
        try require(PackPayloadStructure.parsePMTilesHeader(badRoot, fileSize: UInt64(archive.count)) == nil,
                    "PMTiles out-of-bounds root directory was accepted")
        try requireInvalidManifest("truncated PMTiles root directory was accepted") {
            try PackPayloadStructure.validatePMTilesRootDirectory(Data([1]), internalCompression: 1,
                                                                  tileDataLength: 1, leafDirectoryLength: 0)
        }
        try requireInvalidManifest("non-gzip bytes were accepted for a gzip PMTiles root") {
            try PackPayloadStructure.validatePMTilesRootDirectory(Data([0, 1, 2]), internalCompression: 2,
                                                                  tileDataLength: 1, leafDirectoryLength: 0)
        }
        let gzippedRoot = gzipCompressStored(root)
        try PackPayloadStructure.validatePMTilesRootDirectory(gzippedRoot, internalCompression: 2,
                                                              tileDataLength: 1, leafDirectoryLength: 0)
        var corruptGzip = gzippedRoot
        corruptGzip[corruptGzip.count - 8] ^= 1
        try requireInvalidManifest("gzip root with a corrupt CRC was accepted") {
            try PackPayloadStructure.validatePMTilesRootDirectory(corruptGzip, internalCompression: 2,
                                                                  tileDataLength: 1, leafDirectoryLength: 0)
        }

        let rootDirectory = try temporaryRoot()
        defer { try? fm.removeItem(at: rootDirectory) }
        let pmURL = rootDirectory.appendingPathComponent("valid.pmtiles")
        try archive.write(to: pmURL)
        try PackPayloadStructure.validate(at: pmURL)

        let sqlite = sqliteHeader()
        try require(PackPayloadStructure.validateSQLiteHeader(sqlite, fileSize: 4096),
                    "well-formed SQLite header was rejected")
        try require(!PackPayloadStructure.validateSQLiteHeader(sqlite, fileSize: 100),
                    "SQLite file size outside page-size granularity was accepted")
        var badSQLiteMagic = sqlite
        badSQLiteMagic[0] = 0
        try require(!PackPayloadStructure.validateSQLiteHeader(badSQLiteMagic, fileSize: 4096),
                    "SQLite bad magic was accepted")
        var badPageSize = sqliteHeader(pageSizeBytes: (0x00, 0x7f))
        try require(!PackPayloadStructure.validateSQLiteHeader(badPageSize, fileSize: 4096),
                    "SQLite non-power-of-two page size was accepted")
        let invalidSQLiteURL = rootDirectory.appendingPathComponent("invalid.sqlite")
        try sqlite.write(to: invalidSQLiteURL)
        try requireInvalidManifest("structurally invalid SQLite payload was accepted") {
            try PackPayloadStructure.validate(at: invalidSQLiteURL)
        }

        // The Windows portable compile uses a SQLite module shim for syntax
        // validation only; it cannot create a real database at runtime.
        #if canImport(SQLite3) && !TRAILMAP_PORTABLE_CORE
        let sqliteURL = rootDirectory.appendingPathComponent("valid.sqlite")
        var database: OpaquePointer?
        try require(sqlite3_open(sqliteURL.path, &database) == SQLITE_OK, "couldn't create SQLite fixture")
        try require(sqlite3_exec(database, "CREATE TABLE smoke(id INTEGER PRIMARY KEY)", nil, nil, nil) == SQLITE_OK,
                    "couldn't initialize SQLite fixture schema")
        sqlite3_close(database)
        try PackPayloadStructure.validate(at: sqliteURL)
        #endif
    }

    private static func checkRegionIconLookupCore() throws {
        try require(RegionIconLookup.assetName(forRegionID: "tahoe-desolation") == "RegionIconTahoeDesolation",
                    "Tahoe icon lookup regressed")
        try require(RegionIconLookup.assetName(forRegionID: "yosemite-national-park") == "RegionIconYosemiteNationalPark",
                    "Yosemite icon lookup regressed")
        try require(RegionIconLookup.assetName(forRegionID: "glacier-national-park") == "RegionIconGlacierNationalPark",
                    "Glacier icon lookup regressed")
        try require(RegionIconLookup.assetName(forRegionID: "imported-region") == nil
                    && RegionIconLookup.fallbackSystemName == "map",
                    "unknown region did not use the generic map fallback")
        RegionIconLookup.invalidate(regionID: "tahoe-desolation")
    }

    #if !TRAILMAP_PORTABLE_CORE
    private enum Scenario: String, CaseIterable {
        case beforeOldMove, afterOldMove, afterNewMove, afterCommit
        case damagedCommittedDestination, freshUncommitted, ambiguousIndex
    }

    @MainActor
    private static func checkInstallRecovery(_ scenario: Scenario) throws {
        let root = try temporaryRoot()
        defer {
            RegionMapRegistry.unregister(regionID: region)
            try? fm.removeItem(at: root)
        }
        let old = record("old")
        let new = record("new")
        let index = root.appendingPathComponent("packs.json")
        let intent = PackInstallIntent(transactionID: UUID(), previous: scenario == .freshUncommitted ? nil : old,
                                       replacement: new)
        let intentURL = root.appendingPathComponent(".install-intent.json")
        let backup = root.appendingPathComponent(intent.backupName)
        let destination = root.appendingPathComponent(region)
        let staged = root.appendingPathComponent(".staging/contents")
        let indexed: [InstalledRegionPack]
        let expected: InstalledRegionPack?
        switch scenario {
        case .beforeOldMove:
            indexed = [old]; expected = old
            try writePack(old, at: destination)
            try writePack(new, at: staged)
        case .afterOldMove:
            indexed = [old]; expected = old
            try writePack(old, at: backup)
            try writePack(new, at: staged)
        case .afterNewMove:
            indexed = [old]; expected = old
            try writePack(old, at: backup)
            try writePack(new, at: destination)
        case .afterCommit:
            indexed = [new]; expected = new
            try writePack(old, at: backup)
            try writePack(new, at: destination)
        case .damagedCommittedDestination:
            indexed = [new]; expected = old
            try writePack(old, at: backup)
            try writePack(new, at: destination)
            try fm.removeItem(at: destination.appendingPathComponent("recovery.pmtiles"))
        case .freshUncommitted:
            indexed = []; expected = nil
            try writePack(new, at: destination)
        case .ambiguousIndex:
            indexed = [record("unexpected")]; expected = nil
            try writePack(old, at: backup)
            try writePack(new, at: destination)
        }
        try JSONEncoder().encode(indexed).write(to: index, options: .atomic)
        try JSONEncoder().encode(intent).write(to: intentURL, options: .atomic)
        let store = OfflinePackStore(root: root)
        let expectedRecords = expected.map { [$0] } ?? []
        try require(store.packs == expectedRecords, "\(scenario.rawValue): incorrect published index")
        try require(RegionMapRegistry.source(for: region)?.revision == expected?.revision,
                    "\(scenario.rawValue): incorrect registered source")
        if scenario == .ambiguousIndex {
            try require(exists(intentURL) && exists(backup) && exists(destination),
                        "ambiguous state destroyed recoverable data")
            return
        }
        try require(!exists(intentURL) && !exists(backup) && !exists(staged),
                    "\(scenario.rawValue): recovery cleanup incomplete")
        try require(exists(destination) == (expected != nil), "\(scenario.rawValue): incorrect destination")
        let reopened = OfflinePackStore(root: root)
        try require(reopened.packs == expectedRecords, "\(scenario.rawValue): recovery was not durable")
    }
    #endif

    private static func makeJob(revision: String, bytes: Int64, digest: String,
                                prior: InstalledRegionPack? = nil) throws -> PackTransferJob {
        let repository = try MapRepository(name: "Smoke only", url: "https://example.invalid/catalog.json")
        let pack = OnlineRegionPack(regionID: region, name: "Recovery test pack", revision: revision,
                                    replaces: ["old", "other"], bytes: bytes, sha256: digest,
                                    downloadURL: URL(string: "https://example.invalid/map.trailmappack")!)
        return PackTransferJob(requestID: UUID(), pack: pack, repository: repository, isUpdate: prior != nil,
                               priorInstall: prior, priorRevision: prior?.revision)
    }

    private static func persist(_ job: PackTransferJob, archive: Data, root: URL) throws -> URL {
        let transfers = root.appendingPathComponent(".transfers", isDirectory: true)
        try fm.createDirectory(at: transfers, withIntermediateDirectories: true)
        let staged = transfers.appendingPathComponent("\(job.requestID.uuidString).trailmappack")
        try archive.write(to: staged)
        try JSONEncoder().encode([job]).write(to: transfers.appendingPathComponent("jobs.json"), options: .atomic)
        return staged
    }

    #if !TRAILMAP_PORTABLE_CORE
    @MainActor
    private static func waitForTransfer(_ store: OfflinePackStore) async throws {
        for _ in 0..<150 {
            if store.transfers.isEmpty || store.transfers.first?.error != nil { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure("staged transfer didn't finish")
    }

    @MainActor
    private static func checkCorruptStagedTransfer() async throws {
        let root = try temporaryRoot()
        defer { try? fm.removeItem(at: root) }
        let bytes = Data(repeating: 1, count: 64)
        var job = try makeJob(revision: "new", bytes: Int64(bytes.count), digest: String(repeating: "0", count: 64))
        job.attempts = 2
        let staged = try persist(job, archive: bytes, root: root)
        let orphan = staged.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).trailmappack")
        try bytes.write(to: orphan)
        let store = OfflinePackStore(root: root)
        try require(store.transfers.count == 1 && !exists(orphan), "reopen didn't associate staged files with the ledger")
        try await waitForTransfer(store)
        try require(store.packs.isEmpty && !exists(staged), "corrupt archive was not rejected")
        try require(store.transfers.first?.error == OnlinePackCatalogError.integrity.errorDescription,
                    "corrupt archive failed for a reason other than its checksum")
        let reopened = OfflinePackStore(root: root)
        try require(reopened.transfers.first?.error == store.transfers.first?.error, "failure row was not durable")
    }

    @MainActor
    private static func checkCanceledTransfer() throws {
        let root = try temporaryRoot()
        defer { try? fm.removeItem(at: root) }
        let bytes = Data(repeating: 1, count: 64)
        let job = try makeJob(revision: "new", bytes: Int64(bytes.count), digest: String(repeating: "0", count: 64))
        let staged = try persist(job, archive: bytes, root: root)
        let store = OfflinePackStore(root: root)
        store.cancelOrDismissTransfer(region)
        try require(store.transfers.isEmpty && !exists(staged), "cancellation did not clear the queue and archive")
        // Model a process exit before orphan-file removal (or a late delivery).
        try bytes.write(to: staged)
        let reopened = OfflinePackStore(root: root)
        try require(reopened.transfers.isEmpty && !exists(staged), "canceled transfer came back on relaunch")
    }

    @MainActor
    private static func checkScopedRecoveryKeepsHealthyPack() throws {
        let root = try temporaryRoot()
        let affectedID = "qa-pack-affected-recovery"
        let healthyID = "qa-pack-healthy-recovery"
        defer {
            RegionMapRegistry.unregister(regionID: affectedID)
            RegionMapRegistry.unregister(regionID: healthyID)
            try? fm.removeItem(at: root)
        }
        let affected = record("old", regionID: affectedID)
        let healthy = record("stable", regionID: healthyID)
        // The affected pack's bytes are gone (as if a crash followed the backup
        // move), while the unrelated pack is complete. A corrupt journal cannot
        // identify or repair the transaction, but it must not unpublish the
        // healthy pack merely because recovery is unavailable globally.
        try writePack(healthy, at: root.appendingPathComponent(healthyID, isDirectory: true))
        try JSONEncoder().encode([affected, healthy]).write(to: root.appendingPathComponent("packs.json"), options: .atomic)
        try Data("not a recovery journal".utf8).write(to: root.appendingPathComponent(".install-intent.json"), options: .atomic)
        let store = OfflinePackStore(root: root)
        try require(store.packs == [healthy], "unreadable scoped recovery unpublished the healthy pack")
        try require(RegionMapRegistry.source(for: healthyID)?.revision == healthy.revision,
                    "healthy pack source did not stay registered during scoped recovery failure")
        try require(RegionMapRegistry.source(for: affectedID) == nil,
                    "incomplete affected pack stayed registered during scoped recovery failure")
    }

    #if os(macOS)
    private static func zipPack(at contents: URL, to archive: URL,
                                files: [String] = ["manifest.json", "recovery.pmtiles"]) throws {
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = contents
        zip.arguments = ["-q", "-0", "-X", archive.path] + files
        try zip.run()
        zip.waitUntilExit()
        try require(zip.terminationStatus == 0, "couldn't create fixture archive")
    }

    @MainActor
    private static func checkCatalogManifestMetadata() throws {
        let root = try temporaryRoot()
        defer {
            RegionMapRegistry.unregister(regionID: region)
            try? fm.removeItem(at: root)
        }
        let date = "2026-10-12T00:00:00Z"
        let contents = root.appendingPathComponent("contents")
        let archive = root.appendingPathComponent("metadata.trailmappack")
        try writePack(record("new"), at: contents, generationDate: date, kind: .ultralight)
        try zipPack(at: contents, to: archive)
        let bytes = Int64(try Data(contentsOf: archive).count)
        let legacy = try makeJob(revision: "new", bytes: bytes, digest: OfflinePackStore.sha256(of: archive)).pack
        let store = OfflinePackStore(root: root.appendingPathComponent("installed"))
        var current = legacy
        current.generationDate = date
        current.packKind = .ultralight
        current.routeIndex = RouteIndexDescriptor(url: URL(string: "https://example.invalid/routes.json")!, schemaVersion: 999)

        for (wrongDate, wrongKind) in [("2026-10-13T00:00:00Z", MapPackKind.ultralight), (date, .standard)] {
            var mismatch = current
            mismatch.generationDate = wrongDate
            mismatch.packKind = wrongKind
            do {
                try store.install(from: archive, expectedPack: mismatch)
                throw Failure("explicitly mismatched metadata was accepted")
            } catch PackError.invalidManifest {}
            try require(store.packs.isEmpty, "metadata mismatch changed the installed index")
        }
        try store.install(from: archive, expectedPack: current)
        try require(store.packs.count == 1, "matched metadata or unsupported route index blocked the install")
        store.remove(store.packs[0])
        try store.install(from: archive, expectedPack: legacy)
        try require(store.packs.count == 1, "catalog without metadata blocked a pack with new manifest metadata")
    }

    private static func updateManifest(in contents: URL, _ update: (inout [String: Any]) throws -> Void) throws {
        let url = contents.appendingPathComponent("manifest.json")
        guard var manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else {
            throw Failure("fixture manifest wasn't an object")
        }
        try update(&manifest)
        try JSONSerialization.data(withJSONObject: manifest).write(to: url)
    }

    private static func declareMissingIconArtifact(in contents: URL) throws {
        try updateManifest(in: contents) { manifest in
            guard var artifacts = manifest["artifacts"] as? [[String: Any]] else { throw Failure("fixture artifacts missing") }
            artifacts.append(["id": "icon", "filename": "icon.png", "bytes": 1,
                              "sha256": String(repeating: "0", count: 64), "required": false])
            manifest["artifacts"] = artifacts
        }
    }

    private static func replaceBasePayload(in contents: URL, with data: Data) throws {
        let base = contents.appendingPathComponent("recovery.pmtiles")
        try data.write(to: base)
        try updateManifest(in: contents) { manifest in
            guard var artifacts = manifest["artifacts"] as? [[String: Any]], !artifacts.isEmpty else {
                throw Failure("fixture artifacts missing")
            }
            var artifact = artifacts[0]
            artifact["bytes"] = Int64(data.count)
            artifact["sha256"] = try OfflinePackStore.sha256(of: base)
            artifacts[0] = artifact
            manifest["artifacts"] = artifacts
        }
    }

    @MainActor
    private static func checkArchiveInventoryInstall() throws {
        let root = try temporaryRoot()
        defer {
            RegionMapRegistry.unregister(regionID: region)
            try? fm.removeItem(at: root)
        }

        let extraContents = root.appendingPathComponent("extra-contents")
        let extraArchive = root.appendingPathComponent("extra.trailmappack")
        try writePack(record("new"), at: extraContents)
        try Data("extra".utf8).write(to: extraContents.appendingPathComponent("extra.txt"))
        try zipPack(at: extraContents, to: extraArchive,
                    files: ["manifest.json", "recovery.pmtiles", "extra.txt"])
        let extraStore = OfflinePackStore(root: root.appendingPathComponent("extra-store"))
        do {
            try extraStore.install(from: extraArchive)
            throw Failure("archive with an extra entry was installed")
        } catch PackError.invalidManifest {}
        try require(extraStore.packs.isEmpty, "extra-entry archive changed the installed index")

        let missingContents = root.appendingPathComponent("missing-contents")
        let missingArchive = root.appendingPathComponent("missing.trailmappack")
        try writePack(record("new"), at: missingContents)
        try declareMissingIconArtifact(in: missingContents)
        try zipPack(at: missingContents, to: missingArchive)
        let missingStore = OfflinePackStore(root: root.appendingPathComponent("missing-store"))
        do {
            try missingStore.install(from: missingArchive)
            throw Failure("archive missing a declared optional artifact was installed")
        } catch PackError.invalidManifest {}
        try require(missingStore.packs.isEmpty, "incomplete inventory archive changed the installed index")
    }

    @MainActor
    private static func checkStructuralPayloadInstall() throws {
        let root = try temporaryRoot()
        defer {
            RegionMapRegistry.unregister(regionID: region)
            try? fm.removeItem(at: root)
        }
        let contents = root.appendingPathComponent("contents")
        let archive = root.appendingPathComponent("bad-payload.trailmappack")
        try writePack(record("new"), at: contents)
        try replaceBasePayload(in: contents, with: Data("not a pmtiles archive".utf8))
        try zipPack(at: contents, to: archive)
        let store = OfflinePackStore(root: root.appendingPathComponent("installed"))
        do {
            try store.install(from: archive)
            throw Failure("hash-matching structurally invalid PMTiles payload was installed")
        } catch PackError.invalidManifest {}
        try require(store.packs.isEmpty, "structurally invalid payload changed the installed index")
    }

    @MainActor
    private static func checkRegistryRebuildAfterUnrelatedRemoval() throws {
        guard let resourceRoot = Bundle.main.resourceURL else { throw Failure("host bundle has no resource URL") }
        let root = try temporaryRoot()
        let overlapID = "qa-pack-registry-overlap"
        let unrelatedID = "qa-pack-registry-unrelated"
        let bundledDirectory = resourceRoot.appendingPathComponent("qa-registry-bundle-\(UUID().uuidString)", isDirectory: true)
        defer {
            RegionMapRegistry.unregister(regionID: overlapID)
            RegionMapRegistry.unregister(regionID: unrelatedID)
            try? fm.removeItem(at: bundledDirectory)
            try? fm.removeItem(at: root)
        }
        try writePack(record("bundled", regionID: overlapID), at: bundledDirectory)
        let installed = record("installed", regionID: overlapID)
        let unrelated = record("unrelated", regionID: unrelatedID)
        try writePack(installed, at: root.appendingPathComponent(overlapID, isDirectory: true))
        try writePack(unrelated, at: root.appendingPathComponent(unrelatedID, isDirectory: true))
        try JSONEncoder().encode([installed, unrelated]).write(to: root.appendingPathComponent("packs.json"), options: .atomic)
        let store = OfflinePackStore(root: root)
        try require(RegionMapRegistry.source(for: overlapID)?.revision == "installed",
                    "installed overlap fixture did not win initial registration")
        guard let removal = store.packs.first(where: { $0.id == unrelatedID }) else {
            throw Failure("unrelated fixture pack missing")
        }
        store.remove(removal)
        try require(RegionMapRegistry.source(for: overlapID)?.revision == "installed",
                    "unrelated removal let a bundled source override the installed update")
        try require(RegionMapRegistry.source(for: unrelatedID) == nil,
                    "removed unrelated pack stayed registered")
    }

    @MainActor
    private static func checkStagedUpdate(stale: Bool) async throws {
        let root = try temporaryRoot()
        defer {
            RegionMapRegistry.unregister(regionID: region)
            try? fm.removeItem(at: root)
        }
        let source = "https://example.invalid/catalog.json"
        let old = record("old", source: source)
        let installed = stale ? record("other", source: source) : old
        try writePack(installed, at: root.appendingPathComponent(region))
        try JSONEncoder().encode([installed]).write(to: root.appendingPathComponent("packs.json"))
        let contents = root.appendingPathComponent(".fixture")
        try writePack(record("new"), at: contents)
        let archive = root.appendingPathComponent(".fixture.trailmappack")
        try zipPack(at: contents, to: archive)
        let bytes = try Data(contentsOf: archive)
        var job = try makeJob(revision: "new", bytes: Int64(bytes.count), digest: OfflinePackStore.sha256(of: archive), prior: old)
        job.attempts = 2
        let staged = try persist(job, archive: bytes, root: root)
        let installedDirectory = root.appendingPathComponent(region, isDirectory: true)
        RegionMapRegistry.register(RegionMapSource(regionID: region, name: installed.name,
                                                   pmtilesURL: installedDirectory.appendingPathComponent("recovery.pmtiles"),
                                                   terrainURL: nil, terrainTileSize: 256, contoursURL: nil,
                                                   coverageBounds: (west: coverage.west, south: coverage.south,
                                                                    east: coverage.east, north: coverage.north),
                                                   routesCatalogURL: nil, styleVariant: nil,
                                                   minNativeZoom: 0, maxNativeZoom: 22,
                                                   cartographyURL: nil, pdfURL: nil, rendering: nil,
                                                   revision: installed.revision, footprint: nil,
                                                   packKind: nil, generationDate: nil))
        let routerBefore = TahoeRouting.forRegion(region)
        let store = OfflinePackStore(root: root)
        try await waitForTransfer(store)
        try require(!exists(staged), "finished update left a staged archive")
        let reopened = OfflinePackStore(root: root)
        if stale {
            try require(reopened.packs == [installed] && reopened.transfers.first?.error == PackError.conflict.errorDescription,
                        "stale transfer overwrote a different intervening revision")
            try require(routerBefore === TahoeRouting.forRegion(region),
                        "conflicted update invalidated the live router cache")
        } else {
            try require(reopened.packs.first?.revision == "new" && reopened.packs.first?.catalogSourceID == source
                        && reopened.transfers.isEmpty, "verified staged update did not durably commit")
            try require(routerBefore !== TahoeRouting.forRegion(region),
                        "successful pack replacement reused the stale router cache")
        }
    }
    #endif
    #endif // !TRAILMAP_PORTABLE_CORE
}
