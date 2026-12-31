import CoreFoundation
import CoreLocation
import Foundation
import SwiftUI
import WebKit

#if DEBUG
/// Browser Terrain Lab A/B export. Only scalar visualization settings cross
/// this seam; pack selection and resource resolution stay with the app.
struct DebugVisualizationSnapshot: Decodable {
    struct Viewport: Decodable {
        let width: Int
        let height: Int

        var isValid: Bool { (240...1600).contains(width) && (240...1600).contains(height) }
    }

    struct Camera: Decodable {
        let center: [Double]
        let zoom: Double
        let bearing: Double
        let pitch: Double

        var isValid: Bool {
            center.count == 2 &&
                DebugVisualizationSnapshot.inRange(center[0], -180...180) &&
                DebugVisualizationSnapshot.inRange(center[1], -85.051129...85.051129) &&
                DebugVisualizationSnapshot.inRange(zoom, -2...22) &&
                DebugVisualizationSnapshot.inRange(bearing, -180...180) &&
                DebugVisualizationSnapshot.inRange(pitch, 0...55)
        }
    }

    struct Variant: Decodable {
        enum Region: String, Decodable {
            case tahoe, glacier

            var packID: String {
                switch self {
                case .tahoe: return "tahoe-desolation"
                case .glacier: return "glacier-national-park"
                }
            }
        }

        let region: Region
        let terrain: Bool
        let hillshadeIntensity: Double?

        private enum CodingKeys: String, CodingKey { case region, terrain, hillshadeIntensity }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            region = try values.decode(Region.self, forKey: .region)
            terrain = try values.decode(Bool.self, forKey: .terrain)
            if try values.decodeNil(forKey: .hillshadeIntensity) {
                hillshadeIntensity = nil
            } else {
                hillshadeIntensity = try values.decode(Double.self, forKey: .hillshadeIntensity)
            }
        }

        var isValid: Bool {
            hillshadeIntensity.map { DebugVisualizationSnapshot.inRange($0, 0...1) } ?? true
        }
    }

    struct Variants: Decodable {
        let a: Variant
        let b: Variant
    }

    struct Selection {
        let camera: Camera
        let variant: Variant

        func matching(packID: String?) -> Selection? {
            variant.region.packID == packID ? self : nil
        }
    }

    struct WebOptions: Encodable {
        let bearing: Double
        let pitch: Double
        let terrain: Bool
        let hillshadeIntensity: Double?
    }

    let schemaVersion: Int
    let viewport: Viewport
    let camera: Camera
    let variants: Variants

    static let loaded: Selection? = load(arguments: ProcessInfo.processInfo.arguments)

    private static func inRange(_ value: Double, _ range: ClosedRange<Double>) -> Bool {
        value.isFinite && range.contains(value)
    }

    private static func load(arguments: [String]) -> Selection? {
        let snapshotFlags = arguments.indices.filter { arguments[$0] == "-debug-ab-snapshot" }
        let variantFlags = arguments.indices.filter { arguments[$0] == "-debug-ab-variant" }
        guard !snapshotFlags.isEmpty || !variantFlags.isEmpty else { return nil }
        guard snapshotFlags.count == 1, variantFlags.count == 1,
              let snapshotIndex = snapshotFlags.first, let variantIndex = variantFlags.first,
              arguments.indices.contains(snapshotIndex + 1), arguments.indices.contains(variantIndex + 1),
              let url = snapshotURL(arguments[snapshotIndex + 1]),
              ["a", "b"].contains(arguments[variantIndex + 1]) else {
            NSLog("TrailMap A/B: expected -debug-ab-snapshot <path> and -debug-ab-variant a|b.")
            return nil
        }
        let sizeLimit = 64 * 1024
        guard let file = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              file.isRegularFile == true, let size = file.fileSize, (1...sizeLimit).contains(size),
              let data = try? Data(contentsOf: url), data.count <= sizeLimit,
              let snapshot = try? JSONDecoder().decode(Self.self, from: data),
              snapshot.schemaVersion == 1, snapshot.viewport.isValid, snapshot.camera.isValid,
              snapshot.variants.a.isValid, snapshot.variants.b.isValid else {
            NSLog("TrailMap A/B: snapshot unavailable or invalid (expected a v1 JSON export, at most 64 KiB).")
            return nil
        }
        let arm = arguments[variantIndex + 1]
        let variant = arm == "a" ? snapshot.variants.a : snapshot.variants.b
        NSLog("TrailMap A/B: loaded variant %@; applies only to %@.", arm, variant.region.packID)
        return Selection(camera: snapshot.camera, variant: variant)
    }

    private static func snapshotURL(_ path: String) -> URL? {
        guard !path.isEmpty, !path.hasPrefix("-"), !path.contains("\0") else { return nil }
        #if targetEnvironment(simulator)
        if path.hasPrefix("/") {
            return URL(fileURLWithPath: path).resolvingSymlinksInPath()
        }
        #endif
        guard path != ".", path != "..", !path.contains("/"), !path.contains("\\"), !path.contains(":"),
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        else { return nil }
        let directory = documents.resolvingSymlinksInPath()
        let file = directory.appendingPathComponent(path, isDirectory: false).resolvingSymlinksInPath()
        guard file.deletingLastPathComponent().path == directory.path else { return nil }
        return file
    }
}
#endif

/// Terrain rendering is data-driven: the resolved pack supplies the vector
/// schema, relief profile, cartography sidecar, and attribution for any
/// supported region pack rather than a per-region renderer fork.
struct NavigationTerrainPack {
    let region: String
    let name: String
    let tileSchema: String
    let relief: String
    let attribution: String
    let revision: String?
    let terrainTileSize: Int
    let bounds: Bounds
    let footprint: RegionFootprint?
    let files: [String: File]
    var hasContours: Bool { files["contours"] != nil }
    /// Renderer identity includes the resolved file set and revision so a pack
    /// replacement cannot reuse a WebView whose PMTiles ranges are stale.
    var identity: String {
        ([region, revision ?? "", String(terrainTileSize)] + ["base", "dem", "contours", "cartography"].compactMap { files[$0]?.url.path }).joined(separator: "|")
    }

    struct Bounds: Encodable {
        let west: Double, south: Double, east: Double, north: Double
    }

    struct File {
        let url: URL
        let size: UInt64

        init?(_ url: URL) {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, let size = values.fileSize, size > 0 else { return nil }
            self.url = url
            self.size = UInt64(size)
        }
    }

    static func resolve(_ source: RegionMapSource?) -> Self? {
        guard let source, let coverage = source.coverageBounds,
              let baseURL = source.pmtilesURL, let demURL = source.terrainURL,
              baseURL.isFileURL, demURL.isFileURL,
              [coverage.west, coverage.south, coverage.east, coverage.north].allSatisfy(\.isFinite),
              coverage.west < coverage.east, coverage.south < coverage.north,
              let baseFile = File(baseURL), let demFile = File(demURL) else { return nil }

        var files = ["base": baseFile, "dem": demFile]
        if let url = source.contoursURL, url.isFileURL, let file = File(url) {
            files["contours"] = file
        }
        if let url = source.cartographyURL, url.isFileURL, let file = File(url) {
            files["cartography"] = file
        }
        if let resources = Bundle.main.resourceURL {
            let fonts = resources.appendingPathComponent("Fonts/Noto Sans Regular", isDirectory: true)
            for range in ["0-255", "256-511", "512-767", "768-1023"] {
                files["glyph-\(range)"] = File(fonts.appendingPathComponent("\(range).pbf"))
            }

            let fontAliases = [
                ("serif", "Noto Serif Regular"),
                ("sans", "Open Sans Regular"),
                ("sans-semibold", "Open Sans SemiBold"),
            ]
            let aliasRanges = ["0-255", "256-511", "512-767", "768-1023", "8192-8447"]
            for (alias, directory) in fontAliases {
                let glyphs = resources.appendingPathComponent("Fonts/\(directory)", isDirectory: true)
                for range in aliasRanges {
                    files["glyph-\(alias)-\(range)"] = File(glyphs.appendingPathComponent("\(range).pbf"))
                }
            }
        }
        return Self(region: source.regionID, name: source.name,
                    tileSchema: source.resolvedTileSchema, relief: source.resolvedRelief,
                    attribution: source.resolvedAttribution, revision: source.revision,
                    terrainTileSize: source.terrainTileSize,
                    bounds: .init(west: coverage.west, south: coverage.south,
                                  east: coverage.east, north: coverage.north),
                    footprint: source.footprint, files: files)
    }

}

struct NavigationTerrainCamera: Equatable {
    let longitude: Double
    let latitude: Double
    let zoom: Double
    let bearing: Double
    let metersPerPoint: Double?
}

struct NavigationTerrainView: View {
    @State private var expiredFix: Date?
    let pack: NavigationTerrainPack
    let commands: CanvasCommands
    let routeSegments: [CanvasRouteSegment]
    let routePins: [CanvasMapPin]
    let location: CLLocation?
    let cursorCoordinate: [Double]?
    let layers: [String: Bool]
    var elevationUnit: DisplayElevationUnit = .feet
    var treatmentController: NavigationTerrainTreatmentController? = nil
    var mapTheme: MapTheme = .classic
    var selectedPointCoordinate: [Double]? = nil
    var selectedPinCoordinate: [Double]? = nil
    var onMapTap: (([Double]) -> Void)? = nil
    var onMarkerTap: (([Double]) -> Void)? = nil
    var explorerOverlay: RouteExplorerRenderModel = .empty
    var onExplorerTap: ((RouteExplorerTap) -> Void)? = nil
    let onCamera: (NavigationTerrainCamera) -> Void
    let onMode: (Bool) -> Void
    let onFailure: () -> Void
    let onNotice: (String) -> Void

    var body: some View {
        TerrainWebView(pack: pack, commands: commands,
                       overlays: .init(segments: routeSegments, pins: routePins,
                                       location: location?.timestamp == expiredFix ? nil : location,
                                       cursor: cursorCoordinate, layers: layers,
                                       selectedPoint: selectedPointCoordinate, selectedPin: selectedPinCoordinate,
                                       editing: onMapTap != nil, explorer: explorerOverlay,
                                       mapThemePalette: mapTheme.palette),
                       elevationUnit: elevationUnit,
                       treatmentController: treatmentController,
                       callbacks: .init(camera: onCamera, mode: onMode, failure: onFailure, notice: onNotice,
                                        mapTap: onMapTap, markerTap: onMarkerTap, explorerTap: onExplorerTap))
        .id(pack.identity)
        .background(Color(red: 0.11, green: 0.13, blue: 0.15))
        .task(id: location?.timestamp) {
            // Mirror validLocation's freshness limit even if no replacement fix arrives.
            guard let timestamp = location?.timestamp else { return }
            let remaining = max(0, timestamp.addingTimeInterval(30).timeIntervalSinceNow)
            do {
                try await Task.sleep(for: .seconds(remaining))
                try Task.checkCancellation()
                expiredFix = timestamp
            } catch { /* Superseded by a new fix or the view closed. */ }
        }
    }
}

extension CanvasCommands {
    @MainActor
    func toggleTerrain() { (view as? TerrainRenderer)?.toggleTerrain() }
}

private struct TerrainCallbacks {
    let camera: (NavigationTerrainCamera) -> Void
    let mode: (Bool) -> Void
    let failure: () -> Void
    let notice: (String) -> Void
    var mapTap: (([Double]) -> Void)? = nil
    var markerTap: (([Double]) -> Void)? = nil
    var explorerTap: ((RouteExplorerTap) -> Void)? = nil
}

private struct TerrainOverlays: Encodable, Equatable {
    struct Line: Encodable, Equatable { let coordinates: [[Double]]; let color: String; let dashed: Bool }
    struct Pin: Encodable, Equatable { let coordinates: [Double]; let name: String; let icon: String; let selected: Bool? }
    struct Direction: Encodable, Equatable { let coordinates: [Double]; let bearing: Double; let color: String; let visibilityTier: Int }
    struct EditPoint: Encodable, Equatable { let coordinates: [Double]; let label: String; let color: String; let selected: Bool }
    let lines: [Line]
    let pins: [Pin]
    let directions: [Direction]
    let location: [Double]?
    let cursor: [Double]?
    let layers: [String: Bool]
    let editPoints: [EditPoint]?
    let explorer: RouteExplorerRenderModel?
    let mapThemePalette: MapThemePalette?

    init(segments: [CanvasRouteSegment], pins: [CanvasMapPin], location: CLLocation?, cursor: [Double]?, layers: [String: Bool],
         selectedPoint: [Double]? = nil, selectedPin: [Double]? = nil, editing: Bool = false,
         explorer: RouteExplorerRenderModel = .empty, mapThemePalette: MapThemePalette? = nil) {
        self.lines = segments.filter(\.visible).flatMap { line in
            var runs: [[[Double]]] = [[]]
            for coordinate in line.coordinates {
                if Self.valid(coordinate) { runs[runs.count - 1].append(coordinate) }
                else if !runs[runs.count - 1].isEmpty { runs.append([]) }
            }
            return runs.filter { $0.count >= 2 }.map { Line(coordinates: $0, color: line.color, dashed: line.dashed) }
        }
        self.pins = pins.filter { Self.valid($0.coordinates) }
            .map { Pin(coordinates: $0.coordinates, name: $0.name ?? "", icon: $0.icon,
                       selected: editing ? $0.coordinates == selectedPin : nil) }
        // Explorer already draws its own geometry; only the anchor input falls back.
        let directionSegments = segments.isEmpty
            ? explorer.lines.filter(\.emphasized).map { line in
                CanvasRouteSegment(id: line.id, color: line.color, coordinates: line.coordinates, pointCoordinates: [])
            }
            : segments
        self.directions = CanvasRouteDirectionAdapter.anchors(
            segments: directionSegments,
            additionalProtectedCoordinates: pins.map(\.coordinates)
        ).compactMap { anchor in
            guard Self.valid(anchor.coordinate), anchor.bearing.isFinite else { return nil }
            return Direction(coordinates: anchor.coordinate, bearing: anchor.bearing, color: anchor.color,
                             visibilityTier: anchor.sequenceIndex.isMultiple(of: 27) ? 0
                                : anchor.sequenceIndex.isMultiple(of: 9) ? 1
                                : anchor.sequenceIndex.isMultiple(of: 3) ? 2 : 3)
        }
        self.location = location.flatMap { fix in
            let point = [fix.coordinate.longitude, fix.coordinate.latitude]
            return Self.valid(point) ? point : nil
        }
        self.cursor = cursor.flatMap { Self.valid($0) ? $0 : nil }
        self.layers = layers
        self.editPoints = editing ? segments.filter(\.visible).flatMap { segment in
            segment.pointCoordinates.enumerated().compactMap { index, coordinate in
                guard Self.valid(coordinate) else { return nil }
                return EditPoint(coordinates: coordinate,
                                 label: index < segment.pointLabels.count ? segment.pointLabels[index] : "",
                                 color: index < segment.pointColors.count ? segment.pointColors[index] : segment.color,
                                 selected: coordinate == selectedPoint)
            }
        } : nil
        self.explorer = explorer == .empty ? nil : explorer
        self.mapThemePalette = mapThemePalette
    }

    static func valid(_ coordinate: [Double]) -> Bool {
        coordinate.count == 2 && (-180...180).contains(coordinate[0]) && (-85...85).contains(coordinate[1])
    }
}

private struct TerrainWebView: UIViewRepresentable {
    let pack: NavigationTerrainPack
    let commands: CanvasCommands
    let overlays: TerrainOverlays
    var elevationUnit: DisplayElevationUnit = .feet
    var treatmentController: NavigationTerrainTreatmentController? = nil
    let callbacks: TerrainCallbacks

    func makeCoordinator() -> TerrainRenderer { TerrainRenderer(pack: pack) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addScriptMessageHandler(context.coordinator, contentWorld: .page, name: "terrainOffline")
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.isOpaque = false
        #if DEBUG
        webView.isInspectable = true
        #endif
        context.coordinator.mount(webView, commands: commands, callbacks: callbacks, overlays: overlays,
                                  elevationUnit: elevationUnit, treatmentController: treatmentController)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.update(webView, commands: commands, callbacks: callbacks, overlays: overlays,
                                   elevationUnit: elevationUnit, treatmentController: treatmentController)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: TerrainRenderer) {
        coordinator.unmount(webView)
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "terrainOffline", contentWorld: .page)
    }
}

@MainActor
private final class TerrainRenderer: NSObject, @preconcurrency MapViewportCommands, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
    private enum Status: String { case loading, terrain, flat, failed }
    private struct Command: Encodable {
        enum Action: String, Encodable { case toggle, north, region, focus, frame }
        let action: Action
        var coordinate: [Double]? = nil
        var metersPerPoint: Double? = nil
        var coordinates: [[Double]]? = nil
        var bottomInset: Double? = nil
    }

    private let pack: NavigationTerrainPack
    private let page = Bundle.main.url(forResource: "navigation-terrain", withExtension: "html", subdirectory: "NavigationTerrain")
    private let reads = DispatchQueue(label: "TrailMap.navigationTerrain.reads", qos: .userInitiated, attributes: .concurrent)
    private var pendingReads = 0
    private static let maxRead = 2 * 1024 * 1024

    private weak var webView: WKWebView?
    private weak var commands: CanvasCommands?
    private var callbacks: TerrainCallbacks?
    private var status = Status.loading
    private var isReady: Bool { status == .flat || status == .terrain }
    private var startupTimeout: Task<Void, Never>?
    private var started = false
    private var initialized = false
    private var overlays: TerrainOverlays?
    private var delivered: TerrainOverlays?
    private var lastCamera: NavigationTerrainCamera?
    private var elevationUnit: DisplayElevationUnit = .feet
    private var seededElevationUnit: DisplayElevationUnit?
    private weak var treatmentController: NavigationTerrainTreatmentController?
    fileprivate var enabledTreatments = Set<BatteryTestTreatmentSwitch>()
    /// Monotonic diagnostic epoch. A restore invalidates older asynchronous
    /// treatment writes even when their WKJavaScript completions interleave.
    private var treatmentEpoch = 0
    fileprivate var metricsSink: (any BatteryTestRendererMetricsSink)?

    init(pack: NavigationTerrainPack) { self.pack = pack }

    func mount(_ webView: WKWebView, commands: CanvasCommands, callbacks: TerrainCallbacks, overlays: TerrainOverlays,
               elevationUnit: DisplayElevationUnit, treatmentController: NavigationTerrainTreatmentController?) {
        self.webView = webView
        self.elevationUnit = elevationUnit
        update(webView, commands: commands, callbacks: callbacks, overlays: overlays,
               elevationUnit: elevationUnit, treatmentController: treatmentController)
        if let page {
            webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        }
        startupTimeout = Task { @MainActor [weak self, weak webView] in
            if self?.page != nil {
                do { try await Task.sleep(for: .seconds(18)) } catch { return }
            }
            guard !Task.isCancelled, let self, let webView, self.status == .loading else { return }
            self.fail(webView)
        }
    }

    func update(_ webView: WKWebView, commands: CanvasCommands, callbacks: TerrainCallbacks, overlays: TerrainOverlays,
                elevationUnit: DisplayElevationUnit, treatmentController: NavigationTerrainTreatmentController?) {
        guard isActive(webView) else { return }
        if self.treatmentController !== treatmentController {
            self.treatmentController?.detach(self)
            self.treatmentController = treatmentController
            treatmentController?.attach(self)
        }
        if self.commands !== commands {
            releaseCommands()
            self.commands = commands
            if isReady { commands.view = self }
        }
        self.callbacks = callbacks
        self.overlays = overlays
        if self.elevationUnit != elevationUnit {
            self.elevationUnit = elevationUnit
            pushElevationUnit()
        }
        flush()
    }

    /// Relabels only the two unit-bearing symbol layers in place. No style
    /// reload, no tile refetch, and no camera or overlay invalidation.
    private func pushElevationUnit() {
        guard initialized, let webView, isActive(webView) else { return }
        let unit = elevationUnit == .meters ? "m" : "ft"
        recordBridgeCall(script: "window.navigationTerrain.setElevationUnit(unit)",
                         arguments: ["unit": unit])
        Task { @MainActor [weak self, weak webView] in
            guard let self, let webView, self.isActive(webView) else { return }
            do {
                _ = try await webView.callAsyncJavaScript(
                    "window.navigationTerrain.setElevationUnit(unit)",
                    arguments: ["unit": unit], in: nil, contentWorld: .page)
            } catch { self.fail(webView) }
        }
    }

    fileprivate func detachTreatmentBinding() {
        treatmentController = nil
        metricsSink = nil
    }

    func unmount(_ webView: WKWebView) {
        guard self.webView === webView else { return }
        releaseCommands()
        startupTimeout?.cancel()
        treatmentController?.detach(self)
        treatmentController = nil
        metricsSink = nil
        self.webView = nil
        commands = nil
        callbacks = nil
    }

    private func releaseCommands() {
        if let commands, commands.view === self { commands.view = nil }
    }

    private func isActive(_ webView: WKWebView) -> Bool {
        self.webView === webView && status != .failed
    }

    private func isPage(_ url: URL?) -> Bool {
        guard let page, let url, url.isFileURL else { return false }
        return url.standardizedFileURL == page.standardizedFileURL
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.targetFrame?.isMainFrame == true && isPage(action.request.url) ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(webView) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(webView) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { fail(webView) }

    private func fail(_ webView: WKWebView) {
        guard isActive(webView) else { return }
        status = .failed
        startupTimeout?.cancel()
        releaseCommands()
        callbacks?.failure()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        struct Options: Encodable {
            let region: String
            let name: String
            let tileSchema: String
            let relief: String
            let attribution: String
            let revision: String?
            let terrainTileSize: Int
            let bounds: NavigationTerrainPack.Bounds
            let footprint: RegionFootprint?
            let footprintMask: RegionFootprint?
            let contours: Bool
            let cartography: Bool
            let elevationUnit: String
            let instrumentation: Bool
            let editing: Bool
            let center: [Double]?
            let zoom: Double?
            #if DEBUG
            var debugAB: DebugVisualizationSnapshot.WebOptions?
            #endif
        }
        guard isActive(webView), !started else { return }
        started = true
        let seededUnit = elevationUnit
        seededElevationUnit = seededUnit
        var debugCenter: [Double]?
        var debugZoom: Double?
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        let snapshot = DebugVisualizationSnapshot.loaded?.matching(packID: pack.region)
        if let snapshot {
            debugCenter = snapshot.camera.center
            debugZoom = snapshot.camera.zoom
        } else if let flag = arguments.firstIndex(of: "-debug-camera"), arguments.indices.contains(flag + 3),
           let longitude = Double(arguments[flag + 1]), let latitude = Double(arguments[flag + 2]),
           let zoom = Double(arguments[flag + 3]), (-180...180).contains(longitude), (-85...85).contains(latitude) {
            debugCenter = [longitude, latitude]
            debugZoom = zoom
        }
        #endif
        let baseOptions = Options(region: pack.region, name: pack.name, tileSchema: pack.tileSchema,
                                  relief: pack.relief, attribution: pack.attribution, revision: pack.revision,
                                  terrainTileSize: pack.terrainTileSize,
                                  bounds: pack.bounds, footprint: pack.footprint,
                                  footprintMask: pack.footprint?.inverse, contours: pack.hasContours,
                                  cartography: pack.files["cartography"] != nil,
                                  elevationUnit: seededUnit == .meters ? "m" : "ft",
                                  instrumentation: treatmentController != nil,
                                  editing: overlays?.editPoints != nil,
                                  center: debugCenter, zoom: debugZoom)
        #if DEBUG
        var options = baseOptions
        if let snapshot {
            options.debugAB = .init(bearing: snapshot.camera.bearing, pitch: snapshot.camera.pitch,
                                    terrain: snapshot.variant.terrain,
                                    hillshadeIntensity: snapshot.variant.hillshadeIntensity)
        }
        #else
        let options = baseOptions
        #endif
        guard let payload = Self.json(options) else { fail(webView); return }
        recordBridgeCall(script: "await window.navigationTerrain.start(JSON.parse(payload))", payload: payload)
        Task { @MainActor [weak self, weak webView] in
            guard let self, let webView, self.isActive(webView) else { return }
            do {
                _ = try await webView.callAsyncJavaScript("await window.navigationTerrain.start(JSON.parse(payload))",
                                                         arguments: ["payload": payload], in: nil, contentWorld: .page)
                guard self.isActive(webView) else { return }
                self.initialized = true
                if self.treatmentController != nil {
                    try await self.applyPendingTreatments()
                }
                if self.seededElevationUnit != self.elevationUnit {
                    self.pushElevationUnit()
                }
                self.flush()
            } catch { self.fail(webView) }
        }
    }

    private func flush() {
        guard initialized, let overlays, delivered != overlays, let webView, isActive(webView),
              let payload = Self.json(overlays) else { return }
        delivered = overlays
        recordBridgeCall(script: "window.navigationTerrain.update(JSON.parse(payload))", payload: payload)
        Task { @MainActor [weak self, weak webView] in
            guard let self, let webView, self.isActive(webView), self.delivered == overlays else { return }
            do {
                _ = try await webView.callAsyncJavaScript("window.navigationTerrain.update(JSON.parse(payload))",
                                                         arguments: ["payload": payload], in: nil, contentWorld: .page)
            } catch { self.fail(webView) }
        }
    }

    func toggleTerrain() { send(.init(action: .toggle)) }
    func northUp() { send(.init(action: .north)) }
    func recenterToRegion() { send(.init(action: .region)) }

    func recenter(_ location: CLLocation) {
        let coordinate = [location.coordinate.longitude, location.coordinate.latitude]
        guard TerrainOverlays.valid(coordinate) else { return }
        // GPS recenter preserves zoom. Convert it to the focus command's scale at the destination latitude.
        let latitudeFactor = max(0.01, cos(coordinate[1] * .pi / 180))
        let metersPerPoint = 40_075_016.686 * latitudeFactor / (512 * pow(2, lastCamera?.zoom ?? 12))
        focus(on: coordinate, metersPerPoint: metersPerPoint)
    }

    func focus(on coordinate: [Double], metersPerPoint: Double) {
        guard TerrainOverlays.valid(coordinate), metersPerPoint.isFinite, metersPerPoint > 0 else { return }
        send(.init(action: .focus, coordinate: coordinate, metersPerPoint: metersPerPoint))
    }

    func frameRoute(_ coordinates: [[Double]]) { frameRoute(coordinates, bottomInset: 260) }

    func frameRoute(_ coordinates: [[Double]], bottomInset: CGFloat) {
        let valid = coordinates.filter(TerrainOverlays.valid)
        guard !valid.isEmpty else { recenterToRegion(); return }
        send(.init(action: .frame, coordinates: valid, bottomInset: bottomInset.isFinite ? max(0, Double(bottomInset)) : 0))
    }

    private func send(_ command: Command) {
        guard isReady, commands?.view === self, let webView, let payload = Self.json(command) else { return }
        recordBridgeCall(script: "window.navigationTerrain.command(JSON.parse(command))", payload: payload)
        Task { @MainActor [weak self, weak webView] in
            guard let self, let webView, self.isActive(webView), self.commands?.view === self else { return }
            do {
                _ = try await webView.callAsyncJavaScript("window.navigationTerrain.command(JSON.parse(command))",
                                                         arguments: ["command": payload], in: nil, contentWorld: .page)
            } catch {
                if self.commands?.view === self { self.fail(webView) }
            }
        }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        recordInboundBridgeMessage(message.body)
        guard let webView = message.webView, isActive(webView),
              message.name == "terrainOffline", message.frameInfo.isMainFrame,
              isPage(message.frameInfo.request.url), let body = message.body as? [String: Any],
              let operation = body["operation"] as? String else {
            replyHandler(nil, "Offline request denied"); return
        }
        if operation == "status", let value = body["value"] as? String, let next = Status(rawValue: value) {
            if next == .failed {
                #if DEBUG
                if let detail = body["detail"] as? String {
                    NSLog("TrailMap offline renderer: %@", String(detail.prefix(300)))
                }
                #endif
                fail(webView)
            } else if (next == .flat || next == .terrain), next != status {
                let wasReady = isReady
                status = next
                startupTimeout?.cancel()
                if !wasReady { commands?.view = self }
                callbacks?.mode(next == .terrain)
            }
            replyHandler(NSNull(), nil)
            return
        }
        if operation == "notice", let value = body["value"] as? String {
            callbacks?.notice(value)
            replyHandler(NSNull(), nil)
            return
        }
        if operation == "explorerTap" {
            func stringList(_ value: Any?) -> [String] {
                (value as? [Any])?.compactMap { $0 as? String } ?? []
            }
            callbacks?.explorerTap?(RouteExplorerTap(routeIDs: stringList(body["routeIDs"]),
                                                     badgeRouteIDs: stringList(body["badgeRouteIDs"]),
                                                     startCoordinate: RouteExplorerCandidate.validCoordinate(body["startCoordinate"] as? [Double])))
            replyHandler(NSNull(), nil)
            return
        }
        if operation == "editTap" {
            guard let longitude = Self.finiteDouble(body["longitude"]), (-180...180).contains(longitude),
                  let latitude = Self.finiteDouble(body["latitude"]), (-90...90).contains(latitude) else {
                replyHandler(nil, "Invalid edit tap"); return
            }
            let coordinate = [longitude, latitude]
            if body["marker"] as? Bool == true { callbacks?.markerTap?(coordinate) }
            else { callbacks?.mapTap?(coordinate) }
            replyHandler(NSNull(), nil)
            return
        }
        if operation == "camera" {
            guard let longitude = Self.finiteDouble(body["longitude"]), (-180...180).contains(longitude),
                  let latitude = Self.finiteDouble(body["latitude"]), (-90...90).contains(latitude),
                  let zoom = Self.finiteDouble(body["zoom"]),
                  let bearing = Self.finiteDouble(body["bearing"]) else {
                replyHandler(nil, "Invalid camera update"); return
            }
            let scale: Double? = Self.finiteDouble(body["metersPerPoint"]).flatMap { $0 > 0 ? $0 : nil }
            let camera = NavigationTerrainCamera(longitude: longitude, latitude: latitude, zoom: zoom,
                                                 bearing: bearing, metersPerPoint: scale)
            if lastCamera != camera {
                lastCamera = camera
                callbacks?.camera(camera)
            }
            forwardRendererMetrics(body["metrics"])
            replyHandler(NSNull(), nil)
            return
        }
        if operation == "metrics" {
            forwardRendererMetrics(body["metrics"])
            replyHandler(NSNull(), nil)
            return
        }
        guard let key = body["key"] as? String, let file = pack.files[key] else {
            replyHandler(nil, "Offline resource unavailable"); return
        }
        let offset: UInt64, length: Int
        if operation == "range", ["base", "dem", "contours"].contains(key),
           let start = Self.integer(body["offset"], max: file.size),
           let count = Self.integer(body["length"], max: UInt64(Self.maxRead)),
           count > 0, count <= file.size - start {
            offset = start
            length = Int(count)
        } else if operation == "resource", key == "cartography" || key.hasPrefix("glyph-"),
                  file.size <= UInt64(Self.maxRead) {
            offset = 0
            length = Int(file.size)
        } else {
            replyHandler(nil, "Invalid offline read"); return
        }
        guard pendingReads < 64 else { replyHandler(nil, "Too many offline reads"); return }
        pendingReads += 1
        let readMetricsSink = metricsSink
        reads.async { [weak self] in
            let encoded: String?
            let actualReadBytes: Int
            do {
                let handle = try FileHandle(forReadingFrom: file.url)
                defer { try? handle.close() }
                try handle.seek(toOffset: offset)
                let bytes = try handle.read(upToCount: length)
                encoded = bytes?.count == length ? bytes?.base64EncodedString() : nil
                actualReadBytes = bytes?.count ?? 0
            } catch {
                encoded = nil
                actualReadBytes = 0
            }
            DispatchQueue.main.async {
                self?.pendingReads -= 1
                // Count the archive operation once, with the bytes actually
                // returned by the local read rather than the requested length.
                readMetricsSink?.recordRendererLocalRead(bytes: UInt64(actualReadBytes))
                // WebKit reply handlers carry structured values but not NSData as an ArrayBuffer.
                if let encoded { replyHandler(encoded, nil) }
                else { replyHandler(nil, "Offline read failed") }
            }
        }
    }

    // MARK: - Diagnostic treatments and instrumentation

    private func recordBridgeMessage(bytes: UInt64) {
        metricsSink?.recordRendererBridgeMessage(bytes: bytes)
    }

    /// Counts one logical Swift-to-JS bridge invocation. WebKit does not expose
    /// the exact IPC frame, so the counted byte shape is the JavaScript entry
    /// plus its deterministic argument payload; the same definition is used in
    /// both experiment arms.
    private func recordBridgeCall(script: String, payload: String? = nil) {
        recordBridgeMessage(bytes: UInt64(script.utf8.count + (payload?.utf8.count ?? 0)))
    }

    private func recordBridgeCall(script: String, arguments: [String: Any]) {
        var bytes = script.utf8.count
        if JSONSerialization.isValidJSONObject(arguments),
           let data = try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys]) {
            bytes += data.count
        }
        recordBridgeMessage(bytes: UInt64(bytes))
    }

    /// Counts every inbound script message, including malformed requests that
    /// are rejected below. WebKit does not expose its exact IPC byte width, so
    /// dictionary bytes use the message's deterministic JSON-shape size. Large
    /// tile bytes are accounted in the local-read family rather than here.
    private func recordInboundBridgeMessage(_ body: Any) {
        guard let sink = metricsSink else { return }
        let bytes: UInt64
        if let object = body as? [String: Any], JSONSerialization.isValidJSONObject(object),
           let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) {
            bytes = UInt64(data.count)
        } else if let string = body as? String {
            bytes = UInt64(string.utf8.count + 2)
        } else {
            bytes = 0
        }
        sink.recordRendererBridgeMessage(bytes: bytes)
    }

    private func forwardRendererMetrics(_ value: Any?) {
        guard let metrics = value as? [String: Any], let sink = metricsSink else { return }
        func unsignedValues(_ key: String) -> [UInt64] {
            (metrics[key] as? [Any] ?? []).compactMap { Self.integer($0, max: 9_007_199_254_740_991) }
        }
        for bytes in unsignedValues("staticWriteBytes") {
            sink.recordRendererSourceWrite(staticBytes: bytes, transientBytes: nil)
        }
        for bytes in unsignedValues("transientWriteBytes") {
            sink.recordRendererSourceWrite(staticBytes: nil, transientBytes: bytes)
        }
        var reconciles = Self.integer(metrics["reconcileInvocations"], max: 1_000_000) ?? 0
        while reconciles > 0 {
            sink.recordRendererIdleCallback()
            reconciles -= 1
        }
        for value in metrics["markerLatencies"] as? [Any] ?? [] {
            if let milliseconds = Self.finiteDouble(value) { sink.recordMarkerLatency(milliseconds: milliseconds) }
        }
    }

    fileprivate func applyDesiredTreatment(_ treatment: BatteryTestTreatmentSwitch, enabled: Bool) {
        if enabled { enabledTreatments.insert(treatment) } else { enabledTreatments.remove(treatment) }
        guard initialized else { return }
        let epoch = treatmentEpoch
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Attachment itself is synchronous; a later explicit setTreatment
            // is awaited and surfaces any live-page error to the run adapter.
            try? await self.pushTreatment(treatment, epoch: epoch)
        }
    }

    /// Applies or clears one experiment switch. State is owned here so calls
    /// arriving before page initialization are deferred rather than dropped.
    func setTreatmentEnabled(_ treatment: BatteryTestTreatmentSwitch, enabled: Bool) async throws {
        guard treatment != .controlAA else { throw Self.treatmentError("The control arm has no treatment switch") }
        let epoch = treatmentEpoch
        if enabled { enabledTreatments.insert(treatment) } else { enabledTreatments.remove(treatment) }
        try await pushTreatment(treatment, epoch: epoch)
    }

    /// A diagnostic renderer always starts from explicit reference state. This
    /// ordering is important: the production JS may preserve an already-shipped
    /// optimization as its default, but no diagnostic overlay may be delivered
    /// until every experiment switch has been set truthfully for this instance.
    private func applyPendingTreatments() async throws {
        let epoch = treatmentEpoch
        for treatment in BatteryTestTreatmentSwitch.allCases where treatment != .controlAA {
            try await pushTreatment(treatment, epoch: epoch)
        }
    }

    private static func treatmentError(_ message: String) -> NSError {
        NSError(domain: "TrailMap.NavigationTerrainTreatment", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }

    private func pushTreatment(_ treatment: BatteryTestTreatmentSwitch, epoch: Int) async throws {
        guard treatment != .controlAA else { throw Self.treatmentError("The control arm has no treatment switch") }
        guard initialized else { return }
        guard let webView, isActive(webView) else {
            throw Self.treatmentError("The diagnostic terrain renderer is not live")
        }
        let name = treatment.rawValue
        let enabled = enabledTreatments.contains(treatment)
        recordBridgeCall(script: "window.navigationTerrain.setTreatment(name, enabled, epoch)",
                         arguments: ["name": name, "enabled": enabled, "epoch": epoch])
        do {
            _ = try await webView.callAsyncJavaScript(
                "window.navigationTerrain.setTreatment(name, enabled, epoch)",
                arguments: ["name": name, "enabled": enabled, "epoch": epoch], in: nil, contentWorld: .page)
        } catch {
            throw Self.treatmentError("Could not apply \(name): \(error.localizedDescription)")
        }
    }

    func clearAllTreatments() async throws {
        enabledTreatments.removeAll()
        treatmentEpoch += 1
        let epoch = treatmentEpoch
        guard initialized else { return }
        guard let webView, isActive(webView) else {
            throw Self.treatmentError("The diagnostic terrain renderer is not live")
        }
        recordBridgeCall(script: "window.navigationTerrain.resetTreatments(epoch)",
                         arguments: ["epoch": epoch])
        do {
            _ = try await webView.callAsyncJavaScript(
                "window.navigationTerrain.resetTreatments(epoch)",
                arguments: ["epoch": epoch], in: nil, contentWorld: .page)
        } catch {
            throw Self.treatmentError("Could not restore reference treatments: \(error.localizedDescription)")
        }
    }

    /// Local state is necessary but not sufficient for a valid restore: when
    /// the page is live, echo its actual treatment object and require every
    /// candidate switch to be false. A not-yet-initialized renderer is already
    /// in reference state because deferred treatments were cleared first.
    func verifyReferenceBehavior() async -> Bool {
        guard enabledTreatments.isEmpty else { return false }
        guard initialized else { return true }
        guard let webView, isActive(webView) else { return false }
        recordBridgeCall(script: "window.navigationTerrain.treatmentState()", arguments: [:])
        do {
            // callAsyncJavaScript wraps the source in an async function body, so
            // the echo must use an explicit return; without it the evaluation
            // resolves to undefined and verification always fails.
            let result = try await webView.callAsyncJavaScript(
                "return window.navigationTerrain.treatmentState()",
                arguments: [:], in: nil, contentWorld: .page)
            guard let state = result as? [String: Any] else { return false }
            for treatment in BatteryTestTreatmentSwitch.allCases where treatment != .controlAA {
                guard let enabled = state[treatment.rawValue] as? Bool, !enabled else { return false }
            }
            return true
        } catch {
            return false
        }
    }

    private static func json(_ value: some Encodable) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func finiteDouble(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let value = number.doubleValue
        return value.isFinite ? value : nil
    }

    private static func integer(_ value: Any?, max: UInt64) -> UInt64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let value = number.doubleValue
        guard value.isFinite, value >= 0, value <= Double(min(max, 9_007_199_254_740_991)),
              value.rounded(.towardZero) == value else { return nil }
        return UInt64(value)
    }
}


/// Production treatment controller for the untethered Battery Test. It binds to
/// exactly one diagnostic renderer instance; production navigation renderers are
/// never attached, so experiment switches cannot leak into normal use. Treatment
/// intent is stored here as well as in the renderer so calls arriving before the
/// view mounts or the page initializes are replayed rather than dropped.
@MainActor
final class NavigationTerrainTreatmentController: BatteryTestTreatmentController {
    let controllerID = "navigation-terrain-treatments.v1"
    let capabilities = BatteryTestRendererCapabilities(supportedTreatments: [.skipUnchangedOverlayUpdates,
                                                                             .stopIdleMapChecks,
                                                                             .combineRedundantMapUpdates],
                                                       exposesSourceCounters: true,
                                                       exposesBridgeCounters: true,
                                                       exposesIdleCallbackCounters: true,
                                                       exposesLocalReadCounters: true,
                                                       exposesMarkerLatency: true)

    private weak var renderer: TerrainRenderer?
    private var desired = Set<BatteryTestTreatmentSwitch>()
    private var sink: (any BatteryTestRendererMetricsSink)?

    fileprivate func attach(_ renderer: TerrainRenderer) {
        guard self.renderer !== renderer else {
            renderer.metricsSink = sink
            return
        }
        // The controller is deliberately single-instance rather than a global
        // registry. Rebinding detaches the old diagnostic renderer so a second
        // surface can never be mutated accidentally.
        self.renderer?.detachTreatmentBinding()
        self.renderer = renderer
        renderer.metricsSink = sink
        for treatment in BatteryTestTreatmentSwitch.allCases where treatment != .controlAA {
            renderer.applyDesiredTreatment(treatment, enabled: desired.contains(treatment))
        }
    }

    fileprivate func detach(_ renderer: TerrainRenderer) {
        guard self.renderer === renderer else { return }
        renderer.metricsSink = nil
        self.renderer = nil
    }

    private static func invalidTreatmentError() -> NSError {
        NSError(domain: "TrailMap.NavigationTerrainTreatment", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "The control arm has no treatment switch"])
    }

    func setTreatment(_ treatment: BatteryTestTreatmentSwitch, enabled: Bool) async throws {
        guard treatment != .controlAA else { throw Self.invalidTreatmentError() }
        if enabled { desired.insert(treatment) } else { desired.remove(treatment) }
        if let renderer { try await renderer.setTreatmentEnabled(treatment, enabled: enabled) }
    }

    func restoreReferenceBehavior() async {
        desired.removeAll()
        guard let renderer else { return }
        do {
            try await renderer.clearAllTreatments()
        } catch {
            // The protocol cannot throw here. verifyReferenceBehavior performs
            // the live echo below and marks the run invalid if restore failed.
        }
    }

    func verifyReferenceBehavior() async -> Bool {
        guard desired.isEmpty else { return false }
        return await renderer?.verifyReferenceBehavior() ?? true
    }

    func setMetricsSink(_ sink: (any BatteryTestRendererMetricsSink)?) {
        self.sink = sink
        renderer?.metricsSink = sink
    }
}
