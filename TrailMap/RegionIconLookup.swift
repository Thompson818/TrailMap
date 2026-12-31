import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Canonical-region lookup for the bundled monochrome region icons.
///
/// The keys are intentionally stable region IDs, not user-visible map names.
/// Unknown, missing, and imported regions use the app's existing generic map symbol.
/// This lookup core is platform-neutral; the packed-image decoding and SwiftUI
/// rendering adapter below is compiled only where UIKit image types exist.
enum RegionIconLookup {
    static let fallbackSystemName = "map"

    static func assetName(forRegionID regionID: String?) -> String? {
        switch regionID {
        case "yosemite-national-park":
            return "RegionIconYosemiteNationalPark"
        case "tahoe-desolation":
            return "RegionIconTahoeDesolation"
        case "glacier-national-park":
            return "RegionIconGlacierNationalPark"
        default:
            return nil
        }
    }

    static func invalidate(regionID: String) {
        #if canImport(UIKit)
        iconCacheLock.lock()
        iconCache[regionID.lowercased()] = nil
        iconCacheLock.unlock()
        #endif
    }

    #if canImport(UIKit)
    /// `icon.png` inside the installed pack directory, cached per region so
    /// list rows do not re-read the file on every SwiftUI render pass.
    /// A missing file is cached as a miss; installing or updating a pack
    /// evicts the entry through `invalidate`.
    private static var iconCache: [String: UIImage??] = [:]
    private static let iconCacheLock = NSLock()

    private static func packedIcon(regionID: String) -> UIImage? {
        let key = regionID.lowercased()
        iconCacheLock.lock()
        if let cached = iconCache[key] {
            iconCacheLock.unlock()
            return cached ?? nil
        }
        iconCacheLock.unlock()
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = support.appendingPathComponent("TrailMap/Packs/\(regionID)/icon.png")
        let loaded = UIImage(contentsOfFile: url.path)
        iconCacheLock.lock()
        iconCache[key] = .some(loaded)
        iconCacheLock.unlock()
        return loaded
    }

    /// Returns a template image so callers can apply the established orange tint
    /// with `foregroundStyle`, exactly as they do for SF Symbols.
    /// An icon shipped inside an installed region pack (`icon.png`) wins over
    /// the bundled asset so updated or third-party packs carry their own identity.
    static func image(forRegionID regionID: String?) -> Image {
        if let regionID, let packed = packedIcon(regionID: regionID) {
            return Image(uiImage: packed).renderingMode(.template)
        }
        if let assetName = assetName(forRegionID: regionID) {
            return Image(assetName).renderingMode(.template)
        }
        return Image(systemName: fallbackSystemName).renderingMode(.template)
    }

    /// Square sizing helper for the row/thumbnail sizes called out in the plan
    /// (16, 20, and 28 pt). The image remains decorative; callers keep the map
    /// name as the accessible text and should not give the icon a separate label.
    static func decorativeIcon(forRegionID regionID: String?, pointSize: CGFloat) -> some View {
        image(forRegionID: regionID)
            .resizable()
            .scaledToFit()
            .frame(width: pointSize, height: pointSize)
            .accessibilityHidden(true)
    }
    #endif
}
