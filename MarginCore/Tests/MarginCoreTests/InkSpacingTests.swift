import Foundation
import Testing
@testable import MarginCore

/// THE-78: a page that is being written on isn't read again after every save, and its last stroke is never missed.
@MainActor
@Suite struct InkSpacingTests {
    /// A library, a clock the test moves, and text recognition that answers "ink<number of strokes>".
    @MainActor
    final class Desk {
        final class Shared: @unchecked Sendable {
            private let lock = NSLock()
            private var time = ContinuousClock.now
            private var pages: [UUID] = []
            private var hook: (@Sendable () -> Void)?
            var now: ContinuousClock.Instant { lock.withLock { time } }
            var reads: [UUID] { lock.withLock { pages } }
            func advance(_ seconds: Int) { lock.withLock { time += .seconds(seconds) } }
            func onRead(_ body: (@Sendable () -> Void)?) { lock.withLock { hook = body } }
            func read(_ page: UUID) { lock.withLock { pages.append(page); return hook }?() }
        }

        let root = testTempURL("InkSpacing"), shared = Shared()
        let store: LibraryStore, doc: NotebookDocument
        private(set) var worker: SearchWorker
        var page: UUID { doc.notebook.pages[0].id }

        init() async throws {
            store = try freshStore(root)
            doc = try store.newNotebook("Notes").doc
            worker = Self.worker(shared)
            _ = try await pass() // launch
        }

        static func worker(_ shared: Shared) -> SearchWorker {
            SearchWorker(now: { shared.now }, readInk: { page, content in
                shared.read(page.id)
                return [IndexedWord(text: "ink\(content.elements.count)", rect: .zero)]
            })
        }
        func relaunch() { worker = Self.worker(shared) }

        func write(on page: UUID? = nil) throws {
            try doc.apply(.add([inkStroke(Float.random(in: 0...500))]), to: page ?? self.page)
            try doc.save()
        }
        @discardableResult
        func pass(_ spacing: Duration = .seconds(30)) async throws -> Bool {
            try await worker.reconcile(root: root, summaries: store.notebooks, inkSpacing: spacing) { _, _ in }
        }
        func finds(_ word: String) async throws -> Bool { try await !worker.search(word, notebookID: nil).isEmpty }
    }

    @Test func aPageReadAMomentAgoWaitsAndIsReadLater() async throws {
        let desk = try await Desk()
        try desk.write()
        #expect(try await desk.pass(), "the first read never waits")
        #expect(desk.shared.reads.count == 1)
        #expect(await desk.worker.inkWait == nil)

        desk.shared.advance(5)
        try desk.write()
        #expect(try await !desk.pass(), "nothing was stored, so no \u{201C}finished\u{201D} message")
        #expect(desk.shared.reads.count == 1)
        #expect(await desk.worker.inkWait == .seconds(25))
        #expect(try await desk.finds("ink1"), "the older words stay until then")

        // The follow-up: no save since, the same summaries.
        desk.shared.advance(25)
        #expect(await desk.worker.inkWait == .zero)
        #expect(try await desk.pass())
        #expect(desk.shared.reads.count == 2)
        #expect(await desk.worker.inkWait == nil)
        #expect(try await desk.finds("ink2"))
        #expect(try await !desk.pass(), "nothing is left to do")
        #expect(desk.shared.reads.count == 2)
    }

    @Test func fiveMinutesOfWritingReadThePageEveryHalfMinuteAndEndUpToDate() async throws {
        let desk = try await Desk()
        for _ in 0..<60 { // a save every 5 s
            desk.shared.advance(5)
            try desk.write()
            try await desk.pass()
        }
        #expect(desk.shared.reads.count == 10, "60 before")
        // What the app does afterwards: wait as told, then run a pass, until nothing waits.
        var followUps = 0
        while let wait = await desk.worker.inkWait, followUps < 5 {
            desk.shared.advance(Int(wait.components.seconds))
            try await desk.pass()
            followUps += 1
        }
        #expect(followUps == 1)
        #expect(try await desk.finds("ink60"))
    }

    /// Only text recognition waits. Typed text, erased ink and other pages don't.
    @Test func everythingElseIsUpToDateAtOnce() async throws {
        let desk = try await Desk()
        try desk.write()
        try await desk.pass()
        desk.shared.advance(1)
        try desk.write()
        try desk.doc.apply(.add([typedText("typed")]), to: desk.page)
        let other = try desk.doc.addPage().id
        try desk.write(on: other)
        #expect(try await desk.pass())
        #expect(desk.shared.reads == [desk.page, other])
        #expect(try await desk.finds("typed"))
        #expect(await desk.worker.inkWait == .seconds(29), "the first page still waits")

        try desk.doc.apply(.remove(desk.doc.content(for: desk.page).elements.map(\.id)), to: desk.page)
        try desk.doc.save()
        #expect(try await desk.pass())
        #expect(await desk.worker.inkWait == nil)
        #expect(desk.shared.reads.count == 2)
    }

    /// Erased words must not stay findable: a page only waits while strokes were just added.
    @Test func erasingOneOfTwoWordsIsReadAtOnce() async throws {
        let desk = try await Desk()
        try desk.write(); try desk.write()
        try await desk.pass()
        #expect(try await desk.finds("ink2"))
        desk.shared.advance(1)
        let first = try desk.doc.content(for: desk.page).elements[0].id
        try desk.doc.apply(.remove([first]), to: desk.page)
        try desk.doc.save()
        #expect(try await desk.pass())
        #expect(try await desk.finds("ink1"))
        #expect(try await !desk.finds("ink2"))
        #expect(await desk.worker.inkWait == nil)

        // Undo gives the words back without a read; erasing again is still noticed.
        try desk.doc.undo()
        try desk.doc.save()
        try await desk.pass()
        #expect(try await desk.finds("ink2"))
        #expect(desk.shared.reads.count == 2)
        try desk.doc.apply(.remove([desk.doc.content(for: desk.page).elements[1].id]), to: desk.page)
        try desk.doc.save()
        try await desk.pass()
        #expect(try await !desk.finds("ink2"))

        // Writing after that waits as usual, also when a stroke that was never read is erased again.
        try desk.write(); try desk.write()
        try await desk.pass()
        #expect(await desk.worker.inkWait != nil)
        let reads = desk.shared.reads.count
        try desk.doc.apply(.remove([desk.doc.content(for: desk.page).elements[2].id]), to: desk.page)
        try desk.doc.save()
        try await desk.pass()
        #expect(desk.shared.reads.count == reads)
        #expect(await desk.worker.inkWait != nil)
    }

    /// Moved ink keeps its stroke ids; its words must not stay findable where they were.
    @Test func movedInkIsReadAtOnce() async throws {
        let desk = try await Desk()
        try desk.write()
        try await desk.pass()
        desk.shared.advance(1)
        let moved = try desk.doc.content(for: desk.page).elements[0].moved(by: 40)
        try desk.doc.apply(.update([moved]), to: desk.page)
        try desk.doc.save()
        #expect(try await desk.pass())
        #expect(desk.shared.reads.count == 2)
        #expect(await desk.worker.inkWait == nil)

        // A new colour moves nothing, and writing on still waits.
        try desk.doc.apply(.update([moved.coloured(red)]), to: desk.page)
        try desk.write()
        try await desk.pass()
        #expect(desk.shared.reads.count == 2)
        #expect(await desk.worker.inkWait != nil)
    }

    /// Trashed while it waits, then back: its rows are gone, so waiting would leave the page without any handwriting.
    @Test func aRestoredPageOrNotebookIsReadAtOnce() async throws {
        let desk = try await Desk()
        _ = try desk.doc.addPage()
        let page = desk.page
        try desk.write()
        try await desk.pass()
        try desk.write()
        try await desk.pass()
        try desk.doc.removePage(page)
        try desk.doc.save()
        try await desk.pass()
        #expect(try await !desk.finds("ink1"))
        try desk.doc.undo()
        try desk.doc.save()
        try await desk.pass()
        #expect(try await desk.finds("ink2"))

        try desk.write(on: page)
        try await desk.pass()
        #expect(await desk.worker.inkWait != nil)
        try desk.store.trashNotebook(desk.doc.notebook.id)
        try await desk.pass()
        try desk.store.restoreNotebook(desk.doc.notebook.id)
        try await desk.pass()
        #expect(try await desk.finds("ink3"))
        #expect(await desk.worker.inkWait == nil)
    }

    /// The pass that drops a trashed notebook's rows is cancelled later on, and the notebook comes back before the next.
    @Test func aNotebookRestoredAfterACancelledPassIsReadAgain() async throws {
        let desk = try await Desk()
        try desk.write()
        try await desk.pass()
        #expect(try await desk.finds("ink1"))

        try desk.store.trashNotebook(desk.doc.notebook.id)
        let (other, page) = try desk.store.newNotebook("Other")
        try other.apply(.add([inkStroke(0), inkStroke(50)]), to: page)
        _ = try other.addPage() // cancellation is noticed before the next page
        try other.save()
        desk.shared.onRead { withUnsafeCurrentTask { $0?.cancel() } }
        let cancelled = Task { try await desk.pass() }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        desk.shared.onRead(nil)
        #expect(try await !desk.finds("ink1"))

        try desk.store.restoreNotebook(desk.doc.notebook.id)
        try await desk.pass()
        #expect(try await desk.finds("ink1"))
    }

    /// Search, Ask AI and reflow ask for the newest words.
    @Test func aPassWithoutSpacingReadsTheWaitingPage() async throws {
        let desk = try await Desk()
        try desk.write()
        try await desk.pass()
        try desk.write()
        try await desk.pass()
        #expect(await desk.worker.inkWait == .seconds(30))
        #expect(try await desk.pass(.zero))
        #expect(await desk.worker.inkWait == nil)
        #expect(try await desk.finds("ink2"))
    }

    /// A newer save replaces the follow-up while it runs. The pass after it must still read the page.
    @Test func aCancelledFollowUpLosesNothing() async throws {
        let desk = try await Desk()
        try desk.write()
        try await desk.pass()
        try desk.write()
        try await desk.pass()
        desk.shared.advance(30)
        desk.shared.onRead { withUnsafeCurrentTask { $0?.cancel() } }
        let followUp = Task { try await desk.pass() }
        await #expect(throws: CancellationError.self) { try await followUp.value }
        #expect(try await !desk.finds("ink2"))
        desk.shared.onRead(nil)
        #expect(try await desk.pass())
        #expect(try await desk.finds("ink2"))
    }

    /// The app is closed while a page waits.
    @Test func aRelaunchReadsTheWaitingPage() async throws {
        let desk = try await Desk()
        try desk.write()
        try await desk.pass()
        try desk.write()
        try await desk.pass()
        desk.relaunch()
        #expect(try await desk.pass())
        #expect(try await desk.finds("ink2"))
        #expect(await desk.worker.inkWait == nil)
    }

    @Test func aWaitingPageThatIsDeletedLeavesNothingBehind() async throws {
        let desk = try await Desk()
        _ = try desk.doc.addPage()
        try desk.write()
        try await desk.pass()
        try desk.write()
        try await desk.pass()
        #expect(await desk.worker.inkWait != nil)
        try desk.doc.removePage(desk.page)
        try desk.doc.save()
        try await desk.pass()
        #expect(await desk.worker.inkWait == nil)
        #expect(try await !desk.finds("ink1"))

        try desk.write()
        try await desk.pass()
        try desk.write()
        try await desk.pass()
        #expect(await desk.worker.inkWait != nil)
        try desk.store.trashNotebook(desk.doc.notebook.id)
        try await desk.pass()
        #expect(await desk.worker.inkWait == nil)
        #expect(try await !desk.finds("ink1"))
    }

    @Test func theSpacingGrowsWhenTheDeviceIsHotOrSavingPower() {
        #expect(SearchWorker.inkSpacing(hot: false, lowPower: false) == .seconds(30))
        #expect(SearchWorker.inkSpacing(hot: false, lowPower: true) == .seconds(60))
        #expect(SearchWorker.inkSpacing(hot: true, lowPower: false) == .seconds(120))
        #expect(SearchWorker.inkSpacing(hot: true, lowPower: true) == .seconds(120))
    }
}
