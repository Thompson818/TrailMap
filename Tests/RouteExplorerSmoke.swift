import Foundation
import SQLite3
#if TRAILMAP_HOST_SUPPORT
@testable import TrailMapHostSupport
#endif

@main struct RouteExplorerSmoke {
    static func main() throws {
        func require(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String) {
            if !condition() { fatalError(message()) }
        }
        func point(_ id: String, _ order: Int, _ coordinate: [Double]) -> TrailRoutePoint {
            TrailRoutePoint(id: id, name: id, order: order, coordinates: coordinate)
        }
        func route(_ id: String, _ name: String, color: String, _ coordinates: [[Double]]) -> TrailRoute {
            TrailRoute(id: id, name: name, segments: [
                TrailSegment(id: id + "-segment", name: name, color: color,
                             points: coordinates.enumerated().map { point(id + "-p\($0.offset)", $0.offset, $0.element) },
                             geometry: coordinates)
            ], pins: [])
        }
        func candidate(_ id: String, _ start: [Double], source: RouteExplorerSource = .custom) -> RouteExplorerCandidate {
            RouteExplorerCandidate(id: id, name: id, source: source, colorHex: source == .included ? "#CE5F32" : "#4387D1",
                                   distanceMeters: 1000, gainMeters: 100, startCoordinate: start,
                                   west: start[0] - 0.01, south: start[1] - 0.01,
                                   east: start[0] + 0.01, north: start[1] + 0.01)
        }

        let closeA = candidate("close-a", [-120.1000, 39.0000])
        let closeB = candidate("close-b", [-120.1001, 39.0000], source: .included)
        let far = candidate("far", [-120.1300, 39.0000])
        require(RouteExplorerEngine.clusterRadiusMeters(metersPerPoint: 20) >
                RouteExplorerEngine.clusterRadiusMeters(metersPerPoint: 2),
                "cluster radius must grow as the user zooms out")
        let clustered = RouteExplorerEngine.clusters(for: [closeA, closeB, far], metersPerPoint: 4)
        require(clustered.count == 2, "nearby starts should consolidate into one badge")
        guard let cluster = clustered.first(where: { $0.count == 2 }) else { fatalError("missing two-route cluster") }
        require(Set(cluster.routeIDs) == ["close-a", "close-b"], "cluster route membership is wrong")
        require(cluster.containsCustom && cluster.containsIncluded, "cluster ownership flags are wrong")
        require(clustered.contains(where: { $0.count == 1 && $0.routeIDs == ["far"] }), "far start should remain separate")

        let multiTap = RouteExplorerTap(routeIDs: [], badgeRouteIDs: cluster.routeIDs)
        let resolved = RouteExplorerEngine.resolvedRouteIDs(for: multiTap, candidates: [closeA, closeB, far])
        require(resolved == cluster.routeIDs, "badge hit should resolve its member routes in order")
        let overlapState = RouteExplorerEngine.state(afterResolving: resolved, current: .browsing)
        guard case .choosingOverlap(let overlapIDs, let previewID) = overlapState else {
            fatalError("multi-route badge hit did not enter overlap resolution")
        }
        require(overlapIDs == cluster.routeIDs && previewID == cluster.routeIDs[0], "overlap state is wrong")
        let singleState = RouteExplorerEngine.state(afterResolving: ["far"], current: overlapState)
        require(singleState == .previewing(routeID: "far"), "single route hit should enter preview")

        let firstRoute = route("close-a", "Close A", color: "#4387D1", [
            [-120.1000, 39.0000], [-120.0990, 39.0000], [-120.0980, 39.0000]
        ])
        let secondCoordinates = [[-120.1001, 39.0000], [-120.0991, 39.0000], [-120.0981, 39.0000]]
        let secondRoute = route("close-b", "Close B", color: "#ce5f32", secondCoordinates)
        guard let customCandidate = RouteExplorerEngine.candidate(firstRoute) else { fatalError("custom candidate unavailable") }
        require(customCandidate.source == .custom && customCandidate.colorHex == "#4387D1",
                "custom candidate should preserve ownership and route color")
        require(customCandidate.startCoordinate == [-120.1000, 39.0000], "custom start should use the first control point")
        guard let defaultCustomCandidate = RouteExplorerEngine.candidate(secondRoute) else {
            fatalError("default custom candidate unavailable")
        }
        require(defaultCustomCandidate.source == .custom && defaultCustomCandidate.colorHex == "#9668C7",
                "default custom candidate should use violet even when saved orange is lowercase")

        let center = [-120.0995, 39.0000]
        let details = ["close-a": firstRoute, "close-b": secondRoute]
        let browsing = RouteExplorerEngine.renderModel(candidates: [closeA, closeB], details: details,
                                                       state: .browsing, center: center, metersPerPoint: 4)
        require(browsing.lines.count == 2, "browsing should render both route lines")
        require(browsing.badges.count == 1 && browsing.badges[0].count == 2, "browsing badge consolidation is wrong")

        let preview = RouteExplorerEngine.renderModel(candidates: [closeA, closeB], details: details,
                                                      state: .choosingOverlap(routeIDs: ["close-a", "close-b"], previewRouteID: "close-b"),
                                                      center: center, metersPerPoint: 4)
        require(preview.lines.count == 1 && preview.lines[0].routeID == "close-b" && preview.lines[0].emphasized,
                "overlap resolution must emphasize only the wheel-selected route")
        require(preview.lines.first?.color == closeB.colorHex, "included previews must use the included candidate color")
        require(preview.badges.count == 1 && preview.badges[0].emphasized, "preview should retain only the relevant start badge")

        let themedPreview = RouteExplorerEngine.renderModel(candidates: [closeA, closeB], details: details,
                                                            state: .previewing(routeID: "close-b"),
                                                            center: center, metersPerPoint: 4,
                                                            includedRouteColor: "#086C72")
        let themedCustomPreview = RouteExplorerEngine.renderModel(candidates: [closeA, closeB], details: details,
                                                                  state: .previewing(routeID: "close-a"),
                                                                  center: center, metersPerPoint: 4,
                                                                  includedRouteColor: "#086C72")
        require(themedPreview.lines.count == 1 && themedPreview.lines.first?.color == "#086C72" &&
                themedCustomPreview.lines.count == 1 && themedCustomPreview.lines.first?.color == "#4387D1",
                "included previews must use the theme override while custom previews keep explicit segment colors")

        var hiddenSegment = firstRoute.segments[0]
        hiddenSegment.visible = false
        let firstPart = [[-120.1000, 39.0001], [-120.0995, 39.0001]]
        let secondPart = [[-120.0990, 39.0001], [-120.0985, 39.0001]]
        var splitSegment = TrailSegment(id: "split", name: "Split", color: "#30aFa3", points: [])
        splitSegment.localLegs = [TahoeLeg(coordinates: firstPart + secondPart, followsTrail: true, parts: [
            TahoeLegPart(kind: .connector, coordinates: firstPart),
            TahoeLegPart(kind: .network, coordinates: secondPart)
        ])]
        let defaultSegment = secondRoute.segments[0]
        let invalidSequence = [[-120.1000, 39.0002], [-120.0995, 39.0002]]
        let invalidSegment = TrailSegment(id: "invalid-color", name: "Invalid Color", color: "#zzzzzz",
                                          points: [], geometry: invalidSequence)
        let mixedRoute = TrailRoute(id: "mixed", name: "Mixed",
                                    segments: [hiddenSegment, splitSegment, defaultSegment, invalidSegment], pins: [])
        guard let mixedCandidate = RouteExplorerEngine.candidate(mixedRoute) else { fatalError("mixed candidate unavailable") }
        require(mixedCandidate.colorHex == "#30aFa3", "ambient candidate should preserve the first visible segment's explicit color")
        let mixedDetails = [mixedRoute.id: mixedRoute]
        let mixedBrowsing = RouteExplorerEngine.renderModel(candidates: [mixedCandidate], details: mixedDetails,
                                                            state: .browsing, center: center, metersPerPoint: 4)
        require(mixedBrowsing.lines.map(\.color) == Array(repeating: "#30aFa3", count: 4),
                "ambient lines should use the candidate color")
        let mixedPreview = RouteExplorerEngine.renderModel(candidates: [mixedCandidate], details: mixedDetails,
                                                           state: .previewing(routeID: mixedRoute.id),
                                                           center: center, metersPerPoint: 4)
        require(mixedPreview.lines.map(\.coordinates) == [firstPart, secondPart, secondCoordinates, invalidSequence],
                "preview must keep separate visible sequences in order")
        require(mixedPreview.lines.map(\.color) == ["#30aFa3", "#30aFa3", "#9668C7", "#9668C7"],
                "preview should preserve each visible segment's explicit color and use violet for defaults and invalid colors")

        let sharedForward = route("shared-a", "Shared A", color: "#4387D1", [
            [-120.1000, 39.0000], [-120.0995, 39.0000], [-120.0990, 39.0000]
        ])
        let sharedReverse = route("shared-b", "Shared B", color: "#CE5F32", [
            [-120.0990, 39.0000], [-120.0995, 39.0000], [-120.1000, 39.0000]
        ])
        let sharedCandidates = [candidate("shared-a", [-120.1000, 39.0000]),
                                candidate("shared-b", [-120.0990, 39.0000], source: .included)]
        let sharedModel = RouteExplorerEngine.renderModel(candidates: sharedCandidates,
                                                          details: ["shared-a": sharedForward, "shared-b": sharedReverse],
                                                          state: .browsing, center: center, metersPerPoint: 4)
        require(sharedModel.lines.count == 1, "exact reverse-shared corridor should render once")
        require(Set(sharedModel.lines.first?.routeIDs ?? []) == ["shared-a", "shared-b"],
                "deduplicated corridor must retain all route owners for hit resolution")

        let retracing = route("retrace", "Retrace", color: "#4387D1", [
            [-120.1000, 39.0000], [-120.0995, 39.0000], [-120.1000, 39.0000]
        ])
        let retraceModel = RouteExplorerEngine.renderModel(candidates: [candidate("retrace", [-120.1000, 39.0000])],
                                                           details: ["retrace": retracing],
                                                           state: .browsing, center: center, metersPerPoint: 4)
        require(retraceModel.lines.count == 1, "out-and-back self-overlap should not draw additive duplicate ink")

        let outside = RouteExplorerEngine.renderModel(candidates: [closeA], details: details,
                                                      state: .browsing, center: [-119.0, 39.0], metersPerPoint: 4)
        require(outside.lines.isEmpty && outside.badges.isEmpty, "viewport filtering should exclude offscreen candidates")

        let fixture = URL(fileURLWithPath: CommandLine.arguments[1])
        guard let catalog = IncludedRouteCatalogLoader.catalog(for: "tahoe-desolation", revision: "fixture-routes-1", url: fixture),
              let summary = catalog.routes.first else { fatalError("fixture catalog unavailable") }
        require(summary.startCoordinate?.count == 2, "schema-v2 start coordinates should load with route summaries")
        let includedCandidate = RouteExplorerEngine.candidate(summary)
        require(includedCandidate.source == .included && includedCandidate.colorHex == "#CE5F32",
                "included candidate should use Trail orange and explicit included ownership")
        require(defaultCustomCandidate.colorHex != includedCandidate.colorHex, "default custom and included colors must differ")
        let geometryRoutes = IncludedRouteCatalogLoader.geometryRoutes(for: catalog.routes)
        require(geometryRoutes.count == catalog.routes.count, "geometry-only loading should preserve valid catalog routes")
        guard let geometryRoute = geometryRoutes[summary.typedID],
              let geometry = geometryRoute.segments.first?.geometry else { fatalError("geometry-only route unavailable") }
        require(geometry.count > 1, "geometry-only loading should decode route geometry")
        require(geometryRoute.segments.first?.elevation == nil,
                "ambient exploration must not decode included elevation profiles")

        // Cancellation: an already-cancelled decode must yield nothing, and a
        // cancellation raised mid-scan must discard partially decoded geometry
        // rather than merge a partial pack generation into the explorer cache.
        let cancelledDecode = IncludedRouteCatalogLoader.geometryRoutes(for: catalog.routes, isCancelled: { true })
        require(cancelledDecode.isEmpty, "cancelled geometry decoding must return no partial routes")
        var cancellationChecks = 0
        let midScanCancelled = IncludedRouteCatalogLoader.geometryRoutes(for: catalog.routes, isCancelled: {
            cancellationChecks += 1
            return cancellationChecks > 2
        })
        require(midScanCancelled.isEmpty, "mid-scan cancellation must discard partially decoded geometry")

        // Revision: the database meta wins over the passed fallback, and the
        // loader cache must key on the passed revision so a pack replacement
        // under the same path cannot replay a stale catalog generation.
        require(catalog.revision == "fixture-routes-1", "fixture meta catalog revision should load")
        guard let metaWins = IncludedRouteCatalogLoader.catalog(for: "tahoe-desolation", revision: "wrong-revision", url: fixture) else {
            fatalError("catalog with mismatched fallback revision unavailable")
        }
        require(metaWins.revision == "fixture-routes-1", "catalog meta revision must win over the passed fallback")

        let stripped = FileManager.default.temporaryDirectory.appendingPathComponent("routes-no-meta-\(UUID().uuidString).sqlite")
        try FileManager.default.copyItem(at: fixture, to: stripped)
        defer { try? FileManager.default.removeItem(at: stripped) }
        var stripDB: OpaquePointer?
        guard sqlite3_open(stripped.path, &stripDB) == SQLITE_OK else { fatalError("stripped fixture copy unavailable") }
        guard sqlite3_exec(stripDB, "DELETE FROM meta WHERE key='catalogRevision'", nil, nil, nil) == SQLITE_OK else {
            fatalError("could not strip catalogRevision meta from the fixture copy")
        }
        sqlite3_close(stripDB)
        guard let revisionA = IncludedRouteCatalogLoader.catalog(for: "tahoe-desolation", revision: "rev-a", url: stripped) else {
            fatalError("revision-a catalog unavailable")
        }
        require(revisionA.revision == "rev-a", "passed revision must seed catalog identity when meta is absent")
        guard let revisionB = IncludedRouteCatalogLoader.catalog(for: "tahoe-desolation", revision: "rev-b", url: stripped) else {
            fatalError("revision-b catalog unavailable")
        }
        require(revisionB.revision == "rev-b", "catalog loader cache must key on the passed revision")
    }
}
