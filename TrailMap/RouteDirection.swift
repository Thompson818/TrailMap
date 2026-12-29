import Foundation

// MARK: - Public input model

/// WGS84 longitude/latitude used by the direction geometry pipeline.
/// The type deliberately has no CoreLocation dependency so it can be tested
/// and reused by vector, web-renderer, and PDF adapters.
public struct RouteDirectionCoordinate: Equatable, Hashable, Sendable {
    public let longitude: Double
    public let latitude: Double

    public init(longitude: Double, latitude: Double) {
        self.longitude = longitude
        self.latitude = latitude
    }

    public init?(_ array: [Double]) {
        guard array.count == 2 else { return nil }
        self.init(longitude: array[0], latitude: array[1])
    }

    public var isValid: Bool {
        longitude.isFinite && latitude.isFinite &&
        (-180.0...180.0).contains(longitude) &&
        (-90.0...90.0).contains(latitude)
    }
}

/// Explicit semantic role for a canvas line fragment. Direction geometry must
/// never infer transience from dash paint: direct route legs may be dashed too.
public enum RouteDirectionRole: String, Equatable, Codable, Sendable {
    /// Real, visible route ink in stored traversal order.
    case route
    /// The temporary selected-point/pin-to-crosshair guide used while moving.
    case transientMoveGuide
    /// Any other non-route line annotation.
    case nonRoute

    public var isArrowEligible: Bool { self == .route }
}

/// Whether the start of this fragment is known to continue the preceding
/// fragment. Continuity never permits bridging a spatial gap; it only permits
/// joining endpoints that already touch within a small numerical tolerance.
public enum RouteDirectionContinuity: String, Equatable, Codable, Sendable {
    case continuous
    case broken
}

/// One ordered line fragment as supplied to the route stroke renderers.
/// Coordinates are raw `[longitude, latitude]` pairs so malformed or invalid
/// values can split the line instead of being silently compacted away.
public struct RouteDirectionInputFragment: Equatable, Sendable {
    public let id: String
    /// Fragments with the same traversal identity belong to one ordered route.
    /// Different routes must use different identities so their overlap is not
    /// interpreted as one route retracing itself.
    public let traversalID: String
    public let coordinates: [[Double]]
    public let colorHex: String?
    public let visible: Bool
    public let role: RouteDirectionRole
    public let continuityBefore: RouteDirectionContinuity

    public init(
        id: String,
        traversalID: String = "route",
        coordinates: [[Double]],
        colorHex: String? = nil,
        visible: Bool = true,
        role: RouteDirectionRole = .route,
        continuityBefore: RouteDirectionContinuity = .continuous
    ) {
        self.id = id
        self.traversalID = traversalID
        self.coordinates = coordinates
        self.colorHex = colorHex
        self.visible = visible
        self.role = role
        self.continuityBefore = continuityBefore
    }
}

/// A circular no-arrow zone around a pin, selected marker, endpoint adornment,
/// or another renderer-supplied feature. Geometry endpoints already receive an
/// automatic margin; these zones are for non-endpoint objects.
public struct RouteDirectionExclusion: Equatable, Sendable {
    public let id: String
    public let coordinate: RouteDirectionCoordinate
    public let radiusMeters: Double

    public init(id: String, coordinate: RouteDirectionCoordinate, radiusMeters: Double) {
        self.id = id
        self.coordinate = coordinate
        self.radiusMeters = max(0, radiusMeters)
    }
}

/// Tunables for arrow derivation. Defaults are in meters because this module
/// is camera-independent; renderer adapters decide zoom gates and point sizes.
public struct RouteDirectionOptions: Equatable, Sendable {
    /// Nominal distance between arrows on an unshared line. The 180 m default
    /// approximates the planned sparse ~100 pt treatment at close hiking zooms
    /// (roughly 1.8 m/pt); adapters own zoom gates and may tune it explicitly.
    public var anchorSpacingMeters: Double
    /// No-arrow distance at the start and finish. Nil means the smaller of
    /// 35 m and half the spacing, so a large nominal spacing cannot consume a
    /// short route while small test/planar spacings retain proportional margins.
    public var endpointMarginMeters: Double?
    /// Maximum lateral separation for two probes to be considered the same
    /// near-coincident opposed corridor. Kept tight so ordinary switchbacks
    /// separated by several meters are not mistaken for a retracement.
    public var corridorLateralToleranceMeters: Double
    /// Dot-product ceiling for opposed unit tangents. -0.94 admits roughly
    /// 20 degrees of local curvature/noise while rejecting shallow isolated
    /// crossings that merely remain nearby for a few probes.
    public var opposedTangentDotThreshold: Double
    /// Minimum continuous matched length before an opposed contact is called a
    /// shared corridor. Nil means 40% of anchor spacing clamped to 12...30 m:
    /// long enough to reject tight bends/crossings, short enough for ordinary
    /// out-and-back stems.
    public var minimumSharedCorridorLengthMeters: Double?
    /// Arc-length step used to detect overlap. Nil means one tenth of spacing
    /// clamped to 1...5 m, so large visual spacing does not coarse-sample a
    /// winding trail.
    public var corridorProbeSpacingMeters: Double?
    /// Opposite sides of a shared corridor are offset to the left of travel by
    /// this many meters. Because the opposed tangents have opposite left
    /// normals, the two directions land on opposite physical sides.
    public var sharedCorridorOffsetMeters: Double
    /// Very small final-anchor yield radius used at isolated crossings or tight
    /// bends. This is intentionally smaller than normal arrow spacing.
    public var anchorYieldRadiusMeters: Double
    /// Adjacent vertices closer than this are repeated/zero-length input and
    /// are collapsed without changing traversal order.
    public var minimumEdgeLengthMeters: Double
    /// Endpoints of adjacent continuous fragments within this distance are
    /// treated as touching. Larger separations remain disconnected gaps.
    public var joinToleranceMeters: Double
    /// Mean spherical earth radius used only for a local tangent-plane
    /// projection. No network or CoreLocation dependency is involved.
    public var earthRadiusMeters: Double

    public init(
        anchorSpacingMeters: Double = 180,
        endpointMarginMeters: Double? = nil,
        corridorLateralToleranceMeters: Double = 2.5,
        opposedTangentDotThreshold: Double = -0.94,
        minimumSharedCorridorLengthMeters: Double? = nil,
        corridorProbeSpacingMeters: Double? = nil,
        sharedCorridorOffsetMeters: Double = 1.75,
        anchorYieldRadiusMeters: Double = 2.5,
        minimumEdgeLengthMeters: Double = 0.01,
        joinToleranceMeters: Double = 0.05,
        earthRadiusMeters: Double = 6_371_008.8
    ) {
        self.anchorSpacingMeters = anchorSpacingMeters
        self.endpointMarginMeters = endpointMarginMeters
        self.corridorLateralToleranceMeters = corridorLateralToleranceMeters
        self.opposedTangentDotThreshold = opposedTangentDotThreshold
        self.minimumSharedCorridorLengthMeters = minimumSharedCorridorLengthMeters
        self.corridorProbeSpacingMeters = corridorProbeSpacingMeters
        self.sharedCorridorOffsetMeters = sharedCorridorOffsetMeters
        self.anchorYieldRadiusMeters = anchorYieldRadiusMeters
        self.minimumEdgeLengthMeters = minimumEdgeLengthMeters
        self.joinToleranceMeters = joinToleranceMeters
        self.earthRadiusMeters = earthRadiusMeters
    }

    public var effectiveEndpointMarginMeters: Double {
        endpointMarginMeters ?? min(35, anchorSpacingMeters * 0.5)
    }

    public var effectiveMinimumSharedCorridorLengthMeters: Double {
        minimumSharedCorridorLengthMeters ?? max(12, min(30, anchorSpacingMeters * 0.4))
    }

    public var effectiveCorridorProbeSpacingMeters: Double {
        corridorProbeSpacingMeters ?? max(1, min(5, anchorSpacingMeters * 0.1))
    }
}

// MARK: - Public output model

/// Provenance linking one immutable output run back to source fragments.
public struct RouteDirectionRunSource: Equatable, Sendable {
    public let fragmentID: String
    public let fragmentIndex: Int
    public let pieceIndex: Int
    public let role: RouteDirectionRole
    public let colorHex: String?
    public let startCoordinateIndex: Int
    public let endCoordinateIndex: Int

    public init(fragmentID: String, fragmentIndex: Int, pieceIndex: Int,
                role: RouteDirectionRole, colorHex: String?,
                startCoordinateIndex: Int, endCoordinateIndex: Int) {
        self.fragmentID = fragmentID
        self.fragmentIndex = fragmentIndex
        self.pieceIndex = pieceIndex
        self.role = role
        self.colorHex = colorHex
        self.startCoordinateIndex = startCoordinateIndex
        self.endCoordinateIndex = endCoordinateIndex
    }
}

/// Immutable contiguous arrow-eligible centerline in stored traversal order.
/// A run never crosses an invalid coordinate, hidden/non-route fragment, or a
/// disconnected gap.
public struct RouteDirectionRun: Equatable, Sendable {
    public let id: String
    public let traversalID: String
    public let coordinates: [RouteDirectionCoordinate]
    public let lengthMeters: Double
    public let isClosed: Bool
    public let sources: [RouteDirectionRunSource]

    public init(id: String, traversalID: String,
                coordinates: [RouteDirectionCoordinate], lengthMeters: Double,
                isClosed: Bool, sources: [RouteDirectionRunSource]) {
        self.id = id
        self.traversalID = traversalID
        self.coordinates = coordinates
        self.lengthMeters = lengthMeters
        self.isClosed = isClosed
        self.sources = sources
    }
}

/// Unit tangent in the local east/north plane at an anchor.
public struct RouteDirectionVector: Equatable, Sendable {
    public let east: Double
    public let north: Double

    public init(east: Double, north: Double) {
        self.east = east
        self.north = north
    }

    /// Bearing in radians, clockwise from north, normalized to [0, 2π).
    public var bearingRadiansClockwiseFromNorth: Double {
        let value = atan2(east, north)
        return value >= 0 ? value : value + 2 * .pi
    }
}

/// A sampled point anchor. `coordinate` already includes the signed lateral
/// offset, while `centerlineCoordinate` remains on the route. Positive offset
/// is to the left of travel in the local east/north plane.
public struct RouteDirectionAnchor: Equatable, Sendable {
    public let id: String
    public let runID: String
    public let traversalID: String
    public let runIndex: Int
    public let sequenceIndex: Int
    public let coordinate: RouteDirectionCoordinate
    public let centerlineCoordinate: RouteDirectionCoordinate
    public let tangent: RouteDirectionVector
    public let distanceAlongRunMeters: Double
    public let lateralOffsetMeters: Double
    public let isSharedOpposedCorridor: Bool
    public let corridorIndex: Int?
    public let colorHex: String?

    public init(id: String, runID: String, traversalID: String, runIndex: Int, sequenceIndex: Int,
                coordinate: RouteDirectionCoordinate,
                centerlineCoordinate: RouteDirectionCoordinate,
                tangent: RouteDirectionVector,
                distanceAlongRunMeters: Double,
                lateralOffsetMeters: Double,
                isSharedOpposedCorridor: Bool,
                corridorIndex: Int?,
                colorHex: String?) {
        self.id = id
        self.runID = runID
        self.traversalID = traversalID
        self.runIndex = runIndex
        self.sequenceIndex = sequenceIndex
        self.coordinate = coordinate
        self.centerlineCoordinate = centerlineCoordinate
        self.tangent = tangent
        self.distanceAlongRunMeters = distanceAlongRunMeters
        self.lateralOffsetMeters = lateralOffsetMeters
        self.isSharedOpposedCorridor = isSharedOpposedCorridor
        self.corridorIndex = corridorIndex
        self.colorHex = colorHex
    }
}

public enum RouteDirectionSuppressionReason: String, Equatable, Codable, Sendable {
    /// Alternating opposed directions in a shared corridor. This is not a
    /// reversal to one arbitrary direction: accepted anchors still alternate.
    case opposedCorridorAlternation
    /// A renderer-supplied pin/marker exclusion zone.
    case exclusionZone
    /// A very close isolated crossing/tight-bend yield. This reason is never
    /// used merely because two lines are opposed and parallel.
    case isolatedGeometryYield
}

/// A candidate omitted from final anchors, retained for deterministic tests
/// and renderer diagnostics instead of silently disappearing.
public struct RouteDirectionSuppressedAnchor: Equatable, Sendable {
    public let anchor: RouteDirectionAnchor
    public let reason: RouteDirectionSuppressionReason
    public let detail: String

    public init(anchor: RouteDirectionAnchor, reason: RouteDirectionSuppressionReason, detail: String) {
        self.anchor = anchor
        self.reason = reason
        self.detail = detail
    }
}

/// Complete deterministic derivation result.
public struct RouteDirectionResult: Equatable, Sendable {
    public let runs: [RouteDirectionRun]
    public let anchors: [RouteDirectionAnchor]
    public let suppressedAnchors: [RouteDirectionSuppressedAnchor]
    public let excludedFragmentIDs: [String]

    public init(runs: [RouteDirectionRun], anchors: [RouteDirectionAnchor],
                suppressedAnchors: [RouteDirectionSuppressedAnchor],
                excludedFragmentIDs: [String]) {
        self.runs = runs
        self.anchors = anchors
        self.suppressedAnchors = suppressedAnchors
        self.excludedFragmentIDs = excludedFragmentIDs
    }
}

// MARK: - Canvas production adapter

/// Route ink is directional by default. Transient editing aids use a distinct
/// role so dashed styling remains an appearance property rather than a direction
/// contract (direct legs may legitimately be dashed).
enum CanvasRouteDirectionRole: String, Equatable {
    case route
    case guide
    case suppressed
}

/// Renderer-facing route fragment metadata. This is intentionally independent
/// of UIKit/SwiftUI so production conversion can be compiled and smoke-tested
/// with the standalone direction geometry module.
struct CanvasRouteSegment: Identifiable, Equatable {
    var id: String
    var color: String
    var coordinates: [[Double]]
    var pointCoordinates: [[Double]]
    var visible: Bool = true
    var dashed: Bool = false
    var pointLabels: [String] = []
    var pointColors: [String] = []
    var directionRole: CanvasRouteDirectionRole = .route
    /// Ordered route control points used only as no-arrow zones. Keeping this
    /// separate from `pointCoordinates` lets Navigate suppress endpoints and
    /// turnarounds without rendering edit controls.
    var directionProtectedCoordinates: [[Double]] = []
    /// Whether this fragment is adjacent to the immediately preceding visible
    /// fragment in the same stored traversal. Invalid or hidden geometry still
    /// breaks the chain when direction runs are derived.
    var joinsPrevious: Bool = false
}

/// Final renderer-ready geographic direction anchor. `coordinate` already
/// contains any shared-corridor lateral offset; `bearing` is degrees clockwise
/// from north in the local tangent plane.
struct CanvasDirectionAnchor: Equatable {
    var id: String
    var runID: String
    var coordinate: [Double]
    var centerlineCoordinate: [Double]
    var bearing: Double
    var color: String
    var distanceAlongRunMeters: Double
    var lateralOffsetMeters: Double
    var isSharedOpposedCorridor: Bool
    var corridorIndex: Int?
    var sequenceIndex: Int
}

/// Conversion artifacts plus the pure analyzer result. Retaining the inputs and
/// suppressed candidates makes renderer adapters debuggable without giving them
/// a second geometry implementation.
struct CanvasRouteDirectionAnalysis: Equatable {
    var fragments: [RouteDirectionInputFragment]
    var exclusions: [RouteDirectionExclusion]
    var result: RouteDirectionResult
    var anchors: [CanvasDirectionAnchor]
}

/// Production bridge from canvas stroke fragments to the standalone geometry
/// analyzer. It deliberately contains no directional geometry algorithm: role
/// conversion, no-arrow-zone conversion, deterministic caching, and coordinate
/// presentation are the only responsibilities here.
enum CanvasRouteDirectionAdapter {
    /// The canvas overlays currently represent one active route or draft. All of
    /// its legs/parts share this stable identity so an out-and-back split across
    /// legs is detected as one traversal rather than as independent routes.
    static let defaultTraversalID = "active-route"

    static func directionRole(_ role: CanvasRouteDirectionRole) -> RouteDirectionRole {
        switch role {
        case .route: return .route
        case .guide: return .transientMoveGuide
        case .suppressed: return .nonRoute
        }
    }

    /// Convert every canvas fragment, including hidden and ineligible fragments.
    /// Keeping those rows in the input preserves their original ordinal gaps, so
    /// a hidden/guide fragment cannot be accidentally joined through by the
    /// analyzer. `joinsPrevious` is explicit continuity metadata; absence means
    /// broken, never a request to bridge a spatial gap.
    static func inputFragments(
        from segments: [CanvasRouteSegment],
        traversalID: String = defaultTraversalID
    ) -> [RouteDirectionInputFragment] {
        segments.map { segment in
            RouteDirectionInputFragment(
                id: segment.id,
                traversalID: traversalID,
                coordinates: segment.coordinates,
                colorHex: segment.color,
                visible: segment.visible,
                role: directionRole(segment.directionRole),
                continuityBefore: segment.joinsPrevious ? .continuous : .broken
            )
        }
    }

    private static func validCoordinate(_ coordinate: [Double]) -> Bool {
        coordinate.count == 2 && coordinate[0].isFinite && coordinate[1].isFinite &&
            (-180...180).contains(coordinate[0]) && (-90...90).contains(coordinate[1])
    }

    private static func coordinateKey(_ coordinate: [Double]) -> String {
        "\(coordinate[0].bitPattern):\(coordinate[1].bitPattern)"
    }

    /// Convert ordered route control points plus renderer-supplied pins and
    /// selected markers into circular no-arrow zones. Duplicate control points
    /// repeated on every leg/part are emitted once, in stable input order.
    static func exclusions(
        for segments: [CanvasRouteSegment],
        additionalProtectedCoordinates: [[Double]] = [],
        radiusMeters: Double = 28
    ) -> [RouteDirectionExclusion] {
        var result: [RouteDirectionExclusion] = []
        var emitted = Set<String>()
        func append(_ coordinate: [Double], id: String) {
            guard validCoordinate(coordinate), let point = RouteDirectionCoordinate(coordinate) else { return }
            let key = coordinateKey(coordinate)
            guard emitted.insert(key).inserted else { return }
            result.append(RouteDirectionExclusion(id: id, coordinate: point, radiusMeters: radiusMeters))
        }

        // Match the renderer contract: control zones come only from visible,
        // arrow-eligible route ink. Hidden and transient/suppressed fragments do
        // not contribute stale edit controls to another route's exclusion set.
        for segment in segments where segment.visible && segment.directionRole == .route {
            for (index, coordinate) in segment.directionProtectedCoordinates.enumerated() {
                append(coordinate, id: "control:\(segment.id):\(index)")
            }
        }
        for (index, coordinate) in additionalProtectedCoordinates.enumerated() {
            append(coordinate, id: "external:\(index)")
        }
        return result
    }

    private struct GeographicInput: Equatable {
        var segments: [CanvasRouteSegment]
        var protected: [[Double]]
        var spacing: Double
        var endpointMargin: Double
        var corridorOffset: Double
        var protectedRadius: Double
        var traversalID: String
    }

    private struct GeographicCacheEntry {
        var input: GeographicInput
        var analysis: CanvasRouteDirectionAnalysis
    }

    /// Renderers pass immutable ordered geometry while camera, GPS, and scrub
    /// state move around it. Keep a tiny deterministic memo so those updates do
    /// not resample lines or rewrite renderer sources. The equality guards in
    /// the renderers still decide whether source data is actually re-sent.
    private static var geographicCache: [GeographicCacheEntry] = []
    private static let geographicCacheLock = NSLock()

    static func analyze(
        segments: [CanvasRouteSegment],
        additionalProtectedCoordinates: [[Double]] = [],
        spacingMeters: Double = 180,
        endpointMarginMeters: Double = 35,
        sharedCorridorOffsetMeters: Double = 1.75,
        protectedRadiusMeters: Double = 28,
        traversalID: String = defaultTraversalID
    ) -> CanvasRouteDirectionAnalysis {
        let input = GeographicInput(segments: segments, protected: additionalProtectedCoordinates,
                                    spacing: spacingMeters, endpointMargin: endpointMarginMeters,
                                    corridorOffset: sharedCorridorOffsetMeters,
                                    protectedRadius: protectedRadiusMeters, traversalID: traversalID)
        geographicCacheLock.lock()
        if let hit = geographicCache.first(where: { $0.input == input }) {
            geographicCacheLock.unlock()
            return hit.analysis
        }
        geographicCacheLock.unlock()

        let fragments = inputFragments(from: segments, traversalID: traversalID)
        let exclusions = exclusions(for: segments,
                                    additionalProtectedCoordinates: additionalProtectedCoordinates,
                                    radiusMeters: protectedRadiusMeters)
        let options = RouteDirectionOptions(
            anchorSpacingMeters: spacingMeters,
            endpointMarginMeters: endpointMarginMeters,
            corridorLateralToleranceMeters: 2.5,
            opposedTangentDotThreshold: -0.94,
            minimumSharedCorridorLengthMeters: nil,
            corridorProbeSpacingMeters: nil,
            sharedCorridorOffsetMeters: sharedCorridorOffsetMeters,
            anchorYieldRadiusMeters: 2.5,
            minimumEdgeLengthMeters: 0.01,
            joinToleranceMeters: 0.05
        )
        let result = RouteDirectionAnalyzer.analyze(fragments: fragments,
                                                    exclusions: exclusions,
                                                    options: options)
        let anchors: [CanvasDirectionAnchor] = result.anchors.compactMap { anchor in
            guard anchor.coordinate.isValid, anchor.centerlineCoordinate.isValid else { return nil }
            let bearing = anchor.tangent.bearingRadiansClockwiseFromNorth * 180 / .pi
            guard bearing.isFinite else { return nil }
            return CanvasDirectionAnchor(
                id: anchor.id,
                runID: anchor.runID,
                coordinate: [anchor.coordinate.longitude, anchor.coordinate.latitude],
                centerlineCoordinate: [anchor.centerlineCoordinate.longitude, anchor.centerlineCoordinate.latitude],
                bearing: bearing,
                color: anchor.colorHex ?? "#FFFFFF",
                distanceAlongRunMeters: anchor.distanceAlongRunMeters,
                lateralOffsetMeters: anchor.lateralOffsetMeters,
                isSharedOpposedCorridor: anchor.isSharedOpposedCorridor,
                corridorIndex: anchor.corridorIndex,
                sequenceIndex: anchor.sequenceIndex
            )
        }
        let analysis = CanvasRouteDirectionAnalysis(fragments: fragments, exclusions: exclusions,
                                                    result: result, anchors: anchors)

        geographicCacheLock.lock()
        geographicCache.removeAll { $0.input == input }
        geographicCache.append(GeographicCacheEntry(input: input, analysis: analysis))
        if geographicCache.count > 4 { geographicCache.removeFirst(geographicCache.count - 4) }
        geographicCacheLock.unlock()
        return analysis
    }

    static func anchors(
        segments: [CanvasRouteSegment],
        additionalProtectedCoordinates: [[Double]] = [],
        spacingMeters: Double = 180,
        endpointMarginMeters: Double = 35,
        sharedCorridorOffsetMeters: Double = 1.75,
        protectedRadiusMeters: Double = 28,
        traversalID: String = defaultTraversalID
    ) -> [CanvasDirectionAnchor] {
        analyze(segments: segments,
                additionalProtectedCoordinates: additionalProtectedCoordinates,
                spacingMeters: spacingMeters,
                endpointMarginMeters: endpointMarginMeters,
                sharedCorridorOffsetMeters: sharedCorridorOffsetMeters,
                protectedRadiusMeters: protectedRadiusMeters,
                traversalID: traversalID).anchors
    }
}

// MARK: - Public planar adapter model

/// Caller-plane point for renderers whose geometry is already projected, such
/// as a GeoPDF sheet. Units are caller-defined but must be consistent with all
/// distance-valued `RouteDirectionOptions` supplied to the planar analyzer.
public struct RouteDirectionPlanarPoint: Equatable, Hashable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public var isValid: Bool { x.isFinite && y.isFinite }
}

/// Planar equivalent of `RouteDirectionInputFragment`. Semantic visibility,
/// role, traversal identity, color, and continuity metadata are identical.
public struct RouteDirectionPlanarFragment: Equatable, Sendable {
    public let id: String
    public let traversalID: String
    public let points: [RouteDirectionPlanarPoint]
    public let colorHex: String?
    public let visible: Bool
    public let role: RouteDirectionRole
    public let continuityBefore: RouteDirectionContinuity

    public init(
        id: String,
        traversalID: String = "route",
        points: [RouteDirectionPlanarPoint],
        colorHex: String? = nil,
        visible: Bool = true,
        role: RouteDirectionRole = .route,
        continuityBefore: RouteDirectionContinuity = .continuous
    ) {
        self.id = id
        self.traversalID = traversalID
        self.points = points
        self.colorHex = colorHex
        self.visible = visible
        self.role = role
        self.continuityBefore = continuityBefore
    }
}

public struct RouteDirectionPlanarExclusion: Equatable, Sendable {
    public let id: String
    public let point: RouteDirectionPlanarPoint
    public let radius: Double

    public init(id: String, point: RouteDirectionPlanarPoint, radius: Double) {
        self.id = id
        self.point = point
        self.radius = max(0, radius)
    }
}

public struct RouteDirectionPlanarRun: Equatable, Sendable {
    public let id: String
    public let traversalID: String
    public let points: [RouteDirectionPlanarPoint]
    public let length: Double
    public let isClosed: Bool
    public let sources: [RouteDirectionRunSource]

    public init(id: String, traversalID: String, points: [RouteDirectionPlanarPoint],
                length: Double, isClosed: Bool, sources: [RouteDirectionRunSource]) {
        self.id = id
        self.traversalID = traversalID
        self.points = points
        self.length = length
        self.isClosed = isClosed
        self.sources = sources
    }
}

/// Planar anchor. `x/y` include lateral offset; `centerlineX/Y` do not. The
/// tangent is a unit vector in the caller's plane and is intentionally not a
/// bearing so PDF sheet rotation is never applied twice.
public struct RouteDirectionPlanarAnchor: Equatable, Sendable {
    public let id: String
    public let runID: String
    public let traversalID: String
    public let runIndex: Int
    public let sequenceIndex: Int
    public let x: Double
    public let y: Double
    public let centerlineX: Double
    public let centerlineY: Double
    public let tangentX: Double
    public let tangentY: Double
    public let distanceAlongRun: Double
    public let lateralOffset: Double
    public let isSharedOpposedCorridor: Bool
    public let corridorIndex: Int?
    public let colorHex: String?

    public init(id: String, runID: String, traversalID: String, runIndex: Int, sequenceIndex: Int,
                x: Double, y: Double, centerlineX: Double, centerlineY: Double,
                tangentX: Double, tangentY: Double, distanceAlongRun: Double,
                lateralOffset: Double, isSharedOpposedCorridor: Bool,
                corridorIndex: Int?, colorHex: String?) {
        self.id = id
        self.runID = runID
        self.traversalID = traversalID
        self.runIndex = runIndex
        self.sequenceIndex = sequenceIndex
        self.x = x
        self.y = y
        self.centerlineX = centerlineX
        self.centerlineY = centerlineY
        self.tangentX = tangentX
        self.tangentY = tangentY
        self.distanceAlongRun = distanceAlongRun
        self.lateralOffset = lateralOffset
        self.isSharedOpposedCorridor = isSharedOpposedCorridor
        self.corridorIndex = corridorIndex
        self.colorHex = colorHex
    }
}

public struct RouteDirectionPlanarSuppressedAnchor: Equatable, Sendable {
    public let anchor: RouteDirectionPlanarAnchor
    public let reason: RouteDirectionSuppressionReason
    public let detail: String

    public init(anchor: RouteDirectionPlanarAnchor, reason: RouteDirectionSuppressionReason, detail: String) {
        self.anchor = anchor
        self.reason = reason
        self.detail = detail
    }
}

public struct RouteDirectionPlanarResult: Equatable, Sendable {
    public let runs: [RouteDirectionPlanarRun]
    public let anchors: [RouteDirectionPlanarAnchor]
    public let suppressedAnchors: [RouteDirectionPlanarSuppressedAnchor]
    public let excludedFragmentIDs: [String]

    public init(runs: [RouteDirectionPlanarRun], anchors: [RouteDirectionPlanarAnchor],
                suppressedAnchors: [RouteDirectionPlanarSuppressedAnchor], excludedFragmentIDs: [String]) {
        self.runs = runs
        self.anchors = anchors
        self.suppressedAnchors = suppressedAnchors
        self.excludedFragmentIDs = excludedFragmentIDs
    }
}

/// Planar wrapper around the same deterministic implementation. It encodes the
/// caller plane as meters on an equatorial tangent plane and decodes every
/// output, so geographic and PDF adapters share exactly one normalization,
/// overlap, alternation, exclusion, and yield implementation.
public enum RouteDirectionPlanarAnalyzer {
    public static func analyze(
        fragments: [RouteDirectionPlanarFragment],
        exclusions: [RouteDirectionPlanarExclusion] = [],
        options: RouteDirectionOptions = RouteDirectionOptions()
    ) -> RouteDirectionPlanarResult {
        let earthRadius = max(1, options.earthRadiusMeters)
        let firstValid = fragments.lazy.flatMap(\.points).first(where: { $0.isValid })
        let origin = firstValid ?? RouteDirectionPlanarPoint(x: 0, y: 0)

        func encode(_ point: RouteDirectionPlanarPoint) -> [Double] {
            guard point.isValid else { return [Double.nan, Double.nan] }
            return [
                ((point.x - origin.x) / earthRadius) * 180 / .pi,
                ((point.y - origin.y) / earthRadius) * 180 / .pi
            ]
        }
        func decode(_ coordinate: RouteDirectionCoordinate) -> RouteDirectionPlanarPoint {
            RouteDirectionPlanarPoint(
                x: origin.x + coordinate.longitude * .pi / 180 * earthRadius,
                y: origin.y + coordinate.latitude * .pi / 180 * earthRadius
            )
        }

        let geographicFragments = fragments.map {
            RouteDirectionInputFragment(id: $0.id, traversalID: $0.traversalID,
                                        coordinates: $0.points.map(encode),
                                        colorHex: $0.colorHex, visible: $0.visible,
                                        role: $0.role, continuityBefore: $0.continuityBefore)
        }
        let geographicExclusions = exclusions.compactMap { exclusion -> RouteDirectionExclusion? in
            guard exclusion.point.isValid else { return nil }
            let encoded = encode(exclusion.point)
            guard let coordinate = RouteDirectionCoordinate(encoded) else { return nil }
            return RouteDirectionExclusion(id: exclusion.id, coordinate: coordinate, radiusMeters: exclusion.radius)
        }
        let geographic = RouteDirectionAnalyzer.analyze(fragments: geographicFragments,
                                                        exclusions: geographicExclusions,
                                                        options: options)

        let planarRuns = geographic.runs.map {
            RouteDirectionPlanarRun(id: $0.id, traversalID: $0.traversalID,
                                    points: $0.coordinates.map(decode),
                                    length: $0.lengthMeters, isClosed: $0.isClosed,
                                    sources: $0.sources)
        }
        func planarAnchor(_ anchor: RouteDirectionAnchor) -> RouteDirectionPlanarAnchor {
            let point = decode(anchor.coordinate)
            let centerline = decode(anchor.centerlineCoordinate)
            return RouteDirectionPlanarAnchor(
                id: anchor.id, runID: anchor.runID, traversalID: anchor.traversalID,
                runIndex: anchor.runIndex, sequenceIndex: anchor.sequenceIndex,
                x: point.x, y: point.y,
                centerlineX: centerline.x, centerlineY: centerline.y,
                tangentX: anchor.tangent.east, tangentY: anchor.tangent.north,
                distanceAlongRun: anchor.distanceAlongRunMeters,
                lateralOffset: anchor.lateralOffsetMeters,
                isSharedOpposedCorridor: anchor.isSharedOpposedCorridor,
                corridorIndex: anchor.corridorIndex,
                colorHex: anchor.colorHex
            )
        }
        return RouteDirectionPlanarResult(
            runs: planarRuns,
            anchors: geographic.anchors.map(planarAnchor),
            suppressedAnchors: geographic.suppressedAnchors.map {
                RouteDirectionPlanarSuppressedAnchor(anchor: planarAnchor($0.anchor),
                                                     reason: $0.reason,
                                                     detail: $0.detail)
            },
            excludedFragmentIDs: geographic.excludedFragmentIDs
        )
    }
}

// MARK: - Internal geometry helpers

private struct RDPoint: Equatable {
    var x: Double // east meters
    var y: Double // north meters

    static func + (lhs: RDPoint, rhs: RDPoint) -> RDPoint { RDPoint(x: lhs.x + rhs.x, y: lhs.y + rhs.y) }
    static func - (lhs: RDPoint, rhs: RDPoint) -> RDPoint { RDPoint(x: lhs.x - rhs.x, y: lhs.y - rhs.y) }
    static func * (lhs: RDPoint, rhs: Double) -> RDPoint { RDPoint(x: lhs.x * rhs, y: lhs.y * rhs) }

    func dot(_ other: RDPoint) -> Double { x * other.x + y * other.y }
    func distance(to other: RDPoint) -> Double { (self - other).length }
    var length: Double { (x * x + y * y).squareRoot() }
    var normalized: RDPoint {
        let magnitude = length
        guard magnitude > 0, magnitude.isFinite else { return RDPoint(x: 0, y: 0) }
        return RDPoint(x: x / magnitude, y: y / magnitude)
    }
}

private struct RDProjector {
    let referenceLongitude: Double
    let referenceLatitude: Double
    let earthRadius: Double
    let cosineReferenceLatitude: Double

    init?(coordinates: [RouteDirectionCoordinate], earthRadius: Double) {
        guard let first = coordinates.first(where: { $0.isValid }) else { return nil }
        referenceLongitude = first.longitude
        referenceLatitude = first.latitude
        self.earthRadius = earthRadius
        // Clamp only the pole singularity. Ordinary trail latitudes are exact.
        cosineReferenceLatitude = max(abs(cos(first.latitude * .pi / 180)), 1e-6)
    }

    private func normalizedLongitudeDelta(_ longitude: Double) -> Double {
        var delta = longitude - referenceLongitude
        while delta > 180 { delta -= 360 }
        while delta < -180 { delta += 360 }
        return delta
    }

    func project(_ coordinate: RouteDirectionCoordinate) -> RDPoint {
        let lonDelta = normalizedLongitudeDelta(coordinate.longitude) * .pi / 180
        let latDelta = (coordinate.latitude - referenceLatitude) * .pi / 180
        return RDPoint(x: lonDelta * earthRadius * cosineReferenceLatitude,
                       y: latDelta * earthRadius)
    }

    func unproject(_ point: RDPoint) -> RouteDirectionCoordinate {
        let latitude = referenceLatitude + (point.y / earthRadius) * 180 / .pi
        var longitude = referenceLongitude + (point.x / (earthRadius * cosineReferenceLatitude)) * 180 / .pi
        while longitude > 180 { longitude -= 360 }
        while longitude < -180 { longitude += 360 }
        return RouteDirectionCoordinate(longitude: longitude, latitude: latitude)
    }
}

private struct RDGridKey: Hashable {
    let x: Int
    let y: Int
}

/// Uniform spatial hash used by probe and anchor neighborhood operations.
/// Queries inspect only cells intersecting the requested radius rather than
/// scanning all pairs.
private struct RDSpatialIndex {
    let cellSize: Double
    private(set) var points: [RDPoint] = []
    private var cells: [RDGridKey: [Int]] = [:]

    init(cellSize: Double) {
        self.cellSize = max(0.001, cellSize)
    }

    private func key(for point: RDPoint) -> RDGridKey {
        RDGridKey(x: Int(floor(point.x / cellSize)), y: Int(floor(point.y / cellSize)))
    }

    mutating func insert(_ point: RDPoint) -> Int {
        let index = points.count
        points.append(point)
        cells[key(for: point), default: []].append(index)
        return index
    }

    func query(around point: RDPoint, radius: Double) -> [Int] {
        let radius = max(0, radius)
        let minX = Int(floor((point.x - radius) / cellSize))
        let maxX = Int(floor((point.x + radius) / cellSize))
        let minY = Int(floor((point.y - radius) / cellSize))
        let maxY = Int(floor((point.y + radius) / cellSize))
        var result: [Int] = []
        for x in minX...maxX {
            for y in minY...maxY {
                if let bucket = cells[RDGridKey(x: x, y: y)] { result.append(contentsOf: bucket) }
            }
        }
        result.sort()
        return result
    }
}

private struct RDPiece {
    let fragmentIndex: Int
    let pieceIndex: Int
    let fragmentID: String
    let traversalID: String
    let colorHex: String?
    let continuityBefore: RouteDirectionContinuity
    let coordinates: [RouteDirectionCoordinate]
    let points: [RDPoint]
    let startCoordinateIndex: Int
    let endCoordinateIndex: Int
    let startsAtFragmentStart: Bool
    let endsAtFragmentEnd: Bool
}

private struct RDPieceSpan {
    let piece: RDPiece
    let startVertex: Int
    let endVertex: Int
}

private struct RDRunBuilder {
    var traversalID: String
    var coordinates: [RouteDirectionCoordinate] = []
    var points: [RDPoint] = []
    var spans: [RDPieceSpan] = []

    mutating func start(with piece: RDPiece) {
        traversalID = piece.traversalID
        coordinates = piece.coordinates
        points = piece.points
        spans = [RDPieceSpan(piece: piece, startVertex: 0, endVertex: max(0, piece.coordinates.count - 1))]
    }

    mutating func append(_ piece: RDPiece, dropFirstVertex: Bool) {
        let oldCount = coordinates.count
        let addedCoordinates = dropFirstVertex ? Array(piece.coordinates.dropFirst()) : piece.coordinates
        let addedPoints = dropFirstVertex ? Array(piece.points.dropFirst()) : piece.points
        guard !addedCoordinates.isEmpty else { return }
        let startVertex = dropFirstVertex ? max(0, oldCount - 1) : oldCount
        coordinates.append(contentsOf: addedCoordinates)
        points.append(contentsOf: addedPoints)
        spans.append(RDPieceSpan(piece: piece, startVertex: startVertex,
                                 endVertex: max(startVertex, coordinates.count - 1)))
    }
}

private struct RDProjectedRun {
    let id: String
    let traversalID: String
    let coordinates: [RouteDirectionCoordinate]
    let points: [RDPoint]
    let cumulative: [Double]
    let length: Double
    let spans: [RDPieceSpan]

    var isClosed: Bool {
        guard let first = points.first, let last = points.last else { return false }
        return first.distance(to: last) <= 0.01
    }

    init(index: Int, builder: RDRunBuilder) {
        id = "run-\(index)"
        traversalID = builder.traversalID
        coordinates = builder.coordinates
        points = builder.points
        spans = builder.spans
        var cumulative: [Double] = [0]
        var total = 0.0
        for index in points.indices.dropFirst() {
            total += points[index - 1].distance(to: points[index])
            cumulative.append(total)
        }
        self.cumulative = cumulative
        length = total
    }

    func edgeIndex(at distance: Double) -> Int {
        guard points.count > 1 else { return 0 }
        if distance <= 0 { return 0 }
        if distance >= length { return max(0, points.count - 2) }
        var low = 0
        var high = cumulative.count - 1
        while low < high {
            let mid = (low + high) / 2
            if cumulative[mid] < distance { low = mid + 1 } else { high = mid }
        }
        return max(0, min(points.count - 2, low - 1))
    }

    func point(at distance: Double) -> RDPoint {
        guard points.count > 1, length > 0 else { return points.first ?? RDPoint(x: 0, y: 0) }
        let clamped = max(0, min(length, distance))
        let index = edgeIndex(at: clamped)
        let start = cumulative[index]
        let end = cumulative[index + 1]
        let ratio = end > start ? (clamped - start) / (end - start) : 0
        return points[index] + (points[index + 1] - points[index]) * ratio
    }

    func tangent(at distance: Double) -> RDPoint {
        guard points.count > 1, length > 0 else { return RDPoint(x: 1, y: 0) }
        let clamped = max(0, min(length, distance))
        let index = edgeIndex(at: clamped)
        let edgeStart = cumulative[index]
        let edgeEnd = cumulative[index + 1]
        let edgeVector = (points[index + 1] - points[index]).normalized

        // At a vertex use a bounded local blend of incoming/outgoing edges.
        // Exactly opposed edges (a reversal) degenerate; choose the forward
        // edge deterministically rather than manufacturing an endpoint bearing.
        let vertexTolerance = 1e-6
        if abs(clamped - edgeStart) <= vertexTolerance, index > 0 {
            let incoming = (points[index] - points[index - 1]).normalized
            let blend = incoming + edgeVector
            return blend.length > 0.25 ? blend.normalized : edgeVector
        }
        if abs(edgeEnd - clamped) <= vertexTolerance, index + 2 < points.count {
            let outgoing = (points[index + 2] - points[index + 1]).normalized
            let blend = edgeVector + outgoing
            return blend.length > 0.25 ? blend.normalized : edgeVector
        }
        return edgeVector
    }

    func piece(containing distance: Double) -> RDPieceSpan? {
        let vertex = min(max(0, edgeIndex(at: distance)), max(0, points.count - 2))
        // Joined pieces overlap at their shared vertex. The edge beginning at
        // that vertex belongs to the later fragment, so prefer the later span
        // when both contain the edge index.
        return spans.last(where: { vertex >= $0.startVertex && vertex <= $0.endVertex }) ?? spans.last
    }
}

private struct RDProbe {
    let runIndex: Int
    let distance: Double
    let point: RDPoint
    let tangent: RDPoint
}

private struct RDInterval: Equatable {
    var start: Double
    var end: Double

    func contains(_ value: Double) -> Bool { value >= start && value <= end }
}

private struct RDCandidate {
    let id: String
    let runIndex: Int
    let runID: String
    let traversalID: String
    let sequenceIndex: Int
    let distanceAlongRun: Double
    let centerPoint: RDPoint
    let centerlineCoordinate: RouteDirectionCoordinate
    let tangent: RDPoint
    let colorHex: String?
    var sharedCorridor: Bool
    var corridorIndex: Int?
    var lateralOffset: Double
    var eliminated: Bool

    var displayPoint: RDPoint {
        let leftNormal = RDPoint(x: -tangent.y, y: tangent.x)
        return centerPoint + leftNormal * lateralOffset
    }

    func publicAnchor(projector: RDProjector) -> RouteDirectionAnchor {
        let vector = RouteDirectionVector(east: tangent.x, north: tangent.y)
        return RouteDirectionAnchor(
            id: id,
            runID: runID,
            traversalID: traversalID,
            runIndex: runIndex,
            sequenceIndex: sequenceIndex,
            coordinate: projector.unproject(displayPoint),
            centerlineCoordinate: centerlineCoordinate,
            tangent: vector,
            distanceAlongRunMeters: distanceAlongRun,
            lateralOffsetMeters: lateralOffset,
            isSharedOpposedCorridor: sharedCorridor,
            corridorIndex: corridorIndex,
            colorHex: colorHex
        )
    }
}

// MARK: - Analyzer

/// Pure, deterministic route-direction derivation. No GPS heading, camera,
/// map bearing, endpoint names, or tile ordering participates in the result.
public enum RouteDirectionAnalyzer {
    public static func analyze(
        fragments: [RouteDirectionInputFragment],
        exclusions: [RouteDirectionExclusion] = [],
        options: RouteDirectionOptions = RouteDirectionOptions()
    ) -> RouteDirectionResult {
        let validOptions = sanitized(options)
        let excludedIDs = fragments.filter { !$0.visible || !$0.role.isArrowEligible }.map(\.id)
        let eligible = fragments.enumerated().compactMap { index, fragment -> (Int, RouteDirectionInputFragment)? in
            fragment.visible && fragment.role.isArrowEligible ? (index, fragment) : nil
        }

        let allValidCoordinates: [RouteDirectionCoordinate] = eligible.flatMap { _, fragment in
            fragment.coordinates.compactMap { raw in
                guard raw.count == 2 else { return nil }
                let coordinate = RouteDirectionCoordinate(longitude: raw[0], latitude: raw[1])
                return coordinate.isValid ? coordinate : nil
            }
        }
        guard let projector = RDProjector(coordinates: allValidCoordinates,
                                          earthRadius: validOptions.earthRadiusMeters) else {
            return RouteDirectionResult(runs: [], anchors: [], suppressedAnchors: [], excludedFragmentIDs: excludedIDs)
        }

        let pieces = normalizePieces(eligible: eligible, projector: projector, options: validOptions)
        let projectedRuns = joinPieces(pieces, options: validOptions)
        guard !projectedRuns.isEmpty else {
            return RouteDirectionResult(runs: [], anchors: [], suppressedAnchors: [], excludedFragmentIDs: excludedIDs)
        }

        let sharedIntervals = detectSharedCorridorIntervals(in: projectedRuns, options: validOptions)
        var candidates = makeCandidates(runs: projectedRuns, projector: projector,
                                        sharedIntervals: sharedIntervals, options: validOptions)
        var suppressed: [RouteDirectionSuppressedAnchor] = []

        // Resolve opposed corridors globally before local yields. Rejected
        // candidates remain available as explicit diagnostic records, but do
        // not participate in later collision or exclusion passes.
        let corridorRejections = resolveSharedCorridors(candidates: &candidates, options: validOptions)
        for index in corridorRejections.sorted() {
            candidates[index].eliminated = true
            suppressed.append(RouteDirectionSuppressedAnchor(
                anchor: candidates[index].publicAnchor(projector: projector),
                reason: .opposedCorridorAlternation,
                detail: "alternating opposed directions in corridor \(candidates[index].corridorIndex ?? -1)"
            ))
        }

        let exclusionRejections = rejectionIndexesForExclusionZones(
            candidates: candidates,
            exclusions: exclusions,
            projector: projector
        )
        for (index, zoneID) in exclusionRejections.sorted(by: { $0.key < $1.key }) {
            candidates[index].eliminated = true
            suppressed.append(RouteDirectionSuppressedAnchor(
                anchor: candidates[index].publicAnchor(projector: projector),
                reason: .exclusionZone,
                detail: "exclusion:\(zoneID)"
            ))
        }

        let yieldRejections = rejectionIndexesForIsolatedYields(candidates: candidates, options: validOptions)
        for (index, detail) in yieldRejections.sorted(by: { $0.key < $1.key }) {
            candidates[index].eliminated = true
            suppressed.append(RouteDirectionSuppressedAnchor(
                anchor: candidates[index].publicAnchor(projector: projector),
                reason: .isolatedGeometryYield,
                detail: detail
            ))
        }

        let accepted = candidates.filter { !$0.eliminated }.sorted { $0.sequenceIndex < $1.sequenceIndex }

        let publicRuns = projectedRuns.enumerated().map { index, run in
            RouteDirectionRun(
                id: run.id,
                traversalID: run.traversalID,
                coordinates: run.coordinates,
                lengthMeters: run.length,
                isClosed: run.isClosed,
                sources: run.spans.map {
                    RouteDirectionRunSource(fragmentID: $0.piece.fragmentID,
                                            fragmentIndex: $0.piece.fragmentIndex,
                                            pieceIndex: $0.piece.pieceIndex,
                                            role: .route,
                                            colorHex: $0.piece.colorHex,
                                            startCoordinateIndex: $0.piece.startCoordinateIndex,
                                            endCoordinateIndex: $0.piece.endCoordinateIndex)
                }
            )
        }
        let publicAnchors = accepted.map { $0.publicAnchor(projector: projector) }
        suppressed.sort { lhs, rhs in
            if lhs.anchor.sequenceIndex != rhs.anchor.sequenceIndex {
                return lhs.anchor.sequenceIndex < rhs.anchor.sequenceIndex
            }
            return lhs.anchor.id < rhs.anchor.id
        }
        return RouteDirectionResult(runs: publicRuns, anchors: publicAnchors,
                                    suppressedAnchors: suppressed,
                                    excludedFragmentIDs: excludedIDs)
    }

    private static func sanitized(_ input: RouteDirectionOptions) -> RouteDirectionOptions {
        var options = input
        options.anchorSpacingMeters = max(1, input.anchorSpacingMeters)
        options.corridorLateralToleranceMeters = max(0.05, input.corridorLateralToleranceMeters)
        options.opposedTangentDotThreshold = min(-0.1, max(-1, input.opposedTangentDotThreshold))
        options.sharedCorridorOffsetMeters = max(0, input.sharedCorridorOffsetMeters)
        options.anchorYieldRadiusMeters = max(0, input.anchorYieldRadiusMeters)
        options.minimumEdgeLengthMeters = max(0.001, input.minimumEdgeLengthMeters)
        options.joinToleranceMeters = max(0, input.joinToleranceMeters)
        options.earthRadiusMeters = max(1, input.earthRadiusMeters)
        if let margin = options.endpointMarginMeters {
            options.endpointMarginMeters = max(0, margin)
        }
        if let minimum = options.minimumSharedCorridorLengthMeters {
            options.minimumSharedCorridorLengthMeters = max(0.1, minimum)
        }
        if let step = options.corridorProbeSpacingMeters {
            options.corridorProbeSpacingMeters = max(0.25, step)
        }
        return options
    }

    private static func normalizePieces(
        eligible: [(Int, RouteDirectionInputFragment)],
        projector: RDProjector,
        options: RouteDirectionOptions
    ) -> [RDPiece] {
        var pieces: [RDPiece] = []
        for (fragmentIndex, fragment) in eligible {
            var currentCoordinates: [RouteDirectionCoordinate] = []
            var currentPoints: [RDPoint] = []
            var currentStartIndex = 0
            var firstValidIndex: Int? = nil
            var lastValidIndex: Int? = nil
            var pieceIndex = 0

            func closePiece(endIndex: Int, reachesFragmentEnd: Bool) {
                guard currentCoordinates.count >= 2, let firstValid = firstValidIndex else {
                    currentCoordinates = []
                    currentPoints = []
                    firstValidIndex = nil
                    return
                }
                pieces.append(RDPiece(
                    fragmentIndex: fragmentIndex,
                    pieceIndex: pieceIndex,
                    fragmentID: fragment.id,
                    traversalID: fragment.traversalID,
                    colorHex: fragment.colorHex,
                    continuityBefore: fragment.continuityBefore,
                    coordinates: currentCoordinates,
                    points: currentPoints,
                    startCoordinateIndex: currentStartIndex,
                    endCoordinateIndex: endIndex,
                    startsAtFragmentStart: firstValid == 0,
                    endsAtFragmentEnd: reachesFragmentEnd
                ))
                pieceIndex += 1
                currentCoordinates = []
                currentPoints = []
                firstValidIndex = nil
            }

            for (coordinateIndex, raw) in fragment.coordinates.enumerated() {
                guard raw.count == 2 else {
                    closePiece(endIndex: max(currentStartIndex, coordinateIndex - 1), reachesFragmentEnd: false)
                    continue
                }
                let coordinate = RouteDirectionCoordinate(longitude: raw[0], latitude: raw[1])
                guard coordinate.isValid else {
                    closePiece(endIndex: max(currentStartIndex, coordinateIndex - 1), reachesFragmentEnd: false)
                    continue
                }
                let point = projector.project(coordinate)
                if firstValidIndex == nil {
                    firstValidIndex = coordinateIndex
                    currentStartIndex = coordinateIndex
                }
                lastValidIndex = coordinateIndex
                if let lastPoint = currentPoints.last,
                   lastPoint.distance(to: point) < options.minimumEdgeLengthMeters {
                    // Adjacent repeated or zero-length input: consume the vertex
                    // in traversal order but do not create a zero-length edge.
                    continue
                }
                currentCoordinates.append(coordinate)
                currentPoints.append(point)
            }
            let reachesEnd = lastValidIndex == fragment.coordinates.count - 1
            closePiece(endIndex: max(currentStartIndex, fragment.coordinates.count - 1),
                       reachesFragmentEnd: reachesEnd)
        }
        return pieces
    }

    private static func joinPieces(_ pieces: [RDPiece], options: RouteDirectionOptions) -> [RDProjectedRun] {
        var builders: [RDRunBuilder] = []
        var current: RDRunBuilder? = nil
        var lastPiece: RDPiece? = nil

        for piece in pieces {
            var joined = false
            if var builder = current, let previous = lastPiece {
                let adjacentOriginalFragments = piece.fragmentIndex == previous.fragmentIndex + 1
                let continuityAllows = piece.continuityBefore == .continuous
                let cleanBoundary = previous.endsAtFragmentEnd && piece.startsAtFragmentStart
                let sameTraversal = piece.traversalID == previous.traversalID
                if adjacentOriginalFragments && continuityAllows && cleanBoundary && sameTraversal,
                   let end = builder.points.last, let start = piece.points.first {
                    let separation = end.distance(to: start)
                    if separation <= options.joinToleranceMeters {
                        builder.append(piece, dropFirstVertex: separation <= max(options.minimumEdgeLengthMeters, options.joinToleranceMeters))
                        current = builder
                        joined = true
                    }
                }
            }
            if !joined {
                if let builder = current { builders.append(builder) }
                var builder = RDRunBuilder(traversalID: piece.traversalID)
                builder.start(with: piece)
                current = builder
            }
            lastPiece = piece
        }
        if let builder = current { builders.append(builder) }

        return builders.enumerated().compactMap { index, builder in
            let run = RDProjectedRun(index: index, builder: builder)
            return run.length > 0 && run.points.count >= 2 ? run : nil
        }
    }

    private static func sampleDistances(length: Double, step: Double) -> [Double] {
        guard length > 0, step > 0 else { return [] }
        var result: [Double] = []
        var distance = 0.0
        while distance < length {
            result.append(distance)
            distance += step
        }
        if result.isEmpty || abs((result.last ?? 0) - length) > step * 0.25 {
            result.append(length)
        } else if let last = result.last, abs(last - length) > 1e-7 {
            result.append(length)
        }
        return result
    }

    private static func detectSharedCorridorIntervals(
        in runs: [RDProjectedRun],
        options: RouteDirectionOptions
    ) -> [[RDInterval]] {
        var probes: [RDProbe] = []
        var probeIndexesByRun: [[Int]] = Array(repeating: [], count: runs.count)
        let probeStep = options.effectiveCorridorProbeSpacingMeters

        for (runIndex, run) in runs.enumerated() {
            for distance in sampleDistances(length: run.length, step: probeStep) {
                let index = probes.count
                probes.append(RDProbe(runIndex: runIndex,
                                      distance: distance,
                                      point: run.point(at: distance),
                                      tangent: run.tangent(at: distance)))
                probeIndexesByRun[runIndex].append(index)
            }
        }
        guard probes.count > 1 else { return Array(repeating: [], count: runs.count) }

        let tolerance = options.corridorLateralToleranceMeters
        var index = RDSpatialIndex(cellSize: max(tolerance * 2, probeStep))
        for probe in probes { _ = index.insert(probe.point) }

        var matched = Array(repeating: false, count: probes.count)
        let minimumTraversalSeparation = options.effectiveMinimumSharedCorridorLengthMeters
        for (probeIndex, probe) in probes.enumerated() {
            for otherIndex in index.query(around: probe.point, radius: tolerance) where otherIndex > probeIndex {
                let other = probes[otherIndex]
                guard runs[probe.runIndex].traversalID == runs[other.runIndex].traversalID else { continue }
                if probe.runIndex == other.runIndex,
                   abs(probe.distance - other.distance) < minimumTraversalSeparation {
                    continue
                }
                guard probe.point.distance(to: other.point) <= tolerance else { continue }
                let opposedness = probe.tangent.dot(other.tangent)
                guard opposedness <= options.opposedTangentDotThreshold else { continue }
                matched[probeIndex] = true
                matched[otherIndex] = true
            }
        }

        var result: [[RDInterval]] = Array(repeating: [], count: runs.count)
        let minimumLength = options.effectiveMinimumSharedCorridorLengthMeters
        for (runIndex, indexes) in probeIndexesByRun.enumerated() {
            guard !indexes.isEmpty else { continue }
            var flags = indexes.map { matched[$0] }

            // Close isolated one-probe dropouts caused by local curvature or
            // unequal vertex spacing. This does not bridge geographic gaps: the
            // probes themselves are continuous samples inside one valid run.
            if flags.count > 2 {
                for position in 1..<(flags.count - 1) where !flags[position] {
                    if flags[position - 1] && flags[position + 1] { flags[position] = true }
                }
            }

            var sequences: [(start: Int, end: Int)] = []
            var start: Int? = nil
            for position in flags.indices {
                if flags[position], start == nil { start = position }
                if !flags[position], let sequenceStart = start {
                    sequences.append((sequenceStart, position - 1))
                    start = nil
                }
            }
            if let sequenceStart = start { sequences.append((sequenceStart, flags.count - 1)) }

            let run = runs[runIndex]
            for sequence in sequences {
                let firstProbe = probes[indexes[sequence.start]]
                let lastProbe = probes[indexes[sequence.end]]
                let observedLength = lastProbe.distance - firstProbe.distance + probeStep
                guard observedLength >= minimumLength else { continue }
                result[runIndex].append(RDInterval(
                    start: max(0, firstProbe.distance - probeStep * 0.5),
                    end: min(run.length, lastProbe.distance + probeStep * 0.5)
                ))
            }
            result[runIndex].sort { $0.start < $1.start }
            var merged: [RDInterval] = []
            for interval in result[runIndex] {
                if var last = merged.last, interval.start <= last.end + probeStep {
                    last.end = max(last.end, interval.end)
                    merged[merged.count - 1] = last
                } else {
                    merged.append(interval)
                }
            }
            result[runIndex] = merged
        }
        return result
    }

    private static func makeCandidates(
        runs: [RDProjectedRun],
        projector: RDProjector,
        sharedIntervals: [[RDInterval]],
        options: RouteDirectionOptions
    ) -> [RDCandidate] {
        var candidates: [RDCandidate] = []
        var sequence = 0
        let spacing = options.anchorSpacingMeters
        let margin = options.effectiveEndpointMarginMeters
        let epsilon = 1e-7

        for (runIndex, run) in runs.enumerated() {
            guard run.length >= margin * 2 - epsilon else { continue }
            var distance = margin
            var anchorOrdinal = 0
            while distance <= run.length - margin + epsilon {
                let point = run.point(at: distance)
                let tangent = run.tangent(at: distance).normalized
                let shared = sharedIntervals[runIndex].contains { $0.contains(distance) }
                candidates.append(RDCandidate(
                    id: "\(run.id)-anchor-\(anchorOrdinal)",
                    runIndex: runIndex,
                    runID: run.id,
                    traversalID: run.traversalID,
                    sequenceIndex: sequence,
                    distanceAlongRun: distance,
                    centerPoint: point,
                    centerlineCoordinate: projector.unproject(point),
                    tangent: tangent,
                    colorHex: run.piece(containing: distance)?.piece.colorHex,
                    sharedCorridor: shared,
                    corridorIndex: nil,
                    lateralOffset: 0,
                    eliminated: false
                ))
                sequence += 1
                anchorOrdinal += 1
                distance += spacing
            }
        }
        return candidates
    }

    /// Returns candidate indexes rejected by renderer-supplied exclusion
    /// zones. Zones are indexed in the same uniform grid as geometry probes,
    /// so pin-heavy routes do not require an all-pairs scan.
    private static func rejectionIndexesForExclusionZones(
        candidates: [RDCandidate],
        exclusions: [RouteDirectionExclusion],
        projector: RDProjector
    ) -> [Int: String] {
        let zones: [(id: String, point: RDPoint, radius: Double)] = exclusions.compactMap { exclusion in
            guard exclusion.coordinate.isValid, exclusion.radiusMeters > 0 else { return nil }
            return (exclusion.id, projector.project(exclusion.coordinate), exclusion.radiusMeters)
        }
        guard !zones.isEmpty else { return [:] }
        let maximumRadius = max(1, zones.map(\.radius).max() ?? 1)
        var spatial = RDSpatialIndex(cellSize: maximumRadius)
        for zone in zones { _ = spatial.insert(zone.point) }

        var rejections: [Int: String] = [:]
        for position in candidates.indices where !candidates[position].eliminated {
            let candidate = candidates[position]
            let nearby = spatial.query(around: candidate.centerPoint, radius: maximumRadius)
            for zoneIndex in nearby {
                let zone = zones[zoneIndex]
                if candidate.centerPoint.distance(to: zone.point) <= zone.radius {
                    rejections[position] = zone.id
                    break
                }
            }
        }
        return rejections
    }

    private final class RDUnionFind {
        private var parent: [Int]
        init(count: Int) { parent = Array(0..<count) }
        func find(_ value: Int) -> Int {
            if parent[value] != value { parent[value] = find(parent[value]) }
            return parent[value]
        }
        func union(_ lhs: Int, _ rhs: Int) {
            let a = find(lhs)
            let b = find(rhs)
            if a != b { parent[max(a, b)] = min(a, b) }
        }
    }

    private static func canonicalAxis(_ axis: RDPoint) -> RDPoint {
        var result = axis.normalized
        if result.length == 0 { result = RDPoint(x: 1, y: 0) }
        if result.x < -1e-12 || (abs(result.x) <= 1e-12 && result.y < 0) {
            result = result * -1
        }
        return result
    }

    /// Marks all but a deterministic alternating subset of shared-corridor
    /// candidates for rejection. The walk is in canonical spatial order along
    /// each corridor, not in route traversal order, so exact out-and-back
    /// phase collisions cannot cause the first traversal direction to win
    /// every position.
    private static func resolveSharedCorridors(
        candidates: inout [RDCandidate],
        options: RouteDirectionOptions
    ) -> Set<Int> {
        let sharedPositions = candidates.indices.filter {
            candidates[$0].sharedCorridor && !candidates[$0].eliminated
        }
        guard !sharedPositions.isEmpty else { return [] }

        let linkage = options.anchorSpacingMeters * 1.05
        var spatial = RDSpatialIndex(cellSize: max(1, linkage))
        for position in sharedPositions { _ = spatial.insert(candidates[position].centerPoint) }
        let union = RDUnionFind(count: sharedPositions.count)
        for localIndex in sharedPositions.indices {
            let point = candidates[sharedPositions[localIndex]].centerPoint
            for otherLocal in spatial.query(around: point, radius: linkage) where otherLocal > localIndex {
                let other = candidates[sharedPositions[otherLocal]].centerPoint
                if point.distance(to: other) <= linkage { union.union(localIndex, otherLocal) }
            }
        }

        var clusters: [Int: [Int]] = [:] // union root -> local indexes in sharedPositions
        for localIndex in sharedPositions.indices {
            clusters[union.find(localIndex), default: []].append(localIndex)
        }
        let orderedClusters = clusters.keys.sorted().map { clusters[$0] ?? [] }
        var rejected: Set<Int> = []

        for (clusterIndex, localIndexes) in orderedClusters.enumerated() {
            let positions = localIndexes.map { sharedPositions[$0] }
            for position in positions {
                candidates[position].corridorIndex = clusterIndex
                candidates[position].lateralOffset = options.sharedCorridorOffsetMeters
            }
            guard positions.count > 1 else { continue }

            // Dominant axis from the 2x2 covariance matrix. The sign is made
            // canonical so the first direction choice is deterministic and not
            // dependent on endpoint order or dictionary enumeration.
            var mean = RDPoint(x: 0, y: 0)
            for position in positions { mean = mean + candidates[position].centerPoint }
            mean = mean * (1 / Double(positions.count))
            var xx = 0.0
            var xy = 0.0
            var yy = 0.0
            for position in positions {
                let delta = candidates[position].centerPoint - mean
                xx += delta.x * delta.x
                xy += delta.x * delta.y
                yy += delta.y * delta.y
            }
            let theta = 0.5 * atan2(2 * xy, xx - yy)
            var axis = RDPoint(x: cos(theta), y: sin(theta))
            if xx + yy <= 1e-9, let first = positions.first {
                axis = candidates[first].tangent
            }
            axis = canonicalAxis(axis)

            struct GroupItem {
                let position: Int
                let z: Double
                let perpendicular: Double
                let sign: Int
            }
            let normal = RDPoint(x: -axis.y, y: axis.x)
            var items: [GroupItem] = positions.map { position in
                let candidate = candidates[position]
                let z = candidate.centerPoint.dot(axis)
                let perpendicular = candidate.centerPoint.dot(normal)
                let raw = candidate.tangent.dot(axis)
                let sign = raw >= 0 ? 1 : -1
                return GroupItem(position: position, z: z, perpendicular: perpendicular, sign: sign)
            }
            items.sort { lhs, rhs in
                if abs(lhs.z - rhs.z) > 1e-9 { return lhs.z < rhs.z }
                if abs(lhs.perpendicular - rhs.perpendicular) > 1e-9 {
                    return lhs.perpendicular < rhs.perpendicular
                }
                return candidates[lhs.position].sequenceIndex < candidates[rhs.position].sequenceIndex
            }

            let groupingTolerance = max(1.5, options.anchorSpacingMeters * 0.15)
            let perpendicularTolerance = max(groupingTolerance,
                                             options.corridorLateralToleranceMeters * 1.5)
            var groups: [[GroupItem]] = []
            for item in items {
                if var last = groups.last,
                   let representative = last.first,
                   abs(item.z - representative.z) <= groupingTolerance,
                   abs(item.perpendicular - representative.perpendicular) <= perpendicularTolerance {
                    last.append(item)
                    groups[groups.count - 1] = last
                } else {
                    groups.append([item])
                }
            }

            var selectedPositions = Set<Int>()
            var lastSign: Int? = nil
            var lastZ: Double? = nil
            for group in groups {
                var representatives: [Int: GroupItem] = [:]
                let orderedItems = group.sorted {
                    candidates[$0.position].sequenceIndex < candidates[$1.position].sequenceIndex
                }
                for item in orderedItems where representatives[item.sign] == nil {
                    representatives[item.sign] = item
                }
                let z = group.map(\.z).reduce(0, +) / Double(group.count)
                var chosen: GroupItem? = nil
                if let previousSign = lastSign {
                    if let opposite = representatives[-previousSign] {
                        // Strict alternation whenever both directions have a
                        // candidate at this longitudinal position.
                        chosen = opposite
                    } else if let previousZ = lastZ,
                              z - previousZ >= options.anchorSpacingMeters * 0.75,
                              let only = orderedItems.first {
                        // A missing opposite direction may reappear after a
                        // sufficient longitudinal gap; do not create duplicate
                        // same-direction ink merely because sampling phases differ.
                        chosen = only
                    }
                } else if let positive = representatives[1] {
                    // Canonical-axis positive is a deterministic tie-breaker.
                    // It is not arbitrary per input: reversed stored geometry
                    // reverses tangent signs in the same canonical frame.
                    chosen = positive
                } else {
                    chosen = orderedItems.first
                }

                if let chosen {
                    selectedPositions.insert(chosen.position)
                    lastSign = chosen.sign
                    lastZ = z
                }
            }
            for position in positions where !selectedPositions.contains(position) {
                rejected.insert(position)
            }
        }
        return rejected
    }

    /// Online deterministic collision pass for final display anchors. Only
    /// already accepted anchors are inserted in the grid. The radius is very
    /// small; this handles isolated crossings and hairpin clutter after the
    /// semantic opposed-corridor pass rather than reclassifying switchbacks.
    private static func rejectionIndexesForIsolatedYields(
        candidates: [RDCandidate],
        options: RouteDirectionOptions
    ) -> [Int: String] {
        let radius = options.anchorYieldRadiusMeters
        guard radius > 0 else { return [:] }
        var spatial = RDSpatialIndex(cellSize: max(1, radius))
        var acceptedPositions: [Int] = []
        var rejections: [Int: String] = [:]

        let ordered = candidates.indices.filter { !candidates[$0].eliminated }.sorted {
            candidates[$0].sequenceIndex < candidates[$1].sequenceIndex
        }
        for position in ordered {
            let candidate = candidates[position]
            let point = candidate.displayPoint
            var conflict: Int? = nil
            for otherPosition in spatial.query(around: point, radius: radius) {
                let otherIndex = acceptedPositions[otherPosition]
                let other = candidates[otherIndex]
                // Distinct traversal identities represent distinct routes.
                // Their chevrons must both survive an overlap; only anchors in
                // one traversal may yield to reduce isolated self-clutter.
                if candidate.traversalID == other.traversalID,
                   point.distance(to: other.displayPoint) <= radius {
                    conflict = otherIndex
                    break
                }
            }
            if let conflict {
                rejections[position] = "yielded to \(candidates[conflict].id)"
            } else {
                acceptedPositions.append(position)
                _ = spatial.insert(point)
            }
        }
        return rejections
    }
}
