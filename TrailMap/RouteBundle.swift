import Foundation
import UniformTypeIdentifiers
import Compression

extension UTType {
    static let trailMapRoute: UTType = {
        if let type = UTType(filenameExtension: "trailmaproute", conformingTo: .zip) { return type }
        if let type = UTType(filenameExtension: "trailmaproute", conformingTo: .data) { return type }
        return .data
    }()
}

struct TrailProfileSourceV2: Codable, Equatable {
    var regionID: String?
    var revision: String?
    var spacingMeters: Double?
    var verticalDatum: String?
    var algorithm: String?
}

struct TrailProfileV2: Codable, Equatable {
    var status: String
    var source: TrailProfileSourceV2?
    var samples: [TrailElevationSample]
    var gainMeters: Double?
    var lossMeters: Double?
}

struct TrailLegPartV2: Codable, Equatable {
    var kind: String
    var coordinates: [[Double]]
}

struct TrailLegV2: Codable, Equatable {
    var id: String
    var fromPointID: String
    var toPointID: String
    var status: String
    var reason: String?
    var graphRef: String?
    var parts: [TrailLegPartV2]
    var distanceMeters: Double
    /// Missing means a legacy leg; decode it with Magnet semantics.
    var routingMode: TahoeRoutingMode? = nil
}

struct TrailLegacyGeometryV2: Codable, Equatable {
    var parts: [TrailLegPartV2]
    var warningCodes: [String]
}

struct TrailSegmentV2: Codable, Equatable {
    var id: String
    var name: String
    var color: String
    var visible: Bool
    var pointIDs: [String]
    var legs: [TrailLegV2]?
    var legacyGeometry: TrailLegacyGeometryV2?
    var gapBefore: Bool?
    var distanceMeters: Double
    var profile: TrailProfileV2
}

struct TrailTotalsV2: Codable, Equatable {
    var distanceMeters: Double
    var gainMeters: Double?
    var lossMeters: Double?
    var profileStatus: String
}

struct TrailRouteV2: Codable, Equatable {
    var id: String
    var revision: Int
    var name: String
    var createdAt: String
    var updatedAt: String
    var points: [TrailRoutePoint]
    var segments: [TrailSegmentV2]
    var pins: [TrailPin]
    var totals: TrailTotalsV2
    var provenance: TrailProvenanceV2
}

struct TrailRouteV2Document: Codable, Equatable {
    var format: String
    var version: Int
    var route: TrailRouteV2
}

enum RouteBundleError: LocalizedError {
    case invalidRoute, invalidArchive, invalidGPX, invalidJSON, duplicateEntries, unsupportedCompression

    var errorDescription: String? {
        switch self {
        case .invalidRoute: "This route cannot be saved as a TrailMap route bundle."
        case .invalidArchive: "This file is not a valid TrailMap route bundle."
        case .invalidGPX: "The route bundle GPX copy could not be validated."
        case .invalidJSON: "The route bundle JSON could not be validated."
        case .duplicateEntries: "The route bundle contains duplicate files."
        case .unsupportedCompression: "The route bundle uses unsupported compression."
        }
    }
}

enum RouteBundleCodec {
    private static let dateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let plainDateFormatter = ISO8601DateFormatter()

    static func archiveData(for route: TrailRoute, packRefs: [TrailPackRefV2] = []) throws -> Data {
        let document = try makeDocument(for: route, packRefs: packRefs)
        try validate(document)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = try encoder.encode(document)
        let gpx = try GPXRouteWriter.write(document.route)
        return try RouteBundleArchive.make(entries: [("route.json", json), ("route.gpx", gpx)])
    }

    static func document(from data: Data) throws -> TrailRouteV2Document {
        let entries = try RouteBundleArchive.read(data)
        guard let json = entries["route.json"], let gpx = entries["route.gpx"] else { throw RouteBundleError.invalidArchive }
        try validateGPXEnvelope(gpx)
        let document = try JSONDecoder().decode(TrailRouteV2Document.self, from: json)
        try validate(document)
        return document
    }

    static func route(from data: Data) throws -> TrailRoute {
        try trailRoute(from: document(from: data).route)
    }

    static func trailRoute(from value: TrailRouteV2) -> TrailRoute {
        let pointByID = Dictionary(uniqueKeysWithValues: value.points.map { ($0.id, $0) })
        let segments = value.segments.map { segment -> TrailSegment in
            let points = segment.pointIDs.compactMap { pointByID[$0] }
            var geometry: [[Double]] = []
            var legs: [TahoeLeg]?
            if let legacy = segment.legacyGeometry {
                geometry = joined(legacy.parts.map(\.coordinates))
            } else if let accepted = segment.legs, accepted.count == max(0, points.count - 1) {
                legs = accepted.map { leg in
                    let parts = leg.parts.compactMap { part in
                        TahoeLegPartKind(rawValue: part.kind).map { TahoeLegPart(kind: $0, coordinates: part.coordinates) }
                    }
                    return TahoeLeg(coordinates: joined(leg.parts.map(\.coordinates)),
                                    followsTrail: leg.parts.contains { $0.kind == "network" },
                                    routingMode: leg.routingMode ?? .magnet,
                                    parts: parts)
                }
                geometry = joined(accepted.map { joined($0.parts.map(\.coordinates)) })
            }
            let elevation = TrailElevation(samples: segment.profile.samples,
                                           gainMeters: segment.profile.gainMeters,
                                           lossMeters: segment.profile.lossMeters,
                                           distanceMeters: segment.distanceMeters)
            return TrailSegment(id: segment.id, name: segment.name, color: segment.color,
                                points: points, geometry: geometry.isEmpty ? nil : geometry,
                                elevation: elevation, visible: segment.visible,
                                gapBefore: segment.gapBefore)
                .withLocalLegs(legs)
        }
        return TrailRoute(id: value.id, name: value.name, segments: segments, pins: value.pins,
                          revision: value.revision, createdAt: value.createdAt, updatedAt: value.updatedAt,
                          provenance: value.provenance)
    }

    private static func makeDocument(for route: TrailRoute, packRefs: [TrailPackRefV2]) throws -> TrailRouteV2Document {
        var extraWarnings = Set<String>()
        var pointsByID: [String: TrailRoutePoint] = [:]
        var duplicatePoints = false
        for segment in route.segments {
            for point in segment.points {
                if let existing = pointsByID[point.id], existing.coordinates != point.coordinates { duplicatePoints = true }
                if pointsByID[point.id] == nil { pointsByID[point.id] = point }
            }
        }
        if duplicatePoints { extraWarnings.insert("conflictingPointCoordinates") }
        let allWarnings = Set(route.provenance?.warningCodes ?? [])
        let points = pointsByID.values.sorted {
            $0.order == $1.order ? $0.id < $1.id : $0.order < $1.order
        }
        var segments: [TrailSegmentV2] = []
        var totalDistance = 0.0
        var totalGain = 0.0
        var totalLoss = 0.0
        var gainComplete = true
        var lossComplete = true
        var allProfilesReady = true
        var anyProfileReady = false
        var anyLegacyGeometry = false

        for (segmentIndex, segment) in route.segments.enumerated() {
            let pointIDs = segment.points.map(\.id)
            var legs: [TrailLegV2]?
            var legacy: TrailLegacyGeometryV2?
            var acceptedGeometry: [[Double]] = []
            var segmentDistance = segment.elevation?.distanceMeters ?? 0

            if segment.points.count > 1 {
                if let localLegs = segment.localLegs, localLegs.count == segment.points.count - 1 {
                    legs = localLegs.enumerated().map { index, leg in
                        let from = segment.points[index]
                        let to = segment.points[index + 1]
                        let parts = leg.resolvedParts.map {
                            TrailLegPartV2(kind: $0.kind.rawValue, coordinates: $0.coordinates)
                        }
                        return TrailLegV2(id: "\(segment.id)-leg-\(index + 1)", fromPointID: from.id,
                                          toPointID: to.id, status: "accepted",
                                          reason: leg.acceptanceReason,
                                          graphRef: packRefs.first.map { "\($0.regionID)/\($0.revision)" },
                                          parts: parts, distanceMeters: polylineDistance(leg.coordinates),
                                          routingMode: leg.effectiveRoutingMode)
                    }
                    acceptedGeometry = joined(localLegs.map(\.coordinates))
                    if acceptedGeometry.isEmpty { acceptedGeometry = segment.geometry ?? [] }
                    segmentDistance = legs?.reduce(0) { $0 + $1.distanceMeters } ?? segmentDistance
                } else if let geometry = segment.geometry, geometry.count > 1 {
                    legacy = TrailLegacyGeometryV2(parts: [TrailLegPartV2(kind: "legacyUnknown", coordinates: geometry)],
                                                   warningCodes: ["legacyGeometry"])
                    acceptedGeometry = geometry
                    anyLegacyGeometry = true
                    segmentDistance = polylineDistance(geometry)
                } else {
                    throw RouteBundleError.invalidRoute
                }
            } else if let geometry = segment.geometry, geometry.count > 1 {
                legacy = TrailLegacyGeometryV2(parts: [TrailLegPartV2(kind: "legacyUnknown", coordinates: geometry)],
                                               warningCodes: ["legacyGeometry"])
                anyLegacyGeometry = true
                segmentDistance = polylineDistance(geometry)
            } else if let elevationDistance = segment.elevation?.distanceMeters, elevationDistance > 0 {
                segmentDistance = elevationDistance
            }
            if legs == nil && legacy == nil { legs = [] }
            _ = acceptedGeometry
            _ = segmentIndex

            let profile = profileV2(for: segment.elevation, packRefs: packRefs)
            switch profile.status {
            case "ready": anyProfileReady = true
            case "partial": allProfilesReady = false; anyProfileReady = true
            default: allProfilesReady = false
            }
            if let gain = profile.gainMeters { totalGain += gain } else { gainComplete = false }
            if let loss = profile.lossMeters { totalLoss += loss } else { lossComplete = false }
            totalDistance += segmentDistance

            let segmentName = segment.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Segment \(segmentIndex + 1)" : segment.name
            segments.append(TrailSegmentV2(id: segment.id, name: segmentName, color: segment.color,
                                           visible: segment.visible, pointIDs: pointIDs,
                                           legs: legs, legacyGeometry: legacy,
                                           gapBefore: segment.gapBefore ?? (segmentIndex > 0 && route.segments[segmentIndex - 1].points.isEmpty ? true : nil),
                                           distanceMeters: segmentDistance, profile: profile))
        }
        if route.segments.contains(where: { $0.points.count > 1 && $0.localLegs == nil && $0.geometry == nil }) {
            throw RouteBundleError.invalidRoute
        }

        let profileStatus = route.segments.isEmpty ? "unavailable" : (allProfilesReady && anyProfileReady ? "ready" : (anyProfileReady ? "partial" : "unavailable"))
        let now = timestamp()
        let created = validTimestamp(route.createdAt) ? route.createdAt! : now
        let updated = validTimestamp(route.updatedAt) ? route.updatedAt! : now
        let revision = max(1, route.revision ?? 1)
        var warningCodes = allWarnings.union(extraWarnings)
        if anyLegacyGeometry { warningCodes.insert("legacyGeometry") }
        let provenance = TrailProvenanceV2(packRefs: packRefs, warningCodes: warningCodes.sorted())
        return TrailRouteV2Document(format: "trailmap-route", version: 2,
                                    route: TrailRouteV2(id: route.id, revision: revision, name: route.name,
                                                        createdAt: created, updatedAt: updated, points: points,
                                                        segments: segments, pins: route.pins,
                                                        totals: TrailTotalsV2(distanceMeters: totalDistance,
                                                                             gainMeters: gainComplete ? totalGain : nil,
                                                                             lossMeters: lossComplete ? totalLoss : nil,
                                                                             profileStatus: profileStatus),
                                                        provenance: provenance))
    }

    private static func profileV2(for elevation: TrailElevation?, packRefs: [TrailPackRefV2]) -> TrailProfileV2 {
        guard let elevation, !elevation.samples.isEmpty else {
            return TrailProfileV2(status: "unavailable", source: nil, samples: [], gainMeters: nil, lossMeters: nil)
        }
        let validCount = elevation.samples.filter { $0.elevationMeters != nil }.count
        let status = validCount == elevation.samples.count ? "ready" : (validCount == 0 ? "unavailable" : "partial")
        let source = TrailProfileSourceV2(regionID: packRefs.first?.regionID, revision: packRefs.first?.revision,
                                          spacingMeters: 25, verticalDatum: "NAVD88", algorithm: "trailmap-median-3m-v1")
        return TrailProfileV2(status: status, source: source, samples: elevation.samples,
                              gainMeters: elevation.gainMeters, lossMeters: elevation.lossMeters)
    }

    private static func joined(_ lines: [[[Double]]]) -> [[Double]] {
        var result: [[Double]] = []
        for line in lines {
            for coordinate in line {
                if result.last == coordinate { continue }
                result.append(coordinate)
            }
        }
        return result
    }

    private static func polylineDistance(_ coordinates: [[Double]]) -> Double {
        zip(coordinates, coordinates.dropFirst()).reduce(0) { $0 + geodesicDistance($1.0, $1.1) }
    }

    static func geodesicDistance(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == 2, b.count == 2 else { return 0 }
        let factor = Double.pi / 180
        let h = pow(sin((b[1]-a[1])*factor/2), 2) +
            cos(a[1]*factor)*cos(b[1]*factor)*pow(sin((b[0]-a[0])*factor/2), 2)
        return 6_371_008.8 * 2 * asin(sqrt(min(1, max(0, h))))
    }

    private static func validCoordinate(_ coordinate: [Double]) -> Bool {
        coordinate.count == 2 && coordinate.allSatisfy(\.isFinite) && (-180...180).contains(coordinate[0]) && (-90...90).contains(coordinate[1])
    }

    private static func validTimestamp(_ value: String?) -> Bool {
        guard let value else { return false }
        return dateFormatter.date(from: value) != nil || plainDateFormatter.date(from: value) != nil
    }

    private static func validate(_ document: TrailRouteV2Document) throws {
        let route = document.route
        guard document.format == "trailmap-route", document.version == 2,
              !route.id.isEmpty, route.id.count <= 128,
              !route.id.hasPrefix("included:"),
              !route.name.isEmpty, route.name.count <= 160,
              route.revision > 0,
              validTimestamp(route.createdAt), validTimestamp(route.updatedAt),
              route.segments.count <= 500, route.points.count <= 100_000, route.pins.count <= 5000 else {
            throw RouteBundleError.invalidJSON
        }
        guard Set(route.points.map(\.id)).count == route.points.count,
              route.points.allSatisfy({ !$0.id.isEmpty && $0.id.count <= 128 && $0.order > 0 && $0.name.count <= 160 && validCoordinate($0.coordinates) }) else {
            throw RouteBundleError.invalidJSON
        }
        let pointIDs = Set(route.points.map(\.id))
        guard Set(route.segments.map(\.id)).count == route.segments.count else { throw RouteBundleError.invalidJSON }
        var distanceSum = 0.0
        var gainSum = 0.0
        var lossSum = 0.0
        var gainComplete = true
        var lossComplete = true
        var readyProfiles = 0
        var availableProfiles = 0

        for segment in route.segments {
            guard !segment.id.isEmpty, segment.id.count <= 128,
                  !segment.name.isEmpty, segment.name.count <= 160,
                  segment.color.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil,
                  segment.pointIDs.allSatisfy(pointIDs.contains),
                  segment.distanceMeters.isFinite, segment.distanceMeters >= 0,
                  segment.profile.samples.count <= 100_000 else { throw RouteBundleError.invalidJSON }
            let expectedLegs = max(0, segment.pointIDs.count - 1)
            if let legacy = segment.legacyGeometry {
                guard segment.legs == nil || segment.legs?.isEmpty == true,
                      !legacy.parts.isEmpty,
                      legacy.parts.allSatisfy({ $0.coordinates.count >= 2 && $0.coordinates.allSatisfy(validCoordinate) }) else { throw RouteBundleError.invalidJSON }
                let legacyDistance = polylineDistance(joined(legacy.parts.map(\.coordinates)))
                guard abs(legacyDistance - segment.distanceMeters) <= max(1, segment.distanceMeters * 0.001) + 0.001 else { throw RouteBundleError.invalidJSON }
            } else {
                guard let legs = segment.legs, legs.count == expectedLegs else { throw RouteBundleError.invalidJSON }
                var legDistance = 0.0
                for (index, leg) in legs.enumerated() {
                    guard !leg.id.isEmpty, leg.id.count <= 160,
                          leg.status == "accepted",
                          leg.fromPointID == segment.pointIDs[index],
                          leg.toPointID == segment.pointIDs[index + 1],
                          leg.parts.count >= 1,
                          leg.distanceMeters.isFinite, leg.distanceMeters >= 0 else { throw RouteBundleError.invalidJSON }
                    var partDistance = 0.0
                    for part in leg.parts {
                        guard ["network", "connector", "direct", "legacyUnknown"].contains(part.kind),
                              part.coordinates.count >= 2, part.coordinates.allSatisfy(validCoordinate) else { throw RouteBundleError.invalidJSON }
                        partDistance += polylineDistance(part.coordinates)
                    }
                    guard abs(partDistance - leg.distanceMeters) <= max(1, leg.distanceMeters * 0.001) + 0.001 else { throw RouteBundleError.invalidJSON }
                    legDistance += leg.distanceMeters
                }
                guard abs(legDistance - segment.distanceMeters) <= max(1, segment.distanceMeters * 0.001) + 0.001 else { throw RouteBundleError.invalidJSON }
            }
            let profile = segment.profile
            guard ["ready", "partial", "unavailable", "pending", "legacy"].contains(profile.status),
                  profile.samples.allSatisfy({ $0.distanceMeters.isFinite && $0.distanceMeters >= 0 && ($0.elevationMeters == nil || ($0.elevationMeters?.isFinite == true && $0.elevationMeters! >= -500 && $0.elevationMeters! <= 9000)) && ($0.coordinates == nil || validCoordinate($0.coordinates!)) }),
                  zip(profile.samples, profile.samples.dropFirst()).allSatisfy({ $0.0.distanceMeters <= $0.1.distanceMeters }),
                  [profile.gainMeters, profile.lossMeters].compactMap({ $0 }).allSatisfy({ $0.isFinite && $0 >= 0 }) else { throw RouteBundleError.invalidJSON }
            distanceSum += segment.distanceMeters
            if let gain = profile.gainMeters { gainSum += gain } else { gainComplete = false }
            if let loss = profile.lossMeters { lossSum += loss } else { lossComplete = false }
            if profile.status == "ready" { readyProfiles += 1 }
            if profile.status != "unavailable" && profile.status != "pending" { availableProfiles += 1 }
        }
        guard abs(distanceSum - route.totals.distanceMeters) <= max(1, route.totals.distanceMeters * 0.001) + 0.001 else { throw RouteBundleError.invalidJSON }
        if let gain = route.totals.gainMeters {
            guard gainComplete, abs(gain - gainSum) <= max(1, gainSum * 0.001) + 0.001 else { throw RouteBundleError.invalidJSON }
        }
        if let loss = route.totals.lossMeters {
            guard lossComplete, abs(loss - lossSum) <= max(1, lossSum * 0.001) + 0.001 else { throw RouteBundleError.invalidJSON }
        }
        let expectedStatus = route.segments.isEmpty ? "unavailable" : (readyProfiles == route.segments.count && readyProfiles > 0 ? "ready" : (availableProfiles > 0 ? "partial" : "unavailable"))
        guard route.totals.profileStatus == expectedStatus,
              route.pins.allSatisfy({ !$0.id.isEmpty && $0.id.count <= 128 && $0.name.count <= 160 && $0.icon.count <= 80 && validCoordinate($0.coordinates) }),
              Set(route.pins.map(\.id)).count == route.pins.count,
              route.provenance.packRefs.allSatisfy({ !$0.regionID.isEmpty && $0.regionID.count <= 80 && !$0.revision.isEmpty && $0.revision.count <= 80 }) else { throw RouteBundleError.invalidJSON }
    }

    private static func validateGPXEnvelope(_ data: Data) throws {
        guard data.count <= 100_000_000,
              let text = String(data: data, encoding: .utf8),
              text.contains("<gpx"), text.contains("</gpx>"),
              !text.localizedCaseInsensitiveContains("<!DOCTYPE"),
              !text.localizedCaseInsensitiveContains("<!ENTITY") else { throw RouteBundleError.invalidGPX }
    }

    private static func timestamp(_ date: Date = Date()) -> String {
        dateFormatter.string(from: date)
    }
}

private extension TrailSegment {
    func withLocalLegs(_ legs: [TahoeLeg]?) -> TrailSegment {
        var copy = self
        copy.localLegs = legs
        return copy
    }
}

enum GPXRouteWriter {
    static func write(_ route: TrailRouteV2) throws -> Data {
        var xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="TrailMap" xmlns="http://www.topografix.com/GPX/1/1" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:schemaLocation="http://www.topografix.com/GPX/1/1 http://www.topografix.com/GPX/1/1/gpx.xsd" xmlns:trailmap="https://jlampertius.com/trailmap/1">
        """
        let pointByID = Dictionary(uniqueKeysWithValues: route.points.map { ($0.id, $0) })
        for segment in route.segments {
            xml += "\n  <trk>\n    <name>\(escape(segment.name))</name>\n    <extensions><trailmap:segmentId>\(escape(segment.id))</trailmap:segmentId><trailmap:color>\(escape(segment.color))</trailmap:color></extensions>\n"
            let geometry = segmentGeometry(segment)
            xml += "    <trkseg>\n"
            if !geometry.isEmpty {
                let distances = cumulativeDistances(geometry)
                for (index, coordinate) in geometry.enumerated() {
                    xml += "      <trkpt lat=\"\(coordinate[1])\" lon=\"\(coordinate[0])\">"
                    if let elevation = elevation(at: distances[index], samples: segment.profile.samples) {
                        xml += "<ele>\(elevation)</ele>"
                    }
                    xml += "</trkpt>\n"
                }
            }
            xml += "    </trkseg>\n  </trk>\n"
        }
        _ = pointByID
        for pin in route.pins {
            xml += "  <wpt lat=\"\(pin.coordinates[1])\" lon=\"\(pin.coordinates[0])\"><name>\(escape(pin.name))</name><desc>\(escape(pin.icon))</desc><extensions><trailmap:icon>\(escape(pin.icon))</trailmap:icon></extensions></wpt>\n"
        }
        xml += "</gpx>\n"
        return Data(xml.utf8)
    }

    private static func segmentGeometry(_ segment: TrailSegmentV2) -> [[Double]] {
        if let legacy = segment.legacyGeometry { return joined(legacy.parts.map(\.coordinates)) }
        guard let legs = segment.legs else { return [] }
        return joined(legs.map { joined($0.parts.map(\.coordinates)) })
    }

    private static func joined(_ lines: [[[Double]]]) -> [[Double]] {
        var result: [[Double]] = []
        for line in lines {
            for coordinate in line where result.last != coordinate { result.append(coordinate) }
        }
        return result
    }

    private static func cumulativeDistances(_ coordinates: [[Double]]) -> [Double] {
        var result = [0.0]
        for (a, b) in zip(coordinates, coordinates.dropFirst()) {
            result.append(result.last! + RouteBundleCodec.geodesicDistance(a, b))
        }
        return result
    }

    private static func elevation(at distance: Double, samples: [TrailElevationSample]) -> Double? {
        let valid = samples.compactMap { sample -> (Double, Double)? in
            guard let elevation = sample.elevationMeters else { return nil }
            return (sample.distanceMeters, elevation)
        }
        guard !valid.isEmpty else { return nil }
        if distance <= valid.first!.0 { return valid.first!.1 }
        if distance >= valid.last!.0 { return valid.last!.1 }
        for (a, b) in zip(valid, valid.dropFirst()) where distance >= a.0 && distance <= b.0 {
            let span = b.0 - a.0
            let t = span > 0 ? (distance - a.0) / span : 0
            return a.1 + (b.1 - a.1) * t
        }
        return nil
    }

    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

private enum RouteBundleArchive {
    static func make(entries: [(String, Data)]) throws -> Data {
        var locals: [Data] = []
        var centrals: [Data] = []
        var offset = 0
        for (name, payload) in entries {
            let nameData = Data(name.utf8)
            let crc = crc32(payload)
            var local = Data()
            local.appendUInt32(0x04034b50)
            local.appendUInt16(20); local.appendUInt16(0x0800); local.appendUInt16(0)
            local.appendUInt16(0); local.appendUInt16(33)
            local.appendUInt32(crc); local.appendUInt32(UInt32(payload.count)); local.appendUInt32(UInt32(payload.count))
            local.appendUInt16(UInt16(nameData.count)); local.appendUInt16(0)
            local.append(nameData); local.append(payload)
            locals.append(local)

            var central = Data()
            central.appendUInt32(0x02014b50)
            central.appendUInt16(20); central.appendUInt16(20); central.appendUInt16(0x0800); central.appendUInt16(0)
            central.appendUInt16(0); central.appendUInt16(33)
            central.appendUInt32(crc); central.appendUInt32(UInt32(payload.count)); central.appendUInt32(UInt32(payload.count))
            central.appendUInt16(UInt16(nameData.count)); central.appendUInt16(0); central.appendUInt16(0)
            central.appendUInt16(0); central.appendUInt16(0); central.appendUInt32(0); central.appendUInt32(UInt32(offset))
            central.append(nameData)
            centrals.append(central)
            offset += local.count
        }
        let centralDirectory = centrals.reduce(Data(), +)
        var end = Data()
        end.appendUInt32(0x06054b50)
        end.appendUInt16(0); end.appendUInt16(0)
        end.appendUInt16(UInt16(entries.count)); end.appendUInt16(UInt16(entries.count))
        end.appendUInt32(UInt32(centralDirectory.count)); end.appendUInt32(UInt32(offset))
        end.appendUInt16(0)
        return locals.reduce(Data(), +) + centralDirectory + end
    }

    static func read(_ source: Data) throws -> [String: Data] {
        guard source.count >= 22, source.count <= 50 * 1_024 * 1_024 else { throw RouteBundleError.invalidArchive }
        var eocd: Int?
        let earliest = max(0, source.count - 22 - 65_535)
        var index = source.count - 22
        while index >= earliest {
            if source.readUInt32LE(index) == 0x06054b50 { eocd = index; break }
            index -= 1
        }
        guard let end = eocd else { throw RouteBundleError.invalidArchive }
        let entries = Int(source.readUInt16LE(end + 10))
        let centralSize = Int(source.readUInt32LE(end + 12))
        let centralOffset = Int(source.readUInt32LE(end + 16))
        guard entries > 0, entries <= 2, centralOffset >= 0, centralSize > 0,
              centralOffset + centralSize <= source.count else { throw RouteBundleError.invalidArchive }
        var result: [String: Data] = [:]
        var offset = centralOffset
        var total = 0
        for _ in 0..<entries {
            guard offset + 46 <= source.count, source.readUInt32LE(offset) == 0x02014b50 else { throw RouteBundleError.invalidArchive }
            let method = Int(source.readUInt16LE(offset + 10))
            let crc = source.readUInt32LE(offset + 16)
            let compressedSize = Int(source.readUInt32LE(offset + 20))
            let uncompressedSize = Int(source.readUInt32LE(offset + 24))
            let nameLength = Int(source.readUInt16LE(offset + 28))
            let extraLength = Int(source.readUInt16LE(offset + 30))
            let commentLength = Int(source.readUInt16LE(offset + 32))
            let localOffset = Int(source.readUInt32LE(offset + 42))
            let nameStart = offset + 46
            let nameEnd = nameStart + nameLength
            guard nameEnd <= source.count, let name = String(data: source.subdata(in: nameStart..<nameEnd), encoding: .utf8),
                  ["route.json", "route.gpx"].contains(name), result[name] == nil,
                  compressedSize >= 0, uncompressedSize >= 0, uncompressedSize <= 100 * 1_024 * 1_024,
                  localOffset + 30 <= source.count, source.readUInt32LE(localOffset) == 0x04034b50 else { throw RouteBundleError.invalidArchive }
            let localNameLength = Int(source.readUInt16LE(localOffset + 26))
            let localExtraLength = Int(source.readUInt16LE(localOffset + 28))
            let payloadStart = localOffset + 30 + localNameLength + localExtraLength
            guard payloadStart + compressedSize <= source.count else { throw RouteBundleError.invalidArchive }
            let compressed = source.subdata(in: payloadStart..<(payloadStart + compressedSize))
            let payload: Data
            switch method {
            case 0:
                guard compressedSize == uncompressedSize else { throw RouteBundleError.invalidArchive }
                payload = compressed
            case 8:
                payload = try inflate(compressed, expectedSize: uncompressedSize)
            default:
                throw RouteBundleError.unsupportedCompression
            }
            guard crc32(payload) == crc else { throw RouteBundleError.invalidArchive }
            total += payload.count
            guard total <= 100 * 1_024 * 1_024 else { throw RouteBundleError.invalidArchive }
            result[name] = payload
            offset = nameEnd + extraLength + commentLength
        }
        guard result.count == entries, result["route.json"] != nil, result["route.gpx"] != nil else { throw RouteBundleError.invalidArchive }
        return result
    }

    private static func inflate(_ compressed: Data, expectedSize: Int) throws -> Data {
        guard expectedSize > 0 else { return Data() }
        var output = [UInt8](repeating: 0, count: expectedSize)
        let decoded = compressed.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { destination in
                compression_decode_buffer(destination.baseAddress!, destination.count,
                                          source.baseAddress!, source.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard decoded == expectedSize else { throw RouteBundleError.invalidArchive }
        return Data(output)
    }

    private static let crcTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = (value >> 1) ^ (value & 1 == 1 ? 0xedb88320 : 0) }
        return value
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc = UInt32.max
        for byte in data { crc = crcTable[Int((crc ^ UInt32(byte)) & 0xff)] ^ (crc >> 8) }
        return crc ^ UInt32.max
    }
}

private extension Data {
    mutating func appendUInt16(_ value: UInt16) {
        append(UInt8(value & 0xff)); append(UInt8(value >> 8))
    }
    mutating func appendUInt32(_ value: UInt32) {
        append(UInt8(value & 0xff)); append(UInt8((value >> 8) & 0xff)); append(UInt8((value >> 16) & 0xff)); append(UInt8(value >> 24))
    }
    func readUInt16LE(_ offset: Int) -> UInt16 {
        UInt16(self[offset]) | UInt16(self[offset + 1]) << 8
    }
    func readUInt32LE(_ offset: Int) -> UInt32 {
        UInt32(readUInt16LE(offset)) | UInt32(readUInt16LE(offset + 2)) << 16
    }
}
