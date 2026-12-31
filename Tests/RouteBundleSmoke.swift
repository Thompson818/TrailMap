import Foundation
#if TRAILMAP_HOST_SUPPORT
@testable import TrailMapHostSupport
#endif

@main struct RouteBundleSmoke {
    static func main() throws {
        let start: [Double] = [-120.1000, 38.9000]
        let junction: [Double] = [-120.0990, 38.9000]
        let end: [Double] = [-120.0980, 38.9010]
        let points = [
            TrailRoutePoint(id: "p1", name: "Start", order: 1, coordinates: start),
            TrailRoutePoint(id: "p2", name: "Junction", order: 2, coordinates: junction),
            TrailRoutePoint(id: "p3", name: "End", order: 3, coordinates: end)
        ]
        var first = TrailSegment(id: "s1", name: "Approach & <west>", color: "#CE5F32",
                                 points: [points[0], points[1]])
        first.localLegs = [TahoeLeg(coordinates: [start, junction], followsTrail: true)]
        first.elevation = TrailElevation(samples: [
            TrailElevationSample(distanceMeters: 0, elevationMeters: 1000),
            TrailElevationSample(distanceMeters: 50, elevationMeters: 1010)
        ], gainMeters: 10, lossMeters: 0, distanceMeters: 50)
        var second = TrailSegment(id: "s2", name: "Ridge", color: "#4387D1",
                                  points: [points[1], points[2]])
        second.localLegs = [TahoeLeg(coordinates: [junction, end], followsTrail: false, routingMode: .line)]
        let route = TrailRoute(id: "route-1", name: "Tahoe QA", segments: [first, second],
                               pins: [TrailPin(id: "pin-1", name: "Meet & <here>", icon: "trailhead", coordinates: junction)])

        let data = try RouteBundleCodec.archiveData(for: route)
        if CommandLine.arguments.count > 1 {
            try data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]), options: .atomic)
        }
        let document = try RouteBundleCodec.document(from: data)
        precondition(document.format == "trailmap-route" && document.version == 2)
        precondition(document.route.points.map(\.id) == ["p1", "p2", "p3"])
        precondition(document.route.segments[0].legs?.first?.parts.first?.kind == "network")
        precondition(document.route.segments[1].legs?.first?.parts.first?.kind == "direct")
        precondition(document.route.segments[1].legs?.first?.reason == "userSelectedDirect")
        precondition(document.route.totals.distanceMeters > 0)
        let restored = try RouteBundleCodec.route(from: data)
        precondition(restored.segments[1].localLegs?.first?.followsTrail == false)
        precondition(restored.segments[1].localLegs?.first?.effectiveRoutingMode == .line)
        precondition(restored.segments[0].points.map(\.id) == ["p1", "p2"])
        precondition(restored.segments[1].points.map(\.id) == ["p2", "p3"])
        precondition(restored.pins.first?.name == "Meet & <here>")

        let secondArchive = try RouteBundleCodec.archiveData(for: restored)
        let secondDocument = try RouteBundleCodec.document(from: secondArchive)
        precondition(secondDocument.route.totals.distanceMeters == document.route.totals.distanceMeters)
        precondition(secondDocument.route.segments[1].legs?.first?.parts.first?.kind == document.route.segments[1].legs?.first?.parts.first?.kind)

        var reservedID = route
        reservedID.id = "included:qa-region:custom-copy"
        do {
            _ = try RouteBundleCodec.archiveData(for: reservedID)
            preconditionFailure("included-route namespace was accepted for a custom route")
        } catch RouteBundleError.invalidJSON {}

        var mixed = TrailSegment(id: "mixed", name: "Mixed", color: "#CE5F32", points: points)
        mixed.draftLegModes = [TrailSegment.legKey(points[1], points[2]): .line]
        let draft = TrailRoute(id: "draft", name: "Unfinished", segments: [mixed], pins: [])
        let draftData = try JSONEncoder().encode(draft)
        let recovered = try JSONDecoder().decode(TrailRoute.self, from: draftData).segments[0]
        precondition(recovered.effectiveDraftLegModes == [.magnet, .line])
        var moved = recovered
        moved.points[1].coordinates = [-120.0992, 38.9002]
        precondition(moved.effectiveDraftLegModes == [.magnet, .line])
        moved.points.remove(at: 1)
        precondition(moved.effectiveDraftLegModes == [.magnet])
        moved = recovered
        precondition(moved.effectiveDraftLegModes == [.magnet, .line])
        precondition(restored.segments[1].preparingDraftLegModes().effectiveDraftLegModes == [.line])

        let snap = [-120.0995, 38.9000]
        mixed.localLegs = [
            TahoeLeg(coordinates: [start, snap, junction], followsTrail: true, routingMode: .magnet, parts: [
                TahoeLegPart(kind: .connector, coordinates: [start, snap]),
                TahoeLegPart(kind: .network, coordinates: [snap, junction])
            ]),
            TahoeLeg(coordinates: [junction, end], followsTrail: false, routingMode: .magnet)
        ]
        let fallbackRoute = TrailRoute(id: "fallback", name: "Fallback", segments: [mixed], pins: [])
        let fallbackArchive = try RouteBundleCodec.archiveData(for: fallbackRoute)
        let fallbackDoc = try RouteBundleCodec.document(from: fallbackArchive)
        let fallbackLegs = fallbackDoc.route.segments[0].legs
        precondition(fallbackLegs?[0].parts.map(\.kind) == ["connector", "network"])
        precondition(fallbackLegs?[1].reason == "noTrailConnection")
        let fallbackRestored = try RouteBundleCodec.route(from: fallbackArchive)
        precondition(fallbackRestored.segments[0].localLegs?[0].resolvedParts.map(\.kind) == [.connector, .network])
        precondition(fallbackRestored.segments[0].geometry == [start, snap, junction, end])

        var legacy = TrailSegment(id: "legacy", name: "Imported", color: "#30AFA3",
                                  points: [points[0], points[2]], geometry: [start, end])
        legacy.elevation = TrailElevation(samples: [], gainMeters: nil, lossMeters: nil, distanceMeters: 100)
        let legacyRoute = TrailRoute(id: "legacy-route", name: "Legacy", segments: [legacy], pins: [])
        let legacyData = try RouteBundleCodec.archiveData(for: legacyRoute)
        let legacyDocument = try RouteBundleCodec.document(from: legacyData)
        precondition(legacyDocument.route.segments[0].legacyGeometry != nil)
        precondition(legacyDocument.route.provenance.warningCodes.contains("legacyGeometry"))
        let restoredLegacy = try RouteBundleCodec.route(from: legacyData)
        precondition(restoredLegacy.segments[0].geometry == [start, end])
        precondition(restoredLegacy.segments[0].localLegs == nil)

        var unnamed = TrailSegment(id: "unnamed", name: "", color: "#76B947",
                                   points: [points[0], points[1]])
        unnamed.localLegs = [TahoeLeg(coordinates: [start, junction], followsTrail: true)]
        let unnamedRoute = TrailRoute(id: "unnamed-route", name: "Unnamed Segment", segments: [unnamed], pins: [])
        let unnamedDocument = try RouteBundleCodec.document(from: RouteBundleCodec.archiveData(for: unnamedRoute))
        precondition(unnamedDocument.route.segments[0].name == "Segment 1")
        _ = try RouteBundleCodec.route(from: RouteBundleCodec.archiveData(for: unnamedRoute))

        let gpx = try GPXRouteWriter.write(document.route)
        let gpxText = String(data: gpx, encoding: .utf8) ?? ""
        precondition(gpxText.contains("Approach &amp; &lt;west&gt;"))
        precondition(gpxText.contains("<wpt") && gpxText.contains("Meet &amp; &lt;here&gt;"))
        do {
            _ = try RouteBundleCodec.document(from: Data("not a zip".utf8))
            preconditionFailure("invalid archive accepted")
        } catch {}
        print("route bundle smoke passed")
    }
}
