import CoreGraphics
import Foundation

/// Whether a PDF page is mostly dark (slides on black, a dark planner). Highlights are then drawn as on dark paper:
/// multiplied with black they would be gone. Measured once per page, from a small picture of it, and kept while the app runs.
/// ponytail: one answer for the whole page. On one that is half dark, highlights show well on the larger part only.
enum PDFBrightness {
    private struct Key: Hashable { let assetID: AssetRef.ID, pageIndex: Int }
    private static let cache = BoundedCache<Key, Bool>(limit: 8192)
    /// The size of the pictures it is measured from.
    static let previewPixels = 256

    /// nil until the page was measured.
    static func isDark(_ ref: PDFPageRef) -> Bool? { cache.get(Key(assetID: ref.assetID, pageIndex: ref.pageIndex)) }

    static func measure(_ ref: PDFPageRef, _ page: CGPDFPage) {
        guard isDark(ref) == nil else { return }
        let size = PDFSupport.displaySize(page), scale = CGFloat(previewPixels) / max(size.width, size.height, 1)
        guard let picture = try? PDFPageRenderer.render(page, rect: CGRect(origin: .zero, size: size), scale: scale) else { return }
        measure(ref, picture)
    }

    static func measure(_ ref: PDFPageRef, _ picture: CGImage) {
        // Half of the points darker than middle grey.
        let side = 64
        var grey = [UInt8](repeating: 255, count: side * side)
        grey.withUnsafeMutableBytes { bytes in
            CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                      bitmapInfo: CGImageAlphaInfo.none.rawValue)?.draw(picture, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        cache.set(Key(assetID: ref.assetID, pageIndex: ref.pageIndex), grey.count { $0 < 128 } * 2 > grey.count)
    }
}

extension PDFPageRenderer {
    /// A small picture of the page, for a placeholder. Afterwards `PageInfo.hasDarkPaper` knows the page.
    public func placeholder(_ ref: PDFPageRef, assetURL: URL) throws -> CGImage {
        let picture = try preview(ref, assetURL: assetURL, maxPixelSize: PDFBrightness.previewPixels)
        PDFBrightness.measure(ref, picture)
        return picture
    }
}
