import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import MarginCore

/// What stays in memory after it is needed, and work that nobody waits for any more.
@MainActor
struct KeptMemoryTests {
    @Test func aCacheWithACostLimitDropsEntriesBeforeItGoesOver() {
        let cache = BoundedCache<String, Int>(limit: 100, costLimit: 1000) { $0.count }
        for i in 0..<500 { cache.set(String(repeating: "a", count: 90) + "\(i)", i) }
        #expect(cache.size.cost <= 1000 && cache.size.count >= 4)
        #expect(cache.get(String(repeating: "a", count: 90) + "499") == 499, "the newest is always there")
        cache.set("b", 1)
        let before = cache.size.cost
        cache.set("b", 2)
        #expect(cache.size.cost == before && cache.get("b") == 2, "replacing an entry counts it once")
        cache.set(String(repeating: "c", count: 5000), 3)
        #expect(cache.size.count == 1 && cache.get(String(repeating: "c", count: 5000)) == 3, "one that is too big alone still works")
        cache.removeAll()
        #expect(cache.size == (0, 0))
    }

    @Test func aCacheWithoutACostLimitKeepsItsCount() {
        let cache = BoundedCache<Int, Int>(limit: 10)
        for i in 0..<100 { cache.set(i, i) }
        #expect(cache.size.count <= 10 && cache.get(99) == 99)
    }

    /// The JSON of a step that newer ones pushed out of undo.json was kept until the step itself went.
    @Test func stepsThatNoLongerFitInUndoJSONKeepNoJSON() async throws {
        let doc = try freshStore().newNotebook("Undo").doc, page = doc.notebook.pages[0].id
        await doc.loadUndo()
        let strokes = (0..<20).map { _ in inkStroke(3) }
        try doc.apply(.add(strokes), to: page)
        doc.undoFileBudget = 3 * UndoOp.elements(page: page, IDDiff(remove: strokes, insert: [])).estimatedBytes * 2
        for _ in 0..<30 {
            try doc.apply(.update(PageEditing.translate(try doc.content(for: page).elements, dx: 1, dy: 0)), to: page)
            try doc.save()
        }
        #expect(doc.undoSteps.count == 31)
        let kept = doc.undoSteps.filter { $0.jsonBytes > 0 }
        #expect((1...4).contains(kept.count), "\(kept.count) steps keep their JSON")
        #expect((doc.undoSteps.last?.jsonBytes ?? 0) > 0)
        #expect(UndoFile.read(doc.packageURL, notebook: doc.notebook.id)?.undo.count == kept.count)
    }

    /// Leaving a notebook saves, then trims: no later write comes that would drop its page histories.
    @Test func trimmingASavedNotebookDropsItsHistories() throws {
        let doc = try freshStore().newNotebook("History").doc, page = doc.notebook.pages[0].id
        try doc.apply(.add([inkStroke(3)]), to: page)
        doc.checkpoint()
        try doc.save()
        #expect(doc.writer.loadedHistories == 1)
        doc.trimCache(keeping: [])
        #expect(doc.writer.loadedHistories == 0)
        // And they come back.
        try doc.apply(.add([inkStroke(4)]), to: page)
        doc.checkpoint()
        try doc.save()
        #expect(try doc.content(for: page).elements.count == 2)
        #expect(doc.writer.currentHistoryErrors.isEmpty)
    }

    @Test func whatAPDFPageHasToDraw() {
        func parts(_ e: [CanvasElement]) -> [Bool] {
            let p = PageContent(pageID: UUID(), elements: e).partsOverPDF
            return [p.highlights, p.ink]
        }
        let mark = CanvasElement.stroke(Stroke(tool: .highlighter, color: .black, width: 9, points: [StrokePoint(x: 1, y: 1)]))
        #expect(parts([]) == [false, false])
        #expect(parts([mark]) == [true, false])
        #expect(parts([inkStroke(1)]) == [false, true])
        #expect(parts([inkStroke(1), mark]) == [true, true])
        #expect(parts([.image(ImageElement(frame: .zero, assetID: "a"))]) == [false, true])
    }

    // MARK: Shared work

    @Test func workNobodyWaitsForNeverStartsItsNextStep() async throws {
        let shared = SharedTasks<Int, Int>(), finished = Mutex(0)
        let asked = (0..<200).map { i in
            Task { try await shared.value(for: i) {
                for _ in 0..<20 { try Task.checkCancellation(); usleep(1000) }
                finished.withLock { $0 += 1 }
                return i
            } }
        }
        try await Task.sleep(for: .milliseconds(5))
        for task in asked.dropLast(3) { task.cancel() }
        for (i, task) in asked.enumerated().suffix(3) { #expect(try await task.value == i) }
        for task in asked { _ = await task.result }
        #expect(finished.withLock { $0 } < 100, "all 200 before")
    }

    @Test func oneThatStillWaitsKeepsTheWorkAlive() async throws {
        let shared = SharedTasks<String, Int>(), runs = Mutex(0), go = Mutex(false)
        let work: @Sendable () throws -> Int = {
            runs.withLock { $0 += 1 }
            while !go.withLock({ $0 }) { try Task.checkCancellation(); usleep(1000) }
            return 7
        }
        let leaves = Task { try await shared.value(for: "a", work) }, stays = Task { try await shared.value(for: "a", work) }
        try await Task.sleep(for: .milliseconds(50))
        leaves.cancel()
        try await Task.sleep(for: .milliseconds(50))
        go.withLock { $0 = true }
        #expect(try await stays.value == 7)
        #expect(runs.withLock { $0 } == 1)
        _ = await leaves.result
        // Left by everyone, then asked for again: it runs anew instead of failing.
        go.withLock { $0 = false }
        let gone = Task { try await shared.value(for: "a", work) }
        try await Task.sleep(for: .milliseconds(30))
        gone.cancel()
        await #expect(throws: CancellationError.self) { try await gone.value }
        go.withLock { $0 = true }
        #expect(try await shared.value(for: "a", work) == 7)
    }

    // MARK: The first search pass

    /// Someone who writes from launch on saves every few seconds, and each save starts the pass again.
    @Test func aCancelledFirstPassGoesOnWhereItStopped() async throws {
        let root = testTempURL("FirstPass"), store = try freshStore(root)
        var ids: [UUID] = []
        for i in 0..<30 {
            let doc = try store.newNotebook("Notebook \(i)").doc
            try doc.apply(.add([inkStroke(Float(i * 7))]), to: doc.notebook.pages[0].id)
            try doc.save()
            ids.append(doc.notebook.id)
        }
        final class Reads: Sendable {
            let count = Mutex(0), stopAt = Mutex<(Int, @Sendable () -> Void)?>(nil)
            func read() {
                let now = count.withLock { $0 += 1; return $0 }
                if let (at, stop) = stopAt.withLock({ $0 }), at == now { stop() }
            }
        }
        let reads = Reads(), clock = ContinuousClock.now
        let worker = SearchWorker(now: { clock }, readInk: { _, content in reads.read(); return [IndexedWord(text: "ink\(content.elements.count)", rect: .zero)] })
        func pass() async throws -> [(Int, Int)] {
            let steps = Mutex<[(Int, Int)]>([])
            let summaries = store.notebooks
            let task = Task { _ = try await worker.reconcile(root: root, summaries: summaries, inkSpacing: .seconds(30)) { a, b in steps.withLock { $0.append((a, b)) } } }
            reads.stopAt.withLock { $0 = (20, { task.cancel() }) }
            _ = await task.result
            return steps.withLock { $0 }
        }
        _ = try await pass()
        #expect(reads.count.withLock { $0 } == 20)

        // The save that cancelled it: one notebook the pass had read, written on again.
        let done = store.notebooks[3].id, doc = try store.openNotebook(done)
        try doc.apply(.add([inkStroke(5)]), to: doc.notebook.pages[0].id)
        try doc.save()
        let second = try await pass()
        #expect(second.first?.1 ?? 0 <= 12, "goes over what is left and the changed one, not all 30: \(second.first?.1 ?? 0)")
        #expect(try await !worker.search("ink2", notebookID: done).isEmpty)
        for id in ids { #expect(try await !worker.search("ink", notebookID: id).isEmpty) }
        #expect(try await pass().allSatisfy { $0.1 == 0 }, "nothing is left")
    }
}
