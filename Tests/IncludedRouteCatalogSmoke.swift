import Foundation
#if TRAILMAP_HOST_SUPPORT
@testable import TrailMapHostSupport
#endif

@main struct IncludedRouteCatalogSmoke {
    static func main() throws {
        func require(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String) {
            if !condition() { fatalError(message()) }
        }
        let coordinateToleranceMeters = 1.0
        func approximateMeters(_ lhs: [Double], _ rhs: [Double]) -> Double {
            guard lhs.count == 2, rhs.count == 2 else { return .infinity }
            let meanLatitudeRadians = (lhs[1] + rhs[1]) * .pi / 360
            let easting = (lhs[0] - rhs[0]) * cos(meanLatitudeRadians) * 111_320
            let northing = (lhs[1] - rhs[1]) * 110_540
            return hypot(easting, northing)
        }
        func coordinatesMatch(_ actual: [Double]?, _ expected: [Double]?, toleranceMeters: Double = coordinateToleranceMeters) -> Bool {
            guard let actual, let expected, actual.count == 2, expected.count == 2 else { return false }
            return approximateMeters(actual, expected) <= toleranceMeters
        }
        func jsonInt(_ value: Any?) -> Int? {
            guard let value else { return nil }
            if let integer = value as? Int { return integer }
            if let number = value as? NSNumber {
                let double = number.doubleValue
                return double.rounded() == double ? number.intValue : nil
            }
            if let string = value as? String { return Int(string) }
            return nil
        }
        typealias ProjectedPoint = (x: Double, y: Double)
        func projectedMeters(_ geometry: [[Double]]) -> [ProjectedPoint] {
            let referenceLon = geometry[0][0]
            let referenceLat = geometry[0][1]
            let cosine = cos(referenceLat * .pi / 180)
            return geometry.map { coordinate in
                (x: (coordinate[0] - referenceLon) * .pi / 180 * cosine * 6_371_000,
                 y: (coordinate[1] - referenceLat) * .pi / 180 * 6_371_000)
            }
        }
        func cumulativeDistances(_ points: [ProjectedPoint]) -> [Double] {
            var cumulative = [0.0]
            for index in 0..<(points.count - 1) {
                cumulative.append(cumulative[index] + hypot(points[index + 1].x - points[index].x,
                                                            points[index + 1].y - points[index].y))
            }
            return cumulative
        }
        func lowerBound(_ values: [Double], _ target: Double) -> Int {
            var lower = 0
            var upper = values.count
            while lower < upper {
                let middle = (lower + upper) / 2
                if values[middle] < target { lower = middle + 1 } else { upper = middle }
            }
            return lower
        }
        func interpolatedPoint(_ points: [ProjectedPoint], cumulative: [Double], distance: Double) -> ProjectedPoint {
            if distance <= 0 { return points[0] }
            if distance >= cumulative[cumulative.count - 1] { return points[points.count - 1] }
            let index = max(1, lowerBound(cumulative, distance))
            let first = points[index - 1]
            let second = points[index]
            let span = cumulative[index] - cumulative[index - 1]
            let fraction = span == 0 ? 0 : (distance - cumulative[index - 1]) / span
            return (x: first.x + (second.x - first.x) * fraction,
                    y: first.y + (second.y - first.y) * fraction)
        }
        func splitPolyline(_ points: [ProjectedPoint], cumulative: [Double], distance: Double) -> (first: [ProjectedPoint], second: [ProjectedPoint]) {
            if distance <= 0 { return (first: [points[0]], second: points) }
            if distance >= cumulative[cumulative.count - 1] { return (first: points, second: [points[points.count - 1]]) }
            let lower = lowerBound(cumulative, distance)
            if lower < cumulative.count && cumulative[lower] == distance {
                return (first: Array(points[...lower]), second: Array(points[lower...]))
            }
            let index = max(1, lower)
            let point = interpolatedPoint(points, cumulative: cumulative, distance: distance)
            return (first: Array(points[..<index]) + [point], second: [point] + Array(points[index...]))
        }
        func buildSegmentIndex(_ points: [ProjectedPoint], tolerance: Double) -> (grid: [String: [Int]], cellSize: Double) {
            let cellSize = max(tolerance, 1e-6)
            var grid: [String: [Int]] = [:]
            for segmentIndex in 0..<(points.count - 1) {
                let first = points[segmentIndex]
                let second = points[segmentIndex + 1]
                if first.x == second.x && first.y == second.y { continue }
                let minCellX = Int(floor((min(first.x, second.x) - tolerance) / cellSize))
                let maxCellX = Int(floor((max(first.x, second.x) + tolerance) / cellSize))
                let minCellY = Int(floor((min(first.y, second.y) - tolerance) / cellSize))
                let maxCellY = Int(floor((max(first.y, second.y) + tolerance) / cellSize))
                for cellX in minCellX...maxCellX {
                    for cellY in minCellY...maxCellY {
                        grid["\(cellX),\(cellY)", default: []].append(segmentIndex)
                    }
                }
            }
            return (grid: grid, cellSize: cellSize)
        }
        func projectionsOnPolyline(_ point: ProjectedPoint, points: [ProjectedPoint], cumulative: [Double], grid: [String: [Int]], cellSize: Double) -> (nearestDistance: Double, projections: [(distance: Double, along: Double)]) {
            let key = "\(Int(floor(point.x / cellSize))),\(Int(floor(point.y / cellSize)))"
            var nearestDistance = Double.infinity
            var projections: [(distance: Double, along: Double)] = []
            for segmentIndex in grid[key] ?? [] {
                let first = points[segmentIndex]
                let second = points[segmentIndex + 1]
                let vectorX = second.x - first.x
                let vectorY = second.y - first.y
                let lengthSquared = vectorX * vectorX + vectorY * vectorY
                if lengthSquared == 0 { continue }
                let rawFraction = ((point.x - first.x) * vectorX + (point.y - first.y) * vectorY) / lengthSquared
                let fraction = max(0, min(1, rawFraction))
                let projectedX = first.x + vectorX * fraction
                let projectedY = first.y + vectorY * fraction
                let distance = hypot(point.x - projectedX, point.y - projectedY)
                nearestDistance = min(nearestDistance, distance)
                projections.append((distance: distance, along: cumulative[segmentIndex] + sqrt(lengthSquared) * fraction))
            }
            return (nearestDistance: nearestDistance, projections: projections)
        }
        func directedCoverageError(source: [ProjectedPoint], target: [ProjectedPoint], tolerance: Double, sourceLabel: String) -> String? {
            let sourceCumulative = cumulativeDistances(source)
            let targetCumulative = cumulativeDistances(target)
            guard sourceCumulative[sourceCumulative.count - 1] > 0,
                  targetCumulative[targetCumulative.count - 1] > 0 else { return "degenerate reversed overlap" }
            let segmentIndex = buildSegmentIndex(target, tolerance: tolerance)
            let total = sourceCumulative[sourceCumulative.count - 1]
            let sampleCount = max(1, Int(ceil(total / (tolerance / 4))))
            var lastTargetAlong = 0.0
            for sampleIndex in 0...sampleCount {
                let along = total * Double(sampleIndex) / Double(sampleCount)
                let point = interpolatedPoint(source, cumulative: sourceCumulative, distance: along)
                let projectionResult = projectionsOnPolyline(point, points: target, cumulative: targetCumulative, grid: segmentIndex.grid, cellSize: segmentIndex.cellSize)
                if !(projectionResult.nearestDistance <= tolerance + 1e-9) {
                    return "\(sourceLabel) geometry leaves the reversed corridor by \(String(format: "%.2f", projectionResult.nearestDistance)) m near \(String(format: "%.1f", along)) m"
                }
                let viable = projectionResult.projections.filter {
                    $0.distance <= tolerance + 1e-9 && $0.along + tolerance >= lastTargetAlong
                }.map { $0.along }
                guard let nextTargetAlong = viable.min() else {
                    return "\(sourceLabel) geometry reverses course within the return corridor near \(String(format: "%.1f", along)) m"
                }
                lastTargetAlong = max(lastTargetAlong, nextTargetAlong)
            }
            return nil
        }
        func reversedOverlapError(_ geometry: [[Double]]) -> String? {
            let projected = projectedMeters(geometry)
            let cumulative = cumulativeDistances(projected)
            let halves = splitPolyline(projected, cumulative: cumulative, distance: cumulative[cumulative.count - 1] / 2)
            let reversedInbound = Array(halves.second.reversed())
            return directedCoverageError(source: halves.first, target: reversedInbound, tolerance: coordinateToleranceMeters, sourceLabel: "outbound")
                ?? directedCoverageError(source: reversedInbound, target: halves.first, tolerance: coordinateToleranceMeters, sourceLabel: "return")
        }
        func vertexMirrorClose(_ geometry: [[Double]]) -> Bool {
            for index in 0..<(geometry.count / 2) {
                if !coordinatesMatch(geometry[index], geometry[geometry.count - 1 - index]) { return false }
            }
            return true
        }
        func validateOutAndBackGeometry(_ geometry: [[Double]], routeID: String) {
            require(geometry.count >= 3, "\(routeID): out-and-back geometry has no interior turnaround")
            require(geometry.allSatisfy { $0.count == 2 }, "\(routeID): out-and-back geometry contains an invalid coordinate")
            require(coordinatesMatch(geometry.first, geometry.last),
                    "\(routeID): out-and-back start/finish differ by more than \(coordinateToleranceMeters) m")
            let projected = projectedMeters(geometry)
            let cumulative = cumulativeDistances(projected)
            let turnaround = interpolatedPoint(projected, cumulative: cumulative, distance: cumulative[cumulative.count - 1] / 2)
            require(hypot(turnaround.x - projected[0].x, turnaround.y - projected[0].y) > coordinateToleranceMeters,
                    "\(routeID): out-and-back reversal lacks a distinct interior turnaround")
            if !vertexMirrorClose(geometry), let overlapError = reversedOverlapError(geometry) {
                fatalError("\(routeID): out-and-back return does not retrace the outbound corridor: \(overlapError)")
            }
        }

        validateOutAndBackGeometry([
            [-120.12, 39.02], [-120.11, 39.02], [-120.10, 39.02],
            [-120.105, 39.02], [-120.115, 39.02], [-120.12, 39.0200001],
        ], routeID: "synthetic-unequal-vertex-out-and-back")

        let fixture = URL(fileURLWithPath: CommandLine.arguments[1])
        precondition(IncludedRouteCatalogLoader.validate(fixture, regionID: "tahoe-desolation",
                                                         catalogRevision: "fixture-routes-1",
                                                         compatibleMapRevision: "fixture-map-1"))
        precondition(!IncludedRouteCatalogLoader.validate(fixture, regionID: "wrong-region",
                                                          catalogRevision: "fixture-routes-1",
                                                          compatibleMapRevision: "fixture-map-1"))
        guard let catalog = IncludedRouteCatalogLoader.catalog(for: "tahoe-desolation", revision: "fixture-routes-1", url: fixture) else { fatalError("fixture catalog unavailable") }
        precondition(catalog.regionID == "tahoe-desolation")
        precondition(catalog.revision == "fixture-routes-1")
        precondition(catalog.routes.count == 3)
        precondition(catalog.routes.map(\.name) == ["Angora Ridge Loop", "Echo Lakes Trail", "Tallac Summit Route"])
        guard let echo = catalog.routes.first(where: { $0.routeID == "echo-lakes-trail" }) else { fatalError("Echo fixture missing") }
        precondition(echo.typedID == "included:tahoe-desolation:echo-lakes-trail")
        precondition(echo.distanceMeters == 3200)
        precondition(echo.gainMeters == 250)
        guard let route = echo.trailRoute(regionID: catalog.regionID, revision: catalog.revision) else { fatalError("Echo detail missing") }
        precondition(route.id == echo.typedID)
        precondition(route.name == "Echo Lakes Trail")
        precondition(route.segments.count == 1)
        precondition((route.segments[0].geometry?.count ?? 0) >= 2)
        precondition(route.segments[0].geometry?.first == [-120.12, 39.02])
        precondition((route.segments[0].elevation?.samples.count ?? 0) >= 2)
        precondition(route.provenance?.packRefs.first?.regionID == "tahoe-desolation")
        precondition(route.provenance?.packRefs.first?.revision == "fixture-routes-1")

        for (fixtureRouteID, expectedWarning) in [
            ("angora-ridge-loop", "fixture-string-review"),
            ("tallac-summit-route", "fixture-object-review"),
        ] {
            guard let summary = catalog.routes.first(where: { $0.routeID == fixtureRouteID }),
                  let detail = summary.trailRoute(regionID: catalog.regionID, revision: catalog.revision) else {
                fatalError("fixture warning detail missing: \(fixtureRouteID)")
            }
            require(detail.provenance?.warningCodes.contains(expectedWarning) == true,
                    "fixture warning code was not preserved for \(fixtureRouteID): \(String(describing: detail.provenance?.warningCodes))")
        }

        let yosemitePointToPointFixtures: [String: (start: [Double], finish: [Double])] = [
            "four-mile-trail": (start: [-119.601786, 37.733859], finish: [-119.573373, 37.728719]),
            "panorama-trail-glacier-to-happy-isles": (start: [-119.57345, 37.727634], finish: [-119.557779, 37.732821]),
            "pohono-glacier-point-to-tunnel-view": (start: [-119.57345, 37.727634], finish: [-119.67675, 37.715093]),
        ]
        // These shipped manifests predate an explicit artifact routeCount. Newer
        // manifests must declare routeCount rather than relying on a universal 15.
        let legacyShippedRouteCounts = [
            "tahoe-desolation": 15,
            "glacier-national-park": 15,
            "yosemite-national-park": 15,
        ]

        for directory in CommandLine.arguments.dropFirst(2) {
            let root = URL(fileURLWithPath: directory, isDirectory: true)
            let manifestURL = root.appendingPathComponent("manifest.json")
            let catalogURL = root.appendingPathComponent("routes.sqlite")
            guard let manifestData = try? Data(contentsOf: manifestURL),
                  let manifest = try? JSONSerialization.jsonObject(with: manifestData) as? [String: Any],
                  let regionID = manifest["regionID"] as? String,
                  let catalog = IncludedRouteCatalogLoader.catalog(for: regionID, url: catalogURL) else {
                fatalError("pack catalog unavailable: \(directory)")
            }
            let artifacts = manifest["artifacts"] as? [[String: Any]] ?? []
            var manifestRouteCount: Int?
            if let includedArtifact = artifacts.first(where: { $0["id"] as? String == "includedRoutes" }),
               let value = includedArtifact["routeCount"] {
                guard let parsedRouteCount = jsonInt(value) else {
                    fatalError("includedRoutes routeCount is not an integer for \(regionID): \(value)")
                }
                manifestRouteCount = parsedRouteCount
            }
            guard let expectedRouteCount = manifestRouteCount ?? legacyShippedRouteCounts[regionID] else {
                fatalError("includedRoutes routeCount missing for unrecognized pack \(regionID)")
            }
            require(catalog.routes.count == expectedRouteCount,
                    "\(regionID): expected \(expectedRouteCount) included routes, found \(catalog.routes.count)")

            for summary in catalog.routes {
                guard let route = summary.trailRoute(regionID: catalog.regionID, revision: catalog.revision),
                      let segment = route.segments.first,
                      let geometry = segment.geometry,
                      let profile = segment.elevation else {
                    fatalError("pack route detail missing: \(summary.routeID)")
                }
                require(geometry.count >= 2, "\(summary.routeID): geometry has fewer than two coordinates")
                require(profile.samples.count >= 2, "\(summary.routeID): profile has fewer than two samples")
                require(geometry.first?.count == 2, "\(summary.routeID): first geometry coordinate is invalid")
                require(abs((profile.distanceMeters ?? 0) - summary.distanceMeters) < 2,
                        "\(summary.routeID): profile distance does not match catalog metadata")
                require(abs((profile.gainMeters ?? 0) - summary.gainMeters) < 2,
                        "\(summary.routeID): profile gain does not match catalog metadata")
                if let expected = summary.lossMeters, let actual = profile.lossMeters {
                    require(abs(actual - expected) < 2,
                            "\(summary.routeID): profile loss does not match catalog metadata")
                }

                // Distance plateaus are acceptable only for duplicates within the coordinate tolerance.
                var previousDistance = 0.0
                for (index, sample) in profile.samples.enumerated() {
                    require(sample.distanceMeters.isFinite && sample.distanceMeters >= 0,
                            "\(summary.routeID): profile sample \(index) has invalid distance \(sample.distanceMeters)")
                    if index == 0 {
                        require(abs(sample.distanceMeters) < 0.001,
                                "\(summary.routeID): profile does not start at zero in stored direction")
                    } else {
                        require(sample.distanceMeters >= previousDistance,
                                "\(summary.routeID): profile distances decrease at sample \(index)")
                        if sample.distanceMeters == previousDistance {
                            require(coordinatesMatch(sample.coordinates, profile.samples[index - 1].coordinates),
                                    "\(summary.routeID): equal-distance profile sample \(index) is not a zero-length duplicate")
                        }
                    }
                    previousDistance = sample.distanceMeters
                }
                require(coordinatesMatch(profile.samples.first?.coordinates, geometry.first),
                        "\(summary.routeID): first profile sample does not match stored geometry start")
                require(coordinatesMatch(profile.samples.last?.coordinates, geometry.last),
                        "\(summary.routeID): last profile sample does not match stored geometry finish")

                if summary.tripType == "out-and-back" {
                    validateOutAndBackGeometry(geometry, routeID: summary.routeID)
                }
                if regionID == "yosemite-national-park",
                   let expected = yosemitePointToPointFixtures[summary.routeID] {
                    require(summary.tripType == "point-to-point",
                            "\(summary.routeID): expected point-to-point, found \(summary.tripType)")
                    require(coordinatesMatch(geometry.first, expected.start),
                            "\(summary.routeID): ordered start \(String(describing: geometry.first)) != fixture \(expected.start)")
                    require(coordinatesMatch(geometry.last, expected.finish),
                            "\(summary.routeID): ordered finish \(String(describing: geometry.last)) != fixture \(expected.finish)")
                }
            }
            print("included-route-catalog \(regionID) OK")
        }
        print("included-route-catalog fixture OK")
    }
}
