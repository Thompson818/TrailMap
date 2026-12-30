import Foundation

enum RouteExplorerSource: String, Equatable, Codable {
    case included, custom

    var label: String { self == .included ? "Included" : "Custom" }
}

/// Explicit interaction state for Route Explorer. The persisted layer
/// preference lives outside this enum: when an active navigation route exists
/// the effective state is `.off`, while the preference remains stored per map.
enum RouteExplorerState: Equatable {
    case off
    case browsing
    case previewing(routeID: String)
    case choosingOverlap(routeIDs: [String], previewRouteID: String)

    var previewRouteID: String? {
        switch self {
        case .previewing(let id): return id
        case .choosingOverlap(_, let id): return id
        case .off, .browsing: return nil
        }
    }

    var isResolvingOverlap: Bool {
        if case .choosingOverlap = self { return true }
        return false
    }
}

struct RouteExplorerCandidate: Identifiable, Equatable {
    var id: String
    var name: String
    var source: RouteExplorerSource
    var colorHex: String
    var distanceMeters: Double?
    var gainMeters: Double?
    var startCoordinate: [Double]?
    var west: Double
    var south: Double
    var east: Double
    var north: Double

    static func validCoordinate(_ coordinate: [Double]?) -> [Double]? {
        guard let coordinate, coordinate.count == 2,
              coordinate[0].isFinite, coordinate[1].isFinite,
              (-180...180).contains(coordinate[0]), (-90...90).contains(coordinate[1]) else { return nil }
        return coordinate
    }

    var validStartCoordinate: [Double]? { Self.validCoordinate(startCoordinate) }

    var boundsAreValid: Bool {
        [west, south, east, north].allSatisfy(\.isFinite) && west <= east && south <= north
    }
}

struct RouteExplorerTap: Equatable {
    var routeIDs: [String] = []
    var badgeRouteIDs: [String] = []
}

struct RouteExplorerLine: Equatable, Encodable {
    var id: String
    var routeID: String
    var routeIDs: [String]
    var coordinates: [[Double]]
    var color: String
    var opacity: Double
    var emphasized: Bool
}

struct RouteExplorerGlint: Equatable, Encodable {
    var id: String
    var routeID: String
    var coordinates: [[Double]]
}

struct RouteExplorerStartBadge: Identifiable, Equatable, Encodable {
    var id: String
    var coordinate: [Double]
    var count: Int
    var routeIDs: [String]
    var containsIncluded: Bool
    var containsCustom: Bool
    var emphasized: Bool
}

struct RouteExplorerRenderModel: Equatable, Encodable {
    var lines: [RouteExplorerLine]
    var badges: [RouteExplorerStartBadge]
    var shimmerRouteIDs: [String]

    static let empty = RouteExplorerRenderModel(lines: [], badges: [], shimmerRouteIDs: [])
}

/// View-owned memoization for the pure render model. The key is supplied by
/// the caller because only the integration layer knows which geometry revision
/// and viewport quantization are significant. This cache never triggers view
/// updates itself; the currently evaluating body always receives the newly
/// computed value when the key changes.
final class RouteExplorerRenderModelCache {
    private var key: String?
    private var cached: RouteExplorerRenderModel = .empty

    func model(key: String, make: () -> RouteExplorerRenderModel) -> RouteExplorerRenderModel {
        guard key != self.key else { return cached }
        let next = make()
        self.key = key
        cached = next
        return next
    }
}

enum RouteExplorerEngine {
    static let maximumShimmeringRoutes = 12

    /// Screen-independent clustering radius. Both the point radius and the
    /// metric cap grow as the user zooms out, while close-range pins remain
    /// separable at hiking zooms.
    static func clusterRadiusMeters(metersPerPoint: Double) -> Double {
        guard metersPerPoint.isFinite, metersPerPoint > 0 else { return 150 }
        // Approximately the center-to-center spacing needed for 28-32 pt badges
        // plus a small gap. Because meters/point grows as the user zooms out,
        // the geographic consolidation range grows linearly with zoom distance.
        return max(8, metersPerPoint * 36)
    }

    /// Conservative viewport radius in meters. The fixed point envelope is
    /// intentionally larger than a phone screen so pitch, rotation, and safe
    /// area differences do not cause visible route pop-in.
    static func viewportRadiusMeters(metersPerPoint: Double) -> Double {
        guard metersPerPoint.isFinite, metersPerPoint > 0 else { return 5_000 }
        return max(750, metersPerPoint * 650)
    }

    static func candidate(_ route: TrailRoute) -> RouteExplorerCandidate? {
        var west = Double.infinity, south = Double.infinity
        var east = -Double.infinity, north = -Double.infinity
        var sawCoordinate = false
        for sequence in coordinateSequences(for: route) {
            for coordinate in sequence where valid(coordinate) {
                west = min(west, coordinate[0]); east = max(east, coordinate[0])
                south = min(south, coordinate[1]); north = max(north, coordinate[1])
                sawCoordinate = true
            }
        }
        guard sawCoordinate else { return nil }
        let sequences = coordinateSequences(for: route)
        let start = sequences.first?.first
            ?? route.segments.first(where: \.visible)?.points.first?.coordinates
        return RouteExplorerCandidate(
            id: route.id,
            name: route.name,
            source: .custom,
            colorHex: route.segments.first?.color ?? "#CE5F32",
            distanceMeters: route.summaryDistanceMeters,
            gainMeters: route.summaryGainMeters,
            startCoordinate: RouteExplorerCandidate.validCoordinate(start ?? []),
            west: west, south: south, east: east, north: north
        )
    }

    static func candidate(_ summary: IncludedRouteSummary) -> RouteExplorerCandidate {
        RouteExplorerCandidate(
            id: summary.typedID,
            name: summary.name,
            source: .included,
            colorHex: "#CE5F32",
            distanceMeters: summary.distanceMeters,
            gainMeters: summary.gainMeters,
            startCoordinate: summary.startCoordinate,
            west: summary.west, south: summary.south, east: summary.east, north: summary.north
        )
    }

    static func valid(_ coordinate: [Double]) -> Bool {
        RouteExplorerCandidate.validCoordinate(coordinate) != nil
    }

    static func coordinateSequences(for route: TrailRoute) -> [[[Double]]] {
        route.segments.filter(\.visible).flatMap { segment -> [[[Double]]] in
            if let geometry = segment.geometry, geometry.count > 1 { return [geometry] }
            if let legs = segment.localLegs, !legs.isEmpty {
                return legs.flatMap { leg in leg.resolvedParts.map(\.coordinates).filter { $0.count > 1 } }
            }
            let points = segment.points.map(\.coordinates)
            return points.count > 1 ? [points] : []
        }
    }

    private static func metersPerDegreeLatitude() -> Double { 110_540 }
    private static func metersPerDegreeLongitude(atLatitude latitude: Double) -> Double {
        max(1, 111_320 * cos(latitude * .pi / 180))
    }

    static func approximateDistanceMeters(_ first: [Double], _ second: [Double]) -> Double {
        guard valid(first), valid(second) else { return .infinity }
        let latitude = (first[1] + second[1]) / 2
        let easting = (first[0] - second[0]) * metersPerDegreeLongitude(atLatitude: latitude)
        let northing = (first[1] - second[1]) * metersPerDegreeLatitude()
        return hypot(easting, northing)
    }

    static func candidateOverlapsViewport(_ candidate: RouteExplorerCandidate,
                                          center: [Double], metersPerPoint: Double) -> Bool {
        guard candidate.boundsAreValid, valid(center) else { return false }
        let radius = viewportRadiusMeters(metersPerPoint: metersPerPoint)
        let latitudePad = radius / metersPerDegreeLatitude()
        let longitudePad = radius / metersPerDegreeLongitude(atLatitude: center[1])
        return candidate.west <= center[0] + longitudePad
            && candidate.east >= center[0] - longitudePad
            && candidate.south <= center[1] + latitudePad
            && candidate.north >= center[1] - latitudePad
    }

    static func coordinateOverlapsViewport(_ coordinate: [Double], center: [Double], metersPerPoint: Double) -> Bool {
        guard valid(coordinate), valid(center) else { return false }
        let radius = viewportRadiusMeters(metersPerPoint: metersPerPoint)
        return approximateDistanceMeters(coordinate, center) <= radius
    }

    /// Deterministic greedy density clustering. Each iteration chooses the
    /// unassigned start with the most unassigned neighbors inside the radius,
    /// then assigns exactly that radius neighborhood. This deliberately avoids
    /// transitive chaining, which can merge long accidental trails of pins.
    static func clusters(for candidates: [RouteExplorerCandidate], metersPerPoint: Double) -> [RouteExplorerStartBadge] {
        struct StartPoint {
            var candidate: RouteExplorerCandidate
            var coordinate: [Double]
            var order: Int
        }
        let radius = clusterRadiusMeters(metersPerPoint: metersPerPoint)
        let points = candidates.enumerated().compactMap { order, candidate -> StartPoint? in
            guard let start = candidate.validStartCoordinate else { return nil }
            return StartPoint(candidate: candidate, coordinate: start, order: order)
        }.sorted {
            if $0.coordinate[1] != $1.coordinate[1] { return $0.coordinate[1] < $1.coordinate[1] }
            if $0.coordinate[0] != $1.coordinate[0] { return $0.coordinate[0] < $1.coordinate[0] }
            return $0.candidate.id < $1.candidate.id
        }
        guard !points.isEmpty else { return [] }

        var neighbors = [Int: Set<Int>](minimumCapacity: points.count)
        for first in points.indices {
            var set: Set<Int> = [first]
            for second in points.indices where second != first {
                if approximateDistanceMeters(points[first].coordinate, points[second].coordinate) <= radius {
                    set.insert(second)
                }
            }
            neighbors[first] = set
        }

        var unassigned = Set(points.indices)
        var groups: [[Int]] = []
        while !unassigned.isEmpty {
            var best: Int?
            var bestCount = -1
            for index in unassigned.sorted() {
                let count = neighbors[index]?.intersection(unassigned).count ?? 1
                let isBetter: Bool
                if count != bestCount {
                    isBetter = count > bestCount
                } else if let current = best {
                    // `unassigned.sorted()` already uses the deterministic input
                    // ordering; this guard keeps the first point on exact ties.
                    isBetter = index < current
                } else {
                    isBetter = true
                }
                if isBetter {
                    best = index
                    bestCount = count
                }
            }
            guard let anchor = best else { break }
            let members = (neighbors[anchor] ?? [anchor]).intersection(unassigned).sorted()
            groups.append(members)
            unassigned.subtract(members)
        }

        return groups.map { group in
            let routes = group.map { points[$0].candidate }.sorted {
                let order = $0.name.localizedCaseInsensitiveCompare($1.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
            let longitude = group.reduce(0.0) { $0 + points[$1].coordinate[0] } / Double(group.count)
            let latitude = group.reduce(0.0) { $0 + points[$1].coordinate[1] } / Double(group.count)
            let ids = routes.map(\.id)
            return RouteExplorerStartBadge(
                id: routes.count == 1 ? "route-start-\(ids[0])" : "route-start-cluster-\(ids.joined(separator: "|"))",
                coordinate: [longitude, latitude],
                count: routes.count,
                routeIDs: ids,
                containsIncluded: routes.contains { $0.source == .included },
                containsCustom: routes.contains { $0.source == .custom },
                emphasized: false
            )
        }
    }

    static func resolvedRouteIDs(for tap: RouteExplorerTap, candidates: [RouteExplorerCandidate]) -> [String] {
        let input = tap.badgeRouteIDs.isEmpty ? tap.routeIDs : tap.badgeRouteIDs
        let validIDs = Set(candidates.map(\.id))
        var seen = Set<String>()
        let hits = input.filter { validIDs.contains($0) && seen.insert($0).inserted }
        let candidateOrder = Dictionary(uniqueKeysWithValues: candidates.enumerated().map { ($0.element.id, $0.offset) })
        return hits.sorted { (candidateOrder[$0] ?? .max) < (candidateOrder[$1] ?? .max) }
    }

    static func state(afterResolving routeIDs: [String], current: RouteExplorerState) -> RouteExplorerState {
        guard !routeIDs.isEmpty else { return current == .off ? .off : .browsing }
        if routeIDs.count == 1 { return .previewing(routeID: routeIDs[0]) }
        let preview = current.previewRouteID.flatMap { routeIDs.contains($0) ? $0 : nil } ?? routeIDs[0]
        return .choosingOverlap(routeIDs: routeIDs, previewRouteID: preview)
    }

    private static func projected(_ coordinate: [Double], referenceLatitude: Double) -> (x: Double, y: Double) {
        ((coordinate[0]) * metersPerDegreeLongitude(atLatitude: referenceLatitude),
         (coordinate[1]) * metersPerDegreeLatitude())
    }

    private static func unprojected(x: Double, y: Double, referenceLatitude: Double) -> [Double] {
        [x / metersPerDegreeLongitude(atLatitude: referenceLatitude),
         y / metersPerDegreeLatitude()]
    }

    static func lineLengthMeters(_ line: [[Double]]) -> Double {
        zip(line, line.dropFirst()).reduce(0) { $0 + approximateDistanceMeters($1.0, $1.1) }
    }

    /// Returns a short geographic subpath along `line`, clamped at both ends.
    /// Distances are computed in a local equirectangular plane; this is a visual
    /// effect, not a measurement, and remains accurate at trail scale.
    static func subpath(of line: [[Double]], startMeters: Double, lengthMeters: Double) -> [[Double]] {
        let validLine = line.filter(valid)
        guard validLine.count > 1, lengthMeters > 0 else { return [] }
        let referenceLatitude = validLine[0][1]
        let points = validLine.map { projected($0, referenceLatitude: referenceLatitude) }
        var cumulative = [0.0]
        for index in 1..<points.count {
            cumulative.append(cumulative[index - 1] + hypot(points[index].x - points[index - 1].x,
                                                            points[index].y - points[index - 1].y))
        }
        let total = cumulative.last ?? 0
        guard total > 0 else { return [] }
        let start = max(0, min(total, startMeters))
        let end = max(start, min(total, start + lengthMeters))
        guard end > start else { return [] }

        func interpolate(at distance: Double) -> (point: (x: Double, y: Double), segmentIndex: Int) {
            guard distance > 0 else { return (points[0], 0) }
            guard distance < total else { return (points[points.count - 1], points.count - 2) }
            var index = 1
            while index < cumulative.count && cumulative[index] < distance { index += 1 }
            let span = cumulative[index] - cumulative[index - 1]
            let fraction = span == 0 ? 0 : (distance - cumulative[index - 1]) / span
            let first = points[index - 1], second = points[index]
            return ((x: first.x + (second.x - first.x) * fraction,
                     y: first.y + (second.y - first.y) * fraction), index - 1)
        }

        var output: [[Double]] = []
        let first = interpolate(at: start)
        output.append(unprojected(x: first.point.x, y: first.point.y, referenceLatitude: referenceLatitude))
        for index in 1..<points.count where cumulative[index] > start && cumulative[index] < end {
            output.append(unprojected(x: points[index].x, y: points[index].y, referenceLatitude: referenceLatitude))
        }
        let last = interpolate(at: end)
        output.append(unprojected(x: last.point.x, y: last.point.y, referenceLatitude: referenceLatitude))
        return output.count > 1 ? output : []
    }

    private static func stableOffset(for routeID: String) -> Double {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in routeID.utf8 {
            hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211
        }
        return Double(hash % 1_000) / 1_000
    }

    static func glint(for line: [[Double]], routeID: String, phase: Double, totalMeters: Double? = nil) -> [[Double]] {
        let total = totalMeters ?? lineLengthMeters(line)
        guard total > 0 else { return [] }
        let glintLength = min(240, max(70, total * 0.07))
        let localPhase = (phase + stableOffset(for: routeID)).truncatingRemainder(dividingBy: 1)
        return subpath(of: line, startMeters: localPhase * total, lengthMeters: glintLength)
    }

    private struct ExplorerInputLine {
        var id: String
        var routeID: String
        var coordinates: [[Double]]
        var color: String
        var opacity: Double
        var emphasized: Bool
    }

    private struct QuantizedCoordinate: Hashable {
        var longitude: Int
        var latitude: Int
    }

    private struct CanonicalEdge: Hashable {
        var first: QuantizedCoordinate
        var second: QuantizedCoordinate

        init?(_ a: [Double], _ b: [Double]) {
            guard valid(a), valid(b) else { return nil }
            let qa = QuantizedCoordinate(longitude: Int((a[0] * 1_000_000).rounded()),
                                         latitude: Int((a[1] * 1_000_000).rounded()))
            let qb = QuantizedCoordinate(longitude: Int((b[0] * 1_000_000).rounded()),
                                         latitude: Int((b[1] * 1_000_000).rounded()))
            guard qa != qb else { return nil }
            if qa.longitude < qb.longitude || (qa.longitude == qb.longitude && qa.latitude <= qb.latitude) {
                first = qa; second = qb
            } else {
                first = qb; second = qa
            }
        }
    }

    /// Emit each microdegree-canonical edge once. Exact shared corridors and
    /// out-and-back self-retracing therefore do not accumulate translucent ink.
    /// Ownership is retained on every feature so tap resolution still exposes
    /// every route sharing the corridor.
    private static func deduplicatedAmbientLines(_ inputs: [ExplorerInputLine]) -> [RouteExplorerLine] {
        var ownersByEdge: [CanonicalEdge: Set<String>] = [:]
        for input in inputs {
            for index in 1..<input.coordinates.count {
                guard let edge = CanonicalEdge(input.coordinates[index - 1], input.coordinates[index]) else { continue }
                ownersByEdge[edge, default: []].insert(input.routeID)
            }
        }

        var emitted: Set<CanonicalEdge> = []
        var output: [RouteExplorerLine] = []
        for input in inputs {
            var currentCoordinates: [[Double]] = []
            var currentOwners: [String] = []

            func flush() {
                guard currentCoordinates.count > 1, let primary = currentOwners.first else { return }
                output.append(RouteExplorerLine(id: "explorer-ambient-\(output.count)",
                                                routeID: primary,
                                                routeIDs: currentOwners,
                                                coordinates: currentCoordinates,
                                                color: input.color,
                                                opacity: input.opacity,
                                                emphasized: false))
                currentCoordinates = []
                currentOwners = []
            }

            for index in 1..<input.coordinates.count {
                let first = input.coordinates[index - 1]
                let second = input.coordinates[index]
                guard let edge = CanonicalEdge(first, second) else {
                    flush()
                    continue
                }
                if emitted.contains(edge) {
                    flush()
                    continue
                }
                let owners = (ownersByEdge[edge] ?? [input.routeID]).sorted()
                if currentCoordinates.isEmpty || currentOwners != owners {
                    flush()
                    currentCoordinates = [first]
                    currentOwners = owners
                }
                currentCoordinates.append(second)
                emitted.insert(edge)
            }
            flush()
        }
        return output
    }

    static func renderModel(candidates: [RouteExplorerCandidate], details: [String: TrailRoute],
                            state: RouteExplorerState, center: [Double], metersPerPoint: Double,
                            reduceMotion: Bool) -> RouteExplorerRenderModel {
        guard state != .off else { return .empty }
        let visibleCandidates = candidates.filter {
            candidateOverlapsViewport($0, center: center, metersPerPoint: metersPerPoint)
        }
        let previewID = state.previewRouteID
        var inputLines: [ExplorerInputLine] = []
        for candidate in visibleCandidates {
            let isPreview = candidate.id == previewID
            if previewID != nil && !isPreview { continue }
            guard let detail = details[candidate.id] else { continue }
            for (index, sequence) in coordinateSequences(for: detail).enumerated() where sequence.count > 1 {
                inputLines.append(ExplorerInputLine(id: "explorer-\(candidate.id)-\(index)", routeID: candidate.id,
                                                    coordinates: sequence, color: candidate.colorHex,
                                                    opacity: isPreview ? 0.96 : 0.52,
                                                    emphasized: isPreview))
            }
        }
        let lines: [RouteExplorerLine]
        if previewID == nil {
            lines = deduplicatedAmbientLines(inputLines)
        } else {
            lines = inputLines.map { input in
                RouteExplorerLine(id: input.id, routeID: input.routeID, routeIDs: [input.routeID],
                                  coordinates: input.coordinates, color: input.color,
                                  opacity: input.opacity, emphasized: input.emphasized)
            }
        }

        var shimmerRouteIDs: [String] = []
        if case .browsing = state, !reduceMotion {
            let shimmering = visibleCandidates
                .filter { details[$0.id] != nil }
                .sorted {
                    let firstStart = $0.validStartCoordinate ?? [$0.west, $0.south]
                    let secondStart = $1.validStartCoordinate ?? [$1.west, $1.south]
                    let firstDistance = approximateDistanceMeters(firstStart, center)
                    let secondDistance = approximateDistanceMeters(secondStart, center)
                    return firstDistance == secondDistance ? $0.id < $1.id : firstDistance < secondDistance
                }
                .prefix(maximumShimmeringRoutes)
            for candidate in shimmering {
                guard let detail = details[candidate.id],
                      let longest = coordinateSequences(for: detail).max(by: { lineLengthMeters($0) < lineLengthMeters($1) }),
                      lineLengthMeters(longest) > 0 else { continue }
                shimmerRouteIDs.append(candidate.id)
            }
        }

        var badges = clusters(for: candidates, metersPerPoint: metersPerPoint).filter {
            coordinateOverlapsViewport($0.coordinate, center: center, metersPerPoint: metersPerPoint)
        }
        if let previewID {
            badges = badges.compactMap { badge in
                guard badge.routeIDs.contains(previewID) else { return nil }
                var copy = badge
                copy.emphasized = true
                return copy
            }
        }
        return RouteExplorerRenderModel(lines: lines, badges: badges, shimmerRouteIDs: shimmerRouteIDs)
    }
}
