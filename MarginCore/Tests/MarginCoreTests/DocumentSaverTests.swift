import Foundation
import Testing
@testable import MarginCore

/// A clock that moves only when a test says so.
@MainActor private final class ManualClock {
    private(set) var now = ContinuousClock.now
    private var sleepers: [UUID: (due: ContinuousClock.Instant, wake: CheckedContinuation<Void, any Error>)] = [:]
    /// When the one waiting timer goes off, in seconds from now.
    var nextWake: Duration? { sleepers.values.map(\.due).min().map { now.duration(to: $0) } }

    func sleep(until due: ContinuousClock.Instant) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled { wake.resume(throwing: CancellationError()) } else { sleepers[id] = (due, wake) }
            }
        } onCancel: {
            Task { @MainActor in self.sleepers.removeValue(forKey: id)?.wake.resume(throwing: CancellationError()) }
        }
    }
    func advance(_ seconds: Double) {
        now += .milliseconds(Int(seconds * 1000))
        for (id, sleeper) in sleepers where sleeper.due <= now { sleepers.removeValue(forKey: id); sleeper.wake.resume() }
    }
}

@MainActor private final class Fixture {
    let store: LibraryStore
    let id: UUID
    let clock = ManualClock()
    /// The app's registry of savers, on the test's clock like `saver(_:)`, and how often it announced a save.
    private(set) lazy var savers = {
        let clock = clock
        let savers = DocumentSavers(library: store, now: { clock.now }, sleep: { try await clock.sleep(until: $0) })
        savers.didSave = { [unowned self] in saves += 1 }
        return savers
    }()
    private(set) var saves = 0

    init() throws {
        store = try freshStore()
        id = try store.createNotebook(title: "Saver", coverColor: .black).id
    }
    func saver(_ document: NotebookDocument) -> DocumentSaver {
        let clock = clock
        return DocumentSaver(document: document, didSave: {}, now: { clock.now }, sleep: { try await clock.sleep(until: $0) })
    }
    @discardableResult func draw(_ document: NotebookDocument) throws -> UUID {
        let stroke = inkStroke()
        try document.apply(.add([stroke]), to: document.notebook.pages[0].id)
        return stroke.id
    }
    /// What a fresh launch would read.
    func idsOnDisk() throws -> [UUID] {
        let document = try freshStore(store.rootURL).openNotebook(id)
        return try document.content(for: document.notebook.pages[0].id).elements.map(\.id)
    }
    /// Makes every save fail, as a full disk would, until repaired.
    func breakDisk() throws -> DamagedFile { try .blocked(Layout.notebookFile(Layout.package(store.rootURL, id))) }
}

@MainActor struct DocumentSaverTests {
    @Test func anEditIsOnDiskAfterThePause() async throws {
        let f = try Fixture()
        let doc = try f.store.openNotebook(f.id), saver = f.saver(doc)
        let ink = try f.draw(doc); saver.edited()
        #expect(await eventually { f.clock.nextWake == .seconds(2) })
        #expect(try f.idsOnDisk().isEmpty)
        f.clock.advance(2)
        #expect(await eventually { !doc.hasUnsavedChanges })
        #expect(try f.idsOnDisk() == [ink])
    }

    /// Strokes 0.4 s apart: a timer that restarts at every stroke never fires.
    @Test func continuousWritingIsSavedWithoutAPause() async throws {
        let f = try Fixture()
        let doc = try f.store.openNotebook(f.id), saver = f.saver(doc)
        for _ in 0..<26 {   // the first stroke lands at 0.4 s, the last at 10.4 s
            saver.gestureActivity(true)
            f.clock.advance(0.4)
            try f.draw(doc); saver.edited()
            saver.gestureActivity(false)
        }
        saver.gestureActivity(true)   // the next stroke has begun, and doesn't stop the save
        #expect(await eventually { !doc.hasUnsavedChanges })
        #expect(try f.idsOnDisk().count == 26)
    }

    /// The stroke under the pen isn't in the document, so a save the user asks for meanwhile holds whole strokes only.
    @Test func aSaveDuringAStrokeWritesTheFinishedOnesAndThePenUpSavesTheRest() async throws {
        let f = try Fixture()
        let doc = try f.store.openNotebook(f.id), saver = f.saver(doc)
        let first = try f.draw(doc); saver.edited()
        saver.gestureActivity(true)
        #expect(await saver.save())
        #expect(saver.isGestureActive)
        #expect(try f.idsOnDisk() == [first])
        let second = try f.draw(doc); saver.edited()
        saver.gestureActivity(false)
        #expect(await eventually { f.clock.nextWake == .seconds(2) })
        f.clock.advance(2)
        #expect(await eventually { !doc.hasUnsavedChanges })
        #expect(try f.idsOnDisk() == [first, second])
    }

    @Test func aFailingSaveIsReportedOnceAndRetriedMoreSlowly() async throws {
        let f = try Fixture()
        let doc = try f.store.openNotebook(f.id), saver = f.saver(doc)
        var reports = 0
        saver.connect { _ in reports += 1; return true }
        let disk = try f.breakDisk()
        let ink = try f.draw(doc)
        #expect(await !saver.save())
        for delay in [2.0, 10, 30, 30] {
            #expect(await eventually { f.clock.nextWake == .seconds(delay) })
            f.clock.advance(delay)
        }
        #expect(await eventually { f.clock.nextWake == .seconds(30) })
        #expect(reports == 1 && saver.lastError != nil && doc.hasUnsavedChanges)
        try disk.repair()
        f.clock.advance(30)
        #expect(await eventually { !doc.hasUnsavedChanges && saver.lastError == nil })
        #expect(try f.idsOnDisk() == [ink])
    }

    private enum Failure: Error { case full, denied }

    /// A Mac window closed right after writing: nobody saw the error, and the next editor must not stay silent.
    @Test func anErrorNobodySawIsShownToTheNextEditor() async throws {
        let f = try Fixture()
        let doc = try f.store.openNotebook(f.id), saver = f.saver(doc)
        doc.writer.fault = { _ in throw Failure.full }
        try f.draw(doc)
        #expect(await !saver.save())   // no editor yet, as when the app goes to the background
        saver.connect { _ in false }   // an editor that is already gone
        #expect(await !saver.save())
        var shown: [String] = []
        saver.connect { shown.append($0); return true }
        #expect(shown.count == 1)
        for _ in 0..<20 { try f.draw(doc); saver.edited(); #expect(await !saver.save()) }
        #expect(shown.count == 1, "20 more failures, no alert loop")
        doc.writer.fault = nil
        #expect(await saver.save())
        saver.connect { shown.append($0); return true }
        #expect(shown.count == 1, "everything is saved: nothing to say")
    }

    @Test func eachDifferentCauseIsReportedOnce() async throws {
        let f = try Fixture()
        let doc = try f.store.openNotebook(f.id), saver = f.saver(doc)
        var reports = 0
        saver.connect { _ in reports += 1; return true }
        try f.draw(doc)
        for (failure, expected) in [(Failure.full, 1), (.full, 1), (.denied, 2), (.full, 2), (.denied, 2)] {
            doc.writer.fault = { _ in throw failure }
            #expect(await !saver.save())
            #expect(reports == expected)
        }
    }

    /// Cocoa's messages name the file, which changes from page to page.
    @Test func theSameCauseWithAnotherFileNameIsNotNew() async throws {
        let f = try Fixture()
        let doc = try f.store.openNotebook(f.id), saver = f.saver(doc)
        var reports = 0
        saver.connect { _ in reports += 1; return true }
        try f.draw(doc)
        for name in ["page1", "page2"] {
            doc.writer.fault = { _ in throw CocoaError(.fileWriteOutOfSpace, userInfo: [NSFilePathErrorKey: name, NSLocalizedDescriptionKey: name]) }
            #expect(await !saver.save())
        }
        #expect(reports == 1)
    }

    /// The tab closed while the disk was full: nothing but the saver's own timer holds it.
    @Test func retriesGoOnWithoutAnEditorUntilSavedThenLetGo() async throws {
        let f = try Fixture()
        let disk: DamagedFile
        weak var saver: DocumentSaver?
        weak var document: NotebookDocument?
        var ink: UUID?
        do {
            let doc = try f.store.openNotebook(f.id), first = f.saver(doc)
            disk = try f.breakDisk()
            ink = try f.draw(doc)
            #expect(await !first.save())
            (saver, document) = (first, doc)
        }
        #expect(await eventually { f.clock.nextWake == .seconds(2) })
        #expect(saver != nil)
        try disk.repair()
        f.clock.advance(2)
        #expect(await eventually { saver == nil && document == nil })
        #expect(try f.idsOnDisk() == [ink])
    }

    @Test func aPurgedNotebookIsNotRetried() async throws {
        let f = try Fixture()
        weak var saver: DocumentSaver?
        do {
            let doc = try f.store.openNotebook(f.id), first = f.saver(doc)
            first.connect { Issue.record("reported: \($0)"); return true }
            try f.draw(doc); first.edited()
            saver = first
        }
        #expect(await eventually { f.clock.nextWake == .seconds(2) })
        try f.store.purgeNotebook(f.id)
        f.clock.advance(2)
        #expect(await eventually { saver == nil })
    }

    // MARK: Queued versions and undo steps (THE-86)

    private func reasonsOnDisk(_ f: Fixture, _ page: UUID) throws -> [VersionReason] {
        try PageHistory(dir: NotebookWriter.historyDir(Layout.package(f.store.rootURL, f.id), page), now: .now).records.map(\.reason)
    }

    /// The app checkpoints when a tab closes or the app goes to the background, often after the last autosave.
    @Test(arguments: [false, true]) func aVersionQueuedAfterTheLastSaveIsWritten(background: Bool) async throws {
        let f = try Fixture()
        let doc = try f.store.openNotebook(f.id), saver = f.savers.saver(for: doc), page = doc.notebook.pages[0].id
        try f.draw(doc); saver.edited()
        #expect(await saver.save())
        #expect(f.saves == 1)
        doc.checkpoint()
        #expect(!doc.hasUnsavedChanges && doc.isUnwritten)
        if background { #expect(await f.savers.saveAll()) } else { #expect(await saver.save()) }
        #expect(try reasonsOnDisk(f, page).contains(.close))
        #expect(!doc.isUnwritten && f.store.unsavedDocs.isEmpty)
        #expect(f.saves == 1, "history stays on this device: no sync for it")
    }

    /// The write running now was captured before the checkpoint, so it can't hold that version.
    @Test func aVersionQueuedDuringASaveIsWrittenToo() async throws {
        let f = try Fixture()
        let doc = try f.store.openNotebook(f.id), saver = f.saver(doc), page = doc.notebook.pages[0].id
        await doc.loadUndo()   // or the extra write for undo.json could cover for a missing one
        try f.draw(doc)
        let gate = Gate()
        doc.writer.fault = { if $0 == .afterNotebook { gate.pass() } }
        let running = Task { await saver.save() }
        #expect(await eventually { gate.reached })
        doc.checkpoint()
        let closing = Task { await saver.save() }
        for _ in 0..<20 { await Task.yield() }   // it is waiting for the running save now
        gate.open()
        #expect(await running.value)
        #expect(await closing.value)
        #expect(try reasonsOnDisk(f, page).contains(.close))
        #expect(!doc.isUnwritten)
    }

    /// Failing history doesn't throw and stays queued: trying until it works would never end.
    @Test func failingHistoryGetsOneTryPerSaveAndNoAlert() async throws {
        let f = try Fixture()
        let doc = try f.store.openNotebook(f.id), saver = f.savers.saver(for: doc), page = doc.notebook.pages[0].id
        saver.connect { Issue.record("reported: \($0)"); return true }
        await doc.loadUndo()
        let history = doc.packageURL.appending(path: "history"), writes = Gate()
        writes.open()
        try Data().write(to: history)   // a file where the folder belongs
        try f.draw(doc)
        doc.writer.fault = { if $0 == .afterNotebook { writes.pass() } }
        #expect(await saver.save())
        #expect(writes.count == 1 && doc.isUnwritten && f.saves == 1)
        #expect(await f.savers.saveAll())
        #expect(writes.count == 2 && doc.isUnwritten && f.saves == 1)
        doc.writer.fault = { _ in throw Failure.full }   // everything is saved: an error here is about history only
        #expect(await f.savers.saveAll())
        #expect(doc.isUnwritten && saver.lastError == nil && f.saves == 1)
        doc.writer.fault = nil
        try FileManager.default.removeItem(at: history)
        #expect(await f.savers.saveAll())
        #expect(try !reasonsOnDisk(f, page).isEmpty)
        #expect(!doc.isUnwritten && f.saves == 1)
    }

    /// A quick edit and save right after opening is ahead of reading undo.json, which has to come first.
    @Test func undoStepsOfTheFirstSaveAreWritten() async throws {
        let f = try Fixture()
        let doc = try f.store.openNotebook(f.id), saver = f.saver(doc)
        try f.draw(doc)
        #expect(await saver.save())
        #expect(UndoFile.read(doc.packageURL, notebook: f.id)?.undo.count == 1)
        #expect(!doc.isUnwritten)
    }

    /// Reading a page's versions saves the document directly. Sync still has to hear about the edit.
    @Test func anEditSavedPastTheSaverStillCountsAsSaved() async throws {
        let f = try Fixture()
        let doc = try f.store.openNotebook(f.id), saver = f.savers.saver(for: doc)
        await doc.loadUndo()   // so nothing is left for the saver to write
        try f.draw(doc); saver.edited()
        try await doc.saveInBackground()
        #expect(f.saves == 0 && !doc.isUnwritten)
        #expect(await saver.save())
        #expect(f.saves == 1)
        #expect(await saver.save())
        #expect(f.saves == 1)
    }

    /// The same after a save through the saver failed.
    @Test func anEditWhoseSaveFailedStillCountsWhenItIsSavedPastTheSaver() async throws {
        let f = try Fixture()
        let doc = try f.store.openNotebook(f.id), saver = f.savers.saver(for: doc)
        await doc.loadUndo()
        try f.draw(doc); saver.edited()
        doc.writer.fault = { _ in throw Failure.full }
        #expect(await !saver.save())
        doc.writer.fault = nil
        try await doc.saveInBackground()
        #expect(f.saves == 0 && !doc.isUnwritten)
        #expect(await saver.save())
        #expect(f.saves == 1)
    }

    /// The failing save had nothing to announce, but the edit made meanwhile has.
    @Test func anEditDuringAFailingHistorySaveIsAnnounced() async throws {
        let f = try Fixture()
        let doc = try f.store.openNotebook(f.id), saver = f.savers.saver(for: doc)
        await doc.loadUndo()
        try f.draw(doc); saver.edited()
        #expect(await saver.save())
        #expect(f.saves == 1)
        doc.checkpoint()
        let gate = Gate()
        doc.writer.fault = { if $0 == .afterNotebook { gate.pass(); throw Failure.full } }
        let running = Task { await saver.save() }
        #expect(await eventually { gate.reached })
        try f.draw(doc); saver.edited()
        gate.open()
        #expect(await !running.value)
        doc.writer.fault = nil
        try await doc.saveInBackground()
        #expect(await saver.save())
        #expect(f.saves == 2)
    }

    // MARK: Letting a document go (THE-43)

    @Test func aDocumentCanGoOnlyWhenEverythingIsWritten() async throws {
        let f = try Fixture()
        let doc = try f.store.openNotebook(f.id), saver = f.saver(doc)
        await doc.loadUndo()
        #expect(saver.isOnDisk)
        try f.draw(doc)
        #expect(!saver.isOnDisk, "unsaved")
        let gate = Gate()
        doc.writer.fault = { if $0 == .afterNotebook { gate.pass() } }
        let running = Task { await saver.save() }
        #expect(await eventually { gate.reached })
        #expect(!saver.isOnDisk, "being written")
        gate.open()
        #expect(await running.value)
        #expect(saver.isOnDisk)
        doc.checkpoint()
        #expect(!saver.isOnDisk, "a queued version")
        #expect(await saver.save())
        #expect(saver.isOnDisk)
        saver.gestureActivity(true)
        #expect(!saver.isOnDisk, "a stroke under the pen")
        saver.gestureActivity(false)
        try f.draw(doc)
        doc.writer.fault = { _ in throw Failure.full }
        #expect(await !saver.save())
        #expect(!saver.isOnDisk, "a failed save")
        doc.writer.fault = nil
        #expect(await saver.save())
        #expect(saver.isOnDisk)
        saver.edited()
        #expect(!saver.isOnDisk, "sync hasn't heard about an edit")
        #expect(await saver.save())
        #expect(saver.isOnDisk)
        try f.store.purgeNotebook(f.id)
        #expect(!saver.isOnDisk, "deleted: `AppSession.pruneTabs` closes it")
    }

    /// undo.json leaves out steps it has no room for, and a failed write of it doesn't fail the save.
    @Test func undoStepsOnlyInMemoryKeepADocument() async throws {
        let f = try Fixture()
        let doc = try f.store.openNotebook(f.id), saver = f.saver(doc)
        await doc.loadUndo()
        let budget = doc.undoFileBudget
        doc.undoFileBudget = 1
        try f.draw(doc)
        #expect(await saver.save())
        #expect(!doc.isUnwritten && !saver.isOnDisk, "no room")
        doc.undoFileBudget = budget
        let file = UndoFile.url(doc.packageURL)
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file.appending(path: "in the way"), withIntermediateDirectories: true)
        try f.draw(doc)
        #expect(await saver.save())
        #expect(!doc.hasUnsavedChanges && doc.isUnwritten && !saver.isOnDisk, "couldn't be written")
        #expect(f.store.unsavedDocs[f.id] === doc, "closing its tab now doesn't lose the steps")
        try FileManager.default.removeItem(at: file)
        #expect(await saver.save())
        #expect(saver.isOnDisk && f.store.unsavedDocs.isEmpty, "tried again without another edit")
        #expect(UndoFile.read(doc.packageURL, notebook: f.id)?.undo.count == 2)
    }

    /// What a hidden tab goes through: let go, then opened again from disk.
    @Test func aDocumentThatWasLetGoComesBackWithItsInkAndUndo() async throws {
        let f = try Fixture()
        weak var old: NotebookDocument?
        let ink: UUID
        do {
            let doc = try f.store.openNotebook(f.id), saver = f.savers.saver(for: doc)
            ink = try f.draw(doc); saver.edited()
            #expect(await f.savers.saveAll())
            #expect(saver.isOnDisk)
            old = doc
        }
        #expect(await eventually { old == nil })
        let doc = try f.store.openNotebook(f.id), page = doc.notebook.pages[0].id
        #expect(f.savers.saver(for: doc).document === doc)
        await doc.loadUndo()
        #expect(try doc.content(for: page).elements.map(\.id) == [ink])
        try doc.undo()
        #expect(try doc.content(for: page).elements.isEmpty)
        try doc.redo()
        #expect(try doc.content(for: page).elements.map(\.id) == [ink])
    }

    // MARK: The registry

    @Test func reopeningAfterAFailedSaveShowsTheUnsavedVersion() async throws {
        let f = try Fixture()
        let disk: DamagedFile
        var ink: UUID?
        do {
            let doc = try f.store.openNotebook(f.id), saver = f.savers.saver(for: doc)
            disk = try f.breakDisk()
            ink = try f.draw(doc)
            #expect(await !saver.save())
            doc.trimCache(keeping: [])
        }
        // notebook.json is unreadable now, so this can only come from memory.
        let reopened = try f.store.openNotebook(f.id)
        #expect(try reopened.content(for: reopened.notebook.pages[0].id).elements.map(\.id) == [ink])
        let saver = f.savers.saver(for: reopened)
        var reports = 0
        saver.connect { _ in reports += 1; return true }
        #expect(reports == 1, "the new editor says at once that this isn't saved")
        #expect(await !saver.save())
        #expect(reports == 1, "and only once")
        try disk.repair()
        #expect(await saver.save())
        #expect(try f.idsOnDisk() == [ink])
    }

    @Test func backgroundingSavesEveryUnsavedNotebook() async throws {
        let f = try Fixture()
        let disk: DamagedFile
        do {
            let doc = try f.store.openNotebook(f.id)
            disk = try f.breakDisk()
            try f.draw(doc)
            #expect(await !f.savers.saver(for: doc).save())
        }
        let other = try f.store.newNotebook("Open").doc
        try f.draw(other)
        #expect(await !f.savers.saveAll())
        #expect(!other.hasUnsavedChanges && f.saves == 1, "one full notebook doesn't stop the others")
        try disk.repair()
        #expect(await f.savers.saveAll())
        #expect(try f.idsOnDisk().count == 1)
        #expect(await f.savers.saveAll())
        #expect(f.saves == 2, "nothing left to save")
    }
}
