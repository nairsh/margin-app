import CoreGraphics
import Foundation

/// Links and outline for an exported PDF (ADR-025, docs/format.md "PDF export"). Worked out from page metadata
/// only (no page file is read), before the first page is drawn. `NotebookExporter.exportPDF` adds them with
/// CoreGraphics' own PDF calls.
///
/// - A link whose target is a page in the exported range becomes a link annotation on its anchor that jumps to a
///   named destination on the target page (at the target rect's top-left corner, or the top of the page). Links to
///   pages outside the range, to a whole notebook, or to other notebooks are left out.
/// - The outline holds the bookmarked pages ("" = "Page N", N in the whole notebook), plus the outline of each
///   imported PDF behind the exported pages, merged by page (a bookmark comes first on a tie).
struct PDFNavigation {
    /// A named destination at `point` (PDF space: y up, origin bottom-left) on the page it is added to.
    struct Destination: Equatable {
        let name: String
        let point: CGPoint
    }

    /// A clickable area (PDF space) on its source page that jumps to the destination called `name`.
    struct Link: Equatable {
        let rect: CGRect
        let name: String
    }

    /// One outline entry. `page` is the 1-based page number in the exported PDF.
    struct Entry: Equatable {
        var title: String
        var page: Int
        var children: [Entry] = []
    }

    /// Keyed by the page's position in the export (0 = the first exported page).
    private(set) var destinations: [Int: [Destination]] = [:]
    private(set) var links: [Int: [Link]] = [:]

    init(notebook: Notebook, range: Range<Int>) {
        let pages = notebook.pages
        let offsets = Self.offsets(notebook, range)
        for (offset, i) in range.enumerated() {
            let page = pages[i]
            let height = NotebookExporter.mediaBox(page).height
            for (k, link) in page.links.enumerated() {
                guard link.target.notebookID == notebook.id, let targetID = link.target.pageID,
                      let target = offsets[targetID], let rect = Self.pdfRect(link.rect, pageHeight: height) else { continue }
                let name = "mg-\(offset + 1)-\(k)"
                let targetBox = NotebookExporter.mediaBox(pages[range.lowerBound + target])
                let point = Self.pdfPoint(link.target.rect, in: targetBox)
                links[offset, default: []].append(Link(rect: rect, name: name))
                destinations[target, default: []].append(Destination(name: name, point: point))
            }
        }
    }

    /// Adds the page's destinations and links. Call between `beginPage` and `endPage`, with the page's default
    /// coordinates (no flip), so the points mean the same whether or not CoreGraphics applies the CTM to them.
    func add(toPage offset: Int, in ctx: CGContext) {
        for d in destinations[offset] ?? [] { ctx.addDestination(d.name as CFString, at: d.point) }
        for l in links[offset] ?? [] { ctx.setDestination(l.name as CFString, for: l.rect) }
    }

    /// Page id → position in the export. A page id that occurs twice keeps its first position.
    private static func offsets(_ notebook: Notebook, _ range: Range<Int>) -> [PageInfo.ID: Int] {
        var out: [PageInfo.ID: Int] = [:]
        for (offset, i) in range.enumerated() where out[notebook.pages[i].id] == nil {
            out[notebook.pages[i].id] = offset
        }
        return out
    }

    /// A y-down page rect as a y-up PDF rect. nil when it isn't finite or has no area (nothing to click).
    static func pdfRect(_ r: CGRect, pageHeight: CGFloat) -> CGRect? {
        let s = r.standardized
        guard s.minX.isFinite, s.minY.isFinite, s.width.isFinite, s.height.isFinite, s.width > 0, s.height > 0 else { return nil }
        return CGRect(x: s.minX, y: pageHeight - s.maxY, width: s.width, height: s.height)
    }

    /// The top-left corner of `target` (y-down page points) in PDF space, kept on the page; the page's top-left
    /// corner when there is no usable rect.
    static func pdfPoint(_ target: CGRect?, in box: CGRect) -> CGPoint {
        guard let r = target?.standardized, r.minX.isFinite, r.minY.isFinite else { return CGPoint(x: 0, y: box.height) }
        let x: CGFloat = min(max(r.minX, 0), box.width)
        let y: CGFloat = min(max(box.height - r.minY, 0), box.height)
        return CGPoint(x: x, y: y)
    }

    // MARK: Outline

    /// The outline for the exported range. `pdfOutline(asset)` gives an imported PDF's own outline (empty when it
    /// has none or can't be read). A PDF entry whose page isn't exported (or that points out of the PDF) is left
    /// out and its children take its place.
    static func outline(notebook: Notebook, range: Range<Int>, pdfOutline: (AssetRef.ID) -> [OutlineItem]) -> [Entry] {
        let pages = notebook.pages
        var bookmarks: [Entry] = []
        var assets: [AssetRef.ID] = []
        var pdfPages: [AssetRef.ID: [Int: Int]] = [:]   // asset → PDF page index → output page number
        for (offset, i) in range.enumerated() {
            let page = pages[i]
            if let title = page.bookmark {
                bookmarks.append(Entry(title: title.isEmpty ? "Page \(i + 1)" : title, page: offset + 1))
            }
            guard let ref = page.pdfBacking else { continue }
            if pdfPages[ref.assetID] == nil { assets.append(ref.assetID) }
            if pdfPages[ref.assetID, default: [:]][ref.pageIndex] == nil {
                pdfPages[ref.assetID, default: [:]][ref.pageIndex] = offset + 1
            }
        }
        var fromPDFs: [Entry] = []
        for asset in assets {
            let mapping: [Int: Int] = pdfPages[asset] ?? [:]
            fromPDFs.append(contentsOf: entries(pdfOutline(asset), mapping, firstPage: range.lowerBound))
        }
        // Top-level entries in output page order (two imported PDFs, or an outline that jumps back); entries on one
        // page keep their own order.
        let ordered: [Entry] = fromPDFs.enumerated().sorted { a, b in
            a.element.page != b.element.page ? a.element.page < b.element.page : a.offset < b.offset
        }.map(\.element)
        return merge(bookmarks, ordered)
    }

    /// `firstPage`: the notebook index of output page 1, for naming untitled entries.
    private static func entries(_ items: [OutlineItem], _ mapping: [Int: Int], firstPage: Int) -> [Entry] {
        var out: [Entry] = []
        for item in items {
            let kids: [Entry] = entries(item.children, mapping, firstPage: firstPage)
            guard let index = item.pageIndex, let page = mapping[index] else {
                out.append(contentsOf: kids)
                continue
            }
            let title: String = item.title.isEmpty ? "Page \(firstPage + page)" : item.title
            out.append(Entry(title: title, page: page, children: kids))
        }
        return out
    }

    /// Bookmarks (in page order) slotted into the PDF entries by page, keeping the PDF entries' own order.
    private static func merge(_ bookmarks: [Entry], _ fromPDFs: [Entry]) -> [Entry] {
        var out: [Entry] = []
        var b = 0
        for entry in fromPDFs {
            while b < bookmarks.count, bookmarks[b].page <= entry.page {
                out.append(bookmarks[b])
                b += 1
            }
            out.append(entry)
        }
        out.append(contentsOf: bookmarks[b...])
        return out
    }

    /// The dictionary `CGPDFContextSetOutline` takes: a root with only children; each entry has a title and a
    /// one-based page number as its destination (CGPDFDocument.h).
    static func dictionary(_ entries: [Entry]) -> CFDictionary {
        let kids: [NSDictionary] = entries.map { node($0) }
        let root = NSMutableDictionary()
        root[kCGPDFOutlineChildren as String] = kids as NSArray
        return root as CFDictionary
    }

    private static func node(_ entry: Entry) -> NSDictionary {
        let d = NSMutableDictionary()
        d[kCGPDFOutlineTitle as String] = entry.title as NSString
        d[kCGPDFOutlineDestination as String] = NSNumber(value: entry.page)
        if !entry.children.isEmpty {
            let kids: [NSDictionary] = entry.children.map { node($0) }
            d[kCGPDFOutlineChildren as String] = kids as NSArray
        }
        return d
    }
}
