import SwiftUI
import UniformTypeIdentifiers
import PDFKit
import Combine
import CoreLocation
import MapLibre
import MapKit
import UIKit

enum Palette {
    static let charcoal = Color(red: 39/255, green: 41/255, blue: 44/255)
    static let orange = Color(red: 206/255, green: 95/255, blue: 50/255)
    static let text = Color(red: 242/255, green: 242/255, blue: 239/255)
    static let secondary = Color(red: 182/255, green: 184/255, blue: 185/255)
}

private func symbolForRoutePin(_ icon: String) -> String {
    switch icon {
    case "campsite": return "tent.2.fill"
    case "campfire": return "flame.fill"
    case "water": return "drop.fill"
    case "trailhead": return "figure.hiking"
    case "viewpoint": return "mountain.2.fill"
    default: return "mappin.circle.fill"
    }
}

private let routePalette: [(name: String, color: String)] = [
    ("Trail orange", "#CE5F32"), ("River blue", "#4387D1"), ("Lake teal", "#30AFA3"),
    ("Pine green", "#76B947"), ("Wildflower", "#AB72D5"), ("Sun gold", "#E3B341"),
    ("Berry", "#E75D78")
]

private func profileLength(of segment: TrailSegment) -> Double {
    let line = segment.geometry ?? segment.points.map(\.coordinates)
    return max(segment.elevation?.samples.last?.distanceMeters ?? 0,
               segment.elevation?.distanceMeters ?? zip(line, line.dropFirst()).reduce(0) {
                   $0 + TahoeRouting.distance($1.0, $1.1)
               })
}

func incomingLegColor(_ segment: TrailSegment, legIndex: Int) -> String {
    guard segment.points.indices.contains(legIndex + 1) else { return segment.color }
    return segment.points[legIndex + 1].color ?? segment.color
}

@main struct TrailMapApp: App {
    @UIApplicationDelegateAdaptor(PackTransferApplicationDelegate.self) private var packTransferAppDelegate
    @StateObject private var library = MapLibrary()
    @StateObject private var packStore = OfflinePackStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasPreparedLibrary = false
    @State private var startupVisible = true
    @State private var startupShownAt: Date? = Date()
    @State private var backgroundedAt: Date?
    @State private var tab = AppTab.library
    @State private var showOfflinePacks = false
    @State private var createMapID: UUID?
    @State private var editingRoute: TrailRoute?
    @State private var navigationFrameRequest: NavigationFrameRequest?

    init() {
        // Seed the two independent unit preferences from the legacy metric
        // switch exactly once before any SwiftUI view reads them.
        DisplayUnits.migrateLegacyMetricScaleIfNeeded()
    }

    var body: some Scene {
        WindowGroup {
            TabView(selection: $tab) {
                LibraryScreen(showOfflinePacks: { showOfflinePacks = true },
                              openInNavigate: openInNavigate, openInCreate: openInCreate, editRoute: editRoute,
                              navigateRoute: openSavedRouteInNavigate,
                              removeMap: { map in
                                  if map.checksum?.hasPrefix("pack:") == true,
                                     let pack = packStore.packs.first(where: { $0.id == map.regionID }) {
                                      packStore.remove(pack)
                                  } else {
                                      library.delete(map)
                                  }
                              },
                              packStore: packStore)
                    .tabItem { Label("Library", systemImage: "books.vertical") }
                    .tag(AppTab.library)
                Group {
                    if let createMap = library.maps.first(where: { $0.id == createMapID }) {
                        ActiveMap(map: createMap, isPreview: true,
                                  goBack: { createMapID = nil; editingRoute = nil; tab = .create },
                                  openMap: openInCreate, editingRoute: editingRoute,
                                  navigationFrameRequest: .constant(nil))
                            .id(editingRoute?.id ?? createMap.id.uuidString)
                    } else {
                        MapCreationScreen(openMap: openInCreate)
                    }
                }
                    .tabItem { Label("Create", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
                    .tag(AppTab.create)
                Group {
                    if let map = library.active {
                        ActiveMap(map: map,
                                  installedPackRevision: packStore.packs.first { $0.id == map.regionID }?.revision,
                                  openMap: openInNavigate,
                                  navigationFrameRequest: $navigationFrameRequest).id(map.id)
                    }
                    else { NavigateScreen(onChooseMap: { tab = .library }) }
                }
                    .tabItem { Label("Map", systemImage: "map") }
                    .tag(AppTab.navigate)
                SettingsScreen(packStore: packStore)
                    .tabItem { Label("Settings", systemImage: "gearshape") }
                    .tag(AppTab.settings)
            }
            .environmentObject(library)
            .preferredColorScheme(.dark)
            .tint(Palette.orange)
            .onChange(of: library.active?.id, initial: true) { _, new in
                if new != nil, tab == .library { tab = .navigate }
            }
            .onChange(of: tab) { _, new in
                if new == .library {
                    library.markLibraryShown()
                } else if new == .navigate, let map = library.active {
                    library.markMapShown(map)
                }
            }
            .sheet(isPresented: $showOfflinePacks) {
                NavigationStack { LocalMapPackInstaller(store: packStore) }
                    .preferredColorScheme(.dark)
            }
            .onOpenURL { url in
                switch url.pathExtension.lowercased() {
                case "trailmaproute", "json": library.importRouteFiles([url])
                case "pdf": library.importFiles([url])
                case "trailmappack", "zip":
                    Task { @MainActor in
                        do { try packStore.install(from: url) }
                        catch { library.message = error.localizedDescription }
                    }
                default: library.message = "This file type is not supported."
                }
            }
            .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in
                library.refreshFreshness()
            }
            .onChange(of: packStore.packs) { _, packs in
                guard hasPreparedLibrary else { return }
                packStore.refreshRegisteredSources()
                library.syncInstalledPacks(packs)
            }
            .task(id: scenePhase) { await prepareLibrary(for: scenePhase) }
            .accessibilityHidden(startupVisible)
            .overlay {
                if startupVisible {
                    startupCover
                        .transition(.opacity)
                        .zIndex(1)
                }
            }
        }
    }

    /// Real bootstrap: registers built-in sources and scans the library on cold
    /// launch (and after long suspension) while the startup cover is up. Any
    /// minimum-duration wait happens only after that real work has finished;
    /// ordinary active-phase passes never pay an artificial startup cost.
    @MainActor
    private func prepareLibrary(for phase: ScenePhase) async {
        if phase == .background {
            backgroundedAt = backgroundedAt ?? Date()
            return
        }
        guard phase == .active else { return }
        let cold = !hasPreparedLibrary
        let extended = backgroundedAt.map { Date().timeIntervalSince($0) >= 30 * 60 } ?? false
        backgroundedAt = nil
        // The cover is only ever shown for cold/extended preparation. If an
        // earlier such pass was cancelled before dismissal, keeping the flag in
        // this Boolean lets the replacement pass finish the same contract.
        let minimumDurationApplies = cold || extended || startupVisible
        if cold || extended {
            if !startupVisible { startupShownAt = nil }
            startupVisible = true
            await Task.yield()
            if startupShownAt == nil { startupShownAt = Date() }
        }
        guard !Task.isCancelled else { return }
        packStore.refreshRegisteredSources()
        library.syncInstalledPacks(packStore.packs)
        library.registerBundledTahoe()
        library.registerBundledGlacier()
        library.registerBundledYosemite()
        library.scanImportFolder()
        #if DEBUG
        if cold {
            // Debug/screenshot harness: `-debug-region <regionID>` opens the
            // region's map directly so simctl-driven runs need no UI automation.
            let args = ProcessInfo.processInfo.arguments
            if let flag = args.firstIndex(of: "-debug-region"), args.indices.contains(flag + 1),
               let target = library.maps.first(where: { $0.regionID == args[flag + 1] }) {
                library.open(target)
            }
        }
        #endif
        hasPreparedLibrary = true
        if minimumDurationApplies, let shownAt = startupShownAt {
            let remaining = 1.25 - Date().timeIntervalSince(shownAt)
            if remaining > 0 {
                do {
                    try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                } catch {
                    // A scene-phase cancellation owns the cover now. The next
                    // active pass repeats the real bootstrap path and dismisses it.
                    return
                }
            }
        }
        guard !Task.isCancelled else { return }
        if reduceMotion {
            startupVisible = false
        } else {
            withAnimation(.easeOut(duration: 0.18)) {
                startupVisible = false
            }
        }
        startupShownAt = nil
    }

    /// Branded launch cover shown only while the real bootstrap runs: cold
    /// launch or returning from 30+ minutes in the background.
    private var startupCover: some View {
        ZStack {
            Palette.charcoal.ignoresSafeArea()
            VStack(spacing: 18) {
                Spacer()
                Spacer()
                Image(systemName: "mountain.2.fill")
                    .font(.system(size: 64, weight: .semibold))
                    .foregroundStyle(Palette.orange)
                Text("TrailMap")
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(Palette.text)
                if reduceMotion {
                    Image(systemName: "ellipsis")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Palette.secondary)
                        .accessibilityHidden(true)
                } else {
                    ProgressView()
                        .tint(Palette.orange)
                        .accessibilityHidden(true)
                }
                Spacer()
                Spacer()
                Spacer()
                Text("Map data © OpenStreetMap contributors\nElevation: USGS 3DEP / Mapzen Terrarium · NPS / USFS")
                    .font(.caption)
                    .foregroundStyle(Palette.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 8)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("TrailMap is loading")
        .accessibilityIdentifier("startup.cover")
    }

    private func openInNavigate(_ map: MapRecord) {
        navigationFrameRequest = nil
        library.open(map)
        guard library.active?.id == map.id else { return }
        tab = .navigate
    }

    private func openSavedRouteInNavigate(_ route: TrailRoute) -> Bool {
        guard let map = library.navigationMap(for: route) else {
            library.message = "The offline map for this route is not installed or does not cover the whole route."
            return false
        }
        library.open(map)
        guard library.active?.id == map.id else { return false }
        library.activeRouteID = route.id
        navigationFrameRequest = NavigationFrameRequest(id: UUID(), mapID: map.id)
        tab = .navigate
        return true
    }

    private func openInCreate(_ map: MapRecord) {
        // Vector-tile regions have no PDF page; route creation is still supported.
        guard RegionMapRegistry.source(for: map.regionID) != nil
              || PDFDocument(url: library.url(map))?.page(at: 0) != nil else {
            library.message = "This map could not be opened. Try reimporting it."
            return
        }
        editingRoute = nil
        createMapID = map.id
        tab = .create
    }

    private func editRoute(_ route: TrailRoute) {
        let points = route.segments.flatMap(\.points)
        let map = library.linkedMap(for: route) ?? library.sortedMaps.first(where: { map in
            !points.isEmpty && points.allSatisfy { point in
                point.coordinates.count == 2 && (map.reference.point(latitude: point.coordinates[1], longitude: point.coordinates[0])
                    .map { map.reference.box.contains($0) } ?? false)
            }
        })
        guard let map else {
            library.message = "The map for this route is not installed."
            return
        }
        editingRoute = route
        createMapID = map.id
        tab = .create
    }
}

private enum AppTab: Hashable { case library, create, navigate, settings }

struct NavigationFrameRequest: Equatable {
    let id: UUID
    let mapID: UUID
}

private struct NavigateRouteBlockHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct NavigateBottomSafeAreaKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct NavigationRouteChoice: Identifiable, Equatable {
    let id: String
    let name: String
    let distanceMeters: Double?
    let gainMeters: Double?
    let customRoute: TrailRoute?
    let includedRoute: IncludedRouteSummary?
}

private enum RoutePickerSort: String, CaseIterable, Identifiable {
    case name = "Name"
    case shortest = "Shortest"
    case longest = "Longest"
    case leastGain = "Least elevation gain"
    case mostGain = "Most elevation gain"
    var id: Self { self }
}

/// A compact searchable route list. Sorts trustworthy route metrics
/// without excluding routes with missing values.
private struct NavigationRoutePickerSheet: View {
    let routes: [NavigationRouteChoice]
    let selectedRouteID: String?
    let showsCustomContent: Bool
    let onSelect: (NavigationRouteChoice) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage(DisplayUnits.distancePreferenceKey) private var distanceUnitRaw = DisplayDistanceUnit.miles.rawValue
    @AppStorage(DisplayUnits.elevationPreferenceKey) private var elevationUnitRaw = DisplayElevationUnit.feet.rawValue
    @State private var search = ""
    @State private var sort = RoutePickerSort.name
    @State private var customOnly = false

    private var displayUnits: DisplayUnits {
        DisplayUnits(distance: DisplayDistanceUnit(rawValue: distanceUnitRaw) ?? DisplayUnits.fallback.distance,
                     elevation: DisplayElevationUnit(rawValue: elevationUnitRaw) ?? DisplayUnits.fallback.elevation)
    }

    private func ordered(_ input: [NavigationRouteChoice]) -> [NavigationRouteChoice] {
        input.sorted { a, b in
            switch sort {
            case .name:
                let order = a.name.localizedCaseInsensitiveCompare(b.name)
                return order == .orderedSame ? a.id < b.id : order == .orderedAscending
            case .shortest, .longest:
                return compareMetric(a.distanceMeters, b.distanceMeters, ascending: sort == .shortest, a: a, b: b)
            case .leastGain, .mostGain:
                return compareMetric(a.gainMeters, b.gainMeters, ascending: sort == .leastGain, a: a, b: b)
            }
        }
    }

    /// Finite nonnegative metrics order ascending or descending; missing values
    /// always sort last in both directions, then name and id break ties.
    private func compareMetric(_ aValue: Double?, _ bValue: Double?, ascending: Bool,
                               a: NavigationRouteChoice, b: NavigationRouteChoice) -> Bool {
        let aMetric = aValue.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        let bMetric = bValue.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        if let aMetric, let bMetric, aMetric != bMetric {
            return ascending ? aMetric < bMetric : aMetric > bMetric
        }
        if aMetric == nil, bMetric != nil { return false }
        if aMetric != nil, bMetric == nil { return true }
        let order = a.name.localizedCaseInsensitiveCompare(b.name)
        return order == .orderedSame ? a.id < b.id : order == .orderedAscending
    }

    private var customRoutes: [NavigationRouteChoice] {
        ordered(routes.filter { $0.customRoute != nil })
    }
    private var includedRoutes: [NavigationRouteChoice] {
        ordered(routes.filter { $0.includedRoute != nil })
    }

    private func passesFilters(_ route: NavigationRouteChoice) -> Bool {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || route.name.localizedCaseInsensitiveContains(query)
    }

    private var filteredCustomRoutes: [NavigationRouteChoice] {
        customRoutes.filter(passesFilters)
    }
    private var filteredIncludedRoutes: [NavigationRouteChoice] {
        customOnly ? [] : includedRoutes.filter(passesFilters)
    }
    private var hasVisibleRoutes: Bool {
        !filteredCustomRoutes.isEmpty || !filteredIncludedRoutes.isEmpty
    }
    private var filtersAreDefault: Bool {
        !customOnly
    }

    private func clearFilters() {
        customOnly = false
    }

    private func metric(_ route: NavigationRouteChoice) -> String? {
        var values: [String] = []
        if let distance = route.distanceMeters {
            values.append(displayUnits.routeDistanceSummary(meters: distance))
        }
        if let gain = route.gainMeters {
            values.append(displayUnits.routeGainSummary(meters: gain))
        }
        return values.isEmpty ? nil : values.joined(separator: " · ")
    }

    private func row(_ route: NavigationRouteChoice) -> some View {
        Button {
            onSelect(route)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: route.includedRoute == nil ? "point.topleft.down.to.point.bottomright.curvepath" : "map.fill")
                    .foregroundStyle(Palette.orange).frame(width: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text(route.name).font(.body.weight(.medium)).lineLimit(1)
                    if let metric = metric(route) {
                        Text(metric + " · " + (route.includedRoute == nil ? "Custom" : "Included"))
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(route.includedRoute == nil ? "Custom" : "Included")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if route.id == selectedRouteID {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.orange)
                }
            }.frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(route.name)
        .accessibilityValue(route.id == selectedRouteID ? "Selected" : "")
        .accessibilityIdentifier("navigate.route.\(route.id)")
        .accessibilityAddTraits(route.id == selectedRouteID ? .isSelected : [])
    }

    @ViewBuilder private var routeSections: some View {
        if showsCustomContent && (!filteredCustomRoutes.isEmpty || customRoutes.isEmpty) {
            Section {
                if filteredCustomRoutes.isEmpty {
                    Text(customRoutes.isEmpty ? "No custom routes on this map" : "No custom routes match")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityElement(children: .combine)
                } else {
                    ForEach(filteredCustomRoutes) { row($0) }
                }
            } header: {
                Text("Custom Routes")
            }
        }
        if !filteredIncludedRoutes.isEmpty {
            Section("Included Routes") {
                ForEach(filteredIncludedRoutes) { row($0) }
            }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Menu {
                            Picker("Sort", selection: $sort) {
                                ForEach(RoutePickerSort.allCases) { Text($0.rawValue).tag($0) }
                            }
                        } label: {
                            Label(sort == .name ? "Sort" : sort.rawValue, systemImage: "arrow.up.arrow.down")
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("navigate.routeSort")

                        if showsCustomContent {
                            Button { customOnly.toggle() } label: {
                                Label("Custom only", systemImage: customOnly ? "checkmark.circle.fill" : "circle")
                            }
                            .buttonStyle(.bordered)
                            .tint(customOnly ? Palette.orange : .secondary)
                            .accessibilityValue(customOnly ? "On" : "Off")
                            .accessibilityHint("Shows only routes you created on this map")
                            .accessibilityIdentifier("navigate.customOnlyFilter")
                        }

                        if !filtersAreDefault {
                            Button("Clear", action: clearFilters)
                                .buttonStyle(.bordered)
                        }
                    }.padding(.horizontal, 16).padding(.vertical, 10)
                }
                Divider()
                Group {
                    if routes.isEmpty {
                        ContentUnavailableView("No routes on this map", systemImage: "point.topleft.down.to.point.bottomright.curvepath",
                                               description: Text("Custom and included routes will appear here."))
                    } else if !hasVisibleRoutes {
                        if customOnly && customRoutes.isEmpty {
                            ContentUnavailableView("No custom routes on this map", systemImage: "point.topleft.down.to.point.bottomright.curvepath",
                                                   description: Text("Create a route on this map or turn off Custom only."))
                        } else if customOnly {
                            ContentUnavailableView("No matching custom routes", systemImage: "magnifyingglass",
                                                   description: Text("Try a different search or clear a filter."))
                        } else {
                            ContentUnavailableView("No matching routes", systemImage: "magnifyingglass",
                                                   description: Text("Try a different search or clear a filter."))
                        }
                    } else {
                        List { routeSections }
                            .listStyle(.plain)
                    }
                }
            }
            .navigationTitle("Select Route")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search routes")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("navigate.routePickerSheet")
        .onAppear {
            // Custom-only is deliberately scoped to each picker presentation.
            customOnly = false
        }
    }
}

/// Anchored trailhead menu shared by the preview confirmation and the active
/// route block. The exact coordinate is captured by value so the menu never
/// depends on transient map-hit state.
private struct TrailheadActionsMenu: View {
    let coordinate: [Double]
    let identifier: String
    let copyCoordinates: ([Double]) -> Void
    let openDirections: ([Double]) -> Void

    var body: some View {
        Menu {
            Button { copyCoordinates(coordinate) } label: {
                Label("Copy Coordinates", systemImage: "doc.on.doc")
            }
            Button { openDirections(coordinate) } label: {
                Label("Directions in Maps", systemImage: "car.fill")
            }
        } label: {
            Image(systemName: "mappin.circle")
                .font(.system(size: 18))
                .foregroundStyle(Palette.text)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Trailhead actions")
        .accessibilityHint("Copies the exact trailhead coordinates or opens driving directions in Apple Maps")
        .accessibilityIdentifier(identifier)
    }
}

/// Bottom replacement surface for Route Explorer preview and overlap resolution.
/// The wheel is a native snapping, non-looping picker; compact-height,
/// VoiceOver, and large-text contexts use explicit rows instead.
private struct RouteExplorerPreviewPanel: View {
    let state: RouteExplorerState
    let candidates: [RouteExplorerCandidate]
    let units: DisplayUnits
    let compactHeight: Bool
    let onPreview: (String) -> Void
    let onCancel: () -> Void
    let onSelect: () -> Void
    var elevationRouteFor: (String) -> TrailRoute? = { _ in nil }
    var trailheadCoordinate: [Double]? = nil
    var copyTrailheadCoordinates: ([Double]) -> Void = { _ in }
    var openTrailheadDirections: ([Double]) -> Void = { _ in }
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var elevationExpanded = false
    @State private var scrub: Double? = nil

    private var overlapIDs: [String] {
        if case .choosingOverlap(let routeIDs, _) = state { return routeIDs }
        return state.previewRouteID.map { [$0] } ?? []
    }

    private var orderedCandidates: [RouteExplorerCandidate] {
        let byID = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0) })
        return overlapIDs.compactMap { byID[$0] }
    }

    private var previewed: RouteExplorerCandidate? {
        guard let id = state.previewRouteID else { return orderedCandidates.first }
        return orderedCandidates.first(where: { $0.id == id })
    }

    /// The trailhead menu is deliberately absent while an overlap is still
    /// being resolved; only a committed single-route preview has one exact
    /// start coordinate to copy or navigate to.
    private var singlePreviewExactStart: [Double]? {
        guard case .previewing = state else { return nil }
        return RouteExplorerCandidate.validCoordinate(trailheadCoordinate)
    }

    private var usesWheel: Bool {
        !compactHeight && dynamicTypeSize <= .large && !UIAccessibility.isVoiceOverRunning
    }

    private func metrics(_ candidate: RouteExplorerCandidate) -> String {
        var values: [String] = []
        if let distance = candidate.distanceMeters { values.append(units.routeDistanceSummary(meters: distance)) }
        if let gain = candidate.gainMeters { values.append(units.routeGainSummary(meters: gain)) }
        values.append(candidate.source.label)
        return values.joined(separator: " · ")
    }

    /// Elevation profile lookup for the previewed route. Browsing decodes only
    /// geometry, so the committed detail path resolves the profile on demand
    /// exactly when the user expands the graph.
    private func elevationSegments(for routeID: String) -> [TrailSegment]? {
        guard let route = elevationRouteFor(routeID) else { return nil }
        let segments = route.segments.filter { !($0.elevation?.samples.isEmpty ?? true) }
        return segments.isEmpty ? nil : segments
    }

    private func sourceIcon(_ candidate: RouteExplorerCandidate) -> String {
        candidate.source == .included ? "map.fill" : "point.topleft.down.to.point.bottomright.curvepath"
    }

    private func row(_ candidate: RouteExplorerCandidate) -> some View {
        Button { onPreview(candidate.id) } label: {
            HStack(spacing: 10) {
                Image(systemName: sourceIcon(candidate))
                    .foregroundStyle(Palette.orange)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(candidate.name)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    Text(metrics(candidate))
                        .font(.caption2)
                        .foregroundStyle(Palette.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if candidate.id == previewed?.id {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Palette.orange)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(candidate.name)
        .accessibilityValue("\(candidate.source.label) route, \(metrics(candidate))")
        .accessibilityHint("Previews this route on the map")
        .accessibilityAddTraits(candidate.id == previewed?.id ? .isSelected : [])
        .accessibilityIdentifier("routeExplorer.overlap.\(candidate.id)")
    }

    var body: some View {
        VStack(spacing: compactHeight ? 6 : 9) {
            HStack(spacing: 8) {
                Image(systemName: "map")
                    .foregroundStyle(Palette.orange)
                    .accessibilityHidden(true)
                Text(orderedCandidates.count > 1 ? "Overlapping routes" : "Route preview")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.text)
                if orderedCandidates.count > 1 {
                    Text("\(orderedCandidates.count)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(Palette.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.white.opacity(0.08), in: Capsule())
                }
                Spacer(minLength: 8)
                if let coordinate = singlePreviewExactStart {
                    TrailheadActionsMenu(coordinate: coordinate,
                                         identifier: "routeExplorer.trailhead",
                                         copyCoordinates: copyTrailheadCoordinates,
                                         openDirections: openTrailheadDirections)
                }
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Palette.secondary)
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancel route preview")
                .accessibilityIdentifier("routeExplorer.cancel")
            }

            if orderedCandidates.count > 1 {
                if usesWheel {
                    HStack(spacing: 2) {
                        Picker("Overlapping routes", selection: Binding(
                            get: { previewed?.id ?? orderedCandidates[0].id },
                            set: { onPreview($0) }
                        )) {
                            ForEach(orderedCandidates) { candidate in
                                Text(candidate.name)
                                    .font(.footnote.weight(.medium))
                                    .lineLimit(1)
                                    .tag(candidate.id)
                            }
                        }
                        .pickerStyle(.wheel)
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .clipped()
                        .accessibilityLabel("Overlapping routes")
                        .accessibilityValue(previewed?.name ?? "")
                        .accessibilityHint("Scroll to preview another route")
                        .accessibilityIdentifier("routeExplorer.overlapWheel")
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Palette.secondary)
                            .frame(width: 28)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                } else {
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 0) { ForEach(orderedCandidates) { row($0) } }
                    }
                    .frame(maxHeight: CGFloat(min(orderedCandidates.count, 3)) * 46)
                    .accessibilityIdentifier("routeExplorer.overlapList")
                }
            }

            if let previewed {
                HStack(spacing: 10) {
                    Image(systemName: sourceIcon(previewed))
                        .foregroundStyle(Palette.orange)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(previewed.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                        Text(metrics(previewed))
                            .font(.caption2)
                            .foregroundStyle(Palette.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Button("Select", action: onSelect)
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.borderedProminent)
                        .tint(Palette.orange)
                        .accessibilityLabel("Select \(previewed.name)")
                        .accessibilityHint("Makes the previewed route active")
                        .accessibilityIdentifier("routeExplorer.select")
                }
                .accessibilityElement(children: .contain)

                if let segments = elevationSegments(for: previewed.id) {
                    Button {
                        withAnimation(.easeOut(duration: 0.18)) { elevationExpanded.toggle() }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chart.xyaxis.line")
                            Text("Elevation")
                            Image(systemName: elevationExpanded ? "chevron.down" : "chevron.up")
                                .font(.caption2.weight(.semibold))
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.white.opacity(0.06), in: Capsule())
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Elevation profile")
                    .accessibilityValue(elevationExpanded ? "Expanded" : "Collapsed")
                    .accessibilityHint("Shows or hides the elevation chart for the previewed route")
                    .accessibilityIdentifier("routeExplorer.elevationDisclosure")

                    if elevationExpanded {
                        LiveElevationPlot(segments: segments, units: units, scrub: $scrub)
                            .frame(height: compactHeight ? 72 : 110)
                            .id("explorer-elevation-\(previewed.id)")
                            .accessibilityElement(children: .ignore)
                            .accessibilityIdentifier("routeExplorer.elevationProfile")
                            .accessibilityLabel("Elevation profile for \(previewed.name)")
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, compactHeight ? 8 : 10)
        .glassSurface()
        .accessibilityIdentifier("routeExplorer.previewPanel")
        // The elevation graph starts collapsed for every newly previewed route.
        .onChange(of: previewed?.id) { _, _ in
            elevationExpanded = false
            scrub = nil
        }
    }
}
private struct MapCreationScreen: View {
    @EnvironmentObject var library: MapLibrary
    let openMap: (MapRecord) -> Void
    @State private var search = ""
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("Select a map to start planning", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Section("Choose map") {
                    if library.maps.isEmpty {
                        ContentUnavailableView("No offline maps", systemImage: "map",
                                               description: Text("Import a GeoPDF or install a region from Library."))
                            .listRowBackground(Color.clear)
                    } else {
                        ForEach(library.sortedMaps.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { map in
                            Button { openMap(map) } label: {
                                HStack(spacing: 12) {
                                    RegionIconLookup.decorativeIcon(forRegionID: map.regionID, pointSize: 22)
                                        .foregroundStyle(Palette.orange)
                                        .frame(width: 40, height: 40)
                                        .background(Palette.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(map.name).font(.headline).foregroundStyle(.primary)
                                        Text("Plan a route on this map").font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                                }.padding(.vertical, 3)
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.charcoal)
            .navigationTitle("Create Route")
            .searchable(text: $search, prompt: "Search installed maps")
            .navigationBarTitleDisplayMode(.large)
        }
    }
}

private struct NavigateScreen: View {
    let onChooseMap: () -> Void
    var body: some View {
        ZStack {
            Palette.charcoal.ignoresSafeArea()
            ContentUnavailableView("No map selected", systemImage: "location.north.line",
                                   description: Text("Choose an offline map from Library to open."))
                .foregroundStyle(Palette.text)
                .overlay(alignment: .bottom) {
                    Button("Open Library", action: onChooseMap).buttonStyle(.borderedProminent).tint(Palette.orange).padding(.bottom, 28)
                }
        }
    }
}

private struct SettingsScreen: View {
    @EnvironmentObject private var library: MapLibrary
    @ObservedObject var packStore: OfflinePackStore
    @AppStorage(DisplayUnits.distancePreferenceKey) private var distanceUnitRaw = DisplayDistanceUnit.miles.rawValue
    @AppStorage(DisplayUnits.elevationPreferenceKey) private var elevationUnitRaw = DisplayElevationUnit.feet.rawValue
    @AppStorage(MapTheme.preferenceKey) private var mapThemeID = MapTheme.classic.rawValue
    private var versionBuild: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Distance", selection: $distanceUnitRaw) {
                        Text("Miles (mi)").tag(DisplayDistanceUnit.miles.rawValue)
                        Text("Kilometers (km)").tag(DisplayDistanceUnit.kilometers.rawValue)
                    }
                    .accessibilityIdentifier("settings.distanceUnit")
                    Picker("Elevation", selection: $elevationUnitRaw) {
                        Text("Feet (ft)").tag(DisplayElevationUnit.feet.rawValue)
                        Text("Meters (m)").tag(DisplayElevationUnit.meters.rawValue)
                    }
                    .accessibilityIdentifier("settings.elevationUnit")
                } header: {
                    Text("Units")
                } footer: {
                    Text("Distance and elevation units are independent. Routes remain stored in metric measurements.")
                }
                Section("About") {
                    LabeledContent("App", value: "TrailMap")
                    LabeledContent("Version", value: versionBuild)
                }
                Section("Storage") {
                    NavigationLink {
                        StorageUsageScreen(packStore: packStore)
                    } label: {
                        Label("Storage used", systemImage: "internaldrive")
                    }
                }
                Section {
                    Picker("Map Theme", selection: Binding(get: { MapTheme.resolved(mapThemeID).rawValue }, set: { mapThemeID = $0 })) {
                        ForEach(MapTheme.allCases, id: \.rawValue) { theme in
                            Text(theme.title).tag(theme.rawValue)
                        }
                    }
                    .accessibilityIdentifier("settings.mapTheme")
                    NavigationLink {
                        MapRepositoriesScreen()
                    } label: {
                        Label("Map Repositories", systemImage: "shippingbox")
                    }
                    .accessibilityIdentifier("settings.mapRepositories")
                } header: {
                    Text("Maps")
                } footer: {
                    Text("Applies to vector maps. GeoPDF artwork is unchanged.")
                }
                Section("Diagnostics") {
                    NavigationLink {
                        BatteryTestDiagnosticsView()
                    } label: {
                        Label("Battery Test", systemImage: "battery.100.bolt")
                    }
                    .accessibilityHint("Runs a short offline map workload and stores results on this phone")
                }
                Section {
                    NavigationLink {
                        DataSourcesScreen()
                    } label: {
                        Label("Data sources and licenses", systemImage: "doc.text.magnifyingglass")
                    }
                    .accessibilityHint("Opens map data, elevation, agency data, and renderer attribution")
                }
            }.navigationTitle("Settings")
        }
    }
}

private struct SourceLicenseRow: View {
    let title: String
    let attribution: String
    var detail: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.headline)
            Text(attribution)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if let detail {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title). \(attribution)\(detail.map { ". " + $0 } ?? "")")
    }
}

private struct DataSourcesScreen: View {
    var body: some View {
        List {
            Section {
                SourceLicenseRow(title: "Map data",
                                 attribution: "© OpenStreetMap contributors",
                                 detail: "OpenStreetMap data is available under the Open Database License (ODbL).")
                Link("OpenStreetMap copyright and license", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
                    .accessibilityIdentifier("settings.attribution.osm")
                SourceLicenseRow(title: "Elevation",
                                 attribution: "USGS 3DEP / Mapzen Terrarium",
                                 detail: "Terrain elevation and contour derivation.")
                SourceLicenseRow(title: "Water",
                                 attribution: "USGS National Hydrography Dataset (NHD)")
                SourceLicenseRow(title: "Place names",
                                 attribution: "USGS Geographic Names Information System (GNIS)")
                SourceLicenseRow(title: "Boundaries",
                                 attribution: "USGS PAD-US · USDA Forest Service · National Park Service",
                                 detail: "Agency and protected-area boundaries are included where available and accurate for the installed region.")
            } header: {
                Text("Map data")
            } footer: {
                Text("Map data © OpenStreetMap contributors, available under ODbL. USGS, USDA Forest Service, and National Park Service materials are used under their respective terms.")
            }
            Section("Rendering") {
                SourceLicenseRow(title: "Renderers",
                                 attribution: "MapLibre Native · MapLibre GL JS",
                                 detail: "Open-source native and web map rendering libraries.")
            }
        }
        .navigationTitle("Data Sources")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct StorageUsageScreen: View {
    @EnvironmentObject private var library: MapLibrary
    @ObservedObject var packStore: OfflinePackStore
    @State private var pendingDelete: StorageDeleteTarget?
    @State private var snapshot: StorageSnapshot?
    @State private var storageRefreshToken = 0
    @State private var routeOwnershipSignature = ""

    private enum StorageDeleteTarget: Identifiable {
        case map(MapRecord), pack(InstalledRegionPack)
        var id: String {
            switch self {
            case .map(let value): "map-\(value.id)"
            case .pack(let value): "pack-\(value.id)"
            }
        }
        var title: String {
            switch self {
            case .map(let value): value.name
            case .pack(let value): value.name
            }
        }
        var kind: String {
            switch self { case .map: "offline map"; case .pack: "installed region data" }
        }
    }

    private var ownerRows: [StorageSnapshot.Row] {
        (snapshot?.rows.filter { $0.kind == .region || $0.kind == .importedMap } ?? [])
            .sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
    }
    private var aggregateRows: [StorageSnapshot.Row] {
        snapshot?.rows.filter { $0.kind == .unassignedRoutes || $0.kind == .sharedRouteStore } ?? []
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func removableTarget(for row: StorageSnapshot.Row) -> StorageDeleteTarget? {
        switch row.kind {
        case .importedMap:
            guard let raw = row.id.split(separator: ":").last,
                  let id = UUID(uuidString: String(raw)),
                  let map = library.maps.first(where: { $0.id == id }) else { return nil }
            return .map(map)
        case .region:
            guard let regionID = row.regionID,
                  let pack = packStore.packs.first(where: { $0.id == regionID }) else { return nil }
            return .pack(pack)
        case .unassignedRoutes, .sharedRouteStore:
            return nil
        }
    }

    private func removalAction(for row: StorageSnapshot.Row) -> (() -> Void)? {
        guard let target = removableTarget(for: row) else { return nil }
        return { pendingDelete = target }
    }

    private func confirmRemoval(_ target: StorageDeleteTarget) {
        switch target {
        case .map(let map): library.delete(map)
        case .pack(let pack): packStore.remove(pack)
        }
        pendingDelete = nil
    }

    private func removalExplanation(for target: StorageDeleteTarget) -> String {
        switch target {
        case .map:
            "The map will be removed. Any saved routes will remain in your library and show that their map is unavailable."
        case .pack:
            "Downloaded region data will be removed. Embedded bundled data, when present, remains on this device."
        }
    }

    private func inlineRemovalConfirmation(for target: StorageDeleteTarget) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Remove \(target.title)?")
                .font(.subheadline.weight(.semibold))
            Text(removalExplanation(for: target))
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button("Cancel", role: .cancel) { pendingDelete = nil }
                Spacer()
                Button("Remove \(target.kind)", role: .destructive) { confirmRemoval(target) }
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
    }

    private func detail(for row: StorageSnapshot.Row) -> String {
        var parts: [String] = []
        switch row.kind {
        case .region:
            parts.append("Region map and layers")
            var provenance: [String] = []
            if let bundled = row.bundledBytes { provenance.append("embedded \(formattedBytes(bundled))") }
            if let installed = row.installedBytes { provenance.append("installed \(formattedBytes(installed))") }
            if !provenance.isEmpty { parts.append(provenance.joined(separator: " · ")) }
            parts.append("includes any owned route files")
        case .importedMap:
            parts.append("Imported map")
            parts.append("includes any owned route files")
        case .unassignedRoutes:
            parts.append("Saved routes without one safe owner")
        case .sharedRouteStore:
            parts.append("Shared route index and legacy store data")
        }
        if row.isPartial { parts.append("partial inventory") }
        if row.usesLogicalSizeFallback { parts.append("logical sizes where allocation is unavailable") }
        return parts.joined(separator: " · ")
    }

    private var ownershipSignature: String {
        library.routes.map { route in
            "\(route.id)=\(library.ownerMap(for: route)?.id.uuidString ?? "unassigned")"
        }.joined(separator: "|")
    }

    var body: some View {
        List {
            Section {
                if let snapshot {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Offline maps and route storage").font(.headline)
                            Spacer()
                            Text(formattedBytes(snapshot.totalBytes))
                                .font(.title3.weight(.semibold)).monospacedDigit()
                        }
                        if snapshot.isPartial {
                            Label("Some managed files could not be read; this total is partial.", systemImage: "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        if snapshot.usesLogicalSizeFallback {
                            Text("Logical file sizes are used only where allocated size is unavailable.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Text("Allocated regular files in managed map and route stores. App binaries, generic caches, and APFS shared extents are outside this scoped total.")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical, 5)
                } else {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Calculating offline map and route storage…")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
                    .accessibilityElement(children: .combine)
                }
            }

            if let snapshot {
                if !ownerRows.isEmpty {
                    Section("Offline maps") {
                        ForEach(ownerRows) { row in
                            VStack(alignment: .leading, spacing: 6) {
                                StorageRow(name: row.name, detail: nil,
                                           bytes: row.bytes)
                                if let target = removableTarget(for: row), pendingDelete?.id == target.id {
                                    inlineRemovalConfirmation(for: target)
                                }
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if let remove = removalAction(for: row) {
                                    Button(action: remove) { Label("Remove", systemImage: "trash") }
                                        .tint(.red)
                                }
                            }
                            .accessibilityActions {
                                if removalAction(for: row) != nil {
                                    Button("Request removal") { pendingDelete = removableTarget(for: row) }
                                }
                            }
                        }
                    }
                }
                if !aggregateRows.isEmpty {
                    Section("Route storage") {
                        ForEach(aggregateRows) { row in
                            StorageRow(name: row.name, detail: detail(for: row),
                                       bytes: row.bytes)
                        }
                    }
                }
                if snapshot.rows.isEmpty {
                    ContentUnavailableView("No TrailMap data", systemImage: "internaldrive",
                                           description: Text("Installed maps and saved routes will appear here."))
                        .listRowBackground(Color.clear)
                }
            }
        }
        .navigationTitle("Offline Maps and Route Storage")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: storageRefreshToken) {
            let captured = await StorageSnapshot.capture(library: library, packStore: packStore)
            guard !Task.isCancelled else { return }
            snapshot = captured
            routeOwnershipSignature = ownershipSignature
        }
        .onReceive(library.$maps.dropFirst()) { _ in storageRefreshToken += 1 }
        .onReceive(library.$routes.dropFirst()) { _ in storageRefreshToken += 1 }
        .onReceive(packStore.$packs.dropFirst()) { _ in storageRefreshToken += 1 }
        .onReceive(library.objectWillChange.debounce(for: .milliseconds(250), scheduler: DispatchQueue.main)) { _ in
            // Relinking does not necessarily replace the route array. Refresh only
            // when ownership actually changed so location updates cannot trigger
            // repeated recursive storage scans.
            let signature = ownershipSignature
            guard !signature.isEmpty, signature != routeOwnershipSignature else { return }
            routeOwnershipSignature = signature
            storageRefreshToken += 1
        }

    }
}

private struct StorageRow: View {
    let name: String
    let detail: String?
    let bytes: Int64
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.body.weight(.medium)).lineLimit(1)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

extension MapLibrary {
    func navigationMap(for route: TrailRoute) -> MapRecord? {
        let coordinates = routeCoordinates(for: route)
        func available(_ map: MapRecord) -> Bool {
            if let source = RegionMapRegistry.source(for: map.regionID) {
                let declared = [source.pmtilesURL, source.pdfURL].compactMap { $0 }
                return !declared.isEmpty && declared.contains { FileManager.default.fileExists(atPath: $0.path) }
            }
            return FileManager.default.fileExists(atPath: url(map).path)
        }
        func covers(_ map: MapRecord) -> Bool {
            routeCoverage(coordinates: coordinates, on: map) == .full
        }

        if let linked = linkedMap(for: route), available(linked), covers(linked) { return linked }
        let linkedID = linkedMap(for: route)?.id
        return sortedMaps.first { $0.id != linkedID && available($0) && covers($0) }
    }
}

private enum LibraryMapKind: String, CaseIterable {
    case geoPDF = "GeoPDF", standard = "Standard", ultralight = "Ultralight", thruHike = "Thru-hike"
    init(_ map: MapRecord) {
        let source = RegionMapRegistry.source(for: map.regionID)
        if source?.pmtilesURL == nil && map.checksum?.hasPrefix("pack:") != true { self = .geoPDF } else {
            switch source?.packKind ?? .standard {
            case .standard: self = .standard
            case .ultralight: self = .ultralight
            case .thruHike: self = .thruHike
            }
        }
    }
}

struct LibraryScreen: View {
    let showOfflinePacks: () -> Void
    let openInNavigate: (MapRecord) -> Void
    let openInCreate: (MapRecord) -> Void
    let editRoute: (TrailRoute) -> Void
    let navigateRoute: (TrailRoute) -> Bool
    let removeMap: (MapRecord) -> Void
    @ObservedObject var packStore: OfflinePackStore
    @EnvironmentObject var library: MapLibrary
    @AppStorage(DisplayUnits.distancePreferenceKey) private var distanceUnitRaw = DisplayDistanceUnit.miles.rawValue
    @AppStorage(DisplayUnits.elevationPreferenceKey) private var elevationUnitRaw = DisplayElevationUnit.feet.rawValue
    @State private var importing = false
    @State private var importingRoutes = false
    @State private var search = ""
    @State private var renaming: MapRecord?
    @State private var newName = ""
    @State private var deleting: MapRecord?
    @State private var details: MapRecord?
    @State private var routeDetails: TrailRoute?
    @State private var deletingRoute: TrailRoute?
    @State private var shareItem: RouteShareItem?
    @State private var expandedMaps: Set<UUID> = []
    @State private var expandedRouteGroups: Set<String> = []
    @State private var unassignedRoutesExpanded = false
    @State private var includedBrowserMap: MapRecord?
    @State private var filter: LibraryMapKind?
    @State private var sortByFilename = false

    /// Library type classification: GeoPDF imports versus generated pack
    /// kinds. Kept private to the Library; the canonical pack semantics live
    /// on RegionMapSource/MapPackKind.
    /// Filename sort key: the original import filename, except pack-installed
    /// maps whose rows all read the literal manifest.json use their stable
    /// region ID instead. Never the synthetic record filename.
    private func filenameSortKey(_ map: MapRecord) -> String {
        if let original = map.originalFilename, original != "manifest.json" { return original }
        return map.regionID ?? map.originalFilename ?? map.name
    }

    private var displayUnits: DisplayUnits {
        DisplayUnits(distance: DisplayDistanceUnit(rawValue: distanceUnitRaw) ?? DisplayUnits.fallback.distance,
                     elevation: DisplayElevationUnit(rawValue: elevationUnitRaw) ?? DisplayUnits.fallback.elevation)
    }
    private func routesLinked(to map: MapRecord) -> [TrailRoute] {
        library.routesOwned(by: map)
    }
    private func routeMatchesSearch(_ route: TrailRoute) -> Bool {
        search.isEmpty || route.name.localizedCaseInsensitiveContains(search)
    }
    private var visible: [MapRecord] {
        let filtered = library.sortedMaps.filter { map in
            if let filter, LibraryMapKind(map) != filter { return false }
            guard !search.isEmpty else { return true }
            if map.name.localizedCaseInsensitiveContains(search) { return true }
            if routesLinked(to: map).contains(where: routeMatchesSearch) { return true }
            return library.includedRouteSummaries(for: map).contains { $0.name.localizedCaseInsensitiveContains(search) }
        }
        guard sortByFilename else { return filtered }
        return filtered.sorted {
            let order = filenameSortKey($0).localizedStandardCompare(filenameSortKey($1))
            return order == .orderedSame ? $0.name < $1.name : order == .orderedAscending
        }
    }
    /// Routes linked to `map`, sorted by name and filtered by the search field.
    private func routesFor(_ map: MapRecord) -> [TrailRoute] {
        routesLinked(to: map)
            .filter { search.isEmpty || map.name.localizedCaseInsensitiveContains(search) || routeMatchesSearch($0) }
    }
    /// Custom routes with no safe single owner or whose explicitly linked map is missing.
    private var unassignedRoutes: [TrailRoute] {
        library.unassignedCustomRoutes()
            .filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
    }
    /// Leaf rows carry a quiet dash where expandable rows show a chevron.
    private var listDash: some View {
        Text("-").font(.caption.weight(.semibold)).foregroundStyle(Palette.secondary)
            .accessibilityHidden(true)
    }

    private func distanceLabel(_ meters: Double) -> String {
        displayUnits.routeDistanceSummary(meters: meters)
    }
    private func gainLabel(_ meters: Double) -> String {
        displayUnits.routeGainSummary(meters: meters)
    }
    var body: some View {
        NavigationStack {
            ZStack {
                Palette.charcoal.ignoresSafeArea()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Maps").font(.largeTitle.bold()).foregroundStyle(Palette.text)
                            }
                            Spacer()
                            Menu {
                                Button {
                                    filter = nil
                                } label: {
                                    Label("All maps", systemImage: filter == nil ? "checkmark" : "circle")
                                }
                                ForEach(LibraryMapKind.allCases, id: \.self) { kind in
                                    Button {
                                        filter = kind
                                    } label: {
                                        Label(kind.rawValue, systemImage: filter == kind ? "checkmark" : "circle")
                                    }
                                }
                                Divider()
                                Button {
                                    sortByFilename.toggle()
                                } label: {
                                    Label("Sort by filename", systemImage: sortByFilename ? "checkmark" : "circle")
                                }
                            } label: {
                                Image(systemName: "line.3.horizontal.decrease.circle").font(.title2.weight(.semibold)).frame(width: 44,height: 44)
                                    .background(.black.opacity(0.18), in: Circle())
                            }.tint(Palette.orange).accessibilityLabel("Filters")
                                .accessibilityIdentifier("library.filters")
                            Menu {
                                Button("Import map (PDF)", systemImage: "map") { importing = true }
                                Button("Import route", systemImage: "point.topleft.down.to.point.bottomright.curvepath") { importingRoutes = true }
                                Button("Import Offline Region Maps", systemImage: "square.and.arrow.down") { showOfflinePacks() }
                            } label: {
                                Image(systemName: "plus").font(.title2.weight(.semibold)).frame(width: 44,height: 44)
                                    .background(.black.opacity(0.18), in: Circle())
                            }.tint(Palette.orange).accessibilityLabel("Import or add")
                        }
                        if !packStore.transfers.isEmpty {
                            transferList
                        }
                        if library.maps.isEmpty {
                            VStack(alignment: .leading, spacing: 16) {
                                Image(systemName: "map").font(.system(size: 40)).foregroundStyle(Palette.orange)
                                Text("Your offline maps").font(.title2.bold())
                                Text("Import a CalTopo GeoPDF from Files, the Share Sheet, or computer file transfer.")
                                    .foregroundStyle(Palette.secondary)
                                Button("Import Map") { importing = true }.buttonStyle(.borderedProminent).tint(Palette.orange)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                                .padding(24).background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 20))
                                .padding(.top, 24)
                        } else {
                            HStack(spacing: 8) {
                                Image(systemName: "magnifyingglass")
                                    .foregroundStyle(Palette.secondary)
                                    .accessibilityHidden(true)
                                TextField("Search maps and routes", text: $search)
                                    .accessibilityIdentifier("library.search")
                            }
                            .font(.subheadline)
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .background(.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 10))
                            let nearby = visible.filter { library.isAtLocation($0) }
                            let other = visible.filter { !library.isAtLocation($0) }
                            if !nearby.isEmpty {
                                Text("At Your Location")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .textCase(.uppercase)
                                mapList(nearby)
                            }
                            if !other.isEmpty {
                                Text("Library")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .textCase(.uppercase)
                                mapList(other)
                            }
                            if !unassignedRoutes.isEmpty {
                                unassignedRoutesSection
                            }
                        }
                    }.padding(16)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): library.importFiles(urls)
                case .failure(let error): library.message = error.localizedDescription
                }
            }
            .fileImporter(isPresented: $importingRoutes, allowedContentTypes: [.trailMapRoute, .json], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): library.importRouteFiles(urls)
                case .failure(let error): library.message = error.localizedDescription
                }
            }
            .alert("Import or library issue", isPresented: Binding(get: { library.message != nil }, set: { if !$0 { library.message = nil } })) {
                Button("OK") { library.message = nil }
            } message: { Text(library.message ?? "") }
            .alert("Rename map", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $newName)
                Button("Save") { if let map = renaming { library.rename(map, to: newName) }; renaming = nil }
                Button("Cancel", role: .cancel) { renaming = nil }
            }
             .confirmationDialog("Delete map?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button("Delete map", role: .destructive) { if let map = deleting { removeMap(map) }; deleting = nil }
                Button("Cancel", role: .cancel) { deleting = nil }
            } message: {
                if deleting?.checksum?.hasPrefix("pack:") == true {
                    Text("Delete \(deleting?.name ?? "this map")? Included package routes will be removed with it. Your custom routes will be preserved and relink if the package is installed again.")
                } else {
                    Text("Delete \(deleting?.name ?? "this map")? The imported map and its local cache will be removed. Custom routes will be preserved.")
                }
            }
            .confirmationDialog("Delete route?", isPresented: Binding(get: { deletingRoute != nil }, set: { if !$0 { deletingRoute = nil } }), titleVisibility: .visible) {
                Button("Delete route", role: .destructive) { if let route = deletingRoute { library.deleteRoute(route) }; deletingRoute = nil }
                Button("Cancel", role: .cancel) { deletingRoute = nil }
            } message: { Text("Delete \(deletingRoute?.name ?? "this route") from this device?") }
            .sheet(item: $details) { map in
                NavigationStack {
                    Form {
                        LabeledContent("Name", value: map.name)
                        if let original = map.originalFilename { LabeledContent("Original file", value: original) }
                        LabeledContent("Map width", value: "\(Int(map.reference.box.width)) pt")
                        LabeledContent("Map height", value: "\(Int(map.reference.box.height)) pt")
                        LabeledContent("Status", value: "Ready")
                    }.navigationTitle("Map details")
                        .toolbar { Button("Done") { details = nil } }
                }.presentationDetents([.medium])
            }
            .sheet(item: $routeDetails) { route in
                NavigationStack {
                    List {
                        Section("Route") {
                            LabeledContent("Name", value: route.name)
                            LabeledContent("Segments", value: "\(route.segments.count)")
                            LabeledContent("Pins", value: "\(route.pins.count)")
                            if route.segments.contains(where: { $0.points.count > 1 }) {
                                Button("Edit route", systemImage: "pencil") {
                                    routeDetails = nil
                                    editRoute(route)
                                }
                            }
                            Button("Open in Map", systemImage: "map") {
                                if navigateRoute(route) { routeDetails = nil }
                            }
                            if library.navigationMap(for: route) == nil {
                                Label("Offline map needed", systemImage: "map")
                                    .foregroundStyle(.secondary)
                            }
                            Button("Share route", systemImage: "square.and.arrow.up") {
                                do { shareItem = RouteShareItem(url: try library.routeShareFile(route)) }
                                catch { library.message = "The route could not be exported." }
                            }
                        }
                        ForEach(route.segments) { segment in
                            Section(segment.name) {
                                LabeledContent("Points", value: "\(segment.points.count)")
                                LabeledContent("Route geometry", value: "\(segment.geometry?.count ?? 0) coordinates")
                                LabeledContent("Color", value: segment.color.uppercased())
                                if let elevation = segment.elevation {
                                    if let distance = elevation.distanceMeters {
                                        LabeledContent("Distance", value: displayUnits.routeDistanceSummary(meters: distance))
                                    }
                                    if let gain = elevation.gainMeters {
                                        LabeledContent("Elevation gain", value: displayUnits.routeGainSummary(meters: gain))
                                    }
                                    if let loss = elevation.lossMeters {
                                        LabeledContent("Elevation loss", value: displayUnits.routeLossSummary(meters: loss))
                                    }
                                    LabeledContent("Profile samples", value: "\(elevation.samples.count)")
                                }
                            }
                        }
                        Section("Elevation profile") {
                            if route.segments.contains(where: { $0.elevation?.samples.contains(where: { $0.elevationMeters != nil }) == true }) {
                                SavedRouteProfile(segments: route.segments)
                                    .frame(height: 180)
                                    .accessibilityElement(children: .ignore)
                                    .accessibilityIdentifier("planner.savedProfile")
                                    .accessibilityLabel("Elevation profile across all saved route segments")
                            } else {
                                Label("Elevation profile unavailable for this route", systemImage: "mountain.2")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if !route.pins.isEmpty {
                            Section("Pins") {
                                ForEach(route.pins) { pin in
                                    Label(pin.name.isEmpty ? pin.icon.capitalized : pin.name, systemImage: symbolForRoutePin(pin.icon))
                                }
                            }
                        }
                    }.navigationTitle("Route details")
                        .toolbar { Button("Done") { routeDetails = nil } }
                }.presentationDetents([.medium, .large])
            }
            .sheet(item: $shareItem) { item in
                ActivityShareSheet(url: item.url) { shareItem = nil }
            }
            .sheet(item: $includedBrowserMap) { map in
                let summaries = library.includedRouteSummaries(for: map)
                NavigationRoutePickerSheet(routes: summaries.map {
                    NavigationRouteChoice(id: $0.typedID, name: $0.name,
                                          distanceMeters: $0.distanceMeters, gainMeters: $0.gainMeters,
                                          customRoute: nil, includedRoute: $0)
                }, selectedRouteID: nil, showsCustomContent: false) { choice in
                    guard let summary = choice.includedRoute, let regionID = map.regionID,
                          let route = summary.trailRoute(regionID: regionID, revision: library.includedCatalog(for: map)?.revision) else { return }
                    _ = navigateRoute(route)
                }
                .preferredColorScheme(.dark)
            }
        }
    }
    private func mapList(_ maps: [MapRecord]) -> some View {
        VStack(spacing: 0) {
            ForEach(maps) { map in
                mapGroup(map)
                if map.id != maps.last?.id {
                    Divider().padding(.leading, 80)
                }
            }
        }
    }

    /// In-progress downloads and updates appear as leaf rows in the Library
    /// list itself, with the same dash/icon/row geometry as installed maps.
    private var transferList: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(packStore.transfers.count == 1 ? "Download" : "Downloads")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .padding(.bottom, 2)
            ForEach(Array(packStore.transfers.enumerated()), id: \.element.id) { index, transfer in
                transferRow(transfer)
                if index != packStore.transfers.count - 1 {
                    Divider().padding(.leading, 80)
                }
            }
        }
    }

    private func transferRow(_ transfer: MapPackTransfer) -> some View {
        HStack(spacing: 3) {
            listDash
                .frame(width: 44, height: 44)
            HStack(spacing: 3) {
                RegionIconLookup.decorativeIcon(forRegionID: transfer.id, pointSize: 22)
                    .foregroundStyle(Palette.orange)
                    .frame(width: 30, height: 36)
                VStack(alignment: .leading, spacing: 5) {
                    Text(transfer.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(Palette.text)
                        .lineLimit(2)
                    if transfer.error != nil {
                        Text(transfer.statusText)
                            .font(.caption)
                            .foregroundStyle(Palette.orange)
                            .lineLimit(2)
                    } else {
                        ProgressView(value: transfer.phase == .downloading ? transfer.progress : nil,
                                     total: 1)
                            .progressViewStyle(.linear)
                            .tint(Palette.orange)
                            .accessibilityLabel("\(transfer.name) transfer progress")
                            .accessibilityValue(transfer.statusText)
                        Text(transfer.statusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 2)
                Spacer(minLength: 8)
                Button(transfer.error == nil ? "Cancel" : "Dismiss") {
                    packStore.cancelOrDismissTransfer(transfer.id)
                }
                .font(.subheadline)
                .foregroundStyle(Palette.secondary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .accessibilityLabel("\(transfer.error == nil ? "Cancel" : "Dismiss") \(transfer.name)")
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.transfer.\(transfer.id)")
    }

    private func mapGroup(_ map: MapRecord) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            mapRow(map)
            if expandedMaps.contains(map.id) || !search.isEmpty {
                routeRows(for: map)
                    .padding(.leading, 80)
                    .padding(.bottom, 4)
            }
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Palette.orange.opacity(library.isAtLocation(map) ? 0.12 : 0)))
        .overlay(alignment: .leading) {
            if library.isAtLocation(map) {
                Capsule().fill(Palette.orange).frame(width: 3, height: 44)
                    .padding(.leading, 3)
                    .accessibilityHidden(true)
            }
        }
    }

    private func routeGroupHeader(_ title: String, count: Int, key: String, systemImage: String) -> some View {
        let expanded = expandedRouteGroups.contains(key)
        return Button {
            if expanded { expandedRouteGroups.remove(key) } else { expandedRouteGroups.insert(key) }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: systemImage).foregroundStyle(Palette.orange).frame(width: 20)
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text)
                Text("\(count)").font(.caption.weight(.semibold)).foregroundStyle(Palette.secondary)
                    .padding(.horizontal, 7).padding(.vertical, 3).background(.white.opacity(0.08), in: Capsule())
                Spacer()
                Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption.weight(.bold)).foregroundStyle(Palette.secondary)
            }
            .padding(.horizontal, 10).frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(count)")
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
        .accessibilityIdentifier("library.routeGroup.\(key)")
    }

    /// Routes belonging to a map, hidden behind collapsed Custom and Included groups.
    private func routeRows(for map: MapRecord) -> some View {
        let custom = routesFor(map)
        let included = library.includedRouteSummaries(for: map)
            .filter { search.isEmpty || map.name.localizedCaseInsensitiveContains(search) || $0.name.localizedCaseInsensitiveContains(search) }
        let customKey = "custom-\(map.id.uuidString)"
        return VStack(alignment: .leading, spacing: 5) {
            if !custom.isEmpty {
                routeGroupHeader("Custom Routes", count: custom.count, key: customKey, systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                if expandedRouteGroups.contains(customKey) || !search.isEmpty {
                    ForEach(custom) { route in routeRow(route, nested: true) }
                        .padding(.leading, 16)
                }
            }
            if !included.isEmpty {
                Button { includedBrowserMap = map } label: {
                    HStack(spacing: 9) {
                        listDash
                        Image(systemName: "magnifyingglass").foregroundStyle(Palette.orange).frame(width: 20)
                        Text("Included Routes").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text)
                        Text("\(included.count)").font(.caption.weight(.semibold)).foregroundStyle(Palette.secondary)
                            .padding(.horizontal, 7).padding(.vertical, 3).background(.white.opacity(0.08), in: Capsule())
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 10).frame(minHeight: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Included Routes, \(included.count)")
                .accessibilityHint("Opens the included route browser for this map")
                .accessibilityIdentifier("library.browseIncluded.\(map.id.uuidString)")
            }
        }
    }

    private var unassignedRoutesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { unassignedRoutesExpanded.toggle() } label: {
                HStack(spacing: 9) {
                    Image(systemName: "map").foregroundStyle(.orange).frame(width: 20)
                    Text("Unassigned Routes").font(.headline).foregroundStyle(Palette.text)
                    Text("\(unassignedRoutes.count)").font(.caption.weight(.semibold)).foregroundStyle(Palette.secondary)
                        .padding(.horizontal, 7).padding(.vertical, 3).background(.white.opacity(0.08), in: Capsule())
                    Spacer()
                    Image(systemName: unassignedRoutesExpanded ? "chevron.up" : "chevron.down").font(.caption.weight(.bold)).foregroundStyle(Palette.secondary)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Unassigned Routes, \(unassignedRoutes.count)")
            .accessibilityValue(unassignedRoutesExpanded ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("library.unassignedRoutes.header")
            if unassignedRoutesExpanded || !search.isEmpty {
                ForEach(unassignedRoutes) { route in routeRow(route) }
            }
        }.padding(.top, 6)
    }

    /// Custom route rows. Rows nested under their owning map's group drop the
    /// owner subtitle and stats (the map context is already visible) and use a
    /// compact icon; unassigned rows keep the full treatment.
    private func routeRow(_ route: TrailRoute, nested: Bool = false) -> some View {
        Button { routeDetails = route } label: {
            HStack(spacing: 12) {
                listDash
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                    .foregroundStyle(Palette.orange)
                    .frame(width: nested ? 28 : 42, height: nested ? 28 : 42)
                    .background(.black.opacity(0.2), in: RoundedRectangle(cornerRadius: nested ? 7 : 10))
                VStack(alignment: .leading, spacing: 4) {
                    Text(route.name).foregroundStyle(Palette.text).font(.headline).lineLimit(1)
                    if !nested {
                        if let map = library.ownerMap(for: route) { Text(map.name).foregroundStyle(Palette.secondary).font(.caption) }
                        else if library.hasMissingLinkedMap(for: route) { Text("Map not installed").foregroundStyle(.orange).font(.caption) }
                        if let distance = route.summaryDistanceMeters, let gain = route.summaryGainMeters {
                            Text("\(distanceLabel(distance)) · \(gainLabel(gain)) · \(route.segments.count) segments · \(route.pins.count) pins")
                                .foregroundStyle(Palette.secondary).font(.caption)
                        } else {
                            Text("\(route.segments.count) segments · \(route.pins.count) pins")
                                .foregroundStyle(Palette.secondary).font(.caption)
                        }
                    }
                }
                Spacer()
                Menu {
                    Button("Share route", systemImage: "square.and.arrow.up") {
                        do { shareItem = RouteShareItem(url: try library.routeShareFile(route)) }
                        catch { library.message = "The route could not be exported." }
                    }
                    Button("View route data", systemImage: "info.circle") { routeDetails = route }
                    Button("Delete route", systemImage: "trash", role: .destructive) { deletingRoute = route }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3).foregroundStyle(Palette.secondary)
                        .frame(width: 36, height: 44)
                }.accessibilityLabel("Actions for route \(route.name)")
            }.padding(.horizontal, 8).padding(.vertical, 9)
        }.buttonStyle(.plain)
        .accessibilityIdentifier("library.route.\(route.id)")
    }
    /// Rounded-square type backdrop: distinct SF symbols for the ultralight
    /// and thru-hike pack classes, the existing region icon for everything
    /// else.
    @ViewBuilder private func mapKindIcon(_ map: MapRecord) -> some View {
        let kind = LibraryMapKind(map)
        Group {
            switch kind {
            case .ultralight:
                Image(systemName: "leaf")
                    .font(.system(size: 15, weight: .semibold))
            case .thruHike:
                Image(systemName: "figure.hiking")
                    .font(.system(size: 15, weight: .semibold))
            default:
                RegionIconLookup.decorativeIcon(forRegionID: map.regionID, pointSize: 22)
            }
        }
        .foregroundStyle(Palette.orange)
        .frame(width: 34, height: 34)
        .background(Palette.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .accessibilityHidden(true)
    }

    private func mapRow(_ map: MapRecord) -> some View {
        HStack(spacing: 3) {
            let customCount = routesLinked(to: map).count
            let includedCount = library.includedRouteSummaries(for: map).count
            let isPack = RegionMapRegistry.source(for: map.regionID)?.pmtilesURL != nil
                || map.checksum?.hasPrefix("pack:") == true
            if customCount + includedCount > 0 {
                Button {
                    if expandedMaps.contains(map.id) { expandedMaps.remove(map.id) } else { expandedMaps.insert(map.id) }
                } label: {
                    Image(systemName: expandedMaps.contains(map.id) ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Palette.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel((expandedMaps.contains(map.id) ? "Hide routes for " : "Show routes for ") + map.name)
                .accessibilityValue(expandedMaps.contains(map.id) ? "Expanded" : "Collapsed")
                .accessibilityHint("Shows or hides routes grouped under this map")
                .accessibilityIdentifier("library.mapRoutes.\(map.id.uuidString)")
            } else {
                // Keep map titles aligned without exposing a phantom control.
                listDash
                    .frame(width: 44, height: 44)
            }
            Button { openInNavigate(map) } label: {
                HStack(spacing: 12) {
                    mapKindIcon(map)
                        .frame(width: 30, height: 36)
                    Text(map.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    Text(isPack ? "Pack" : "GeoPDF")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(isPack ? Palette.orange : Palette.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.white.opacity(0.08), in: Capsule())
                        .fixedSize()
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(library.isAtLocation(map) ? "At your location" : "")
            Menu {
                Button("Open in Map", systemImage: "map") { openInNavigate(map) }
                Button("Open in Create", systemImage: "map") { openInCreate(map) }
                Button("Rename", systemImage: "pencil") { newName = map.name; renaming = map }
                Button("Details", systemImage: "info.circle") { details = map }
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = map }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44)
            }.accessibilityLabel("Actions for \(map.name)")
        }
        .padding(.vertical, 1)
        .accessibilityIdentifier("library.map.\(map.id.uuidString)")
    }
}

private struct RouteShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

/// Searchable installed-map chooser shared by Navigate and Create. Selection
/// is only reported to the parent; the parent acts once the sheet finishes
/// dismissing so an unsaved Create draft still funnels through the existing
/// save/discard switch prompt.
private struct InstalledMapPicker: View {
    let maps: [MapRecord]
    let selectedID: UUID
    let onSelect: (MapRecord) -> Void
    @State private var search = ""

    private var matching: [MapRecord] {
        maps.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List {
            if matching.isEmpty {
                Text(search.isEmpty ? "No offline maps installed." : "No maps match \"\(search)\".")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(matching) { candidate in
                    Button {
                        onSelect(candidate)
                    } label: {
                        HStack(spacing: 10) {
                            RegionIconLookup.decorativeIcon(forRegionID: candidate.regionID, pointSize: 16)
                                .foregroundStyle(Palette.orange)
                            Text(candidate.name)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 4)
                            Text(LibraryMapKind(candidate).rawValue)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.white.opacity(0.08), in: Capsule())
                                .fixedSize()
                            if candidate.id == selectedID {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Palette.orange)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(candidate.name)
                    .accessibilityValue(candidate.id == selectedID ? "Current map" : "")
                }
            }
        }
        .navigationTitle("Choose Map")
        .searchable(text: $search, prompt: "Search installed maps")
    }
}

private struct ActivityShareSheet: UIViewControllerRepresentable {
    let url: URL
    let onDismiss: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in
            DispatchQueue.main.async { onDismiss() }
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

private struct TahoePlacePicker: View {
    let places: [TahoeResources.Place]
    var routes: [NavigationRouteChoice] = []
    var selectRoute: ((NavigationRouteChoice) -> Void)? = nil
    let select: (TahoeResources.Place) -> Void
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @Environment(\.dismiss) private var dismiss

    private func displayKind(_ place: TahoeResources.Place) -> String? {
        place.kind?.replacingOccurrences(of: "_", with: " ")
    }

    private var matching: [TahoeResources.Place] {
        var seen = Set<String>()
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return places.filter { place in
            let fields = [place.name, place.kind ?? "", displayKind(place) ?? ""] + (place.aliases ?? [])
            guard search.isEmpty || fields.contains(where: { $0.localizedStandardContains(search) }) else { return false }
            return seen.insert(place.id).inserted
        }
    }

    /// Route results only appear once the user types: an empty query would
    /// duplicate the dedicated route picker wholesale instead of aiding search.
    private var matchingRoutes: [NavigationRouteChoice] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !search.isEmpty else { return [] }
        return routes.filter { $0.name.localizedStandardContains(search) }
    }

    private var coordinateTarget: TahoeResources.Place? {
        let pieces = query.split(separator: ",")
        guard pieces.count == 2,
              let latitude = Double(pieces[0].trimmingCharacters(in: .whitespaces)),
              let longitude = Double(pieces[1].trimmingCharacters(in: .whitespaces)),
              (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        return TahoeResources.Place(name: "Coordinates", coordinate: [longitude, latitude])
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Place or latitude, longitude", text: $query)
                        .focused($searchFocused)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.search)
                        .accessibilityLabel("Search places")
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 12).frame(minHeight: 44)
                .background(.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 12))
                .padding()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if !matchingRoutes.isEmpty {
                            Text("Routes")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 16)
                                .padding(.top, 8)
                                .padding(.bottom, 2)
                            ForEach(matchingRoutes) { route in routeRow(route) }
                        }
                        if let target = coordinateTarget { placeRow(target, icon: "location") }
                        ForEach(matching) { place in placeRow(place, icon: "mappin") }
                        if matching.isEmpty && matchingRoutes.isEmpty && coordinateTarget == nil {
                            Text(query.isEmpty ? "No places available." : "No places or routes match “\(query)”.")
                                .font(.subheadline).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity).padding(.vertical, 32)
                        }
                    }
                }
            }
            .background(Palette.charcoal)
            .navigationTitle("Find a place")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onAppear { searchFocused = true }
        }
    }

    private func placeRow(_ place: TahoeResources.Place, icon: String) -> some View {
        Button { select(place) } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).foregroundStyle(Palette.orange).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(place.name).foregroundStyle(.primary)
                    if let kind = displayKind(place) {
                        Text(kind).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16).frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(place.name)
        .accessibilityHint(displayKind(place) ?? "Place")
    }

    /// Route results open the same preview-and-Select confirmation the Route
    /// Explorer uses, so a searched route never drops straight onto the map
    /// without a way to start it.
    private func routeRow(_ route: NavigationRouteChoice) -> some View {
        Button { selectRoute?(route) } label: {
            HStack(spacing: 10) {
                Image(systemName: route.customRoute != nil ? "point.topleft.down.to.point.bottomright.curvepath" : "map.fill")
                    .foregroundStyle(Palette.orange).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(route.name)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text((route.customRoute != nil ? "Custom" : "Included") + " route")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16).frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(route.name)
        .accessibilityHint("Route. Previews the route with a select action")
        .accessibilityIdentifier("search.route.\(route.id)")
    }
}

/// Elevation graph for the saved-route details sheet. Reuses the live plot so
/// the saved profile gets the same elevation/distance axis labels.
private struct SavedRouteProfile: View {
    let segments: [TrailSegment]
    @AppStorage(DisplayUnits.distancePreferenceKey) private var distanceUnitRaw = DisplayDistanceUnit.miles.rawValue
    @AppStorage(DisplayUnits.elevationPreferenceKey) private var elevationUnitRaw = DisplayElevationUnit.feet.rawValue
    @State private var scrub: Double? = nil
    private var displayUnits: DisplayUnits {
        DisplayUnits(distance: DisplayDistanceUnit(rawValue: distanceUnitRaw) ?? DisplayUnits.fallback.distance,
                     elevation: DisplayElevationUnit(rawValue: elevationUnitRaw) ?? DisplayUnits.fallback.elevation)
    }
    var body: some View {
        LiveElevationPlot(segments: segments, units: displayUnits, scrub: $scrub)
    }
}

// Resolve the chart and map cursor from the same pair of valid samples.
private func profileHit(_ segments: [TrailSegment], distance: Double) -> (elevation: Double, coordinate: [Double]?)? {
    var offset = 0.0
    for (index, segment) in segments.enumerated() {
        let length = profileLength(of: segment)
        let end = offset + length
        let laterHasLength = segments.dropFirst(index + 1).contains { profileLength(of: $0) > 0 }
        defer { offset = end }
        guard length > 0, distance >= offset, distance <= end else { continue }
        if distance == end && laterHasLength { continue }
        guard segment.visible else { return nil }
        let local = distance - offset
        let samples = segment.elevation?.samples ?? []
        guard let nextIndex = samples.firstIndex(where: { $0.distanceMeters >= local }) else { return nil }
        let next = samples[nextIndex]
        if abs(next.distanceMeters - local) < 0.000001 {
            guard let elevation = next.elevationMeters else { return nil }
            return (elevation, next.coordinates)
        }
        guard nextIndex > 0 else { return nil }
        let previous = samples[nextIndex - 1]
        guard let a = previous.elevationMeters, let b = next.elevationMeters,
              next.distanceMeters > previous.distanceMeters else { return nil }
        let fraction = (local - previous.distanceMeters) / (next.distanceMeters - previous.distanceMeters)
        var coordinate: [Double]?
        if let p = previous.coordinates, let q = next.coordinates, p.count == 2, q.count == 2 {
            coordinate = [p[0] + (q[0] - p[0]) * fraction, p[1] + (q[1] - p[1]) * fraction]
        }
        return (a + (b - a) * fraction, coordinate)
    }
    return nil
}

private struct LiveElevationPlot: View {
    let segments: [TrailSegment]
    let units: DisplayUnits
    @Binding var scrub: Double?
    var selectedPointID: String? = nil
    var onSelectPoint: (String) -> Void = { _ in }

    private let inset: CGFloat = 6
    private let leftAxis: CGFloat = 44
    private let bottomAxis: CGFloat = 16

    private struct Row {
        let segment: TrailSegment
        let offset: Double
        let length: Double
    }
    private struct PointMarker {
        let id: String
        let center: CGPoint
        let color: String
    }

    private var rows: [Row] {
        var offset = 0.0
        return segments.map { segment in
            let length = profileLength(of: segment)
            defer { offset += length }
            return Row(segment: segment, offset: offset, length: length)
        }
    }
    private var totalDistance: Double { max(1, rows.reduce(0) { $0 + $1.length }) }
    private var elevationRange: (low: Double, high: Double)? {
        let values = rows.filter { $0.segment.visible }
            .flatMap { $0.segment.elevation?.samples ?? [] }.compactMap(\.elevationMeters)
        guard let low = values.min(), let high = values.max() else { return nil }
        return (low, high)
    }

    private func plotRect(_ size: CGSize) -> CGRect {
        CGRect(x: leftAxis, y: inset,
               width: max(1, size.width - leftAxis - inset),
               height: max(1, size.height - bottomAxis - inset * 2))
    }
    private func distanceLabel(_ meters: Double) -> String {
        units.graphAxisDistanceLabel(meters: meters)
    }
    private func elevationLabel(_ meters: Double) -> String {
        units.graphAxisElevationLabel(meters: meters)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Canvas { context, size in
                    drawProfile(context: &context, size: size)
                }
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    let plot = plotRect(geo.size)
                    guard plot.width > 0 else { return }
                    let t = (value.location.x - plot.minX) / plot.width
                    scrub = min(max(Double(t) * totalDistance, 0), totalDistance)
                }.onEnded { _ in scrub = nil })
                ForEach(pointMarkers(size: geo.size), id: \.id) { marker in
                    Circle()
                        .fill(Color(hex: marker.color))
                        .frame(width: 10, height: 10)
                        .overlay(Circle().strokeBorder(marker.id == selectedPointID ? Palette.orange : Color.white,
                                                      lineWidth: marker.id == selectedPointID ? 2.5 : 1.5))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                        .onTapGesture { onSelectPoint(marker.id) }
                        .position(marker.center)
                        .accessibilityElement()
                        .accessibilityLabel("Route point on elevation profile")
                }
            }
        }
    }

    // Distance along a segment's line at the route point's projection.
    private func projectedDistance(_ coordinate: [Double], on line: [[Double]], cumulative: [Double]) -> Double? {
        guard coordinate.count == 2 else { return nil }
        let lat0 = coordinate[1] * .pi / 180
        let kx = 111_320.0 * cos(lat0), ky = 110_540.0
        func xy(_ c: [Double]) -> (Double, Double) { (c[0] * kx, c[1] * ky) }
        let p = xy(coordinate)
        var best: Double? = nil
        var bestDistance = Double.greatestFiniteMagnitude
        for index in 1..<line.count {
            let a = line[index - 1], b = line[index]
            guard a.count == 2, b.count == 2 else { continue }
            let leg = TahoeRouting.distance(a, b)
            guard leg > 0 else { continue }
            let (ax, ay) = xy(a), (bx, by) = xy(b)
            let dx = bx - ax, dy = by - ay
            let lengthSquared = dx * dx + dy * dy
            let t = lengthSquared > 0 ? min(max(((p.0 - ax) * dx + (p.1 - ay) * dy) / lengthSquared, 0), 1) : 0
            let distance = hypot(p.0 - (ax + t * dx), p.1 - (ay + t * dy))
            if distance < bestDistance {
                bestDistance = distance
                best = cumulative[index - 1] + t * leg
            }
        }
        return best
    }

    private func pointMarkers(size: CGSize) -> [PointMarker] {
        guard let range = elevationRange else { return [] }
        let low = range.low, span = max(1, range.high - range.low)
        let plot = plotRect(size)
        var markers: [PointMarker] = []
        for row in rows where row.segment.visible {
            let line = row.segment.geometry ?? row.segment.points.map(\.coordinates)
            guard line.count > 1 else { continue }
            var cumulative = [0.0]
            for index in 1..<line.count {
                cumulative.append(cumulative[index - 1] + TahoeRouting.distance(line[index - 1], line[index]))
            }
            guard let lineLength = cumulative.last, lineLength > 0 else { continue }
            for point in row.segment.points {
                guard let local = projectedDistance(point.coordinates, on: line, cumulative: cumulative) else { continue }
                let distance = row.offset + local
                guard distance >= 0, distance <= totalDistance,
                      let elevation = profileHit(segments, distance: distance)?.elevation else { continue }
                let x = plot.minX + plot.width * CGFloat(distance / totalDistance)
                let y = plot.maxY - plot.height * CGFloat((elevation - low) / span)
                markers.append(PointMarker(id: point.id, center: CGPoint(x: x, y: y), color: point.color ?? row.segment.color))
            }
        }
        return markers
    }

    private func drawProfile(context: inout GraphicsContext, size: CGSize) {
        guard let range = elevationRange else { return }
        let low = range.low, span = max(1, range.high - range.low)
        let plot = plotRect(size)
        for index in 0...3 {
            let y = plot.minY + plot.height * CGFloat(index) / 3
            var grid = Path()
            grid.move(to: CGPoint(x: plot.minX, y: y))
            grid.addLine(to: CGPoint(x: plot.maxX, y: y))
            context.stroke(grid, with: .color(.white.opacity(0.08)), lineWidth: 1)
        }
        for index in 0...2 {
            let elevation = low + span * Double(index) / 2
            let y = plot.maxY - plot.height * CGFloat(index) / 2
            context.draw(Text(elevationLabel(elevation)).font(.system(size: 8)).foregroundStyle(.secondary),
                          at: CGPoint(x: plot.minX - 4, y: y), anchor: .trailing)
        }
        for index in 0...4 {
            let distance = totalDistance * Double(index) / 4
            let x = plot.minX + plot.width * CGFloat(index) / 4
            let anchor: UnitPoint = index == 0 ? .leading : index == 4 ? .trailing : .center
            context.draw(Text(distanceLabel(distance)).font(.system(size: 8)).foregroundStyle(.secondary),
                          at: CGPoint(x: x, y: plot.maxY + 9), anchor: anchor)
        }
        for row in rows where row.segment.visible {
            let samples = row.segment.elevation?.samples ?? []
            let legs = row.segment.localLegs ?? []
            var boundaries: [Double] = [0]
            for leg in legs { boundaries.append((boundaries.last ?? 0) + zip(leg.coordinates, leg.coordinates.dropFirst()).reduce(0) { $0 + TahoeRouting.distance($1.0, $1.1) }) }
            if boundaries.count <= 1 { boundaries = [0, profileLength(of: row.segment)] }
            for legIndex in 0..<max(1, boundaries.count - 1) {
                var path = Path()
                var started = false
                for sample in samples {
                    guard sample.distanceMeters >= boundaries[min(legIndex, boundaries.count - 1)] - 0.01,
                          sample.distanceMeters <= boundaries[min(legIndex + 1, boundaries.count - 1)] + 0.01,
                          let elevation = sample.elevationMeters else { started = false; continue }
                    let x = plot.minX + plot.width * CGFloat((row.offset + sample.distanceMeters) / totalDistance)
                    let y = plot.maxY - plot.height * CGFloat((elevation - low) / span)
                    let point = CGPoint(x: x, y: y)
                    if started { path.addLine(to: point) } else { path.move(to: point); started = true }
                }
                context.stroke(path, with: .color(Color(hex: incomingLegColor(row.segment, legIndex: legIndex))),
                               style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            }
        }
        guard let scrub else { return }
        let distance = min(max(scrub, 0), totalDistance)
        let x = plot.minX + plot.width * CGFloat(distance / totalDistance)
        var marker = Path()
        marker.move(to: CGPoint(x: x, y: plot.minY))
        marker.addLine(to: CGPoint(x: x, y: plot.maxY))
        context.stroke(marker, with: .color(Palette.orange.opacity(0.85)), lineWidth: 1.2)
        guard let elevation = profileHit(segments, distance: distance)?.elevation else { return }
        let y = plot.maxY - plot.height * CGFloat((elevation - low) / span)
        let dot = Path(ellipseIn: CGRect(x: x - 4.5, y: y - 4.5, width: 9, height: 9))
        context.fill(dot, with: .color(.white))
        context.stroke(dot, with: .color(Palette.orange), lineWidth: 2)
        let label = "\(units.graphCursorDistanceLabel(meters: distance)) · \(units.graphCursorElevationLabel(meters: elevation))"
        context.draw(Text(label).font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.text),
                      at: CGPoint(x: min(x + 6, plot.maxX - 70), y: plot.minY + 10), anchor: .leading)
    }
}

private extension Color {
    init(hex: String) {
        let value = UInt64(hex.dropFirst().prefix(6), radix: 16) ?? 0xCE5F32
        self.init(.sRGB, red: Double((value >> 16) & 0xff) / 255, green: Double((value >> 8) & 0xff) / 255,
                  blue: Double(value & 0xff) / 255, opacity: 1)
    }
}

struct ActiveMap: View {
    @EnvironmentObject var library: MapLibrary
    @AppStorage(DisplayUnits.distancePreferenceKey) private var distanceUnitRaw = DisplayDistanceUnit.miles.rawValue
    @AppStorage(DisplayUnits.elevationPreferenceKey) private var elevationUnitRaw = DisplayElevationUnit.feet.rawValue
    @AppStorage("mapLabelsVisible") private var mapLabelsVisible = true
    @AppStorage("mapContoursVisible") private var mapContoursVisible = true
    @AppStorage("mapHiddenLayerGroups") private var mapHiddenLayerGroups = ""
    @AppStorage(MapTheme.preferenceKey) private var mapThemeID = MapTheme.classic.rawValue
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let map: MapRecord
    var installedPackRevision: String? = nil
    var isPreview = false
    var goBack: (() -> Void)? = nil
    let openMap: (MapRecord) -> Void
    var editingRoute: TrailRoute? = nil
    @Binding var navigationFrameRequest: NavigationFrameRequest?
    @StateObject private var commands = CanvasCommands()
    @State private var readout = MapReadout()
    @State private var lastState: ViewportState?
    @State private var lastSave = Date.distantPast
    @State private var notice: String?
    @State private var leavePrompt: LeavePrompt?
    @State private var savedSnapshot: TrailRoute?
    @State private var hasPersistedRoute = false
    @State private var draftName = "Untitled Route"
    @State private var draftID = UUID().uuidString
    @State private var openedDraft = false
    @State private var computed: [TrailSegment] = []
    @State private var completedKey: RouteGeometryKey?
    @State private var terrainError = false
    @State private var showTahoePlaces = false
    @State private var mapCenterCoordinate: [Double]?
    @State private var inlineTerrainFailed = false
    @State private var terrainIs3D = false
    @State private var rendererReady = false
    @State private var draftSegments = [TrailSegment(id: UUID().uuidString, name: "Segment 1", color: "#ce5f32", points: [])]
    @State private var activeSegmentIndex = 0
    @State private var selectedPointID: String?
    @State private var selectedPinID: String?
    @State private var showPinEditor = false
    @State private var editHistory = RouteEditHistory()
    @State private var showMapPicker = false
    @State private var pendingMapSelection: MapRecord?
    @State private var pinName = ""
    @State private var pinIcon = "campsite"
    @State private var draftPins: [TrailPin] = []
    @State private var scrubDistance: Double?
    @State private var showPointEditor = false
    @State private var routingMode: TahoeRoutingMode = .magnet
    @State private var editingPointID: String?
    @State private var pointEditorName = ""
    @State private var pointEditorColor = "#CE5F32"
    @State private var pointEditorLat = ""
    @State private var pointEditorLon = ""
    @State private var pointCoordinateError: String?
    @State private var pinEditorLat = ""
    @State private var pinEditorLon = ""
    @State private var pinCoordinateError: String?
    @State private var renamingDraft = false
    @State private var draftRenameText = ""
    @State private var pendingActiveRouteFrame = false
    @State private var routeBlockExpanded = false
    @State private var createElevationExpanded = false
    @State private var showRoutePicker = false
    @State private var navigationScrubDistance: Double?
    @State private var navigateRouteBlockHeight: CGFloat = 0
    @State private var navigateBottomSafeAreaInset: CGFloat = 0
    @State private var directionZoomProbeUsed = false
    @State private var explorerInteraction: RouteExplorerState = .browsing
    @State private var showLayerPanel = false
    @State private var layerSearch = ""
    @State private var explorerDetails: [String: TrailRoute] = [:]
    @State private var explorerDetailsCatalogKey: String?
    @State private var searchedRouteCandidate: RouteExplorerCandidate?
    @State private var explorerRenderCache = RouteExplorerRenderModelCache()
    private let routeColors = routePalette.map(\.color)
    private struct RouteGeometryKey: Hashable {
        let ids: [String]
        let coordinates: [[[Double]]]
        let modes: [[TahoeRoutingMode]]
    }
    private var geometryKey: RouteGeometryKey {
        RouteGeometryKey(ids: draftSegments.map(\.id),
                         coordinates: draftSegments.map { $0.points.map(\.coordinates) },
                         modes: draftSegments.map(\.effectiveDraftLegModes))
    }
    private var displayUnits: DisplayUnits {
        DisplayUnits(distance: DisplayDistanceUnit(rawValue: distanceUnitRaw) ?? DisplayUnits.fallback.distance,
                     elevation: DisplayElevationUnit(rawValue: elevationUnitRaw) ?? DisplayUnits.fallback.elevation)
    }
    private var vectorSource: RegionMapSource? { RegionMapRegistry.source(for: map.regionID) }
    private var navigationTerrainPack: NavigationTerrainPack? {
        guard !inlineTerrainFailed else { return nil }
        #if DEBUG
        // Native QA probes intentionally exercise the production native fallback in Create.
        if isPreview && ProcessInfo.processInfo.arguments.contains("-qa-map-probe") { return nil }
        #endif
        return NavigationTerrainPack.resolve(vectorSource)
    }
    private var compactHeight: Bool { verticalSizeClass == .compact }
    private var hasTerrain: Bool { vectorSource?.terrainURL != nil }
    private var usesVectorMap: Bool { vectorSource?.pmtilesURL != nil }
    private var isGeoPDF: Bool { !usesVectorMap }
    private var effectiveRoutingMode: TahoeRoutingMode { isGeoPDF ? .line : routingMode }
    private var hasRouteLeg: Bool { draftSegments.contains { $0.points.count > 1 } }
    private var hasCurrentProfile: Bool { completedKey == geometryKey && !terrainError }
    private var draftSnapshot: TrailRoute {
        TrailRoute(id: draftID, name: draftName, segments: draftSegments, pins: draftPins)
    }
    private var isPersistedDraft: Bool { hasPersistedRoute && savedSnapshot == draftSnapshot }

    private func normalizedSegmentsForEditing(_ segments: [TrailSegment]) -> [TrailSegment] {
        segments.map { segment in
            guard !segment.points.isEmpty else {
                var copy = segment
                copy.draftLegModes = nil
                return copy
            }
            return segment.preparingDraftLegModes()
        }
    }
    private var displayedSegments: [TrailSegment] {
        guard hasCurrentProfile else {
            return draftSegments.map { segment in
                var copy = segment
                copy.geometry = nil
                copy.localLegs = nil
                return copy
            }
        }
        return zip(draftSegments, computed).map { live, routed in
            var segment = live
            segment.geometry = routed.geometry
            segment.elevation = routed.elevation
            segment.localLegs = routed.localLegs
            return segment
        }
    }
    private enum LeavePrompt {
        case close
        case switchMap(MapRecord)
    }
    private var leavePromptTitle: String {
        if case .switchMap = leavePrompt { return "Change map?" }
        return "Close route editor?"
    }
    private struct SelectionInfo {
        let isPin: Bool
        let icon: String
        let title: String
        let color: String?
        let coordinate: [Double]
    }
    private var selectedPoint: TrailRoutePoint? {
        guard let id = selectedPointID else { return nil }
        return draftSegments.flatMap(\.points).first { $0.id == id }
    }
    private var selectedPin: TrailPin? {
        guard let id = selectedPinID else { return nil }
        return draftPins.first { $0.id == id }
    }
    private var selectionInfo: SelectionInfo? {
        if let pin = selectedPin {
            return SelectionInfo(isPin: true, icon: symbolForRoutePin(pin.icon),
                                 title: pin.name.isEmpty ? "Pin" : pin.name,
                                 color: nil, coordinate: pin.coordinates)
        }
        if let point = selectedPoint,
           let segment = draftSegments.first(where: { $0.points.contains { $0.id == point.id } }) {
            return SelectionInfo(isPin: false, icon: "circle.fill", title: point.name,
                                 color: point.color ?? segment.color, coordinate: point.coordinates)
        }
        return nil
    }
    private var draftHasContent: Bool {
        draftSegments.contains { !$0.points.isEmpty } || !draftPins.isEmpty
    }
    private func savedLine(for segment: TrailSegment) -> [[Double]] {
        if let geometry = segment.geometry, !geometry.isEmpty { return geometry }
        if let legs = segment.localLegs, !legs.isEmpty {
            var line: [[Double]] = []
            for (index, leg) in legs.enumerated() {
                line.append(contentsOf: index == 0 ? leg.coordinates : Array(leg.coordinates.dropFirst()))
            }
            return line
        }
        return segment.points.map(\.coordinates)
    }

    private func routeCanvasSegments(for segments: [TrailSegment], includeControlPoints: Bool, useSavedGeometry: Bool, idPrefix: String = "") -> [CanvasRouteSegment] {
        var overlay: [CanvasRouteSegment] = []
        for (segmentIndex, segment) in segments.enumerated() {
            let points = segment.points.map(\.coordinates)
            let labels = segment.points.map { String($0.order) }
            let colors = segment.points.map { $0.color ?? segment.color }
            let segmentJoinsPrevious = segmentIndex > 0 && !(segment.gapBefore ?? false)
            if let legs = segment.localLegs, !legs.isEmpty {
                for (legIndex, leg) in legs.enumerated() {
                    for (partIndex, part) in leg.resolvedParts.enumerated() {
                        let includePoints = includeControlPoints && legIndex == 0 && partIndex == 0
                        let firstFragment = legIndex == 0 && partIndex == 0
                        overlay.append(CanvasRouteSegment(id: "\(idPrefix)\(segment.id)-\(legIndex)-\(partIndex)",
                                                          color: incomingLegColor(segment, legIndex: legIndex),
                                                          coordinates: part.coordinates,
                                                          pointCoordinates: includePoints ? points : [],
                                                          visible: segment.visible,
                                                          dashed: part.kind != .network,
                                                          pointLabels: includePoints ? labels : [],
                                                          pointColors: includePoints ? colors : [],
                                                          directionRole: .route,
                                                          directionProtectedCoordinates: points,
                                                          joinsPrevious: firstFragment ? segmentJoinsPrevious : true))
                    }
                }
            } else {
                let coordinates = useSavedGeometry ? savedLine(for: segment) : (hasTerrain ? [] : points)
                overlay.append(CanvasRouteSegment(id: idPrefix + segment.id, color: segment.color,
                                                  coordinates: coordinates,
                                                  pointCoordinates: includeControlPoints ? points : [],
                                                  visible: segment.visible,
                                                  pointLabels: includeControlPoints ? labels : [],
                                                  pointColors: includeControlPoints ? colors : [],
                                                  directionRole: .route,
                                                  directionProtectedCoordinates: points,
                                                  joinsPrevious: segmentJoinsPrevious))
            }
        }
        return overlay
    }

    private var routeOverlay: [CanvasRouteSegment] {
        var overlay = routeCanvasSegments(for: displayedSegments, includeControlPoints: true, useSavedGeometry: false)
        if let guide = moveGuide { overlay.append(guide) }
        return overlay
    }

    private var overlappingNavigationRoutes: [TrailRoute] {
        guard !isPreview else { return [] }
        return library.routesOverlapping(map)
    }

    private var navigationRouteChoices: [NavigationRouteChoice] {
        guard !isPreview else { return [] }
        func ordered(_ input: [NavigationRouteChoice]) -> [NavigationRouteChoice] {
            input.sorted {
                let order = $0.name.localizedCaseInsensitiveCompare($1.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
        }
        // `routesOverlapping` is intentionally ownership-scoped by MapLibrary;
        // do not use raw geometry overlap here or explicitly linked routes can
        // leak onto neighboring maps.
        let custom = ordered(overlappingNavigationRoutes.map {
            NavigationRouteChoice(id: $0.id, name: $0.name,
                                  distanceMeters: $0.summaryDistanceMeters, gainMeters: $0.summaryGainMeters,
                                  customRoute: $0, includedRoute: nil)
        })
        let included = ordered(library.includedRouteSummaries(for: map).map {
            NavigationRouteChoice(id: $0.typedID, name: $0.name,
                                  distanceMeters: $0.distanceMeters, gainMeters: $0.gainMeters,
                                  customRoute: nil, includedRoute: $0)
        })
        return custom + included
    }

    private var activeNavigationRoute: TrailRoute? {
        guard !isPreview, let activeRouteID = library.activeRouteID else { return nil }
        return overlappingNavigationRoutes.first { $0.id == activeRouteID }
            ?? library.includedTrailRoute(typedID: activeRouteID)
    }

    private var routeExplorerEffectiveState: RouteExplorerState {
        guard !isPreview, activeNavigationRoute == nil else { return .off }
        // An explicit preview — from a badge tap or a searched route — is a
        // user-initiated confirmation and presents even when the passive
        // discovery layer preference is off.
        if explorerInteraction.previewRouteID != nil { return explorerInteraction }
        guard library.routeExplorerEnabled(for: map) else { return .off }
        return explorerInteraction == .off ? .browsing : explorerInteraction
    }

    private var explorerCenterCoordinate: [Double] {
        if let center = mapCenterCoordinate, library.isValidRouteCoordinate(center) { return center }
        if let bounds = vectorSource?.coverageBounds {
            return [(bounds.west + bounds.east) / 2, (bounds.south + bounds.north) / 2]
        }
        return [map.reference.lon0 + map.reference.lonX / 2 + map.reference.lonY / 2,
                map.reference.lat0 + map.reference.latX / 2 + map.reference.latY / 2]
    }

    private var explorerMetersPerPoint: Double {
        let raw = readout.metersPerPoint.isFinite && readout.metersPerPoint > 0 ? readout.metersPerPoint : 8
        let quantum = max(0.1, raw * 0.1)
        return (raw / quantum).rounded() * quantum
    }

    /// Quantize the viewport anchor well inside the conservative render/loading
    /// padding. Geographic overlay features continue to pan with the map; this
    /// only controls when route membership, clustering, and lazy decoding are
    /// reconsidered, avoiding camera-frame SwiftUI geometry work.
    private var explorerViewportCenter: [Double] {
        let center = explorerCenterCoordinate
        let metersPerPoint = explorerMetersPerPoint
        let cellMeters = max(50, metersPerPoint * 130)
        let latitudeCell = cellMeters / 110_540
        let longitudeCell = cellMeters / max(1, 111_320 * cos(center[1] * .pi / 180))
        guard latitudeCell.isFinite, longitudeCell.isFinite, latitudeCell > 0, longitudeCell > 0 else { return center }
        return [(center[0] / longitudeCell).rounded() * longitudeCell,
                (center[1] / latitudeCell).rounded() * latitudeCell]
    }

    private var explorerCandidates: [RouteExplorerCandidate] {
        guard !isPreview else { return [] }
        let custom = overlappingNavigationRoutes.compactMap(RouteExplorerEngine.candidate)
        let included = library.includedRouteSummaries(for: map).map(RouteExplorerEngine.candidate)
        return (custom + included).sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    /// Identity of the pack/catalog generation the decoded explorer geometry
    /// belongs to. Pack replacement under the same region ID swaps the SQLite
    /// file and revisions, so decoded details keyed only by route ID would
    /// otherwise survive a catalog replacement.
    private var explorerCatalogKey: String {
        let catalog = library.includedCatalog(for: map)
        return [map.regionID ?? "",
                RegionMapRegistry.source(for: map.regionID)?.revision ?? "",
                installedPackRevision ?? "",
                catalog?.revision ?? "",
                catalog?.routes.first?.databaseURL.standardizedFileURL.path ?? ""].joined(separator: "|")
    }

    private var explorerDetailsByID: [String: TrailRoute] {
        var details = explorerDetailsCatalogKey == explorerCatalogKey ? explorerDetails : [:]
        for route in overlappingNavigationRoutes { details[route.id] = route }
        return details
    }

    private var explorerRenderModelKey: String {
        let stateKey: String
        switch routeExplorerEffectiveState {
        case .off: stateKey = "off"
        case .browsing: stateKey = "browsing"
        case .previewing(let id): stateKey = "preview:" + id
        case .choosingOverlap(let ids, let preview): stateKey = "overlap:" + ids.joined(separator: ",") + ":" + preview
        }
        func number(_ value: Double?) -> String { value.map { String(format: "%.5f", $0) } ?? "nil" }
        func coordinateKey(_ coordinate: [Double]?) -> String {
            coordinate.map { $0.map { String(format: "%.6f", $0) }.joined(separator: ",") } ?? "nil"
        }
        var parts = [
            stateKey,
            explorerCatalogKey,
            mapThemeID,
            explorerViewportCenter.map { String(format: "%.5f", $0) }.joined(separator: ","),
            String(format: "%.2f", explorerMetersPerPoint)
        ]
        for candidate in explorerCandidates {
            parts.append([
                candidate.id, candidate.name, candidate.source.rawValue, candidate.colorHex,
                number(candidate.distanceMeters), number(candidate.gainMeters),
                (candidate.validStartCoordinate ?? []).map { String(format: "%.6f", $0) }.joined(separator: ","),
                String(format: "%.5f|%.5f|%.5f|%.5f", candidate.west, candidate.south, candidate.east, candidate.north)
            ].joined(separator: "|"))
        }
        let details = explorerDetailsByID
        for id in details.keys.sorted() {
            guard let route = details[id] else { continue }
            let sequences = RouteExplorerEngine.coordinateSequences(for: route)
            let coordinateCount = sequences.reduce(0) { $0 + $1.count }
            let first = coordinateKey(sequences.first?.first)
            let last = coordinateKey(sequences.last?.last)
            parts.append("detail|\(id)|\(route.revision ?? 0)|\(sequences.count)|\(coordinateCount)|\(first)|\(last)")
        }
        return parts.joined(separator: ";")
    }

    private var routeExplorerRenderModel: RouteExplorerRenderModel {
        explorerRenderCache.model(key: explorerRenderModelKey) {
            RouteExplorerEngine.renderModel(candidates: explorerCandidates,
                                            details: explorerDetailsByID,
                                            state: routeExplorerEffectiveState,
                                            center: explorerViewportCenter,
                                            metersPerPoint: explorerMetersPerPoint,
                                            includedRouteColor: MapTheme.resolved(mapThemeID) == .fieldAtlasPro ? "#086C72" : nil)
        }
    }

    private var explorerVisibleIncludedSummaries: [IncludedRouteSummary] {
        guard routeExplorerEffectiveState != .off else { return [] }
        let center = explorerViewportCenter
        let candidatesByID = Dictionary(uniqueKeysWithValues: explorerCandidates.map { ($0.id, $0) })
        return library.includedRouteSummaries(for: map).filter { summary in
            guard let candidate = candidatesByID[summary.typedID] else { return false }
            return RouteExplorerEngine.candidateOverlapsViewport(candidate, center: center,
                                                                 metersPerPoint: explorerMetersPerPoint)
        }
    }

    private var explorerDetailLoadKey: String {
        guard routeExplorerEffectiveState != .off else { return "off" }
        let center = explorerViewportCenter
        let quantizedCenter = center.map { String(format: "%.5f", $0) }.joined(separator: ",")
        let quantizedScale = String(format: "%.1f", explorerMetersPerPoint)
        return explorerCatalogKey + "|" + quantizedCenter + "|" + quantizedScale + "|" + explorerVisibleIncludedSummaries.map(\.typedID).sorted().joined(separator: ",")
    }

    /// Hit-readiness for explorer discovery: every visible included summary
    /// has decoded geometry belonging to the current catalog key and the
    /// render model exposes at least one start badge. Because hit resolution
    /// reads the same overlay model, a ready signal means a badge tap can
    /// resolve deterministically.
    private var explorerHitReady: Bool {
        guard routeExplorerEffectiveState == .browsing, !explorerCandidates.isEmpty else { return false }
        let details = explorerDetailsByID
        guard explorerVisibleIncludedSummaries.allSatisfy({ details[$0.typedID] != nil }) else { return false }
        return !routeExplorerRenderModel.badges.isEmpty
    }

    private var explorerAccessibilitySummaryValue: String {
        let base = "\(explorerCandidates.count) routes available on this map"
        #if DEBUG
        return base + "; explorer hit testing \(explorerHitReady ? "ready" : "pending")"
        #else
        return base
        #endif
    }

    private var navigationOverlay: [CanvasRouteSegment] {
        guard !isPreview, let route = activeNavigationRoute else { return [] }
        return routeCanvasSegments(for: route.segments,
                                   includeControlPoints: false, useSavedGeometry: true,
                                   idPrefix: route.id + ":")
    }

    /// Exact first on-route coordinate, independent of the clustered explorer
    /// badge centroid. The candidate path handles routed geometry and local
    /// legs; the direct point fallback covers degenerate single-point routes.
    private func exactRouteStartCoordinate(for route: TrailRoute) -> [Double]? {
        if let start = RouteExplorerEngine.candidate(route)?.validStartCoordinate { return start }
        guard let point = route.segments.first(where: \.visible)?.points.first?.coordinates else { return nil }
        return RouteExplorerCandidate.validCoordinate(point)
    }

    private func routeStartPin(routeID: String, coordinate: [Double], preview: Bool = false) -> CanvasMapPin {
        CanvasMapPin(id: "route-start:\(routeID)", icon: preview ? "route-start-preview" : "route-start", coordinates: coordinate, name: "")
    }

    /// Previewed routes are not active yet, so their exact start is synthesized
    /// from the preview candidate (or decoded detail when available) rather
    /// than from a clustered Route Explorer badge position.
    private var explorerPreviewStartPin: CanvasMapPin? {
        guard activeNavigationRoute == nil,
              let routeID = routeExplorerEffectiveState.previewRouteID else { return nil }
        if let start = explorerPanelCandidates.first(where: { $0.id == routeID })?.validStartCoordinate {
            return routeStartPin(routeID: routeID, coordinate: start, preview: true)
        }
        guard let route = explorerDetailsByID[routeID],
              let start = exactRouteStartCoordinate(for: route) else { return nil }
        return routeStartPin(routeID: routeID, coordinate: start, preview: true)
    }

    private var singlePreviewTrailhead: [Double]? {
        guard case .previewing = routeExplorerEffectiveState else { return nil }
        return RouteExplorerCandidate.validCoordinate(explorerPreviewStartPin?.coordinates)
    }

    private var navigationPinOverlay: [CanvasMapPin] {
        guard !isPreview else { return [] }
        guard let route = activeNavigationRoute else {
            return explorerPreviewStartPin.map { [$0] } ?? []
        }
        var pins: [CanvasMapPin] = []
        if let start = exactRouteStartCoordinate(for: route),
           !route.pins.contains(where: { $0.coordinates == start }) {
            pins.append(routeStartPin(routeID: route.id, coordinate: start))
        }
        pins.append(contentsOf: route.pins.map {
            CanvasMapPin(id: route.id + ":" + $0.id, icon: $0.icon, coordinates: $0.coordinates, name: $0.name)
        })
        return pins
    }

    private var navigationRouteCoordinates: [[Double]] {
        guard !isPreview, let route = activeNavigationRoute else { return [] }
        var coordinates: [[Double]] = []
        for segment in route.segments.filter(\.visible) {
            coordinates.append(contentsOf: savedLine(for: segment))
        }
        coordinates.append(contentsOf: route.pins.map(\.coordinates))
        return coordinates.filter { library.isValidRouteCoordinate($0) }
    }

    private var navigationFrameBottomInset: CGFloat {
        // Measure the rendered block so framing adapts to expansion, Dynamic
        // Type, and compact-height layouts. Until the first layout pass reports
        // a size, use a conservative estimate for the current expansion state.
        let fallbackBlockHeight: CGFloat = routeBlockExpanded ? (compactHeight ? 230 : 310) : (compactHeight ? 102 : 112)
        let measuredBlockHeight = navigateRouteBlockHeight > 0 ? navigateRouteBlockHeight : fallbackBlockHeight
        // A measurement captured before selection/expansion must not under-inset
        // the first route frame while the new disclosure layout is still settling.
        let minimumCurrentBlockHeight: CGFloat = activeNavigationRoute == nil
            ? 44
            : routeBlockExpanded ? (compactHeight ? 190 : 260) : (compactHeight ? 96 : 106)
        let blockHeight = max(measuredBlockHeight, minimumCurrentBlockHeight)
        let outerBottomPadding: CGFloat = compactHeight ? 6 : 10
        return blockHeight + outerBottomPadding + navigateBottomSafeAreaInset + 12
    }

    private func frameNavigationRoute() {
        commands.view?.frameRoute(navigationRouteCoordinates, bottomInset: navigationFrameBottomInset)
    }

    private func selectNavigationRoute(_ choice: NavigationRouteChoice) {
        guard navigationRouteChoices.contains(where: { $0.id == choice.id }) else { return }
        guard choice.customRoute != nil || choice.includedRoute?.trailRoute(regionID: map.regionID ?? "", revision: library.includedCatalog(for: map)?.revision) != nil else {
            notice = "Route geometry is unavailable for this route."
            return
        }
        library.activeRouteID = choice.id
        navigationScrubDistance = nil
        setRouteBlockExpanded(false)
        guard !navigationRouteCoordinates.isEmpty else { return }
        if commands.view != nil {
            pendingActiveRouteFrame = false
            frameNavigationRoute()
        } else {
            pendingActiveRouteFrame = true
        }
    }

    private func explorerAccessibilityDescription(_ candidate: RouteExplorerCandidate) -> String {
        var parts = [candidate.name, candidate.source.label + " route"]
        if let distance = candidate.distanceMeters { parts.append(displayUnits.routeDistanceSummary(meters: distance)) }
        if let gain = candidate.gainMeters { parts.append(displayUnits.routeGainSummary(meters: gain)) }
        return parts.joined(separator: ", ")
    }

    private func handleExplorerTap(_ tap: RouteExplorerTap) {
        // Route-start pins are visual markers only. Even if a renderer still
        // annotates a tap with a start coordinate, that metadata must not
        // divert the tap away from normal route/badge resolution.
        guard routeExplorerEffectiveState != .off else { return }
        let routeIDs = RouteExplorerEngine.resolvedRouteIDs(for: tap, candidates: explorerCandidates)
        guard !routeIDs.isEmpty else {
            if explorerInteraction.previewRouteID != nil { cancelExplorerPreview() }
            return
        }
        let next = RouteExplorerEngine.state(afterResolving: routeIDs, current: explorerInteraction)
        if reduceMotion {
            explorerInteraction = next
        } else {
            withAnimation(.easeOut(duration: 0.18)) { explorerInteraction = next }
        }
        if let id = next.previewRouteID,
           let candidate = explorerCandidates.first(where: { $0.id == id }) {
            UIAccessibility.post(notification: .announcement,
                                 argument: "Previewing \(candidate.name), \(candidate.source.label) route")
        }
    }

    private func updateExplorerPreview(routeID: String) {
        guard case .choosingOverlap(let routeIDs, _) = explorerInteraction, routeIDs.contains(routeID) else { return }
        explorerInteraction = .choosingOverlap(routeIDs: routeIDs, previewRouteID: routeID)
    }

    private func cancelExplorerPreview() {
        explorerInteraction = .browsing
        searchedRouteCandidate = nil
    }

    private func commitExplorerPreview() {
        guard let routeID = routeExplorerEffectiveState.previewRouteID,
              let choice = navigationRouteChoices.first(where: { $0.id == routeID }) else { return }
        explorerInteraction = .browsing
        searchedRouteCandidate = nil
        selectNavigationRoute(choice)
    }

    /// Manual-search route selection: present the same preview-and-Select
    /// confirmation the explorer uses for badge taps. The viewport-filtered
    /// explorer candidates cannot be relied on here, so the panel is fed a
    /// candidate synthesized from the picker choice; committing the preview
    /// funnels into the shared `selectNavigationRoute` start path. When a
    /// route is already active the preview block never renders, so the choice
    /// replaces the active route directly, mirroring the route picker sheet.
    private func presentSearchedRoute(_ choice: NavigationRouteChoice) {
        showTahoePlaces = false
        guard activeNavigationRoute == nil else {
            selectNavigationRoute(choice)
            return
        }
        let route = choice.customRoute ?? library.includedTrailRoute(typedID: choice.id)
        let start = route?.segments.first.flatMap { $0.geometry?.first ?? $0.points.first?.coordinates }
        searchedRouteCandidate = RouteExplorerCandidate(
            id: choice.id, name: choice.name,
            source: choice.customRoute != nil ? .custom : .included,
            colorHex: "#CE5F32",
            distanceMeters: choice.distanceMeters, gainMeters: choice.gainMeters,
            startCoordinate: start,
            west: 0, south: 0, east: 0, north: 0)
        explorerInteraction = .previewing(routeID: choice.id)
        if let start = RouteExplorerCandidate.validCoordinate(start) {
            commands.view?.focus(on: start, metersPerPoint: 16.09)
        }
    }

    /// Full detail resolution for the previewed route's elevation graph. The
    /// explorer browse path decodes geometry only; the profile blob is decoded
    /// here, on demand, through the same cached detail path as route selection.
    private func explorerElevationRoute(routeID: String) -> TrailRoute? {
        if let custom = overlappingNavigationRoutes.first(where: { $0.id == routeID }) { return custom }
        return library.includedTrailRoute(typedID: routeID)
    }

    /// Explorer candidates are viewport-filtered; a searched-route preview can
    /// target a route outside them, so its synthesized candidate is merged in.
    private var explorerPanelCandidates: [RouteExplorerCandidate] {
        guard let extra = searchedRouteCandidate,
              !explorerCandidates.contains(where: { $0.id == extra.id }) else { return explorerCandidates }
        return explorerCandidates + [extra]
    }

    private var routePartStatus: String? {
        var labels: [String] = []
        for segment in displayedSegments {
            guard let legs = segment.localLegs else { continue }
            for leg in legs {
                for part in leg.resolvedParts where part.kind != .network {
                    let label: String
                    switch part.kind {
                    case .connector:
                        label = "Off-trail connector"
                    case .direct:
                        label = leg.effectiveRoutingMode == .line ? "Straight line" : "No trail connection"
                    case .legacyUnknown:
                        label = "Unverified geometry"
                    case .network:
                        continue
                    }
                    if !labels.contains(label) { labels.append(label) }
                }
            }
        }
        return labels.isEmpty ? nil : labels.joined(separator: " · ")
    }
    // Dashed guide from the selected item to the crosshair while it can be moved.
    private var moveGuide: CanvasRouteSegment? {
        guard let center = mapCenterCoordinate, center.count == 2,
              let coordinate = selectedPointCoordinate ?? selectedPinCoordinate else { return nil }
        return CanvasRouteSegment(id: "move-guide", color: "#E3B341",
                                  coordinates: [coordinate, center], pointCoordinates: [],
                                  visible: true, dashed: true, directionRole: .guide)
    }
    private var pinOverlay: [CanvasMapPin] {
        draftPins.map { CanvasMapPin(id: $0.id, icon: $0.icon, coordinates: $0.coordinates, name: $0.name) }
    }
    private func coordinate(atDistance distance: Double, in line: [[Double]]) -> [Double]? {
        var remaining = distance
        guard line.count > 1 else { return line.first }
        for index in 1..<line.count {
            let a = line[index - 1], b = line[index]
            let leg = TahoeRouting.distance(a, b)
            if remaining <= leg, leg > 0 {
                let t = remaining / leg
                return [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t]
            }
            remaining -= leg
        }
        return line.last
    }
    private var cursorCoordinate: [Double]? {
        guard hasCurrentProfile, let scrubDistance else { return nil }
        return profileHit(displayedSegments, distance: scrubDistance)?.coordinate
    }
    private var navigationCursorCoordinate: [Double]? {
        guard !isPreview, let navigationScrubDistance else { return nil }
        return profileHit(navigationElevationSegments, distance: navigationScrubDistance)?.coordinate
    }
    private var selectedPointCoordinate: [Double]? {
        guard let id = selectedPointID else { return nil }
        return draftSegments.flatMap(\.points).first(where: { $0.id == id })?.coordinates
    }
    private var selectedPinCoordinate: [Double]? {
        guard let id = selectedPinID else { return nil }
        return draftPins.first(where: { $0.id == id })?.coordinates
    }


    private var draftDistanceMeters: Double {
        if hasCurrentProfile {
            return computed.reduce(0) { $0 + ($1.elevation?.distanceMeters ?? 0) }
        }
        return draftSegments.reduce(0) { total, segment in
            total + zip(segment.points, segment.points.dropFirst()).reduce(0) { partial, pair in
                let a = CLLocation(latitude: pair.0.coordinates[1], longitude: pair.0.coordinates[0])
                let b = CLLocation(latitude: pair.1.coordinates[1], longitude: pair.1.coordinates[0])
                return partial + a.distance(from: b)
            }
        }
    }

    var body: some View {
        lifecycleMapSurface
        .sheet(isPresented: $showPinEditor) { pinEditorSheet }
        .sheet(isPresented: $showTahoePlaces) {
            TahoePlacePicker(places: RegionResources.places(for: map.regionID),
                             routes: isPreview ? [] : navigationRouteChoices,
                             selectRoute: presentSearchedRoute) { place in
                guard place.coordinate.count == 2 else { return }
                showTahoePlaces = false
                commands.view?.focus(on: place.coordinate, metersPerPoint: 16.09)
            }
        }
        .alert("Map unavailable", isPresented: Binding(get: { library.message != nil }, set: { if !$0 { library.message = nil } })) {
            Button("OK") { library.message = nil }
        } message: { Text(library.message ?? "") }
        .alert("Rename route", isPresented: $renamingDraft) {
            TextField("Route name", text: $draftRenameText)
            Button("Save") {
                let trimmed = draftRenameText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { draftName = trimmed }
                renamingDraft = false
            }
            Button("Cancel", role: .cancel) { renamingDraft = false }
        }
        .sheet(isPresented: $showPointEditor) { pointEditorSheet }
    }

    private var lifecycleMapSurface: some View {
        mapSurface
        .background(
            GeometryReader { proxy in
                Color.clear
                    .preference(key: NavigateBottomSafeAreaKey.self,
                                value: proxy.safeAreaInsets.bottom)
            }
        )
        .onPreferenceChange(NavigateBottomSafeAreaKey.self) { inset in
            guard inset.isFinite, inset >= 0 else { return }
            navigateBottomSafeAreaInset = inset
        }
        .preferredColorScheme(.dark)
        .confirmationDialog(leavePromptTitle,
                            isPresented: Binding(get: { leavePrompt != nil }, set: { if !$0 { leavePrompt = nil } }),
                            titleVisibility: .visible,
                            presenting: leavePrompt) { prompt in
            switch prompt {
            case .close:
                Button("Save and close") { confirmLeave(save: true) }
                Button("Discard unsaved changes", role: .destructive) { confirmLeave(save: false) }
                Button("Delete all points and pins", role: .destructive) { deleteAllPointsAndPins() }
            case .switchMap:
                Button("Save and switch") { confirmLeave(save: true) }
                Button("Discard current route", role: .destructive) { confirmLeave(save: false) }
            }
            Button("Keep editing") { leavePrompt = nil }
        } message: { prompt in
            switch prompt {
            case .close:
                Text("Save or discard your unsaved route before closing.")
            case .switchMap:
                Text("Save or discard the current route before changing maps.")
            }
        }
        .onAppear {
            if !isPreview { routeBlockExpanded = false }
            // Auto color assignment runs before the baseline snapshot so an
            // untouched new route does not look edited to the leave prompt.
            if draftSegments.allSatisfy({ $0.points.isEmpty }) {
                let used = Set(library.routes.flatMap { $0.segments.map(\.color) })
                if let color = routeColors.first(where: { !used.contains($0) }) { draftSegments[0].color = color }
            }
            if isPreview, !openedDraft {
                if let draft = library.draft(for: map, editing: editingRoute?.id) ?? editingRoute,
                   !draft.segments.isEmpty {
                    draftID = draft.id
                    draftName = draft.name
                    draftSegments = normalizedSegmentsForEditing(draft.segments)
                    draftPins = draft.pins
                    activeSegmentIndex = draftSegments.count - 1
                }
                if let persisted = editingRoute ?? library.routes.first(where: { $0.id == draftID }) {
                    savedSnapshot = TrailRoute(id: persisted.id, name: persisted.name,
                                               segments: normalizedSegmentsForEditing(persisted.segments), pins: persisted.pins)
                    hasPersistedRoute = true
                } else {
                    let emptySegments = normalizedSegmentsForEditing([TrailSegment(id: draftSegments[0].id, name: "Segment 1", color: draftSegments[0].color, points: [])])
                    savedSnapshot = TrailRoute(id: draftID, name: "Untitled Route", segments: emptySegments, pins: [])
                    hasPersistedRoute = false
                }
                openedDraft = true
            }
        }
        .task(id: explorerDetailLoadKey) {
            guard !isPreview, routeExplorerEffectiveState != .off else { return }
            let loadKey = explorerDetailLoadKey
            let catalogKey = explorerCatalogKey
            let alreadyLoaded = explorerDetailsCatalogKey == catalogKey ? Set(explorerDetails.keys) : Set<String>()
            let missing = explorerVisibleIncludedSummaries.filter { !alreadyLoaded.contains($0.typedID) }
            guard !missing.isEmpty else { return }
            let worker = Task.detached(priority: .utility) {
                IncludedRouteCatalogLoader.geometryRoutes(for: missing, isCancelled: { Task.isCancelled })
            }
            let loaded = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, catalogKey == explorerCatalogKey, loadKey == explorerDetailLoadKey, !loaded.isEmpty else { return }
            if explorerDetailsCatalogKey != catalogKey { explorerDetails = [:] }
            explorerDetails.merge(loaded) { _, new in new }
            explorerDetailsCatalogKey = catalogKey
        }
        .onChange(of: explorerCatalogKey) { _, _ in
            explorerInteraction = .browsing
            searchedRouteCandidate = nil
        }
        .task(id: geometryKey) {
            guard isPreview, hasTerrain else { return }
            let key = geometryKey
            let snapshot = draftSegments
            terrainError = false
            do {
                let modes = snapshot.map(\.effectiveDraftLegModes)
                let router = TahoeRouting.forRegion(map.regionID)
                let graphAvailable = await router.graphAvailable
                let result = try await router.route(snapshot, modesBySegment: modes)
                guard !Task.isCancelled, key == geometryKey else { return }
                computed = result
                completedKey = key
                if !graphAvailable, modes.flatMap({ $0 }).contains(.magnet) {
                    notice = "Trail routing unavailable for this map — using straight lines"
                }
            } catch {
                guard !Task.isCancelled, key == geometryKey else { return }
                terrainError = true
            }
        }
        .onChange(of: geometryKey) { _, _ in scrubDistance = nil }
        .onChange(of: library.activeRouteID) { _, new in
            guard !isPreview else { return }
            navigationScrubDistance = nil
            setRouteBlockExpanded(false)
            explorerInteraction = .browsing
            searchedRouteCandidate = nil
            if new == nil { pendingActiveRouteFrame = false }
        }
        .onChange(of: navigationFrameRequest) { _, _ in
            guard !isPreview, commands.view != nil else { return }
            consumeNavigationFrameRequest()
        }
        .onChange(of: draftSnapshot) { _, draft in
            guard isPreview, openedDraft else { return }
            do { try library.checkpoint(draft, for: map, editing: editingRoute?.id) }
            catch { notice = "The draft could not be saved." }
        }
        .onDisappear {
            if let lastState, library.maps.contains(where: { $0.id == map.id }) {
                library.saveViewport(lastState, for: map.id)
            }
        }
    }

    private var mapSurface: some View {
        ZStack {
            if let pack = navigationTerrainPack {
                NavigationTerrainView(pack: pack, commands: commands,
                                      routeSegments: isPreview ? routeOverlay : navigationOverlay,
                                      routePins: isPreview ? pinOverlay : navigationPinOverlay,
                                      location: library.validLocation,
                                      cursorCoordinate: isPreview ? cursorCoordinate : navigationCursorCoordinate,
                                      layers: mapLayerPreferences, elevationUnit: displayUnits.elevation,
                                      mapTheme: MapTheme.resolved(mapThemeID),
                                      selectedPointCoordinate: isPreview ? selectedPointCoordinate : nil,
                                      selectedPinCoordinate: isPreview ? selectedPinCoordinate : nil,
                                      onMapTap: isPreview ? handleDraftMapTap : nil,
                                      onMarkerTap: isPreview ? selectMarker : nil,
                                      explorerOverlay: routeExplorerRenderModel,
                                      onExplorerTap: isPreview ? nil : handleExplorerTap,
                                      onCamera: { camera in
                    mapCenterCoordinate = [camera.longitude, camera.latitude]
                    let metersPerPoint = camera.metersPerPoint.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
                    handleMapChange(MapReadout(northAngle: -CGFloat(camera.bearing) * .pi / 180,
                                               metersPerPoint: metersPerPoint ?? readout.metersPerPoint),
                                    ViewportState(center: .zero, scale: 1, angle: 0))
                }, onMode: { is3D in
                    terrainIs3D = is3D
                    rendererReady = true
                }, onFailure: {
                    inlineTerrainFailed = true
                    terrainIs3D = false
                    rendererReady = false
                    notice = "Terrain renderer unavailable — using the 2D map."
                }, onNotice: { notice = $0 })
                    .ignoresSafeArea()
                    .overlay(alignment: .center) {
                        if isPreview { mapCrosshair }
                    }
            } else if let source = vectorSource, let vectorMap = source.pmtilesURL {
                TileMapSurface(pmtilesURL: vectorMap, terrainURL: source.terrainURL,
                               contoursURL: source.contoursURL,
                               labelsVisible: mapLabelsVisible, contoursVisible: mapContoursVisible,
                               layerGroups: mapLayerPreferences,
                               regionBounds: source.coverageBounds,
                               pitchPolicy: isPreview ? .flat : .unrestricted,
                               elevationUnit: displayUnits.elevation,
                               mapTheme: MapTheme.resolved(mapThemeID),
                               location: library.validLocation,
                               commands: commands, state: library.viewport(map.id),
                               onChange: handleMapChange,
                               routeSegments: isPreview ? routeOverlay : navigationOverlay,
                               routePins: isPreview ? pinOverlay : navigationPinOverlay,
                               selectedPointCoordinate: isPreview ? selectedPointCoordinate : nil,
                               selectedPinCoordinate: isPreview ? selectedPinCoordinate : nil,
                               cursorCoordinate: usesVectorMap ? (isPreview ? cursorCoordinate : navigationCursorCoordinate) : nil,
                               onMapTap: isPreview ? handleDraftMapTap : nil,
                               onMarkerTap: isPreview ? selectMarker : nil,
                               onCenterChanged: { mapCenterCoordinate = $0 },
                               explorerOverlay: routeExplorerRenderModel,
                               onExplorerTap: isPreview ? nil : handleExplorerTap)
                    .id(TileMapSurface.identity(for: source))
                    .ignoresSafeArea()
                    .overlay(alignment: .center) {
                        if isPreview { mapCrosshair }
                    }
            } else {
                MapCanvas(url: library.url(map), reference: map.reference, location: library.validLocation,
                          heading: library.heading, commands: commands, state: library.viewport(map.id),
                          onChange: handleMapChange,
                          routeSegments: isPreview ? routeOverlay : navigationOverlay,
                          routePins: isPreview ? pinOverlay : navigationPinOverlay,
                          selectedPointCoordinate: isPreview ? selectedPointCoordinate : nil,
                          selectedPinCoordinate: isPreview ? selectedPinCoordinate : nil,
                          onMapTap: isPreview ? handleDraftMapTap : nil,
                          onMarkerTap: isPreview ? selectMarker : nil,
                          onCenterChanged: { mapCenterCoordinate = $0 },
                          explorerOverlay: routeExplorerRenderModel,
                          onExplorerTap: isPreview ? nil : handleExplorerTap)
                    .ignoresSafeArea()
                    .overlay(alignment: .center) {
                        if isPreview { mapCrosshair }
                    }
            }
            if !isPreview, routeExplorerEffectiveState == .browsing, !explorerCandidates.isEmpty {
                Color.clear
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Route Explorer")
                    .accessibilityValue(explorerAccessibilitySummaryValue)
                    .accessibilityHint("Use the rotor actions to preview a route")
                    .accessibilityIdentifier("routeExplorer.accessibilitySummary")
                    .accessibilityActions {
                        ForEach(explorerCandidates) { candidate in
                            Button(explorerAccessibilityDescription(candidate)) {
                                handleExplorerTap(RouteExplorerTap(routeIDs: [candidate.id], badgeRouteIDs: []))
                            }
                        }
                    }
            }
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    mapPickerPill
                    if isPreview {
                        Button { requestClose() } label: {
                            Image(systemName: "xmark").font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Palette.orange).frame(width: 44, height: 44).circleGlass()
                        }
                        .fixedSize()
                        .accessibilityLabel("Close route editor")
                    }
                }

                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 8) {
                        if let scale = ScaleInterval(metersPerPoint: readout.metersPerPoint, units: displayUnits) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(scale.label).font(.caption.monospacedDigit().weight(.semibold))
                                HStack(spacing: 0) {
                                    Rectangle().fill(Palette.orange)
                                    Rectangle().fill(Palette.text)
                                    Rectangle().fill(Palette.orange)
                                    Rectangle().fill(Palette.text)
                                }.frame(width: scale.width, height: 4)
                            }
                            .padding(10).glassSurface()
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Map scale: \(scale.label)")
                        }
                    }
                    Spacer().allowsHitTesting(false)
                    mapControlSurface

                }.padding(.top, 10)
                if let notice {
                    HStack {
                        Spacer()
                        Text(notice).font(.footnote).padding(.horizontal, 14).padding(.vertical, 10).pillGlass()
                            .task(id: notice) {
                                try? await Task.sleep(nanoseconds: 3_000_000_000)
                                self.notice = nil
                            }
                        Spacer()
                    }
                    .padding(.top, 8)
                }
                Spacer(minLength: 0).allowsHitTesting(false)
                if navigationTerrainPack != nil || isPreview {
                    HStack(spacing: 6) {
                        if navigationTerrainPack != nil { terrainControl }
                        Spacer(minLength: 0).allowsHitTesting(false)
                        if isPreview { createHistoryControls }
                    }
                    .padding(.bottom, isPreview ? 6 : 4)
                }
                if isPreview {
                    compactRouteEditor
                } else {
                    navigateRouteBlock
                        .padding(.bottom, compactHeight ? 6 : 10)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, compactHeight ? 16 : 8)
        }
    }

    private var pinEditorSheet: some View {
        NavigationStack {
            Form {
                TextField("Pin name", text: $pinName)
                Picker("Icon", selection: $pinIcon) {
                    Text("Campsite ⛺️").tag("campsite")
                    Text("Campfire 🔥").tag("campfire")
                    Text("Water 💧").tag("water")
                    Text("Trailhead 🥾").tag("trailhead")
                    Text("Viewpoint ⛰").tag("viewpoint")
                    Text("Marker 📍").tag("marker")
                }
                Section("Coordinates") {
                    if let pin = selectedPin {
                        LabeledContent("Current", value: String(format: "%.6f, %.6f", pin.coordinates[1], pin.coordinates[0]))
                    }
                    // Single compact row: latitude and longitude side by side.
                    HStack(spacing: 10) {
                        TextField("Latitude", text: $pinEditorLat)
                            .keyboardType(.numbersAndPunctuation)
                            .autocorrectionDisabled()
                        TextField("Longitude", text: $pinEditorLon)
                            .keyboardType(.numbersAndPunctuation)
                            .autocorrectionDisabled()
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("pin.coordinateRow")
                    if let error = pinCoordinateError {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                }
                Button { if let pin = selectedPin { copyCoordinate(pin.coordinates) } } label: {
                    Label("Copy coordinates", systemImage: "doc.on.doc")
                }.disabled(selectedPin == nil)
                Button("Delete pin", role: .destructive) { if let id = selectedPinID { rememberEdit(); draftPins.removeAll { $0.id == id }; selectedPinID = nil }; showPinEditor = false }
            }
            .navigationTitle("Edit pin")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showPinEditor = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        guard let coordinate = parsedCoordinate(latitude: pinEditorLat, longitude: pinEditorLon) else {
                            pinCoordinateError = "Enter a valid latitude (−90…90) and longitude (−180…180)."
                            return
                        }
                        pinCoordinateError = nil
                        if let id = selectedPinID, let index = draftPins.firstIndex(where: { $0.id == id }) {
                            let newName = pinName.isEmpty ? "Pin" : pinName
                            let currentFields = coordinateFields(draftPins[index].coordinates)
                            let coordinatesWereEdited = pinEditorLat.trimmingCharacters(in: .whitespaces) != currentFields.lat
                                || pinEditorLon.trimmingCharacters(in: .whitespaces) != currentFields.lon
                            let newCoordinate = coordinatesWereEdited ? coordinate : draftPins[index].coordinates
                            let changed = draftPins[index].name != newName || draftPins[index].icon != pinIcon
                                || draftPins[index].coordinates != newCoordinate
                            if changed { rememberEdit() }
                            draftPins[index].name = newName
                            draftPins[index].icon = pinIcon
                            draftPins[index].coordinates = newCoordinate
                        }
                        showPinEditor = false
                    }
                }
            }
        }.presentationDetents([.medium, .large])
    }

    private var pointEditorSheet: some View {
        NavigationStack {
            Form {
                TextField("Point name", text: $pointEditorName)
                Section("Color") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(routePalette, id: \.color) { swatch in
                                Button {
                                    pointEditorColor = swatch.color
                                } label: {
                                    Circle().fill(Color(hex: swatch.color))
                                        .frame(width: 30, height: 30)
                                        .overlay(Circle().strokeBorder(pointEditorColor == swatch.color ? Palette.orange : .white.opacity(0.4),
                                                                      lineWidth: pointEditorColor == swatch.color ? 3 : 1))
                                }
                                .accessibilityLabel("Point color \(swatch.name)")
                            }
                        }.padding(.vertical, 4)
                    }
                }
                Section("Coordinates") {
                    // Single compact row: latitude and longitude side by side.
                    HStack(spacing: 10) {
                        TextField("Latitude", text: $pointEditorLat)
                            .keyboardType(.numbersAndPunctuation)
                            .autocorrectionDisabled()
                        TextField("Longitude", text: $pointEditorLon)
                            .keyboardType(.numbersAndPunctuation)
                            .autocorrectionDisabled()
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("point.coordinateRow")
                    if let error = pointCoordinateError {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                }
                Button { if let point = selectedPoint { copyCoordinate(point.coordinates) } } label: {
                    Label("Copy coordinates", systemImage: "doc.on.doc")
                }.disabled(selectedPoint == nil)
                Button("Delete point", role: .destructive) { deletePointInEditor() }
            }
            .navigationTitle("Edit point")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showPointEditor = false } }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { applyPointEditor() } }
            }
        }.presentationDetents([.medium, .large])
    }

    @discardableResult
    private func consumeNavigationFrameRequest() -> Bool {
        guard let request = navigationFrameRequest, request.mapID == map.id else { return false }
        navigationFrameRequest = nil
        guard !navigationRouteCoordinates.isEmpty else { return false }
        pendingActiveRouteFrame = false
        frameNavigationRoute()
        return true
    }

    private func handleMapChange(_ info: MapReadout, _ state: ViewportState) {
        if readout != info { readout = info }
        if !isPreview, info.metersPerPoint > 0,
           !consumeNavigationFrameRequest(),
           pendingActiveRouteFrame, !navigationRouteCoordinates.isEmpty {
            pendingActiveRouteFrame = false
            frameNavigationRoute()
        }
        if !usesVectorMap {
            lastState = state
            if Date().timeIntervalSince(lastSave) > 0.4 {
                library.saveViewport(state, for: map.id)
                lastSave = Date()
            }
        }
    }

    @ViewBuilder private var mapPickerLabelContent: some View {
        HStack(spacing: 6) {
            if !isPreview { Spacer(minLength: 0) }
            RegionIconLookup.decorativeIcon(forRegionID: map.regionID, pointSize: 16)
                .foregroundStyle(Palette.orange)
            Text(map.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(Palette.text)
            Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(Palette.secondary)
            if !isPreview { Spacer(minLength: 0) }
        }
    }

    private var mapPickerPill: some View {
        Button {
            showMapPicker = true
        } label: {
            mapPickerLabelContent
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 44)
                .pillGlass()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Current map: \(map.name). Switch map")
        .accessibilityIdentifier(isPreview ? "create.mapPicker" : "navigate.mapPicker")
        .sheet(isPresented: $showMapPicker, onDismiss: {
            guard let candidate = pendingMapSelection else { return }
            pendingMapSelection = nil
            guard candidate.id != map.id else { return }
            if isPreview { requestSwitchMap(candidate) } else { openMap(candidate) }
        }) {
            NavigationStack {
                InstalledMapPicker(maps: library.sortedMaps, selectedID: map.id) { candidate in
                    pendingMapSelection = candidate
                    showMapPicker = false
                }
            }
        }
    }

    private enum MapLayerGroup: String, CaseIterable {
        case relief, contours, vegetation, water, roads, trails, peaks, facilities, boundaries, places, labels

        var title: String { rawValue.capitalized }
    }

    private var hiddenLayerGroups: Set<String> {
        Set(mapHiddenLayerGroups.split(separator: ",").map(String.init))
    }

    private var mapLayerPreferences: [String: Bool] {
        let hidden = hiddenLayerGroups
        return Dictionary(uniqueKeysWithValues: MapLayerGroup.allCases.map { group in
            let visible: Bool
            switch group {
            case .labels: visible = mapLabelsVisible
            case .contours: visible = mapContoursVisible
            default: visible = !hidden.contains(group.rawValue)
            }
            return (group.rawValue, visible)
        })
    }

    private var routeExplorerLayerBinding: Binding<Bool> {
        Binding(get: { library.routeExplorerEnabled(for: map) },
                set: { library.setRouteExplorerEnabled($0, for: map) })
    }

    private func layerVisibility(_ group: MapLayerGroup) -> Binding<Bool> {
        switch group {
        case .labels: return $mapLabelsVisible
        case .contours: return $mapContoursVisible
        default:
            return Binding(get: { !hiddenLayerGroups.contains(group.rawValue) }, set: { visible in
                var hidden = hiddenLayerGroups
                if visible { hidden.remove(group.rawValue) } else { hidden.insert(group.rawValue) }
                mapHiddenLayerGroups = hidden.sorted().joined(separator: ",")
            })
        }
    }

    /// Layer controls share one aligned row with Search and Reframe.
    private var layersControl: some View {
        Button {
            showLayerPanel = true
        } label: {
            Image(systemName: "square.3.layers.3d").font(.system(size: 16, weight: .medium))
                .foregroundStyle(Palette.orange).frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Map layers")
        .accessibilityIdentifier("mapControl.layers")
        .popover(isPresented: $showLayerPanel) {
            layerPanel
                .presentationCompactAdaptation(.popover)
                .onDisappear { layerSearch = "" }
        }
    }

    private var layerPanel: some View {
        let query = layerSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let groups = MapLayerGroup.allCases.filter {
            query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
                || $0.rawValue.localizedCaseInsensitiveContains(query)
        }
        let hasContours = navigationTerrainPack?.hasContours ?? (vectorSource?.contoursURL != nil)
        let rowHeight: CGFloat = 44
        let maxVisibleRows = compactHeight ? 3 : 5
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Map layers")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    showLayerPanel = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close map layers")
                .accessibilityIdentifier("mapLayers.close")
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search layers", text: $layerSearch)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityIdentifier("mapLayers.search")
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(Color.primary.opacity(0.08), in: Capsule())

            if groups.isEmpty {
                Text("No matching layers")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(groups, id: \.self) { group in
                            let available = group != .contours || hasContours
                            layerToggleRow(group, height: rowHeight)
                                .disabled(!available)
                                .opacity(available ? 1 : 0.5)
                        }
                    }
                }
                .frame(maxHeight: rowHeight * CGFloat(min(groups.count, maxVisibleRows)))
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .frame(width: 260)
        .padding(12)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mapLayers.panel")
    }

    private func layerToggleRow(_ group: MapLayerGroup, height: CGFloat) -> some View {
        let visibility = layerVisibility(group)
        let isVisible = visibility.wrappedValue
        return Button {
            visibility.wrappedValue.toggle()
        } label: {
            HStack {
                Text(group.title)
                Spacer()
                Image(systemName: isVisible ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isVisible ? Palette.orange : Color.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .frame(height: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isVisible ? "On" : "Off")
        .accessibilityIdentifier("mapLayers.toggle.\(group.rawValue)")
    }

    /// Route Explorer is a first-class discovery control, not a layer-menu
    /// preference: one tap toggles it, and the glyph state mirrors the layer.
    private var routeExplorerControl: some View {
        let enabled = routeExplorerLayerBinding.wrappedValue
        let navigating = activeNavigationRoute != nil
        return Button {
            routeExplorerLayerBinding.wrappedValue.toggle()
        } label: {
            Image(systemName: enabled ? "binoculars.fill" : "binoculars")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(enabled ? Palette.orange : Palette.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .disabled(navigating)
        .opacity(navigating ? 0.45 : 1)
        .accessibilityLabel("Route Explorer")
        .accessibilityValue(enabled ? "On" : "Off")
        .accessibilityHint(navigating
                           ? "Route Explorer is hidden while a route is active"
                           : enabled ? "Hides discoverable routes and trailhead badges"
                                     : "Shows discoverable routes and trailhead badges")
        .accessibilityIdentifier("mapControl.routeExplorer")
    }

    /// Needle rotation combines map rotation with device heading when available.
    private var compassAngle: CGFloat {
        // The needle describes map north, not the direction the phone happens
        // to face. northAngle is already the inverse of MapLibre camera heading.
        return readout.northAngle
    }

    /// The map control cluster is one connected glass pill: segments share a
    /// single continuous surface divided by hairlines instead of floating as
    /// separate circles. Every segment keeps a 44x44 hit target; portrait lays
    /// the pill out vertically and compact height rotates it horizontal.
    private var mapControlSurface: some View {
        let items = mapControlItems
        return Group {
            if !compactHeight {
                VStack(spacing: 0) { controlClusterSegments(items, horizontal: false) }
                    .controlClusterGlass()
            } else {
                HStack(spacing: 0) { controlClusterSegments(items, horizontal: true) }
                    .controlClusterGlass()
            }
        }
    }

    @ViewBuilder private func controlClusterSegments(_ items: [AnyView], horizontal: Bool) -> some View {
        ForEach(Array(items.enumerated()), id: \.offset) { index, item in
            if index > 0 {
                Rectangle()
                    .fill(Color.white.opacity(0.16))
                    .frame(width: horizontal ? 1 : 24, height: horizontal ? 24 : 1)
            }
            item
        }
    }

    private var mapControlItems: [AnyView] {
        var items: [AnyView] = [AnyView(iconControl("magnifyingglass", label: "Search") { showTahoePlaces = true })]
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-seed-pdf-direction-route"), !directionZoomProbeUsed {
            items.append(AnyView(iconControl("minus.magnifyingglass", label: "QA zoom beyond direction gate") {
                let coordinates = navigationRouteCoordinates
                guard !coordinates.isEmpty else { return }
                directionZoomProbeUsed = true
                commands.view?.focus(on: coordinates[coordinates.count / 2], metersPerPoint: 24)
            }
            .accessibilityIdentifier("qa.directionZoomOut")))
        }
        #endif
        if usesVectorMap { items.append(AnyView(layersControl)) }
        if !isPreview { items.append(AnyView(routeExplorerControl)) }
        items.append(AnyView(compassControl))
        items.append(AnyView(iconControl("location.fill", label: "Current location", action: recenter)))
        if isPreview {
            items.append(AnyView(iconControl("arrow.up.left.and.arrow.down.right", label: "Frame route") {
                commands.view?.frameRoute(displayedSegments.flatMap { $0.geometry ?? $0.points.map(\.coordinates) })
            }))
        } else if !navigationRouteCoordinates.isEmpty {
            items.append(AnyView(iconControl("arrow.up.left.and.arrow.down.right", label: "Frame route", action: frameNavigationRoute)))
        }
        return items
    }

    private var compassControl: some View {
        Button { commands.view?.northUp() } label: {
            CompassNeedle(angle: compassAngle)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Reset map to north up")
        .accessibilityValue("\(Int((readout.northAngle * 180 / .pi).rounded())) degrees")
    }

    private var terrainControl: some View {
        Button {
            commands.toggleTerrain()
        } label: {
            Text(terrainIs3D ? "3D" : "2D")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Palette.orange)
                .padding(.horizontal, 10)
                .frame(minWidth: 44, minHeight: 44)
                .pillGlass()
        }
        .disabled(!rendererReady)
        .accessibilityLabel("Map mode, \(terrainIs3D ? "3D" : "2D")")
        .accessibilityHint(terrainIs3D ? "Switch to 2D map" : "Switch to 3D terrain")
        .accessibilityIdentifier("navigate.terrain.mode")
    }

    private func iconControl(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 16, weight: .medium))
                .foregroundStyle(Palette.orange).frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }.accessibilityLabel(label)
    }

    private func validElevationMetric(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return value
    }

    private func sanitizedNavigationSegments(for route: TrailRoute) -> [TrailSegment] {
        route.segments.filter(\.visible).map { segment in
            var copy = segment
            guard let elevation = segment.elevation else { return copy }
            var lastDistance: Double?
            let samples = elevation.samples.compactMap { sample -> TrailElevationSample? in
                guard sample.distanceMeters.isFinite, sample.distanceMeters >= 0 else { return nil }
                if let lastDistance, sample.distanceMeters < lastDistance { return nil }
                if let elevationMeters = sample.elevationMeters, !elevationMeters.isFinite { return nil }
                lastDistance = sample.distanceMeters
                var valid = sample
                if let coordinates = valid.coordinates, !library.isValidRouteCoordinate(coordinates) {
                    valid.coordinates = nil
                }
                return valid
            }
            copy.elevation = TrailElevation(samples: samples,
                                            gainMeters: validElevationMetric(elevation.gainMeters),
                                            lossMeters: validElevationMetric(elevation.lossMeters),
                                            distanceMeters: validElevationMetric(elevation.distanceMeters))
            return copy
        }
    }

    private var navigationElevationSegments: [TrailSegment] {
        guard let route = activeNavigationRoute else { return [] }
        return sanitizedNavigationSegments(for: route)
    }

    private var hasNavigationElevationProfile: Bool {
        navigationElevationSegments.contains { segment in
            segment.elevation?.samples.contains(where: { $0.elevationMeters != nil }) == true
        }
    }

    private var navigationRoutePicker: some View {
        Button {
            showRoutePicker = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: activeNavigationRoute == nil ? "magnifyingglass" : "point.topleft.down.to.point.bottomright.curvepath")
                    .foregroundStyle(Palette.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(activeNavigationRoute?.name ?? "Search routes")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .foregroundStyle(Palette.text)
                    if let route = activeNavigationRoute,
                       let distance = route.summaryDistanceMeters {
                        let gain = route.summaryGainMeters
                        Text(displayUnits.routeDistanceSummary(meters: distance) + (gain.map { " · " + displayUnits.routeGainSummary(meters: $0) } ?? ""))
                            .font(.caption2)
                            .foregroundStyle(Palette.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Palette.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 44)
            .pillGlass()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(activeNavigationRoute?.name ?? "Search routes")
        .accessibilityValue(activeNavigationRoute?.name ?? "No route selected")
        .accessibilityHint("Search and choose a route overlapping this map")
        .accessibilityIdentifier("navigate.routePicker")
        .sheet(isPresented: $showRoutePicker) {
            NavigationRoutePickerSheet(routes: navigationRouteChoices,
                                       selectedRouteID: library.activeRouteID,
                                       showsCustomContent: true,
                                       onSelect: selectNavigationRoute)
                .preferredColorScheme(.dark)
        }
    }

    private func setRouteBlockExpanded(_ expanded: Bool) {
        guard routeBlockExpanded != expanded else { return }
        if reduceMotion {
            routeBlockExpanded = expanded
        } else {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) {
                routeBlockExpanded = expanded
            }
        }
    }

    /// Shared visible disclosure affordance used by Navigate and Create. The
    /// row itself is the 44-point control; VoiceOver hears one stable label
    /// with expanded/collapsed state in the value.
    private func elevationDisclosureRow(expanded: Bool, identifier: String, disabled: Bool = false,
                                        compact: Bool = false,
                                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: "chart.xyaxis.line")
                if !compact { Text("Elevation") }
                Image(systemName: expanded ? "chevron.down" : "chevron.up")
                    .font(.caption2.weight(.semibold))
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.white.opacity(0.06), in: Capsule())
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .accessibilityLabel("Elevation profile")
        .accessibilityValue(disabled ? "Unavailable" : (expanded ? "Expanded" : "Collapsed"))
        .accessibilityHint(disabled ? "Elevation data is unavailable for GeoPDF maps" : "Shows or hides the elevation chart")
        .accessibilityIdentifier(identifier)
    }

    private var navigationElevationUnavailable: some View {
        HStack(spacing: 8) {
            Image(systemName: "mountain.2")
            Text("Elevation data unavailable for this route")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, minHeight: compactHeight ? 52 : 68)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("navigate.elevationUnavailable")
    }

    @ViewBuilder private var navigationElevationContent: some View {
        if let route = activeNavigationRoute {
            if hasNavigationElevationProfile {
                LiveElevationPlot(segments: navigationElevationSegments, units: displayUnits,
                                  scrub: $navigationScrubDistance)
                    .frame(height: compactHeight ? 86 : 140)
                    .id("navigation-elevation-\(route.id)")
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("navigate.elevationProfile")
                    .accessibilityLabel("Elevation profile for \(route.name)")
            } else {
                navigationElevationUnavailable
            }
        } else {
            Text("Select a route to see elevation details.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: compactHeight ? 44 : 56)
        }
    }

    private var navigationRouteClearButton: some View {
        Button {
            library.activeRouteID = nil
            navigationScrubDistance = nil
            setRouteBlockExpanded(false)
        } label: {
            Image(systemName: "xmark.circle.fill")
                .font(.title3)
                .foregroundStyle(Palette.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Clear route")
        .accessibilityHint("Deselects the current route without opening another menu")
        .accessibilityIdentifier("navigate.routePicker.clear")
    }

    @ViewBuilder private var navigateRouteBlock: some View {
        if activeNavigationRoute == nil {
            Group {
                if routeExplorerEffectiveState.previewRouteID != nil {
                    RouteExplorerPreviewPanel(state: routeExplorerEffectiveState,
                                              candidates: explorerPanelCandidates,
                                              units: displayUnits,
                                              compactHeight: compactHeight,
                                              onPreview: updateExplorerPreview,
                                              onCancel: cancelExplorerPreview,
                                              onSelect: commitExplorerPreview,
                                              elevationRouteFor: explorerElevationRoute,
                                              trailheadCoordinate: singlePreviewTrailhead,
                                              copyTrailheadCoordinates: copyCoordinate,
                                              openTrailheadDirections: openTrailheadDirections)
                } else {
                    navigationRoutePicker
                }
            }
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(key: NavigateRouteBlockHeightKey.self, value: proxy.size.height)
                }
            )
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("navigate.routeBlock")
            .onPreferenceChange(NavigateRouteBlockHeightKey.self) { height in
                guard height.isFinite, height > 0 else { return }
                navigateRouteBlockHeight = height
            }
        } else {
            VStack(spacing: routeBlockExpanded ? 8 : 6) {
                HStack(spacing: 6) {
                    navigationRoutePicker
                    if let route = activeNavigationRoute,
                       let coordinate = exactRouteStartCoordinate(for: route) {
                        TrailheadActionsMenu(coordinate: coordinate,
                                             identifier: "navigate.trailhead",
                                             copyCoordinates: copyCoordinate,
                                             openDirections: openTrailheadDirections)
                    }
                    navigationRouteClearButton
                    Spacer(minLength: 0)
                    elevationDisclosureRow(expanded: routeBlockExpanded,
                                           identifier: "navigate.routeBlock.toggle",
                                           compact: true) {
                        setRouteBlockExpanded(!routeBlockExpanded)
                    }
                }

                if routeBlockExpanded {
                    navigationElevationContent
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, routeBlockExpanded ? 12 : 8)
            .glassSurface()
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(key: NavigateRouteBlockHeightKey.self, value: proxy.size.height)
                }
            )
            .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("navigate.routeBlock")
            .onPreferenceChange(NavigateRouteBlockHeightKey.self) { height in
                guard height.isFinite, height > 0 else { return }
                navigateRouteBlockHeight = height
            }
        }
    }

    private var compactRouteEditor: some View {
        VStack(spacing: 8) {
            // Selection info lives in its own block above the elevation graph.
            if let info = selectionInfo {
                selectionInfoRow(info)
                    .glassSurface()
                    .padding(.horizontal, 12)
            }
            graphBlock
                .glassSurface()
        }
        .padding(.bottom, 8)
    }

    /// Compact header: rename and Save share the top row while metrics and the
    /// chart disclosure share a second row that stacks for accessibility text.
    private var graphHeader: some View {
        let metrics = Group {
            Text(displayUnits.routeDistanceSummary(meters: draftDistanceMeters))
                .font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(Palette.text)
                .lineLimit(1).fixedSize()
            if hasCurrentProfile, computed.contains(where: { $0.elevation?.gainMeters != nil }) {
                let gain = computed.reduce(0) { $0 + ($1.elevation?.gainMeters ?? 0) }
                let loss = computed.reduce(0) { $0 + ($1.elevation?.lossMeters ?? 0) }
                if let gainLoss = displayUnits.gainLossSummary(gainMeters: gain, lossMeters: loss) {
                    Text(gainLoss)
                        .font(.caption2.monospacedDigit()).foregroundStyle(Palette.secondary)
                        .lineLimit(1).fixedSize()
                }
            }
        }
        let metricsRow = ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { metrics }
            VStack(alignment: .leading, spacing: 1) { metrics }
        }
        let disclosure = elevationDisclosureRow(expanded: createElevationExpanded && !isGeoPDF,
                                                identifier: "planner.elevationProfile.toggle",
                                                disabled: isGeoPDF,
                                                compact: true) {
            setCreateElevationExpanded(!createElevationExpanded)
        }
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Button {
                    draftRenameText = draftName
                    renamingDraft = true
                } label: {
                    HStack(spacing: 5) {
                        Text(draftName.isEmpty ? "Untitled Route" : draftName)
                            .font(.title3.weight(.semibold)).foregroundStyle(Palette.text)
                            .lineLimit(1).minimumScaleFactor(0.72).truncationMode(.tail)
                        Image(systemName: "pencil").font(.system(size: 11, weight: .bold)).foregroundStyle(Palette.secondary)
                    }
                    .frame(height: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("Rename route")
                .accessibilityIdentifier("planner.routeName")

                Circle()
                    .fill(isPersistedDraft ? Color.green : Color.yellow)
                    .frame(width: 7, height: 7)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Save status")
                    .accessibilityValue(isPersistedDraft ? "Saved" : "Unsaved changes")
                    .accessibilityIdentifier("planner.saveStatus")

                Button(action: saveDraftRoute) {
                    Label("Save", systemImage: "square.and.arrow.down")
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .frame(minHeight: 44)
                }
                .pillGlass()
                .disabled(!hasRouteLeg || (hasTerrain && !hasCurrentProfile))
                .accessibilityLabel("Save route")
                .accessibilityIdentifier("planner.save")

                disclosure
            }
            HStack(spacing: 6) {
                metricsRow
                Spacer(minLength: 0)
            }
        }
    }

    /// True when the routed profile actually contains elevation samples.
    /// Glacier (and any region missing elevation.sqlite) still routes, but the
    /// legs carry no elevation data — the graph must degrade to a stable empty
    /// state instead of collapsing out of the layout.
    private var hasElevationProfile: Bool {
        hasCurrentProfile && displayedSegments.contains { segment in
            guard let elevation = segment.elevation else { return false }
            return elevation.gainMeters != nil && !elevation.samples.isEmpty
        }
    }

    /// Placeholder that keeps the graph block at a stable height whenever the
    /// elevation plot cannot draw — no legs yet, no elevation sidecar for this
    /// map, routing still running, or routing failed.
    private var graphPlaceholder: some View {
        let message: String
        let icon: String
        if !hasRouteLeg {
            message = "Elevation profile · add two points"
            icon = "point.topleft.down.to.point.bottomright.curvepath"
        } else if !hasTerrain {
            message = "Elevation data unavailable for this map"
            icon = "mountain.2"
        } else if terrainError {
            message = "Routing data for this map could not be opened."
            icon = "exclamationmark.triangle"
        } else if !hasCurrentProfile {
            message = "Finding trails and elevation…"
            icon = "hourglass"
        } else {
            message = "Elevation data unavailable for this map"
            icon = "mountain.2"
        }
        return VStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 15, weight: .medium))
            Text(message).font(.caption).multilineTextAlignment(.center)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("planner.profilePlaceholder")
    }

    private var usesAccessibilityText: Bool {
        switch dynamicTypeSize {
        case .accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5:
            true
        default:
            false
        }
    }

    private func setCreateElevationExpanded(_ expanded: Bool) {
        guard createElevationExpanded != expanded else { return }
        if !expanded { scrubDistance = nil }
        if reduceMotion {
            createElevationExpanded = expanded
        } else {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) {
                createElevationExpanded = expanded
            }
        }
    }

    @ViewBuilder private var createElevationVisual: some View {
        if hasElevationProfile {
            LiveElevationPlot(segments: displayedSegments, units: displayUnits, scrub: $scrubDistance,
                              selectedPointID: selectedPointID, onSelectPoint: selectGraphPoint)
                .accessibilityElement(children: .ignore)
                .accessibilityIdentifier("planner.liveProfile")
                .accessibilityLabel("Elevation profile across all route segments")
                .accessibilityValue(routePartStatus ?? "")
        } else {
            graphPlaceholder
        }
    }

    private var graphBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            graphHeader
            if createElevationExpanded && !isGeoPDF {
                createElevationVisual
                    .frame(maxWidth: .infinity)
                    .frame(height: compactHeight ? 94 : 148)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            }
            // The disclosure hides only the plot/placeholder. Editing stays
            // reachable below it and no routing/profile state is recomputed.
            createToolRail()
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 8)
    }

    private func selectionInfoRow(_ info: SelectionInfo) -> some View {
        HStack(spacing: 10) {
            Image(systemName: info.icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(info.color.map { Color(hex: $0) } ?? Palette.orange)
                .frame(width: 26, height: 26)
            Text(info.title).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text).lineLimit(1)
            Spacer(minLength: 4)
            Button {
                if info.isPin {
                    if let pin = selectedPin { pinName = pin.name; pinIcon = pin.icon; fillPinCoordinateFields(pin.coordinates) }
                    pinCoordinateError = nil
                    showPinEditor = true
                } else {
                    beginPointEdit()
                }
            } label: {
                Label("Edit", systemImage: "pencil").font(.caption.weight(.semibold))
                    .padding(.horizontal, 10).frame(minHeight: 44)
            }
            .pillGlass()
            .accessibilityLabel(info.isPin ? "Edit pin" : "Edit point")
            Button { deleteSelection() } label: {
                Label("Delete", systemImage: "trash").font(.caption.weight(.semibold))
                    .padding(.horizontal, 10).frame(minHeight: 44)
            }
            .pillGlass()
            .accessibilityLabel(info.isPin ? "Delete pin" : "Delete point")
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
    }

    private func copyCoordinate(_ coordinate: [Double]) {
        guard coordinate.count == 2 else { return }
        UIPasteboard.general.string = String(format: "%.6f, %.6f", coordinate[1], coordinate[0])
        notice = "Coordinate copied"
    }

    private func openTrailheadDirections(_ coordinate: [Double]) {
        guard let point = RouteExplorerCandidate.validCoordinate(coordinate) else { return }
        let location = CLLocationCoordinate2D(latitude: point[1], longitude: point[0])
        let item = MKMapItem(placemark: MKPlacemark(coordinate: location))
        item.name = "Trailhead"
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving])
    }

    /// Parses "lat, lon" field text into a [longitude, latitude] coordinate.
    private func parsedCoordinate(latitude latText: String, longitude lonText: String) -> [Double]? {
        let lat = Double(latText.trimmingCharacters(in: .whitespaces))
        let lon = Double(lonText.trimmingCharacters(in: .whitespaces))
        guard let latitude = lat, let longitude = lon,
              latitude.isFinite, longitude.isFinite,
              (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        return [longitude, latitude]
    }

    private func coordinateFields(_ coordinate: [Double]) -> (lat: String, lon: String) {
        guard coordinate.count == 2 else { return ("", "") }
        return (String(format: "%.6f", coordinate[1]), String(format: "%.6f", coordinate[0]))
    }

    private func fillPinCoordinateFields(_ coordinate: [Double]) {
        let fields = coordinateFields(coordinate)
        pinEditorLat = fields.lat
        pinEditorLon = fields.lon
    }

    private func beginPointEdit() {
        guard let point = selectedPoint,
              let segmentIndex = draftSegments.firstIndex(where: { $0.points.contains { $0.id == point.id } }) else { return }
        let fields = coordinateFields(point.coordinates)
        editingPointID = point.id
        pointEditorName = point.name
        pointEditorColor = point.color ?? draftSegments[segmentIndex].color
        pointEditorLat = fields.lat
        pointEditorLon = fields.lon
        pointCoordinateError = nil
        showPointEditor = true
    }

    /// Validates the coordinate fields, then applies name/color/coordinate.
    /// Invalid input shows an inline error and keeps the sheet open.
    private func applyPointEditor() {
        guard let id = editingPointID else { showPointEditor = false; return }
        guard let coordinate = parsedCoordinate(latitude: pointEditorLat, longitude: pointEditorLon) else {
            pointCoordinateError = "Enter a valid latitude (−90…90) and longitude (−180…180)."
            return
        }
        pointCoordinateError = nil
        var name: String?
        var color: String?
        var target: [Double]?
        var found = false
        for segmentIndex in draftSegments.indices {
            guard let pointIndex = draftSegments[segmentIndex].points.firstIndex(where: { $0.id == id }) else { continue }
            found = true
            let trimmed = pointEditorName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, trimmed != draftSegments[segmentIndex].points[pointIndex].name {
                name = trimmed
            }
            if pointEditorColor != (draftSegments[segmentIndex].points[pointIndex].color ?? draftSegments[segmentIndex].color) {
                color = pointEditorColor
            }
            let currentFields = coordinateFields(draftSegments[segmentIndex].points[pointIndex].coordinates)
            // Compare numeric values, not text. Parsing the displayed canonical
            // value also prevents an untouched editor from rounding a more
            // precise stored coordinate merely because the fields show 6 decimals.
            let coordinatesUnchanged = parsedCoordinate(latitude: currentFields.lat, longitude: currentFields.lon) == coordinate
            if !coordinatesUnchanged { target = coordinate }
        }
        guard found else { showPointEditor = false; return }
        if name != nil || color != nil || target != nil { rememberEdit() }
        for segmentIndex in draftSegments.indices {
            guard let pointIndex = draftSegments[segmentIndex].points.firstIndex(where: { $0.id == id }) else { continue }
            if let name { draftSegments[segmentIndex].points[pointIndex].name = name }
            if let color { draftSegments[segmentIndex].points[pointIndex].color = color }
            if let target { draftSegments[segmentIndex].points[pointIndex].coordinates = target }
        }
        showPointEditor = false
    }

    private func deletePointInEditor() {
        guard let id = editingPointID else { showPointEditor = false; return }
        rememberEdit()
        for index in draftSegments.indices { draftSegments[index].points.removeAll { $0.id == id } }
        if selectedPointID == id { selectedPointID = nil }
        editingPointID = nil
        showPointEditor = false
    }

    private func selectGraphPoint(_ id: String) {
        guard draftSegments.contains(where: { $0.points.contains { $0.id == id } }) else { return }
        selectedPointID = id
        selectedPinID = nil
    }

    private func railControl(icon: String, label: String, identifier: String,
                             title: String? = nil, value: String = "", hint: String, disabled: Bool = false,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                Text(title ?? label)
                    .font(.caption2.weight(.semibold))
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(Palette.orange)
            .padding(.horizontal, 5)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(.white.opacity(0.16), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .accessibilityHint(hint)
        .accessibilityIdentifier(identifier)
    }

    /// Metadata-preserving draft transforms live in one native menu so the
    /// rail keeps four compact action controls.
    private var moreOptionsRailControl: some View {
        Menu {
            Button {
                applyDraftEdit(RouteDraftEdits.reversed(draftSnapshot))
            } label: {
                Label("Reverse route", systemImage: "arrow.left.and.right")
            }
            .disabled(!hasRouteLeg)
            Button {
                applyDraftEdit(RouteDraftEdits.outAndBack(draftSnapshot))
            } label: {
                Label("Out and back", systemImage: "arrow.uturn.right")
            }
            .disabled(!hasRouteLeg)
            Menu("Change route color") {
                ForEach(routePalette, id: \.color) { entry in
                    Button(entry.name) {
                        applyDraftEdit(RouteDraftEdits.recolored(draftSnapshot, color: entry.color))
                    }
                }
            }
        } label: {
            VStack(spacing: 2) {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 14, weight: .semibold))
                Text("More")
                    .font(.caption2.weight(.semibold))
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(Palette.orange)
            .padding(.horizontal, 5)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(.white.opacity(0.16), lineWidth: 1))
        }
        .accessibilityLabel("More Options")
        .accessibilityHint("Reverse, out-and-back, and route color edits")
        .accessibilityIdentifier("planner.moreOptions")
    }

    /// Compact history controls sit directly above the four-action editing
    /// rail, sharing its inset and trailing edge while keeping 44-point targets.
    private var createHistoryControls: some View {
        HStack(spacing: 0) {
            Button(action: undoEdit) {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.orange)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(editHistory.undoStack.isEmpty)
            .opacity(editHistory.undoStack.isEmpty ? 0.45 : 1)
            .accessibilityLabel("Undo")
            .accessibilityValue("\(editHistory.undoStack.count) edits available")
            .accessibilityHint("Reverts the most recent route edit")
            .accessibilityIdentifier("planner.undo")
            Rectangle().fill(.white.opacity(0.22)).frame(width: 1, height: 20).accessibilityHidden(true).allowsHitTesting(false)
            Button(action: redoEdit) {
                Image(systemName: "arrow.uturn.forward")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.orange)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(editHistory.redoStack.isEmpty)
            .opacity(editHistory.redoStack.isEmpty ? 0.45 : 1)
            .accessibilityLabel("Redo")
            .accessibilityValue("\(editHistory.redoStack.count) edits available")
            .accessibilityHint("Reapplies the most recently undone route edit")
            .accessibilityIdentifier("planner.redo")
        }
        .controlClusterGlass()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("planner.history")
    }

    @ViewBuilder private var pointRailControl: some View {
        if selectedPointID != nil {
            railControl(icon: "mappin.and.ellipse", label: "Move point", identifier: "planner.point",
                        hint: "Moves the selected route point to the crosshair",
                        disabled: mapCenterCoordinate == nil) {
                moveSelectionToCenter()
            }
        } else {
            railControl(icon: "smallcircle.filled.circle", label: "Add point", identifier: "planner.point",
                        hint: "Adds a route point at the crosshair",
                        disabled: mapCenterCoordinate == nil || selectedPinID != nil) {
                if let coordinate = mapCenterCoordinate { addDraftPoint(coordinate) }
            }
        }
    }

    @ViewBuilder private var pinRailControl: some View {
        if selectedPinID != nil {
            railControl(icon: "mappin.and.ellipse", label: "Move pin", identifier: "planner.pin",
                        hint: "Moves the selected pin to the crosshair",
                        disabled: mapCenterCoordinate == nil) {
                moveSelectionToCenter()
            }
        } else {
            railControl(icon: "mappin", label: "Add pin", identifier: "planner.pin",
                        hint: "Adds a pin at the crosshair",
                        disabled: mapCenterCoordinate == nil || selectedPointID != nil) {
                addPinAtCenter()
            }
        }
    }

    private var routingModeRailControl: some View {
        let magnet = effectiveRoutingMode == .magnet
        return railControl(icon: magnet ? "point.topleft.down.to.point.bottomright.curvepath" : "line.diagonal",
                           label: "Routing mode: \(magnet ? "Magnet" : "Line")",
                           identifier: "planner.routingMode",
                           title: magnet ? "Snap" : "Straight",
                           value: magnet ? "Magnet" : "Line",
                           hint: isGeoPDF
                               ? "GeoPDF maps use straight-line routing."
                               : magnet
                                   ? "Magnet snaps the next leg to available trails. Switch to Line for a straight leg."
                                   : "Line draws the next leg straight. Switch to Magnet to snap to available trails.",
                           disabled: isGeoPDF) {
            routingMode = routingMode == .magnet ? .line : .magnet
        }
    }

    /// Editing controls keep one hit-target height in a single equal-width row;
    /// accessibility text sizes use a non-overlapping two-column grid instead.
    @ViewBuilder private func createToolRail() -> some View {
        if usesAccessibilityText {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)], spacing: 4) {
                moreOptionsRailControl
                routingModeRailControl
                pinRailControl
                pointRailControl
            }
        } else {
            HStack(spacing: 4) {
                moreOptionsRailControl
                routingModeRailControl
                pinRailControl
                pointRailControl
            }
        }
    }

    private var mapCrosshair: some View {
        ZStack {
            Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5).frame(width: 30, height: 30)
            Color.white.frame(width: 22, height: 1.5)
            Color.white.frame(width: 1.5, height: 22)
            Circle().fill(Palette.orange).frame(width: 5, height: 5)
        }
        .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func draftCoordinateIsUsable(_ coordinate: [Double]) -> Bool {
        guard coordinate.count == 2 else { return false }
        guard RegionMapRegistry.source(for: map.regionID)?.footprint != nil else { return true }
        if library.routeCoordinate(coordinate, isCoveredBy: map) { return true }
        notice = "Move the map center inside the offline coverage."
        return false
    }

    private func addPinAtCenter() {
        guard let coordinate = mapCenterCoordinate, draftCoordinateIsUsable(coordinate) else { return }
        rememberEdit()
        let pin = TrailPin(id: UUID().uuidString, name: "Pin", icon: "campsite", coordinates: coordinate)
        draftPins.append(pin)
        selectedPointID = nil
        selectedPinID = pin.id
        pinName = pin.name
        pinIcon = pin.icon
        fillPinCoordinateFields(pin.coordinates)
        pinCoordinateError = nil
        showPinEditor = true
    }

    private func rememberEdit() {
        editHistory.remember(draftSnapshot)
    }

    /// Applies a metadata-preserving draft transform (reverse, out-and-back,
    /// recolor) as one undoable edit. No-op transforms record no history.
    private func applyDraftEdit(_ updated: TrailRoute) {
        guard updated != draftSnapshot else { return }
        rememberEdit()
        restoreDraftSnapshot(updated)
    }

    private func restoreDraftSnapshot(_ snapshot: TrailRoute) {
        draftName = snapshot.name; draftSegments = snapshot.segments; draftPins = snapshot.pins
        activeSegmentIndex = max(0, min(activeSegmentIndex, draftSegments.count - 1))
        selectedPointID = nil; selectedPinID = nil
    }

    private func undoEdit() {
        let current = draftSnapshot
        if let result = editHistory.undo(current: current) { restoreDraftSnapshot(result) }
    }

    private func redoEdit() {
        let current = draftSnapshot
        if let result = editHistory.redo(current: current) { restoreDraftSnapshot(result) }
    }
    private func selectMarker(_ coordinate: [Double]) {
        if let pin = draftPins.first(where: { $0.coordinates == coordinate }) {
            selectedPinID = pin.id; selectedPointID = nil; pinName = pin.name; pinIcon = pin.icon
        } else if let point = draftSegments.flatMap(\.points).first(where: { $0.coordinates == coordinate }) {
            selectedPointID = point.id; selectedPinID = nil
        }
    }

    private func addDraftPoint(_ coordinate: [Double]) {
        guard draftCoordinateIsUsable(coordinate) else { return }
        rememberEdit()
        let order = (draftSegments.flatMap(\.points).map(\.order).max() ?? 0) + 1
        let segment = draftSegments[activeSegmentIndex]
        let inheritedColor = segment.points.last?.color ?? segment.color
        let point = TrailRoutePoint(id: UUID().uuidString, name: "Point \(order)", order: order,
                                    coordinates: coordinate, color: inheritedColor)
        draftSegments[activeSegmentIndex].draftLegModes = segment.preparingDraftLegModes().draftLegModes
        if let previous = segment.points.last {
            draftSegments[activeSegmentIndex].draftLegModes?[TrailSegment.legKey(previous, point)] = effectiveRoutingMode
        }
        draftSegments[activeSegmentIndex].points.append(point)
    }

    private func handleDraftMapTap(_ coordinate: [Double]) {
        // Plain map taps (double-tap on empty map) clear the current selection;
        // marker taps are handled separately by selectMarker.
        selectedPointID = nil
        selectedPinID = nil
    }

    private func deleteSelection() {
        if let id = selectedPointID {
            rememberEdit()
            for index in draftSegments.indices { draftSegments[index].points.removeAll { $0.id == id } }
            selectedPointID = nil
        } else if let id = selectedPinID {
            rememberEdit()
            draftPins.removeAll { $0.id == id }
            selectedPinID = nil
        }
    }

    private func moveSelectionToCenter() {
        guard let coordinate = mapCenterCoordinate, draftCoordinateIsUsable(coordinate) else { return }
        if let id = selectedPointID {
            let matches = draftSegments.flatMap(\.points).filter { $0.id == id }
            if matches.contains(where: { $0.coordinates != coordinate }) { rememberEdit() }
            for segment in draftSegments.indices {
                for point in draftSegments[segment].points.indices where draftSegments[segment].points[point].id == id {
                    draftSegments[segment].points[point].coordinates = coordinate
                }
            }
            selectedPointID = nil
            notice = "Point moved."
        } else if let id = selectedPinID, let index = draftPins.firstIndex(where: { $0.id == id }) {
            if draftPins[index].coordinates != coordinate { rememberEdit() }
            draftPins[index].coordinates = coordinate
            selectedPinID = nil
            notice = "Pin moved."
        }
    }

    private func requestClose() {
        if savedSnapshot != draftSnapshot { leavePrompt = .close } else { goBack?() }
    }

    private func requestSwitchMap(_ candidate: MapRecord) {
        guard candidate.id != map.id else { return }
        if draftHasContent { leavePrompt = .switchMap(candidate) } else { openMap(candidate) }
    }

    private func confirmLeave(save: Bool) {
        let prompt = leavePrompt
        leavePrompt = nil
        switch prompt {
        case .close:
            if save {
                saveDraftRoute()
                if savedSnapshot == draftSnapshot { goBack?() }
            } else {
                library.clearDraft(for: map, editing: editingRoute?.id)
                goBack?()
            }
        case .switchMap(let chosen):
            if save {
                saveDraftRoute()
                if savedSnapshot == draftSnapshot { openMap(chosen) }
            } else {
                library.clearDraft(for: map, editing: editingRoute?.id)
                openMap(chosen)
            }
        case nil:
            break
        }
    }

    /// Clears every draft point and pin permanently for this editing session,
    /// leaving the user in Create with a blank route (unlike Discard, which closes).
    private func deleteAllPointsAndPins() {
        rememberEdit()
        let color = draftSegments.first?.color ?? "#ce5f32"
        let segmentID = draftSegments.first?.id ?? UUID().uuidString
        draftSegments = [TrailSegment(id: segmentID, name: "Segment 1", color: color, points: [])]
        activeSegmentIndex = 0
        draftPins = []
        selectedPointID = nil
        selectedPinID = nil
        library.clearDraft(for: map, editing: editingRoute?.id)
        leavePrompt = nil
        notice = "All points and pins deleted."
    }

    private func saveDraftRoute() {
        guard draftSegments.contains(where: { $0.points.count >= 2 }) else { notice = "Add at least two route points before saving."; return }
        guard !hasTerrain || hasCurrentProfile else { notice = "Wait for the route calculation before saving."; return }
        let segments = hasTerrain ? displayedSegments : draftSegments.map { segment -> TrailSegment in
            let points = segment.points
            var distance = 0.0
            if points.count > 1 {
                for index in 1..<points.count {
                    distance += CLLocation(latitude: points[index-1].coordinates[1], longitude: points[index-1].coordinates[0])
                        .distance(from: CLLocation(latitude: points[index].coordinates[1], longitude: points[index].coordinates[0]))
                }
            }
            return TrailSegment(id: segment.id, name: segment.name, color: segment.color, points: points,
                                geometry: points.map(\.coordinates),
                                elevation: TrailElevation(samples: [], gainMeters: nil, lossMeters: nil, distanceMeters: distance),
                                visible: segment.visible, gapBefore: segment.gapBefore,
                                draftLegModes: isGeoPDF && points.count > 1
                                    ? Dictionary(zip(points, points.dropFirst()).map {
                                        (TrailSegment.legKey($0.0, $0.1), TahoeRoutingMode.line)
                                    }, uniquingKeysWith: { first, _ in first })
                                    : segment.draftLegModes)
        }
        var route = editingRoute ?? TrailRoute(id: draftID, name: draftName, segments: segments, pins: draftPins)
        route.name = draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Untitled Route" : draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        route.segments = segments
        route.pins = draftPins
        if library.saveRoute(route) {
            library.linkRoute(route.id, to: map)
            savedSnapshot = draftSnapshot
            hasPersistedRoute = true
            library.clearDraft(for: map, editing: editingRoute?.id)
            notice = "Route saved to Library."
        }
    }

    private func recenter() {
        if isPreview {
            if let fix = library.validLocation,
               library.routeCoordinate([fix.coordinate.longitude, fix.coordinate.latitude], isCoveredBy: map) {
                commands.view?.recenter(fix)
            } else {
                commands.view?.recenterToRegion()
            }
            return
        }
        guard let fix = library.validLocation else {
            notice = "GPS location is unavailable."
            return
        }
        guard library.routeCoordinate([fix.coordinate.longitude, fix.coordinate.latitude], isCoveredBy: map) else {
            notice = "Your current location is not on the selected map."
            return
        }
        commands.view?.recenter(fix)
    }
}

private struct GlassSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: 24)
                    .fill(.ultraThinMaterial)
                    .overlay(RoundedRectangle(cornerRadius: 24).fill(Palette.charcoal.opacity(0.48)))
            }
            .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.22), lineWidth: 1))
            .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
    }
}
extension View {
    func glassSurface() -> some View { modifier(GlassSurface()) }
    func pillGlass() -> some View { modifier(PillGlass()) }
    fileprivate func circleGlass() -> some View { modifier(CircleGlass()) }
}

private struct PillGlass: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background {
                Capsule()
                    .fill(.ultraThinMaterial)
                    .overlay(Capsule().fill(Palette.charcoal.opacity(0.4)))
            }
            .overlay(Capsule().strokeBorder(.white.opacity(0.24), lineWidth: 1))
            .shadow(color: .black.opacity(0.16), radius: 4, y: 2)
    }
}

private struct CircleGlass: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background {
                Circle()
                    .fill(.ultraThinMaterial)
                    .overlay(Circle().fill(Palette.charcoal.opacity(0.4)))
            }
            .overlay(Circle().strokeBorder(.white.opacity(0.24), lineWidth: 1))
            .shadow(color: .black.opacity(0.16), radius: 4, y: 2)
    }
}

/// One continuous capsule surface for the connected map control cluster. The
/// capsule hugs the 44-point segments so the group reads as a single pill in
/// either orientation rather than a stack of separate controls. The backing is
/// deliberately darker than the floating readout chips: control glyphs must
/// stay legible over bright terrain and orthophoto content.
private struct ControlClusterGlass: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background {
                Capsule()
                    .fill(.regularMaterial)
                    .overlay(Capsule().fill(Palette.charcoal.opacity(0.62)))
            }
            .overlay(Capsule().strokeBorder(.white.opacity(0.3), lineWidth: 1))
            .shadow(color: .black.opacity(0.28), radius: 6, y: 2)
    }
}

private extension View {
    func controlClusterGlass() -> some View { modifier(ControlClusterGlass()) }
}

private struct CompassNeedle: View {
    let angle: CGFloat
    var body: some View {
        ZStack {
            Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1).padding(4)
            ZStack {
                Image(systemName: "location.north.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Palette.orange)
                Text("N").font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Palette.text).offset(y: -17)
            }.rotationEffect(.radians(Double(angle)))
        }
    }
}

struct ScaleInterval {
    let label: String
    let width: CGFloat
    init?(metersPerPoint: Double, units: DisplayUnits) {
        guard metersPerPoint.isFinite, metersPerPoint > 0 else { return nil }
        let target = metersPerPoint * 100
        // The scale follows the independent distance preference exactly; it
        // does not switch miles to feet or kilometers to meters at small sizes.
        let unitMeters = units.distance == .miles ? DisplayUnits.metersPerMile : 1_000.0
        let value = target / unitMeters
        guard value.isFinite, value > 0 else { return nil }
        let magnitude = pow(10, floor(log10(value)))
        let roundValue = [1.0, 2, 5, 10].map { $0 * magnitude }.last(where: { $0 <= value }) ?? magnitude
        width = CGFloat(roundValue * unitMeters / metersPerPoint)
        label = units.scaleDistanceLabel(meters: roundValue * unitMeters)
    }
}
