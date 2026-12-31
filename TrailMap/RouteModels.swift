import Foundation

// Version 1 route interchange produced by the web planner. Coordinates are WGS84 [longitude, latitude].
struct TrailRoutePackage: Codable, Identifiable, Equatable {
    var format: String
    var version: Int
    var route: TrailRoute
    var id: String { route.id }
}
struct TrailPackRefV2: Codable, Equatable {
    var regionID: String
    var revision: String
}
struct TrailProvenanceV2: Codable, Equatable {
    var packRefs: [TrailPackRefV2]
    var warningCodes: [String]
}
struct TrailRoute: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var segments: [TrailSegment]
    var pins: [TrailPin]
    var revision: Int? = nil
    var createdAt: String? = nil
    var updatedAt: String? = nil
    var provenance: TrailProvenanceV2? = nil
}
struct TrailSegment: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var color: String
    var points: [TrailRoutePoint]
    // Accepted/snapped route line, separate from editable control points.
    var geometry: [[Double]]?
    var elevation: TrailElevation?
    var localLegs: [TahoeLeg]?
    var visible: Bool = true
    var gapBefore: Bool? = nil
    var draftLegModes: [String: TahoeRoutingMode]? = nil

    private enum CodingKeys: String, CodingKey { case id, name, color, points, geometry, elevation, visible, localLegs, gapBefore, draftLegModes }
    init(id: String, name: String, color: String, points: [TrailRoutePoint], geometry: [[Double]]? = nil,
         elevation: TrailElevation? = nil, visible: Bool = true, gapBefore: Bool? = nil,
         draftLegModes: [String: TahoeRoutingMode]? = nil) {
        self.id = id; self.name = name; self.color = color; self.points = points
        self.geometry = geometry; self.elevation = elevation; self.visible = visible
        self.gapBefore = gapBefore
        self.draftLegModes = draftLegModes
    }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        color = try values.decode(String.self, forKey: .color)
        points = try values.decode([TrailRoutePoint].self, forKey: .points)
        geometry = try values.decodeIfPresent([[Double]].self, forKey: .geometry)
        elevation = try values.decodeIfPresent(TrailElevation.self, forKey: .elevation)
        localLegs = try values.decodeIfPresent([TahoeLeg].self, forKey: .localLegs)
        visible = try values.decodeIfPresent(Bool.self, forKey: .visible) ?? true
        gapBefore = try values.decodeIfPresent(Bool.self, forKey: .gapBefore)
        draftLegModes = try values.decodeIfPresent([String: TahoeRoutingMode].self, forKey: .draftLegModes)
    }

    static func legKey(_ from: TrailRoutePoint, _ to: TrailRoutePoint) -> String { "\(from.id)->\(to.id)" }

    var effectiveDraftLegModes: [TahoeRoutingMode] {
        zip(points, points.dropFirst()).map { draftLegModes?[Self.legKey($0.0, $0.1)] ?? .magnet }
    }

    func preparingDraftLegModes() -> Self {
        guard draftLegModes == nil else { return self }
        var copy = self
        var modes: [String: TahoeRoutingMode] = [:]
        if let localLegs, localLegs.count == max(0, points.count - 1) {
            for (i, pair) in zip(points, points.dropFirst()).enumerated() {
                modes[Self.legKey(pair.0, pair.1)] = localLegs[i].effectiveRoutingMode
            }
        }
        copy.draftLegModes = modes
        return copy
    }
}
struct TrailRoutePoint: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var order: Int
    var coordinates: [Double]
    /// Optional marker and incoming-leg color. Missing on older route files.
    var color: String? = nil
}
struct TrailElevation: Codable, Equatable, Sendable {
    var samples: [TrailElevationSample]
    var gainMeters: Double?
    var lossMeters: Double?
    var distanceMeters: Double?
}
struct TrailElevationSample: Codable, Equatable, Sendable {
    var distanceMeters: Double
    var elevationMeters: Double?
    var coordinates: [Double]? = nil
}

extension TrailElevationSample {
    private enum CodingKeys: String, CodingKey { case distanceMeters, elevationMeters, coordinates }

    init(from decoder: Decoder) throws {
        if var tuple = try? decoder.unkeyedContainer() {
            distanceMeters = try tuple.decode(Double.self)
            elevationMeters = try tuple.decode(Double?.self)
            let longitude = try tuple.decode(Double.self)
            let latitude = try tuple.decode(Double.self)
            guard tuple.isAtEnd else {
                throw DecodingError.dataCorruptedError(in: tuple, debugDescription: "Elevation sample tuple has extra values")
            }
            coordinates = [longitude, latitude]
            return
        }
        let values = try decoder.container(keyedBy: CodingKeys.self)
        distanceMeters = try values.decode(Double.self, forKey: .distanceMeters)
        elevationMeters = try values.decodeIfPresent(Double.self, forKey: .elevationMeters)
        coordinates = try values.decodeIfPresent([Double].self, forKey: .coordinates)
    }
}
struct TrailPin: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var icon: String
    var coordinates: [Double]
}

extension TrailRoute {
    /// Total planned distance across segments that carry elevation data.
    /// `nil` when no segment has elevation data.
    var summaryDistanceMeters: Double? {
        let values = segments.compactMap { $0.elevation?.distanceMeters }
        return values.isEmpty ? nil : values.reduce(0, +)
    }

    /// Total elevation gain across segments that carry elevation data.
    /// `nil` when no segment has elevation data.
    var summaryGainMeters: Double? {
        let values = segments.compactMap { $0.elevation?.gainMeters }
        return values.isEmpty ? nil : values.reduce(0, +)
    }
}

enum RouteDraftEdits {
    private struct PointVariant: Hashable {
        let id: String
        let color: String?
    }

    static func reversed(_ route: TrailRoute) -> TrailRoute {
        var copy = route
        var assignments: [PointVariant: (id: String, order: Int)] = [:]
        var usedBaseIDs: Set<String> = []
        copy.segments = reversedSegments(route.segments) { _, _, point in
            // Route bundles store one record per point ID. Reversed occurrences with
            // different incoming colors need separate records to round-trip both legs.
            let variant = PointVariant(id: point.id, color: point.color)
            let assignment: (id: String, order: Int)
            if let existing = assignments[variant] {
                assignment = existing
            } else {
                let id = usedBaseIDs.insert(point.id).inserted ? point.id : UUID().uuidString
                assignment = (id: id, order: assignments.count + 1)
                assignments[variant] = assignment
            }
            var point = point
            point.id = assignment.id
            point.order = assignment.order
            return point
        }
        return copy
    }

    static func outAndBack(_ route: TrailRoute) -> TrailRoute {
        var copy = route
        let turn = route.segments.last?.points.last
        let outboundPoints = route.segments.lazy.flatMap(\.points)
        let canShareTurn = turn.map { turn in
            turn.coordinates.count == 2 && turn.coordinates.allSatisfy(\.isFinite)
                && outboundPoints.lazy.filter { $0.id == turn.id }.prefix(2).count == 1
        } ?? false
        var order = outboundPoints.map(\.order).max() ?? 0
        var returning = reversedSegments(route.segments) { segmentIndex, pointIndex, point in
            if segmentIndex == 0, pointIndex == 0, canShareTurn, point == turn {
                return point
            }
            var point = point
            point.id = UUID().uuidString
            if order < Int.max { order += 1 }
            point.order = order
            return point
        }
        for index in returning.indices {
            returning[index].id = UUID().uuidString
        }
        if turn == nil, !returning.isEmpty {
            returning[0].gapBefore = true
        }
        copy.segments.append(contentsOf: returning)
        return copy
    }

    static func recolored(_ route: TrailRoute, color: String) -> TrailRoute {
        var copy = route
        for segmentIndex in copy.segments.indices {
            copy.segments[segmentIndex].color = color
            for pointIndex in copy.segments[segmentIndex].points.indices {
                copy.segments[segmentIndex].points[pointIndex].color = color
            }
        }
        return copy
    }

    private static func reversedSegments(
        _ segments: [TrailSegment],
        updatePoint: (Int, Int, TrailRoutePoint) -> TrailRoutePoint
    ) -> [TrailSegment] {
        segments.indices.reversed().enumerated().map { reversedIndex, index in
            let original = segments[index]
            var segment = original
            // A gap belongs to the boundary, not to the segment on either side of it.
            segment.gapBefore = reversedIndex == 0 ? nil : segments[index + 1].gapBefore
            segment.points = original.points.indices.reversed().enumerated().map { newIndex, oldIndex in
                var point = original.points[oldIndex]
                if newIndex > 0 {
                    // The old destination is the new source. Copy its incoming leg color.
                    point.color = original.points[oldIndex + 1].color
                }
                return updatePoint(reversedIndex, newIndex, point)
            }

            var modes = original.draftLegModes
            if modes == nil, let legs = original.localLegs, !legs.isEmpty,
               legs.count == original.points.count - 1 {
                modes = original.preparingDraftLegModes().draftLegModes
            }
            segment.draftLegModes = modes.map { modes in
                var reversedModes: [String: TahoeRoutingMode] = [:]
                for newIndex in segment.points.indices.dropFirst() {
                    let oldIndex = original.points.count - newIndex - 1
                    let key = TrailSegment.legKey(original.points[oldIndex], original.points[oldIndex + 1])
                    reversedModes[TrailSegment.legKey(segment.points[newIndex - 1], segment.points[newIndex])] = modes[key]
                }
                return reversedModes
            }

            segment.geometry = original.geometry.map { Array($0.reversed()) }
            segment.localLegs = original.localLegs.map { legs in
                legs.reversed().map { leg in
                    TahoeLeg(coordinates: Array(leg.coordinates.reversed()),
                             followsTrail: leg.followsTrail, routingMode: leg.routingMode,
                             parts: leg.parts.map { parts in
                                 parts.reversed().map {
                                     TahoeLegPart(kind: $0.kind, coordinates: Array($0.coordinates.reversed()))
                                 }
                             })
                }
            }
            segment.elevation = original.elevation.map { elevation in
                var copy = elevation
                let distance = elevation.distanceMeters ?? elevation.samples.last?.distanceMeters
                copy.samples = elevation.samples.reversed().map { sample in
                    var sample = sample
                    if let distance { sample.distanceMeters = distance - sample.distanceMeters }
                    return sample
                }
                copy.gainMeters = elevation.lossMeters
                copy.lossMeters = elevation.gainMeters
                return copy
            }
            return segment
        }
    }
}

struct RouteEditHistory {
    private static let limit = 100
    private(set) var undoStack: [TrailRoute] = []
    private(set) var redoStack: [TrailRoute] = []

    mutating func remember(_ snapshot: TrailRoute) {
        Self.push(snapshot, onto: &undoStack)
        redoStack.removeAll()
    }

    mutating func undo(current: TrailRoute) -> TrailRoute? {
        guard let previous = undoStack.popLast() else { return nil }
        Self.push(current, onto: &redoStack)
        return previous
    }

    mutating func redo(current: TrailRoute) -> TrailRoute? {
        guard let next = redoStack.popLast() else { return nil }
        Self.push(current, onto: &undoStack)
        return next
    }

    private static func push(_ snapshot: TrailRoute, onto stack: inout [TrailRoute]) {
        stack.append(snapshot)
        if stack.count > limit { stack.removeFirst() }
    }
}
