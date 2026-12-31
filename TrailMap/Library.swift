import SwiftUI
import PDFKit
import CoreLocation
import OSLog
import CryptoKit

struct MapRecord: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    let reference: GeoReference
    var checksum: String?
    var originalFilename: String? = nil
    var regionID: String? = nil
    static func ==(a: Self, b: Self) -> Bool { a.id == b.id }
    var filename: String { id.uuidString + ".pdf" }
}

enum RouteMapCoverage: Equatable {
    case none, partial, full
}

/// Resolution of a custom route to the one library map allowed to offer it.
///
/// An explicit persisted link is authoritative whenever its map record exists,
/// even if overlap is partial. A link whose target record is absent is preserved
/// but makes the route unassigned until that map returns; it is never treated as
/// permission to offer the route elsewhere. Unlinked routes may be inferred only
/// when geometry coverage has one unambiguous owner. Inference is purely
/// presentational/reporting state and never writes `routeMapLinks`.
enum CustomRouteOwnership: Equatable {
    enum UnassignedReason: String, Equatable {
        case noCoverage
        case ambiguousCoverage
    }

    case explicit(map: MapRecord)
    case inferred(map: MapRecord, coverage: RouteMapCoverage)
    case missingLinkedMap(mapID: String)
    case unassigned(reason: UnassignedReason)

    /// The owning map when this route may be offered under exactly one map.
    var assignedMap: MapRecord? {
        switch self {
        case .explicit(let map): map
        case .inferred(let map, _): map
        case .missingLinkedMap, .unassigned: nil
        }
    }

    /// Whether the route belongs in the Library unassigned aggregate. Missing
    /// explicit targets are intentionally included here while their link persists.
    var isUnassigned: Bool { assignedMap == nil }

    /// Pure ownership decision shared by the library and host tests. `maps` is
    /// the library record list used to resolve explicit IDs; `coverageCandidates`
    /// must contain only available maps whose geometry coverage is not `.none`.
    /// The function performs no file IO and never mutates links.
    static func resolve(explicitLinkedMapID: String?, maps: [MapRecord],
                        coverageCandidates: [(map: MapRecord, coverage: RouteMapCoverage)]) -> CustomRouteOwnership {
        if let linkedID = explicitLinkedMapID {
            if let linked = maps.first(where: { $0.id.uuidString == linkedID }) {
                return .explicit(map: linked)
            }
            return .missingLinkedMap(mapID: linkedID)
        }

        let full = coverageCandidates.filter { $0.coverage == .full }
        if full.count == 1, let owner = full.first {
            return .inferred(map: owner.map, coverage: .full)
        }
        if full.count > 1 {
            return .unassigned(reason: .ambiguousCoverage)
        }
        let partial = coverageCandidates.filter { $0.coverage == .partial }
        if partial.count == 1, let owner = partial.first {
            return .inferred(map: owner.map, coverage: .partial)
        }
        if partial.count > 1 {
            return .unassigned(reason: .ambiguousCoverage)
        }
        return .unassigned(reason: .noCoverage)
    }
}

/// Exact managed locations for one custom route. `v2URL` is the current archive;
/// `legacyURL` is the surviving per-route legacy JSON location that may or may
/// not exist after migration. The URLs are read-only inventory information and
/// must not be used as a second save path implementation.
struct SavedRouteStorageLocation: Equatable {
    var v2URL: URL
    var legacyURL: URL
}

struct ImportedMapStorageEntry: Equatable {
    var map: MapRecord
    var url: URL
}

struct SavedRouteStorageEntry: Equatable {
    var route: TrailRoute
    var location: SavedRouteStorageLocation
    var ownership: CustomRouteOwnership
}

/// Read-only inventory of the files owned by `MapLibrary`. Byte accounting is
/// centralized in `StorageSnapshot`; this type only exposes real locations.
struct LibraryStorageInventory: Equatable {
    var importedMaps: [ImportedMapStorageEntry]
    var savedRoutes: [SavedRouteStorageEntry]
    /// Route-shaped files that could not be matched to a decoded route ID
    /// (SHA-256 route filenames are one-way). They still occupy storage and are
    /// reported through the unassigned aggregate.
    var orphanedRouteFiles: [URL]
    /// Shared route-store files such as the legacy multi-route index. They are
    /// never divided across guessed per-route owners.
    var sharedRouteFiles: [URL]
    /// True when a route-store directory itself could not be enumerated.
    var routeStoreEnumerationPartial: Bool
}

@MainActor final class MapLibrary: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var maps: [MapRecord] = []
    @Published var routes: [TrailRoute] = [] {
        didSet { routeCoverageCache.removeAll() }
    }
    @Published var active: MapRecord?
    @Published var location: CLLocation?
    @Published var heading: CLHeading?
    @Published var matches: [MapRecord] = []
    @Published var message: String?
    private struct RouteCoverageKey: Hashable {
        let routeID: String
        let mapID: UUID
        let west: Double?
        let south: Double?
        let east: Double?
        let north: Double?
    }
    private var routeCoverageCache: [RouteCoverageKey: RouteMapCoverage] = [:]
    private let manager = CLLocationManager()
    private let defaults: UserDefaults
    private static var testMode: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-trailmap-ui-testing")
        #else
        return false
        #endif
    }
    var lastPageIsMap: Bool { defaults.string(forKey: "lastPage") == "map" }
    private func rememberLibrary() {
        defaults.set("library", forKey: "lastPage")
        defaults.removeObject(forKey: "lastMap")
    }
    func restore() {
        guard lastPageIsMap else { return }
        guard let raw = defaults.string(forKey: "lastMap"), let id = UUID(uuidString: raw),
              let map = maps.first(where: { $0.id == id }), FileManager.default.fileExists(atPath: url(map).path) else {
            rememberLibrary()
            message = "The last map is unavailable. Your library is still available."
            return
        }
        open(map)
    }
    private let log = Logger(subsystem: "TrailMap", category: "library")
    let directory: URL
    private var index: URL { directory.appendingPathComponent("library.json") }
    private var routesDirectory: URL { directory.deletingLastPathComponent().appendingPathComponent("Routes", isDirectory: true) }
    private var routesIndex: URL { routesDirectory.appendingPathComponent("routes.json") }
    private var routeDocuments: URL { routesDirectory.appendingPathComponent("Documents", isDirectory: true) }
    private var routeV2Documents: URL { routesDirectory.appendingPathComponent("v2", isDirectory: true) }

    private func routeURL(_ id: String) -> URL {
        let key = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return routeV2Documents.appendingPathComponent(key + ".trailmaproute")
    }

    private func legacyRouteURL(_ id: String) -> URL {
        let key = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return routeDocuments.appendingPathComponent(key + ".json")
    }

    /// Read-only access to the exact managed filenames used for a route. This
    /// keeps storage inventory aligned with save/delete instead of reconstructing
    /// SHA-256 paths in a second subsystem.
    func storageLocation(for route: TrailRoute) -> SavedRouteStorageLocation {
        SavedRouteStorageLocation(v2URL: routeURL(route.id), legacyURL: legacyRouteURL(route.id))
    }

    private func packRefs(for route: TrailRoute) -> [TrailPackRefV2] {
        if let refs = route.provenance?.packRefs, !refs.isEmpty { return refs }
        guard route.segments.contains(where: { ($0.localLegs?.count ?? 0) > 0 }),
              let directory = TahoeResources.directory,
              let data = try? Data(contentsOf: directory.appendingPathComponent("manifest.json")),
              let manifest = try? JSONDecoder().decode(TahoePackManifest.self, from: data) else { return [] }
        return [TrailPackRefV2(regionID: manifest.regionID, revision: manifest.revision)]
    }

    private struct TahoePackManifest: Decodable {
        let regionID: String
        let revision: String
    }

    private func writeRoute(_ route: TrailRoute) throws {
        let data = try RouteBundleCodec.archiveData(for: route, packRefs: packRefs(for: route))
        try FileManager.default.createDirectory(at: routeV2Documents, withIntermediateDirectories: true)
        try data.write(to: routeURL(route.id), options: .atomic)
    }

    private func legacyRoutes() -> [TrailRoute] {
        let files = FileManager.default
        var result: [TrailRoute] = []
        if files.fileExists(atPath: routesIndex.path),
           let data = try? Data(contentsOf: routesIndex),
           let previous = try? JSONDecoder().decode([TrailRoute].self, from: data) {
            result += previous
        }
        if files.fileExists(atPath: routeDocuments.path) {
            for url in (try? files.contentsOfDirectory(at: routeDocuments, includingPropertiesForKeys: [.isRegularFileKey])) ?? [] where url.pathExtension == "json" {
                guard let data = try? Data(contentsOf: url) else { continue }
                if let package = try? JSONDecoder().decode(TrailRoutePackage.self, from: data), package.version == 1 {
                    result.append(package.route)
                } else if let route = try? JSONDecoder().decode(TrailRoute.self, from: data) {
                    result.append(route)
                }
            }
        }
        var seen = Set<String>()
        return result.filter { seen.insert($0.id).inserted }
    }

    private func loadRoutes() throws {
        let files = FileManager.default
        try files.createDirectory(at: routeDocuments, withIntermediateDirectories: true)
        try files.createDirectory(at: routeV2Documents, withIntermediateDirectories: true)
        let previous = legacyRoutes()
        var failedMigration = Set<String>()
        var needsRecovery = false
        for route in previous where !files.fileExists(atPath: routeURL(route.id).path) {
            do { try writeRoute(route) } catch { needsRecovery = true; failedMigration.insert(route.id) }
        }
        var opened: [TrailRoute] = []
        var seen = Set<String>()
        for url in try files.contentsOfDirectory(at: routeV2Documents, includingPropertiesForKeys: [.isRegularFileKey])
            where url.pathExtension == "trailmaproute" {
            do {
                guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
                let route = try RouteBundleCodec.route(from: Data(contentsOf: url))
                if seen.insert(route.id).inserted { opened.append(route) }
            } catch {
                needsRecovery = true
                if let route = previous.first(where: { routeURL($0.id).lastPathComponent == url.lastPathComponent }),
                   seen.insert(route.id).inserted {
                    opened.append(route)
                }
            }
        }
        for route in previous where failedMigration.contains(route.id) && seen.insert(route.id).inserted {
            opened.append(route)
        }
        routes = opened
        pruneActiveRoute(notify: false)
        if needsRecovery { message = "Some routes could not be read. Their files are retained." }
    }

    /// One read-only inventory of library-owned storage. It includes exact
    /// current/legacy locations for decoded routes, route-shaped orphans whose
    /// one-way filenames cannot be mapped back to IDs, and shared route-store
    /// files. It does not count bytes, follow links, or mutate anything.
    func storageInventory() -> LibraryStorageInventory {
        let fileManager = FileManager.default
        let routeEntries = sortedCustomRoutes(routes).map {
            SavedRouteStorageEntry(route: $0, location: storageLocation(for: $0), ownership: ownership(for: $0))
        }
        let expectedV2Names = Set(routeEntries.map { $0.location.v2URL.lastPathComponent })
        let expectedLegacyNames = Set(routeEntries.map { $0.location.legacyURL.lastPathComponent })
        var orphaned: [URL] = []
        var enumerationPartial = false

        if let children = try? fileManager.contentsOfDirectory(at: routeV2Documents, includingPropertiesForKeys: nil) {
            orphaned += children.filter {
                $0.pathExtension == "trailmaproute" && !expectedV2Names.contains($0.lastPathComponent)
            }
        } else {
            enumerationPartial = true
        }
        if let children = try? fileManager.contentsOfDirectory(at: routeDocuments, includingPropertiesForKeys: nil) {
            orphaned += children.filter {
                $0.pathExtension == "json"
                    && $0.lastPathComponent != "routes.json"
                    && !expectedLegacyNames.contains($0.lastPathComponent)
            }
        } else {
            enumerationPartial = true
        }

        var shared: [URL] = []
        for candidate in [routesIndex, routeDocuments.appendingPathComponent("routes.json")]
        where fileManager.fileExists(atPath: candidate.path) && !shared.contains(candidate) {
            shared.append(candidate)
        }

        let imported = sortedMaps
            .filter { $0.regionID == nil }
            .map { ImportedMapStorageEntry(map: $0, url: url($0)) }
        return LibraryStorageInventory(importedMaps: imported,
                                       savedRoutes: routeEntries,
                                       orphanedRouteFiles: orphaned.sorted { $0.path < $1.path },
                                       sharedRouteFiles: shared,
                                       routeStoreEnumerationPartial: enumerationPartial)
    }

    override init() {
        defaults = Self.testMode ? UserDefaults(suiteName: "TrailMapUITest")! : .standard
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        directory = base.appendingPathComponent(Self.testMode ? "TrailMapUITest/Maps" : "TrailMap/Maps", isDirectory: true)
        #if DEBUG
        if Self.testMode && ProcessInfo.processInfo.arguments.contains("-reset-test-data") {
            try? FileManager.default.removeItem(at: directory.deletingLastPathComponent())
            defaults.removePersistentDomain(forName: "TrailMapUITest")
            // DisplayUnits' migration sentinel keys are private; keep these
            // literals synchronized so UI-test resets cannot trigger remigration.
            for key in ["metricScale", "displayDistanceUnit", "displayElevationUnit",
                        "displayDistanceUnitMigratedFromMetricScale", "displayElevationUnitMigratedFromMetricScale",
                        "mapLabelsVisible", "mapContoursVisible", "mapHiddenLayerGroups"] {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        #endif
        super.init()
        // Navigation now stores one active route. Legacy multi-route selections
        // are deliberately discarded rather than migrated.
        defaults.removeObject(forKey: Self.legacyRouteVisibilityKey)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: routesDirectory, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: index.path) {
                maps = try JSONDecoder().decode([MapRecord].self, from: Data(contentsOf: index))
            }
            try loadRoutes()
        } catch { message = "The map library could not be loaded." }
        if defaults.integer(forKey: "geoRevision") < 1 {
            do {
                let updated = try maps.map { old -> MapRecord in
                    // Vector-tile regions carry a synthetic GeoReference already;
                    // only PDF maps need re-parsing from their file.
                    if RegionMapRegistry.source(for: old.regionID) != nil { return old }
                    return MapRecord(id: old.id, name: old.name, reference: try GeoParser.parse(url(old)),
                                     checksum: old.checksum,
                                     originalFilename: old.originalFilename ?? old.name + ".pdf",
                                     regionID: old.regionID)
                }
                try save(updated)
                defaults.set(1, forKey: "geoRevision")
                for map in maps { defaults.removeObject(forKey: "viewport." + map.id.uuidString) }
            } catch {
                message = "Some map coordinates could not be updated. Your original files are preserved."
            }
        }
        if !defaults.bool(forKey: "seeded"), maps.isEmpty,
           let folder = Bundle.main.resourceURL?.appendingPathComponent("Samples") {
            let samples = ["Bear Lake", "10T41"].map { folder.appendingPathComponent($0 + ".pdf") }
            importFiles(samples)
            defaults.set(true, forKey: "seeded")
        }
        #if DEBUG
        if Self.testMode {
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-location-outside") {
                location = CLLocation(latitude: 0, longitude: 0)
            } else if args.contains("-location-bear") {
                location = CLLocation(latitude: 38.17, longitude: -119.89)
            } else if args.contains("-location-portrait") {
                location = CLLocation(latitude: 42.547, longitude: -83.29)
            }
            if args.contains("-overlapping-maps"), let first = maps.first(where: { $0.name == "Bear Lake" }),
               !maps.contains(where: { $0.name == "Bear Lake East" }) {
                let duplicate = MapRecord(id: UUID(), name: "Bear Lake East", reference: first.reference,
                                          checksum: nil, originalFilename: first.originalFilename)
                do {
                    try FileManager.default.copyItem(at: url(first), to: url(duplicate))
                    try save(maps + [duplicate])
                } catch { message = "Could not prepare overlapping test maps." }
            }
            if args.contains("-missing-last-map"), let raw = defaults.string(forKey: "lastMap"),
               let id = UUID(uuidString: raw), let map = maps.first(where: { $0.id == id }) {
                try? FileManager.default.removeItem(at: url(map))
            }
            if args.contains("-seed-navigation-routes") { seedNavigationRoutesForTesting() }
            updateMatches()
            restore()
            return
        }
        #endif
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.requestWhenInUseAuthorization()
        updateSensors()
        RegionMapRegistry.registerBuiltIns()
        restore()
    }

    private static func deterministicUUID(_ seed: String) -> UUID {
        let digest = SHA256.hash(data: Data(seed.utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x50
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        let formatted = "\(hex.prefix(8))-\(hex.dropFirst(8).prefix(4))-\(hex.dropFirst(12).prefix(4))-\(hex.dropFirst(16).prefix(4))-\(hex.dropFirst(20).prefix(12))"
        return UUID(uuidString: formatted) ?? UUID()
    }

    /// Keep package-backed maps in the library using deterministic IDs. The
    /// stable ID lets custom routes relink after a package is removed and
    /// installed again. Package map bytes are owned by OfflinePackStore, never
    /// by this library index.
    func syncInstalledPacks(_ packs: [InstalledRegionPack]) {
        routeCoverageCache.removeAll()
        let packIDs = Set(packs.map(\.id))
        var updated = maps.filter { map in
            guard map.checksum?.hasPrefix("pack:") == true else { return true }
            guard let regionID = map.regionID else { return false }
            return packIDs.contains(regionID)
        }
        var changed = updated.count != maps.count
        for pack in packs {
            guard let source = RegionMapRegistry.source(for: pack.id), let bounds = source.coverageBounds else { continue }
            let id = Self.deterministicUUID("trailmap-pack:\(pack.id)")
            let reference = GeoReference(bounds: bounds)
            if let index = updated.firstIndex(where: {
                $0.regionID == pack.id && $0.checksum?.hasPrefix("pack:") == true
            }) {
                let old = updated[index]
                let boundsChanged = old.reference.lat0 != reference.lat0 || old.reference.lon0 != reference.lon0
                    || old.reference.latX != reference.latX || old.reference.lonX != reference.lonX
                    || old.reference.latY != reference.latY || old.reference.lonY != reference.lonY
                if boundsChanged {
                    updated[index] = MapRecord(id: old.id, name: old.name, reference: reference,
                                               checksum: old.checksum, originalFilename: old.originalFilename,
                                               regionID: old.regionID)
                    changed = true
                }
            } else if !updated.contains(where: { $0.regionID == pack.id }) {
                updated.append(MapRecord(id: id, name: pack.name, reference: reference,
                                         checksum: "pack:\(pack.id)", originalFilename: "manifest.json", regionID: pack.id))
                changed = true
            }
        }
        guard changed else {
            updateMatches()
            return
        }
        do {
            try save(updated)
            if let active, !updated.contains(where: { $0.id == active.id }) { home() }
            updateMatches()
            pruneActiveRoute(includePackaged: true)
        } catch { message = "The installed map package could not be added to the library." }
    }

    func url(_ map: MapRecord) -> URL {
        if let source = RegionMapRegistry.source(for: map.regionID) {
            if let url = source.pdfURL { return url }
            if let url = source.pmtilesURL { return url }
        }
        if map.regionID == "tahoe-desolation", let url = TahoeResources.map { return url }
        return directory.appendingPathComponent(map.filename)
    }

    func registerBundledTahoe() {
        let id = UUID(uuidString: "91F7DC60-EE90-411C-9A2F-E597F04B870E")!
        guard !defaults.bool(forKey: "tahoeDevelopmentRegistered"), !maps.contains(where: { $0.id == id }),
              let url = TahoeResources.map, let reference = try? GeoParser.parse(url) else { return }
        let map = MapRecord(id: id, name: "Tahoe / Desolation", reference: reference,
                            originalFilename: url.lastPathComponent, regionID: "tahoe-desolation")
        do { try save(maps + [map]); defaults.set(true, forKey: "tahoeDevelopmentRegistered"); updateMatches() }
        catch { message = "Tahoe could not be added to the library." }
    }

    func registerBundledGlacier() {
        let id = UUID(uuidString: "C3A1F7E0-11D4-4C9B-9A2F-E597F04B870E")!
        guard !defaults.bool(forKey: "glacierNationalParkRegistered"),
              !maps.contains(where: { $0.id == id }),
              let source = RegionMapRegistry.source(for: "glacier-national-park"),
              let bounds = source.coverageBounds else { return }
        let reference = GeoReference(bounds: bounds)
        let map = MapRecord(id: id, name: source.name, reference: reference,
                            originalFilename: "glacier-national-park-base.pmtiles",
                            regionID: "glacier-national-park")
        do {
            try save(maps + [map])
            defaults.set(true, forKey: "glacierNationalParkRegistered")
            updateMatches()
        } catch { message = "Glacier National Park could not be added to the library." }
    }

    func registerBundledYosemite() {
        let id = UUID(uuidString: "A1B2C3D4-55E6-4F7A-8B9C-D0E1F2A3B4C5")!
        guard !defaults.bool(forKey: "yosemiteNationalParkRegistered"),
              !maps.contains(where: { $0.id == id || $0.regionID == "yosemite-national-park" }),
              let source = RegionMapRegistry.source(for: "yosemite-national-park"),
              let bounds = source.coverageBounds else { return }
        let reference = GeoReference(bounds: bounds)
        let map = MapRecord(id: id, name: source.name, reference: reference,
                            originalFilename: "yosemite-national-park-base.pmtiles",
                            regionID: "yosemite-national-park")
        do {
            try save(maps + [map])
            defaults.set(true, forKey: "yosemiteNationalParkRegistered")
            updateMatches()
        } catch { message = "Yosemite National Park could not be added to the library." }
    }

    func linkRoute(_ routeID: String, to map: MapRecord) {
        var links = routeMapLinks()
        links[routeID] = map.id.uuidString
        defaults.set(links, forKey: "routeMapLinks")
        objectWillChange.send()
    }

    private func routeMapLinks() -> [String: String] {
        defaults.dictionary(forKey: "routeMapLinks") as? [String: String] ?? [:]
    }

    /// Raw persisted explicit link target. This is intentionally distinct from
    /// provenance: `TrailProvenanceV2.packRefs` records data lineage and is not
    /// a map assignment.
    private func explicitLinkedMapID(for route: TrailRoute) -> String? {
        routeMapLinks()[route.id]
    }

    func linkedMap(for route: TrailRoute) -> MapRecord? {
        guard let id = explicitLinkedMapID(for: route) else { return nil }
        return maps.first { $0.id.uuidString == id }
    }
    func hasMissingLinkedMap(for route: TrailRoute) -> Bool {
        explicitLinkedMapID(for: route) != nil && linkedMap(for: route) == nil
    }

    /// Whether the resource backing a library map is currently present. This is
    /// used only for legacy ownership inference; an existing explicit link still
    /// owns a route even when its target file is temporarily unreadable.
    func mapResourceIsAvailable(_ map: MapRecord) -> Bool {
        if let source = RegionMapRegistry.source(for: map.regionID) {
            let declared = [source.pmtilesURL, source.pdfURL].compactMap { $0 }
            if !declared.isEmpty {
                return declared.contains { FileManager.default.fileExists(atPath: $0.path) }
            }
            if map.regionID == "tahoe-desolation", let url = TahoeResources.map {
                return FileManager.default.fileExists(atPath: url.path)
            }
            return false
        }
        return FileManager.default.fileExists(atPath: url(map).path)
    }

    /// Resolve the single map that may offer a custom route.
    ///
    /// Resolution order required by the route ownership contract:
    /// 1. an explicit link to an existing `MapRecord` owns the route;
    /// 2. an explicit link to a missing record remains unassigned/restorable;
    /// 3. unlinked legacy geometry may infer a unique full-coverage owner;
    /// 4. if no full owner exists, it may infer a unique partial-coverage owner;
    /// 5. overlapping ties, absent coverage, and malformed/missing targets stay
    ///    unassigned. This function never writes or clears the persisted link.
    func ownership(for route: TrailRoute) -> CustomRouteOwnership {
        let explicitID = explicitLinkedMapID(for: route)
        if explicitID != nil {
            return CustomRouteOwnership.resolve(explicitLinkedMapID: explicitID, maps: maps, coverageCandidates: [])
        }
        let candidates: [(map: MapRecord, coverage: RouteMapCoverage)] = sortedMaps
            .filter { mapResourceIsAvailable($0) }
            .compactMap { map in
                let coverage = routeCoverage(route, on: map)
                return coverage == .none ? nil : (map, coverage)
            }
        return CustomRouteOwnership.resolve(explicitLinkedMapID: nil, maps: maps, coverageCandidates: candidates)
    }

    /// The assigned owner for presentation/navigation, if exactly one exists.
    func ownerMap(for route: TrailRoute) -> MapRecord? {
        ownership(for: route).assignedMap
    }

    private func sortedCustomRoutes(_ input: [TrailRoute]) -> [TrailRoute] {
        input.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    /// Custom routes owned by `map` under the explicit/inferred ownership policy.
    func routesOwned(by map: MapRecord) -> [TrailRoute] {
        sortedCustomRoutes(routes.filter { ownership(for: $0).assignedMap?.id == map.id })
    }

    /// Custom routes that have no safe single owner: unlinked ambiguous/no-coverage
    /// routes plus routes whose explicit target map is currently missing.
    func unassignedCustomRoutes() -> [TrailRoute] {
        sortedCustomRoutes(routes.filter { ownership(for: $0).isUnassigned })
    }


    /// Package-owned route metadata for a region map. Metadata rows are kept
    /// hot; geometry/profile details remain in SQLite until a route is opened.
    func includedCatalog(for map: MapRecord) -> IncludedRouteCatalog? {
        guard let regionID = map.regionID,
              let source = RegionMapRegistry.source(for: regionID),
              let url = source.routesCatalogURL else { return nil }
        return IncludedRouteCatalogLoader.catalog(for: regionID, revision: source.revision, url: url)
    }

    func includedRouteSummaries(for map: MapRecord) -> [IncludedRouteSummary] {
        guard let catalog = includedCatalog(for: map), let bounds = RegionMapRegistry.source(for: map.regionID)?.coverageBounds else {
            return includedCatalog(for: map)?.routes ?? []
        }
        return catalog.routes.filter { $0.overlaps(bounds) }
    }

    func includedRouteSummary(typedID: String) -> (map: MapRecord, summary: IncludedRouteSummary)? {
        let parts = typedID.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "included" else { return nil }
        let regionID = String(parts[1])
        let routeID = String(parts[2])
        guard let map = maps.first(where: { $0.regionID == regionID }),
              let summary = includedRouteSummaries(for: map).first(where: { $0.routeID == routeID }) else { return nil }
        return (map, summary)
    }

    func includedTrailRoute(typedID: String) -> TrailRoute? {
        guard let found = includedRouteSummary(typedID: typedID), let regionID = found.map.regionID else { return nil }
        return found.summary.trailRoute(regionID: regionID, revision: includedCatalog(for: found.map)?.revision)
    }

    func hasIncludedRoute(typedID: String) -> Bool {
        includedRouteSummary(typedID: typedID) != nil
    }

    private static let activeRouteKey = "navigateActiveRouteID"
    private static let legacyRouteVisibilityKey = "navigateVisibleRouteIDs"
    private static let routeExplorerPreferencePrefix = "routeExplorerEnabled."

    /// Route Explorer is a per-map layer preference. Missing values default on
    /// so installed route catalogs are discoverable; disabling one map never
    /// disables the layer on another map.
    func routeExplorerEnabled(for map: MapRecord) -> Bool {
        defaults.object(forKey: Self.routeExplorerPreferencePrefix + map.id.uuidString) as? Bool ?? true
    }

    func setRouteExplorerEnabled(_ enabled: Bool, for map: MapRecord) {
        let key = Self.routeExplorerPreferencePrefix + map.id.uuidString
        if enabled { defaults.removeObject(forKey: key) } else { defaults.set(false, forKey: key) }
        objectWillChange.send()
    }
    /// The single route shown in Navigate. Persisted across launches; legacy
    /// multi-select visibility state is intentionally never read.
    var activeRouteID: String? {
        get { defaults.string(forKey: Self.activeRouteKey) }
        set {
            let normalized = newValue?.isEmpty == false ? newValue : nil
            guard normalized != defaults.string(forKey: Self.activeRouteKey) else { return }
            if let normalized { defaults.set(normalized, forKey: Self.activeRouteKey) }
            else { defaults.removeObject(forKey: Self.activeRouteKey) }
            objectWillChange.send()
        }
    }
    private func pruneActiveRoute(notify: Bool = true, includePackaged: Bool = false) {
        guard let activeRouteID = defaults.string(forKey: Self.activeRouteKey) else { return }
        if activeRouteID.hasPrefix("included:") {
            guard includePackaged, !hasIncludedRoute(typedID: activeRouteID) else { return }
        } else {
            guard !routes.contains(where: { $0.id == activeRouteID }) else { return }
        }
        defaults.removeObject(forKey: Self.activeRouteKey)
        if notify { objectWillChange.send() }
    }

    func routeCoordinates(for route: TrailRoute) -> [[Double]] {
        var coordinates: [[Double]] = []
        for segment in route.segments {
            if let geometry = segment.geometry, !geometry.isEmpty {
                coordinates.append(contentsOf: geometry)
            } else if let legs = segment.localLegs, !legs.isEmpty {
                for leg in legs { coordinates.append(contentsOf: leg.coordinates) }
            } else {
                coordinates.append(contentsOf: segment.points.map(\.coordinates))
            }
        }
        coordinates.append(contentsOf: route.pins.map(\.coordinates))
        return coordinates
    }
    func routeCoordinateSequences(for route: TrailRoute) -> [[[Double]]] {
        var sequences: [[[Double]]] = []
        for segment in route.segments {
            if let geometry = segment.geometry, !geometry.isEmpty {
                sequences.append(geometry)
            } else if let legs = segment.localLegs, !legs.isEmpty {
                sequences.append(contentsOf: legs.map(\.coordinates).filter { !$0.isEmpty })
            } else {
                sequences.append(segment.points.map(\.coordinates))
            }
        }
        sequences.append(contentsOf: route.pins.map { [$0.coordinates] })
        return sequences
    }
    func isValidRouteCoordinate(_ coordinate: [Double]) -> Bool {
        coordinate.count == 2 && coordinate.allSatisfy(\.isFinite)
            && (-180...180).contains(coordinate[0]) && (-90...90).contains(coordinate[1])
    }
    func routeCoordinate(_ coordinate: [Double], isCoveredBy map: MapRecord) -> Bool {
        guard isValidRouteCoordinate(coordinate) else { return false }
        let source = RegionMapRegistry.source(for: map.regionID)
        if let footprint = source?.footprint, let bounds = source?.coverageBounds {
            return (bounds.west...bounds.east).contains(coordinate[0])
                && (bounds.south...bounds.north).contains(coordinate[1])
                && footprint.contains(coordinate)
        }
        guard let point = map.reference.point(latitude: coordinate[1], longitude: coordinate[0]),
              map.reference.box.contains(point) else { return false }
        guard let bounds = source?.coverageBounds else { return true }
        return (bounds.west...bounds.east).contains(coordinate[0])
            && (bounds.south...bounds.north).contains(coordinate[1])
    }
    private func projectedRouteCoordinate(_ coordinate: [Double], on map: MapRecord) -> CGPoint? {
        guard isValidRouteCoordinate(coordinate),
              let point = map.reference.point(latitude: coordinate[1], longitude: coordinate[0]),
              point.x.isFinite, point.y.isFinite else { return nil }
        return point
    }
    private func cross(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Double {
        Double(b.x - a.x) * Double(c.y - a.y) - Double(b.y - a.y) * Double(c.x - a.x)
    }
    private func onSegment(_ a: CGPoint, _ b: CGPoint, _ point: CGPoint) -> Bool {
        let epsilon: CGFloat = 1e-10
        return min(a.x, b.x) - epsilon <= point.x && point.x <= max(a.x, b.x) + epsilon
            && min(a.y, b.y) - epsilon <= point.y && point.y <= max(a.y, b.y) + epsilon
    }
    private func segmentsIntersect(_ p1: CGPoint, _ p2: CGPoint, _ q1: CGPoint, _ q2: CGPoint) -> Bool {
        let epsilon: Double = 1e-10
        let d1 = cross(q1, q2, p1), d2 = cross(q1, q2, p2)
        let d3 = cross(p1, p2, q1), d4 = cross(p1, p2, q2)
        if ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)),
           ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0)) { return true }
        if abs(d1) <= epsilon && onSegment(q1, q2, p1) { return true }
        if abs(d2) <= epsilon && onSegment(q1, q2, p2) { return true }
        if abs(d3) <= epsilon && onSegment(p1, p2, q1) { return true }
        if abs(d4) <= epsilon && onSegment(p1, p2, q2) { return true }
        return false
    }
    private func segmentIntersectsRect(_ start: CGPoint, _ end: CGPoint, _ rect: CGRect) -> Bool {
        if rect.contains(start) || rect.contains(end) { return true }
        let lowerLeft = CGPoint(x: rect.minX, y: rect.minY)
        let lowerRight = CGPoint(x: rect.maxX, y: rect.minY)
        let upperRight = CGPoint(x: rect.maxX, y: rect.maxY)
        let upperLeft = CGPoint(x: rect.minX, y: rect.maxY)
        return segmentsIntersect(start, end, lowerLeft, lowerRight)
            || segmentsIntersect(start, end, lowerRight, upperRight)
            || segmentsIntersect(start, end, upperRight, upperLeft)
            || segmentsIntersect(start, end, upperLeft, lowerLeft)
    }
    private func routeSegment(_ first: [Double], _ second: [Double], overlaps map: MapRecord) -> Bool {
        guard let projectedFirst = projectedRouteCoordinate(first, on: map),
              let projectedSecond = projectedRouteCoordinate(second, on: map),
              segmentIntersectsRect(projectedFirst, projectedSecond, map.reference.box) else { return false }
        guard let source = RegionMapRegistry.source(for: map.regionID), let bounds = source.coverageBounds else { return true }
        let coverage = CGRect(x: bounds.west, y: bounds.south,
                              width: bounds.east - bounds.west, height: bounds.north - bounds.south)
        return segmentIntersectsRect(CGPoint(x: first[0], y: first[1]), CGPoint(x: second[0], y: second[1]), coverage)
    }
    func routeCoverage(coordinates: [[Double]], on map: MapRecord) -> RouteMapCoverage {
        routeCoverage(sequences: [coordinates], on: map)
    }
    func routeCoverage(sequences: [[[Double]]], on map: MapRecord) -> RouteMapCoverage {
        let footprint = RegionMapRegistry.source(for: map.regionID)?.footprint
        var sawValid = false
        var overlaps = false
        var complete = true
        for sequence in sequences {
            for coordinate in sequence {
                guard isValidRouteCoordinate(coordinate) else {
                    complete = false
                    continue
                }
                sawValid = true
                if routeCoordinate(coordinate, isCoveredBy: map) { overlaps = true }
                else { complete = false }
            }
            for (first, second) in zip(sequence, sequence.dropFirst()) {
                if let footprint, isValidRouteCoordinate(first), isValidRouteCoordinate(second) {
                    let covered = footprint.segmentCoverage(first, second)
                    overlaps = overlaps || covered.overlaps
                    complete = complete && covered.complete
                } else if footprint == nil && routeSegment(first, second, overlaps: map) {
                    overlaps = true
                }
            }
        }
        guard sawValid, overlaps else { return .none }
        return complete ? .full : .partial
    }
    func routeCoverage(_ route: TrailRoute, on map: MapRecord) -> RouteMapCoverage {
        let bounds = RegionMapRegistry.source(for: map.regionID)?.coverageBounds
        let key = RouteCoverageKey(routeID: route.id, mapID: map.id,
                                   west: bounds?.west, south: bounds?.south,
                                   east: bounds?.east, north: bounds?.north)
        if let cached = routeCoverageCache[key] { return cached }
        let result = routeCoverage(sequences: routeCoordinateSequences(for: route), on: map)
        routeCoverageCache[key] = result
        return result
    }
    /// Raw geometry overlap with no ownership policy applied. This remains useful
    /// for diagnostics, editing, and coverage tests; Navigate must not use it as
    /// the route-offering list when an explicit link points at another map.
    func routesGeometricallyOverlapping(_ map: MapRecord) -> [TrailRoute] {
        sortedCustomRoutes(routes.filter { routeCoverage($0, on: map) != .none })
    }

    /// Custom routes offered on `map`. The historical name is retained for the
    /// existing UI seam, but the result is ownership-scoped rather than a raw
    /// overlap query: explicit links win, links elsewhere suppress overlap on
    /// this map, and unlinked geometry appears only for its unambiguous owner.
    func routesOverlapping(_ map: MapRecord) -> [TrailRoute] {
        routesOwned(by: map)
    }

    #if DEBUG
    private func seedNavigationRoutesForTesting() {
        func point(_ id: String, _ order: Int, _ coordinate: [Double]) -> TrailRoutePoint {
            TrailRoutePoint(id: id, name: "Point \(order)", order: order, coordinates: coordinate)
        }
        func elevation(for coordinates: [[Double]], values: [Double]) -> TrailElevation {
            var distance = 0.0
            var samples: [TrailElevationSample] = []
            var gain = 0.0
            var loss = 0.0
            for (index, coordinate) in coordinates.enumerated() {
                if index > 0 {
                    distance += TahoeRouting.distance(coordinates[index - 1], coordinate)
                    let delta = values[index] - values[index - 1]
                    if delta > 0 { gain += delta } else { loss += abs(delta) }
                }
                samples.append(TrailElevationSample(distanceMeters: distance,
                                                    elevationMeters: values[index],
                                                    coordinates: coordinate))
            }
            return TrailElevation(samples: samples, gainMeters: gain, lossMeters: loss, distanceMeters: distance)
        }
        func route(_ id: String, _ name: String, _ coordinates: [[Double]], pins: [TrailPin] = [], elevations: [Double]? = nil) -> TrailRoute {
            let points = coordinates.enumerated().map { point("\(id)-p\($0.offset + 1)", $0.offset + 1, $0.element) }
            let profile = elevations.flatMap { $0.count == coordinates.count ? elevation(for: coordinates, values: $0) : nil }
            return TrailRoute(id: id, name: name, segments: [
                TrailSegment(id: "\(id)-segment", name: name, color: "#007AFF", points: points,
                             geometry: coordinates, elevation: profile)
            ], pins: pins)
        }
        let alpine = route("qa-nav-alpine", "QA Alpine Loop", [
            [-119.910, 38.162], [-119.900, 38.171], [-119.889, 38.168]
        ], pins: [TrailPin(id: "qa-nav-alpine-pin", name: "QA Alpine Camp", icon: "tent", coordinates: [-119.898, 38.170])],
           elevations: [1_812, 1_846, 1_831])
        let lake = route("qa-nav-lake", "QA Lake Traverse", [
            [-119.905, 38.176], [-119.888, 38.181], [-119.875, 38.186]
        ], pins: [TrailPin(id: "qa-nav-lake-pin", name: "QA Lake View", icon: "binoculars", coordinates: [-119.887, 38.182])])
        let partial = route("qa-nav-partial", "QA Partial Route", [
            [-119.900, 38.160], [-119.700, 38.300]
        ])
        let crossing = route("qa-nav-crossing", "QA Crossing Route", [
            [-119.950, 38.170], [-119.800, 38.170]
        ])
        let outside = route("qa-nav-outside", "QA Outside Route", [
            [0.0, 0.0], [0.1, 0.1]
        ])
        let pdfOutBack = route("qa-nav-pdf-out-back", "QA PDF Out and Back", [
            [-119.910, 38.164], [-119.900, 38.169], [-119.891, 38.166],
            [-119.900, 38.169], [-119.910, 38.164]
        ])
        let includePDFOutBack = ProcessInfo.processInfo.arguments.contains("-seed-pdf-direction-route")
        let seededRoutes = [alpine, lake, partial, crossing, outside] + (includePDFOutBack ? [pdfOutBack] : [])
        for seeded in seededRoutes {
            if let existing = routes.first(where: { $0.id == seeded.id }) {
                if existing.name != seeded.name || existing.segments != seeded.segments || existing.pins != seeded.pins {
                    saveRoute(seeded)
                }
            } else {
                saveRoute(seeded)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-link-seeded-routes"),
           let bear = maps.first(where: { $0.name == "Bear Lake" }) {
            for seeded in [alpine, lake, partial, crossing] + (includePDFOutBack ? [pdfOutBack] : []) {
                linkRoute(seeded.id, to: bear)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-link-seeded-tahoe") {
            var links = defaults.dictionary(forKey: "routeMapLinks") as? [String: String] ?? [:]
            links[alpine.id] = "91F7DC60-EE90-411C-9A2F-E597F04B870E"
            defaults.set(links, forKey: "routeMapLinks")
        }
    }
    #endif

    private func draftURL(for map: MapRecord, editing id: String?) -> URL {
        let key = id.map { routeURL($0).deletingPathExtension().lastPathComponent } ?? "new"
        return routesDirectory.appendingPathComponent("draft-\(map.id.uuidString)-\(key).json")
    }

    func draft(for map: MapRecord, editing id: String?) -> TrailRoute? {
        let url = draftURL(for: map, editing: id)
        return (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(TrailRoute.self, from: $0) }
    }

    func checkpoint(_ draft: TrailRoute, for map: MapRecord, editing id: String?) throws {
        try JSONEncoder().encode(draft).write(to: draftURL(for: map, editing: id), options: .atomic)
    }

    func clearEditingDraft(_ id: String, for map: MapRecord) {
        try? FileManager.default.removeItem(at: draftURL(for: map, editing: id))
    }

    func clearDraft(for map: MapRecord, editing id: String?) {
        try? FileManager.default.removeItem(at: draftURL(for: map, editing: id))
    }

    private func save(_ records: [MapRecord]) throws {
        try JSONEncoder().encode(records).write(to: index, options: .atomic)
        maps = records
    }
    func importFiles(_ urls: [URL]) {
        for source in urls {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            do {
                let digest = try Self.checksum(source)
                if maps.contains(where: { $0.checksum == digest }) { throw MapError.duplicate }
                let id = UUID()
                let destination = directory.appendingPathComponent(id.uuidString + ".pdf")
                try FileManager.default.copyItem(at: source, to: destination)
                do {
                    let ref = try GeoParser.parse(destination)
                    guard let page = PDFDocument(url: destination)?.page(at: 0),
                          page.thumbnail(of: CGSize(width: 80,height: 80), for: .mediaBox).size.width > 0 else { throw MapError.invalid }
                    let record = MapRecord(id: id, name: source.deletingPathExtension().lastPathComponent, reference: ref, checksum: digest, originalFilename: source.lastPathComponent)
                    try save(maps + [record])
                    log.info("Map imported")
                } catch {
                    try? FileManager.default.removeItem(at: destination)
                    throw error
                }
            } catch {
                message = error.localizedDescription
                log.error("Map import failed")
            }
        }
        updateMatches()
    }
    func importRouteFiles(_ urls: [URL]) {
        for source in urls {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            do {
                let byteCount = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard byteCount > 0, byteCount <= 50 * 1_024 * 1_024 else { throw RouteImportError.invalid }
                let data = try Data(contentsOf: source)
                let route: TrailRoute
                switch source.pathExtension.lowercased() {
                case "trailmaproute":
                    route = try RouteBundleCodec.route(from: data)
                case "json":
                    let package = try JSONDecoder().decode(TrailRoutePackage.self, from: data)
                    try Self.validate(package)
                    route = package.route
                default:
                    throw RouteImportError.invalid
                }
                guard !routes.contains(where: { $0.id == route.id }) else {
                    throw RouteImportError.duplicate
                }
                var imported = route
                if imported.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    imported.name = source.deletingPathExtension().lastPathComponent
                }
                try writeRoute(imported)
                routes.append(imported)
                log.info("Route imported")
            } catch {
                message = error.localizedDescription
                log.error("Route import failed")
            }
        }
    }
    func deleteRoute(_ route: TrailRoute) {
        do {
            try FileManager.default.removeItem(at: routeURL(route.id))
            try? FileManager.default.removeItem(at: legacyRouteURL(route.id))
            if let data = try? Data(contentsOf: routesIndex),
               var previous = try? JSONDecoder().decode([TrailRoute].self, from: data) {
                previous.removeAll { $0.id == route.id }
                try? JSONEncoder().encode(previous).write(to: routesIndex, options: .atomic)
            }
            routes.removeAll { $0.id == route.id }
            pruneActiveRoute()
        } catch { message = "Could not remove the route." }
    }
    func routeExportData(_ route: TrailRoute) throws -> Data {
        try RouteBundleCodec.archiveData(for: route, packRefs: packRefs(for: route))
    }
    func routeShareFile(_ route: TrailRoute) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("TrailMap Route Shares", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safeName = route.name.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let filename = (safeName.isEmpty ? "Route" : safeName) + ".trailmaproute"
        let url = folder.appendingPathComponent(filename)
        try routeExportData(route).write(to: url, options: .atomic)
        return url
    }
    private func routeForSave(_ route: TrailRoute) -> TrailRoute {
        var stored = route
        let now = ISO8601DateFormatter().string(from: Date())
        if let existing = routes.first(where: { $0.id == route.id }) {
            stored.createdAt = existing.createdAt ?? route.createdAt ?? now
            stored.revision = (existing.revision ?? route.revision ?? 0) + 1
            stored.updatedAt = now
        } else {
            stored.createdAt = route.createdAt ?? now
            stored.revision = route.revision ?? 1
            stored.updatedAt = route.updatedAt ?? now
        }
        return stored
    }
    @discardableResult func saveRoute(_ route: TrailRoute) -> Bool {
        do {
            let stored = routeForSave(route)
            try writeRoute(stored)
            if let index = routes.firstIndex(where: { $0.id == stored.id }) { routes[index] = stored }
            else { routes.append(stored) }
            return true
        } catch {
            message = "Could not save this route. Check its points and segment data."
            return false
        }
    }
    private static func validate(_ package: TrailRoutePackage) throws {
        guard package.format == "trailmap-route", package.version == 1,
              !package.route.id.isEmpty, package.route.id.count <= 128,
              !package.route.id.hasPrefix("included:"),
              !package.route.name.isEmpty, package.route.name.count <= 160,
              package.route.segments.count <= 500, package.route.pins.count <= 5000 else {
            throw RouteImportError.invalid
        }
        func validCoordinate(_ c: [Double]) -> Bool {
            c.count == 2 && c.allSatisfy(\.isFinite) && (-180...180).contains(c[0]) && (-90...90).contains(c[1])
        }
        for segment in package.route.segments {
            guard !segment.id.isEmpty, segment.id.count <= 128, !segment.name.isEmpty,
                  segment.name.count <= 160, segment.color.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil,
                  segment.points.count <= 100_000, (segment.geometry?.count ?? 0) <= 500_000 else { throw RouteImportError.invalid }
            guard segment.points.allSatisfy({ !$0.id.isEmpty && $0.id.count <= 128 && $0.order > 0 && $0.name.count <= 160 && validCoordinate($0.coordinates) }) else { throw RouteImportError.invalid }
            guard segment.geometry?.allSatisfy(validCoordinate) ?? true else { throw RouteImportError.invalid }
            if let elevation = segment.elevation {
                guard elevation.samples.count <= 100_000,
                      [elevation.gainMeters, elevation.lossMeters, elevation.distanceMeters].compactMap({ $0 }).allSatisfy({ $0.isFinite && $0 >= 0 }),
                      elevation.samples.allSatisfy({ $0.distanceMeters.isFinite && $0.distanceMeters >= 0 && ($0.elevationMeters == nil || $0.elevationMeters!.isFinite) }) else { throw RouteImportError.invalid }
            }
        }
        guard package.route.pins.allSatisfy({ !$0.id.isEmpty && $0.id.count <= 128 && $0.name.count <= 160 && $0.icon.count <= 80 && validCoordinate($0.coordinates) }) else { throw RouteImportError.invalid }
    }
    enum RouteImportError: LocalizedError {
        case invalid, duplicate
        var errorDescription: String? {
            switch self {
            case .invalid: "This is not a valid TrailMap route export. Check its format, coordinates, and values."
            case .duplicate: "This route is already in your library."
            }
        }
    }
    private static func checksum(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    func refreshFreshness() {
        if location != nil && validLocation == nil { location = nil; updateMatches() }
        if let heading, abs(heading.timestamp.timeIntervalSinceNow) >= 30 { self.heading = nil }
    }
    func scanImportFolder() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let inbox = docs.appendingPathComponent("Import", isDirectory: true)
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil) else { return }
        for file in files where file.pathExtension.lowercased() == "pdf" {
            guard let digest = try? Self.checksum(file), !maps.contains(where: { $0.checksum == digest }),
                  !(defaults.stringArray(forKey: "ignoredImports") ?? []).contains(digest) else { continue }
            importFiles([file])
        }
    }
    func rename(_ map: MapRecord, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var copy = maps
        if let i = copy.firstIndex(of: map) { copy[i].name = trimmed }
        do { try save(copy) } catch { message = "Could not save the map name." }
    }
    func delete(_ map: MapRecord) {
        do {
            if RegionMapRegistry.source(for: map.regionID) != nil {
                try save(maps.filter { $0.id != map.id })
                if map.regionID == "tahoe-desolation" { defaults.removeObject(forKey: "tahoeDevelopmentRegistered") }
                if map.regionID == "glacier-national-park" { defaults.removeObject(forKey: "glacierNationalParkRegistered") }
                if map.regionID == "yosemite-national-park" { defaults.removeObject(forKey: "yosemiteNationalParkRegistered") }
                if active?.id == map.id {
                    activeRouteID = nil
                    home()
                }
                updateMatches()
                return
            }
            let source = url(map)
            let staged = directory.appendingPathComponent(map.id.uuidString + ".deleting")
            try FileManager.default.moveItem(at: source, to: staged)
            do {
                try save(maps.filter { $0.id != map.id })
                do {
                    try FileManager.default.removeItem(at: staged)
                } catch {
                    try FileManager.default.moveItem(at: staged, to: source)
                    try save(maps + [map])
                    throw error
                }
            } catch {
                if FileManager.default.fileExists(atPath: staged.path) {
                    try? FileManager.default.moveItem(at: staged, to: source)
                }
                throw error
            }
            defaults.removeObject(forKey: "viewport." + map.id.uuidString)
            if let checksum = map.checksum {
                var ignored = defaults.stringArray(forKey: "ignoredImports") ?? []
                if !ignored.contains(checksum) { ignored.append(checksum) }
                defaults.set(ignored, forKey: "ignoredImports")
            }
            if map.regionID == "tahoe-desolation" { defaults.removeObject(forKey: "tahoeDevelopmentRegistered") }
            if map.regionID == "glacier-national-park" { defaults.removeObject(forKey: "glacierNationalParkRegistered") }
            if map.regionID == "yosemite-national-park" { defaults.removeObject(forKey: "yosemiteNationalParkRegistered") }
            if active?.id == map.id {
                activeRouteID = nil
                home()
            }
            updateMatches()
        } catch { message = "Could not update the library." }
    }
    private func activate(_ map: MapRecord) {
        active = map
        defaults.set("map", forKey: "lastPage")
        defaults.set(map.id.uuidString, forKey: "lastMap")
        guard let routeID = activeRouteID else { return }

        if routeID.hasPrefix("included:") {
            // Included routes are catalog-owned. The old overlap-only check
            // looked exclusively in the custom route array and therefore cleared
            // every persisted included route as soon as its map was activated.
            guard let included = includedRouteSummary(typedID: routeID), included.map.id == map.id else {
                activeRouteID = nil
                return
            }
            return
        }

        guard let route = routes.first(where: { $0.id == routeID }),
              ownerMap(for: route)?.id == map.id else {
            activeRouteID = nil
            return
        }
    }

    func open(_ map: MapRecord) {
        // Vector-tile regions (PMTiles) have no PDF page; open them directly.
        if RegionMapRegistry.source(for: map.regionID) != nil {
            activate(map)
            return
        }
        guard FileManager.default.fileExists(atPath: url(map).path),
              PDFDocument(url: url(map))?.page(at: 0) != nil else {
            message = "This map could not be opened. Try reimporting it."
            return
        }
        activate(map)
    }
    func home() { active = nil; rememberLibrary() }
    func markLibraryShown() { rememberLibrary() }
    func markMapShown(_ map: MapRecord) {
        guard maps.contains(where: { $0.id == map.id }) else { return }
        defaults.set("map", forKey: "lastPage")
        defaults.set(map.id.uuidString, forKey: "lastMap")
    }
    var validLocation: CLLocation? {
        guard let fix = location, fix.horizontalAccuracy >= 0,
              abs(fix.timestamp.timeIntervalSinceNow) < 30 else { return nil }
        return fix
    }
    var sortedMaps: [MapRecord] {
        maps.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
        }
    }
    func isAtLocation(_ map: MapRecord) -> Bool { matches.contains(where: { $0.id == map.id }) }
    func updateMatches() {
        guard let fix = validLocation else { matches = []; return }
        let coordinate = [fix.coordinate.longitude, fix.coordinate.latitude]
        matches = sortedMaps.filter { map in
            if RegionMapRegistry.source(for: map.regionID)?.footprint != nil {
                return routeCoordinate(coordinate, isCoveredBy: map)
            }
            return map.reference.contains(fix)
        }
    }
    func viewport(_ id: UUID) -> ViewportState? {
        guard let data = defaults.data(forKey: "viewport." + id.uuidString) else { return nil }
        return try? JSONDecoder().decode(ViewportState.self, from: data)
    }
    func saveViewport(_ state: ViewportState, for id: UUID) {
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: "viewport." + id.uuidString) }
    }
    private func updateSensors() {
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            manager.startUpdatingLocation()
            if CLLocationManager.headingAvailable() { manager.startUpdatingHeading() }
        default:
            manager.stopUpdatingLocation()
            #if os(iOS)
            manager.stopUpdatingHeading()
            #endif
            location = nil; heading = nil
        }
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { updateSensors() }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let fix = locations.last, CLLocationCoordinate2DIsValid(fix.coordinate),
              fix.horizontalAccuracy >= 0, abs(fix.timestamp.timeIntervalSinceNow) < 30,
              location == nil || fix.timestamp >= location!.timestamp else { return }
        location = fix; updateMatches()
    }
    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        heading = newHeading.headingAccuracy >= 0 ? newHeading : nil
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        location = nil; heading = nil; matches = []
    }
}

/// On-device storage accounting for the Settings screen.
///
/// Walks the app's containers (Application Support, Documents, Caches) and
/// reports a human-readable breakdown. Application Support contents owned by
/// TrailMap (Maps, Routes, Packs, drafts) are expanded one level so each
/// imported map, region pack, and the routes store appear as their own row.
enum StorageReport {
    struct Item: Identifiable {
        let name: String
        let bytes: Int64
        var id: String { name }
    }

    private static let fileManager = FileManager.default

    /// Recursive byte size of a file or directory (0 when unreadable).
    static func size(of url: URL) -> Int64 {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey,
                                                            .fileSizeKey, .totalFileAllocatedSizeKey]) else { return 0 }
        if values.isDirectory == true {
            guard let children = try? fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) else { return 0 }
            return children.reduce(0) { $0 + size(of: $1) }
        }
        return Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
    }

    static func size(of route: TrailRoute) -> Int64 {
        let documents = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Routes", isDirectory: true)
        let key = SHA256.hash(data: Data(route.id.utf8)).map { String(format: "%02x", $0) }.joined()
        let files = [documents.appendingPathComponent("v2", isDirectory: true).appendingPathComponent(key + ".trailmaproute"),
                     documents.appendingPathComponent("Documents", isDirectory: true).appendingPathComponent(key + ".json")]
        return files.reduce(0) { $0 + size(of: $1) }
    }

    private static func children(of url: URL) -> [URL] {
        (try? fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey]))?
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending } ?? []
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }

    /// Breakdown rows sorted by size, largest first. Names are prefixed with
    /// their container so the sheet reads like a file tree.
    static func items() -> [Item] {
        var items: [Item] = []
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        for child in children(of: support) {
            let name = child.lastPathComponent
            guard name.hasPrefix("TrailMap") else {
                let bytes = size(of: child)
                if bytes > 0 { items.append(Item(name: "Application Support/\(name)", bytes: bytes)) }
                continue
            }
            // Expand TrailMap's own storage one level for a useful breakdown.
            for sub in children(of: child) {
                let subName = sub.lastPathComponent
                if isDirectory(sub), subName == "Packs" {
                    var packBytes: Int64 = 0
                    for pack in children(of: sub) where isDirectory(pack) {
                        let bytes = size(of: pack)
                        packBytes += bytes
                        items.append(Item(name: "Region pack · \(pack.lastPathComponent)", bytes: bytes))
                    }
                    for file in children(of: sub) where !isDirectory(file) {
                        let bytes = size(of: file)
                        packBytes += bytes
                        if bytes > 0 { items.append(Item(name: "Packs/\(file.lastPathComponent)", bytes: bytes)) }
                    }
                    if packBytes == 0 { items.append(Item(name: "Region packs", bytes: 0)) }
                } else if isDirectory(sub), subName == "Maps" {
                    for file in children(of: sub) {
                        let bytes = size(of: file)
                        if bytes > 0 { items.append(Item(name: "Map · \(file.deletingPathExtension().lastPathComponent)", bytes: bytes)) }
                    }
                } else {
                    items.append(Item(name: "\(name)/\(subName)", bytes: size(of: sub)))
                }
            }
        }
        let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let documentBytes = size(of: documents)
        if documentBytes > 0 { items.append(Item(name: "Documents", bytes: documentBytes)) }
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let cacheBytes = size(of: caches)
        if cacheBytes > 0 { items.append(Item(name: "Caches", bytes: cacheBytes)) }
        return items.filter { $0.bytes > 0 }.sorted { $0.bytes > $1.bytes }
    }

    static func totalBytes() -> Int64 { items().reduce(0) { $0 + $1.bytes } }
}
