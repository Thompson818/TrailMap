import Foundation

// Self-contained smoke/fixture executable. It intentionally avoids XCTest so
// it can be compiled directly with:
//   xcrun swiftc TrailMap/RouteDirection.swift Tests/RouteDirectionSmoke.swift -o /tmp/RouteDirectionSmoke

private let earthRadius = 6_371_008.8
private let originLongitude = -122.0
private let originLatitude = 37.0
private var failures = 0
private var assertions = 0

private func xy(_ x: Double, _ y: Double) -> [Double] {
    let latitude = originLatitude + (y / earthRadius) * 180 / .pi
    let longitude = originLongitude + (x / (earthRadius * cos(originLatitude * .pi / 180))) * 180 / .pi
    return [longitude, latitude]
}

private func metersXY(_ coordinate: RouteDirectionCoordinate) -> (x: Double, y: Double) {
    var delta = coordinate.longitude - originLongitude
    while delta > 180 { delta -= 360 }
    while delta < -180 { delta += 360 }
    let x = delta * .pi / 180 * earthRadius * cos(originLatitude * .pi / 180)
    let y = (coordinate.latitude - originLatitude) * .pi / 180 * earthRadius
    return (x, y)
}

private func check(_ condition: Bool, _ message: String, file: String = #fileID, line: Int = #line) {
    assertions += 1
    if !condition {
        failures += 1
        print("FAIL \(file):\(line): \(message)")
    }
}

private func checkNear(_ actual: Double, _ expected: Double, tolerance: Double, _ message: String, file: String = #fileID, line: Int = #line) {
    assertions += 1
    if abs(actual - expected) > tolerance {
        failures += 1
        print("FAIL \(file):\(line): \(message); expected \(expected), got \(actual), tolerance \(tolerance)")
    }
}

private func lineFragment(id: String, traversalID: String = "route", points: [[Double]],
                          continuity: RouteDirectionContinuity = .continuous,
                          role: RouteDirectionRole = .route,
                          visible: Bool = true,
                          color: String? = "#ff8800") -> RouteDirectionInputFragment {
    RouteDirectionInputFragment(id: id, traversalID: traversalID, coordinates: points,
                                colorHex: color, visible: visible, role: role,
                                continuityBefore: continuity)
}

private func options(spacing: Double = 30) -> RouteDirectionOptions {
    RouteDirectionOptions(
        anchorSpacingMeters: spacing,
        endpointMarginMeters: spacing / 2,
        corridorLateralToleranceMeters: 2.5,
        opposedTangentDotThreshold: -0.94,
        minimumSharedCorridorLengthMeters: max(6, spacing * 0.4),
        corridorProbeSpacingMeters: max(1, spacing / 10),
        sharedCorridorOffsetMeters: 1.75,
        anchorYieldRadiusMeters: 2.5,
        minimumEdgeLengthMeters: 0.01,
        joinToleranceMeters: 0.05
    )
}

private func bearings(_ result: RouteDirectionResult) -> [Double] {
    result.anchors.map { $0.tangent.bearingRadiansClockwiseFromNorth }
}

private func testForwardReverseControl() {
    let forwardPoints = [xy(0, 0), xy(120, 0)]
    let forward = RouteDirectionAnalyzer.analyze(fragments: [lineFragment(id: "forward", points: forwardPoints)], options: options())
    check(forward.runs.count == 1, "forward control emits one run")
    check(forward.anchors.count == 4, "forward control spacing emits four anchors; got \(forward.anchors.count)")
    check(forward.anchors.allSatisfy { $0.tangent.east > 0.99 && abs($0.tangent.north) < 0.01 },
          "forward control tangents travel east")
    check(forward.anchors.allSatisfy { !$0.isSharedOpposedCorridor }, "single non-retracing forward line is not shared")

    let reverse = RouteDirectionAnalyzer.analyze(fragments: [lineFragment(id: "reverse", points: forwardPoints.reversed())], options: options())
    check(reverse.anchors.count == 4, "reverse control spacing emits four anchors; got \(reverse.anchors.count)")
    check(reverse.anchors.allSatisfy { $0.tangent.east < -0.99 && abs($0.tangent.north) < 0.01 },
          "reverse control tangents travel west, proving stored order is direction")
    check(reverse.anchors.allSatisfy { !$0.isSharedOpposedCorridor }, "single non-retracing reverse line is not shared")
    check(forward == RouteDirectionAnalyzer.analyze(fragments: [lineFragment(id: "forward", points: forwardPoints)], options: options()),
          "analysis is deterministic for identical input")
}

private func testUnequalVertexSpacing() {
    let points = [xy(0, 0), xy(5, 0), xy(7, 0), xy(9, 0), xy(10, 0), xy(50, 0), xy(51, 0), xy(120, 0)]
    let result = RouteDirectionAnalyzer.analyze(fragments: [lineFragment(id: "unequal", points: points)], options: options())
    check(result.anchors.count == 4, "unequal vertices do not change anchor count; got \(result.anchors.count)")
    let expected = [15.0, 45.0, 75.0, 105.0]
    for (anchor, x) in zip(result.anchors, expected) {
        checkNear(metersXY(anchor.centerlineCoordinate).x, x, tolerance: 0.15,
                  "anchor \(anchor.id) is sampled by accumulated distance rather than vertex index")
    }
}

private func testGapsInvalidCoordinatesAndRepeatedPoints() {
    let first = lineFragment(id: "gap-a", points: [xy(0, 0), xy(60, 0)])
    let second = lineFragment(id: "gap-b", points: [xy(100, 0), xy(160, 0)])
    let gaps = RouteDirectionAnalyzer.analyze(fragments: [first, second], options: options())
    check(gaps.runs.count == 2, "disconnected fragments are not bridged; got \(gaps.runs.count) runs")
    check(gaps.runs.allSatisfy { $0.lengthMeters < 61 }, "no synthetic geometry spans the 40 m gap")
    check(!gaps.anchors.contains(where: {
        let x = metersXY($0.centerlineCoordinate).x
        return x > 60 && x < 100
    }), "no anchor lies in or across the disconnected gap")

    var invalidLine = [xy(0, 20), xy(60, 20), [Double.nan, 20], xy(100, 20), xy(160, 20)]
    invalidLine.insert([xy(100, 20)[0]], at: 3) // malformed one-element coordinate is invalid input
    let invalid = RouteDirectionAnalyzer.analyze(fragments: [lineFragment(id: "invalid", points: invalidLine)], options: options())
    check(invalid.runs.count == 2, "invalid coordinates split a line rather than compacting through holes; got \(invalid.runs.count)")
    check(invalid.runs.allSatisfy { abs($0.lengthMeters - 60) < 0.2 }, "invalid split preserves valid side lengths")

    let repeated = RouteDirectionAnalyzer.analyze(
        fragments: [lineFragment(id: "repeated", points: [xy(0, 40), xy(0, 40), xy(30, 40), xy(30, 40), xy(120, 40)])],
        options: options()
    )
    check(repeated.runs.count == 1, "repeated points remain one continuous run")
    checkNear(repeated.runs.first?.lengthMeters ?? -1, 120, tolerance: 0.1,
              "zero-length repeated edges are dropped without shortening the valid line")
    check(repeated.runs.first?.coordinates.count == 3, "adjacent repeated coordinates are collapsed once; got \(repeated.runs.first?.coordinates.count ?? -1)")
}

private func testVisibilityRolesAndJoining() {
    let hidden = lineFragment(id: "hidden", points: [xy(0, 0), xy(100, 0)], visible: false)
    let guide = lineFragment(id: "move-guide", points: [xy(0, 10), xy(100, 10)], role: .transientMoveGuide)
    let annotation = lineFragment(id: "annotation", points: [xy(0, 20), xy(100, 20)], role: .nonRoute)
    let excluded = RouteDirectionAnalyzer.analyze(fragments: [hidden, guide, annotation], options: options())
    check(excluded.runs.isEmpty && excluded.anchors.isEmpty, "hidden, move-guide, and non-route fragments yield no arrows")
    check(excluded.excludedFragmentIDs == ["hidden", "move-guide", "annotation"],
          "excluded fragment IDs preserve explicit role/visibility diagnostics")

    let joined = RouteDirectionAnalyzer.analyze(fragments: [
        lineFragment(id: "touch-a", points: [xy(0, 0), xy(60, 0)], color: "#111111"),
        lineFragment(id: "touch-b", points: [xy(60, 0), xy(120, 0)], color: "#222222")
    ], options: options())
    check(joined.runs.count == 1, "adjacent touching unbroken fragments join; got \(joined.runs.count)")
    checkNear(joined.runs.first?.lengthMeters ?? -1, 120, tolerance: 0.1, "joined touch run length")
    check(joined.runs.first?.sources.map(\.colorHex) == ["#111111", "#222222"],
          "joined run keeps per-fragment color provenance separate")

    let broken = RouteDirectionAnalyzer.analyze(fragments: [
        lineFragment(id: "touch-a", points: [xy(0, 0), xy(60, 0)]),
        lineFragment(id: "touch-b", points: [xy(60, 0), xy(120, 0)], continuity: .broken)
    ], options: options())
    check(broken.runs.count == 2, "explicit broken continuity prevents joining even when endpoints touch")
}

private func testSharpBendLocalTangent() {
    let bend = [xy(0, 0), xy(60, 0), xy(60, 60)]
    let result = RouteDirectionAnalyzer.analyze(fragments: [lineFragment(id: "bend", points: bend)],
                                                options: options(spacing: 20))
    check(result.anchors.count == 6, "L bend emits anchors before and after bend; got \(result.anchors.count)")
    check(result.anchors.prefix(3).allSatisfy { $0.tangent.east > 0.99 },
          "pre-bend tangent is east, not a start/finish endpoint bearing")
    check(result.anchors.suffix(3).allSatisfy { $0.tangent.north > 0.99 },
          "post-bend tangent is north, not a start/finish endpoint bearing")
}

private func testCloseParallelSwitchbacksNotRetraced() {
    // Lower and upper legs are anti-parallel but separated by 8 m, well beyond
    // the tight near-coincident corridor tolerance.
    let switchback = [xy(0, 0), xy(100, 0), xy(104, 4), xy(100, 8), xy(0, 8)]
    let result = RouteDirectionAnalyzer.analyze(fragments: [lineFragment(id: "switchback", points: switchback)], options: options())
    check(result.anchors.count > 3, "switchback emits anchors")
    check(result.anchors.allSatisfy { !$0.isSharedOpposedCorridor },
          "close parallel switchbacks are not classified as a retraced corridor")
    check(!result.suppressedAnchors.contains { $0.reason == .opposedCorridorAlternation },
          "switchback does not use opposed-corridor alternation suppression")
}

private func testIsolatedCrossingNotCorridorSuppressed() {
    // The first and last diagonals cross once near (40,40) at roughly a right angle.
    let crossing = [xy(0, 0), xy(80, 80), xy(80, 0), xy(0, 80)]
    let result = RouteDirectionAnalyzer.analyze(fragments: [lineFragment(id: "crossing", points: crossing)], options: options())
    check(result.anchors.count > 5, "crossing route emits anchors on multiple legs")
    check(result.anchors.allSatisfy { !$0.isSharedOpposedCorridor },
          "isolated crossing is not classified as an opposed shared corridor")
    check(!result.suppressedAnchors.contains { $0.reason == .opposedCorridorAlternation },
          "isolated crossing does not trigger corridor alternation suppression")
    check(result.anchors.contains { $0.tangent.east > 0.5 && $0.tangent.north > 0.5 },
          "crossing keeps northeast leg direction")
    check(result.anchors.contains { $0.tangent.east < -0.5 && $0.tangent.north > 0.5 },
          "crossing keeps northwest leg direction")
}

private func testOutAndBackAlternatesBothDirections() {
    // Exact phase collision: total length 240 is a multiple of 30 m spacing,
    // so outbound and inbound candidate positions are co-located without a
    // corridor-aware alternating pass.
    let outAndBack = [xy(0, 0), xy(30, 0), xy(60, 0), xy(90, 0), xy(120, 0),
                      xy(90, 0), xy(60, 0), xy(30, 0), xy(0, 0)]
    let result = RouteDirectionAnalyzer.analyze(fragments: [lineFragment(id: "out-back", points: outAndBack)], options: options())
    check(result.anchors.count == 4, "out-and-back keeps alternating anchors at four corridor positions; got \(result.anchors.count)")
    check(result.suppressedAnchors.filter { $0.reason == .opposedCorridorAlternation }.count == 4,
          "out-and-back explicitly records four phase-collision suppressions")
    check(result.anchors.allSatisfy { $0.isSharedOpposedCorridor }, "out-and-back anchors are marked as shared corridor")
    check(result.anchors.allSatisfy { abs($0.lateralOffsetMeters - 1.75) < 0.001 },
          "out-and-back accepted anchors carry the corridor side offset magnitude")

    let ordered = result.anchors.sorted {
        metersXY($0.centerlineCoordinate).x < metersXY($1.centerlineCoordinate).x
    }
    let signs = ordered.map { $0.tangent.east > 0 ? 1 : -1 }
    check(signs == [1, -1, 1, -1], "opposed arrows alternate along spatial corridor order; got \(signs)")
    check(signs.contains(1) && signs.contains(-1), "out-and-back represents both stored directions")
    let uniqueX = Set(ordered.map { round(metersXY($0.centerlineCoordinate).x * 10) / 10 })
    check(uniqueX.count == 4, "alternation chooses one direction per co-located longitudinal position")
}

private func testNearCoincidentAndNaturallyPhasedOutAndBack() {
    // A realistic near-coincident return: parallel vertices are not exactly
    // coincident, the turnaround is offset, and return vertex spacing differs.
    let near = [
        xy(0, 10), xy(40, 10), xy(80, 10), xy(120, 10),
        xy(120, 11.5), xy(75, 11.5), xy(35, 11.5), xy(0, 11.5)
    ]
    let nearResult = RouteDirectionAnalyzer.analyze(fragments: [lineFragment(id: "near-out-back", points: near)], options: options())
    let nearShared = nearResult.anchors.filter { $0.isSharedOpposedCorridor }
    check(nearShared.count >= 4, "near-coincident out-and-back keeps shared-corridor anchors; got \(nearShared.count)")
    check(nearShared.contains { $0.tangent.east > 0.5 } && nearShared.contains { $0.tangent.east < -0.5 },
          "near-coincident out-and-back keeps both travel directions")
    check(nearShared.allSatisfy { abs($0.lateralOffsetMeters) > 0.1 },
          "near-coincident shared anchors receive lateral side offsets")

    // Total length 200 is not a multiple of the 30 m spacing, so the two
    // passes naturally interleave without co-located candidates. The resolver
    // should retain all six alternating positions rather than over-suppress.
    let natural = [xy(0, 30), xy(100, 30), xy(0, 30)]
    let naturalResult = RouteDirectionAnalyzer.analyze(fragments: [lineFragment(id: "natural-out-back", points: natural)], options: options())
    check(naturalResult.anchors.count == 6,
          "naturally interleaved out-and-back retains all six anchor positions; got \(naturalResult.anchors.count)")
    let naturalOrdered = naturalResult.anchors.sorted {
        metersXY($0.centerlineCoordinate).x < metersXY($1.centerlineCoordinate).x
    }
    let naturalSigns = naturalOrdered.map { $0.tangent.east > 0 ? 1 : -1 }
    check(naturalSigns == [1, -1, 1, -1, 1, -1],
          "naturally interleaved out-and-back remains alternating; got \(naturalSigns)")
}

private func testShallowIsolatedCrossingNotCorridorSuppressed() {
    // Two 120 m lines cross at a shallow 20 degree geometric angle (directions
    // 160 degrees apart). They are close for several probes but do not retrace
    // one another; the tightened opposed-tangent test must not call this a corridor.
    func orientedLine(centerX: Double, centerY: Double, angleDegrees: Double, halfLength: Double) -> [[Double]] {
        let angle = angleDegrees * .pi / 180
        let dx = cos(angle) * halfLength
        let dy = sin(angle) * halfLength
        return [xy(centerX - dx, centerY - dy), xy(centerX + dx, centerY + dy)]
    }
    let first = lineFragment(id: "shallow-a", points: orientedLine(centerX: 60, centerY: 60, angleDegrees: 10, halfLength: 60))
    let second = lineFragment(id: "shallow-b", points: orientedLine(centerX: 60, centerY: 60, angleDegrees: 170, halfLength: 60))
    let result = RouteDirectionAnalyzer.analyze(fragments: [first, second], options: options())
    check(result.anchors.count >= 6, "shallow crossing lines retain anchors; got \(result.anchors.count)")
    check(result.anchors.allSatisfy { !$0.isSharedOpposedCorridor },
          "shallow isolated crossing is not misclassified as an opposed shared corridor")
    check(!result.suppressedAnchors.contains { $0.reason == .opposedCorridorAlternation },
          "shallow isolated crossing has no corridor alternation suppression")
}

private func testLoopAndLollipop() {
    let loop = [xy(0, 0), xy(80, 0), xy(80, 80), xy(0, 80), xy(0, 0)]
    let loopResult = RouteDirectionAnalyzer.analyze(fragments: [lineFragment(id: "loop", points: loop)], options: options())
    check(loopResult.runs.first?.isClosed == true, "loop closure is recognized")
    check(loopResult.anchors.count > 5, "loop preserves sparse anchors around the circuit")
    check(loopResult.anchors.allSatisfy { !$0.isSharedOpposedCorridor },
          "widely separated loop sides are not false out-and-back corridors")

    // A 100 m stem leads to a rectangular loop, then retraces the stem. Loop
    // sides are 40 m apart, so only the stem should be shared.
    let lollipop = [
        xy(0, 0), xy(50, 0), xy(100, 0),
        xy(140, 0), xy(140, 40), xy(100, 40), xy(100, 0),
        xy(50, 0), xy(0, 0)
    ]
    let result = RouteDirectionAnalyzer.analyze(fragments: [lineFragment(id: "lollipop", points: lollipop)], options: options())
    let shared = result.anchors.filter { $0.isSharedOpposedCorridor }
    let unshared = result.anchors.filter { !$0.isSharedOpposedCorridor }
    check(shared.count >= 2, "lollipop stem keeps shared-corridor arrows; got \(shared.count)")
    check(shared.contains { $0.tangent.east > 0.5 } && shared.contains { $0.tangent.east < -0.5 },
          "lollipop stem represents both outbound and return directions")
    check(unshared.count >= 3, "lollipop loop retains ordinary anchors outside the stem; got \(unshared.count)")
    check(unshared.contains { abs(metersXY($0.centerlineCoordinate).y - 40) < 2 || metersXY($0.centerlineCoordinate).x > 100 },
          "at least one unshared lollipop anchor is on the loop rather than the stem")
}

private func testIndependentRoutesOverlapIsNotRoundTrip() {
    let forward = lineFragment(id: "route-a", traversalID: "route-a", points: [xy(0, 0), xy(120, 0)])
    let reverse = lineFragment(id: "route-b", traversalID: "route-b", points: [xy(120, 0), xy(0, 0)])
    let result = RouteDirectionAnalyzer.analyze(fragments: [forward, reverse], options: options())
    check(result.runs.count == 2, "independent traversals remain separate runs")
    check(result.anchors.allSatisfy { !$0.isSharedOpposedCorridor },
          "overlap between different traversal IDs is not treated as one round trip")
    check(result.anchors.contains { $0.tangent.east > 0.5 } && result.anchors.contains { $0.tangent.east < -0.5 },
          "both independent overlapping routes keep their direction chevrons")
}

private func testExclusionZone() {
    let result = RouteDirectionAnalyzer.analyze(
        fragments: [lineFragment(id: "excluded-line", points: [xy(0, 0), xy(120, 0)])],
        exclusions: [RouteDirectionExclusion(id: "pin", coordinate: RouteDirectionCoordinate(xy(45, 0))!, radiusMeters: 5)],
        options: options()
    )
    check(result.suppressedAnchors.contains { $0.reason == .exclusionZone && $0.detail == "exclusion:pin" },
          "pin/selected-marker exclusion suppresses only the covered anchor")
    check(result.anchors.count == 3, "other anchors survive exclusion; got \(result.anchors.count)")
    check(!result.anchors.contains(where: { abs(metersXY($0.centerlineCoordinate).x - 45) < 5 }),
          "no accepted anchor remains inside exclusion zone")
}

private func testPlanarPDFStyleAdapter() {
    func p(_ x: Double, _ y: Double) -> RouteDirectionPlanarPoint { RouteDirectionPlanarPoint(x: x, y: y) }
    let outAndBack = [p(0, 0), p(120, 0), p(0, 0)]
    let result = RouteDirectionPlanarAnalyzer.analyze(fragments: [
        RouteDirectionPlanarFragment(id: "pdf-out-back", points: outAndBack)
    ], options: options())
    check(result.anchors.count == 4, "planar out-and-back alternates at four positions; got \(result.anchors.count)")
    let ordered = result.anchors.sorted { $0.centerlineX < $1.centerlineX }
    let signs = ordered.map { $0.tangentX > 0 ? 1 : -1 }
    check(signs == [1, -1, 1, -1], "planar adapter preserves the same opposed-corridor alternation; got \(signs)")
    check(result.anchors.allSatisfy { abs($0.centerlineY) < 0.01 },
          "planar adapter returns centerline coordinates in caller sheet units")

    let split = RouteDirectionPlanarAnalyzer.analyze(fragments: [
        RouteDirectionPlanarFragment(id: "pdf-invalid", points: [p(0, 10), p(60, 10), p(.nan, 10), p(100, 10), p(160, 10)])
    ], options: options())
    check(split.runs.count == 2, "planar invalid/nonfinite projection points split without bridging; got \(split.runs.count)")
}

private func runAll() {
    testForwardReverseControl()
    testUnequalVertexSpacing()
    testGapsInvalidCoordinatesAndRepeatedPoints()
    testVisibilityRolesAndJoining()
    testSharpBendLocalTangent()
    testCloseParallelSwitchbacksNotRetraced()
    testIsolatedCrossingNotCorridorSuppressed()
    testOutAndBackAlternatesBothDirections()
    testNearCoincidentAndNaturallyPhasedOutAndBack()
    testShallowIsolatedCrossingNotCorridorSuppressed()
    testLoopAndLollipop()
    testIndependentRoutesOverlapIsNotRoundTrip()
    testExclusionZone()
    testPlanarPDFStyleAdapter()

    print("RouteDirectionSmoke: \(assertions) assertions, \(failures) failure(s)")
    if failures > 0 { exit(1) }
}

@main
enum RouteDirectionSmokeMain {
    static func main() {
        runAll()
    }
}
