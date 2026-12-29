import Foundation

/// Standalone host smoke test for the platform-independent benchmark core.
/// It is intentionally outside XCTest so it can be compiled with swiftc before
/// the new files are added to the Xcode project:
///
/// swiftc -swift-version 5 -o /tmp/BatteryTestCoreSmoke \
///   TrailMap/BatteryTest/BatteryTestModel.swift \
///   TrailMap/BatteryTest/BatteryTestMetrics.swift \
///   TrailMap/BatteryTest/BatteryTestReport.swift \
///   TrailMap/BatteryTest/BatteryTestRunEngine.swift \
///   Tests/BatteryTestCoreSmoke.swift && /tmp/BatteryTestCoreSmoke

private func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        throw NSError(domain: "BatteryTestCoreSmoke", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

private final class ManualClock: @unchecked Sendable {
    private struct Sleeper {
        let deadline: UInt64
        let continuation: CheckedContinuation<Void, Error>
    }

    private let lock = NSLock()
    private var current: UInt64 = 0
    private var sleepers: [UUID: Sleeper] = [:]

    var now: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func sleep(_ nanoseconds: UInt64) async throws {
        if nanoseconds == 0 { return }
        let id = UUID()
        let deadline = now + nanoseconds
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if deadline <= current {
                    lock.unlock()
                    continuation.resume()
                } else {
                    sleepers[id] = Sleeper(deadline: deadline, continuation: continuation)
                    lock.unlock()
                }
            }
        } onCancel: {
            lock.lock()
            let sleeper = sleepers.removeValue(forKey: id)
            lock.unlock()
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    func advance(by nanoseconds: UInt64) {
        lock.lock()
        current += nanoseconds
        let due = sleepers.filter { $0.value.deadline <= current }
        for key in due.keys { sleepers.removeValue(forKey: key) }
        lock.unlock()
        for sleeper in due.values { sleeper.continuation.resume() }
    }
}

@MainActor
private final class SmokeDriver: BatteryTestRunDriver {
    var prepareCount = 0
    var appliedArms: [BatteryTestArm] = []
    var resetCount = 0
    var performedSteps: [Int] = []
    var finalizeCount = 0
    var teardownCount = 0
    var manualClock: ManualClock?

    init(manualClock: ManualClock? = nil) {
        self.manualClock = manualClock
    }

    func prepareBatteryTest(plan: BatteryTestRunPlan) async throws {
        prepareCount += 1
        if let manualClock {
            try await manualClock.sleep(200_000_000_000)
        }
    }

    func applyBatteryTestArm(_ arm: BatteryTestArm, treatment: BatteryTestTreatmentSwitch) async throws {
        appliedArms.append(arm)
    }

    func resetBatteryTestBlock(blockIndex: Int, arm: BatteryTestArm) async throws {
        resetCount += 1
    }

    func performBatteryTestStep(_ step: BatteryTestScriptStep, blockIndex: Int, arm: BatteryTestArm) async throws {
        performedSteps.append(blockIndex * 100 + step.index)
    }

    func finalizeBatteryTest() async throws {
        finalizeCount += 1
    }
    func teardownBatteryTest() async { teardownCount += 1 }
}

private func makeReport(reportID: UUID, createdAt: Date, phases: [BatteryTestPhaseReport]) -> BatteryTestReport {
    let experiment = BatteryTestExperiment.controlAA
    return BatteryTestReport(
        schemaVersion: BatteryTestSchema.reportVersion,
        reportID: reportID,
        createdAt: createdAt,
        experiment: experiment,
        workloadID: BatteryTestFixture.identifier,
        workloadVersion: BatteryTestFixture.version,
        instrumentationVersion: BatteryTestSchema.instrumentationVersion,
        blockOrder: .abba,
        blockArms: [.a, .a, .a, .a],
        build: BatteryTestBuildContext(appVersion: "smoke", appBuild: "1", osVersion: "host", deviceModel: "host", instrumentedSystemVersion: 1),
        renderer: BatteryTestRendererReportContext(backendID: "smoke", requestedMode: .flat, finalMode: "flat", fallbackOccurred: false,
                                                   packRegionID: BatteryTestFixture.regionID, packRevision: "smoke-pack",
                                                   treatmentControllerID: nil, treatmentRestoreVerified: true,
                                                   exposesSourceCounters: false, exposesBridgeCounters: false,
                                                   exposesIdleCallbackCounters: false, exposesLocalReadCounters: false,
                                                   exposesMarkerLatency: false, instrumentationVersion: 1),
        status: .completed,
        validity: .valid,
        terminationReason: nil,
        invalidationReasons: [],
        durationNanoseconds: BatteryTestRunPlan.targetNanoseconds,
        targetDurationNanoseconds: BatteryTestRunPlan.targetNanoseconds,
        hardStopNanoseconds: BatteryTestRunPlan.hardStopNanoseconds,
        environmentStart: BatteryTestEnvironmentSnapshot(),
        environmentEnd: nil,
        environmentEvents: [],
        phases: phases,
        result: BatteryTestResultInterpreter.interpret(experiment: experiment, status: .completed, validity: .valid, phases: phases),
        notes: ["smoke"]
    )
}

@main
struct BatteryTestCoreSmoke {
    static func main() async throws {
        try await scheduleAndStateMachineChecks()
        try await fullRunCheck()
        try await cancellationCheck()
        try await hardStopCheck()
        try await persistenceCheck()
        print("BatteryTestCoreSmoke: PASS")
    }

    static func scheduleAndStateMachineChecks() async throws {
        let controlPlan = BatteryTestRunPlan(experiment: .controlAA, blockOrder: .abba, mapMode: .flat)
        try require(controlPlan.arms == [.a, .a, .a, .a], "control must be A/A/A/A")
        try require(controlPlan.phases.count == 14, "schedule should contain prepare, 12 block phases, and finalize")
        try require(controlPlan.phases.last?.endOffsetNanoseconds == BatteryTestRunPlan.targetNanoseconds,
                    "schedule should end at the 112 second target")

        let treatmentPlan = BatteryTestRunPlan(experiment: .skipUnchangedOverlayUpdates, blockOrder: .baab, mapMode: .terrain3D)
        try require(treatmentPlan.arms == [.b, .a, .a, .b], "BAAB order mismatch")
        try require(treatmentPlan.blockOrder.alternate == .abba, "block order should alternate")

        var machine = BatteryTestRunStateMachine(plan: controlPlan)
        _ = try machine.start(at: 100)
        var phase = try machine.advance(at: 101)
        try require(phase.kind == .settleReset && phase.blockIndex == 0, "first advance should enter block settle")
        phase = try machine.advance(at: 102)
        try require(phase.kind == .stationary, "second advance should enter stationary")
        try machine.finish(.cancelled, at: 103)
        try require(machine.state == .terminal(.cancelled), "state machine should finish terminally")

        let steps = BatteryTestFixture.scriptSteps()
        try require(steps.count == 24, "each scripted activity window should have 24 steps")
        try require(steps.last?.offsetNanoseconds == 11_500_000_000, "last scripted step should be at 11.5 seconds")
        try require(BatteryTestFixture.routeCoordinates.allSatisfy { $0.count == 2 }, "fixture route coordinates malformed")

        let metrics = BatteryTestMetricsRecorder()
        try require(metrics.snapshot().rendererIdleCallbacks == nil, "unwired idle counter must be nil")
        metrics.markRendererCounterAvailability(source: false, bridge: false, idleCallbacks: true, localReads: false)
        try require(metrics.snapshot().rendererIdleCallbacks == 0, "attached idle counter must distinguish true zero")
        try require(metrics.snapshot().rendererSourceWrites == nil, "unattached source counter must remain nil")

        let instrumented = BatteryTestMetricsRecorder()
        instrumented.markRendererCounterAvailability(source: true, bridge: true, idleCallbacks: true, localReads: true)
        instrumented.recordRendererSourceWrite(staticBytes: 100, transientBytes: nil)
        instrumented.recordRendererSourceWrite(staticBytes: nil, transientBytes: 23)
        instrumented.recordRendererSourceWrite(staticBytes: 7, transientBytes: nil)
        instrumented.recordRendererBridgeMessage(bytes: 41)
        instrumented.recordRendererBridgeMessage(bytes: 9)
        instrumented.recordRendererIdleCallback()
        instrumented.recordRendererLocalRead(bytes: 512)
        let instrumentedSnapshot = instrumented.snapshot()
        try require(instrumentedSnapshot.rendererSourceWrites == 3, "source writes must count each write event exactly")
        try require(instrumentedSnapshot.rendererStaticSourceWrites == 2 &&
                    instrumentedSnapshot.rendererTransientSourceWrites == 1,
                    "static and transient source-write families must remain distinct")
        try require(instrumentedSnapshot.rendererGeoJSONBytes == 130, "GeoJSON source-write bytes must be exact")
        try require(instrumentedSnapshot.rendererBridgeMessages == 2 && instrumentedSnapshot.rendererBridgeBytes == 50,
                    "bridge message and byte counters must include every counted message exactly")
        try require(instrumentedSnapshot.rendererIdleCallbacks == 1,
                    "idle callback instrumentation must record reconcile invocations")
        try require(instrumentedSnapshot.rendererLocalReads == 1 && instrumentedSnapshot.rendererLocalReadBytes == 512,
                    "local archive read and byte counters must be exact")

        metrics.recordMarkerLatency(milliseconds: 10)
        let firstLatencyMarker = metrics.snapshot()
        metrics.recordMarkerLatency(milliseconds: 20)
        let secondLatencyMarker = metrics.snapshot()
        let latencyDelta = firstLatencyMarker.delta(to: secondLatencyMarker)
        try require(latencyDelta.markerLatency?.count == 1 && latencyDelta.markerLatency?.meanMilliseconds == 20,
                    "marker latency phase delta should contain only samples in the window")
        let encodedCounters = try JSONEncoder().encode(latencyDelta)
        let encodedObject = try JSONSerialization.jsonObject(with: encodedCounters) as? [String: Any]
        try require(encodedObject?["markerLatencyMilliseconds"] == nil,
                    "raw marker latency arrays should not be exported in reports")
        print("schedule/state-machine checks: PASS")
    }

    static func fullRunCheck() async throws {
        let manual = ManualClock()
        let clock = BatteryTestClock(nowNanoseconds: { manual.now }, sleepNanoseconds: { delay in
            // Match the phone's delayed stationary wakeups. Neither the next
            // script nor its measured window may be shortened to catch up.
            let jitter: UInt64 = delay >= 7_900_000_000 && (12_000_000_000...14_000_000_000).contains(manual.now)
                ? 400_000_000 : 0
            try await manual.sleep(delay + jitter)
        })
        let driver = await SmokeDriver()
        let engine = await BatteryTestRunEngine(driver: driver, clock: clock)
        let plan = BatteryTestRunPlan(experiment: .controlAA, blockOrder: .abba, mapMode: .flat)
        let task = Task { @MainActor in await engine.run(plan: plan) }

        // Advance in small simulated increments while yielding so each
        // monotonic continuation can re-enter the state machine.
        // Two extra seconds cover the small real scheduling delay before the
        // engine records its monotonic runStart; they remain below hard-stop.
        for _ in 0..<Int((BatteryTestRunPlan.targetNanoseconds + 2_000_000_000) / 50_000_000) {
            manual.advance(by: 50_000_000)
            for _ in 0..<3 { try? await Task.sleep(nanoseconds: 100_000) }
        }
        let execution = await task.value
        try require(execution.status == .completed, "control run should complete, got \(execution.status)")
        try require(execution.phases.count == 14, "completed run should preserve all phase windows")
        try require(execution.phases[2].window.durationNanoseconds >= 8_400_000_000,
                    "first stationary phase should record the delayed wakeup")
        try require(execution.phases[3].window.durationNanoseconds >= BatteryTestRunPlan.scriptedNanoseconds,
                    "a late stationary wakeup must not shorten the scripted phase")
        let prepareCount = await driver.prepareCount
        let finalizeCount = await driver.finalizeCount
        let appliedArms = await driver.appliedArms
        let resetCount = await driver.resetCount
        let performedCount = await driver.performedSteps.count
        let teardownCount = await driver.teardownCount
        try require(prepareCount == 1 && finalizeCount == 1, "prepare/finalize driver calls mismatch")
        try require(appliedArms == [.a, .a, .a, .a], "control arm application mismatch")
        try require(resetCount == 4, "four reset calls expected")
        try require(performedCount == 96, "96 scripted steps expected across four blocks")
        try require(teardownCount == 1, "driver teardown must run exactly once")
        let recorder = await engine.metricsRecorder
        let snapshot = recorder.snapshot()
        try require(snapshot.scriptedActionsExpected == 96 && snapshot.scriptedActionsObserved == 96,
                    "scripted action counters mismatch")
        try require(snapshot.rendererSourceWrites == nil, "unwired renderer counters must remain nil, not zero")
        print("full fixed-window control run: PASS")
    }

    static func cancellationCheck() async throws {
        let manual = ManualClock()
        let clock = BatteryTestClock(nowNanoseconds: { manual.now }, sleepNanoseconds: { try await manual.sleep($0) })
        let driver = await SmokeDriver()
        let engine = await BatteryTestRunEngine(driver: driver, clock: clock)
        let plan = BatteryTestRunPlan(experiment: .controlAA, blockOrder: .abba, mapMode: .flat)
        let task = Task { @MainActor in await engine.run(plan: plan) }
        for _ in 0..<4 { try? await Task.sleep(nanoseconds: 100_000) }
        await engine.cancel()
        manual.advance(by: 1_000_000_000)
        for _ in 0..<3 { try? await Task.sleep(nanoseconds: 100_000) }
        let execution = await task.value
        try require(execution.status == .cancelled, "cancelled run status mismatch")
        try require(execution.terminationReason == .userCancelled, "cancel reason mismatch")
        let teardownCount = await driver.teardownCount
        try require(teardownCount == 1, "cancelled run must still tear down")
        try require(!execution.phases.isEmpty, "cancelled run should preserve partial phase evidence")
        print("cancellation/teardown check: PASS")
    }

    static func hardStopCheck() async throws {
        let manual = ManualClock()
        let clock = BatteryTestClock(nowNanoseconds: { manual.now }, sleepNanoseconds: { try await manual.sleep($0) })
        let driver = await SmokeDriver(manualClock: manual)
        let engine = await BatteryTestRunEngine(driver: driver, clock: clock)
        let plan = BatteryTestRunPlan(experiment: .controlAA, blockOrder: .abba, mapMode: .flat)
        let task = Task { @MainActor in await engine.run(plan: plan) }
        for _ in 0..<Int(118_000_000_000 / 500_000_000) {
            manual.advance(by: 500_000_000)
            try? await Task.sleep(nanoseconds: 100_000)
        }
        let execution = await task.value
        try require(execution.status == .invalid, "hard-stop run should be invalid")
        try require(execution.terminationReason == .hardStopExceeded, "hard-stop reason mismatch")
        let teardownCount = await driver.teardownCount
        try require(teardownCount == 1, "hard-stop run must still tear down")
        print("hard-stop cancellation check: PASS")
    }

    static func persistenceCheck() async throws {
        let temporary = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("battery-test-smoke-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let store = BatteryTestReportStore(directoryURL: temporary)
        var firstURL: URL?
        for index in 0..<BatteryTestReportStore.maximumReports + 1 {
            let report = makeReport(reportID: UUID(), createdAt: Date().addingTimeInterval(Double(index)), phases: [])
            let url = try store.save(report)
            if index == 0 { firstURL = url }
        }
        let loaded = try store.loadReports()
        try require(loaded.count == BatteryTestReportStore.maximumReports, "ring buffer should retain exactly 20 reports")
        if let firstURL {
            try require(!FileManager.default.fileExists(atPath: firstURL.path), "oldest report should have been pruned")
            let values = try temporary.resourceValues(forKeys: [.isExcludedFromBackupKey])
            try require(values.isExcludedFromBackup == true, "report directory must be excluded from backup")
        }
        if let report = loaded.first, let url = store.url(for: report.reportID) {
            let values = try url.resourceValues(forKeys: [.isExcludedFromBackupKey])
            try require(values.isExcludedFromBackup == true, "report file must be excluded from backup")
        } else {
            try require(false, "saved report URL lookup failed")
        }
        try store.clearHistory()
        let remaining = try store.loadReports()
        try require(remaining.isEmpty, "clear history should remove reports")
        print("atomic persistence/ring-buffer check: PASS")
    }
}
