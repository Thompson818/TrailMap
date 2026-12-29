import Foundation

struct BatteryTestClock: Sendable {
    var nowNanoseconds: @Sendable () -> UInt64
    var sleepNanoseconds: @Sendable (UInt64) async throws -> Void

    static let continuous = BatteryTestClock(
        nowNanoseconds: { DispatchTime.now().uptimeNanoseconds },
        sleepNanoseconds: { nanoseconds in
            if nanoseconds > 0 {
                try await ContinuousClock().sleep(for: .nanoseconds(Int64(clamping: nanoseconds)), tolerance: .zero)
            }
        }
    )
}

struct BatteryTestRunFailure: Error, Equatable, Sendable {
    var status: BatteryTestRunStatus
    var reason: BatteryTestTerminationReason
    var message: String

    static func invalid(_ reason: BatteryTestTerminationReason, _ message: String) -> BatteryTestRunFailure {
        BatteryTestRunFailure(status: .invalid, reason: reason, message: message)
    }

    static func interrupted(_ reason: BatteryTestTerminationReason, _ message: String) -> BatteryTestRunFailure {
        BatteryTestRunFailure(status: .interrupted, reason: reason, message: message)
    }
}

/// Production renderer/workload seam used by the timing engine. Implementations
/// must apply treatment switches only at block boundaries, keep all switches
/// session-scoped, and restore reference behavior in `teardownBatteryTest`.
@MainActor
protocol BatteryTestRunDriver: AnyObject {
    func prepareBatteryTest(plan: BatteryTestRunPlan) async throws
    func applyBatteryTestArm(_ arm: BatteryTestArm, treatment: BatteryTestTreatmentSwitch) async throws
    func resetBatteryTestBlock(blockIndex: Int, arm: BatteryTestArm) async throws
    func performBatteryTestStep(_ step: BatteryTestScriptStep, blockIndex: Int, arm: BatteryTestArm) async throws
    func finalizeBatteryTest() async throws
    func teardownBatteryTest() async
}

struct BatteryTestRunProgress: Equatable, Sendable {
    var state: BatteryTestRunState
    var phaseName: String
    var blockIndex: Int?
    var arm: BatteryTestArm?
    var elapsedNanoseconds: UInt64
    var targetNanoseconds: UInt64
    var scriptedActionsObserved: UInt64
    var scriptedActionsExpected: UInt64

    var fractionCompleted: Double {
        guard targetNanoseconds > 0 else { return 0 }
        return min(1, Double(elapsedNanoseconds) / Double(targetNanoseconds))
    }
}

struct BatteryTestRunPhaseExecution: Equatable, Sendable {
    var phase: BatteryTestSchedulePhase
    var window: BatteryTestMetricWindow
}

struct BatteryTestRunExecution: Equatable, Sendable {
    var plan: BatteryTestRunPlan
    var status: BatteryTestRunStatus
    var terminationReason: BatteryTestTerminationReason?
    var invalidationReasons: [BatteryTestTerminationReason]
    var failureMessage: String?
    var startedAtNanoseconds: UInt64
    var endedAtNanoseconds: UInt64
    var phases: [BatteryTestRunPhaseExecution]

    var durationNanoseconds: UInt64 {
        endedAtNanoseconds >= startedAtNanoseconds ? endedAtNanoseconds - startedAtNanoseconds : 0
    }
}

/// Fixed-workload benchmark runner. The engine uses one monotonic clock,
/// rejects excessive window overruns, and cooperatively cancels
/// on lifecycle or hard-stop invalidation. Swift concurrency cannot forcefully
/// unwind a driver that ignores cancellation; production drivers are required
/// to keep operations short and cancellation-aware.
@MainActor
final class BatteryTestRunEngine {
    private struct TerminalRequest: Equatable {
        var status: BatteryTestRunStatus
        var reason: BatteryTestTerminationReason
    }

    private let driver: BatteryTestRunDriver
    private let clock: BatteryTestClock
    private let recorder: BatteryTestMetricsRecorder
    private let progressHandler: ((BatteryTestRunProgress) -> Void)?

    private var worker: Task<Void, Never>?
    private var hardStopTask: Task<Void, Never>?
    private var completion: (BatteryTestRunExecution)?
    private var terminalRequest: TerminalRequest?
    private var invalidationReasons: [BatteryTestTerminationReason] = []
    private var activePhase: (phase: BatteryTestSchedulePhase, start: BatteryTestMetricMarker)?
    private var phaseExecutions: [BatteryTestRunPhaseExecution] = []
    private var runStart: UInt64 = 0
    private var scheduleStart: UInt64 = 0

    init(driver: BatteryTestRunDriver,
         clock: BatteryTestClock = .continuous,
         recorder: BatteryTestMetricsRecorder = BatteryTestMetricsRecorder(),
         progressHandler: ((BatteryTestRunProgress) -> Void)? = nil) {
        self.driver = driver
        self.clock = clock
        self.recorder = recorder
        self.progressHandler = progressHandler
    }

    var metricsRecorder: BatteryTestMetricsRecorder { recorder }

    /// Runs exactly one test. The engine is single-use by design so counters,
    /// invalidation state, and treatment restoration cannot leak into a later run.
    func run(plan: BatteryTestRunPlan) async -> BatteryTestRunExecution {
        precondition(worker == nil, "BatteryTestRunEngine is single-use")
        let task = Task<Void, Never> { @MainActor in
            self.completion = await self.execute(plan: plan)
        }
        worker = task
        hardStopTask = Task<Void, Never> { @MainActor [clock] in
            do { try await clock.sleepNanoseconds(BatteryTestRunPlan.hardStopNanoseconds) } catch { return }
            guard !Task.isCancelled else { return }
            self.invalidate(.hardStopExceeded)
        }
        await task.value
        hardStopTask?.cancel()
        hardStopTask = nil
        worker = nil
        guard let completion else {
            // This should be unreachable because the worker always records an
            // execution, including cancellation before the first phase.
            let now = clock.nowNanoseconds()
            return BatteryTestRunExecution(plan: plan, status: .invalid,
                                           terminationReason: .internalError,
                                           invalidationReasons: [.internalError],
                                           failureMessage: "Runner ended without an execution record",
                                           startedAtNanoseconds: now, endedAtNanoseconds: now, phases: [])
        }
        return completion
    }

    func cancel() {
        requestTerminal(status: .cancelled, reason: .userCancelled)
    }

    func invalidate(_ reason: BatteryTestTerminationReason) {
        requestTerminal(status: .invalid, reason: reason)
    }

    func interrupt(_ reason: BatteryTestTerminationReason) {
        requestTerminal(status: .interrupted, reason: reason)
    }

    private func requestTerminal(status: BatteryTestRunStatus, reason: BatteryTestTerminationReason) {
        guard worker != nil else { return }
        if terminalRequest == nil {
            terminalRequest = TerminalRequest(status: status, reason: reason)
        }
        if !invalidationReasons.contains(reason) { invalidationReasons.append(reason) }
        worker?.cancel()
    }

    private func execute(plan: BatteryTestRunPlan) async -> BatteryTestRunExecution {
        var machine = BatteryTestRunStateMachine(plan: plan)
        var status = BatteryTestRunStatus.invalid
        var reason: BatteryTestTerminationReason? = .internalError
        var failureMessage: String?
        runStart = clock.nowNanoseconds()
        scheduleStart = runStart

        do {
            let prepare = try machine.start(at: runStart)
            try beginPhase(prepare, at: runStart, machine: machine)
            try await driver.prepareBatteryTest(plan: plan)
            try throwIfTerminalRequested()
            if clock.nowNanoseconds() > runStart + prepare.endOffsetNanoseconds + BatteryTestRunPlan.boundaryToleranceNanoseconds {
                throw BatteryTestRunFailure.invalid(.preparationTimedOut,
                                                    "Preparation exceeded the 8 second budget")
            }
            try await sleepUntil(runStart: runStart, offset: prepare.endOffsetNanoseconds)
            try endActivePhase(at: clock.nowNanoseconds())

            // Rebase the remaining schedule to the actual preparation end.
            // WebKit load and the 3D transition have real-device variance, so
            // anchoring the first block to the original run start consumed the
            // boundary tolerance before any measurement began. Preparation is
            // setup, not a measured arm: block-internal timing, which the A/B
            // comparison depends on, is unchanged by this shift.
            let prepareEndedAt = clock.nowNanoseconds()
            scheduleStart = prepareEndedAt - prepare.endOffsetNanoseconds

            for block in 0..<BatteryTestRunPlan.blockCount {
                let arm = plan.arms[block]
                try advanceAndBegin(at: clock.nowNanoseconds(), machine: &machine) // settle/reset
                try await driver.applyBatteryTestArm(arm, treatment: plan.experiment.treatment)
                try throwIfTerminalRequested()
                try await driver.resetBatteryTestBlock(blockIndex: block, arm: arm)
                try throwIfTerminalRequested()
                try await finishMeasuredPhase()

                try advanceAndBegin(at: clock.nowNanoseconds(), machine: &machine) // stationary
                try await finishMeasuredPhase()

                let scripted = try advanceAndBegin(at: clock.nowNanoseconds(), machine: &machine) // scripted activity
                // Freeze action deadlines at this phase's start; a late
                // action never shifts the remaining activity.
                let scriptedStart = scheduleStart + scripted.startOffsetNanoseconds
                for step in BatteryTestFixture.scriptSteps() {
                    recorder.recordScriptedAction(expected: true, observed: false)
                    try await sleepUntilAbsolute(deadline: scriptedStart + step.offsetNanoseconds, hardStopStart: runStart)
                    let now = clock.nowNanoseconds()
                    let deadline = scriptedStart + step.offsetNanoseconds
                    if now > deadline + 250_000_000 {
                        throw BatteryTestRunFailure.invalid(.workloadIncomplete,
                                                            "Scripted action \(step.index) in block \(block) was more than 250 ms late")
                    }
                    try await driver.performBatteryTestStep(step, blockIndex: block, arm: arm)
                    recorder.recordScriptedAction(expected: false, observed: true)
                    publishProgress(machine: machine)
                }
                try await finishMeasuredPhase()
            }

            let finalize = try advanceAndBegin(at: clock.nowNanoseconds(), machine: &machine)
            try await driver.finalizeBatteryTest()
            try throwIfTerminalRequested()
            let finalizeCompletedAt = clock.nowNanoseconds()
            if finalizeCompletedAt > scheduleStart + finalize.endOffsetNanoseconds + BatteryTestRunPlan.boundaryToleranceNanoseconds {
                throw BatteryTestRunFailure.invalid(.finalizationTimedOut,
                                                    "Finalization exceeded the 8 second budget")
            }
            try await sleepUntil(runStart: scheduleStart, offset: finalize.endOffsetNanoseconds)
            try endActivePhase(at: clock.nowNanoseconds())
            try throwIfTerminalRequested()

            let snapshot = recorder.snapshot()
            if snapshot.scriptedActionsObserved != snapshot.scriptedActionsExpected {
                throw BatteryTestRunFailure.invalid(.workloadIncomplete,
                                                    "Observed \(snapshot.scriptedActionsObserved) of \(snapshot.scriptedActionsExpected) scripted actions")
            }
            status = .completed
            reason = nil
        } catch let failure as BatteryTestRunFailure {
            status = failure.status
            reason = failure.reason
            failureMessage = failure.message
            if !invalidationReasons.contains(failure.reason) { invalidationReasons.append(failure.reason) }
        } catch is CancellationError {
            let request = terminalRequest ?? TerminalRequest(status: .cancelled, reason: .parentTaskCancelled)
            status = request.status
            reason = request.reason
            if !invalidationReasons.contains(request.reason) { invalidationReasons.append(request.reason) }
        } catch BatteryTestStateMachineError.hardStopExceeded {
            status = .invalid
            reason = .hardStopExceeded
            failureMessage = "The 115 second hard stop was exceeded"
            if !invalidationReasons.contains(.hardStopExceeded) { invalidationReasons.append(.hardStopExceeded) }
        } catch {
            let request = terminalRequest ?? TerminalRequest(status: .invalid, reason: .internalError)
            status = request.status
            reason = request.reason
            failureMessage = error.localizedDescription
            if !invalidationReasons.contains(request.reason) { invalidationReasons.append(request.reason) }
        }

        // Preserve partial evidence for cancellation/interruption, then restore
        // session-scoped treatment state before emitting the terminal record.
        let endNow = clock.nowNanoseconds()
        try? endActivePhase(at: endNow)
        await driver.teardownBatteryTest()
        let terminalNow = clock.nowNanoseconds()
        try? machine.finish(status, at: terminalNow)
        publishProgress(machine: machine)
        return BatteryTestRunExecution(plan: plan,
                                       status: status,
                                       terminationReason: reason,
                                       invalidationReasons: invalidationReasons,
                                       failureMessage: failureMessage,
                                       startedAtNanoseconds: runStart,
                                       endedAtNanoseconds: terminalNow,
                                       phases: phaseExecutions)
    }

    private func beginPhase(_ phase: BatteryTestSchedulePhase, at now: UInt64,
                            machine: BatteryTestRunStateMachine) throws {
        activePhase = (phase, .capture(recorder: recorder, monotonicNanoseconds: now))
        publishProgress(machine: machine)
    }

    private func endActivePhase(at now: UInt64) throws {
        guard let activePhase else { return }
        let end = BatteryTestMetricMarker.capture(recorder: recorder, monotonicNanoseconds: now)
        phaseExecutions.append(BatteryTestRunPhaseExecution(phase: activePhase.phase,
                                                            window: BatteryTestMetricWindow(start: activePhase.start, end: end)))
        self.activePhase = nil
    }

    @discardableResult
    private func advanceAndBegin(at now: UInt64, machine: inout BatteryTestRunStateMachine) throws -> BatteryTestSchedulePhase {
        let phase = try machine.advance(at: now)
        if now > scheduleStart + phase.startOffsetNanoseconds + BatteryTestRunPlan.boundaryToleranceNanoseconds {
            throw BatteryTestRunFailure.invalid(.workloadIncomplete,
                                                "Phase \(phase.kind.rawValue) started too late to preserve the fixed workload")
        }
        scheduleStart = now - phase.startOffsetNanoseconds
        try beginPhase(phase, at: now, machine: machine)
        return phase
    }

    private func throwIfTerminalRequested() throws {
        if terminalRequest != nil { throw CancellationError() }
    }

    private func finishMeasuredPhase() async throws {
        guard let phase = activePhase?.phase else { return }
        let deadline = scheduleStart + phase.endOffsetNanoseconds
        try await sleepUntilAbsolute(deadline: deadline, hardStopStart: runStart)
        let now = clock.nowNanoseconds()
        guard now <= deadline + BatteryTestRunPlan.measuredEndToleranceNanoseconds else {
            throw BatteryTestRunFailure.invalid(.workloadIncomplete,
                                                "Phase \(phase.kind.rawValue) exceeded its measured duration")
        }
        try endActivePhase(at: now)
        // Carry bounded wake-up jitter forward, without shortening the next sample.
        scheduleStart = now - phase.endOffsetNanoseconds
    }

    private func sleepUntil(runStart: UInt64, offset: UInt64) async throws {
        try await sleepUntilAbsolute(deadline: runStart + offset, hardStopStart: self.runStart)
    }

    private func sleepUntilAbsolute(deadline: UInt64, hardStopStart: UInt64) async throws {
        while true {
            let now = clock.nowNanoseconds()
            if now >= deadline { break }
            try await clock.sleepNanoseconds(deadline - now)
            // Manual clocks used in smoke tests may wake early; loop rather
            // than extending the phase beyond its fixed absolute deadline.
            if Task.isCancelled { throw CancellationError() }
        }
        let now = clock.nowNanoseconds()
        if now - hardStopStart > BatteryTestRunPlan.hardStopNanoseconds {
            throw BatteryTestStateMachineError.hardStopExceeded
        }
    }

    private func publishProgress(machine: BatteryTestRunStateMachine) {
        let now = clock.nowNanoseconds()
        let elapsed = machine.elapsedNanoseconds(at: now) ?? 0
        let phase = activePhase?.phase
        let snapshot = recorder.snapshot()
        progressHandler?(BatteryTestRunProgress(state: machine.state,
                                                phaseName: phase?.displayName ?? "Finished",
                                                blockIndex: phase?.blockIndex,
                                                arm: phase?.arm,
                                                elapsedNanoseconds: min(elapsed, BatteryTestRunPlan.targetNanoseconds),
                                                targetNanoseconds: BatteryTestRunPlan.targetNanoseconds,
                                                scriptedActionsObserved: snapshot.scriptedActionsObserved,
                                                scriptedActionsExpected: snapshot.scriptedActionsExpected))
    }
}
