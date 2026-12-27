import CoreGraphics
import Foundation

public enum PDFError: Error, Equatable, Sendable {
    /// Not a PDF, or too damaged for CoreGraphics to open.
    case unreadable
    /// Needs a password to open. PDFs with only an owner password (print/copy limits) open and are accepted.
    case passwordProtected
    case noPages
    /// `ImagePDF`: not an image.
    case unreadableImage
    /// `ImagePDF`: over `ImagePDF.pixelLimit`.
    case imageTooLarge
    case pageNotFound(Int)
    /// Tile or preview size is zero, not finite, or over `PDFPageRenderer.maxPixelSide`.
    case invalidRenderSize
}

extension PDFError: LocalizedError {
    /// What an import says. The render errors keep the system's generic text.
    public var errorDescription: String? {
        switch self {
        case .unreadable: "This file could not be read as a PDF. It may be damaged."
        case .passwordProtected: "This PDF requires a password. Export an unlocked copy and try again."
        case .noPages: "This PDF has no pages."
        case .unreadableImage: "This file could not be read as an image."
        case .imageTooLarge: "This image is too large. Make a smaller copy and try again."
        case .pageNotFound, .invalidRenderSize: nil
        }
    }
}

/// Opening, measuring and drawing PDF pages with CoreGraphics. No PDFKit: it pulls in UIKit/AppKit.
enum PDFSupport {
    /// Opens and checks a PDF. Parses only the cross-reference table and page tree, never page content.
    static func open(_ provider: CGDataProvider?) throws -> CGPDFDocument {
        guard let provider, let doc = CGPDFDocument(provider) else { throw PDFError.unreadable }
        if !doc.isUnlocked, !doc.unlockWithPassword("") { throw PDFError.passwordProtected }
        guard doc.numberOfPages > 0 else { throw PDFError.noPages }
        return doc
    }

    /// Validates the PDF and returns each page's shown size. Reads page dictionaries only; nothing is rendered.
    static func pageSizes(_ data: Data) throws -> [PageSize] { try pageSizes(CGDataProvider(data: data as CFData)) }

    static func pageSizes(_ provider: CGDataProvider?) throws -> [PageSize] {
        let doc = try open(provider)
        return (1...doc.numberOfPages).map { i in
            guard let page = doc.page(at: i) else { return .letter }
            let size = displaySize(page)
            // A page with an empty crop box can't be shown at its own size; give it a usable one.
            return size.width > 0 && size.height > 0 ? PageSize(width: size.width, height: size.height) : .letter
        }
    }

    /// The crop box as the reader sees it: width and height swap for a page's /Rotate of 90 or 270, and again for an odd
    /// number of the user's extra clockwise quarter turns (`PDFPageRef.rotation`, ADR-028).
    static func displaySize(_ page: CGPDFPage, rotation: Int = 0) -> CGSize {
        let box = page.getBoxRect(.cropBox)
        let turns = PageRotation.normalized(Int(page.rotationAngle) / 90) + PageRotation.normalized(rotation)
        return turns % 2 == 1 ? CGSize(width: box.height, height: box.width) : box.size
    }

    /// From the PDF page's own space (y up, unturned) to page points (origin top-left, y down) in
    /// (0, 0, displaySize(page, rotation:)). Handles /Rotate, the crop box offset, the flip and the user's `rotation`.
    static func transform(_ page: CGPDFPage, rotation: Int) -> CGAffineTransform {
        let size = displaySize(page)
        // Maps the crop box (with the page's own /Rotate) onto the target rect. Same size, so no scaling.
        return page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true)
            .concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height))
            .concatenating(PageRotation.transform(quarterTurns: PageRotation.normalized(rotation), width: size.width, height: size.height))
    }

    /// Draws `page`, turned by `rotation` clockwise quarter turns, into (0, 0, displaySize(page, rotation:)) of a
    /// context that maps page points with y down, the same space `PageRenderer` uses; content outside the crop box is clipped.
    static func draw(_ page: CGPDFPage, rotation: Int = 0, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.concatenate(transform(page, rotation: rotation))
        ctx.clip(to: page.getBoxRect(.cropBox))
        ctx.drawPDFPage(page)
    }
}

extension PDFPageRef {
    /// Where the text and drawing of this PDF page are on the notebook's page.
    public func transform(of page: CGPDFPage) -> CGAffineTransform { PDFSupport.transform(page, rotation: rotation) }
}

extension CGPDFDocument {
    /// Zero-based page lookup that is safe for any stored index (negative, past the end, or Int.max from a bad file).
    func page(index: Int) -> CGPDFPage? {
        index >= 0 && index < numberOfPages ? page(at: index + 1) : nil
    }
}
