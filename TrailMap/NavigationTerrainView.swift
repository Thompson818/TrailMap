import CoreFoundation
import CoreLocation
import SwiftUI
import WebKit

/// Only the two bundled packs have been checked against the web cartography style.
struct NavigationTerrainPack {
    let region: String
    let bounds: Bounds
    let files: [String: File]
    var hasContours: Bool { files["contours"] != nil }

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
              let resources = Bundle.main.resourceURL,
              let baseURL = source.pmtilesURL, let demURL = source.terrainURL,
              [coverage.west, coverage.south, coverage.east, coverage.north].allSatisfy(\.isFinite),
              coverage.west < coverage.east, coverage.south < coverage.north else { return nil }
        let region: String, directory: String, base: String, dem: String, contours: String
        switch source.regionID {
        case "tahoe-desolation":
            (region, directory, base, dem, contours) = ("tahoe", "TahoeDevelopment", "base.pmtiles", "terrain.pmtiles", "contours.pmtiles")
        case "glacier-national-park":
            (region, directory, base, dem, contours) = ("glacier", "GlacierNationalPark", "glacier-national-park-base.pmtiles",
                                                        "glacier-terrain.pmtiles", "glacier-contours.pmtiles")
        default:
            return nil
        }
        let pack = resources.appendingPathComponent(directory, isDirectory: true)
        guard baseURL.isFileURL, demURL.isFileURL,
              baseURL.standardizedFileURL == pack.appendingPathComponent(base).standardizedFileURL,
              demURL.standardizedFileURL == pack.appendingPathComponent(dem).standardizedFileURL,
              let baseFile = File(baseURL), let demFile = File(demURL) else { return nil }

        var files = ["base": baseFile, "dem": demFile]
        let optionalContours = pack.appendingPathComponent(contours)
        if let url = source.contoursURL, url.isFileURL, url.standardizedFileURL == optionalContours.standardizedFileURL {
            files["contours"] = File(optionalContours)
        }
        files["cartography"] = File(baseURL.deletingLastPathComponent().appendingPathComponent("cartography-\(region).json"))
        let fonts = resources.appendingPathComponent("Fonts/Noto Sans Regular", isDirectory: true)
        for range in ["0-255", "256-511", "512-767", "768-1023"] {
            files["glyph-\(range)"] = File(fonts.appendingPathComponent("\(range).pbf"))
        }
        return Self(region: region, bounds: .init(west: coverage.west, south: coverage.south,
                                                  east: coverage.east, north: coverage.north), files: files)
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
    let onCamera: (NavigationTerrainCamera) -> Void
    let onMode: (Bool) -> Void
    let onFailure: () -> Void
    let onNotice: (String) -> Void

    var body: some View {
        TerrainWebView(pack: pack, commands: commands,
                       overlays: .init(segments: routeSegments, pins: routePins,
                                       location: location?.timestamp == expiredFix ? nil : location,
                                       cursor: cursorCoordinate, layers: layers),
                       callbacks: .init(camera: onCamera, mode: onMode, failure: onFailure, notice: onNotice))
        .id(pack.region)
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
}

private struct TerrainOverlays: Encodable, Equatable {
    struct Line: Encodable, Equatable { let coordinates: [[Double]]; let color: String; let dashed: Bool }
    struct Pin: Encodable, Equatable { let coordinates: [Double]; let name: String; let icon: String }
    let lines: [Line]
    let pins: [Pin]
    let location: [Double]?
    let cursor: [Double]?
    let layers: [String: Bool]

    init(segments: [CanvasRouteSegment], pins: [CanvasMapPin], location: CLLocation?, cursor: [Double]?, layers: [String: Bool]) {
        self.lines = segments.filter(\.visible).flatMap { line in
            var runs: [[[Double]]] = [[]]
            for coordinate in line.coordinates {
                if Self.valid(coordinate) { runs[runs.count - 1].append(coordinate) }
                else if !runs[runs.count - 1].isEmpty { runs.append([]) }
            }
            return runs.filter { $0.count >= 2 }.map { Line(coordinates: $0, color: line.color, dashed: line.dashed) }
        }
        self.pins = pins.filter { Self.valid($0.coordinates) }
            .map { Pin(coordinates: $0.coordinates, name: $0.name ?? "", icon: $0.icon) }
        self.location = location.flatMap { fix in
            let point = [fix.coordinate.longitude, fix.coordinate.latitude]
            return Self.valid(point) ? point : nil
        }
        self.cursor = cursor.flatMap { Self.valid($0) ? $0 : nil }
        self.layers = layers
    }

    static func valid(_ coordinate: [Double]) -> Bool {
        coordinate.count == 2 && (-180...180).contains(coordinate[0]) && (-85...85).contains(coordinate[1])
    }
}

private struct TerrainWebView: UIViewRepresentable {
    let pack: NavigationTerrainPack
    let commands: CanvasCommands
    let overlays: TerrainOverlays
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
        context.coordinator.mount(webView, commands: commands, callbacks: callbacks, overlays: overlays)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.update(webView, commands: commands, callbacks: callbacks, overlays: overlays)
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

    init(pack: NavigationTerrainPack) { self.pack = pack }

    func mount(_ webView: WKWebView, commands: CanvasCommands, callbacks: TerrainCallbacks, overlays: TerrainOverlays) {
        self.webView = webView
        update(webView, commands: commands, callbacks: callbacks, overlays: overlays)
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

    func update(_ webView: WKWebView, commands: CanvasCommands, callbacks: TerrainCallbacks, overlays: TerrainOverlays) {
        guard isActive(webView) else { return }
        if self.commands !== commands {
            releaseCommands()
            self.commands = commands
            if isReady { commands.view = self }
        }
        self.callbacks = callbacks
        self.overlays = overlays
        flush()
    }

    func unmount(_ webView: WKWebView) {
        guard self.webView === webView else { return }
        releaseCommands()
        startupTimeout?.cancel()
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
            let bounds: NavigationTerrainPack.Bounds
            let contours: Bool
            let cartography: Bool
        }
        guard isActive(webView), !started else { return }
        started = true
        let options = Options(region: pack.region, bounds: pack.bounds, contours: pack.hasContours,
                              cartography: pack.files["cartography"] != nil)
        guard let payload = Self.json(options) else { fail(webView); return }
        Task { @MainActor [weak self, weak webView] in
            guard let self, let webView, self.isActive(webView) else { return }
            do {
                _ = try await webView.callAsyncJavaScript("await window.navigationTerrain.start(JSON.parse(payload))",
                                                         arguments: ["payload": payload], in: nil, contentWorld: .page)
                guard self.isActive(webView) else { return }
                self.initialized = true
                self.flush()
            } catch { self.fail(webView) }
        }
    }

    private func flush() {
        guard initialized, let overlays, delivered != overlays, let webView, isActive(webView),
              let payload = Self.json(overlays) else { return }
        delivered = overlays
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
        reads.async { [weak self] in
            let encoded: String?
            do {
                let handle = try FileHandle(forReadingFrom: file.url)
                defer { try? handle.close() }
                try handle.seek(toOffset: offset)
                let bytes = try handle.read(upToCount: length)
                encoded = bytes?.count == length ? bytes?.base64EncodedString() : nil
            } catch { encoded = nil }
            DispatchQueue.main.async {
                self?.pendingReads -= 1
                // WebKit reply handlers carry structured values but not NSData as an ArrayBuffer.
                if let encoded { replyHandler(encoded, nil) }
                else { replyHandler(nil, "Offline read failed") }
            }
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
