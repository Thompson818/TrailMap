import Foundation

#if canImport(UIKit) && canImport(SwiftUI)
import SwiftUI
import UIKit

/// Coordinator-facing view model. It owns only diagnostic session state and
/// never references `MapLibrary`, user routes, remembered viewports, layer
/// preferences, or the live location manager.
@MainActor
final class BatteryTestDiagnosticsViewModel: ObservableObject {
    @Published private(set) var selectedExperiment: BatteryTestExperiment = .controlAA
    @Published var selectedMapMode: BatteryTestMapMode = .flat
    @Published private(set) var blockOrder: BatteryTestBlockOrder = .abba
    @Published private(set) var preflight = BatteryTestPreflightResult(canStart: false, blockingIssues: [], warnings: [])
    @Published private(set) var isRunning = false
    @Published private(set) var progress: BatteryTestRunProgress?
    @Published private(set) var reports: [BatteryTestReport] = []
    @Published private(set) var reportURLs: [UUID: URL] = [:]
    @Published private(set) var latestReport: BatteryTestReport?
    @Published private(set) var notice: String?
    @Published private(set) var persistenceError: String?
    @Published private(set) var activeAdapter: NavigationTerrainBatteryTestAdapter?
    @Published private(set) var activeRunID: UUID?
    @Published private(set) var suiteIndex: Int?

    var isSuiteRunning: Bool { suiteIndex != nil }

    let experiments = BatteryTestExperiment.all
    private let reportStore: BatteryTestReportStore
    private let treatmentController: (any BatteryTestTreatmentController)?
    private let environmentMonitor = BatteryTestEnvironmentMonitor()
    private let idleTimer = BatteryTestIdleTimerController()

    private var activeEngine: BatteryTestRunEngine?
    private var runTask: Task<Void, Never>?
    private var environmentBaseline: BatteryTestEnvironmentSnapshot?
    private var environmentEvents: [BatteryTestEnvironmentEvent] = []
    private var rendererFallbackOccurred = false
    private var suiteResults: [BatteryTestReport] = []

    init(reportStore: BatteryTestReportStore = .applicationSupportStore(),
         treatmentController: (any BatteryTestTreatmentController)? = nil) {
        self.reportStore = reportStore
        self.treatmentController = treatmentController ?? NavigationTerrainTreatmentController()
        environmentMonitor.onEvent = { [weak self] event, snapshot in
            Task { @MainActor [weak self] in
                self?.handleEnvironmentEvent(event, snapshot: snapshot)
            }
        }
    }

    func appear() {
        environmentMonitor.start()
        refreshPreflight()
        reloadReports()
    }

    func disappear() {
        if isRunning || isSuiteRunning { stopRun() }
        idleTimer.restore()
        environmentMonitor.stop()
    }

    func refreshPreflight() {
        preflight = environmentMonitor.preflight()
        if BatteryTestPackResolver.yosemiteTerrainPack() == nil,
           !preflight.blockingIssues.contains("The bundled Yosemite test map is unavailable.") {
            preflight.blockingIssues.append("The bundled Yosemite test map is unavailable.")
            preflight.canStart = false
        }
    }

    func supports(_ experiment: BatteryTestExperiment) -> Bool {
        experiment.isControl || treatmentController?.capabilities.supportedTreatments.contains(experiment.treatment) == true
    }

    func supportMessage(for experiment: BatteryTestExperiment) -> String? {
        guard !supports(experiment) else { return nil }
        return "This build does not include the renderer switch and counters needed for this comparison. It cannot be run as a real treatment yet."
    }

    func startSuite() {
        guard !isSuiteRunning, !isRunning else { return }
        refreshPreflight()
        guard preflight.canStart, experiments.allSatisfy({ supports($0) }) else { return }
        suiteResults = []
        startSuiteTest(0)
    }

    private func startSuiteTest(_ index: Int) {
        suiteIndex = index
        selectedExperiment = experiments[index]
        startRun()
        if !isRunning {
            suiteIndex = nil
            notice = "Suite stopped: a test could not start."
        }
    }

    private func startRun() {
        guard !isRunning else { return }
        refreshPreflight()
        guard preflight.canStart else { return }
        guard supports(selectedExperiment) else {
            notice = supportMessage(for: selectedExperiment)
            return
        }

        notice = nil
        persistenceError = nil
        environmentEvents = []
        rendererFallbackOccurred = false
        environmentBaseline = environmentMonitor.refreshSnapshot()
        idleTimer.engage()

        let runID = UUID()
        let adapter = NavigationTerrainBatteryTestAdapter(treatmentController: treatmentController)
        adapter.onEvent = { [weak self] event in
            Task { @MainActor [weak self] in
                guard self?.activeRunID == runID else { return }
                self?.handleRendererEvent(event)
            }
        }
        activeAdapter = adapter
        activeRunID = runID
        let engine = BatteryTestRunEngine(driver: adapter,
                                          recorder: adapter.metricsRecorder,
                                          progressHandler: { [weak self] progress in
            Task { @MainActor [weak self] in
                guard self?.activeRunID == runID else { return }
                self?.progress = progress
            }
        })
        activeEngine = engine
        isRunning = true
        progress = nil

        let plan = BatteryTestRunPlan(experiment: selectedExperiment,
                                      blockOrder: blockOrder,
                                      mapMode: selectedMapMode)
        // Keep the terminal teardown/report write alive even if the user backs
        // out immediately after cancellation. The measured renderer is removed
        // and cancelled; only cooperative restoration and local JSON persistence finish.
        runTask = Task { @MainActor in
            let execution = await engine.run(plan: plan)
            self.finishRun(execution: execution, adapter: adapter)
        }
    }

    func stopRun() {
        suiteIndex = nil
        activeEngine?.cancel()
    }

    func clearHistory() {
        do {
            try reportStore.clearHistory()
            reports = []
            reportURLs = [:]
            latestReport = nil
            persistenceError = nil
        } catch {
            persistenceError = "Could not clear battery test history: \(error.localizedDescription)"
        }
    }

    func reloadReports() {
        do {
            let loaded = try reportStore.loadReports()
            reports = loaded
            var urls: [UUID: URL] = [:]
            for report in loaded {
                if let url = reportStore.url(for: report.reportID) { urls[report.reportID] = url }
            }
            reportURLs = urls
            // Persisted history carries the alternation across app/view
            // sessions; a fresh history starts with ABBA.
            blockOrder = loaded.first?.blockOrder.alternate ?? .abba
            persistenceError = nil
        } catch {
            persistenceError = "Could not load battery test history: \(error.localizedDescription)"
        }
    }

    func shareURL(for report: BatteryTestReport) -> URL? {
        reportURLs[report.reportID] ?? reportStore.url(for: report.reportID)
    }

    private func handleEnvironmentEvent(_ event: BatteryTestEnvironmentEvent,
                                        snapshot: BatteryTestEnvironmentSnapshot) {
        if isRunning {
            environmentEvents.append(event)
            guard let baseline = environmentBaseline,
                  let reason = environmentMonitor.invalidationReason(for: event, baseline: baseline, current: snapshot) else { return }
            switch reason {
            case .backgrounded, .screenLockedOrInactive:
                activeEngine?.interrupt(reason)
            default:
                activeEngine?.invalidate(reason)
            }
        } else {
            refreshPreflight()
        }
    }

    private func handleRendererEvent(_ event: BatteryTestRendererAdapterEvent) {
        guard isRunning else { return }
        switch event {
        case .ready(let mode):
            environmentEvents.append(BatteryTestEnvironmentEvent(monotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                                                                 kind: .rendererMode, value: mode))
        case .fallback(let mode):
            rendererFallbackOccurred = true
            environmentEvents.append(BatteryTestEnvironmentEvent(monotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                                                                 kind: .rendererMode, value: "fallback-\(mode)"))
            activeEngine?.invalidate(.rendererFallback)
        case .failed(let message):
            notice = message
            activeEngine?.invalidate(.rendererFailed)
        case .notice(let message):
            notice = message
        }
    }

    private func finishRun(execution: BatteryTestRunExecution,
                           adapter: NavigationTerrainBatteryTestAdapter) {
        var execution = execution
        if !adapter.treatmentRestoreVerified,
           !execution.invalidationReasons.contains(.treatmentRestoreFailed) {
            execution.invalidationReasons.append(.treatmentRestoreFailed)
        }
        let environmentEnd = environmentMonitor.refreshSnapshot()
        let phaseReports = execution.phases.map { phaseExecution in
            BatteryTestPhaseReport(phase: phaseExecution.phase,
                                   runStartNanoseconds: execution.startedAtNanoseconds,
                                   window: phaseExecution.window)
        }
        let validity = BatteryTestReport.validity(for: execution.status,
                                                  invalidationReasons: execution.invalidationReasons)
        let result = BatteryTestResultInterpreter.interpret(experiment: execution.plan.experiment,
                                                            status: execution.status,
                                                            validity: validity,
                                                            phases: phaseReports)
        let capabilities = adapter.capabilities
        var notes = [
            "Host CPU is getrusage(RUSAGE_SELF) only and excludes separate WebContent and GPU processes.",
            "Results describe app work signals, not watts, battery percentage saved, or battery hours.",
            "Bridge bytes are deterministic logical message shapes because WebKit does not expose exact IPC frame sizes; local archive payload bytes are reported separately.",
            "Synthetic fixture input is fixed; no live GPS, personal routes, coordinates, location history, device IDs, or usernames are exported."
        ]
        if execution.plan.experiment.treatment == .skipUnchangedOverlayUpdates {
            notes.append("The production renderer already had output-identical unchanged-write memoization. Arm A explicitly disables that behavior to measure the historical write-every-update reference; arm B re-enables it as the candidate treatment.")
        }
        if execution.plan.experiment.treatment == .combineRedundantMapUpdates {
            notes.append("Combine redundant map updates is expected to have a small effect in this workload: most scripted locations arrive as one overlay update per JavaScript turn, so only same-turn bursts can coalesce. Marker latency remains a correctness guard.")
        }
        if let failureMessage = execution.failureMessage {
            notes.append("Runner detail: \(failureMessage)")
        }
        let report = BatteryTestReport(
            schemaVersion: BatteryTestSchema.reportVersion,
            reportID: activeRunID ?? UUID(),
            createdAt: Date(),
            experiment: execution.plan.experiment,
            workloadID: execution.plan.workloadID,
            workloadVersion: execution.plan.workloadVersion,
            instrumentationVersion: BatteryTestSchema.instrumentationVersion,
            blockOrder: execution.plan.blockOrder,
            blockArms: execution.plan.arms,
            build: .current(),
            renderer: BatteryTestRendererReportContext(
                backendID: adapter.backendID,
                requestedMode: execution.plan.mapMode,
                finalMode: adapter.finalMode,
                fallbackOccurred: adapter.fallbackOccurred || rendererFallbackOccurred,
                packRegionID: BatteryTestFixture.regionID,
                packRevision: adapter.packRevision,
                treatmentControllerID: adapter.treatmentControllerID,
                treatmentRestoreVerified: adapter.treatmentRestoreVerified,
                exposesSourceCounters: capabilities.exposesSourceCounters,
                exposesBridgeCounters: capabilities.exposesBridgeCounters,
                exposesIdleCallbackCounters: capabilities.exposesIdleCallbackCounters,
                exposesLocalReadCounters: capabilities.exposesLocalReadCounters,
                exposesMarkerLatency: capabilities.exposesMarkerLatency,
                instrumentationVersion: BatteryTestSchema.instrumentationVersion
            ),
            status: execution.status,
            validity: validity,
            terminationReason: execution.terminationReason,
            invalidationReasons: execution.invalidationReasons,
            durationNanoseconds: execution.durationNanoseconds,
            targetDurationNanoseconds: BatteryTestRunPlan.targetNanoseconds,
            hardStopNanoseconds: BatteryTestRunPlan.hardStopNanoseconds,
            environmentStart: environmentBaseline ?? BatteryTestEnvironmentSnapshot(),
            environmentEnd: environmentEnd,
            environmentEvents: environmentEvents,
            phases: phaseReports,
            result: result,
            notes: notes
        )

        let didPersist: Bool
        do {
            let url = try reportStore.save(report)
            reportURLs[report.reportID] = url
            persistenceError = nil
            didPersist = true
        } catch {
            persistenceError = "Could not save the report: \(error.localizedDescription)"
            didPersist = false
        }
        latestReport = report
        reloadReports()

        isRunning = false
        progress = nil
        activeEngine = nil
        activeAdapter = nil
        activeRunID = nil
        runTask = nil
        idleTimer.restore()

        if let finishedSuiteIndex = suiteIndex {
            suiteResults.append(report)
            let canContinue = execution.status == .completed
                && execution.invalidationReasons.isEmpty
                && didPersist
            if canContinue {
                let nextIndex = finishedSuiteIndex + 1
                if nextIndex < experiments.count {
                    startSuiteTest(nextIndex)
                } else {
                    suiteIndex = nil
                    let validCount = suiteResults.filter { $0.validity == .valid }.count
                    notice = "Suite complete: \(validCount) of \(experiments.count) tests completed as valid samples."
                }
            } else {
                suiteIndex = nil
                let condition: String
                switch execution.status {
                case .completed:
                    condition = !didPersist
                        ? "the report could not be saved"
                        : "the completed sample was invalidated"
                case .interrupted:
                    condition = "the test was interrupted"
                case .cancelled:
                    condition = "the test was stopped"
                case .invalid:
                    condition = "the test became invalid"
                }
                notice = "Suite stopped after test \(finishedSuiteIndex + 1): \(condition). Its report was retained."
            }
        }
    }
}

/// Untethered Settings > Diagnostics > Battery Test surface. Settings links
/// here directly; the view remains self-contained and owns no user map state.
struct BatteryTestDiagnosticsView: View {
    @StateObject private var viewModel: BatteryTestDiagnosticsViewModel
    @State private var confirmClearHistory = false

    init(reportStore: BatteryTestReportStore = .applicationSupportStore(),
         treatmentController: (any BatteryTestTreatmentController)? = nil) {
        _viewModel = StateObject(wrappedValue: BatteryTestDiagnosticsViewModel(reportStore: reportStore,
                                                                               treatmentController: treatmentController))
    }

    var body: some View {
        List {
            Section {
                Text("Runs a short sample of map activity. Results show how much work the app did, not battery percentage saved.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text("Before starting: unplug the phone, keep TrailMap open, and leave the phone position unchanged. For the cleanest run, turn off auto-brightness in Settings > Accessibility > Display & Text Size.")
                    .font(.subheadline)
                if !viewModel.preflight.blockingIssues.isEmpty {
                    ForEach(viewModel.preflight.blockingIssues, id: \.self) { issue in
                        Label(issue, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
                ForEach(viewModel.preflight.warnings, id: \.self) { warning in
                    Label(warning, systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Test") {
                Text("Runs all 4 comparison tests in the selected map mode. The suite takes about 8 minutes total; each test stays under 2 minutes.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let unsupported = viewModel.experiments.compactMap({ viewModel.supportMessage(for: $0) }).first {
                    Text(unsupported)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Picker("Map mode", selection: $viewModel.selectedMapMode) {
                    ForEach(BatteryTestMapMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(viewModel.isRunning || viewModel.isSuiteRunning)

                if viewModel.isRunning {
                    runningContent
                } else {
                    Button {
                        viewModel.startSuite()
                    } label: {
                        Label("Run All Tests", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!viewModel.preflight.canStart || !viewModel.experiments.allSatisfy { viewModel.supports($0) })
                    .accessibilityHint("Starts the four diagnostic map workloads")
                }
                if let notice = viewModel.notice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if let latestReport = viewModel.latestReport {
                Section("Latest Result") {
                    resultContent(for: latestReport, detailed: true)
                }
            }

            Section {
                if viewModel.reports.isEmpty {
                    Text("No past runs")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(viewModel.reports) { report in
                        VStack(alignment: .leading, spacing: 6) {
                            resultContent(for: report, detailed: false)
                            if let url = viewModel.shareURL(for: report) {
                                ShareLink(item: url) {
                                    Label("Share Report", systemImage: "square.and.arrow.up")
                                }
                                .font(.subheadline)
                                .accessibilityHint("Shares the local JSON report. Nothing uploads automatically.")
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
                if let persistenceError = viewModel.persistenceError {
                    Text(persistenceError)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                Button("Clear History", role: .destructive) {
                    confirmClearHistory = true
                }
                .disabled(viewModel.reports.isEmpty || viewModel.isRunning || viewModel.isSuiteRunning)
            } header: {
                Text("Past Runs")
            } footer: {
                Text("Reports stay on this phone in a 20-run local history and are excluded from backup. Sharing only happens when you choose Share Report.")
            }
        }
        .navigationTitle("Battery Test")
        .onAppear { viewModel.appear() }
        .onDisappear { viewModel.disappear() }
        .confirmationDialog("Clear all battery test reports?", isPresented: $confirmClearHistory, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) { viewModel.clearHistory() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the local battery test history from this phone only.")
        }
    }

    @ViewBuilder
    private var runningContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let adapter = viewModel.activeAdapter {
                BatteryTestTerrainMapView(adapter: adapter)
                    .id(viewModel.activeRunID)
                    .frame(height: 300)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .accessibilityElement(children: .contain)
            }
            if let suiteIndex = viewModel.suiteIndex {
                Text("Test \(suiteIndex + 1) of \(viewModel.experiments.count): \(viewModel.selectedExperiment.displayName)")
                    .font(.subheadline.weight(.semibold))
            }
            if let progress = viewModel.progress {
                ProgressView(value: progress.fractionCompleted) {
                    Text(progress.phaseName)
                } currentValueLabel: {
                    Text("\(Int((progress.fractionCompleted * 100).rounded()))%")
                }
                if let block = progress.blockIndex {
                    Text("Block \(block + 1) of 4 · \(progress.arm == .b ? "Test option" : "Reference")")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Text("Scripted actions: \(progress.scriptedActionsObserved) of \(progress.scriptedActionsExpected)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView("Preparing test")
            }
            Button(role: .destructive) {
                viewModel.stopRun()
            } label: {
                Label("Stop", systemImage: "stop.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .accessibilityHint("Stops the diagnostic and marks the run incomplete")
        }
    }

    @ViewBuilder
    private func resultContent(for report: BatteryTestReport, detailed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(report.result.conclusion.displayName)
                    .font(.headline)
                Spacer()
                if report.validity == .invalid {
                    Text("Not a valid sample")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            Text(report.experiment.displayName)
                .font(.subheadline)
            Text(report.createdAt.formatted(date: .abbreviated, time: .shortened))
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(report.result.explanation)
                .font(.footnote)
                .foregroundStyle(.secondary)
            if detailed {
                if let hostRate = report.result.armAggregates.first(where: { $0.arm == .a })?.hostCPUMillisecondsPerMeasuredSecond {
                    Text("Reference host CPU: \(hostRate, format: .number.precision(.fractionLength(1))) ms per measured second")
                        .font(.footnote)
                }
                Text("Host CPU does not include WebContent or GPU helper work. Renderer counters are required before treating a direction as meaningful.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let url = viewModel.shareURL(for: report) {
                    ShareLink(item: url) {
                        Label("Share Report", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
    }
}
#endif
