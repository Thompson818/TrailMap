import SwiftUI
import PDFKit
import CoreLocation

struct ViewportState: Codable, Equatable {
    var center: CGPoint
    var scale: CGFloat
    var angle: CGFloat
}

struct MapReadout: Equatable {
    var northAngle: CGFloat = 0
    var metersPerPoint: Double = 0
}

struct CanvasMapPin: Identifiable, Equatable {
    var id: String
    var icon: String
    var coordinates: [Double]
    /// Optional display name shown as a label next to the pin on vector maps.
    /// Defaults to nil so existing call sites keep compiling; falls back to
    /// the pin id when nil.
    var name: String? = nil
}

protocol MapViewportCommands: AnyObject {
    func recenter(_ location: CLLocation)
    func recenterToRegion()
    func frameRoute(_ coordinates: [[Double]])
    func frameRoute(_ coordinates: [[Double]], bottomInset: CGFloat)
    func northUp()
    func focus(on coordinate: [Double], metersPerPoint: Double)
}

extension MapViewportCommands {
    func frameRoute(_ coordinates: [[Double]], bottomInset: CGFloat) { frameRoute(coordinates) }
    func focus(on coordinate: [Double], metersPerPoint: Double) {}
}

private final class RouteOverlayView: UIView {
    var reference: GeoReference
    var segments: [CanvasRouteSegment] = [] { didSet { setNeedsDisplay() } }
    var pins: [CanvasMapPin] = [] { didSet { setNeedsDisplay() } }
    var explorerModel: RouteExplorerRenderModel = .empty {
        didSet {
            rebuildExplorerGlintLines()
            syncExplorerShimmerTimer()
            setNeedsDisplay()
        }
    }
    private var explorerShimmerTimer: Timer?
    private var explorerShimmerPhase = 0.0
    private var explorerGlintLines: [(routeID: String, line: [[Double]], length: Double)] = []
    private var lastExplorerCameraActivity = Date.distantPast
    var mapScale: CGFloat = 1 { didSet { setNeedsDisplay() } }
    var selectedPointCoordinate: [Double]? { didSet { setNeedsDisplay() } }
    var selectedPinCoordinate: [Double]? { didSet { setNeedsDisplay() } }
    init(reference: GeoReference) { self.reference = reference; super.init(frame: .zero); backgroundColor = .clear; isUserInteractionEnabled = false }
    required init?(coder: NSCoder) { fatalError() }
    deinit { explorerShimmerTimer?.invalidate() }

    func noteExplorerCameraActivity() { lastExplorerCameraActivity = Date() }

    private func rebuildExplorerGlintLines() {
        var longest: [String: (line: [[Double]], length: Double)] = [:]
        for line in explorerModel.lines where explorerModel.shimmerRouteIDs.contains(line.routeID) {
            let length = RouteExplorerEngine.lineLengthMeters(line.coordinates)
            if length > (longest[line.routeID]?.length ?? 0) {
                longest[line.routeID] = (line.coordinates, length)
            }
        }
        explorerGlintLines = explorerModel.shimmerRouteIDs.prefix(RouteExplorerEngine.maximumShimmeringRoutes).compactMap {
            guard let match = longest[$0] else { return nil }
            return ($0, match.line, match.length)
        }
    }

    private func syncExplorerShimmerTimer() {
        let active = !explorerModel.shimmerRouteIDs.isEmpty
        if active, explorerShimmerTimer == nil {
            explorerShimmerTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                self?.updateExplorerShimmer()
            }
        } else if !active {
            explorerShimmerTimer?.invalidate()
            explorerShimmerTimer = nil
        }
    }

    private func updateExplorerShimmer() {
        guard window != nil else { return }
        if Date().timeIntervalSince(lastExplorerCameraActivity) > 0.35 {
            explorerShimmerPhase = (explorerShimmerPhase + 0.0125).truncatingRemainder(dividingBy: 1)
            setNeedsDisplay()
        }
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let inverseScale = 1 / max(mapScale, 0.1)
        func projected(_ coordinate: [Double]) -> CGPoint? {
            guard coordinate.count == 2, let point = reference.point(latitude: coordinate[1], longitude: coordinate[0]) else { return nil }
            return CGPoint(x: point.x-reference.box.minX, y: reference.box.maxY-point.y)
        }

        // Explorer ink stays quieter than the active-route ink: dark casing,
        // a thin colored core, then a sparse warm glint moving start-to-end.
        for line in explorerModel.lines {
            let points = line.coordinates.compactMap(projected)
            guard points.count > 1, let color = Self.color(line.color) else { continue }
            context.setLineCap(.round); context.setLineJoin(.round)
            context.setStrokeColor(UIColor(red: 27/255, green: 32/255, blue: 37/255,
                                           alpha: line.emphasized ? 0.92 : 0.72).cgColor)
            context.setLineWidth((line.emphasized ? 6.4 : 5.2) * inverseScale)
            context.beginPath(); context.move(to: points[0]); for point in points.dropFirst() { context.addLine(to: point) }; context.strokePath()
            context.setStrokeColor(color.withAlphaComponent(line.opacity).cgColor)
            context.setLineWidth((line.emphasized ? 3.2 : 2.1) * inverseScale)
            context.beginPath(); context.move(to: points[0]); for point in points.dropFirst() { context.addLine(to: point) }; context.strokePath()
        }
        for item in explorerGlintLines {
            let coordinates = RouteExplorerEngine.glint(for: item.line, routeID: item.routeID,
                                                        phase: explorerShimmerPhase, totalMeters: item.length)
            let points = coordinates.compactMap(projected)
            guard points.count > 1 else { continue }
            context.setStrokeColor(UIColor(red: 247/255, green: 242/255, blue: 229/255, alpha: 0.72).cgColor)
            context.setLineWidth(3.1 * inverseScale)
            context.setLineCap(.round); context.setLineJoin(.round)
            context.beginPath(); context.move(to: points[0]); for point in points.dropFirst() { context.addLine(to: point) }; context.strokePath()
        }

        // 1. Route ink. Keep every route stroke below every direction chevron;
        // control points and pins are drawn after arrows regardless of segment order.
        for segment in segments where segment.visible {
            guard let color = Self.color(segment.color) else { continue }
            let points = segment.coordinates.compactMap { coordinate -> CGPoint? in
                guard coordinate.count == 2, let p = reference.point(latitude: coordinate[1], longitude: coordinate[0]) else { return nil }
                return CGPoint(x: p.x-reference.box.minX, y: reference.box.maxY-p.y)
            }
            if points.count > 1 {
                context.setStrokeColor(color.cgColor); context.setLineWidth(3 * inverseScale); context.setLineCap(.round); context.setLineJoin(.round)
                context.setLineDash(phase: 0, lengths: segment.dashed ? [6 * inverseScale, 4 * inverseScale] : [])
                context.beginPath(); context.move(to: points[0]); for point in points.dropFirst() { context.addLine(to: point) }; context.strokePath()
            }
        }
        context.setLineDash(phase: 0, lengths: [])

        // 2. Direction arrows, clipped and projected in the same PDF-sheet
        // coordinate system as the route ink.
        drawDirectionChevrons(in: context, inverseScale: inverseScale)

        // 3. Route edit/control points.
        for segment in segments where segment.visible {
            guard let color = Self.color(segment.color) else { continue }
            for (index, coordinate) in segment.pointCoordinates.enumerated() {
                guard coordinate.count == 2, let p = reference.point(latitude: coordinate[1], longitude: coordinate[0]) else { continue }
                let center = CGPoint(x: p.x-reference.box.minX, y: reference.box.maxY-p.y)
                let radius = 5 * inverseScale
                let pointColor = index < segment.pointColors.count
                    ? (Self.color(segment.pointColors[index]) ?? color) : color
                context.setFillColor(pointColor.cgColor); context.setStrokeColor(UIColor.white.cgColor); context.setLineWidth(1.5 * inverseScale)
                context.fillEllipse(in: CGRect(x: center.x-radius, y: center.y-radius, width: radius*2, height: radius*2))
                context.strokeEllipse(in: CGRect(x: center.x-radius, y: center.y-radius, width: radius*2, height: radius*2))
                if index < segment.pointLabels.count {
                    let text = segment.pointLabels[index] as NSString
                    text.draw(in: CGRect(x: center.x-12/mapScale, y: center.y-23/mapScale, width: 24/mapScale, height: 14/mapScale), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 10/max(mapScale, 0.1)), .foregroundColor: UIColor.white, .paragraphStyle: Self.centered])
                }
            }
        }

        // Explorer start badges use the app's charcoal/off-white pin language.
        // A single start gets a small route glyph; overlapping starts get a count.
        for badge in explorerModel.badges {
            guard let center = projected(badge.coordinate) else { continue }
            let radius = (badge.count > 1 ? 15 : 12) * inverseScale
            let circle = CGRect(x: center.x-radius, y: center.y-radius, width: radius*2, height: radius*2)
            context.setFillColor(UIColor(red: 49/255, green: 52/255, blue: 56/255, alpha: 1).cgColor)
            context.setStrokeColor(UIColor(red: 242/255, green: 242/255, blue: 239/255, alpha: 0.95).cgColor)
            context.setLineWidth((badge.emphasized ? 2.2 : 1.5) * inverseScale)
            context.fillEllipse(in: circle); context.strokeEllipse(in: circle)
            if badge.count > 1 {
                let text = String(badge.count) as NSString
                text.draw(in: circle, withAttributes: [
                    .font: UIFont.boldSystemFont(ofSize: 11 * inverseScale),
                    .foregroundColor: UIColor(red: 242/255, green: 242/255, blue: 239/255, alpha: 1),
                    .paragraphStyle: Self.centered
                ])
            } else {
                let unit = radius / 12
                context.saveGState()
                context.translateBy(x: center.x, y: center.y)
                let path = CGMutablePath()
                path.move(to: CGPoint(x: -5.4 * unit, y: 4.2 * unit))
                path.addLine(to: CGPoint(x: -1.8 * unit, y: -0.8 * unit))
                path.addLine(to: CGPoint(x: 1.7 * unit, y: 1.4 * unit))
                path.addLine(to: CGPoint(x: 5.2 * unit, y: -4.3 * unit))
                context.addPath(path)
                context.setStrokeColor(UIColor(red: 242/255, green: 242/255, blue: 239/255, alpha: 0.96).cgColor)
                context.setLineWidth(1.9 * inverseScale)
                context.setLineCap(.round); context.setLineJoin(.round)
                context.strokePath()
                context.restoreGState()
            }
        }

        // 4. Pins and selection affordances remain above the decorative arrows.
        for pin in pins {
            guard pin.coordinates.count == 2,
                  let p = reference.point(latitude: pin.coordinates[1], longitude: pin.coordinates[0]) else { continue }
            let center = CGPoint(x: p.x-reference.box.minX, y: reference.box.maxY-p.y)
            let radius = 10 * inverseScale
            // Dark circular badge with white ring + emoji glyph — matches the
            // web app's `.hiking-pin` visual and the vector-tile pin badges.
            context.setFillColor(UIColor(red: 49/255, green: 52/255, blue: 56/255, alpha: 1).cgColor)
            context.setStrokeColor(UIColor.white.cgColor); context.setLineWidth(1.5 * inverseScale)
            let circle = CGRect(x: center.x-radius, y: center.y-radius, width: radius*2, height: radius*2)
            context.fillEllipse(in: circle); context.strokeEllipse(in: circle)
            let glyph: String
            switch pin.icon {
            case "campsite": glyph = "⛺\u{FE0F}"
            case "campfire": glyph = "🔥"
            case "water": glyph = "💧"
            case "trailhead": glyph = "🥾"
            case "viewpoint": glyph = "⛰\u{FE0F}"
            default: glyph = "●"
            }
            let text = glyph as NSString
            text.draw(in: CGRect(x: center.x-radius, y: center.y-radius, width: radius*2, height: radius*2),
                      withAttributes: [.font: UIFont.systemFont(ofSize: 11 * inverseScale), .foregroundColor: UIColor.white,
                                       .paragraphStyle: Self.centered])
        }
        // Selection marker: rounded-rectangle double ring — dark outline behind
        // an orange accent ring so it reads over any basemap.
        func drawSelectionRing(at center: CGPoint, color: UIColor) {
            let radius = 15 * inverseScale
            let ring = CGRect(x: center.x-radius, y: center.y-radius, width: radius*2, height: radius*2)
            let path = UIBezierPath(roundedRect: ring, cornerRadius: radius*0.45)
            context.setStrokeColor(UIColor(red: 28/255, green: 33/255, blue: 38/255, alpha: 0.9).cgColor)
            context.setLineWidth(5 * inverseScale)
            context.addPath(path.cgPath); context.strokePath()
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(2.5 * inverseScale)
            context.addPath(path.cgPath); context.strokePath()
        }
        if let selectedPointCoordinate, selectedPointCoordinate.count == 2,
           let p = reference.point(latitude: selectedPointCoordinate[1], longitude: selectedPointCoordinate[0]) {
            let center = CGPoint(x: p.x-reference.box.minX, y: reference.box.maxY-p.y)
            drawSelectionRing(at: center, color: .orange)
        }
        if let selectedPinCoordinate, selectedPinCoordinate.count == 2,
           let p = reference.point(latitude: selectedPinCoordinate[1], longitude: selectedPinCoordinate[0]) {
            let center = CGPoint(x: p.x-reference.box.minX, y: reference.box.maxY-p.y)
            drawSelectionRing(at: center, color: UIColor(red: 206/255, green: 95/255, blue: 50/255, alpha: 1))
        }
    }

    private func localPoint(latitude: Double, longitude: Double, insidePage: Bool) -> CGPoint? {
        guard latitude.isFinite, longitude.isFinite,
              let point = reference.point(latitude: latitude, longitude: longitude) else { return nil }
        if insidePage, !reference.box.contains(point) { return nil }
        return CGPoint(x: point.x-reference.box.minX, y: reference.box.maxY-point.y)
    }

    private func sheetUnitsPerMeter() -> Double {
        guard let coordinate = segments.lazy.flatMap(\.coordinates).first(where: { $0.count == 2 && $0[0].isFinite && $0[1].isFinite }),
              let base = reference.point(latitude: coordinate[1], longitude: coordinate[0]) else { return 1 }
        let latitudeDelta = 0.00001
        guard let shifted = reference.point(latitude: coordinate[1] + latitudeDelta, longitude: coordinate[0]) else { return 1 }
        let sheetDistance = hypot(shifted.x-base.x, shifted.y-base.y)
        let meters = latitudeDelta * 111_132.954
        guard sheetDistance.isFinite, sheetDistance > 0 else { return 1 }
        return Double(sheetDistance) / meters
    }

    private func drawDirectionChevrons(in context: CGContext, inverseScale: CGFloat) {
        func planar(_ point: CGPoint) -> RouteDirectionPlanarPoint {
            RouteDirectionPlanarPoint(x: Double(point.x), y: Double(point.y))
        }
        func projectedInside(_ coordinate: [Double]) -> CGPoint? {
            guard coordinate.count == 2 else { return nil }
            return localPoint(latitude: coordinate[1], longitude: coordinate[0], insidePage: true)
        }

        // Feed one fragment per canvas segment and encode invalid/off-page
        // projections as non-finite holes. The standalone planar adapter splits
        // at those holes instead of bridging them, while hidden/guide rows keep
        // their ordinal positions so they still break continuity.
        let invalid = RouteDirectionPlanarPoint(x: Double.nan, y: Double.nan)
        let fragments: [RouteDirectionPlanarFragment] = segments.map { segment in
            let points = segment.coordinates.map { coordinate -> RouteDirectionPlanarPoint in
                guard let projected = projectedInside(coordinate) else { return invalid }
                return planar(projected)
            }
            return RouteDirectionPlanarFragment(
                id: segment.id,
                traversalID: CanvasRouteDirectionAdapter.defaultTraversalID,
                points: points,
                colorHex: segment.color,
                visible: segment.visible,
                role: CanvasRouteDirectionAdapter.directionRole(segment.directionRole),
                continuityBefore: segment.joinsPrevious ? .continuous : .broken
            )
        }

        var protected: [RouteDirectionPlanarExclusion] = []
        var emittedProtected = Set<String>()
        func appendProtected(_ coordinate: [Double], id: String) {
            guard let projected = projectedInside(coordinate) else { return }
            let point = planar(projected)
            let key = "\(point.x.bitPattern):\(point.y.bitPattern)"
            guard emittedProtected.insert(key).inserted else { return }
            protected.append(RouteDirectionPlanarExclusion(id: id, point: point,
                                                           radius: 24 * Double(inverseScale)))
        }
        for segment in segments where segment.visible && segment.directionRole == .route {
            for (index, coordinate) in segment.directionProtectedCoordinates.enumerated() {
                appendProtected(coordinate, id: "control:\(segment.id):\(index)")
            }
        }
        for (index, pin) in pins.enumerated() {
            appendProtected(pin.coordinates, id: "pin:\(pin.id):\(index)")
        }
        if let selectedPointCoordinate { appendProtected(selectedPointCoordinate, id: "selected-point") }
        if let selectedPinCoordinate { appendProtected(selectedPinCoordinate, id: "selected-pin") }

        // Spacing, endpoint clearance, lateral separation, and symbol size are
        // specified in stable screen points and inverse-scaled into sheet units.
        // Near-coincident corridor detection remains metric and is converted
        // through the PDF sheet's local affine scale, so zooming cannot make a
        // switchback look more or less like a retraced corridor.
        let inverse = Double(inverseScale)
        let unitsPerMeter = sheetUnitsPerMeter()
        let metersPerPoint = 1 / max(unitsPerMeter * Double(mapScale), Double.leastNonzeroMagnitude)
        guard metersPerPoint.isFinite, metersPerPoint <= 21 else { return }
        let options = RouteDirectionOptions(
            anchorSpacingMeters: 110 * inverse,
            endpointMarginMeters: 24 * inverse,
            corridorLateralToleranceMeters: max(0.05, 2.5 * unitsPerMeter),
            opposedTangentDotThreshold: -0.94,
            minimumSharedCorridorLengthMeters: max(0.1, 30 * unitsPerMeter),
            corridorProbeSpacingMeters: max(0.25, 5 * unitsPerMeter),
            sharedCorridorOffsetMeters: 4 * inverse,
            anchorYieldRadiusMeters: 2.5 * inverse,
            minimumEdgeLengthMeters: 0.001,
            joinToleranceMeters: 0.05
        )
        let anchors = RouteDirectionPlanarAnalyzer.analyze(
            fragments: fragments,
            exclusions: protected,
            options: options
        ).anchors

        let size = 8.5 * 1.3 * inverseScale
        let outline = UIColor(red: 27/255, green: 32/255, blue: 37/255, alpha: 0.95).cgColor
        let fill = UIColor(red: 247/255, green: 247/255, blue: 242/255, alpha: 0.96).cgColor
        for anchor in anchors {
            let center = CGPoint(x: anchor.x, y: anchor.y)
            // Anchors are generated only from on-page pieces. This final clip
            // guard also drops lateral offsets that land just outside the sheet.
            guard center.x >= 0, center.y >= 0,
                  center.x <= reference.box.width, center.y <= reference.box.height else { continue }
            context.saveGState()
            context.translateBy(x: center.x, y: center.y)
            // The sheet transform already carries map rotation. Use only the
            // local tangent in sheet coordinates; never add the viewport angle.
            context.rotate(by: atan2(CGFloat(anchor.tangentX), CGFloat(-anchor.tangentY)))
            let path = CGMutablePath()
            path.move(to: CGPoint(x: -size * 0.41, y: size * 0.41))
            path.addLine(to: CGPoint(x: 0, y: -size * 0.18))
            path.addLine(to: CGPoint(x: size * 0.41, y: size * 0.41))
            context.addPath(path)
            context.setStrokeColor(outline)
            context.setLineWidth(2.65 * 1.3 * inverseScale)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.drawPath(using: .stroke)
            context.addPath(path)
            context.setStrokeColor(fill)
            context.setLineWidth(1.45 * 1.3 * inverseScale)
            context.drawPath(using: .stroke)
            context.restoreGState()
        }
    }
    private static let centered: NSParagraphStyle = { let style = NSMutableParagraphStyle(); style.alignment = .center; return style }()
    private static func color(_ value: String) -> UIColor? {
        let hex = value.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard hex.count == 6, let number = UInt32(hex, radix: 16) else { return nil }
        return UIColor(red: CGFloat((number >> 16) & 255)/255, green: CGFloat((number >> 8) & 255)/255, blue: CGFloat(number & 255)/255, alpha: 1)
    }
}

private final class PDFSurface: UIView {
    override class var layerClass: AnyClass { CATiledLayer.self }
    let page: CGPDFPage
    let crop: CGRect
    init(page: CGPDFPage, crop: CGRect) {
        self.page = page; self.crop = crop
        super.init(frame: CGRect(origin: .zero, size: crop.size))
        isOpaque = true
        if let tiled = layer as? CATiledLayer {
            tiled.tileSize = CGSize(width: 512, height: 512)
            tiled.levelsOfDetail = 4
            tiled.levelsOfDetailBias = 4
        }
        contentScaleFactor = 1
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.setFillColor(UIColor.white.cgColor); ctx.fill(rect)
        ctx.saveGState()
        ctx.translateBy(x: -crop.minX, y: crop.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.drawPDFPage(page)
        ctx.restoreGState()
    }
}

private final class Marker: UIView {
    var radius: CGFloat = 0
    var heading: Double?
    var northAngle: Double = 0
    var mapScale: CGFloat = 1
    override func draw(_ rect: CGRect) {
        guard let c = UIGraphicsGetCurrentContext() else { return }
        let p = CGPoint(x: bounds.midX, y: bounds.midY)
        let r = max(8 / mapScale, radius)
        c.setFillColor(UIColor(red: 206/255, green: 95/255, blue: 50/255, alpha: 0.18).cgColor)
        c.fillEllipse(in: CGRect(x: p.x-r, y: p.y-r, width: r*2, height: r*2))
        c.saveGState(); c.translateBy(x: p.x, y: p.y)
        if let heading = heading {
            c.rotate(by: CGFloat(heading * .pi/180 + northAngle))
            let s = 1 / mapScale
            let cone = CGMutablePath()
            cone.move(to: .zero)
            cone.addArc(center: .zero, radius: 25*s, startAngle: -.pi/2-0.55,
                        endAngle: -.pi/2+0.55, clockwise: false)
            cone.closeSubpath()
            c.addPath(cone)
            c.setFillColor(UIColor(red: 206/255, green: 95/255, blue: 50/255, alpha: 0.4).cgColor)
            c.fillPath()
        }
        let r2 = 6 / mapScale
        c.setFillColor(UIColor(red: 206/255, green: 95/255, blue: 50/255, alpha: 1).cgColor)
        c.setStrokeColor(UIColor.white.cgColor); c.setLineWidth(2/mapScale)
        c.addEllipse(in: CGRect(x: -r2,y: -r2,width: 2*r2,height: 2*r2)); c.drawPath(using: .fillStroke)
        c.restoreGState()
    }
}

final class MapViewport: UIView, UIGestureRecognizerDelegate, MapViewportCommands {
    private let sheet: UIView
    private let ref: GeoReference
    private var marker: Marker?
    private var routeOverlay: RouteOverlayView?
    private var scaleValue: CGFloat = 1
    private var angle: CGFloat = 0
    private var initialized = false
    private var lastSize = CGSize.zero
    var onChange: ((MapReadout, ViewportState) -> Void)?
    var onMapTap: (([Double]) -> Void)?
    var onMarkerTap: (([Double]) -> Void)?
    var onMarkerMove: (([Double], [Double]) -> Void)?
    var onCenterChanged: (([Double]) -> Void)?
    var onExplorerTap: ((RouteExplorerTap) -> Void)?
    private var draggedMarker: [Double]?
    private let initialState: ViewportState?
    private var lastLocation: CLLocation?
    private var lastHeading: CLHeading?
    private var north: CGFloat {
        let det = ref.latX*ref.lonY-ref.latY*ref.lonX
        let dx = ref.lonY/det * ref.box.width
        let dy = ref.lonX/det * ref.box.height
        return atan2(dx, -dy)
    }
    init?(url: URL, reference: GeoReference, state: ViewportState?) {
        guard let document = PDFDocument(url: url), let page = document.page(at: 0)?.pageRef else { return nil }
        ref = reference
        initialState = state
        sheet = UIView(frame: CGRect(origin: .zero, size: reference.box.size))
        super.init(frame: .zero)
        backgroundColor = UIColor(white: 0.15, alpha: 1)
        isAccessibilityElement = true
        accessibilityLabel = "Map canvas"
        accessibilityIdentifier = "mapCanvas"
        clipsToBounds = true
        sheet.addSubview(PDFSurface(page: page, crop: reference.box))
        let routeLayer = RouteOverlayView(reference: reference)
        routeLayer.frame = sheet.bounds
        sheet.addSubview(routeLayer)
        routeOverlay = routeLayer
        let tap = UITapGestureRecognizer(target: self, action: #selector(mapTapped(_:)))
        tap.numberOfTapsRequired = 2
        tap.delegate = self
        addGestureRecognizer(tap)
        let select = UITapGestureRecognizer(target: self, action: #selector(markerTapped(_:)))
        select.require(toFail: tap)
        select.delegate = self
        addGestureRecognizer(select)
        // Retain the PDF document while its page is displayed.
        retainedDocument = document
        addSubview(sheet)
        for gesture in [UIPanGestureRecognizer(target: self, action: #selector(pan(_:))) as UIGestureRecognizer,
                        UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:))),
                        UIRotationGestureRecognizer(target: self, action: #selector(rotate(_:)))] {
            gesture.delegate = self
            addGestureRecognizer(gesture)
        }
    }
    private var retainedDocument: PDFDocument?
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastSize && bounds.width > 0 && bounds.height > 0 {
            let oldSize = lastSize
            lastSize = bounds.size
            if initialized && oldSize.width > 0 {
                sheet.center.x += (bounds.width-oldSize.width)/2
                sheet.center.y += (bounds.height-oldSize.height)/2
            }
            if !initialized {
                scaleValue = max(bounds.width/ref.box.width, bounds.height/ref.box.height)
                angle = 0
                sheet.center = CGPoint(x: bounds.midX,y: bounds.midY)
                if let state = initialState, state.scale.isFinite, state.scale > 0, state.angle.isFinite {
                    scaleValue = min(12, max(0.1, state.scale))
                    angle = state.angle
                    apply()
                    let restored = sheet.convert(state.center, to: self)
                    sheet.center.x += bounds.midX-restored.x
                    sheet.center.y += bounds.midY-restored.y
                }
                initialized = true
            }
            apply()
        }
    }
    private func apply() {
        sheet.transform = CGAffineTransform(rotationAngle: angle).scaledBy(x: scaleValue, y: scaleValue)
        routeOverlay?.mapScale = scaleValue
        updateMarker(lastLocation, heading: lastHeading)
        publish()
    }
    func setRouteSegments(_ segments: [CanvasRouteSegment], pins: [CanvasMapPin]) { routeOverlay?.segments = segments; routeOverlay?.pins = pins }
    func setExplorerOverlay(_ model: RouteExplorerRenderModel) { routeOverlay?.explorerModel = model }
    func setSelection(point: [Double]?, pin: [Double]?) {
        routeOverlay?.selectedPointCoordinate = point
        routeOverlay?.selectedPinCoordinate = pin
    }
    private func coordinate(at point: CGPoint) -> [Double]? {
        let local = sheet.convert(point, from: self)
        let u = local.x/ref.box.width, v = 1-local.y/ref.box.height
        let lat = ref.lat0 + ref.latX*Double(u) + ref.latY*Double(v)
        let lon = ref.lon0 + ref.lonX*Double(u) + ref.lonY*Double(v)
        guard lat.isFinite, lon.isFinite, (-90...90).contains(lat), (-180...180).contains(lon) else { return nil }
        return [lon, lat]
    }
    private func screenPoint(for coordinate: [Double]) -> CGPoint? {
        guard coordinate.count == 2, let projected = ref.point(latitude: coordinate[1], longitude: coordinate[0]) else { return nil }
        return sheet.convert(CGPoint(x: projected.x-ref.box.minX, y: ref.box.maxY-projected.y), to: self)
    }

    private func screenDistance(from point: CGPoint, to coordinates: [[Double]]) -> CGFloat? {
        let projected = coordinates.compactMap(screenPoint(for:))
        guard projected.count > 1 else { return nil }
        var best = CGFloat.infinity
        for (first, second) in zip(projected, projected.dropFirst()) {
            let dx = second.x - first.x, dy = second.y - first.y
            let lengthSquared = dx * dx + dy * dy
            let fraction = lengthSquared == 0 ? 0 : max(0, min(1, ((point.x - first.x) * dx + (point.y - first.y) * dy) / lengthSquared))
            let x = first.x + dx * fraction, y = first.y + dy * fraction
            best = min(best, hypot(point.x - x, point.y - y))
        }
        return best.isFinite ? best : nil
    }

    private func explorerHit(at point: CGPoint) -> RouteExplorerTap? {
        guard onExplorerTap != nil, let overlay = routeOverlay else { return nil }
        let model = overlay.explorerModel
        let badgeHits = model.badges.compactMap { badge -> (RouteExplorerStartBadge, CGFloat)? in
            guard let center = screenPoint(for: badge.coordinate) else { return nil }
            let distance = hypot(center.x-point.x, center.y-point.y)
            return distance <= (badge.count > 1 ? 30 : 26) ? (badge, distance) : nil
        }.sorted { $0.1 < $1.1 }
        if let badge = badgeHits.first?.0 {
            return RouteExplorerTap(routeIDs: [], badgeRouteIDs: badge.routeIDs)
        }
        var distances: [String: CGFloat] = [:]
        for line in model.lines {
            guard let distance = screenDistance(from: point, to: line.coordinates), distance <= 20 else { continue }
            for routeID in line.routeIDs {
                distances[routeID] = min(distances[routeID] ?? .infinity, distance)
            }
        }
        let routeIDs = distances.sorted { first, second in
            first.value == second.value ? first.key < second.key : first.value < second.value
        }.map(\.key)
        if routeIDs.isEmpty {
            return model == .empty ? nil : RouteExplorerTap()
        }
        return RouteExplorerTap(routeIDs: routeIDs, badgeRouteIDs: [])
    }

    private func nearestMarker(_ point: CGPoint) -> [Double]? {
        let all = (routeOverlay?.segments.flatMap(\.pointCoordinates) ?? []) + (routeOverlay?.pins.map(\.coordinates) ?? [])
        let candidates: [([Double], CGFloat)] = all.compactMap { c in
            guard c.count == 2, let p = ref.point(latitude: c[1], longitude: c[0]) else { return nil }
            let screen = sheet.convert(CGPoint(x: p.x-ref.box.minX, y: ref.box.maxY-p.y), to: self)
            return (c, hypot(screen.x-point.x, screen.y-point.y))
        }
        guard let nearest = candidates.min(by: { $0.1 < $1.1 }), nearest.1 <= 30 else { return nil }
        return nearest.0
    }
    @objc private func markerTapped(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        let location = gesture.location(in: self)
        if let explorer = explorerHit(at: location) { onExplorerTap?(explorer) }
        else if let marker = nearestMarker(location) { onMarkerTap?(marker) }
        else if let onMapTap, let point = coordinate(at: location) { onMapTap(point) }
    }
    @objc private func mapTapped(_ gesture: UITapGestureRecognizer) {
        if gesture.state == .ended, let point = coordinate(at: gesture.location(in: self)) { onMapTap?(point) }
    }
    private func publish() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let middle = CGPoint(x: bounds.midX,y: bounds.midY)
        let center = sheet.convert(middle, from: self)
        let state = ViewportState(center: center, scale: scaleValue, angle: angle)
        // Measure one screen point along the horizontal axis in geographic coordinates.
        let right = sheet.convert(CGPoint(x: middle.x+1,y: middle.y), from: self)
        func coordinate(_ p: CGPoint) -> CLLocation {
            let u = p.x/ref.box.width
            let v = 1-p.y/ref.box.height
            return CLLocation(latitude: ref.lat0+ref.latX*u+ref.latY*v,
                              longitude: ref.lon0+ref.lonX*u+ref.lonY*v)
        }
        let meters = coordinate(center).distance(from: coordinate(right))
        let readout = MapReadout(northAngle: north+angle, metersPerPoint: meters.isFinite ? meters : 0)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-trailmap-ui-testing") {
            accessibilityValue = String(format: "%.6f metersPerPoint", readout.metersPerPoint)
        }
        #endif
        let u = center.x/ref.box.width, v = 1-center.y/ref.box.height
        let centerLonLat = [ref.lon0+ref.lonX*u+ref.lonY*v, ref.lat0+ref.latX*u+ref.latY*v]
        DispatchQueue.main.async { [weak self] in
            self?.onChange?(readout, state)
            self?.onCenterChanged?(centerLonLat)
        }
    }
    @objc private func pan(_ g: UIPanGestureRecognizer) {
        routeOverlay?.noteExplorerCameraActivity()
        if g.state == .began, onMarkerMove != nil { draggedMarker = nearestMarker(g.location(in: self)) }
        if let start = draggedMarker {
            if g.state == .ended, let end = coordinate(at: g.location(in: self)) { onMarkerMove?(start, end); draggedMarker = nil }
            if g.state == .cancelled || g.state == .failed { draggedMarker = nil }
            return
        }
        let d = g.translation(in: self)
        sheet.center.x += d.x; sheet.center.y += d.y
        g.setTranslation(.zero, in: self)
        publish()
    }
    @objc private func pinch(_ g: UIPinchGestureRecognizer) {
        routeOverlay?.noteExplorerCameraActivity()
        let p = g.location(in: self)
        let next = min(12, max(0.1, scaleValue*g.scale))
        let ratio = next/scaleValue
        sheet.center = CGPoint(x: p.x+(sheet.center.x-p.x)*ratio, y: p.y+(sheet.center.y-p.y)*ratio)
        scaleValue = next; g.scale = 1; apply()
    }
    private func setAngle(_ value: CGFloat, around anchor: CGPoint) {
        routeOverlay?.noteExplorerCameraActivity()
        let local = sheet.convert(anchor, from: self)
        angle = value
        apply()
        let moved = sheet.convert(local, to: self)
        sheet.center.x += anchor.x-moved.x
        sheet.center.y += anchor.y-moved.y
        publish()
    }
    @objc private func rotate(_ g: UIRotationGestureRecognizer) {
        setAngle(angle+g.rotation, around: g.location(in: self))
        g.rotation = 0
    }
    func northUp() {
        setAngle(-north, around: CGPoint(x: bounds.midX,y: bounds.midY))
    }
    func recenterToRegion() {
        scaleValue = max(bounds.width/ref.box.width, bounds.height/ref.box.height)
        angle = 0
        sheet.center = CGPoint(x: bounds.midX, y: bounds.midY)
        apply()
    }
    func frameRoute(_ coordinates: [[Double]]) {
        frameRoute(coordinates, bottomInset: 200)
    }

    func frameRoute(_ coordinates: [[Double]], bottomInset: CGFloat) {
        let points = coordinates.compactMap { c -> CGPoint? in
            guard c.count == 2, let p = ref.point(latitude: c[1], longitude: c[0]) else { return nil }
            return CGPoint(x: p.x-ref.box.minX, y: ref.box.maxY-p.y)
        }
        guard let first = points.first else { recenterToRegion(); return }
        let minX = points.map(\.x).min() ?? first.x, maxX = points.map(\.x).max() ?? first.x
        let minY = points.map(\.y).min() ?? first.y, maxY = points.map(\.y).max() ?? first.y
        let inset = max(0, bottomInset)
        scaleValue = min(12, max(0.1, min((bounds.width-100)/max(maxX-minX, 60), max(100, bounds.height-inset-150)/max(maxY-minY, 60))))
        angle = 0; apply()
        let center = sheet.convert(CGPoint(x: (minX+maxX)/2, y: (minY+maxY)/2), to: self)
        sheet.center.x += bounds.midX-center.x; sheet.center.y += (bounds.height-inset)/2-center.y
        publish()
    }
    func recenter(_ location: CLLocation) {
        guard let p = ref.point(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude) else { return }
        let local = CGPoint(x: p.x-ref.box.minX, y: ref.box.maxY-p.y)
        let current = sheet.convert(local, to: self)
        sheet.center.x += bounds.midX-current.x
        sheet.center.y += bounds.midY-current.y
        publish()
    }
    func focus(on coordinate: [Double], metersPerPoint: Double) {
        guard coordinate.count == 2, coordinate[0].isFinite, coordinate[1].isFinite,
              metersPerPoint.isFinite, metersPerPoint > 0,
              let p = ref.point(latitude: coordinate[1], longitude: coordinate[0]) else { return }
        guard bounds.width > 0, bounds.height > 0 else { return }
        // Measure current meters per screen point at the viewport center using the
        // same affine sampling publish() uses for the scale bar.
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        let center = sheet.convert(middle, from: self)
        let right = sheet.convert(CGPoint(x: middle.x+1, y: middle.y), from: self)
        func sample(_ q: CGPoint) -> CLLocation {
            let u = q.x/ref.box.width
            let v = 1-q.y/ref.box.height
            return CLLocation(latitude: ref.lat0+ref.latX*u+ref.latY*v,
                              longitude: ref.lon0+ref.lonX*u+ref.lonY*v)
        }
        let current = sample(center).distance(from: sample(right))
        guard current.isFinite, current > 0 else { return }
        // metersPerPoint scales inversely with scaleValue; rescale, then center.
        scaleValue = min(12, max(0.1, scaleValue * CGFloat(current / metersPerPoint)))
        apply()
        let local = CGPoint(x: p.x-ref.box.minX, y: ref.box.maxY-p.y)
        let moved = sheet.convert(local, to: self)
        sheet.center.x += bounds.midX-moved.x
        sheet.center.y += bounds.midY-moved.y
        apply()
        publish()
    }
    func updateMarker(_ location: CLLocation?, heading: CLHeading?) {
        lastLocation = location; lastHeading = heading
        guard let loc = location, loc.horizontalAccuracy >= 0, abs(loc.timestamp.timeIntervalSinceNow) < 30,
              let p = ref.point(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude),
              ref.box.contains(p) else { marker?.removeFromSuperview(); marker = nil; return }
        let m = marker ?? Marker()
        if marker == nil { m.isUserInteractionEnabled = false; m.backgroundColor = .clear; sheet.addSubview(m); marker = m }
        let latMeters = 111_320.0
        let det = abs(ref.latX*ref.lonY-ref.latY*ref.lonX)
        let unitsPerDegree = max(ref.box.width*hypot(ref.lonY,ref.latY), ref.box.height*hypot(ref.lonX,ref.latX))/det
        let radius = min(ref.box.width, max(8/scaleValue, CGFloat(loc.horizontalAccuracy/latMeters*unitsPerDegree)))
        m.bounds = CGRect(x: 0,y: 0,width: radius*2+50/scaleValue,height: radius*2+50/scaleValue)
        m.center = CGPoint(x: p.x-ref.box.minX,y: ref.box.maxY-p.y)
        m.radius = radius; m.mapScale = scaleValue; m.northAngle = Double(north)
        if let h = heading, h.headingAccuracy >= 0, h.headingAccuracy <= 30, h.trueHeading >= 0 { m.heading = h.trueHeading } else { m.heading = nil }
        m.setNeedsDisplay()
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
}

struct MapCanvas: UIViewRepresentable {
    let url: URL
    let reference: GeoReference
    let location: CLLocation?
    let heading: CLHeading?
    let commands: CanvasCommands
    let state: ViewportState?
    let onChange: (MapReadout, ViewportState) -> Void
    var routeSegments: [CanvasRouteSegment] = []
    var routePins: [CanvasMapPin] = []
    var selectedPointCoordinate: [Double]? = nil
    var selectedPinCoordinate: [Double]? = nil
    var onMapTap: (([Double]) -> Void)? = nil
    var onMarkerTap: (([Double]) -> Void)? = nil
    var onMarkerMove: (([Double], [Double]) -> Void)? = nil
    var onCenterChanged: (([Double]) -> Void)? = nil
    var explorerOverlay: RouteExplorerRenderModel = .empty
    var onExplorerTap: ((RouteExplorerTap) -> Void)? = nil
    func makeUIView(context: Context) -> UIView {
        guard let view = MapViewport(url: url, reference: reference, state: state) else { return UILabel.unavailableMap() }
        commands.view = view
        view.onChange = onChange
        view.onMapTap = onMapTap
        view.onMarkerTap = onMarkerTap
        view.onMarkerMove = onMarkerMove
        view.onCenterChanged = onCenterChanged
        view.onExplorerTap = onExplorerTap
        view.setRouteSegments(routeSegments, pins: routePins)
        view.setExplorerOverlay(explorerOverlay)
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) {
        guard let view = uiView as? MapViewport else { return }
        view.onChange = onChange
        view.onMapTap = onMapTap
        view.onMarkerTap = onMarkerTap
        view.onMarkerMove = onMarkerMove
        view.onCenterChanged = onCenterChanged
        view.onExplorerTap = onExplorerTap
        view.setRouteSegments(routeSegments, pins: routePins)
        view.setExplorerOverlay(explorerOverlay)
        view.setSelection(point: selectedPointCoordinate, pin: selectedPinCoordinate)
        view.updateMarker(location, heading: heading)
    }
}
final class CanvasCommands: ObservableObject { weak var view: (any MapViewportCommands)? }
private extension UILabel {
    static func unavailableMap() -> UILabel {
        let label = UILabel()
        label.text = "Map source unavailable"
        label.textColor = .white
        label.textAlignment = .center
        label.backgroundColor = .darkGray
        return label
    }
}
