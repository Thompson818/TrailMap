import Foundation

@main struct RouteOwnershipSmoke {
    private static func map(_ id: String, _ name: String) -> MapRecord {
        MapRecord(id: UUID(uuidString: id)!,
                  name: name,
                  reference: GeoReference(bounds: (-120, 38, -119, 39)),
                  checksum: nil,
                  originalFilename: nil,
                  regionID: nil)
    }

    static func main() {
        let a = map("AAAAAAAA-AAAA-4AAA-AAAA-AAAAAAAAAAAA", "Map A")
        let b = map("BBBBBBBB-BBBB-4BBB-BBBB-BBBBBBBBBBBB", "Map B")
        let maps = [a, b]

        let explicit = CustomRouteOwnership.resolve(
            explicitLinkedMapID: a.id.uuidString,
            maps: maps,
            coverageCandidates: [(a, .full), (b, .full)])
        precondition(explicit == .explicit(map: a),
                     "an explicit link must win even when geometry is ambiguous")

        let missing = CustomRouteOwnership.resolve(
            explicitLinkedMapID: "CCCCCCCC-CCCC-4CCC-CCCC-CCCCCCCCCCCC",
            maps: maps,
            coverageCandidates: [(a, .full)])
        precondition(missing == .missingLinkedMap(mapID: "CCCCCCCC-CCCC-4CCC-CCCC-CCCCCCCCCCCC"),
                     "a missing explicit target must stay unassigned instead of inferring elsewhere")
        let c = map("CCCCCCCC-CCCC-4CCC-CCCC-CCCCCCCCCCCC", "Map C")
        let restored = CustomRouteOwnership.resolve(
            explicitLinkedMapID: c.id.uuidString,
            maps: maps + [c],
            coverageCandidates: [])
        precondition(restored == .explicit(map: c),
                     "the same persisted link must resolve again when its map record returns")

        let uniqueFull = CustomRouteOwnership.resolve(
            explicitLinkedMapID: nil,
            maps: maps,
            coverageCandidates: [(a, .full), (b, .partial)])
        precondition(uniqueFull == .inferred(map: a, coverage: .full),
                     "unique full coverage wins over another partial overlap")

        let ambiguousFull = CustomRouteOwnership.resolve(
            explicitLinkedMapID: nil,
            maps: maps,
            coverageCandidates: [(a, .full), (b, .full)])
        precondition(ambiguousFull == .unassigned(reason: .ambiguousCoverage))

        let uniquePartial = CustomRouteOwnership.resolve(
            explicitLinkedMapID: nil,
            maps: maps,
            coverageCandidates: [(a, .partial)])
        precondition(uniquePartial == .inferred(map: a, coverage: .partial),
                     "a unique partial/crossing owner remains discoverable")

        let ambiguousPartial = CustomRouteOwnership.resolve(
            explicitLinkedMapID: nil,
            maps: maps,
            coverageCandidates: [(a, .partial), (b, .partial)])
        precondition(ambiguousPartial == .unassigned(reason: .ambiguousCoverage))

        let none = CustomRouteOwnership.resolve(explicitLinkedMapID: nil, maps: maps, coverageCandidates: [])
        precondition(none == .unassigned(reason: .noCoverage))

        print("route-ownership smoke OK")
    }
}
