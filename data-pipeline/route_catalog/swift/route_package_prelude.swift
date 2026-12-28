import Foundation

enum TahoeRoutingMode: String, Codable, Sendable { case magnet, line }
enum TahoeLegPartKind: String, Codable, Sendable { case network, connector, direct, legacyUnknown }
struct TahoeLegPart: Codable, Equatable, Sendable { let kind: TahoeLegPartKind; let coordinates: [[Double]] }
struct TahoeLeg: Codable, Equatable, Sendable {
    let coordinates: [[Double]]
    let followsTrail: Bool
    var routingMode: TahoeRoutingMode? = nil
    var parts: [TahoeLegPart]? = nil
}

extension TahoeLeg {
    var effectiveRoutingMode: TahoeRoutingMode { routingMode ?? .magnet }
}

func validCoordinate(_ c: [Double]) -> Bool {
    c.count == 2 && c.allSatisfy(\.isFinite) && (-180...180).contains(c[0]) && (-90...90).contains(c[1])
}

func validate(_ package: TrailRoutePackage) throws {
    guard package.format == "trailmap-route", package.version == 1,
          !package.route.id.isEmpty, package.route.id.count <= 128,
          !package.route.name.isEmpty, package.route.name.count <= 160,
          package.route.segments.count <= 500, package.route.pins.count <= 5000 else { throw NSError(domain: "invalid", code: 1) }
    for segment in package.route.segments {
        guard !segment.id.isEmpty, segment.id.count <= 128, !segment.name.isEmpty,
              segment.name.count <= 160,
              segment.color.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil,
              segment.points.count <= 100_000, (segment.geometry?.count ?? 0) <= 500_000 else { throw NSError(domain: "invalid-segment", code: 2) }
        guard segment.points.allSatisfy({ !$0.id.isEmpty && $0.id.count <= 128 && $0.order > 0 && $0.name.count <= 160 && validCoordinate($0.coordinates) }) else { throw NSError(domain: "invalid-points", code: 3) }
        guard segment.geometry?.allSatisfy(validCoordinate) ?? true else { throw NSError(domain: "invalid-geometry", code: 4) }
    }
}
