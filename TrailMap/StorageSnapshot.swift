import Foundation

private enum StorageFileKey: Hashable {
    case filesystem(system: UInt64, file: UInt64)
    case path(String)
}

private struct StorageScanOutcome: Equatable {
    var bytes: Int64 = 0
    var fileCount = 0
    var isPartial = false
    var usesLogicalSizeFallback = false

    mutating func merge(_ other: StorageScanOutcome) {
        bytes += other.bytes
        fileCount += other.fileCount
        isPartial = isPartial || other.isPartial
        usesLogicalSizeFallback = usesLogicalSizeFallback || other.usesLogicalSizeFallback
    }
}

/// Single-pass regular-file scanner shared by every row in one snapshot.
/// Symlinks are never followed. Files are deduplicated globally by device+inode
/// when available, with the standardized path as the documented fallback.
private final class StorageSnapshotScanner {
    private let fileManager: FileManager
    private var seen = Set<StorageFileKey>()
    private let keys: [URLResourceKey] = [
        .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey,
        .fileSizeKey, .fileAllocatedSizeKey, .totalFileAllocatedSizeKey
    ]

    init(fileManager: FileManager) {
        self.fileManager = fileManager
    }

    private func identity(for url: URL) -> StorageFileKey {
        if let attributes = try? fileManager.attributesOfItem(atPath: url.path),
           let system = (attributes[.systemNumber] as? NSNumber)?.uint64Value,
           let file = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value {
            return .filesystem(system: system, file: file)
        }
        return .path(url.standardizedFileURL.path)
    }

    /// Scan one regular file. `missingIsPartial` distinguishes files an owner
    /// expects from optional legacy files whose absence is normal.
    func scanFile(_ originalURL: URL, missingIsPartial: Bool) -> StorageScanOutcome {
        var outcome = StorageScanOutcome()
        // URL caches resource values. Snapshots can be recaptured after a
        // deletion using the same input URL value, so always drop that cache
        // before attributing bytes or marking the row partial.
        var url = originalURL
        url.removeAllCachedResourceValues()
        guard let values = try? url.resourceValues(forKeys: Set(keys)) else {
            outcome.isPartial = missingIsPartial
            return outcome
        }
        guard values.isSymbolicLink != true else {
            // A symlink inside a managed store is not followed. Report partial
            // rather than presenting the resulting undercount as exact.
            outcome.isPartial = true
            return outcome
        }
        guard values.isRegularFile == true else {
            outcome.isPartial = true
            return outcome
        }

        let key = identity(for: url)
        guard seen.insert(key).inserted else { return outcome }

        var bytes: Int64?
        var logicalFallback = false
        if let allocated = values.totalFileAllocatedSize {
            bytes = Int64(allocated)
        } else if let allocated = values.fileAllocatedSize {
            bytes = Int64(allocated)
        } else if let size = values.fileSize {
            bytes = Int64(size)
            logicalFallback = true
        }
        guard let bytes else {
            outcome.isPartial = true
            return outcome
        }
        outcome.bytes = max(0, bytes)
        outcome.fileCount = 1
        outcome.usesLogicalSizeFallback = logicalFallback
        return outcome
    }

    /// Recursively scan a real directory without following symlink children.
    /// Directory entries themselves are not byte rows because the contract is
    /// regular-file allocated bytes.
    func scanDirectory(_ originalURL: URL, missingIsPartial: Bool) -> StorageScanOutcome {
        var outcome = StorageScanOutcome()
        var url = originalURL
        url.removeAllCachedResourceValues()
        guard let values = try? url.resourceValues(forKeys: Set(keys)) else {
            outcome.isPartial = missingIsPartial
            return outcome
        }
        guard values.isSymbolicLink != true else {
            outcome.isPartial = true
            return outcome
        }
        if values.isRegularFile == true {
            return scanFile(url, missingIsPartial: missingIsPartial)
        }
        guard values.isDirectory == true else {
            outcome.isPartial = true
            return outcome
        }
        guard let children = try? fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: keys) else {
            outcome.isPartial = true
            return outcome
        }
        for child in children.sorted(by: { $0.path < $1.path }) {
            var freshChild = child
            freshChild.removeAllCachedResourceValues()
            guard let childValues = try? freshChild.resourceValues(forKeys: Set(keys)) else {
                outcome.isPartial = true
                continue
            }
            if childValues.isSymbolicLink == true {
                outcome.isPartial = true
            } else if childValues.isDirectory == true {
                outcome.merge(scanDirectory(child, missingIsPartial: true))
            } else {
                outcome.merge(scanFile(child, missingIsPartial: true))
            }
        }
        return outcome
    }
}

/// Typed, scoped inventory of offline map and custom-route bytes.
///
/// The snapshot is intentionally independent of SwiftUI. Build it once from a
/// task/utility context after install/remove/save/delete/relink settles, keep
/// the value in state, and publish it on main. Rows store raw bytes; formatting
/// is a display-layer concern. Assigned custom-route bytes are folded into the
/// owning region or imported-map row rather than appearing as separate storage
/// items. `totalBytes` is always the exact unrounded sum of the rows in this
/// value.
struct StorageSnapshot: Equatable {
    enum RowKind: String, Equatable {
        case region
        case importedMap
        case unassignedRoutes
        case sharedRouteStore
    }

    struct Row: Identifiable, Equatable {
        var id: String
        var kind: RowKind
        var name: String
        var bytes: Int64
        var fileCount: Int
        var isPartial: Bool
        var usesLogicalSizeFallback: Bool
        /// Canonical region key for `.region` rows.
        var regionID: String? = nil
        /// Additional allocated bytes attributed to embedded bundle files.
        /// A hardlink may make one side zero because shared allocation can only
        /// be counted once in the global snapshot.
        var bundledBytes: Int64? = nil
        /// Additional allocated bytes attributed to removable installed-pack files.
        var installedBytes: Int64? = nil
    }

    struct RegionInput: Equatable, Sendable {
        var regionID: String
        var name: String
        var bundledDirectory: URL? = nil
        var installedDirectory: URL? = nil
    }

    struct ImportedMapInput: Equatable, Sendable {
        var mapID: UUID
        var name: String
        var fileURL: URL
    }

    struct SavedRouteInput: Equatable, Sendable {
        var routeID: String
        var name: String
        /// Library map UUID for the owner. For an imported-PDF owner this is
        /// also the key of the imported-map row receiving the route bytes.
        var ownerMapID: UUID?
        var ownerMapName: String?
        /// Canonical region key when the owner is a region/map-pack row. This
        /// takes precedence over `ownerMapID`, whose UUID is the library map
        /// record rather than the region storage row key.
        var ownerRegionID: String? = nil
        var v2URL: URL
        var legacyURL: URL
    }

    struct Input: Equatable, Sendable {
        var regions: [RegionInput] = []
        var importedMaps: [ImportedMapInput] = []
        var savedRoutes: [SavedRouteInput] = []
        var orphanedRouteFileURLs: [URL] = []
        var sharedRouteFileURLs: [URL] = []
        /// Set when an owner could not even enumerate part of its inventory.
        var inventoryPartial = false
    }

    var rows: [Row]
    var totalBytes: Int64
    var isPartial: Bool
    var usesLogicalSizeFallback: Bool
    var generatedAt: Date

    private static func sortedRegions(_ input: [RegionInput]) -> [RegionInput] {
        input.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.regionID < $1.regionID : order == .orderedAscending
        }
    }

    private static func sortedImportedMaps(_ input: [ImportedMapInput]) -> [ImportedMapInput] {
        input.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.mapID.uuidString < $1.mapID.uuidString : order == .orderedAscending
        }
    }

    private static func sortedSavedRoutes(_ input: [SavedRouteInput]) -> [SavedRouteInput] {
        input.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.routeID < $1.routeID : order == .orderedAscending
        }
    }

    /// Build one snapshot in a single enumeration pass. Repeated paths and
    /// hardlinks share the scanner, so their filesystem allocation is counted
    /// once. When a hardlink crosses owners it is attributed to the first
    /// deterministic owner encounter; the total remains correct because the
    /// shared extent has no meaningful per-owner allocation.
    static func make(_ input: Input, fileManager: FileManager = .default, generatedAt: Date = Date()) -> StorageSnapshot {
        let scanner = StorageSnapshotScanner(fileManager: fileManager)
        var rows: [Row] = []
        var regionRowIndices: [String: Int] = [:]
        var importedRowIndices: [UUID: Int] = [:]

        for region in sortedRegions(input.regions) {
            var bundled: StorageScanOutcome? = nil
            if let directory = region.bundledDirectory {
                bundled = scanner.scanDirectory(directory, missingIsPartial: true)
            }
            var installed: StorageScanOutcome? = nil
            if let directory = region.installedDirectory {
                installed = scanner.scanDirectory(directory, missingIsPartial: true)
            }
            var outcome = StorageScanOutcome()
            if let bundled { outcome.merge(bundled) }
            if let installed { outcome.merge(installed) }
            regionRowIndices[region.regionID] = rows.count
            rows.append(Row(id: "region:\(region.regionID)",
                            kind: .region,
                            name: region.name,
                            bytes: outcome.bytes,
                            fileCount: outcome.fileCount,
                            isPartial: outcome.isPartial,
                            usesLogicalSizeFallback: outcome.usesLogicalSizeFallback,
                            regionID: region.regionID,
                            bundledBytes: bundled?.bytes,
                            installedBytes: installed?.bytes))
        }

        for map in sortedImportedMaps(input.importedMaps) {
            let outcome = scanner.scanFile(map.fileURL, missingIsPartial: true)
            importedRowIndices[map.mapID] = rows.count
            rows.append(Row(id: "imported-map:\(map.mapID.uuidString)",
                            kind: .importedMap,
                            name: map.name,
                            bytes: outcome.bytes,
                            fileCount: outcome.fileCount,
                            isPartial: outcome.isPartial,
                            usesLogicalSizeFallback: outcome.usesLogicalSizeFallback))
        }

        func scanRouteFiles(_ route: SavedRouteInput) -> StorageScanOutcome {
            var outcome = scanner.scanFile(route.v2URL, missingIsPartial: false)
            outcome.merge(scanner.scanFile(route.legacyURL, missingIsPartial: false))
            // A decoded route with neither a current archive nor a surviving
            // legacy file is not a complete inventory, even though either file
            // individually is optional during migration.
            if outcome.fileCount == 0 && !outcome.isPartial { outcome.isPartial = true }
            return outcome
        }

        func merge(_ outcome: StorageScanOutcome, intoRowAt index: Int) {
            rows[index].bytes += outcome.bytes
            rows[index].fileCount += outcome.fileCount
            rows[index].isPartial = rows[index].isPartial || outcome.isPartial
            rows[index].usesLogicalSizeFallback = rows[index].usesLogicalSizeFallback || outcome.usesLogicalSizeFallback
        }

        // Assigned route bytes belong to their owning offline map row; they are
        // never emitted as separate Storage Used rows. Region ownership takes
        // precedence because a region map's UUID is not the region row key.
        var assignedToRegions: [String: StorageScanOutcome] = [:]
        var assignedToImportedMaps: [UUID: StorageScanOutcome] = [:]
        var unassigned = StorageScanOutcome()
        for route in sortedSavedRoutes(input.savedRoutes) {
            let outcome = scanRouteFiles(route)
            if let ownerRegionID = route.ownerRegionID, !ownerRegionID.isEmpty {
                var target = assignedToRegions[ownerRegionID] ?? StorageScanOutcome()
                target.merge(outcome)
                assignedToRegions[ownerRegionID] = target
            } else if let ownerMapID = route.ownerMapID {
                var target = assignedToImportedMaps[ownerMapID] ?? StorageScanOutcome()
                target.merge(outcome)
                assignedToImportedMaps[ownerMapID] = target
            } else {
                unassigned.merge(outcome)
            }
        }

        // A consistent library inventory always has the owning row. If a caller
        // supplies inconsistent input, keep the scanned bytes in the unassigned
        // aggregate rather than dropping them from the total.
        for (regionID, outcome) in assignedToRegions {
            if let index = regionRowIndices[regionID] {
                merge(outcome, intoRowAt: index)
            } else {
                unassigned.merge(outcome)
            }
        }
        for (mapID, outcome) in assignedToImportedMaps {
            if let index = importedRowIndices[mapID] {
                merge(outcome, intoRowAt: index)
            } else {
                unassigned.merge(outcome)
            }
        }

        for url in input.orphanedRouteFileURLs.sorted(by: { $0.path < $1.path }) {
            unassigned.merge(scanner.scanFile(url, missingIsPartial: true))
        }
        if unassigned.fileCount > 0 || unassigned.isPartial {
            rows.append(Row(id: "unassigned-routes",
                            kind: .unassignedRoutes,
                            name: "Unassigned routes",
                            bytes: unassigned.bytes,
                            fileCount: unassigned.fileCount,
                            isPartial: unassigned.isPartial,
                            usesLogicalSizeFallback: unassigned.usesLogicalSizeFallback))
        }

        var shared = StorageScanOutcome()
        for url in input.sharedRouteFileURLs.sorted(by: { $0.path < $1.path }) {
            shared.merge(scanner.scanFile(url, missingIsPartial: true))
        }
        if shared.fileCount > 0 || shared.isPartial {
            rows.append(Row(id: "shared-route-store",
                            kind: .sharedRouteStore,
                            name: "Shared route data",
                            bytes: shared.bytes,
                            fileCount: shared.fileCount,
                            isPartial: shared.isPartial,
                            usesLogicalSizeFallback: shared.usesLogicalSizeFallback))
        }

        let total = rows.reduce(Int64(0)) { $0 + $1.bytes }
        return StorageSnapshot(rows: rows,
                               totalBytes: total,
                               isPartial: input.inventoryPartial || rows.contains(where: \.isPartial),
                               usesLogicalSizeFallback: rows.contains(where: \.usesLogicalSizeFallback),
                               generatedAt: generatedAt)
    }

    #if os(iOS)
    /// Collect real owner locations on the actor that owns them. This lightweight
    /// input contains no byte counts and no SwiftUI state.
    @MainActor
    static func inventoryInput(library: MapLibrary, packStore: OfflinePackStore) -> Input {
        var regions: [String: RegionInput] = [:]
        for bundled in RegionMapRegistry.bundledResourceInventories {
            regions[bundled.regionID] = RegionInput(regionID: bundled.regionID,
                                                    name: bundled.name,
                                                    bundledDirectory: bundled.directory,
                                                    installedDirectory: regions[bundled.regionID]?.installedDirectory)
        }
        for installed in packStore.resourceInventories {
            var row = regions[installed.regionID] ?? RegionInput(regionID: installed.regionID, name: installed.name)
            row.name = installed.name
            row.installedDirectory = installed.directory
            regions[installed.regionID] = row
        }

        let inventory = library.storageInventory()
        return Input(regions: Array(regions.values),
                     importedMaps: inventory.importedMaps.map {
                         ImportedMapInput(mapID: $0.map.id, name: $0.map.name, fileURL: $0.url)
                     },
                     savedRoutes: inventory.savedRoutes.map {
                         SavedRouteInput(routeID: $0.route.id,
                                         name: $0.route.name,
                                         ownerMapID: $0.ownership.assignedMap?.id,
                                         ownerMapName: $0.ownership.assignedMap?.name,
                                         ownerRegionID: $0.ownership.assignedMap?.regionID,
                                         v2URL: $0.location.v2URL,
                                         legacyURL: $0.location.legacyURL)
                     },
                     orphanedRouteFileURLs: inventory.orphanedRouteFiles,
                     sharedRouteFileURLs: inventory.sharedRouteFiles,
                     inventoryPartial: inventory.routeStoreEnumerationPartial)
    }

    /// Build a snapshot with recursive byte enumeration on a utility task.
    /// Callers should invoke this once after install/remove/save/delete/relink
    /// settles and publish the returned value on main; never call it from `body`.
    static func capture(library: MapLibrary, packStore: OfflinePackStore) async -> StorageSnapshot {
        let input = await inventoryInput(library: library, packStore: packStore)
        return await Task.detached(priority: .utility) {
            make(input)
        }.value
    }
    #endif
}
