import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

@MainActor
private func openFresh() throws -> (LibraryStore, NotebookDocument, UUID, URL) {
    let store = try freshStore(), root = store.rootURL
    let doc = try store.newNotebook().doc
    return (store, doc, doc.notebook.pages[0].id, root)
}

@MainActor
private func meta(_ doc: NotebookDocument, _ page: UUID, _ id: UUID) throws -> ElementMeta {
    try #require(try doc.content(for: page).sync?.meta[id])
}

@Test @MainActor func trackerStampsAddRemoveReplaceUpdateUndoRedo() throws {
    let (store, doc, page, _) = try openFresh()
    let nb = doc.notebook.id
    store.sync.clearPending(store.sync.pending)
    let (a, b, c) = (inkStroke(0), inkStroke(10), inkStroke(20))

    try doc.apply(.add([a, b, c]), to: page)
    try checkInvariants(doc, "add")
    let ma = try meta(doc, page, a.id), mb = try meta(doc, page, b.id)
    #expect(ma.gs == ma.ss && ma.gs == mb.gs && !ma.removed && ma.chunk == mb.chunk)
    #expect(store.sync.pending == [.inkChunk(nb, page: page, chunk: ma.chunk), .page(nb, page)])
    let added = doc.notebook.sync!.pages[page]!.content
    #expect(added == ma.gs)

    // Remove: tombstone, payload kept, page content stamp NOT raised.
    try doc.apply(.remove([b.id]), to: page)
    try checkInvariants(doc, "remove")
    let removed = try meta(doc, page, b.id)
    #expect(removed.removed && removed.rs > mb.rs && removed.z == mb.z)
    #expect(try doc.content(for: page).sync!.removed == [b])
    #expect(doc.notebook.sync!.pages[page]!.content == added)

    // Undo: back in place with its old z, content raised.
    try doc.undo()
    try checkInvariants(doc, "undo remove")
    let back = try meta(doc, page, b.id)
    #expect(!back.removed && back.rs > removed.rs && back.z == mb.z && back.zs == mb.zs)
    #expect(try doc.content(for: page).sync!.removed.isEmpty)
    #expect(doc.notebook.sync!.pages[page]!.content == back.rs)

    // Update (move a): only the geometry group is stamped.
    try doc.apply(.update([a.moved(by: 5)]), to: page)
    try checkInvariants(doc, "update")
    let mm = try meta(doc, page, a.id)
    #expect(mm.gs > ma.gs && mm.ss == ma.ss && mm.z == ma.z)

    // Redo after undo of an add brings the same id back.
    try doc.undo()
    try doc.apply(.add([inkStroke(30)]), to: page)
    let d = try doc.content(for: page).elements.last!
    try doc.undo()
    #expect(try meta(doc, page, d.id).removed)
    try doc.redo()
    #expect(try !meta(doc, page, d.id).removed)
    try checkInvariants(doc, "redo")
}

@Test @MainActor func eraserPiecesTakeTheErasedStrokesSlot() throws {
    let (_, doc, page, _) = try openFresh()
    let (a, b, c) = (inkStroke(0), inkStroke(10), inkStroke(20))
    try doc.apply(.add([a, b, c]), to: page)
    let (b1, b2) = (inkStroke(11), inkStroke(12))
    try doc.apply(.replace(remove: [b.id], add: [b1, b2]), to: page)
    try checkInvariants(doc, "replace")
    #expect(try doc.content(for: page).elements.map(\.id) == [a.id, b1.id, b2.id, c.id])
    let z = try [a, b1, b2, c].map { try meta(doc, page, $0.id).z }
    #expect(z.adjacentPairsIncrease)
    #expect(try meta(doc, page, b.id).removed)
    try doc.undo()
    try checkInvariants(doc, "undo replace")
    #expect(try doc.content(for: page).elements.map(\.id) == [a.id, b.id, c.id])
}

@Test @MainActor func failedBatchStampsNothing() throws {
    let (store, doc, _, _) = try openFresh()
    // Restoring a trashed page with other ink is one step: bring the page back, then change its ink.
    let p = try doc.addPage().id
    try doc.apply(.add([inkStroke(0)]), to: p)
    try doc.removePage(p)
    try doc.restore(p, to: [inkStroke(5)], paper: doc.notebook.defaultPaper)
    try doc.undo()
    try doc.save()
    // Redo brings the page back, then can't read its ink: everything rolls back and the entry stays.
    doc.trimCache(keeping: [])
    try Data("garbage".utf8).write(to: Layout.pageFile(doc.packageURL, p))
    let (n, sync, pending, clock) = (doc.notebook, doc.notebook.sync, store.sync.pending, store.sync.clock.last)
    #expect(throws: StorageError.corruptPage(p)) { try doc.redo() }
    #expect(doc.notebook.sync == sync && store.sync.pending == pending && store.sync.clock.last == clock)
    #expect(doc.notebook.pages.map(\.id) == n.pages.map(\.id))
    #expect(doc.canRedo)
}

@Test @MainActor func duplicatingAPageStampsEveryCopiedElementAsNew() throws {
    let (store, doc, page, _) = try openFresh()
    try doc.apply(.add([inkStroke(0), inkStroke(1)]), to: page)
    let original = try doc.content(for: page)
    let copy = try doc.duplicatePage(page)
    try checkInvariants(doc, "duplicate")
    let c = try doc.content(for: copy.id)
    let metas = c.elements.map { c.sync!.meta[$0.id]! }
    #expect(metas.count == 2 && Set(metas.map(\.gs)).count == 1)
    #expect(metas[0].gs > original.sync!.meta[original.elements[0].id]!.gs)
    #expect(!metas.contains { $0.chunk.hasPrefix("m") })
    for m in metas { #expect(store.sync.pending.contains(.inkChunk(doc.notebook.id, page: copy.id, chunk: m.chunk))) }
    #expect(store.sync.pending.contains(.page(doc.notebook.id, copy.id)))
}

@Test @MainActor func removePageTrashesItKeepsItsFileAndUnsavedInk() throws {
    let (_, doc, page, root) = try openFresh()
    let p2 = try doc.addPage().id
    try doc.save()
    let ink = inkStroke()
    try doc.apply(.add([ink]), to: page)
    try doc.removePage(page)                       // unsaved ink, then trashed
    try checkInvariants(doc, "trashed")
    #expect(doc.notebook.pages.map(\.id) == [p2])
    #expect(doc.notebook.sync!.pages[page]!.trashedAt != nil)
    #expect(doc.notebook.sync!.trashedPages.map(\.id) == [page])
    try doc.save()
    #expect(FileManager.default.fileExists(atPath: Layout.pageFile(doc.packageURL, page).path))
    let reopened = try freshStore(root).openNotebook(doc.notebook.id)
    #expect(try reopened.content(for: page).elements == [ink])   // trashed pages still load
    #expect(throws: StorageError.pageNotFound(page)) { try reopened.apply(.add([inkStroke()]), to: page) }
    try reopened.undo()   // nothing to undo after reopen: no-op
    #expect(reopened.notebook.pages.map(\.id) == [p2])
}

@Test @MainActor func movesRekeyOnlyTheMovedPage() throws {
    let (store, doc, p0, _) = try openFresh()
    let p1 = try doc.addPage().id, p2 = try doc.addPage().id, p3 = try doc.addPage().id
    store.sync.clearPending(store.sync.pending)
    let before = doc.notebook.sync!.pages
    try doc.movePage(from: 0, to: 3)
    try checkInvariants(doc, "move")
    #expect(doc.notebook.pages.map(\.id) == [p1, p2, p3, p0])
    let after = doc.notebook.sync!.pages
    #expect([p1, p2, p3].allSatisfy { after[$0] == before[$0] })
    #expect(after[p0]!.os > before[p0]!.os)
    #expect(store.sync.pending == [.page(doc.notebook.id, p0)])
}

@Test @MainActor func saveWritesPendingAndClockBeforeThePages() throws {
    let (_, doc, page, root) = try openFresh()
    try doc.apply(.add([inkStroke()]), to: page)
    // Make the page write fail: a non-empty directory where the page file goes.
    try FileManager.default.createDirectory(at: Layout.pageFile(doc.packageURL, page).appending(path: "block"), withIntermediateDirectories: true)
    #expect(throws: (any Error).self) { try doc.save() }
    let pending = try JSONDecoder().decode([RecordKey].self, from: Data(contentsOf: root.appending(path: ".sync/pending.json")))
    #expect(pending.contains { $0.kind == .inkChunk })
    let clock = try JSONDecoder().decode(Stamp.self, from: Data(contentsOf: root.appending(path: ".sync/clock.json")))
    #expect(clock >= doc.notebook.sync!.pages[page]!.content)
}

@Test @MainActor func lastOpenedAtIsNeverStampedAndClosedEditsAre() throws {
    let store = try freshStore(), root = store.rootURL
    let id = try store.createNotebook(title: "A", coverColor: .black).id
    store.sync.clearPending(store.sync.pending)
    let stamps = try Layout.readNotebook(Layout.package(root, id)).sync!.stamps
    let doc = try store.openNotebook(id)
    #expect(doc.notebook.lastOpenedAt != nil)
    #expect(doc.notebook.sync!.stamps == stamps && store.sync.pending.isEmpty)

    // Closed path: a fresh store has no open document.
    let other = try freshStore(root)
    try other.renameNotebook(id, to: "B")
    try other.setFavorite(id, true)
    let n = try Layout.readNotebook(Layout.package(root, id))
    #expect(n.sync!.stamps["title"]! > stamps["title"]! && n.sync!.stamps["favorite"]! > stamps["favorite"]!)
    #expect(other.sync.pending.contains(.notebook(id)))
    try other.trashNotebook(id)
    #expect(try Layout.readNotebook(Layout.package(root, id)).deletedAt != nil)
    try other.restoreNotebook(id)
    #expect(try Layout.readNotebook(Layout.package(root, id)).deletedAt == nil)
}

@Test @MainActor func trackOneStrokeAddOnA5kPageIsFast() throws {
    let (_, doc, page, _) = try openFresh()
    try doc.apply(.add((0..<5_000).map { inkStroke(Float($0), points: 10) }), to: page)
    var worst = 0.0
    for i in 0..<20 {
        // Untimed: the writer's disk baseline and the history capture now share the page's storage, so the
        // timed edit pays the copy-on-write copy (ADR-009 risks).
        try doc.save()
        let start = ContinuousClock.now
        try doc.apply(.add([inkStroke(Float(i), points: 50)]), to: page)
        let d = ContinuousClock.now - start
        worst = max(worst, Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000)
    }
    print("[bench] track one stroke add on a 5k-stroke page (apply incl. tracker), worst of 20: \(String(format: "%.2f", worst)) ms")
    #expect(worst < 50)   // debug build; budget 5 ms for the tracker part, see docs/sync.md
    try checkInvariants(doc, "5k")
}

/// A PDF of empty pages, made with nothing but what Linux has too.
func blankPDF(pages: Int = 1, size: CGSize = CGSize(width: 200, height: 300)) -> Data {
    let data = NSMutableData()
    var box = CGRect(origin: .zero, size: size)
    let ctx = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
    for _ in 0..<pages { ctx.beginPDFPage(nil); ctx.endPDFPage() }
    ctx.closePDF()
    return data as Data
}

/// Review fix: trash must beat page content even when this device's clock never saw it (package copied
/// without .sync/clock.json onto a device whose clock lags). Closed and open paths.
@Test @MainActor func trashingWinsOverPageContentFromAFastClock() throws {
    let base: UInt64 = 1_700_000_000_000, hour: UInt64 = 3_600_000
    let fast = FakeTime(base + 2 * hour)
    let rootA = syncRoot()
    let a = try freshStore(rootA, now: fast.now)
    let id = try a.createNotebook(title: "A", coverColor: .black).id
    fast.ms += 60_000
    let doc = try a.openNotebook(id)
    try doc.apply(.add([inkStroke()]), to: doc.notebook.pages[0].id)
    try doc.save()

    for openFirst in [false, true] {
        let root = syncRoot()
        try copyPackage(id, from: rootA, to: root)
        let b = try freshStore(root, now: FakeTime(base).now)
        if openFirst {
            let d = try b.openNotebook(id)
            try b.trashNotebook(id)
            #expect(d.notebook.deletedAt != nil, "open path")
        } else {
            try b.trashNotebook(id)
        }
        #expect(try Layout.readNotebook(Layout.package(root, id)).deletedAt != nil, "openFirst: \(openFirst)")
    }
}

/// §8.1: an update that also changes draw order (a restore) re-keys only the moved elements, so sync rule M1 holds.
/// A plain recolour keeps z (the move case is in the first test).
@Test @MainActor func anUpdateThatReordersRekeysAndAPlainUpdateKeepsZ() throws {
    let (_, doc, page, root) = try openFresh()
    let (a, b, c, d) = (inkStroke(0), inkStroke(10), inkStroke(20), inkStroke(30))
    try doc.apply(.add([a, b, c, d]), to: page)
    let before = try [a, b, c, d].map { try meta(doc, page, $0.id) }

    try doc.apply(.update([c.coloured(red)]), to: page)
    #expect(try meta(doc, page, c.id).z == before[2].z, "recolour keeps z")

    try doc.restore(page, to: [c, a, b, d], paper: doc.notebook.pages[0].paper)   // c changes value and moves to the back
    try checkInvariants(doc, "reorder")
    #expect(try doc.content(for: page).elements.map(\.id) == [c.id, a.id, b.id, d.id])
    #expect(try meta(doc, page, c.id).z != before[2].z)
    #expect(try [a, b, d].map { try meta(doc, page, $0.id).z } == [before[0].z, before[1].z, before[3].z])
    try doc.undo()
    try checkInvariants(doc, "undo reorder")
    #expect(try doc.content(for: page).elements.map(\.id) == [a.id, b.id, c.id, d.id])
}

/// ADR-010: tag and link writes stamp only the changed ids, mark the Page record and never raise content.
@Test @MainActor func tagAndLinkWritesStampOnlyWhatChanged() throws {
    let (store, doc, page, root) = try openFresh()
    let nb = doc.notebook.id
    func m() -> PageMeta { doc.notebook.sync!.pages[page]! }
    let (t1, t2) = (UUID(), UUID())
    let content = m().content
    store.sync.clearPending(store.sync.pending)

    try doc.setTags([t1, t2], forPage: page)
    let tagged = m()
    #expect(store.sync.pending == [.page(nb, page)])
    #expect(tagged.tags[t1]?.on == true && tagged.tags[t1]?.s == tagged.tags[t2]?.s && tagged.content == content)
    try doc.setTags([t2], forPage: page)
    #expect(m().tags[t1]?.on == false && m().tags[t1]!.s > tagged.tags[t1]!.s && m().tags[t2] == tagged.tags[t2])

    let link = PageLink(rect: .zero, target: LinkTarget(notebookID: UUID()))
    try doc.setLinks([link], forPage: page)
    #expect(m().links[link.id]?.on == true && m().tags[t2] == tagged.tags[t2] && m().content == content)
    try checkInvariants(doc, "links")
    try doc.undo()   // undo the link
    #expect(m().links[link.id]?.on == false && doc.notebook.pages[0].links.isEmpty)
    try doc.undo()   // undo untagging t1
    #expect(doc.notebook.pages[0].tagIDs == [t1, t2])
    try checkInvariants(doc, "undo")

    // Closed path (a notebook that was never opened): same stamping rules.
    let closed = try store.createNotebook(title: "B", coverColor: .black)
    let cp = try #require(closed.firstPageID)
    func read() throws -> PageMeta { try Layout.readNotebook(Layout.package(root, closed.id)).sync!.pages[cp]! }
    try store.setPageTags(notebookID: closed.id, pageID: cp, [t1, t2])
    let before = try read()
    store.sync.clearPending(store.sync.pending)
    try store.setPageTags(notebookID: closed.id, pageID: cp, [t2])
    let after = try read()
    #expect(after.tags[t1]?.on == false && after.tags[t1]!.s > before.tags[t1]!.s && after.tags[t2] == before.tags[t2])
    #expect(after.content == before.content && after.links == before.links)
    #expect(store.sync.pending.contains(.page(closed.id, cp)))
}

// MARK: Persisted open chunk (ADR-015)

@Test @MainActor func theOpenChunkSurvivesARelaunch() throws {
    let (store, doc, page, root) = try openFresh()
    let a = inkStroke(0)
    try doc.apply(.add([a]), to: page)
    try doc.save()
    let chunk = try meta(doc, page, a.id).chunk
    #expect(store.sync.chunkHints.last { $0.page == page }?.chunk == chunk)

    // Relaunch: the next stroke on that page goes into the same chunk, and chunks.json doesn't change.
    let again = try freshStore(root)
    let doc2 = try again.openNotebook(doc.notebook.id)
    let b = inkStroke(5)
    try doc2.apply(.add([b]), to: page)
    #expect(try meta(doc2, page, b.id).chunk == chunk)

    // A chunk that is already full (recounted from the page) starts a new one.
    try doc2.apply(.add((0..<9).map { _ in inkStroke(0, points: 1_000) }), to: page)   // ~32 KiB each, ~288 KiB
    try doc2.save()
    let third = try freshStore(root)
    let doc3 = try third.openNotebook(doc.notebook.id)
    let c = inkStroke(9)
    try doc3.apply(.add([c]), to: page)
    let next = try meta(doc3, page, c.id).chunk
    #expect(next != chunk)
    #expect(third.sync.chunkHints.last { $0.page == page }?.chunk == next)
}

@Test @MainActor func chunkHintsAreCappedAndAnUnreadableFileOnlyMeansNewChunks() throws {
    let (store, doc, _, root) = try openFresh()
    for _ in 0..<(SyncTracker.maxChunkHints + 3) {
        let p = try doc.addPage()
        try doc.apply(.add([inkStroke(1)]), to: p.id)
    }
    try doc.save()
    #expect(store.sync.chunkHints.count == SyncTracker.maxChunkHints)
    #expect(SyncTracker(rootURL: root).chunkHints.count == SyncTracker.maxChunkHints)

    try Data("not json".utf8).write(to: root.appending(path: ".sync/chunks.json"))
    let fresh = try freshStore(root)
    #expect(fresh.sync.chunkHints.isEmpty)
    let d = try fresh.openNotebook(doc.notebook.id)
    let page = d.notebook.pages[1].id, s = inkStroke(2)
    let old = try meta(d, page, try d.content(for: page).elements[0].id).chunk
    try d.apply(.add([s]), to: page)
    #expect(try meta(d, page, s.id).chunk != old)
    try d.save()
    #expect(SyncTracker(rootURL: root).chunkHints.count == 1)
}

@Test @MainActor func deletesAreAnOutboxAndDropOutstandingClearsAZone() throws {
    let root = syncRoot()
    let t = SyncTracker(rootURL: root)
    let (nb, other) = (UUID(), UUID())
    t.markPending([.notebook(nb), .page(nb, UUID()), .notebook(other)])
    t.beginSend([.notebook(nb)])
    t.dropOutstanding(zone: RecordKey.zone(nb))
    #expect(t.outstanding == [.notebook(other)])
    t.markDeletes([.notebook(nb), .purge(nb)])
    #expect(t.pendingDeletes == [.notebook(nb)], "a tombstone is never deleted")
    try t.persist()
    #expect(SyncTracker(rootURL: root).pendingDeletes == [.notebook(nb)])
    t.acknowledgeDeletes([.notebook(nb)])
    try t.persist()
    #expect(SyncTracker(rootURL: root).pendingDeletes.isEmpty)
}

@Test @MainActor func editingAPageSavedWithoutSyncMetaAdoptsItsElements() async throws {
    let (_, doc, page, root) = try openFresh()
    let nb = doc.notebook.id
    // A page file written as raw JSON with ink but no sync meta (screenshot fixture, pre-sync file).
    var raw = PageContent(pageID: page)
    let old = inkStroke(0)
    raw.elements = [old]
    let file = root.appending(path: "Notebooks/\(nb).margin/pages/\(page).json")
    try JSONEncoder().encode(raw).write(to: file)

    let reopened = try freshStore(root).openNotebook(nb)
    _ = try await reopened.loadContent(for: page)   // the editor's async loader must migrate too
    try reopened.apply(.add([inkStroke(10)]), to: page)   // crashed on a force unwrap before
    try checkInvariants(reopened, "adopt")
    let m = try meta(reopened, page, old.id)
    #expect(!m.removed)
}

// MARK: In-flight keys (asynchronous sends)

@Test @MainActor func anAckNeverClearsAnEditMadeDuringTheSend() throws {
    let root = syncRoot()
    let t = SyncTracker(rootURL: root)
    let (k1, k2) = (RecordKey.notebook(UUID()), RecordKey.page(UUID(), UUID()))
    t.markPending([k1, k2])
    t.beginSend([k1, k2])
    #expect(t.pending.isEmpty && t.inFlight == [k1, k2])
    try t.persist()
    #expect(SyncTracker(rootURL: root).pending == [k1, k2], "in-flight keys are on disk: a crash resends them")

    t.markPending([k1])          // edited again while its record was on the way
    t.acknowledge([k1, k2])
    #expect(t.pending == [k1] && t.inFlight.isEmpty)

    t.beginSend([k1])
    t.requeue([k1])              // the send failed
    #expect(t.pending == [k1] && t.inFlight.isEmpty)
}
