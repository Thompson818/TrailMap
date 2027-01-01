import Foundation
#if canImport(Combine)
import Combine
#endif

/// Query/display options for the Library-wide route search merger.
///
/// Remote repository rows are intentionally withheld from very short global
/// queries. Local rows are never gated because they are already on device.
struct LibraryRepositoryRouteSearchOptions: Equatable {
    var minimumRemoteQueryLength: Int = 2
    var includeRemoteRowsWhenQueryIsEmpty: Bool = false

    init(minimumRemoteQueryLength: Int = 2,
         includeRemoteRowsWhenQueryIsEmpty: Bool = false) {
        self.minimumRemoteQueryLength = max(0, minimumRemoteQueryLength)
        self.includeRemoteRowsWhenQueryIsEmpty = includeRemoteRowsWhenQueryIsEmpty
    }
}

/// Portable custom-route input. The UI adapter owns translation from
/// `TrailRoute`; this merger does not perform file IO or inspect geometry.
struct LibraryRepositoryRouteCustomInput: Equatable {
    let routeID: String
    let name: String
    var normalizedName: String? = nil
    var distanceMeters: Double? = nil
    var gainMeters: Double? = nil
    var ownerMapID: String? = nil

    init(routeID: String, name: String,
         normalizedName: String? = nil,
         distanceMeters: Double? = nil,
         gainMeters: Double? = nil,
         ownerMapID: String? = nil) {
        self.routeID = routeID
        self.name = name
        self.normalizedName = normalizedName
        self.distanceMeters = distanceMeters
        self.gainMeters = gainMeters
        self.ownerMapID = ownerMapID
    }
}

/// Portable installed-included route input. `packRevision` is the exact
/// effective installed pack revision that supplied the local SQLite row, not
/// the latest advertised revision. `typedID` remains the only selectable route
/// reference produced by this merger.
struct LibraryRepositoryRouteInstalledInput: Equatable {
    let typedID: String
    let regionID: String
    let routeID: String
    let packRevision: String
    let routeCatalogRevision: String?
    let name: String
    let normalizedName: String
    let distanceMeters: Double
    let gainMeters: Double

    init(typedID: String,
         regionID: String,
         routeID: String,
         packRevision: String,
         routeCatalogRevision: String? = nil,
         name: String,
         normalizedName: String,
         distanceMeters: Double,
         gainMeters: Double) {
        self.typedID = typedID
        self.regionID = regionID
        self.routeID = routeID
        self.packRevision = packRevision
        self.routeCatalogRevision = routeCatalogRevision
        self.name = name
        self.normalizedName = normalizedName
        self.distanceMeters = distanceMeters
        self.gainMeters = gainMeters
    }
}

/// Effective pack bytes available locally, including bundled registry-backed
/// packs. This input is needed for update-added routes: a route can be absent
/// from the installed SQLite while its containing pack is updateable.
struct LibraryRepositoryRouteInstalledPackInput: Equatable {
    let regionID: String
    let revision: String
    let catalogSourceID: String?

    init(regionID: String, revision: String, catalogSourceID: String? = nil) {
        self.regionID = regionID
        self.revision = revision
        self.catalogSourceID = catalogSourceID
    }
}

/// One repository's already validated route-index state plus the exact catalog
/// pack rows decoded by the existing online-catalog layer. The artifact is not
/// install authority; `catalogPacks` are the only rows that may be placed in an
/// install/update intent, and their state must still come from
/// `OfflinePackStore.catalogState` through the resolver passed to `make`.
struct LibraryRepositoryRouteRepositoryInput: Equatable {
    let repository: MapRepository
    let order: Int
    let indexStatus: RepositoryRouteIndexRepositoryStatus
    let snapshot: RepositoryRouteSearchSnapshot?
    let catalogPacks: [OnlineRegionPack]
    /// False means the rows came from a stale/offline cache or the catalog has
    /// not just been revalidated. Intent metadata may be shown for continuity,
    /// but the action state is disabled rather than authorizing a download.
    let availabilityVerified: Bool

    init(repository: MapRepository,
         order: Int,
         indexStatus: RepositoryRouteIndexRepositoryStatus,
         snapshot: RepositoryRouteSearchSnapshot?,
         catalogPacks: [OnlineRegionPack],
         availabilityVerified: Bool = true) {
        self.repository = repository
        self.order = order
        self.indexStatus = indexStatus
        self.snapshot = snapshot
        self.catalogPacks = catalogPacks
        self.availabilityVerified = availabilityVerified
    }

    var consumableSnapshot: RepositoryRouteSearchSnapshot? {
        guard case .ready = indexStatus else { return nil }
        return snapshot
    }
}

/// Transfer overlay supplied by the adapter from `OfflinePackStore.transfers`.
/// It is presentation state only; cancellation/retry remain owned by the pack
/// store UI and transfer ledger.
enum LibraryRepositoryRouteTransferStatus: Equatable {
    case active(progress: Double?)
    case failed(String)
}

/// Exact, source-aware pack download/update intent. This object is data only:
/// creating, displaying, or copying it never starts network IO. The only
/// production executor is the conditional performer at the bottom of this
/// file, which forwards verbatim to `OfflinePackStore.startDownload(_:from:)`.
struct LibraryRepositoryRouteInstallIntent: Equatable, Identifiable {
    enum Kind: String, Equatable {
        case install
        case update
    }

    let kind: Kind
    let repository: MapRepository
    let pack: OnlineRegionPack
    let installedRevision: String?

    var id: String {
        "\(kind.rawValue)\u{0}\(repository.id)\u{0}\(pack.regionID)\u{0}\(pack.revision)"
    }

    var exactPackRevision: String { pack.revision }
}

enum LibraryRepositoryRoutePackActionState: Equatable {
    enum UnavailableReason: Equatable {
        case availabilityUnverified
        case transferInProgress
        case transferFailed(String)
        case differentRevisionInstalled(String?)
        case catalogEntryMissing
        case installedPackMissingLocalRoute
        case ambiguousUpdateRevisions
    }

    case none
    case installAvailable
    case updateAvailable
    case unavailable(UnavailableReason)

    var isActionable: Bool {
        switch self {
        case .installAvailable, .updateAvailable: return true
        case .none, .unavailable: return false
        }
    }
}

enum LibraryRepositoryRouteBadge: String, Equatable, Comparable {
    case updateAvailable
    case removedInLatestUpdate
    case indexMetadataMismatch
    case cachedAvailabilityUnverified
    case alternateSources
    case differentRevisionInstalled
    case transferInProgress
    case transferFailed

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

struct LibraryRepositoryRouteLocalReference: Equatable {
    enum Kind: String, Equatable {
        case custom
        case installedIncluded
    }

    let kind: Kind
    let selectableID: String
    let regionID: String?
    let routeID: String?
    /// Explicitly linked custom-route owner when already known in memory. This
    /// is presentation/scoping metadata only; resolving ownership for opening a
    /// map remains owned by `MapLibrary.ownership(for:)`.
    let ownerMapID: String?
    let packRevision: String?
    let routeCatalogRevision: String?
}

/// One deterministic presentation row. `remoteCandidates` retain exact
/// repository/pack revision identity even when a row has a preferred source;
/// alternate candidates are never discarded or mutated. A remote-only row has
/// a nil `selectableRouteID`, making it impossible to use as `activeRouteID`.
struct LibraryRepositoryRouteSearchRow: Equatable, Identifiable {
    enum Source: Equatable {
        case custom(routeID: String)
        case installedIncluded(typedID: String, regionID: String, packRevision: String, routeID: String)
        case remote(reference: RepositoryRouteSearchRouteReference)
    }

    let id: String
    let source: Source
    let localReference: LibraryRepositoryRouteLocalReference?
    let preferredRemote: RepositoryRouteSearchRemoteCandidate?
    let remoteCandidates: [RepositoryRouteSearchRemoteCandidate]
    let alternateSourceCount: Int
    let name: String
    let normalizedName: String
    let distanceMeters: Double?
    let gainMeters: Double?
    let packName: String?
    let repositoryName: String?
    let repositoryID: String?
    /// Exact installed pack revision for a local included row. This remains
    /// populated even when a newer remote revision is attached as update metadata.
    let installedPackRevision: String?
    /// Exact advertised pack revision of `preferredRemote`, when present.
    let remotePackRevision: String?
    let routeCatalogRevision: String?
    let selectableRouteID: String?
    let installIntent: LibraryRepositoryRouteInstallIntent?
    let actionState: LibraryRepositoryRoutePackActionState
    let badges: [LibraryRepositoryRouteBadge]

    var isSelectableRoute: Bool { selectableRouteID != nil }
    var isInstallActionable: Bool { installIntent != nil && actionState.isActionable }
}

struct LibraryRepositoryRouteStatusRow: Equatable, Identifiable {
    let repository: MapRepository
    let order: Int
    let status: RepositoryRouteIndexRepositoryStatus

    var id: String { "\(order)\u{0}\(repository.id)" }
}

struct LibraryRepositoryRouteSearchPresentation: Equatable {
    let rows: [LibraryRepositoryRouteSearchRow]
    let repositoryStatuses: [LibraryRepositoryRouteStatusRow]
    let normalizedQuery: String
    let remoteRowsSuppressedForShortQuery: Bool
    let hasIncompleteRemoteResults: Bool
}

/// Pure local+remote merger for Library route search. It consumes validated
/// route-index snapshots and exact catalog rows; it does not fetch, decode,
/// validate, install, or authorize anything itself. The two injected closures
/// are the integration seam for the existing pack policy:
///
/// - `installState` must be `OfflinePackStore.catalogState(for:from:)`
/// - the conditional performer must be `OfflinePackStore.startDownload(_:from:)`
///
/// Keeping those dependencies as small seams makes the complete merge/action
/// mapping testable on Windows without duplicating install policy.
enum LibraryRepositoryRouteSearchMerger {
    typealias InstallStateResolver = (OnlineRegionPack, MapRepository) -> OnlinePackInstallState
    typealias TransferStatusResolver = (OnlineRegionPack, MapRepository) -> LibraryRepositoryRouteTransferStatus?

    private struct RemoteContext: Equatable {
        let candidate: RepositoryRouteSearchRemoteCandidate
        let repositoryInput: LibraryRepositoryRouteRepositoryInput
        let pack: OnlineRegionPack?
        let installState: OnlinePackInstallState?
        let transferStatus: LibraryRepositoryRouteTransferStatus?
    }

    private struct RouteNaturalKey: Hashable {
        let regionID: String
        let routeID: String

        func matches(_ reference: RepositoryRouteSearchRouteReference) -> Bool {
            reference.regionID == regionID && reference.routeID == routeID
        }
    }

    static func make(
        query: String,
        customRoutes: [LibraryRepositoryRouteCustomInput],
        installedRoutes: [LibraryRepositoryRouteInstalledInput],
        installedPacks: [LibraryRepositoryRouteInstalledPackInput],
        repositories: [LibraryRepositoryRouteRepositoryInput],
        options: LibraryRepositoryRouteSearchOptions = LibraryRepositoryRouteSearchOptions(),
        installState: InstallStateResolver,
        transferStatus: TransferStatusResolver = { _, _ in nil }
    ) -> LibraryRepositoryRouteSearchPresentation {
        let normalizedQuery = RepositoryRouteSearchMerge.normalizedSearchText(query)
        let queryLength = normalizedQuery.filter { !$0.isWhitespace }.count
        let remoteAllowed = !normalizedQuery.isEmpty &&
            (queryLength >= options.minimumRemoteQueryLength || options.minimumRemoteQueryLength == 0)
        let includeEmptyRemote = normalizedQuery.isEmpty && options.includeRemoteRowsWhenQueryIsEmpty
        let suppressRemoteForQuery = !remoteAllowed && !includeEmptyRemote

        let sortedRepositories = repositories.sorted { lhs, rhs in
            if lhs.order != rhs.order { return lhs.order < rhs.order }
            return lhs.repository.id < rhs.repository.id
        }
        let installedPackIdentities = exactInstalledPackIdentities(installedPacks: installedPacks,
                                                                   repositories: sortedRepositories)
        let overBudgetRepositoryIDs = overBudgetRepositoryIDs(for: sortedRepositories)
        var contexts: [RepositoryRouteSearchRouteReference: RemoteContext] = [:]
        for repositoryInput in sortedRepositories {
            guard let snapshot = repositoryInput.consumableSnapshot,
                  !overBudgetRepositoryIDs.contains(repositoryInput.repository.id) else { continue }
            for projectedCandidate in RepositoryRouteSearchMerge.candidates(
                for: snapshot,
                repositoryName: repositoryInput.repository.name,
                repositoryIsOfficial: repositoryInput.repository.isOfficial
            ) {
                let candidate = candidate(projectedCandidate, withRepositoryOrder: repositoryInput.order)
                let pack = exactPack(for: candidate, in: repositoryInput)
                let state = pack.map { installState($0, repositoryInput.repository) }
                let transfer = pack.map { transferStatus($0, repositoryInput.repository) } ?? nil
                contexts[candidate.reference] = RemoteContext(candidate: candidate,
                                                              repositoryInput: repositoryInput,
                                                              pack: pack,
                                                              installState: state,
                                                              transferStatus: transfer)
            }
        }

        var consumedRemoteReferences = Set<RepositoryRouteSearchRouteReference>()
        var rows: [LibraryRepositoryRouteSearchRow] = []

        for installed in deterministicInstalledInputs(installedRoutes) {
            let naturalKey = RouteNaturalKey(regionID: installed.regionID, routeID: installed.routeID)
            let matching = contexts.values
                .filter { naturalKey.matches($0.candidate.reference) }
                .sorted { lhs, rhs in
                    candidateContext(lhs, isBefore: rhs, installedPacks: installedPackIdentities)
                }
            matching.forEach { consumedRemoteReferences.insert($0.candidate.reference) }
            let row = installedRow(for: installed,
                                   matchingRemoteContexts: matching,
                                   repositories: sortedRepositories,
                                   installedPacks: installedPacks,
                                   installedPackIdentities: installedPackIdentities,
                                   overBudgetRepositoryIDs: overBudgetRepositoryIDs)
            if normalizedQuery.isEmpty || rowMatches(row, normalizedQuery: normalizedQuery) {
                rows.append(row)
            }
        }

        for custom in deterministicCustomInputs(customRoutes) {
            guard normalizedQuery.isEmpty || customMatches(custom, normalizedQuery: normalizedQuery) else { continue }
            rows.append(customRow(for: custom))
        }

        if !suppressRemoteForQuery {
            var remainingGroups: [RepositoryRouteSearchMirrorKey: [RemoteContext]] = [:]
            for context in contexts.values where !consumedRemoteReferences.contains(context.candidate.reference) {
                guard includeEmptyRemote || RepositoryRouteSearchMerge.matches(context.candidate,
                                                                               normalizedQuery: normalizedQuery) else { continue }
                remainingGroups[context.candidate.mirrorKey, default: []].append(context)
            }
            for key in remainingGroups.keys.sorted() {
                let group = (remainingGroups[key] ?? []).sorted { lhs, rhs in
                    candidateContext(lhs, isBefore: rhs, installedPacks: installedPackIdentities)
                }
                if let row = remoteRow(for: group,
                                       installedPacks: installedPacks,
                                       installedPackIdentities: installedPackIdentities) {
                    rows.append(row)
                }
            }
        }

        rows.sort { lhs, rhs in row(lhs, isBefore: rhs) }
        let statusRows = sortedRepositories.map { repositoryInput in
            let status: RepositoryRouteIndexRepositoryStatus
            if overBudgetRepositoryIDs.contains(repositoryInput.repository.id) {
                status = .overBudget("projected route metadata exceeds the shared search budget")
            } else {
                status = repositoryInput.indexStatus
            }
            return LibraryRepositoryRouteStatusRow(repository: repositoryInput.repository,
                                                   order: repositoryInput.order,
                                                   status: status)
        }
        return LibraryRepositoryRouteSearchPresentation(
            rows: rows,
            repositoryStatuses: statusRows,
            normalizedQuery: normalizedQuery,
            remoteRowsSuppressedForShortQuery: suppressRemoteForQuery,
            hasIncompleteRemoteResults: statusRows.contains { statusRow in
                switch statusRow.status {
                case .notRefreshed, .checking, .unsupported, .invalid, .unavailable, .overBudget:
                    return true
                case .noIndex, .ready:
                    return false
                }
            }
        )
    }

    // MARK: - Input ordering and identity

    private static func deterministicCustomInputs(_ input: [LibraryRepositoryRouteCustomInput]) -> [LibraryRepositoryRouteCustomInput] {
        var seen = Set<String>()
        return input.sorted { lhs, rhs in
            let leftName = sortName(lhs.normalizedName ?? lhs.name)
            let rightName = sortName(rhs.normalizedName ?? rhs.name)
            if leftName != rightName { return leftName < rightName }
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            return lhs.routeID < rhs.routeID
        }.filter { seen.insert($0.routeID).inserted }
    }

    private static func deterministicInstalledInputs(_ input: [LibraryRepositoryRouteInstalledInput]) -> [LibraryRepositoryRouteInstalledInput] {
        var seen = Set<String>()
        return input.sorted { lhs, rhs in
            let leftName = sortName(lhs.normalizedName)
            let rightName = sortName(rhs.normalizedName)
            if leftName != rightName { return leftName < rightName }
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            if lhs.regionID != rhs.regionID { return lhs.regionID < rhs.regionID }
            if lhs.packRevision != rhs.packRevision { return lhs.packRevision < rhs.packRevision }
            return lhs.routeID < rhs.routeID
        }.filter { seen.insert($0.typedID).inserted }
    }

    private static func exactInstalledPackIdentities(
        installedPacks: [LibraryRepositoryRouteInstalledPackInput],
        repositories: [LibraryRepositoryRouteRepositoryInput]
    ) -> Set<RepositoryRouteSearchPackIdentity> {
        // A recorded catalog source binds the installed bytes to exactly that
        // repository. Source-less bundled, legacy, or manually imported bytes
        // have no repository identity to widen; they never make an arbitrary
        // mirror the "installed source". In every case the opaque revision must
        // still match exactly.
        var identities = Set<RepositoryRouteSearchPackIdentity>()
        for pack in installedPacks {
            guard let catalogSourceID = pack.catalogSourceID,
                  repositories.contains(where: { $0.repository.id == catalogSourceID }) else { continue }
            identities.insert(RepositoryRouteSearchPackIdentity(repositoryID: catalogSourceID,
                                                                regionID: pack.regionID,
                                                                packRevision: pack.revision))
        }
        return identities
    }

    /// Apply the existing shared projection budget using the *current*
    /// configured repository order. Snapshots remember the order used at refresh
    /// time; copying that small value here prevents a repository reorder from
    /// making budget admission depend on stale network completion state.
    private static func overBudgetRepositoryIDs(
        for repositories: [LibraryRepositoryRouteRepositoryInput]
    ) -> Set<String> {
        let snapshots = repositories.compactMap { input -> RepositoryRouteSearchSnapshot? in
            guard let snapshot = input.consumableSnapshot else { return nil }
            guard snapshot.repositoryOrder != input.order else { return snapshot }
            return RepositoryRouteSearchSnapshot(repositoryID: snapshot.repositoryID,
                                                 repositoryOrder: input.order,
                                                 catalogSha256: snapshot.catalogSha256,
                                                 validatedArtifact: snapshot.validatedArtifact)
        }
        return RepositoryRouteSearchBudget.overBudgetRepositoryIDs(snapshots: snapshots)
    }

    private static func exactPack(for candidate: RepositoryRouteSearchRemoteCandidate,
                                  in repositoryInput: LibraryRepositoryRouteRepositoryInput) -> OnlineRegionPack? {
        repositoryInput.catalogPacks.first {
            $0.regionID == candidate.reference.regionID && $0.revision == candidate.reference.packRevision
        }
    }

    /// Repository ordering is a property of the current configured repository
    /// list, not immutable artifact content. Snapshots can therefore be reused
    /// in tests/reordering without changing the deterministic preference rule.
    private static func candidate(_ candidate: RepositoryRouteSearchRemoteCandidate,
                                  withRepositoryOrder order: Int) -> RepositoryRouteSearchRemoteCandidate {
        guard candidate.repositoryOrder != order else { return candidate }
        return RepositoryRouteSearchRemoteCandidate(reference: candidate.reference,
                                                    repositoryName: candidate.repositoryName,
                                                    repositoryIsOfficial: candidate.repositoryIsOfficial,
                                                    repositoryOrder: order,
                                                    packName: candidate.packName,
                                                    routeCatalogRevision: candidate.routeCatalogRevision,
                                                    name: candidate.name,
                                                    normalizedName: candidate.normalizedName,
                                                    aliases: candidate.aliases,
                                                    area: candidate.area,
                                                    startName: candidate.startName,
                                                    endName: candidate.endName,
                                                    distanceMeters: candidate.distanceMeters,
                                                    gainMeters: candidate.gainMeters)
    }

    private static func sortName(_ value: String) -> String {
        RepositoryRouteSearchMerge.normalizedSearchText(value)
    }

    // MARK: - Row construction

    private static func customRow(for input: LibraryRepositoryRouteCustomInput) -> LibraryRepositoryRouteSearchRow {
        let normalized = input.normalizedName.map(sortName) ?? sortName(input.name)
        let local = LibraryRepositoryRouteLocalReference(kind: .custom,
                                                         selectableID: input.routeID,
                                                         regionID: nil,
                                                         routeID: input.routeID,
                                                         ownerMapID: input.ownerMapID,
                                                         packRevision: nil,
                                                         routeCatalogRevision: nil)
        return LibraryRepositoryRouteSearchRow(
            id: "custom\u{0}\(input.routeID)",
            source: .custom(routeID: input.routeID),
            localReference: local,
            preferredRemote: nil,
            remoteCandidates: [],
            alternateSourceCount: 0,
            name: input.name,
            normalizedName: normalized,
            distanceMeters: input.distanceMeters,
            gainMeters: input.gainMeters,
            packName: nil,
            repositoryName: nil,
            repositoryID: nil,
            installedPackRevision: nil,
            remotePackRevision: nil,
            routeCatalogRevision: nil,
            selectableRouteID: input.routeID,
            installIntent: nil,
            actionState: .none,
            badges: []
        )
    }

    private static func installedRow(
        for input: LibraryRepositoryRouteInstalledInput,
        matchingRemoteContexts: [RemoteContext],
        repositories: [LibraryRepositoryRouteRepositoryInput],
        installedPacks: [LibraryRepositoryRouteInstalledPackInput],
        installedPackIdentities: Set<RepositoryRouteSearchPackIdentity>,
        overBudgetRepositoryIDs: Set<String>
    ) -> LibraryRepositoryRouteSearchRow {
        let updateContexts = matchingRemoteContexts.filter { $0.installState == .update }
        let orderedUpdateContexts = updateContexts.sorted { lhs, rhs in
            candidateContext(lhs, isBefore: rhs, installedPacks: installedPackIdentities)
        }
        let distinctUpdateRevisions = Set(updateContexts.map { $0.candidate.reference.packRevision })
        // Opaque revisions are never ranked as newer or older. One exact
        // replacement revision may produce an intent, even when mirrored by
        // several repositories; two different replacement revisions are an
        // ambiguous publisher state and must not become an arbitrary install.
        let preferredUpdate = distinctUpdateRevisions.count == 1 ? orderedUpdateContexts.first : nil
        let primaryRemote = orderedUpdateContexts.first?.candidate ?? matchingRemoteContexts.first?.candidate
        let distinctRemoteCount = distinctRepositorySourceCount(matchingRemoteContexts)

        var badges = removalBadges(for: input,
                                   repositories: repositories,
                                   overBudgetRepositoryIDs: overBudgetRepositoryIDs)
        var actionState: LibraryRepositoryRoutePackActionState = .none
        var intent: LibraryRepositoryRouteInstallIntent?

        if let preferredUpdate {
            intent = makeIntent(kind: .update,
                                context: preferredUpdate,
                                installedPacks: installedPacks)
            actionState = packActionState(for: preferredUpdate, baseState: .updateAvailable)
            badges.append(.updateAvailable)
            badges.append(contentsOf: actionBadges(for: actionState))
        } else if !updateContexts.isEmpty {
            actionState = .unavailable(.ambiguousUpdateRevisions)
            badges.append(.updateAvailable)
        } else if matchingRemoteContexts.contains(where: { $0.installState == .differentRevision }) {
            let effectiveRevision = installedPacks.first { $0.regionID == input.regionID }?.revision
            actionState = .unavailable(.differentRevisionInstalled(effectiveRevision))
            badges.append(.differentRevisionInstalled)
        }

        if distinctRemoteCount > 1 { badges.append(.alternateSources) }

        let local = LibraryRepositoryRouteLocalReference(kind: .installedIncluded,
                                                         selectableID: input.typedID,
                                                         regionID: input.regionID,
                                                         routeID: input.routeID,
                                                         ownerMapID: nil,
                                                         packRevision: input.packRevision,
                                                         routeCatalogRevision: input.routeCatalogRevision)
        return LibraryRepositoryRouteSearchRow(
            id: "installed\u{0}\(input.regionID)\u{0}\(input.packRevision)\u{0}\(input.routeID)",
            source: .installedIncluded(typedID: input.typedID,
                                       regionID: input.regionID,
                                       packRevision: input.packRevision,
                                       routeID: input.routeID),
            localReference: local,
            preferredRemote: primaryRemote,
            remoteCandidates: matchingRemoteContexts.map(\.candidate),
            alternateSourceCount: max(0, distinctRemoteCount - 1),
            name: input.name,
            normalizedName: sortName(input.normalizedName),
            distanceMeters: input.distanceMeters,
            gainMeters: input.gainMeters,
            packName: primaryRemote?.packName,
            repositoryName: primaryRemote?.repositoryName,
            repositoryID: primaryRemote?.reference.repositoryID,
            installedPackRevision: input.packRevision,
            remotePackRevision: primaryRemote?.reference.packRevision,
            routeCatalogRevision: primaryRemote?.routeCatalogRevision ?? input.routeCatalogRevision,
            selectableRouteID: input.typedID,
            installIntent: intent,
            actionState: actionState,
            badges: uniqueSortedBadges(badges)
        )
    }

    private static func remoteRow(
        for group: [RemoteContext],
        installedPacks: [LibraryRepositoryRouteInstalledPackInput],
        installedPackIdentities: Set<RepositoryRouteSearchPackIdentity>
    ) -> LibraryRepositoryRouteSearchRow? {
        guard let primaryContext = group.first else { return nil }
        let sortedGroup = group.sorted { lhs, rhs in
            candidateContext(lhs, isBefore: rhs, installedPacks: installedPackIdentities)
        }
        let chosen = sortedGroup.first ?? primaryContext
        var badges: [LibraryRepositoryRouteBadge] = []
        var intent: LibraryRepositoryRouteInstallIntent?
        var actionState: LibraryRepositoryRoutePackActionState

        guard let pack = chosen.pack, let state = chosen.installState else {
            actionState = .unavailable(.catalogEntryMissing)
            return finishRemoteRow(group: sortedGroup,
                                   chosen: chosen,
                                   intent: nil,
                                   actionState: actionState,
                                   badges: badges)
        }

        switch state {
        case .download:
            intent = makeIntent(kind: .install, context: chosen, installedPacks: installedPacks)
            actionState = packActionState(for: chosen, baseState: .installAvailable)
        case .update:
            intent = makeIntent(kind: .update, context: chosen, installedPacks: installedPacks)
            actionState = packActionState(for: chosen, baseState: .updateAvailable)
            badges.append(.updateAvailable)
        case .installed:
            // Exact pack bytes may be installed while the local SQLite row is
            // absent or not yet loaded. That inconsistency is never enough to
            // make remote metadata selectable as a route.
            actionState = .unavailable(.installedPackMissingLocalRoute)
        case .differentRevision:
            let installedRevision = installedPacks.first { $0.regionID == pack.regionID }?.revision
            actionState = .unavailable(.differentRevisionInstalled(installedRevision))
            badges.append(.differentRevisionInstalled)
        }

        badges.append(contentsOf: actionBadges(for: actionState))
        if sortedGroup.count > 1 { badges.append(.alternateSources) }

        return finishRemoteRow(group: sortedGroup,
                               chosen: chosen,
                               intent: intent,
                               actionState: actionState,
                               badges: badges)
    }

    private static func finishRemoteRow(
        group: [RemoteContext],
        chosen: RemoteContext,
        intent: LibraryRepositoryRouteInstallIntent?,
        actionState: LibraryRepositoryRoutePackActionState,
        badges: [LibraryRepositoryRouteBadge]
    ) -> LibraryRepositoryRouteSearchRow {
        let primary = chosen.candidate
        return LibraryRepositoryRouteSearchRow(
            id: "remote\u{0}\(primary.reference.repositoryID)\u{0}\(primary.reference.regionID)\u{0}\(primary.reference.packRevision)\u{0}\(primary.reference.routeID)",
            source: .remote(reference: primary.reference),
            localReference: nil,
            preferredRemote: primary,
            remoteCandidates: group.map(\.candidate),
            alternateSourceCount: max(0, group.count - 1),
            name: primary.name,
            normalizedName: sortName(primary.normalizedName),
            distanceMeters: primary.distanceMeters,
            gainMeters: primary.gainMeters,
            packName: primary.packName,
            repositoryName: primary.repositoryName,
            repositoryID: primary.reference.repositoryID,
            installedPackRevision: nil,
            remotePackRevision: primary.reference.packRevision,
            routeCatalogRevision: primary.routeCatalogRevision,
            selectableRouteID: nil,
            installIntent: intent,
            actionState: actionState,
            badges: uniqueSortedBadges(badges)
        )
    }

    private static func makeIntent(
        kind: LibraryRepositoryRouteInstallIntent.Kind,
        context: RemoteContext,
        installedPacks: [LibraryRepositoryRouteInstalledPackInput]
    ) -> LibraryRepositoryRouteInstallIntent? {
        guard let pack = context.pack else { return nil }
        let installedRevision = installedPacks.first { $0.regionID == pack.regionID }?.revision
        return LibraryRepositoryRouteInstallIntent(kind: kind,
                                                   repository: context.repositoryInput.repository,
                                                   pack: pack,
                                                   installedRevision: installedRevision)
    }

    private static func packActionState(
        for context: RemoteContext,
        baseState: LibraryRepositoryRoutePackActionState
    ) -> LibraryRepositoryRoutePackActionState {
        if context.transferStatus?.isActive == true { return .unavailable(.transferInProgress) }
        if let failure = context.transferStatus?.failureMessage { return .unavailable(.transferFailed(failure)) }
        if !context.repositoryInput.availabilityVerified { return .unavailable(.availabilityUnverified) }
        return baseState
    }

    private static func actionBadges(
        for state: LibraryRepositoryRoutePackActionState
    ) -> [LibraryRepositoryRouteBadge] {
        guard case .unavailable(let reason) = state else { return [] }
        switch reason {
        case .availabilityUnverified: return [.cachedAvailabilityUnverified]
        case .transferInProgress: return [.transferInProgress]
        case .transferFailed: return [.transferFailed]
        case .differentRevisionInstalled: return [.differentRevisionInstalled]
        case .catalogEntryMissing, .installedPackMissingLocalRoute, .ambiguousUpdateRevisions:
            return []
        }
    }

    private static func removalBadges(
        for input: LibraryRepositoryRouteInstalledInput,
        repositories: [LibraryRepositoryRouteRepositoryInput],
        overBudgetRepositoryIDs: Set<String>
    ) -> [LibraryRepositoryRouteBadge] {
        var badges: [LibraryRepositoryRouteBadge] = []
        for repositoryInput in repositories {
            guard let snapshot = repositoryInput.consumableSnapshot,
                  !overBudgetRepositoryIDs.contains(repositoryInput.repository.id) else { continue }
            for section in snapshot.validatedArtifact.artifact.packs where section.regionID == input.regionID {
                guard !section.routes.contains(where: { $0.id == input.routeID }) else { continue }
                if section.packRevision != input.packRevision {
                    badges.append(.removedInLatestUpdate)
                } else {
                    // Local SQLite remains authoritative. This badge reports a
                    // publisher/index inconsistency without hiding or disabling
                    // the installed row.
                    badges.append(.indexMetadataMismatch)
                }
            }
        }
        return uniqueSortedBadges(badges)
    }

    // MARK: - Matching, sorting, and small value helpers

    private static func rowMatches(_ row: LibraryRepositoryRouteSearchRow, normalizedQuery: String) -> Bool {
        if normalizedSearchText(row.name).contains(normalizedQuery) ||
            normalizedSearchText(row.normalizedName).contains(normalizedQuery) {
            return true
        }
        return row.remoteCandidates.contains {
            RepositoryRouteSearchMerge.matches($0, normalizedQuery: normalizedQuery)
        }
    }

    private static func customMatches(_ input: LibraryRepositoryRouteCustomInput, normalizedQuery: String) -> Bool {
        normalizedSearchText(input.name).contains(normalizedQuery) ||
            normalizedSearchText(input.normalizedName ?? "").contains(normalizedQuery) ||
            normalizedSearchText(input.routeID).contains(normalizedQuery)
    }

    private static func normalizedSearchText(_ value: String) -> String {
        RepositoryRouteSearchMerge.normalizedSearchText(value)
    }

    private static func candidateContext(
        _ lhs: RemoteContext,
        isBefore rhs: RemoteContext,
        installedPacks: Set<RepositoryRouteSearchPackIdentity>
    ) -> Bool {
        if RepositoryRouteSearchMerge.isPreferred(lhs.candidate, over: rhs.candidate, installedPacks: installedPacks) {
            return true
        }
        if RepositoryRouteSearchMerge.isPreferred(rhs.candidate, over: lhs.candidate, installedPacks: installedPacks) {
            return false
        }
        if lhs.candidate.mirrorKey != rhs.candidate.mirrorKey { return lhs.candidate.mirrorKey < rhs.candidate.mirrorKey }
        return lhs.candidate.reference.repositoryID < rhs.candidate.reference.repositoryID
    }

    private static func row(_ lhs: LibraryRepositoryRouteSearchRow, isBefore rhs: LibraryRepositoryRouteSearchRow) -> Bool {
        // Local rows sort before remote-only rows because installed/custom data
        // is usable offline and authoritative. Inside those groups the ordering
        // is a total display-text plus exact-identity ordering; input order,
        // network completion order, and dictionary order never leak through.
        let lhsLocal = lhs.localReference != nil
        let rhsLocal = rhs.localReference != nil
        if lhsLocal != rhsLocal { return lhsLocal }
        if lhs.normalizedName != rhs.normalizedName { return lhs.normalizedName < rhs.normalizedName }
        if lhs.name != rhs.name { return lhs.name < rhs.name }
        if (lhs.remotePackRevision ?? lhs.installedPackRevision ?? "") != (rhs.remotePackRevision ?? rhs.installedPackRevision ?? "") {
            return (lhs.remotePackRevision ?? lhs.installedPackRevision ?? "") < (rhs.remotePackRevision ?? rhs.installedPackRevision ?? "")
        }
        if (lhs.repositoryID ?? "") != (rhs.repositoryID ?? "") { return (lhs.repositoryID ?? "") < (rhs.repositoryID ?? "") }
        return lhs.id < rhs.id
    }

    private static func distinctRepositorySourceCount(_ contexts: [RemoteContext]) -> Int {
        Set(contexts.map { $0.candidate.reference.repositoryID }).count
    }

    private static func uniqueSortedBadges(_ badges: [LibraryRepositoryRouteBadge]) -> [LibraryRepositoryRouteBadge] {
        var seen = Set<LibraryRepositoryRouteBadge>()
        return badges.filter { seen.insert($0).inserted }.sorted()
    }
}

private extension LibraryRepositoryRouteTransferStatus {
    var isActive: Bool {
        if case .active = self { return true }
        return false
    }

    var failureMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}

// `TRAILMAP_LIBRARY_ROUTE_SEARCH_HOST_STUBS` is compile-time test scaffolding
// only: it lets the portable lane typecheck this adapter against minimal host
// stubs without changing the production `#if !TRAILMAP_PORTABLE_CORE` build.
#if !TRAILMAP_PORTABLE_CORE || TRAILMAP_LIBRARY_ROUTE_SEARCH_HOST_STUBS
/// Non-UI integration controller for the unified route-search model.
///
/// The controller has one network seam: `refreshCatalogs(repositories:)`, which
/// fetches each repository's raw catalog once, decodes those exact bytes for
/// pack identity, and passes the same bytes to `RepositoryRouteSearchStore`.
/// Query construction is pure in-memory merging. No initializer, row accessor,
/// or install-intent type performs network IO, and this type has no pack
/// download implementation.
@MainActor
final class LibraryRepositoryRouteSearchController: ObservableObject {
    typealias CatalogDataFetch = @Sendable (URL) async throws -> Data

    private struct CatalogCompletion {
        let repository: MapRepository
        let order: Int
        let result: MapRepositoryCatalogAggregator.CatalogResult
        let catalogData: Data?
    }

    /// Sparse per-repository results in the same style as the existing Offline
    /// Maps catalog loader. A missing key means loading/not refreshed; a failure
    /// never displaces another repository's successful rows.
    @Published private(set) var catalogResults: [String: MapRepositoryCatalogAggregator.CatalogResult] = [:]
    /// Bumped when catalog or route-index state changes. SwiftUI wiring can use
    /// this token to recompute `presentation` without making this model aware
    /// of any view type.
    @Published private(set) var refreshRevision = UUID()

    let routeSearchStore: RepositoryRouteSearchStore
    private let fetchCatalogData: CatalogDataFetch
    private var verifiedCatalogDataByRepositoryID: [String: Data] = [:]
    private var refreshGeneration = 0

    /// Production construction is network-inert: it only prepares the ephemeral
    /// transport object and disposable cache path. Tests must inject both the
    /// store and fetch closure rather than touching production endpoints.
    convenience init() {
        self.init(routeSearchStore: RepositoryRouteSearchStore(
            cache: .applicationSupportCache(),
            transport: RepositoryRouteSearchURLSessionTransport()
        ))
    }

    init(routeSearchStore: RepositoryRouteSearchStore,
         fetchCatalogData: @escaping CatalogDataFetch = { url in
             try await OnlineRegionPackCatalogClient.fetchCatalogData(from: url)
         }) {
        self.routeSearchStore = routeSearchStore
        self.fetchCatalogData = fetchCatalogData
    }

    /// Refresh all configured repository catalogs independently. The exact raw
    /// bytes are retained only for successfully decoded catalogs; they are the
    /// sole catalog publication allowed to back install/update intent metadata.
    /// Catalog rows remain available even when that repository has no index or
    /// its index artifact fails, because artifact validation is isolated inside
    /// `RepositoryRouteSearchStore`.
    func refreshCatalogs(repositories: [MapRepository]) async {
        refreshGeneration += 1
        let generation = refreshGeneration
        let requestedIDs = Set(repositories.map(\.id))
        for repositoryID in Array(catalogResults.keys) where !requestedIDs.contains(repositoryID) {
            catalogResults.removeValue(forKey: repositoryID)
        }
        for repositoryID in Array(verifiedCatalogDataByRepositoryID.keys) where !requestedIDs.contains(repositoryID) {
            verifiedCatalogDataByRepositoryID.removeValue(forKey: repositoryID)
        }
        for repository in repositories {
            // Starting a revalidation immediately withdraws install authority
            // from the previous catalog bytes. Stale route metadata may remain
            // visible read-only, but cannot produce an enabled action.
            catalogResults.removeValue(forKey: repository.id)
            verifiedCatalogDataByRepositoryID.removeValue(forKey: repository.id)
        }
        refreshRevision = UUID()

        let fetch = fetchCatalogData
        await withTaskGroup(of: CatalogCompletion.self) { group in
            for (order, repository) in repositories.enumerated() {
                group.addTask {
                    do {
                        let data = try await fetch(repository.catalogURL)
                        do {
                            let catalog = try OnlineRegionPackCatalog.decode(data)
                            return CatalogCompletion(repository: repository,
                                                     order: order,
                                                     result: .success(catalog),
                                                     catalogData: data)
                        } catch {
                            return CatalogCompletion(repository: repository,
                                                     order: order,
                                                     result: .failure(error),
                                                     catalogData: nil)
                        }
                    } catch {
                        return CatalogCompletion(repository: repository,
                                                 order: order,
                                                 result: .failure(error),
                                                 catalogData: nil)
                    }
                }
            }

            for await completion in group {
                guard generation == self.refreshGeneration, !Task.isCancelled else { continue }
                catalogResults[completion.repository.id] = completion.result
                if let catalogData = completion.catalogData {
                    verifiedCatalogDataByRepositoryID[completion.repository.id] = catalogData
                    await routeSearchStore.refresh(repositoryID: completion.repository.id,
                                                   repositoryOrder: completion.order,
                                                   catalogData: catalogData)
                }
                refreshRevision = UUID()
            }
        }
    }

    /// Build the current unified route-search presentation entirely in memory.
    /// This method is safe on every keystroke: it performs no file enumeration,
    /// catalog fetch, index fetch, or pack download. `OfflinePackStore` remains
    /// the sole owner of install state and transfer state through the two small
    /// closures passed to the merger.
    func presentation(query: String,
                      repositories: [MapRepository],
                      library: MapLibrary,
                      packStore: OfflinePackStore,
                      options: LibraryRepositoryRouteSearchOptions = LibraryRepositoryRouteSearchOptions()) -> LibraryRepositoryRouteSearchPresentation {
        let inputs = LibraryRepositoryRouteSearchMerger.repositoryInputs(
            repositories: repositories,
            catalogResults: catalogResults,
            catalogDataByRepositoryID: verifiedCatalogDataByRepositoryID,
            routeSearchStore: routeSearchStore
        )
        return LibraryRepositoryRouteSearchMerger.make(
            query: query,
            customRoutes: library.libraryRepositoryRouteSearchCustomInputs(),
            installedRoutes: library.libraryRepositoryRouteSearchInstalledInputs(),
            installedPacks: packStore.libraryRepositoryRouteSearchInstalledPackInputs(),
            repositories: inputs,
            options: options,
            installState: { pack, repository in
                packStore.catalogState(for: pack, from: repository)
            },
            transferStatus: { pack, _ in
                packStore.libraryRepositoryRouteTransferStatus(for: pack)
            }
        )
    }
}

/// Production execution seam. Intentionally no second download implementation
/// exists: the store recomputes catalog state, source pinning, duplicate
/// transfer protection, free-space checks, and archive integrity before any
/// bytes are installed. Callers must rebuild the intent from a freshly
/// revalidated catalog immediately before invoking this method.
@MainActor
enum LibraryRepositoryRouteInstallIntentPerformer {
    static func perform(_ intent: LibraryRepositoryRouteInstallIntent,
                        using store: OfflinePackStore) {
        store.startDownload(intent.pack, from: intent.repository)
    }
}

extension MapLibrary {
    /// Custom routes stay local-only. Only metadata already in memory is copied
    /// into the search row input; no route files or geometry are read here.
    func libraryRepositoryRouteSearchCustomInputs() -> [LibraryRepositoryRouteCustomInput] {
        routes.map { route in
            LibraryRepositoryRouteCustomInput(routeID: route.id,
                                              name: route.name,
                                              normalizedName: RepositoryRouteSearchMerge.normalizedSearchText(route.name),
                                              distanceMeters: route.summaryDistanceMeters,
                                              gainMeters: route.summaryGainMeters,
                                              ownerMapID: linkedMap(for: route)?.id.uuidString)
        }
    }

    /// Every validated installed SQLite row remains authoritative. Region-pack
    /// revisions come from the effective registry source for the same map, so
    /// remote update metadata can never invent or loosen pack identity.
    func libraryRepositoryRouteSearchInstalledInputs() -> [LibraryRepositoryRouteInstalledInput] {
        maps.flatMap { map -> [LibraryRepositoryRouteInstalledInput] in
            guard let regionID = map.regionID,
                  let source = RegionMapRegistry.source(for: regionID),
                  let packRevision = source.revision,
                  let catalog = includedCatalog(for: map) else { return [] }
            return catalog.routes.map { summary in
                LibraryRepositoryRouteInstalledInput(typedID: summary.typedID,
                                                     regionID: regionID,
                                                     routeID: summary.routeID,
                                                     packRevision: packRevision,
                                                     routeCatalogRevision: catalog.revision,
                                                     name: summary.name,
                                                     normalizedName: summary.normalizedName,
                                                     distanceMeters: summary.distanceMeters,
                                                     gainMeters: summary.gainMeters)
            }
        }
    }
}

extension OfflinePackStore {
    /// Effective locally available pack identities. Installed store records are
    /// authoritative; registry entries absent from that ledger represent the
    /// bundled fallback bytes. Revisions missing from a malformed legacy source
    /// are omitted rather than replaced with a guessed value.
    func libraryRepositoryRouteSearchInstalledPackInputs() -> [LibraryRepositoryRouteInstalledPackInput] {
        var byRegion: [String: LibraryRepositoryRouteInstalledPackInput] = [:]
        for pack in packs {
            byRegion[pack.id] = LibraryRepositoryRouteInstalledPackInput(regionID: pack.id,
                                                                         revision: pack.revision,
                                                                         catalogSourceID: pack.catalogSourceID)
        }
        for source in RegionMapRegistry.all where byRegion[source.regionID] == nil {
            guard let revision = source.revision else { continue }
            byRegion[source.regionID] = LibraryRepositoryRouteInstalledPackInput(regionID: source.regionID,
                                                                                 revision: revision,
                                                                                 catalogSourceID: nil)
        }
        return byRegion.values.sorted { lhs, rhs in
            if lhs.regionID != rhs.regionID { return lhs.regionID < rhs.regionID }
            return lhs.revision < rhs.revision
        }
    }

    /// Read-only projection of the existing transfer ledger row for this exact
    /// region. The merger consumes this as presentation state; it does not
    /// create, cancel, retry, or otherwise mutate transfers.
    func libraryRepositoryRouteTransferStatus(for pack: OnlineRegionPack) -> LibraryRepositoryRouteTransferStatus? {
        guard let transfer = transfers.first(where: { $0.id == pack.regionID.lowercased() }) else { return nil }
        if let error = transfer.error { return .failed(error) }
        return .active(progress: transfer.progress)
    }
}

extension LibraryRepositoryRouteSearchMerger {
    /// Assemble exact per-repository inputs from decoded online catalog results,
    /// the same raw catalog bytes that produced them, and the validated
    /// route-index store. The raw-byte digest check is deliberate: an artifact
    /// validated against one catalog publication must never be mixed with pack
    /// rows from a different catalog response. A missing/failed catalog result
    /// leaves a prior snapshot visible only as unverified read-only metadata.
    @MainActor
    static func repositoryInputs(
        repositories: [MapRepository],
        catalogResults: [String: MapRepositoryCatalogAggregator.CatalogResult],
        catalogDataByRepositoryID: [String: Data],
        routeSearchStore: RepositoryRouteSearchStore
    ) -> [LibraryRepositoryRouteRepositoryInput] {
        repositories.enumerated().map { order, repository in
            var packs: [OnlineRegionPack] = []
            var verified = false
            var snapshot = routeSearchStore.snapshots[repository.id]
            if let result = catalogResults[repository.id], case .success(let catalog) = result {
                packs = catalog.packs
                if let catalogData = catalogDataByRepositoryID[repository.id] {
                    verified = true
                    let catalogDigest = RepositoryRouteSearchSHA256.hexDigest(catalogData)
                    if snapshot?.catalogSha256 != catalogDigest { snapshot = nil }
                } else {
                    // Decoded rows alone cannot prove which catalog publication
                    // validated the artifact. Without the exact bytes, suppress
                    // the snapshot rather than mixing two publications.
                    snapshot = nil
                }
            }
            return LibraryRepositoryRouteRepositoryInput(
                repository: repository,
                order: order,
                indexStatus: routeSearchStore.statuses[repository.id] ?? .notRefreshed,
                snapshot: snapshot,
                catalogPacks: packs,
                availabilityVerified: verified
            )
        }
    }
}
#endif
