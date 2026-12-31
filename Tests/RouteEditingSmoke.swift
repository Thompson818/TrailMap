import Foundation
#if TRAILMAP_HOST_SUPPORT
@testable import TrailMapHostSupport
#endif

@main struct RouteEditingSmoke {
    static func main() {
        let route = fixture()
        checkReversal(of: route)
        checkRepeatedColorVariant(of: route)
        checkOutAndBack(of: route)
        checkRecoloring(of: route)
        checkHistory(with: route)
        print("Route editing smoke passed")
    }

    private static func fixture() -> TrailRoute {
        func point(_ order: Int, color: String? = nil) -> TrailRoutePoint {
            TrailRoutePoint(id: "p\(order)", name: "Waypoint \(order)", order: order,
                            coordinates: [-120 + Double(order) / 1000, 39], color: color)
        }
        let a = point(1, color: "#111111")
        let b = point(2, color: "#222222")
        let c = point(3)
        let d = point(4)
        let e = point(5, color: "#555555")
        let f = point(6, color: "#666666")
        let join: [Double] = [-119.9985, 39.001]
        let line = [a.coordinates, b.coordinates]
        let magnet = [b.coordinates, join, c.coordinates]
        var first = TrailSegment(id: "s1", name: "Approach", color: "#aaaaaa",
                                 points: [a, b, c], geometry: line + magnet.dropFirst(),
                                 elevation: TrailElevation(samples: [
                                    .init(distanceMeters: 0, elevationMeters: 1900, coordinates: a.coordinates),
                                    .init(distanceMeters: 30, elevationMeters: nil, coordinates: b.coordinates),
                                    .init(distanceMeters: 80, elevationMeters: 1930, coordinates: c.coordinates)
                                 ], gainMeters: 40, lossMeters: 10, distanceMeters: 90),
                                 draftLegModes: [
                                    TrailSegment.legKey(a, b): .line,
                                    TrailSegment.legKey(b, c): .magnet,
                                    "stale->key": .line
                                 ])
        first.localLegs = [
            TahoeLeg(coordinates: line, followsTrail: false, routingMode: .line),
            TahoeLeg(coordinates: magnet, followsTrail: true, routingMode: .magnet, parts: [
                .init(kind: .connector, coordinates: [b.coordinates, join]),
                .init(kind: .network, coordinates: [join, c.coordinates])
            ])
        ]
        var second = TrailSegment(id: "s2", name: "Ridge", color: "#bbbbbb", points: [d, e],
                                  elevation: TrailElevation(samples: [
                                    .init(distanceMeters: 0, elevationMeters: 2020),
                                    .init(distanceMeters: 60, elevationMeters: 2000)
                                  ], gainMeters: nil, lossMeters: 20, distanceMeters: nil),
                                  visible: false, gapBefore: true)
        second.localLegs = [
            TahoeLeg(coordinates: [d.coordinates, e.coordinates], followsTrail: false, routingMode: .line)
        ]
        let third = TrailSegment(id: "s3", name: "Summit", color: "#cccccc", points: [e, f],
                                 gapBefore: false)
        return TrailRoute(id: "route", name: "Test route", segments: [first, second, third],
                          pins: [TrailPin(id: "pin", name: "Viewpoint", icon: "star", coordinates: join)],
                          revision: 3, createdAt: "2026-09-01T12:00:00Z", updatedAt: "2026-09-02T12:00:00Z",
                          provenance: TrailProvenanceV2(packRefs: [.init(regionID: "test", revision: "5")],
                                                        warningCodes: ["sampleWarning"]))
    }

    private static func checkMetadata(_ edited: TrailRoute, against original: TrailRoute) {
        var metadataOnly = edited
        metadataOnly.segments = original.segments
        precondition(metadataOnly == original, "Route metadata and pins must be unchanged")
    }

    private static func checkReversal(of route: TrailRoute) {
        let reversed = RouteDraftEdits.reversed(route)
        checkMetadata(reversed, against: route)
        precondition(reversed.segments.map(\.id) == ["s3", "s2", "s1"])
        precondition(reversed.segments.map(\.name) == ["Summit", "Ridge", "Approach"])
        precondition(reversed.segments.map(\.visible) == [true, false, true])
        precondition(reversed.segments.map(\.gapBefore) == [nil, false, true])
        let points = reversed.segments.flatMap(\.points)
        let variantID = points[2].id
        precondition(UUID(uuidString: variantID) != nil)
        precondition(points.map(\.id) == ["p6", "p5", variantID, "p4", "p3", "p2", "p1"])
        precondition(points.map(\.order) == [1, 2, 3, 4, 5, 6, 7])
        precondition(points.map(\.name) == ["Waypoint 6", "Waypoint 5", "Waypoint 5", "Waypoint 4",
                                          "Waypoint 3", "Waypoint 2", "Waypoint 1"])
        precondition(points[1].coordinates == route.segments[1].points[1].coordinates)
        precondition(points[2].coordinates == points[1].coordinates && points[2].name == points[1].name)
        precondition(points[1].color == "#666666" && points[2].color == "#555555")
        precondition(reversed.segments[0].geometry == nil && reversed.segments[0].localLegs == nil)
        precondition(reversed.segments[0].draftLegModes == nil)
        precondition(reversed.segments[1].effectiveDraftLegModes == [.line])
        precondition(reversed.segments[1].draftLegModes == ["\(variantID)->p4": .line])
        precondition(reversed.segments[1].geometry == nil)
        let fallbackProfile = reversed.segments[1].elevation!
        precondition(fallbackProfile.samples.map(\.distanceMeters) == [0, 60])
        precondition(fallbackProfile.samples.map(\.elevationMeters) == [2000, 2020])
        precondition(fallbackProfile.distanceMeters == nil && fallbackProfile.gainMeters == 20
                     && fallbackProfile.lossMeters == nil)

        let original = route.segments[0]
        let approach = reversed.segments[2]
        precondition(approach.points.map(\.coordinates) == Array(original.points.map(\.coordinates).reversed()))
        precondition(approach.points.map(\.color) == [nil, nil, "#222222"])
        precondition(approach.draftLegModes == ["p3->p2": .magnet, "p2->p1": .line])
        precondition(approach.geometry == Array(original.geometry!.reversed()))
        let legs = approach.localLegs!
        precondition(legs.map(\.followsTrail) == [true, false])
        precondition(legs.map(\.routingMode) == [.magnet, .line])
        precondition(legs[0].coordinates == Array(original.localLegs![1].coordinates.reversed()))
        precondition(legs[0].parts?.map(\.kind) == [.network, .connector])
        precondition(legs[0].parts?[0].coordinates == Array(original.localLegs![1].parts![1].coordinates.reversed()))
        precondition(legs[1].parts == nil)
        let profile = approach.elevation!
        precondition(profile.samples.map(\.distanceMeters) == [10, 60, 90])
        precondition(profile.samples.map(\.elevationMeters) == [1930, nil, 1900])
        precondition(profile.samples.map(\.coordinates) == Array(original.elevation!.samples.map(\.coordinates).reversed()))
        precondition(profile.gainMeters == 10 && profile.lossMeters == 40 && profile.distanceMeters == 90)
    }

    private static func checkRepeatedColorVariant(of route: TrailRoute) {
        var repeated = route
        var ridgeCopy = route.segments[1]
        ridgeCopy.id = "repeat-ridge"
        repeated.segments.insert(ridgeCopy, at: 1)
        let reversed = RouteDraftEdits.reversed(repeated)
        let ridgeVariant = reversed.segments[1].points[0]
        precondition(reversed.segments[0].points[1].id != ridgeVariant.id)
        precondition(reversed.segments[2].points[0] == ridgeVariant)
        precondition(reversed.segments[2].draftLegModes == ["\(ridgeVariant.id)->p4": .line])
    }

    private static func checkOutAndBack(of route: TrailRoute) {
        let edited = RouteDraftEdits.outAndBack(route)
        checkMetadata(edited, against: route)
        precondition(edited.segments.count == 6)
        let outbound = Array(edited.segments.prefix(3))
        let returning = Array(edited.segments.suffix(3))
        precondition(outbound == route.segments)
        precondition(returning.map(\.gapBefore) == [nil, false, true])
        precondition(returning.map(\.name) == ["Summit", "Ridge", "Approach"])
        precondition(returning.map(\.visible) == [true, false, true])
        precondition(Set(edited.segments.map(\.id)).count == edited.segments.count)
        precondition(outbound.last?.points.last == returning.first?.points.first)
        let returnPoints = returning.flatMap(\.points).dropFirst()
        precondition(Set(outbound.flatMap(\.points).map(\.id)).isDisjoint(with: returnPoints.map(\.id)))
        precondition(Set(returnPoints.map(\.id)).count == returnPoints.count)
        precondition(returnPoints.map(\.order) == [7, 8, 9, 10, 11, 12])
        precondition(returning.map(\.effectiveDraftLegModes) == [[.magnet], [.line], [.magnet, .line]])
        let reversed = RouteDraftEdits.reversed(route)
        precondition(returning.map(\.geometry) == reversed.segments.map(\.geometry))
        precondition(returning.map(\.localLegs) == reversed.segments.map(\.localLegs))
        precondition(returning.map(\.elevation) == reversed.segments.map(\.elevation))

        var ambiguous = route
        ambiguous.segments[0].points[0].id = outbound.last!.points.last!.id
        let distinctTurn = RouteDraftEdits.outAndBack(ambiguous).segments[3].points[0]
        precondition(distinctTurn.id != ambiguous.segments.last!.points.last!.id)
        precondition(distinctTurn.coordinates == ambiguous.segments.last!.points.last!.coordinates)

        var trailingEmpty = route
        trailingEmpty.segments.append(TrailSegment(id: "empty", name: "Empty", color: "#dddddd", points: [],
                                                   gapBefore: true))
        let withEmpty = RouteDraftEdits.outAndBack(trailingEmpty)
        precondition(Array(withEmpty.segments.prefix(4)) == trailingEmpty.segments)
        precondition(withEmpty.segments[4].points.isEmpty && withEmpty.segments[4].geometry == nil)
        precondition(withEmpty.segments[4].gapBefore == true && withEmpty.segments[5].gapBefore == true)
    }

    private static func checkRecoloring(of route: TrailRoute) {
        let color = "#00cc00"
        var recolored = RouteDraftEdits.recolored(route, color: color)
        for index in recolored.segments.indices {
            precondition(recolored.segments[index].color == color)
            recolored.segments[index].color = route.segments[index].color
            for pointIndex in recolored.segments[index].points.indices {
                precondition(recolored.segments[index].points[pointIndex].color == color)
                recolored.segments[index].points[pointIndex].color = route.segments[index].points[pointIndex].color
            }
        }
        precondition(recolored == route, "Recoloring must leave every non-color field unchanged")
    }

    private static func checkHistory(with route: TrailRoute) {
        let reversed = RouteDraftEdits.reversed(route)
        let recolored = RouteDraftEdits.recolored(reversed, color: "#ff00ff")
        let outAndBack = RouteDraftEdits.outAndBack(route)
        var history = RouteEditHistory()
        precondition(history.undo(current: route) == nil && history.redo(current: route) == nil)
        history.remember(route)
        history.remember(reversed)
        precondition(history.undo(current: recolored) == reversed)
        precondition(history.undo(current: reversed) == route)
        precondition(history.redo(current: route) == reversed)
        precondition(history.redo(current: reversed) == recolored)
        precondition(history.undo(current: recolored) == reversed)
        history.remember(reversed)
        precondition(history.redoStack.isEmpty && history.redo(current: outAndBack) == nil)
        precondition(history.undo(current: outAndBack) == reversed)

        var capped = RouteEditHistory()
        for index in 0...100 {
            var snapshot = route
            snapshot.revision = index
            capped.remember(snapshot)
        }
        precondition(capped.undoStack.count == 100 && capped.undoStack.first?.revision == 1)
        var current = route
        for index in (1...100).reversed() {
            let previous = capped.undo(current: current)
            precondition(previous?.revision == index)
            current = previous!
        }
        precondition(capped.undo(current: current) == nil && capped.redoStack.count == 100)
    }
}
