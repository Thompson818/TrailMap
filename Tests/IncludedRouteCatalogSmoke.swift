import Foundation

@main struct IncludedRouteCatalogSmoke {
    static func main() throws {
        let fixture = URL(fileURLWithPath: CommandLine.arguments[1])
        precondition(IncludedRouteCatalogLoader.validate(fixture, regionID: "tahoe-desolation",
                                                         catalogRevision: "fixture-routes-1",
                                                         compatibleMapRevision: "fixture-map-1"))
        precondition(!IncludedRouteCatalogLoader.validate(fixture, regionID: "wrong-region",
                                                          catalogRevision: "fixture-routes-1",
                                                          compatibleMapRevision: "fixture-map-1"))
        guard let catalog = IncludedRouteCatalogLoader.catalog(for: "tahoe-desolation", revision: "fixture-routes-1", url: fixture) else { fatalError("fixture catalog unavailable") }
        precondition(catalog.regionID == "tahoe-desolation")
        precondition(catalog.revision == "fixture-routes-1")
        precondition(catalog.routes.count == 3)
        precondition(catalog.routes.map(\.name) == ["Angora Ridge Loop", "Echo Lakes Trail", "Tallac Summit Route"])
        guard let echo = catalog.routes.first(where: { $0.routeID == "echo-lakes-trail" }) else { fatalError("Echo fixture missing") }
        precondition(echo.typedID == "included:tahoe-desolation:echo-lakes-trail")
        precondition(echo.distanceMeters == 3200)
        precondition(echo.gainMeters == 250)
        guard let route = echo.trailRoute(regionID: catalog.regionID, revision: catalog.revision) else { fatalError("Echo detail missing") }
        precondition(route.id == echo.typedID)
        precondition(route.name == "Echo Lakes Trail")
        precondition(route.segments.count == 1)
        precondition((route.segments[0].geometry?.count ?? 0) >= 2)
        precondition(route.segments[0].geometry?.first == [-120.12, 39.02])
        precondition((route.segments[0].elevation?.samples.count ?? 0) >= 2)
        precondition(route.provenance?.packRefs.first?.regionID == "tahoe-desolation")
        precondition(route.provenance?.packRefs.first?.revision == "fixture-routes-1")
        print("included-route-catalog fixture OK")
    }
}

