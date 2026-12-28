import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

/// What waits for the disk or the main thread in a large library or on a full page. Only with MARGIN_BENCH=1.
@Suite(.serialized, .enabled(if: benchEnabled, "set MARGIN_BENCH=1 to run benchmarks"))
@MainActor
struct LargeLibraryBenchmarks {
    private let clock = ContinuousClock()
    private func median(_ runs: Int, _ body: () throws -> Void) rethrows -> Double {
        try (0..<runs).map { _ in ms(try clock.measure(body)) }.sorted()[runs / 2]
    }

    /// Search results show only once the notebook.json of every notebook with a hit is read: 100 at most.
    @Test func benchmarkPagesOfAHundredNotebooksWithHits() throws {
        let root = testTempURL("MarginBench")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try freshStore(root)
        for i in 0..<100 {
            let doc = try store.newNotebook("Notebook \(i)").doc
            for _ in 0..<49 { try doc.addPage() }
            try doc.save()
        }
        let ids = Set(store.notebooks.map(\.id))
        let search = median(5) { _ = SearchHitPages(rootURL: root, notebooks: ids) }
        let package = LibraryStore.packageURL(rootURL: root, notebookID: ids.first!)
        let open = try median(20) { _ = try Layout.readNotebook(package) }
        print(String(format: "[bench] pages of 100 notebooks with a hit: %.0f ms; one notebook.json of 50 pages: %.2f ms", search, open))
    }

    /// One more stroke on a page of 5,000 that is on screen, so a canvas holds the content before it.
    @Test func benchmarkAStrokeOnAFullPageOnScreen() throws {
        let root = testTempURL("MarginBench")
        defer { try? FileManager.default.removeItem(at: root) }
        let doc = try freshStore(root).newNotebook("Dense").doc, page = doc.notebook.pages[0].id
        try doc.apply(.add(Array(benchPageElements(seed: 1, strokes: 5000).dropLast())), to: page)
        var shown = PageSnapshot(content: try doc.content(for: page), revision: 0, hint: nil)
        let time = try median(40) {
            try doc.apply(.add([inkStroke(4)]), to: page)
            shown = PageSnapshot(content: try doc.content(for: page), revision: doc.pageRevision(for: page), hint: nil)
        }
        #expect(shown.content.elements.count >= 5040)
        print(String(format: "[bench] a stroke on a page of 5,000 that is on screen: %.2f ms", time))
    }
}
