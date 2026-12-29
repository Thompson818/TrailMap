import Foundation

struct BatteryTestBuildContext: Equatable, Codable, Sendable {
    var appVersion: String
    var appBuild: String
    var osVersion: String
    var deviceModel: String
    var instrumentedSystemVersion: Int
}

struct BatteryTestRendererReportContext: Equatable, Codable, Sendable {
    var backendID: String
    var requestedMode: BatteryTestMapMode
    var finalMode: String
    var fallbackOccurred: Bool
    var packRegionID: String
    var packRevision: String?
    var treatmentControllerID: String?
    var treatmentRestoreVerified: Bool
    var exposesSourceCounters: Bool
    var exposesBridgeCounters: Bool
    var exposesIdleCallbackCounters: Bool
    var exposesLocalReadCounters: Bool
    var exposesMarkerLatency: Bool
    var instrumentationVersion: Int
}

struct BatteryTestPhaseReport: Equatable, Codable, Sendable {
    var kind: BatteryTestPhaseKind
    var blockIndex: Int?
    var arm: BatteryTestArm?
    /// Monotonic offsets relative to the run start. Absolute uptime values are
    /// intentionally not needed for review and are not wall-clock timestamps.
    var startOffsetNanoseconds: UInt64
    var endOffsetNanoseconds: UInt64
    var durationNanoseconds: UInt64
    var hostCPUSeconds: Double?
    var hostCPUMillisecondsPerMeasuredSecond: Double?
    var counters: BatteryTestCounterSnapshot

    init(phase: BatteryTestSchedulePhase,
         runStartNanoseconds: UInt64,
         window: BatteryTestMetricWindow) {
        kind = phase.kind
        blockIndex = phase.blockIndex
        arm = phase.arm
        startOffsetNanoseconds = window.start.monotonicNanoseconds >= runStartNanoseconds
            ? window.start.monotonicNanoseconds - runStartNanoseconds : 0
        endOffsetNanoseconds = window.end.monotonicNanoseconds >= runStartNanoseconds
            ? window.end.monotonicNanoseconds - runStartNanoseconds : 0
        durationNanoseconds = window.durationNanoseconds
        hostCPUSeconds = window.hostCPUSeconds
        hostCPUMillisecondsPerMeasuredSecond = window.hostCPUMillisecondsPerMeasuredSecond
        counters = window.counterDelta
    }
}

struct BatteryTestArmAggregate: Equatable, Codable, Sendable {
    var arm: BatteryTestArm
    var blockCount: Int
    var measuredSeconds: Double
    var hostCPUMilliseconds: Double?
    var hostCPUMillisecondsPerMeasuredSecond: Double?
    var rendererSourceWrites: UInt64?
    var rendererBridgeBytes: UInt64?
    var rendererIdleCallbacks: UInt64?
    var rendererLocalReads: UInt64?
    var harnessOverlaySubmissions: UInt64
    var harnessCameraCommands: UInt64
    var scriptedActionsExpected: UInt64
    var scriptedActionsObserved: UInt64
}

struct BatteryTestPhaseComparison: Equatable, Codable, Sendable {
    var kind: BatteryTestPhaseKind
    var armAHostCPURate: Double?
    var armBHostCPURate: Double?
    /// Positive means B did more host work in this matching phase; negative means less.
    var relativeHostCPUDifference: Double?
    var armACounters: BatteryTestCounterSnapshot
    var armBCounters: BatteryTestCounterSnapshot
}

struct BatteryTestPairReport: Equatable, Codable, Sendable {
    var pairIndex: Int
    var armABlockIndex: Int
    var armBBlockIndex: Int
    var armAHostCPURate: Double?
    var armBHostCPURate: Double?
    /// Positive means B did more host work; negative means B did less.
    var relativeHostCPUDifference: Double?
    var rendererEvidence: String
    /// True only when the available renderer counters move in the expected
    /// direction and no comparable counter materially contradicts it.
    var rendererEvidenceSupportsLessWork: Bool
    var phaseComparisons: [BatteryTestPhaseComparison]
}

struct BatteryTestResultSummary: Equatable, Codable, Sendable {
    var conclusion: BatteryTestResultConclusion
    var explanation: String
    var armAggregates: [BatteryTestArmAggregate]
    var adjacentPairs: [BatteryTestPairReport]
    var medianRelativeHostCPUDifference: Double?
    var favorablePairCount: Int
    var comparablePairCount: Int
    var rendererEvidenceAvailable: Bool
    var controlRepeatSpread: Double? = nil
    var preliminaryDecisionNote: String
}

struct BatteryTestReport: Identifiable, Equatable, Codable, Sendable {
    var schemaVersion: Int
    var reportID: UUID
    var createdAt: Date
    var experiment: BatteryTestExperiment
    var workloadID: String
    var workloadVersion: Int
    var instrumentationVersion: Int
    var blockOrder: BatteryTestBlockOrder
    var blockArms: [BatteryTestArm]
    var build: BatteryTestBuildContext
    var renderer: BatteryTestRendererReportContext
    var status: BatteryTestRunStatus
    var validity: BatteryTestRunValidity
    var terminationReason: BatteryTestTerminationReason?
    var invalidationReasons: [BatteryTestTerminationReason]
    var durationNanoseconds: UInt64
    var targetDurationNanoseconds: UInt64
    var hardStopNanoseconds: UInt64
    var environmentStart: BatteryTestEnvironmentSnapshot
    var environmentEnd: BatteryTestEnvironmentSnapshot?
    var environmentEvents: [BatteryTestEnvironmentEvent]
    var phases: [BatteryTestPhaseReport]
    var result: BatteryTestResultSummary
    var notes: [String]

    var id: UUID { reportID }

    static func validity(for status: BatteryTestRunStatus, invalidationReasons: [BatteryTestTerminationReason]) -> BatteryTestRunValidity {
        guard status == .completed, invalidationReasons.isEmpty else { return .invalid }
        return .valid
    }
}

enum BatteryTestResultInterpreter {
    /// Conservative single-run interpretation. It never infers energy, watts,
    /// or battery savings. Renderer evidence is required for a directional
    /// candidate result; absent counters yield Inconclusive rather than a zero.
    static func interpret(experiment: BatteryTestExperiment,
                          status: BatteryTestRunStatus,
                          validity: BatteryTestRunValidity,
                          phases: [BatteryTestPhaseReport]) -> BatteryTestResultSummary {
        let emptyNote = "A single run is preliminary. Compare the same-work control and repeated sessions before treating any direction as a lead."
        guard experiment.isControl == false else {
            guard status == .completed, validity == .valid else {
                return BatteryTestResultSummary(conclusion: .notScored,
                                                explanation: "Control repeat spread requires four complete, valid blocks.",
                                                armAggregates: aggregates(phases: phases),
                                                adjacentPairs: [],
                                                medianRelativeHostCPUDifference: nil,
                                                favorablePairCount: 0,
                                                comparablePairCount: 0,
                                                rendererEvidenceAvailable: false,
                                                preliminaryDecisionNote: emptyNote)
            }
            let blockRates = (0..<BatteryTestRunPlan.blockCount).compactMap { hostRate(for: blockWindows(phases: phases, block: $0)) }
            let spread: Double?
            let explanation: String
            if blockRates.count == BatteryTestRunPlan.blockCount,
               let minimum = blockRates.min(), let maximum = blockRates.max() {
                let median = blockRates.sorted()[blockRates.count / 2]
                spread = median > 0 ? (maximum - minimum) / median : nil
                if let spread {
                    explanation = String(format: "Control repeat spread across four identical blocks was %.1f%% of the median host CPU rate. Control runs are not scored as improvements.", spread * 100)
                } else {
                    explanation = "Control run completed, but the zero or missing baseline cannot produce a repeat-spread ratio."
                }
            } else {
                spread = nil
                explanation = "Control repeat spread is unavailable because host CPU samples were missing."
            }
            return BatteryTestResultSummary(conclusion: .notScored,
                                            explanation: explanation,
                                            armAggregates: aggregates(phases: phases),
                                            adjacentPairs: [],
                                            medianRelativeHostCPUDifference: nil,
                                            favorablePairCount: 0,
                                            comparablePairCount: 0,
                                            rendererEvidenceAvailable: false,
                                            controlRepeatSpread: spread,
                                            preliminaryDecisionNote: emptyNote)
        }
        guard status == .completed, validity == .valid else {
            return BatteryTestResultSummary(conclusion: .inconclusive,
                                            explanation: "The run did not complete as a valid sample.",
                                            armAggregates: aggregates(phases: phases),
                                            adjacentPairs: [],
                                            medianRelativeHostCPUDifference: nil,
                                            favorablePairCount: 0,
                                            comparablePairCount: 0,
                                            rendererEvidenceAvailable: false,
                                            preliminaryDecisionNote: emptyNote)
        }

        let pairs = adjacentPairs(phases: phases, experiment: experiment)
        let relativeValues = pairs.compactMap(\.relativeHostCPUDifference).sorted()
        let median: Double?
        if relativeValues.count.isMultiple(of: 2), !relativeValues.isEmpty {
            median = (relativeValues[relativeValues.count / 2 - 1] + relativeValues[relativeValues.count / 2]) / 2
        } else {
            median = relativeValues.isEmpty ? nil : relativeValues[relativeValues.count / 2]
        }
        let rendererEvidenceAvailable = !pairs.isEmpty && pairs.allSatisfy { pair in
            switch experiment.treatment {
            case .skipUnchangedOverlayUpdates: return pair.rendererEvidence == "source-or-bridge-counters"
            case .stopIdleMapChecks: return pair.rendererEvidence == "idle-callback-counters"
            case .combineRedundantMapUpdates: return pair.rendererEvidence == "update-or-latency-counters"
            case .controlAA: return false
            }
        }
        let negative = relativeValues.filter { $0 < -0.10 }.count
        let positive = relativeValues.filter { $0 > 0.10 }.count
        let comparable = relativeValues.count
        let conclusion: BatteryTestResultConclusion
        let explanation: String
        if !rendererEvidenceAvailable || comparable == 0 {
            conclusion = .inconclusive
            explanation = "Renderer counters needed for this comparison were unavailable, so host CPU alone cannot support a directional result."
        } else if comparable >= 2, negative == comparable,
                  pairs.count == comparable && pairs.allSatisfy(\.rendererEvidenceSupportsLessWork) {
            conclusion = .lessWorkObserved
            explanation = "The treatment blocks consistently showed at least 10% less measured host work, with renderer counters moving in the expected direction. This is not a battery-savings claim."
        } else if comparable >= 2, positive == comparable {
            conclusion = .moreWorkObserved
            explanation = "The treatment blocks consistently showed at least 10% more measured host work. This is a regression signal only, not a battery-cost claim."
        } else {
            conclusion = .inconclusive
            explanation = "The paired blocks were too close, inconsistent, or missing comparable data."
        }
        return BatteryTestResultSummary(conclusion: conclusion,
                                        explanation: explanation,
                                        armAggregates: aggregates(phases: phases),
                                        adjacentPairs: pairs,
                                        medianRelativeHostCPUDifference: median,
                                        favorablePairCount: negative,
                                        comparablePairCount: comparable,
                                        rendererEvidenceAvailable: rendererEvidenceAvailable,
                                        preliminaryDecisionNote: emptyNote)
    }

    private static func blockWindows(phases: [BatteryTestPhaseReport], block: Int) -> [BatteryTestPhaseReport] {
        phases.filter { $0.blockIndex == block && $0.arm != nil }
    }

    private static func hostRate(for blockPhases: [BatteryTestPhaseReport]) -> Double? {
        var cpuMilliseconds = 0.0
        var seconds = 0.0
        for phase in blockPhases {
            guard let cpu = phase.hostCPUSeconds else { return nil }
            cpuMilliseconds += cpu * 1_000
            seconds += Double(phase.durationNanoseconds) / 1_000_000_000
        }
        guard seconds > 0 else { return nil }
        return cpuMilliseconds / seconds
    }

    private static func sumCounters(_ phases: [BatteryTestPhaseReport]) -> BatteryTestCounterSnapshot {
        func sum(_ keyPath: KeyPath<BatteryTestCounterSnapshot, UInt64?>) -> UInt64? {
            var total: UInt64 = 0
            var sawValue = false
            for phase in phases {
                if let value = phase.counters[keyPath: keyPath] {
                    total += value
                    sawValue = true
                }
            }
            return sawValue ? total : nil
        }
        let latencyValues = phases.flatMap(\.counters.markerLatencyMilliseconds)
        return BatteryTestCounterSnapshot(
            rendererSourceWrites: sum(\.rendererSourceWrites),
            rendererStaticSourceWrites: sum(\.rendererStaticSourceWrites),
            rendererTransientSourceWrites: sum(\.rendererTransientSourceWrites),
            rendererGeoJSONBytes: sum(\.rendererGeoJSONBytes),
            rendererBridgeMessages: sum(\.rendererBridgeMessages),
            rendererBridgeBytes: sum(\.rendererBridgeBytes),
            rendererIdleCallbacks: sum(\.rendererIdleCallbacks),
            rendererLocalReads: sum(\.rendererLocalReads),
            rendererLocalReadBytes: sum(\.rendererLocalReadBytes),
            harnessOverlaySubmissions: phases.reduce(0) { $0 + $1.counters.harnessOverlaySubmissions },
            harnessOverlayPayloadBytes: phases.reduce(0) { $0 + $1.counters.harnessOverlayPayloadBytes },
            harnessCameraCommands: phases.reduce(0) { $0 + $1.counters.harnessCameraCommands },
            scriptedActionsExpected: phases.reduce(0) { $0 + $1.counters.scriptedActionsExpected },
            scriptedActionsObserved: phases.reduce(0) { $0 + $1.counters.scriptedActionsObserved },
            markerLatency: BatteryTestCounterSnapshot.latencySummary(of: latencyValues),
            markerLatencyMilliseconds: latencyValues
        )
    }

    private static func hostRate(for phase: BatteryTestPhaseReport) -> Double? {
        guard let cpu = phase.hostCPUSeconds, phase.durationNanoseconds > 0 else { return nil }
        return cpu * 1_000 / (Double(phase.durationNanoseconds) / 1_000_000_000)
    }

    private static func phaseComparisons(aPhases: [BatteryTestPhaseReport], bPhases: [BatteryTestPhaseReport]) -> [BatteryTestPhaseComparison] {
        [BatteryTestPhaseKind.settleReset, .stationary, .scriptedActivity].compactMap { kind in
            guard let a = aPhases.first(where: { $0.kind == kind }),
                  let b = bPhases.first(where: { $0.kind == kind }) else { return nil }
            let aRate = hostRate(for: a)
            let bRate = hostRate(for: b)
            let relative: Double?
            if let aRate, let bRate, aRate > 0 {
                relative = (bRate - aRate) / aRate
            } else {
                relative = nil
            }
            return BatteryTestPhaseComparison(kind: kind,
                                              armAHostCPURate: aRate,
                                              armBHostCPURate: bRate,
                                              relativeHostCPUDifference: relative,
                                              armACounters: a.counters,
                                              armBCounters: b.counters)
        }
    }

    /// Conservative directional counter check. A reduction in one relevant
    /// counter is not enough if another available counter regresses materially;
    /// zero-over-zero is neutral rather than evidence.
    private static func countersSupportLessWork(a: BatteryTestCounterSnapshot,
                                                b: BatteryTestCounterSnapshot,
                                                experiment: BatteryTestExperiment) -> Bool {
        func verdict(_ aValue: UInt64?, _ bValue: UInt64?) -> Bool? {
            guard let aValue, let bValue else { return nil }
            if aValue == 0 { return bValue == 0 ? nil : false }
            let aDouble = Double(aValue)
            let bDouble = Double(bValue)
            if bDouble > aDouble * 1.10 { return false }
            if bDouble <= aDouble * 0.90 { return true }
            return nil
        }

        let verdicts: [Bool?]
        switch experiment.treatment {
        case .skipUnchangedOverlayUpdates:
            verdicts = [
                verdict(a.rendererSourceWrites, b.rendererSourceWrites),
                verdict(a.rendererGeoJSONBytes, b.rendererGeoJSONBytes),
                verdict(a.rendererBridgeBytes, b.rendererBridgeBytes)
            ]
        case .stopIdleMapChecks:
            verdicts = [verdict(a.rendererIdleCallbacks, b.rendererIdleCallbacks)]
        case .combineRedundantMapUpdates:
            verdicts = [
                verdict(a.rendererBridgeMessages, b.rendererBridgeMessages),
                verdict(a.rendererBridgeBytes, b.rendererBridgeBytes),
                verdict(a.rendererSourceWrites, b.rendererSourceWrites)
            ]
        case .controlAA:
            return false
        }
        guard verdicts.contains(true), !verdicts.contains(false) else { return false }
        if experiment.treatment == .combineRedundantMapUpdates,
           let aLatency = a.markerLatency, let bLatency = b.markerLatency,
           aLatency.p95Milliseconds > 0,
           bLatency.p95Milliseconds > aLatency.p95Milliseconds * 1.10 {
            return false
        }
        return true
    }

    private static func adjacentPairs(phases: [BatteryTestPhaseReport], experiment: BatteryTestExperiment) -> [BatteryTestPairReport] {
        var result: [BatteryTestPairReport] = []
        let pairRanges = [(0, 1), (2, 3)]
        for (pairIndex, range) in pairRanges.enumerated() {
            let first = blockWindows(phases: phases, block: range.0)
            let second = blockWindows(phases: phases, block: range.1)
            guard let firstArm = first.first?.arm, let secondArm = second.first?.arm,
                  firstArm != secondArm else { continue }
            let aPhases = firstArm == .a ? first : second
            let bPhases = firstArm == .b ? first : second
            let aBlock = firstArm == .a ? range.0 : range.1
            let bBlock = firstArm == .b ? range.0 : range.1
            let aRate = hostRate(for: aPhases)
            let bRate = hostRate(for: bPhases)
            let relative: Double?
            if let aRate, let bRate, aRate > 0 {
                relative = (bRate - aRate) / aRate
            } else {
                relative = nil
            }
            let aCounters = sumCounters(aPhases)
            let bCounters = sumCounters(bPhases)
            let evidence: String
            switch experiment.treatment {
            case .skipUnchangedOverlayUpdates:
                let aEvidence = aCounters.rendererSourceWrites != nil || aCounters.rendererBridgeBytes != nil
                    || aCounters.rendererGeoJSONBytes != nil
                let bEvidence = bCounters.rendererSourceWrites != nil || bCounters.rendererBridgeBytes != nil
                    || bCounters.rendererGeoJSONBytes != nil
                evidence = aEvidence && bEvidence ? "source-or-bridge-counters" : "unavailable"
            case .stopIdleMapChecks:
                evidence = aCounters.rendererIdleCallbacks != nil && bCounters.rendererIdleCallbacks != nil
                    ? "idle-callback-counters" : "unavailable"
            case .combineRedundantMapUpdates:
                // Harness submissions describe input to the adapter, not proof
                // that duplicate work was coalesced inside the renderer. Require
                // an internal bridge counter or marker-latency evidence in both arms.
                let aEvidence = aCounters.rendererBridgeMessages != nil || aCounters.markerLatency != nil
                let bEvidence = bCounters.rendererBridgeMessages != nil || bCounters.markerLatency != nil
                evidence = aEvidence && bEvidence ? "update-or-latency-counters" : "unavailable"
            case .controlAA:
                evidence = "control"
            }
            result.append(BatteryTestPairReport(pairIndex: pairIndex,
                                                armABlockIndex: aBlock,
                                                armBBlockIndex: bBlock,
                                                armAHostCPURate: aRate,
                                                armBHostCPURate: bRate,
                                                relativeHostCPUDifference: relative,
                                                rendererEvidence: evidence,
                                                rendererEvidenceSupportsLessWork: countersSupportLessWork(a: aCounters,
                                                                                                          b: bCounters,
                                                                                                          experiment: experiment),
                                                phaseComparisons: phaseComparisons(aPhases: aPhases, bPhases: bPhases)))
        }
        return result
    }

    private static func aggregates(phases: [BatteryTestPhaseReport]) -> [BatteryTestArmAggregate] {
        [BatteryTestArm.a, BatteryTestArm.b].map { arm in
            let armPhases = phases.filter { $0.arm == arm }
            let counters = sumCounters(armPhases)
            var cpuMilliseconds = 0.0
            var hasCPU = false
            var seconds = 0.0
            for phase in armPhases {
                if let cpu = phase.hostCPUSeconds {
                    cpuMilliseconds += cpu * 1_000
                    hasCPU = true
                }
                seconds += Double(phase.durationNanoseconds) / 1_000_000_000
            }
            let blocks = Set(armPhases.compactMap(\.blockIndex)).count
            return BatteryTestArmAggregate(arm: arm,
                                           blockCount: blocks,
                                           measuredSeconds: seconds,
                                           hostCPUMilliseconds: hasCPU ? cpuMilliseconds : nil,
                                           hostCPUMillisecondsPerMeasuredSecond: hasCPU && seconds > 0 ? cpuMilliseconds / seconds : nil,
                                           rendererSourceWrites: counters.rendererSourceWrites,
                                           rendererBridgeBytes: counters.rendererBridgeBytes,
                                           rendererIdleCallbacks: counters.rendererIdleCallbacks,
                                           rendererLocalReads: counters.rendererLocalReads,
                                           harnessOverlaySubmissions: counters.harnessOverlaySubmissions,
                                           harnessCameraCommands: counters.harnessCameraCommands,
                                           scriptedActionsExpected: counters.scriptedActionsExpected,
                                           scriptedActionsObserved: counters.scriptedActionsObserved)
        }
    }
}

enum BatteryTestReportStoreError: Error, Equatable {
    case unsupportedSchema
    case reportNotFound
}

/// Local report persistence. Files are versioned JSON, written atomically in
/// Application Support, excluded from backup, and pruned to the newest twenty.
final class BatteryTestReportStore: @unchecked Sendable {
    static let maximumReports = 20
    static let filePrefix = "battery-test-"
    static let fileExtension = "json"

    let directoryURL: URL
    private let fileManager: FileManager

    init(directoryURL: URL, fileManager: FileManager = .default) {
        self.directoryURL = directoryURL
        self.fileManager = fileManager
    }

    static func applicationSupportStore(fileManager: FileManager = .default) -> BatteryTestReportStore {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return BatteryTestReportStore(directoryURL: base.appendingPathComponent("TrailMap/Diagnostics/BatteryTests", isDirectory: true),
                                      fileManager: fileManager)
    }

    func prepareDirectory() throws {
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableDirectory = directoryURL
        try mutableDirectory.setResourceValues(values)
    }

    func save(_ report: BatteryTestReport) throws -> URL {
        guard report.schemaVersion == BatteryTestSchema.reportVersion else { throw BatteryTestReportStoreError.unsupportedSchema }
        try prepareDirectory()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(report)
        let url = directoryURL.appendingPathComponent(filename(for: report), isDirectory: false)
        // Data.write(.atomic) creates and renames a temporary file in this same
        // directory, so readers never observe a partial report.
        try data.write(to: url, options: [.atomic])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableURL = url
        try? mutableURL.setResourceValues(values)
        try pruneToRingBuffer()
        return url
    }

    func loadReports() throws -> [BatteryTestReport] {
        try prepareDirectory()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try reportURLs().compactMap { url in
            guard let data = try? Data(contentsOf: url),
                  let report = try? decoder.decode(BatteryTestReport.self, from: data),
                  report.schemaVersion == BatteryTestSchema.reportVersion else { return nil }
            return report
        }.sorted { $0.createdAt > $1.createdAt }
    }

    func url(for reportID: UUID) -> URL? {
        guard let urls = try? reportURLs() else { return nil }
        return urls.first { $0.lastPathComponent.contains(reportID.uuidString) }
    }

    func clearHistory() throws {
        try prepareDirectory()
        for url in try reportURLs() {
            try fileManager.removeItem(at: url)
        }
    }

    private func filename(for report: BatteryTestReport) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return "\(Self.filePrefix)\(formatter.string(from: report.createdAt))-\(report.reportID.uuidString).\(Self.fileExtension)"
    }

    private func reportURLs() throws -> [URL] {
        guard fileManager.fileExists(atPath: directoryURL.path) else { return [] }
        let urls = try fileManager.contentsOfDirectory(at: directoryURL,
                                                       includingPropertiesForKeys: [.creationDateKey, .isRegularFileKey],
                                                       options: [.skipsHiddenFiles])
        return urls.filter { url in
            url.pathExtension == Self.fileExtension && url.lastPathComponent.hasPrefix(Self.filePrefix)
        }.sorted { lhs, rhs in
            let left = (try? lhs.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            let right = (try? rhs.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            if left == right { return lhs.lastPathComponent > rhs.lastPathComponent }
            return left > right
        }
    }

    private func pruneToRingBuffer() throws {
        let urls = try reportURLs()
        guard urls.count > Self.maximumReports else { return }
        for url in urls.dropFirst(Self.maximumReports) {
            try? fileManager.removeItem(at: url)
        }
    }
}
