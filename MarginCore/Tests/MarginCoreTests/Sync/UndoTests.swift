import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

// Persisted, id-based undo (ADR-017, docs/history.md "Undo").

/// Everything an undo can change, as JSON: title, page order and info (modifiedAt left out), and each page's ink.
@MainActor
private func undoState(_ doc: NotebookDocument) throws -> Data {
    struct S: Encodable { var title: String; var pages: [PageInfo]; var elements: [[CanvasElement]] }
    let pages = doc.notebook.pages.map { p -> PageInfo in var p = p; p.modifiedAt = .distantPast; return p }
    return try sortedJSON(S(title: doc.notebook.title, pages: pages, elements: try pages.map { try doc.content(for: $0.id).elements }))
}

/// The notebook in a new process.
@MainActor
private func relaunched(_ store: LibraryStore, _ id: UUID) async throws -> NotebookDocument {
    let doc = try freshStore(store.rootURL).openNotebook(id)
    await doc.loadUndo()
    return doc
}

// MARK: One device

@Test @MainActor func everyKindOfUndoSurvivesRelaunch() async throws {
    let store = try freshStore(), (doc, p0) = try store.newNotebook("U")
    await doc.loadUndo()
    let (s1, s2) = (inkStroke(1), inkStroke(2))
    try doc.apply(.add([s1, s2]), to: p0)
    let start = try undoState(doc)

    try doc.apply(.update([s1.moved(by: 5)]), to: p0)
    try doc.apply(.remove([s2.id]), to: p0)
    let p1 = try doc.addPage().id
    try doc.apply(.add([inkStroke(7)]), to: p1)
    try doc.movePage(from: 1, to: 0)
    try doc.setTitle("U2")
    try doc.setPaper(PaperStyle(pattern: .grid), for: p0)
    try doc.setTags([UUID(), UUID()], forPage: p0)
    try doc.setLinks([PageLink(rect: CGRect(x: 1, y: 2, width: 30, height: 10), target: LinkTarget(notebookID: doc.notebook.id, pageID: p1, rect: nil))], forPage: p0)
    try doc.setBookmark("B", forPage: p0)
    try doc.setPaper(PaperStyle(pattern: .dotted), forPages: [p0, p1])   // a batch
    _ = try doc.duplicatePage(p1)
    try doc.removePage(p1)
    let end = try undoState(doc)
    // Leave one entry on the redo stack too.
    try #require(try doc.undo() != nil)
    let afterOneUndo = try undoState(doc)
    try doc.save()

    // The file is what the document holds, with stable bytes.
    let bytes = try Data(contentsOf: UndoFile.url(doc.packageURL))
    let file = try #require(UndoFile.read(doc.packageURL, notebook: doc.notebook.id))
    #expect(file == doc.undoFile())
    #expect(file.undo.count == 13 && file.redo.count == 1)
    #expect(try sortedJSON(file) == bytes)

    let again = try await relaunched(store, doc.notebook.id)
    #expect(again.undoFile() == file)
    #expect(try undoState(again) == afterOneUndo)
    try #require(try again.redo()?.skipped == 0)
    #expect(try undoState(again) == end)
    for _ in 0..<13 { #expect(try again.undo()?.skipped == 0) }
    #expect(try undoState(again) == start)
    try again.undo()   // the first add
    #expect(!again.canUndo)
    try again.redo()
    for _ in 0..<13 { #expect(try again.redo()?.skipped == 0) }
    #expect(try undoState(again) == end)
}

@Test @MainActor func theFirstUndoAfterRelaunchKeepsThePageAsItWas() async throws {
    let store = try freshStore(), (doc, p) = try store.newNotebook("U")
    await doc.loadUndo()
    let s = inkStroke(1)
    try doc.apply(.add([s]), to: p)
    try doc.save()
    let again = try await relaunched(store, doc.notebook.id)
    #expect(try again.undo()?.pageID == p)
    #expect(try again.content(for: p).elements.isEmpty)
    let versions = await again.versions(of: p)
    let baseline = try #require(versions.first { $0.reason == .baseline })
    #expect(try await again.content(of: baseline).elements == [s], "the pre-undo state is in Page History")
}

@Test @MainActor func undoKeepsTheNewest200AndBigEntriesStayInMemory() async throws {
    let store = try freshStore(), (doc, p) = try store.newNotebook("U")
    await doc.loadUndo()
    for i in 0..<201 { try doc.apply(.add([inkStroke(Float(i))]), to: p) }
    try doc.save()
    #expect(UndoFile.read(doc.packageURL, notebook: doc.notebook.id)?.undo.count == 200)

    // An entry over the budget is undoable now but is not written.
    let big = inkStroke(0, points: 2_000)
    doc.undoFileBudget = UndoOp.elements(page: p, IDDiff(remove: [big], insert: [])).estimatedBytes - 1
    try doc.apply(.add([big]), to: p)
    try doc.save()
    let file = try #require(UndoFile.read(doc.packageURL, notebook: doc.notebook.id))
    #expect(!file.undo.isEmpty && !file.undo.contains { $0 == .elements(page: p, IDDiff(remove: [big], insert: [])) })
    try doc.undo()
    #expect(try !doc.content(for: p).elements.contains(big))

    let again = try await relaunched(store, doc.notebook.id)
    #expect(again.undoFile().undo.count == file.undo.count)
}

@Test @MainActor func anUnreadableUndoFileStartsEmptyAndIsReplaced() async throws {
    let store = try freshStore(), (doc, p) = try store.newNotebook("U")
    await doc.loadUndo()
    try doc.apply(.add([inkStroke(1)]), to: p)
    try doc.save()
    let url = UndoFile.url(doc.packageURL)
    let good = try Data(contentsOf: url)
    var newer = try #require(UndoFile.read(doc.packageURL, notebook: doc.notebook.id))
    newer.format = 99
    var other = newer
    other.format = UndoFile.currentFormat
    other.notebook = UUID()
    for bad in [Data("garbage".utf8), good.prefix(good.count / 2), try JSONEncoder().encode(newer), try JSONEncoder().encode(other)] {
        try bad.write(to: url)
        let again = try await relaunched(store, doc.notebook.id)
        #expect(!again.canUndo && !again.canRedo)
        try again.apply(.add([inkStroke(2)]), to: p)
        try again.save()
        #expect(UndoFile.read(again.packageURL, notebook: doc.notebook.id)?.undo.count == 1, "replaced on the next write")
    }
}

@Test @MainActor func anEditBeforeTheUndoFileLoadsGoesOnTop() async throws {
    let store = try freshStore(), (doc, p) = try store.newNotebook("U")
    await doc.loadUndo()
    let (s1, s2, s3) = (inkStroke(1), inkStroke(2), inkStroke(3))
    try doc.apply(.add([s1]), to: p)
    try doc.apply(.add([s2]), to: p)
    try doc.undo()
    try doc.save()
    #expect(UndoFile.read(doc.packageURL, notebook: doc.notebook.id)?.redo.count == 1)

    let again = try freshStore(store.rootURL).openNotebook(doc.notebook.id)   // the read is still running
    try again.apply(.add([s3]), to: p)
    await again.loadUndo()
    #expect(!again.canRedo, "stored redo is dropped after a new edit")
    try again.save()
    let third = try await relaunched(store, doc.notebook.id)
    try third.undo()
    #expect(try third.content(for: p).elements == [s1])
    try third.undo()
    #expect(try third.content(for: p).elements.isEmpty)
    #expect(!third.canUndo)
}

@Test @MainActor func versionsFileIsFormat2OnlyWhileAnUndoSkippedVersionExists() {
    func record(_ reason: VersionReason) -> VersionRecord {
        VersionRecord(id: UUID(), at: .now, reason: reason, elementCount: 0, paper: .blank, chunks: Data())
    }
    #expect(HistoryFormat.versionsFormat(for: [record(.pause), record(.close)]) == 1)
    #expect(HistoryFormat.versionsFormat(for: [record(.pause), record(.undoSkipped)]) == 2)
    #expect(HistoryFormat.versionsFormat(for: []) == 1)
}

// MARK: Two devices

/// B runs an hour ahead, so A's undo is accepted there only if its stamps are newer than what it saw.
@MainActor
private func devices() async throws -> TwoDevices { try await TwoDevices(bAhead: 3_600_000) }

@MainActor
private func same(_ d: TwoDevices) throws -> Bool { try undoState(d.a) == undoState(d.b) }

@Test @MainActor func undoAndRedoReportOnlyVersionsKeptByThatStep() async throws {
    let d = try await devices()
    let stroke = inkStroke(1)
    try d.onA(.add([stroke]))
    try d.toB()
    try d.onB(.update([stroke.moved(by: 20)]))
    try d.toA()
    let skippedInk = try #require(try d.a.undo())
    #expect(skippedInk.skipped == 1 && skippedInk.kept == 1)
    try d.a.setTitle("Local title")
    #expect(try d.a.undo()?.kept == 0, "a prior step's capture must not be reported again")
    #expect(try d.a.redo()?.kept == 0)
    try d.toB()
    try d.b.setTitle("Remote title")
    try d.toA()
    let skippedTitle = try #require(try d.a.undo())
    #expect(skippedTitle.skipped == 1 && skippedTitle.kept == 0)
}

@Test @MainActor func undoingAMoveKeepsARemoteRecolour() async throws {
    let d = try await devices()
    let s = inkStroke(1)
    try d.onA(.add([s]))
    try d.toB()
    try d.onA(.update([s.moved(by: 20)]))
    try d.onB(.update([s.coloured(red)]))
    try d.toA()
    try d.toB()
    #expect(try d.a.undo()?.skipped == 0)
    #expect(try d.ink == [s.coloured(red)], "the move is undone, the colour kept")
    // b runs an hour ahead: the undo's geometry stamp is still newer than the style stamp b wrote.
    let meta = try #require(try d.a.content(for: d.page).sync?.meta[s.id])
    #expect(meta.gs > meta.ss && meta.ss.replica != meta.gs.replica)
    try d.toB()
    #expect(try same(d))
}

@Test @MainActor func undoingAMoveOfARemotelyErasedStrokeIsSkippedAndKept() async throws {
    let d = try await devices()
    let (s, t) = (inkStroke(1), inkStroke(40))
    try d.onA(.add([s, t]))
    try d.toB()
    try d.onA(.update([s.moved(by: 20), t.moved(by: 20)]))
    try d.onB(.remove([s.id]))
    try d.toA()
    let result = try #require(try d.a.undo())
    #expect(result.skipped == 1)
    #expect(result.kept == 1, "the skipped ink has a Page History version")
    #expect(try d.ink == [t], "the erase stays; the other stroke moves back")
    try d.a.save()
    let kept = try #require(d.a.lastSkipCaptures.first)
    let version = try #require(await d.a.versions(of: d.page).first { $0.id == kept.id })
    #expect(version.reason == .undoSkipped)
    #expect(try await d.a.content(of: version).elements == [s, t], "the page as the undo asked for it")
    let versions = NotebookWriter.historyDir(d.a.packageURL, d.page).appending(path: "versions.json")
    #expect(try readJSON(versions)["format"] as? Int == 2)
    try d.toB()
    #expect(try same(d))
}

@Test @MainActor func undoingAnEraseBringsBackTheRemoteEdit() async throws {
    let d = try await devices()
    let s = inkStroke(1)
    try d.onA(.add([s]))
    try d.toB()
    try d.onA(.remove([s.id]))
    try d.onB(.update([s.moved(by: 20)]))
    try d.toA()
    try d.toB()
    #expect(try d.b.content(for: d.page).elements.isEmpty)
    #expect(try d.a.undo()?.skipped == 0)
    #expect(try d.ink == [s.moved(by: 20)], "back where the other device put it")
    try d.toB()
    #expect(try same(d))
}

@Test @MainActor func undoingAnAddLeavesAStrokeEditedElsewhere() async throws {
    let d = try await devices()
    let s = inkStroke(1)
    try d.onA(.add([s]))
    try d.toB()
    try d.onB(.update([s.moved(by: 20)]))
    try d.toA()
    #expect(try d.a.undo()?.skipped == 1)
    #expect(try d.ink == [s.moved(by: 20)])
    #expect(d.a.canRedo == false, "nothing was applied, so nothing to redo")
}

@Test @MainActor func undoOnARemotelyTrashedPageNeverBringsItBack() async throws {
    let d = try await devices()
    let p = try d.a.addPage().id
    let s = inkStroke(1)
    try d.a.apply(.add([s]), to: p)
    try d.toB()
    try d.b.removePage(p)
    try d.toA()
    #expect(!d.a.notebook.pages.contains { $0.id == p })
    #expect(try d.a.undo()?.skipped == 1, "the ink part")
    #expect(try d.a.undo()?.skipped == 1, "the add-page part: already gone")
    #expect(!d.a.notebook.pages.contains { $0.id == p })
    #expect(try await d.a.loadContent(for: p, includingTrashed: true).elements == [s])
    try d.toB()
    #expect(try same(d))
}

/// PR #43: undoing a move to another page after its source page was trashed elsewhere must not take the ink
/// off the target: it can't go back to the source, so the target keeps the only visible copy.
@Test @MainActor func undoingAMoveFromARemotelyTrashedPageKeepsTheTargetCopy() async throws {
    let d = try await devices()
    let target = d.a.notebook.pages[0].id
    let source = try d.a.addPage().id
    let s = inkStroke(1)
    try d.a.apply(.add([s]), to: source)
    #expect(try d.a.moveElements([s.id], from: source, to: target) == 1)
    let landed = try d.a.content(for: target).elements
    #expect(landed.count == 1)
    try d.toB()
    try d.b.removePage(source)
    try d.toA()
    #expect(!d.a.notebook.pages.contains { $0.id == source })
    let result = try #require(try d.a.undo())
    #expect(result.skipped >= 2, "the put-back on the trashed source and the take-off on the target")
    #expect(try d.a.content(for: target).elements == landed)
    try d.toB()
    #expect(try same(d))
}

@Test @MainActor func undoingAnAddPageLeavesAPageDrawnOnElsewhere() async throws {
    let d = try await devices()
    let p = try d.a.addPage().id
    try d.toB()
    try d.b.apply(.add([inkStroke(3)]), to: p)
    try d.toA()
    #expect(try d.a.undo()?.skipped == 1)
    #expect(d.a.notebook.pages.contains { $0.id == p })
}

@Test @MainActor func undoingATitleLeavesARemoteTitle() async throws {
    let d = try await devices()
    try d.a.setTitle("Mine")
    try d.toB()
    try d.b.setTitle("Theirs")
    try d.toA()
    let result = try #require(try d.a.undo())
    #expect(result.skipped == 1)
    #expect(result.kept == 0, "a skipped title has no Page History version")
    #expect(d.a.notebook.title == "Theirs")

    try d.a.setTitle("Mine again")
    #expect(try d.a.undo()?.skipped == 0)
    #expect(d.a.notebook.title == "Theirs")
    try d.toB()
    #expect(d.b.notebook.title == "Theirs")
}

@Test @MainActor func aPageInsertedRemotelyBeforeAMovedPageBlocksUndoingTheMove() async throws {
    let d = try await devices()
    let p1 = try d.a.addPage().id, p2 = try d.a.addPage().id
    try d.toB()
    try d.a.movePage(from: 2, to: 0)                       // p2, p0, p1
    try d.toB()
    let q = try d.b.addPage(at: 0).id                      // q, p2, p0, p1
    try d.toA()
    #expect(d.a.notebook.pages.map(\.id).prefix(2) == [q, p2])
    #expect(try d.a.undo()?.skipped == 1)
    #expect(d.a.notebook.pages.map(\.id).prefix(2) == [q, p2])
    #expect(d.a.notebook.pages.map(\.id).last == p1)
}

// MARK: Replace (pixel eraser) as one unit

/// a pixel-erases stroke `s` into two pieces, and b gets the result.
@MainActor
private func erasedIntoPieces(_ d: TwoDevices) throws -> (s: CanvasElement, p1: CanvasElement, p2: CanvasElement) {
    let (s, p1, p2) = (inkStroke(1), inkStroke(5), inkStroke(9))
    try d.onA(.add([s]))
    try d.toB()
    try d.onA(.replace(remove: [s.id], add: [p1, p2]))
    try d.toB()
    return (s, p1, p2)
}

@Test @MainActor func undoingAPixelEraseLeavesAPieceErasedElsewhere() async throws {
    let d = try await devices()
    let (s, p1, p2) = try erasedIntoPieces(d)
    try d.onB(.remove([p1.id]))
    try d.toA()
    #expect(try d.a.undo()?.skipped == 3, "both pieces and the stroke: one unit")
    #expect(try d.ink == [p2], "the other device's erase stays")
    try d.a.save()
    let kept = try #require(d.a.lastSkipCaptures.first)
    let version = try #require(await d.a.versions(of: d.page).first { $0.id == kept.id })
    #expect(try await d.a.content(of: version).elements == [s], "the page as the undo asked for it")
    try d.toB()
    #expect(try same(d))
}

@Test @MainActor func undoingAPixelEraseNeverDoublesAPieceMovedElsewhere() async throws {
    let d = try await devices()
    let (_, p1, p2) = try erasedIntoPieces(d)
    try d.onB(.update([p1.moved(by: 30)]))
    try d.toA()
    #expect(try d.a.undo()?.skipped == 3)
    #expect(try d.ink == [p1.moved(by: 30), p2])
}

@Test @MainActor func aPixelEraseUndoesAndRedoesWholeWhenNothingChanged() async throws {
    let d = try await devices()
    let (s, p1, p2) = try erasedIntoPieces(d)
    #expect(try d.a.undo()?.skipped == 0)
    #expect(try d.ink == [s])
    #expect(try d.a.redo()?.skipped == 0)
    #expect(try d.ink == [p1, p2])
    // Undone again, then the stroke is erased elsewhere: redo must not bring the pieces back.
    #expect(try d.a.undo()?.skipped == 0)
    try d.toB()
    try d.onB(.remove([s.id]))
    try d.toA()
    #expect(try d.a.redo()?.skipped == 3)
    #expect(try d.ink.isEmpty)
}

@Test @MainActor func undoingARestoreStillGoesPartByPart() async throws {
    let d = try await devices()
    let (s, t) = (inkStroke(1), inkStroke(40))
    // A restore's target comes from a version, so s was on the page once (an id the page never held reads as
    // collected by GC and gets a new id, ADR-024).
    try d.onA(.add([s, t]))
    try d.onA(.remove([s.id]))
    try d.toB()
    try d.restore([s])   // takes t off, puts s on
    try d.toB()
    try d.onB(.update([s.moved(by: 20)]))
    try d.toA()
    #expect(try d.a.undo()?.skipped == 1, "s was moved elsewhere: left alone")
    #expect(try d.ink.map(\.id).sorted(by: UUID.precedes) == [s.id, t.id].sorted(by: UUID.precedes),
            "t comes back even though s was skipped")
}

/// The case from before batch 6: the restore puts on an id the page never held. With GC off (the default) that id is
/// not read as collected, so the restore and its undo work as they did.
@Test @MainActor func undoingARestoreOfAnIdThePageNeverHeldStillGoesPartByPart() async throws {
    let d = try await devices()
    let (s, t) = (inkStroke(1), inkStroke(40))
    try d.onA(.add([t]))
    try d.toB()
    try d.restore([s])   // takes t off, puts s on
    try d.toB()
    try d.onB(.update([s.moved(by: 20)]))
    try d.toA()
    #expect(try d.a.undo()?.skipped == 1, "s was moved elsewhere: left alone")
    #expect(try d.ink.map(\.id).sorted(by: UUID.precedes) == [s.id, t.id].sorted(by: UUID.precedes),
            "t comes back even though s was skipped")
}

// MARK: Pages trashed or restored elsewhere

@Test @MainActor func undoingADeleteLeavesAPageDeletedAgainElsewhere() async throws {
    let d = try await devices()
    let p = try d.a.addPage().id
    try d.toB()
    try d.a.removePage(p)
    try d.toB()
    _ = try d.b.restoreTrashedPage(p)
    try d.b.apply(.add([inkStroke(3)]), to: p)
    try d.b.removePage(p)   // deliberately deleted again
    try d.toA()
    #expect(!d.a.notebook.pages.contains { $0.id == p })
    #expect(try d.a.undo()?.skipped == 1)
    #expect(!d.a.notebook.pages.contains { $0.id == p }, "b's newer delete stands")
    try d.toB()
    #expect(!d.b.notebook.pages.contains { $0.id == p })
}

@Test @MainActor func undoingAnAddPageLeavesAPageRestoredElsewhere() async throws {
    let d = try await devices()
    let p = try d.a.addPage().id
    try d.toB()
    try d.b.removePage(p)
    _ = try d.b.restoreTrashedPage(p)   // same ink as before: only the trash stamp tells
    try d.toA()
    #expect(try d.a.undo()?.skipped == 1)
    #expect(d.a.notebook.pages.contains { $0.id == p }, "b's restore stands")
}

@Test @MainActor func pageTrashStampsAreStoredAndOldEntriesWithoutThemStillRead() async throws {
    let d = try await devices()
    let p = try d.a.addPage().id
    try d.a.removePage(p)
    let trs = try #require(d.a.notebook.sync?.pages[p]?.trs)
    let file = try JSONDecoder().decode(UndoFile.self, from: JSONEncoder().encode(d.a.undoFile()))
    guard case .insertPage(let info, _, _, _, let stored)? = file.undo.last else { Issue.record("no insertPage entry"); return }
    #expect(info.id == p && stored == trs, "the stamp survives undo.json")
    guard case .removePage(_, _, let added)? = file.undo.dropLast().last else { Issue.record("no removePage entry"); return }
    #expect(added != nil)
    // An entry written before stamps were recorded (format 1, no "trs" key) still reads, unchecked.
    let old = UndoOp.removePage(p, expect: Data([1, 2]))
    let json = try JSONEncoder().encode(old)
    #expect(!String(decoding: json, as: UTF8.self).contains("trs"))
    #expect(try JSONDecoder().decode(UndoOp.self, from: json) == old)
}

@Test @MainActor func ownDeletesAndRestoresKeepOlderPageEntriesWorking() async throws {
    let d = try await devices()
    let p = try d.a.addPage().id
    try d.a.removePage(p)
    #expect(try d.a.undo()?.skipped == 0)   // back, with a new trash stamp
    #expect(try d.a.undo()?.skipped == 0, "the add still undoes")
    #expect(!d.a.notebook.pages.contains { $0.id == p })
    #expect(try d.a.redo()?.skipped == 0)
    #expect(try d.a.redo()?.skipped == 0)
    #expect(!d.a.notebook.pages.contains { $0.id == p })
}

// MARK: Restoring a version of a trashed page

/// Like `undoState`, plus trashed pages: each page known to sync, live or not, with its info and ink.
@MainActor
private func stateWithTrash(_ doc: NotebookDocument) throws -> Data {
    struct P: Encodable { var live: Bool; var info: PageInfo; var elements: [CanvasElement] }
    let live = Set(doc.notebook.pages.map(\.id))
    let pages = try (doc.notebook.pages + (doc.notebook.sync?.trashedPages ?? [])).sorted { UUID.precedes($0.id, $1.id) }.map { i -> P in
        var i = i
        i.modifiedAt = .distantPast
        i.links.sort { UUID.precedes($0.id, $1.id) }
        return P(live: live.contains(i.id), info: i, elements: try doc.content(for: i.id).elements)
    }
    return try sortedJSON(pages) + Data(doc.notebook.pages.map(\.id.uuidString).joined().utf8)
}

/// A page with ink, a tag and a link, trashed by `trash` (on a or on b), then a restores an empty version of it.
@MainActor
private func restoreEmptyVersionOfTrashedPage(trashedBy trash: (TwoDevices, UUID) throws -> Void) async throws {
    let d = try await devices()
    let p = try d.a.addPage().id
    try d.a.apply(.add([inkStroke(1), inkStroke(40)]), to: p)
    try d.a.setTags([UUID()], forPage: p)
    try d.a.setLinks([PageLink(rect: CGRect(x: 1, y: 1, width: 10, height: 10), target: LinkTarget(notebookID: d.a.notebook.id, pageID: d.page))], forPage: p)
    try d.toB()
    try trash(d, p)
    #expect(!d.a.notebook.pages.contains { $0.id == p })
    let before = try stateWithTrash(d.a)
    #expect(try #require(d.a.notebook.sync?.trashedPages.first { $0.id == p }).paper.pattern != .cornell)
    // An older version (no ink, no link, other paper) brings it back; undo puts all three back as it trashes it.
    try d.a.restore(p, to: [], paper: PaperStyle(pattern: .cornell), links: [])
    #expect(d.a.notebook.pages.contains { $0.id == p })
    let after = try stateWithTrash(d.a)
    try d.toB()
    #expect(try d.a.undo()?.skipped == 0)
    #expect(try stateWithTrash(d.a) == before, "trashed again, with its ink, tag and link")
    #expect(try d.a.redo()?.skipped == 0)
    #expect(try stateWithTrash(d.a) == after)
    #expect(try d.a.undo()?.skipped == 0)
    #expect(try stateWithTrash(d.a) == before)
    try d.toB()
    #expect(try stateWithTrash(d.b) == before, "the link comes back in the trash on the other device too")
}

@Test @MainActor func undoingARestoreOfAPageTrashedHereTrashesItAgain() async throws {
    try await restoreEmptyVersionOfTrashedPage { d, p in try d.a.removePage(p) }
}

@Test @MainActor func undoingARestoreOfAPageTrashedElsewhereTrashesItAgain() async throws {
    try await restoreEmptyVersionOfTrashedPage { d, p in try d.b.removePage(p); try d.toA() }
}
