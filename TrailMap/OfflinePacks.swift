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

@MainActor
final class MapRepositoryPreferences: ObservableObject {
    static let shared = MapRepositoryPreferences()
    private static let defaultsKey = "TrailMapCustomMapRepositories"

    let official: MapRepository?
    @Published private(set) var custom: [MapRepository] = []
    var repositories: [MapRepository] { (official.map { [$0] } ?? []) + custom }
    private let defaults: UserDefaults?

    init(defaults: UserDefaults? = .standard, officialURL: URL? = OnlinePackCatalogSource.catalogURL) {
        self.defaults = defaults
        official = officialURL.flatMap {
            try? MapRepository(name: "TrailMap Official", url: $0.absoluteString, isOfficial: true)
        }
        guard let data = defaults?.data(forKey: Self.defaultsKey),
              let saved = try? JSONDecoder().decode([MapRepository].self, from: data) else { return }
        var seen = Set(official.map { [$0.id] } ?? [])
        custom = saved.compactMap { record in
            guard !record.isOfficial,
                  let repository = try? MapRepository(name: record.name, url: record.id),
                  seen.insert(repository.id).inserted else { return nil }
            return repository
        }
    }

    func add(name: String, url: String) throws {
        let repository = try MapRepository(name: name, url: url)
        guard !repositories.contains(where: { $0.id == repository.id }) else { throw MapRepositoryError.duplicate }
        custom.append(repository)
        save()
    }

    func remove(_ repository: MapRepository) {
        guard !repository.isOfficial else { return }
        custom.removeAll { $0.id == repository.id }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(custom) { defaults?.set(data, forKey: Self.defaultsKey) }
    }
}

/// Read-only physical location of an installed pack. Byte enumeration lives in
/// the storage snapshot; this type prevents callers from reconstructing the
/// pack-store root or repeating a second directory layout.
struct InstalledPackResourceInventory: Equatable {
    var regionID: String
    var name: String
    var revision: String
    var directory: URL
}

/// One region pack advertised by the versioned online catalog. `id` mirrors
/// `regionID` so catalog rows and installed packs share one identity.
struct OnlineRegionPack: Decodable, Equatable, Identifiable {
    let regionID: String
    let name: String
    let revision: String
    /// Ordered list of source revisions this revision supersedes. Entries are
    /// opaque strings matched literally, never compared lexicographically.
    let replaces: [String]?
    let bytes: Int64
    let sha256: String
    let downloadURL: URL
    var id: String { regionID }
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
            guard pack.regionID.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil,
                  seen.insert(pack.regionID).inserted,
                  !pack.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !pack.revision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  (22...1_073_741_824).contains(pack.bytes),
                  pack.sha256.range(of: "^[A-Fa-f0-9]{64}$", options: .regularExpression) != nil,
                  pack.downloadURL.scheme?.lowercased() == "https",
                  let host = pack.downloadURL.host, !host.isEmpty else {
                throw OnlinePackCatalogError.invalidCatalog
            }
        }
        return catalog
    }
}

/// Resolves the catalog endpoint. Shipping builds only ever use the HTTPS URL
/// bundled in Info.plist; DEBUG builds additionally honor a
/// `-qa-pack-catalog-url <url>` launch argument for QA fixtures.
enum OnlinePackCatalogSource {
    static let infoDictionaryKey = "TrailMapPackCatalogURL"

    static var catalogURL: URL? {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let flag = arguments.firstIndex(of: "-qa-pack-catalog-url"),
           arguments.indices.contains(flag + 1),
           let url = MapRepository.normalizedCatalogURL(arguments[flag + 1]) {
            return url
        }
        #endif
        guard let raw = Bundle.main.object(forInfoDictionaryKey: infoDictionaryKey) as? String else { return nil }
        return MapRepository.normalizedCatalogURL(raw)
    }
}

/// Ephemeral-session catalog fetch and verified archive download. Both require
/// HTTP 200 on an HTTPS final URL; a 404 means the catalog is not published.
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

    /// Downloads `pack` into `directory` and returns the verified archive URL.
    /// The caller owns the returned file and must delete it when finished.
    /// `progress` receives the cumulative byte count as data arrives; it may be
    /// called from a delegate queue and must be safe for that context.
    static func download(_ pack: OnlineRegionPack, to directory: URL,
                         progress: (@Sendable (Int64) -> Void)? = nil,
                         verificationStarted: (@Sendable () -> Void)? = nil) async throws -> URL {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let delegate = ArchiveDownloadDelegate()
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
    var onProgress: (@Sendable (Int64) -> Void)?
    var continuation: CheckedContinuation<URL, Error>?
    private(set) var response: URLResponse?
    private var movedFile: URL?
    private var moveError: Error?

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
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
        if let error {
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

enum PackError: LocalizedError {
    case invalidManifest, path, size, checksum, duplicate, conflict, rollback

    var errorDescription: String? {
        switch self {
        case .invalidManifest: "This map pack manifest is not supported."
        case .path: "The map pack contains an invalid file path."
        case .size: "A map pack file is incomplete."
        case .checksum: "A map pack file failed its integrity check."
        case .duplicate: "This region and revision are already installed."
        case .conflict: "A different revision of this region is already installed."
        case .rollback: "The update failed and the previous version could not be restored. A backup copy was kept on this device."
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

@MainActor
final class OfflinePackStore: ObservableObject {
    @Published private(set) var packs: [InstalledRegionPack] = []
    @Published var message: String?
    @Published private(set) var transfers: [MapPackTransfer] = []
    private var transferTasks: [String: Task<Void, Never>] = [:]

    private let fileManager = FileManager.default
    private var root: URL
    private let hasIsolatedRoot: Bool
    lazy private(set) var repositoryPreferences = hasIsolatedRoot
        ? MapRepositoryPreferences(defaults: nil) : MapRepositoryPreferences.shared
    private var indexURL: URL { root.appendingPathComponent("packs.json") }
    private var stageURL: URL { root.appendingPathComponent(".staging", isDirectory: true) }

    init(root rootOverride: URL? = nil) {
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root = rootOverride ?? support.appendingPathComponent("TrailMap/Packs", isDirectory: true)
        hasIsolatedRoot = rootOverride != nil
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
    func install(from url: URL, expectedPack: OnlineRegionPack? = nil, repository: MapRepository? = nil) throws {
        guard repository == nil || expectedPack != nil else { throw PackError.invalidManifest }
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
        if let expectedPack {
            guard manifest.regionID == expectedPack.regionID,
                  manifest.revision == expectedPack.revision else { throw PackError.invalidManifest }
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

        guard manifest.mapSource(in: unpackURL) != nil else { throw PackError.invalidManifest }

        let destination = root.appendingPathComponent(manifest.id, isDirectory: true)
        let revisionURL = root.appendingPathComponent(".\(manifest.id)-\(UUID().uuidString)", isDirectory: true)
        try fileManager.moveItem(at: unpackURL, to: revisionURL)
        let installed = InstalledRegionPack(id: manifest.id, name: manifest.name, revision: manifest.revision,
                                            coverage: manifest.coverage, installedAt: Date(), bytes: total,
                                            catalogSourceID: repository?.id
                                                ?? packs.first { $0.id == manifest.id }?.catalogSourceID)
        // v1 rollback: the previous revision moves to a unique sibling backup,
        // the staged revision takes its place, and the index is saved before
        // registration. Any failure restores the backup; a failed restore keeps
        // the backup on disk and reports PackError.rollback. This is
        // recoverable in-process, not crash-atomic.
        let backupURL = root.appendingPathComponent(".\(manifest.id)-backup-\(UUID().uuidString)", isDirectory: true)
        var oldMovedToBackup = false
        var newMovedIntoPlace = false
        do {
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.moveItem(at: destination, to: backupURL)
                oldMovedToBackup = true
            }
            try fileManager.moveItem(at: revisionURL, to: destination)
            newMovedIntoPlace = true
            try save(packs.filter { $0.id != installed.id } + [installed])
            IncludedRouteCatalogLoader.clearCache()
            RegionIconLookup.invalidate(regionID: installed.id)
            registerSource(for: installed)
            if oldMovedToBackup { try? fileManager.removeItem(at: backupURL) }
        } catch {
            if newMovedIntoPlace {
                try? fileManager.removeItem(at: destination)
            } else {
                try? fileManager.removeItem(at: revisionURL)
            }
            if oldMovedToBackup {
                do {
                    try fileManager.moveItem(at: backupURL, to: destination)
                } catch {
                    throw PackError.rollback
                }
            }
            throw error
        }
    }

    /// Catalog download/update that outlives the installer sheet. At most one
    /// task runs per region; `install` revalidates catalog state, so a stale
    /// transfer cannot overwrite a revision it did not authorize.
    func startDownload(_ pack: OnlineRegionPack, from repository: MapRepository) {
        let id = pack.regionID.lowercased()
        guard transferTasks[id] == nil else { return }
        let state = catalogState(for: pack, from: repository)
        guard state == .download || state == .update else { return }
        transfers.removeAll { $0.id == id }
        transfers.append(MapPackTransfer(id: id, name: pack.name, isUpdate: state == .update,
                                         bytesExpected: pack.bytes))
        transferTasks[id] = Task { @MainActor [weak self] in
            defer {
                if let self { self.transferTasks[id] = nil }
            }
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("TrailMapPackDownloads", isDirectory: true)
            do {
                let archive = try await OnlineRegionPackCatalogClient.download(pack, to: directory, progress: { received in
                    Task { @MainActor [weak self] in
                        guard let self,
                              let index = self.transfers.firstIndex(where: { $0.id == id }),
                              self.transfers[index].phase == .downloading else { return }
                        self.transfers[index].bytesReceived = received
                    }
                }, verificationStarted: {
                    Task { @MainActor [weak self] in
                        self?.setTransferPhase(.verifying, for: id)
                    }
                })
                defer { try? FileManager.default.removeItem(at: archive) }
                try Task.checkCancellation()
                guard let self else { return }
                self.setTransferPhase(.installing, for: id)
                await Task.yield()
                try self.install(from: archive, expectedPack: pack, repository: repository)
                self.transfers.removeAll { $0.id == id }
            } catch {
                guard let self else { return }
                if error is CancellationError || (error as? URLError)?.code == .cancelled {
                    self.transfers.removeAll { $0.id == id }
                } else if let index = self.transfers.firstIndex(where: { $0.id == id }) {
                    self.transfers[index].error = error.localizedDescription
                }
            }
        }
    }

    private func setTransferPhase(_ phase: MapPackTransfer.Phase, for id: String) {
        guard let index = transfers.firstIndex(where: { $0.id == id }),
              transfers[index].error == nil else { return }
        transfers[index].phase = phase
    }

    /// Cancels an active transfer — its row clears when the task exits — or
    /// dismisses a finished row that carries an error for retry.
    func cancelOrDismissTransfer(_ id: String) {
        if let task = transferTasks[id] {
            task.cancel()
        } else {
            transfers.removeAll { $0.id == id }
        }
    }

    func remove(_ pack: InstalledRegionPack) {
        do {
            try fileManager.removeItem(at: root.appendingPathComponent(pack.id, isDirectory: true))
            try save(packs.filter { $0.id != pack.id })
            RegionIconLookup.invalidate(regionID: pack.id)
            RegionMapRegistry.unregister(regionID: pack.id)
            IncludedRouteCatalogLoader.clearCache()
            RegionMapRegistry.registerBuiltIns()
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

    func refreshRegisteredSources() {
        for pack in packs { registerSource(for: pack) }
    }

    private func registerSource(for pack: InstalledRegionPack) {
        let directory = packageDirectory(for: pack)
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("manifest.json")),
              let manifest = try? JSONDecoder().decode(RegionPackManifest.self, from: data),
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
            let chunk = handle.readData(ofLength: 1_048_576)
            if chunk.isEmpty { break }
            digest.update(data: chunk)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func sha256(of url: URL) throws -> String {
        try Self.sha256(of: url)
    }

    private func save(_ records: [InstalledRegionPack]) throws {
        let data = try JSONEncoder().encode(records)
        try data.write(to: indexURL, options: .atomic)
        packs = records.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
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
                if let official = preferences.official {
                    repositoryRow(official)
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
            Text(repository.isOfficial ? "Built-in · Thompson818/trailmap-region-packs" : repository.id)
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
    @State private var pendingRemoval: InstalledRegionPack?
    @State private var selectedRepositoryID: String?
    @State private var retry = UUID()
    @State private var catalogResult: (request: CatalogRequest, result: Result<OnlineRegionPackCatalog, Error>)?
    @Environment(\.dismiss) private var dismiss

    private struct CatalogRequest: Equatable {
        let url: URL?
        let retry: UUID
    }

    init(store: OfflinePackStore) {
        self.store = store
        preferences = store.repositoryPreferences
    }

    private var selectedRepository: MapRepository? {
        preferences.repositories.first { $0.id == selectedRepositoryID } ?? preferences.repositories.first
    }

    private var catalogRequest: CatalogRequest {
        CatalogRequest(url: selectedRepository?.catalogURL, retry: retry)
    }

    private var sortedPacks: [InstalledRegionPack] {
        store.packs.sorted {
            if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
            return $0.id < $1.id
        }
    }

    private func loadCatalog(_ request: CatalogRequest) async {
        guard let url = request.url, !Task.isCancelled, request == catalogRequest else { return }
        catalogResult = nil
        let result: Result<OnlineRegionPackCatalog, Error>
        do {
            result = .success(try await OnlineRegionPackCatalogClient.fetchCatalog(from: url))
        } catch {
            result = .failure(error)
        }
        guard !Task.isCancelled, request == catalogRequest else { return }
        catalogResult = (request, result)
    }

    private func catalogRow(_ pack: OnlineRegionPack, from repository: MapRepository) -> some View {
        let state = store.catalogState(for: pack, from: repository)
        let transfer = store.transfers.first { $0.id == pack.id.lowercased() }
        let transferActive = transfer?.error == nil && transfer != nil
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(pack.name).font(.body.weight(.medium)).lineLimit(1)
                if let transfer, transferActive {
                    ProgressView(value: transfer.phase == .downloading ? transfer.progress : nil, total: 1)
                        .progressViewStyle(.linear)
                        .tint(Palette.orange)
                    Text(transfer.statusText)
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(ByteCountFormatter.string(fromByteCount: pack.bytes, countStyle: .file))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if transferActive {
                Button("Cancel") { store.cancelOrDismissTransfer(pack.id.lowercased()) }
                    .font(.subheadline)
            } else if state == .installed {
                Text("Installed").font(.subheadline).foregroundStyle(.secondary)
            } else if state == .differentRevision {
                Text("Different revision installed").font(.caption).foregroundStyle(.secondary)
            } else {
                Button(state == .update ? "Update" : "Download") { store.startDownload(pack, from: repository) }
                    .font(.subheadline.weight(.semibold))
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func removalConfirmation(for pack: InstalledRegionPack) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Remove \(pack.name)?")
                .font(.subheadline.weight(.semibold))
            Text("Downloaded region data will be removed. Embedded bundled data, when present, remains on this device.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button("Cancel", role: .cancel) { pendingRemoval = nil }
                Spacer()
                Button("Remove pack", role: .destructive) {
                    store.remove(pack)
                    pendingRemoval = nil
                }
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
    }

    var body: some View {
        let request = catalogRequest
        List {
            Section {
                ForEach(sortedPacks) { pack in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(pack.name)
                                .font(.body.weight(.medium))
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(ByteCountFormatter.string(fromByteCount: pack.bytes, countStyle: .file))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        if pendingRemoval?.id == pack.id {
                            removalConfirmation(for: pack)
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button {
                            pendingRemoval = pack
                        } label: {
                            Label("Remove", systemImage: "trash")
                        }
                        .tint(.red)
                    }
                    .accessibilityActions {
                        Button("Request removal") { pendingRemoval = pack }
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
                if let repository = selectedRepository {
                    Picker("Repository", selection: Binding(
                        get: { selectedRepository?.id ?? "" },
                        set: {
                            selectedRepositoryID = $0
                            retry = UUID()
                        }
                    )) {
                        ForEach(preferences.repositories) { source in
                            Text(source.name).tag(source.id)
                        }
                    }
                    if let catalogResult, catalogResult.request == request {
                        switch catalogResult.result {
                        case .success(let catalog):
                            if catalog.packs.isEmpty {
                                Text("No online map packs are published yet.").foregroundStyle(.secondary)
                            }
                            ForEach(catalog.packs) { pack in catalogRow(pack, from: repository) }
                        case .failure(let error):
                            Text(error.localizedDescription).font(.subheadline).foregroundStyle(.secondary)
                            Button("Try again") { retry = UUID() }
                        }
                    } else {
                        ProgressView("Checking for online map packs…")
                    }
                } else {
                    Text(OnlinePackCatalogError.notConfigured.errorDescription ?? "")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            } header: {
                Text("Available to download")
            } footer: {
                Text("Online map packs download over HTTPS and are verified before they are installed.")
            }
            Section {
                Button { importing = true } label: {
                    Label("Install map pack from Files", systemImage: "square.and.arrow.down")
                }
            }
        }
        .navigationTitle("Offline maps")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .task(id: request) { await loadCatalog(request) }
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
