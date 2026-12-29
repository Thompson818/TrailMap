import Foundation
#if TRAILMAP_HOST_SUPPORT
@testable import TrailMapHostSupport
#endif

@main struct TahoeRoutingSmoke {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let engine = TahoeRouting(directory: root)
        let coordinates = [[-120.088872,38.878143],[-120.102946,38.875320],[-120.108496,38.883462]]
        let points = coordinates.enumerated().map { i, coordinate in
            TrailRoutePoint(id: "p\(i)", name: "Point \(i+1)", order: i+1, coordinates: coordinate)
        }
        let segments = [
            TrailSegment(id: "a", name: "Approach", color: "#CE5F32", points: Array(points.prefix(2))),
            TrailSegment(id: "b", name: "Ridge", color: "#4387D1", points: Array(points.suffix(2)))
        ]
        let start = Date()
        let results = try await engine.route(segments)
        for segment in results {
            let line = segment.geometry ?? []
            let samples = segment.elevation?.samples ?? []
            let distance = segment.elevation?.distanceMeters ?? 0
            let chord = TahoeRouting.distance(segment.points.first!.coordinates, segment.points.last!.coordinates)
            print(segment.name, distance, line.count, samples.count, segment.localLegs?.first?.followsTrail ?? false)
            guard segment.localLegs?.first?.followsTrail == true, line.count > 10, distance > chord * 1.03,
                  samples.count > 10, samples.allSatisfy({ $0.elevationMeters != nil && $0.coordinates != nil }),
                  segment.elevation?.gainMeters != nil else {
                throw TahoeRoutingError.invalidTerrain
            }
        }
        precondition(results[0].geometry?.last == results[1].geometry?.first)
        let asymmetric = TrailSegment(id: "asymmetric", name: "One trail-side endpoint", color: "#CE5F32", points: [
            TrailRoutePoint(id: "near", name: "Near trail", order: 1, coordinates: [-120.088872, 38.878143]),
            TrailRoutePoint(id: "far", name: "Off trail", order: 2, coordinates: [-120.120000, 38.910000])
        ])
        let asymmetricResult = try await engine.route([asymmetric]).first!
        guard let asymmetricLeg = asymmetricResult.localLegs?.first,
              asymmetricLeg.followsTrail,
              asymmetricLeg.resolvedParts.last?.kind == .connector,
              asymmetricLeg.resolvedParts.contains(where: { $0.kind == .network }),
              asymmetricLeg.coordinates.first == asymmetric.points.first?.coordinates,
              asymmetricLeg.coordinates.last == asymmetric.points.last?.coordinates else {
            throw TahoeRoutingError.invalidTerrain
        }
        print("Asymmetric endpoint kept the trail route and direct endpoint connector")
        print("Two real Tahoe legs and complete profiles in \(Int(Date().timeIntervalSince(start)*1000)) ms including resource load")
        let warm = Date()
        let repeatResults = try await engine.route(segments)
        precondition(repeatResults == results)
        print("Repeat in \(Int(Date().timeIntervalSince(warm)*1000)) ms")

        let mixed = TrailSegment(id: "mixed", name: "Mixed", color: "#CE5F32", points: points)
        let mixedResult = try await engine.route([mixed], modesBySegment: [[.magnet, .line]])[0]
        precondition(mixedResult.localLegs?[0].resolvedParts.contains(where: { $0.kind == .network }) == true)
        precondition(mixedResult.localLegs?[1].resolvedParts.map(\.kind) == [.direct])
        precondition(mixedResult.localLegs?[1].acceptanceReason == "userSelectedDirect")
        precondition(mixedResult.localLegs?[1].coordinates == Array(coordinates.suffix(2)))
        precondition(mixedResult.elevation?.gainMeters != nil)

        let missingResources = TahoeRouting(directory: nil)
        let fallback = try await missingResources.route([mixed])[0]
        precondition(fallback.localLegs?.count == 2)
        precondition(fallback.localLegs?.allSatisfy {
            $0.resolvedParts.map(\.kind) == [.direct] && $0.acceptanceReason == "noTrailConnection"
        } == true)
        precondition(fallback.elevation?.gainMeters == nil)
        let expectedDistance = zip(coordinates, coordinates.dropFirst()).reduce(0.0) {
            $0 + TahoeRouting.distance($1.0, $1.1)
        }
        precondition(abs((fallback.elevation?.distanceMeters ?? -1) - expectedDistance) < 0.01)
        print("Mixed intent and missing data smoke passed")

        if CommandLine.arguments.count > 2 {
            let directory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
            let graph = """
                {"nodes":[[-120.1,38.9],[-120.099,38.9],[-120.09,38.9],[-120.089,38.9]],
                 "edges":[[0,1],[1,0],[2,3],[3,2]]}
                """
            try Data(graph.utf8).write(to: directory.appendingPathComponent("graph.json"))
            let disconnected = TrailSegment(id: "disconnect", name: "Disconnected", color: "#CE5F32",
                                           points: [[-120.1, 38.9], [-120.089, 38.9]].enumerated().map {
                TrailRoutePoint(id: "q\($0.offset)", name: "Point", order: $0.offset + 1, coordinates: $0.element)
            })
            let synthetic = TahoeRouting(directory: directory)
            let leg = try await synthetic.route([disconnected])[0].localLegs?.first
            precondition(leg?.resolvedParts.map(\.kind) == [.direct])
            precondition(leg?.acceptanceReason == "noTrailConnection")
            precondition(leg?.coordinates == disconnected.points.map(\.coordinates))
            print("Disconnected trail graph smoke passed")
        }
    }
}
