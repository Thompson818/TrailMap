import Foundation
import Darwin

/// A host-process CPU sample from getrusage(RUSAGE_SELF). This intentionally
/// excludes WKWebView WebContent and GPU helper processes; report consumers must
/// use renderer counters alongside this value and must not treat it as watts.
struct BatteryTestHostCPUSample: Equatable, Codable, Sendable {
    var monotonicNanoseconds: UInt64
    var userSeconds: Double
    var systemSeconds: Double

    var totalSeconds: Double { userSeconds + systemSeconds }

    static func current(monotonicNanoseconds: UInt64) -> BatteryTestHostCPUSample {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else {
            return BatteryTestHostCPUSample(monotonicNanoseconds: monotonicNanoseconds,
                                            userSeconds: .nan, systemSeconds: .nan)
        }
        func seconds(_ value: timeval) -> Double {
            Double(value.tv_sec) + Double(value.tv_usec) / 1_000_000
        }
        return BatteryTestHostCPUSample(monotonicNanoseconds: monotonicNanoseconds,
                                        userSeconds: seconds(usage.ru_utime),
                                        systemSeconds: seconds(usage.ru_stime))
    }

    func delta(to end: BatteryTestHostCPUSample) -> Double? {
        guard end.monotonicNanoseconds >= monotonicNanoseconds,
              userSeconds.isFinite, systemSeconds.isFinite,
              end.userSeconds.isFinite, end.systemSeconds.isFinite else { return nil }
        return max(0, end.totalSeconds - totalSeconds)
    }
}

struct BatteryTestLatencySummary: Equatable, Codable, Sendable {
    var count: Int
    var meanMilliseconds: Double
    var p95Milliseconds: Double
    var maximumMilliseconds: Double
}

/// Versioned counters for one run. Renderer-internal counters are optional:
/// nil means the current production renderer does not expose that signal yet,
/// never that the work was zero. Harness counters are exact observations of the
/// diagnostic adapter boundary and are labelled separately in reports.
struct BatteryTestCounterSnapshot: Equatable, Codable, Sendable {
    var rendererSourceWrites: UInt64?
    var rendererStaticSourceWrites: UInt64?
    var rendererTransientSourceWrites: UInt64?
    var rendererGeoJSONBytes: UInt64?
    var rendererBridgeMessages: UInt64?
    var rendererBridgeBytes: UInt64?
    var rendererIdleCallbacks: UInt64?
    var rendererLocalReads: UInt64?
    var rendererLocalReadBytes: UInt64?

    var harnessOverlaySubmissions: UInt64
    var harnessOverlayPayloadBytes: UInt64
    var harnessCameraCommands: UInt64
    var scriptedActionsExpected: UInt64
    var scriptedActionsObserved: UInt64
    var markerLatency: BatteryTestLatencySummary?
    /// Append-only samples used only to calculate exact window deltas. This is
    /// deliberately excluded from report coding; reports carry summaries rather
    /// than long raw arrays duplicated into every phase.
    var markerLatencyMilliseconds: [Double] = []

    enum CodingKeys: String, CodingKey {
        case rendererSourceWrites, rendererStaticSourceWrites, rendererTransientSourceWrites
        case rendererGeoJSONBytes, rendererBridgeMessages, rendererBridgeBytes
        case rendererIdleCallbacks, rendererLocalReads, rendererLocalReadBytes
        case harnessOverlaySubmissions, harnessOverlayPayloadBytes, harnessCameraCommands
        case scriptedActionsExpected, scriptedActionsObserved, markerLatency
    }

    static func latencySummary(of values: [Double]) -> BatteryTestLatencySummary? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let count = sorted.count
        let mean = sorted.reduce(0, +) / Double(count)
        let p95Index = max(0, Int((0.95 * Double(count)).rounded(.up)) - 1)
        return BatteryTestLatencySummary(count: count,
                                         meanMilliseconds: mean,
                                         p95Milliseconds: sorted[min(p95Index, count - 1)],
                                         maximumMilliseconds: sorted[count - 1])
    }

    static let zero = BatteryTestCounterSnapshot(
        rendererSourceWrites: nil,
        rendererStaticSourceWrites: nil,
        rendererTransientSourceWrites: nil,
        rendererGeoJSONBytes: nil,
        rendererBridgeMessages: nil,
        rendererBridgeBytes: nil,
        rendererIdleCallbacks: nil,
        rendererLocalReads: nil,
        rendererLocalReadBytes: nil,
        harnessOverlaySubmissions: 0,
        harnessOverlayPayloadBytes: 0,
        harnessCameraCommands: 0,
        scriptedActionsExpected: 0,
        scriptedActionsObserved: 0,
        markerLatency: nil,
        markerLatencyMilliseconds: []
    )

    private static func difference(start: UInt64?, end: UInt64?) -> UInt64? {
        guard let start, let end, end >= start else { return nil }
        return end - start
    }

    func delta(to end: BatteryTestCounterSnapshot) -> BatteryTestCounterSnapshot {
        BatteryTestCounterSnapshot(
            rendererSourceWrites: Self.difference(start: rendererSourceWrites, end: end.rendererSourceWrites),
            rendererStaticSourceWrites: Self.difference(start: rendererStaticSourceWrites, end: end.rendererStaticSourceWrites),
            rendererTransientSourceWrites: Self.difference(start: rendererTransientSourceWrites, end: end.rendererTransientSourceWrites),
            rendererGeoJSONBytes: Self.difference(start: rendererGeoJSONBytes, end: end.rendererGeoJSONBytes),
            rendererBridgeMessages: Self.difference(start: rendererBridgeMessages, end: end.rendererBridgeMessages),
            rendererBridgeBytes: Self.difference(start: rendererBridgeBytes, end: end.rendererBridgeBytes),
            rendererIdleCallbacks: Self.difference(start: rendererIdleCallbacks, end: end.rendererIdleCallbacks),
            rendererLocalReads: Self.difference(start: rendererLocalReads, end: end.rendererLocalReads),
            rendererLocalReadBytes: Self.difference(start: rendererLocalReadBytes, end: end.rendererLocalReadBytes),
            harnessOverlaySubmissions: end.harnessOverlaySubmissions >= harnessOverlaySubmissions
                ? end.harnessOverlaySubmissions - harnessOverlaySubmissions : 0,
            harnessOverlayPayloadBytes: end.harnessOverlayPayloadBytes >= harnessOverlayPayloadBytes
                ? end.harnessOverlayPayloadBytes - harnessOverlayPayloadBytes : 0,
            harnessCameraCommands: end.harnessCameraCommands >= harnessCameraCommands
                ? end.harnessCameraCommands - harnessCameraCommands : 0,
            scriptedActionsExpected: end.scriptedActionsExpected >= scriptedActionsExpected
                ? end.scriptedActionsExpected - scriptedActionsExpected : 0,
            scriptedActionsObserved: end.scriptedActionsObserved >= scriptedActionsObserved
                ? end.scriptedActionsObserved - scriptedActionsObserved : 0,
            markerLatency: {
                let values: [Double]
                if end.markerLatencyMilliseconds.count >= markerLatencyMilliseconds.count {
                    values = Array(end.markerLatencyMilliseconds.dropFirst(markerLatencyMilliseconds.count))
                } else {
                    values = []
                }
                return Self.latencySummary(of: values)
            }(),
            markerLatencyMilliseconds: end.markerLatencyMilliseconds.count >= markerLatencyMilliseconds.count
                ? Array(end.markerLatencyMilliseconds.dropFirst(markerLatencyMilliseconds.count))
                : []
        )
    }
}

/// Narrow instrumentation port implemented by renderer adapters now and by
/// production renderer internals later. Implementations are sendable because
/// local archive reads complete off the main actor. All methods are additive
/// and cheap; instrumentation must not start a display-link loop or wake an
/// idle renderer.
protocol BatteryTestRendererMetricsSink: AnyObject, Sendable {
    /// Called once when a renderer instrumentation backend attaches. This is
    /// what makes a true zero distinguishable from an unwired counter family.
    func markRendererCounterAvailability(source: Bool, bridge: Bool, idleCallbacks: Bool, localReads: Bool)
    func recordRendererSourceWrite(staticBytes: UInt64?, transientBytes: UInt64?)
    func recordRendererBridgeMessage(bytes: UInt64)
    func recordRendererIdleCallback()
    func recordRendererLocalRead(bytes: UInt64)
    func recordHarnessOverlaySubmission(payloadBytes: UInt64)
    func recordHarnessCameraCommand()
    func recordScriptedAction(expected: Bool, observed: Bool)
    func recordMarkerLatency(milliseconds: Double)
    func snapshot() -> BatteryTestCounterSnapshot
}

/// Lock-protected counter sink. Renderer bridge callbacks may arrive on the
/// main actor while file reads complete elsewhere; all mutation is serialized.
final class BatteryTestMetricsRecorder: BatteryTestRendererMetricsSink, @unchecked Sendable {
    private let lock = NSLock()
    private var rendererSourceWrites: UInt64 = 0
    private var rendererStaticSourceWrites: UInt64 = 0
    private var rendererTransientSourceWrites: UInt64 = 0
    private var rendererGeoJSONBytes: UInt64 = 0
    private var rendererBridgeMessages: UInt64 = 0
    private var rendererBridgeBytes: UInt64 = 0
    private var rendererIdleCallbacks: UInt64 = 0
    private var rendererLocalReads: UInt64 = 0
    private var rendererLocalReadBytes: UInt64 = 0
    private var harnessOverlaySubmissions: UInt64 = 0
    private var harnessOverlayPayloadBytes: UInt64 = 0
    private var harnessCameraCommands: UInt64 = 0
    private var scriptedActionsExpected: UInt64 = 0
    private var scriptedActionsObserved: UInt64 = 0
    private var markerLatenciesMilliseconds: [Double] = []

    /// Independent availability bits distinguish unavailable instrumentation
    /// from a true zero count for each renderer-internal family.
    private var sourceCountersAvailable = false
    private var bridgeCountersAvailable = false
    private var idleCountersAvailable = false
    private var readCountersAvailable = false

    func markRendererCounterAvailability(source: Bool, bridge: Bool, idleCallbacks: Bool, localReads: Bool) {
        lock.lock()
        sourceCountersAvailable = sourceCountersAvailable || source
        bridgeCountersAvailable = bridgeCountersAvailable || bridge
        idleCountersAvailable = idleCountersAvailable || idleCallbacks
        readCountersAvailable = readCountersAvailable || localReads
        lock.unlock()
    }

    func recordRendererSourceWrite(staticBytes: UInt64?, transientBytes: UInt64?) {
        lock.lock()
        sourceCountersAvailable = true
        rendererSourceWrites += 1
        if let staticBytes {
            rendererStaticSourceWrites += 1
            rendererGeoJSONBytes += staticBytes
        }
        if let transientBytes {
            rendererTransientSourceWrites += 1
            rendererGeoJSONBytes += transientBytes
        }
        lock.unlock()
    }

    func recordRendererBridgeMessage(bytes: UInt64) {
        lock.lock()
        bridgeCountersAvailable = true
        rendererBridgeMessages += 1
        rendererBridgeBytes += bytes
        lock.unlock()
    }

    func recordRendererIdleCallback() {
        lock.lock()
        idleCountersAvailable = true
        rendererIdleCallbacks += 1
        lock.unlock()
    }

    func recordRendererLocalRead(bytes: UInt64) {
        lock.lock()
        readCountersAvailable = true
        rendererLocalReads += 1
        rendererLocalReadBytes += bytes
        lock.unlock()
    }

    func recordHarnessOverlaySubmission(payloadBytes: UInt64) {
        lock.lock()
        harnessOverlaySubmissions += 1
        harnessOverlayPayloadBytes += payloadBytes
        lock.unlock()
    }

    func recordHarnessCameraCommand() {
        lock.lock()
        harnessCameraCommands += 1
        lock.unlock()
    }

    func recordScriptedAction(expected: Bool, observed: Bool) {
        lock.lock()
        if expected { scriptedActionsExpected += 1 }
        if observed { scriptedActionsObserved += 1 }
        lock.unlock()
    }

    func recordMarkerLatency(milliseconds: Double) {
        guard milliseconds.isFinite, milliseconds >= 0 else { return }
        lock.lock()
        markerLatenciesMilliseconds.append(milliseconds)
        lock.unlock()
    }

    func snapshot() -> BatteryTestCounterSnapshot {
        lock.lock()
        let latencies = markerLatenciesMilliseconds
        let snapshot = BatteryTestCounterSnapshot(
            rendererSourceWrites: sourceCountersAvailable ? rendererSourceWrites : nil,
            rendererStaticSourceWrites: sourceCountersAvailable ? rendererStaticSourceWrites : nil,
            rendererTransientSourceWrites: sourceCountersAvailable ? rendererTransientSourceWrites : nil,
            rendererGeoJSONBytes: sourceCountersAvailable ? rendererGeoJSONBytes : nil,
            rendererBridgeMessages: bridgeCountersAvailable ? rendererBridgeMessages : nil,
            rendererBridgeBytes: bridgeCountersAvailable ? rendererBridgeBytes : nil,
            rendererIdleCallbacks: idleCountersAvailable ? rendererIdleCallbacks : nil,
            rendererLocalReads: readCountersAvailable ? rendererLocalReads : nil,
            rendererLocalReadBytes: readCountersAvailable ? rendererLocalReadBytes : nil,
            harnessOverlaySubmissions: harnessOverlaySubmissions,
            harnessOverlayPayloadBytes: harnessOverlayPayloadBytes,
            harnessCameraCommands: harnessCameraCommands,
            scriptedActionsExpected: scriptedActionsExpected,
            scriptedActionsObserved: scriptedActionsObserved,
            markerLatency: BatteryTestCounterSnapshot.latencySummary(of: latencies),
            markerLatencyMilliseconds: latencies
        )
        lock.unlock()
        return snapshot
    }
}

struct BatteryTestMetricMarker: Equatable, Codable, Sendable {
    var monotonicNanoseconds: UInt64
    var hostCPU: BatteryTestHostCPUSample
    var counters: BatteryTestCounterSnapshot

    static func capture(recorder: BatteryTestRendererMetricsSink, monotonicNanoseconds: UInt64) -> BatteryTestMetricMarker {
        BatteryTestMetricMarker(monotonicNanoseconds: monotonicNanoseconds,
                                hostCPU: .current(monotonicNanoseconds: monotonicNanoseconds),
                                counters: recorder.snapshot())
    }
}

/// Raw measured window. The rate fields are deliberately simple ratios; no
/// power, battery percentage, watt, or hour interpretation is attached here.
struct BatteryTestMetricWindow: Equatable, Codable, Sendable {
    var start: BatteryTestMetricMarker
    var end: BatteryTestMetricMarker

    var durationNanoseconds: UInt64 {
        end.monotonicNanoseconds >= start.monotonicNanoseconds ? end.monotonicNanoseconds - start.monotonicNanoseconds : 0
    }

    var durationSeconds: Double { Double(durationNanoseconds) / 1_000_000_000 }

    var hostCPUSeconds: Double? { start.hostCPU.delta(to: end.hostCPU) }

    var hostCPUMilliseconds: Double? { hostCPUSeconds.map { $0 * 1_000 } }

    var hostCPUMillisecondsPerMeasuredSecond: Double? {
        guard let hostCPUSeconds, durationSeconds > 0 else { return nil }
        return hostCPUSeconds * 1_000 / durationSeconds
    }

    var counterDelta: BatteryTestCounterSnapshot { start.counters.delta(to: end.counters) }
}
