import CoreGraphics
import Foundation

/// Rasterises pages of imported PDFs into tiles and previews. Safe to call from any thread.
///
/// Keeps a small LRU of open `CGPDFDocument`s, keyed by asset id. Each one is opened from the
/// package's asset file, memory-mapped, so a 200 MB PDF costs address space, not RAM.
/// CoreGraphics caches decoded fonts and images inside each open document; evicting it (or calling
/// `removeAll()` on a memory warning) is the only way to free that.
///
/// ponytail: one lock guards only the LRU; drawing runs outside it and in parallel, even on the same
/// document (the CATiledLayer pattern). Add a per-document lock if CoreGraphics ever proves unsafe there.
public final class PDFPageRenderer: @unchecked Sendable {
    /// Largest tile or preview side we render (an 8192 px square is 256 MB).
    static let maxPixelSide = 8192

    private let lock = NSLock()
    private let capacity: Int
    /// Most recently used last.
    private var open: [(id: AssetRef.ID, doc: CGPDFDocument)] = []

    public init(capacity: Int = 4) {
        self.capacity = max(1, capacity)
    }

    /// The open document for `assetID`, opened from `url` on first use.
    /// Pass this to `PageRenderer.draw(... pdf:)`; holding it keeps its pages valid while drawing.
    public func document(_ assetID: AssetRef.ID, at url: URL) throws -> CGPDFDocument {
        try lock.withLock {
            if let i = open.firstIndex(where: { $0.id == assetID }) {
                let entry = open.remove(at: i)
                open.append(entry)
                return entry.doc
            }
            // NSData is CFData underneath, so the mapping reaches CoreGraphics without a copy.
            let data = try NSData(contentsOf: url, options: .alwaysMapped)
            let doc = try PDFSupport.open(CGDataProvider(data: data))
            open.append((assetID, doc))
            if open.count > capacity { open.removeFirst() }
            return doc
        }
    }

    /// Closes every open document. Call on memory warnings or when a notebook closes.
    public func removeAll() {
        lock.withLock { open.removeAll() }
    }

    /// Renders `rect` of the page (page points, origin top-left, y down, after `ref.rotation`) at `scale` pixels
    /// per point, on white. The image is `ceil(rect.size * scale)` pixels.
    public func renderTile(_ ref: PDFPageRef, assetURL: URL, rect: CGRect, scale: CGFloat) throws -> CGImage {
        let doc = try document(ref.assetID, at: assetURL)
        guard let page = doc.page(index: ref.pageIndex) else { throw PDFError.pageNotFound(ref.pageIndex) }
        return try withExtendedLifetime(doc) { try Self.render(page, rotation: ref.rotation, rect: rect, scale: scale) }
    }

    /// Whole page whose longer side is `maxPixelSize`. For placeholders and thumbnails.
    public func preview(_ ref: PDFPageRef, assetURL: URL, maxPixelSize: Int) throws -> CGImage {
        let doc = try document(ref.assetID, at: assetURL)
        guard let page = doc.page(index: ref.pageIndex) else { throw PDFError.pageNotFound(ref.pageIndex) }
        let size = PDFSupport.displaySize(page, rotation: ref.rotation)
        let scale = CGFloat(maxPixelSize) / max(size.width, size.height)
        return try withExtendedLifetime(doc) { try Self.render(page, rotation: ref.rotation, rect: CGRect(origin: .zero, size: size), scale: scale) }
    }

    /// `rotation`: the user's extra clockwise quarter turns (`PDFPageRef.rotation`); `rect` is in the turned page.
    static func render(_ page: CGPDFPage, rotation: Int = 0, rect: CGRect, scale: CGFloat) throws -> CGImage {
        let w = rect.width * scale, h = rect.height * scale
        guard w.isFinite, h.isFinite, w > 0, h > 0, w <= CGFloat(maxPixelSide), h <= CGFloat(maxPixelSide) else {
            throw PDFError.invalidRenderSize
        }
        let pw = Int(w.rounded(.up)), ph = Int(h.rounded(.up))
        // Opaque (no alpha) tiles composite faster and the page is white anyway.
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw PDFError.invalidRenderSize }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: pw, height: ph))
        // Bitmap contexts are y up: flip to page points, then move the tile's corner to the origin.
        ctx.translateBy(x: 0, y: CGFloat(ph))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
        PDFSupport.draw(page, rotation: rotation, in: ctx)
        guard let image = ctx.makeImage() else { throw PDFError.invalidRenderSize }
        return image
    }
}
