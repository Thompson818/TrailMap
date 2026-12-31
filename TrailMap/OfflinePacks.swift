import Foundation
#if canImport(CoreFoundation)
import CoreFoundation
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(SwiftUI)
import SwiftUI
#endif
#if canImport(Compression)
import Compression
#endif
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif
#if canImport(UIKit)
import UIKit
#endif
#if canImport(SQLite3)
import SQLite3
#endif

#if canImport(UniformTypeIdentifiers)
extension UTType {
    static let trailMapPack: UTType = {
        if let type = UTType(filenameExtension: "trailmappack", conformingTo: .zip) { return type }
        if let type = UTType(filenameExtension: "trailmappack", conformingTo: .data) { return type }
        return .zip
    }()
}
#endif

/// Fresh downloads are complete only as HTTP 200. A task created from resume
/// data is complete only as HTTP 206; validation, retry, and staging all use
/// this one rule so a legitimate partial response remains retryable.
enum PackTransferResponsePolicy {
    static func expectedStatusCode(usedResumeData: Bool) -> Int {
        usedResumeData ? 206 : 200
    }

    static func accepts(statusCode: Int?, finalURLScheme: String?, usedResumeData: Bool) -> Bool {
        statusCode == expectedStatusCode(usedResumeData: usedResumeData) &&
            finalURLScheme?.lowercased() == "https"
    }

    static func accepts(response: URLResponse?, usedResumeData: Bool) -> Bool {
        guard let http = response as? HTTPURLResponse else { return false }
        return accepts(statusCode: http.statusCode, finalURLScheme: http.url?.scheme,
                       usedResumeData: usedResumeData)
    }
}

/// Catalog sizes are exact byte budgets, not after-the-fact estimates. The
/// fallback is the schema's hard upper bound for a malformed/incomplete job.
enum PackTransferByteBudget {
    static let maximumExpectedBytes: Int64 = 1_073_741_824

    static func cap(expectedBytes: Int64) -> Int64 {
        expectedBytes > 0 ? min(expectedBytes, maximumExpectedBytes) : maximumExpectedBytes
    }

    static func exceeds(totalBytesWritten: Int64, expectedBytes: Int64) -> Bool {
        totalBytesWritten > cap(expectedBytes: expectedBytes)
    }
}

enum PackArchiveInventoryError: Error, Equatable {
    case duplicateArtifactFilename(String)
    case artifactUsesManifestFilename(String)
    case duplicateArchiveEntry(String)
    case missingArtifact(String)
    case extraArchiveEntry(String)
}

/// The archive inventory is a set equality contract: exactly one manifest and
/// exactly the files declared by that manifest. `required` controls runtime
/// criticality, not whether a declared payload may be absent from the archive.
enum PackArchiveInventory {
    static let manifestFilename = "manifest.json"

    static func validate(archiveEntries: [String], artifactFilenames: [String]) throws {
        var expected = Set<String>([manifestFilename])
        for filename in artifactFilenames {
            let key = filename.lowercased()
            guard key != manifestFilename else { throw PackArchiveInventoryError.artifactUsesManifestFilename(filename) }
            guard expected.insert(key).inserted else { throw PackArchiveInventoryError.duplicateArtifactFilename(filename) }
        }
        var actual = Set<String>()
        for entry in archiveEntries {
            let key = entry.lowercased()
            guard actual.insert(key).inserted else { throw PackArchiveInventoryError.duplicateArchiveEntry(entry) }
        }
        for filename in [manifestFilename] + artifactFilenames where !actual.contains(filename.lowercased()) {
            throw PackArchiveInventoryError.missingArtifact(filename)
        }
        for entry in archiveEntries where !expected.contains(entry.lowercased()) {
            throw PackArchiveInventoryError.extraArchiveEntry(entry)
        }
    }
}

/// Streaming, fixed-cost structural checks for payload containers. These do
/// not replace the artifact hash; they reject bytes that merely have the right
/// length/digest for a catalog entry but cannot be opened as the promised
/// container format.
enum PackPayloadStructure {
    struct PMTilesHeader: Equatable {
        var rootOffset: UInt64
        var rootLength: UInt64
        var metadataOffset: UInt64
        var metadataLength: UInt64
        var leafOffset: UInt64
        var leafLength: UInt64
        var tileDataOffset: UInt64
        var tileDataLength: UInt64
        var internalCompression: UInt8
        var tileCompression: UInt8
        var tileType: UInt8
        var minZoom: UInt8
        var maxZoom: UInt8
    }

    static func validate(at url: URL) throws {
        switch url.pathExtension.lowercased() {
        case "pmtiles": try validatePMTiles(at: url)
        case "sqlite": try validateSQLite(at: url)
        default: break
        }
    }

    static func validatePMTiles(at url: URL) throws {
        let size = UInt64(max(0, (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0))
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard size >= 127, let headerData = try handle.read(upToCount: 127), headerData.count == 127,
              let header = parsePMTilesHeader(headerData, fileSize: size) else { throw PackError.invalidManifest }
        try handle.seek(toOffset: header.rootOffset)
        guard let root = try handle.read(upToCount: Int(header.rootLength)), root.count == Int(header.rootLength) else {
            throw PackError.invalidManifest
        }
        try validatePMTilesRootDirectory(root, internalCompression: header.internalCompression,
                                         tileDataLength: header.tileDataLength,
                                         leafDirectoryLength: header.leafLength)
    }

    static func parsePMTilesHeader(_ data: Data, fileSize: UInt64) -> PMTilesHeader? {
        guard data.count == 127,
              data.prefix(7).elementsEqual([0x50, 0x4d, 0x54, 0x69, 0x6c, 0x65, 0x73]),
              data[data.startIndex + 7] == 3 else { return nil }
        func u64(_ offset: Int) -> UInt64 {
            let base = data.startIndex + offset
            return (0..<8).reduce(UInt64(0)) { $0 | UInt64(data[base + $1]) << UInt64($1 * 8) }
        }
        let header = PMTilesHeader(
            rootOffset: u64(8), rootLength: u64(16),
            metadataOffset: u64(24), metadataLength: u64(32),
            leafOffset: u64(40), leafLength: u64(48),
            tileDataOffset: u64(56), tileDataLength: u64(64),
            internalCompression: data[data.startIndex + 97],
            tileCompression: data[data.startIndex + 98],
            tileType: data[data.startIndex + 99],
            minZoom: data[data.startIndex + 100],
            maxZoom: data[data.startIndex + 101]
        )
        func fits(_ offset: UInt64, _ length: UInt64, allowEmpty: Bool = true) -> Bool {
            guard allowEmpty || length > 0, offset <= fileSize, length <= fileSize - offset else { return false }
            return true
        }
        // The v3 specification requires the complete root directory to live in
        // the first 16 KiB so clients can prefetch it with the header.
        guard header.rootOffset >= 127, header.rootLength > 0,
              fits(header.rootOffset, header.rootLength, allowEmpty: false),
              header.rootOffset <= 16_384, header.rootLength <= 16_384 - header.rootOffset,
              fits(header.metadataOffset, header.metadataLength),
              fits(header.leafOffset, header.leafLength),
              fits(header.tileDataOffset, header.tileDataLength),
              (1...4).contains(header.internalCompression),
              header.tileCompression <= 4, header.tileType <= 6,
              header.minZoom <= header.maxZoom else { return nil }
        return header
    }

    static func validatePMTilesRootDirectory(_ root: Data, internalCompression: UInt8,
                                             tileDataLength: UInt64, leafDirectoryLength: UInt64) throws {
        switch internalCompression {
        case 1:
            try validatePlainPMTilesDirectory(root, tileDataLength: tileDataLength,
                                              leafDirectoryLength: leafDirectoryLength)
        case 2:
            // PMTiles gzip members wrap a raw DEFLATE stream. Apple's
            // COMPRESSION_ZLIB codec is exactly that raw RFC-1951 format, so
            // the directory can be fully decoded and checked rather than
            // accepted merely because it starts with gzip magic bytes.
            guard let plain = inflateGzipMember(root) else { throw PackError.invalidManifest }
            try validatePlainPMTilesDirectory(plain, tileDataLength: tileDataLength,
                                              leafDirectoryLength: leafDirectoryLength)
        case 3, 4:
            // Brotli/zstd have no cheap universal probe available in the app's
            // compression surface. The fixed header bounds above still apply;
            // require nonempty payload bytes rather than silently accepting a
            // truncated directory.
            guard !root.isEmpty else { throw PackError.invalidManifest }
        default:
            throw PackError.invalidManifest
        }
    }

    private struct VarintReader {
        let data: Data
        var position: Data.Index

        init(_ data: Data) {
            self.data = data
            position = data.startIndex
        }

        var isAtEnd: Bool { position == data.endIndex }

        mutating func read() -> UInt64? {
            var value = UInt64(0)
            var shift = 0
            for _ in 0..<10 {
                guard position < data.endIndex else { return nil }
                let byte = data[position]
                position = data.index(after: position)
                let payload = byte & 0x7f
                if shift == 63 {
                    guard payload <= 1 else { return nil }
                    value |= UInt64(payload) << 63
                } else {
                    value |= UInt64(payload) << UInt64(shift)
                }
                if byte & 0x80 == 0 { return value }
                shift += 7
            }
            return nil
        }
    }

    /// Parse an uncompressed v3 directory exactly. Beyond varint well-formedness,
    /// every nonzero length must fit in the section its entry points at.
    private static func validatePlainPMTilesDirectory(_ directory: Data,
                                                      tileDataLength: UInt64,
                                                      leafDirectoryLength: UInt64) throws {
        var reader = VarintReader(directory)
        guard let count = reader.read(), count > 0, count <= 100_000 else { throw PackError.invalidManifest }
        var tileIDs: [UInt64] = []
        var runLengths: [UInt64] = []
        var lengths: [UInt64] = []
        var encodedOffsets: [UInt64] = []
        for _ in 0..<count {
            guard let value = reader.read() else { throw PackError.invalidManifest }
            tileIDs.append(value)
        }
        for _ in 0..<count {
            guard let value = reader.read() else { throw PackError.invalidManifest }
            runLengths.append(value)
        }
        for _ in 0..<count {
            guard let value = reader.read(), value > 0 else { throw PackError.invalidManifest }
            lengths.append(value)
        }
        for _ in 0..<count {
            guard let value = reader.read() else { throw PackError.invalidManifest }
            encodedOffsets.append(value)
        }
        guard reader.isAtEnd else { throw PackError.invalidManifest }

        var lastTileID = UInt64(0)
        var previous: (offset: UInt64, length: UInt64, leaf: Bool)?
        for index in 0..<Int(count) {
            if index == 0 {
                lastTileID = tileIDs[index]
            } else {
                guard tileIDs[index] > 0, lastTileID <= UInt64.max - tileIDs[index] else { throw PackError.invalidManifest }
                lastTileID += tileIDs[index]
            }
            let isLeaf = runLengths[index] == 0
            let length = lengths[index]
            let sectionLength = isLeaf ? leafDirectoryLength : tileDataLength
            let encoded = encodedOffsets[index]
            let offset: UInt64
            if encoded == 0 {
                guard let previous, previous.leaf == isLeaf,
                      previous.offset <= UInt64.max - previous.length else { throw PackError.invalidManifest }
                offset = previous.offset + previous.length
            } else {
                offset = encoded - 1
            }
            guard offset <= sectionLength, length <= sectionLength - offset else { throw PackError.invalidManifest }
            previous = (offset, length, isLeaf)
        }
    }

    private struct GzipMember {
        var deflate: Data
        var crc32: UInt32
        var uncompressedSize: UInt32
    }

    private static func gzipMember(_ data: Data) -> GzipMember? {
        guard data.count >= 18 else { return nil }
        let base = data.startIndex
        guard data[base] == 0x1f, data[base + 1] == 0x8b, data[base + 2] == 8,
              data[base + 3] & 0xe0 == 0 else { return nil }
        let flags = data[base + 3]
        var position = base + 10
        func byte(_ index: Data.Index) -> UInt8 { data[index] }
        if flags & 0x04 != 0 {
            guard data.distance(from: position, to: data.endIndex) >= 2 else { return nil }
            let extraLength = Int(byte(position)) | Int(byte(position + 1)) << 8
            guard data.distance(from: position, to: data.endIndex) >= 2 + extraLength else { return nil }
            position += 2 + extraLength
        }
        for flag in [UInt8(0x08), 0x10] where flags & flag != 0 {
            while position < data.endIndex && byte(position) != 0 { position += 1 }
            guard position < data.endIndex else { return nil }
            position += 1
        }
        if flags & 0x02 != 0 {
            guard data.distance(from: position, to: data.endIndex) >= 2 else { return nil }
            position += 2
        }
        // The last eight bytes are CRC32 and ISIZE. Everything between the
        // header and trailer is the complete raw DEFLATE stream.
        guard data.distance(from: position, to: data.endIndex) > 8 else { return nil }
        let trailer = data.index(data.endIndex, offsetBy: -8)
        let deflate = data.subdata(in: position..<trailer)
        func u32(_ offset: Int) -> UInt32 {
            let index = trailer + offset
            return UInt32(data[index]) | UInt32(data[index + 1]) << 8 |
                UInt32(data[index + 2]) << 16 | UInt32(data[index + 3]) << 24
        }
        return GzipMember(deflate: deflate, crc32: u32(0), uncompressedSize: u32(4))
    }

    /// `count` in a directory is capped at 100,000 entries. Four varint arrays
    /// can therefore never exceed 4,000,003 decoded bytes; use that exact cap
    /// so a gzip bomb cannot expand beyond the structural grammar's own limit.
    private static let maximumPMTilesDirectoryBytes: UInt32 = 4_000_003

    private static func inflateGzipMember(_ data: Data) -> Data? {
        guard let member = gzipMember(data), !member.deflate.isEmpty,
              member.uncompressedSize > 0,
              member.uncompressedSize <= maximumPMTilesDirectoryBytes else { return nil }
        var output = [UInt8](repeating: 0, count: Int(member.uncompressedSize))
        #if canImport(Compression)
        let written = member.deflate.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { destination -> Int in
                guard let input = source.baseAddress, let buffer = destination.baseAddress else { return -1 }
                return compression_decode_buffer(buffer.assumingMemoryBound(to: UInt8.self), destination.count,
                                                 input.assumingMemoryBound(to: UInt8.self), source.count,
                                                 nil, COMPRESSION_ZLIB)
            }
        }
        #else
        // Without a DEFLATE codec the safe portable behavior is to reject
        // gzip-compressed directories rather than trust their framing alone.
        let written = 0
        #endif
        guard written == Int(member.uncompressedSize) else { return nil }
        let plain = Data(output)
        guard crc32(plain) == member.crc32 else { return nil }
        return plain
    }

    private static let crcTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = (value >> 1) ^ (value & 1 == 1 ? 0xedb88320 : 0) }
        return value
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc = UInt32.max
        for byte in data {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xff)] ^ (crc >> 8)
        }
        return crc ^ UInt32.max
    }

    static func validateSQLite(at url: URL) throws {
        let size = UInt64(max(0, (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0))
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let header = try handle.read(upToCount: 100), header.count == 100,
              validateSQLiteHeader(header, fileSize: size) else { throw PackError.invalidManifest }
        #if canImport(SQLite3)
        var database: OpaquePointer?
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              database != nil else {
            if database != nil { sqlite3_close(database) }
            throw PackError.invalidManifest
        }
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT count(*) FROM sqlite_master", -1, &statement, nil) == SQLITE_OK else {
            throw PackError.invalidManifest
        }
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        guard result == SQLITE_ROW || result == SQLITE_DONE else { throw PackError.invalidManifest }
        #endif
    }

    static func validateSQLiteHeader(_ header: Data, fileSize: UInt64) -> Bool {
        guard header.count >= 100, fileSize > 0 else { return false }
        let magic: [UInt8] = [0x53, 0x51, 0x4c, 0x69, 0x74, 0x65, 0x20,
                              0x66, 0x6f, 0x72, 0x6d, 0x61, 0x74, 0x20, 0x33, 0x00]
        guard header.prefix(16).elementsEqual(magic) else { return false }
        let base = header.startIndex
        let rawPageSize = Int(header[base + 16]) << 8 | Int(header[base + 17])
        let pageSize = rawPageSize == 1 ? 65_536 : rawPageSize
        guard pageSize >= 512, pageSize <= 32_768 || pageSize == 65_536,
              pageSize & (pageSize - 1) == 0,
              fileSize % UInt64(pageSize) == 0,
              header[base + 18] == 1 || header[base + 18] == 2,
              header[base + 19] == 1 || header[base + 19] == 2 else { return false }
        return true
    }
}

struct InstalledRegionPack: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var revision: String
    var coverage: RegionPackManifest.Coverage
    var installedAt: Date
    var bytes: Int64
    var catalogSourceID: String? = nil
}

struct MapRepository: Codable, Equatable, Identifiable {
    let name: String
    let catalogURL: URL
    let isOfficial: Bool
    var id: String { catalogURL.absoluteString }

    init(name: String, url: String, isOfficial: Bool = false) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw MapRepositoryError.missingName }
        guard let catalogURL = Self.normalizedCatalogURL(url) else { throw MapRepositoryError.invalidURL }
        self.name = name
        self.catalogURL = catalogURL
        self.isOfficial = isOfficial
    }

    static func normalizedCatalogURL(_ input: String) -> URL? {
        let input = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: input),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.fragment == nil else { return nil }
        components.scheme = "https"
        components.host = host.lowercased()
        if components.port == 443 { components.port = nil }
        return components.url
    }
}

enum MapRepositoryError: LocalizedError {
    case missingName, invalidURL, duplicate

    var errorDescription: String? {
        switch self {
        case .missingName: "Enter a repository name."
        case .invalidURL: "Enter an HTTPS catalog URL without credentials or a fragment."
        case .duplicate: "This repository has already been added."
        }
    }
}

#if !TRAILMAP_PORTABLE_CORE
@MainActor
final class MapRepositoryPreferences: ObservableObject {
    static let shared = MapRepositoryPreferences()
    private static let defaultsKey = "TrailMapCustomMapRepositories"

    /// Built-in repositories in Info.plist order. They are process configuration,
    /// never rows in the custom-repository defaults payload.
    let officials: [MapRepository]
    /// First/default built-in repository retained for callers written before
    /// multi-repository support. New presentation code should use `officials`.
    var official: MapRepository? { officials.first }
    @Published private(set) var custom: [MapRepository] = []
    var repositories: [MapRepository] { officials + custom }
    private let defaults: UserDefaults?

    init(defaults: UserDefaults? = .standard,
         officialRepositories configuredOfficials: [MapRepository] = OnlinePackCatalogSource.officialRepositories) {
        self.defaults = defaults
        var seen = Set<String>()
        officials = configuredOfficials.compactMap { candidate in
            // Rebuild injected entries through the same normalization path as a
            // custom URL. This keeps the first occurrence authoritative and makes
            // a test/host fixture unable to smuggle in an unmarked custom row.
            guard let repository = try? MapRepository(name: candidate.name,
                                                      url: candidate.catalogURL.absoluteString,
                                                      isOfficial: true),
                  seen.insert(repository.id).inserted else { return nil }
            return repository
        }
        guard let data = defaults?.data(forKey: Self.defaultsKey),
              let saved = try? JSONDecoder().decode([MapRepository].self, from: data) else { return }
        custom = saved.compactMap { record in
            guard !record.isOfficial,
                  let repository = try? MapRepository(name: record.name, url: record.id),
                  seen.insert(repository.id).inserted else { return nil }
            return repository
        }
    }

    /// Backwards-compatible single-official initializer used by existing host
    /// tests and fixtures. Shipping preferences use the array-based initializer.
    convenience init(defaults: UserDefaults? = .standard, officialURL: URL?) {
        var officials: [MapRepository] = []
        if let officialURL,
           let repository = try? MapRepository(name: OnlinePackCatalogSource.defaultOfficialRepositoryName,
                                               url: officialURL.absoluteString,
                                               isOfficial: true) {
            officials = [repository]
        }
        self.init(defaults: defaults, officialRepositories: officials)
    }

    func add(name: String, url: String) throws {
        let repository = try MapRepository(name: name, url: url)
        guard !repositories.contains(where: { $0.id == repository.id }) else { throw MapRepositoryError.duplicate }
        custom.append(repository)
        save()
    }

    func remove(_ repository: MapRepository) {
        guard !repository.isOfficial,
              !officials.contains(where: { $0.id == repository.id }) else { return }
        custom.removeAll { $0.id == repository.id }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(custom) { defaults?.set(data, forKey: Self.defaultsKey) }
    }
}
#endif

/// Read-only physical location of an installed pack. Byte enumeration lives in
/// the storage snapshot; this type prevents callers from reconstructing the
/// pack-store root or repeating a second directory layout.
struct InstalledPackResourceInventory: Equatable {
    var regionID: String
    var name: String
    var revision: String
    var directory: URL
}

struct RouteIndexDescriptor: Codable, Equatable {
    let url: URL
    let schemaVersion: Int

    fileprivate var hasValidCatalogFields: Bool {
        guard schemaVersion > 0, url.baseURL == nil,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return components.scheme?.lowercased() == "https" && components.host?.isEmpty == false &&
            components.user == nil && components.password == nil && components.fragment == nil
    }
}

/// One region pack advertised by the versioned online catalog. `id` mirrors
/// `regionID` so catalog rows and installed packs share one identity.
struct OnlineRegionPack: Codable, Equatable, Identifiable {
    let regionID: String
    let name: String
    let revision: String
    /// Ordered list of source revisions this revision supersedes. Entries are
    /// opaque strings matched literally, never compared lexicographically.
    let replaces: [String]?
    let bytes: Int64
    let sha256: String
    let downloadURL: URL
    var generationDate: String? = nil
    var packKind: MapPackKind? = nil
    /// Phase 1 does not fetch indexes. An unknown positive schema is an
    /// unusable index descriptor, not a reason to reject installing the pack.
    var routeIndex: RouteIndexDescriptor? = nil

    var id: String { regionID }
    var effectivePackKind: MapPackKind { packKind ?? .standard }
}

/// Latest-only catalog document served over HTTPS (schemaVersion 1).
struct OnlineRegionPackCatalog: Decodable, Equatable {
    let schemaVersion: Int
    let packs: [OnlineRegionPack]
}

/// Row/install state for one catalog entry against the single effective
/// revision (installed pack revision, else bundled registry revision).
enum OnlinePackInstallState: Equatable {
    case installed, update, differentRevision, download
}

extension OnlineRegionPack {
    fileprivate var hasValidCatalogFields: Bool {
        regionID.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil &&
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !revision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        (22...1_073_741_824).contains(bytes) &&
        sha256.range(of: "^[A-Fa-f0-9]{64}$", options: .regularExpression) != nil &&
        downloadURL.scheme?.lowercased() == "https" && downloadURL.host?.isEmpty == false &&
        (routeIndex?.hasValidCatalogFields ?? true)
    }

    /// `nil` effective revision means nothing provides this region yet.
    /// An equal revision is already satisfied; an explicitly `replaces`-listed
    /// revision may update; any other revision is a conflict.
    func installState(effectiveRevision: String?) -> OnlinePackInstallState {
        guard let effectiveRevision else { return .download }
        if effectiveRevision == revision { return .installed }
        return replaces?.contains(effectiveRevision) == true ? .update : .differentRevision
    }

    /// Equal region/revision is a duplicate even across repositories. An
    /// update also needs the existing source's consent: a declared replacement
    /// alone is not authority to overwrite another repository's pack.
    func installState(effectiveRevision: String?, catalogSourceID: String?,
                      repository: MapRepository?) -> OnlinePackInstallState {
        let state = installState(effectiveRevision: effectiveRevision)
        guard state == .update, let repository else { return state }
        if let catalogSourceID {
            return catalogSourceID == repository.id ? .update : .differentRevision
        }
        return repository.isOfficial ? .update : .differentRevision
    }
}

enum OnlinePackCatalogError: LocalizedError {
    case notConfigured
    case unavailable
    case fetchFailed
    case invalidCatalog
    case integrity

    var errorDescription: String? {
        switch self {
        case .notConfigured, .unavailable:
            return "Online map packs aren't available yet."
        case .fetchFailed:
            return "Couldn't check for online map packs. Check your connection, or import a .trailmappack file from Files."
        case .invalidCatalog:
            return "The online map pack list couldn't be read. You can still import a .trailmappack file from Files."
        case .integrity:
            return "A downloaded map pack didn't match its published checksum. Try again later, or import a .trailmappack file from Files."
        }
    }
}

extension OnlineRegionPackCatalog {
    /// Decodes a schema-1 catalog document and rejects duplicate IDs, bad
    /// region IDs or digests, out-of-range sizes, and non-HTTPS download links.
    static func decode(_ data: Data) throws -> OnlineRegionPackCatalog {
        let catalog: OnlineRegionPackCatalog
        do {
            catalog = try JSONDecoder().decode(OnlineRegionPackCatalog.self, from: data)
        } catch {
            throw OnlinePackCatalogError.invalidCatalog
        }
        guard catalog.schemaVersion == 1 else { throw OnlinePackCatalogError.invalidCatalog }
        var seen = Set<String>()
        for pack in catalog.packs {
            guard seen.insert(pack.regionID).inserted, pack.hasValidCatalogFields else {
                throw OnlinePackCatalogError.invalidCatalog
            }
        }
        return catalog
    }
}

/// Concurrent per-repository catalog loading. A failure is part of that
/// repository's result, never a failure of the whole group, and completions are
/// yielded as they arrive so one slow or missing endpoint cannot serialize the
/// UI behind it.
enum MapRepositoryCatalogAggregator {
    typealias CatalogResult = Result<OnlineRegionPackCatalog, Error>
    typealias Fetch = @Sendable (URL) async throws -> OnlineRegionPackCatalog
    /// UI state is MainActor-owned. The aggregator invokes this once per
    /// completion rather than waiting to publish one aggregate snapshot.
    typealias Update = @MainActor (MapRepository, CatalogResult) -> Void
    private typealias Completion = (repository: MapRepository, result: CatalogResult)

    static func load(repositories: [MapRepository],
                     fetch: @escaping Fetch,
                     update: @escaping Update) async {
        await withTaskGroup(of: Completion.self) { group in
            for repository in repositories {
                group.addTask {
                    let result: CatalogResult
                    do {
                        result = .success(try await fetch(repository.catalogURL))
                    } catch {
                        result = .failure(error)
                    }
                    return Completion(repository: repository, result: result)
                }
            }
            for await completion in group {
                if Task.isCancelled { break }
                await update(completion.repository, completion.result)
            }
        }
    }
}

/// Platform-neutral presentation model for Offline maps' unified catalog list.
/// Keeping row identity, filtering, deterministic ordering, and compact
/// repository status grouping out of SwiftUI makes the multi-repository edge
/// cases directly testable on a host while the view remains a thin renderer.
struct OfflineMapsCatalogPresentation: Equatable {
    struct Row: Equatable, Identifiable {
        let pack: OnlineRegionPack
        let repository: MapRepository
        /// Order in the currently configured repository list. This is a final
        /// tie-breaker so equal names/region IDs never depend on network
        /// completion order or dictionary iteration order.
        let repositoryOrder: Int
        /// Order in the repository's own catalog document.
        let catalogOrder: Int

        /// The install source is part of row identity. Duplicate region IDs in
        /// different repositories therefore remain distinct rows and actions.
        var id: String { repository.id + "\u{0}" + pack.regionID }

        var accessibilityIdentifier: String {
            "offlineMaps.packRow.\(pack.regionID).\(Self.accessibilityToken(repository.id))"
        }

        var installActionAccessibilityIdentifier: String {
            "offlineMaps.installAction.\(pack.regionID).\(Self.accessibilityToken(repository.id))"
        }

        var cancelActionAccessibilityIdentifier: String {
            "offlineMaps.cancelAction.\(pack.regionID).\(Self.accessibilityToken(repository.id))"
        }

        /// Stable, platform-independent token used only to keep accessibility
        /// identifiers compact. It is not a security or integrity hash.
        static func accessibilityToken(_ repositoryID: String) -> String {
            var hash: UInt64 = 14_695_981_039_346_656_037
            for byte in repositoryID.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 1_099_511_628_211
            }
            return String(hash, radix: 16)
        }
    }

    /// Failures with the same user-facing message are coalesced into one
    /// compact status group while retaining every affected repository in
    /// deterministic repository order.
    struct RepositoryFailureGroup: Equatable, Identifiable {
        let message: String
        var repositories: [MapRepository]

        var id: String {
            message + "\u{0}" + repositories.map(\.id).joined(separator: "\u{1}")
        }

        var repositoryNames: [String] { repositories.map(\.name) }
    }

    let visibleRepositories: [MapRepository]
    let rows: [Row]
    let loadingRepositories: [MapRepository]
    let failureGroups: [RepositoryFailureGroup]
    /// Number of visible repositories whose catalogs loaded successfully.
    let successfulCatalogCount: Int
    /// Number of packs in successful visible catalogs before search filtering.
    let publishedPackCount: Int
    let searchQuery: String

    var hasSearch: Bool { !searchQuery.isEmpty }

    /// A global "none published" statement is accurate only when every visible
    /// repository has finished successfully and none published a pack. While a
    /// catalog is loading or unavailable, its contents are unknown and the
    /// compact status row is the truthful state.
    var showsNoPublishedPacks: Bool {
        successfulCatalogCount > 0 && publishedPackCount == 0 &&
            loadingRepositories.isEmpty && failureGroups.isEmpty
    }

    /// Search feedback describes the currently loaded rows. Suppress it during
    /// an in-flight catalog load so a transient partial list does not look like
    /// a definitive no-match result.
    var showsNoMatches: Bool {
        hasSearch && publishedPackCount > 0 && rows.isEmpty && loadingRepositories.isEmpty
    }

    static func make(repositories: [MapRepository],
                     selectedRepositoryID: String?,
                     search: String,
                     catalogResults: [String: MapRepositoryCatalogAggregator.CatalogResult]) -> OfflineMapsCatalogPresentation {
        let visible = visibleRepositories(repositories: repositories, selectedRepositoryID: selectedRepositoryID)
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        var rows: [Row] = []
        var loading: [MapRepository] = []
        var failures: [(repository: MapRepository, message: String)] = []
        var successfulCatalogCount = 0
        var publishedPackCount = 0

        for (repositoryOrder, repository) in visible.enumerated() {
            guard let result = catalogResults[repository.id] else {
                loading.append(repository)
                continue
            }
            switch result {
            case .success(let catalog):
                successfulCatalogCount += 1
                publishedPackCount += catalog.packs.count
                for (catalogOrder, pack) in catalog.packs.enumerated() where matches(pack, query: query) {
                    rows.append(Row(pack: pack, repository: repository,
                                    repositoryOrder: repositoryOrder, catalogOrder: catalogOrder))
                }
            case .failure(let error):
                failures.append((repository: repository, message: error.localizedDescription))
            }
        }

        rows.sort(by: rowIsOrderedBefore)
        return OfflineMapsCatalogPresentation(
            visibleRepositories: visible,
            rows: rows,
            loadingRepositories: loading,
            failureGroups: groupedFailures(failures),
            successfulCatalogCount: successfulCatalogCount,
            publishedPackCount: publishedPackCount,
            searchQuery: query
        )
    }

    /// A selected repository that no longer exists falls back to showing all
    /// repositories rather than an empty list.
    static func visibleRepositories(repositories: [MapRepository], selectedRepositoryID: String?) -> [MapRepository] {
        if let selectedRepositoryID, repositories.contains(where: { $0.id == selectedRepositoryID }) {
            return repositories.filter { $0.id == selectedRepositoryID }
        }
        return repositories
    }

    private static func matches(_ pack: OnlineRegionPack, query: String) -> Bool {
        guard !query.isEmpty else { return true }
        return pack.name.localizedCaseInsensitiveContains(query) ||
            pack.regionID.localizedCaseInsensitiveContains(query)
    }

    private static func groupedFailures(_ failures: [(repository: MapRepository, message: String)]) -> [RepositoryFailureGroup] {
        var groups: [RepositoryFailureGroup] = []
        var indexes: [String: Int] = [:]
        for failure in failures {
            if let index = indexes[failure.message] {
                groups[index].repositories.append(failure.repository)
            } else {
                indexes[failure.message] = groups.count
                groups.append(RepositoryFailureGroup(message: failure.message, repositories: [failure.repository]))
            }
        }
        return groups
    }

    /// Total ordering independent of catalog completion and dictionary order.
    /// Display names sort case-insensitively; exact ties fall through to the
    /// region, configured repository priority, revision, catalog order, and
    /// finally the composite identity. The final tie cannot be equal for two
    /// distinct valid rows because one catalog cannot contain duplicate IDs.
    private static func rowIsOrderedBefore(_ lhs: Row, _ rhs: Row) -> Bool {
        let localizedNameOrder = lhs.pack.name.localizedCaseInsensitiveCompare(rhs.pack.name)
        if localizedNameOrder != .orderedSame { return localizedNameOrder == .orderedAscending }
        let lhsFoldedName = lhs.pack.name.lowercased()
        let rhsFoldedName = rhs.pack.name.lowercased()
        if lhsFoldedName != rhsFoldedName { return lhsFoldedName < rhsFoldedName }
        if lhs.pack.name != rhs.pack.name { return lhs.pack.name < rhs.pack.name }
        if lhs.pack.regionID != rhs.pack.regionID { return lhs.pack.regionID < rhs.pack.regionID }
        if lhs.repositoryOrder != rhs.repositoryOrder { return lhs.repositoryOrder < rhs.repositoryOrder }
        if lhs.repository.id != rhs.repository.id { return lhs.repository.id < rhs.repository.id }
        if lhs.pack.revision != rhs.pack.revision { return lhs.pack.revision < rhs.pack.revision }
        if lhs.catalogOrder != rhs.catalogOrder { return lhs.catalogOrder < rhs.catalogOrder }
        return lhs.id < rhs.id
    }
}

/// Ordered built-in repository definition before URL validation. The values
/// are bundle configuration, not user-editable persistence.
struct BundledMapRepositoryDefinition: Equatable {
    let name: String
    let catalogURL: String
}

/// Resolves the built-in catalog endpoints. Shipping builds only ever use HTTPS
/// URLs bundled in Info.plist; DEBUG builds additionally honor a
/// `-qa-pack-catalog-url <url>` launch argument for QA fixtures.
///
/// Info.plist repository contract, version 1:
/// - `TrailMapPackCatalogRepositoriesVersion` is integer `1`.
/// - `TrailMapPackCatalogRepositories` is an ordered array of dictionaries with
///   non-empty string `name` and `catalogURL` entries. Unknown fields are
///   ignored so future producers can extend an entry without breaking this app.
/// - When a version-1 array is present it is authoritative, including when it
///   is empty. Each entry is normalized as HTTPS; malformed entries and later
///   normalized duplicates are skipped.
/// - `TrailMapPackCatalogURL` remains the backwards-compatible single-catalog
///   key for pre-multi-repository app versions and is the fallback when the
///   versioned array is absent, malformed, or has an unsupported version. Keep
///   it identical to the first array entry in shipping bundles.
enum OnlinePackCatalogSource {
    static let infoDictionaryKey = "TrailMapPackCatalogURL"
    static let repositoriesInfoDictionaryKey = "TrailMapPackCatalogRepositories"
    static let repositoriesVersionInfoDictionaryKey = "TrailMapPackCatalogRepositoriesVersion"
    static let supportedRepositoriesVersion = 1
    static let defaultOfficialRepositoryName = "TrailMap Official"

    /// First/default official catalog retained for source compatibility with
    /// the single-repository implementation.
    static var catalogURL: URL? {
        officialRepositories.first?.catalogURL
    }

    /// All valid built-in repositories in configured order. DEBUG QA overrides
    /// deliberately model one official catalog so existing catalog fixtures do
    /// not have to enumerate unrelated production endpoints.
    static var officialRepositories: [MapRepository] {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let flag = arguments.firstIndex(of: "-qa-pack-catalog-url"),
           arguments.indices.contains(flag + 1),
           let url = MapRepository.normalizedCatalogURL(arguments[flag + 1]),
           let repository = try? MapRepository(name: defaultOfficialRepositoryName,
                                               url: url.absoluteString,
                                               isOfficial: true) {
            return [repository]
        }
        #endif
        let definitions = repositoryDefinitions(
            repositoriesValue: Bundle.main.object(forInfoDictionaryKey: repositoriesInfoDictionaryKey),
            versionValue: Bundle.main.object(forInfoDictionaryKey: repositoriesVersionInfoDictionaryKey),
            legacyCatalogURLValue: Bundle.main.object(forInfoDictionaryKey: infoDictionaryKey)
        )
        return makeOfficialRepositories(from: definitions)
    }

    /// Convert plist-shaped values into ordered definitions. This helper is
    /// deliberately separate from Bundle so host smoke tests exercise the exact
    /// compatibility and malformed-input contract without an app bundle.
    static func repositoryDefinitions(repositoriesValue: Any?, versionValue: Any?,
                                      legacyCatalogURLValue: Any?) -> [BundledMapRepositoryDefinition] {
        if integerValue(versionValue) == supportedRepositoriesVersion,
           let entries = arrayValue(repositoriesValue) {
            return entries.compactMap { entry in
                guard let record = dictionaryValue(entry),
                      let name = record["name"] as? String,
                      let catalogURL = record["catalogURL"] as? String else { return nil }
                return BundledMapRepositoryDefinition(name: name, catalogURL: catalogURL)
            }
        }
        guard let legacyCatalogURL = legacyCatalogURLValue as? String else { return [] }
        return [BundledMapRepositoryDefinition(name: defaultOfficialRepositoryName,
                                               catalogURL: legacyCatalogURL)]
    }

    /// Validate, normalize, mark official, and deduplicate configured entries.
    /// First occurrence wins, preserving the bundle's presentation priority.
    static func makeOfficialRepositories(from definitions: [BundledMapRepositoryDefinition]) -> [MapRepository] {
        var seen = Set<String>()
        return definitions.compactMap { definition in
            guard let repository = try? MapRepository(name: definition.name,
                                                      url: definition.catalogURL,
                                                      isOfficial: true),
                  seen.insert(repository.id).inserted else { return nil }
            return repository
        }
    }

    private static func arrayValue(_ value: Any?) -> [Any]? {
        if let array = value as? [Any] { return array }
        guard let array = value as? NSArray else { return nil }
        return array as? [Any]
    }

    private static func dictionaryValue(_ value: Any) -> [String: Any]? {
        if let dictionary = value as? [String: Any] { return dictionary }
        guard let dictionary = value as? NSDictionary else { return nil }
        return dictionary as? [String: Any]
    }

    private static func integerValue(_ value: Any?) -> Int? {
        // Darwin bridging lets an integer NSNumber satisfy `is Bool` (and a
        // Boolean satisfy `is Int`), so the type check must ask CoreFoundation
        // what the number actually is rather than what it can cast to.
        guard let number = value as? NSNumber else { return nil }
        #if canImport(CoreFoundation)
        guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        #else
        guard !(value is Bool) else { return nil }
        #endif
        return Int(number.stringValue)
    }
}

#if !TRAILMAP_PORTABLE_CORE
/// Ephemeral-session catalog fetch and verified archive download. This legacy
/// one-shot path has no resume data, so completion requires HTTP 200 on an
/// HTTPS final URL; a 404 means the catalog is not published.
enum OnlineRegionPackCatalogClient {
    /// Network failures surface as `.fetchFailed`; a malformed or invalid
    /// document surfaces as `.invalidCatalog`.
    static func fetchCatalog(from url: URL) async throws -> OnlineRegionPackCatalog {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(from: url)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
            throw OnlinePackCatalogError.fetchFailed
        }
        try requireHTTPSOK(response)
        return try OnlineRegionPackCatalog.decode(data)
    }

    /// Fetches raw catalog bytes for repository route search only. Use
    /// `OnlineRegionPackCatalog.decode(_:)` on these bytes to authorize installs.
    static func fetchCatalogData(from url: URL) async throws -> Data {
        try await RepositoryRouteSearchURLSessionTransport().fetchArtifact(
            url: url, maximumBytes: RepositoryRouteSearchLimits.catalogMaximumBytes
        )
    }

    /// Downloads `pack` into `directory` and returns the verified archive URL.
    /// The caller owns the returned file and must delete it when finished.
    /// `progress` receives the cumulative byte count as data arrives; it may be
    /// called from a delegate queue and must be safe for that context.
    static func download(_ pack: OnlineRegionPack, to directory: URL,
                         progress: (@Sendable (Int64) -> Void)? = nil,
                         verificationStarted: (@Sendable () -> Void)? = nil) async throws -> URL {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let delegate = ArchiveDownloadDelegate(expectedBytes: pack.bytes)
        delegate.onProgress = progress
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var temporary: URL?
        do {
            let task = session.downloadTask(with: pack.downloadURL)
            let downloaded: URL = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    delegate.continuation = continuation
                    task.resume()
                }
            } onCancel: {
                task.cancel()
            }
            temporary = downloaded
            try requireHTTPSOK(delegate.response)
            let size = try fileManager.attributesOfItem(atPath: downloaded.path)[.size] as? NSNumber
            guard size?.int64Value == pack.bytes else { throw OnlinePackCatalogError.integrity }
            verificationStarted?()
            let digestTask = Task.detached(priority: .utility) {
                try OfflinePackStore.sha256(of: downloaded)
            }
            let digest = try await withTaskCancellationHandler {
                try await digestTask.value
            } onCancel: {
                digestTask.cancel()
            }
            try Task.checkCancellation()
            guard digest == pack.sha256.lowercased() else { throw OnlinePackCatalogError.integrity }
            let destination = directory.appendingPathComponent(
                "\(pack.regionID)-\(UUID().uuidString).trailmappack")
            try fileManager.moveItem(at: downloaded, to: destination)
            temporary = destination
            return destination
        } catch {
            if let temporary { try? fileManager.removeItem(at: temporary) }
            throw error
        }
    }

    private static func requireHTTPSOK(_ response: URLResponse?) throws {
        guard let http = response as? HTTPURLResponse else { throw OnlinePackCatalogError.fetchFailed }
        if http.statusCode == 404 { throw OnlinePackCatalogError.unavailable }
        guard http.statusCode == 200, response?.url?.scheme?.lowercased() == "https" else {
            throw OnlinePackCatalogError.fetchFailed
        }
    }
}

/// Delegate backing `OnlineRegionPackCatalogClient.download`. URLSession only
/// reports download progress through a delegate; the continuation bridges the
/// completion back into async/await. The downloaded file is moved out of the
/// transient delegate location synchronously, as the system deletes it when
/// `didFinishDownloadingTo` returns.
private final class ArchiveDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let expectedBytes: Int64
    var onProgress: (@Sendable (Int64) -> Void)?
    var continuation: CheckedContinuation<URL, Error>?
    private(set) var response: URLResponse?
    private var movedFile: URL?
    private var moveError: Error?
    private var exceededByteCap = false

    init(expectedBytes: Int64) { self.expectedBytes = expectedBytes }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        if PackTransferByteBudget.exceeds(totalBytesWritten: totalBytesWritten, expectedBytes: expectedBytes) {
            exceededByteCap = true
            downloadTask.cancel()
            return
        }
        onProgress?(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        let stable = FileManager.default.temporaryDirectory
            .appendingPathComponent("TrailMapDownload-\(UUID().uuidString)")
        do {
            try FileManager.default.moveItem(at: location, to: stable)
            movedFile = stable
        } catch {
            moveError = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: (any Error)?) {
        response = task.response
        defer { continuation = nil }
        if exceededByteCap {
            if let movedFile { try? FileManager.default.removeItem(at: movedFile) }
            continuation?.resume(throwing: OnlinePackCatalogError.integrity)
        } else if let error {
            if let movedFile { try? FileManager.default.removeItem(at: movedFile) }
            continuation?.resume(throwing: error)
        } else if let moveError {
            continuation?.resume(throwing: moveError)
        } else if let movedFile {
            continuation?.resume(returning: movedFile)
        } else {
            continuation?.resume(throwing: OnlinePackCatalogError.fetchFailed)
        }
    }
}
#endif

enum PackError: LocalizedError {
    case invalidManifest, path, size, checksum, duplicate, conflict, rollback, storage, transferInterrupted, transferResponse

    var errorDescription: String? {
        switch self {
        case .invalidManifest: "This map pack manifest is not supported."
        case .path: "The map pack contains an invalid file path."
        case .size: "A map pack file is incomplete."
        case .checksum: "A map pack file failed its integrity check."
        case .duplicate: "This region and revision are already installed."
        case .conflict: "A different revision of this region is already installed."
        case .rollback: "The update failed and the previous version could not be restored. A backup copy was kept on this device."
        case .storage: "There isn't enough free storage for this map pack. Free up some space and try again."
        case .transferInterrupted: "The map pack download was interrupted. Try downloading it again."
        case .transferResponse: "The server didn't return a complete map pack over HTTPS. Try downloading it again."
        }
    }
}

/// One in-flight or failed catalog transfer surfaced in Library. `id` is the
/// lowercased region ID so catalog rows, tasks, and Library rows share it.
struct MapPackTransfer: Identifiable {
    enum Phase {
        case downloading, verifying, installing
    }

    let id: String
    let name: String
    let isUpdate: Bool
    let bytesExpected: Int64
    var phase: Phase = .downloading
    var bytesReceived: Int64 = 0
    var error: String? = nil

    /// 0…1 while bytes are arriving; verification and install are short
    /// indeterminate phases at the end of every transfer.
    var progress: Double {
        guard bytesExpected > 0 else { return 0 }
        return min(1, max(0, Double(bytesReceived) / Double(bytesExpected)))
    }

    var statusText: String {
        if let error { return error }
        let verb = isUpdate ? "Updating" : "Downloading"
        switch phase {
        case .downloading: return "\(verb) — \(Int((progress * 100).rounded()))%"
        case .verifying: return "Verifying…"
        case .installing: return "Installing…"
        }
    }
}

/// The job is written before the URLSession task can run. A regular file at the
/// derived archive URL is the durable marker that the HTTPS response was staged.
struct PackTransferJob: Codable {
    static let maximumAttempts = 2

    let requestID: UUID
    let pack: OnlineRegionPack
    let repository: MapRepository
    let isUpdate: Bool
    let priorInstall: InstalledRegionPack?
    let priorRevision: String?
    var attempts = 0
    var resumeData: Data? = nil
    var usedResumeData: Bool? = nil
    var error: String? = nil

    var regionKey: String { pack.regionID.lowercased() }
    var row: MapPackTransfer {
        MapPackTransfer(id: regionKey, name: pack.name, isUpdate: isUpdate,
                        bytesExpected: pack.bytes, error: error)
    }

    func recovery(after error: Error?, response: URLResponse?) -> (retry: PackTransferJob?, resumeData: Data?) {
        guard let failure = error as NSError?, failure.domain == NSURLErrorDomain else { return (nil, nil) }
        if let response,
           !PackTransferResponsePolicy.accepts(response: response, usedResumeData: usedResumeData == true) {
            return (nil, nil)
        }
        // Deliberately narrow URL Loading System allowlist: cancellation,
        // TLS failures, invalid responses and other errors need user action.
        switch failure.code {
        case URLError.Code.networkConnectionLost.rawValue, URLError.Code.timedOut.rawValue,
             URLError.Code.notConnectedToInternet.rawValue:
            break
        default:
            return (nil, nil)
        }
#if TRAILMAP_PORTABLE_CORE
        let resumeDataKey = "NSURLSessionDownloadTaskResumeData"
#else
        let resumeDataKey = NSURLSessionDownloadTaskResumeData
#endif
        let data = usedResumeData == true ? nil : failure.userInfo[resumeDataKey] as? Data
        guard attempts < Self.maximumAttempts else { return (nil, data) }
        var retry = self
        retry.resumeData = data
        return (retry, data)
    }
}

/// One install at a time, independently of the transfer ledger. Paths are
/// derived from typed/validated components, not arbitrary journal strings.
struct PackInstallIntent: Codable {
    let transactionID: UUID
    let previous: InstalledRegionPack?
    let replacement: InstalledRegionPack

    var backupName: String { ".pack-backup-\(transactionID.uuidString)" }
}

#if !TRAILMAP_PORTABLE_CORE
/// The delegate queue is OperationQueue.main. Staging cannot be handed to an
/// async Task: URLSession deletes its temporary URL as soon as this call returns.
private final class PackSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    @MainActor weak var store: OfflinePackStore?

    @MainActor init(store: OfflinePackStore) { self.store = store }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        MainActor.assumeIsolated { store?.received(totalBytesWritten, for: downloadTask) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        MainActor.assumeIsolated { store?.stageDownload(downloadTask, at: location) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated { store?.completed(task, error: error) }
    }

    #if canImport(UIKit)
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated { store?.finishedBackgroundEvents() }
    }
    #endif
}

#if canImport(UIKit)
@MainActor
final class PackTransferApplicationDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == OfflinePackStore.backgroundSessionIdentifier else {
            completionHandler()
            return
        }
        OfflinePackStore.shared.handleBackgroundEvents(completionHandler)
    }
}
#endif

@MainActor
final class OfflinePackStore: ObservableObject {
    static let shared = OfflinePackStore()
    static let backgroundSessionIdentifier = "com.trailmap.offline-packs"

    @Published private(set) var packs: [InstalledRegionPack] = []
    @Published var message: String?
    @Published private(set) var transfers: [MapPackTransfer] = []
    private var jobs: [PackTransferJob] = []
    private var downloadTasks: [UUID: URLSessionDownloadTask] = [:]
    private var verificationTasks: [UUID: Task<Void, Never>] = [:]
    private var session: URLSession?
    private var enumerating = false
    private var reconciled = false
    private var ledgerAvailable = true
    #if canImport(UIKit)
    private var activeObserver: NSObjectProtocol?
    private var protectedDataObserver: NSObjectProtocol?
    private var backgroundHandlers: [() -> Void] = []
    private var backgroundEventsAlreadyFinished = false
    #endif

    private let fileManager = FileManager.default
    private var root: URL
    private let hasIsolatedRoot: Bool
    lazy private(set) var repositoryPreferences = hasIsolatedRoot
        ? MapRepositoryPreferences(defaults: nil) : MapRepositoryPreferences.shared
    private var indexURL: URL { root.appendingPathComponent("packs.json") }
    private var stageURL: URL { root.appendingPathComponent(".staging", isDirectory: true) }
    private var installIntentURL: URL { root.appendingPathComponent(".install-intent.json") }
    private var packIndexAvailable = false
    private var transferURL: URL { root.appendingPathComponent(".transfers", isDirectory: true) }
    private var ledgerURL: URL { transferURL.appendingPathComponent("jobs.json") }

    private convenience init() { self.init(rootOverride: nil) }

    convenience init(root rootOverride: URL) { self.init(rootOverride: rootOverride) }

    private init(rootOverride: URL?) {
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root = rootOverride ?? support.appendingPathComponent("TrailMap/Packs", isDirectory: true)
        hasIsolatedRoot = rootOverride != nil
        try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? root.setResourceValues(values)
        loadPackIndex()
        openLedger()
        if hasIsolatedRoot && jobs.contains(where: { $0.error == nil }) {
            Task { @MainActor [weak self] in self?.connectTransferSession() }
        }
        #if canImport(UIKit)
        if !hasIsolatedRoot {
            activeObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.foregroundTransferWork()
                }
            }
            protectedDataObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.foregroundTransferWork()
                }
            }
            // A background relaunch may provide its completion handler before
            // this next turn; use the same session in either ordering.
            Task { @MainActor [weak self] in self?.connectTransferSession() }
        }
        #endif
    }

    deinit {
        if hasIsolatedRoot { session?.invalidateAndCancel() }
        #if canImport(UIKit)
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        if let protectedDataObserver { NotificationCenter.default.removeObserver(protectedDataObserver) }
        #endif
    }

    func catalogState(for pack: OnlineRegionPack, from repository: MapRepository?) -> OnlinePackInstallState {
        let matches = packs.filter { $0.id == pack.regionID }
        let installed = matches.first
        let effectiveRevision = installed?.revision ?? RegionMapRegistry.source(for: pack.regionID)?.revision
        if repository != nil {
            // Never replace bytes whose source cannot be recovered from the
            // index (including a case alias on case-insensitive devices).
            let destination = root.appendingPathComponent(pack.regionID, isDirectory: true)
            let hasUntrackedDestination = installed == nil && fileManager.fileExists(atPath: destination.path)
            let hasCaseAlias = packs.contains { $0.id != pack.regionID && $0.id.lowercased() == pack.regionID.lowercased() }
            if matches.count > 1 || hasUntrackedDestination || hasCaseAlias {
                return effectiveRevision == pack.revision ? .installed : .differentRevision
            }
        }
        return pack.installState(effectiveRevision: effectiveRevision, catalogSourceID: installed?.catalogSourceID,
                                 repository: repository)
    }

    /// Installs a `.trailmappack` archive. When `expectedPack` is supplied by
    /// the online catalog, the archive manifest must match its region and
    /// revision exactly before any destination mutation.
    ///
    /// MainActor latency note: archive extraction, per-artifact hashing, and
    /// structural container validation are synchronous in this transaction so
    /// staging, rollback, and index publication remain one serial main-actor
    /// state machine. The whole-archive transfer hash already runs in a
    /// detached worker before this point. Moving the remaining payload work
    /// off MainActor is intentionally deferred: it needs a separate install
    /// worker/actor plus an explicit "validated, awaiting commit" journal state
    /// so a worker cannot race cancellation, removal, or a second install.
    func install(from url: URL, expectedPack: OnlineRegionPack? = nil, repository: MapRepository? = nil) throws {
        guard repository == nil || expectedPack != nil else { throw PackError.invalidManifest }
        try ensurePackIndexAvailable()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        try Self.requireFreeSpace(at: root, bytes: 0)
        try checkDirectoryPath(stageURL)
        if fileManager.fileExists(atPath: stageURL.path) { try fileManager.removeItem(at: stageURL) }
        try fileManager.createDirectory(at: stageURL, withIntermediateDirectories: true)
        defer {
            // On an unresolved transaction, recovery owns these bytes.
            if !hasInstallIntent { try? fileManager.removeItem(at: stageURL) }
        }

        let unpackURL = stageURL.appendingPathComponent("contents", isDirectory: true)
        try fileManager.createDirectory(at: unpackURL, withIntermediateDirectories: true)
        let archiveEntries = try LocalZipArchive.extract(url, to: unpackURL)
        let manifestURL = unpackURL.appendingPathComponent(PackArchiveInventory.manifestFilename)
        guard let manifestData = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(RegionPackManifest.self, from: manifestData),
              manifest.schemaVersion == 1,
              Self.safeRegionID(manifest.regionID),
              manifest.coverage.west < manifest.coverage.east,
              manifest.coverage.south < manifest.coverage.north else { throw PackError.invalidManifest }
        if let expectedPack {
            guard manifest.regionID == expectedPack.regionID,
                  manifest.revision == expectedPack.revision else { throw PackError.invalidManifest }
            if let generationDate = expectedPack.generationDate, generationDate != manifest.generationDate {
                throw PackError.invalidManifest
            }
            if let packKind = expectedPack.packKind, packKind != manifest.effectivePackKind {
                throw PackError.invalidManifest
            }
            // The catalog-driven state is enforced here too, not only in the
            // download UI, so duplicate or conflicting revisions cannot slip
            // through any install path.
            switch catalogState(for: expectedPack, from: repository) {
            case .installed: throw PackError.duplicate
            case .differentRevision: throw PackError.conflict
            case .download, .update: break
            }
        }
        guard !packs.contains(where: { $0.id == manifest.id && $0.revision == manifest.revision }) else { throw PackError.duplicate }

        for artifact in manifest.artifacts {
            guard artifact.filename == (artifact.filename as NSString).lastPathComponent,
                  !artifact.filename.hasPrefix("."), !artifact.filename.isEmpty,
                  !artifact.filename.contains("\\") else { throw PackError.path }
        }
        do {
            try PackArchiveInventory.validate(archiveEntries: archiveEntries,
                                              artifactFilenames: manifest.artifacts.map(\.filename))
        } catch {
            throw PackError.invalidManifest
        }

        var total: Int64 = 0
        for artifact in manifest.artifacts {
            guard artifact.filename == (artifact.filename as NSString).lastPathComponent,
                  !artifact.filename.hasPrefix("."),
                  artifact.bytes >= 0,
                  artifact.sha256.range(of: "^[A-Fa-f0-9]{64}$", options: .regularExpression) != nil else { throw PackError.path }
            if artifact.id == "includedRoutes" {
                guard !artifact.required,
                      artifact.filename == "routes.sqlite",
                      artifact.encoding == "identity",
                      artifact.schemaVersion == 2,
                      artifact.regionID == manifest.regionID,
                      artifact.catalogRevision?.isEmpty == false,
                      artifact.compatibleMapRevision == manifest.revision,
                      artifact.dependencies?.isEmpty == false else { throw PackError.invalidManifest }
                for (dependency, expected) in artifact.dependencies ?? [:] {
                    let aliases: [String]
                    switch dependency {
                    case "routing", "routingSha256": aliases = ["routing", "routingGraph"]
                    case "terrain", "elevation": aliases = ["terrain", "terrainTiles"]
                    case "elevationSha256": aliases = ["terrain"]
                    case "cartography": aliases = ["cartography"]
                    case "map", "basemap": aliases = ["map", "basemap", "baseTiles"]
                    default: aliases = [dependency]
                    }
                    guard let sibling = manifest.artifacts.first(where: { $0.id != artifact.id && aliases.contains($0.id) }) else {
                        guard dependency != "routingSha256", dependency != "elevationSha256" else { throw PackError.invalidManifest }
                        continue
                    }
                    guard expected.textValue?.lowercased() == sibling.sha256.lowercased() else { throw PackError.invalidManifest }
                }
            }
            let file = unpackURL.appendingPathComponent(artifact.filename)
            guard fileManager.fileExists(atPath: file.path) else { throw PackError.size }
            let attrs = try fileManager.attributesOfItem(atPath: file.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular,
                  (attrs[.size] as? NSNumber)?.int64Value == artifact.bytes else { throw PackError.size }
            let digest = try sha256(of: file)
            guard digest == artifact.sha256.lowercased() else { throw PackError.checksum }
            try PackPayloadStructure.validate(at: file)
            if artifact.id == "includedRoutes" {
                guard IncludedRouteCatalogLoader.validate(file, regionID: manifest.regionID,
                                                          catalogRevision: artifact.catalogRevision,
                                                          compatibleMapRevision: artifact.compatibleMapRevision) else {
                    throw PackError.invalidManifest
                }
            }
            total += artifact.bytes
        }

        guard manifest.mapSource(in: unpackURL) != nil else { throw PackError.invalidManifest }

        let destination = root.appendingPathComponent(manifest.id, isDirectory: true)
        let previous = packs.first { $0.id == manifest.id }
        try checkDirectoryPath(destination)
        guard previous != nil || !fileManager.fileExists(atPath: destination.path),
              !packs.contains(where: { $0.id != manifest.id && $0.id.lowercased() == manifest.id.lowercased() }) else {
            throw PackError.conflict
        }
        let installed = InstalledRegionPack(id: manifest.id, name: manifest.name, revision: manifest.revision,
                                            coverage: manifest.coverage, installedAt: Date(), bytes: total,
                                            catalogSourceID: repository?.id ?? previous?.catalogSourceID)
        let intent = PackInstallIntent(transactionID: UUID(), previous: previous, replacement: installed)
        let backupURL = root.appendingPathComponent(intent.backupName, isDirectory: true)
        let indexed = try readIndex()
        guard indexed.first(where: { $0.id == installed.id }) == previous else { throw PackError.conflict }
        guard !fileManager.fileExists(atPath: backupURL.path) else { throw PackError.path }
        if let previous {
            guard directory(destination, matches: previous) else { throw PackError.conflict }
        }
        try JSONEncoder().encode(intent).write(to: installIntentURL, options: .atomic)
        do {
            if previous != nil {
                try fileManager.moveItem(at: destination, to: backupURL)
            }
            try fileManager.moveItem(at: unpackURL, to: destination)
            try save(indexed.filter { $0.id != installed.id } + [installed])
        } catch {
            do {
                _ = try recoverInstall(intent, indexed: readIndex())
            } catch {
                // Reload conservatively rather than leave a registry source
                // pointing at a partially moved destination.
                loadPackIndex()
                if !packIndexAvailable { throw PackError.rollback }
            }
            throw error
        }
        IncludedRouteCatalogLoader.clearCache()
        RegionIconLookup.invalidate(regionID: installed.id)
        TahoeRouting.invalidate(for: destination)
        registerSource(for: installed)
        // Index commit is the success point. A cleanup failure leaves the
        // intent in place and is retried before any following mutation.
        _ = try? recoverInstall(intent, indexed: readIndex())
    }

    private var hasInstallIntent: Bool {
        // Treat other read failures, including protected data, as "possibly
        // pending"; never discard staging on an ambiguous journal read.
        do {
            _ = try fileManager.attributesOfItem(atPath: installIntentURL.path)
            return true
        } catch let error as CocoaError {
            return error.code != .fileReadNoSuchFile && error.code != .fileNoSuchFile
        } catch {
            return true
        }
    }

    private static func safeRegionID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 || $0 == 45
        }
    }

    private func checkDirectoryPath(_ url: URL) throws {
        do {
            let info = try fileManager.attributesOfItem(atPath: url.path)
            guard info[.type] as? FileAttributeType == .typeDirectory else { throw PackError.path }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            // A path may not have been moved into place yet.
        }
    }

    private func manifest(in directory: URL, matching pack: InstalledRegionPack) -> RegionPackManifest? {
        guard (try? checkDirectoryPath(directory)) != nil,
              let data = try? Data(contentsOf: directory.appendingPathComponent("manifest.json")),
              let manifest = try? JSONDecoder().decode(RegionPackManifest.self, from: data),
              manifest.schemaVersion == 1, manifest.id == pack.id, manifest.revision == pack.revision else { return nil }
        return manifest
    }

    private func directory(_ url: URL, matches pack: InstalledRegionPack) -> Bool {
        guard let manifest = manifest(in: url, matching: pack), manifest.mapSource(in: url) != nil else { return false }
        for artifact in manifest.artifacts {
            guard artifact.filename == (artifact.filename as NSString).lastPathComponent,
                  !artifact.filename.hasPrefix("."), !artifact.filename.isEmpty,
                  artifact.bytes >= 0 else { return false }
            let file = url.appendingPathComponent(artifact.filename)
            guard fileManager.fileExists(atPath: file.path),
                  let attrs = try? fileManager.attributesOfItem(atPath: file.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  (attrs[.size] as? NSNumber)?.int64Value == artifact.bytes else { return false }
        }
        return true
    }

    private func readIndex() throws -> [InstalledRegionPack] {
        do {
            let records = try JSONDecoder().decode([InstalledRegionPack].self, from: Data(contentsOf: indexURL))
            guard records.allSatisfy({ Self.safeRegionID($0.id) }),
                  Set(records.map { $0.id.lowercased() }).count == records.count else { throw PackError.path }
            return records
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return []
        }
    }

    private func ensurePackIndexAvailable() throws {
        if !packIndexAvailable || hasInstallIntent { loadPackIndex() }
        guard packIndexAvailable else { throw PackError.rollback }
    }

    private func loadPackIndex() {
        packIndexAvailable = false
        var safeRecords: [InstalledRegionPack] = []
        var didReadIndex = false
        do {
            let indexed = try readIndex()
            didReadIndex = true
            if hasInstallIntent {
                guard let intent = try? JSONDecoder().decode(PackInstallIntent.self,
                                                             from: Data(contentsOf: installIntentURL)) else {
                    // The index is still the durable commit record even when the
                    // recovery journal itself is unreadable. Publish that index and
                    // let per-pack directory validation drop only incomplete bytes;
                    // do not equate an unreadable journal with failure of every pack.
                    safeRecords = indexed
                    throw PackError.rollback
                }
                // Scope an unresolved/failed repair to the transaction's region.
                // Unaffected indexed packs remain candidates for publication even
                // when the affected region cannot be reconstructed.
                safeRecords = indexed.filter { $0.id.lowercased() != intent.replacement.id.lowercased() }
                do {
                    safeRecords = try recoverInstall(intent, indexed: indexed)
                } catch {
                    throw error
                }
            } else {
                safeRecords = indexed
                try checkDirectoryPath(stageURL)
                if fileManager.fileExists(atPath: stageURL.path) { try fileManager.removeItem(at: stageURL) }
            }
            packIndexAvailable = true
        } catch {
            // A transient index-read failure (classically protected data) must not
            // unpublish healthy live maps. Keep the last committed in-memory records
            // as candidates; each is still validated against bytes on disk below.
            if !didReadIndex { safeRecords = packs }
            message = "Map pack recovery couldn't finish. \(error.localizedDescription)"
        }
        let ready = safeRecords.filter { directory(packageDirectory(for: $0), matches: $0) }
        let stale = packs.filter { !ready.contains($0) }
        for pack in stale {
            RegionMapRegistry.unregister(regionID: pack.id)
            RegionIconLookup.invalidate(regionID: pack.id)
            IncludedRouteCatalogLoader.clearCache()
        }
        packs = ready.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if stale.isEmpty {
            for pack in packs { registerSource(for: pack) }
        } else {
            rebuildRegisteredSourcesFromCurrentState()
        }
    }

    /// The durable index is the commit record. Restore old bytes before
    /// exposing an old index; discard the backup only with a valid, committed
    /// replacement. On ambiguity, retain every surviving copy and the intent.
    private func recoverInstall(_ intent: PackInstallIntent,
                                indexed: [InstalledRegionPack]) throws -> [InstalledRegionPack] {
        let replacement = intent.replacement
        let previous = intent.previous
        guard Self.safeRegionID(replacement.id),
              previous == nil || (previous?.id == replacement.id && previous?.revision != replacement.revision),
              !indexed.contains(where: { $0.id != replacement.id && $0.id.lowercased() == replacement.id.lowercased() }) else {
            throw PackError.path
        }
        let destination = packageDirectory(for: replacement)
        let backup = root.appendingPathComponent(intent.backupName, isDirectory: true)
        try checkDirectoryPath(destination)
        try checkDirectoryPath(backup)
        try checkDirectoryPath(stageURL)

        let current = indexed.first { $0.id == replacement.id }
        let hasBackup = fileManager.fileExists(atPath: backup.path)
        var recovered = indexed
        if current == replacement && directory(destination, matches: replacement) {
            if hasBackup { try fileManager.removeItem(at: backup) }
        } else {
            guard current == previous || current == replacement else { throw PackError.rollback }
            if let previous {
                if !directory(destination, matches: previous) {
                    guard hasBackup, directory(backup, matches: previous) else { throw PackError.rollback }
                    if fileManager.fileExists(atPath: destination.path) { try fileManager.removeItem(at: destination) }
                    try fileManager.moveItem(at: backup, to: destination)
                } else if hasBackup {
                    // An intact copy of the old pack is already in place.
                    try fileManager.removeItem(at: backup)
                }
            } else {
                guard !hasBackup else { throw PackError.rollback }
                if fileManager.fileExists(atPath: destination.path) {
                    guard manifest(in: destination, matching: replacement) != nil else { throw PackError.rollback }
                    try fileManager.removeItem(at: destination)
                }
            }
            if current == replacement {
                recovered = indexed.filter { $0.id != replacement.id } + (previous.map { [$0] } ?? [])
                try writeIndex(recovered)
            }
        }
        if fileManager.fileExists(atPath: stageURL.path) { try fileManager.removeItem(at: stageURL) }
        try fileManager.removeItem(at: installIntentURL)
        return recovered
    }

    /// Catalog download/update that outlives the installer sheet. At most one
    /// task runs per region; `install` revalidates catalog state, so a stale
    /// transfer cannot overwrite a revision it did not authorize.
    func startDownload(_ pack: OnlineRegionPack, from repository: MapRepository) {
        guard pack.hasValidCatalogFields else {
            message = OnlinePackCatalogError.invalidCatalog.localizedDescription
            return
        }
        let id = pack.regionID.lowercased()
        guard jobs.first(where: { $0.regionKey == id && $0.error == nil }) == nil else { return }
        let state = catalogState(for: pack, from: repository)
        guard state == .download || state == .update, authorizes(repository) else { return }
        let prior = packs.first { $0.id == pack.regionID }
        var job = PackTransferJob(requestID: UUID(), pack: pack, repository: repository,
                                  isUpdate: state == .update, priorInstall: prior,
                                  priorRevision: prior?.revision ?? RegionMapRegistry.source(for: pack.regionID)?.revision)
        let failed = jobs.first { $0.regionKey == id }
        if failed?.pack == pack && failed?.repository.id == repository.id {
            job.resumeData = failed?.resumeData
        }
        do {
            // Reserve room for the incoming archive and start checking before
            // dropping the previous error or asking the system for a task.
            try checkDownloadSpace(bytes: pack.bytes, excluding: job.requestID)
            try saveJobs(jobs.filter { $0.regionKey != id } + [job])
            if let failed { try? discardArchive(failed.requestID) }
            updateRow(job)
            connectTransferSession()
            foregroundTransferWork()
        } catch {
            job.error = error.localizedDescription
            updateRow(job)
        }
    }

    /// Removing the ledger entry is the cancellation boundary, *before* the
    /// system/verification task is cancelled. A relaunch won't adopt either.
    func cancelOrDismissTransfer(_ id: String) {
        guard let job = jobs.first(where: { $0.regionKey == id }) else {
            transfers.removeAll { $0.id == id }
            return
        }
        do {
            try checkDirectoryPath(transferURL)
            try finish(job)
            downloadTasks.removeValue(forKey: job.requestID)?.cancel()
            verificationTasks.removeValue(forKey: job.requestID)?.cancel()
            foregroundTransferWork()
        } catch {
            message = error.localizedDescription
        }
    }

    private func authorizes(_ repository: MapRepository) -> Bool {
        hasIsolatedRoot || repositoryPreferences.repositories.contains {
            $0.id == repository.id && $0.isOfficial == repository.isOfficial
        }
    }

    private func openLedger() {
        do {
            try checkDirectoryPath(transferURL)
            #if canImport(UIKit)
            let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
            #else
            let attributes: [FileAttributeKey: Any]? = nil
            #endif
            try fileManager.createDirectory(at: transferURL, withIntermediateDirectories: true, attributes: attributes)
            do {
                jobs = try JSONDecoder().decode([PackTransferJob].self, from: Data(contentsOf: ledgerURL))
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                jobs = []
            }
            guard Set(jobs.map(\.requestID)).count == jobs.count,
                  Set(jobs.map(\.regionKey)).count == jobs.count,
                  jobs.allSatisfy({
                      $0.pack.hasValidCatalogFields && (0...PackTransferJob.maximumAttempts).contains($0.attempts)
                  }) else {
                throw PackError.transferInterrupted
            }
            ledgerAvailable = true
            transfers = jobs.map(\.row)
            let active = Set(jobs.filter { $0.error == nil }.map(\.requestID))
            for file in try fileManager.contentsOfDirectory(at: transferURL, includingPropertiesForKeys: nil) {
                guard let requestID = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { continue }
                if file.pathExtension == "incoming" || (file.pathExtension == "trailmappack" && !active.contains(requestID)) {
                    try? fileManager.removeItem(at: file)
                }
            }
        } catch {
            ledgerAvailable = false
            message = "Saved map transfers couldn't be read. \(error.localizedDescription)"
        }
    }

    private func saveJobs(_ records: [PackTransferJob]) throws {
        guard ledgerAvailable else { throw PackError.transferInterrupted }
        let data = try JSONEncoder().encode(records)
        #if canImport(UIKit)
        try data.write(to: ledgerURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: ledgerURL, options: .atomic)
        #endif
        jobs = records
    }

    private func archiveURL(_ id: UUID) -> URL {
        transferURL.appendingPathComponent("\(id.uuidString).trailmappack")
    }

    private func hasArchive(_ id: UUID) -> Bool {
        fileManager.fileExists(atPath: archiveURL(id).path)
    }

    private func discardArchive(_ id: UUID) throws {
        if hasArchive(id) { try fileManager.removeItem(at: archiveURL(id)) }
    }

    private func updateRow(_ job: PackTransferJob) {
        if let index = transfers.firstIndex(where: { $0.id == job.regionKey }) {
            transfers[index] = job.row
        } else {
            transfers.append(job.row)
        }
    }

    private func finish(_ job: PackTransferJob) throws {
        try saveJobs(jobs.filter { $0.requestID != job.requestID })
        transfers.removeAll { $0.id == job.regionKey }
        // The job is already gone. A deletion failure cannot restart it; an
        // unclaimed file is garbage collected the next time we open the ledger.
        try? discardArchive(job.requestID)
    }

    private func fail(_ job: PackTransferJob, _ error: Error, resumeData: Data? = nil) {
        var failed = job
        failed.error = error.localizedDescription
        failed.resumeData = resumeData
        do {
            try saveJobs(jobs.map { $0.requestID == job.requestID ? failed : $0 })
            try? discardArchive(job.requestID)
            updateRow(failed)
        } catch {
            // Don't automatically reschedule work whose outcome couldn't be
            // persisted. Keep any staged bytes for recovery on a later launch.
            if let index = jobs.firstIndex(where: { $0.requestID == job.requestID }) { jobs[index] = failed }
            failed.error = "\(failed.error ?? "") Couldn't save the transfer outcome: \(error.localizedDescription)"
            updateRow(failed)
        }
    }

    private func connectTransferSession() {
        if session == nil {
            let configuration: URLSessionConfiguration
            #if canImport(UIKit)
            if hasIsolatedRoot {
                configuration = .ephemeral
            } else {
                configuration = .background(withIdentifier: Self.backgroundSessionIdentifier)
                configuration.sessionSendsLaunchEvents = true
                configuration.isDiscretionary = false
            }
            #else
            configuration = .ephemeral
            #endif
            session = URLSession(configuration: configuration, delegate: PackSessionDelegate(store: self),
                                 delegateQueue: .main)
        }
        guard let session, ledgerAvailable, !reconciled, !enumerating else { return }
        // Set this only after enumeration; no newly queued task can race ahead
        // of adoption. The session itself may deliver events before this reply.
        enumerating = true
        session.getAllTasks { [weak self] tasks in
            DispatchQueue.main.async {
                guard let self else { return }
                self.enumerating = false
                self.reconcile(tasks)
            }
        }
    }

    private func reconcile(_ tasks: [URLSessionTask]) {
        for task in tasks {
            guard task.state != .completed, task.state != .canceling else { continue }
            guard let download = task as? URLSessionDownloadTask,
                  let job = matchingJob(for: task), !hasArchive(job.requestID) else {
                task.cancel()
                continue
            }
            downloadTasks[job.requestID] = download
            received(download.countOfBytesReceived, for: download)
            if jobs.first(where: { $0.requestID == job.requestID })?.error != nil { continue }
            if download.state == .suspended { download.resume() }
        }
        reconciled = true
        foregroundTransferWork()
    }

    private func matchingJob(for task: URLSessionTask) -> PackTransferJob? {
        guard ledgerAvailable, let description = task.taskDescription, let id = UUID(uuidString: description),
              let job = jobs.first(where: { $0.requestID == id && $0.error == nil }),
              downloadTasks[id]?.taskIdentifier == nil || downloadTasks[id]?.taskIdentifier == task.taskIdentifier else {
            return nil
        }
        return job
    }

    fileprivate func received(_ bytes: Int64, for task: URLSessionDownloadTask) {
        guard let job = matchingJob(for: task) else { return }
        if PackTransferByteBudget.exceeds(totalBytesWritten: bytes, expectedBytes: job.pack.bytes) {
            // Stop an oversize response at the first delegate byte callback. The
            // exact catalog size is the cap; waiting for completion can let a
            // hostile or corrupt endpoint consume the user's free disk.
            downloadTasks.removeValue(forKey: job.requestID)
            task.cancel()
            fail(job, OnlinePackCatalogError.integrity)
            return
        }
        guard let index = transfers.firstIndex(where: { $0.id == job.regionKey && $0.phase == .downloading }) else { return }
        downloadTasks[job.requestID] = task
        transfers[index].bytesReceived = max(transfers[index].bytesReceived, bytes)
    }

    fileprivate func stageDownload(_ task: URLSessionDownloadTask, at temporary: URL) {
        guard let job = matchingJob(for: task), !hasArchive(job.requestID) else { return }
        downloadTasks[job.requestID] = task
        let incoming = transferURL.appendingPathComponent("\(job.requestID.uuidString).incoming")
        defer { try? fileManager.removeItem(at: incoming) }
        do {
            // A resumed 206 may contain the reconstructed archive. Staging
            // is not approval: verification still checks full size and hash.
            guard PackTransferResponsePolicy.accepts(response: task.response,
                                                     usedResumeData: job.usedResumeData == true) else {
                throw PackError.transferResponse
            }
            try fileManager.moveItem(at: temporary, to: incoming)
            #if canImport(UIKit)
            try fileManager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                          ofItemAtPath: incoming.path)
            #endif
            // Publish with a same-directory rename, including when moving out
            // of URLSession's temporary directory required a file copy.
            try fileManager.moveItem(at: incoming, to: archiveURL(job.requestID))
        } catch {
            downloadTasks.removeValue(forKey: job.requestID)
            fail(job, error)
        }
    }

    fileprivate func completed(_ task: URLSessionTask, error: Error?) {
        guard let job = matchingJob(for: task) else { return }
        downloadTasks.removeValue(forKey: job.requestID)
        if !hasArchive(job.requestID) {
            let recovery = job.recovery(after: error, response: task.response)
            if let retry = recovery.retry {
                do {
                    // Persist before returning from the delegate. Foreground
                    // work consumes the remaining attempt before scheduling;
                    // a background delivery only queues it.
                    try saveJobs(jobs.map { $0.requestID == job.requestID ? retry : $0 })
                    updateRow(retry)
                } catch {
                    fail(job, error, resumeData: recovery.resumeData)
                }
            } else {
                fail(job, error ?? PackError.transferInterrupted, resumeData: recovery.resumeData)
            }
        }
        // Verification/install are deliberately outside the background event
        // delivery. The staged file and existing ledger are sufficient to resume.
        Task { @MainActor [weak self] in self?.foregroundTransferWork() }
    }

    #if canImport(UIKit)
    fileprivate func handleBackgroundEvents(_ completion: @escaping () -> Void) {
        if backgroundEventsAlreadyFinished {
            backgroundEventsAlreadyFinished = false
            completion()
            return
        }
        backgroundHandlers.append(completion)
        if !ledgerAvailable { openLedger() }
        connectTransferSession()
    }

    fileprivate func finishedBackgroundEvents() {
        let handlers = backgroundHandlers
        backgroundHandlers.removeAll()
        backgroundEventsAlreadyFinished = handlers.isEmpty && UIApplication.shared.applicationState != .active
        // All previous delegate callbacks, including the synchronous move and
        // ledger writes, have returned on the same serial queue.
        handlers.forEach { $0() }
        Task { @MainActor [weak self] in self?.foregroundTransferWork() }
    }
    #endif

    private func foregroundTransferWork() {
        #if canImport(UIKit)
        if !hasIsolatedRoot {
            guard UIApplication.shared.applicationState == .active, backgroundHandlers.isEmpty else { return }
            backgroundEventsAlreadyFinished = false
        }
        #endif
        if !packIndexAvailable { loadPackIndex() }
        if !ledgerAvailable { openLedger() }
        guard ledgerAvailable else { return }
        if session == nil || !reconciled {
            connectTransferSession()
            return
        }
        for job in jobs where job.error == nil && downloadTasks[job.requestID] == nil && !hasArchive(job.requestID) {
            schedule(job)
        }
        guard verificationTasks.isEmpty,
              let staged = jobs.first(where: {
                  $0.error == nil && downloadTasks[$0.requestID] == nil && hasArchive($0.requestID)
              }) else { return }
        verifyAndInstall(staged)
    }

    private func schedule(_ job: PackTransferJob) {
        guard let session else { return }
        do {
            guard job.attempts < PackTransferJob.maximumAttempts else { throw PackError.transferInterrupted }
            guard authorizes(job.repository) else { throw PackError.conflict }
            try checkDownloadSpace(bytes: job.pack.bytes, excluding: job.requestID)
            var scheduled = job
            scheduled.attempts += 1
            scheduled.usedResumeData = job.resumeData != nil
            scheduled.resumeData = nil
            try saveJobs(jobs.map { $0.requestID == job.requestID ? scheduled : $0 })
            let task = job.resumeData.map { session.downloadTask(withResumeData: $0) }
                ?? session.downloadTask(with: job.pack.downloadURL)
            task.taskDescription = job.requestID.uuidString
            downloadTasks[job.requestID] = task
            task.resume()
        } catch {
            fail(job, error, resumeData: job.resumeData)
        }
    }

    private func verifyAndInstall(_ job: PackTransferJob) {
        let id = job.requestID
        if let index = transfers.firstIndex(where: { $0.id == job.regionKey }) {
            transfers[index].bytesReceived = job.pack.bytes
            transfers[index].phase = .verifying
        }
        let archive = archiveURL(id)
        verificationTasks[id] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.verificationTasks.removeValue(forKey: id)
                self.foregroundTransferWork()
            }
            do {
                let bytes = job.pack.bytes
                let expectedHash = job.pack.sha256.lowercased()
                let worker = Task.detached(priority: .utility) {
                    let info = try archive.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                    guard info.isRegularFile == true, info.isSymbolicLink != true,
                          info.fileSize.map(Int64.init) == bytes,
                          try OfflinePackStore.sha256(of: archive) == expectedHash else {
                        throw OnlinePackCatalogError.integrity
                    }
                }
                try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                try Task.checkCancellation()
                guard self.jobs.contains(where: { $0.requestID == id }) else { return }
                #if canImport(UIKit)
                if !self.hasIsolatedRoot && UIApplication.shared.applicationState != .active { return }
                #endif
                try self.ensurePackIndexAvailable()
                let current = self.packs.first { $0.id == job.pack.regionID }
                if current?.revision != job.pack.revision || current?.catalogSourceID != job.repository.id {
                    guard self.authorizes(job.repository), current == job.priorInstall,
                          (current?.revision ?? RegionMapRegistry.source(for: job.pack.regionID)?.revision) == job.priorRevision else {
                        throw PackError.conflict
                    }
                    if let index = self.transfers.firstIndex(where: { $0.id == job.regionKey }) {
                        self.transfers[index].phase = .installing
                    }
                    try self.install(from: archive, expectedPack: job.pack, repository: job.repository)
                }
                try self.finish(job)
            } catch {
                if self.jobs.contains(where: { $0.requestID == id }) { self.fail(job, error) }
            }
        }
    }

    private func checkDownloadSpace(bytes: Int64, excluding id: UUID) throws {
        let outstanding = jobs.reduce(Int64(0)) { total, other in
            guard other.requestID != id, other.error == nil, !hasArchive(other.requestID) else { return total }
            let received = max(0, downloadTasks[other.requestID]?.countOfBytesReceived ?? 0)
            return total + max(0, other.pack.bytes - received)
        }
        try Self.requireFreeSpace(at: root, bytes: bytes + outstanding)
    }

    nonisolated fileprivate static func requireFreeSpace(at directory: URL, bytes: Int64) throws {
        let values = try directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                           .volumeAvailableCapacityKey])
        let available = values.volumeAvailableCapacityForImportantUsage ?? values.volumeAvailableCapacity.map(Int64.init)
        guard let available, available >= bytes + 16 * 1_024 * 1_024 else { throw PackError.storage }
    }

    func remove(_ pack: InstalledRegionPack) {
        do {
            try ensurePackIndexAvailable()
            let indexed = try readIndex()
            guard packs.contains(pack), indexed.contains(pack) else { throw PackError.conflict }
            try fileManager.removeItem(at: root.appendingPathComponent(pack.id, isDirectory: true))
            try save(indexed.filter { $0.id != pack.id })
            RegionIconLookup.invalidate(regionID: pack.id)
            RegionMapRegistry.unregister(regionID: pack.id)
            IncludedRouteCatalogLoader.clearCache()
            rebuildRegisteredSourcesFromCurrentState()
        } catch { message = error.localizedDescription }
    }

    func packageDirectory(for pack: InstalledRegionPack) -> URL {
        root.appendingPathComponent(pack.id, isDirectory: true)
    }

    /// One read-only entry per installed pack record, including records whose
    /// directory later becomes missing so storage inventory can mark the row
    /// partial instead of silently under-reporting it.
    var resourceInventories: [InstalledPackResourceInventory] {
        packs.map {
            InstalledPackResourceInventory(regionID: $0.id, name: $0.name,
                                           revision: $0.revision,
                                           directory: packageDirectory(for: $0))
        }
    }

    /// Public refresh is always a complete ordered rebuild. Callers must not
    /// invoke `RegionMapRegistry.registerBuiltIns()` separately: doing so can
    /// temporarily let embedded bytes override a newer installed pack. This
    /// method owns built-in discovery followed immediately by installed-pack
    /// re-registration on the same main-actor turn.
    func refreshRegisteredSources() {
        rebuildRegisteredSourcesFromCurrentState()
    }

    /// Rebuild after bundled discovery in one synchronous main-actor operation:
    /// bundled bytes first, then every currently valid installed pack. No
    /// unrelated removal or scoped recovery may leave a bundled revision
    /// overriding an installed update, even temporarily outside this method.
    private func rebuildRegisteredSourcesFromCurrentState() {
        RegionMapRegistry.registerBuiltIns()
        for pack in packs { registerSource(for: pack) }
    }

    private func registerSource(for pack: InstalledRegionPack) {
        let directory = packageDirectory(for: pack)
        guard let manifest = manifest(in: directory, matching: pack),
              let source = manifest.mapSource(in: directory) else { return }
        RegionMapRegistry.register(source)
    }

    func contains(_ pack: InstalledRegionPack, latitude: Double, longitude: Double) -> Bool {
        longitude >= pack.coverage.west && longitude <= pack.coverage.east &&
        latitude >= pack.coverage.south && latitude <= pack.coverage.north
    }

    /// Chunked SHA-256 usable off the main actor (catalog download checks).
    /// Honors task cancellation between chunks so a cancelled download does
    /// not keep hashing a multi-hundred-megabyte archive.
    nonisolated static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var digest = SHA256()
        while true {
            try Task.checkCancellation()
            guard let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty else { break }
            digest.update(data: chunk)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func sha256(of url: URL) throws -> String {
        try Self.sha256(of: url)
    }

    private func save(_ records: [InstalledRegionPack]) throws {
        try writeIndex(records)
        packs = records.filter { directory(packageDirectory(for: $0), matches: $0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func writeIndex(_ records: [InstalledRegionPack]) throws {
        let data = try JSONEncoder().encode(records)
        try data.write(to: indexURL, options: .atomic)
    }
}

#if os(iOS)
struct MapRepositoriesScreen: View {
    @ObservedObject var preferences: MapRepositoryPreferences
    @State private var adding = false
    @State private var pendingRemoval: MapRepository?

    init(preferences: MapRepositoryPreferences? = nil) {
        self.preferences = preferences ?? .shared
    }

    var body: some View {
        Form {
            Section {
                ForEach(preferences.officials) { repository in
                    repositoryRow(repository)
                }
                ForEach(preferences.custom) { repository in
                    repositoryRow(repository)
                        .swipeActions(allowsFullSwipe: false) {
                            Button {
                                pendingRemoval = repository
                            } label: {
                                Label("Remove", systemImage: "trash")
                            }
                            .tint(.red)
                        }
                        .accessibilityActions {
                            Button("Request removal") { pendingRemoval = repository }
                        }
                }
                Button("Add Repository…", systemImage: "plus") { adding = true }
            } header: {
                Text("Map repositories")
            } footer: {
                Text("TrailMap verifies archive integrity, but that does not establish that a source is trustworthy. Only add repositories you trust.")
            }
            Section {
                LabeledContent("Release channel", value: "Stable")
                LabeledContent("Updates", value: "Manual")
            } footer: {
                Text("Check for and install map updates in Offline maps. There are no background updates.")
            }
        }
        .navigationTitle("Map Repositories")
        .sheet(isPresented: $adding) { AddMapRepositorySheet(preferences: preferences) }
        .confirmationDialog("Remove repository?", isPresented: Binding(
            get: { pendingRemoval != nil },
            set: { if !$0 { pendingRemoval = nil } }
        ), titleVisibility: .visible, presenting: pendingRemoval) { repository in
            Button("Remove \(repository.name)", role: .destructive) { preferences.remove(repository) }
        } message: { _ in
            Text("Installed packs stay on this device. Add the same repository URL again to check for their updates.")
        }
    }

    private func repositoryRow(_ repository: MapRepository) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(repository.name)
            Text(repository.isOfficial ? "Built-in · \(repository.id)" : repository.id)
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct AddMapRepositorySheet: View {
    let preferences: MapRepositoryPreferences
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var url = ""
    @State private var inputError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    TextField("HTTPS catalog URL", text: $url)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                if let inputError {
                    Text(inputError).foregroundStyle(.red)
                }
            }
            .navigationTitle("Add Repository")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        do {
                            try preferences.add(name: name, url: url)
                            dismiss()
                        } catch {
                            inputError = error.localizedDescription
                        }
                    }
                }
            }
        }
    }
}

struct LocalMapPackInstaller: View {
    @ObservedObject var store: OfflinePackStore
    @ObservedObject private var preferences: MapRepositoryPreferences
    @State private var importing = false
    @State private var repositoryID: String? = nil
    @State private var search = ""
    @State private var retry = UUID()
    /// Sparse by design: a missing entry means that repository is still loading.
    /// Entries are keyed independently so one failed or slow catalog never
    /// replaces or delays the successful rows of another repository.
    @State private var catalogResults: [String: MapRepositoryCatalogAggregator.CatalogResult] = [:]
    @Environment(\.dismiss) private var dismiss

    private struct CatalogRequest: Equatable {
        let repositories: [MapRepository]
        let retry: UUID
    }

    init(store: OfflinePackStore) {
        self.store = store
        preferences = store.repositoryPreferences
    }

    private var catalogRequest: CatalogRequest {
        CatalogRequest(repositories: preferences.repositories, retry: retry)
    }

    /// Display-only filtering and ordering: catalog fetch results stay complete
    /// in state and are narrowed here when rendering rows. The model also makes
    /// row identity source-aware so duplicate region IDs in separate catalogs do
    /// not collapse in the unified list.
    private var catalogPresentation: OfflineMapsCatalogPresentation {
        OfflineMapsCatalogPresentation.make(
            repositories: preferences.repositories,
            selectedRepositoryID: repositoryID,
            search: search,
            catalogResults: catalogResults
        )
    }


    private func loadCatalogs(_ request: CatalogRequest) async {
        guard !Task.isCancelled, request == catalogRequest else { return }
        catalogResults = [:]
        await MapRepositoryCatalogAggregator.load(
            repositories: request.repositories,
            fetch: { url in try await OnlineRegionPackCatalogClient.fetchCatalog(from: url) },
            update: { repository, result in
                guard request == catalogRequest else { return }
                catalogResults[repository.id] = result
            }
        )
    }

    /// Compact catalog status. All loading repositories share one progress row,
    /// and failures with the same user-facing message share one error row that
    /// names each affected repository instead of repeating the message.
    @ViewBuilder
    private func catalogStatusRows(for presentation: OfflineMapsCatalogPresentation) -> some View {
        if !presentation.loadingRepositories.isEmpty {
            HStack(spacing: 8) {
                ProgressView()
                Text("Checking \(presentation.loadingRepositories.map(\.name).joined(separator: ", "))…")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("offlineMaps.catalogLoading")
        }
        if !presentation.failureGroups.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(presentation.failureGroups) { group in
                    Text("\(group.repositoryNames.joined(separator: ", ")): \(group.message)")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Try again") { retry = UUID() }
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("offlineMaps.retryCatalogs")
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("offlineMaps.catalogErrors")
        }
    }

    @ViewBuilder
    private func catalogEmptyRows(for presentation: OfflineMapsCatalogPresentation) -> some View {
        if presentation.showsNoPublishedPacks {
            Text("No online map packs are published yet.").foregroundStyle(.secondary)
        } else if presentation.showsNoMatches {
            Text("No matching maps.").foregroundStyle(.secondary)
        }
    }

    private func catalogRow(_ row: OfflineMapsCatalogPresentation.Row) -> some View {
        let pack = row.pack
        let repository = row.repository
        let state = store.catalogState(for: pack, from: repository)
        let transfer = store.transfers.first { $0.id == pack.id.lowercased() }
        let transferActive = transfer?.error == nil && transfer != nil
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(pack.name).font(.body.weight(.medium)).lineLimit(1)
                HStack(spacing: 4) {
                    Text(repository.name)
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        .lineLimit(1)
                        .accessibilityLabel("Repository: \(repository.name)")
                    if !transferActive {
                        Text("·").font(.caption).foregroundStyle(.secondary)
                        Text(ByteCountFormatter.string(fromByteCount: pack.bytes, countStyle: .file))
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                if let transfer, transferActive {
                    ProgressView(value: transfer.phase == .downloading ? transfer.progress : nil, total: 1)
                        .progressViewStyle(.linear)
                        .tint(Palette.orange)
                    Text(transfer.statusText)
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if transferActive {
                Button("Cancel") { store.cancelOrDismissTransfer(pack.id.lowercased()) }
                    .font(.subheadline)
                    .accessibilityIdentifier(row.cancelActionAccessibilityIdentifier)
            } else if state == .installed {
                Text("Installed").font(.subheadline).foregroundStyle(.secondary)
            } else if state == .differentRevision {
                Text("Different revision installed").font(.caption).foregroundStyle(.secondary)
            } else {
                Button(state == .update ? "Update" : "Download") { store.startDownload(pack, from: repository) }
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier(row.installActionAccessibilityIdentifier)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(row.accessibilityIdentifier)
    }


    var body: some View {
        let request = catalogRequest
        let presentation = catalogPresentation
        List {
            Section {
                Picker("Repository", selection: $repositoryID) {
                    Text("All repositories").tag(nil as String?)
                    ForEach(preferences.repositories) { repository in
                        Text(repository.name).tag(Optional(repository.id))
                    }
                }
                .accessibilityIdentifier("offlineMaps.repositoryFilter")
            }
            if preferences.repositories.isEmpty {
                Section {
                    Text(OnlinePackCatalogError.notConfigured.errorDescription ?? "")
                        .font(.subheadline).foregroundStyle(.secondary)
                } header: {
                    Text("Available to download")
                }
            } else {
                // All rows live in one catalog section, regardless of source.
                // Status rows are deliberately compact and separate from pack
                // rows so a failed or slow repository cannot conceal successful
                // catalogs, while every pack row itself names its repository.
                Section {
                    catalogStatusRows(for: presentation)
                    ForEach(presentation.rows) { row in catalogRow(row) }
                    catalogEmptyRows(for: presentation)
                } header: {
                    Text("Available to download")
                } footer: {
                    Text("Online map packs download over HTTPS and are verified before they are installed.")
                }
            }
            Section {
                Button { importing = true } label: {
                    Label("Install map pack from Files", systemImage: "square.and.arrow.down")
                }
            }
        }
        .navigationTitle("Offline maps")
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search maps")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .task(id: request) { await loadCatalogs(request) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.trailMapPack, .zip], allowsMultipleSelection: false) { result in
            do {
                guard let url = try result.get().first else { return }
                try store.install(from: url)
            } catch { store.message = error.localizedDescription }
        }
        .alert("Map pack", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("OK") { store.message = nil }
        } message: { Text(store.message ?? "") }
    }
}

#endif

private enum LocalZipArchive {
    private struct Entry {
        let name: String
        let payload: Range<Int>
        let size: Int
        let method: UInt16
        let checksum: UInt32
    }

    @discardableResult
    static func extract(_ source: URL, to destination: URL) throws -> [String] {
        guard let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              (22...1_073_741_824).contains(size) else { throw PackError.size }
        let data = try Data(contentsOf: source, options: .mappedIfSafe)
        var offset = 0
        var names = Set<String>()
        var entries: [Entry] = []
        var total = 0
        while offset + 4 <= data.count {
            let signature = data.readUInt32LE(offset)
            if signature == 0x02014b50, !names.isEmpty, data.count >= 22,
               data.readUInt32LE(data.count-22) == 0x06054b50,
               Int(data.readUInt32LE(data.count-6)) == offset,
               Int(data.readUInt16LE(data.count-12)) == names.count {
                try OfflinePackStore.requireFreeSpace(at: destination, bytes: Int64(total))
                var remaining = total
                for entry in entries {
                    try OfflinePackStore.requireFreeSpace(at: destination, bytes: Int64(remaining))
                    let payload = data.subdata(in: entry.payload)
                    let unpacked = entry.method == 0 ? payload : try inflate(payload, expectedSize: entry.size)
                    guard unpacked.count == entry.size, crc32(unpacked) == entry.checksum else { throw PackError.checksum }
                    try unpacked.write(to: destination.appendingPathComponent(entry.name), options: .atomic)
                    remaining -= entry.size
                }
                return entries.map(\.name)
            }
            guard signature == 0x04034b50, offset + 30 <= data.count, names.count < 32,
                  data.readUInt16LE(offset + 6) & 0x0009 == 0 else { throw PackError.invalidManifest }
            let method = data.readUInt16LE(offset + 8)
            guard method == 0 || method == 8 else { throw PackError.invalidManifest }
            let checksum = data.readUInt32LE(offset + 14)
            let compressedSize = Int(data.readUInt32LE(offset + 18))
            let uncompressedSize = Int(data.readUInt32LE(offset + 22))
            let nameLength = Int(data.readUInt16LE(offset + 26))
            let extraLength = Int(data.readUInt16LE(offset + 28))
            let nameStart = offset + 30
            let payloadStart = nameStart + nameLength + extraLength
            guard compressedSize >= 0, uncompressedSize >= 0, payloadStart + compressedSize <= data.count else { throw PackError.invalidManifest }
            let nameData = data.subdata(in: nameStart..<(nameStart + nameLength))
            guard let name = String(data: nameData, encoding: .utf8),
                  name == (name as NSString).lastPathComponent, !name.hasPrefix("/"), !name.hasPrefix("."),
                  !name.isEmpty, names.insert(name.lowercased()).inserted else { throw PackError.path }
            total += uncompressedSize
            guard total <= 1_073_741_824 else { throw PackError.size }
            entries.append(Entry(name: name, payload: payloadStart..<(payloadStart + compressedSize),
                                 size: uncompressedSize, method: method, checksum: checksum))
            offset = payloadStart + compressedSize
        }
        throw PackError.invalidManifest
    }

    private static func inflate(_ compressed: Data, expectedSize: Int) throws -> Data {
        guard expectedSize >= 0, expectedSize <= 1_073_741_824 else { throw PackError.size }
        guard !compressed.isEmpty else { throw PackError.checksum }
        var output = [UInt8](repeating: 0, count: max(1, expectedSize))
        let written = compressed.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { destination -> Int in
                guard let input = source.baseAddress, let buffer = destination.baseAddress else { return -1 }
                return compression_decode_buffer(buffer.assumingMemoryBound(to: UInt8.self), destination.count,
                                                 input.assumingMemoryBound(to: UInt8.self), source.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expectedSize else { throw PackError.checksum }
        return Data(output.prefix(written))
    }

    private static let crcTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = (value >> 1) ^ (value & 1 == 1 ? 0xedb88320 : 0) }
        return value
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc = UInt32.max
        for byte in data {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xff)] ^ (crc >> 8)
        }
        return crc ^ UInt32.max
    }
}

private extension Data {
    func readUInt16LE(_ offset: Int) -> UInt16 {
        UInt16(self[offset]) | UInt16(self[offset + 1]) << 8
    }
    func readUInt32LE(_ offset: Int) -> UInt32 {
        UInt32(readUInt16LE(offset)) | UInt32(readUInt16LE(offset + 2)) << 16
    }
}
#endif // !TRAILMAP_PORTABLE_CORE
