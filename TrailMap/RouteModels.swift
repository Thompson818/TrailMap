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

