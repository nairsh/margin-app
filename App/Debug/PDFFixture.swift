#if DEBUG
import CoreGraphics
import CoreText
import Darwin
import Foundation
import SwiftUI

/// A generated PDF of `-MarginTestPDFPages` pages (≤ 500; 500 is the benchmark), and the memory probe the benchmark reads.
enum PDFFixture {
    /// A 500-page PDF: the app shows memory and thumbnail counts, and opens the PDF as soon as it is imported.
    static var isBenchmark: Bool { TestHooks.current.pdfPages == 500 }

    static func make() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "Orchard.pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { throw CocoaError(.fileWriteUnknown) }
        let font = CTFontCreateWithName("Helvetica" as CFString, 28, nil)
        for page in 1...TestHooks.current.pdfPages {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(red: 0.12, green: 0.4, blue: 0.7, alpha: 1))
            context.fill(CGRect(x: 48, y: 660, width: 516, height: 12))
            let text = page == 2 ? "Apricot orchard research" : "Margin reference page \(page)"
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
            context.textPosition = CGPoint(x: 48, y: 700)
            CTLineDraw(line, context)
            if !isBenchmark { lecture(context) }
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    /// Two paragraphs and a box, so a recording shows a page that looks like a handout.
    private static func lecture(_ context: CGContext) {
        let words = "Plants turn light, water and carbon dioxide into sugar and oxygen. The light reactions take place in the thylakoid membrane and make ATP and NADPH. The Calvin cycle uses both in the stroma to fix carbon. When it is hot and dry, the stomata close, less carbon dioxide gets in and the rate falls. "
        let font = CTFontCreateWithName("Georgia" as CFString, 13, nil)
        let text = NSAttributedString(string: words + words + "\n\n" + words + "\n\nQuestion 1. Explain why the rate falls on a hot day.\n\n\n\nQuestion 2. Name the two products of the light reactions.",
                                      attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        let setter = CTFramesetterCreateWithAttributedString(text)
        CTFrameDraw(CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: CGRect(x: 48, y: 60, width: 516, height: 580), transform: nil), nil), context)
    }

    static var memoryMB: Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : 0
    }
}

/// Memory and tile pages, for the 500-page benchmark.
struct BenchmarkMemory: View {
    let editor: EditorState

    var body: some View {
        if PDFFixture.isBenchmark {
            Text("Memory: \(PDFFixture.memoryMB) MB; tile pages: \(editor.tilePages.count)").accessibilityIdentifier("benchmarkMemory")
        }
    }
}

/// Thumbnail requests and memory, in the large PDF UI test.
struct PageThumbnailProbe: View {
    @MainActor private static var started = 0
    @MainActor static func count() { if PDFFixture.isBenchmark { started += 1 } }

    var body: some View {
        if PDFFixture.isBenchmark {
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                Text("\(Self.started) requests, \(PDFFixture.memoryMB) MB")
                    .font(.caption2).opacity(0.02).allowsHitTesting(false)
                    .accessibilityIdentifier("pageThumbnailProbe")
            }
        }
    }
}
#endif
