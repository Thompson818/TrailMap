import Foundation

#if canImport(UIKit) && canImport(SwiftUI)
import CoreLocation
import SwiftUI
import UIKit

struct BatteryTestRendererCapabilities: Equatable, Sendable {
    var supportedTreatments: Set<BatteryTestTreatmentSwitch>
    var exposesSourceCounters: Bool
    var exposesBridgeCounters: Bool
    var exposesIdleCallbackCounters: Bool
    var exposesLocalReadCounters: Bool
    var exposesMarkerLatency: Bool

    static let referenceOnly = BatteryTestRendererCapabilities(supportedTreatments: [],
                                                               exposesSourceCounters: false,
                                                               exposesBridgeCounters: false,
                                                               exposesIdleCallbackCounters: false,
                                                               exposesLocalReadCounters: false,
                                                               exposesMarkerLatency: false)
}

/// Narrow seam for the coordinator/renderer lane. A production implementation
/// owns the actual candidate behavior inside the renderer. The benchmark core
/// never pretends an unsupported candidate is running; unsupported selections
/// fail closed instead of comparing identical code.
@MainActor
protocol BatteryTestTreatmentController: AnyObject {
    var controllerID: String { get }
    var capabilities: BatteryTestRendererCapabilities { get }
    func setTreatment(_ treatment: BatteryTestTreatmentSwitch, enabled: Bool) async throws
    func restoreReferenceBehavior() async
    func verifyReferenceBehavior() async -> Bool
    /// Per-run instrumentation attachment. Implementations must clear the sink
    /// when passed nil so counters from a torn-down diagnostic renderer cannot
    /// leak into normal navigation or a later run.
    func setMetricsSink(_ sink: (any BatteryTestRendererMetricsSink)?)
}

extension BatteryTestTreatmentController {
    func setMetricsSink(_ sink: (any BatteryTestRendererMetricsSink)?) {}
}

enum BatteryTestRendererAdapterEvent: Equatable, Sendable {
    case ready(mode: String)
    case fallback(mode: String)
    case failed(String)
    case notice(String)
}

@MainActor
protocol BatteryTestRendererSession: BatteryTestRunDriver {
    var backendID: String { get }
    var packRevision: String? { get }
    var finalMode: String { get }
    var fallbackOccurred: Bool { get }
    var treatmentRestoreVerified: Bool { get }
    var capabilities: BatteryTestRendererCapabilities { get }
    var treatmentControllerID: String? { get }
}

/// Adapter that uses the production `NavigationTerrainView` and therefore the
/// production WKWebView offline renderer, nonPersistent data store, overlay
/// encoding path, command path, and terrain fallback behavior. It owns only
/// fixture state. It never reads or mutates the user's active route, viewport,
/// selected map, layer preferences, or live location stream.
@MainActor
final class NavigationTerrainBatteryTestAdapter: ObservableObject, BatteryTestRendererSession {
    let commands = CanvasCommands()
    let metricsRecorder = BatteryTestMetricsRecorder()
    let backendID = "navigation-terrain-webview-production"
    let pack: NavigationTerrainPack?
    let packRevision: String?
    let fixtureSegments: [CanvasRouteSegment]
    let fixturePins: [CanvasMapPin]
    let fixtureLayers = BatteryTestFixture.fixedLayers

    @Published private(set) var syntheticLocation: CLLocation?
    @Published private(set) var cursorCoordinate: [Double]?
    @Published private(set) var rendererMode: String = "loading"

    let treatmentController: (any BatteryTestTreatmentController)?
    private var desiredMode: BatteryTestMapMode = .flat
    private var rendererIsReady = false
    private var desiredModeReached = false
    private var terrainToggleRequested = false
    private var rendererFailure: String?
    private(set) var fallbackOccurred = false
    private(set) var treatmentRestoreVerified = false

    var onEvent: ((BatteryTestRendererAdapterEvent) -> Void)?

    init(treatmentController: (any BatteryTestTreatmentController)? = nil) {
        self.treatmentController = treatmentController
        self.pack = BatteryTestPackResolver.yosemiteTerrainPack()
        self.packRevision = BatteryTestPackResolver.yosemitePackRevision()
        self.fixtureSegments = [
            CanvasRouteSegment(id: BatteryTestFixture.routeID,
                               color: BatteryTestFixture.routeColor,
                               coordinates: BatteryTestFixture.routeCoordinates,
                               pointCoordinates: BatteryTestFixture.routePointCoordinates,
                               visible: true,
                               dashed: false,
                               pointLabels: ["", "", ""],
                               pointColors: [])
        ]
        self.fixturePins = BatteryTestFixture.pins.map { pin in
            CanvasMapPin(id: pin.id, icon: pin.icon, coordinates: pin.coordinate, name: pin.name)
        }
    }

    var capabilities: BatteryTestRendererCapabilities {
        treatmentController?.capabilities ?? .referenceOnly
    }

    var treatmentControllerID: String? { treatmentController?.controllerID }

    var finalMode: String {
        if rendererFailure != nil { return "failed" }
        return rendererMode
    }

    func supports(_ experiment: BatteryTestExperiment) -> Bool {
        experiment.isControl || capabilities.supportedTreatments.contains(experiment.treatment)
    }

    // MARK: BatteryTestRunDriver

    func prepareBatteryTest(plan: BatteryTestRunPlan) async throws {
        guard pack != nil else {
            throw BatteryTestRunFailure.invalid(.missingPack, "The bundled Yosemite terrain pack is unavailable")
        }
        desiredMode = plan.mapMode
        desiredModeReached = false
        terrainToggleRequested = false
        fallbackOccurred = false
        rendererFailure = nil
        treatmentRestoreVerified = false
        treatmentController?.setMetricsSink(metricsRecorder)
        await treatmentController?.restoreReferenceBehavior()
        let capabilities = self.capabilities
        metricsRecorder.markRendererCounterAvailability(source: capabilities.exposesSourceCounters,
                                                        bridge: capabilities.exposesBridgeCounters,
                                                        idleCallbacks: capabilities.exposesIdleCallbackCounters,
                                                        localReads: capabilities.exposesLocalReadCounters)
        resetFixtureOverlay(includeCameraCommand: false)

        // Both the initial load and any 3D transition share the single
        // documented 8 second preparation budget.
        let preparationDeadline = DispatchTime.now().uptimeNanoseconds + BatteryTestRunPlan.prepareNanoseconds
        try await waitForRenderer(deadline: preparationDeadline) { [self] in
            rendererIsReady
        }
        try applyInitialCamera()
        if desiredMode == .terrain3D {
            requestTerrainIfNeeded()
        }
        try await waitForRenderer(deadline: preparationDeadline) { [self] in
            desiredMode == .flat ? rendererMode == "flat" : rendererMode == "terrain"
        }
        desiredModeReached = true
    }

    func applyBatteryTestArm(_ arm: BatteryTestArm, treatment: BatteryTestTreatmentSwitch) async throws {
        guard treatment != .controlAA else { return }
        guard let treatmentController, capabilities.supportedTreatments.contains(treatment) else {
            throw BatteryTestRunFailure.invalid(.treatmentUnavailable,
                                                "The renderer does not expose \(treatment.rawValue) in this build")
        }
        do {
            try await treatmentController.setTreatment(treatment, enabled: arm == .b)
        } catch {
            throw BatteryTestRunFailure.invalid(.treatmentUnavailable,
                                                "Could not apply \(treatment.rawValue): \(error.localizedDescription)")
        }
    }

    func resetBatteryTestBlock(blockIndex: Int, arm: BatteryTestArm) async throws {
        try ensureUsableRenderer()
        resetFixtureOverlay(includeCameraCommand: true)
    }

    func performBatteryTestStep(_ step: BatteryTestScriptStep, blockIndex: Int, arm: BatteryTestArm) async throws {
        try ensureUsableRenderer()
        guard sendFocus(coordinate: step.cameraCoordinate, metersPerPoint: step.cameraMetersPerPoint) else {
            throw BatteryTestRunFailure.invalid(.rendererUnsupported, "The renderer viewport command target was unavailable")
        }
        metricsRecorder.recordHarnessCameraCommand()
        syntheticLocation = CLLocation(coordinate: CLLocationCoordinate2D(latitude: step.locationCoordinate[1],
                                                                          longitude: step.locationCoordinate[0]),
                                       altitude: 0,
                                       horizontalAccuracy: 5,
                                       verticalAccuracy: 5,
                                       course: step.courseDegrees,
                                       speed: 0,
                                       timestamp: Date())
        cursorCoordinate = step.cursorCoordinate
        recordHarnessOverlaySubmission()
    }

    func finalizeBatteryTest() async throws {
        try ensureUsableRenderer()
        // Final delivery is asynchronous inside the production renderer. Keep
        // this bounded and do not add a display-link or spin loop; the fixed
        // finalization window outside this call supplies the remaining budget.
        try await Task.sleep(nanoseconds: 50_000_000)
    }

    func teardownBatteryTest() async {
        await treatmentController?.restoreReferenceBehavior()
        if let treatmentController {
            treatmentRestoreVerified = await treatmentController.verifyReferenceBehavior()
            treatmentController.setMetricsSink(nil)
        } else {
            treatmentRestoreVerified = true
        }
        syntheticLocation = nil
        cursorCoordinate = nil
    }

    // MARK: Renderer callbacks used by the SwiftUI surface

    func rendererModeChanged(isTerrain: Bool) {
        let mode = isTerrain ? "terrain" : "flat"
        rendererMode = mode
        rendererIsReady = true
        onEvent?(.ready(mode: mode))
        if desiredMode == .terrain3D {
            if !isTerrain && desiredModeReached {
                fallbackOccurred = true
                onEvent?(.fallback(mode: mode))
            }
        }
    }

    func rendererFailed() {
        rendererFailure = "The offline terrain renderer failed"
        rendererMode = "failed"
        rendererIsReady = false
        onEvent?(.failed(rendererFailure ?? "renderer failed"))
    }

    func rendererNotice(_ notice: String) {
        onEvent?(.notice(notice))
    }

    // MARK: Internals

    private func ensureUsableRenderer() throws {
        if let rendererFailure {
            throw BatteryTestRunFailure.invalid(.rendererFailed, rendererFailure)
        }
        guard rendererIsReady, commands.view != nil else {
            throw BatteryTestRunFailure.invalid(.rendererUnsupported, "The renderer was not ready")
        }
        if desiredMode == .terrain3D, desiredModeReached, rendererMode != "terrain" {
            throw BatteryTestRunFailure.invalid(.rendererFallback, "3D terrain fell back to flat rendering")
        }
    }

    private func waitForRenderer(deadline: UInt64,
                                 predicate: () -> Bool) async throws {
        while DispatchTime.now().uptimeNanoseconds < deadline {
            if let rendererFailure {
                throw BatteryTestRunFailure.invalid(.rendererFailed, rendererFailure)
            }
            if predicate() { return }
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw BatteryTestRunFailure.invalid(.preparationTimedOut, "The renderer did not settle in the 8 second preparation budget")
    }

    private func applyInitialCamera() throws {
        guard sendFrameRoute(BatteryTestFixture.routeCoordinates, bottomInset: 120) else {
            throw BatteryTestRunFailure.invalid(.rendererUnsupported, "The renderer viewport command target was unavailable")
        }
        metricsRecorder.recordHarnessCameraCommand()
        guard sendFocus(coordinate: BatteryTestFixture.initialCameraCoordinate,
                        metersPerPoint: BatteryTestFixture.initialCameraMetersPerPoint) else {
            throw BatteryTestRunFailure.invalid(.rendererUnsupported, "The renderer viewport command target was unavailable")
        }
        metricsRecorder.recordHarnessCameraCommand()
    }

    private func sendFrameRoute(_ coordinates: [[Double]], bottomInset: CGFloat) -> Bool {
        guard let viewport = commands.view else { return false }
        viewport.frameRoute(coordinates, bottomInset: bottomInset)
        return true
    }

    private func sendFocus(coordinate: [Double], metersPerPoint: Double) -> Bool {
        guard let viewport = commands.view else { return false }
        viewport.focus(on: coordinate, metersPerPoint: metersPerPoint)
        return true
    }

    private func requestTerrainIfNeeded() {
        guard rendererIsReady, rendererMode == "flat", !terrainToggleRequested else { return }
        terrainToggleRequested = true
        commands.toggleTerrain()
    }

    private func resetFixtureOverlay(includeCameraCommand: Bool) {
        if includeCameraCommand {
            if sendFocus(coordinate: BatteryTestFixture.initialCameraCoordinate,
                         metersPerPoint: BatteryTestFixture.initialCameraMetersPerPoint) {
                metricsRecorder.recordHarnessCameraCommand()
            }
        }
        let coordinate = BatteryTestFixture.routeCoordinates[0]
        syntheticLocation = CLLocation(coordinate: CLLocationCoordinate2D(latitude: coordinate[1], longitude: coordinate[0]),
                                       altitude: 0,
                                       horizontalAccuracy: 5,
                                       verticalAccuracy: 5,
                                       course: 0,
                                       speed: 0,
                                       timestamp: Date())
        cursorCoordinate = [coordinate[0] + 0.0004, coordinate[1] + 0.0002]
        recordHarnessOverlaySubmission()
    }

    /// Mirrors the production overlay payload shape so this harness counter
    /// records the exact bytes submitted at the adapter boundary. Renderer
    /// bridge/source-write counters are separate and are recorded inside the
    /// diagnostic production renderer itself.
    private func recordHarnessOverlaySubmission() {
        struct Payload: Encodable {
            struct Line: Encodable { let coordinates: [[Double]]; let color: String; let dashed: Bool }
            struct Pin: Encodable { let coordinates: [Double]; let name: String; let icon: String }
            struct Direction: Encodable { let coordinates: [Double]; let bearing: Double; let color: String; let visibilityTier: Int }
            let lines: [Line]
            let pins: [Pin]
            let directions: [Direction]
            let location: [Double]?
            let cursor: [Double]?
            let layers: [String: Bool]
        }
        let lines = fixtureSegments.filter(\.visible).map {
            Payload.Line(coordinates: $0.coordinates, color: $0.color, dashed: $0.dashed)
        }
        let pins = fixturePins.map { Payload.Pin(coordinates: $0.coordinates, name: $0.name ?? "", icon: $0.icon) }
        let directions = CanvasRouteDirectionAdapter.anchors(
            segments: fixtureSegments,
            additionalProtectedCoordinates: fixturePins.map(\.coordinates)
        ).map { Payload.Direction(coordinates: $0.coordinate, bearing: $0.bearing, color: $0.color, visibilityTier: $0.sequenceIndex.isMultiple(of: 27) ? 0 : $0.sequenceIndex.isMultiple(of: 9) ? 1 : $0.sequenceIndex.isMultiple(of: 3) ? 2 : 3) }
        let location = syntheticLocation.map { [$0.coordinate.longitude, $0.coordinate.latitude] }
        let payload = Payload(lines: lines, pins: pins, directions: directions,
                              location: location, cursor: cursorCoordinate, layers: fixtureLayers)
        let bytes = (try? JSONEncoder().encode(payload))?.count ?? 0
        metricsRecorder.recordHarnessOverlaySubmission(payloadBytes: UInt64(bytes))
    }
}

/// Read-only bundled-pack resolution. It does not open or mutate the packaged
/// routes database; the diagnostic uses in-code fixture geometry instead.
enum BatteryTestPackResolver {
    static func yosemiteTerrainPack() -> NavigationTerrainPack? {
        if let registered = RegionMapRegistry.source(for: BatteryTestFixture.regionID),
           let pack = NavigationTerrainPack.resolve(registered) {
            return pack
        }
        guard let resources = Bundle.main.resourceURL else { return nil }
        let directory = resources.appendingPathComponent("YosemiteNationalPark", isDirectory: true)
        let base = directory.appendingPathComponent("yosemite-national-park-base.pmtiles")
        let terrain = directory.appendingPathComponent("yosemite-terrain.pmtiles")
        let contours = directory.appendingPathComponent("yosemite-contours.pmtiles")
        guard FileManager.default.fileExists(atPath: base.path),
              FileManager.default.fileExists(atPath: terrain.path) else { return nil }
        let source = RegionMapSource(regionID: BatteryTestFixture.regionID,
                                     name: "Yosemite National Park",
                                     pmtilesURL: base,
                                     terrainURL: terrain,
                                     terrainTileSize: 256,
                                     contoursURL: FileManager.default.fileExists(atPath: contours.path) ? contours : nil,
                                     coverageBounds: (-119.99, 37.29, -119.09, 38.29),
                                     routesCatalogURL: nil,
                                     styleVariant: "yosemite",
                                     minNativeZoom: 6,
                                     maxNativeZoom: 15)
        return NavigationTerrainPack.resolve(source)
    }

    static func yosemitePackRevision() -> String? {
        struct Manifest: Decodable { let revision: String? }
        guard let resources = Bundle.main.resourceURL else { return nil }
        let url = resources.appendingPathComponent("YosemiteNationalPark/manifest.json")
        guard let data = try? Data(contentsOf: url),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else { return nil }
        return manifest.revision
    }
}

/// The diagnostic surface is a fresh production renderer instance. Its inputs
/// are immutable fixture overlays plus synthetic location/cursor state owned by
/// the adapter; no user map state is passed in or written back.
struct BatteryTestTerrainMapView: View {
    @ObservedObject var adapter: NavigationTerrainBatteryTestAdapter

    var body: some View {
        if let pack = adapter.pack {
            NavigationTerrainView(pack: pack,
                                  commands: adapter.commands,
                                  routeSegments: adapter.fixtureSegments,
                                  routePins: adapter.fixturePins,
                                  location: adapter.syntheticLocation,
                                  cursorCoordinate: adapter.cursorCoordinate,
                                  layers: adapter.fixtureLayers,
                                  treatmentController: adapter.treatmentController as? NavigationTerrainTreatmentController,
                                  onCamera: { _ in },
                                  onMode: { adapter.rendererModeChanged(isTerrain: $0) },
                                  onFailure: { adapter.rendererFailed() },
                                  onNotice: { adapter.rendererNotice($0) })
                .accessibilityLabel("Battery test map")
        } else {
            ContentUnavailableView("Yosemite test map unavailable", systemImage: "map",
                                   description: Text("The bundled diagnostic map pack could not be opened."))
        }
    }
}
#endif
