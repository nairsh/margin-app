import CoreGraphics
import Foundation

/// One entry of a PDF's table of contents.
public struct OutlineItem: Hashable, Sendable {
    public var title: String
    /// Zero-based page in the PDF. nil when the entry points outside it (a web link, a broken destination).
    /// Map it to a notebook page with `Notebook.pages(forPDF:)`.
    public var pageIndex: Int?
    public var children: [OutlineItem]

    public init(title: String, pageIndex: Int?, children: [OutlineItem] = []) {
        self.title = title
        self.pageIndex = pageIndex
        self.children = children
    }
}

/// Reads a PDF's outline (bookmarks / table of contents) with CoreGraphics' own parser. No PDFKit.
public enum PDFOutline {
    /// A hostile or broken file can nest or repeat entries without end; deeper levels and later entries are dropped.
    public static let defaultMaxDepth = 32
    public static let defaultMaxItems = 10_000

    /// Opens the file memory-mapped. Empty when the PDF has no outline. Throws `PDFError` for unreadable files.
    public static func items(at url: URL) throws -> [OutlineItem] {
        let data = try NSData(contentsOf: url, options: .alwaysMapped)
        return items(in: try PDFSupport.open(CGDataProvider(data: data as CFData)))
    }

    /// Top-level entries in order. `maxItems` counts every entry at every level.
    public static func items(in doc: CGPDFDocument, maxDepth: Int = defaultMaxDepth, maxItems: Int = defaultMaxItems) -> [OutlineItem] {
        guard let outline = doc.outline else { return [] }
        var budget = maxItems
        return children(of: outline as NSDictionary, depth: 0, maxDepth: maxDepth, pageCount: doc.numberOfPages, budget: &budget)
    }

    /// The root has only children; every entry below it has a title and a destination (CGPDFDocument.h).
    private static func children(of node: NSDictionary, depth: Int, maxDepth: Int, pageCount: Int, budget: inout Int) -> [OutlineItem] {
        guard depth < maxDepth, let kids = node[kCGPDFOutlineChildren as String] as? [NSDictionary] else { return [] }
        var out: [OutlineItem] = []
        for kid in kids {
            guard budget > 0 else { break }
            budget -= 1
            // The destination is a one-based page number, or a URL for links out of the document.
            let number = (kid[kCGPDFOutlineDestination as String] as? NSNumber)?.intValue
            let page = number.flatMap { $0 >= 1 && $0 <= pageCount ? $0 - 1 : nil }
            let title = kid[kCGPDFOutlineTitle as String] as? String ?? ""
            out.append(OutlineItem(title: title, pageIndex: page,
                                   children: children(of: kid, depth: depth + 1, maxDepth: maxDepth, pageCount: pageCount, budget: &budget)))
        }
        return out
    }
}
