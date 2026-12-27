import MarginCore
import PDFKit

/// Finds the text under a highlight on a PDF page. PDFKit, not MarginCore's PDF code: it already knows words, columns and
/// lines. A scanned page has no text and finds nothing.
/// ponytail: runs at pen-up on the main thread; the first highlight on a page reads that page's text.
@MainActor
final class PDFTextLines {
    private var open: (assetID: String, document: PDFDocument)?

    /// The text from one point to the other, a box per line in reading order, in page points; and the ends it was taken
    /// between, put on the line for a drag along one (`TextHighlight.leveled`).
    func text(from: CGPoint, to: CGPoint, on ref: PDFPageRef, assetURL: URL) -> (from: CGPoint, to: CGPoint, lines: [CGRect]) {
        if open?.assetID != ref.assetID {
            open = (try? Data(contentsOf: assetURL, options: .alwaysMapped)).flatMap(PDFDocument.init(data:)).map { (ref.assetID, $0) }
        }
        guard let document = open?.document, ref.pageIndex >= 0, ref.pageIndex < document.pageCount,
              let page = document.page(at: ref.pageIndex), let drawn = page.pageRef else { return (from, to, []) }
        let onPage = ref.transform(of: drawn), inPDF = onPage.inverted()
        var (from, to) = (from, to)
        func line(at point: CGPoint) -> CGRect? { page.selectionForLine(at: point.applying(inPDF)).map { $0.bounds(for: page).applying(onPage) } }
        if let start = line(at: from) { (from, to) = TextHighlight.leveled(from: from, to: to, line: start, endLine: line(at: to)) }
        let lines = page.selection(from: from.applying(inPDF), to: to.applying(inPDF))?.selectionsByLine() ?? []
        return (from, to, lines.map { $0.bounds(for: page).applying(onPage) })
    }

    func close() { open = nil }
}
