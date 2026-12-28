import Foundation
import Testing
@testable import MarginCore

/// Saves that used to run on the main thread (THE-39), and what may happen while one is running now.
/// A save is held on the writer's thread by `Gate`: anything here that waited for it would hang until the gate gives up.
@MainActor struct OffMainSaveTests {
    @MainActor private struct Fixture {
        let root = testTempURL("MarginOffMain")
        let store: LibraryStore, savers: DocumentSavers
        let id: UUID, other: UUID
        let doc: NotebookDocument
        let saver: DocumentSaver
        var page: UUID { doc.notebook.pages[0].id }

        init() async throws {
            store = try freshStore(root)
            savers = DocumentSavers(library: store)
            id = try store.createNotebook(title: "Old", coverColor: .black).id
            other = try store.createNotebook(title: "Other", coverColor: .black).id
            doc = try store.openNotebook(id)
            saver = savers.saver(for: doc)
            await doc.loadUndo()
        }
        @discardableResult func draw(on page: UUID? = nil) throws -> UUID {
            let stroke = inkStroke()
            try doc.apply(.add([stroke]), to: page ?? self.page)
            return stroke.id
        }
        /// Every save stops before it writes a file, until the gate opens.
        func hold() -> Gate {
            let gate = Gate()
            doc.writer.fault = { if $0 == .afterPack { gate.pass() } }
            return gate
        }
        var package: URL { Layout.package(root, id) }
        func onDisk() throws -> Notebook { try Layout.readNotebook(package) }
        func inkOnDisk() throws -> [UUID] {
            try NotebookDocument.readContent(at: Layout.pageFile(package, page), pageID: page).elements.map(\.id)
        }
        /// The title a relaunch would show, from the index alone.
        func titleInIndex() throws -> String? {
            let fresh = try freshStore(root)
            #expect(fresh.lastLoadUsedIndex)
            return fresh.summary(id)?.title
        }
    }

    // MARK: Rename, star, tag, move, trash of an open notebook

    @Test func aChangeInTheLibraryDoesNotWaitForUnsavedPages() async throws {
        let f = try await Fixture()
        let ink = try f.draw()
        let gate = f.hold(), tags = [UUID(), UUID()]
        try f.store.renameNotebook(f.id, to: "New")
        try f.store.setFavorite(f.id, true)
        #expect(await eventually { gate.reached })
        // The save is running. Each change shows at once, and the next builds on it.
        for tag in tags { try f.store.setTags(f.id, #require(f.store.summary(f.id)).tagIDs.union([tag])) }
        let shown = try #require(f.store.summary(f.id))
        #expect(shown.title == "New" && shown.isFavorite && shown.tagIDs == Set(tags))
        #expect(try f.onDisk().title == "Old")
        gate.open()
        #expect(await eventually { f.saver.isOnDisk })
        #expect(!gate.timedOut)
        let saved = try f.onDisk()
        #expect(saved.title == "New" && saved.isFavorite && saved.tagIDs == Set(tags))
        #expect(try f.inkOnDisk() == [ink])
        #expect(f.store.summary(f.id)?.title == "New")
        #expect(try f.titleInIndex() == "New")
    }

    /// A crash now must not leave the index, or the search index, with a title notebook.json doesn't have.
    @Test func filesNeverSayMoreThanTheNotebook() async throws {
        let f = try await Fixture()
        try f.draw()
        let gate = f.hold(), version = f.store.contentVersion
        try f.store.renameNotebook(f.id, to: "New")
        #expect(f.store.contentVersion == version, "search would read the old file and take it for the new one")
        try f.store.setFavorite(f.other, true)   // writes the index
        #expect(try f.titleInIndex() == "Old")
        #expect(f.store.savedNotebooks.first { $0.id == f.id }?.title == "Old")
        #expect(f.store.savedNotebooks.first { $0.id == f.other }?.isFavorite == true)
        gate.open()
        #expect(await eventually { f.saver.isOnDisk })
        #expect(f.store.contentVersion > version)
        #expect(f.store.savedNotebooks == f.store.notebooks)
        #expect(try f.titleInIndex() == "New")
    }

    @Test func aSavedNotebookIsStillChangedBeforeTheCallReturns() async throws {
        let f = try await Fixture()
        try f.store.renameNotebook(f.id, to: "New")
        #expect(try f.onDisk().title == "New")
    }

    /// The first failure is told by the saver, as for ink. After that, whoever makes the change gets the error.
    @Test func aChangeThatCannotBeSavedIsTold() async throws {
        let f = try await Fixture()
        var told = 0
        f.saver.connect { _ in told += 1; return true }
        let ink = try f.draw()
        f.doc.writer.fault = { _ in throw CocoaError(.fileWriteOutOfSpace) }
        try f.store.renameNotebook(f.id, to: "New")
        #expect(await eventually { f.saver.lastError != nil })
        #expect(told == 1)
        #expect(throws: CocoaError.self) { try f.store.setFavorite(f.id, true) }
        #expect(try f.titleInIndex() == "Old")
        f.doc.writer.fault = nil
        #expect(await f.savers.saveAll())
        let saved = try f.onDisk()
        #expect(saved.title == "New" && saved.isFavorite)
        #expect(try f.inkOnDisk() == [ink])
    }

    /// The app is ended in the gap: the last save is synchronous and must hold the change and the ink (THE-11).
    @Test func endingTheAppRightAfterAChangeKeepsIt() async throws {
        let f = try await Fixture()
        let ink = try f.draw()
        try f.store.renameNotebook(f.id, to: "New")
        try f.store.saveBeforeTermination(drafts: [], recordings: [])
        #expect(try f.onDisk().title == "New")
        #expect(try f.inkOnDisk() == [ink])
        #expect(try f.titleInIndex() == "New")
        #expect(await f.saver.save())
        #expect(try f.onDisk().title == "New")
    }

    // MARK: Trash and purge while a save is running

    @Test func trashAndRestoreDuringASaveEndAsAskedLast() async throws {
        let f = try await Fixture()
        let ink = try f.draw()
        let gate = f.hold()
        let running = Task { await f.saver.save() }
        #expect(await eventually { gate.reached })
        try f.store.trashNotebook(f.id)
        #expect(f.store.trashedNotebooks.map(\.id) == [f.id])
        #expect(f.store.closeTrashedEditor(f.id, busy: false, lastEdit: { true }) == .close(trashedHere: true))
        try f.store.restoreNotebook(f.id)
        #expect(f.store.summary(f.id) != nil)
        try f.store.trashNotebook(f.id)
        gate.open()
        #expect(await running.value)
        #expect(await eventually { f.saver.isOnDisk })
        #expect(!gate.timedOut)
        #expect(try f.onDisk().deletedAt != nil)
        #expect(try f.inkOnDisk() == [ink])
        #expect(f.store.trashedNotebooks.map(\.id) == [f.id])
    }

    @Test func aPurgeDuringASaveLeavesNothingAndNoAlert() async throws {
        let f = try await Fixture()
        f.saver.connect { Issue.record("reported: \($0)"); return true }
        try f.draw()
        let gate = f.hold()
        let running = Task { await f.saver.save() }
        #expect(await eventually { gate.reached })
        try f.store.trashNotebook(f.id)
        // The purge waits for the running save on this thread, so another one lets it go on.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { gate.open() }
        try f.store.purgeNotebook(f.id)
        _ = await running.value
        #expect(!gate.timedOut)
        for _ in 0..<50 { await Task.yield() }
        #expect(!FileManager.default.fileExists(atPath: f.package.path))
        #expect(f.store.notebooks.map(\.id) == [f.other] && f.store.trashedNotebooks.isEmpty)
        #expect(f.store.unsavedDocs.isEmpty)
    }

    // MARK: Export

    @Test func anExportWaitsForTheSaveAndHoldsWhatWasDrawnMeanwhile() async throws {
        let f = try await Fixture()
        let first = try f.draw()
        let gate = f.hold()
        let export = Task { try await f.store.savedExportSource(f.id) }
        #expect(await eventually { gate.reached })
        let second = try f.draw()
        _ = try f.doc.addPage()
        #expect(try f.store.currentNotebook(f.id) == f.doc.notebook, "what the export sheet shows needs no save")
        gate.open()
        #expect(try await export.value.notebook == f.doc.notebook)
        #expect(!gate.timedOut && !f.doc.hasUnsavedChanges)
        #expect(try f.inkOnDisk() == [first, second])
    }

    @Test func anExportThatCannotSaveFails() async throws {
        let f = try await Fixture()
        try f.draw()
        f.doc.writer.fault = { _ in throw CocoaError(.fileWriteOutOfSpace) }
        await #expect(throws: CocoaError.self) { _ = try await f.store.savedExportSource(f.id) }
        #expect(f.doc.hasUnsavedChanges)
        let unknown = UUID()
        await #expect(throws: StorageError.notebookNotFound(unknown)) { _ = try await f.store.savedExportSource(unknown) }
    }

    // MARK: Versions of pages that have left memory

    private func versions(_ f: Fixture, _ page: UUID) throws -> [(reason: VersionReason, count: Int)] {
        try PageHistory(dir: NotebookWriter.historyDir(f.package, page), now: .now).records.map { ($0.reason, $0.elementCount) }
    }

    /// Two pages were written on and scrolled away. Leaving reads them again, and a stroke drawn meanwhile is kept.
    @Test func leavingRecordsAVersionOfPagesNoLongerInMemory() async throws {
        // On a busy machine leaving can be done before the stroke's turn comes. That proves nothing: try again.
        for _ in 0..<20 { if try await leavesWhileDrawing() { return } }
        Issue.record("the stroke was never drawn in time")
    }
    /// False, checking nothing, when the stroke came too late.
    private func leavesWhileDrawing() async throws -> Bool {
        let f = try await Fixture()
        let second = try f.doc.addPage().id
        for page in [f.page, second] { for _ in 0..<3 { try f.draw(on: page) } }
        #expect(await f.saver.save())
        f.doc.trimCache(keeping: [])
        var left = false
        let leaving = Task { await f.doc.checkpointInBackground(); left = true; return await f.saver.save() }
        await Task.yield()
        guard !left else { _ = await leaving.value; return false }
        try f.draw(on: second)
        f.saver.edited()
        #expect(await leaving.value)
        #expect(f.saver.isOnDisk)
        #expect(try versions(f, f.page).contains { $0.reason == .close && $0.count == 3 })
        #expect(try versions(f, second).contains { $0.reason == .close && $0.count == 4 })
        #expect(try f.doc.content(for: second).elements.count == 4)
        return true
    }

    /// The five-minute version of a page that was scrolled away. It can't be read: the save goes on without it.
    @Test(arguments: [false, true]) func aLongSessionRecordsPagesNoLongerInMemory(damaged: Bool) async throws {
        let f = try await Fixture()
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        f.doc.now = { clock }
        let second = try f.doc.addPage().id
        try f.draw()
        try await f.doc.saveInBackground()
        f.doc.trimCache(keeping: [])
        if damaged { try Data("{".utf8).write(to: Layout.pageFile(f.package, f.page)) }
        clock += 400
        try f.draw(on: second)
        try await f.doc.saveInBackground()
        #expect(!f.doc.hasUnsavedChanges)
        #expect(try versions(f, f.page).contains { $0.reason == .interval && $0.count == 1 } == !damaged)
    }
}
