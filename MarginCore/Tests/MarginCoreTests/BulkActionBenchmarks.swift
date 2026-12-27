import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

/// Things that touch many items at once and run on the main thread. Only with MARGIN_BENCH=1 (`scripts/bench.sh`).
@Suite(.serialized, .enabled(if: benchEnabled, "set MARGIN_BENCH=1 to run benchmarks"))
@MainActor
struct BulkActionBenchmarks {
    private let clock = ContinuousClock()

    /// "Duplicate" on 500 handwritten pages (10 strokes each) and on 500 pages nothing was written on (an imported PDF).
    @Test func benchmarkDuplicateFiveHundredPages() throws {
        for strokes in [10, 0] {
            let root = testTempURL("MarginBench")
            defer { try? FileManager.default.removeItem(at: root) }
            let store = try freshStore(root)
            let doc = try store.newNotebook("Long").doc
            for i in 0..<500 {
                let page = i == 0 ? doc.notebook.pages[0] : try doc.addPage()
                if strokes > 0 { try doc.apply(.add(benchPageElements(seed: i, strokes: strokes)), to: page.id) }
            }
            try doc.save()
            var copy: NotebookSummary!
            let time = try clock.measure { copy = try store.duplicateNotebook(doc.notebook.id) }
            #expect(copy.pageCount == 500)
            print(String(format: "[bench] duplicate 500 pages with %d strokes each: %.0f ms", strokes, ms(time)))
        }
    }

    /// Favorite, move and delete 100 selected notebooks in a library of 2,000.
    @Test func benchmarkActionsOnAHundredNotebooks() throws {
        let root = testTempURL("MarginBench")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try freshStore(root)
        try store.withOneIndexWrite { for i in 0..<2000 { _ = try store.createNotebook(title: "Notebook \(i)", coverColor: .black) } }
        let ids = Set(store.notebooks.prefix(100).map(\.id)), folder = try store.createFolder(name: "Folder")
        let favorite = try clock.measure { try store.toggleFavorite(ids) }
        let move = try clock.measure { try store.moveNotebooks(ids, toFolder: folder.id) }
        let trash = try clock.measure { try store.trashNotebooks(ids) }
        #expect(store.trashedNotebooks.count == 100)
        print(String(format: "[bench] 100 of 2,000 notebooks: favorite %.0f ms, move %.0f ms, delete %.0f ms", ms(favorite), ms(move), ms(trash)))
    }

    /// Letting go of 300 moved strokes on a page of 5,000, then deleting them.
    @Test func benchmarkMovingThreeHundredStrokes() throws {
        let root = testTempURL("MarginBench")
        defer { try? FileManager.default.removeItem(at: root) }
        let doc = try freshStore(root).newNotebook("Dense").doc, page = doc.notebook.pages[0].id
        let all = Array(benchPageElements(seed: 1, strokes: 5000).dropLast())
        try doc.apply(.add(all), to: page)
        let some = all.enumerated().filter { $0.offset % 16 == 0 }.map(\.element).prefix(300)
        var moves: [Double] = []
        for step in 1...20 {
            let moved = some.map { e -> CanvasElement in
                guard case .stroke(var s) = e else { return e }
                s.points = s.points.map { var p = $0; p.x += Float(step); return p }
                return .stroke(s)
            }
            moves.append(ms(try clock.measure { try doc.apply(.update(moved), to: page) }))
        }
        let remove = try clock.measure { try doc.apply(.remove(some.map(\.id)), to: page) }
        #expect(try doc.content(for: page).elements.count == 4700)
        print(String(format: "[bench] 300 of 5,000 strokes: move p50 %.2f ms, delete %.2f ms", moves.sorted()[10], ms(remove)))
    }

    /// The main thread's part of an autosave: `.sync` files, with 20,000 records waiting (sync off for a long time).
    @Test func benchmarkSyncBookkeepingPerSave() throws {
        let root = testTempURL("MarginBench")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try freshStore(root)
        for waiting in [100, 20_000] {
            store.sync.markPending(Set((0..<waiting).map { _ in RecordKey.page(UUID(), UUID()) }))
            try store.sync.persist()
            let known = (0..<20).map { _ in _ = store.sync.tick(); return ms(clock.measure { try? store.sync.persist() }) }
            let new = (0..<20).map { _ in
                store.sync.markPending([.page(UUID(), UUID())]); _ = store.sync.tick()
                return ms(clock.measure { try? store.sync.persist() })
            }
            print(String(format: "[bench] sync bookkeeping per save, %d records waiting: p50 %.2f ms, on a page not waiting yet %.2f ms",
                         waiting, known.sorted()[10], new.sorted()[10]))
        }
    }

    /// Deleting one recording in a notebook of 500 handwritten pages.
    @Test func benchmarkDeleteRecording() throws {
        let root = testTempURL("MarginBench")
        defer { try? FileManager.default.removeItem(at: root) }
        let id = try makeBenchLibrary(root: root, notebooks: 1, pagesEach: 500).notebooks[0].id
        let store = try freshStore(root), audio = root.appending(path: "take.m4a")
        try Data(count: 60 << 20).write(to: audio)   // about an hour
        var recording: AudioRecording!
        let add = try clock.measure { recording = try store.addRecording(notebookID: id, fileAt: audio, startedAt: .now, duration: 3600) }
        let delete = try clock.measure { try store.deleteRecording(recording.id, in: id) }
        print(String(format: "[bench] 60 MB recording, 500 pages: save %.0f ms, delete %.0f ms", ms(add), ms(delete)))
    }
}
