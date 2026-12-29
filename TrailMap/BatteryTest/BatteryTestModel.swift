import Foundation

/// Monotonic nanoseconds in the same clock domain as `DispatchTime.now().uptimeNanoseconds`.
/// These values are only meaningful within one run and are never used as wall-clock time.
typealias BatteryTestMonotonicNanoseconds = UInt64

enum BatteryTestSchema {
    static let reportVersion = 1
    static let workloadVersion = 1
    static let instrumentationVersion = 1
}

/// Stable, versioned experiment identity.  The string is persisted in reports;
/// do not rename an existing case when the treatment or workload changes.
struct BatteryTestExperimentID: Hashable, Codable, Sendable, CustomStringConvertible {
    let rawValue: String

    init(rawValue: String) { self.rawValue = rawValue }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        rawValue = try container.decode(String.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    static let controlAAv1 = BatteryTestExperimentID(rawValue: "battery-test.control-aa.v1")
    static let skipUnchangedOverlayUpdatesV1 = BatteryTestExperimentID(rawValue: "battery-test.skip-unchanged-overlay-updates.v1")
    static let stopIdleMapChecksV1 = BatteryTestExperimentID(rawValue: "battery-test.stop-idle-map-checks.v1")
    static let combineRedundantMapUpdatesV1 = BatteryTestExperimentID(rawValue: "battery-test.combine-redundant-map-updates.v1")

    var description: String { rawValue }
}

/// The one session-scoped switch flipped by an experiment. `controlAA` never
/// flips behavior; it exists solely to measure repeat noise with identical work.
enum BatteryTestTreatmentSwitch: String, Codable, CaseIterable, Sendable {
    case controlAA = "control-aa"
    case skipUnchangedOverlayUpdates = "skip-unchanged-overlay-updates"
    case stopIdleMapChecks = "stop-idle-map-checks"
    case combineRedundantMapUpdates = "combine-redundant-map-updates"
}

struct BatteryTestExperiment: Identifiable, Hashable, Codable, Sendable {
    let id: BatteryTestExperimentID
    let treatment: BatteryTestTreatmentSwitch
    let version: Int
    let decisionOrder: Int
    let displayName: String
    let plainLanguageSummary: String
    let measuredSignals: [String]

    var isControl: Bool { treatment == .controlAA }

    static let controlAA = BatteryTestExperiment(
        id: .controlAAv1,
        treatment: .controlAA,
        version: 1,
        decisionOrder: 0,
        displayName: "Control (repeatability check)",
        plainLanguageSummary: "Runs the same map work in every block so you can see how much repeated results vary.",
        measuredSignals: ["host CPU", "harness overlay submissions", "renderer counters when available"]
    )

    static let skipUnchangedOverlayUpdates = BatteryTestExperiment(
        id: .skipUnchangedOverlayUpdatesV1,
        treatment: .skipUnchangedOverlayUpdates,
        version: 1,
        decisionOrder: 1,
        displayName: "Skip unchanged overlay updates",
        plainLanguageSummary: "Checks whether avoiding repeated route and pin writes reduces map work while markers still move correctly.",
        measuredSignals: ["source writes", "bridge bytes", "host CPU", "marker latency"]
    )

    static let stopIdleMapChecks = BatteryTestExperiment(
        id: .stopIdleMapChecksV1,
        treatment: .stopIdleMapChecks,
        version: 1,
        decisionOrder: 2,
        displayName: "Stop idle map checks",
        plainLanguageSummary: "Checks whether unnecessary settled-map reconciliation does measurable extra work.",
        measuredSignals: ["idle callbacks", "host CPU", "required camera and resume reconciliation"]
    )

    static let combineRedundantMapUpdates = BatteryTestExperiment(
        id: .combineRedundantMapUpdatesV1,
        treatment: .combineRedundantMapUpdates,
        version: 1,
        decisionOrder: 3,
        displayName: "Combine redundant map updates",
        plainLanguageSummary: "Checks whether combining duplicate pending updates reduces work without delaying the final marker.",
        measuredSignals: ["view and bridge updates", "marker latency", "missed final fix"]
    )

    static let all: [BatteryTestExperiment] = [
        controlAA,
        skipUnchangedOverlayUpdates,
        stopIdleMapChecks,
        combineRedundantMapUpdates
    ]

    static func experiment(for id: BatteryTestExperimentID) -> BatteryTestExperiment? {
        all.first { $0.id == id }
    }
}

enum BatteryTestMapMode: String, Codable, CaseIterable, Sendable {
    case flat = "flat"
    case terrain3D = "terrain-3d"

    var displayName: String {
        switch self {
        case .flat: return "Flat map"
        case .terrain3D: return "3D terrain"
        }
    }
}

enum BatteryTestArm: String, Codable, Sendable {
    case a = "A"
    case b = "B"
}

/// Within a session the order alternates A-B-B-A or B-A-A-B. The coordinator
/// should alternate the starting order across sessions using `alternate`.
enum BatteryTestBlockOrder: String, Codable, CaseIterable, Sendable {
    case abba = "ABBA"
    case baab = "BAAB"

    var candidatePattern: [BatteryTestArm] {
        switch self {
        case .abba: return [.a, .b, .b, .a]
        case .baab: return [.b, .a, .a, .b]
        }
    }

    var alternate: BatteryTestBlockOrder {
        switch self {
        case .abba: return .baab
        case .baab: return .abba
        }
    }
}

enum BatteryTestPhaseKind: String, Codable, Sendable {
    case prepare = "prepare"
    case settleReset = "settle-reset"
    case stationary = "stationary"
    case scriptedActivity = "scripted-activity"
    case finalize = "finalize"
}

struct BatteryTestSchedulePhase: Equatable, Codable, Sendable {
    let kind: BatteryTestPhaseKind
    let blockIndex: Int?
    let arm: BatteryTestArm?
    /// Offset from run start in monotonic nanoseconds.
    let startOffsetNanoseconds: BatteryTestMonotonicNanoseconds
    let durationNanoseconds: BatteryTestMonotonicNanoseconds

    var endOffsetNanoseconds: BatteryTestMonotonicNanoseconds {
        startOffsetNanoseconds + durationNanoseconds
    }

    var displayName: String {
        switch kind {
        case .prepare: return "Preparing map"
        case .settleReset: return "Settling"
        case .stationary: return "Stationary"
        case .scriptedActivity: return "Scripted map activity"
        case .finalize: return "Finishing"
        }
    }
}

struct BatteryTestRunPlan: Equatable, Codable, Sendable {
    static let prepareNanoseconds: UInt64 = 8_000_000_000
    static let settleNanoseconds: UInt64 = 4_000_000_000
    static let stationaryNanoseconds: UInt64 = 8_000_000_000
    static let scriptedNanoseconds: UInt64 = 12_000_000_000
    static let finalizeNanoseconds: UInt64 = 8_000_000_000
    static let targetNanoseconds: UInt64 = 112_000_000_000
    static let hardStopNanoseconds: UInt64 = 115_000_000_000
    /// Scheduler jitter above this at a fixed phase boundary makes the run a
    /// different workload, so it is invalidated rather than silently compressed.
    static let boundaryToleranceNanoseconds: UInt64 = 250_000_000
    static let measuredEndToleranceNanoseconds: UInt64 = 550_000_000
    static let blockCount = 4

    let experiment: BatteryTestExperiment
    let blockOrder: BatteryTestBlockOrder
    let mapMode: BatteryTestMapMode
    let workloadID: String
    let workloadVersion: Int
    let arms: [BatteryTestArm]
    let phases: [BatteryTestSchedulePhase]

    init(experiment: BatteryTestExperiment, blockOrder: BatteryTestBlockOrder, mapMode: BatteryTestMapMode) {
        self.experiment = experiment
        self.blockOrder = blockOrder
        self.mapMode = mapMode
        self.workloadID = BatteryTestFixture.identifier
        self.workloadVersion = BatteryTestFixture.version
        let orderedArms = experiment.isControl
            ? Array(repeating: BatteryTestArm.a, count: Self.blockCount)
            : blockOrder.candidatePattern
        self.arms = orderedArms

        var phases: [BatteryTestSchedulePhase] = []
        var cursor: UInt64 = 0
        phases.append(BatteryTestSchedulePhase(kind: .prepare, blockIndex: nil, arm: nil,
                                               startOffsetNanoseconds: cursor,
                                               durationNanoseconds: Self.prepareNanoseconds))
        cursor += Self.prepareNanoseconds
        for block in 0..<Self.blockCount {
            let arm = orderedArms[block]
            phases.append(BatteryTestSchedulePhase(kind: .settleReset, blockIndex: block, arm: arm,
                                                   startOffsetNanoseconds: cursor,
                                                   durationNanoseconds: Self.settleNanoseconds))
            cursor += Self.settleNanoseconds
            phases.append(BatteryTestSchedulePhase(kind: .stationary, blockIndex: block, arm: arm,
                                                   startOffsetNanoseconds: cursor,
                                                   durationNanoseconds: Self.stationaryNanoseconds))
            cursor += Self.stationaryNanoseconds
            phases.append(BatteryTestSchedulePhase(kind: .scriptedActivity, blockIndex: block, arm: arm,
                                                   startOffsetNanoseconds: cursor,
                                                   durationNanoseconds: Self.scriptedNanoseconds))
            cursor += Self.scriptedNanoseconds
        }
        phases.append(BatteryTestSchedulePhase(kind: .finalize, blockIndex: nil, arm: nil,
                                               startOffsetNanoseconds: cursor,
                                               durationNanoseconds: Self.finalizeNanoseconds))
        cursor += Self.finalizeNanoseconds
        precondition(cursor == Self.targetNanoseconds, "Battery-test schedule must remain within the documented 112 second target")
        self.phases = phases
    }

    func phase(kind: BatteryTestPhaseKind, blockIndex: Int) -> BatteryTestSchedulePhase? {
        phases.first { $0.kind == kind && $0.blockIndex == blockIndex }
    }
}

enum BatteryTestRunStatus: String, Codable, Sendable {
    case completed = "completed"
    case cancelled = "cancelled"
    case interrupted = "interrupted"
    case invalid = "invalid"
}

enum BatteryTestRunValidity: String, Codable, Sendable {
    case valid = "valid"
    case invalid = "invalid"
}

enum BatteryTestResultConclusion: String, Codable, Sendable {
    case lessWorkObserved = "less-work-observed"
    case moreWorkObserved = "more-work-observed"
    case inconclusive = "inconclusive"
    case notScored = "not-scored"

    var displayName: String {
        switch self {
        case .lessWorkObserved: return "Less work observed"
        case .moreWorkObserved: return "More work observed"
        case .inconclusive: return "Inconclusive"
        case .notScored: return "Not scored"
        }
    }
}

/// Stable machine-readable reasons for cancellation, interruption, or exclusion.
enum BatteryTestTerminationReason: String, Codable, Sendable {
    case userCancelled = "user-cancelled"
    case parentTaskCancelled = "parent-task-cancelled"
    case backgrounded = "backgrounded"
    case screenLockedOrInactive = "screen-locked-or-inactive"
    case chargingConnected = "charging-connected"
    case environmentUnavailable = "environment-unavailable"
    case thermalStateChanged = "thermal-state-changed"
    case brightnessChanged = "brightness-changed"
    case lowPowerModeChanged = "low-power-mode-changed"
    case rendererFailed = "renderer-failed"
    case rendererFallback = "renderer-fallback"
    case rendererUnsupported = "renderer-unsupported"
    case treatmentUnavailable = "treatment-unavailable"
    case treatmentRestoreFailed = "treatment-restore-failed"
    case missingPack = "missing-pack"
    case preparationTimedOut = "preparation-timed-out"
    case finalizationTimedOut = "finalization-timed-out"
    case hardStopExceeded = "hard-stop-exceeded"
    case workloadIncomplete = "workload-incomplete"
    case internalError = "internal-error"
}

enum BatteryTestRunState: Equatable, Sendable {
    case idle
    case preparing
    case block(blockIndex: Int, subphase: BatteryTestPhaseKind, arm: BatteryTestArm)
    case finalizing
    case terminal(BatteryTestRunStatus)
}

enum BatteryTestStateMachineError: Error, Equatable {
    case alreadyStarted
    case illegalTransition(from: String, to: String)
    case nonMonotonicTimestamp
    case hardStopExceeded
    case missingSchedulePhase
}

/// Explicit legal-transition state machine for the fixed workload. It owns no
/// timers; the runner supplies monotonic timestamps and sleeps to schedule
/// boundaries. Keeping time outside the state machine makes cancellation and
/// host smoke tests deterministic.
struct BatteryTestRunStateMachine {
    let plan: BatteryTestRunPlan
    private(set) var state: BatteryTestRunState = .idle
    private(set) var startedAtNanoseconds: BatteryTestMonotonicNanoseconds?
    private(set) var currentPhase: BatteryTestSchedulePhase?
    private var lastTimestamp: BatteryTestMonotonicNanoseconds = 0

    init(plan: BatteryTestRunPlan) { self.plan = plan }

    private func stateName(_ state: BatteryTestRunState) -> String {
        switch state {
        case .idle: return "idle"
        case .preparing: return "preparing"
        case .block(let block, let subphase, let arm): return "block-\(block)-\(subphase.rawValue)-\(arm.rawValue)"
        case .finalizing: return "finalizing"
        case .terminal(let status): return "terminal-\(status.rawValue)"
        }
    }

    private mutating func validateTimestamp(_ now: BatteryTestMonotonicNanoseconds, enforceHardStop: Bool = true) throws {
        guard now >= lastTimestamp else { throw BatteryTestStateMachineError.nonMonotonicTimestamp }
        lastTimestamp = now
        if enforceHardStop, let startedAtNanoseconds, now - startedAtNanoseconds > BatteryTestRunPlan.hardStopNanoseconds {
            throw BatteryTestStateMachineError.hardStopExceeded
        }
    }

    mutating func start(at now: BatteryTestMonotonicNanoseconds) throws -> BatteryTestSchedulePhase {
        guard state == .idle, startedAtNanoseconds == nil else { throw BatteryTestStateMachineError.alreadyStarted }
        guard let prepare = plan.phases.first(where: { $0.kind == .prepare }) else {
            throw BatteryTestStateMachineError.missingSchedulePhase
        }
        startedAtNanoseconds = now
        lastTimestamp = now
        currentPhase = prepare
        state = .preparing
        return prepare
    }

    /// Advances exactly one legal phase. The runner invokes this at scheduled
    /// boundaries rather than letting wall-clock drift choose a workload.
    mutating func advance(at now: BatteryTestMonotonicNanoseconds) throws -> BatteryTestSchedulePhase {
        try validateTimestamp(now)
        let next: BatteryTestSchedulePhase?
        switch state {
        case .idle, .terminal:
            throw BatteryTestStateMachineError.illegalTransition(from: stateName(state), to: "advance")
        case .preparing:
            next = plan.phase(kind: .settleReset, blockIndex: 0)
        case .block(let block, .settleReset, _):
            next = plan.phase(kind: .stationary, blockIndex: block)
        case .block(let block, .stationary, _):
            next = plan.phase(kind: .scriptedActivity, blockIndex: block)
        case .block(let block, .scriptedActivity, _):
            if block + 1 < BatteryTestRunPlan.blockCount {
                next = plan.phase(kind: .settleReset, blockIndex: block + 1)
            } else {
                next = plan.phases.first { $0.kind == .finalize }
            }
        case .block(_, let other, _):
            throw BatteryTestStateMachineError.illegalTransition(from: stateName(state), to: other.rawValue)
        case .finalizing:
            throw BatteryTestStateMachineError.illegalTransition(from: stateName(state), to: "advance")
        }
        guard let phase = next else { throw BatteryTestStateMachineError.missingSchedulePhase }
        currentPhase = phase
        switch phase.kind {
        case .prepare:
            state = .preparing
        case .settleReset, .stationary, .scriptedActivity:
            state = .block(blockIndex: phase.blockIndex ?? 0, subphase: phase.kind,
                           arm: phase.arm ?? .a)
        case .finalize:
            state = .finalizing
        }
        return phase
    }

    mutating func finish(_ status: BatteryTestRunStatus, at now: BatteryTestMonotonicNanoseconds) throws {
        if case .terminal = state { return }
        // A completed sample may never exceed the hard stop. Cancellation,
        // interruption, or invalidation after the hard-stop task fires still
        // needs a terminal transition so partial evidence is preserved.
        try validateTimestamp(now, enforceHardStop: status == .completed)
        currentPhase = nil
        state = .terminal(status)
    }

    func elapsedNanoseconds(at now: BatteryTestMonotonicNanoseconds) -> UInt64? {
        guard let startedAtNanoseconds, now >= startedAtNanoseconds else { return nil }
        return now - startedAtNanoseconds
    }
}

/// One deterministic scripted input. Coordinates are fixture coordinates only;
/// they are never user location history and are not serialized into reports.
struct BatteryTestScriptStep: Equatable, Sendable {
    let index: Int
    /// Offset from the start of a block's 12 second activity window.
    let offsetNanoseconds: UInt64
    let cameraCoordinate: [Double]
    let cameraMetersPerPoint: Double
    let locationCoordinate: [Double]
    let courseDegrees: Double
    let cursorCoordinate: [Double]
}

/// Versioned, deterministic Yosemite workload fixture. The geometry is a
/// synthetic in-coverage diagnostic line bundled in code; it is not copied
/// from or written to the packaged route catalog.
enum BatteryTestFixture {
    static let identifier = "yosemite-diagnostic-fixture"
    static let version = 2
    static let regionID = "yosemite-national-park"
    static let routeID = "fixture-yosemite-valley-line"
    static let routeName = "Battery Test Fixture Route"
    static let routeColor = "#CE5F32"
    static let initialCameraCoordinate: [Double] = [-119.600, 37.748]
    static let initialCameraMetersPerPoint = 10.0

    /// Synthetic line wholly inside the Yosemite pack coverage and conservative
    /// renderer inset. It is intentionally fixed so every arm performs the same work.
    static let routeCoordinates: [[Double]] = [
        [-119.620, 37.742],
        [-119.614, 37.7445],
        [-119.608, 37.7435],
        [-119.602, 37.7465],
        [-119.596, 37.7495],
        [-119.590, 37.751],
        [-119.584, 37.749],
        [-119.578, 37.752]
    ]

    static let routePointCoordinates: [[Double]] = [
        routeCoordinates[0],
        routeCoordinates[routeCoordinates.count / 2],
        routeCoordinates[routeCoordinates.count - 1]
    ]

    static let pins: [(id: String, icon: String, coordinate: [Double], name: String)] = [
        ("fixture-trailhead", "trailhead", routeCoordinates[0], "Fixture start"),
        ("fixture-viewpoint", "viewpoint", routeCoordinates[routeCoordinates.count - 1], "Fixture end")
    ]

    static let fixedLayers: [String: Bool] = [
        "labels": true,
        "relief": true,
        "contours": true,
        "vegetation": true,
        "water": true,
        "roads": true,
        "trails": true,
        "peaks": true,
        "facilities": true,
        "boundaries": true,
        "places": true
    ]

    /// Twenty-four deterministic composite actions per activity window: one
    /// every 0.5 seconds for 12 seconds. Moving the camera, marker, cursor,
    /// and course together keeps the workload compact and identical in A/B.
    static func scriptSteps() -> [BatteryTestScriptStep] {
        let count = 24
        return (0..<count).map { index in
            let fraction = Double(index) / Double(count - 1)
            let routeIndex = min(routeCoordinates.count - 2, Int(fraction * Double(routeCoordinates.count - 1)))
            let localFraction = fraction * Double(routeCoordinates.count - 1) - Double(routeIndex)
            let a = routeCoordinates[routeIndex]
            let b = routeCoordinates[routeIndex + 1]
            let location = [
                a[0] + (b[0] - a[0]) * localFraction,
                a[1] + (b[1] - a[1]) * localFraction
            ]
            // A small deterministic triangular camera sweep around the fixed center.
            let sweep = index < count / 2 ? fraction * 2 : (1 - fraction) * 2
            let camera = [
                initialCameraCoordinate[0] + (sweep - 0.5) * 0.006,
                initialCameraCoordinate[1] + sin(fraction * .pi * 2) * 0.0015
            ]
            let cursor = [
                location[0] + 0.00055 * cos(fraction * .pi * 4),
                location[1] + 0.00055 * sin(fraction * .pi * 4)
            ]
            let course = (index * 47) % 360
            return BatteryTestScriptStep(index: index,
                                         offsetNanoseconds: UInt64(index) * 500_000_000,
                                         cameraCoordinate: camera,
                                         cameraMetersPerPoint: initialCameraMetersPerPoint,
                                         locationCoordinate: location,
                                         courseDegrees: Double(course),
                                         cursorCoordinate: cursor)
        }
    }
}

/// Platform-neutral environment context. iOS-specific collectors fill these
/// values; keeping the model here lets persistence and smoke tests compile on
/// any host. Values are context only and are not power outcomes.
struct BatteryTestEnvironmentSnapshot: Equatable, Codable, Sendable {
    var monotonicNanoseconds: UInt64?
    var batteryState: String
    var batteryLevel: Double?
    var thermalState: String
    var lowPowerModeEnabled: Bool?
    var screenBrightness: Double?
    var foreground: Bool?
    var applicationState: String?

    init(monotonicNanoseconds: UInt64? = nil,
         batteryState: String = "unavailable",
         batteryLevel: Double? = nil,
         thermalState: String = "unavailable",
         lowPowerModeEnabled: Bool? = nil,
         screenBrightness: Double? = nil,
         foreground: Bool? = nil,
         applicationState: String? = nil) {
        self.monotonicNanoseconds = monotonicNanoseconds
        self.batteryState = batteryState
        self.batteryLevel = batteryLevel
        self.thermalState = thermalState
        self.lowPowerModeEnabled = lowPowerModeEnabled
        self.screenBrightness = screenBrightness
        self.foreground = foreground
        self.applicationState = applicationState
    }

    var isUnplugged: Bool { batteryState == "unplugged" }
    var isThermalNominal: Bool { thermalState == "nominal" }
}

enum BatteryTestEnvironmentEventKind: String, Codable, Sendable {
    case batteryState = "battery-state"
    case batteryLevel = "battery-level"
    case thermalState = "thermal-state"
    case brightness = "brightness"
    case lowPowerMode = "low-power-mode"
    case foreground = "foreground"
    case rendererMode = "renderer-mode"
}

struct BatteryTestEnvironmentEvent: Equatable, Codable, Sendable {
    var monotonicNanoseconds: UInt64
    var kind: BatteryTestEnvironmentEventKind
    var value: String
}

struct BatteryTestPreflightResult: Equatable, Sendable {
    var canStart: Bool
    var blockingIssues: [String]
    var warnings: [String]
}
