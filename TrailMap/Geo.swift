import Foundation
import PDFKit
import CoreLocation
import CoreGraphics

enum MapError: LocalizedError {
    case invalid, noGeo, transform, duplicate
    var errorDescription: String? {
        switch self {
        case .invalid: return "This PDF could not be read."
        case .noGeo: return "This PDF does not contain supported map coordinates."
        case .transform: return "The map coordinates could not be validated."
        case .duplicate: return "This map is already in your library."
        }
    }
}

struct GeoReference: Codable {
    var box: CGRect
    // Coordinates at the lower-left, lower-right and upper-left corners.
    var lat0: Double
    var lon0: Double
    var latX: Double
    var lonX: Double
    var latY: Double
    var lonY: Double

    func point(latitude: Double, longitude: Double) -> CGPoint? {
        let det = latX * lonY - latY * lonX
        guard abs(det) > 1e-15 else { return nil }
        let u = ((latitude-lat0)*lonY - (longitude-lon0)*latY)/det
        let v = (latX*(longitude-lon0) - lonX*(latitude-lat0))/det
        guard u.isFinite, v.isFinite else { return nil }
        return CGPoint(x: box.minX + u*box.width, y: box.minY + v*box.height)
    }
    func contains(_ location: CLLocation) -> Bool {
        guard let p = point(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude) else { return false }
        return box.contains(p)
    }
}

enum GeoParser {
    static func parse(_ url: URL) throws -> GeoReference {
        guard let doc = PDFDocument(url: url), doc.pageCount == 1,
              let page = doc.page(at: 0)?.pageRef else { throw MapError.invalid }
        guard let dict = page.dictionary else { throw MapError.invalid }
        func array(_ dictionary: CGPDFDictionaryRef, _ key: String) -> CGPDFArrayRef? {
            var result: CGPDFArrayRef?
            guard CGPDFDictionaryGetArray(dictionary, key, &result) else { return nil }
            return result
        }
        func numbers(_ a: CGPDFArrayRef) -> [Double] {
            (0..<CGPDFArrayGetCount(a)).compactMap { i in
                var n: CGPDFReal = 0
                return CGPDFArrayGetNumber(a, i, &n) ? Double(n) : nil
            }
        }
        guard let vp = array(dict, "VP"), CGPDFArrayGetCount(vp) == 1 else { throw MapError.noGeo }
        var viewport: CGPDFDictionaryRef?
        guard CGPDFArrayGetDictionary(vp, 0, &viewport), let v = viewport else { throw MapError.noGeo }
        var measure: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(v, "Measure", &measure), let m = measure,
              let b = array(v, "BBox"), let l = array(m, "LPTS"), let g = array(m, "GPTS") else { throw MapError.noGeo }
        var subtype: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(m, "Subtype", &subtype), let subtype = subtype,
              String(cString: subtype) == "GEO" else { throw MapError.noGeo }
        let bounds = numbers(b), rawLocal = numbers(l), ground = numbers(g)
        guard bounds.count == 4, rawLocal.count == ground.count, rawLocal.count >= 8,
              rawLocal.count % 2 == 0, (bounds + rawLocal + ground).allSatisfy({ $0.isFinite }) else { throw MapError.transform }
        let box = CGRect(x: min(bounds[0],bounds[2]), y: min(bounds[1],bounds[3]),
                         width: abs(bounds[2]-bounds[0]), height: abs(bounds[3]-bounds[1]))
        guard box.width > 0, box.height > 0, page.getBoxRect(.mediaBox).contains(box) else { throw MapError.transform }
        // BBox endpoints may be reversed. Preserve their direction when mapping LPTS
        // into the normalized, lower-left-origin PDF rectangle.
        var local = rawLocal
        for i in stride(from: 0, to: local.count, by: 2) {
            if bounds[2] < bounds[0] { local[i] = 1-local[i] }
            if bounds[3] < bounds[1] { local[i+1] = 1-local[i+1] }
        }
        // Fit an affine transform using three non-collinear control points.
        let x0 = local[0], y0 = local[1]
        var i1 = 0, i2 = 0
        outer: for i in 1..<local.count/2 {
            for j in (i+1)..<local.count/2 {
                let d = (local[2*i]-x0)*(local[2*j+1]-y0) - (local[2*j]-x0)*(local[2*i+1]-y0)
                if abs(d) > 1e-10 { i1=i; i2=j; break outer }
            }
        }
        guard i1 != 0 else { throw MapError.transform }
        let ax=local[2*i1]-x0, ay=local[2*i1+1]-y0
        let bx=local[2*i2]-x0, by=local[2*i2+1]-y0
        let d=ax*by-bx*ay
        func fit(_ offset: Int) -> (Double,Double,Double) {
            let base=ground[offset], a=ground[2*i1+offset]-base, b=ground[2*i2+offset]-base
            let x=(a*by-b*ay)/d, y=(ax*b-bx*a)/d
            return (base-x*x0-y*y0,x,y)
        }
        let lat=fit(0), lon=fit(1)
        guard abs(lat.1*lon.2-lat.2*lon.1) > 1e-15 else { throw MapError.transform }
        for i in 0..<local.count/2 {
            let x=local[2*i], y=local[2*i+1]
            guard abs(lat.0+lat.1*x+lat.2*y-ground[2*i]) < 0.0001,
                  abs(lon.0+lon.1*x+lon.2*y-ground[2*i+1]) < 0.0001,
                  abs(ground[2*i]) <= 90, abs(ground[2*i+1]) <= 180 else { throw MapError.transform }
        }
        return GeoReference(box: box, lat0: lat.0, lon0: lon.0, latX: lat.1, lonX: lon.1, latY: lat.2, lonY: lon.2)
    }
}
