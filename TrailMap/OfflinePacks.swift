import Foundation
import CryptoKit
import SwiftUI
import Compression
import UniformTypeIdentifiers

extension UTType {
    static let trailMapPack: UTType = {
        if let type = UTType(filenameExtension: "trailmappack", conformingTo: .zip) { return type }
        if let type = UTType(filenameExtension: "trailmappack", conformingTo: .data) { return type }
        return .zip
    }()
}

struct RegionPackManifest: Codable, Identifiable {
    struct Coverage: Codable, Equatable {
        var west: Double
        var south: Double
        var east: Double
        var north: Double
    }

    struct Artifact: Codable, Identifiable {
        var id: String
        var filename: String
        var bytes: Int64
        var sha256: String
        var required: Bool
        var downloadBytes: Int64?
        var installedBytes: Int64?
        var encoding: String?
        var schemaVersion: Int?
        var regionID: String?
        var catalogRevision: String?
        var compatibleMapRevision: String?
        var dependencies: [String: String]?
        var minZoom: Double?
        var maxZoom: Double?
    }

    var schemaVersion: Int
    var regionID: String
    var revision: String
    var name: String
    var coverage: Coverage
    var artifacts: [Artifact]
    var id: String { regionID }
}

struct InstalledRegionPack: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var revision: String
    var coverage: RegionPackManifest.Coverage
    var installedAt: Date
    var bytes: Int64
}

enum PackError: LocalizedError {
    case invalidManifest, path, size, checksum, duplicate

    var errorDescription: String? {
        switch self {
        case .invalidManifest: "This map pack manifest is not supported."
        case .path: "The map pack contains an invalid file path."
        case .size: "A map pack file is incomplete."
        case .checksum: "A map pack file failed its integrity check."
        case .duplicate: "This region and revision are already installed."
        }
    }
}

@MainActor
final class OfflinePackStore: ObservableObject {
    @Published private(set) var packs: [InstalledRegionPack] = []
    @Published var message: String?

    private let fileManager = FileManager.default
    private var root: URL
    private var indexURL: URL { root.appendingPathComponent("packs.json") }
    private var stageURL: URL { root.appendingPathComponent(".staging", isDirectory: true) }

    init() {
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root = support.appendingPathComponent("TrailMap/Packs", isDirectory: true)
        try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? root.setResourceValues(values)
        if let data = try? Data(contentsOf: indexURL),
           let installed = try? JSONDecoder().decode([InstalledRegionPack].self, from: data) {
            packs = installed.filter { fileManager.fileExists(atPath: root.appendingPathComponent($0.id, isDirectory: true).path) }
        }
        try? fileManager.removeItem(at: stageURL)
        for pack in packs { registerSource(for: pack) }
    }

    func install(from url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        try fileManager.createDirectory(at: stageURL, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: stageURL) }

        let unpackURL = stageURL.appendingPathComponent("contents", isDirectory: true)
        try fileManager.createDirectory(at: unpackURL, withIntermediateDirectories: true)
        try LocalZipArchive.extract(url, to: unpackURL)
        let manifestURL = unpackURL.appendingPathComponent("manifest.json")
        guard let manifestData = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(RegionPackManifest.self, from: manifestData),
              manifest.schemaVersion == 1,
              !manifest.regionID.isEmpty,
              manifest.regionID.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil,
              manifest.coverage.west < manifest.coverage.east,
              manifest.coverage.south < manifest.coverage.north else { throw PackError.invalidManifest }
        guard !packs.contains(where: { $0.id == manifest.id && $0.revision == manifest.revision }) else { throw PackError.duplicate }

        var total: Int64 = 0
        for artifact in manifest.artifacts {
            guard artifact.filename == (artifact.filename as NSString).lastPathComponent,
                  !artifact.filename.hasPrefix("."),
                  artifact.bytes >= 0,
                  artifact.sha256.range(of: "^[A-Fa-f0-9]{64}$", options: .regularExpression) != nil else { throw PackError.path }
            if artifact.id == "includedRoutes" {
                guard artifact.filename == "routes.sqlite",
                      artifact.encoding == "identity",
                      artifact.schemaVersion == 2,
                      artifact.regionID == manifest.regionID,
                      artifact.catalogRevision?.isEmpty == false,
                      artifact.compatibleMapRevision == manifest.revision,
                      artifact.dependencies?.isEmpty == false else { throw PackError.invalidManifest }
                for (dependency, expected) in artifact.dependencies ?? [:] {
                    let aliases: [String]
                    switch dependency {
                    case "routing": aliases = ["routing", "routingGraph"]
                    case "terrain", "elevation": aliases = ["terrain", "terrainTiles"]
                    case "cartography": aliases = ["cartography"]
                    case "map", "basemap": aliases = ["map", "basemap", "baseTiles"]
                    default: aliases = [dependency]
                    }
                    if let sibling = manifest.artifacts.first(where: { $0.id != artifact.id && aliases.contains($0.id) }),
                       expected.lowercased() != sibling.sha256.lowercased() {
                        throw PackError.invalidManifest
                    }
                }
            }
            let file = unpackURL.appendingPathComponent(artifact.filename)
            guard fileManager.fileExists(atPath: file.path) else {
                if artifact.required || artifact.id == "includedRoutes" { throw PackError.size }
                continue
            }
            let attrs = try fileManager.attributesOfItem(atPath: file.path)
            guard (attrs[.size] as? NSNumber)?.int64Value == artifact.bytes else { throw PackError.size }
            let digest = try sha256(of: file)
            guard digest == artifact.sha256.lowercased() else { throw PackError.checksum }
            if artifact.id == "includedRoutes" {
                guard IncludedRouteCatalogLoader.validate(file, regionID: manifest.regionID,
                                                          catalogRevision: artifact.catalogRevision,
                                                          compatibleMapRevision: artifact.compatibleMapRevision) else {
                    throw PackError.invalidManifest
                }
            }
            total += artifact.bytes
        }

        let destination = root.appendingPathComponent(manifest.id, isDirectory: true)
        let revisionURL = root.appendingPathComponent(".\(manifest.id)-\(UUID().uuidString)", isDirectory: true)
        try fileManager.moveItem(at: unpackURL, to: revisionURL)
        let installed = InstalledRegionPack(id: manifest.id, name: manifest.name, revision: manifest.revision,
                                            coverage: manifest.coverage, installedAt: Date(), bytes: total)
        do {
            if fileManager.fileExists(atPath: destination.path) { try fileManager.removeItem(at: destination) }
            try fileManager.moveItem(at: revisionURL, to: destination)
            try save(packs.filter { $0.id != installed.id } + [installed])
            IncludedRouteCatalogLoader.clearCache()
            registerSource(for: installed)
        } catch {
            try? fileManager.removeItem(at: revisionURL)
            throw error
        }
    }

    func remove(_ pack: InstalledRegionPack) {
        do {
            try fileManager.removeItem(at: root.appendingPathComponent(pack.id, isDirectory: true))
            try save(packs.filter { $0.id != pack.id })
            RegionMapRegistry.unregister(regionID: pack.id)
            IncludedRouteCatalogLoader.clearCache()
            RegionMapRegistry.registerBuiltIns()
        } catch { message = error.localizedDescription }
    }

    func packageDirectory(for pack: InstalledRegionPack) -> URL {
        root.appendingPathComponent(pack.id, isDirectory: true)
    }

    func refreshRegisteredSources() {
        for pack in packs { registerSource(for: pack) }
    }

    private func registerSource(for pack: InstalledRegionPack) {
        let directory = packageDirectory(for: pack)
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("manifest.json")),
              let manifest = try? JSONDecoder().decode(RegionPackManifest.self, from: data) else { return }
        func artifactURL(ids: Set<String>, extensions: Set<String> = []) -> URL? {
            guard let artifact = manifest.artifacts.first(where: { ids.contains($0.id) }) else { return nil }
            let url = directory.appendingPathComponent(artifact.filename)
            guard fileManager.fileExists(atPath: url.path) else { return nil }
            guard extensions.isEmpty || extensions.contains(url.pathExtension.lowercased()) else { return nil }
            return url
        }
        guard let base = artifactURL(ids: ["map", "basemap", "baseTiles"], extensions: ["pmtiles", "pdf"]) else { return }
        let terrain = artifactURL(ids: ["terrainTiles", "terrain"])
        let contours = artifactURL(ids: ["contours"])
        let routes = artifactURL(ids: ["includedRoutes"], extensions: ["sqlite"])
        let bounds = (west: manifest.coverage.west, south: manifest.coverage.south,
                      east: manifest.coverage.east, north: manifest.coverage.north)
        let baseArtifact = manifest.artifacts.first(where: { ["map", "basemap", "baseTiles"].contains($0.id) })
        RegionMapRegistry.register(RegionMapSource(
            regionID: manifest.regionID,
            name: manifest.name,
            pmtilesURL: base.pathExtension.lowercased() == "pmtiles" ? base : nil,
            terrainURL: terrain?.pathExtension.lowercased() == "pmtiles" ? terrain : nil,
            contoursURL: contours,
            coverageBounds: bounds,
            routesCatalogURL: routes,
            styleVariant: manifest.regionID == "glacier-national-park" ? "glacier" : nil,
            minNativeZoom: baseArtifact?.minZoom ?? 0,
            maxNativeZoom: baseArtifact?.maxZoom ?? 22
        ))
    }

    func contains(_ pack: InstalledRegionPack, latitude: Double, longitude: Double) -> Bool {
        longitude >= pack.coverage.west && longitude <= pack.coverage.east &&
        latitude >= pack.coverage.south && latitude <= pack.coverage.north
    }

    private func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var digest = SHA256()
        while true {
            let chunk = handle.readData(ofLength: 1_048_576)
            if chunk.isEmpty { break }
            digest.update(data: chunk)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func save(_ records: [InstalledRegionPack]) throws {
        let data = try JSONEncoder().encode(records)
        try data.write(to: indexURL, options: .atomic)
        packs = records.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

struct LocalMapPackInstaller: View {
    @ObservedObject var store: OfflinePackStore
    @State private var importing = false

    var body: some View {
        List {
            Section {
                ForEach(store.packs) { pack in
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(pack.name).font(.headline)
                            Text("\(ByteCountFormatter.string(fromByteCount: pack.bytes, countStyle: .file)) · revision \(pack.revision)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) { store.remove(pack) } label: {
                            Image(systemName: "trash")
                        }.accessibilityLabel("Remove \(pack.name)")
                    }
                }
                if store.packs.isEmpty {
                    Text("No offline region packs installed").foregroundStyle(.secondary)
                }
            } header: {
                Text("Installed maps")
            } footer: {
                Text("Region packs stay on this phone. Import a .trailmappack file from Files.")
            }
            Section {
                Button { importing = true } label: {
                    Label("Install map pack from Files", systemImage: "square.and.arrow.down")
                }
            }
        }
        .navigationTitle("Offline maps")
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

private enum LocalZipArchive {
    static func extract(_ source: URL, to destination: URL) throws {
        guard let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              (22...1_073_741_824).contains(size) else { throw PackError.size }
        let data = try Data(contentsOf: source, options: .mappedIfSafe)
        var offset = 0
        var names = Set<String>()
        var total = 0
        while offset + 4 <= data.count {
            let signature = data.readUInt32LE(offset)
            if signature == 0x02014b50, !names.isEmpty, data.count >= 22,
               data.readUInt32LE(data.count-22) == 0x06054b50,
               Int(data.readUInt32LE(data.count-6)) == offset,
               Int(data.readUInt16LE(data.count-12)) == names.count { return }
            guard signature == 0x04034b50, offset + 30 <= data.count, names.count < 32,
                  data.readUInt16LE(offset + 6) & 0x0009 == 0 else { throw PackError.invalidManifest }
            let method = data.readUInt16LE(offset + 8)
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
            if method == 0 {
                let bytes = data.subdata(in: payloadStart..<(payloadStart + compressedSize))
                guard bytes.count == uncompressedSize, crc32(bytes) == checksum else { throw PackError.checksum }
                try bytes.write(to: destination.appendingPathComponent(name), options: .atomic)
            } else if method == 8 {
                let compressed = data.subdata(in: payloadStart..<(payloadStart + compressedSize))
                let bytes = try inflate(compressed, expectedSize: uncompressedSize)
                guard crc32(bytes) == checksum else { throw PackError.checksum }
                try bytes.write(to: destination.appendingPathComponent(name), options: .atomic)
            } else {
                throw PackError.invalidManifest
            }
            offset = payloadStart + compressedSize
        }
        throw PackError.invalidManifest
    }

    private static func inflate(_ compressed: Data, expectedSize: Int) throws -> Data {
        guard expectedSize >= 0, expectedSize <= 1_073_741_824 else { throw PackError.size }
        var output = [UInt8](repeating: 0, count: expectedSize)
        let written = compressed.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { destination in
                compression_decode_buffer(destination.baseAddress!.assumingMemoryBound(to: UInt8.self),
                                          destination.count,
                                          source.baseAddress!.assumingMemoryBound(to: UInt8.self),
                                          source.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expectedSize else { throw PackError.checksum }
        return Data(output)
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
