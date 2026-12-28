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
        let password = TestHooks.current.lockedPDF ? [kCGPDFContextUserPassword: "orchard", kCGPDFContextOwnerPassword: "orchard"] as CFDictionary : nil
        guard let context = CGContext(url as CFURL, mediaBox: &box, password) else { throw CocoaError(.fileWriteUnknown) }
        let font = CTFontCreateWithName("Helvetica" as CFString, 28, nil)
        for page in 1...TestHooks.current.pdfPages {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(red: 0.12, green: 0.4, blue: 0.7, alpha: 1))
            context.fill(CGRect(x: 48, y: 660, width: 516, height: 12))
            let text = page == 2 ? "Apricot orchard research" : "Margin reference page \(page)"
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
            context.textPosition = CGPoint(x: 48, y: 700)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        if password != nil {   // unlocking must keep the outline
            let entry: [CFString: Any] = [kCGPDFOutlineTitle: "Apricots", kCGPDFOutlineDestination: 2]
            CGPDFContextSetOutline(context, [kCGPDFOutlineChildren: [entry]] as CFDictionary)
        }
        context.closePDF()
        return url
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
