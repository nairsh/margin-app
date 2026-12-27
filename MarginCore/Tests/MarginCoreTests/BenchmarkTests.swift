import CoreGraphics
import Darwin
import Foundation
import Testing
@testable import MarginCore

/// Benchmarks run only with MARGIN_BENCH=1 (`scripts/bench.sh`), so a normal `swift test` stays fast.
/// Each prints `[bench] name: value unit` lines that bench.sh copies into docs/benchmarks.md.
let benchEnabled = ProcessInfo.processInfo.environment["MARGIN_BENCH"] == "1"

/// Bytes malloc has handed out and not freed. Unlike the task_info footprint (near 0 in a test process, so not
/// printed), it doesn't hide growth behind memory the process freed earlier (the bench library is generated in this same process).
func heapInUseBytes() -> Int {
    var stats = malloc_statistics_t()
    malloc_zone_statistics(nil, &stats)
    return stats.size_in_use
}

/// A handwritten-looking page: `strokes` wavy strokes of 30 points in rows, plus one text box. Deterministic per seed.
func benchPageElements(seed: Int, strokes: Int = 150) -> [CanvasElement] {
    var out: [CanvasElement] = (0..<strokes).map { i in
        let x0 = Float(40 + (i % 15) * 34), y0 = Float(60 + (i / 15) * 48)
        let points = (0..<30).map { j in
            StrokePoint(x: x0 + Float(j), y: y0 + 8 * sin(Float(j + seed + i) * 0.7), pressure: 0.5, timeOffset: Float(j) / 120)
        }
        return .stroke(Stroke(tool: .pen, color: .black, width: 2, points: points))
    }
    out.append(.text(TextElement(frame: CGRect(x: 40, y: 20, width: 500, height: 30), text: "Page \(seed) lecture notes on topic\(seed % 37)")))
    return out
}

@MainActor
func makeBenchLibrary(root: URL, notebooks: Int, pagesEach: Int) throws -> LibraryStore {
    let store = try freshStore(root)
    for n in 0..<notebooks {
        let doc = try store.newNotebook("Bench \(n)").doc
        for p in 0..<pagesEach {
            let page = p == 0 ? doc.notebook.pages[0] : try doc.addPage()
            try doc.apply(.add(benchPageElements(seed: n * pagesEach + p)), to: page.id)
        }
        try doc.save()
    }
    return store
}

@Suite(.serialized, .enabled(if: benchEnabled, "set MARGIN_BENCH=1 to run benchmarks"))
@MainActor
struct Benchmarks {
    /// Launch re-check: the index already matches the library, so the launch pass should find nothing to do.
    @Test func benchmarkLaunchRecheckThousandPages() async throws {
        let root = testTempURL("MarginBench")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeBenchLibrary(root: root, notebooks: 10, pagesEach: 100)
        let index = try SearchIndex(rootURL: root)
        let indexer = SearchIndexer(index: index)
        // Seed the index with the right hashes and no words, so the bench needs no OCR.
        for summary in store.notebooks {
            let doc = try store.openNotebook(summary.id, touch: false)
            try indexer.indexTitle(notebookID: summary.id, title: summary.title)
            for page in doc.notebook.pages {
                let content = try doc.content(for: page.id)
                for source in [SearchSource.typed, .handwriting, .pdf] {
                    if let hash = SearchIndexer.hash(source, page: page, content: content) {
                        try index.upsert(notebookID: summary.id, pageID: page.id, source: source, words: [], hash: hash)
                    }
                }
            }
        }
        let clock = ContinuousClock()
        var read = (0, 0)
        // First pass: no checkpoints yet, so every page is read and hashed (what every launch cost before checkpoints).
        let first = try await clock.measure { read.0 = try await indexer.reindexAll(store) }
        let second = try await clock.measure { read.1 = try await indexer.reindexAll(store) }
        print(String(format: "[bench] launch search re-check, 1000 unchanged pages, no checkpoint (full re-check): %.0f ms, %d pages read", ms(first), read.0))
        print(String(format: "[bench] launch search re-check, 1000 unchanged pages, with checkpoint: %.0f ms, %d pages read", ms(second), read.1))
        #expect(read.0 == 1000 && read.1 == 0)
    }

    /// Open a 500-page handwritten notebook, render its first page, then load every page to get memory per page.
    @Test func benchmarkFiveHundredPageNotebook() async throws {
        let root = testTempURL("MarginBench")
        defer { try? FileManager.default.removeItem(at: root) }
        let id = try makeBenchLibrary(root: root, notebooks: 1, pagesEach: 500).notebooks[0].id
        let clock = ContinuousClock()

        // A fresh store, as on launch: load the library, open the notebook, read and draw page 1 at 2x.
        var doc: NotebookDocument!
        let open = try clock.measure {
            let store = try freshStore(root)
            doc = try store.openNotebook(id, touch: false)
        }
        let page = doc.notebook.pages[0]
        let render = try clock.measure {
            let content = try doc.content(for: page.id)
            _ = PageRenderer.thumbnail(page: page, content: content, maxPixelSize: Int(max(page.size.width, page.size.height) * 2))
        }
        // Memory: growth while every page's content is loaded and kept in the document cache.
        let heap = heapInUseBytes()
        for p in doc.notebook.pages { _ = try doc.content(for: p.id) }
        let heapPerPage = Double(heapInUseBytes() - heap) / Double(doc.notebook.pages.count)
        print(String(format: "[bench] open 500-page notebook (load library + open): %.1f ms", ms(open)))
        print(String(format: "[bench] first page read + render at 2x: %.1f ms", ms(render)))
        print(String(format: "[bench] memory per loaded page (150 strokes x 30 points): heap %.1f KB", heapPerPage / 1024))
        #expect(doc.notebook.pages.count == 500)
    }
}
