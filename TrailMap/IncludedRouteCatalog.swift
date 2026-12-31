import Foundation
import SQLite3
import zlib

struct IncludedRouteSummary: Identifiable, Equatable {
    var routeID: String
    var typedID: String
    var databaseURL: URL
    var name: String
    var normalizedName: String
    var tripType: String
    var distanceMeters: Double
    var gainMeters: Double
    var lossMeters: Double?
    var west: Double
    var south: Double
    var east: Double
    var north: Double
    var startCoordinate: [Double]?
    var routeRevision: Int

    var id: String { typedID }

    func overlaps(_ bounds: (west: Double, south: Double, east: Double, north: Double)) -> Bool {
        west <= bounds.east && east >= bounds.west && south <= bounds.north && north >= bounds.south
    }
}

struct IncludedRouteCatalog {
    var regionID: String
    var revision: String?
    var routes: [IncludedRouteSummary]
}

enum IncludedRouteCatalogError: Error {
    case unreadable, unsupportedSchema, missingDetail, invalidDetail
}

enum IncludedRouteCatalogLoader {
    private static var cache: [String: Result<IncludedRouteCatalog, Error>] = [:]
    fileprivate static var detailCache: [String: TrailRoute] = [:]

    static func catalog(for regionID: String, revision: String? = nil, url: URL) -> IncludedRouteCatalog? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let stamp = "\(attributes?[.size] as? Int ?? 0)-\((attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        let key = url.standardizedFileURL.path + "|" + regionID + "|" + (revision ?? "") + "|" + stamp
        if let cached = cache[key], case .success(let catalog) = cached { return catalog }
        do {
            let catalog = try load(regionID: regionID, revision: revision, url: url)
            cache[key] = .success(catalog)
            return catalog
        } catch {
            cache[key] = .failure(error)
            return nil
        }
    }

    static func clearCache() { cache.removeAll(); detailCache.removeAll() }

    /// Decode geometry-only route shells for exploration. Profile and warning
    /// payloads remain part of the committed-route detail path so browsing a
    /// catalog does not pay elevation decode cost.
    static func geometryRoutes(for summaries: [IncludedRouteSummary], isCancelled: () -> Bool = { false }) -> [String: TrailRoute] {
        var output: [String: TrailRoute] = [:]
        guard !isCancelled() else { return [:] }
        for group in Dictionary(grouping: summaries, by: { $0.databaseURL.standardizedFileURL.path }).values {
            if isCancelled() { return [:] }
            guard let url = group.first?.databaseURL, let db = try? open(url) else { continue }
            let wanted = Dictionary(uniqueKeysWithValues: group.map { ($0.routeID, $0) })
            var geometries: [String: [[Double]]] = [:]
            do {
                defer { sqlite3_close(db) }
                var statement: OpaquePointer?
                let sql = "SELECT route_id,geometry_encoding,geometry_blob FROM route_details"
                guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { continue }
                defer { sqlite3_finalize(statement) }
                while sqlite3_step(statement) == SQLITE_ROW {
                    if isCancelled() { return [:] }
                    guard let rawID = sqlite3_column_text(statement, 0) else { continue }
                    let routeID = String(cString: rawID)
                    guard wanted[routeID] != nil else { continue }
                    func blob(_ index: Int32) -> Data {
                        guard let raw = sqlite3_column_blob(statement, index) else { return Data() }
                        return Data(bytes: raw, count: Int(sqlite3_column_bytes(statement, index)))
                    }
                    let encoding = sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? ""
                    guard let data = try? decodedJSONData(encoding: encoding, blob: blob(2)),
                          let geometry = try? JSONDecoder().decode([[Double]].self, from: data),
                          geometry.count > 1 else { continue }
                    geometries[routeID] = geometry
                }
            }
            if isCancelled() { return [:] }
            for (routeID, geometry) in geometries {
                guard let summary = wanted[routeID] else { continue }
                let endpoints = [geometry.first, geometry.last].compactMap { $0 }.enumerated().map { index, coordinates in
                    TrailRoutePoint(id: "\(summary.typedID)-endpoint-\(index)", name: index == 0 ? "Start" : "End", order: index, coordinates: coordinates)
                }
                let segment = TrailSegment(id: summary.typedID + "-segment", name: summary.name, color: "#CE5F32",
                                           points: endpoints, geometry: geometry, visible: true)
                output[summary.typedID] = TrailRoute(id: summary.typedID, name: summary.name,
                                                     segments: [segment], pins: [], revision: summary.routeRevision)
            }
        }
        return output
    }

    fileprivate static func open(_ url: URL) throws -> OpaquePointer? {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw IncludedRouteCatalogError.unreadable
        }
        return handle
    }

    private static func load(regionID: String, revision: String?, url: URL) throws -> IncludedRouteCatalog {
        guard let db = try open(url) else { throw IncludedRouteCatalogError.unreadable }
        defer { sqlite3_close(db) }

        var versionStatement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &versionStatement, nil) == SQLITE_OK else {
            throw IncludedRouteCatalogError.unreadable
        }
        let schemaVersion = sqlite3_step(versionStatement) == SQLITE_ROW ? sqlite3_column_int(versionStatement, 0) : 0
        sqlite3_finalize(versionStatement)
        guard schemaVersion == 2 else { throw IncludedRouteCatalogError.unsupportedSchema }

        var catalogRevision = revision
        var metaStatement: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT value FROM meta WHERE key='catalogRevision'", -1, &metaStatement, nil) == SQLITE_OK {
            if sqlite3_step(metaStatement) == SQLITE_ROW, let raw = sqlite3_column_text(metaStatement, 0) {
                catalogRevision = String(cString: raw)
            }
            sqlite3_finalize(metaStatement)
        }

        var statement: OpaquePointer?
        let sql = """
        SELECT id,name,normalized_name,trip_type,distance_m,gain_m,loss_m,west,south,east,north,start_lon,start_lat,route_revision
        FROM routes WHERE status='published' ORDER BY normalized_name
        """
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw IncludedRouteCatalogError.unreadable }
        defer { sqlite3_finalize(statement) }

        var routes: [IncludedRouteSummary] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            func text(_ index: Int32) -> String {
                guard let raw = sqlite3_column_text(statement, index) else { return "" }
                return String(cString: raw)
            }
            let routeID = text(0)
            routes.append(IncludedRouteSummary(
                routeID: routeID,
                typedID: "included:\(regionID):\(routeID)",
                databaseURL: url,
                name: text(1),
                normalizedName: text(2),
                tripType: text(3),
                distanceMeters: sqlite3_column_double(statement, 4),
                gainMeters: sqlite3_column_double(statement, 5),
                lossMeters: sqlite3_column_type(statement, 6) == SQLITE_NULL ? nil : sqlite3_column_double(statement, 6),
                west: sqlite3_column_double(statement, 7),
                south: sqlite3_column_double(statement, 8),
                east: sqlite3_column_double(statement, 9),
                north: sqlite3_column_double(statement, 10),
                startCoordinate: sqlite3_column_type(statement, 11) == SQLITE_NULL || sqlite3_column_type(statement, 12) == SQLITE_NULL
                    ? nil
                    : [sqlite3_column_double(statement, 11), sqlite3_column_double(statement, 12)],
                routeRevision: Int(sqlite3_column_int(statement, 13))))
        }
        return IncludedRouteCatalog(regionID: regionID, revision: catalogRevision, routes: routes)
    }

    fileprivate static func decodedJSONData(encoding: String, blob: Data) throws -> Data {
        switch encoding {
        case "identity-json":
            return blob
        case "zlib-json":
            let maxCapacity = 16 * 1024 * 1024
            guard !blob.isEmpty, blob.count <= maxCapacity else { throw IncludedRouteCatalogError.invalidDetail }
            var capacity = min(max(blob.count * 8, 4096), maxCapacity)
            while capacity <= maxCapacity {
                var output = [UInt8](repeating: 0, count: capacity)
                var written = uLongf(capacity)
                let result = blob.withUnsafeBytes { source in
                    output.withUnsafeMutableBytes { destination in
                        uncompress(destination.baseAddress!.assumingMemoryBound(to: Bytef.self), &written,
                                   source.baseAddress!.assumingMemoryBound(to: Bytef.self), uLong(blob.count))
                    }
                }
                switch result {
                case Z_OK:
                    return Data(output.prefix(Int(written)))
                case Z_BUF_ERROR:
                    guard capacity < maxCapacity else { throw IncludedRouteCatalogError.invalidDetail }
                    capacity = min(capacity * 2, maxCapacity)
                default:
                    throw IncludedRouteCatalogError.invalidDetail
                }
            }
            throw IncludedRouteCatalogError.invalidDetail
        default:
            throw IncludedRouteCatalogError.invalidDetail
        }
    }

    fileprivate static func decodedWarningCodes(json: String) -> [String] {
        guard let value = try? JSONSerialization.jsonObject(with: Data(json.utf8)),
              let entries = value as? [Any] else { return [] }
        var seen = Set<String>()
        var codes: [String] = []
        for entry in entries {
            let rawCode: String?
            if let code = entry as? String {
                rawCode = code
            } else if let object = entry as? [String: Any] {
                rawCode = (object["code"] as? String) ?? (object["type"] as? String)
            } else {
                rawCode = nil
            }
            guard let code = rawCode?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !code.isEmpty,
                  seen.insert(code).inserted else { continue }
            codes.append(code)
        }
        return codes
    }

    static func validate(_ url: URL, regionID: String, catalogRevision: String?, compatibleMapRevision: String?) -> Bool {
        guard let db = try? open(url) else { return false }
        defer { sqlite3_close(db) }
        func scalarText(_ sql: String) -> String? {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW, let raw = sqlite3_column_text(statement, 0) else { return nil }
            return String(cString: raw)
        }
        guard scalarText("PRAGMA quick_check") == "ok",
              scalarText("PRAGMA user_version") == "2",
              scalarText("SELECT value FROM meta WHERE key='schemaVersion'") == "2",
              scalarText("SELECT value FROM meta WHERE key='regionID'") == regionID,
              scalarText("SELECT value FROM meta WHERE key='catalogRevision'") == catalogRevision,
              scalarText("SELECT value FROM meta WHERE key='compatibleMapRevision'") == compatibleMapRevision,
              scalarText("SELECT COUNT(*) FROM routes WHERE status != 'published' OR id='' OR name='' OR distance_m < 0 OR gain_m < 0") == "0",
              scalarText("SELECT COUNT(*) FROM routes r LEFT JOIN route_details d ON d.route_id=r.id WHERE d.route_id IS NULL") == "0",
              scalarText("SELECT COUNT(*) FROM route_details d LEFT JOIN routes r ON r.id=d.route_id WHERE r.id IS NULL") == "0",
              scalarText("PRAGMA foreign_key_check") == nil else { return false }
        return true
    }
}


extension IncludedRouteSummary {
    func trailRoute(regionID: String, revision: String?) -> TrailRoute? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: databaseURL.path)
        let stamp = "\(attributes?[.size] as? Int ?? 0)-\((attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        let cacheKey = databaseURL.standardizedFileURL.path + "|" + routeID + "|" + stamp
        if let cached = IncludedRouteCatalogLoader.detailCache[cacheKey] { return cached }
        guard let db = try? IncludedRouteCatalogLoader.open(databaseURL) else { return nil }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        let sql = "SELECT geometry_encoding,geometry_blob,profile_encoding,profile_blob,warnings_json FROM route_details WHERE route_id=?"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, routeID, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }

        func text(_ index: Int32) -> String {
            guard let raw = sqlite3_column_text(statement, index) else { return "" }
            return String(cString: raw)
        }
        func blob(_ index: Int32) -> Data {
            guard let raw = sqlite3_column_blob(statement, index) else { return Data() }
            return Data(bytes: raw, count: Int(sqlite3_column_bytes(statement, index)))
        }
        guard let geometryData = try? IncludedRouteCatalogLoader.decodedJSONData(encoding: text(0), blob: blob(1)),
              let geometry = try? JSONDecoder().decode([[Double]].self, from: geometryData),
              geometry.count > 1 else { return nil }
        var profile: TrailElevation?
        if let profileData = try? IncludedRouteCatalogLoader.decodedJSONData(encoding: text(2), blob: blob(3)) {
            profile = try? JSONDecoder().decode(TrailElevation.self, from: profileData)
        }
        let warnings = IncludedRouteCatalogLoader.decodedWarningCodes(json: text(4))
        let endpoints = [geometry.first, geometry.last].compactMap { $0 }.enumerated().map { index, coordinates in
            TrailRoutePoint(id: "\(typedID)-endpoint-\(index)", name: index == 0 ? "Start" : "End", order: index, coordinates: coordinates)
        }
        let segment = TrailSegment(id: typedID + "-segment", name: name, color: "#CE5F32", points: endpoints,
                                   geometry: geometry, elevation: profile, visible: true)
        let route = TrailRoute(id: typedID, name: name, segments: [segment], pins: [], revision: routeRevision,
                               provenance: TrailProvenanceV2(packRefs: revision.map { [TrailPackRefV2(regionID: regionID, revision: $0)] } ?? [],
                                                             warningCodes: warnings))
        IncludedRouteCatalogLoader.detailCache[cacheKey] = route
        return route
    }
}
