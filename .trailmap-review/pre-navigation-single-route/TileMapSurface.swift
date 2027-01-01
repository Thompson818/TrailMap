import SwiftUI
import CoreLocation
import MapLibre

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

    /// Vector basemap schema variants.
    /// - `nil`/`"tahoe"`: the curated Tahoe pack — source-layers `landcover`,
    ///   `water`, `boundary`, `place`, `transportation` with simplified fields
    ///   (`place.kind`, `water.label_rank`, `boundary.designation`, ...).
    /// - `"glacier"`: the raw OSM extract bundled for Glacier National Park —
    ///   only `transportation`, `water` and `place` exist (no `landcover` or
    ///   `boundary`), `place` features are unnamed POIs (`amenity`, no `name`/
    ///   `kind`), and water carries NHD fields instead of `label_rank`.
    static func json(
        pmtilesURL: URL,
        terrainURL: URL? = nil,
        contoursURL: URL? = nil,
        variant: String? = nil,
        coverageBounds: (west: Double, south: Double, east: Double, north: Double)? = nil
    ) -> String {
        let glacier = variant == "glacier"
        let sourceURL = "pmtiles://" + pmtilesURL.absoluteString
        let empty: [String: Any] = ["type": "FeatureCollection", "features": [[String: Any]]()]
        var style: [String: Any] = [
            "version": 8,
            "name": glacier ? "TrailMap Glacier National Park" : "TrailMap Tahoe",
            // Smooth collision cross-fades when labels appear/disappear.
            "transition": ["duration": 350, "delay": 0],
            "glyphs": "asset://Fonts/{fontstack}/{range}.pbf",
            "sources": [
                "base": [
                    "type": "vector",
                    "url": sourceURL,
                    "attribution": glacier
                        ? "Map data © OpenStreetMap contributors · NHD"
                        : "Map data © OpenStreetMap contributors · Boundaries © USGS PAD-US"
                ],
                "route": ["type": "geojson", "data": empty],
                "pins": ["type": "geojson", "data": empty]
            ]
        ]
        var layers: [[String: Any]] = [
            ["id": "background", "type": "background", "paint": ["background-color": "#20242a"]]
        ]
        layers += glacier ? glacierBaseLayers() : tahoeBaseLayers()
        layers += overlayLayers()
        style["layers"] = layers
        if let terrainURL {
            var sources = style["sources"] as? [String: Any] ?? [:]
            sources["terrain"] = [
                "type": "raster-dem",
                "url": "pmtiles://" + terrainURL.absoluteString,
                "encoding": "terrarium",
                "tileSize": 256
            ]
            var terrainLayers: [[String: Any]] = [[
                "id": "terrain-hillshade",
                "type": "hillshade",
                "source": "terrain",
                "paint": [
                    "hillshade-exaggeration": 0.45,
                    "hillshade-shadow-color": "#1c2126",
                    "hillshade-highlight-color": "#f4efe4",
                    "hillshade-accent-color": "#8b8378"
                ]
            ]]
            if glacier, let bounds = coverageBounds {
                // DEM bounds limit tile requests, not the pixels in intersecting tiles.
                let world: [[Double]] = [[-179.9, -85], [179.9, -85], [179.9, 85], [-179.9, 85], [-179.9, -85]]
                let hole = [[bounds.west, bounds.south], [bounds.west, bounds.north],
                            [bounds.east, bounds.north], [bounds.east, bounds.south], [bounds.west, bounds.south]]
                sources["terrain-mask"] = ["type": "geojson", "data": [
                    "type": "Feature", "properties": [String: String](),
                    "geometry": ["type": "Polygon", "coordinates": [world, hole]]
                ]]
                terrainLayers.append([
                    "id": "terrain-mask", "type": "fill", "source": "terrain-mask",
                    "paint": ["fill-color": "#20242a", "fill-antialias": false]
                ])
            }
            style["sources"] = sources
            let index = layers.firstIndex { ($0["id"] as? String) == "transportation-roads" } ?? layers.count
            layers.insert(contentsOf: terrainLayers, at: index)
            style["layers"] = layers
        }
        if let contoursURL {
            var sources = style["sources"] as? [String: Any] ?? [:]
            sources["contours"] = ["type": "vector", "url": "pmtiles://" + contoursURL.absoluteString]
            style["sources"] = sources
            var layers = style["layers"] as? [[String: Any]] ?? []
            // Style-spec constraint: `["zoom"]` may only feed a *top-level*
            // interpolate/step, so a per-feature `case` cannot switch between
            // two zoom ramps (MapLibre Native rejects the nested expression and
            // the layer never draws). Split index/regular contours into two
            // filtered layers, each with a legal top-level zoom ramp instead.
            let indexPaint: [String: Any] = [
                "line-color": "#b6aa8d",
                "line-width": 1.15,
                "line-opacity": ["interpolate", ["linear"], ["zoom"], 10, 0, 11.5, 0.4, 13.5, 0.6]
            ]
            let regularPaint: [String: Any] = [
                "line-color": "#b6aa8d",
                "line-width": 0.55,
                "line-opacity": ["interpolate", ["linear"], ["zoom"], 12, 0, 13.5, 0.32, 15, 0.45]
            ]
            var contourLayers: [[String: Any]] = [
                ["id": "contour-lines", "type": "line", "source": "contours", "source-layer": "contour",
                 "filter": ["!=", ["get", "index"], true], "paint": regularPaint],
                ["id": "contour-lines-index", "type": "line", "source": "contours", "source-layer": "contour",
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
            let index = layers.firstIndex { ($0["id"] as? String) == "transportation-roads" } ?? layers.count
            layers.insert(contentsOf: contourLayers, at: index)
            style["layers"] = layers
        }
        guard let data = try? JSONSerialization.data(withJSONObject: style, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return "{\"version\":8,\"sources\":{},\"layers\":[]}" }
        return json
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
    private static func tahoeBaseLayers() -> [[String: Any]] {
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
                        "text-field": ["concat", ["get", "name"],
                                       ["case", ["all", ["has", "ele"], ["!=", ["coalesce", ["get", "ele"], ""], ""]],
                                        ["concat", "\n",
                                         ["to-string", ["round", ["*", ["to-number", ["get", "ele"]], 3.28084]]], " ft"],
                                        ""]],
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
             "minzoom": 13.5,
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

    /// Glacier National Park schema: raw OSM/NHD extract with only
    /// `transportation`, `water` and `place` source-layers (verified via
    /// `pmtiles show --metadata`: there is NO landcover or boundary layer).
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

    /// Route lines/points and map pins — identical across basemap variants.
    private static func overlayLayers() -> [[String: Any]] {
        var layers: [[String: Any]] = [
            ["id": "route-lines", "type": "line", "source": "route",
             "filter": ["all", ["==", ["geometry-type"], "LineString"], ["!=", ["get", "direct"], true]],
             "layout": ["line-cap": "round", "line-join": "round"],
             "paint": ["line-color": ["get", "color"], "line-width": 3.4, "line-opacity": 0.92]],
            ["id": "route-direct-lines", "type": "line", "source": "route",
             "filter": ["all", ["==", ["geometry-type"], "LineString"], ["==", ["get", "direct"], true]],
             "layout": ["line-cap": "round", "line-join": "round"],
             "paint": ["line-color": ["get", "color"], "line-width": 2.2, "line-opacity": 0.72, "line-dasharray": [1.4, 1.1]]],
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

final class TileMapView: MLNMapView, MLNMapViewDelegate, MapViewportCommands {
    var regionBounds: (west: Double, south: Double, east: Double, north: Double)?
    private var didFitRegion = false
    private var routeSegments: [CanvasRouteSegment] = []
    private var routePins: [CanvasMapPin] = []
    var selectedPointCoordinate: [Double]? = nil
    var selectedPinCoordinate: [Double]? = nil
    private var selectionLayers: [CAShapeLayer] = []
    private var cursorCoordinate: [Double]?
    private var onMapTap: (([Double]) -> Void)?
    var onMarkerTap: (([Double]) -> Void)?
    var onMarkerMove: (([Double], [Double]) -> Void)?
    var onCenterChanged: (([Double]) -> Void)?
    /// Native tile zoom floor/ceiling for the loaded archive. Clamping below
    /// the archive's minzoom prevents a blank map when the fitted camera lands
    /// outside the zoom range that actually contains tiles.
    var minZoomLevel: Double = 0 {
        didSet { minimumZoomLevel = minZoomLevel }
    }
    var maxZoomLevel: Double = 22 {
        didSet { maximumZoomLevel = max(maxZoomLevel, 16) }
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
#if DEBUG
    private let qaProbeEnabled = ProcessInfo.processInfo.arguments.contains("-qa-map-probe")
    private var qaCameraMoving = false
    private var qaFullyRendered = false
    private var qaLastStatus: String?
#endif

    convenience init(styleJSON: String) {
        self.init(frame: .zero, styleJSON: styleJSON)
    }

    override init(frame: CGRect, styleJSON: String) {
        super.init(frame: frame, styleJSON: styleJSON)
        delegate = self
#if DEBUG
        if qaProbeEnabled {
            isAccessibilityElement = true
            accessibilityIdentifier = "qa.mapProbe"
            accessibilityLabel = "QA map status"
            accessibilityValue = "pending"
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

    func setSelection(point: [Double]?, pin: [Double]?) {
        selectedPointCoordinate = point
        selectedPinCoordinate = pin
        updateSelectionCircle()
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

    /// Register (or re-register) the pin badge images on a loaded style.
    /// Called both when the style finishes loading and whenever the overlay
    /// is applied, so icons survive style reloads and late pin creation.
    private static func registerPinIcons(on style: MLNStyle) {
        for pin in TileMapStyle.pinIcons {
            guard let badge = pinBadgeImage(emoji: pin.emoji) else { continue }
            style.setImage(badge, forName: "pin-badge-\(pin.key)")
        }
    }

    func setMapLayers(labels: Bool, contours: Bool) {
#if DEBUG
        let qaLayersChanged = labelsVisible != labels || contoursVisible != contours
#endif
        labelsVisible = labels
        contoursVisible = contours
#if DEBUG
        if qaProbeEnabled, qaLayersChanged {
            qaFullyRendered = false
            setQaStatus("pending")
        }
#endif
        guard let style else { return }
        // Label layer ids all carry these prefixes across both style variants
        // (place-labels-*, water-area-labels*, water-line-labels*,
        // transport-labels-*, pin-labels).
        let labelPrefixes = ["place-labels", "water-area-labels", "water-line-labels",
                             "transport-labels", "transportation-labels", "pin-labels"]
        for layer in style.layers {
            let id = layer.identifier
            if labelPrefixes.contains(where: { id.hasPrefix($0) }) {
                layer.isVisible = labels
            } else if id.hasPrefix("contour-") {
                layer.isVisible = contours
            }
        }
    }

    private func applyOverlay() {
        guard let style else { needsOverlay = true; return }
        needsOverlay = false
        Self.registerPinIcons(on: style)
        setMapLayers(labels: labelsVisible, contours: contoursVisible)
        if let data = Self.geoJSON(routeSegments: routeSegments, pins: routePins, cursor: cursorCoordinate),
           let shape = try? MLNShape(data: data, encoding: String.Encoding.utf8.rawValue) {
            (style.source(withIdentifier: "route") as? MLNShapeSource)?.shape = shape
            (style.source(withIdentifier: "pins") as? MLNShapeSource)?.shape = shape
        }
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
            // Fall back to "marker" for unknown icon keys so `icon-image`
            // always resolves to a registered image.
            let iconKey = TileMapStyle.pinIcons.contains(where: { $0.key == pin.icon }) ? pin.icon : "marker"
            features.append([
                "type": "Feature",
                "properties": ["kind": "pin", "icon": iconKey, "name": pin.name ?? pin.id],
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
        return try? JSONSerialization.data(withJSONObject: ["type": "FeatureCollection", "features": features])
    }

    @objc private func handleMarkerTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        let location = gesture.location(in: self)
        if let coordinate = nearestMarker(location) {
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
        applyOverlay()
        fitRegionIfNeeded()
        publish()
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
        setCamera(camera, animated: animated)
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
            if qaFullyRendered { refreshQaStatus() }
        }
        debugContourProbe()
#endif
    }

    func mapViewDidFinishRenderingMap(_ mapView: MLNMapView, fullyRendered: Bool) {
#if DEBUG
        guard qaProbeEnabled else { return }
        qaFullyRendered = fullyRendered
        guard fullyRendered, !qaCameraMoving else {
            setQaStatus("pending")
            return
        }
        refreshQaStatus()
#endif
    }

#if DEBUG
    private func setQaStatus(_ status: String) {
        guard qaProbeEnabled, qaLastStatus != status else { return }
        qaLastStatus = status
        accessibilityValue = status
    }

    private func qaVisibleFeatureCount(_ identifier: String) -> Int {
        guard style?.layer(withIdentifier: identifier)?.isVisible == true else { return 0 }
        return visibleFeatures(in: bounds, styleLayerIdentifiers: [identifier]).count
    }

    private func refreshQaStatus() {
        guard qaProbeEnabled, qaFullyRendered, !qaCameraMoving else { return }
        let center = centerCoordinate
        let regularCount = qaVisibleFeatureCount("contour-lines")
        let indexCount = qaVisibleFeatureCount("contour-lines-index")
        let trailCount = qaVisibleFeatureCount("transportation-trails")
        setQaStatus(String(format: "ready %.6f %.6f %.2f %d %d %d", locale: Locale(identifier: "en_US_POSIX"),
                           center.latitude, center.longitude, zoomLevel, regularCount, indexCount, trailCount))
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
        let control = ["water-fill", "transportation-trails", "terrain-hillshade"].map { id -> String in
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
        let valid = coordinates.filter { $0.count == 2 && $0[0].isFinite && $0[1].isFinite }
        guard let first = valid.first else { recenterToRegion(); return }
        let west = valid.map { $0[0] }.min() ?? first[0], east = valid.map { $0[0] }.max() ?? first[0]
        let south = valid.map { $0[1] }.min() ?? first[1], north = valid.map { $0[1] }.max() ?? first[1]
        if valid.count == 1 {
            setCenter(CLLocationCoordinate2D(latitude: south, longitude: west),
                      zoomLevel: maxZoomForTwoThousandFootScale(at: south), animated: true)
            return
        }
        let box = MLNCoordinateBounds(sw: CLLocationCoordinate2D(latitude: south, longitude: west), ne: CLLocationCoordinate2D(latitude: north, longitude: east))
        let fitted = cameraThatFitsCoordinateBounds(box, edgePadding: UIEdgeInsets(top: 120, left: 48, bottom: 260, right: 100))
        // The scale bar measures 100 screen points. Keep short routes at a
        // minimum displayed scale of 2,000 ft while allowing long routes to
        // zoom out enough to fit.
        let previousMaximum = maximumZoomLevel
        maximumZoomLevel = min(previousMaximum, maxZoomForTwoThousandFootScale(at: (south + north) / 2))
        setCamera(fitted, animated: true)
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
    var regionBounds: (west: Double, south: Double, east: Double, north: Double)? = nil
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

    func makeUIView(context: Context) -> UIView {
        let variant = styleVariant ?? RegionMapRegistry.styleVariant(forPMTiles: pmtilesURL)
        let view = TileMapView(styleJSON: TileMapStyle.json(pmtilesURL: pmtilesURL, terrainURL: terrainURL, contoursURL: contoursURL, variant: variant, coverageBounds: regionBounds))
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
        view.setMapLayers(labels: labelsVisible, contours: contoursVisible)
        view.setOverlay(routeSegments: routeSegments, pins: routePins, cursor: cursorCoordinate, onMapTap: onMapTap, onChange: onChange)
        view.setSelection(point: selectedPointCoordinate, pin: selectedPinCoordinate)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        guard let view = uiView as? TileMapView else { return }
        commands.view = view
        view.onMarkerTap = onMarkerTap
        view.onMarkerMove = onMarkerMove
        view.onCenterChanged = onCenterChanged
        view.setMapLayers(labels: labelsVisible, contours: contoursVisible)
        view.setOverlay(routeSegments: routeSegments, pins: routePins, cursor: cursorCoordinate, onMapTap: onMapTap, onChange: onChange)
        view.setSelection(point: selectedPointCoordinate, pin: selectedPinCoordinate)
    }
}
