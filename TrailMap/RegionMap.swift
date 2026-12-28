import Foundation
import CoreLocation

/// A single map region and its vector-tile resources.
///
/// Regions are resolved independently of the GeoPDF library, so adding a new
/// region (for example Glacier National Park) never requires touching the PDF
/// canvas, rebuilding existing regions, or changing any style code. Graphics
/// (colors, widths, labels) live entirely in the shared MapLibre style JSON,
/// not in the tiles, so restyling a map is a style-only change.
struct RegionMapSource: Equatable {
    /// Stable region identifier (matches MapRecord.regionID and catalog IDs).
    var regionID: String
    /// Human-readable display name (stored in the catalog, not the tiles).
    var name: String
    /// Local file:// URL to the region's base.pmtiles (bundle resource or Packs/).
    var pmtilesURL: URL?
    /// Optional terrain PMTiles (hillshade + elevation probing).
    var terrainURL: URL?
    /// Optional contour PMTiles (separate opt-in download).
    var contoursURL: URL?
    /// Coverage bounds, used for viewport framing and location matching.
    var coverageBounds: (west: Double, south: Double, east: Double, north: Double)?
    /// Optional basemap style variant (see `TileMapStyle.json`). `nil` selects
    /// the default Tahoe-style schema. Set when a region's vector tiles were
    /// built by a different pipeline with different source-layer names/fields
    /// (e.g. "glacier" for the raw OSM/NHD extract).
    var styleVariant: String? = nil
    /// Lowest zoom level the PMTiles archive actually contains tiles for.
    /// Fitting or zooming below this renders a blank map, so the map view
    /// clamps its camera to this floor. `0` = no clamp (unknown).
    var minNativeZoom: Double = 0
    /// Highest native tile zoom in the archive (overzoom beyond this is
    /// allowed but blurry). Informational; the view keeps a small overzoom
    /// margin on top of it.
    var maxNativeZoom: Double = 22

    static func == (lhs: RegionMapSource, rhs: RegionMapSource) -> Bool {
        lhs.regionID == rhs.regionID
            && lhs.name == rhs.name
            && lhs.pmtilesURL == rhs.pmtilesURL
            && lhs.terrainURL == rhs.terrainURL
            && lhs.contoursURL == rhs.contoursURL
            && lhs.coverageBounds?.west == rhs.coverageBounds?.west
            && lhs.coverageBounds?.south == rhs.coverageBounds?.south
            && lhs.coverageBounds?.east == rhs.coverageBounds?.east
            && lhs.coverageBounds?.north == rhs.coverageBounds?.north
            && lhs.styleVariant == rhs.styleVariant
            && lhs.minNativeZoom == rhs.minNativeZoom
            && lhs.maxNativeZoom == rhs.maxNativeZoom
    }
}

extension GeoReference {
    /// Create a reference for a vector-tile region from its coverage bounds.
    /// The transform maps normalized box coordinates (0,0)->(south,west) and
    /// (1,1)->(north,east), which is enough for location matching and viewport
    /// storage; vector regions are rendered by MapLibre, not this transform.
    init(bounds: (west: Double, south: Double, east: Double, north: Double),
         box: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) {
        self.box = box
        self.lat0 = bounds.south
        self.lon0 = bounds.west
        self.latX = 0
        self.lonX = bounds.east - bounds.west
        self.latY = bounds.north - bounds.south
        self.lonY = 0
    }
}

/// Registry of map regions and their vector-tile resources.
///
/// Built-in regions are registered at launch. Downloadable region packs add
/// entries when installed (see RegionPackRepository). The registry is the
/// single place a new map name is added — no tile rebuild, no style change.
enum RegionMapRegistry {
    static private(set) var sources: [String: RegionMapSource] = [:]

    static func register(_ source: RegionMapSource) {
        sources[source.regionID] = source
    }

    static func source(for regionID: String?) -> RegionMapSource? {
        guard let regionID else { return nil }
        return sources[regionID]
    }

    static var all: [RegionMapSource] { Array(sources.values).sorted { $0.name < $1.name } }

    /// Style variant registered for a given PMTiles archive, if any. Used by
    /// `TileMapSurface` to pick a schema-matched basemap style without the
    /// call site needing to know about variants.
    static func styleVariant(forPMTiles url: URL) -> String? {
        all.first { $0.pmtilesURL == url }?.styleVariant
    }

    /// Native tile zoom range for a PMTiles archive, used to keep the camera
    /// inside zoom levels that actually contain tiles. Defaults to the full
    /// MapLibre range when the archive isn't a registered region.
    static func nativeZoomRange(forPMTiles url: URL) -> (min: Double, max: Double) {
        guard let source = all.first(where: { $0.pmtilesURL == url }) else { return (0, 22) }
        return (source.minNativeZoom, source.maxNativeZoom)
    }

    /// Register the regions bundled with the app. Called once at launch.
    static func registerBuiltIns() {
        // --- Tahoe / Desolation (existing bundled dev pack) ---
        if let directory = TahoeResources.directory {
            register(RegionMapSource(
                regionID: "tahoe-desolation",
                name: "Tahoe / Desolation",
                pmtilesURL: TahoeResources.vectorMap,
                terrainURL: TahoeResources.terrainTiles,
                contoursURL: TahoeResources.contours,
                coverageBounds: TahoeResources.coverageBounds,
                minNativeZoom: 6,
                maxNativeZoom: 15
            ))
        }
        // --- Glacier National Park (bundled vector region pack) ---
        if let url = Bundle.main.resourceURL?
                .appendingPathComponent("GlacierNationalPark/glacier-national-park-base.pmtiles",
                                        isDirectory: false),
           FileManager.default.fileExists(atPath: url.path) {
            let glacierDirectory = url.deletingLastPathComponent()
            let terrainURL = glacierDirectory.appendingPathComponent("glacier-terrain.pmtiles")
            let contoursURL = glacierDirectory.appendingPathComponent("glacier-contours.pmtiles")
            register(RegionMapSource(
                regionID: "glacier-national-park",
                name: "Glacier National Park",
                pmtilesURL: url,
                terrainURL: FileManager.default.fileExists(atPath: terrainURL.path) ? terrainURL : nil,
                contoursURL: FileManager.default.fileExists(atPath: contoursURL.path) ? contoursURL : nil,
                coverageBounds: (-114.25, 48.40, -113.12, 49.02),
                styleVariant: "glacier",
                // glacier-national-park-base.pmtiles is built at minzoom 6.
                minNativeZoom: 6,
                maxNativeZoom: 15
            ))
        }
    }
}
