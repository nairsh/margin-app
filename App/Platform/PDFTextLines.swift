import MarginCore
import PDFKit

/// Finds the text under a highlight on a PDF page. PDFKit, not MarginCore's PDF code: it already knows words, columns and
/// lines. A scanned page has no text and finds nothing.
/// ponytail: runs on the main thread, while a highlight is drawn and at pen-up. `prepare` opens the file before that; on
/// another page of it the first highlight still reads that page's text.
@MainActor
final class PDFTextLines {
    private var open: (assetID: String, document: PDFDocument)?

    /// Opens the PDF and reads this page's text in the background, unless a highlight already needed it.
    func prepare(_ ref: PDFPageRef, assetURL: URL) async {
        guard open?.assetID != ref.assetID else { return }
        // Handed over once it is ready: until then only the background task has it.
        struct Ready: @unchecked Sendable { let document: PDFDocument? }
        let ready = await Task.detached(priority: .userInitiated) {
            let document = Self.read(assetURL)
            _ = document?.page(at: ref.pageIndex)?.string
            return Ready(document: document)
        }.value
        guard !Task.isCancelled, open?.assetID != ref.assetID, let document = ready.document else { return }
        open = (ref.assetID, document)
    }

    nonisolated private static func read(_ url: URL) -> PDFDocument? {
        (try? Data(contentsOf: url, options: .alwaysMapped)).flatMap(PDFDocument.init(data:))
    }

    /// The text from one point to the other, a box per line in reading order, in page points; and the ends it was taken
    /// between, put on the line for a drag along one (`TextHighlight.leveled`).
    func text(from: CGPoint, to: CGPoint, on ref: PDFPageRef, assetURL: URL) -> (from: CGPoint, to: CGPoint, lines: [CGRect]) {
        if open?.assetID != ref.assetID {
            open = Self.read(assetURL).map { (ref.assetID, $0) }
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
