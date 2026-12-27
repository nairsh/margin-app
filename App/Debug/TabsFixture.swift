#if DEBUG
import Foundation
import MarginCore

/// Demo plus "Chemistry" and "Research Notes", all opened as tabs (`-MarginTabsFixture`); with `-MarginOutlineTest`
/// the demo gets a three-page PDF with a nested outline instead of two blank pages.
@MainActor enum TabsFixture {
    static func seed(library: LibraryStore, document: NotebookDocument) throws {
        guard TestHooks.current.tabs else { return }
        if TestHooks.current.outline {
            _ = try document.insertPDFPages(data: outlinePDF())
            // Reorder one PDF page: outline mapping must use PDF indices, not notebook offsets.
            try document.movePage(from: 3, to: 1)
        } else {
            _ = try document.addPage()
            _ = try document.addPage()
        }
        try document.save()
        _ = try library.createNotebook(title: "Chemistry", paper: .lined, coverColor: .inkBlue)
        _ = try library.createNotebook(title: "Research Notes", coverColor: .black)
        Prefs.showPages.save(true)
    }

    /// Fixed three-page PDF with a nested outline and each section's title on its page, no PDFKit or external files.
    private static func outlinePDF() -> Data {
        func page(_ content: Int) -> String {
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents \(content) 0 R /Resources << /Font << /F1 10 0 R >> >> >>"
        }
        func text(_ title: String) -> String {
            let stream = "BT /F1 44 Tf 72 680 Td (\(title)) Tj ET"
            return "<< /Length \(stream.utf8.count) >>\nstream\n\(stream)\nendstream"
        }
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R /Outlines 6 0 R >>",
            "<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 3 >>", page(11), page(12), page(13),
            "<< /Type /Outlines /First 7 0 R /Last 9 0 R /Count 3 >>",
            "<< /Title (Introduction) /Parent 6 0 R /Next 9 0 R /First 8 0 R /Last 8 0 R /Count 1 /Dest [3 0 R /Fit] >>",
            "<< /Title (Methods) /Parent 7 0 R /Dest [4 0 R /Fit] >>",
            "<< /Title (Results) /Parent 6 0 R /Prev 7 0 R /Dest [5 0 R /Fit] >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            text("Introduction"), text("Methods"), text("Results")
        ]
        var pdf = "%PDF-1.4\n", offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = pdf.utf8.count
        pdf += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { pdf += String(format: "%010d 00000 n \n", offset) }
        pdf += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(pdf.utf8)
    }
}
#endif
