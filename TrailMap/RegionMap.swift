import Foundation
import CoreLocation
import SQLite3

/// Optional WGS84 coverage, separate from the rectangular acquisition bounds.
/// Producers must supply topologically valid, non-overlapping polygons.
struct RegionFootprint: Codable, Hashable {
    let type: String
    let coordinates: [[[[Double]]]]

    private static let maskExterior = [[-179.9, -85.0], [179.9, -85.0], [179.9, 85.0],
                                       [-179.9, 85.0], [-179.9, -85.0]]
    private static let tolerance = 1e-10

    func fits(_ bounds: RegionPackManifest.Coverage) -> Bool {
        guard type == "MultiPolygon", (1...64).contains(coordinates.count) else { return false }
        var total = 0
        for polygon in coordinates {
            guard !polygon.isEmpty else { return false }
            for ring in polygon {
                total += ring.count
                guard total <= 12_000, ring.count >= 4, ring.first == ring.last,
                      ring.allSatisfy({ point in
                          point.count == 2 && point.allSatisfy(\.isFinite)
                              && point[0] > -179.9 && point[0] < 179.9
                              && point[1] > -85 && point[1] < 85
                              && (bounds.west...bounds.east).contains(point[0])
                              && (bounds.south...bounds.north).contains(point[1])
                      }), abs(Self.signedArea(ring)) > 0 else { return false }
            }
        }
        return true
    }

    private static func signedArea(_ ring: [[Double]]) -> Double {
        let origin = ring[0]
        return zip(ring, ring.dropFirst()).reduce(0) { sum, edge in
            let (a, b) = edge
            return sum + (a[0] - origin[0]) * (b[1] - origin[1]) - (b[0] - origin[0]) * (a[1] - origin[1])
        }
    }

    private enum RingPosition { case inside, outside, boundary }

    private static func position(_ point: [Double], in ring: [[Double]]) -> RingPosition {
        let (x, y) = (point[0], point[1])
        var inside = false
        for (a, b) in zip(ring, ring.dropFirst()) {
            let (dx, dy) = (b[0] - a[0], b[1] - a[1])
            let cross = (x - a[0]) * dy - (y - a[1]) * dx
            if abs(cross) <= tolerance * hypot(dx, dy),
               (min(a[0], b[0]) - tolerance...max(a[0], b[0]) + tolerance).contains(x),
               (min(a[1], b[1]) - tolerance...max(a[1], b[1]) + tolerance).contains(y) { return .boundary }
            if (a[1] > y) != (b[1] > y), x < a[0] + (y - a[1]) * dx / dy { inside.toggle() }
        }
        return inside ? .inside : .outside
    }

    func contains(_ point: [Double]) -> Bool {
        guard point.count == 2, point.allSatisfy(\.isFinite) else { return false }
        return coordinates.contains { polygon in
            guard let shell = polygon.first, Self.position(point, in: shell) != .outside else { return false }
            return !polygon.dropFirst().contains { Self.position(point, in: $0) == .inside }
        }
    }

    /// Split at boundary crossings so routes through concavities or holes
    /// are not reported as fully covered merely because their vertices are.
    func segmentCoverage(_ a: [Double], _ b: [Double]) -> (overlaps: Bool, complete: Bool) {
        guard a.count == 2, b.count == 2, a.allSatisfy(\.isFinite), b.allSatisfy(\.isFinite) else {
            return (false, false)
        }
        if a == b {
            let covered = contains(a)
            return (covered, covered)
        }
        let (dx, dy) = (b[0] - a[0], b[1] - a[1])
        var cuts = [0.0, 1.0]
        for polygon in coordinates {
            for ring in polygon {
                for (p, q) in zip(ring, ring.dropFirst()) {
                    let (rx, ry) = (q[0] - p[0], q[1] - p[1])
                    let denominator = dx * ry - dy * rx
                    if denominator == 0 {
                        let px = p[0] - a[0], py = p[1] - a[1]
                        if abs(px * dy - py * dx) <= Self.tolerance * hypot(dx, dy) {
                            let projection = abs(dx) > abs(dy)
                                ? [px / dx, (q[0] - a[0]) / dx]
                                : [py / dy, (q[1] - a[1]) / dy]
                            cuts.append(contentsOf: projection.filter { (0...1).contains($0) })
                        }
                        continue
                    }
                    let px = p[0] - a[0], py = p[1] - a[1]
                    let t = (px * ry - py * rx) / denominator
                    let u = (px * dy - py * dx) / denominator
                    if (0...1).contains(t), (0...1).contains(u) { cuts.append(t) }
                }
            }
        }
        cuts.sort()
        let endsCovered = contains(a) && contains(b)
        var overlaps = cuts.count > 2 || contains(a) || contains(b)
        var complete = endsCovered
        for (start, end) in zip(cuts, cuts.dropFirst()) where start < end {
            let t = (start + end) / 2
            let covered = contains([a[0] + t * dx, a[1] + t * dy])
            overlaps = overlaps || covered
            complete = complete && covered
        }
        return (overlaps, complete)
    }

    var inverse: RegionFootprint {
        func oriented(_ ring: [[Double]], outer: Bool) -> [[Double]] {
            (Self.signedArea(ring) > 0) == outer ? ring : Array(ring.reversed())
        }
        let innerRings = coordinates.flatMap { Array($0.dropFirst()) }
        var mask = [[Self.maskExterior]] + innerRings.map { [oriented($0, outer: true)] }
        for polygon in coordinates {
            let shell = polygon[0]
            // An island inside another polygon's hole belongs to that hole's
            // mask, rather than overlapping a cutout from the world polygon.
            let owner = innerRings.indices
                .filter { Self.position(shell[0], in: innerRings[$0]) == .inside }
                .min { abs(Self.signedArea(innerRings[$0])) < abs(Self.signedArea(innerRings[$1])) }
            mask[owner.map { $0 + 1 } ?? 0].append(oriented(shell, outer: false))
        }
        return Self(type: "MultiPolygon", coordinates: mask)
    }

    var maskGeoJSON: [String: Any] {
        ["type": "Feature", "properties": [String: String](),
         "geometry": ["type": "MultiPolygon", "coordinates": inverse.coordinates]]
    }
}

/// Optional rendering profile declared by a version-1 region manifest.
/// Unknown optional values are normalized by the source; an unknown tile
/// schema is rejected before a source is registered.
struct RegionRendering: Codable, Equatable {
    var tileSchema: String?
    var relief: String?
    var attribution: String?

    var normalizedTileSchema: String? {
        guard let tileSchema else { return "ranked-v1" }
        switch tileSchema.lowercased() {
        case "ranked-v1": return "ranked-v1"
        case "hydro-v1": return "hydro-v1"
        default: return nil
        }
    }

    var normalizedRelief: String {
        switch relief?.lowercased() {
        case "soft": return "soft"
        case "high-detail": return "high-detail"
        default: return "balanced"
        }
    }
}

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
    /// Pixel dimensions of terrain raster-dem tiles. Existing packs use 256;
    /// Mapterhorn-derived ultralight packs can declare 512 in the manifest.
    var terrainTileSize: Int = 256
    /// Optional contour PMTiles (separate opt-in download).
    var contoursURL: URL?
    /// Coverage bounds, used for viewport framing and location matching.
    var coverageBounds: (west: Double, south: Double, east: Double, north: Double)?
    /// Optional package-owned route catalog database.
    var routesCatalogURL: URL?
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
    /// Optional GeoJSON cartography sidecar declared by the pack manifest.
    var cartographyURL: URL? = nil
    /// Optional GeoPDF basemap retained for PDF-backed library/fallback paths.
    var pdfURL: URL? = nil
    /// Optional manifest rendering profile. When present it supersedes the
    /// legacy `styleVariant` for schema/relief selection.
    var rendering: RegionRendering? = nil
    /// Optional pack revision used to invalidate renderer state when files are
    /// replaced under the same region ID.
    var revision: String? = nil
    var footprint: RegionFootprint? = nil
    var packKind: MapPackKind? = nil
    var generationDate: String? = nil

    /// Resolved vector schema: `ranked-v1` for ranked Tahoe-style tiles and
    /// `hydro-v1` for OSM/NHD hydrography tiles. Manifest rendering wins;
    /// legacy variants map only here for back-compat.
    var resolvedTileSchema: String {
        if let rendering { return rendering.normalizedTileSchema ?? "ranked-v1" }
        return styleVariant == "glacier" || styleVariant == "yosemite" ? "hydro-v1" : "ranked-v1"
    }

    /// Resolved hillshade/relief profile. Unknown optional relief normalizes to
    /// `balanced`; legacy Glacier/Yosemite variants keep their shipped profiles.
    var resolvedRelief: String {
        if let rendering { return rendering.normalizedRelief }
        switch styleVariant {
        case "glacier": return "soft"
        case "yosemite": return "high-detail"
        default: return "balanced"
        }
    }

    /// Attribution declared by the manifest/rendering profile, falling back to
    /// the legacy regional strings and finally a generic OSM credit.
    var resolvedAttribution: String {
        if let attribution = rendering?.attribution?.trimmingCharacters(in: .whitespacesAndNewlines),
           !attribution.isEmpty { return attribution }
        switch styleVariant {
        case "glacier":
            return "Map data © OpenStreetMap contributors · NHD · Elevation © USGS 3DEP / Mapzen Terrarium"
        case "yosemite":
            return "Map data © OpenStreetMap contributors · Elevation © USGS 3DEP / Mapzen Terrarium"
        default:
            return "Map data © OpenStreetMap contributors"
        }
    }

    static func == (lhs: RegionMapSource, rhs: RegionMapSource) -> Bool {
        lhs.regionID == rhs.regionID
            && lhs.name == rhs.name
            && lhs.pmtilesURL == rhs.pmtilesURL
            && lhs.terrainURL == rhs.terrainURL
            && lhs.terrainTileSize == rhs.terrainTileSize
            && lhs.contoursURL == rhs.contoursURL
            && lhs.routesCatalogURL == rhs.routesCatalogURL
            && lhs.cartographyURL == rhs.cartographyURL
            && lhs.pdfURL == rhs.pdfURL
            && lhs.rendering == rhs.rendering
            && lhs.revision == rhs.revision
            && lhs.footprint == rhs.footprint
            && lhs.packKind == rhs.packKind
            && lhs.generationDate == rhs.generationDate
            && lhs.coverageBounds?.west == rhs.coverageBounds?.west
            && lhs.coverageBounds?.south == rhs.coverageBounds?.south
            && lhs.coverageBounds?.east == rhs.coverageBounds?.east
            && lhs.coverageBounds?.north == rhs.coverageBounds?.north
            && lhs.styleVariant == rhs.styleVariant
            && lhs.minNativeZoom == rhs.minNativeZoom
            && lhs.maxNativeZoom == rhs.maxNativeZoom
    }
}

enum MapPackKind: String, Codable, CaseIterable {
    case standard, ultralight
    case thruHike = "thru-hike"

    var supportsRoutes: Bool { self != .ultralight }
}

struct RegionPackManifest: Codable, Identifiable {
    struct Coverage: Codable, Equatable {
        var west: Double
        var south: Double
        var east: Double
        var north: Double
    }

    struct Artifact: Codable, Identifiable {
        enum DependencyValue: Codable {
            case text(String)
            case number(Double)

            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let value = try? container.decode(String.self) {
                    self = .text(value)
                } else if let value = try? container.decode(Double.self) {
                    self = .number(value)
                } else {
                    throw DecodingError.typeMismatch(DependencyValue.self, DecodingError.Context(
                        codingPath: decoder.codingPath, debugDescription: "Expected string or number dependency value"))
                }
            }

            func encode(to encoder: Encoder) throws {
                var container = encoder.singleValueContainer()
                switch self {
                case .text(let value): try container.encode(value)
                case .number(let value): try container.encode(value)
                }
            }

            var textValue: String? {
                if case .text(let value) = self { return value }
                return nil
            }
        }

        var id: String
        var filename: String
        var bytes: Int64
        var sha256: String
        var required: Bool
        var downloadBytes: Int64?
        var installedBytes: Int64?
        var encoding: String?
        var schemaVersion: Int?
        var regionID: String?
        var catalogRevision: String?
        var compatibleMapRevision: String?
        var dependencies: [String: DependencyValue]?
        var minZoom: Double?
        var maxZoom: Double?
        /// Raster DEM pixel dimensions. Existing TrailMap terrain archives are
        /// 256px; Mapterhorn-derived ultralight terrain is commonly 512px.
        var tileSize: Int?
    }

    var schemaVersion: Int
    var regionID: String
    var revision: String
    var name: String
    var coverage: Coverage
    var artifacts: [Artifact]
    var attribution: String?
    var rendering: RegionRendering? = nil
    var footprint: RegionFootprint? = nil
    /// Optional RFC 3339 UTC generation timestamp, independent of the revision.
    var generationDate: String? = nil
    var packKind: MapPackKind? = nil
    var effectivePackKind: MapPackKind { packKind ?? .standard }
    var id: String { regionID }
}

extension RegionPackManifest {
    /// Resolve the declared, already-unpacked files into the app's region
    /// source model. This is deliberately Foundation-only so host-side pack
    /// smoke tests exercise the same role/file rules as installation.
    func mapSource(in directory: URL) -> RegionMapSource? {
        guard schemaVersion == 1,
              !regionID.isEmpty,
              regionID.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil,
              [coverage.west, coverage.south, coverage.east, coverage.north].allSatisfy(\.isFinite),
              (-180...180).contains(coverage.west), (-180...180).contains(coverage.east),
              (-85...85).contains(coverage.south), (-85...85).contains(coverage.north),
              coverage.west < coverage.east, coverage.south < coverage.north else { return nil }
        if let rendering, rendering.tileSchema != nil, rendering.normalizedTileSchema == nil { return nil }
        if let footprint, !footprint.fits(coverage) { return nil }

        func validFilename(_ filename: String) -> Bool {
            !filename.isEmpty && filename == (filename as NSString).lastPathComponent &&
                !filename.hasPrefix(".") && !filename.contains("\\")
        }
        func regularFile(_ url: URL) -> Bool {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey]),
                  values.isRegularFile == true else { return false }
            return true
        }
        func file(for artifact: Artifact) -> URL? {
            guard validFilename(artifact.filename) else { return nil }
            let url = directory.appendingPathComponent(artifact.filename, isDirectory: false)
            return regularFile(url) ? url : nil
        }
        func artifactFile(ids: Set<String>, extensions allowed: Set<String>) -> (url: URL, artifact: Artifact)? {
            for artifact in artifacts where ids.contains(artifact.id) {
                let ext = (artifact.filename as NSString).pathExtension.lowercased()
                guard allowed.contains(ext), let url = file(for: artifact) else { continue }
                return (url, artifact)
            }
            return nil
        }

        let baseIDs: Set<String> = ["map", "basemap", "baseTiles"]
        var vectorBase: (url: URL, artifact: Artifact)?
        var pdfBase: (url: URL, artifact: Artifact)?
        for artifact in artifacts where baseIDs.contains(artifact.id) {
            let ext = (artifact.filename as NSString).pathExtension.lowercased()
            guard ext == "pmtiles" || ext == "pdf", let url = file(for: artifact) else { continue }
            if ext == "pmtiles", vectorBase == nil { vectorBase = (url, artifact) }
            if ext == "pdf", pdfBase == nil { pdfBase = (url, artifact) }
        }
        guard vectorBase != nil || pdfBase != nil else { return nil }
        let base = vectorBase ?? pdfBase!

        var renderingProfile = rendering
        if renderingProfile == nil {
            switch regionID {
            case "glacier-national-park":
                renderingProfile = RegionRendering(tileSchema: "hydro-v1", relief: "soft")
            case "yosemite-national-park":
                renderingProfile = RegionRendering(tileSchema: "hydro-v1", relief: "high-detail")
            default:
                break
            }
        }
        if renderingProfile != nil,
           renderingProfile?.attribution?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            renderingProfile?.attribution = attribution
        } else if renderingProfile == nil, let attribution,
                  !attribution.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            renderingProfile = RegionRendering(attribution: attribution)
        }

        let terrainArtifact = artifactFile(ids: ["terrainTiles", "terrain"], extensions: ["pmtiles"])
        if let tileSize = terrainArtifact?.artifact.tileSize, tileSize != 256 && tileSize != 512 { return nil }
        return RegionMapSource(
            regionID: regionID,
            name: name,
            pmtilesURL: vectorBase?.url,
            terrainURL: terrainArtifact?.url,
            terrainTileSize: terrainArtifact?.artifact.tileSize ?? 256,
            contoursURL: artifactFile(ids: ["contours"], extensions: ["pmtiles"])?.url,
            coverageBounds: (west: coverage.west, south: coverage.south, east: coverage.east, north: coverage.north),
            routesCatalogURL: artifactFile(ids: ["includedRoutes"], extensions: ["sqlite"])?.url,
            styleVariant: nil,
            minNativeZoom: base.artifact.minZoom ?? 0,
            maxNativeZoom: base.artifact.maxZoom ?? 22,
            cartographyURL: artifactFile(ids: ["cartography"], extensions: ["json"])?.url,
            pdfURL: pdfBase?.url,
            rendering: renderingProfile,
            revision: revision,
            footprint: footprint,
            packKind: effectivePackKind,
            generationDate: generationDate
        )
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


private func registeredRoutesCatalogURL(in directory: URL) -> URL? {
    #if DEBUG
    if ProcessInfo.processInfo.arguments.contains("-seed-included-routes") {
        return ensureTestIncludedRouteCatalog()
    }
    #endif
    let url = directory.appendingPathComponent("routes.sqlite")
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
}

#if DEBUG
private func ensureTestIncludedRouteCatalog() -> URL? {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let directory = base.appendingPathComponent("TrailMapUITest", isDirectory: true)
    let url = directory.appendingPathComponent("included-routes.sqlite")
    if FileManager.default.fileExists(atPath: url.path) { return url }
    do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) } catch { return nil }
    var db: OpaquePointer?
    guard sqlite3_open(url.path, &db) == SQLITE_OK else { return nil }
    defer { sqlite3_close(db) }
    let geometry = "[[-120.12,39.02],[-120.11,39.025],[-120.10,39.03]]"
    let profile = "{\"samples\":[{\"distanceMeters\":0,\"elevationMeters\":2300},{\"distanceMeters\":1600,\"elevationMeters\":2450},{\"distanceMeters\":3200,\"elevationMeters\":2300}],\"gainMeters\":250,\"lossMeters\":250,\"distanceMeters\":3200}"
    let sql = """
    PRAGMA user_version=2;
    CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
    CREATE TABLE routes(
      id TEXT PRIMARY KEY, name TEXT NOT NULL, normalized_name TEXT NOT NULL,
      trip_type TEXT NOT NULL CHECK (trip_type IN ('out-and-back','loop','point-to-point')),
      status TEXT NOT NULL CHECK (status='published'),
      distance_m REAL NOT NULL CHECK(distance_m>=0), gain_m REAL NOT NULL CHECK(gain_m>=0), loss_m REAL CHECK(loss_m>=0),
      difficulty TEXT NULL, difficulty_source TEXT NULL, area TEXT NULL, area_source TEXT NULL,
      west REAL NOT NULL, south REAL NOT NULL, east REAL NOT NULL, north REAL NOT NULL,
      start_name TEXT NULL, end_name TEXT NULL, start_lon REAL NULL, start_lat REAL NULL, end_lon REAL NULL, end_lat REAL NULL,
      route_revision INTEGER NOT NULL CHECK(route_revision>0), updated_at TEXT NOT NULL);
    CREATE TABLE route_details(
      route_id TEXT PRIMARY KEY REFERENCES routes(id) ON DELETE CASCADE,
      geometry_encoding TEXT NOT NULL CHECK(geometry_encoding IN ('zlib-json','identity-json')), geometry_blob BLOB NOT NULL,
      profile_encoding TEXT NOT NULL CHECK(profile_encoding IN ('zlib-json','identity-json')), profile_blob BLOB NOT NULL,
      provenance_json TEXT NOT NULL, warnings_json TEXT NOT NULL);
    INSERT INTO meta VALUES
      ('schemaVersion','2'),('regionID','tahoe-desolation'),('catalogRevision','qa-routes-1'),
      ('compatibleMapRevision','qa-map-1'),('generatedAt','2026-12-28T00:00:00Z'),('producer','TrailMap UI tests'),
      ('license','Fixture'),('attribution','Fixture data'),('profileAlgorithm','qa'),('profileSpacingMeters','25'),
      ('verticalDatum','NAVD88'),('dependenciesJson','{}');
    INSERT INTO routes VALUES
      ('qa-included-echo','QA Included Echo','qa included echo','out-and-back','published',3200,250,250,NULL,NULL,NULL,NULL,-120.13,39.01,-120.09,39.04,'Start','End',-120.12,39.02,-120.10,39.03,1,'2026-12-28T00:00:00Z'),
      ('qa-included-loop','QA Included Loop','qa included loop','loop','published',7200,180,180,NULL,NULL,NULL,NULL,-120.13,39.01,-120.09,39.04,'Start','Start',-120.12,39.02,-120.12,39.02,1,'2026-12-28T00:00:00Z');
    INSERT INTO route_details VALUES
      ('qa-included-echo','identity-json','\(geometry)','identity-json','\(profile.replacingOccurrences(of: "'", with: "''"))','{"source":"qa"}','[]'),
      ('qa-included-loop','identity-json','\(geometry)','identity-json','\(profile.replacingOccurrences(of: "'", with: "''"))','{"source":"qa"}','[]');
    """
    guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
        try? FileManager.default.removeItem(at: url)
        return nil
    }
    return url
}
#endif

/// Read-only location of one bundled region resource directory. The storage
/// snapshot owns byte enumeration; this inventory only records the real owner
/// and directory so callers do not reconstruct bundle layout independently.
struct RegionResourceInventory: Equatable {
    var regionID: String
    var name: String
    var directory: URL
}

/// Registry of map regions and their vector-tile resources.
///
/// Built-in regions are registered at launch. Downloadable region packs add
/// entries when installed (see RegionPackRepository). The registry is the
/// single place a new map name is added — no tile rebuild, no style change.
enum RegionMapRegistry {
    static private(set) var sources: [String: RegionMapSource] = [:]
    static private var bundledInventoryByRegion: [String: RegionResourceInventory] = [:]

    static func register(_ source: RegionMapSource) {
        sources[source.regionID] = source
    }

    static func unregister(regionID: String) {
        sources.removeValue(forKey: regionID)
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

    /// Bundled resource locations remain known even when an installed pack with
    /// the same region ID temporarily overrides the active rendering source.
    /// They represent embedded bytes only; installed copies are inventoried by
    /// `OfflinePackStore` separately.
    static var bundledResourceInventories: [RegionResourceInventory] {
        bundledInventoryByRegion.values.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.regionID < $1.regionID : order == .orderedAscending
        }
    }

    private static func registerBuiltIn(_ source: RegionMapSource, directory explicitDirectory: URL? = nil) {
        if let directory = explicitDirectory ?? source.pmtilesURL?.deletingLastPathComponent() {
            bundledInventoryByRegion[source.regionID] = RegionResourceInventory(
                regionID: source.regionID, name: source.name, directory: directory)
        }
        register(source)
    }

    /// Register bundled region packs discovered from immediate resource
    /// directories containing a version-1 `manifest.json`. Directory order is
    /// stabilized by pathname so catalog output does not depend on filesystem
    /// enumeration order.
    static func registerBuiltIns() {
        bundledInventoryByRegion.removeAll()
        guard let root = Bundle.main.resourceURL else { return }
        let keys: [URLResourceKey] = [.isDirectoryKey]
        let directories = ((try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? [])
            .filter { url in (try? url.resourceValues(forKeys: Set(keys)).isDirectory) == true }
            .sorted { $0.path < $1.path }
        let decoder = JSONDecoder()
        for directory in directories {
            let manifestURL = directory.appendingPathComponent("manifest.json", isDirectory: false)
            guard let data = try? Data(contentsOf: manifestURL, options: .mappedIfSafe),
                  let manifest = try? decoder.decode(RegionPackManifest.self, from: data),
                  var source = manifest.mapSource(in: directory) else { continue }
            switch source.regionID {
            case "tahoe-desolation":
                source.routesCatalogURL = registeredRoutesCatalogURL(in: directory) ?? source.routesCatalogURL
                if source.minNativeZoom == 0 { source.minNativeZoom = 6 }
                if source.maxNativeZoom == 22 { source.maxNativeZoom = 15 }
            case "glacier-national-park":
                source.styleVariant = "glacier"
                if source.minNativeZoom == 0 { source.minNativeZoom = 6 }
                if source.maxNativeZoom == 22 { source.maxNativeZoom = 15 }
            case "yosemite-national-park":
                source.styleVariant = "yosemite"
                if source.minNativeZoom == 0 { source.minNativeZoom = 6 }
                if source.maxNativeZoom == 22 { source.maxNativeZoom = 15 }
            default:
                break
            }
            registerBuiltIn(source, directory: directory)
        }
    }
}

/// Selectable vector-map theme. Paint-only QA previews over the existing pack
/// cartography: no typography changes, no pack schema or resource changes, and
/// never a source of layer/feature identity.
enum MapTheme: String, CaseIterable {
    case classic
    case classicOptimized = "classic-optimized"
    case fieldAtlasPro = "field-atlas-pro"
    case classicInverted = "classic-inverted"

    static let preferenceKey = "mapThemeID"

    static func resolved(_ id: String) -> Self { Self(rawValue: id) ?? .classic }

    var title: String {
        switch self {
        case .classic: return "Classic"
        case .classicOptimized: return "Classic Optimized"
        case .fieldAtlasPro: return "Field Atlas Pro"
        case .classicInverted: return "Classic Inverted"
        }
    }

    var palette: MapThemePalette? {
        switch self {
        case .classic:
            return nil
        case .classicOptimized:
            return MapThemePalette(ground: nil, water: nil, road: "#b8c1c7", trail: "#d0a05c", track: "#a3804f",
                                   ink: nil, halo: nil, highlight: nil, shadow: nil, accent: nil, relief: nil)
        case .fieldAtlasPro:
            return MapThemePalette(ground: "#f2e8d3", water: "#a8cdd5", road: "#606467", trail: "#a03f26", track: "#786855",
                                   ink: "#282f27", halo: "#f5efdf", highlight: "#fff9eb", shadow: "#61594c", accent: "#958473",
                                   relief: 0.49, forest: "#c9d4b6", contour: "#987651",
                                   hydroInk: "#245769", trailInk: "#752c1d", campInk: "#345a3a", proDetail: true,
                                   indexContours: true)
        case .classicInverted:
            return MapThemePalette(ground: "#343434", water: "#274b5f", road: "#b8c1c7", trail: "#d0a05c", track: "#a3804f",
                                   ink: nil, halo: "#242424",
                                   highlight: "rgba(178,178,178,0.38)", shadow: "rgba(0,0,0,0.50)", accent: "rgba(92,92,92,0.34)",
                                   relief: 0.72, forest: "#454545", contour: "#c7c7c7", indexContours: true)
        }
    }
}

/// Optional per-theme paint overrides. A nil field keeps the authored pack
/// value, so themes can change as little as a single line color.
struct MapThemePalette: Codable, Equatable {
    var ground: String?
    var water: String?
    var road: String?
    var trail: String?
    var track: String?
    var ink: String?
    var halo: String?
    var highlight: String?
    var shadow: String?
    var accent: String?
    var relief: Double?
    var forest: String?
    var contour: String?
    var hydroInk: String?
    var trailInk: String?
    var campInk: String?
    var proDetail: Bool
    var indexContours: Bool

    init(ground: String? = nil, water: String? = nil, road: String? = nil, trail: String? = nil, track: String? = nil,
         ink: String? = nil, halo: String? = nil, highlight: String? = nil, shadow: String? = nil, accent: String? = nil,
         relief: Double? = nil, forest: String? = nil, contour: String? = nil,
         hydroInk: String? = nil, trailInk: String? = nil, campInk: String? = nil, proDetail: Bool = false,
         indexContours: Bool = false) {
        self.ground = ground
        self.water = water
        self.road = road
        self.trail = trail
        self.track = track
        self.ink = ink
        self.halo = halo
        self.highlight = highlight
        self.shadow = shadow
        self.accent = accent
        self.relief = relief
        self.forest = forest
        self.contour = contour
        self.hydroInk = hydroInk
        self.trailInk = trailInk
        self.campInk = campInk
        self.proDetail = proDetail
        self.indexContours = indexContours
    }
}
