import Foundation
import SQLite3
import Compression

enum TahoeResources {
    static var directory: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("TahoeDevelopment")
    }

    struct Place: Decodable, Identifiable {
        let name: String
        let coordinate: [Double]
        let kind: String?
        let aliases: [String]?
        var id: String { "\(name)-\(coordinate)" }

        init(name: String, coordinate: [Double], kind: String? = nil, aliases: [String]? = nil) {
            self.name = name
            self.coordinate = coordinate
            self.kind = kind
            self.aliases = aliases
        }
    }

    static func places() -> [Place] {
        places(in: directory)
    }

    /// Load the places index (SQLite preferred, JSON fallback) from any region
    /// pack directory. Returns an empty list when the pack has no places yet.
    static func places(in directory: URL?) -> [Place] {
        if let url = directory?.appendingPathComponent("places.sqlite", isDirectory: false),
           FileManager.default.fileExists(atPath: url.path) {
            return places(fromSQLite: url)
        }
        guard let url = directory?.appendingPathComponent("places.json", isDirectory: false),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Place].self, from: data)) ?? []
    }

    private static func sqliteTableExists(_ db: OpaquePointer, _ table: String) -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", -1, &statement, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, table, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        return sqlite3_step(statement) == SQLITE_ROW
    }

    private static func places(fromSQLite url: URL) -> [Place] {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db = handle else {
            sqlite3_close(handle)
            return []
        }
        defer { sqlite3_close(db) }

        let hasCategories = sqliteTableExists(db, "place_categories")
        let hasAliases = sqliteTableExists(db, "place_aliases")
        var aliasesByID: [Int64: [String]] = [:]
        if hasAliases {
            var aliasQuery: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT place_id, alias FROM place_aliases ORDER BY place_id, alias", -1, &aliasQuery, nil) == SQLITE_OK {
                while sqlite3_step(aliasQuery) == SQLITE_ROW {
                    let placeID = sqlite3_column_int64(aliasQuery, 0)
                    if let raw = sqlite3_column_text(aliasQuery, 1) {
                        aliasesByID[placeID, default: []].append(String(cString: raw))
                    }
                }
            }
            sqlite3_finalize(aliasQuery)
        }

        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        let sql = hasCategories
            ? "SELECT places.id, places.name, places.lon, places.lat, place_categories.kind FROM places LEFT JOIN place_categories ON place_categories.place_id=places.id ORDER BY places.normalized, places.name"
            : "SELECT id, name, lon, lat, NULL FROM places ORDER BY normalized, name"
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK else { return [] }
        var result: [Place] = []
        while sqlite3_step(query) == SQLITE_ROW {
            let placeID = sqlite3_column_int64(query, 0)
            let name = sqlite3_column_text(query, 1).map { String(cString: $0) } ?? ""
            let kind: String?
            if sqlite3_column_type(query, 4) == SQLITE_NULL {
                kind = nil
            } else {
                kind = sqlite3_column_text(query, 4).map { String(cString: $0) }
            }
            result.append(Place(name: name,
                                coordinate: [sqlite3_column_double(query, 2), sqlite3_column_double(query, 3)],
                                kind: kind,
                                aliases: aliasesByID[placeID]))
        }
        return result
    }

    static var map: URL? {
        directory?.appendingPathComponent("Tahoe Desolation.pdf")
    }

    static var vectorMap: URL? {
        let url = directory?.appendingPathComponent("base.pmtiles", isDirectory: false)
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    static var terrainTiles: URL? {
        let url = directory?.appendingPathComponent("terrain.pmtiles", isDirectory: false)
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    static var contours: URL? {
        let url = directory?.appendingPathComponent("contours.pmtiles", isDirectory: false)
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    static var coverageBounds: (west: Double, south: Double, east: Double, north: Double)? {
        struct Coverage: Decodable { let bounds: [Double] }
        guard let url = directory?.appendingPathComponent("coverage.json", isDirectory: false),
              let data = try? Data(contentsOf: url),
              let coverage = try? JSONDecoder().decode(Coverage.self, from: data),
              coverage.bounds.count == 4 else { return nil }
        return (coverage.bounds[0], coverage.bounds[1], coverage.bounds[2], coverage.bounds[3])
    }
}

private struct TahoeGraph: Decodable {
    let nodes: [[Double]]
    let edges: [[Int]]
}

/// Per-region resource resolution. A region pack directory is the directory
/// containing the region's base PMTiles archive — routing/elevation/places
/// sidecars (`graph.sqlite`, `elevation.sqlite`, `places.sqlite`) live next to
/// it when the region provides them. This works uniformly for bundle-shipped
/// regions (Tahoe, Glacier) and future installed packs because the registry
/// always points at the region's base archive.
enum RegionResources {
    static func directory(for regionID: String?) -> URL? {
        guard let source = RegionMapRegistry.source(for: regionID),
              let url = source.pmtilesURL else { return nil }
        return url.deletingLastPathComponent()
    }

    static func places(for regionID: String?) -> [TahoeResources.Place] {
        struct CartographySearch: Decodable { let search: [TahoeResources.Place] }

        let directory = directory(for: regionID)
        guard let url = RegionMapRegistry.source(for: regionID)?.cartographyURL else {
            return TahoeResources.places(in: directory)
        }
        if FileManager.default.fileExists(atPath: url.path),
           let data = try? Data(contentsOf: url, options: .mappedIfSafe),
           let cartography = try? JSONDecoder().decode(CartographySearch.self, from: data) {
            let places = cartography.search.filter {
                $0.coordinate.count == 2 &&
                (-180.0...180.0).contains($0.coordinate[0]) &&
                (-90.0...90.0).contains($0.coordinate[1]) &&
                !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            if !places.isEmpty { return places }
        }
        return TahoeResources.places(in: directory)
    }
}

enum TahoeRoutingMode: String, Codable, Sendable {
    case magnet
    case line
}

enum TahoeLegPartKind: String, Codable, Sendable {
    case network, connector, direct, legacyUnknown
}

struct TahoeLegPart: Codable, Equatable, Sendable {
    let kind: TahoeLegPartKind
    let coordinates: [[Double]]
}

struct TahoeLeg: Codable, Equatable, Sendable {
    let coordinates: [[Double]]
    let followsTrail: Bool
    /// User intent for this leg. Nil in older saved routes means legacy Magnet behavior.
    var routingMode: TahoeRoutingMode? = nil
    var parts: [TahoeLegPart]? = nil

    var effectiveRoutingMode: TahoeRoutingMode { routingMode ?? .magnet }
    var resolvedParts: [TahoeLegPart] {
        parts ?? [.init(kind: followsTrail ? .network : .direct, coordinates: coordinates)]
    }
    var acceptanceReason: String? {
        if resolvedParts.contains(where: { $0.kind == .network }) { return nil }
        if resolvedParts.contains(where: { $0.kind == .direct }) {
            return effectiveRoutingMode == .line ? "userSelectedDirect" : "noTrailConnection"
        }
        return nil
    }
}

enum TahoeRoutingError: Error {
    case missingResources, invalidTerrain
}

/// Registry of per-region router instances. Routing state (graph, terrain,
/// leg cache) is keyed by the region pack directory so adding a routing graph
/// to a new region never touches another region's routing. Instances are
/// long-lived: the graph/DEM files are large and parsed lazily once.
private final class TahoeRoutingRegistry: @unchecked Sendable {
    static let shared = TahoeRoutingRegistry()
    private let lock = NSLock()
    private var instances: [String: TahoeRouting] = [:]

    private func key(for directory: URL?) -> String {
        guard let directory else { return "none" }
        var path = directory.standardizedFileURL.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }

    func instance(for directory: URL?) -> TahoeRouting {
        lock.lock()
        defer { lock.unlock() }
        let key = key(for: directory)
        if let existing = instances[key] { return existing }
        let created = TahoeRouting(directory: directory)
        instances[key] = created
        return created
    }

    func invalidate(for directory: URL?) {
        lock.lock()
        defer { lock.unlock() }
        instances.removeValue(forKey: key(for: directory))
    }
}

actor TahoeRouting {
    /// Legacy shared instance (Tahoe pack). Prefer `forRegion(_:)`.
    static let shared = TahoeRoutingRegistry.shared.instance(for: TahoeResources.directory)

    /// Router for a map region, resolved through `RegionResources`. Regions
    /// without a routing graph still return a router — it degrades to
    /// straight-line legs instead of throwing.
    static func forRegion(_ regionID: String?) -> TahoeRouting {
        TahoeRoutingRegistry.shared.instance(for: RegionResources.directory(for: regionID))
    }

    /// Drop the cached router for a pack directory after its bytes are replaced.
    /// The next `forRegion` call reparses graph/DEM sidecars and starts with an
    /// empty leg cache; any in-flight route keeps its private old instance.
    static func invalidate(for directory: URL?) {
        TahoeRoutingRegistry.shared.invalidate(for: directory)
    }

    private struct Edge {
        let node: Int
        let meters: Double
    }

    private struct Snap {
        let a: Int
        let b: Int
        let fraction: Double
        let point: [Double]
    }

    private struct QueueEntry {
        let node: Int
        let distance: Double
    }

    private struct LegKey: Hashable {
        let start: [Double]
        let end: [Double]
    }

    private let directory: URL?

    init(directory: URL? = TahoeResources.directory) { self.directory = directory }

    private var nodes: [[Double]] = []
    private var outgoing: [[Edge]] = []
    private var physicalEdges: [(Int, Int)] = []
    private var edgeCells: [Int64: [Int]] = [:]
    private var cellDegrees = 0.001
    private var terrain: TahoeTerrain?
    private var legCache: [LegKey: TahoeLeg] = [:]
    private var legCacheOrder: [LegKey] = []

    private var didLoad = false

    /// True when the region pack ships a routing graph. When false, magnet
    /// routing degrades to straight-line legs (the caller surfaces a notice).
    var graphAvailable: Bool {
        guard let root = directory else { return false }
        return FileManager.default.fileExists(atPath: root.appendingPathComponent("graph.sqlite", isDirectory: false).path)
            || FileManager.default.fileExists(atPath: root.appendingPathComponent("graph.json", isDirectory: false).path)
    }

    private func load() throws {
        guard !didLoad else { return }
        didLoad = true
        guard let root = directory else { return }
        // Elevation sidecar is optional: without it, legs still route but the
        // profile is empty. Corrupt/missing DEM never blocks routing.
        let elevationURL = root.appendingPathComponent("elevation.sqlite", isDirectory: false)
        if FileManager.default.fileExists(atPath: elevationURL.path),
           let grid = try? TahoeTerrain(url: elevationURL) {
            terrain = grid
        }
        // Routing graph is optional: without it, every magnet leg falls back
        // to a straight line because the empty graph never snaps.
        let graphSQLite = root.appendingPathComponent("graph.sqlite", isDirectory: false)
        if FileManager.default.fileExists(atPath: graphSQLite.path) {
            try loadGraphSQLite(graphSQLite)
        } else if FileManager.default.fileExists(atPath: root.appendingPathComponent("graph.json", isDirectory: false).path) {
            let graph = try JSONDecoder().decode(TahoeGraph.self, from: Data(contentsOf: root.appendingPathComponent("graph.json")))
            nodes = graph.nodes
            outgoing = Array(repeating: [], count: nodes.count)
            var edgeSet = Set<[Int]>()
            for pair in graph.edges {
                guard pair.count == 2, nodes.indices.contains(pair[0]), nodes.indices.contains(pair[1]) else { continue }
                let a = pair[0], b = pair[1]
                outgoing[a].append(Edge(node: b, meters: Self.distance(nodes[a], nodes[b])))
                if edgeSet.insert([min(a, b), max(a, b)]).inserted { physicalEdges.append((a,b)) }
            }
            rebuildEdgeCells()
        }
    }

    private func loadGraphSQLite(_ url: URL) throws {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db = handle else {
            sqlite3_close(handle)
            throw TahoeRoutingError.missingResources
        }
        defer { sqlite3_close(db) }

        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        guard sqlite3_prepare_v2(db, "SELECT value FROM meta WHERE key='cellDegrees'", -1, &query, nil) == SQLITE_OK else {
            throw TahoeRoutingError.missingResources
        }
        if sqlite3_step(query) == SQLITE_ROW, let text = sqlite3_column_text(query, 0) {
            cellDegrees = Double(String(cString: text)) ?? cellDegrees
        }
        sqlite3_reset(query)

        nodes = []
        guard sqlite3_prepare_v2(db, "SELECT lonMicro, latMicro FROM nodes ORDER BY id", -1, &query, nil) == SQLITE_OK else {
            throw TahoeRoutingError.missingResources
        }
        while sqlite3_step(query) == SQLITE_ROW {
            nodes.append([Double(sqlite3_column_int64(query, 0)) / 1_000_000,
                          Double(sqlite3_column_int64(query, 1)) / 1_000_000])
        }
        sqlite3_finalize(query); query = nil
        guard !nodes.isEmpty else { throw TahoeRoutingError.missingResources }

        outgoing = Array(repeating: [], count: nodes.count)
        physicalEdges = []
        edgeCells = [:]
        guard sqlite3_prepare_v2(db, "SELECT a,b,flags,meters FROM edges ORDER BY id", -1, &query, nil) == SQLITE_OK else {
            throw TahoeRoutingError.missingResources
        }
        while sqlite3_step(query) == SQLITE_ROW {
            let a = Int(sqlite3_column_int64(query, 0))
            let b = Int(sqlite3_column_int64(query, 1))
            let flags = Int(sqlite3_column_int64(query, 2))
            let meters = sqlite3_column_double(query, 3)
            physicalEdges.append((a, b))
            if flags & 1 != 0, nodes.indices.contains(a), nodes.indices.contains(b) {
                outgoing[a].append(Edge(node: b, meters: meters))
            }
            if flags & 2 != 0, nodes.indices.contains(b), nodes.indices.contains(a) {
                outgoing[b].append(Edge(node: a, meters: meters))
            }
        }
        sqlite3_finalize(query); query = nil

        guard sqlite3_prepare_v2(db, "SELECT cellX,cellY,edgeID FROM edgeCells", -1, &query, nil) == SQLITE_OK else {
            throw TahoeRoutingError.missingResources
        }
        while sqlite3_step(query) == SQLITE_ROW {
            let key = Self.cellKey(Int(sqlite3_column_int64(query, 0)), Int(sqlite3_column_int64(query, 1)))
            let edgeID = Int(sqlite3_column_int64(query, 2))
            guard physicalEdges.indices.contains(edgeID) else { continue }
            edgeCells[key, default: []].append(edgeID)
        }
        sqlite3_finalize(query); query = nil
    }

    private static func cellKey(_ cellX: Int, _ cellY: Int) -> Int64 {
        (Int64(cellX) + 200_000) * 400_000 + (Int64(cellY) + 100_000)
    }

    private func rebuildEdgeCells() {
        edgeCells = [:]
        for (edgeID, edge) in physicalEdges.enumerated() {
            let a = nodes[edge.0], b = nodes[edge.1]
            let x0 = Int(floor(min(a[0], b[0]) / cellDegrees))
            let x1 = Int(floor(max(a[0], b[0]) / cellDegrees))
            let y0 = Int(floor(min(a[1], b[1]) / cellDegrees))
            let y1 = Int(floor(max(a[1], b[1]) / cellDegrees))
            for cx in x0...x1 {
                for cy in y0...y1 {
                    edgeCells[Self.cellKey(cx, cy), default: []].append(edgeID)
                }
            }
        }
    }

    func route(_ segments: [TrailSegment], modesBySegment: [[TahoeRoutingMode]]? = nil) throws -> [TrailSegment] {
        try load()
        try Task.checkCancellation()
        return try segments.enumerated().map { segmentIndex, input in
            var segment = input
            var legs: [TahoeLeg] = []
            for (legIndex, pair) in zip(segment.points, segment.points.dropFirst()).enumerated() {
                let (a, b) = pair
                try Task.checkCancellation()
                let mode = modesBySegment.flatMap { allModes in
                    allModes.indices.contains(segmentIndex) && allModes[segmentIndex].indices.contains(legIndex)
                        ? allModes[segmentIndex][legIndex] : nil
                } ?? .magnet
                if mode == .line {
                    let coordinates = [a.coordinates, b.coordinates]
                    legs.append(TahoeLeg(coordinates: coordinates, followsTrail: false, routingMode: .line,
                                         parts: [.init(kind: .direct, coordinates: coordinates)]))
                    continue
                }
                let key = LegKey(start: a.coordinates, end: b.coordinates)
                let leg = cachedLeg(for: key) ?? {
                    let routed = snapRoute(from: a.coordinates, to: b.coordinates)
                    storeLeg(routed, for: key)
                    return routed
                }()
                legs.append(TahoeLeg(coordinates: leg.coordinates, followsTrail: leg.followsTrail, routingMode: .magnet, parts: leg.parts))
            }
            segment.localLegs = legs
            segment.geometry = legs.enumerated().flatMap { index, leg in
                index == 0 ? leg.coordinates : Array(leg.coordinates.dropFirst())
            }
            segment.elevation = try profile(segment.geometry ?? [])
            return segment
        }
    }

    private func cachedLeg(for key: LegKey) -> TahoeLeg? {
        guard let leg = legCache[key] else { return nil }
        legCacheOrder.removeAll { $0 == key }
        legCacheOrder.append(key)
        return leg
    }

    private func storeLeg(_ leg: TahoeLeg, for key: LegKey) {
        if legCache[key] == nil, legCache.count >= 256, let oldest = legCacheOrder.first {
            legCache.removeValue(forKey: oldest)
            legCacheOrder.removeFirst()
        }
        legCacheOrder.removeAll { $0 == key }
        legCache[key] = leg
        legCacheOrder.append(key)
    }

    private func candidateEdgeIDs(near point: [Double]) -> [Int] {
        let centerX = Int(floor(point[0] / cellDegrees))
        let centerY = Int(floor(point[1] / cellDegrees))
        var ids = Set<Int>()
        for dx in -3...3 {
            for dy in -3...3 {
                if let cells = edgeCells[Self.cellKey(centerX + dx, centerY + dy)] {
                    ids.formUnion(cells)
                }
            }
        }
        return Array(ids)
    }

    private func nearest(_ p: [Double]) -> Snap? {
        return nearest(p, maxDistance: 2_000)
    }

    private func nearest(_ p: [Double], maxDistance: Double) -> Snap? {
        let scale = cos(p[1] * .pi / 180)
        var best: Snap?
        var minimum = maxDistance * maxDistance
        let candidates = candidateEdgeIDs(near: p)
        let edgeIDs = candidates.isEmpty ? Array(physicalEdges.indices) : candidates
        for edgeID in edgeIDs {
            let (a, b) = physicalEdges[edgeID]
            let u = nodes[a], v = nodes[b]
            let ax = (u[0]-p[0])*scale*111_195, ay = (u[1]-p[1])*111_195
            let dx = (v[0]-u[0])*scale*111_195, dy = (v[1]-u[1])*111_195
            let square = dx*dx + dy*dy
            guard square > 0 else { continue }
            let t = min(1, max(0, -(ax*dx+ay*dy)/square))
            let x = ax + t*dx, y = ay + t*dy
            let squared = x*x + y*y
            if squared < minimum {
                minimum = squared
                best = Snap(a: a, b: b, fraction: t, point: Self.interpolate(u, v, t))
            }
        }
        return best
    }

    private func snapRoute(from start: [Double], to end: [Double]) -> TahoeLeg {
        let direct = TahoeLeg(coordinates: [start, end], followsTrail: false)
        let nearbyStart = nearest(start)
        let nearbyEnd = nearest(end)
        guard nearbyStart != nil || nearbyEnd != nil else { return direct }
        // When only one point is near a trail, still route the network portion
        // to the far point's closest edge and retain a direct connector there.
        let a = nearbyStart ?? nearest(start, maxDistance: .infinity)
        let b = nearbyEnd ?? nearest(end, maxDistance: .infinity)
        guard let a, let b else { return direct }
        func allowed(_ u: Int, _ v: Int) -> Bool { outgoing[u].contains { $0.node == v } }
        let aLength = Self.distance(nodes[a.a], nodes[a.b])
        let bLength = Self.distance(nodes[b.a], nodes[b.b])
        var best = Double.infinity
        var target: Int?
        var sameEdge = false
        if a.a == b.a, a.b == b.b,
           (a.fraction <= b.fraction ? allowed(a.a, a.b) : allowed(a.b, a.a)) {
            best = abs(a.fraction-b.fraction)*aLength
            sameEdge = true
        }
        let seeds = [(a.a, a.fraction*aLength, allowed(a.b, a.a)),
                     (a.b, (1-a.fraction)*aLength, allowed(a.a, a.b))]
        let goals = [(b.a, b.fraction*bLength, allowed(b.a, b.b)),
                     (b.b, (1-b.fraction)*bLength, allowed(b.b, b.a))]
        var costs: [Int: Double] = [:]
        var parents: [Int: Int] = [:]
        var queue: [QueueEntry] = []
        func push(_ entry: QueueEntry) {
            var i = queue.count
            queue.append(entry)
            while i > 0 {
                let parent = (i-1)/2
                guard queue[parent].distance > entry.distance else { break }
                queue.swapAt(i, parent)
                i = parent
            }
        }
        func pop() -> QueueEntry? {
            guard let first = queue.first else { return nil }
            queue.swapAt(0, queue.count-1)
            queue.removeLast()
            var i = 0
            while i*2+1 < queue.count {
                var child = i*2+1
                if child+1 < queue.count, queue[child+1].distance < queue[child].distance { child += 1 }
                guard queue[child].distance < queue[i].distance else { break }
                queue.swapAt(child, i)
                i = child
            }
            return first
        }
        for (node, cost, permitted) in seeds where permitted || cost < 0.001 {
            costs[node] = cost
            push(QueueEntry(node: node, distance: cost))
        }
        while let item = pop(), item.distance < best {
            if Task.isCancelled { return direct }
            guard item.distance == costs[item.node] else { continue }
            for (node, cost, permitted) in goals where item.node == node && (permitted || cost < 0.001) {
                if item.distance + cost < best {
                    best = item.distance + cost
                    target = item.node
                    sameEdge = false
                }
            }
            for edge in outgoing[item.node] {
                let cost = item.distance + edge.meters
                if cost < (costs[edge.node] ?? .infinity), cost < best {
                    costs[edge.node] = cost
                    parents[edge.node] = item.node
                    push(QueueEntry(node: edge.node, distance: cost))
                }
            }
        }
        guard sameEdge || target != nil else { return direct }
        var path: [[Double]] = []
        while let node = target {
            path.append(nodes[node])
            target = parents[node]
        }
        let core = [a.point] + Array(path.reversed()) + [b.point]
        var parts: [TahoeLegPart] = []
        if Self.distance(start, a.point) > 0.001 {
            parts.append(.init(kind: .connector, coordinates: [start, a.point]))
        }
        parts.append(.init(kind: .network, coordinates: core))
        if Self.distance(b.point, end) > 0.001 {
            parts.append(.init(kind: .connector, coordinates: [b.point, end]))
        }
        return TahoeLeg(coordinates: [start] + core + [end], followsTrail: true, parts: parts)
    }

    private func profile(_ line: [[Double]]) throws -> TrailElevation {
        guard let first = line.first else {
            return TrailElevation(samples: [], gainMeters: nil, lossMeters: nil, distanceMeters: 0)
        }
        guard let terrain else {
            let distance = zip(line, line.dropFirst()).reduce(0.0) { $0 + Self.distance($1.0, $1.1) }
            return TrailElevation(samples: [], gainMeters: nil, lossMeters: nil, distanceMeters: distance)
        }
        var coordinates = [first], distances = [0.0]
        var length = 0.0, next = 25.0
        for (a,b) in zip(line, line.dropFirst()) {
            let meters = Self.distance(a,b)
            guard meters > 1e-7 else { continue }
            while next <= length + meters {
                coordinates.append(Self.interpolate(a,b,(next-length)/meters))
                distances.append(next)
                next += 25
            }
            length += meters
        }
        if length > distances.last! {
            coordinates.append(line.last!)
            distances.append(length)
        }
        let samples = try zip(distances, coordinates).map { distance, coordinate in
            try Task.checkCancellation()
            return TrailElevationSample(distanceMeters: distance, elevationMeters: terrain.height(at: coordinate), coordinates: coordinate)
        }
        var gain = 0.0, loss = 0.0, valid = false
        // Median smoothing and a 3 m reversal threshold reduce DEM noise.
        var run: [Double] = []
        func closeRun() {
            defer { run.removeAll(keepingCapacity: true) }
            guard run.count >= 2 else { return }
            valid = true
            let filtered = run.indices.map { i -> Double in
                guard i > 0, i < run.count-1 else { return run[i] }
                return run[i-1...i+1].sorted()[1]
            }
            var anchor = filtered[0], extreme = anchor, direction = 0
            func accumulate() {
                let change = extreme - anchor
                if change >= 3 { gain += change }
                if change <= -3 { loss -= change }
            }
            for value in filtered.dropFirst() {
                if direction >= 0, value >= extreme { extreme = value; direction = 1 }
                else if direction <= 0, value <= extreme { extreme = value; direction = -1 }
                else if abs(value-extreme) >= 3 {
                    accumulate()
                    anchor = extreme
                    extreme = value
                    direction = -direction
                }
            }
            accumulate()
        }
        for sample in samples {
            if let height = sample.elevationMeters { run.append(height) } else { closeRun() }
        }
        closeRun()
        return TrailElevation(samples: samples, gainMeters: valid ? gain : nil,
                              lossMeters: valid ? loss : nil, distanceMeters: length)
    }

    static func distance(_ a: [Double], _ b: [Double]) -> Double {
        let factor = Double.pi / 180
        let h = pow(sin((b[1]-a[1])*factor/2),2) +
            cos(a[1]*factor)*cos(b[1]*factor)*pow(sin((b[0]-a[0])*factor/2),2)
        return 12_742_000 * asin(sqrt(min(1, max(0,h))))
    }

    private static func interpolate(_ a: [Double], _ b: [Double], _ t: Double) -> [Double] {
        [a[0]+(b[0]-a[0])*t, a[1]+(b[1]-a[1])*t]
    }
}

private final class TahoeTerrain {
    private let db: OpaquePointer
    private let west: Double, north: Double, dx: Double, dy: Double
    private let columns: Int, rows: Int
    private let hasEncoding: Bool
    private var blocks: [Int: Data] = [:]
    private var blockOrder: [Int] = []

    init(url: URL) throws {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw TahoeRoutingError.invalidTerrain
        }
        var query: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT west,north,stepLon,stepLat,columns,rows FROM grid WHERE id=1", -1, &query, nil) == SQLITE_OK,
              sqlite3_step(query) == SQLITE_ROW else {
            sqlite3_finalize(query)
            sqlite3_close(handle)
            throw TahoeRoutingError.invalidTerrain
        }
        west = sqlite3_column_double(query, 0)
        north = sqlite3_column_double(query, 1)
        dx = sqlite3_column_double(query, 2)
        dy = sqlite3_column_double(query, 3)
        columns = Int(sqlite3_column_int(query, 4))
        rows = Int(sqlite3_column_int(query, 5))
        sqlite3_finalize(query)
        var probe: OpaquePointer?
        hasEncoding = sqlite3_prepare_v2(handle, "SELECT encoding FROM blocks LIMIT 0", -1, &probe, nil) == SQLITE_OK
        sqlite3_finalize(probe)
        db = handle
    }

    deinit { sqlite3_close(db) }

    private func cachedBlock(_ key: Int) -> Data? {
        guard let data = blocks[key] else { return nil }
        blockOrder.removeAll { $0 == key }
        blockOrder.append(key)
        return data
    }

    private func storeBlock(_ key: Int, _ data: Data) {
        if blocks[key] == nil, blocks.count >= 24, let oldest = blockOrder.first {
            blocks.removeValue(forKey: oldest)
            blockOrder.removeFirst()
        }
        blockOrder.removeAll { $0 == key }
        blocks[key] = data
        blockOrder.append(key)
    }

    private func inflate(_ compressed: Data) -> Data? {
        var output = [UInt8](repeating: 0, count: 131_072)
        let written = compressed.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { destination in
                compression_decode_buffer(destination.baseAddress!.assumingMemoryBound(to: UInt8.self),
                                          destination.count,
                                          source.baseAddress!.assumingMemoryBound(to: UInt8.self),
                                          source.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == 131_072 else { return nil }
        return Data(output)
    }

    private func blockData(x: Int, y: Int) -> Data? {
        let bx = x / 256, by = y / 256, key = by * ((columns + 255) / 256) + bx
        if let cached = cachedBlock(key) { return cached }
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        let sql = hasEncoding
            ? "SELECT data, encoding FROM blocks WHERE gridID=1 AND blockX=? AND blockY=?"
            : "SELECT data FROM blocks WHERE gridID=1 AND blockX=? AND blockY=?"
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_int(query, 1, Int32(bx))
        sqlite3_bind_int(query, 2, Int32(by))
        guard sqlite3_step(query) == SQLITE_ROW, let blob = sqlite3_column_blob(query, 0) else { return nil }
        let raw = Data(bytes: blob, count: Int(sqlite3_column_bytes(query, 0)))
        var data = raw
        if hasEncoding, sqlite3_column_type(query, 1) != SQLITE_NULL,
           let text = sqlite3_column_text(query, 1) {
            let encoding = String(cString: text)
            if encoding == "deflate" || encoding == "zlib" {
                guard let inflated = inflate(raw) else { return nil }
                data = inflated
            }
        }
        guard data.count == 131_072 else { return nil }
        storeBlock(key, data)
        return data
    }

    private func pixel(_ x: Int, _ y: Int) -> Double? {
        guard (0..<columns).contains(x), (0..<rows).contains(y),
              let bytes = blockData(x: x, y: y) else { return nil }
        let i = 2 * ((y % 256) * 256 + x % 256)
        let value = Int16(bitPattern: UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8)
        return value == Int16.min ? nil : Double(value)
    }

    func height(at point: [Double]) -> Double? {
        let x = (point[0]-west)/dx-0.5, y = (north-point[1])/dy-0.5
        guard x.isFinite, y.isFinite, x >= 0, y >= 0, x < Double(columns), y < Double(rows) else { return nil }
        let column = Int(floor(x)), row = Int(floor(y))
        let u = x-Double(column), v = y-Double(row)
        var total = 0.0
        for (column, row, weight) in [(column,row,(1-u)*(1-v)), (column+1,row,u*(1-v)),
                                       (column,row+1,(1-u)*v), (column+1,row+1,u*v)] where weight > 1e-10 {
            guard let value = pixel(column, row) else { return nil }
            total += value*weight
        }
        return total
    }
}
