import SwiftUI
import CoreLocation
import MapLibre

/// A pack sidecar wraps FeatureCollections and a web search index, so its URL
/// cannot be used directly as a Native GeoJSON source. Cache the reduced
/// Native shapes instead of embedding the sidecar in every style JSON.
private struct TileMapCartography {
    let trails: MLNShape?
    let boundaries: MLNShape?
    let peaks: MLNShape?
    let rankedPeaks: Bool

    @MainActor private static let cache = NSCache<NSURL, Sidecar>()

    private final class Sidecar: NSObject {
        let cartography: TileMapCartography
        init(_ cartography: TileMapCartography) { self.cartography = cartography }
    }

    @MainActor static func load(_ url: URL) -> Self {
        let empty = Self(trails: nil, boundaries: nil, peaks: nil, rankedPeaks: false)
        guard url.isFileURL else { return empty }
        if let cached = cache.object(forKey: url as NSURL) { return cached.cartography }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return empty }

        func shape(_ key: String, properties keys: Set<String>,
                   types: Set<String> = ["LineString", "MultiLineString"],
                   keep: ([String: Any]) -> Bool) -> MLNShape? {
            guard let collection = root[key] as? [String: Any], collection["type"] as? String == "FeatureCollection",
                  let features = collection["features"] as? [[String: Any]] else { return nil }
            let filtered = features.compactMap { feature -> [String: Any]? in
                guard let geometry = feature["geometry"] as? [String: Any],
                      let type = geometry["type"] as? String, types.contains(type),
                      let properties = feature["properties"] as? [String: Any], keep(properties) else { return nil }
                return ["type": "Feature", "geometry": geometry,
                        "properties": properties.filter { keys.contains($0.key) }]
            }
            guard !filtered.isEmpty,
                  let geoJSON = try? JSONSerialization.data(withJSONObject: ["type": "FeatureCollection", "features": filtered]) else { return nil }
            return try? MLNShape(data: geoJSON, encoding: String.Encoding.utf8.rawValue)
        }

        let peakFeatures = (root["peaks"] as? [String: Any])?["features"] as? [[String: Any]] ?? []
        let rankedPeaks = peakFeatures.contains { feature in
            guard let value = (feature["properties"] as? [String: Any])?["local_relief_m"] as? NSNumber else { return false }
            return value.doubleValue.isFinite
        }
        let result = Self(
            trails: shape("trails", properties: ["name", "ref", "label_tier", "label_rank"]) {
                !($0["name"] as? String ?? "").isEmpty || !($0["ref"] as? String ?? "").isEmpty
            },
            boundaries: shape("boundaries", properties: ["name", "agency", "boundary_class"]) {
                guard let classification = $0["boundary_class"] as? String else { return true }
                return ["primary", "wilderness", "state-park"].contains(classification)
            },
            peaks: shape("peaks", properties: ["kind", "name", "ele", "local_relief_m"], types: ["Point"]) {
                $0["kind"] as? String == "peak"
            },
            rankedPeaks: rankedPeaks)
        cache.countLimit = 4
        cache.setObject(Sidecar(result), forKey: url as NSURL)
        return result
    }

    func attach(to style: MLNStyle) {
        if let trails { (style.source(withIdentifier: "cartography-trails") as? MLNShapeSource)?.shape = trails }
        if let boundaries { (style.source(withIdentifier: "cartography-boundaries") as? MLNShapeSource)?.shape = boundaries }
        if let peaks { (style.source(withIdentifier: "cartography-peaks") as? MLNShapeSource)?.shape = peaks }
    }
}

private enum TileMapStyle {
    /// Pin icon keys and their emoji glyphs — must match the web app's
    /// `pinIcons` map in web/app.js so pins look identical across platforms.
    /// The variation selector (U+FE0F) forces emoji presentation for glyphs
    /// like ⛺/⛰ that otherwise render as flat text symbols.
    static let pinIcons: [(key: String, emoji: String)] = [
        ("marker", "●"),
        ("campsite", "⛺\u{FE0F}"),
        ("campfire", "🔥"),
        ("water", "💧"),
        ("trailhead", "🥾"),
        ("viewpoint", "⛰\u{FE0F}")
    ]
    static let routeStartMarkers: [(key: String, scale: Double)] = [
        ("route-start-preview", 0.75),
        ("route-start", 1.0)
    ]

    private static func z(_ stops: Any...) -> [Any] { ["interpolate", ["linear"], ["zoom"]] + stops }
    private static func fade(_ start: Double, _ opacity: Double, _ length: Double = 0.9) -> [Any] {
        z(start, 0, start + length, opacity)
    }

    /// Single source for the conversion factor and suffix used by every native
    /// elevation label. Tile source elevations remain meters; only this style
    /// presentation expression changes units.
    static func elevationField(_ property: String, unit: DisplayElevationUnit, numericFallback: Bool = true) -> [Any] {
        let factor = unit == .feet ? 3.28084 : 1.0
        let value: [Any] = numericFallback ? ["to-number", ["get", property], 0] : ["to-number", ["get", property]]
        return ["concat", ["to-string", ["round", ["*", value, factor]]], " \(unit.symbol)"]
    }

    static func contourElevationField(unit: DisplayElevationUnit) -> [Any] {
        elevationField("elevation_m", unit: unit)
    }

    static func regionalPeakElevationField(unit: DisplayElevationUnit) -> [Any] {
        let name: [Any] = ["get", "name"]
        let named: [Any] = ["all", ["has", "name"], ["!", ["==", name, ""]]]
        let elevation: [Any] = ["to-number", ["get", "ele"], 0]
        return ["case", ["all", named, [">", elevation, 0]],
                ["concat", name, " · ", elevationField("ele", unit: unit)],
                ["coalesce", name, ""]]
    }

    static func tahoePeakElevationField(unit: DisplayElevationUnit) -> [Any] {
        ["concat", ["get", "name"],
         ["case", ["all", ["has", "ele"], ["!=", ["coalesce", ["get", "ele"], ""], ""]],
          ["concat", "\n", elevationField("ele", unit: unit, numericFallback: false)],
          ""]]
    }

    static func json(
        pmtilesURL: URL,
        terrainURL: URL? = nil,
        contoursURL: URL? = nil,
        variant: String? = nil,
        tileSchema: String? = nil,
        relief: String? = nil,
        attribution: String? = nil,
        packName: String? = nil,
        regionalCartography: Bool = false,
        cartography: TileMapCartography? = nil,
        coverageBounds: (west: Double, south: Double, east: Double, north: Double)? = nil,
        footprint: RegionFootprint? = nil,
        elevationUnit: DisplayElevationUnit = .feet,
        terrainTileSize: Int = 256
    ) -> String {
        let tileSchemaProfile = tileSchema ?? (variant == "glacier" || variant == "yosemite" ? "hydro-v1" : "ranked-v1")
        let reliefProfile = relief ?? (variant == "glacier" ? "soft" : variant == "yosemite" ? "high-detail" : "balanced")
        let yosemite = reliefProfile == "high-detail"
        let glacier = tileSchemaProfile == "hydro-v1"
        let sourceURL = "pmtiles://" + pmtilesURL.absoluteString
        let empty: [String: Any] = ["type": "FeatureCollection", "features": [[String: Any]]()]
        var style: [String: Any] = [
            "version": 8,
            "name": packName.map { "TrailMap \($0)" } ?? (yosemite ? "TrailMap Yosemite National Park" : glacier ? "TrailMap Glacier National Park" : "TrailMap Tahoe"),
            // Smooth collision cross-fades when labels appear/disappear.
            "transition": ["duration": 350, "delay": 0],
            "glyphs": "asset://Fonts/{fontstack}/{range}.pbf",
            "sources": [
                "base": [
                    "type": "vector",
                    "url": sourceURL,
                    "attribution": attribution ?? (yosemite
                        ? "Map data © OpenStreetMap contributors"
                        : glacier
                            ? "Map data © OpenStreetMap contributors · NHD"
                            : "Map data © OpenStreetMap contributors · Boundaries © USGS PAD-US")
                ],
                "route": ["type": "geojson", "data": empty],
                "pins": ["type": "geojson", "data": empty],
                "directions": ["type": "geojson", "data": empty],
                "explorer-routes": ["type": "geojson", "data": empty],
                "explorer-badges": ["type": "geojson", "data": empty]
            ]
        ]
        let background: Any = regionalCartography ? z(7, "#1d2226", 12, "#22292c", 15, "#2d363a") : "#20242a"
        var sources = style["sources"] as? [String: Any] ?? [:]
        if cartography?.trails != nil {
            sources["cartography-trails"] = ["type": "geojson", "data": empty, "tolerance": 0.15, "buffer": 192]
        }
        if cartography?.boundaries != nil {
            sources["cartography-boundaries"] = ["type": "geojson", "data": empty, "tolerance": 0.15, "buffer": 192,
                "attribution": "Boundaries © USGS PAD-US · USDA Forest Service · National Park Service · OpenStreetMap contributors"]
        }
        if cartography?.peaks != nil {
            sources["cartography-peaks"] = ["type": "geojson", "data": empty]
        }
        if regionalCartography, let bounds = coverageBounds {
            sources["pack-overview"] = ["type": "geojson", "data": [
                "type": "Feature",
                "properties": ["name": packName ?? "Map"],
                "geometry": ["type": "Point",
                             "coordinates": [(bounds.west + bounds.east) / 2, (bounds.south + bounds.north) / 2]]
            ]]
        }
        var layers: [[String: Any]] = [
            ["id": "background", "type": "background", "paint": ["background-color": background]]
        ]
        let relief: [[String: Any]]
        if let terrainURL {
            sources["terrain"] = [
                "type": "raster-dem",
                "url": "pmtiles://" + terrainURL.absoluteString,
                "encoding": "terrarium",
                "tileSize": terrainTileSize
            ]
            var hillshadePaint: [String: Any] = [
                "hillshade-exaggeration": regionalCartography ? z(6.2, 0, 7.2, 0.34, 10, 0.32, 12, 0.28, 14, 0.20, 16, 0.16) as Any : 0.45,
                "hillshade-shadow-color": regionalCartography ? "#2d373b" : "#1c2126",
                "hillshade-highlight-color": regionalCartography ? "#f1ebdd" : "#f4efe4",
                "hillshade-accent-color": regionalCartography ? "#827b6d" : "#8b8378"
            ]
            if reliefProfile == "high-detail" {
                hillshadePaint = [
                    "hillshade-exaggeration": z(6.2, 0, 8, 0.34, 10, 0.51, 12, 0.55, 15, 0.50),
                    "hillshade-shadow-color": "rgba(27, 36, 42, 0.46)",
                    "hillshade-highlight-color": "rgba(241, 231, 207, 0.72)",
                    "hillshade-accent-color": "rgba(0, 0, 0, 0)",
                    "hillshade-illumination-direction": 315,
                    "hillshade-illumination-anchor": "map"
                ]
            } else if reliefProfile == "soft" && regionalCartography {
                hillshadePaint = [
                    "hillshade-exaggeration": z(6.2, 0, 8, 0.23, 10, 0.25, 12, 0.24, 15, 0.19),
                    "hillshade-shadow-color": "rgba(40, 49, 52, 0.62)",
                    "hillshade-highlight-color": "#eee8da",
                    "hillshade-accent-color": "#827b6d",
                    "hillshade-illumination-direction": 315,
                    "hillshade-illumination-anchor": "map"
                ]
            }
            #if DEBUG
            if let snapshot = DebugVisualizationSnapshot.loaded,
               let region = RegionMapRegistry.all.first(where: { $0.pmtilesURL == pmtilesURL }),
               let intensity = snapshot.matching(packID: region.regionID)?.variant.hillshadeIntensity {
                hillshadePaint["hillshade-exaggeration"] = intensity
            }
            #endif
            relief = [[
                "id": "terrain-hillshade",
                "type": "hillshade",
                "source": "terrain",
                "paint": hillshadePaint
            ]]
        } else {
            relief = []
        }
        var contourLayers: [[String: Any]] = []
        if let contoursURL {
            sources["contours"] = ["type": "vector", "url": "pmtiles://" + contoursURL.absoluteString]
            // Style-spec constraint: `["zoom"]` may only feed a *top-level*
            // interpolate/step, so a per-feature `case` cannot switch between
            // two zoom ramps (MapLibre Native rejects the nested expression and
            // the layer never draws). Split index/regular contours into two
            // filtered layers, each with a legal top-level zoom ramp instead.
            let indexPaint: [String: Any] = [
                "line-color": regionalCartography ? "#beb08e" : "#b6aa8d",
                "line-width": regionalCartography ? z(10, 0.75, 12, 1, 13, 1.2, 15, 1.55) as Any : 1.15,
                "line-opacity": regionalCartography ? z(10, 0, 10.9, 0.34, 12, 0.48, 14, 0.58, 15, 0.62) : z(10, 0, 11.5, 0.4, 13.5, 0.6)
            ]
            let regularPaint: [String: Any] = [
                "line-color": "#b6aa8d",
                "line-width": regionalCartography ? z(11, 0.3, 12, 0.4, 13.5, 0.52, 15, 0.62) as Any : 0.55,
                "line-opacity": regionalCartography ? z(11.4, 0, 12.2, 0.24, 13.5, 0.36, 15, 0.46) : z(12, 0, 13.5, 0.32, 15, 0.45)
            ]
            contourLayers = [
                ["id": "contour-lines", "type": "line", "source": "contours", "source-layer": "contour",
                 "minzoom": regionalCartography ? 11 : 0,
                 "filter": ["!=", ["get", "index"], true], "paint": regularPaint],
                ["id": "contour-lines-index", "type": "line", "source": "contours", "source-layer": "contour",
                 "minzoom": regionalCartography ? 9.7 : 0,
                 "filter": ["==", ["get", "index"], true], "paint": indexPaint]
            ]
            #if DEBUG
            // Diagnostic paint variants for simctl-driven render probes:
            // `-debug-contour-style flat` = constant bright paint, no expressions;
            // `-debug-contour-style ramp` = zoom ramps without the boolean case.
            let args = ProcessInfo.processInfo.arguments
            if let flag = args.firstIndex(of: "-debug-contour-style"), args.indices.contains(flag + 1) {
                switch args[flag + 1] {
                case "flat":
                    contourLayers = [["id": "contour-lines", "type": "line", "source": "contours", "source-layer": "contour",
                                      "paint": ["line-color": "#ff3b30", "line-width": 2.0, "line-opacity": 1.0]]]
                case "ramp":
                    contourLayers = [["id": "contour-lines", "type": "line", "source": "contours", "source-layer": "contour",
                                      "paint": ["line-color": "#ff3b30", "line-width": 1.4,
                                                "line-opacity": ["interpolate", ["linear"], ["zoom"], 10, 0, 11.5, 0.6, 13.5, 0.9]]]]
                case "boolwidth":
                    contourLayers = [["id": "contour-lines", "type": "line", "source": "contours", "source-layer": "contour",
                                      "paint": ["line-color": "#ff3b30", "line-opacity": 1.0,
                                                "line-width": ["case", ["==", ["get", "index"], true], 3.0, 1.0]]]]
                default: break
                }
            }
            #endif
        }
        if regionalCartography {
            layers += regionalLayers(glacier: glacier, relief: relief, contours: contourLayers,
                                     mergedTrails: cartography?.trails != nil, clippedBoundaries: cartography?.boundaries != nil,
                                     hasPeakAnchors: cartography?.peaks != nil,
                                     rankedPeaks: cartography?.rankedPeaks == true,
                                     packOverviewName: coverageBounds == nil ? nil : packName,
                                     elevationUnit: elevationUnit)
        } else {
            layers += glacier ? glacierBaseLayers() : tahoeBaseLayers(elevationUnit: elevationUnit)
            let index = layers.firstIndex { ($0["id"] as? String) == "transportation-roads" } ?? layers.count
            layers.insert(contentsOf: relief + contourLayers, at: index)
        }
        if (footprint != nil || regionalCartography || (glacier && terrainURL != nil)), let bounds = coverageBounds {
            // Source bounds suppress requests, not the pixels (or labels) in
            // intersecting tiles. Draw the opaque inverse footprint after all
            // cartography and decorative route ink, but before interactive
            // points/pins/cursor. A partial route is therefore clipped outside
            // the footprint instead of leaking into neighboring basemap tiles.
            let exterior: [[Double]] = [[-179.9, -85], [179.9, -85], [179.9, 85], [-179.9, 85], [-179.9, -85]]
            let hole = [[bounds.west, bounds.south], [bounds.west, bounds.north],
                        [bounds.east, bounds.north], [bounds.east, bounds.south], [bounds.west, bounds.south]]
            sources["offline-footprint"] = ["type": "geojson", "data": footprint?.maskGeoJSON ?? [
                "type": "Feature", "properties": [String: String](),
                "geometry": ["type": "Polygon", "coordinates": [exterior, hole]]
            ]]
            layers.append(["id": "offline-footprint-mask", "type": "fill", "source": "offline-footprint",
                           "paint": ["fill-color": background, "fill-opacity": 1, "fill-antialias": false]])
        }
        style["sources"] = sources
        // Keep decorative route ink below geographic symbols/labels and the
        // opaque footprint clip, while edit points, pins, GPS and the profile
        // cursor remain above the mask. `overlayLayers` already orders strokes
        // before direction arrows before markers; splitting here preserves that
        // relative band without changing label collision semantics.
        let overlay = overlayLayers()
        let explorer = explorerLayers()
        let explorerInkIDs: Set<String> = ["explorer-route-casing", "explorer-route-core"]
        let explorerInk = explorer.filter { explorerInkIDs.contains($0["id"] as? String ?? "") }
        let explorerMarkers = explorer.filter { !explorerInkIDs.contains($0["id"] as? String ?? "") }
        let inkIDs: Set<String> = ["route-lines", "route-direct-lines", "route-direction-arrows"]
        let routeInk = overlay.filter { inkIDs.contains($0["id"] as? String ?? "") }
        let markers = overlay.filter { !inkIDs.contains($0["id"] as? String ?? "") }
        var cartographyAndMask = layers
        let footprintIndex = cartographyAndMask.firstIndex { ($0["id"] as? String) == "offline-footprint-mask" }
        let firstSymbolIndex = cartographyAndMask.firstIndex { ($0["type"] as? String) == "symbol" }
        let insertionIndex = min(firstSymbolIndex ?? footprintIndex ?? cartographyAndMask.count,
                                 footprintIndex ?? cartographyAndMask.count)
        cartographyAndMask.insert(contentsOf: explorerInk + routeInk, at: insertionIndex)
        style["layers"] = cartographyAndMask + explorerMarkers + markers
        guard let data = try? JSONSerialization.data(withJSONObject: style, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return "{\"version\":8,\"sources\":{},\"layers\":[]}" }
        return json
    }

    /// Shared native port of web/tahoe-cartography/app.js. The Tahoe v6 tiles
    /// have ranked water and dedicated label anchors; legacy Tahoe and Glacier
    /// do not. Match actual fields rather than treating missing rank as "major".
    private static func regionalLayers(glacier: Bool, relief: [[String: Any]], contours: [[String: Any]],
                                       mergedTrails: Bool, clippedBoundaries: Bool, hasPeakAnchors: Bool,
                                       rankedPeaks: Bool = false, packOverviewName: String? = nil,
                                       elevationUnit: DisplayElevationUnit = .feet) -> [[String: Any]] {
        var layers: [[String: Any]] = []
        func get(_ key: String) -> [Any] { ["get", key] }
        func eq(_ value: [Any], _ other: Any) -> [Any] { ["==", value, other] }
        func inside(_ value: [Any], _ choices: [String]) -> [Any] { ["in", value, ["literal", choices]] }
        func not(_ filter: [Any]) -> [Any] { ["!", filter] }
        func all(_ filters: [Any]...) -> [Any] { ["all"] + filters }
        func any(_ filters: [Any]...) -> [Any] { ["any"] + filters }
        func nonempty(_ key: String) -> [Any] { all(["has", key], not(eq(get(key), ""))) }
        let named = nonempty("name")
        let name = get("name")
        let polygon = eq(["geometry-type"], "Polygon")
        let line = eq(["geometry-type"], "LineString")
        let point = eq(["geometry-type"], "Point")
        let roundLine = ["line-cap": "round", "line-join": "round"]
        let textLine: [String: Any] = ["symbol-placement": "line", "text-rotation-alignment": "map",
                                      "text-keep-upright": true, "text-max-angle": 30, "text-padding": 4]
        func add(_ id: String, _ type: String, _ layer: String?, _ start: Double, _ filter: [Any],
                 _ paint: [String: Any], layout: [String: Any] = [:], source: String = "base", end: Double? = nil) {
            var entry: [String: Any] = ["id": id, "type": type, "source": source, "minzoom": start,
                                        "filter": filter, "paint": paint]
            entry["source-layer"] = layer
            entry["maxzoom"] = end
            if !layout.isEmpty { entry["layout"] = layout }
            layers.append(entry)
        }
        func text(_ id: String, _ layer: String?, _ start: Double, _ filter: [Any], _ size: Any,
                  _ opacity: Any, _ color: String, _ width: Double, field: Any = ["get", "name"],
                  layout: [String: Any] = [:], source: String = "base", halo: String = "#1d2226",
                  iconOpacity: Any? = nil, end: Double? = nil) {
            var properties: [String: Any] = ["text-field": field, "text-font": ["Noto Sans Regular"],
                                             "text-size": size, "text-optional": true]
            properties.merge(layout) { _, supplied in supplied }
            var paint: [String: Any] = ["text-color": color, "text-halo-color": halo, "text-halo-width": width,
                                        "text-opacity": opacity]
            paint["icon-opacity"] = iconOpacity
            add(id, "symbol", layer, start, filter, paint, layout: properties, source: source, end: end)
        }

        let vegetationKind: [Any] = ["coalesce", get("natural"), get("landuse"), get("leisure"), ""]
        let forest = ["wood", "forest"], scrub = ["scrub", "wetland"], meadow = ["meadow", "grass", "grassland"]
        let vegetation = inside(vegetationKind, forest + scrub + meadow)
        add("landcover-fill", "fill", "landcover", 6, not(vegetation), [
            "fill-color": ["match", vegetationKind, "bare_rock", "#55534b", "cliff", "#5c584f", ["scree", "talus"], "#59544c",
                           ["beach", "sand"], "#6a604c", "#393c37"],
            "fill-opacity": fade(6.2, 0.14, 1)])
        add("landcover-vegetation-fill", "fill", "landcover", 6.4, vegetation, [
            "fill-color": ["match", vegetationKind, "scrub", "#515a44", "wetland", "#405d55", meadow, "#646e49", "#485641"],
            "fill-opacity": z(6.8, 0, 7.7, 0.18, 12, 0.20, 15, 0.25)])
        for (texture, classes, opacity) in [("forest", forest, 0.4), ("scrub", scrub, 0.3), ("meadow", meadow, 0.26)] {
            add("landcover-texture-\(texture)", "fill", "landcover", 6.9, inside(vegetationKind, classes),
                ["fill-pattern": "pattern-vegetation-\(texture)", "fill-opacity": fade(7.2, opacity)])
        }
        layers += relief

        let waterName: [Any] = glacier ? ["case", named, name, ["coalesce", get("NHD:GNIS_Name"), ""]] : name
        let waterNamed = glacier ? any(named, nonempty("NHD:GNIS_Name")) : named
        // NHD lake/reservoir classes need no Tahoe label rank. Use an
        // established class for early Glacier water and defer small/unknown polygons.
        let largeLake = any(inside(get("water"), ["lake", "reservoir", "sea", "ocean", "strait", "sound", "bay", "channel", "inlet"]),
                            inside(get("natural"), ["bay", "strait"]),
                            inside(["to-string", get("NHD:FCode")], ["39009", "43600"]))
        let broadLake = all(not(eq(get("water"), "pond")), largeLake)
        let rank: [Any] = ["to-number", get("label_rank"), 0]
        let bands: [(suffix: String, tier: String, start: Double, filter: [Any])] = [
            ("", "major", 6, ["<", rank, 100]),
            ("-z8", "major", 8, all([">=", rank, 100], ["<", rank, 1000])),
            ("-medium", "medium", 10, all([">=", rank, 1000], ["<", rank, 10000])),
            ("-detail", "minor", 12, all([">=", rank, 10000], ["<", rank, 50000])),
            ("-tiny", "minor", 13, [">=", rank, 50000])
        ]
        let waterBands: [(suffix: String, tier: String, start: Double, filter: [Any])] = glacier
            ? [("", "", 6, largeLake), ("-detail", "", 9, not(largeLake))] : bands
        for (suffix, _, start, filter) in waterBands {
            add("water-fill\(suffix)", "fill", "water", start - 0.3, all(polygon, filter), [
                "fill-color": "#397692", "fill-opacity": z(start, 0, start + 0.9, 0.68, start + 1.6, 0.82)])
        }
        // Unlike contours, water polygons should not inherit relief. Contours
        // are above the tint but land-only in these bundled contour packs.
        layers += contours

        let agency: [Any] = ["downcase", ["coalesce", get("agency"), ""]]
        let boundaryColor: [Any] = ["case",
            ["in", "forest", agency], "#8f93ad", ["in", "basin management", agency], "#8f93ad",
            ["in", "state park", agency], "#9a8dae", ["in", "national park", agency], "#8b90b8",
            ["in", "wilderness", agency], "#a193bd", "#8991a6"]
        let legacyBoundary = any(inside(get("designation"), ["SP", "NP", "WA", "WLD", "Wilderness"]),
                                 ["in", "national forest", ["downcase", ["coalesce", name, ""]]])
        let boundaryFilter = clippedBoundaries ? line : legacyBoundary
        let boundarySource = clippedBoundaries ? "cartography-boundaries" : "base"
        let boundarySourceLayer = clippedBoundaries ? nil : "boundary"
        if clippedBoundaries {
            let parkBoundary = any(["in", "national park", agency], ["in", "nps", agency], eq(get("designation"), "NP"))
            for (suffix, filter, width) in [
                ("", all(boundaryFilter, not(parkBoundary)), z(7, 0.75, 12, 1.15, 15, 1.5)),
                ("-park", all(boundaryFilter, parkBoundary), z(7, 1.8, 10, 1.55, 13, 0.9, 15, 0.75))
            ] {
                add("boundary-cartography-line\(suffix)", "line", boundarySourceLayer, 6.7, filter, [
                    "line-color": boundaryColor, "line-width": width,
                    "line-opacity": z(6.7, 0, 7.7, 0.9, 11, 0.78, 15, 0.48), "line-dasharray": [0.55, 1.6]],
                    layout: roundLine, source: boundarySource)
            }
        } else if !glacier {
            add("boundary-cartography-line", "line", boundarySourceLayer, 6.7, boundaryFilter, [
                "line-color": boundaryColor, "line-width": z(7, 0.75, 12, 1.15, 15, 1.5),
                "line-opacity": z(7, 0, 7.9, 0.66, 12, 0.72), "line-dasharray": [0.55, 1.6]],
                layout: roundLine, source: boundarySource)
        }

        let intermittent = any(eq(get("intermittent"), "yes"), eq(get("waterway"), "ditch"),
                               eq(["to-string", get("NHD:FCode")], "46003"))
        let river = eq(get("waterway"), "river")
        let stream = any(inside(get("waterway"), ["stream", "canal"]),
                         all(not(["has", "waterway"]), eq(["to-string", get("NHD:FCode")], "46006")))
        add("water-line-rivers", "line", "water", 7.7, all(line, river, not(intermittent)), [
            "line-color": "#5c9aba", "line-width": z(8, 0.9, 11, 1.9, 15, 3),
            "line-opacity": z(8, 0, 8.9, 0.65, 10, 0.9)])
        add("water-line-streams", "line", "water", 10.7, all(line, stream, not(intermittent)), [
            "line-color": "#548aa7", "line-width": z(11, 0.55, 13, 1.1, 15, 1.6), "line-opacity": fade(11, 0.72, 1)])
        add("water-line-intermittent", "line", "water", 12.7, all(line, intermittent), [
            "line-color": "#4d7589", "line-width": z(13, 0.5, 15, 1.2), "line-dasharray": [2.5, 2],
            "line-opacity": fade(13, 0.48, 1)])

        let major = ["motorway", "trunk", "primary", "motorway_link", "trunk_link", "primary_link"]
        let minor = ["secondary", "tertiary", "secondary_link", "tertiary_link"]
        let local = ["living_street", "residential", "unclassified", "road"]
        let pavedPaths = ["pedestrian", "cycleway"], walkPaths = ["path", "footway", "steps", "bridleway"]
        let trailClasses = pavedPaths + walkPaths + ["track"]
        func transport(_ classes: [String]) -> [Any] { all(line, inside(get("highway"), classes)) }
        let roadStyles: [(String, [String], String, Double, Double, [Double]?)] = [
            ("road-service", ["service"], "#87959a", 1.15, glacier ? 10.7 : 12, nil),
            ("road-local", local, "#aeb8ba", 1.55, glacier ? 9.8 : 11, nil),
            ("road-minor", minor, "#c8c0ab", 2.15, glacier ? 8.2 : 9, nil),
            ("road-major", major, "#ddc98f", 2.8, 7, nil),
            ("path-track", ["track"], "#b8894e", 1.35, glacier ? 9.2 : 10, nil),
            ("path-solid", pavedPaths, "#c69a5c", 1.2, glacier ? 9.2 : 10, nil),
            ("path-walk", walkPaths, "#d0a05c", 1.25, glacier ? 9.2 : 10, [1.6, 1.35])
        ]
        for casing in [true, false] {
            for (id, classes, color, width, start, dash) in roadStyles {
                let variants: [(String, Double, [Any])] = id.hasPrefix("path-")
                    ? [("", start, all(transport(classes), named)),
                       ("-unnamed", start + (glacier ? 0 : 1), all(transport(classes), not(named)))]
                    : [("", start, transport(classes))]
                for (suffix, fadeStart, filter) in variants {
                    var paint: [String: Any] = [
                        "line-color": casing ? "#171b1e" : color,
                        "line-width": casing ? z(7, width + 1.4, 12, width + 2.3, 15, width + 3)
                                             : z(7, width * 0.55, 12, width, 15, width * 1.65),
                        "line-opacity": fade(fadeStart, casing ? 0.82 : 0.95)]
                    if !casing { paint["line-dasharray"] = dash }
                    add(id + suffix + (casing ? "-casing" : ""), "line", "transportation",
                        fadeStart - 0.25, filter, paint, layout: roundLine)
                }
            }
        }
        add("transportation-tunnels", "line", "transportation", 11.7,
            all(line, nonempty("tunnel"), not(eq(get("tunnel"), "no"))),
            ["line-color": "#818b8f", "line-width": z(10, 1, 14, 2.4),
             "line-opacity": fade(12, 0.34), "line-dasharray": [2.4, 2.2]])

        if glacier {
            let layout: [String: Any] = ["symbol-sort-key": ["to-number", get("label_rank"), 999999], "text-padding": 8]
            text("water-area-labels-glacier", "water", 7.8, all(waterNamed, polygon, broadLake), z(8, 11, 10, 12.8, 14, 14.5),
                 z(7.8, 0, 8.4, 0.84, 10, 0.96), "#acd3e1", 1.7, field: waterName,
                 layout: layout.merging(["text-padding": 6]) { _, value in value }, halo: "#1d3038")
            text("water-area-labels-glacier-detail", "water", 12.7, all(waterNamed, polygon, not(broadLake)), z(6, 9.5, 10, 11.5, 14, 13.5),
                 z(13, 0, 14.3, 0.82), "#acd3e1", 1.55, field: waterName, layout: layout, halo: "#1d3038")
        } else {
            for (suffix, tier, start, filter) in waterBands {
                let anchorFilter = all(named, eq(get("label_tier"), tier), filter)
                let regional = suffix == "-z8"
                let medium = tier == "medium"
                let size = regional ? z(8, 11.5, 10, 13, 14, 15)
                    : tier == "major" ? z(6, 10.5, 10, 12.5, 14, 15)
                    : medium ? z(10, 10.5, 13, 12, 15, 13.5) : z(12, 8.5, 14, 10, 15, 11)
                let opacity = regional ? z(8, 0.72, 8.6, 0.94, 10, 0.96)
                    : medium ? z(10, 0.68, 10.7, 0.9)
                    : z(start, 0, start + 0.9, tier == "minor" ? 0.68 : 0.82, start + 1.8, tier == "minor" ? 0.78 : 0.96)
                text("water-area-labels\(suffix)", "water_label", regional || medium ? start : start - 0.3,
                     anchorFilter, size, opacity, "#acd3e1", regional ? 1.7 : 1.55, field: waterName,
                     layout: ["symbol-sort-key": ["to-number", get("label_rank"), 999999],
                              "text-padding": regional ? 6 : 8], halo: "#1d3038")
            }
        }
        if !glacier {
            text("water-area-labels-legacy", "water", 9.7, all(polygon, named, not(["has", "label_rank"])),
                 z(10, 10.5, 13, 13, 15, 14), fade(10, 0.96), "#acd3e1", 1.55,
                 layout: ["text-padding": 8], halo: "#1d3038")
        }
        // Match explicit OSM route-system prefixes, independent of region. Keep
        // the same simple-references contract as web/src/services/cartography.js.
        let statePrefixes = "AL AK AZ AR CA CO CT DE FL GA HI ID IL IN IA KS KY LA ME MD MA MI MN MS MO MT NE NV NH NJ NM NY NC ND OH OK OR PA RI SC SD TN TX UT VT VA WA WV WI WY DC SR"
            .split(separator: " ").map { "\($0) " }
        let shieldSystems: [(String, [String], Int, String, [Double])] = [
            ("interstate", ["I "], 2, "#ffffff", [0, 0.22]),
            ("us", ["US "], 3, "#17202a", [0, -0.08]),
            ("state", statePrefixes, 3, "#17202a", [0, 0])
        ]
        let ref: [Any] = ["to-string", get("ref")]
        let majorHighway = transport(major)
        let shieldHighway = transport(major + ["secondary"])
        var shieldRefs = [[Any]]()
        for (id, prefixes, start, ink, offset) in shieldSystems {
            let number: [Any] = ["slice", ref, start]
            var recognized = all(inside(["slice", ref, 0, start], prefixes),
                                 ["in", ["slice", number, 0, 1], "123456789"],
                                 [">=", ["length", number], 1], ["<=", ["length", number], 4])
            for index in 1...3 {
                recognized.append(["in", ["slice", number, index, index + 1], "0123456789"] as [Any])
            }
            shieldRefs.append(recognized)
            text("road-labels-shield-\(id)", "transportation", 7.8, all(shieldHighway, recognized),
                 z(8, 8.5, 12, 9.5), 1, ink, 0, field: number, layout: [
                    "symbol-placement": "line", "symbol-spacing": 420,
                    "icon-image": "cartography-icon-shield-\(id)", "icon-size": z(8, 1, 12, 1.1), "icon-padding": 4,
                    "text-offset": offset, "text-padding": 2,
                    "icon-rotation-alignment": "viewport", "text-rotation-alignment": "viewport",
                    "icon-pitch-alignment": "viewport", "text-pitch-alignment": "viewport",
                    "icon-allow-overlap": false, "text-allow-overlap": false, "icon-optional": false, "text-optional": false
                 ])
        }
        let recognizedRef: [Any] = ["any"] + shieldRefs
        let nameIsRef = eq(name, ref)
        let shieldOnlyName = all(nameIsRef, recognizedRef)
        let minorRoadName: [Any] = ["case", all(recognizedRef, not(nameIsRef), not(shieldHighway)),
                                   ["concat", name, " · ", ref], name]
        for (id, classes, start, spacing, color, size) in [
            ("major", major, 7.9, 500, "#eadcae", z(8, 9.5, 12, 11.5, 15, 13)),
            ("minor", minor, 9.5, 430, "#cfc8b8", z(9, 9, 13, 11, 15, 12))
        ] {
            let filter = id == "major" ? all(named, majorHighway, not(shieldOnlyName))
                : all(named, transport(classes), not(all(shieldHighway, shieldOnlyName)))
            text("road-labels-\(id)", "transportation", start - 0.3, filter,
                 size, fade(start, 0.92), color, 1.5, field: id == "major" ? name : minorRoadName,
                 layout: textLine.merging(["symbol-spacing": spacing]) { _, value in value })
        }
        if clippedBoundaries || !glacier {
            text("boundary-cartography-labels", boundarySourceLayer, 6.8, all(named, boundaryFilter), z(8, 8.7, 12, 10.8, 14, 12),
                 z(7.2, 0, 9, 0.62, 10.8, 0.82, 12, 0.82, 13.2, 0.35, 14.5, 0), "#bdb9d6", 1.5,
                 layout: textLine.merging(["symbol-spacing": z(8, 430, 14, 280), "text-offset": [0, -0.75],
                                           "text-max-angle": 50]) { _, value in value }, source: boundarySource)
        }

        let trailName: [Any] = ["case", named, name, ["coalesce", get("ref"), ""]]
        let trailNamed = any(named, nonempty("ref"))
        let trailLayout = textLine.merging(["symbol-spacing": z(10, 390, 12, 320, 14, 235),
            "symbol-sort-key": ["to-number", get("label_rank"), 20], "text-max-angle": 60, "text-padding": 3]) { _, value in value }
        let trailSize = z(10, 8.4, 12, 9.4, 14, 10.8, 16, 12.4)
        if mergedTrails {
            for (tier, start) in [("z14", 10.0), ("z15", 14.5), ("fallback", 15.5)] {
                let tierFilter = tier == "z14" ? any(not(["has", "label_tier"]), eq(get("label_tier"), tier))
                                               : eq(get("label_tier"), tier)
                text("trail-labels-\(tier)", nil, start - 0.3, all(trailNamed, tierFilter), trailSize,
                     z(start, 0, start + 1, 0.68, start + 2, 0.94), "#f4d7a5", 1.65, field: trailName,
                     layout: trailLayout, source: "cartography-trails")
            }
            text("trail-labels-overview", "transportation", 10,
                 all(named, transport(["path", "footway", "bridleway", "track"])), z(10, 8.6, 14, 10.5),
                 z(10.5, 0, 11.8, 0.82, 13, 0.82, 14, 0), "#f4d7a5", 1.65,
                 layout: textLine.merging(["symbol-spacing": 430, "text-max-angle": 60, "text-padding": 4,
                                           "text-optional": true]) { _, value in value }, end: 14)
        } else {
            text("trail-labels-base", "transportation", 9.7, all(trailNamed, transport(trailClasses)), trailSize,
                 z(10, 0, 11, 0.68, 12, 0.94), "#f4d7a5", 1.65, field: trailName, layout: trailLayout)
        }
        text("road-labels-local", "transportation", 11.7, all(named, transport(local + ["service"])),
             z(12, 8.5, 15, 10.5), fade(12, 0.78, 1), "#abb4b4", 1.3,
             layout: textLine.merging(["symbol-spacing": 390]) { _, value in value })
        for (id, start, filter) in [("river", 8.5, river), ("stream", glacier ? 8.5 : 11, stream),
                                    ("detail", glacier ? 8.5 : 13, not(any(river, stream)))] {
            text("water-line-labels-\(id)", "water", start - 0.3, all(line, waterNamed, not(intermittent), filter),
                 z(9, 9, 13, 11), fade(start, 0.86, 1.5), "#9bc7d9", 1.35, field: waterName,
                 layout: textLine.merging(["symbol-spacing": 430]) { _, value in value })
        }

        let kind: [Any] = ["coalesce", get("poi_class"), get("kind"), get("amenity"), get("natural"), ""]
        func iconLayout(_ icon: String, _ size: [Any], _ offset: Double) -> [String: Any] {
            ["icon-image": "cartography-icon-\(icon)", "icon-size": size, "icon-padding": 3, "text-anchor": "top",
             "text-offset": [0, offset], "text-padding": 5]
        }
        let peakLayer: String? = hasPeakAnchors ? nil : "place"
        let peakSource = hasPeakAnchors ? "cartography-peaks" : "base"
        let peakFilter = all(point, eq(kind, "peak"))
        let elevation: [Any] = ["to-number", get("ele"), 0]
        let peakLayout = iconLayout("peak", z(10, 0.72, 13, 0.84, 15, 0.96), 0.82)
            .merging(["text-optional": true, "symbol-sort-key": ["-", 0, elevation]]) { _, value in value }
        let peakName = Self.regionalPeakElevationField(unit: elevationUnit)
        let peakSize = z(11, 10, 14, 12)
        if rankedPeaks {
            let localRelief: [Any] = ["to-number", get("local_relief_m"), 0]
            var rankedLayout = peakLayout
            rankedLayout.removeValue(forKey: "text-offset")
            rankedLayout.removeValue(forKey: "text-anchor")
            rankedLayout["symbol-sort-key"] = ["-", 0, localRelief]
            rankedLayout["text-variable-anchor"] = ["top", "bottom", "left", "right"]
            rankedLayout["text-radial-offset"] = 0.8
            for (id, minimum, start, end) in [
                ("peak-ranked-overview", 800.0, 9.7, 10.7),
                ("peak-ranked-regional", 600.0, 10.7, 11.8),
                ("peak-ranked-local", 0.0, 11.8, 13.0)
            ] {
                text(id, peakLayer, start, all(peakFilter, named, [">=", localRelief, minimum]), peakSize, 0.95,
                     "#f1eadc", 1.55, field: ["coalesce", name, ""], layout: rankedLayout, source: peakSource,
                     iconOpacity: 0.96, end: end)
            }
        } else {
            text("peak-symbols", peakLayer, 9.7, peakFilter, peakSize, z(10, 0, 11, 0), "#f1eadc", 1.55,
                 field: "", layout: peakLayout, source: peakSource, iconOpacity: fade(10, 0.96, 0.8), end: 11)
            text("peak-symbols-named", peakLayer, 11, peakFilter, peakSize, z(11, 0, 11.8, 0.95, 12.45, 0.95, 12.9, 0),
                 "#f1eadc", 1.55, field: ["coalesce", name, ""], layout: peakLayout, source: peakSource, iconOpacity: 0.96, end: 13)
        }
        let peakElevationOpacity: Any = rankedPeaks ? 0.95 : fade(13, 0.95, 0.8)
        text("peak-symbols-elevation", peakLayer, 13, peakFilter, peakSize, peakElevationOpacity,
             "#f1eadc", 1.55, field: peakName, layout: peakLayout, source: peakSource, iconOpacity: 0.96)
        // Use literal image names with class filters, not GL JS's image
        // expression. No name filter: an unnamed facility still has an icon.
        for (icon, classes, tier) in [
            ("trailhead", ["trailhead"], 0), ("campsite", ["campsite", "camp_site"], 0),
            ("parking", ["parking"], 1), ("viewpoint", ["viewpoint"], 1), ("waterfall", ["waterfall"], 1),
            ("spring", ["spring"], 2), ("drinking-water", ["drinking_water"], 2),
            ("toilets", ["toilets", "toilet"], 2), ("picnic", ["picnic_site"], 2),
            ("information", ["visitor_center", "ranger_station", "outdoor_shop"], 2), ("shelter", ["lodge", "shelter"], 2)
        ] {
            let iconStart = glacier ? 10.0 : 11 + Double(tier)
            let nameStart = glacier ? 11.0 : iconStart + 0.5
            text("poi-icons-\(icon)", "place", iconStart - 0.25, all(point, inside(kind, classes)), z(11, 8.5, 14, 10.5),
                 fade(nameStart, 0.92, 1), "#eee6d5", 1.45, field: ["coalesce", name, ""],
                 layout: iconLayout(icon, z(10, 0.72, 13, 0.82, 15, 0.95), 0.95), iconOpacity: fade(iconStart, 0.96))
        }
        let highTierTown = any(inside(get("place"), ["city", "region", "state", "country", "range"]),
                               inside(get("kind"), ["range", "wilderness", "national_park", "national_forest"]))
        let intermediateTown = all(any(inside(get("place"), ["town", "village"]),
                                       inside(get("kind"), ["valley", "basin", "saddle"])),
                                   not(highTierTown))
        let anyTown = any(inside(get("kind"), ["place", "valley", "ridge", "basin", "flat", "range", "saddle"]),
                          inside(get("place"), ["city", "town", "village", "hamlet", "locality", "neighbourhood"]))
        let townLayout: [String: Any] = ["text-padding": 7]
        text("town-range-labels", "place", 5, all(named, point, highTierTown), z(9, 10, 13, 12.5),
             z(5, 0.82, 7, 0.96, 10.5, 0.93, 12.3, 0.88), "#d8d0be", 1.45, layout: townLayout)
        text("town-range-labels-intermediate", "place", 8.2, all(named, point, intermediateTown), z(8, 10.5, 10, 12, 13, 12.5),
             z(8.2, 0.74, 9.1, 0.94, 12.3, 0.88), "#d8d0be", 1.45, layout: townLayout)
        text("town-range-labels-detail", "place", 10.5,
             all(named, point, anyTown, not(highTierTown), not(intermediateTown)), z(9, 10, 13, 12.5),
             z(10.5, 0, 11.6, 0.88), "#d8d0be", 1.45, layout: townLayout)
        if packOverviewName != nil {
            text("place-labels-pack-overview", nil, 0, named, 14,
                 z(0, 0.97, 7.7, 0.97, 9.4, 0.84, 10.8, 0), "#e8e2d4", 1.35,
                 layout: ["text-padding": 8, "symbol-sort-key": 4, "text-optional": true],
                 source: "pack-overview", end: 10.8)
        }
        if !contours.isEmpty {
            text("contour-labels-index", "contour", 11.7, eq(get("index"), true), z(12, 8.2, 14, 9.2, 16, 10),
                 z(12, 0, 12.9, 0.34, 14, 0.48, 15, 0.55), "#d4c9ae", 1.25,
                 field: Self.contourElevationField(unit: elevationUnit),
                 layout: textLine.merging(["symbol-spacing": z(12, 680, 14, 560, 16, 480), "text-max-angle": 60,
                                           "text-padding": 8, "symbol-avoid-edges": true]) { _, value in value },
                 source: "contours", halo: "#20242a")
        }
        let priorityIDs = ["town-range-labels", "place-labels-pack-overview",
                           "water-area-labels-glacier", "water-area-labels-major", "water-area-labels-z8",
                           "town-range-labels-intermediate", "water-area-labels-medium",
                           "trail-labels-z14", "trail-labels-z15", "trail-labels-fallback", "trail-labels-base",
                           "town-range-labels-detail"]
        let moved = priorityIDs.compactMap { id in layers.first { ($0["id"] as? String) == id } }
        let priorityIndex = layers.firstIndex { ($0["id"] as? String)?.hasPrefix("water-area-labels") == true } ?? layers.count
        var ordered = layers.filter { layer in
            guard let id = layer["id"] as? String else { return true }
            return !priorityIDs.contains(id)
        }
        ordered.insert(contentsOf: moved, at: priorityIndex)
        return ordered
    }

    /// Curated Tahoe/Desolation schema: simplified fields, landcover + PAD-US
    /// boundary layers, named `place` kinds (peaks, valleys, ...).
    ///
    /// Label hierarchy follows Plans/TrailMap-Label-Hierarchy-And-Zoom-
    /// Visualization.md Phase 1. Verified tile fields (base.pmtiles vector_layers):
    ///   water:    natural, name, waterway, gnis_id, source, intermittent,
    ///             label_rank (inverse area — SMALLER = BIGGER water body, so
    ///             ascending symbol-sort-key already ranks Lake Tahoe first)
    ///   place:    ele, gnis_id, kind, name, source  (kinds: peak, place,
    ///             trailhead, viewpoint, campsite, saddle, spring)
    ///   transportation: access, bridge, foot, highway, label, name, ref,
    ///             sac_scale, surface, trail_visibility, width
    ///   boundary/landcover as before.
    /// Only "Noto Sans Regular" is bundled, so every tier differentiates via
    /// size/color/spacing rather than font weight or style.
    ///
    /// Symbol-layer array order = collision priority (earlier layers place
    /// first and win), so label layers are ordered by ascending tier priority
    /// and each also carries a `symbol-sort-key`.
    private static func tahoeBaseLayers(elevationUnit: DisplayElevationUnit = .feet) -> [[String: Any]] {
        // Field values verified against the tile schemas above.
        let trailHighways = ["path", "footway", "track", "bridleway", "steps", "pedestrian", "cycleway"]
        let majorRoads = ["primary", "secondary", "tertiary"]
        let minorRoads = ["living_street", "service", "residential", "unclassified", "road"]
        // National/long-distance trails present in this extract (no `network`
        // or `route` fields exist, so membership is by curated name).
        let majorTrails = ["Pacific Crest Trail", "Tahoe Yosemite Trail",
                           "Rubicon Trail", "Rubicon-Emerald Bay Trail"]
        let isLine = ["==", ["geometry-type"], "LineString"] as [Any]
        let gnisExcluded: [Any] = ["!=", ["coalesce", ["get", "source"], ""], "USGS GNIS"]
        let waterNameField: [Any] = ["get", "name"]

        func lineLabel(id: String, minzoom: Double, filter: [Any], field: [Any],
                       size: [Any], spacing: Int, color: String, sortKey: Int,
                       opacityStops: [Any]) -> [String: Any] {
            ["id": id, "type": "symbol", "source": "base", "source-layer": "water",
             "minzoom": minzoom, "filter": filter,
             "layout": ["symbol-placement": "line", "text-field": field,
                        "text-font": ["Noto Sans Regular"], "text-size": size,
                        "symbol-sort-key": sortKey, "symbol-spacing": spacing,
                        "text-rotation-alignment": "map", "text-keep-upright": true,
                        "text-max-angle": 35, "text-optional": true],
             "paint": ["text-color": color, "text-halo-color": "#20242a",
                       "text-halo-width": 1.4, "text-halo-blur": 0.3,
                       "text-opacity": opacityStops]]
        }

        return [
            ["id": "landcover-fill", "type": "fill", "source": "base", "source-layer": "landcover",
             "paint": ["fill-color": "#3a4a3a", "fill-opacity": 0.16]],
            ["id": "water-fill", "type": "fill", "source": "base", "source-layer": "water",
             "filter": ["==", ["get", "natural"], "water"],
             "paint": ["fill-color": "#274b5f", "fill-opacity": ["interpolate", ["linear"], ["zoom"], 6, 0.45, 9, 0.65]]],
            ["id": "boundary-fill", "type": "fill", "source": "base", "source-layer": "boundary",
             "paint": ["fill-color": "#d39b58", "fill-opacity": 0.08]],
            ["id": "boundary-line", "type": "line", "source": "base", "source-layer": "boundary",
             "paint": ["line-color": "#d39b58", "line-width": 1.4, "line-opacity": 0.75,
                       "line-dasharray": [2, 2]]],

            // --- Hydrography lines: rivers / perennial streams / intermittent ---
            ["id": "water-line-rivers", "type": "line", "source": "base", "source-layer": "water",
             "minzoom": 8,
             "filter": ["all", isLine, ["==", ["get", "waterway"], "river"], gnisExcluded],
             "paint": ["line-color": "#4f7f9b",
                       "line-width": ["interpolate", ["linear"], ["zoom"], 8, 0.8, 13, 2.0, 15, 2.6],
                       "line-opacity": ["interpolate", ["linear"], ["zoom"], 8, 0, 9.5, 0.75]]],
            ["id": "water-line-streams", "type": "line", "source": "base", "source-layer": "water",
             "minzoom": 11,
             "filter": ["all", isLine, ["==", ["get", "waterway"], "stream"],
                        ["!=", ["coalesce", ["get", "intermittent"], ""], "yes"], gnisExcluded],
             "paint": ["line-color": "#4f7f9b",
                       "line-width": ["interpolate", ["linear"], ["zoom"], 11, 0.6, 13, 1.1, 15, 1.5],
                       "line-opacity": ["interpolate", ["linear"], ["zoom"], 11, 0, 12.5, 0.6]]],
            ["id": "water-line-intermittent", "type": "line", "source": "base", "source-layer": "water",
             "minzoom": 12.5,
             "filter": ["all", isLine,
                        ["any", ["==", ["coalesce", ["get", "intermittent"], ""], "yes"],
                               ["in", ["get", "waterway"], ["literal", ["canal", "ditch"]]]],
                        gnisExcluded],
             "paint": ["line-color": "#5d7f95",
                       "line-width": ["interpolate", ["linear"], ["zoom"], 12.5, 0.7, 15, 1.4],
                       "line-opacity": ["interpolate", ["linear"], ["zoom"], 12.5, 0, 14, 0.45],
                       "line-dasharray": [3, 2]]],

            // --- Transportation lines (unchanged linework) ---
            ["id": "transportation-road-casing", "type": "line", "source": "base", "source-layer": "transportation",
             "filter": ["in", ["get", "highway"], ["literal", minorRoads + majorRoads]],
             "paint": ["line-color": "#20242a", "line-opacity": 0.9,
                       "line-width": ["interpolate", ["linear"], ["zoom"], 9, 1.4, 12, 2.5, 15, 4.0]]],
            ["id": "transportation-roads", "type": "line", "source": "base", "source-layer": "transportation",
             "filter": ["in", ["get", "highway"], ["literal", minorRoads + majorRoads]],
             "paint": ["line-color": "#cbd5dc", "line-opacity": 0.96,
                       "line-width": ["interpolate", ["linear"], ["zoom"], 9, 0.9, 12, 1.8, 15, 3.1]]],
            ["id": "transportation-trail-casing", "type": "line", "source": "base", "source-layer": "transportation",
             "filter": ["in", ["get", "highway"], ["literal", trailHighways]],
             "paint": ["line-color": "#17191d", "line-width": ["interpolate", ["linear"], ["zoom"], 9, 2.4, 12, 3.2, 15, 4.6],
                       "line-opacity": 0.55]],
            ["id": "transportation-trails", "type": "line", "source": "base", "source-layer": "transportation",
             "filter": ["in", ["get", "highway"], ["literal", trailHighways]],
             "paint": ["line-color": "#a3804f", "line-width": ["interpolate", ["linear"], ["zoom"], 9, 1.1, 12, 1.8, 15, 3.0],
                       "line-opacity": 0.96]],
            // --- Symbol labels, ordered by ascending tier priority ---
            // Tier 2 · major lakes (label_rank is inverse area: Tahoe = 13.11,
            // small tarns ~ 23000+, missing = 999999 → ascending wins).
            ["id": "water-area-labels-major", "type": "symbol", "source": "base", "source-layer": "water",
             "minzoom": 6,
             "filter": ["all", ["==", ["geometry-type"], "Polygon"],
                        ["has", "name"], ["==", ["get", "natural"], "water"],
                        ["<", ["coalesce", ["get", "label_rank"], 999999], 2000]],
             "layout": ["symbol-placement": "point",
                        "symbol-sort-key": ["coalesce", ["get", "label_rank"], 999999],
                        "text-field": waterNameField,
                        "text-font": ["Noto Sans Regular"],
                        "text-size": ["interpolate", ["linear"], ["zoom"], 8, 11, 12, 15],
                        "text-allow-overlap": false, "text-optional": true],
             "paint": ["text-color": "#9fc8dc", "text-halo-color": "#20242a", "text-halo-width": 1.5,
                       "text-halo-blur": 0.3,
                       "text-opacity": ["interpolate", ["linear"], ["zoom"], 6, 0, 7.5, 1]]],

            // P1 · towns / places (kind == "place")
            ["id": "place-labels-towns", "type": "symbol", "source": "base", "source-layer": "place",
             "minzoom": 7,
             "filter": ["all", ["has", "name"], ["==", ["get", "kind"], "place"]],
             "layout": ["symbol-sort-key": 6, "text-field": ["get", "name"],
                        "text-font": ["Noto Sans Regular"],
                        "text-size": ["interpolate", ["linear"], ["zoom"], 8, 10, 12, 14],
                        "text-optional": true],
             "paint": ["text-color": "#f0eadb", "text-halo-color": "#20242a", "text-halo-width": 1.5,
                       "text-halo-blur": 0.3,
                       "text-opacity": ["interpolate", ["linear"], ["zoom"], 7, 0, 8.5, 0.95]]],

            // T1 · major scenic / thru trails
            ["id": "transport-labels-major-trails", "type": "symbol", "source": "base", "source-layer": "transportation",
             "minzoom": 10,
             "filter": ["all", isLine, ["in", ["get", "highway"], ["literal", trailHighways]],
                        ["in", ["get", "name"], ["literal", majorTrails]]],
             "layout": ["symbol-placement": "line", "symbol-sort-key": 11,
                        "text-field": ["get", "name"], "text-font": ["Noto Sans Regular"],
                        "text-size": ["interpolate", ["linear"], ["zoom"], 10, 11, 14, 14],
                        "symbol-spacing": 450, "text-rotation-alignment": "map",
                        "text-keep-upright": true, "text-max-angle": 35, "text-optional": true],
             "paint": ["text-color": "#ecd8b2", "text-halo-color": "#20242a", "text-halo-width": 1.5,
                       "text-halo-blur": 0.3,
                       "text-opacity": ["interpolate", ["linear"], ["zoom"], 10, 0, 11.5, 1]]],

            // Major river labels
            lineLabel(id: "water-line-labels-rivers", minzoom: 9,
                      filter: ["all", isLine, ["has", "name"], ["==", ["get", "waterway"], "river"], gnisExcluded],
                      field: waterNameField,
                      size: ["interpolate", ["linear"], ["zoom"], 9, 9.5, 13, 12],
                      spacing: 380, color: "#8ec2dc", sortKey: 14,
                      opacityStops: ["interpolate", ["linear"], ["zoom"], 9, 0, 10.5, 0.9]),

            // P2 · peaks — name only until z11.5, then name + elevation (ft)
            ["id": "place-labels-peaks", "type": "symbol", "source": "base", "source-layer": "place",
             "minzoom": 9.5, "maxzoom": 11.5,
             "filter": ["all", ["has", "name"], ["==", ["get", "kind"], "peak"]],
             "layout": ["symbol-sort-key": 15, "text-field": ["get", "name"],
                        "text-font": ["Noto Sans Regular"],
                        "text-size": ["interpolate", ["linear"], ["zoom"], 10, 10, 13, 13],
                        "text-optional": true],
             "paint": ["text-color": "#f0eadb", "text-halo-color": "#20242a", "text-halo-width": 1.5,
                       "text-halo-blur": 0.3,
                       "text-opacity": ["interpolate", ["linear"], ["zoom"], 9.5, 0, 11, 0.95]]],
            ["id": "place-labels-peaks-ele", "type": "symbol", "source": "base", "source-layer": "place",
             "minzoom": 11.5,
             "filter": ["all", ["has", "name"], ["==", ["get", "kind"], "peak"]],
             "layout": ["symbol-sort-key": 15,
                        "text-field": tahoePeakElevationField(unit: elevationUnit),
                        "text-font": ["Noto Sans Regular"],
                        "text-size": ["interpolate", ["linear"], ["zoom"], 11.5, 11, 14, 14],
                        "text-optional": true],
             "paint": ["text-color": "#f0eadb", "text-halo-color": "#20242a", "text-halo-width": 1.5,
                       "text-halo-blur": 0.3,
                       "text-opacity": ["interpolate", ["linear"], ["zoom"], 11.5, 0, 12.5, 0.95]]],

            // P4 · named park and trail services, deferred until closer zooms.
            ["id": "place-labels-services", "type": "symbol", "source": "base", "source-layer": "place",
             "minzoom": 11.5,
             "filter": ["all", ["has", "name"],
                        ["in", ["get", "poi_class"], ["literal", ["campsite", "lodge", "shelter", "visitor_center", "ranger_station", "toilets", "drinking_water", "parking", "outdoor_shop", "trailhead", "viewpoint", "peak"]]]],
             "layout": ["symbol-sort-key": 18, "text-field": ["get", "name"],
                        "text-font": ["Noto Sans Regular"],
                        "text-size": ["interpolate", ["linear"], ["zoom"], 11.5, 9.5, 14, 11],
                        "text-offset": [0, 1.1], "text-anchor": "top", "text-optional": true],
             "paint": ["text-color": "#f0e4ce", "text-halo-color": "#20242a", "text-halo-width": 1.4,
                       "text-halo-blur": 0.3,
                       "text-opacity": ["interpolate", ["linear"], ["zoom"], 11.5, 0, 13, 0.95]]],

            // Tier 3–4 · smaller lakes / tarns / ponds
            ["id": "water-area-labels-minor", "type": "symbol", "source": "base", "source-layer": "water",
             "minzoom": 10,
             "filter": ["all", ["==", ["geometry-type"], "Polygon"], ["has", "name"],
                        ["==", ["get", "natural"], "water"],
                        [">=", ["coalesce", ["get", "label_rank"], 999999], 2000]],
             "layout": ["symbol-placement": "point",
                        "symbol-sort-key": ["coalesce", ["get", "label_rank"], 999999],
                        "text-field": waterNameField,
                        "text-font": ["Noto Sans Regular"],
                        "text-size": ["interpolate", ["linear"], ["zoom"], 11, 10, 14, 12],
                        "text-allow-overlap": false, "text-optional": true],
             "paint": ["text-color": "#9fc8dc", "text-halo-color": "#20242a", "text-halo-width": 1.5,
                       "text-halo-blur": 0.3,
                       "text-opacity": ["interpolate", ["linear"], ["zoom"], 10, 0, 11.5, 0.9]]],

            // T2 · named primary trails
            ["id": "transport-labels-named-trails", "type": "symbol", "source": "base", "source-layer": "transportation",
             "minzoom": 11.5,
             "filter": ["all", isLine, ["in", ["get", "highway"], ["literal", trailHighways]],
                        ["has", "name"],
                        ["!", ["in", ["get", "name"], ["literal", majorTrails]]]],
             "layout": ["symbol-placement": "line", "symbol-sort-key": 22,
                        "text-field": ["get", "name"], "text-font": ["Noto Sans Regular"],
                        "text-size": ["interpolate", ["linear"], ["zoom"], 11.5, 9.5, 14, 12],
                        "symbol-spacing": 380, "text-rotation-alignment": "map",
                        "text-keep-upright": true, "text-max-angle": 30, "text-optional": true],
             "paint": ["text-color": "#e4d4b8", "text-halo-color": "#20242a", "text-halo-width": 1.4,
                       "text-halo-blur": 0.3,
                       "text-opacity": ["interpolate", ["linear"], ["zoom"], 11.5, 0, 13, 0.92]]],

            // T4 · major access roads (name, falling back to ref)
            ["id": "transport-labels-major-roads", "type": "symbol", "source": "base", "source-layer": "transportation",
             "minzoom": 10.5,
             "filter": ["all", isLine, ["in", ["get", "highway"], ["literal", majorRoads]],
                        ["any", ["has", "name"], ["has", "ref"]]],
             "layout": ["symbol-placement": "line", "symbol-sort-key": 24,
                        "text-field": ["coalesce", ["get", "name"], ["get", "ref"]],
                        "text-font": ["Noto Sans Regular"],
                        "text-size": ["interpolate", ["linear"], ["zoom"], 10.5, 9.5, 13, 12],
                        "symbol-spacing": 400, "text-rotation-alignment": "map",
                        "text-keep-upright": true, "text-max-angle": 35, "text-optional": true],
             "paint": ["text-color": "#c8c3b8", "text-halo-color": "#20242a", "text-halo-width": 1.4,
                       "text-halo-blur": 0.3,
                       "text-opacity": ["interpolate", ["linear"], ["zoom"], 10.5, 0, 12, 0.85]]],

            // P3 · ridges, valleys, flats, basins, saddles, ranges
            ["id": "place-labels-landforms", "type": "symbol", "source": "base", "source-layer": "place",
             "minzoom": 11,
             "filter": ["all", ["has", "name"],
                        ["in", ["get", "kind"], ["literal", ["ridge", "valley", "flat", "basin", "saddle", "range"]]]],
             "layout": ["symbol-sort-key": 25, "text-field": ["get", "name"],
                        "text-font": ["Noto Sans Regular"],
                        "text-size": ["interpolate", ["linear"], ["zoom"], 11, 10, 14, 12],
                        "text-optional": true],
             "paint": ["text-color": "#dfd9ca", "text-halo-color": "#20242a", "text-halo-width": 1.5,
                       "text-halo-blur": 0.3,
                       "text-opacity": ["interpolate", ["linear"], ["zoom"], 11, 0, 12.5, 0.85]]],

            // Perennial stream labels
            lineLabel(id: "water-line-labels-streams", minzoom: 12.5,
                      filter: ["all", isLine, ["has", "name"], ["==", ["get", "waterway"], "stream"],
                               ["!=", ["coalesce", ["get", "intermittent"], ""], "yes"], gnisExcluded],
                      field: waterNameField,
                      size: ["interpolate", ["linear"], ["zoom"], 12.5, 9, 14, 11],
                      spacing: 400, color: "#7fb2cc", sortKey: 30,
                      opacityStops: ["interpolate", ["linear"], ["zoom"], 12.5, 0, 14, 0.85]),

            // T3 · unnamed trails carrying a USFS ref (e.g. 16E01)
            ["id": "transport-labels-ref-trails", "type": "symbol", "source": "base", "source-layer": "transportation",
             "minzoom": 12.5,
             "filter": ["all", isLine, ["in", ["get", "highway"], ["literal", trailHighways]],
                        ["has", "ref"], ["!", ["has", "name"]]],
             "layout": ["symbol-placement": "line", "symbol-sort-key": 32,
                        "text-field": ["get", "ref"], "text-font": ["Noto Sans Regular"],
                        "text-size": ["interpolate", ["linear"], ["zoom"], 12.5, 9, 14, 10],
                        "symbol-spacing": 380, "text-rotation-alignment": "map",
                        "text-keep-upright": true, "text-max-angle": 30, "text-optional": true],
             "paint": ["text-color": "#d8c8a8", "text-halo-color": "#20242a", "text-halo-width": 1.3,
                       "text-halo-blur": 0.3,
                       "text-opacity": ["interpolate", ["linear"], ["zoom"], 12.5, 0, 14, 0.85]]],

            // P5 · springs, viewpoints, toilets
            ["id": "place-labels-springs", "type": "symbol", "source": "base", "source-layer": "place",
             "minzoom": 13,
             "filter": ["all", ["has", "name"],
                        ["in", ["get", "kind"], ["literal", ["spring", "viewpoint", "toilet"]]]],
             "layout": ["symbol-sort-key": 35, "text-field": ["get", "name"],
                        "text-font": ["Noto Sans Regular"],
                        "text-size": ["interpolate", ["linear"], ["zoom"], 13, 9, 15, 10.5],
                        "text-offset": [0, 1.0], "text-anchor": "top", "text-optional": true],
             "paint": ["text-color": "#e6dcc4", "text-halo-color": "#20242a", "text-halo-width": 1.3,
                       "text-halo-blur": 0.3,
                       "text-opacity": ["interpolate", ["linear"], ["zoom"], 13, 0, 14, 0.9]]],

            // Intermittent / canal labels (faint, latest)
            lineLabel(id: "water-line-labels-intermittent", minzoom: 13.5,
                      filter: ["all", isLine, ["has", "name"],
                               ["any", ["==", ["coalesce", ["get", "intermittent"], ""], "yes"],
                                      ["in", ["get", "waterway"], ["literal", ["canal", "ditch"]]]],
                               gnisExcluded],
                      field: waterNameField,
                      size: ["interpolate", ["linear"], ["zoom"], 13.5, 9, 15, 10],
                      spacing: 420, color: "#6f9db5", sortKey: 45,
                      opacityStops: ["interpolate", ["linear"], ["zoom"], 13.5, 0, 14.5, 0.7]),

            // T5 · minor / service roads
            ["id": "transport-labels-minor-roads", "type": "symbol", "source": "base", "source-layer": "transportation",
             "minzoom": 12.2,
             "filter": ["all", isLine, ["in", ["get", "highway"], ["literal", minorRoads]], ["has", "name"]],
             "layout": ["symbol-placement": "line", "symbol-sort-key": 48,
                        "text-field": ["get", "name"], "text-font": ["Noto Sans Regular"],
                        "text-size": ["interpolate", ["linear"], ["zoom"], 13.5, 9, 15, 10.5],
                        "symbol-spacing": 400, "text-rotation-alignment": "map",
                        "text-keep-upright": true, "text-max-angle": 35, "text-optional": true],
             "paint": ["text-color": "#aba69c", "text-halo-color": "#20242a", "text-halo-width": 1.3,
                       "text-halo-blur": 0.3,
                       "text-opacity": ["interpolate", ["linear"], ["zoom"], 13.5, 0, 14.5, 0.75]]]
        ]
    }

    /// Glacier National Park legacy schema: the raw OSM/NHD extract used by
    /// this fallback has only `transportation`, `water` and `place` source-layers
    /// (verified in the shipped archive via `pmtiles show --metadata`: no
    /// landcover or boundary layer).
    /// `place` features are unnamed `amenity` POIs (toilets etc., no `name`/
    /// `kind` fields), so there are no place-label tiers — only POI dots.
    /// Water carries NHD fields (`NHD:GNIS_Name`, `NHD:FCode`, `water`,
    /// `intermittent`) instead of Tahoe's `label_rank`; transportation has
    /// `highway`/`name`/`ref` but no `network`/`route` fields, so major-trail
    /// membership is by curated name like the Tahoe variant.
    private static func glacierBaseLayers() -> [[String: Any]] {
        let trailHighways = ["path", "footway", "track", "bridleway", "steps", "pedestrian", "cycleway"]
        let majorRoads = ["primary", "secondary", "tertiary"]
        let minorRoads = ["living_street", "service", "residential", "unclassified", "road"]
        // Long-distance / signature trails verified in the extract.
        let majorTrails = [
            "Swiftcurrent Pass/Continental Divide Trail",
            "Swiftcurrent Lake/Continental Divide Trail",
            "Highline/Continental Divide Trail",
            "Highline Trail", "Triple Divide Trail", "Great Divide Trail",
            "Piegan Pass Trail", "Gunsight Pass Trail", "Siyeh Pass Trail",
            "Ptarmigan Trail", "Grinnell Glacier Trail", "Iceberg Lake Trail",
            "Cracker Lake Trail", "Hidden Lake Trail", "Waterton Valley Trail",
            "Belly River Trail", "Granite Park Trail", "Stoney Indian Pass Trail"
        ]
        let isLine: [Any] = ["==", ["geometry-type"], "LineString"]
        let isPolygon: [Any] = ["==", ["geometry-type"], "Polygon"]
        let waterNameField: [Any] = ["coalesce", ["get", "name"], ["get", "NHD:GNIS_Name"]]
        let namedWater: [Any] = ["any", ["has", "name"], ["has", "NHD:GNIS_Name"]]

        func lineLabel(id: String, minzoom: Double, filter: [Any],
                       size: [Any], spacing: Int, color: String, sortKey: Int,
                       opacityStops: [Any]) -> [String: Any] {
            ["id": id, "type": "symbol", "source": "base", "source-layer": "water",
             "minzoom": minzoom, "filter": filter,
             "layout": ["symbol-placement": "line", "text-field": waterNameField,
                        "text-font": ["Noto Sans Regular"], "text-size": size,
                        "symbol-sort-key": sortKey, "symbol-spacing": spacing,
                        "text-rotation-alignment": "map", "text-keep-upright": true,
                        "text-max-angle": 35, "text-optional": true],
             "paint": ["text-color": color, "text-halo-color": "#20242a",
                       "text-halo-width": 1.4, "text-halo-blur": 0.3,
                       "text-opacity": opacityStops]]
        }

        func transportLabel(id: String, minzoom: Double, filter: [Any], field: [Any],
                            size: [Any], spacing: Int, color: String, sortKey: Int,
                            opacityStops: [Any]) -> [String: Any] {
            ["id": id, "type": "symbol", "source": "base", "source-layer": "transportation",
             "minzoom": minzoom, "filter": filter,
             "layout": ["symbol-placement": "line", "symbol-sort-key": sortKey,
                        "text-field": field, "text-font": ["Noto Sans Regular"],
                        "text-size": size, "symbol-spacing": spacing,
                        "text-rotation-alignment": "map", "text-keep-upright": true,
                        "text-max-angle": 35, "text-optional": true],
             "paint": ["text-color": color, "text-halo-color": "#20242a",
                       "text-halo-width": 1.4, "text-halo-blur": 0.3,
                       "text-opacity": opacityStops]]
        }

        return [
            ["id": "water-fill", "type": "fill", "source": "base", "source-layer": "water",
             "filter": ["all", isPolygon,
                        ["any", ["==", ["get", "natural"], "water"],
                               ["in", ["get", "water"], ["literal", ["lake", "pond", "reservoir"]]]]],
             "paint": ["fill-color": "#274b5f", "fill-opacity": ["interpolate", ["linear"], ["zoom"], 8, 0.45, 11, 0.65]]],

            // --- Hydrography lines: rivers / perennial streams / intermittent ---
            ["id": "water-line-rivers", "type": "line", "source": "base", "source-layer": "water",
             "minzoom": 8,
             "filter": ["all", isLine, ["==", ["get", "waterway"], "river"]],
             "paint": ["line-color": "#4f7f9b",
                       "line-width": ["interpolate", ["linear"], ["zoom"], 8, 0.8, 13, 2.0, 15, 2.6],
                       "line-opacity": ["interpolate", ["linear"], ["zoom"], 8, 0, 9.5, 0.75]]],
            ["id": "water-line-streams", "type": "line", "source": "base", "source-layer": "water",
             "minzoom": 11,
             "filter": ["all", isLine, ["==", ["get", "waterway"], "stream"],
                        ["!=", ["coalesce", ["get", "intermittent"], ""], "yes"]],
             "paint": ["line-color": "#4f7f9b",
                       "line-width": ["interpolate", ["linear"], ["zoom"], 11, 0.6, 13, 1.1, 15, 1.5],
                       "line-opacity": ["interpolate", ["linear"], ["zoom"], 11, 0, 12.5, 0.6]]],
            ["id": "water-line-intermittent", "type": "line", "source": "base", "source-layer": "water",
             "minzoom": 12.5,
             "filter": ["all", isLine,
                        ["any", ["==", ["coalesce", ["get", "intermittent"], ""], "yes"],
                               ["in", ["get", "waterway"], ["literal", ["canal", "ditch"]]]]],
             "paint": ["line-color": "#5d7f95",
                       "line-width": ["interpolate", ["linear"], ["zoom"], 12.5, 0.7, 15, 1.4],
                       "line-opacity": ["interpolate", ["linear"], ["zoom"], 12.5, 0, 14, 0.45],
                       "line-dasharray": [3, 2]]],

            // --- Transportation lines (unchanged linework) ---
            ["id": "transportation-road-casing", "type": "line", "source": "base", "source-layer": "transportation",
             "filter": ["in", ["get", "highway"], ["literal", minorRoads + majorRoads]],
             "paint": ["line-color": "#20242a", "line-opacity": 0.9,
                       "line-width": ["interpolate", ["linear"], ["zoom"], 9, 1.4, 12, 2.5, 15, 4.0]]],
            ["id": "transportation-roads", "type": "line", "source": "base", "source-layer": "transportation",
             "filter": ["in", ["get", "highway"], ["literal", minorRoads + majorRoads]],
             "paint": ["line-color": "#cbd5dc", "line-opacity": 0.96,
                       "line-width": ["interpolate", ["linear"], ["zoom"], 9, 0.9, 12, 1.8, 15, 3.1]]],
            ["id": "transportation-trail-casing", "type": "line", "source": "base", "source-layer": "transportation",
             "filter": ["in", ["get", "highway"], ["literal", trailHighways]],
             "paint": ["line-color": "#17191d", "line-width": ["interpolate", ["linear"], ["zoom"], 9, 2.4, 12, 3.2, 15, 4.6],
                       "line-opacity": 0.55]],
            ["id": "transportation-trails", "type": "line", "source": "base", "source-layer": "transportation",
             "filter": ["in", ["get", "highway"], ["literal", trailHighways]],
             "paint": ["line-color": "#a3804f", "line-width": ["interpolate", ["linear"], ["zoom"], 9, 1.1, 12, 1.8, 15, 3.0],
                       "line-opacity": 0.96]],
            // --- Symbol labels, ordered by ascending tier priority ---
            // Major lakes / reservoirs (water tag or NHD FCode 39009 = lake).
            ["id": "water-area-labels", "type": "symbol", "source": "base", "source-layer": "water",
             "minzoom": 8,
             "filter": ["all", isPolygon, namedWater,
                        ["any", ["in", ["get", "water"], ["literal", ["lake", "reservoir"]]],
                               ["==", ["get", "NHD:FCode"], "39009"]]],
             "layout": ["symbol-placement": "point", "symbol-sort-key": 10,
                        "text-field": waterNameField,
                        "text-font": ["Noto Sans Regular"],
                        "text-size": ["interpolate", ["linear"], ["zoom"], 9, 11, 13, 15],
                        "text-allow-overlap": false, "text-optional": true],
             "paint": ["text-color": "#9fc8dc", "text-halo-color": "#20242a", "text-halo-width": 1.5,
                       "text-halo-blur": 0.3,
                       "text-opacity": ["interpolate", ["linear"], ["zoom"], 8, 0, 9.5, 1]]],

            // Named Glacier park/trail services. Small services enter at z12.5.
            ["id": "place-labels-services", "type": "symbol", "source": "base", "source-layer": "place",
             "minzoom": 12,
             "filter": ["all", ["has", "name"],
                        ["in", ["get", "poi_class"], ["literal", ["campsite", "lodge", "shelter", "visitor_center", "ranger_station", "toilets", "drinking_water", "parking", "outdoor_shop", "trailhead", "viewpoint", "peak"]]]],
             "layout": ["symbol-sort-key": 17, "text-field": ["get", "name"],
                        "text-font": ["Noto Sans Regular"],
                        "text-size": ["interpolate", ["linear"], ["zoom"], 12, 9, 15, 11.5],
                        "text-offset": [0, 1.0], "text-anchor": "top", "text-optional": true],
             "paint": ["text-color": "#f0e4ce", "text-halo-color": "#20242a", "text-halo-width": 1.4,
                       "text-opacity": ["interpolate", ["linear"], ["zoom"], 12, 0, 13.5, 0.95]]],

            // T1 · major scenic / thru trails
            transportLabel(id: "transport-labels-major-trails", minzoom: 10,
                           filter: ["all", isLine, ["in", ["get", "highway"], ["literal", trailHighways]],
                                    ["in", ["get", "name"], ["literal", majorTrails]]],
                           field: ["get", "name"],
                           size: ["interpolate", ["linear"], ["zoom"], 10, 10, 14, 13],
                           spacing: 450, color: "#ecd8b2", sortKey: 11,
                           opacityStops: ["interpolate", ["linear"], ["zoom"], 10, 0, 11.5, 1]),

            // Major river labels
            lineLabel(id: "water-line-labels-rivers", minzoom: 9,
                      filter: ["all", isLine, namedWater, ["==", ["get", "waterway"], "river"]],
                      size: ["interpolate", ["linear"], ["zoom"], 9, 9.5, 13, 12],
                      spacing: 380, color: "#8ec2dc", sortKey: 14,
                      opacityStops: ["interpolate", ["linear"], ["zoom"], 9, 0, 10.5, 0.9]),

            // Smaller named water polygons (ponds, tarns, unnamed-tag lakes)
            ["id": "water-area-labels-ponds", "type": "symbol", "source": "base", "source-layer": "water",
             "minzoom": 11,
             "filter": ["all", isPolygon, namedWater,
                        ["!", ["any", ["in", ["get", "water"], ["literal", ["lake", "reservoir"]]],
                                   ["==", ["get", "NHD:FCode"], "39009"]]]],
             "layout": ["symbol-placement": "point", "symbol-sort-key": 20,
                        "text-field": waterNameField,
                        "text-font": ["Noto Sans Regular"],
                        "text-size": ["interpolate", ["linear"], ["zoom"], 11, 10, 14, 12],
                        "text-allow-overlap": false, "text-optional": true],
             "paint": ["text-color": "#9fc8dc", "text-halo-color": "#20242a", "text-halo-width": 1.5,
                       "text-halo-blur": 0.3,
                       "text-opacity": ["interpolate", ["linear"], ["zoom"], 11, 0, 12.5, 0.9]]],

            // T2 · named trails
            transportLabel(id: "transport-labels-named-trails", minzoom: 11.5,
                           filter: ["all", isLine, ["in", ["get", "highway"], ["literal", trailHighways]],
                                    ["has", "name"],
                                    ["!", ["in", ["get", "name"], ["literal", majorTrails]]]],
                           field: ["get", "name"],
                           size: ["interpolate", ["linear"], ["zoom"], 11.5, 10.5, 14, 13],
                           spacing: 380, color: "#fff0cd", sortKey: 22,
                           opacityStops: ["interpolate", ["linear"], ["zoom"], 11.5, 0, 13, 0.92]),

            // T4 · major access roads (name, falling back to ref)
            transportLabel(id: "transport-labels-major-roads", minzoom: 10.5,
                           filter: ["all", isLine, ["in", ["get", "highway"], ["literal", majorRoads]],
                                    ["any", ["has", "name"], ["has", "ref"]]],
                           field: ["coalesce", ["get", "name"], ["get", "ref"]],
                           size: ["interpolate", ["linear"], ["zoom"], 10.5, 9.5, 13, 12],
                           spacing: 400, color: "#c8c3b8", sortKey: 24,
                           opacityStops: ["interpolate", ["linear"], ["zoom"], 10.5, 0, 12, 0.85]),

            // Perennial stream labels
            lineLabel(id: "water-line-labels-streams", minzoom: 12.5,
                      filter: ["all", isLine, namedWater, ["==", ["get", "waterway"], "stream"],
                               ["!=", ["coalesce", ["get", "intermittent"], ""], "yes"]],
                      size: ["interpolate", ["linear"], ["zoom"], 12.5, 9, 14, 11],
                      spacing: 400, color: "#7fb2cc", sortKey: 30,
                      opacityStops: ["interpolate", ["linear"], ["zoom"], 12.5, 0, 14, 0.85]),

            // T3 · unnamed trails carrying a ref
            transportLabel(id: "transport-labels-ref-trails", minzoom: 12.5,
                           filter: ["all", isLine, ["in", ["get", "highway"], ["literal", trailHighways]],
                                    ["has", "ref"], ["!", ["has", "name"]]],
                           field: ["get", "ref"],
                           size: ["interpolate", ["linear"], ["zoom"], 12.5, 10, 14, 11],
                           spacing: 380, color: "#f7e6c1", sortKey: 32,
                           opacityStops: ["interpolate", ["linear"], ["zoom"], 12.5, 0, 14, 0.85]),

            // Intermittent / canal labels (faint, latest)
            lineLabel(id: "water-line-labels-intermittent", minzoom: 13.5,
                      filter: ["all", isLine, namedWater,
                               ["any", ["==", ["coalesce", ["get", "intermittent"], ""], "yes"],
                                      ["in", ["get", "waterway"], ["literal", ["canal", "ditch"]]]]],
                      size: ["interpolate", ["linear"], ["zoom"], 13.5, 9, 15, 10],
                      spacing: 420, color: "#6f9db5", sortKey: 45,
                      opacityStops: ["interpolate", ["linear"], ["zoom"], 13.5, 0, 14.5, 0.7]),

            // T5 · minor / service roads
            transportLabel(id: "transport-labels-minor-roads", minzoom: 13.5,
                           filter: ["all", isLine, ["in", ["get", "highway"], ["literal", minorRoads]],
                                    ["has", "name"]],
                           field: ["get", "name"],
                           size: ["interpolate", ["linear"], ["zoom"], 13.5, 9, 15, 10.5],
                           spacing: 400, color: "#aba69c", sortKey: 48,
                           opacityStops: ["interpolate", ["linear"], ["zoom"], 13.5, 0, 14.5, 0.75])
        ]
    }

    private static func directionVisibilityOpacity(_ tier: Int) -> [Any] {
        let tierAtMost: [Any] = ["<=", ["get", "visibilityTier"], tier]
        return ["case", tierAtMost, 0.94, 0]
    }

    /// Explorer discovery ink. A separate source band keeps dormant routes
    /// visually subordinate to the committed navigation route and lets hit
    /// testing use renderer-neutral route identifiers.
    private static func explorerLayers() -> [[String: Any]] {
        [
            ["id": "explorer-route-casing", "type": "line", "source": "explorer-routes",
             "layout": ["line-cap": "round", "line-join": "round"],
             "paint": ["line-color": "#1b2025", "line-width": ["case", ["==", ["get", "emphasized"], true], 6.4, 5.2],
                       "line-opacity": ["case", ["==", ["get", "emphasized"], true], 0.92, 0.72]]],
            ["id": "explorer-route-core", "type": "line", "source": "explorer-routes",
             "layout": ["line-cap": "round", "line-join": "round"],
             "paint": ["line-color": ["get", "color"], "line-width": ["case", ["==", ["get", "emphasized"], true], 3.2, 2.1],
                       "line-opacity": ["get", "opacity"]]],
            ["id": "explorer-start-badge-circles", "type": "circle", "source": "explorer-badges",
             "paint": ["circle-radius": ["case", [">", ["get", "count"], 1], 15, 12],
                       "circle-color": "#313438", "circle-stroke-color": "#f2f2ef",
                       "circle-stroke-width": ["case", ["==", ["get", "emphasized"], true], 2.2, 1.5]]],
            ["id": "explorer-start-badge-icons", "type": "symbol", "source": "explorer-badges",
             "filter": ["==", ["get", "count"], 1],
             "layout": ["icon-image": "explorer-start-badge", "icon-size": 1.0,
                        "icon-allow-overlap": true, "icon-ignore-placement": true]],
            ["id": "explorer-start-badge-counts", "type": "symbol", "source": "explorer-badges",
             "filter": [">", ["get", "count"], 1],
             "layout": ["text-field": ["to-string", ["get", "count"]], "text-font": ["Noto Sans Regular"],
                        "text-size": 11, "text-allow-overlap": true, "icon-ignore-placement": true],
             "paint": ["text-color": "#f2f2ef"]]
        ]
    }

    /// Route lines/points and map pins — identical across basemap variants.
    private static func overlayLayers() -> [[String: Any]] {
        var directionOpacity: [Any] = ["interpolate", ["linear"], ["zoom"]]
        directionOpacity.append(contentsOf: [9.2, 0] as [Any])
        directionOpacity.append(contentsOf: [9.9, directionVisibilityOpacity(0)] as [Any])
        directionOpacity.append(contentsOf: [11.5, directionVisibilityOpacity(0)] as [Any])
        directionOpacity.append(contentsOf: [12.1, directionVisibilityOpacity(1)] as [Any])
        directionOpacity.append(contentsOf: [12.8, directionVisibilityOpacity(1)] as [Any])
        directionOpacity.append(contentsOf: [13.4, directionVisibilityOpacity(2)] as [Any])
        directionOpacity.append(contentsOf: [14.0, directionVisibilityOpacity(2)] as [Any])
        directionOpacity.append(contentsOf: [14.6, 0.94] as [Any])
        var directionLayout: [String: Any] = [:]
        directionLayout["icon-image"] = "route-direction-chevron"
        directionLayout["icon-size"] = 0.65
        directionLayout["icon-rotate"] = ["get", "bearing"]
        directionLayout["icon-rotation-alignment"] = "map"
        directionLayout["icon-pitch-alignment"] = "map"
        directionLayout["icon-allow-overlap"] = true
        directionLayout["icon-ignore-placement"] = true
        directionLayout["icon-padding"] = 0
        var layers: [[String: Any]] = [
            ["id": "route-lines", "type": "line", "source": "route",
             "filter": ["all", ["==", ["geometry-type"], "LineString"], ["!=", ["get", "direct"], true]],
             "layout": ["line-cap": "round", "line-join": "round"],
             "paint": ["line-color": ["get", "color"], "line-width": 3.4, "line-opacity": 0.92]],
            ["id": "route-direct-lines", "type": "line", "source": "route",
             "filter": ["all", ["==", ["geometry-type"], "LineString"], ["==", ["get", "direct"], true]],
             "layout": ["line-cap": "round", "line-join": "round"],
             "paint": ["line-color": ["get", "color"], "line-width": 2.2, "line-opacity": 0.72, "line-dasharray": [1.4, 1.1]]],
            // Direction anchors are data-derived points carrying local tangents.
            // Map-aligned rotation keeps west/south travel correct under both
            // rotation and pitch; overlap/ignore-placement keep arrows decorative
            // and out of the label collision budget.
            ["id": "route-direction-arrows", "type": "symbol", "source": "directions",
             "minzoom": 9.2,
             "layout": directionLayout,
             "paint": ["icon-opacity": directionOpacity]],
            ["id": "route-points", "type": "circle", "source": "route",
             "filter": ["==", ["get", "kind"], "point"],
             "paint": ["circle-radius": 5, "circle-color": ["get", "color"], "circle-stroke-color": "#ffffff",
                       "circle-stroke-width": 1.5]],
            ["id": "route-point-labels", "type": "symbol", "source": "route",
             "filter": ["==", ["get", "kind"], "point"],
             "layout": ["text-field": ["get", "label"], "text-font": ["Noto Sans Regular"], "text-size": 10,
                        "text-offset": [0, -1.2], "text-allow-overlap": true],
             "paint": ["text-color": "#ffffff", "text-halo-color": "#20242a", "text-halo-width": 1]],
            // Underlay circle: mostly hidden behind the composited badge icon,
            // but keeps pins visible if badge image registration ever fails.
            ["id": "pin-points", "type": "circle", "source": "pins",
             "filter": ["==", ["get", "kind"], "pin"],
             "paint": ["circle-radius": 7, "circle-color": "#313438", "circle-stroke-color": "#ffffff",
                       "circle-stroke-width": 2.5]],
            ["id": "pin-labels", "type": "symbol", "source": "pins",
             "filter": ["all", ["==", ["get", "kind"], "pin"], ["!=", ["coalesce", ["get", "name"], ""], ""]],
             "layout": ["text-field": ["get", "name"], "text-font": ["Noto Sans Regular"],
                        "text-size": 10, "text-offset": [0, 1.15], "text-anchor": "top",
                        "text-max-width": 10, "text-optional": true],
             "paint": ["text-color": "#f0eadb", "text-halo-color": "#20242a",
                       "text-halo-width": 1.4, "text-halo-blur": 0.3, "text-opacity": 0.95]],
            ["id": "cursor-point", "type": "circle", "source": "pins",
             "filter": ["==", ["get", "kind"], "cursor"],
             "paint": ["circle-radius": 9, "circle-color": "#ffffff", "circle-stroke-color": "#20242a",
                       "circle-stroke-width": 2.5]]
        ]
        // One symbol layer per pin icon key, each with a *constant*
        // `icon-image`. Data-driven `["get", "icon"]` icon-image is unreliable
        // in MapLibre Native (the glyph silently never draws), so the icon
        // selection happens in the filter instead. The badge images are
        // composited UIImages (dark circle + white ring + emoji glyph)
        // registered by `TileMapView.registerPinIcons`.
        var iconLayers: [[String: Any]] = []
        for pin in pinIcons {
            iconLayers.append([
                "id": "pin-icons-\(pin.key)", "type": "symbol", "source": "pins",
                "filter": ["all", ["==", ["get", "kind"], "pin"], ["==", ["get", "icon"], pin.key]],
                "layout": ["icon-image": "pin-badge-\(pin.key)", "icon-allow-overlap": true,
                           "icon-size": 1.0]
            ])
        }
        for marker in routeStartMarkers {
            iconLayers.append([
                "id": marker.key, "type": "symbol", "source": "pins",
                "filter": ["==", ["get", "kind"], marker.key],
                "layout": ["icon-image": "route-start-diamond", "icon-size": marker.scale,
                           "icon-allow-overlap": true, "icon-ignore-placement": true,
                           "icon-rotation-alignment": "viewport", "icon-pitch-alignment": "viewport"]
            ])
        }
        // Insert the badge layers after the pin underlay circle but before the
        // pin name labels so labels draw on top.
        if let labelIndex = layers.firstIndex(where: { ($0["id"] as? String) == "pin-labels" }) {
            layers.insert(contentsOf: iconLayers, at: labelIndex)
        } else {
            layers.append(contentsOf: iconLayers)
        }
        return layers
    }
}

private final class MarkerPanDelegate: NSObject, UIGestureRecognizerDelegate {
    var canBegin: ((CGPoint) -> Bool)?
    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool { canBegin?(gesture.location(in: gesture.view)) ?? false }
}

/// Explicit camera pitch policy for the native vector surface. Create passes
/// `.flat` at integration time; Navigate keeps the unrestricted default.
enum TileMapPitchPolicy: Equatable {
    case unrestricted
    case flat
}

final class TileMapView: MLNMapView, MLNMapViewDelegate, MapViewportCommands {
    fileprivate var regionalCartography: TileMapCartography?
    var regionBounds: (west: Double, south: Double, east: Double, north: Double)?
    private var didFitRegion = false
    private var routeSegments: [CanvasRouteSegment] = []
    private var routePins: [CanvasMapPin] = []
    private var explorerOverlay: RouteExplorerRenderModel = .empty
    var selectedPointCoordinate: [Double]? = nil
    var selectedPinCoordinate: [Double]? = nil
    private var selectionLayers: [CAShapeLayer] = []
    private var cursorCoordinate: [Double]?
    private var lastOverlayData: Data?
    private var lastDirectionData: Data?
    private var lastExplorerRouteData: Data?
    private var lastExplorerBadgeData: Data?
    private var onMapTap: (([Double]) -> Void)?
    var onMarkerTap: (([Double]) -> Void)?
    var onMarkerMove: (([Double], [Double]) -> Void)?
    var onCenterChanged: (([Double]) -> Void)?
    var onExplorerTap: ((RouteExplorerTap) -> Void)?
    /// Native tile zoom floor/ceiling for the loaded archive. Clamping below
    /// the archive's minzoom prevents a blank map when the fitted camera lands
    /// outside the zoom range that actually contains tiles.
    var minZoomLevel: Double = 0 {
        didSet { minimumZoomLevel = minZoomLevel }
    }
    var maxZoomLevel: Double = 22 {
        didSet { maximumZoomLevel = max(maxZoomLevel, 16) }
    }
    /// `.unrestricted` preserves the SDK/default Navigate behavior. `.flat`
    /// disables only the pitch gesture and clamps programmatic camera fits;
    /// pan, pinch, rotation and tap recognizers are deliberately untouched.
    var pitchPolicy: TileMapPitchPolicy = .unrestricted {
        didSet { applyPitchPolicy() }
    }
    #if DEBUG
    var debugABCamera: DebugVisualizationSnapshot.Camera?
    #endif
    /// Presentation-only unit for elevation labels. The style is built in this
    /// unit; updates mutate only the three text expressions below in place.
    var elevationUnit: DisplayElevationUnit = .feet {
        didSet { applyElevationUnit() }
    }
    private let markerPanDelegate = MarkerPanDelegate()
    private var markerStart: [Double]?
    private var editingDoubleTap: UITapGestureRecognizer!
    private var markerTap: UITapGestureRecognizer!
    private var markerPan: UIPanGestureRecognizer!

    private func nearestMarker(_ location: CGPoint) -> [Double]? {
        let all = routeSegments.flatMap(\.pointCoordinates) + routePins.map(\.coordinates)
        return all.filter { $0.count == 2 }.min { a, b in
            let p = convert(CLLocationCoordinate2D(latitude: a[1], longitude: a[0]), toPointTo: self)
            let q = convert(CLLocationCoordinate2D(latitude: b[1], longitude: b[0]), toPointTo: self)
            return hypot(p.x-location.x, p.y-location.y) < hypot(q.x-location.x, q.y-location.y)
        }.flatMap { c in
            let p = convert(CLLocationCoordinate2D(latitude: c[1], longitude: c[0]), toPointTo: self)
            return hypot(p.x-location.x, p.y-location.y) <= 30 ? c : nil
        }
    }
    private var onChange: ((MapReadout, ViewportState) -> Void)?
    private var needsOverlay = false
    private var lastPublish = Date.distantPast
    private var labelsVisible = true
    private var contoursVisible = false
    private var mapLayerGroups: [String: Bool] = [:]
    /// Restore closures for every paint/zoom property a theme overrode, in
    /// application order. Replaying them returns the style to the authored
    /// pack cartography, so Classic never depends on re-deriving originals.
    private var themeRestores: [() -> Void] = []
    /// Paint-only QA theme preview. Never used as overlay, pack or feature
    /// identity; `.classic` is a no-op and leaves diagnostics unchanged.
    var mapTheme: MapTheme = .classic {
        didSet { if oldValue != mapTheme { applyMapTheme() } }
    }

    private static func themeColor(_ hex: String?) -> UIColor? {
        guard var digits = hex else { return nil }
        if digits.hasPrefix("rgba(") && digits.hasSuffix(")") {
            let parts = digits.dropFirst(5).dropLast().split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            guard parts.count == 4 else { return nil }
            var components = [Double]()
            for part in parts {
                guard let value = Double(part), value.isFinite else { return nil }
                components.append(value)
            }
            guard components[0...2].allSatisfy({ (0...255).contains($0) }),
                  (0...1).contains(components[3]) else { return nil }
            return UIColor(red: CGFloat(components[0]) / 255, green: CGFloat(components[1]) / 255,
                           blue: CGFloat(components[2]) / 255, alpha: CGFloat(components[3]))
        }
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        return UIColor(red: CGFloat((value >> 16) & 0xff) / 255,
                       green: CGFloat((value >> 8) & 0xff) / 255,
                       blue: CGFloat(value & 0xff) / 255, alpha: 1)
    }

    /// Records the original expression before overwriting, so restoring never
    /// has to reconstruct zoom ramps or data-driven paint by hand.
    private func paintExpression<Layer: MLNStyleLayer>(_ layer: Layer, _ property: ReferenceWritableKeyPath<Layer, NSExpression?>, _ expression: NSExpression) {
        let original = layer[keyPath: property]
        themeRestores.append { layer[keyPath: property] = original }
        layer[keyPath: property] = expression
    }

    private func paint<Layer: MLNStyleLayer>(_ layer: Layer, _ property: ReferenceWritableKeyPath<Layer, NSExpression?>, _ value: Any?) {
        guard let value else { return }
        paintExpression(layer, property, NSExpression(forConstantValue: value))
    }

    private func shiftMinimumZoom(_ layer: MLNStyleLayer, by delta: Double) {
        let original = layer.minimumZoomLevel
        themeRestores.append { layer.minimumZoomLevel = original }
        layer.minimumZoomLevel = Float(max(0, Double(original) - delta))
    }

    private func shiftMaximumZoom(_ layer: MLNStyleLayer, by delta: Double) {
        let original = layer.maximumZoomLevel
        themeRestores.append { layer.maximumZoomLevel = original }
        layer.maximumZoomLevel = Float(max(0, Double(original) - delta))
    }

    private func setMinimumZoom(_ layer: MLNStyleLayer, to zoom: Double) {
        let original = layer.minimumZoomLevel
        themeRestores.append { layer.minimumZoomLevel = original }
        layer.minimumZoomLevel = Float(zoom)
    }

    /// Baseline local/service/minor street hierarchy: smaller roads fade in
    /// gradually instead of dominating close-in views. Applies in every theme
    /// including Classic; casings run the same ramp at half strength.
    private static let baselineRoadOpacityRamps: [String: [Double]] = [
        "road-local": [10, 0.02, 12, 0.25, 14, 0.50, 16, 0.72],
        "road-service": [10, 0, 12, 0.12, 14, 0.35, 16, 0.60],
        "road-minor": [9, 0.12, 11, 0.32, 12, 0.60, 14, 0.82]
    ]

    private static func opacityRamp(_ stops: [Double], scale: Double) -> NSExpression {
        var object: [Any] = ["interpolate", ["linear"], ["zoom"]]
        for index in stride(from: 0, to: stops.count, by: 2) {
            object.append(stops[index])
            object.append(stops[index + 1] * scale)
        }
        return NSExpression(mglJSONObject: object)
    }

    /// Pro label families and how far their appearance shifts earlier. The
    /// tiers mirror the cartography's own hierarchy: trailhead scanning first,
    /// then facility/detail labels, then the dense place-label floor.
    private static func proLabelShift(_ id: String) -> Double? {
        if id == "trail-labels-overview" { return 0.75 }
        if id.hasPrefix("trail-labels")
            || (id.hasPrefix("transport-labels-") && id.hasSuffix("-trails"))
            || id.hasPrefix("water-line-labels")
            || id.hasPrefix("water-area-labels-minor")
            || id == "water-area-labels-glacier-detail"
            || id.hasPrefix("poi-icons-")
            || id == "place-labels-services" { return 0.5 }
        if id.hasPrefix("water-area-labels")
            || id.hasPrefix("town-range-labels")
            || (id.hasPrefix("place-labels-") && !id.hasPrefix("place-labels-peaks")
                && id != "place-labels-pack-overview") { return 0.25 }
        return nil
    }

    /// Shifts every zoom stop of a linear zoom-interpolation earlier, so an
    /// authored fade ramp keeps its shape relative to the shifted appearance
    /// zoom. Returns nil for anything that is not exactly that shape ? the
    /// authored expression is then left in place rather than approximated.
    private static func shiftedZoomOpacity(_ expression: NSExpression?, by delta: Double) -> NSExpression? {
        guard var json = expression?.mgl_jsonExpressionObject as? [Any],
              json.count >= 7, (json.count - 3) % 2 == 0,
              (json[0] as? String) == "interpolate",
              let input = json[2] as? [String], input == ["zoom"] else { return nil }
        for i in stride(from: 3, to: json.count, by: 2) {
            guard let zoom = json[i] as? Double, zoom >= delta else { return nil }
            json[i] = zoom - delta
        }
        return NSExpression(mglJSONObject: json)
    }

    /// Icon-only peak artwork carries an empty constant text field; visible-text
    /// layers either use a non-empty constant or a feature-driven expression.
    private func hasVisibleText(_ symbol: MLNSymbolStyleLayer) -> Bool {
        guard let text = symbol.text else { return false }
        if text.expressionType == .constantValue, (text.constantValue as? String) == "" { return false }
        return true
    }

    /// In-place paint-only retheme of the authored cartography allowlist,
    /// layered over the baseline street hierarchy: background/footprint, water
    /// and vegetation fills, road/path/contour lines normalized by stripping
    /// `-casing` (cores take ink, Pro casings take the paper halo tone),
    /// hillshade tones, and label ink/halo on the scoped symbol families.
    /// Route, explorer, GPS, pin and cursor layers are never matched here.
    private func applyMapTheme() {
        for restore in themeRestores { restore() }
        themeRestores.removeAll()
        guard let style else { return }
        // Restoring replays authored paint before these writes, so switching
        // themes never accumulates ramp state.
        for layer in style.layers {
            guard let line = layer as? MLNLineStyleLayer else { continue }
            let id = layer.identifier
            let casing = id.hasSuffix("-casing")
            let base = casing ? String(id.dropLast("-casing".count)) : id
            if let stops = Self.baselineRoadOpacityRamps[base] {
                paintExpression(line, \.lineOpacity, Self.opacityRamp(stops, scale: casing ? 0.5 : 1))
            }
        }
        guard let palette = mapTheme.palette else { return }
        for layer in style.layers {
            let id = layer.identifier
            let casing = id.hasSuffix("-casing")
            let base = casing ? String(id.dropLast("-casing".count)) : id
            let roadCore = (base.hasPrefix("road-") && !base.hasPrefix("road-labels")) || base == "transportation-roads"
            let trackCore = base.hasPrefix("path-track")
            let trailCore = base.hasPrefix("path-solid") || base.hasPrefix("path-walk") || base == "transportation-trails"
            if let background = layer as? MLNBackgroundStyleLayer {
                if id == "background", let color = Self.themeColor(palette.ground) {
                    paint(background, \.backgroundColor, color)
                }
            } else if let fill = layer as? MLNFillStyleLayer {
                if id == "offline-footprint-mask", let color = Self.themeColor(palette.ground) {
                    paint(fill, \.fillColor, color)
                } else if id.hasPrefix("water-fill"), let color = Self.themeColor(palette.water) {
                    paint(fill, \.fillColor, color)
                } else if id == "landcover-vegetation-fill", let color = Self.themeColor(palette.forest) {
                    paint(fill, \.fillColor, color)
                }
            } else if let line = layer as? MLNLineStyleLayer {
                if casing {
                    // Pro replaces the dark authored casing with the paper halo
                    // tone so roads and paths read as inked lines, not outlined.
                    if palette.proDetail, roadCore || trackCore || trailCore, let color = Self.themeColor(palette.halo) {
                        paint(line, \.lineColor, color)
                    }
                    continue
                }
                if base.hasPrefix("contour-"), let color = Self.themeColor(palette.contour) {
                    paint(line, \.lineColor, color)
                }
                if palette.indexContours && id == "contour-lines-index" {
                    // Numbered index contours fade in with zoom so the shape
                    // shows before the heights crowd mid-zooms.
                    paintExpression(line, \.lineOpacity, Self.opacityRamp([9.5, 0, 10.5, 0.32, 12, 0.55, 14, 0.64], scale: 1))
                    setMinimumZoom(line, to: 9.5)
                }
                if roadCore {
                    // Pro separates local access roads from highways: local,
                    // service and minor cores use a muted warm gray while
                    // highway cores keep the palette road tone.
                    let proLocal = palette.proDetail &&
                        (base == "road-local" || base == "road-service" || base == "road-minor")
                    if let color = proLocal ? Self.themeColor("#89847a") : Self.themeColor(palette.road) {
                        paint(line, \.lineColor, color)
                    }
                } else if trackCore {
                    if let color = Self.themeColor(palette.track) { paint(line, \.lineColor, color) }
                    paint(line, \.lineDashPattern, [3.0, 1.6])
                } else if trailCore {
                    if let color = Self.themeColor(palette.trail) { paint(line, \.lineColor, color) }
                    // Hiking trails use the lab short dash; paved solid paths
                    // stay solid so surface quality remains visible.
                    if base.hasPrefix("path-walk") || base == "transportation-trails" {
                        paint(line, \.lineDashPattern, [1.35, 1.25])
                    }
                }
            } else if let symbol = layer as? MLNSymbolStyleLayer {
                // Icon-only artwork (peak markers, facility icons) keeps the
                // authored native/cartography images untouched.
                guard hasVisibleText(symbol) else { continue }
                if palette.indexContours && id == "contour-labels-index" {
                    setMinimumZoom(symbol, to: 10)
                    paintExpression(symbol, \.textOpacity, Self.opacityRamp([10, 0, 11.5, 0.65, 13, 0.8], scale: 1))
                }
                let halo = Self.themeColor(palette.halo)
                func ink(_ color: UIColor?) {
                    guard let color else { return }
                    paint(symbol, \.textColor, color)
                    if let halo { paint(symbol, \.textHaloColor, halo) }
                }
                if id.hasPrefix("water-area-labels") || id.hasPrefix("water-line-labels") {
                    ink(Self.themeColor(palette.hydroInk))
                } else if id.hasPrefix("trail-labels") {
                    ink(Self.themeColor(palette.trailInk))
                } else if id == "poi-icons-campsite" {
                    ink(Self.themeColor(palette.campInk))
                } else if (id.hasPrefix("place-labels") && id != "place-labels-services")
                            || id.hasPrefix("town-range-labels") || id.hasPrefix("peak-") {
                    ink(Self.themeColor(palette.ink))
                }
            } else if let hillshade = layer as? MLNHillshadeStyleLayer {
                if let color = Self.themeColor(palette.highlight) { paint(hillshade, \.hillshadeHighlightColor, color) }
                if let color = Self.themeColor(palette.shadow) { paint(hillshade, \.hillshadeShadowColor, color) }
                if let color = Self.themeColor(palette.accent) { paint(hillshade, \.hillshadeAccentColor, color) }
                if let relief = palette.relief { paint(hillshade, \.hillshadeExaggeration, relief) }
            }
        }
        if palette.proDetail {
            // Pro detail surfaces the already-shipped label families a little
            // earlier: minimum zooms and zoom-anchored fade ramps shift
            // together, so earlier labels fade in relative to their new
            // appearance zoom instead of popping in fully formed. Ramps that
            // are not plain linear zoom interpolations keep their authored
            // shape rather than being approximated.
            for layer in style.layers {
                let id = layer.identifier
                if id == "peak-symbols" {
                    // Peak icons arrive ahead of their authored zoom with a
                    // short fade. The named peak layer keeps its later
                    // authored appearance; no ranked filter or icon artwork
                    // changes.
                    setMinimumZoom(layer, to: 8.3)
                    if let symbol = layer as? MLNSymbolStyleLayer {
                        paintExpression(symbol, \.iconOpacity,
                            Self.opacityRamp([8.3, 0, 9.2, 0.96], scale: 1))
                    }
                    continue
                }
                guard let symbol = layer as? MLNSymbolStyleLayer,
                      let delta = Self.proLabelShift(id) else { continue }
                let oldMin = symbol.minimumZoomLevel
                let oldMax = symbol.maximumZoomLevel
                shiftMinimumZoom(symbol, by: delta)
                // Bounded zoom ranges shift their ceiling too; open-ended
                // layers stay open-ended.
                if oldMax > oldMin && oldMax < 24 {
                    shiftMaximumZoom(symbol, by: delta)
                }
                if let shifted = Self.shiftedZoomOpacity(symbol.textOpacity, by: delta) {
                    paintExpression(symbol, \.textOpacity, shifted)
                }
                if id.hasPrefix("poi-icons-"),
                   let shifted = Self.shiftedZoomOpacity(symbol.iconOpacity, by: delta) {
                    paintExpression(symbol, \.iconOpacity, shifted)
                }
            }
        }
    }
#if DEBUG
    private let qaProbeEnabled = ProcessInfo.processInfo.arguments.contains("-qa-map-probe")
    private var qaCameraMoving = false
    private var qaFullyRendered = false
    private var qaLastStatus: String?
    private var qaProbeView: UIView?
#endif

    convenience init(styleJSON: String, pitchPolicy: TileMapPitchPolicy = .unrestricted,
                     elevationUnit: DisplayElevationUnit = .feet) {
        self.init(frame: .zero, styleJSON: styleJSON)
        self.pitchPolicy = pitchPolicy
        self.elevationUnit = elevationUnit
        applyPitchPolicy()
    }

    override init(frame: CGRect, styleJSON: String) {
        super.init(frame: frame, styleJSON: styleJSON)
        delegate = self
#if DEBUG
        if qaProbeEnabled {
            // MapLibre owns and periodically rewrites the map view's accessibility
            // value (for example "Zoom 15x"). Keep the machine-readable probe on a
            // separate window-level view so test synchronization cannot race that.
            // In QA mode the map canvas itself is not exposed as a container leaf;
            // otherwise UIKit could suppress the probe from the accessibility tree.
            isAccessibilityElement = false
            let probe = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
            probe.isUserInteractionEnabled = false
            probe.isAccessibilityElement = true
            probe.accessibilityIdentifier = "qa.mapProbe"
            probe.accessibilityLabel = "QA map status"
            probe.accessibilityValue = "pending"
            probe.backgroundColor = .clear
            qaProbeView = probe
            qaLastStatus = "pending"
        }
#endif
        showsCompassView = false
        hideOrnaments()
        showsUserLocation = true
        userTrackingMode = .none
        let defaults = gestureRecognizers ?? []
        NSLog("TrailMap initial map gestures: %@", String(describing: defaults))
        editingDoubleTap = UITapGestureRecognizer(target: self, action: #selector(handleMapTap(_:)))
        editingDoubleTap.numberOfTapsRequired = 2
        editingDoubleTap.cancelsTouchesInView = true
        editingDoubleTap.isEnabled = false
        addGestureRecognizer(editingDoubleTap)
        markerTap = UITapGestureRecognizer(target: self, action: #selector(handleMarkerTap(_:)))
        markerTap.require(toFail: editingDoubleTap)
        addGestureRecognizer(markerTap)
        markerPan = UIPanGestureRecognizer(target: self, action: #selector(handleMarkerPan(_:)))
        markerPan.maximumNumberOfTouches = 1
        markerPanDelegate.canBegin = { [weak self] point in self?.onMarkerMove != nil && self?.nearestMarker(point) != nil }
        markerPan.delegate = markerPanDelegate
        addGestureRecognizer(markerPan)
        for recognizer in defaults {
            if let tap = recognizer as? UITapGestureRecognizer, tap.numberOfTapsRequired == 2 { tap.require(toFail: editingDoubleTap) }
            if recognizer is UIPanGestureRecognizer { recognizer.require(toFail: markerPan) }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func applyPitchPolicy() {
        let flat = pitchPolicy == .flat
        isPitchEnabled = !flat
        minimumPitch = 0
        maximumPitch = flat ? 0 : 60
        enforceFlatCamera(animated: false)
    }

    private func applyElevationUnit() {
        guard let style else { return }
        let fields: [(identifier: String, expression: [Any])] = [
            ("peak-symbols-elevation", TileMapStyle.regionalPeakElevationField(unit: elevationUnit)),
            ("contour-labels-index", TileMapStyle.contourElevationField(unit: elevationUnit)),
            ("place-labels-peaks-ele", TileMapStyle.tahoePeakElevationField(unit: elevationUnit))
        ]
        for (identifier, expression) in fields {
            guard let layer = style.layer(withIdentifier: identifier) as? MLNSymbolStyleLayer else { continue }
            layer.text = NSExpression(mglJSONObject: expression)
        }
    }

    private func cameraEnforcingPitchPolicy(_ camera: MLNMapCamera) -> MLNMapCamera {
        guard pitchPolicy == .flat, camera.pitch != 0,
              let flattened = camera.copy() as? MLNMapCamera else { return camera }
        flattened.pitch = 0
        return flattened
    }

    private func enforceFlatCamera(animated: Bool) {
        guard pitchPolicy == .flat, camera.pitch != 0 else { return }
        setCamera(cameraEnforcingPitchPolicy(camera), animated: animated)
    }

#if DEBUG
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard qaProbeEnabled, let probe = qaProbeView else { return }
        probe.removeFromSuperview()
        if let window {
            // A window-level sibling remains visible to XCUITest even though
            // MapLibre treats the map canvas as an accessibility container.
            window.addSubview(probe)
            probe.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
        }
    }
#endif

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let result = super.hitTest(point, with: event)
        if event?.type == .touches { NSLog("TrailMap hit map at %@ => %@", String(describing: point), String(describing: result)) }
        return result
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        hideOrnaments()
        if regionBounds != nil, bounds.width > 0, bounds.height > 0 { fitRegionIfNeeded() }
        disableDoubleTapZoom(in: self)
        updateSelectionCircle()
    }

    private func hideOrnaments() {
        showsLogoView = false
        showsAttributionButton = false
        logoView.isHidden = true
        attributionButton.isHidden = true
    }

    private func disableDoubleTapZoom(in view: UIView) {
        for case let tap as UITapGestureRecognizer in view.gestureRecognizers ?? [] {
            guard tap !== editingDoubleTap, tap !== markerTap, tap.numberOfTapsRequired == 2, tap.numberOfTouchesRequired == 1 else { continue }
            if onMapTap != nil && tap.isEnabled { tap.isEnabled = false }
        }
        for child in view.subviews { disableDoubleTapZoom(in: child) }
    }

    func setOverlay(routeSegments: [CanvasRouteSegment], pins: [CanvasMapPin], cursor: [Double]? = nil, onMapTap: (([Double]) -> Void)?, onChange: ((MapReadout, ViewportState) -> Void)?) {
        self.routeSegments = routeSegments
        self.routePins = pins
        self.cursorCoordinate = cursor
        self.onMapTap = onMapTap
        let editingEnabled = onMapTap != nil
        if editingDoubleTap.isEnabled != editingEnabled { editingDoubleTap.isEnabled = editingEnabled }
        if editingEnabled { disableDoubleTapZoom(in: self) }
        self.onChange = onChange
        applyOverlay()
    }

    func setExplorerOverlay(_ overlay: RouteExplorerRenderModel, onTap: ((RouteExplorerTap) -> Void)?) {
        onExplorerTap = onTap
        guard explorerOverlay != overlay else { return }
        explorerOverlay = overlay
        applyExplorerOverlay()
        if routeSegments.isEmpty, let style {
            applyDirectionOverlay(on: style)
        }
    }

    func setSelection(point: [Double]?, pin: [Double]?) {
        selectedPointCoordinate = point
        selectedPinCoordinate = pin
        updateSelectionCircle()
        // Selected markers are no-arrow zones even when they are not part of
        // the immutable route control-point input.
        applyOverlay()
    }

    private func updateSelectionCircle() {
        guard let coordinate = selectedPointCoordinate ?? selectedPinCoordinate,
              coordinate.count == 2,
              coordinate[0].isFinite, coordinate[1].isFinite else {
            selectionLayers.forEach { $0.removeFromSuperlayer() }
            selectionLayers.removeAll()
            return
        }
        if selectionLayers.isEmpty {
            // Rounded-rectangle selection marker: a dark outline ring behind an
            // orange accent ring so it reads over any basemap.
            let outline = CAShapeLayer()
            outline.fillColor = UIColor.clear.cgColor
            outline.strokeColor = UIColor(red: 28/255, green: 33/255, blue: 38/255, alpha: 0.9).cgColor
            outline.lineWidth = 5
            let ring = CAShapeLayer()
            ring.fillColor = UIColor.clear.cgColor
            ring.strokeColor = UIColor(red: 206/255, green: 95/255, blue: 50/255, alpha: 1).cgColor
            ring.lineWidth = 2.5
            for layer in [outline, ring] {
                layer.isOpaque = false
                layer.zPosition = 999
                self.layer.addSublayer(layer)
                selectionLayers.append(layer)
            }
        }
        for layer in selectionLayers {
            layer.frame = bounds
            layer.contentsScale = traitCollection.displayScale
        }
        let point = convert(CLLocationCoordinate2D(latitude: coordinate[1], longitude: coordinate[0]), toPointTo: self)
        let half: CGFloat = 15
        let rect = CGRect(x: point.x - half, y: point.y - half, width: half * 2, height: half * 2)
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 7).cgPath
        selectionLayers.first?.path = path
        selectionLayers.last?.path = path
    }

    /// Composites the web-matching pin badge: a fully round 30px dark circle
    /// (#313438) with a 2px white border and the pin's emoji glyph centered
    /// (16px glyph, matching `web/app.js` pinIcons + `.hiking-pin`).
    private static func pinBadgeImage(emoji: String) -> UIImage? {
        let diameter: CGFloat = 30
        let ringWidth: CGFloat = 2
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3 // crisp badge on retina; style units stay 30pt
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: diameter, height: diameter), format: format)
        return renderer.image { _ in
            let circle = CGRect(x: ringWidth / 2, y: ringWidth / 2,
                                width: diameter - ringWidth, height: diameter - ringWidth)
            let path = UIBezierPath(ovalIn: circle)
            UIColor(red: 49/255, green: 52/255, blue: 56/255, alpha: 1).setFill()
            path.fill()
            UIColor.white.setStroke()
            path.lineWidth = ringWidth
            path.stroke()
            let glyph = emoji as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 16),
                .foregroundColor: UIColor.white // tints text glyphs (●); color emoji ignore it
            ]
            let size = glyph.size(withAttributes: attributes)
            glyph.draw(at: CGPoint(x: (diameter - size.width) / 2,
                                   y: (diameter - size.height) / 2),
                       withAttributes: attributes)
        }
    }

    private static func explorerStartBadgeImage() -> UIImage? {
        let diameter: CGFloat = 24
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: diameter, height: diameter), format: format).image { renderer in
            let context = renderer.cgContext
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 7, y: 16.5))
            path.addLine(to: CGPoint(x: 10.3, y: 11.8))
            path.addLine(to: CGPoint(x: 13.7, y: 13.7))
            path.addLine(to: CGPoint(x: 17, y: 8.3))
            context.addPath(path)
            context.setStrokeColor(UIColor(red: 242/255, green: 242/255, blue: 239/255, alpha: 0.98).cgColor)
            context.setLineWidth(2.0)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.strokePath()
        }
    }

    /// Register (or re-register) the pin badge images on a loaded style.
    /// Called both when the style finishes loading and whenever the overlay
    /// is applied, so icons survive style reloads and late pin creation.
    private static func registerPinIcons(on style: MLNStyle) {
        for pin in TileMapStyle.pinIcons {
            guard let badge = pinBadgeImage(emoji: pin.emoji) else { continue }
            style.setImage(badge, forName: "pin-badge-\(pin.key)")
        }
        if let explorerBadge = explorerStartBadgeImage() {
            style.setImage(explorerBadge, forName: "explorer-start-badge")
        }
    }

    /// Centered 16-point diamond, also drawn at 75% for explorer previews.
    private static func routeStartDiamondImage() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16), format: format).image { renderer in
            let context = renderer.cgContext
            context.move(to: CGPoint(x: 8, y: 1.25))
            context.addLine(to: CGPoint(x: 14.75, y: 8))
            context.addLine(to: CGPoint(x: 8, y: 14.75))
            context.addLine(to: CGPoint(x: 1.25, y: 8))
            context.closePath()
            context.setFillColor(UIColor(red: 242/255, green: 181/255, blue: 65/255, alpha: 1).cgColor)
            context.setStrokeColor(UIColor(red: 56/255, green: 40/255, blue: 25/255, alpha: 1).cgColor)
            context.setLineWidth(2)
            context.setLineJoin(.round)
            context.drawPath(using: .fillStroke)
        }
    }

    /// A contrast-outlined upward chevron. Direction point anchors rotate this
    /// image with their local tangent bearing, avoiding engine-dependent line
    /// symbol ordering differences for forward/reverse travel.
    private static func directionChevronImage() -> UIImage? {
        let size = CGSize(width: 24, height: 24)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 5, y: 16))
            path.addLine(to: CGPoint(x: 12, y: 9))
            path.addLine(to: CGPoint(x: 19, y: 16))
            context.addPath(path)
            context.setStrokeColor(UIColor(red: 27/255, green: 32/255, blue: 37/255, alpha: 0.96).cgColor)
            context.setLineWidth(5)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.drawPath(using: .stroke)
            context.addPath(path)
            context.setStrokeColor(UIColor(red: 247/255, green: 247/255, blue: 242/255, alpha: 0.97).cgColor)
            context.setLineWidth(3)
            context.drawPath(using: .stroke)
        }
    }

    private static func registerDirectionChevron(on style: MLNStyle) {
        guard let image = directionChevronImage() else { return }
        style.setImage(image, forName: "route-direction-chevron")
    }

    private static func registerCartographyImages(on style: MLNStyle) {
        if style.layer(withIdentifier: "landcover-vegetation-fill") != nil {
            for (kind, seed, count) in [("forest", UInt32(90210), 42), ("scrub", 4175, 34), ("meadow", 12637, 30)] {
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1 // The 64px sprite repeats every 64 style units.
                let image = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64), format: format).image { renderer in
                    let ctx = renderer.cgContext
                    ctx.setLineCap(.round)
                    var state = seed
                    func random() -> CGFloat {
                        state = 1664525 &* state &+ 1013904223
                        return CGFloat(state) / 4294967296
                    }
                    for _ in 0..<count {
                        let x = 4 + random() * 56, y = 4 + random() * 56
                        let dark = random() < (kind == "forest" ? 0.42 : 0.3)
                        ctx.setStrokeColor((dark ? UIColor(red: 0.07, green: 0.11, blue: 0.08, alpha: 0.42)
                                                 : UIColor(red: 0.55, green: 0.62, blue: 0.40, alpha: 0.50)).cgColor)
                        ctx.setLineWidth(kind == "meadow" ? 0.85 + random() * 0.45 : 0.95 + random() * 0.55)
                        let length = kind == "forest" ? 2 + random() * 3.2
                            : kind == "scrub" ? 1.2 + random() * 2.1 : 2.6 + random() * 3.4
                        let angle = kind == "meadow" ? -0.65 + random() * 1.3 : random() * 2 * .pi
                        func stroke(_ angle: CGFloat, _ length: CGFloat) {
                            ctx.move(to: CGPoint(x: x, y: y))
                            ctx.addLine(to: CGPoint(x: x + cos(angle) * length, y: y + sin(angle) * length))
                            ctx.strokePath()
                        }
                        stroke(angle, length)
                        if kind == "forest" && random() < 0.34 { stroke(angle + 1.9, length * 0.55) }
                    }
                }
                style.setImage(image, forName: "pattern-vegetation-\(kind)")
            }
        }
        // Register the complete cartography image set for the regional style,
        // not only when one particular zoom-band layer exists. Ranked regions
        // replace the low-zoom `peak-symbols` handoff with `peak-ranked-*`, but
        // their ranked and elevation symbols still use the same images.
        guard style.layer(withIdentifier: "landcover-vegetation-fill") != nil else { return }
        let icons = ["peak", "trailhead", "campsite", "parking", "viewpoint", "waterfall", "spring",
                     "drinking-water", "toilets", "picnic", "information", "shelter",
                     "shield-interstate", "shield-us", "shield-state"]
        for icon in icons { style.setImage(cartographyIcon(icon), forName: "cartography-icon-\(icon)") }
    }

    private static func cartographyIcon(_ icon: String) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24), format: format).image { renderer in
            let ctx = renderer.cgContext
            let ink = UIColor(red: 0.125, green: 0.137, blue: 0.153, alpha: 1).cgColor
            let ivory = UIColor(red: 0.96, green: 0.94, blue: 0.89, alpha: 1).cgColor
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            ctx.setFillColor(ivory)
            func path(_ points: [(CGFloat, CGFloat)], filled: Bool = false, onFill: Bool = false) {
                let path = CGMutablePath()
                for (index, (x, y)) in points.enumerated() {
                    let p = CGPoint(x: x, y: y)
                    if index == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                ctx.setStrokeColor(ink)
                if filled {
                    path.closeSubpath()
                    ctx.setLineWidth(1.85)
                    ctx.addPath(path)
                    ctx.drawPath(using: .fillStroke)
                } else {
                    ctx.setLineWidth(onFill ? 1.5 : 3.6)
                    ctx.addPath(path)
                    ctx.strokePath()
                    if !onFill {
                        ctx.setStrokeColor(ivory)
                        ctx.setLineWidth(1.55)
                        ctx.addPath(path)
                        ctx.strokePath()
                    }
                }
            }
            func badge() {
                ctx.setStrokeColor(ink)
                ctx.setLineWidth(1.85)
                ctx.addPath(CGPath(roundedRect: CGRect(x: 5, y: 4, width: 14, height: 16),
                                   cornerWidth: 3, cornerHeight: 3, transform: nil))
                ctx.drawPath(using: .fillStroke)
            }
            switch icon {
            case "shield-us":
                let shield = CGMutablePath()
                shield.move(to: CGPoint(x: 1.4, y: 6.5))
                shield.addLine(to: CGPoint(x: 4, y: 3.4))
                shield.addQuadCurve(to: CGPoint(x: 12, y: 3.4), control: CGPoint(x: 8, y: 5.9))
                shield.addQuadCurve(to: CGPoint(x: 20, y: 3.4), control: CGPoint(x: 16, y: 5.9))
                shield.addLine(to: CGPoint(x: 22.6, y: 6.5))
                shield.addCurve(to: CGPoint(x: 16.3, y: 19.9), control1: CGPoint(x: 18.4, y: 11.5),
                                control2: CGPoint(x: 27.2, y: 17.8))
                shield.addQuadCurve(to: CGPoint(x: 12, y: 22.5), control: CGPoint(x: 13.6, y: 20.5))
                shield.addQuadCurve(to: CGPoint(x: 7.7, y: 19.9), control: CGPoint(x: 10.4, y: 20.5))
                shield.addCurve(to: CGPoint(x: 1.4, y: 6.5), control1: CGPoint(x: -3.2, y: 17.8),
                                control2: CGPoint(x: 5.6, y: 11.5))
                shield.closeSubpath()
                ctx.setFillColor(UIColor.white.cgColor)
                ctx.setStrokeColor(ink)
                ctx.setLineWidth(1.4)
                ctx.addPath(shield)
                ctx.drawPath(using: .fillStroke)
            case "shield-interstate":
                let shield = CGMutablePath()
                shield.move(to: CGPoint(x: 1.4, y: 4.2))
                shield.addLine(to: CGPoint(x: 4.7, y: 2.5))
                shield.addQuadCurve(to: CGPoint(x: 12, y: 2.5), control: CGPoint(x: 8.3, y: 4.3))
                shield.addQuadCurve(to: CGPoint(x: 19.3, y: 2.5), control: CGPoint(x: 15.7, y: 4.3))
                shield.addLine(to: CGPoint(x: 22.6, y: 4.2))
                shield.addCurve(to: CGPoint(x: 12, y: 22.3), control1: CGPoint(x: 22.6, y: 14),
                                control2: CGPoint(x: 19.3, y: 19.6))
                shield.addCurve(to: CGPoint(x: 1.4, y: 4.2), control1: CGPoint(x: 4.7, y: 19.6),
                                control2: CGPoint(x: 1.4, y: 14))
                shield.closeSubpath()
                ctx.setFillColor(UIColor(red: 22/255, green: 67/255, blue: 130/255, alpha: 1).cgColor)
                ctx.addPath(shield)
                ctx.fillPath()
                ctx.saveGState()
                ctx.addPath(shield)
                ctx.clip()
                ctx.setFillColor(UIColor(red: 184/255, green: 37/255, blue: 56/255, alpha: 1).cgColor)
                ctx.fill(CGRect(x: 0, y: 0, width: 24, height: 8.9))
                ctx.setStrokeColor(UIColor.white.cgColor)
                ctx.setLineWidth(1.2)
                ctx.move(to: CGPoint(x: 0, y: 8.9))
                ctx.addLine(to: CGPoint(x: 24, y: 8.9))
                ctx.strokePath()
                ctx.restoreGState()
                ctx.setStrokeColor(UIColor.white.cgColor)
                ctx.setLineWidth(1.2)
                ctx.addPath(shield)
                ctx.strokePath()
            case "shield-state":
                ctx.setFillColor(UIColor.white.cgColor)
                ctx.setStrokeColor(ink)
                ctx.setLineWidth(1.5)
                ctx.addPath(CGPath(roundedRect: CGRect(x: 1.4, y: 4.5, width: 21.2, height: 15),
                                   cornerWidth: 4, cornerHeight: 4, transform: nil))
                ctx.drawPath(using: .fillStroke)
            case "peak", "campsite":
                path([(4, 18), (12, 5), (20, 18)], filled: true)
                path(icon == "peak" ? [(9, 12), (12, 9), (15, 12)] : [(12, 17), (12, 10)], onFill: true)
            case "parking":
                badge()
                path([(9.5, 16), (9.5, 8), (13.5, 8), (15, 9.5), (15, 11.5), (13.5, 13), (9.5, 13)], onFill: true)
            case "trailhead":
                path([(12, 4), (12, 20)])
                path([(12, 5), (19, 5), (17, 8), (19, 11), (12, 11)], filled: true)
                path([(7, 20), (17, 20)])
            case "spring":
                // A droplet with a natural-water ripple, deliberately distinct
                // from the tap icon reserved for tagged drinking water.
                let drop = CGMutablePath()
                drop.move(to: CGPoint(x: 12, y: 4))
                drop.addQuadCurve(to: CGPoint(x: 18, y: 14), control: CGPoint(x: 18, y: 10))
                drop.addCurve(to: CGPoint(x: 6, y: 14), control1: CGPoint(x: 18, y: 22), control2: CGPoint(x: 6, y: 22))
                drop.addQuadCurve(to: CGPoint(x: 12, y: 4), control: CGPoint(x: 6, y: 10))
                drop.closeSubpath()
                ctx.setStrokeColor(ink)
                ctx.setLineWidth(1.85)
                ctx.addPath(drop)
                ctx.drawPath(using: .fillStroke)
                path([(8.5, 16), (10.5, 17), (13.5, 17), (15.5, 16)], onFill: true)
            case "drinking-water":
                path([(7, 8), (14, 8), (14, 5), (18, 5)])
                path([(7, 8), (7, 12), (14, 12), (17, 15), (17, 18)])
                path([(6, 18), (11, 18)])
            case "waterfall":
                path([(5, 5), (19, 5)])
                for x in [CGFloat(8), 12, 16] { path([(x, 5), (x, 10), (x - 2, 14), (x - 2, 19)]) }
            case "picnic":
                path([(7, 9), (17, 9), (19, 13), (5, 13)], filled: true)
                path([(8, 14), (5, 19)])
                path([(16, 14), (19, 19)])
                path([(9, 8), (9, 5), (15, 5), (15, 8)])
            case "toilets":
                badge()
                for x in [CGFloat(9), 15] {
                    path([(x, 8), (x, 8.2)], onFill: true)
                    path([(x - 1, 11), (x, 10.5), (x + 1, 11), (x, 13), (x, 16)], onFill: true)
                }
            case "viewpoint":
                badge()
                path([(6.5, 15), (9, 12), (12, 14), (15, 10), (18, 15)], onFill: true)
            case "shelter":
                path([(4, 11), (12, 5), (20, 11), (18, 11), (18, 19), (6, 19), (6, 11)], filled: true)
                path([(10, 18), (10, 14), (14, 14), (14, 18)], onFill: true)
            default: // Information / staffed facilities
                badge()
                path([(12, 8), (12, 8.3)], onFill: true)
                path([(12, 11), (12, 16)], onFill: true)
            }
        }
    }

    // More specific place labels must match before the general places group.
    private static let mapLayerGroupPrefixes: [(group: String, prefixes: [String])] = [
        ("vegetation", ["landcover-"]),
        ("water", ["water-"]),
        ("trails", ["path-", "trail-labels", "transport-labels-major-trails", "transport-labels-named-trails",
                    "transport-labels-ref-trails", "transportation-trail"]),
        ("roads", ["road-", "transport-labels-major-roads", "transport-labels-minor-roads",
                   "transportation-road", "transportation-labels", "transportation-tunnels"]),
        ("peaks", ["peak-symbols", "peak-ranked", "place-labels-peaks"]),
        ("facilities", ["poi-icons", "place-labels-services", "place-labels-springs"]),
        ("boundaries", ["boundary-"]),
        ("places", ["place-labels", "town-range-labels"]),
        ("contours", ["contour-"])
    ]

    private static let mapLabelPrefixes = ["place-labels", "water-area-labels", "water-line-labels",
                                           "transport-labels", "transportation-labels", "road-labels",
                                           "trail-labels", "boundary-cartography-labels", "peak-symbols", "peak-ranked",
                                           "poi-icons", "town-range-labels", "contour-labels"]

    func setMapLayers(labels: Bool, contours: Bool, groups: [String: Bool] = [:]) {
#if DEBUG
        let qaLayersChanged = labelsVisible != labels || contoursVisible != contours || mapLayerGroups != groups
#endif
        labelsVisible = labels
        contoursVisible = contours
        mapLayerGroups = groups
#if DEBUG
        if qaProbeEnabled, qaLayersChanged {
            qaFullyRendered = false
            setQaStatus("pending")
        }
#endif
        guard let style else { return }
        for layer in style.layers {
            let id = layer.identifier
            let group = id == "terrain-hillshade" ? "relief" : Self.mapLayerGroupPrefixes.first {
                $0.prefixes.contains(where: { id.hasPrefix($0) })
            }?.group
            let isLabel = Self.mapLabelPrefixes.contains(where: { id.hasPrefix($0) })
            guard group != nil || isLabel else { continue }
            let groupVisible = group.flatMap { groups[$0] } ?? (group == "contours" ? contours : true)
            layer.isVisible = groupVisible && (!isLabel || labels)
        }
    }

    private static func explorerGeoJSON(_ overlay: RouteExplorerRenderModel,
                                        showsExactPreviewStart: Bool) -> (routes: Data?, badges: Data?) {
        func collection(_ features: [[String: Any]]) -> Data? {
            try? JSONSerialization.data(withJSONObject: ["type": "FeatureCollection", "features": features], options: [.sortedKeys])
        }
        let routes = overlay.lines.map { line in
            ["type": "Feature",
             "properties": ["routeID": line.routeID, "routeIDs": line.routeIDs, "color": line.color,
                            "opacity": line.opacity, "emphasized": line.emphasized],
             "geometry": ["type": "LineString", "coordinates": line.coordinates]] as [String: Any]
        }
        let badges = overlay.badges
            .filter { !showsExactPreviewStart || !$0.emphasized }
            .map { badge in
                ["type": "Feature",
                 "properties": ["count": badge.count, "emphasized": badge.emphasized],
                 "geometry": ["type": "Point", "coordinates": badge.coordinate]] as [String: Any]
            }
        return (collection(routes), collection(badges))
    }

    private func applyExplorerOverlay() {
        guard let style else { return }
        let data = Self.explorerGeoJSON(explorerOverlay,
                                        showsExactPreviewStart: routePins.contains { $0.icon == "route-start-preview" })
        if let routes = data.routes, routes != lastExplorerRouteData,
           let shape = try? MLNShape(data: routes, encoding: String.Encoding.utf8.rawValue) {
            (style.source(withIdentifier: "explorer-routes") as? MLNShapeSource)?.shape = shape
            lastExplorerRouteData = routes
        }
        if let badges = data.badges, badges != lastExplorerBadgeData,
           let shape = try? MLNShape(data: badges, encoding: String.Encoding.utf8.rawValue) {
            (style.source(withIdentifier: "explorer-badges") as? MLNShapeSource)?.shape = shape
            lastExplorerBadgeData = badges
        }
    }

    private func applyOverlay() {
        guard let style else { needsOverlay = true; return }
        needsOverlay = false
        Self.registerPinIcons(on: style)
        Self.registerDirectionChevron(on: style)
        setMapLayers(labels: labelsVisible, contours: contoursVisible, groups: mapLayerGroups)
        if let data = Self.geoJSON(routeSegments: routeSegments, pins: routePins, cursor: cursorCoordinate),
           data != lastOverlayData,
           let shape = try? MLNShape(data: data, encoding: String.Encoding.utf8.rawValue) {
            (style.source(withIdentifier: "route") as? MLNShapeSource)?.shape = shape
            (style.source(withIdentifier: "pins") as? MLNShapeSource)?.shape = shape
            lastOverlayData = data
        }
        applyDirectionOverlay(on: style)
        applyExplorerOverlay()
    }

    private func applyDirectionOverlay(on style: MLNStyle) {
        // Explorer previews already have their own line layers. Feed only
        // emphasized geometry to the direction adapter, never the route source.
        let directionSegments = routeSegments.isEmpty
            ? explorerOverlay.lines.filter(\.emphasized).map { line in
                CanvasRouteSegment(id: line.id, color: line.color, coordinates: line.coordinates, pointCoordinates: [])
            }
            : routeSegments
        if let data = Self.directionGeoJSON(routeSegments: directionSegments, pins: routePins,
                                            selectedPoint: selectedPointCoordinate,
                                            selectedPin: selectedPinCoordinate),
           data != lastDirectionData,
           let shape = try? MLNShape(data: data, encoding: String.Encoding.utf8.rawValue) {
            (style.source(withIdentifier: "directions") as? MLNShapeSource)?.shape = shape
            lastDirectionData = data
        }
    }

    private static func directionGeoJSON(routeSegments: [CanvasRouteSegment], pins: [CanvasMapPin],
                                         selectedPoint: [Double]?, selectedPin: [Double]?) -> Data? {
        var protected = pins.map(\.coordinates)
        for coordinate in [selectedPoint, selectedPin] {
            if let coordinate { protected.append(coordinate) }
        }
        let anchors = CanvasRouteDirectionAdapter.anchors(segments: routeSegments,
                                                          additionalProtectedCoordinates: protected)
        let features: [[String: Any]] = anchors.map { anchor in
            [
                "type": "Feature",
                "properties": ["bearing": anchor.bearing, "color": anchor.color,
                               "visibilityTier": anchor.sequenceIndex.isMultiple(of: 27) ? 0
                                : anchor.sequenceIndex.isMultiple(of: 9) ? 1
                                : anchor.sequenceIndex.isMultiple(of: 3) ? 2 : 3,
                               "retraced": anchor.isSharedOpposedCorridor,
                               "sharedCorridor": anchor.isSharedOpposedCorridor,
                               "corridorIndex": anchor.corridorIndex ?? -1,
                               "lateralOffsetMeters": anchor.lateralOffsetMeters,
                               "distanceAlongRunMeters": anchor.distanceAlongRunMeters],
                "geometry": ["type": "Point", "coordinates": anchor.coordinate]
            ]
        }
        return try? JSONSerialization.data(withJSONObject: ["type": "FeatureCollection", "features": features],
                                           options: [.sortedKeys])
    }

    private static func geoJSON(routeSegments: [CanvasRouteSegment], pins: [CanvasMapPin], cursor: [Double]?) -> Data? {
        var features: [[String: Any]] = []
        for segment in routeSegments where segment.visible {
            if segment.coordinates.count > 1 {
                features.append([
                    "type": "Feature",
                    "properties": ["kind": "line", "color": segment.color, "direct": segment.dashed],
                    "geometry": ["type": "LineString", "coordinates": segment.coordinates]
                ])
            }
            for (index, coordinate) in segment.pointCoordinates.enumerated() {
                features.append([
                    "type": "Feature",
                    "properties": ["kind": "point", "color": index < segment.pointColors.count ? segment.pointColors[index] : segment.color,
                                   "label": index < segment.pointLabels.count ? segment.pointLabels[index] : ""],
                    "geometry": ["type": "Point", "coordinates": coordinate]
                ])
            }
        }
        for pin in pins {
            let properties: [String: String]
            if TileMapStyle.routeStartMarkers.contains(where: { $0.key == pin.icon }) {
                // Start markers bypass the generic dot, icon and text layers.
                properties = ["kind": pin.icon]
            } else {
                // Unknown keys use the registered generic marker badge.
                let iconKey = TileMapStyle.pinIcons.contains(where: { $0.key == pin.icon }) ? pin.icon : "marker"
                properties = ["kind": "pin", "icon": iconKey, "name": pin.name ?? pin.id]
            }
            features.append([
                "type": "Feature",
                "properties": properties,
                "geometry": ["type": "Point", "coordinates": pin.coordinates]
            ])
        }
        if let cursor, cursor.count == 2 {
            features.append([
                "type": "Feature",
                "properties": ["kind": "cursor"],
                "geometry": ["type": "Point", "coordinates": cursor]
            ])
        }
        return try? JSONSerialization.data(withJSONObject: ["type": "FeatureCollection", "features": features],
                                           options: [.sortedKeys])
    }

    private func explorerScreenPoint(for coordinate: [Double]) -> CGPoint? {
        guard coordinate.count == 2, coordinate[0].isFinite, coordinate[1].isFinite else { return nil }
        return convert(CLLocationCoordinate2D(latitude: coordinate[1], longitude: coordinate[0]), toPointTo: self)
    }

    private func explorerScreenDistance(from point: CGPoint, to coordinates: [[Double]]) -> CGFloat? {
        let projected = coordinates.compactMap(explorerScreenPoint(for:))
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
        guard onExplorerTap != nil else { return nil }
        if let pin = routePins.first(where: { $0.isRouteStart }),
           let center = explorerScreenPoint(for: pin.coordinates),
           hypot(center.x-point.x, center.y-point.y) <= 22 {
            return RouteExplorerTap(startCoordinate: pin.coordinates)
        }
        let badgeHits = explorerOverlay.badges.compactMap { badge -> (RouteExplorerStartBadge, CGFloat)? in
            guard let center = explorerScreenPoint(for: badge.coordinate) else { return nil }
            let distance = hypot(center.x-point.x, center.y-point.y)
            return distance <= (badge.count > 1 ? 30 : 26) ? (badge, distance) : nil
        }.sorted { $0.1 < $1.1 }
        if let badge = badgeHits.first?.0 {
            return RouteExplorerTap(routeIDs: [], badgeRouteIDs: badge.routeIDs)
        }
        var distances: [String: CGFloat] = [:]
        for line in explorerOverlay.lines {
            guard let distance = explorerScreenDistance(from: point, to: line.coordinates), distance <= 20 else { continue }
            for routeID in line.routeIDs {
                distances[routeID] = min(distances[routeID] ?? .infinity, distance)
            }
        }
        let routeIDs = distances.sorted { first, second in
            first.value == second.value ? first.key < second.key : first.value < second.value
        }.map(\.key)
        if routeIDs.isEmpty {
            return explorerOverlay == .empty ? nil : RouteExplorerTap()
        }
        return RouteExplorerTap(routeIDs: routeIDs, badgeRouteIDs: [])
    }

    @objc private func handleMarkerTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        let location = gesture.location(in: self)
        if let explorer = explorerHit(at: location) {
            onExplorerTap?(explorer)
        } else if let coordinate = nearestMarker(location) {
            onMarkerTap?(coordinate)
        } else if let onMapTap {
            let coordinate = convert(location, toCoordinateFrom: nil)
            guard coordinate.latitude.isFinite, coordinate.longitude.isFinite else { return }
            onMapTap([coordinate.longitude, coordinate.latitude])
        }
    }
    @objc private func handleMarkerPan(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .began { markerStart = nearestMarker(gesture.location(in: self)) }
        if gesture.state == .ended, let start = markerStart {
            let coordinate = convert(gesture.location(in: self), toCoordinateFrom: nil)
            onMarkerMove?(start, [coordinate.longitude, coordinate.latitude])
            markerStart = nil
        }
        if gesture.state == .cancelled || gesture.state == .failed { markerStart = nil }
    }
    @objc private func handleMapTap(_ gesture: UITapGestureRecognizer) {
        NSLog("TrailMap double tap fired state=%ld editing=%@", gesture.state.rawValue, onMapTap == nil ? "no" : "yes")
        guard gesture.state == .ended, let onMapTap else { return }
        let coordinate = convert(gesture.location(in: self), toCoordinateFrom: nil)
        guard coordinate.latitude.isFinite, coordinate.longitude.isFinite else { return }
        onMapTap([coordinate.longitude, coordinate.latitude])
    }

    func mapViewDidFailLoadingMap(_ mapView: MLNMapView, withError error: Error) {
        NSLog("TrailMap map load failed: %@", String(describing: error))
#if DEBUG
        if qaProbeEnabled { setQaStatus("failed") }
#endif
    }

    func mapView(_: MLNMapView, didFinishLoading loadedStyle: MLNStyle) {
        Self.registerPinIcons(on: loadedStyle)
        loadedStyle.setImage(Self.routeStartDiamondImage(), forName: "route-start-diamond")
        Self.registerDirectionChevron(on: loadedStyle)
        Self.registerCartographyImages(on: loadedStyle)
        regionalCartography?.attach(to: loadedStyle)
        // A reloaded style contains fresh empty GeoJSON sources; cached equality
        // must not suppress the first post-reload overlay install.
        lastOverlayData = nil
        lastDirectionData = nil
        lastExplorerRouteData = nil
        lastExplorerBadgeData = nil
        applyElevationUnit()
        applyOverlay()
        fitRegionIfNeeded()
        publish()
        // A reloaded style holds fresh layers, so the old restore closures
        // reference dead objects: discard without replaying, then retheme the
        // new layers after all authored setup above.
        themeRestores.removeAll()
        applyMapTheme()
#if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-debug-contour-probe") {
            for delay in [2.0, 5.0, 9.0, 14.0, 20.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.debugContourProbe()
                }
            }
        }
#endif
    }

    private func fitRegion(animated: Bool) {
        guard let bounds = regionBounds else { return }
        let coordinates = MLNCoordinateBounds(
            sw: CLLocationCoordinate2D(latitude: bounds.south, longitude: bounds.west),
            ne: CLLocationCoordinate2D(latitude: bounds.north, longitude: bounds.east))
        let camera = cameraThatFitsCoordinateBounds(
            coordinates, edgePadding: UIEdgeInsets(top: 84, left: 48, bottom: 260, right: 48))
        setCamera(cameraEnforcingPitchPolicy(camera), animated: animated)
        // cameraThatFits can land below the archive's minzoom (blank map) —
        // nudge the camera back up to the native floor.
        if zoomLevel < minZoomLevel {
            setZoomLevel(minZoomLevel, animated: animated)
        }
    }

    private func fitRegionIfNeeded() {
        guard !didFitRegion else { return }
        didFitRegion = true
        #if DEBUG
        if let camera = debugABCamera {
            let center = CLLocationCoordinate2D(latitude: camera.center[1], longitude: camera.center[0])
            let zoom = max(minimumZoomLevel, min(maximumZoomLevel, camera.zoom))
            setCenter(center, zoomLevel: zoom, animated: false)
            setDirection(camera.bearing, animated: false)
            return
        }
        // Debug/screenshot harness: `-debug-camera <lon> <lat> <zoom>` pins the
        // initial camera so simctl-driven runs land on a fixed view.
        let args = ProcessInfo.processInfo.arguments
        if let flag = args.firstIndex(of: "-debug-camera"), args.indices.contains(flag + 3),
           let lon = Double(args[flag + 1]), let lat = Double(args[flag + 2]), let zoom = Double(args[flag + 3]) {
            setCenter(CLLocationCoordinate2D(latitude: lat, longitude: lon), zoomLevel: zoom, animated: false)
            return
        }
        #endif
        fitRegion(animated: false)
    }

    func recenterToRegion() {
        fitRegion(animated: true)
    }

    func mapView(_: MLNMapView, regionIsChangingWith _: MLNCameraChangeReason) {
        updateSelectionCircle()
#if DEBUG
        if qaProbeEnabled {
            qaFullyRendered = false
            if !qaCameraMoving {
                qaCameraMoving = true
                setQaStatus("pending")
            }
        }
#endif
        publish()
    }

    func mapView(_: MLNMapView, regionDidChangeWith _: MLNCameraChangeReason, animated _: Bool) {
        updateSelectionCircle()
        publish(force: true)
#if DEBUG
        if qaProbeEnabled {
            qaCameraMoving = false
            refreshQaStatus()
        }
        debugContourProbe()
#endif
    }

    func mapViewDidFinishRenderingMap(_ mapView: MLNMapView, fullyRendered: Bool) {
#if DEBUG
        guard qaProbeEnabled else { return }
        qaFullyRendered = fullyRendered
        // visibleFeatures is meaningful for partial frames too. Publishing on
        // every render callback lets the probe transition from zero-feature
        // camera readiness to positive feature counts as tiles arrive, instead
        // of depending on MapLibre's much stricter fullyRendered bit on a cold
        // simulator.
        refreshQaStatus()
#endif
    }

#if DEBUG
    private func setQaStatus(_ status: String) {
        guard qaProbeEnabled, qaLastStatus != status else { return }
        qaLastStatus = status
        qaProbeView?.accessibilityValue = status
    }

    private func qaVisibleFeatureCount(_ identifier: String) -> Int {
        guard style?.layer(withIdentifier: identifier)?.isVisible == true else { return 0 }
        return visibleFeatures(in: bounds, styleLayerIdentifiers: [identifier]).count
    }

    private func refreshQaStatus() {
        guard qaProbeEnabled else { return }
        let center = centerCoordinate
        let regularCount = qaVisibleFeatureCount("contour-lines")
        let indexCount = qaVisibleFeatureCount("contour-lines-index")
        let trailCount = style?.layers.filter {
            ($0.identifier.hasPrefix("path-") && !$0.identifier.hasSuffix("-casing")) ||
                $0.identifier == "transportation-trails"
        }.reduce(0) { $0 + qaVisibleFeatureCount($1.identifier) } ?? 0
        // Query the rendered symbol layer rather than the backing GeoJSON source:
        // hidden, zoom-gated, or not-yet-rendered direction features must not count.
        let directionArrowCount = qaVisibleFeatureCount("route-direction-arrows")
        setQaStatus(String(format: "ready %.6f %.6f %.2f %d %d %d %d", locale: Locale(identifier: "en_US_POSIX"),
                           center.latitude, center.longitude, zoomLevel, regularCount, indexCount, trailCount,
                           directionArrowCount))
    }
#endif

#if DEBUG
    private var debugProbeCount = 0

    private func debugContourProbe() {
        guard ProcessInfo.processInfo.arguments.contains("-debug-contour-probe"),
              let style else { return }
        let layerInfo = style.layers.map { "\($0.identifier):\($0.isVisible ? 1 : 0)" }.joined(separator: ",")
        let contourLayers = style.layers.filter { $0.identifier.hasPrefix("contour") }
        let probe = contourLayers.map { layer -> String in
            let feats = visibleFeatures(in: bounds,
                                        styleLayerIdentifiers: [layer.identifier])
            return "\(layer.identifier) vis=\(layer.isVisible) screenFeats=\(feats.count)"
        }.joined(separator: " | ")
        let control = ["water-fill", "path-walk", "path-walk-unnamed", "terrain-hillshade",
                       "trail-labels-z14", "trail-labels-base", "boundary-cartography-labels", "peak-symbols-elevation",
                       "poi-icons-campsite", "offline-footprint-mask"].map { id -> String in
            let feats = visibleFeatures(in: bounds, styleLayerIdentifiers: [id])
            return "\(id)=\(feats.count)"
        }.joined(separator: " ")
        NSLog("TrailMap probe z=%.2f contours=[%@] control=[%@]", zoomLevel, probe, control)
        debugProbeCount += 1
        if debugProbeCount < 12 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                self?.debugContourProbe()
            }
        }
    }
#endif

    private func publish(force: Bool = false) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastPublish) > 0.12 else { return }
        lastPublish = now
        let center = convert(CGPoint(x: bounds.midX, y: bounds.midY), toCoordinateFrom: nil)
        let right = convert(CGPoint(x: bounds.midX + 1, y: bounds.midY), toCoordinateFrom: nil)
        let meters = CLLocation(latitude: center.latitude, longitude: center.longitude)
            .distance(from: CLLocation(latitude: right.latitude, longitude: right.longitude))
        let readout = MapReadout(northAngle: CGFloat(-camera.heading * .pi / 180),
                                 metersPerPoint: meters.isFinite ? meters : 0)
        onChange?(readout, ViewportState(center: .zero, scale: 1, angle: 0))
        onCenterChanged?([center.longitude, center.latitude])
    }

    func frameRoute(_ coordinates: [[Double]]) {
        frameRoute(coordinates, bottomInset: 260)
    }

    func frameRoute(_ coordinates: [[Double]], bottomInset: CGFloat) {
        let valid = coordinates.filter { $0.count == 2 && $0[0].isFinite && $0[1].isFinite }
        guard let first = valid.first else { recenterToRegion(); return }
        let west = valid.map { $0[0] }.min() ?? first[0], east = valid.map { $0[0] }.max() ?? first[0]
        let south = valid.map { $0[1] }.min() ?? first[1], north = valid.map { $0[1] }.max() ?? first[1]
        let topInset: CGFloat = 120
        let effectiveBottomInset = max(0, bottomInset)
        if valid.count == 1 {
            let coordinate = CLLocationCoordinate2D(latitude: south, longitude: west)
            let zoom = maxZoomForTwoThousandFootScale(at: south)
            let screenShift = (effectiveBottomInset - topInset) / 2
            guard abs(screenShift) > 1, bounds.height > effectiveBottomInset else {
                setCenter(coordinate, zoomLevel: zoom, animated: true)
                return
            }
            setCenter(coordinate, zoomLevel: zoom, animated: false)
            let shiftedCenter = convert(CGPoint(x: bounds.midX, y: bounds.midY + screenShift), toCoordinateFrom: nil)
            setCenter(shiftedCenter, zoomLevel: zoom, animated: true)
            return
        }
        let box = MLNCoordinateBounds(sw: CLLocationCoordinate2D(latitude: south, longitude: west), ne: CLLocationCoordinate2D(latitude: north, longitude: east))
        let fitted = cameraThatFitsCoordinateBounds(box, edgePadding: UIEdgeInsets(top: topInset, left: 48, bottom: effectiveBottomInset, right: 100))
        // The scale bar measures 100 screen points. Keep short routes at a
        // minimum displayed scale of 2,000 ft while allowing long routes to
        // zoom out enough to fit.
        let previousMaximum = maximumZoomLevel
        maximumZoomLevel = min(previousMaximum, maxZoomForTwoThousandFootScale(at: (south + north) / 2))
        setCamera(cameraEnforcingPitchPolicy(fitted), animated: true)
        maximumZoomLevel = previousMaximum
    }

    private func maxZoomForTwoThousandFootScale(at latitude: Double) -> Double {
        let metersForScaleBar = 2_000 * 0.3048
        let metersPerPoint = metersForScaleBar / 100
        let circumference = 40_075_016.686
        let cosine = max(0.01, cos(latitude * .pi / 180))
        let zoom = log2(circumference * cosine / (512 * metersPerPoint))
        return max(minZoomLevel, min(maximumZoomLevel, zoom))
    }

    func recenter(_ location: CLLocation) {
        setCenter(CLLocationCoordinate2D(latitude: location.coordinate.latitude,
                                         longitude: location.coordinate.longitude),
                  zoomLevel: zoomLevel, animated: true)
    }

    func northUp() {
        setDirection(0, animated: true)
    }

    func focus(on coordinate: [Double], metersPerPoint: Double) {
        guard coordinate.count == 2, coordinate[0].isFinite, coordinate[1].isFinite,
              metersPerPoint.isFinite, metersPerPoint > 0 else { return }
        let latitude = coordinate[1]
        // MapLibre Native vector tiles are 512px; meters-per-point at zoom z is
        // approximately earthCircumference * cos(lat) / (tileSize * 2^z).
        // Solving for z: z = log2(earthCircumference * cos(lat) / (tileSize * mpp)).
        let earthCircumference = 40_075_016.686
        let tileSize = 512.0
        let latitudeRadians = latitude * .pi / 180
        let cosine = max(0.01, cos(latitudeRadians))
        let rawZoom = log2(earthCircumference * cosine / (tileSize * metersPerPoint))
        let zoom = min(16, max(5, rawZoom))
        setCenter(CLLocationCoordinate2D(latitude: latitude, longitude: coordinate[0]),
                  zoomLevel: zoom, animated: true)
    }
}

struct TileMapSurface: UIViewRepresentable {
    let pmtilesURL: URL
    var terrainURL: URL? = nil
    var contoursURL: URL? = nil
    /// Optional style variant override (e.g. "glacier"). When nil, the variant
    /// registered for this PMTiles archive in `RegionMapRegistry` is used.
    var styleVariant: String? = nil
    var labelsVisible = true
    var contoursVisible = false
    var layerGroups: [String: Bool] = [:]
    var regionBounds: (west: Double, south: Double, east: Double, north: Double)? = nil
    /// Create integrates `.flat`; the unrestricted default keeps every existing
    /// Navigate/native-fallback call site source-compatible and pitch-capable.
    var pitchPolicy: TileMapPitchPolicy = .unrestricted
    var elevationUnit: DisplayElevationUnit = .feet
    var mapTheme: MapTheme = .classic
    let location: CLLocation?
    let commands: CanvasCommands
    let state: ViewportState?
    let onChange: (MapReadout, ViewportState) -> Void
    var routeSegments: [CanvasRouteSegment] = []
    var routePins: [CanvasMapPin] = []
    var selectedPointCoordinate: [Double]? = nil
    var selectedPinCoordinate: [Double]? = nil
    var cursorCoordinate: [Double]? = nil
    var onMapTap: (([Double]) -> Void)? = nil
    var onMarkerTap: (([Double]) -> Void)? = nil
    var onMarkerMove: (([Double], [Double]) -> Void)? = nil
    var onCenterChanged: (([Double]) -> Void)? = nil
    var explorerOverlay: RouteExplorerRenderModel = .empty
    var onExplorerTap: ((RouteExplorerTap) -> Void)? = nil

    /// Identity of the pack bytes and sidecar set used to construct the native
    /// style. UIViewRepresentable reuses the view when these inputs change, so
    /// callers use this as the SwiftUI identity to force a fresh style after a
    /// same-region pack replacement (mirroring the terrain renderer contract).
    static func identity(for source: RegionMapSource) -> String {
        let artifactPaths = [source.pmtilesURL, source.terrainURL, source.contoursURL, source.cartographyURL]
            .compactMap { $0?.path }
        return ([source.regionID, source.revision ?? ""] + artifactPaths).joined(separator: "|")
    }

    func makeUIView(context: Context) -> UIView {
        let variant = styleVariant ?? RegionMapRegistry.styleVariant(forPMTiles: pmtilesURL)
        let region = RegionMapRegistry.all.first { $0.pmtilesURL == pmtilesURL }
        let data = region?.cartographyURL.map { TileMapCartography.load($0) }
        let view = TileMapView(styleJSON: TileMapStyle.json(pmtilesURL: pmtilesURL, terrainURL: terrainURL,
                                                           contoursURL: contoursURL, variant: variant,
                                                           tileSchema: region?.resolvedTileSchema,
                                                           relief: region?.resolvedRelief,
                                                           attribution: region?.resolvedAttribution,
                                                           packName: region?.name,
                                                           regionalCartography: region != nil,
                                                           cartography: data, coverageBounds: regionBounds ?? region?.coverageBounds,
                                                           footprint: region?.footprint,
                                                           elevationUnit: elevationUnit,
                                                           terrainTileSize: region?.terrainTileSize ?? 256),
                               pitchPolicy: pitchPolicy, elevationUnit: elevationUnit)
        #if DEBUG
        view.debugABCamera = DebugVisualizationSnapshot.loaded?.matching(packID: region?.regionID)?.camera
        #endif
        view.regionalCartography = data
        view.mapTheme = mapTheme
        view.onMarkerTap = onMarkerTap
        view.onMarkerMove = onMarkerMove
        view.onCenterChanged = onCenterChanged
        view.regionBounds = regionBounds
        let zoomRange = RegionMapRegistry.nativeZoomRange(forPMTiles: pmtilesURL)
        view.minZoomLevel = zoomRange.min
        view.setNeedsLayout()
        commands.view = view
        view.onMarkerTap = onMarkerTap
        view.onMarkerMove = onMarkerMove
        view.setMapLayers(labels: labelsVisible, contours: contoursVisible, groups: layerGroups)
        view.setOverlay(routeSegments: routeSegments, pins: routePins, cursor: cursorCoordinate, onMapTap: onMapTap, onChange: onChange)
        view.setExplorerOverlay(explorerOverlay, onTap: onExplorerTap)
        view.setSelection(point: selectedPointCoordinate, pin: selectedPinCoordinate)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        guard let view = uiView as? TileMapView else { return }
        commands.view = view
        view.onMarkerTap = onMarkerTap
        view.onMarkerMove = onMarkerMove
        view.onCenterChanged = onCenterChanged
        if view.pitchPolicy != pitchPolicy { view.pitchPolicy = pitchPolicy }
        if view.elevationUnit != elevationUnit { view.elevationUnit = elevationUnit }
        view.mapTheme = mapTheme
        view.setMapLayers(labels: labelsVisible, contours: contoursVisible, groups: layerGroups)
        view.setOverlay(routeSegments: routeSegments, pins: routePins, cursor: cursorCoordinate, onMapTap: onMapTap, onChange: onChange)
        view.setExplorerOverlay(explorerOverlay, onTap: onExplorerTap)
        view.setSelection(point: selectedPointCoordinate, pin: selectedPinCoordinate)
    }
}
