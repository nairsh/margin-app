import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

// MARK: PDF outline

/// A hand-written PDF with a two-level outline: Chapter 1 (page 1) > Section 1.1 (page 2), Chapter 2 (page 3) >
/// a web link. CGContext can't write outlines, hence the raw objects.
private func outlinePDF() -> Data {
    let page = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 300] /Resources << >> >>"
    let objects = [
        "<< /Type /Catalog /Pages 2 0 R /Outlines 6 0 R >>",
        "<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 3 >>",
        page, page, page,
        "<< /Type /Outlines /First 7 0 R /Last 9 0 R /Count 4 >>",
        "<< /Title (Chapter 1) /Parent 6 0 R /Next 9 0 R /First 8 0 R /Last 8 0 R /Count 1 /Dest [3 0 R /XYZ 0 300 0] >>",
        "<< /Title (Section 1.1) /Parent 7 0 R /Dest [4 0 R /Fit] >>",
        "<< /Title (Chapter 2) /Parent 6 0 R /Prev 7 0 R /First 10 0 R /Last 10 0 R /Count 1 /Dest [5 0 R /Fit] >>",
        "<< /Title (Website) /Parent 9 0 R /A << /S /URI /URI (https://example.com/) >> >>",
    ]
    var pdf = "%PDF-1.4\n", offsets: [Int] = []
    for (i, body) in objects.enumerated() {
        offsets.append(pdf.utf8.count)
        pdf += "\(i + 1) 0 obj\n\(body)\nendobj\n"
    }
    let xref = pdf.utf8.count
    pdf += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
    for o in offsets {
        let s = String(o)
        pdf += String(repeating: "0", count: 10 - s.count) + s + " 00000 n \n"
    }
    pdf += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
    return Data(pdf.utf8)
}

private func pdfDocument(_ data: Data) throws -> CGPDFDocument {
    try #require(CGDataProvider(data: data as CFData).flatMap { CGPDFDocument($0) })
}

@Test func pdfOutlineReadsTitlesPagesAndNesting() throws {
    let doc = try pdfDocument(outlinePDF())
    #expect(doc.numberOfPages == 3)
    let items = PDFOutline.items(in: doc)
    #expect(items.map(\.title) == ["Chapter 1", "Chapter 2"])
    #expect(items.map(\.pageIndex) == [0, 2])
    #expect(items.first?.children == [OutlineItem(title: "Section 1.1", pageIndex: 1)])
    // A link out of the document has no page (CoreGraphics may also drop it).
    #expect(items.last?.children.allSatisfy { $0.pageIndex == nil } == true)

    // Caps: depth 1 keeps only the top level; 2 items total keeps Chapter 1 and its child.
    #expect(PDFOutline.items(in: doc, maxDepth: 1).allSatisfy { $0.children.isEmpty })
    #expect(PDFOutline.items(in: doc, maxItems: 2) == [OutlineItem(title: "Chapter 1", pageIndex: 0, children: [OutlineItem(title: "Section 1.1", pageIndex: 1)])])
    #expect(PDFOutline.items(in: doc, maxItems: 0).isEmpty)

    // From a file, and a PDF without an outline.
    let url = testTempURL("MarginOutline", suffix: ".pdf", isDirectory: false)
    try outlinePDF().write(to: url)
    #expect(try PDFOutline.items(at: url) == items)
    #expect(PDFOutline.items(in: try pdfDocument(makePDF([Spec()]))).isEmpty)
}

@Test @MainActor func pdfOutlinePagesMapToNotebookPages() throws {
    let store = try freshStore()
    let doc = try store.newNotebook("PDF").doc
    let pages = try doc.insertPDFPages(data: outlinePDF())
    let asset = try #require(pages.first?.pdfBacking?.assetID)
    #expect(doc.notebook.pages(forPDF: asset) == [0: pages[0].id, 1: pages[1].id, 2: pages[2].id])
    // A duplicate shares the PDF page; the original (first in page order) wins. Unknown assets map nothing.
    try doc.duplicatePage(pages[1].id)
    #expect(doc.notebook.pages(forPDF: asset)[1] == pages[1].id)
    #expect(doc.notebook.pages(forPDF: "missing").isEmpty)
}
