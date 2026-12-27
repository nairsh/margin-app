import Foundation
import Testing
@testable import MarginCore

// Tombstone GC (ADR-024): collect after the horizon through the writer, never what is outstanding, and a stale device
// that refetches drops what others collected without losing its own unsent work.

private let day: UInt64 = 86_400_000
private let pastHorizon = SyncGC.horizonMillis + day

/// The server's copy of every record, by key.
@MainActor private final class Server {
    var records: [RecordKey: SyncRecord] = [:]

    /// Takes what `store` has pending, and forgets the records it deleted.
    func take(from store: LibraryStore) throws {
        for r in try sendAll(store) { records[r.key] = r }
        dropDeleted(by: store)
    }

    func dropDeleted(by store: LibraryStore) {
        for key in store.sync.pendingDeletes { records[key] = nil }
    }

    func deliver(to store: LibraryStore) async { _ = await store.applyIncoming(Array(records.values)) }

    /// What a stale device does: fetch everything there is, then prune.
    func refetch(_ store: LibraryStore) async throws -> GCReport {
        #expect(store.sync.isStale)
        await deliver(to: store)
        return try store.pruneAfterFullRefetch(serverKeys: Set(records.keys))
    }
}

/// A pass that starts the clocks of what is dead now, then one past the horizon.
@MainActor private func collectPastTheHorizon(_ store: LibraryStore, _ clock: FakeTime) throws -> GCReport {
    try store.sync.noteCompleteFetch()
    #expect(try store.collectTombstones().isEmpty)
    clock.ms += pastHorizon
    try store.sync.noteCompleteFetch()
    return try store.collectTombstones()
}

@MainActor private func chunk(_ doc: NotebookDocument, _ page: UUID, _ element: UUID) throws -> RecordKey {
    .inkChunk(doc.notebook.id, page: page, chunk: try doc.content(for: page).sync!.meta[element]!.chunk)
}

@Test @MainActor func gcCollectsOldDeadChunksPagesAndTagsThroughTheWriterAndQueuesDeletes() async throws {
    let clock = FakeTime(epoch)
    var store = try freshStore(now: clock.now, gc: true)
    let tag = try store.createTag(name: "Old")
    var doc = try store.newNotebook().doc
    let id = doc.notebook.id, p1 = doc.notebook.pages[0].id, p2 = try doc.addPage().id, p3 = try doc.addPage().id
    let s1 = inkStroke(1), s2 = inkStroke(2), s5 = inkStroke(5)
    try doc.apply(.add([s1]), to: p1)
    try doc.apply(.add([s2, s5]), to: p3)
    try doc.save()
    // A new session: erasing s1 captures a baseline version that holds it. p3's chunk stays partly live.
    store = try freshStore(store.rootURL, now: clock.now, gc: true)
    doc = try store.openNotebook(id, touch: false)
    let c1 = try chunk(doc, p1, s1.id), c2 = try chunk(doc, p3, s2.id)
    try doc.apply(.remove([s1.id]), to: p1)
    try doc.apply(.remove([s5.id]), to: p3)
    try doc.apply(.add([inkStroke(3)]), to: p2)
    let p2keys = allKeys(doc).filter { $0.kind == .inkChunk && $0.name.hasPrefix(p2.uuidString) }
    try doc.removePage(p2)
    try doc.save()
    try store.deleteTag(tag.id)
    _ = try sendAll(store)
    try store.sync.noteCompleteFetch()
    #expect(try store.collectTombstones().isEmpty)   // young

    clock.ms += pastHorizon
    #expect(store.sync.isStale)
    #expect(try store.collectTombstones().isEmpty)   // stale: refetch first
    try store.sync.noteCompleteFetch()
    let r = try store.collectTombstones()
    #expect(r.chunks == 1 && r.pages == 1 && r.libraryItems == 1 && r.ids.isSuperset(of: [s1.id, p2]))
    #expect(store.sync.pendingDeletes == Set([c1, .page(id, p2), .tag(tag.id)] + p2keys))
    #expect(!store.sync.pendingDeletes.contains(c2))
    #expect(store.allTags.isEmpty)

    // On disk after a relaunch: s1 gone from the page file, p2 and its file gone, the version still shows s1.
    store = try freshStore(store.rootURL, now: clock.now, gc: true)
    doc = try store.openNotebook(id, touch: false)
    let c = try doc.content(for: p1)
    #expect(c.sync!.meta[s1.id] == nil && c.sync!.removed.isEmpty && c.elements.isEmpty)
    #expect(try doc.content(for: p3).sync!.meta[s5.id] != nil)
    #expect(doc.trashedPages.isEmpty && doc.notebook.sync!.pages[p2] == nil)
    #expect(!FileManager.default.fileExists(atPath: Layout.pageFile(doc.packageURL, p2).path))
    let versions = await doc.versions(of: p1)
    var held: Set<UUID> = []
    for v in versions {
        let vc = try await doc.content(of: v)
        #expect(vc.missing == 0)
        held.formUnion(vc.elements.map(\.id))
    }
    #expect(held.contains(s1.id))
    try checkInvariants(doc)
}

/// GC off (the default): past the horizon nothing is collected, pruned or refused, and no device goes stale, but
/// dead-since clocks still start and persist, so turning GC on later needs no migration.
@Test @MainActor func withGCOffNothingPastTheHorizonIsCollectedPrunedOrRefusedButDeadSinceIsKept() async throws {
    let clock = FakeTime(epoch)
    var store = try freshStore(now: clock.now)
    #expect(!store.sync.gcEnabled)
    let tag = try store.createTag(name: "Old")
    var doc = try store.newNotebook().doc
    let id = doc.notebook.id, p1 = doc.notebook.pages[0].id, p2 = try doc.addPage().id
    let s1 = inkStroke(1)
    try doc.apply(.add([s1]), to: p1)
    try doc.apply(.add([inkStroke(3)]), to: p2)
    try doc.save()
    // A new session: erasing s1 captures a baseline version that holds it.
    store = try freshStore(store.rootURL, now: clock.now)
    doc = try store.openNotebook(id, touch: false)
    try doc.apply(.remove([s1.id]), to: p1)
    try doc.removePage(p2)
    try doc.save()
    try store.deleteTag(tag.id)
    _ = try sendAll(store)
    try store.sync.noteCompleteFetch()
    #expect(try store.collectTombstones().isEmpty)
    let started = store.sync.deadSince
    #expect(started[.page(id, p2)] != nil && started[.tag(tag.id)] != nil)

    clock.ms += pastHorizon
    #expect(!store.sync.isStale)
    #expect(try store.collectTombstones().isEmpty)
    #expect(try store.pruneAfterFullRefetch(serverKeys: []).isEmpty)
    #expect(store.sync.pendingDeletes.isEmpty && store.sync.pending.isEmpty)
    #expect(store.allTags.contains { $0.id == tag.id })

    // After a relaunch: the clocks are on disk, unchanged; the page and the ink are all still there and come back.
    store = try freshStore(store.rootURL, now: clock.now)
    #expect(store.sync.deadSince == started)
    doc = try store.openNotebook(id, touch: false)
    #expect(try doc.content(for: p1).sync!.meta[s1.id] != nil)
    #expect(doc.trashedPages.map(\.info.id) == [p2])
    try doc.restoreTrashedPage(p2)
    #expect(doc.notebook.pages.map(\.id) == [p1, p2])
    // A version that holds the erased stroke restores it under its own id.
    var restored = false
    for v in await doc.versions(of: p1) {
        let vc = try await doc.content(of: v)
        guard vc.elements.contains(where: { $0.id == s1.id }) else { continue }
        try await doc.restore(v)
        restored = true
        break
    }
    #expect(restored)
    #expect(try doc.content(for: p1).elements.map(\.id) == [s1.id])
    try checkInvariants(doc)
}

/// A collected chunk is never added to again: a device that collects later still holds its tombstones, and new ink in
/// it would make that chunk differ between devices for good (convergence seed 0).
@Test @MainActor func gcNeverReusesACollectedChunkForNewInk() throws {
    let clock = FakeTime(epoch)
    var store = try freshStore(now: clock.now, gc: true)
    var doc = try store.newNotebook().doc
    let id = doc.notebook.id, p = doc.notebook.pages[0].id, q = try doc.addPage().id, s1 = inkStroke(1), t1 = inkStroke(2)
    try doc.apply(.add([s1]), to: p)
    try doc.apply(.add([t1]), to: q)
    let cp = try chunk(doc, p, s1.id), cq = try chunk(doc, q, t1.id)
    try doc.apply(.remove([s1.id]), to: p)
    try doc.apply(.remove([t1.id]), to: q)
    try doc.save()
    _ = try sendAll(store)
    #expect(try collectPastTheHorizon(store, clock).chunks == 2)

    let s2 = inkStroke(3)   // this session's open chunk
    try doc.apply(.add([s2]), to: p)
    #expect(try chunk(doc, p, s2.id) != cp)
    try doc.save()
    store = try freshStore(store.rootURL, now: clock.now, gc: true)   // the persisted one (chunks.json)
    doc = try store.openNotebook(id, touch: false)
    let t2 = inkStroke(4)
    try doc.apply(.add([t2]), to: q)
    #expect(try chunk(doc, q, t2.id) != cq)
}

@Test @MainActor func gcLeavesOutstandingTombstonesAndCollectsAPurgeWithItsRecord() async throws {
    let clock = FakeTime(epoch)
    let store = try freshStore(now: clock.now, gc: true)
    let (doc, p1) = try store.newNotebook()
    let s1 = inkStroke(1)
    let gone = try store.createNotebook(title: "Gone", coverColor: .black).id
    try doc.apply(.add([s1]), to: p1)
    let c1 = try chunk(doc, p1, s1.id)
    try doc.apply(.remove([s1.id]), to: p1)
    try doc.save()
    try store.purgeNotebook(gone)
    _ = try sendAll(store)
    store.sync.acknowledgeDeletes(store.sync.pendingDeletes)
    store.sync.markPending([c1])   // still to send: its tombstone must stay
    let r = try collectPastTheHorizon(store, clock)
    #expect(r.chunks == 0 && r.purges == 1)
    #expect(store.sync.pendingDeletes == [.purge(gone)])
    #expect(try doc.content(for: p1).sync!.meta[s1.id] != nil)
}

@Test @MainActor func aStaleDeviceDropsWhatOthersCollectedAndKeepsItsUnsentWork() async throws {
    let clock = FakeTime(epoch)
    let a = try freshStore(now: clock.now, gc: true), b = try freshStore(now: clock.now, gc: true)
    let (docA, p1) = try a.newNotebook()
    let id = docA.notebook.id, p2 = try docA.addPage().id, s1 = inkStroke(1)
    let purgedID = try a.createNotebook(title: "Purged", coverColor: .black).id
    try docA.apply(.add([s1]), to: p1)
    try docA.save()
    let folder = try a.createFolder(name: "F")
    let server = Server()
    try server.take(from: a)
    #expect(await b.applyIncoming(Array(server.records.values)).held.isEmpty)
    try b.sync.noteCompleteFetch()   // nothing outstanding: B's synced point
    let docB = try b.openNotebook(id, touch: false)
    // B draws s0 and doesn't send it; a complete fetch with something outstanding doesn't move the synced point.
    let s0 = inkStroke(0)
    try docB.apply(.add([s0]), to: p1)
    try docB.save()
    clock.ms += 1_000
    try b.sync.noteCompleteFetch()
    // B edits the notebook A will purge, after its synced point: that work must survive in a copy.
    try b.renameNotebook(purgedID, to: "Mine")

    // A erases s1, trashes p2, deletes the folder, purges a notebook; much later it collects all of it.
    try docA.apply(.remove([s1.id]), to: p1)
    try docA.removePage(p2)
    try docA.save()
    try a.deleteFolder(folder.id)
    try a.purgeNotebook(purgedID)
    try server.take(from: a)
    a.sync.acknowledgeDeletes(a.sync.pendingDeletes)
    let ra = try collectPastTheHorizon(a, clock)
    #expect(ra.libraryItems == 1 && ra.pages == 1 && ra.chunks == 1)
    server.dropDeleted(by: a)
    for k in a.allSyncKeys() where server.records[k] == nil { Issue.record("server lacks \(k)") }

    // B is stale: it fetches everything there is, then prunes.
    let s3 = inkStroke(3)
    try docB.apply(.add([s3]), to: p1)   // drawn after the jump
    try docB.save()
    let r = try await server.refetch(b)
    let ids = Set(try docB.content(for: p1).elements.map(\.id))
    #expect(!ids.contains(s1.id) && ids.isSuperset(of: [s0.id, s3.id]))
    #expect(docB.notebook.sync!.pages[p2] == nil && !docB.notebook.pages.contains { $0.id == p2 })
    #expect(!b.allFolders.contains { $0.id == folder.id })
    #expect(r.purges == 1 && r.recovered[purgedID] != nil && b.notebooks.map(\.title).contains("Mine (Recovered)"))
    #expect(!b.notebooks.contains { $0.id == purgedID })
    try checkInvariants(docB)
}

/// A tombstone that arrives already stamped past the horizon (uploaded late, or by a clock that runs behind) still
/// gets a full horizon on this device, counted from the GC pass that first found it dead (finding 2, ADR-024).
@Test @MainActor func aTombstoneAgesFromWhenThisDeviceFirstFoundItDeadNotFromItsStamp() async throws {
    let clockA = FakeTime(epoch), clockB = FakeTime(epoch + pastHorizon)
    let a = try freshStore(now: clockA.now, gc: true)
    let (doc, p) = try a.newNotebook()
    let s = inkStroke(1)
    try doc.apply(.add([s]), to: p)
    try doc.apply(.remove([s.id]), to: p)
    try doc.save()
    var b = try freshStore(now: clockB.now, gc: true)
    #expect(await b.applyIncoming(try sendAll(a)).held.isEmpty)   // reaches B a horizon after it was stamped
    try b.sync.noteCompleteFetch()
    #expect(try b.collectTombstones().isEmpty, "first found dead now: its clock starts here")
    b = try freshStore(b.rootURL, now: clockB.now, gc: true)   // the start time is kept across a relaunch
    clockB.ms += SyncGC.horizonMillis / 2
    try b.sync.noteCompleteFetch()
    #expect(try b.collectTombstones().isEmpty)
    clockB.ms += SyncGC.horizonMillis / 2 + day
    try b.sync.noteCompleteFetch()
    #expect(try b.collectTombstones().chunks == 1)
}

/// Rule (a): a delete past the horizon may already be collected elsewhere, so nothing brings it back under its id:
/// undo skips it, a version restore gives it a new id, and the trash no longer lists the page.
@Test @MainActor func pastTheHorizonNothingComesBackUnderItsOwnID() async throws {
    let clock = FakeTime(epoch)
    let store = try freshStore(now: clock.now, gc: true)
    let (doc, p) = try store.newNotebook()
    let q = try doc.addPage().id, s = inkStroke(1)
    try doc.apply(.add([s]), to: p)
    try doc.apply(.remove([s.id]), to: p)
    try doc.removePage(q)
    try doc.save()
    _ = try sendAll(store)
    #expect(doc.trashedPages.map(\.info.id) == [q])   // young: still restorable
    // Still inside the horizon, but past the margin for a clock here that runs behind the collector's.
    clock.ms += SyncGC.horizonMillis - SyncGC.skewMarginMillis + day

    #expect(doc.trashedPages.isEmpty)
    #expect(throws: StorageError.self) { try doc.restoreTrashedPage(q) }
    #expect(try doc.undo()?.skipped ?? 0 > 0, "undo of the page delete")
    #expect(!doc.notebook.pages.contains { $0.id == q })
    #expect(try doc.undo()?.skipped == 1, "undo of the erase")
    #expect(try doc.content(for: p).elements.isEmpty)
    try doc.restore(p, to: [s], paper: doc.notebook.pages[0].paper)
    let back = try doc.content(for: p).elements
    #expect(back.count == 1 && back[0].id != s.id && back[0].bounds == s.bounds)
    try checkInvariants(doc)
}

/// Finding 4: undoing a page delete after GC dropped the page is skipped; the page never comes back.
@Test @MainActor func undoingAPageDeleteThatGCDroppedIsSkipped() async throws {
    let clock = FakeTime(epoch)
    let store = try freshStore(now: clock.now, gc: true)
    let doc = try store.newNotebook().doc
    let q = try doc.addPage().id
    try doc.apply(.add([inkStroke(1)]), to: q)
    try doc.removePage(q)
    try doc.save()
    _ = try sendAll(store)
    #expect(try collectPastTheHorizon(store, clock).pages == 1)
    let pages = doc.notebook.pages.map(\.id)
    _ = try doc.undo()
    #expect(doc.notebook.pages.map(\.id) == pages && doc.notebook.sync?.pages[q] == nil)
    try checkInvariants(doc)
}

/// Finding 3 and convergence seed 0: a device whose fetches never completed still goes stale a horizon after the first
/// one, and its prune (synced point zero) drops what the server lost with nothing to send here, keeping new work.
@Test @MainActor func aDeviceWhoseFetchesNeverCompletedGoesStaleAndPrunesWithoutLosingNewWork() async throws {
    let clock = FakeTime(epoch)
    let a = try freshStore(now: clock.now, gc: true), b = try freshStore(now: clock.now, gc: true)
    let id = try a.createNotebook(title: "N", coverColor: .black).id
    let old = try a.createFolder(name: "Old")
    let server = Server()
    try server.take(from: a)
    await server.deliver(to: b)   // a fetch that never completes
    #expect(b.sync.fetchMark?.synced == .zero)
    let new = try b.createFolder(name: "New")
    let docB = try b.openNotebook(id, touch: false)
    let pB = try docB.addPage().id, s = inkStroke(7)
    try docB.apply(.add([s]), to: pB)
    try docB.save()

    try a.deleteFolder(old.id)
    try server.take(from: a)
    #expect(try collectPastTheHorizon(a, clock).libraryItems == 1)
    server.dropDeleted(by: a)

    let r = try await server.refetch(b)
    #expect(!r.serverLost)
    #expect(!b.allFolders.contains { $0.id == old.id } && b.allFolders.contains { $0.id == new.id })
    // The new page was never on the server, but nothing here can tell: it stays, in its place, under new ids.
    #expect(!docB.notebook.pages.contains { $0.id == pB })
    let copy = try #require(docB.notebook.pages.last)
    #expect(try docB.content(for: copy.id).elements.map(\.bounds) == [s.bounds])
    #expect(b.sync.pending.contains(.page(id, copy.id)))
    try checkInvariants(docB)
}

/// Rule (b), convergence seed 0: a stale device's unsent restore of a page another device collected, and its unsent
/// undo of an erase in a collected ink chunk, stay as copies under new ids, never under the collected ones.
@Test @MainActor func aStaleDevicesUnsentWorkOnCollectedRecordsStaysUnderNewIDs() async throws {
    let clock = FakeTime(epoch)
    let a = try freshStore(now: clock.now, gc: true), b = try freshStore(now: clock.now, gc: true)
    let (docA, p1) = try a.newNotebook()
    let id = docA.notebook.id, p2 = try docA.addPage().id, s = inkStroke(1), t = inkStroke(2)
    try docA.apply(.add([s]), to: p2)
    try docA.save()
    let server = Server()
    try server.take(from: a)
    await server.deliver(to: b)
    let docB = try b.openNotebook(id, touch: false)
    try docB.apply(.add([t]), to: p1)
    try docB.apply(.remove([t.id]), to: p1)
    try docB.save()
    try server.take(from: b)
    try docA.removePage(p2)
    try docA.save()
    try server.take(from: a)
    await server.deliver(to: a)
    await server.deliver(to: b)
    try b.sync.noteCompleteFetch()   // B's synced point: all of the above
    // B, offline from here: undoes its erase and restores the page A trashed.
    #expect(try docB.undo()?.skipped == 0)
    _ = try docB.restoreTrashedPage(p2)
    try docB.save()

    let ra = try collectPastTheHorizon(a, clock)
    #expect(ra.pages == 1 && ra.ids.isSuperset(of: [p2, s.id, t.id]))
    server.dropDeleted(by: a)

    let r = try await server.refetch(b)
    #expect(r.ids.isSuperset(of: [p2, s.id, t.id]))
    #expect(docB.notebook.sync!.pages[p2] == nil && docB.notebook.pages.count == 2)
    let copy = try #require(docB.notebook.pages.last)
    let onCopy = try docB.content(for: copy.id).elements, onP1 = try docB.content(for: p1).elements
    #expect(onCopy.map(\.bounds) == [s.bounds] && onCopy[0].id != s.id)
    #expect(onP1.map(\.bounds) == [t.bounds] && onP1[0].id != t.id)
    #expect(Set(try sendAll(b).map(\.key)).isDisjoint(with: [.page(id, p2)]))
    try checkInvariants(docB)
}

/// Rule (a), check 1 (convergence seed 8): a page kept live here only by unsent ink drawn after another device trashed
/// it. Once the trash is past the horizon that device may collect the page any time, so sending the ink would bring
/// the page back under its id. GC moves the work to a copy and deletes the original instead.
@Test @MainActor func unsentInkOnAPageTrashedPastTheHorizonMovesToACopy() async throws {
    let clock = FakeTime(epoch)
    let a = try freshStore(now: clock.now, gc: true), b = try freshStore(now: clock.now, gc: true)
    let docA = try a.newNotebook().doc, id = docA.notebook.id
    let p2 = try docA.addPage().id, s = inkStroke(1)
    try docA.save()
    let server = Server()
    try server.take(from: a)
    await server.deliver(to: b)
    try docA.removePage(p2)
    try docA.save()
    try server.take(from: a)
    clock.ms += 1   // later than the trash, not a same-millisecond tie broken by replica id
    // B, before it sees the trash, draws on the page; the trash arriving leaves the page live (content > trash).
    let docB = try b.openNotebook(id, touch: false)
    try docB.apply(.add([s]), to: p2)
    try docB.save()
    await server.deliver(to: b)
    #expect(docB.notebook.pages.contains { $0.id == p2 })

    clock.ms += pastHorizon
    try b.sync.noteCompleteFetch()
    let r = try b.collectTombstones()
    #expect(r.copied.contains(p2) && r.copied.contains(s.id))
    #expect(docB.notebook.sync!.pages[p2] == nil && !docB.notebook.pages.contains { $0.id == p2 })
    let copy = try #require(docB.notebook.pages.last)
    let onCopy = try docB.content(for: copy.id).elements
    #expect(onCopy.map(\.bounds) == [s.bounds] && onCopy[0].id != s.id)
    #expect(b.sync.pendingDeletes.contains(.page(id, p2)))
    let sent = Set(try sendAll(b).map(\.key))
    #expect(sent.contains(.page(id, copy.id)) && !sent.contains(.page(id, p2)))
    try checkInvariants(docB)
}

/// Check 1 leaves a page alone when sent content newer than the trash keeps it live on the server too (convergence
/// seed 6): no device collects it, and dropping it here would bring it back with the next edit elsewhere.
@Test @MainActor func unsentInkOnAPageAnotherDeviceRevivedStaysPut() async throws {
    let clock = FakeTime(epoch)
    let a = try freshStore(now: clock.now, gc: true), b = try freshStore(now: clock.now, gc: true), c = try freshStore(now: clock.now, gc: true)
    let docA = try a.newNotebook().doc, id = docA.notebook.id
    let p2 = try docA.addPage().id, s = inkStroke(1), t = inkStroke(2)
    try docA.save()
    let server = Server()
    try server.take(from: a)
    await server.deliver(to: b)
    await server.deliver(to: c)
    try docA.removePage(p2)
    try docA.save()
    try server.take(from: a)
    clock.ms += 1
    // C draws before it sees the trash, and sends it: the page is live on the server.
    let docC = try c.openNotebook(id, touch: false)
    try docC.apply(.add([t]), to: p2)
    try docC.save()
    await server.deliver(to: c)   // merged before it sends, as the adapter does on a conflict
    try server.take(from: c)
    let docB = try b.openNotebook(id, touch: false)
    try docB.apply(.add([s]), to: p2)
    try docB.save()
    await server.deliver(to: b)

    clock.ms += pastHorizon
    try b.sync.noteCompleteFetch()
    #expect(docB.notebook.sync!.pages[p2]!.trashedAt != nil)
    let r = try b.collectTombstones()
    #expect(r.copied.isEmpty && !r.ids.contains(p2))
    #expect(Set(try docB.content(for: p2).elements.map(\.id)) == [s.id, t.id])
    #expect(Set(try sendAll(b).map(\.key)).contains(.page(id, p2)))
    try checkInvariants(docB)

    // B also erases C's stroke: C's chunk is now unsent here too, yet the server still has the page live.
    try docB.apply(.remove([t.id]), to: p2)
    try docB.apply(.add([inkStroke(3)]), to: p2)
    try docB.save()
    clock.ms += 86_400_000
    try b.sync.noteCompleteFetch()
    let r2 = try b.collectTombstones()
    #expect(r2.copied.isEmpty && !r2.ids.contains(p2) && !b.sync.pendingDeletes.contains(.page(id, p2)))
    #expect(docB.notebook.pages.contains { $0.id == p2 })
}

/// Finding 1: a stale refetch that finds no notebook at all (an empty or reset zone) drops nothing and sends
/// everything again.
@Test @MainActor func aStaleRefetchOfAnEmptyServerDropsNothingAndSendsEverythingAgain() async throws {
    let clock = FakeTime(epoch)
    let store = try freshStore(now: clock.now, gc: true)
    let id = try store.createNotebook(title: "N", coverColor: .black).id
    let folder = try store.createFolder(name: "F")
    _ = try sendAll(store)
    try store.sync.noteCompleteFetch()
    clock.ms += pastHorizon
    #expect(store.sync.isStale)
    let r = try store.pruneAfterFullRefetch(serverKeys: [])
    #expect(r.serverLost && r.isEmpty)
    #expect(store.notebooks.contains { $0.id == id } && store.allFolders.contains { $0.id == folder.id })
    #expect(store.sync.pending == store.allSyncKeys())
}

/// The same with no notebook at all: an empty server, while a folder here was sent, lost its data.
@Test @MainActor func aStaleRefetchOfAnEmptyServerKeepsALibraryWithNoNotebooks() async throws {
    let clock = FakeTime(epoch)
    let store = try freshStore(now: clock.now, gc: true)
    let folder = try store.createFolder(name: "F")
    _ = try sendAll(store)
    try store.sync.noteCompleteFetch()
    clock.ms += pastHorizon
    let r = try store.pruneAfterFullRefetch(serverKeys: [])
    #expect(r.serverLost && r.isEmpty)
    #expect(store.allFolders.contains { $0.id == folder.id })
    #expect(store.sync.pending.contains(.folder(folder.id)))
}
