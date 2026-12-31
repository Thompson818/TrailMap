import Foundation

// The portable-core Windows lane compiles OfflinePacks.swift without the rest
// of the app. These two compile-time stand-ins satisfy types owned by
// RegionMap.swift that the presentation model does not otherwise exercise.
// Apple host lanes compile the production definitions instead.
#if os(Windows)
enum MapPackKind: String, Codable, Equatable { case standard }
struct RegionPackManifest {
    struct Coverage: Codable, Equatable {
        var west: Double
        var south: Double
        var east: Double
        var north: Double
    }
}
#endif

/// Focused host smoke test for the unified Offline maps catalog presentation.
/// It uses only in-memory catalogs: no network, repositories, or app state.
@main
struct OfflineMapsCatalogPresentationSmoke {
    typealias CatalogResult = MapRepositoryCatalogAggregator.CatalogResult

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ description: String) { errorDescription = description }
    }

    static func main() throws {
        try checkUnifiedRowsStatusesAndIdentity()
        try checkRepositoryFilterAndSearchCompose()
        try checkEmptyAndFallbackStates()
        print("offline maps catalog presentation smoke ok")
    }

    private static func require(_ condition: @autoclosure() -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message) }
    }

    private static func repository(_ name: String, _ path: String, official: Bool = false) throws -> MapRepository {
        try MapRepository(name: name, url: "https://example.com/\(path)", isOfficial: official)
    }

    private static func pack(regionID: String, name: String, revision: String = "r1") -> OnlineRegionPack {
        OnlineRegionPack(
            regionID: regionID,
            name: name,
            revision: revision,
            replaces: nil,
            bytes: 22,
            sha256: String(repeating: "a", count: 64),
            downloadURL: URL(string: "https://example.com/\(regionID).trailmappack")!
        )
    }

    private static func catalog(_ packs: [OnlineRegionPack]) -> OnlineRegionPackCatalog {
        OnlineRegionPackCatalog(schemaVersion: 1, packs: packs)
    }

    private static func makePresentation(repositories: [MapRepository],
                                         selectedRepositoryID: String? = nil,
                                         search: String = "",
                                         results: [String: CatalogResult]) -> OfflineMapsCatalogPresentation {
        OfflineMapsCatalogPresentation.make(
            repositories: repositories,
            selectedRepositoryID: selectedRepositoryID,
            search: search,
            catalogResults: results
        )
    }

    private static func rowKeys(_ presentation: OfflineMapsCatalogPresentation) -> [String] {
        presentation.rows.map { "\($0.pack.regionID)@\($0.repository.name)" }
    }

    private static func checkUnifiedRowsStatusesAndIdentity() throws {
        let official = try repository("TrailMap Official", "official.json", official: true)
        let community = try repository("Community", "community.json")
        let failedNorth = try repository("North", "north.json")
        let slow = try repository("Slow", "slow.json")
        let failedSouth = try repository("South", "south.json")
        let repositories = [official, community, failedNorth, slow, failedSouth]

        let alpha = pack(regionID: "alpha", name: "Alpha")
        let officialShared = pack(regionID: "shared-region", name: "Shared", revision: "r2")
        let beta = pack(regionID: "beta", name: "Beta")
        let communityShared = pack(regionID: "shared-region", name: "Shared", revision: "r1")

        // Insert result entries in an order unrelated to the configured
        // repositories. Presentation order must still be total and repeatable.
        var results: [String: CatalogResult] = [:]
        results[failedSouth.id] = .failure(OnlinePackCatalogError.fetchFailed)
        results[community.id] = .success(catalog([beta, communityShared]))
        results[failedNorth.id] = .failure(OnlinePackCatalogError.fetchFailed)
        results[official.id] = .success(catalog([officialShared, alpha]))
        // `slow` deliberately has no entry and therefore remains loading.

        var reverseResults: [String: CatalogResult] = [:]
        reverseResults[official.id] = .success(catalog([officialShared, alpha]))
        reverseResults[failedNorth.id] = .failure(OnlinePackCatalogError.fetchFailed)
        reverseResults[community.id] = .success(catalog([beta, communityShared]))
        reverseResults[failedSouth.id] = .failure(OnlinePackCatalogError.fetchFailed)

        let presentation = makePresentation(repositories: repositories, results: results)
        let reversed = makePresentation(repositories: repositories, results: reverseResults)
        try require(presentation == reversed,
                    "unified catalog presentation depended on result insertion order")
        try require(rowKeys(presentation) == [
            "alpha@TrailMap Official",
            "beta@Community",
            "shared-region@TrailMap Official",
            "shared-region@Community"
        ], "unified rows are not deterministically sorted by pack name with repository tie-breaks: \(rowKeys(presentation))")

        try require(presentation.rows.count == 4,
                    "a failed or loading repository hid successful catalog rows")
        try require(presentation.successfulCatalogCount == 2, "successful catalog count mismatch")
        try require(presentation.publishedPackCount == 4, "published pack count before search mismatch")
        try require(presentation.loadingRepositories == [slow],
                    "missing catalog result is not preserved as that repository's loading state")
        try require(presentation.failureGroups.count == 1,
                    "identical repository failures were duplicated instead of compactly grouped")
        try require(presentation.failureGroups[0].repositories == [failedNorth, failedSouth],
                    "failure group did not preserve per-repository state in configured order")
        try require(presentation.failureGroups[0].repositoryNames == ["North", "South"],
                    "failure group does not expose every affected repository name")

        let sharedRows = presentation.rows.filter { $0.pack.regionID == "shared-region" }
        try require(sharedRows.count == 2, "duplicate region IDs across repositories collapsed")
        try require(Set(sharedRows.map(\.id)).count == 2,
                    "duplicate region rows do not have source-aware distinct identities")
        try require(Set(sharedRows.map(\.accessibilityIdentifier)).count == 2,
                    "duplicate region rows do not have distinct accessibility identifiers")
        try require(Set(sharedRows.map(\.installActionAccessibilityIdentifier)).count == 2,
                    "duplicate region install actions do not have distinct accessibility identifiers")
        try require(Set(sharedRows.map(\.cancelActionAccessibilityIdentifier)).count == 2,
                    "duplicate region cancel actions do not have distinct accessibility identifiers")
        try require(sharedRows[0].repository == official && sharedRows[1].repository == community,
                    "equal duplicate rows do not use configured repository order as their tie-break")
        try require(sharedRows.allSatisfy({ $0.repository.name.isEmpty == false }),
                    "row model lost the repository label needed by the unified list")

        let loadingNoMatch = makePresentation(repositories: repositories,
                                              search: "not published",
                                              results: results)
        try require(loadingNoMatch.rows.isEmpty && !loadingNoMatch.showsNoMatches,
                    "a partial loading list must not present a premature no-match state")

        let filteredFailureSearch = makePresentation(repositories: repositories,
                                                     selectedRepositoryID: failedNorth.id,
                                                     search: "shared",
                                                     results: results)
        try require(filteredFailureSearch.rows.isEmpty &&
                    filteredFailureSearch.failureGroups.count == 1 &&
                    filteredFailureSearch.failureGroups[0].repositories == [failedNorth] &&
                    filteredFailureSearch.loadingRepositories.isEmpty,
                    "repository filter plus search dropped the selected repository's error state")
    }

    private static func checkRepositoryFilterAndSearchCompose() throws {
        let official = try repository("TrailMap Official", "official.json", official: true)
        let community = try repository("Community", "community.json")
        let repositories = [official, community]
        let alpha = pack(regionID: "alpha", name: "Alpha")
        let officialShared = pack(regionID: "shared-region", name: "Shared", revision: "r2")
        let beta = pack(regionID: "beta", name: "Beta")
        let communityShared = pack(regionID: "shared-region", name: "Shared", revision: "r1")
        let results: [String: CatalogResult] = [
            official.id: .success(catalog([alpha, officialShared])),
            community.id: .success(catalog([beta, communityShared]))
        ]

        let allShared = makePresentation(repositories: repositories, search: " shared ", results: results)
        try require(rowKeys(allShared) == [
            "shared-region@TrailMap Official",
            "shared-region@Community"
        ], "trimmed case-insensitive search no longer includes matches from every repository")
        try require(allShared.hasSearch && allShared.searchQuery == "shared",
                    "search query was not trimmed before presentation filtering")

        let communitySharedOnly = makePresentation(repositories: repositories,
                                                   selectedRepositoryID: community.id,
                                                   search: "SHARED",
                                                   results: results)
        try require(rowKeys(communitySharedOnly) == ["shared-region@Community"],
                    "repository filter and search do not compose for a community duplicate row")

        let officialAlphaOnly = makePresentation(repositories: repositories,
                                                 selectedRepositoryID: official.id,
                                                 search: "alpha",
                                                 results: results)
        try require(rowKeys(officialAlphaOnly) == ["alpha@TrailMap Official"],
                    "repository filter and search do not compose for the official repository")

        let regionIDSearch = makePresentation(repositories: repositories,
                                              selectedRepositoryID: community.id,
                                              search: "SHARED-REGION",
                                              results: results)
        try require(rowKeys(regionIDSearch) == ["shared-region@Community"],
                    "region-ID search regressed for a filtered repository")

        let noMatch = makePresentation(repositories: repositories,
                                       selectedRepositoryID: community.id,
                                       search: "not published",
                                       results: results)
        try require(noMatch.rows.isEmpty && noMatch.publishedPackCount == 2 &&
                    noMatch.hasSearch && noMatch.showsNoMatches,
                    "empty search results must remain distinguishable from empty catalogs")
    }

    private static func checkEmptyAndFallbackStates() throws {
        let emptyRepository = try repository("Empty", "empty.json")
        let failedRepository = try repository("Failed", "failed.json")
        let repositories = [emptyRepository, failedRepository]
        let results: [String: CatalogResult] = [
            emptyRepository.id: .success(catalog([])),
            failedRepository.id: .failure(OnlinePackCatalogError.unavailable)
        ]
        let presentation = makePresentation(repositories: repositories, results: results)
        try require(presentation.rows.isEmpty && presentation.successfulCatalogCount == 1 &&
                    presentation.publishedPackCount == 0 && !presentation.showsNoPublishedPacks,
                    "an empty successful catalog beside a failure must not make a global empty claim")
        try require(presentation.failureGroups.count == 1 &&
                    presentation.failureGroups[0].repositories == [failedRepository],
                    "a failure beside an empty catalog was not preserved independently")

        let emptyOnly = makePresentation(repositories: [emptyRepository],
                                         results: [emptyRepository.id: .success(catalog([]))])
        try require(emptyOnly.showsNoPublishedPacks,
                    "a fully loaded empty catalog did not expose the no-published-packs state")

        let invalidSelection = makePresentation(repositories: repositories,
                                                selectedRepositoryID: "https://example.com/removed.json",
                                                results: results)
        try require(invalidSelection.visibleRepositories == repositories,
                    "a removed repository selection did not fall back to all repositories")

        let emptyRepositories = makePresentation(repositories: [], results: [:])
        try require(emptyRepositories.visibleRepositories.isEmpty && emptyRepositories.rows.isEmpty &&
                    emptyRepositories.loadingRepositories.isEmpty && emptyRepositories.failureGroups.isEmpty,
                    "empty repository configuration should produce an empty presentation, not synthetic rows")
    }
}
