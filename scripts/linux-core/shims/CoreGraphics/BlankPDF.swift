import Foundation

/// The one PDF case that works here: a file of blank pages, written by `CGContext(consumer:)` and read back for its page
/// count and sizes. Sync and storage tests use such files as fixture data. The reader only opens files this writer made;
/// for any other bytes it crashes, because whether CoreGraphics accepts them is Apple's answer to give.
struct BlankPDF {
    static let mark = "%MarginLinuxBlankPDF"
    var pages: [CGRect] = []

    func encoded() -> Data {
        var out = "%PDF-1.4\n\(Self.mark)\n", offsets: [Int] = []
        func object(_ body: String) { offsets.append(out.utf8.count); out += "\(offsets.count) 0 obj\n\(body)\nendobj\n" }
        object("<< /Type /Catalog /Pages 2 0 R >>")
        object("<< /Type /Pages /Count \(pages.count) /Kids [\(pages.indices.map { "\($0 + 3) 0 R" }.joined(separator: " "))] >>")
        for p in pages {
            object("<< /Type /Page /Parent 2 0 R /Resources << >> /MediaBox [\(p.minX) \(p.minY) \(p.maxX) \(p.maxY)] >>")
        }
        let xref = out.utf8.count
        out += "xref\n0 \(offsets.count + 1)\n0000000000 65535 f \n"
        for o in offsets { out += String(repeating: "0", count: 10 - "\(o)".count) + "\(o) 00000 n \n" }
        out += "trailer\n<< /Size \(offsets.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(out.utf8)
    }

    init() {}
    init(_ data: Data) {
        guard let text = String(data: data, encoding: .utf8), text.hasPrefix("%PDF-1.4\n\(Self.mark)\n"), text.hasSuffix("%%EOF\n") else {
            appleOnly("CGPDFDocument (a PDF not made of blank pages)")
        }
        for part in text.components(separatedBy: "/MediaBox [").dropFirst() {
            let n = part.prefix { $0 != "]" }.split(separator: " ").map { Double($0)! }
            pages.append(CGRect(x: n[0], y: n[1], width: n[2] - n[0], height: n[3] - n[1]))
        }
    }
}
