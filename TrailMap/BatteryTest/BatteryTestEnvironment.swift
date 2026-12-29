import Foundation

#if canImport(UIKit)
import UIKit

/// iOS environment collector for the untethered check. It observes only run
/// context (never location or personal data), temporarily enables battery
/// monitoring while installed, and restores the prior battery-monitoring state.
@MainActor
final class BatteryTestEnvironmentMonitor {
    static let materialBrightnessChange = 0.25

    private let monotonicNanoseconds: () -> UInt64
    private let notificationCenter: NotificationCenter
    private var observers: [NSObjectProtocol] = []
    private var priorBatteryMonitoring: Bool?
    private(set) var currentSnapshot = BatteryTestEnvironmentSnapshot()

    /// Receives every relevant environment transition together with the latest
    /// platform-neutral snapshot. The run owner decides whether it invalidates.
    var onEvent: ((BatteryTestEnvironmentEvent, BatteryTestEnvironmentSnapshot) -> Void)?

    init(monotonicNanoseconds: @escaping () -> UInt64 = { DispatchTime.now().uptimeNanoseconds },
         notificationCenter: NotificationCenter = .default) {
        self.monotonicNanoseconds = monotonicNanoseconds
        self.notificationCenter = notificationCenter
    }

    func start() {
        guard observers.isEmpty else { return }
        if priorBatteryMonitoring == nil {
            priorBatteryMonitoring = UIDevice.current.isBatteryMonitoringEnabled
        }
        UIDevice.current.isBatteryMonitoringEnabled = true
        refreshSnapshot()

        func observe(_ name: Notification.Name, kind: BatteryTestEnvironmentEventKind, value: @escaping () -> String) {
            let observer = notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.refreshSnapshot()
                    let event = BatteryTestEnvironmentEvent(monotonicNanoseconds: self.monotonicNanoseconds(),
                                                            kind: kind, value: value())
                    self.onEvent?(event, self.currentSnapshot)
                }
            }
            observers.append(observer)
        }

        observe(UIDevice.batteryStateDidChangeNotification, kind: .batteryState) { Self.batteryStateString() }
        observe(UIDevice.batteryLevelDidChangeNotification, kind: .batteryLevel) { Self.batteryLevelString() }
        observe(ProcessInfo.thermalStateDidChangeNotification, kind: .thermalState) { Self.thermalStateString() }
        observe(UIScreen.brightnessDidChangeNotification, kind: .brightness) { String(format: "%.3f", Self.currentBrightness() ?? -1) }
        observe(.NSProcessInfoPowerStateDidChange, kind: .lowPowerMode) { ProcessInfo.processInfo.isLowPowerModeEnabled ? "on" : "off" }
        observe(UIApplication.didEnterBackgroundNotification, kind: .foreground) { "background" }
        observe(UIApplication.willEnterForegroundNotification, kind: .foreground) { "foreground" }
        observe(UIApplication.didBecomeActiveNotification, kind: .foreground) { "active" }
        observe(UIApplication.willResignActiveNotification, kind: .foreground) { "inactive" }
        observe(UIScene.didActivateNotification, kind: .foreground) { "scene-active" }
        observe(UIScene.willDeactivateNotification, kind: .foreground) { "scene-inactive" }
    }

    func stop() {
        for observer in observers { notificationCenter.removeObserver(observer) }
        observers.removeAll()
        if let priorBatteryMonitoring {
            UIDevice.current.isBatteryMonitoringEnabled = priorBatteryMonitoring
            self.priorBatteryMonitoring = nil
        }
    }

    @discardableResult
    func refreshSnapshot() -> BatteryTestEnvironmentSnapshot {
        currentSnapshot = BatteryTestEnvironmentSnapshot(
            monotonicNanoseconds: monotonicNanoseconds(),
            batteryState: Self.batteryStateString(),
            batteryLevel: Self.batteryLevel(),
            thermalState: Self.thermalStateString(),
            lowPowerModeEnabled: ProcessInfo.processInfo.isLowPowerModeEnabled,
            screenBrightness: Self.currentBrightness(),
            foreground: UIApplication.shared.applicationState == .active,
            applicationState: Self.applicationStateString()
        )
        return currentSnapshot
    }

    func preflight() -> BatteryTestPreflightResult {
        let snapshot = refreshSnapshot()
        var blocking: [String] = []
        var warnings: [String] = []
        if !snapshot.isUnplugged {
            blocking.append("Unplug the phone before starting.")
        }
        if snapshot.foreground != true {
            blocking.append("Keep TrailMap open in the foreground before starting.")
        }
        if !snapshot.isThermalNominal {
            blocking.append("Let the phone return to a normal temperature before starting.")
        }
        if snapshot.lowPowerModeEnabled == true {
            warnings.append("Low Power Mode is on. It will be recorded, but do not change it during the run.")
        }
        if let level = snapshot.batteryLevel, !(0.40...0.80).contains(level) {
            warnings.append("For repeatable comparisons, prefer starting between 40% and 80% battery.")
        }
        if snapshot.batteryLevel == nil {
            warnings.append("Battery level is unavailable; charging state will still be monitored.")
        }
        return BatteryTestPreflightResult(canStart: blocking.isEmpty, blockingIssues: blocking, warnings: warnings)
    }

    /// Conservative lifecycle/environment exclusion rules from the plan. Brightness
    /// does not affect the measured work signals (host CPU, counters, latency),
    /// so only large user-scale changes invalidate; automatic-brightness hunting
    /// is recorded in the report without ending the run.
    func invalidationReason(for event: BatteryTestEnvironmentEvent,
                            baseline: BatteryTestEnvironmentSnapshot,
                            current: BatteryTestEnvironmentSnapshot) -> BatteryTestTerminationReason? {
        switch event.kind {
        case .batteryState:
            if current.batteryState == "charging" || current.batteryState == "full" { return .chargingConnected }
            if current.batteryState != "unplugged" { return .environmentUnavailable }
        case .thermalState:
            if current.thermalState != "nominal" { return .thermalStateChanged }
        case .brightness:
            guard let start = baseline.screenBrightness, let now = current.screenBrightness else { return .environmentUnavailable }
            if abs(now - start) > Self.materialBrightnessChange { return .brightnessChanged }
        case .lowPowerMode:
            if current.lowPowerModeEnabled != baseline.lowPowerModeEnabled { return .lowPowerModeChanged }
        case .foreground:
            if event.value == "background" { return .backgrounded }
            if event.value == "inactive" || event.value == "scene-inactive" || current.foreground == false {
                return .screenLockedOrInactive
            }
        case .batteryLevel, .rendererMode:
            return nil
        }
        return nil
    }

    static func currentBrightness() -> Double? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let screen = scenes.first { $0.activationState == .foregroundActive }?.screen ?? scenes.first?.screen
        return screen.map { Double($0.brightness) }
    }

    static func batteryStateString() -> String {
        switch UIDevice.current.batteryState {
        case .unknown: return "unknown"
        case .unplugged: return "unplugged"
        case .charging: return "charging"
        case .full: return "full"
        @unknown default: return "unknown"
        }
    }

    static func batteryLevel() -> Double? {
        let level = UIDevice.current.batteryLevel
        guard level >= 0 else { return nil }
        return Double(level)
    }

    static func batteryLevelString() -> String {
        batteryLevel().map { String(format: "%.2f", $0) } ?? "unavailable"
    }

    static func thermalStateString() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    static func applicationStateString() -> String {
        switch UIApplication.shared.applicationState {
        case .active: return "active"
        case .inactive: return "inactive"
        case .background: return "background"
        @unknown default: return "unknown"
        }
    }
}

/// Idle-timer restoration is explicit and idempotent. The run owner calls
/// `restore()` in every terminal path, including cancellation and view exit.
@MainActor
final class BatteryTestIdleTimerController {
    private var priorValue: Bool?

    func engage() {
        guard priorValue == nil else { return }
        priorValue = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func restore() {
        guard let priorValue else { return }
        UIApplication.shared.isIdleTimerDisabled = priorValue
        self.priorValue = nil
    }
}

extension BatteryTestBuildContext {
    /// Hardware model is a model family such as "iPhone17,2", not a serial or
    /// device identifier. No IDFV/IDFA, username, location, or personal route
    /// information is included.
    static func current() -> BatteryTestBuildContext {
        var system = utsname()
        uname(&system)
        let machineTuple = system.machine
        let machine = withUnsafePointer(to: &system.machine) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: Int(Mirror(reflecting: machineTuple).children.count)) {
                String(cString: $0)
            }
        }
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = info?["CFBundleVersion"] as? String ?? "unknown"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return BatteryTestBuildContext(appVersion: version,
                                       appBuild: build,
                                       osVersion: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
                                       deviceModel: machine,
                                       instrumentedSystemVersion: BatteryTestSchema.instrumentationVersion)
    }
}
#endif
