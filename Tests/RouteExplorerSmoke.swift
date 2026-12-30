import Foundation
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
        let secondRoute = route("close-b", "Close B", color: "#CE5F32", [
            [-120.1001, 39.0000], [-120.0991, 39.0000], [-120.0981, 39.0000]
        ])
        guard let customCandidate = RouteExplorerEngine.candidate(firstRoute) else { fatalError("custom candidate unavailable") }
        require(customCandidate.source == .custom && customCandidate.colorHex == "#4387D1",
                "custom candidate should preserve ownership and route color")
        require(customCandidate.startCoordinate == [-120.1000, 39.0000], "custom start should use the first control point")

        let center = [-120.0995, 39.0000]
        let details = ["close-a": firstRoute, "close-b": secondRoute]
        let browsing = RouteExplorerEngine.renderModel(candidates: [closeA, closeB], details: details,
                                                       state: .browsing, center: center, metersPerPoint: 4,
                                                       reduceMotion: false)
        require(browsing.lines.count == 2, "browsing should render both route lines")
        require(browsing.shimmerRouteIDs.count == 2, "browsing should expose sparse shimmer route animation")
        require(browsing.badges.count == 1 && browsing.badges[0].count == 2, "browsing badge consolidation is wrong")

        let reduced = RouteExplorerEngine.renderModel(candidates: [closeA, closeB], details: details,
                                                      state: .browsing, center: center, metersPerPoint: 4,
                                                      reduceMotion: true)
        require(reduced.shimmerRouteIDs.isEmpty, "Reduce Motion must suppress animated shimmer")

        let preview = RouteExplorerEngine.renderModel(candidates: [closeA, closeB], details: details,
                                                      state: .choosingOverlap(routeIDs: ["close-a", "close-b"], previewRouteID: "close-b"),
                                                      center: center, metersPerPoint: 4,
                                                      reduceMotion: false)
        require(preview.lines.count == 1 && preview.lines[0].routeID == "close-b" && preview.lines[0].emphasized,
                "overlap resolution must emphasize only the wheel-selected route")
        require(preview.shimmerRouteIDs.isEmpty, "previewing should replace discovery shimmer with a stable highlight")
        require(preview.badges.count == 1 && preview.badges[0].emphasized, "preview should retain only the relevant start badge")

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
                                                          state: .browsing, center: center, metersPerPoint: 4,
                                                          reduceMotion: false)
        require(sharedModel.lines.count == 1, "exact reverse-shared corridor should render once")
        require(Set(sharedModel.lines.first?.routeIDs ?? []) == ["shared-a", "shared-b"],
                "deduplicated corridor must retain all route owners for hit resolution")

        let retracing = route("retrace", "Retrace", color: "#4387D1", [
            [-120.1000, 39.0000], [-120.0995, 39.0000], [-120.1000, 39.0000]
        ])
        let retraceModel = RouteExplorerEngine.renderModel(candidates: [candidate("retrace", [-120.1000, 39.0000])],
                                                           details: ["retrace": retracing],
                                                           state: .browsing, center: center, metersPerPoint: 4,
                                                           reduceMotion: false)
        require(retraceModel.lines.count == 1, "out-and-back self-overlap should not draw additive duplicate ink")

        let line = [[-120.1, 39.0], [-120.099, 39.0], [-120.098, 39.0]]
        let early = RouteExplorerEngine.glint(for: line, routeID: "glint-test", phase: 0)
        let late = RouteExplorerEngine.glint(for: line, routeID: "glint-test", phase: 0.25)
        require(early.count > 1 && late.count > 1, "glint extraction should produce visible subpaths")
        require(late[0][0] > early[0][0], "glint should move start-to-end as phase advances")
        require(RouteExplorerEngine.lineLengthMeters(early) < RouteExplorerEngine.lineLengthMeters(line),
                "glint should remain a short subpath")

        let outside = RouteExplorerEngine.renderModel(candidates: [closeA], details: details,
                                                      state: .browsing, center: [-119.0, 39.0], metersPerPoint: 4,
                                                      reduceMotion: false)
        require(outside.lines.isEmpty && outside.badges.isEmpty, "viewport filtering should exclude offscreen candidates")

        let fixture = URL(fileURLWithPath: CommandLine.arguments[1])
        guard let catalog = IncludedRouteCatalogLoader.catalog(for: "tahoe-desolation", revision: "fixture-routes-1", url: fixture),
              let summary = catalog.routes.first else { fatalError("fixture catalog unavailable") }
        require(summary.startCoordinate?.count == 2, "schema-v2 start coordinates should load with route summaries")
        let includedCandidate = RouteExplorerEngine.candidate(summary)
        require(includedCandidate.source == .included && includedCandidate.colorHex == "#CE5F32",
                "included candidate should use Trail orange and explicit included ownership")
        let geometryRoutes = IncludedRouteCatalogLoader.geometryRoutes(for: catalog.routes)
        require(geometryRoutes.count == catalog.routes.count, "geometry-only loading should preserve valid catalog routes")
        guard let geometryRoute = geometryRoutes[summary.typedID],
              let geometry = geometryRoute.segments.first?.geometry else { fatalError("geometry-only route unavailable") }
        require(geometry.count > 1, "geometry-only loading should decode route geometry")
        require(geometryRoute.segments.first?.elevation == nil,
                "ambient exploration must not decode included elevation profiles")
    }
}
