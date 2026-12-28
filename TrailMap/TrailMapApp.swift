import SwiftUI
import UniformTypeIdentifiers
import PDFKit
import Combine
import CoreLocation
import MapLibre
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
    @StateObject private var library = MapLibrary()
    @StateObject private var packStore = OfflinePackStore()
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = AppTab.library
    @State private var showOfflinePacks = false
    @State private var createMapID: UUID?
    @State private var editingRoute: TrailRoute?
    @State private var navigationFrameRequest: NavigationFrameRequest?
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
                              })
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
                        ActiveMap(map: map, openMap: openInNavigate,
                                  navigationFrameRequest: $navigationFrameRequest).id(map.id)
                    }
                    else { NavigateScreen(onChooseMap: { tab = .library }) }
                }
                    .tabItem { Label("Navigate", systemImage: "location.north.line") }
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
            .onChange(of: packStore.packs, initial: true) { _, packs in
                RegionMapRegistry.registerBuiltIns()
                packStore.refreshRegisteredSources()
                library.syncInstalledPacks(packs)
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active {
                    RegionMapRegistry.registerBuiltIns()
                    packStore.refreshRegisteredSources()
                    library.syncInstalledPacks(packStore.packs)
                    library.registerBundledTahoe()
                    library.registerBundledGlacier()
                    library.scanImportFolder()
                    #if DEBUG
                    // Debug/screenshot harness: `-debug-region <regionID>` opens the
                    // region's map directly so simctl-driven runs need no UI automation.
                    let args = ProcessInfo.processInfo.arguments
                    if let flag = args.firstIndex(of: "-debug-region"), args.indices.contains(flag + 1),
                       let target = library.maps.first(where: { $0.regionID == args[flag + 1] }) {
                        library.open(target)
                    }
                    #endif
                }
            }
        }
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

private enum RouteDistanceFilter: String, CaseIterable, Identifiable {
    case any = "Any distance", short = "Under 5 km", medium = "5–15 km", long = "Over 15 km"
    var id: String { rawValue }
    func includes(_ value: Double?) -> Bool {
        guard self != .any else { return true }
        guard let value else { return false }
        switch self { case .any: return true; case .short: return value < 5_000; case .medium: return (5_000...15_000).contains(value); case .long: return value > 15_000 }
    }
}

private enum RouteGainFilter: String, CaseIterable, Identifiable {
    case any = "Any gain", low = "Under 300 m", medium = "300–800 m", high = "Over 800 m"
    var id: String { rawValue }
    func includes(_ value: Double?) -> Bool {
        guard self != .any else { return true }
        guard let value else { return false }
        switch self { case .any: return true; case .low: return value < 300; case .medium: return (300...800).contains(value); case .high: return value > 800 }
    }
}

/// A compact searchable route list. Only trustworthy package metadata is
/// filterable; difficulty and area remain absent until packages source them.
private struct NavigationRoutePickerSheet: View {
    let routes: [NavigationRouteChoice]
    let selectedRouteID: String?
    let onSelect: (NavigationRouteChoice) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var distanceFilter = RouteDistanceFilter.any
    @State private var gainFilter = RouteGainFilter.any

    private var filteredRoutes: [NavigationRouteChoice] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return routes.filter {
            (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query))
                && distanceFilter.includes($0.distanceMeters)
                && gainFilter.includes($0.gainMeters)
        }
    }

    private func metric(_ route: NavigationRouteChoice) -> String? {
        var values: [String] = []
        if let distance = route.distanceMeters { values.append(String(format: "%.1f km", distance / 1000)) }
        if let gain = route.gainMeters { values.append("+\(Int(gain.rounded()).formatted()) m") }
        return values.isEmpty ? nil : values.joined(separator: " · ")
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Menu {
                            Picker("Distance", selection: $distanceFilter) {
                                ForEach(RouteDistanceFilter.allCases) { Text($0.rawValue).tag($0) }
                            }
                        } label: {
                            Label(distanceFilter == .any ? "Distance" : distanceFilter.rawValue,
                                  systemImage: "arrow.left.and.right")
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("navigate.distanceFilter")

                        Menu {
                            Picker("Elevation gain", selection: $gainFilter) {
                                ForEach(RouteGainFilter.allCases) { Text($0.rawValue).tag($0) }
                            }
                        } label: {
                            Label(gainFilter == .any ? "Elevation gain" : gainFilter.rawValue,
                                  systemImage: "mountain.2")
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("navigate.gainFilter")

                        if distanceFilter != .any || gainFilter != .any {
                            Button("Clear") { distanceFilter = .any; gainFilter = .any }
                                .buttonStyle(.bordered)
                        }
                    }.padding(.horizontal, 16).padding(.vertical, 10)
                }
                Divider()
                Group {
                    if routes.isEmpty {
                        ContentUnavailableView("No routes on this map", systemImage: "point.topleft.down.to.point.bottomright.curvepath",
                                               description: Text("Custom and included routes will appear here."))
                    } else if filteredRoutes.isEmpty {
                        ContentUnavailableView("No matching routes", systemImage: "magnifyingglass",
                                               description: Text("Try a different search or clear a filter."))
                    } else {
                        List(filteredRoutes) { route in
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
                        }.listStyle(.plain)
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
                                    Image(systemName: "map.fill")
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
                                   description: Text("Choose an offline map from Library to navigate."))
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
    @AppStorage("metricScale") private var metric = false
    private var versionBuild: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("Units") {
                    Picker("Distance and elevation", selection: $metric) {
                        Text("Imperial · mi / ft").tag(false)
                        Text("Metric · km / m").tag(true)
                    }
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

    private enum StorageDeleteTarget: Identifiable {
        case map(MapRecord), route(TrailRoute), pack(InstalledRegionPack)
        var id: String {
            switch self {
            case .map(let value): "map-\(value.id)"
            case .route(let value): "route-\(value.id)"
            case .pack(let value): "pack-\(value.id)"
            }
        }
        var title: String {
            switch self {
            case .map(let value): value.name
            case .route(let value): value.name
            case .pack(let value): value.name
            }
        }
        var kind: String {
            switch self { case .map: "offline map"; case .route: "saved route"; case .pack: "region pack" }
        }
    }

    private var packRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TrailMap/Packs", isDirectory: true)
    }
    private var routeBytes: Int64 {
        library.routes.reduce(0) { $0 + StorageReport.size(of: $1) }
    }
    private var totalBytes: Int64 {
        library.maps.reduce(0) { $0 + StorageReport.size(of: library.url($1)) }
        + packStore.packs.reduce(0) { $0 + StorageReport.size(of: packRoot.appendingPathComponent($1.id, isDirectory: true)) }
        + routeBytes
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("TrailMap storage").font(.headline)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))
                            .font(.title3.weight(.semibold)).monospacedDigit()
                    }
                    ProgressView(value: Double(totalBytes), total: Double(max(totalBytes, 1)))
                        .tint(Palette.orange)
                    Text("Maps, region data, and saved routes stored on this device.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 5)
            }
            if !library.maps.isEmpty {
                Section("Offline maps") {
                    ForEach(library.maps.sorted { StorageReport.size(of: library.url($0)) > StorageReport.size(of: library.url($1)) }) { map in
                        StorageRow(name: map.name, detail: "Offline map",
                                   bytes: StorageReport.size(of: library.url(map)), total: totalBytes) {
                            pendingDelete = .map(map)
                        }
                    }
                }
            }
            if !packStore.packs.isEmpty {
                Section("Region data and layers") {
                    ForEach(packStore.packs.sorted { StorageReport.size(of: packRoot.appendingPathComponent($0.id, isDirectory: true)) > StorageReport.size(of: packRoot.appendingPathComponent($1.id, isDirectory: true)) }) { pack in
                        StorageRow(name: pack.name, detail: "Map layers · revision \(pack.revision)",
                                   bytes: StorageReport.size(of: packRoot.appendingPathComponent(pack.id, isDirectory: true)), total: totalBytes) {
                            pendingDelete = .pack(pack)
                        }
                    }
                }
            }
            if !library.routes.isEmpty {
                Section("Saved routes") {
                    ForEach(library.routes.sorted { StorageReport.size(of: $0) > StorageReport.size(of: $1) }) { route in
                        StorageRow(name: route.name, detail: "Saved route", bytes: StorageReport.size(of: route), total: totalBytes) {
                            pendingDelete = .route(route)
                        }
                    }
                }
            }
            if library.maps.isEmpty && packStore.packs.isEmpty && library.routes.isEmpty {
                ContentUnavailableView("No TrailMap data", systemImage: "internaldrive",
                                       description: Text("Installed maps and saved routes will appear here."))
                    .listRowBackground(Color.clear)
            }
        }
        .navigationTitle("Storage")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Remove \(pendingDelete?.title ?? "item")?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
            Button("Remove \(pendingDelete?.kind ?? "item")", role: .destructive) {
                switch pendingDelete {
                case .map(let map): library.delete(map)
                case .route(let route): library.deleteRoute(route)
                case .pack(let pack): packStore.remove(pack)
                case nil: break
                }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            if case .map = pendingDelete {
                Text("The map will be removed. Any saved routes will remain in your library and show that their map is unavailable.")
            } else { Text("This removes the stored \(pendingDelete?.kind ?? "item") from this device.") }
        }
    }
}

private struct StorageRow: View {
    let name: String
    let detail: String
    let bytes: Int64
    let total: Int64
    let remove: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.body.weight(.medium)).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary)
                ProgressView(value: Double(bytes), total: Double(max(total, 1))).tint(Palette.orange)
            }
            Spacer(minLength: 4)
            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive, action: remove) { Label("Remove", systemImage: "trash") }
        }
    }
}

extension MapLibrary {
    func navigationMap(for route: TrailRoute) -> MapRecord? {
        let coordinates = routeCoordinates(for: route)
        func available(_ map: MapRecord) -> Bool {
            if let source = RegionMapRegistry.source(for: map.regionID) {
                guard let url = source.pmtilesURL else { return false }
                return FileManager.default.fileExists(atPath: url.path)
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

struct LibraryScreen: View {
    let showOfflinePacks: () -> Void
    let openInNavigate: (MapRecord) -> Void
    let openInCreate: (MapRecord) -> Void
    let editRoute: (TrailRoute) -> Void
    let navigateRoute: (TrailRoute) -> Bool
    let removeMap: (MapRecord) -> Void
    @EnvironmentObject var library: MapLibrary
    @AppStorage("metricScale") private var metric = false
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
    private func routesLinked(to map: MapRecord) -> [TrailRoute] {
        library.routes.filter { library.linkedMap(for: $0)?.id == map.id }
    }
    private func routeMatchesSearch(_ route: TrailRoute) -> Bool {
        search.isEmpty || route.name.localizedCaseInsensitiveContains(search)
    }
    private var visible: [MapRecord] {
        library.sortedMaps.filter { map in
            guard !search.isEmpty else { return true }
            if map.name.localizedCaseInsensitiveContains(search) { return true }
            if routesLinked(to: map).contains(where: routeMatchesSearch) { return true }
            return library.includedRouteSummaries(for: map).contains { $0.name.localizedCaseInsensitiveContains(search) }
        }
    }
    /// Routes linked to `map`, sorted by name and filtered by the search field.
    private func routesFor(_ map: MapRecord) -> [TrailRoute] {
        routesLinked(to: map)
            .filter { search.isEmpty || map.name.localizedCaseInsensitiveContains(search) || routeMatchesSearch($0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    /// Custom routes with no association or whose installed map/package is missing.
    private var unassignedRoutes: [TrailRoute] {
        library.routes
            .filter { route in
                guard let linked = library.linkedMap(for: route) else { return true }
                return !library.maps.contains(where: { $0.id == linked.id })
            }
            .filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    private func distanceLabel(_ meters: Double) -> String {
        metric ? String(format: "%.1f km", meters / 1000) : String(format: "%.1f mi", meters / 1609.344)
    }
    private func gainLabel(_ meters: Double) -> String {
        let value = Int((metric ? meters : meters * 3.28084).rounded())
        return "+\(value.formatted(.number)) \(metric ? "m" : "ft")"
    }
    var body: some View {
        NavigationStack {
            ZStack {
                Palette.charcoal.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Maps").font(.largeTitle.bold()).foregroundStyle(Palette.text)
                                Text("\(library.maps.count) offline maps · \(library.routes.count) routes")
                                    .font(.subheadline).foregroundStyle(Palette.secondary)
                            }
                            Spacer()
                            Menu {
                                Button("Import map (PDF)", systemImage: "map") { importing = true }
                                Button("Import route", systemImage: "point.topleft.down.to.point.bottomright.curvepath") { importingRoutes = true }
                                Button("Offline region packs", systemImage: "square.and.arrow.down") { showOfflinePacks() }
                            } label: {
                                Image(systemName: "plus").font(.title2.weight(.semibold)).frame(width: 48,height: 48)
                                    .background(.black.opacity(0.18), in: Circle())
                            }.tint(Palette.orange).accessibilityLabel("Import or add")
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
                            TextField("Search maps and routes", text: $search)
                                .padding(12).background(.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 12))
                                .accessibilityIdentifier("library.search")
                            let nearby = visible.filter { library.isAtLocation($0) }
                            let other = visible.filter { !library.isAtLocation($0) }
                            if !nearby.isEmpty {
                                Label("At Your Location", systemImage: "location.fill")
                                    .font(.headline).foregroundStyle(Palette.orange)
                                ForEach(nearby) { map in
                                    mapRow(map, nearby: true)
                                    if expandedMaps.contains(map.id) || !search.isEmpty { routeRows(for: map) }
                                }
                            }
                            if !other.isEmpty {
                                Text("Library").font(.headline)
                                ForEach(other) { map in
                                    mapRow(map, nearby: false)
                                    if expandedMaps.contains(map.id) || !search.isEmpty { routeRows(for: map) }
                                }
                            }
                            if !unassignedRoutes.isEmpty {
                                unassignedRoutesSection
                            }
                        }
                    }.padding(20)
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
                            Button("Open in Navigate", systemImage: "location") {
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
                                    if let distance = elevation.distanceMeters { LabeledContent("Distance", value: String(format: "%.2f km", distance / 1000)) }
                                    if let gain = elevation.gainMeters { LabeledContent("Elevation gain", value: String(format: "%.0f m", gain)) }
                                    if let loss = elevation.lossMeters { LabeledContent("Elevation loss", value: String(format: "%.0f m", loss)) }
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
                }, selectedRouteID: nil) { choice in
                    guard let summary = choice.includedRoute, let regionID = map.regionID,
                          let route = summary.trailRoute(regionID: regionID, revision: library.includedCatalog(for: map)?.revision) else { return }
                    _ = navigateRoute(route)
                }
                .preferredColorScheme(.dark)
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
        let includedKey = "included-\(map.id.uuidString)"
        return VStack(alignment: .leading, spacing: 5) {
            if !custom.isEmpty {
                routeGroupHeader("Custom Routes", count: custom.count, key: customKey, systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                if expandedRouteGroups.contains(customKey) || !search.isEmpty {
                    ForEach(custom) { route in routeRow(route).padding(.leading, 28) }
                }
            }
            if !included.isEmpty {
                routeGroupHeader("Included Routes", count: included.count, key: includedKey, systemImage: "map.fill")
                if expandedRouteGroups.contains(includedKey) || !search.isEmpty {
                    Button { includedBrowserMap = map } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "magnifyingglass").foregroundStyle(Palette.orange).frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Browse included routes").font(.subheadline.weight(.medium)).foregroundStyle(Palette.text)
                                Text("Search and filter package routes").font(.caption).foregroundStyle(Palette.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .padding(10).background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 28)
                    .accessibilityIdentifier("library.browseIncluded.\(map.id.uuidString)")
                }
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

    private func routeRow(_ route: TrailRoute) -> some View {
        Button { routeDetails = route } label: {
            HStack(spacing: 12) {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                    .foregroundStyle(Palette.orange).frame(width: 42, height: 42)
                    .background(.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 4) {
                    Text(route.name).foregroundStyle(Palette.text).font(.headline)
                    if let map = library.linkedMap(for: route) { Text(map.name).foregroundStyle(Palette.secondary).font(.caption) }
                    else if library.hasMissingLinkedMap(for: route) { Text("Map not installed").foregroundStyle(.orange).font(.caption) }
                    if let distance = route.summaryDistanceMeters, let gain = route.summaryGainMeters {
                        Text("\(distanceLabel(distance)) · \(gainLabel(gain)) · \(route.segments.count) segments · \(route.pins.count) pins")
                            .foregroundStyle(Palette.secondary).font(.caption)
                    } else {
                        Text("\(route.segments.count) segments · \(route.pins.count) pins")
                            .foregroundStyle(Palette.secondary).font(.caption)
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
            }.padding(10).background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
        }.buttonStyle(.plain)
        .accessibilityIdentifier("library.route.\(route.id)")
    }
    private func mapRow(_ map: MapRecord, nearby: Bool) -> some View {
        HStack(spacing: 12) {
            Button { openInNavigate(map) } label: {
                HStack(spacing: 12) {
                    Image(systemName: nearby ? "location.fill" : "map")
                        .font(.title2).foregroundStyle(Palette.orange)
                        .frame(width: 48,height: 48)
                        .background(.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(map.name).font(.headline).foregroundStyle(Palette.text)
                        Text(nearby ? "Covers your location" : "Ready")
                            .font(.caption).foregroundStyle(Palette.secondary)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            let customCount = routesLinked(to: map).count
            let includedCount = library.includedRouteSummaries(for: map).count
            if customCount + includedCount > 0 {
                Button {
                    if expandedMaps.contains(map.id) { expandedMaps.remove(map.id) } else { expandedMaps.insert(map.id) }
                } label: {
                    Image(systemName: expandedMaps.contains(map.id) ? "chevron.down" : "chevron.right")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Palette.secondary)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel((expandedMaps.contains(map.id) ? "Hide routes for " : "Show routes for ") + map.name)
                .accessibilityValue(expandedMaps.contains(map.id) ? "Expanded" : "Collapsed")
                .accessibilityIdentifier("library.mapRoutes.\(map.id.uuidString)")
            }
            Menu {
                Button("Open in Navigate", systemImage: "location") { openInNavigate(map) }
                Button("Open in Create", systemImage: "map") { openInCreate(map) }
                Button("Rename", systemImage: "pencil") { newName = map.name; renaming = map }
                Button("Details", systemImage: "info.circle") { details = map }
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = map }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44,height: 44)
            }.accessibilityLabel("Actions for \(map.name)")
        }
        .padding(12)
        .accessibilityIdentifier("library.map.\(map.id.uuidString)")
        .background(nearby ? Palette.orange.opacity(0.19) : Color.black.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(nearby ? Palette.orange : .clear, lineWidth: 1))
    }
}

private struct RouteShareItem: Identifiable {
    let id = UUID()
    let url: URL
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
    let select: (TahoeResources.Place) -> Void
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @Environment(\.dismiss) private var dismiss

    private var matching: [TahoeResources.Place] {
        var seen = Set<String>()
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return places.filter { place in
            let fields = [place.name, place.kind ?? ""] + (place.aliases ?? [])
            guard search.isEmpty || fields.contains(where: { $0.localizedStandardContains(search) }) else { return false }
            return seen.insert(place.id).inserted
        }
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
                        if let target = coordinateTarget { placeRow(target, icon: "location") }
                        ForEach(matching) { place in placeRow(place, icon: "mappin") }
                        if matching.isEmpty && coordinateTarget == nil {
                            Text(query.isEmpty ? "No places available." : "No places match “\(query)”.")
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
                    if let kind = place.kind {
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
        .accessibilityHint(place.kind ?? "Place")
    }
}

/// Elevation graph for the saved-route details sheet. Reuses the live plot so
/// the saved profile gets the same elevation/distance axis labels.
private struct SavedRouteProfile: View {
    let segments: [TrailSegment]
    @AppStorage("metricScale") private var metric = false
    @State private var scrub: Double? = nil
    var body: some View {
        LiveElevationPlot(segments: segments, metric: metric, scrub: $scrub)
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
    let metric: Bool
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
        String(format: metric ? "%.1f km" : "%.1f mi", metric ? meters / 1000 : meters / 1609.344)
    }
    private func elevationLabel(_ meters: Double) -> String {
        let value = Int((metric ? meters : meters * 3.28084).rounded())
        return "\(value.formatted(.number))\(metric ? " m" : " ft")"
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
        let label = "\(distanceLabel(distance)) · \(elevationLabel(elevation))"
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
    @AppStorage("metricScale") private var metric = false
    @AppStorage("mapLabelsVisible") private var mapLabelsVisible = true
    @AppStorage("mapContoursVisible") private var mapContoursVisible = true
    @AppStorage("mapHiddenLayerGroups") private var mapHiddenLayerGroups = ""
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    let map: MapRecord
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
    @State private var draftName = "New Route"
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
    @State private var undoStack: [TrailRoute] = []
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
    @State private var keyboardVisible = false
    @State private var pendingActiveRouteFrame = false
    @State private var routeBlockExpanded = false
    @State private var showRoutePicker = false
    @State private var navigationScrubDistance: Double?
    @State private var navigateRouteBlockHeight: CGFloat = 0
    @State private var navigateBottomSafeAreaInset: CGFloat = 0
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
    private var vectorSource: RegionMapSource? { RegionMapRegistry.source(for: map.regionID) }
    private var navigationTerrainPack: NavigationTerrainPack? {
        guard !isPreview, !inlineTerrainFailed else { return nil }
        return NavigationTerrainPack.resolve(vectorSource)
    }
    private var compactHeight: Bool { verticalSizeClass == .compact }
    private var hasTerrain: Bool { vectorSource?.terrainURL != nil }
    private var usesVectorMap: Bool { vectorSource?.pmtilesURL != nil }
    private var hasRouteLeg: Bool { draftSegments.contains { $0.points.count > 1 } }
    private var hasCurrentProfile: Bool { completedKey == geometryKey && !terrainError }
    private var draftSnapshot: TrailRoute {
        TrailRoute(id: draftID, name: draftName, segments: draftSegments, pins: draftPins)
    }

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
        for segment in segments {
            let points = segment.points.map(\.coordinates)
            let labels = segment.points.map { String($0.order) }
            let colors = segment.points.map { $0.color ?? segment.color }
            if let legs = segment.localLegs, !legs.isEmpty {
                for (legIndex, leg) in legs.enumerated() {
                    for (partIndex, part) in leg.resolvedParts.enumerated() {
                        let includePoints = includeControlPoints && legIndex == 0 && partIndex == 0
                        overlay.append(CanvasRouteSegment(id: "\(idPrefix)\(segment.id)-\(legIndex)-\(partIndex)",
                                                          color: incomingLegColor(segment, legIndex: legIndex),
                                                          coordinates: part.coordinates,
                                                          pointCoordinates: includePoints ? points : [],
                                                          visible: segment.visible,
                                                          dashed: part.kind != .network,
                                                          pointLabels: includePoints ? labels : [],
                                                          pointColors: includePoints ? colors : []))
                    }
                }
            } else {
                let coordinates = useSavedGeometry ? savedLine(for: segment) : (hasTerrain ? [] : points)
                overlay.append(CanvasRouteSegment(id: idPrefix + segment.id, color: segment.color,
                                                  coordinates: coordinates,
                                                  pointCoordinates: includeControlPoints ? points : [],
                                                  visible: segment.visible,
                                                  pointLabels: includeControlPoints ? labels : [],
                                                  pointColors: includeControlPoints ? colors : []))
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
        let custom = overlappingNavigationRoutes.map {
            NavigationRouteChoice(id: $0.id, name: $0.name,
                                  distanceMeters: $0.summaryDistanceMeters, gainMeters: $0.summaryGainMeters,
                                  customRoute: $0, includedRoute: nil)
        }
        let included = library.includedRouteSummaries(for: map).map {
            NavigationRouteChoice(id: $0.typedID, name: $0.name,
                                  distanceMeters: $0.distanceMeters, gainMeters: $0.gainMeters,
                                  customRoute: nil, includedRoute: $0)
        }
        return (custom + included).sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    private var activeNavigationRoute: TrailRoute? {
        guard !isPreview, let activeRouteID = library.activeRouteID else { return nil }
        return overlappingNavigationRoutes.first { $0.id == activeRouteID }
            ?? library.includedTrailRoute(typedID: activeRouteID)
    }

    private var navigationOverlay: [CanvasRouteSegment] {
        guard !isPreview, let route = activeNavigationRoute else { return [] }
        return routeCanvasSegments(for: route.segments.filter(\.visible),
                                   includeControlPoints: false, useSavedGeometry: true,
                                   idPrefix: route.id + ":")
    }

    private var navigationPinOverlay: [CanvasMapPin] {
        guard !isPreview, let route = activeNavigationRoute else { return [] }
        return route.pins.map { CanvasMapPin(id: route.id + ":" + $0.id, icon: $0.icon, coordinates: $0.coordinates, name: $0.name) }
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
        let fallbackBlockHeight: CGFloat = routeBlockExpanded ? (compactHeight ? 220 : 300) : 84
        let blockHeight = navigateRouteBlockHeight > 0 ? navigateRouteBlockHeight : fallbackBlockHeight
        let outerBottomPadding: CGFloat = compactHeight ? 6 : 10
        return blockHeight + outerBottomPadding + navigateBottomSafeAreaInset + 12
    }

    private func frameNavigationRoute() {
        commands.view?.frameRoute(navigationRouteCoordinates, bottomInset: navigationFrameBottomInset)
    }

    private func selectNavigationRoute(_ choice: NavigationRouteChoice) {
        guard navigationRouteChoices.contains(where: { $0.id == choice.id }) else { return }
        guard choice.customRoute != nil || choice.includedRoute?.trailRoute(regionID: map.regionID ?? "", revision: library.includedCatalog(for: map)?.revision) != nil else { return }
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
                                  visible: true, dashed: true)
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
        ZStack {
            if let pack = navigationTerrainPack {
                NavigationTerrainView(pack: pack, commands: commands,
                                      routeSegments: navigationOverlay, routePins: navigationPinOverlay,
                                      location: library.validLocation, cursorCoordinate: navigationCursorCoordinate,
                                      layers: mapLayerPreferences, onCamera: { camera in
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
            } else if let source = vectorSource, let vectorMap = source.pmtilesURL {
                TileMapSurface(pmtilesURL: vectorMap, terrainURL: source.terrainURL,
                               contoursURL: source.contoursURL,
                               labelsVisible: mapLabelsVisible, contoursVisible: mapContoursVisible,
                               layerGroups: mapLayerPreferences,
                               regionBounds: source.coverageBounds, location: library.validLocation,
                               commands: commands, state: library.viewport(map.id),
                               onChange: handleMapChange,
                               routeSegments: isPreview ? routeOverlay : navigationOverlay,
                               routePins: isPreview ? pinOverlay : navigationPinOverlay,
                               selectedPointCoordinate: isPreview ? selectedPointCoordinate : nil,
                               selectedPinCoordinate: isPreview ? selectedPinCoordinate : nil,
                               cursorCoordinate: usesVectorMap ? (isPreview ? cursorCoordinate : navigationCursorCoordinate) : nil,
                               onMapTap: isPreview ? handleDraftMapTap : nil,
                               onMarkerTap: isPreview ? selectMarker : nil,
                               onCenterChanged: { mapCenterCoordinate = $0 })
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
                          onCenterChanged: { mapCenterCoordinate = $0 })
                    .ignoresSafeArea()
                    .overlay(alignment: .center) {
                        if isPreview { mapCrosshair }
                    }
            }
            VStack(spacing: 0) {
                if isPreview {
                    HStack(spacing: 8) {
                        Button(action: saveDraftRoute) {
                            Image(systemName: "square.and.arrow.down").font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Palette.orange).frame(width: 44, height: 44).circleGlass()
                        }
                        .disabled(!hasRouteLeg || (hasTerrain && !hasCurrentProfile))
                        .accessibilityLabel("Save route")
                        Spacer(minLength: 4)
                        mapPickerPill
                        Spacer(minLength: 4)
                        Button { requestClose() } label: {
                            Image(systemName: "xmark").font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Palette.orange).frame(width: 44, height: 44).circleGlass()
                        }.accessibilityLabel("Close route editor")
                    }
                } else {
                    mapPickerPill
                }

                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 8) {
                        if let scale = ScaleInterval(metersPerPoint: readout.metersPerPoint, metric: metric) {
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
                        if navigationTerrainPack != nil {
                            terrainControl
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
                if isPreview {
                    if compactHeight {
                        createToolRail
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.trailing, 10)
                            .padding(.bottom, 4)
                    }
                    compactRouteEditor
                } else {
                    navigateRouteBlock
                        .padding(.bottom, compactHeight ? 6 : 10)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, compactHeight ? 16 : 8)
            if isPreview && !compactHeight {
                createToolRail
                    .padding(.bottom, railLifted ? 340 : 230)
                    .padding(.trailing, 10)
                    .animation(.spring(response: 0.5, dampingFraction: 0.8), value: railLifted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
        }
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: NavigateBottomSafeAreaKey.self,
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
            if isPreview, !openedDraft {
                if let draft = library.draft(for: map, editing: editingRoute?.id) ?? editingRoute,
                   !draft.segments.isEmpty {
                    draftID = draft.id
                    draftName = draft.name
                    draftSegments = normalizedSegmentsForEditing(draft.segments)
                    draftPins = draft.pins
                    activeSegmentIndex = draftSegments.count - 1
                }
                if let saved = editingRoute {
                    savedSnapshot = TrailRoute(id: saved.id, name: saved.name,
                                               segments: normalizedSegmentsForEditing(saved.segments), pins: saved.pins)
                } else {
                    let emptySegments = normalizedSegmentsForEditing([TrailSegment(id: draftSegments[0].id, name: "Segment 1", color: draftSegments[0].color, points: [])])
                    savedSnapshot = TrailRoute(id: draftID, name: "New Route", segments: emptySegments, pins: [])
                }
                openedDraft = true
            }
            if draftSegments.allSatisfy({ $0.points.isEmpty }) {
                let used = Set(library.routes.flatMap { $0.segments.map(\.color) })
                if let color = routeColors.first(where: { !used.contains($0) }) { draftSegments[0].color = color }
            }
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
        .sheet(isPresented: $showPinEditor) {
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
        .sheet(isPresented: $showTahoePlaces) {
            TahoePlacePicker(places: RegionResources.places(for: map.regionID)) { place in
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
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false
        }
        .sheet(isPresented: $showPointEditor) {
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
            Image(systemName: "map").foregroundStyle(Palette.orange)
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
        Menu {
            ForEach(library.sortedMaps) { candidate in
                Button {
                    guard candidate.id != map.id else { return }
                    if isPreview { requestSwitchMap(candidate) } else { openMap(candidate) }
                } label: {
                    Label(candidate.name, systemImage: candidate.id == map.id ? "checkmark" : "map")
                }
            }
        } label: {
            Group {
                if isPreview {
                    mapPickerLabelContent
                        .frame(maxWidth: 180)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                } else {
                    mapPickerLabelContent
                        .padding(.horizontal, 14)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .pillGlass()
        }
        .accessibilityLabel("Current map: \(map.name). Switch map")
        .accessibilityIdentifier(isPreview ? "create.mapPicker" : "navigate.mapPicker")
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
        Menu {
            ForEach(MapLayerGroup.allCases, id: \.self) { group in
                Toggle(group.title, isOn: layerVisibility(group))
                    .disabled(group == .contours && !(navigationTerrainPack?.hasContours ?? (vectorSource?.contoursURL != nil)))
            }
        } label: {
            Image(systemName: "square.3.layers.3d").font(.system(size: 16, weight: .medium))
                .foregroundStyle(Palette.orange).frame(width: 44, height: 44).circleGlass()
        }.accessibilityLabel("Map layers")
    }

    /// Needle rotation combines map rotation with device heading when available.
    private var compassAngle: CGFloat {
        // The needle describes map north, not the direction the phone happens
        // to face. northAngle is already the inverse of MapLibre camera heading.
        return readout.northAngle
    }

    private var mapControlSurface: some View {
        Group {
            if !isPreview && !compactHeight {
                VStack(alignment: .trailing, spacing: 8) { mapControlButtons }
            } else {
                HStack(spacing: 6) { mapControlButtons }
            }
        }
    }

    @ViewBuilder private var mapControlButtons: some View {
        iconControl("magnifyingglass", label: "Search") { showTahoePlaces = true }
        if usesVectorMap { layersControl }
        if isPreview {
            iconControl("viewfinder", label: "Frame route") {
                commands.view?.frameRoute(displayedSegments.flatMap { $0.geometry ?? $0.points.map(\.coordinates) })
            }
        } else {
            iconControl("location.fill", label: "Current location", action: recenter)
            if !navigationRouteCoordinates.isEmpty {
                iconControl("arrow.up.left.and.arrow.down.right", label: "Frame route", action: frameNavigationRoute)
            }
        }
        Button { commands.view?.northUp() } label: {
            CompassNeedle(angle: compassAngle)
                .frame(width: 44, height: 44).circleGlass()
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
                .foregroundStyle(Palette.orange).frame(width: 44, height: 44).circleGlass()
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
                        Text(String(format: "%.1f km", distance / 1000) + (gain.map { " · +\(Int($0.rounded()).formatted()) m" } ?? ""))
                            .font(.caption2)
                            .foregroundStyle(Palette.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.up")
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
                                       onSelect: selectNavigationRoute)
                .preferredColorScheme(.dark)
        }
    }

    private func setRouteBlockExpanded(_ expanded: Bool) {
        guard routeBlockExpanded != expanded else { return }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) {
            routeBlockExpanded = expanded
        }
    }

    private var routeBlockDragGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onEnded { value in
                let vertical = value.translation.height
                let horizontal = value.translation.width
                guard abs(vertical) >= 28, abs(vertical) > abs(horizontal) * 1.2 else { return }
                if vertical < 0 { setRouteBlockExpanded(true) }
                else { setRouteBlockExpanded(false) }
            }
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
                LiveElevationPlot(segments: navigationElevationSegments, metric: metric,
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

    @ViewBuilder private var navigateRouteBlock: some View {
        if activeNavigationRoute == nil {
            navigationRoutePicker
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
            VStack(spacing: routeBlockExpanded ? 8 : 1) {
                Button { setRouteBlockExpanded(!routeBlockExpanded) } label: {
                    Capsule()
                        .fill(.white.opacity(0.42))
                        .frame(width: 30, height: 4)
                        .padding(.bottom, 2)
                        .frame(maxWidth: .infinity, minHeight: 34, alignment: .bottom)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .simultaneousGesture(routeBlockDragGesture)
                .accessibilityLabel(routeBlockExpanded ? "Collapse route details" : "Expand route details")
                .accessibilityHint("Shows or hides route elevation details")
                .accessibilityIdentifier("navigate.routeBlock.toggle")

                HStack(spacing: 6) {
                    navigationRoutePicker
                    Button {
                        library.activeRouteID = nil
                        setRouteBlockExpanded(false)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(Palette.secondary)
                            .frame(width: 40, height: 40)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear route")
                    .accessibilityHint("Deselects the current route without opening another menu")
                    .accessibilityIdentifier("navigate.routePicker.clear")
                }

                if routeBlockExpanded {
                    navigationElevationContent
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, routeBlockExpanded ? 4 : 0)
            .padding(.bottom, routeBlockExpanded ? 12 : 4)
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
                .padding(.horizontal, 12)
        }
        .padding(.bottom, 14)
    }

    /// One-row header: tappable route name (rename) on the left, distance and
    /// elevation gain on the right. The metrics are `fixedSize` so they never
    /// compress or overlap; the route name truncates instead.
    private var graphHeader: some View {
        HStack(alignment: .center, spacing: 10) {
            Button {
                draftRenameText = draftName
                renamingDraft = true
            } label: {
                HStack(spacing: 5) {
                    Text(draftName.isEmpty ? "Untitled Route" : draftName)
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text)
                        .lineLimit(1).truncationMode(.tail)
                    Image(systemName: "pencil").font(.system(size: 11, weight: .bold)).foregroundStyle(Palette.secondary)
                }
                .frame(minHeight: 32, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Rename route")
            .accessibilityIdentifier("planner.routeName")
            Spacer(minLength: 8)
            Text(String(format: metric ? "%.2f km" : "%.2f mi", draftDistanceMeters / (metric ? 1000 : 1609.344)))
                .font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(Palette.text)
                .lineLimit(1).fixedSize()
            if hasCurrentProfile, computed.contains(where: { $0.elevation?.gainMeters != nil }) {
                let gain = computed.reduce(0) { $0 + ($1.elevation?.gainMeters ?? 0) }
                let loss = computed.reduce(0) { $0 + ($1.elevation?.lossMeters ?? 0) }
                Text(String(format: "+%.0f / −%.0f %@", gain * (metric ? 1 : 3.28084),
                            loss * (metric ? 1 : 3.28084), metric ? "m" : "ft"))
                    .font(.caption2.monospacedDigit()).foregroundStyle(Palette.secondary)
                    .lineLimit(1).fixedSize()
            }
        }
        .accessibilityIdentifier("planner.metrics")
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
        .frame(maxWidth: .infinity, minHeight: compactHeight ? 64 : 110)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("planner.profilePlaceholder")
    }

    private var graphBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            graphHeader
            if hasElevationProfile {
                LiveElevationPlot(segments: displayedSegments, metric: metric, scrub: $scrubDistance,
                                  selectedPointID: selectedPointID, onSelectPoint: selectGraphPoint)
                    .frame(height: compactHeight ? 74 : 148)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("planner.liveProfile")
                    .accessibilityLabel("Elevation profile across all route segments")
                    .accessibilityValue(routePartStatus ?? "")
            } else {
                graphPlaceholder
            }
        }.padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 14)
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
            let coordinatesWereEdited = pointEditorLat.trimmingCharacters(in: .whitespaces) != currentFields.lat
                || pointEditorLon.trimmingCharacters(in: .whitespaces) != currentFields.lon
            if coordinatesWereEdited { target = coordinate }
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

    /// The rail steps aside (animated) whenever the selection block, keyboard,
    /// or a dialog needs the lower-right corner.
    private var railLifted: Bool {
        selectionInfo != nil || keyboardVisible || leavePrompt != nil
    }

    private var createToolRail: some View {
        Group {
        if compactHeight {
            HStack(spacing: 8) {
                railControls
            }
        } else {
            VStack(spacing: 8) {
                railControls
            }
        }
        }
    }

    @ViewBuilder private var railControls: some View {
            railIcon("arrow.uturn.backward", label: "Undo") { undoEdit() }
                .disabled(undoStack.isEmpty)
            if selectedPointID != nil {
                railPill("Move point", icon: "mappin.and.ellipse") { moveSelectionToCenter() }
                    .disabled(mapCenterCoordinate == nil)
                    .accessibilityLabel("Move point")
            } else {
                railPill("Point", icon: "smallcircle.filled.circle") {
                    if let coordinate = mapCenterCoordinate { addDraftPoint(coordinate) }
                }
                .disabled(mapCenterCoordinate == nil || selectedPinID != nil)
                .accessibilityLabel("Add point")
            }
            if selectedPinID != nil {
                railPill("Move pin", icon: "mappin.and.ellipse") { moveSelectionToCenter() }
                    .disabled(mapCenterCoordinate == nil)
                    .accessibilityLabel("Move pin")
            } else {
                railPill("Pin", icon: "mappin") { addPinAtCenter() }
                    .disabled(mapCenterCoordinate == nil || selectedPointID != nil)
                    .accessibilityLabel("Add pin")
        }
            Button {
                routingMode = routingMode == .magnet ? .line : .magnet
            } label: {
                Label(routingMode == .magnet ? "Magnet" : "Line",
                      systemImage: routingMode == .magnet ? "point.topleft.down.to.point.bottomright.curvepath" : "line.diagonal")
                    .font(.caption.weight(.semibold)).padding(.horizontal, 12).frame(minHeight: 40).pillGlass()
            }
            .accessibilityLabel("Routing mode: \(routingMode == .magnet ? "Magnet" : "Line")")
            .accessibilityIdentifier("planner.routingMode")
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

    private func railPill(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label {
                Text(title)
            } icon: {
                Image(systemName: icon).foregroundStyle(Palette.orange)
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 14).frame(minHeight: 40)
            .pillGlass()
        }
    }

    private func addPinAtCenter() {
        guard let coordinate = mapCenterCoordinate else { return }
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

    private func railIcon(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Palette.orange).frame(width: 44, height: 44).circleGlass()
        }
        .accessibilityLabel(label)
        .accessibilityValue(label == "Undo" ? "\(undoStack.count) edits available" : "")
    }


    private func rememberEdit() {
        let snapshot = draftSnapshot
        // Avoid creating an undo step for a no-op editor dismissal or a move
        // that resolved to the point's current coordinates.
        if undoStack.last == snapshot { return }
        undoStack.append(snapshot)
        if undoStack.count > 100 { undoStack.removeFirst() }
    }
    private func undoEdit() {
        guard let previous = undoStack.popLast() else { return }
        draftName = previous.name; draftSegments = previous.segments; draftPins = previous.pins
        activeSegmentIndex = min(activeSegmentIndex, draftSegments.count - 1)
        selectedPointID = nil; selectedPinID = nil
    }
    private func selectMarker(_ coordinate: [Double]) {
        if let pin = draftPins.first(where: { $0.coordinates == coordinate }) {
            selectedPinID = pin.id; selectedPointID = nil; pinName = pin.name; pinIcon = pin.icon
        } else if let point = draftSegments.flatMap(\.points).first(where: { $0.coordinates == coordinate }) {
            selectedPointID = point.id; selectedPinID = nil
        }
    }

    private func addDraftPoint(_ coordinate: [Double]) {
        guard coordinate.count == 2 else { return }
        rememberEdit()
        let order = (draftSegments.flatMap(\.points).map(\.order).max() ?? 0) + 1
        let segment = draftSegments[activeSegmentIndex]
        let inheritedColor = segment.points.last?.color ?? segment.color
        let point = TrailRoutePoint(id: UUID().uuidString, name: "Point \(order)", order: order,
                                    coordinates: coordinate, color: inheritedColor)
        draftSegments[activeSegmentIndex].draftLegModes = segment.preparingDraftLegModes().draftLegModes
        if let previous = segment.points.last {
            draftSegments[activeSegmentIndex].draftLegModes?[TrailSegment.legKey(previous, point)] = routingMode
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
        guard let coordinate = mapCenterCoordinate, coordinate.count == 2 else { return }
        if let id = selectedPointID {
            rememberEdit()
            for segment in draftSegments.indices {
                for point in draftSegments[segment].points.indices where draftSegments[segment].points[point].id == id {
                    draftSegments[segment].points[point].coordinates = coordinate
                }
            }
            selectedPointID = nil
            notice = "Point moved."
        } else if let id = selectedPinID, let index = draftPins.firstIndex(where: { $0.id == id }) {
            rememberEdit()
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
                                visible: segment.visible)
        }
        var route = editingRoute ?? TrailRoute(id: draftID, name: draftName, segments: segments, pins: draftPins)
        route.name = draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Untitled Route" : draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        route.segments = segments
        route.pins = draftPins
        if library.saveRoute(route) {
            library.linkRoute(route.id, to: map)
            savedSnapshot = draftSnapshot
            library.clearDraft(for: map, editing: editingRoute?.id)
            notice = "Route saved to Library."
        }
    }

    private func recenter() {
        if isPreview {
            if let fix = library.validLocation, map.reference.contains(fix) {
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
    init?(metersPerPoint: Double, metric: Bool) {
        guard metersPerPoint.isFinite, metersPerPoint > 0 else { return nil }
        let target = metersPerPoint * 100
        let unit: Double
        let suffix: String
        if metric {
            (unit, suffix) = target >= 1000 ? (1000, "km") : (1, "m")
        } else {
            (unit, suffix) = target >= 1609.344 ? (1609.344, "mi") : (0.3048, "ft")
        }
        let value = target/unit
        let magnitude = pow(10, floor(log10(value)))
        let roundValue = [1.0, 2, 5, 10].map { $0*magnitude }.last(where: { $0 <= value }) ?? magnitude
        width = CGFloat(roundValue*unit/metersPerPoint)
        label = "\(roundValue.formatted(.number.precision(.fractionLength(0...3)))) \(suffix)"
    }
}
