import Foundation

// Production direction adapter smoke fixture. scripts/test-native.py compiles
// this file directly with TrailMap/RouteDirection.swift, so these assertions
// exercise the same canvas-to-analyzer conversion used by the renderers while
// the geometry algorithm itself remains in the standalone direction module.

private let originLongitude = -122.0
private let originLatitude = 37.0
private let metersPerDegreeLatitude = 111_132.954
private let metersPerDegreeLongitude = 111_132.954 * cos(originLatitude * .pi / 180)
private var assertions = 0
private var failures = 0

private func xy(_ x: Double, _ y: Double) -> [Double] {
    [originLongitude + x / metersPerDegreeLongitude,
     originLatitude + y / metersPerDegreeLatitude]
}

private func metersXY(_ coordinate: [Double]) -> (x: Double, y: Double) {
    ((coordinate[0] - originLongitude) * metersPerDegreeLongitude,
     (coordinate[1] - originLatitude) * metersPerDegreeLatitude)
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

private func segment(_ id: String, _ points: [[Double]], color: String = "#ff8800", dashed: Bool = false,
                     role: CanvasRouteDirectionRole = .route, visible: Bool = true,
                     joinsPrevious: Bool = false, protected: [[Double]] = []) -> CanvasRouteSegment {
    CanvasRouteSegment(id: id, color: color, coordinates: points, pointCoordinates: [],
                       visible: visible, dashed: dashed, directionRole: role,
                       directionProtectedCoordinates: protected, joinsPrevious: joinsPrevious)
}

private func analyze(_ segments: [CanvasRouteSegment], spacing: Double = 180, margin: Double = 35,
                     protected: [[Double]] = []) -> [CanvasDirectionAnchor] {
    CanvasRouteDirectionAdapter.anchors(segments: segments,
                                        additionalProtectedCoordinates: protected,
                                        spacingMeters: spacing,
                                        endpointMarginMeters: margin,
                                        sharedCorridorOffsetMeters: 1.75,
                                        protectedRadiusMeters: 28)
}

private func sortedX(_ anchors: [CanvasDirectionAnchor]) -> [Double] {
    anchors.map { metersXY($0.centerlineCoordinate).x }.sorted()
}

private func bearingIs(_ anchor: CanvasDirectionAnchor, _ expected: Double, tolerance: Double = 0.3) -> Bool {
    abs(anchor.bearing - expected) <= tolerance
}

private func testForwardReverseBearingsAndDeterminism() {
    let points = [xy(0, 0), xy(600, 0)]
    let forward = analyze([segment("forward", points)])
    check(forward.count == 3, "forward production spacing emits three anchors; got \(forward.count)")
    check(forward.allSatisfy { bearingIs($0, 90) }, "forward bearings travel east")
    check(forward.allSatisfy { $0.color == "#ff8800" }, "adapter preserves route color on anchors")
    check(forward.allSatisfy { !$0.isSharedOpposedCorridor && $0.lateralOffsetMeters == 0 },
          "ordinary point-to-point anchors are unshared and unoffset")
    for (anchor, expected) in zip(forward, [35.0, 215.0, 395.0]) {
        checkNear(metersXY(anchor.coordinate).x, expected, tolerance: 0.3,
                  "forward anchor \(anchor.id) follows accumulated arclength")
    }

    let reverse = analyze([segment("reverse", points.reversed())])
    check(reverse.count == 3, "reverse production spacing emits three anchors; got \(reverse.count)")
    check(reverse.allSatisfy { bearingIs($0, 270) }, "reverse bearings travel west, proving stored order is direction")
    check(forward == analyze([segment("forward", points)]), "repeated geographic derivation is deterministic")

    let planarFragment = RouteDirectionPlanarFragment(
        id: "planar", points: [.init(x: 0, y: 0), .init(x: 600, y: 0)],
        colorHex: "#ff8800", continuityBefore: .broken)
    let options = RouteDirectionOptions(anchorSpacingMeters: 180,
                                        endpointMarginMeters: 35,
                                        sharedCorridorOffsetMeters: 1.75,
                                        anchorYieldRadiusMeters: 2.5,
                                        minimumEdgeLengthMeters: 0.01,
                                        joinToleranceMeters: 0.05)
    let planarFirst = RouteDirectionPlanarAnalyzer.analyze(fragments: [planarFragment], options: options)
    let planarSecond = RouteDirectionPlanarAnalyzer.analyze(fragments: [planarFragment], options: options)
    check(planarFirst == planarSecond, "repeated planar derivation is deterministic")
    check(planarFirst.anchors.count == 3, "planar control uses the same arclength spacing; got \(planarFirst.anchors.count)")
    check(planarFirst.anchors.allSatisfy { abs($0.tangentX - 1) < 0.001 && abs($0.tangentY) < 0.001 },
          "planar adapter preserves caller-plane tangents rather than converting them to map bearings")
}

private func testUnequalVertices() {
    let points = [xy(0, 0), xy(5, 0), xy(7, 0), xy(9, 0), xy(10, 0),
                  xy(300, 0), xy(301, 0), xy(600, 0)]
    let anchors = analyze([segment("unequal", points)])
    check(anchors.count == 3, "unequal source vertices do not alter anchor count; got \(anchors.count)")
    for (anchor, expected) in zip(anchors, [35.0, 215.0, 395.0]) {
        checkNear(metersXY(anchor.coordinate).x, expected, tolerance: 0.3,
                  "unequal-vertex anchor \(anchor.id) is sampled by distance rather than vertex index")
    }
}

private func testDashedDirectEligibilityAndGuideExclusion() {
    let points = [xy(0, 0), xy(600, 0)]
    let dashedDirect = analyze([segment("direct", points, dashed: true)])
    check(dashedDirect.count == 3, "dashed direct route ink remains arrow eligible; got \(dashedDirect.count)")
    check(dashedDirect.allSatisfy { bearingIs($0, 90) }, "dashed direct arrows keep stored direction")

    let guideAnalysis = CanvasRouteDirectionAdapter.analyze(segments: [
        segment("move-guide", points, dashed: true, role: .guide),
        segment("suppressed", points, role: .suppressed)
    ])
    check(guideAnalysis.anchors.isEmpty, "transient guides and explicitly suppressed fragments emit no anchors")
    check(guideAnalysis.result.excludedFragmentIDs == ["move-guide", "suppressed"],
          "adapter preserves excluded production fragment diagnostics in input order")
    check(guideAnalysis.fragments.map(\.role) == [.transientMoveGuide, .nonRoute],
          "canvas guide/suppressed roles convert to standalone non-route roles")
}

private func testCanvasConversionTraversalAndContinuousColors() {
    let rows = [
        segment("route-a", [xy(0, 0), xy(100, 0)]),
        segment("move-guide", [xy(0, 10), xy(100, 10)], dashed: true, role: .guide, joinsPrevious: true),
        segment("suppressed", [xy(0, 20), xy(100, 20)], role: .suppressed),
        segment("hidden", [xy(0, 30), xy(100, 30)], visible: false)
    ]
    let fragments = CanvasRouteDirectionAdapter.inputFragments(from: rows)
    check(fragments.count == rows.count,
          "production conversion preserves hidden/ineligible rows as ordinal continuity breaks")
    check(fragments.map(\.continuityBefore) == [.broken, .continuous, .broken, .broken],
          "joinsPrevious is the only continuity input")
    check(fragments.allSatisfy { $0.traversalID == CanvasRouteDirectionAdapter.defaultTraversalID },
          "one active route/draft uses one stable default traversal identity")
    let custom = CanvasRouteDirectionAdapter.inputFragments(from: rows, traversalID: "route-42")
    check(custom.allSatisfy { $0.traversalID == "route-42" },
          "a caller-supplied traversal identity overrides the single-active-route default")

    let continuousAnalysis = CanvasRouteDirectionAdapter.analyze(segments: [
        segment("color-a", [xy(0, 0), xy(150, 0)], color: "#111111"),
        segment("color-b", [xy(150, 0), xy(400, 0)], color: "#222222", joinsPrevious: true)
    ], spacingMeters: 100, endpointMarginMeters: 20)
    check(continuousAnalysis.result.runs.count == 1,
          "different-colored touching fragments join geometrically when continuity is explicit")
    check(continuousAnalysis.result.runs.first?.sources.map(\.colorHex) == ["#111111", "#222222"],
          "joined run keeps per-fragment color provenance separate")
    check(continuousAnalysis.anchors.contains { abs(metersXY($0.centerlineCoordinate).x - 20) < 0.2 && $0.color == "#111111" },
          "first-leg renderer anchors keep the first canvas color")
    check(continuousAnalysis.anchors.contains { abs(metersXY($0.centerlineCoordinate).x - 320) < 0.2 && $0.color == "#222222" },
          "second-leg renderer anchors keep the second canvas color after the joined boundary")
}

private func testContinuityGapsAndInvalidCoordinates() {
    let hiddenOnly = analyze([segment("hidden", [xy(0, 0), xy(600, 0)], visible: false)], spacing: 100, margin: 20)
    check(hiddenOnly.isEmpty, "hidden route fragments produce no direction anchors")

    let continuous = analyze([
        segment("touch-a", [xy(0, 0), xy(150, 0)]),
        segment("touch-b", [xy(150, 0), xy(400, 0)], joinsPrevious: true)
    ], spacing: 100, margin: 20)
    check(continuous.count == 4, "touching continuous fragments join into one arclength run; got \(continuous.count)")
    for (actual, expected) in zip(sortedX(continuous), [20.0, 120.0, 220.0, 320.0]) {
        checkNear(actual, expected, tolerance: 0.2, "joined continuous anchors share one arclength phase")
    }

    let touchingButBroken = analyze([
        segment("broken-a", [xy(0, 0), xy(150, 0)]),
        segment("broken-b", [xy(150, 0), xy(400, 0)])
    ], spacing: 100, margin: 20)
    check(touchingButBroken.count == 5, "touching fragments without explicit continuity keep independent phases; got \(touchingButBroken.count)")
    for (actual, expected) in zip(sortedX(touchingButBroken), [20.0, 120.0, 170.0, 270.0, 370.0]) {
        checkNear(actual, expected, tolerance: 0.2, "explicitly broken continuity restarts arclength phase")
    }

    let hiddenBreak = analyze([
        segment("before-hidden", [xy(0, 0), xy(150, 0)]),
        segment("hidden-break", [xy(150, 0), xy(150, 0)], visible: false),
        segment("after-hidden", [xy(150, 0), xy(400, 0)], joinsPrevious: true)
    ], spacing: 100, margin: 20)
    check(hiddenBreak.count == 5, "a hidden fragment breaks continuity even when endpoints touch; got \(hiddenBreak.count)")
    for (actual, expected) in zip(sortedX(hiddenBreak), [20.0, 120.0, 170.0, 270.0, 370.0]) {
        checkNear(actual, expected, tolerance: 0.2, "hidden break restarts arclength phase after the hidden fragment")
    }

    let invalidLine = [xy(0, 0), xy(200, 0), [Double.nan, 0.0], xy(300, 0), xy(500, 0)]
    let invalid = analyze([segment("invalid", invalidLine)], spacing: 100, margin: 20)
    check(invalid.count == 4, "invalid coordinates split rather than compacting through the hole; got \(invalid.count)")
    for (actual, expected) in zip(sortedX(invalid), [20.0, 120.0, 320.0, 420.0]) {
        checkNear(actual, expected, tolerance: 0.2, "invalid split preserves valid side anchors without bridging")
    }
    check(!invalid.contains { let x = metersXY($0.centerlineCoordinate).x; return x > 200 && x < 300 },
          "no anchor lies inside the invalid-coordinate gap")

    let disconnected = analyze([
        segment("gap-a", [xy(0, 0), xy(200, 0)]),
        segment("gap-b", [xy(300, 0), xy(500, 0)], joinsPrevious: true)
    ], spacing: 100, margin: 20)
    check(disconnected.count == 4, "a disconnected gap is not bridged even when continuity is requested; got \(disconnected.count)")
    for (actual, expected) in zip(sortedX(disconnected), [20.0, 120.0, 320.0, 420.0]) {
        checkNear(actual, expected, tolerance: 0.2, "disconnected fragments retain independent arclength phases")
    }
    check(!disconnected.contains { let x = metersXY($0.centerlineCoordinate).x; return x > 200 && x < 300 },
          "no synthetic anchor lies in the disconnected gap")
}

private func testExactOutAndBackAlternatingCorridor() {
    // Total length 240 m is an exact multiple of the 30 m test spacing, so
    // outbound and return candidates are co-located unless corridor resolution
    // alternates directions in spatial order. This is the production adapter
    // regression for the canonical arrow behavior.
    let outAndBack = [xy(0, 0), xy(30, 0), xy(60, 0), xy(90, 0), xy(120, 0),
                      xy(90, 0), xy(60, 0), xy(30, 0), xy(0, 0)]
    let analysis = CanvasRouteDirectionAdapter.analyze(segments: [segment("out-back", outAndBack)],
                                                       spacingMeters: 30,
                                                       endpointMarginMeters: 15,
                                                       sharedCorridorOffsetMeters: 1.75,
                                                       protectedRadiusMeters: 28)
    let anchors = analysis.anchors
    check(anchors.count == 4, "exact out-and-back emits alternating corridor anchors; got \(anchors.count)")
    check(analysis.result.suppressedAnchors.filter { $0.reason == .opposedCorridorAlternation }.count == 4,
          "phase-collided out-and-back candidates are explicit diagnostics rather than disappearing")
    check(anchors.allSatisfy(\.isSharedOpposedCorridor), "exact out-and-back anchors are marked as shared corridor")
    check(anchors.filter { bearingIs($0, 90) }.count == 2, "exact out-and-back has two outbound/east chevrons")
    check(anchors.filter { bearingIs($0, 270) }.count == 2, "exact out-and-back has two return/west chevrons")
    check(anchors.filter { bearingIs($0, 90) }.allSatisfy { metersXY($0.coordinate).y > 0 },
          "outbound corridor chevrons offset to their own left side")
    check(anchors.filter { bearingIs($0, 270) }.allSatisfy { metersXY($0.coordinate).y < 0 },
          "return corridor chevrons offset to the opposite physical side")
    check(anchors.allSatisfy { abs($0.lateralOffsetMeters - 1.75) < 0.001 },
          "production adapter passes the configured corridor offset through unchanged")

    let ordered = anchors.sorted { metersXY($0.centerlineCoordinate).x < metersXY($1.centerlineCoordinate).x }
    let bearings = ordered.map { bearingIs($0, 90) ? 90 : 270 }
    check(bearings == [90, 270, 90, 270], "spatially ordered out-and-back chevrons alternate direction; got \(bearings)")
    let uniqueX = Set(ordered.map { round(metersXY($0.centerlineCoordinate).x * 10) / 10 })
    check(uniqueX.count == 4, "alternation keeps one direction at each longitudinal corridor position")
}

private func testSwitchbackCounterexample() {
    let switchback = [xy(0, 0), xy(400, 0), xy(410, 4), xy(400, 8), xy(0, 8)]
    let anchors = analyze([segment("switchback", switchback)])
    check(anchors.count > 3, "switchback emits anchors on both long legs; got \(anchors.count)")
    check(anchors.allSatisfy { !$0.isSharedOpposedCorridor }, "8 m separated switchback legs are not classified as a retraced corridor")
    check(anchors.allSatisfy { $0.lateralOffsetMeters == 0 }, "switchback anchors are not corridor-offset")
    check(anchors.contains { bearingIs($0, 90) } && anchors.contains { bearingIs($0, 270) },
          "switchback preserves each leg's own opposed bearing without corridor reclassification")
}

private func testControlAdditionalAndEndpointExclusion() {
    let control = xy(220, 0)
    let pinLike = xy(420, 0)
    let productionAnalysis = CanvasRouteDirectionAdapter.analyze(
        segments: [segment("controlled", [xy(0, 0), xy(600, 0)], protected: [control])],
        additionalProtectedCoordinates: [pinLike],
        spacingMeters: 100,
        endpointMarginMeters: 20,
        sharedCorridorOffsetMeters: 1.75,
        protectedRadiusMeters: 28
    )
    let anchors = productionAnalysis.anchors
    check(anchors.count == 4, "control and renderer exclusion zones remove only covered anchors; got \(anchors.count)")
    check(productionAnalysis.exclusions.count == 2,
          "one control protection and one renderer protection become exactly two no-arrow zones")
    check(!anchors.contains { abs(metersXY($0.centerlineCoordinate).x - 220) <= 28 },
          "route control point protection suppresses its covered anchor")
    check(!anchors.contains { abs(metersXY($0.centerlineCoordinate).x - 420) <= 28 },
          "renderer-supplied protection suppresses its covered anchor")
    check(anchors.contains { abs(metersXY($0.centerlineCoordinate).x - 120) < 0.2 },
          "anchor before the control exclusion survives")
    check(anchors.contains { abs(metersXY($0.centerlineCoordinate).x - 320) < 0.2 },
          "anchor after the control exclusion survives")
    check(!anchors.contains { metersXY($0.centerlineCoordinate).x < 19.5 },
          "start endpoint margin excludes arrows before the first legal position")
    check(!anchors.contains { metersXY($0.centerlineCoordinate).x > 580.5 },
          "finish endpoint margin excludes arrows after the last legal position")
}

private func runAll() {
    testForwardReverseBearingsAndDeterminism()
    testUnequalVertices()
    testDashedDirectEligibilityAndGuideExclusion()
    testCanvasConversionTraversalAndContinuousColors()
    testContinuityGapsAndInvalidCoordinates()
    testExactOutAndBackAlternatingCorridor()
    testSwitchbackCounterexample()
    testControlAdditionalAndEndpointExclusion()

    print("ProductionRouteDirectionSmoke: \(assertions) assertions, \(failures) failure(s)")
    if failures > 0 { exit(1) }
}

@main
enum ProductionRouteDirectionSmokeMain {
    static func main() {
        runAll()
    }
}
