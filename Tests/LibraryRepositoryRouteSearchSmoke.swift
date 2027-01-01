import Foundation

// The portable-core Windows lane compiles OfflinePacks.swift without the rest
// of the app. These compile-time stand-ins satisfy the small host-owned seams
// consumed by the presentation/merge adapter. Apple production builds compile
// the real implementations instead.
#if TRAILMAP_PORTABLE_CORE
enum MapPackKind: String, Codable, Equatable {
    case standard, ultralight
    case thruHike = "thru-hike"
}
struct RegionPackManifest {
    struct Coverage: Codable, Equatable {
        var west: Double
        var south: Double
        var east: Double
        var north: Double
    }
}

// Minimal host-owned seams used only when the portable lane also defines
// TRAILMAP_LIBRARY_ROUTE_SEARCH_HOST_STUBS. They mirror the exact members the
// adapter consumes; production Apple builds use the real implementations.
protocol ObservableObject: AnyObject {}

@propertyWrapper
struct Published<Value> {
    var wrappedValue: Value
    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}

enum OnlineRegionPackCatalogClient {
    static func fetchCatalogData(from url: URL) async throws -> Data { Data() }
}

struct RegionMapSource {
    var regionID: String
    var revision: String? = nil
}
enum RegionMapRegistry {
    static var all: [RegionMapSource] { [] }
    static func source(for regionID: String?) -> RegionMapSource? { nil }
}

struct TrailRoute {
    var id: String
    var name: String
    var summaryDistanceMeters: Double?
    var summaryGainMeters: Double?
}
struct MapRecord {
    var id: UUID
    var regionID: String?
}
struct IncludedRouteCatalog {
    var revision: String?
    var routes: [IncludedRouteSummary]
}
struct IncludedRouteSummary {
    var typedID: String
    var routeID: String
    var name: String
    var normalizedName: String
    var distanceMeters: Double
    var gainMeters: Double
}
@MainActor
final class MapLibrary {
    var routes: [TrailRoute] = []
    var maps: [MapRecord] = []
    func linkedMap(for route: TrailRoute) -> MapRecord? { nil }
    func includedCatalog(for map: MapRecord) -> IncludedRouteCatalog? { nil }
}

@MainActor
final class OfflinePackStore {
    struct StartDownloadCall: Equatable {
        let pack: OnlineRegionPack
        let repository: MapRepository
    }

    private(set) static var startDownloadCalls: [StartDownloadCall] = []
    var packs: [InstalledRegionPack] = []
    var transfers: [MapPackTransfer] = []

    static func resetStartDownloadCalls() { startDownloadCalls = [] }
    func catalogState(for pack: OnlineRegionPack, from repository: MapRepository?) -> OnlinePackInstallState { .download }
    func startDownload(_ pack: OnlineRegionPack, from repository: MapRepository) {
        Self.startDownloadCalls.append(StartDownloadCall(pack: pack, repository: repository))
    }
}
#endif

/// Focused portable smoke test for the Library repository route-search
/// integration seam. All catalogs/artifacts are in memory; no network, pack
/// download, publication, or app UI state is involved.
@main
struct LibraryRepositoryRouteSearchSmoke {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ description: String) { errorDescription = description }
    }

    struct NeverArtifactTransport: RepositoryRouteSearchArtifactTransport {
        func fetchArtifact(url: URL, maximumBytes: Int) async throws -> Data {
            throw RepositoryRouteSearchError.invalidFinalURL
        }
    }

    @MainActor
    static func main() async throws {
        try checkRemoteInstallIntentAndIdentity()
        try checkInstalledAuthoritativeUpdateRow()
        try checkUpdateAddedRouteIsNotSelectable()
        try checkMirrorsDeterministicOrderingAndCustomSeparation()
        try checkInstalledPackIdentityDerivation()
        try checkAmbiguousUpdateRevisionsDoNotAuthorize()
        try checkNoIndexGracefulBehavior()
        try checkUnverifiedAndTransferActionsAreDisabled()
        try checkRemovedInferenceOnlyWhenIndexed()
        try checkShortQueryRemoteGating()
        try checkGlobalBudgetSuppressesOnlyOverBudgetRepository()
        try await checkRepositoryStoreNoIndexIntegration()
        try checkInstallIntentPerformerForwardsVerbatim()
        print("LibraryRepositoryRouteSearchSmoke: PASS")
    }

    private static func require(_ condition: @autoclosure() -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message) }
    }

    // MARK: - Validated in-memory fixture builders

    private static func repository(_ name: String, _ url: String, official: Bool = false) throws -> MapRepository {
        try MapRepository(name: name, url: url, isOfficial: official)
    }

    private static func onlinePack(regionID: String,
                                   revision: String,
                                   name: String? = nil,
                                   replaces: [String]? = nil) -> OnlineRegionPack {
        OnlineRegionPack(regionID: regionID,
                         name: name ?? "Pack \(regionID)",
                         revision: revision,
                         replaces: replaces,
                         bytes: 1_024,
                         sha256: String(repeating: "a", count: 64),
                         downloadURL: URL(string: "https://packs.example/\(regionID)-\(revision).trailmappack")!)
    }

    private static func route(_ id: String,
                              name: String,
                              normalizedName: String? = nil,
                              area: String? = nil,
                              distance: Double = 7_200,
                              gain: Double = 240) -> RepositoryRouteIndexRoute {
        RepositoryRouteIndexRoute(
            id: id,
            name: name,
            normalizedName: normalizedName ?? RepositoryRouteSearchMerge.normalizedSearchText(name),
            tripType: .loop,
            distanceMeters: distance,
            gainMeters: gain,
            lossMeters: gain,
            bounds: RepositoryRouteIndexBounds(west: -120.2, south: 38.7, east: -120.1, north: 38.8),
            startCoordinate: [-120.15, 38.75],
            startName: "Fixture Trailhead",
            endName: "Fixture Trailhead",
            routeRevision: 1,
            updatedAt: "2026-12-31T00:00:00Z",
            aliases: nil,
            difficulty: nil,
            difficultySource: nil,
            area: area,
            areaSource: area == nil ? nil : "Fixture authority"
        )
    }

    private static func indexPack(regionID: String,
                                  revision: String,
                                  name: String,
                                  routes: [RepositoryRouteIndexRoute]) -> RepositoryRouteIndexPack {
        RepositoryRouteIndexPack(regionID: regionID,
                                 packRevision: revision,
                                 packName: name,
                                 packKind: .standard,
                                 routeCatalogRevision: routes.isEmpty ? nil : "\(regionID)-routes-1",
                                 routeCatalogSha256: routes.isEmpty ? nil : String(repeating: "0", count: 64),
                                 routes: routes)
    }

    private static func validatedSnapshot(repositoryID: String,
                                          order: Int,
                                          packs: [RepositoryRouteIndexPack],
                                          catalogPacks: [OnlineRegionPack],
                                          indexRevision: String = "test-index-1") throws -> RepositoryRouteSearchSnapshot {
        let artifact = RepositoryRouteIndexArtifact(
            format: "trailmap-routes-index",
            schemaVersion: 2,
            indexRevision: indexRevision,
            generatedAt: "2026-12-31T00:00:00Z",
            producer: RepositoryRouteIndexProducer(name: "library-route-search-smoke", version: "1"),
            packs: packs
        )
        let json = try JSONEncoder().encode(artifact)
        let portablePacks = catalogPacks.map {
            RepositoryRouteSearchCatalogPack(regionID: $0.regionID,
                                             name: $0.name,
                                             revision: $0.revision,
                                             replaces: $0.replaces,
                                             bytes: $0.bytes,
                                             sha256: $0.sha256,
                                             downloadURL: $0.downloadURL,
                                             generationDate: $0.generationDate,
                                             packKind: .standard)
        }
        let catalog = RepositoryRouteSearchCatalog(schemaVersion: 1,
                                                   packs: portablePacks,
                                                   routesIndex: .absent)
        let validatedArtifact = try RepositoryRouteSearchPipeline.validateArtifactJSON(json, catalog: catalog)
        let digest = String(repeating: "1", count: 64)
        let descriptor = RepositoryRouteIndexDescriptor(url: URL(string: "https://indexes.example/\(digest).json.gz")!,
                                                        schemaVersion: 2,
                                                        encoding: "gzip",
                                                        bytes: 32,
                                                        sha256: digest)
        let validated = ValidatedRepositoryRouteIndexArtifact(descriptor: descriptor,
                                                              artifact: validatedArtifact,
                                                              compressedSHA256: digest,
                                                              compressedBytes: 32,
                                                              decompressedBytes: json.count)
        return RepositoryRouteSearchSnapshot(repositoryID: repositoryID,
                                             repositoryOrder: order,
                                             catalogSha256: String(repeating: "2", count: 64),
                                             validatedArtifact: validated)
    }

    /// Replace only the validated input-byte accounting field. This lets the
    /// budget test exercise the shared 24 MiB projection guard without building
    /// tens of megabytes of fixture JSON or tens of thousands of route objects.
    private static func snapshot(_ snapshot: RepositoryRouteSearchSnapshot,
                                 decompressedBytes: Int) -> RepositoryRouteSearchSnapshot {
        let validated = snapshot.validatedArtifact
        let accounted = ValidatedRepositoryRouteIndexArtifact(descriptor: validated.descriptor,
                                                              artifact: validated.artifact,
                                                              compressedSHA256: validated.compressedSHA256,
                                                              compressedBytes: validated.compressedBytes,
                                                              decompressedBytes: decompressedBytes)
        return RepositoryRouteSearchSnapshot(repositoryID: snapshot.repositoryID,
                                             repositoryOrder: snapshot.repositoryOrder,
                                             catalogSha256: snapshot.catalogSha256,
                                             validatedArtifact: accounted)
    }

    private static func readyInput(repository: MapRepository,
                                   order: Int,
                                   snapshot: RepositoryRouteSearchSnapshot,
                                   catalogPacks: [OnlineRegionPack],
                                   availabilityVerified: Bool = true) -> LibraryRepositoryRouteRepositoryInput {
        LibraryRepositoryRouteRepositoryInput(repository: repository,
                                              order: order,
                                              indexStatus: .ready(indexRevision: snapshot.validatedArtifact.artifact.indexRevision,
                                                                  artifactSha256: snapshot.validatedArtifact.compressedSHA256,
                                                                  routeCount: snapshot.routeCount,
                                                                  usedCachedArtifact: !availabilityVerified),
                                              snapshot: snapshot,
                                              catalogPacks: catalogPacks,
                                              availabilityVerified: availabilityVerified)
    }

    private static func resolver(_ states: [String: OnlinePackInstallState]) -> LibraryRepositoryRouteSearchMerger.InstallStateResolver {
        return { pack, repository in
            states["\(repository.id)\u{0}\(pack.regionID)\u{0}\(pack.revision)"] ?? .download
        }
    }

    private static func stateKey(_ repository: MapRepository, _ pack: OnlineRegionPack) -> String {
        "\(repository.id)\u{0}\(pack.regionID)\u{0}\(pack.revision)"
    }

    private static func installedRoute(regionID: String = "alpha",
                                       routeID: String = "lake-loop",
                                       packRevision: String = "alpha-map-1",
                                       name: String = "Lake Loop") -> LibraryRepositoryRouteInstalledInput {
        LibraryRepositoryRouteInstalledInput(typedID: "included:\(regionID):\(routeID)",
                                             regionID: regionID,
                                             routeID: routeID,
                                             packRevision: packRevision,
                                             routeCatalogRevision: "\(regionID)-routes-1",
                                             name: name,
                                             normalizedName: RepositoryRouteSearchMerge.normalizedSearchText(name),
                                             distanceMeters: 7_200,
                                             gainMeters: 240)
    }

    // MARK: - Cases

    private static func checkRemoteInstallIntentAndIdentity() throws {
        let official = try repository("Official", "https://official.example/catalog.json", official: true)
        let pack = onlinePack(regionID: "alpha", revision: "alpha-map-1", name: "Alpha Pack")
        let indexedPack = indexPack(regionID: "alpha", revision: "alpha-map-1", name: "Alpha Pack",
                                    routes: [route("lake-loop", name: "Lake Loop")])
        let snapshot = try validatedSnapshot(repositoryID: official.id, order: 0,
                                             packs: [indexedPack], catalogPacks: [pack])
        let input = readyInput(repository: official, order: 0, snapshot: snapshot, catalogPacks: [pack])
        let presentation = LibraryRepositoryRouteSearchMerger.make(
            query: "lake",
            customRoutes: [],
            installedRoutes: [],
            installedPacks: [],
            repositories: [input],
            installState: resolver([stateKey(official, pack): .download])
        )

        try require(presentation.rows.count == 1, "remote install fixture did not produce exactly one row")
        let row = presentation.rows[0]
        try require(!row.isSelectableRoute && row.selectableRouteID == nil,
                    "remote repository metadata became selectable as a route")
        try require(row.remotePackRevision == "alpha-map-1" && row.repositoryID == official.id,
                    "remote row lost exact repository or pack revision identity")
        try require(row.installIntent?.kind == .install,
                    "uninstalled remote row did not expose an install intent")
        try require(row.installIntent?.repository == official && row.installIntent?.pack == pack,
                    "install intent does not preserve the exact catalog pack and repository")
        try require(row.installIntent?.exactPackRevision == "alpha-map-1",
                    "install intent lost exact pack revision")
        try require(row.actionState == .installAvailable && row.isInstallActionable,
                    "verified download state was not actionable")
    }

    private static func checkInstalledAuthoritativeUpdateRow() throws {
        let official = try repository("Official", "https://official.example/catalog.json", official: true)
        let latestPack = onlinePack(regionID: "alpha", revision: "alpha-map-2", name: "Alpha Pack",
                                    replaces: ["alpha-map-1"])
        let indexedPack = indexPack(regionID: "alpha", revision: "alpha-map-2", name: "Alpha Pack",
                                    routes: [route("lake-loop", name: "Lake Loop Renamed")])
        let snapshot = try validatedSnapshot(repositoryID: official.id, order: 0,
                                             packs: [indexedPack], catalogPacks: [latestPack], indexRevision: "update-index")
        let input = readyInput(repository: official, order: 0, snapshot: snapshot, catalogPacks: [latestPack])
        let installed = installedRoute(name: "Lake Loop")
        let presentation = LibraryRepositoryRouteSearchMerger.make(
            query: "lake",
            customRoutes: [],
            installedRoutes: [installed],
            installedPacks: [LibraryRepositoryRouteInstalledPackInput(regionID: "alpha", revision: "alpha-map-1")],
            repositories: [input],
            installState: resolver([stateKey(official, latestPack): .update])
        )

        try require(presentation.rows.count == 1,
                    "installed row plus update metadata exploded into multiple rows")
        let row = presentation.rows[0]
        try require(row.selectableRouteID == installed.typedID && row.isSelectableRoute,
                    "installed included row lost its authoritative selectable typed ID")
        try require(row.installedPackRevision == "alpha-map-1" && row.remotePackRevision == "alpha-map-2",
                    "installed/update row did not preserve both exact pack revisions")
        try require(row.installIntent?.kind == .update && row.installIntent?.pack == latestPack,
                    "installed update row did not expose the exact replacement-pack update intent")
        try require(row.installIntent?.installedRevision == "alpha-map-1",
                    "update intent did not preserve the installed revision")
        try require(row.actionState == .updateAvailable && row.isInstallActionable,
                    "verified update state was not actionable")
        try require(row.badges.contains(.updateAvailable), "update badge missing")
        try require(row.remoteCandidates.count == 1 && row.remoteCandidates[0].reference.packRevision == "alpha-map-2",
                    "attached remote candidate lost exact revision identity")
    }

    private static func checkUpdateAddedRouteIsNotSelectable() throws {
        let official = try repository("Official", "https://official.example/catalog.json", official: true)
        let latestPack = onlinePack(regionID: "alpha", revision: "alpha-map-2", name: "Alpha Pack",
                                    replaces: ["alpha-map-1"])
        let indexedPack = indexPack(regionID: "alpha", revision: "alpha-map-2", name: "Alpha Pack",
                                    routes: [route("new-route", name: "New Route")])
        let snapshot = try validatedSnapshot(repositoryID: official.id, order: 0,
                                             packs: [indexedPack], catalogPacks: [latestPack], indexRevision: "added-route-index")
        let input = readyInput(repository: official, order: 0, snapshot: snapshot, catalogPacks: [latestPack])
        let presentation = LibraryRepositoryRouteSearchMerger.make(
            query: "new",
            customRoutes: [],
            installedRoutes: [],
            installedPacks: [LibraryRepositoryRouteInstalledPackInput(regionID: "alpha", revision: "alpha-map-1")],
            repositories: [input],
            installState: resolver([stateKey(official, latestPack): .update])
        )
        try require(presentation.rows.count == 1, "update-added route row missing")
        let row = presentation.rows[0]
        try require(row.installIntent?.kind == .update && row.actionState == .updateAvailable,
                    "update-added route did not expose an update intent")
        try require(!row.isSelectableRoute,
                    "update-added remote row became selectable before pack installation")
    }

    private static func checkMirrorsDeterministicOrderingAndCustomSeparation() throws {
        let official = try repository("Official", "https://official.example/catalog.json", official: true)
        let customRepository = try repository("Community", "https://community.example/catalog.json")
        let officialPack = onlinePack(regionID: "alpha", revision: "alpha-map-1", name: "Alpha Pack")
        let communityPack = onlinePack(regionID: "alpha", revision: "alpha-map-1", name: "Alpha Pack")
        let indexedPack = indexPack(regionID: "alpha", revision: "alpha-map-1", name: "Alpha Pack",
                                    routes: [route("lake-loop", name: "Lake Loop")])
        let officialSnapshot = try validatedSnapshot(repositoryID: official.id, order: 0,
                                                     packs: [indexedPack], catalogPacks: [officialPack])
        let communitySnapshot = try validatedSnapshot(repositoryID: customRepository.id, order: 1,
                                                      packs: [indexedPack], catalogPacks: [communityPack])
        let officialInput = readyInput(repository: official, order: 0, snapshot: officialSnapshot,
                                       catalogPacks: [officialPack])
        let communityInput = readyInput(repository: customRepository, order: 1, snapshot: communitySnapshot,
                                        catalogPacks: [communityPack])
        var states: [String: OnlinePackInstallState] = [:]
        states[stateKey(official, officialPack)] = .download
        states[stateKey(customRepository, communityPack)] = .download
        let customRoute = LibraryRepositoryRouteCustomInput(routeID: "custom-zulu", name: "Zulu Custom")

        func makePresentation(_ repositories: [LibraryRepositoryRouteRepositoryInput]) -> LibraryRepositoryRouteSearchPresentation {
            LibraryRepositoryRouteSearchMerger.make(query: "lake",
                                                    customRoutes: [customRoute],
                                                    installedRoutes: [],
                                                    installedPacks: [],
                                                    repositories: repositories,
                                                    installState: resolver(states))
        }
        let forward = makePresentation([officialInput, communityInput])
        let reverse = makePresentation([communityInput, officialInput])
        try require(forward == reverse, "presentation depended on repository input order")
        try require(forward.rows.count == 1,
                    "exact mirrored remote routes did not collapse to one row; custom nonmatch should filter out")
        let row = forward.rows[0]
        try require(row.repositoryID == official.id && row.installIntent?.repository == official,
                    "official mirror was not preferred for row/action")
        try require(row.alternateSourceCount == 1 && row.remoteCandidates.count == 2,
                    "mirror row did not retain its alternate exact source candidate")

        let sameName = LibraryRepositoryRouteSearchMerger.make(
            query: "lake",
            customRoutes: [LibraryRepositoryRouteCustomInput(routeID: "custom-lake", name: "Lake Loop",
                                                              ownerMapID: "fixture-map-1")],
            installedRoutes: [],
            installedPacks: [],
            repositories: [officialInput, communityInput],
            installState: resolver(states)
        )
        try require(sameName.rows.count == 2,
                    "custom and remote rows merged solely because their names matched")
        try require(sameName.rows.contains(where: { $0.selectableRouteID == "custom-lake" }) &&
                    sameName.rows.contains(where: { $0.selectableRouteID == nil }),
                    "same-name custom/remote rows did not retain distinct selectability")
        try require(sameName.rows[0].selectableRouteID == "custom-lake",
                    "local rows did not deterministically sort before remote-only rows")
        try require(sameName.rows[0].localReference?.ownerMapID == "fixture-map-1",
                    "custom row dropped explicit owner-map presentation metadata")
    }

    private static func checkInstalledPackIdentityDerivation() throws {
        let official = try repository("Official", "https://official.example/catalog.json", official: true)
        let community = try repository("Community", "https://community.example/catalog.json")
        let pack = onlinePack(regionID: "alpha", revision: "alpha-map-1", name: "Alpha Pack")
        let indexedPack = indexPack(regionID: "alpha", revision: "alpha-map-1", name: "Alpha Pack",
                                    routes: [route("lake-loop", name: "Lake Loop")])
        let officialSnapshot = try validatedSnapshot(repositoryID: official.id, order: 0,
                                                     packs: [indexedPack], catalogPacks: [pack])
        let communitySnapshot = try validatedSnapshot(repositoryID: community.id, order: 1,
                                                      packs: [indexedPack], catalogPacks: [pack])
        let inputs = [
            readyInput(repository: official, order: 0, snapshot: officialSnapshot, catalogPacks: [pack]),
            readyInput(repository: community, order: 1, snapshot: communitySnapshot, catalogPacks: [pack]),
        ]
        var states: [String: OnlinePackInstallState] = [:]
        states[stateKey(official, pack)] = .installed
        states[stateKey(community, pack)] = .installed

        func presentation(installedPacks: [LibraryRepositoryRouteInstalledPackInput]) -> LibraryRepositoryRouteSearchPresentation {
            LibraryRepositoryRouteSearchMerger.make(query: "lake",
                                                    customRoutes: [],
                                                    installedRoutes: [],
                                                    installedPacks: installedPacks,
                                                    repositories: inputs,
                                                    installState: resolver(states))
        }

        let sourcePinned = presentation(installedPacks: [
            LibraryRepositoryRouteInstalledPackInput(regionID: "alpha",
                                                     revision: "alpha-map-1",
                                                     catalogSourceID: community.id),
        ])
        try require(sourcePinned.rows.count == 1,
                    "exact mirrored installed-pack fixture did not produce one row")
        try require(sourcePinned.rows[0].repositoryID == community.id,
                    "a recorded installed catalog source did not win exact mirror preference")
        try require(sourcePinned.rows[0].remoteCandidates.count == 2,
                    "source-pinned mirror preference discarded the alternate exact repository candidate")

        let wrongRevision = presentation(installedPacks: [
            LibraryRepositoryRouteInstalledPackInput(regionID: "alpha",
                                                     revision: "alpha-map-0",
                                                     catalogSourceID: community.id),
        ])
        try require(wrongRevision.rows.count == 1 && wrongRevision.rows[0].repositoryID == official.id,
                    "an opaque nonmatching installed revision was treated as exact installed-pack identity")
    }

    private static func checkAmbiguousUpdateRevisionsDoNotAuthorize() throws {
        let official = try repository("Official", "https://official.example/catalog.json", official: true)
        let community = try repository("Community", "https://community.example/catalog.json")
        let officialPack = onlinePack(regionID: "alpha", revision: "alpha-map-2", name: "Alpha Pack",
                                      replaces: ["alpha-map-1"])
        let communityPack = onlinePack(regionID: "alpha", revision: "alpha-map-3", name: "Alpha Pack",
                                       replaces: ["alpha-map-1"])
        let officialIndex = indexPack(regionID: "alpha", revision: "alpha-map-2", name: "Alpha Pack",
                                      routes: [route("lake-loop", name: "Lake Loop Renamed")])
        let communityIndex = indexPack(regionID: "alpha", revision: "alpha-map-3", name: "Alpha Pack",
                                       routes: [route("lake-loop", name: "Lake Loop Renamed")])
        let officialSnapshot = try validatedSnapshot(repositoryID: official.id, order: 0,
                                                     packs: [officialIndex], catalogPacks: [officialPack],
                                                     indexRevision: "official-update")
        let communitySnapshot = try validatedSnapshot(repositoryID: community.id, order: 1,
                                                      packs: [communityIndex], catalogPacks: [communityPack],
                                                      indexRevision: "community-update")
        let inputs = [
            readyInput(repository: official, order: 0, snapshot: officialSnapshot, catalogPacks: [officialPack]),
            readyInput(repository: community, order: 1, snapshot: communitySnapshot, catalogPacks: [communityPack]),
        ]
        var states: [String: OnlinePackInstallState] = [:]
        states[stateKey(official, officialPack)] = .update
        states[stateKey(community, communityPack)] = .update
        let installed = installedRoute(packRevision: "alpha-map-1")
        let presentation = LibraryRepositoryRouteSearchMerger.make(
            query: "lake",
            customRoutes: [],
            installedRoutes: [installed],
            installedPacks: [LibraryRepositoryRouteInstalledPackInput(regionID: "alpha", revision: "alpha-map-1")],
            repositories: inputs,
            installState: resolver(states)
        )

        try require(presentation.rows.count == 1,
                    "ambiguous update fixture did not collapse into the single authoritative installed row")
        let row = presentation.rows[0]
        try require(row.selectableRouteID == installed.typedID,
                    "ambiguous update metadata made the installed row unselectable")
        try require(row.installIntent == nil && row.actionState == .unavailable(.ambiguousUpdateRevisions),
                    "two different opaque replacement revisions produced an arbitrary update intent")
        try require(Set(row.remoteCandidates.map { $0.reference.packRevision }) == ["alpha-map-2", "alpha-map-3"],
                    "ambiguous update row did not preserve both exact replacement revisions")
    }

    private static func checkNoIndexGracefulBehavior() throws {
        let plain = try repository("Plain", "https://plain.example/catalog.json")
        let noIndexInput = LibraryRepositoryRouteRepositoryInput(repository: plain,
                                                                 order: 0,
                                                                 indexStatus: .noIndex,
                                                                 snapshot: nil,
                                                                 catalogPacks: [])
        let installed = installedRoute()
        let presentation = LibraryRepositoryRouteSearchMerger.make(
            query: "lake",
            customRoutes: [],
            installedRoutes: [installed],
            installedPacks: [LibraryRepositoryRouteInstalledPackInput(regionID: "alpha", revision: "alpha-map-1")],
            repositories: [noIndexInput],
            installState: resolver([:])
        )
        try require(presentation.rows.count == 1 && presentation.rows[0].selectableRouteID == installed.typedID,
                    "a no-index repository disturbed installed local route rows")
        try require(presentation.repositoryStatuses.count == 1 && presentation.repositoryStatuses[0].status == .noIndex,
                    "no-index repository status was not preserved for UI presentation")
        try require(!presentation.hasIncompleteRemoteResults,
                    "a valid repository without an index was treated as an incomplete/failed index")
    }

    private static func checkUnverifiedAndTransferActionsAreDisabled() throws {
        let official = try repository("Official", "https://official.example/catalog.json", official: true)
        let pack = onlinePack(regionID: "alpha", revision: "alpha-map-1", name: "Alpha Pack")
        let indexedPack = indexPack(regionID: "alpha", revision: "alpha-map-1", name: "Alpha Pack",
                                    routes: [route("lake-loop", name: "Lake Loop")])
        let snapshot = try validatedSnapshot(repositoryID: official.id, order: 0,
                                             packs: [indexedPack], catalogPacks: [pack])
        let unverifiedInput = readyInput(repository: official, order: 0, snapshot: snapshot,
                                         catalogPacks: [pack], availabilityVerified: false)
        let states = [stateKey(official, pack): OnlinePackInstallState.download]
        let unverified = LibraryRepositoryRouteSearchMerger.make(
            query: "lake", customRoutes: [], installedRoutes: [], installedPacks: [],
            repositories: [unverifiedInput], installState: resolver(states)
        )
        let unverifiedRow = unverified.rows[0]
        try require(unverifiedRow.installIntent?.kind == .install,
                    "cached row did not retain exact install intent metadata")
        try require(unverifiedRow.actionState == .unavailable(.availabilityUnverified) &&
                    !unverifiedRow.isInstallActionable && !unverifiedRow.isSelectableRoute,
                    "cached/unverified install action was incorrectly enabled")

        let verifiedInput = readyInput(repository: official, order: 0, snapshot: snapshot,
                                       catalogPacks: [pack], availabilityVerified: true)
        let active = LibraryRepositoryRouteSearchMerger.make(
            query: "lake", customRoutes: [], installedRoutes: [], installedPacks: [],
            repositories: [verifiedInput], installState: resolver(states),
            transferStatus: { _, _ in .active(progress: 0.4) }
        )
        try require(active.rows[0].actionState == .unavailable(.transferInProgress) &&
                    active.rows[0].badges.contains(.transferInProgress),
                    "active transfer did not disable duplicate install action")
    }

    private static func checkRemovedInferenceOnlyWhenIndexed() throws {
        let official = try repository("Official", "https://official.example/catalog.json", official: true)
        let latestPack = onlinePack(regionID: "alpha", revision: "alpha-map-2", name: "Alpha Pack",
                                    replaces: ["alpha-map-1"])
        let emptyLatestSection = indexPack(regionID: "alpha", revision: "alpha-map-2", name: "Alpha Pack", routes: [])
        let indexedSnapshot = try validatedSnapshot(repositoryID: official.id, order: 0,
                                                    packs: [emptyLatestSection], catalogPacks: [latestPack],
                                                    indexRevision: "empty-latest")
        let indexedInput = readyInput(repository: official, order: 0, snapshot: indexedSnapshot,
                                      catalogPacks: [latestPack])
        let installed = installedRoute(routeID: "removed-route", name: "Removed Route")
        let installedPacks = [LibraryRepositoryRouteInstalledPackInput(regionID: "alpha", revision: "alpha-map-1")]
        let indexedPresentation = LibraryRepositoryRouteSearchMerger.make(
            query: "removed", customRoutes: [], installedRoutes: [installed], installedPacks: installedPacks,
            repositories: [indexedInput], installState: resolver([:])
        )
        try require(indexedPresentation.rows.count == 1 &&
                    indexedPresentation.rows[0].isSelectableRoute &&
                    indexedPresentation.rows[0].badges.contains(.removedInLatestUpdate),
                    "validated indexed empty latest section did not mark the local row removed in latest update")

        let unindexedSnapshot = try validatedSnapshot(repositoryID: official.id, order: 0,
                                                      packs: [], catalogPacks: [latestPack], indexRevision: "no-section")
        let unindexedInput = readyInput(repository: official, order: 0, snapshot: unindexedSnapshot,
                                        catalogPacks: [latestPack])
        let unindexedPresentation = LibraryRepositoryRouteSearchMerger.make(
            query: "removed", customRoutes: [], installedRoutes: [installed], installedPacks: installedPacks,
            repositories: [unindexedInput], installState: resolver([:])
        )
        try require(unindexedPresentation.rows.count == 1 &&
                    !unindexedPresentation.rows[0].badges.contains(.removedInLatestUpdate),
                    "missing/unindexed pack section made an unsupported removal claim")
    }

    private static func checkShortQueryRemoteGating() throws {
        let official = try repository("Official", "https://official.example/catalog.json", official: true)
        let pack = onlinePack(regionID: "alpha", revision: "alpha-map-1", name: "Alpha Pack")
        let indexedPack = indexPack(regionID: "alpha", revision: "alpha-map-1", name: "Alpha Pack",
                                    routes: [route("lake-loop", name: "Lake Loop")])
        let snapshot = try validatedSnapshot(repositoryID: official.id, order: 0,
                                             packs: [indexedPack], catalogPacks: [pack])
        let input = readyInput(repository: official, order: 0, snapshot: snapshot, catalogPacks: [pack])
        let states = [stateKey(official, pack): OnlinePackInstallState.download]
        let short = LibraryRepositoryRouteSearchMerger.make(
            query: " l ", customRoutes: [], installedRoutes: [], installedPacks: [],
            repositories: [input], installState: resolver(states)
        )
        try require(short.rows.isEmpty && short.remoteRowsSuppressedForShortQuery,
                    "one-character global query exposed remote repository rows")
        let longEnough = LibraryRepositoryRouteSearchMerger.make(
            query: "la", customRoutes: [], installedRoutes: [], installedPacks: [],
            repositories: [input], installState: resolver(states)
        )
        try require(longEnough.rows.count == 1 && !longEnough.rows[0].isSelectableRoute,
                    "two-character query did not expose the remote metadata row as nonselectable")
        let empty = LibraryRepositoryRouteSearchMerger.make(
            query: "", customRoutes: [], installedRoutes: [], installedPacks: [],
            repositories: [input], installState: resolver(states)
        )
        try require(empty.rows.isEmpty,
                    "empty global query exposed remote rows without the explicit picker option")
    }

    @MainActor
    private static func checkRepositoryStoreNoIndexIntegration() async throws {
        let plain = try repository("Plain", "https://plain.example/catalog.json")
        let catalogData = Data(#"{"schemaVersion":1,"packs":[]}"#.utf8)
        let cacheRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("trailmap-library-route-search-noindex-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cacheRoot) }
        let store = RepositoryRouteSearchStore(cache: RepositoryRouteSearchCache(rootDirectory: cacheRoot),
                                               transport: NeverArtifactTransport())
        await store.refresh(repositoryID: plain.id, repositoryOrder: 0, catalogData: catalogData)
        try require(store.statuses[plain.id] == .noIndex,
                    "an empty valid catalog without routesIndex did not become a graceful no-index status")
        try require(store.snapshots[plain.id] == nil,
                    "a no-index repository unexpectedly retained a route snapshot")

        let catalog = try OnlineRegionPackCatalog.decode(catalogData)
        let inputs = LibraryRepositoryRouteSearchMerger.repositoryInputs(
            repositories: [plain],
            catalogResults: [plain.id: .success(catalog)],
            catalogDataByRepositoryID: [plain.id: catalogData],
            routeSearchStore: store
        )
        try require(inputs.count == 1 && inputs[0].indexStatus == .noIndex && inputs[0].snapshot == nil,
                    "the adapter did not project no-index state without rows or failure")
        try require(inputs[0].availabilityVerified,
                    "successfully decoded exact no-index catalog bytes were not treated as verified")
    }

    @MainActor
    private static func checkInstallIntentPerformerForwardsVerbatim() throws {
        OfflinePackStore.resetStartDownloadCalls()
        let official = try repository("Official", "https://official.example/catalog.json", official: true)
        let pack = onlinePack(regionID: "alpha", revision: "alpha-map-1", name: "Alpha Pack")
        let intent = LibraryRepositoryRouteInstallIntent(kind: .install,
                                                         repository: official,
                                                         pack: pack,
                                                         installedRevision: nil)
        LibraryRepositoryRouteInstallIntentPerformer.perform(intent, using: OfflinePackStore())
        try require(OfflinePackStore.startDownloadCalls.count == 1,
                    "the install-intent performer did not invoke the host startDownload seam exactly once")
        try require(OfflinePackStore.startDownloadCalls.first?.pack == pack &&
                    OfflinePackStore.startDownloadCalls.first?.repository == official,
                    "the install-intent performer did not forward the exact pack and repository verbatim")
        OfflinePackStore.resetStartDownloadCalls()
    }

    private static func checkGlobalBudgetSuppressesOnlyOverBudgetRepository() throws {
        let firstRepository = try repository("First", "https://first.example/catalog.json", official: true)
        let secondRepository = try repository("Second", "https://second.example/catalog.json")
        let firstPack = onlinePack(regionID: "alpha", revision: "alpha-map-1", name: "Alpha Pack")
        let secondPack = onlinePack(regionID: "beta", revision: "beta-map-1", name: "Beta Pack")
        let firstIndex = indexPack(regionID: "alpha", revision: "alpha-map-1", name: "Alpha Pack",
                                   routes: [route("budget-alpha", name: "Budget Alpha")])
        let secondIndex = indexPack(regionID: "beta", revision: "beta-map-1", name: "Beta Pack",
                                    routes: [route("budget-beta", name: "Budget Beta")])
        let firstSnapshot = snapshot(try validatedSnapshot(repositoryID: firstRepository.id, order: 0,
                                                           packs: [firstIndex], catalogPacks: [firstPack],
                                                           indexRevision: "budget-first"),
                                     decompressedBytes: 20 * 1_048_576)
        let secondSnapshot = snapshot(try validatedSnapshot(repositoryID: secondRepository.id, order: 1,
                                                            packs: [secondIndex], catalogPacks: [secondPack],
                                                            indexRevision: "budget-second"),
                                      decompressedBytes: 5 * 1_048_576)
        var states: [String: OnlinePackInstallState] = [:]
        states[stateKey(firstRepository, firstPack)] = .download
        states[stateKey(secondRepository, secondPack)] = .download

        func makePresentation(firstOrder: Int, secondOrder: Int) -> LibraryRepositoryRouteSearchPresentation {
            let firstInput = readyInput(repository: firstRepository, order: firstOrder,
                                        snapshot: firstSnapshot, catalogPacks: [firstPack])
            let secondInput = readyInput(repository: secondRepository, order: secondOrder,
                                         snapshot: secondSnapshot, catalogPacks: [secondPack])
            // Deliberately pass the inputs opposite their configured order. The
            // merger, not array completion order, owns deterministic admission.
            return LibraryRepositoryRouteSearchMerger.make(
                query: "budget", customRoutes: [], installedRoutes: [], installedPacks: [],
                repositories: [secondInput, firstInput], installState: resolver(states)
            )
        }

        let firstPreferred = makePresentation(firstOrder: 0, secondOrder: 1)
        try require(firstPreferred.rows.count == 1 && firstPreferred.rows[0].repositoryID == firstRepository.id,
                    "the in-budget first repository row was not retained")
        try require(firstPreferred.rows.allSatisfy { $0.repositoryID != secondRepository.id },
                    "the over-budget second repository still projected remote rows")
        try require(firstPreferred.hasIncompleteRemoteResults,
                    "over-budget suppression did not expose an incomplete-results state")
        guard case .overBudget = firstPreferred.repositoryStatuses.first(where: {
            $0.repository.id == secondRepository.id
        })?.status else {
            throw Failure("over-budget repository status was not preserved deterministically")
        }

        let secondPreferred = makePresentation(firstOrder: 1, secondOrder: 0)
        try require(secondPreferred.rows.count == 1 && secondPreferred.rows[0].repositoryID == secondRepository.id,
                    "budget admission did not follow the current configured repository order")
        try require(secondPreferred.rows.allSatisfy { $0.repositoryID != firstRepository.id },
                    "reordered over-budget repository still projected remote rows")
    }
}
