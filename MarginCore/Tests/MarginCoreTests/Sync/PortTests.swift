import Foundation
import Testing
@testable import MarginCore

// The adapter-facing ports (ADR-015): building a notebook from records alone, sliced merges, library sync, purge.
// Devices talk store to store here, through `outgoingRecords` and `applyIncoming`, as the CloudKit adapter does.

/// Delivers records one at a time in `order`, retrying everything held with each one (the adapter's inbox).
@MainActor
private func deliverOneByOne(_ records: [SyncRecord], to store: LibraryStore) async -> [SyncRecord] {
    var held: [SyncRecord] = []
    for r in records {
        let result = await store.applyIncoming(held + [r])
        held = (held + [r]).filter { result.held[$0.key] != nil }
    }
    return held
}

/// A library with one notebook: ink on two pages, a trashed page with ink, a card and a tag.
@MainActor
private func richLibrary() throws -> (LibraryStore, UUID) {
    let store = try freshStore(now: FakeTime(epoch).now)
    let tag = try store.createTag(name: "Math")
    let id = try store.createNotebook(title: "Rich", coverColor: .black).id
    let doc = try store.openNotebook(id, touch: false)
    let p1 = doc.notebook.pages[0].id, p2 = try doc.addPage().id, p3 = try doc.addPage().id
    try doc.apply(.add([inkStroke(1), inkStroke(2)]), to: p1)
    try doc.apply(.add([inkStroke(3)]), to: p2)
    try doc.apply(.add([inkStroke(4)]), to: p3)
    try doc.setTags([tag.id], forPage: p1)
    try doc.removePage(p3)
    try doc.save()
    try store.addCards([Card(front: "q", createdAt: .now)], to: id)
    return (store, id)
}

@Test @MainActor func aNotebookIsBuiltFromRecordsAloneInAnyDeliveryOrder() async throws {
    let (a, id) = try richLibrary()
    let records = try sendAll(a, a.allSyncKeys())
    let reference = try canonicalSnapshot(a.openNotebook(id, touch: false))
    var rng = SplitMix64(seed: 3)
    let orders = [records.sorted { $0.key.kind.rank < $1.key.kind.rank }, records.sorted { $0.key.kind.rank > $1.key.kind.rank },
                  records.shuffled(using: &rng), records.shuffled(using: &rng)]
    for order in orders {
        let b = try freshStore(), root = b.rootURL
        #expect(await deliverOneByOne(order, to: b).isEmpty)
        #expect(try canonicalSnapshot(b.openNotebook(id, touch: false)) == reference)
        #expect(b.tags.map(\.name) == ["Math"])
        // What was built is on disk, and nothing is left staged.
        let reloaded = try freshStore(root)
        #expect(try canonicalSnapshot(reloaded.openNotebook(id, touch: false)) == reference)
        #expect(try FileManager.default.contentsOfDirectory(atPath: Layout.notebooksDir(root).path) == ["\(id.uuidString).margin"])
    }
}

@Test @MainActor func aFailureWhileBuildingLeavesNothingAndHoldsTheRecords() async throws {
    let (a, id) = try richLibrary()
    let records = try sendAll(a, a.allSyncKeys()).filter { $0.key.notebookID == id }
    let b = try freshStore(), rootB = b.rootURL
    struct Crash: Error {}
    for step in ["staged", "merged", "beforeMove"] {
        b.materializeFault = { if $0 == step { throw Crash() } }
        let result = await b.applyIncoming(records)
        #expect(Set(result.held.keys) == Set(records.map(\.key)) && result.applied.isEmpty)
        #expect(b.notebooks.isEmpty && result.materialized.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: Layout.notebooksDir(rootB).path).isEmpty)
    }
    // A crash (not a thrown error) leaves the staging folder: the next load removes it.
    let staged = Layout.notebooksDir(rootB).appending(path: ".incoming-\(id.uuidString)")
    try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
    let relaunched = try freshStore(rootB)
    #expect(!FileManager.default.fileExists(atPath: staged.path))
    let result = await relaunched.applyIncoming(records)
    #expect(result.held.isEmpty && result.materialized == [id])
}

@Test @MainActor func aNotebookRecordFromANewerBuildIsHeldAndATrashedOneArrivesInTheTrash() async throws {
    let (a, id) = try richLibrary()
    try a.trashNotebook(id)
    var records = try sendAll(a, a.allSyncKeys()).filter { $0.key.notebookID == id }
    let b = try freshStore()
    let i = records.firstIndex { $0.key.kind == .notebook }!
    records[i].schema = SyncRecord.currentSchema + 1
    let held = await b.applyIncoming(records)
    #expect(Set(held.held.keys) == Set(records.map(\.key)))   // nothing can be built without the notebook record
    #expect(b.notebooks.isEmpty && b.trashedNotebooks.isEmpty)
    records[i].schema = SyncRecord.currentSchema
    _ = await b.applyIncoming(records)
    #expect(b.trashedNotebooks.map(\.id) == [id] && b.notebooks.isEmpty)
}

@Test @MainActor func slicedMergesGiveTheSameResultAndYield() async throws {
    let (a, id) = try richLibrary()
    let records = try sendAll(a, a.allSyncKeys())
    var snapshots: [Data] = [], applied: [Set<RecordKey>] = []
    for size in [1, 3, 50] {
        let b = try freshStore()
        // Something else on the main actor gets to run between slices.
        var ticks = 0, done = false
        let other = Task { @MainActor in while !done { ticks += 1; await Task.yield() } }
        let result = await b.applyIncoming(records.reversed(), sliceSize: size)
        done = true
        await other.value
        if size == 1 { #expect(ticks > 1) }
        #expect(result.held.isEmpty)
        applied.append(result.applied)
        snapshots.append(try canonicalSnapshot(b.openNotebook(id, touch: false)))
    }
    #expect(Set(snapshots).count == 1 && Set(applied).count == 1)
}

// MARK: Library zone

@Test @MainActor func libraryFieldsMergeAndADeletedFolderNeverDeletesNotebooks() async throws {
    let a = try freshStore(now: FakeTime(epoch).now), b = try freshStore(now: FakeTime(epoch).now)
    let folder = try a.createFolder(name: "Work")
    let id = try a.createNotebook(title: "N", coverColor: .black, folderID: folder.id).id
    _ = await b.applyIncoming(try sendAll(a))
    #expect(b.folders.map(\.name) == ["Work"] && b.notebooks(inFolder: folder.id).map(\.id) == [id])

    // Concurrent edits of different fields both survive.
    try a.renameFolder(folder.id, to: "Job")
    try b.setFolderAppearance(folder.id, color: .inkBlue, symbol: "star")
    let fromA = try sendAll(a), fromB = try sendAll(b)
    _ = await b.applyIncoming(fromA)
    _ = await a.applyIncoming(fromB)
    for s in [a, b] { #expect(s.folders.map { "\($0.name) \($0.color == .inkBlue) \($0.symbol ?? "")" } == ["Job true star"]) }

    // A deletes the folder; on B the notebook is still there, at the top level.
    try a.deleteFolder(folder.id)
    let deleted = try sendAll(a).filter { $0.key.kind == .folder }
    let result = await b.applyIncoming(deleted)
    #expect(result.libraryChanged && b.folders.isEmpty)
    #expect(b.notebooks.map(\.id) == [id] && b.notebooks(inFolder: nil).map(\.id) == [id])
}

@Test @MainActor func aFolderCycleFromTwoDevicesShowsAtTheTopLevel() async throws {
    let a = try freshStore(), b = try freshStore()
    let x = try a.createFolder(name: "X"), y = try a.createFolder(name: "Y")
    _ = await b.applyIncoming(try sendAll(a))
    try a.moveFolder(x.id, into: y.id)
    try b.moveFolder(y.id, into: x.id)
    let fromA = try sendAll(a), fromB = try sendAll(b)
    _ = await b.applyIncoming(fromA)
    _ = await a.applyIncoming(fromB)
    for s in [a, b] {
        #expect(Set(s.folders.map(\.id)) == [x.id, y.id] && s.folders.allSatisfy { $0.parentID == nil })
        #expect(Set(s.allFolders.compactMap(\.parentID)) == [x.id, y.id])   // stored as merged; a later move still merges
    }
}

// MARK: Purge

/// Two devices with the same notebook (one page with a stroke): P runs two hours fast, X two hours slow.
@MainActor
private func purgePair() throws -> (p: LibraryStore, x: LibraryStore, id: UUID, page: UUID) {
    let origin = try freshStore(now: FakeTime(epoch - 100_000_000).now)
    let (doc, page) = try origin.newNotebook("Shared")
    try doc.apply(.add([inkStroke(1)]), to: page)
    try doc.save()
    let id = doc.notebook.id, rootP = syncRoot(), rootX = syncRoot()
    for root in [rootP, rootX] { try copyPackage(id, from: origin.rootURL, to: root) }
    return (try freshStore(rootP, now: FakeTime(epoch + 7_200_000).now), try freshStore(rootX, now: FakeTime(epoch - 7_200_000).now), id, page)
}

@Test @MainActor func aPurgeIsFinalTravelsAsATombstoneAndDeletesTheRecords() async throws {
    let (p, x, id, _) = try purgePair()
    let keys = p.allSyncKeys().filter { $0.notebookID == id }
    try p.purgeNotebook(id)
    #expect(p.notebooks.isEmpty && !FileManager.default.fileExists(atPath: Layout.package(p.rootURL, id).path))
    #expect(p.sync.pending == [.purge(id)] && keys.isSubset(of: p.sync.pendingDeletes))
    #expect(p.outgoingRecords(for: keys).values.allSatisfy { $0 == nil })
    let tombstone = try sendAll(p)
    #expect(tombstone.map(\.key) == [.purge(id)])

    let result = await x.applyIncoming(tombstone)
    #expect(result.purged == [id] && result.recovered.isEmpty && x.notebooks.isEmpty)
    #expect(keys.isSubset(of: x.sync.pendingDeletes) && x.sync.pending.isEmpty)
    // A late record of the purged notebook is consumed and deleted, never built again, even after a relaunch.
    let late = try RecordCodec.encode(.notebook(NotebookState(id: id, createdAt: .now, title: "Late", coverColor: .black,
                                                              defaultPageSize: .a4, defaultPaper: .blank, isFavorite: false,
                                                              trashedAt: nil, stamps: [:], folders: [:], tags: [:])), key: .notebook(id))
    let relaunched = try freshStore(x.rootURL)
    let again = await relaunched.applyIncoming([late])
    #expect(again.applied == [.notebook(id)] && relaunched.notebooks.isEmpty && relaunched.isResolvable(zone: RecordKey.zone(id)))
}

@Test @MainActor func aPurgeInterruptedByACrashFinishesOnTheNextLoad() async throws {
    let (p, x, id, _) = try purgePair()
    // X saved the tombstone (purged.json) and crashed before removing the package.
    try p.purgeNotebook(id)
    let tombstone = try Data(contentsOf: p.rootURL.appending(path: ".sync/purged.json"))
    try FileManager.default.createDirectory(at: x.rootURL.appending(path: ".sync"), withIntermediateDirectories: true)
    try tombstone.write(to: x.rootURL.appending(path: ".sync/purged.json"))
    let relaunched = try freshStore(x.rootURL)
    #expect(relaunched.notebooks.isEmpty && !FileManager.default.fileExists(atPath: Layout.package(x.rootURL, id).path))
    #expect(relaunched.sync.pending.contains(.purge(id)) && relaunched.sync.pendingDeletes.contains(.notebook(id)))
}

/// Work X did that P never saw, in a shape only one part of the keep test (`caughtBy`) catches.
private struct UnseenWork: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let caughtBy: KeepReason
    /// P then draws on that page, on its fast clock, so its page stamps are newer than anything X wrote.
    var purgerDraws = true
    let setUp: @MainActor @Sendable (_ p: LibraryStore, _ x: LibraryStore, _ id: UUID, _ page: UUID) async throws -> Void

    static let all = [
        UnseenWork(testDescription: "sent ink", caughtBy: .chunk) { _, x, id, page in
            try edit(x, id) { try $0.apply(.add([inkStroke(9)]), to: page) }
            _ = try sendAll(x)   // sent: nothing outstanding, and the purger never fetched it
        },
        UnseenWork(testDescription: "a blank page", caughtBy: .unknownPage) { _, x, id, _ in
            try edit(x, id) { try $0.addPage() }   // no ink, so only the unknown-page part sees it
            _ = try sendAll(x)
        },
        UnseenWork(testDescription: "an edit whose send was never answered", caughtBy: .outstanding) { p, x, id, page in
            try edit(x, id) { try $0.apply(.update([$0.content(for: page).elements[0].coloured(.inkBlue)]), to: page) }
            // The purger got it, but X never got the server's answer: still pending here, so only `outstanding` sees it.
            _ = await p.applyIncoming(x.outgoingRecords(for: x.sync.pending).values.compactMap { $0 })
        },
        UnseenWork(testDescription: "sent paper", caughtBy: .pageContent) { _, x, id, page in
            try edit(x, id) { try $0.setPaper(.lined, for: page) }   // no ink changes, a known page: only its paper register moved
            _ = try sendAll(x)
        },
        UnseenWork(testDescription: "a sent flashcard", caughtBy: .fields) { _, x, id, _ in
            try x.addCards([Card(front: "unseen", createdAt: .now)], to: id)
            _ = try sendAll(x)
        },
        // X restores a notebook from the trash; P, which never fetched the restore, empties its trash.
        UnseenWork(testDescription: "a restore from the trash", caughtBy: .fields, purgerDraws: false) { p, x, id, _ in
            try x.trashNotebook(id)
            _ = await p.applyIncoming(try sendAll(x))
            #expect(p.trashedNotebooks.map(\.id) == [id])
            try x.restoreNotebook(id)
            _ = try sendAll(x)
        },
        // The purger's own newer writes never hide work it didn't see.
        UnseenWork(testDescription: "a card, past the purger's own card", caughtBy: .fields, purgerDraws: false) { p, x, id, _ in
            try x.addCards([Card(front: "unseen", createdAt: .now)], to: id)
            _ = try sendAll(x)
            try p.addCards([Card(front: "p own", createdAt: .now)], to: id)   // P's newer sidecar stamp
        },
        UnseenWork(testDescription: "a rename, past the purger's newer card", caughtBy: .fields, purgerDraws: false) { p, x, id, _ in
            try x.renameNotebook(id, to: "Renamed on X")
            _ = try sendAll(x)
            try p.addCards([Card(front: "p own", createdAt: .now)], to: id)
        },
        UnseenWork(testDescription: "a recolour, past the purger's newer ink", caughtBy: .chunk) { _, x, id, page in
            try edit(x, id) { try $0.apply(.update([$0.content(for: page).elements[0].coloured(.inkBlue)]), to: page) }
            _ = try sendAll(x)
        },
        // The purger fetched X's text box, but not X's later edit of its text.
        UnseenWork(testDescription: "a text edit, past the purger's newer ink", caughtBy: .chunk) { p, x, id, page in
            var box = TextElement(frame: CGRect(x: 0, y: 0, width: 80, height: 20), text: "draft", fontSize: 14)
            try edit(x, id) { try $0.apply(.add([.text(box)]), to: page) }
            _ = await p.applyIncoming(try sendAll(x))
            box.text = "final answer"
            try edit(x, id) { try $0.apply(.update([.text(box)]), to: page) }
            _ = try sendAll(x)
        },
    ]

    /// Runs the work, then P's purge reaches X. Whether X kept a copy, with parts of the keep test turned off.
    @MainActor func isKept(off: Set<KeepReason> = []) async throws -> Bool {
        let (p, x, id, page) = try purgePair()
        x.keepTestOff = off
        try await setUp(p, x, id, page)
        if purgerDraws { try edit(p, id) { try $0.apply(.add([inkStroke(50)]), to: page) } }
        try p.purgeNotebook(id)
        let result = await x.applyIncoming(try sendAll(p))
        #expect(result.purged == [id] && x.openDocument(id) == nil)
        return !result.recovered.isEmpty
    }
}

/// X keeps a copy; with the part of the keep test that catches the work turned off, X would lose it.
@Test(arguments: UnseenWork.all) @MainActor private func theKeepTestCatches(_ work: UnseenWork) async throws {
    #expect(try await work.isKept())
    #expect(try await !work.isKept(off: [work.caughtBy]))
}

/// No false copies: the purger's own later writes (ink, a recolour of another device's stroke, a card, a rename)
/// replace registers, but a device that holds nothing the purger missed keeps nothing.
@Test @MainActor func aDeviceWithNothingUnseenKeepsNoCopyAfterThePurgersOwnEdits() async throws {
    let nothing = UnseenWork(testDescription: "nothing", caughtBy: .chunk) { p, _, id, page in
        try edit(p, id) { try $0.apply(.update([$0.content(for: page).elements[0].coloured(.inkBlue)]), to: page) }
        try p.renameNotebook(id, to: "P's name")
        try p.addCards([Card(front: "p own", createdAt: .now)], to: id)
    }
    #expect(try await !nothing.isKept())
}

@Test @MainActor func aRecoveredCopyKeepsTrashedPagesTagsAndTheUnseenInk() async throws {
    let (p, x, id, page) = try purgePair()
    let tag = try x.createTag(name: "kept")
    let d = try x.openNotebook(id, touch: false)
    let extra = try d.addPage().id
    try d.apply(.add([inkStroke(7)]), to: extra)
    try d.setTags([tag.id], forPage: page)
    try d.removePage(extra)
    try d.save()
    try p.purgeNotebook(id)
    let result = await x.applyIncoming(try sendAll(p))
    let copy = try x.openNotebook(try #require(result.recovered[id]))
    #expect(copy.notebook.title == "Shared (Recovered)" && copy.notebook.pages.count == 2)
    #expect(copy.notebook.pages[0].tagIDs == [tag.id])
    #expect(try copy.content(for: copy.notebook.pages[1].id).elements.count == 1)
    #expect(x.sync.pending.contains(.notebook(copy.notebook.id)))
}

/// X has nothing the purger missed, but a side file it can't read might: the purge is held, nothing is deleted.
@Test @MainActor func anUnreadableSideFileHoldsThePurge() async throws {
    for name in [RecordingState.fileName, CardState.fileName] {
        let (p, x, id, _) = try purgePair()
        let file = Layout.package(x.rootURL, id).appending(path: name), garbage = Data("garbage".utf8)
        try garbage.write(to: file)
        try p.purgeNotebook(id)
        let tombstone = try sendAll(p)
        let held = await x.applyIncoming(tombstone)
        #expect(held.held[.purge(id)] != nil && held.purged.isEmpty && x.purged[id] == nil, "\(name)")
        #expect(try Data(contentsOf: file) == garbage)
        // Once the file reads again, the purge goes through.
        try FileManager.default.removeItem(at: file)
        let result = await x.applyIncoming(tombstone)
        #expect(result.purged == [id] && result.recovered.isEmpty && result.held.isEmpty, "\(name)")
    }
}

/// An asset file that is already gone can't be saved; it mustn't stop the rest from being copied.
@Test @MainActor func aMissingAssetNeverHoldsThePurge() async throws {
    let (p, x, id, page) = try purgePair()
    let d = try x.openNotebook(id, touch: false)
    let asset = try d.addAsset(Data("image".utf8), kind: .image)
    try d.apply(.add([.image(ImageElement(frame: CGRect(x: 0, y: 0, width: 10, height: 10), assetID: asset.id))]), to: page)
    try d.save()
    let audio = x.rootURL.appending(path: "take.m4a")
    try Data("audio".utf8).write(to: audio)
    let recording = try x.addRecording(notebookID: id, fileAt: audio, startedAt: .now, duration: 1)
    for gone in [asset.id, recording.assetID] { try FileManager.default.removeItem(at: d.assetURL(gone)) }
    try p.purgeNotebook(id)
    let result = await x.applyIncoming(try sendAll(p))
    #expect(result.held.isEmpty && result.purged == [id])
    let copy = try x.openNotebook(try #require(result.recovered[id]))
    #expect(try copy.content(for: copy.notebook.pages[0].id).elements.count == 2)
}

/// C fetches X's new ink and P's purge in one batch (X may be gone by then): the ink is merged first and kept.
@Test @MainActor func aPurgeInTheSameBatchAsUnseenInkStillKeepsIt() async throws {
    for slice in [1, 50] {
        let (p, x, id, page) = try purgePair()
        let rootC = syncRoot()
        try copyPackage(id, from: p.rootURL, to: rootC)
        let c = try freshStore(rootC)
        #expect(c.sync.outstanding.isEmpty)
        try edit(x, id) { try $0.apply(.add([inkStroke(9)]), to: page) }
        let fromX = try sendAll(x)
        try p.purgeNotebook(id)
        let result = await c.applyIncoming(fromX + (try sendAll(p)), sliceSize: slice)
        #expect(result.purged == [id] && result.held.isEmpty, "slice \(slice)")
        let copy = try c.openNotebook(try #require(result.recovered[id], "slice \(slice)"), touch: false)
        #expect(try copy.content(for: copy.notebook.pages[0].id).elements.count == 2)
    }
}

@Test @MainActor func anOpenEditorRefusesEditsOnceAPurgeArrives() async throws {
    let (p, x, id, page) = try purgePair()
    let open = try x.openNotebook(id)
    try p.purgeNotebook(id)
    let result = await x.applyIncoming(try sendAll(p))
    #expect(result.purged == [id] && open.isDeleted)
    #expect(throws: StorageError.notebookDeleted(id)) { try open.apply(.add([inkStroke(3)]), to: page) }
    #expect(throws: StorageError.notebookDeleted(id)) { try open.addPage() }
    #expect(x.sync.outstanding.isEmpty)   // nothing stamped for the purged zone
}

/// An unreadable purged.json is not an empty one: purged ids are never built again, and nothing overwrites it.
@Test @MainActor func anUnreadablePurgeListHoldsUnknownNotebooksAndIsNeverOverwritten() async throws {
    let (p, _, id, _) = try purgePair()
    let rootC = syncRoot()
    let notebookRecord = try sendAll(p, [.notebook(id)])
    try p.purgeNotebook(id)
    let c = try freshStore(rootC)
    _ = await c.applyIncoming(try sendAll(p))
    #expect(c.purged[id] != nil)
    let file = rootC.appending(path: ".sync/purged.json")
    try Data("{not json".utf8).write(to: file)
    let relaunched = try freshStore(rootC)
    // A late record of the purged id is held, never built.
    let late = await relaunched.applyIncoming(notebookRecord)
    #expect(late.held[.notebook(id)] != nil && relaunched.notebooks.isEmpty && !relaunched.isResolvable(zone: RecordKey.zone(id)))
    // No purge here or from elsewhere overwrites the file, and a tombstone to resend stays pending.
    let other = try relaunched.createNotebook(title: "Other", coverColor: .black).id
    #expect(throws: (any Error).self) { try relaunched.purgeNotebook(other) }
    #expect(relaunched.notebooks.map(\.id) == [other])
    relaunched.sync.markPending([.purge(id)])
    #expect(relaunched.outgoingRecords(for: [.purge(id)])[.purge(id)] == nil)
    #expect(try Data(contentsOf: file) == Data("{not json".utf8))
}
