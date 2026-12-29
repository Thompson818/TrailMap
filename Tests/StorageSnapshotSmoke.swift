import Foundation

@main struct StorageSnapshotSmoke {
    private static func write(_ bytes: Int, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x5a, count: bytes).write(to: url, options: .atomic)
    }

    private static func allocated(_ url: URL) throws -> Int64 {
        let values = try url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey])
        if let value = values.totalFileAllocatedSize { return Int64(value) }
        if let value = values.fileAllocatedSize { return Int64(value) }
        return Int64(values.fileSize ?? 0)
    }

    private static func row(_ snapshot: StorageSnapshot, _ id: String) -> StorageSnapshot.Row {
        guard let row = snapshot.rows.first(where: { $0.id == id }) else { fatalError("missing row \(id)") }
        return row
    }

    static func main() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("TrailMapStorageSnapshotSmoke-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let bundled = root.appendingPathComponent("bundle/region-a", isDirectory: true)
        let installed = root.appendingPathComponent("installed/region-a", isDirectory: true)
        let bundleBase = bundled.appendingPathComponent("base.pmtiles")
        let bundleRoutes = bundled.appendingPathComponent("routes.sqlite")
        let installedBase = installed.appendingPathComponent("base.pmtiles")
        let installedHardlink = installed.appendingPathComponent("routes-copy.sqlite")
        let pdf = root.appendingPathComponent("maps/imported.pdf")
        let regionRouteV2 = root.appendingPathComponent("routes/v2/region-owned.trailmaproute")
        let regionRouteLegacy = root.appendingPathComponent("routes/Documents/region-owned.json")
        let importedRouteV2 = root.appendingPathComponent("routes/v2/imported-owned.trailmaproute")
        let importedRouteLegacy = root.appendingPathComponent("routes/Documents/imported-owned.json")
        let unassignedV2 = root.appendingPathComponent("routes/v2/unassigned.trailmaproute")
        let orphan = root.appendingPathComponent("routes/v2/orphan.trailmaproute")
        let shared = root.appendingPathComponent("routes/routes.json")

        try write(100, to: bundleBase)
        try write(200, to: bundleRoutes)
        try write(300, to: installedBase)
        try fileManager.linkItem(at: bundleRoutes, to: installedHardlink)
        try write(500, to: pdf)
        try write(100, to: regionRouteV2)
        try write(50, to: regionRouteLegacy)
        try write(120, to: importedRouteV2)
        // The imported route's surviving legacy file is a hardlink to its v2
        // archive. It must not be counted a second time in the owner row.
        try fileManager.linkItem(at: importedRouteV2, to: importedRouteLegacy)
        try write(70, to: unassignedV2)
        try write(30, to: orphan)
        try write(20, to: shared)

        let regionOwnerMapID = UUID()
        let importedID = UUID()
        let input = StorageSnapshot.Input(
            regions: [StorageSnapshot.RegionInput(regionID: "region-a", name: "Region A",
                                                  bundledDirectory: bundled,
                                                  installedDirectory: installed)],
            importedMaps: [StorageSnapshot.ImportedMapInput(mapID: importedID, name: "Imported", fileURL: pdf)],
            savedRoutes: [
                StorageSnapshot.SavedRouteInput(routeID: "region-owned", name: "Region Owned",
                                                ownerMapID: regionOwnerMapID, ownerMapName: "Region A",
                                                ownerRegionID: "region-a",
                                                v2URL: regionRouteV2, legacyURL: regionRouteLegacy),
                StorageSnapshot.SavedRouteInput(routeID: "imported-owned", name: "Imported Owned",
                                                ownerMapID: importedID, ownerMapName: "Imported",
                                                ownerRegionID: nil,
                                                v2URL: importedRouteV2, legacyURL: importedRouteLegacy),
                StorageSnapshot.SavedRouteInput(routeID: "unassigned", name: "Unassigned",
                                                ownerMapID: nil, ownerMapName: nil,
                                                ownerRegionID: nil,
                                                v2URL: unassignedV2,
                                                legacyURL: root.appendingPathComponent("routes/Documents/missing.json"))
            ],
            orphanedRouteFileURLs: [orphan],
            sharedRouteFileURLs: [shared],
            inventoryPartial: false)
        let snapshot = StorageSnapshot.make(input, generatedAt: Date(timeIntervalSince1970: 0))

        let physicalRegionBytes = try allocated(bundleBase) + allocated(bundleRoutes) + allocated(installedBase)
        let regionRouteBytes = try allocated(regionRouteV2) + allocated(regionRouteLegacy)
        // The legacy hardlink is the same allocation as the v2 archive, so the
        // route contributes its bytes exactly once.
        let importedRouteBytes = try allocated(importedRouteV2)
        let importedPDFBytes = try allocated(pdf)
        let expectedRegion = physicalRegionBytes + regionRouteBytes
        let expectedImported = importedPDFBytes + importedRouteBytes
        let expectedUnassigned = try allocated(unassignedV2) + allocated(orphan)
        let expectedShared = try allocated(shared)
        let expectedTotal = expectedRegion + expectedImported + expectedUnassigned + expectedShared

        let expectedBundledProvenance = try allocated(bundleBase) + allocated(bundleRoutes)
        let expectedInstalledProvenance = try allocated(installedBase)
        let region = row(snapshot, "region:region-a")
        let imported = row(snapshot, "imported-map:\(importedID.uuidString)")

        precondition(!snapshot.rows.contains(where: { $0.id.hasPrefix("saved-route:") }),
                     "assigned routes must not appear as separate Storage Used rows")
        precondition(!snapshot.rows.contains(where: { $0.name == "Region Owned" || $0.name == "Imported Owned" }),
                     "assigned route names must not become independent storage rows")
        precondition(region.bytes == expectedRegion)
        precondition(region.bytes - physicalRegionBytes == regionRouteBytes,
                     "region-owned route bytes must be folded exactly once into the region row")
        precondition(imported.bytes == expectedImported)
        precondition(imported.bytes - importedPDFBytes == importedRouteBytes,
                     "imported-owned route bytes must be folded exactly once into the imported-map row")
        precondition(imported.fileCount == 2,
                     "the imported PDF and route archive count once; the hardlinked legacy file must not double count")
        precondition(region.bundledBytes == expectedBundledProvenance)
        precondition(region.installedBytes == expectedInstalledProvenance,
                     "distinct installed pack bytes must remain separate even though the pack hardlink is deduped")
        precondition(!region.isPartial)
        precondition(!imported.isPartial)
        precondition(row(snapshot, "unassigned-routes").bytes == expectedUnassigned)
        precondition(row(snapshot, "shared-route-store").bytes == expectedShared)
        precondition(snapshot.totalBytes == expectedTotal)
        precondition(snapshot.totalBytes == snapshot.rows.reduce(Int64(0)) { $0 + $1.bytes })
        precondition(!snapshot.isPartial)
        precondition(!snapshot.rows.contains(where: { $0.name.contains("routes-copy") }),
                     "included SQLite and hardlink copies must not produce independent rows")

        // Missing managed files and symlinks are partial, never silent exact totals.
        try fileManager.removeItem(at: pdf)
        let missingSnapshot = StorageSnapshot.make(input, generatedAt: Date(timeIntervalSince1970: 0))
        let missingRow = row(missingSnapshot, "imported-map:\(importedID.uuidString)")
        precondition(missingRow.isPartial)
        precondition(missingSnapshot.isPartial)
        precondition(missingSnapshot.totalBytes == missingSnapshot.rows.reduce(Int64(0)) { $0 + $1.bytes })

        try write(500, to: pdf)
        try fileManager.createSymbolicLink(at: bundled.appendingPathComponent("linked-base.pmtiles"), withDestinationURL: bundleBase)
        let symlinkSnapshot = StorageSnapshot.make(input, generatedAt: Date(timeIntervalSince1970: 0))
        precondition(row(symlinkSnapshot, "region:region-a").isPartial)
        precondition(symlinkSnapshot.totalBytes == symlinkSnapshot.rows.reduce(Int64(0)) { $0 + $1.bytes })

        print("storage-snapshot smoke OK")
    }
}
