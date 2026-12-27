import CloudKit
import Foundation
import Testing
@testable import MarginCloud
@testable import MarginCore

// ADR-024 through the coordinator: GC after a complete fetch, a stale device refetches and prunes before it sends,
// and a held fetch restarts the engine from its saved state once a full inbox drains.

@Test @MainActor func aStaleDeviceRefetchesAndPrunesBeforeSendingAndGCDeletesReachTheServer() async throws {
    let w = try World(devices: 2, gc: true)
    let (a, b) = (w.devices[0], w.devices[1])
    for d in w.devices { d.coordinator.start() }
    let s1 = stroke(1)
    try a.doc().apply(.add([s1]), to: w.page)
    await w.rounds()
    let chunk = CloudRecords.recordName(.inkChunk(w.notebook, page: w.page, chunk: try a.doc().content(for: w.page).sync!.meta[s1.id]!.chunk))
    #expect(w.server.entries[chunk] != nil)
    try a.doc().apply(.remove([s1.id]), to: w.page)
    await a.sync()   // B never hears of the erase
    w.clock.now += 86_400
    await a.sync()   // A's next daily GC finds s1 dead: its tombstone ages from here (ADR-024)
    let s0 = stroke(3)
    try b.doc().apply(.add([s0]), to: w.page)   // B's unsent work

    w.clock.now += SyncGC.horizon + 86_400
    #expect(b.store.sync.isStale)
    b.coordinator.schedule()
    #expect(b.coordinator.nextBatch(b.engine.pending).isEmpty)   // stale: sends nothing
    // A was asleep past the horizon too: its next fetch restarts it as a refetch, the one after collects s1.
    await a.sync()
    #expect(a.coordinator.refetching)
    await a.sync()
    #expect(!a.coordinator.refetching && !a.store.sync.isStale)
    #expect(try a.doc().content(for: w.page).sync!.meta[s1.id] == nil)
    #expect(w.server.entries[chunk] == nil)

    await b.sync()
    await b.sync()   // the refetch: the chunk is gone and nothing of it is newer here, so s1 goes
    #expect(!b.coordinator.refetching)
    await w.rounds()
    #expect(try a.snapshot() == b.snapshot())
    for d in w.devices {
        let c = try d.doc().content(for: w.page)
        #expect(c.sync!.meta[s1.id] == nil && c.elements.map(\.id) == [s0.id])
        #expect(d.store.sync.outstanding.isEmpty)
    }
}

/// Finding 1: a stale refetch broken off by a zone error saw only part of the server. Nothing it lacks may be taken
/// as collected: no prune, still stale and sending nothing, until a fetch completes.
@Test @MainActor func aStaleRefetchBrokenOffByAZoneErrorPrunesNothingUntilAFetchCompletes() async throws {
    let w = try World(devices: 2, gc: true)
    let (a, b) = (w.devices[0], w.devices[1])
    for d in w.devices { d.coordinator.start() }
    let s1 = stroke(1), s0 = stroke(3)
    try a.doc().apply(.add([s1]), to: w.page)
    await w.rounds()
    try b.doc().apply(.add([s0]), to: w.page)   // B's unsent work
    w.clock.now += SyncGC.horizon + 86_400
    await b.sync()
    #expect(b.coordinator.refetching)
    b.engine.failZoneFetchAfter = 1
    await b.sync()
    #expect(b.coordinator.refetching && b.store.sync.isStale)
    #expect(b.coordinator.nextBatch(b.engine.pending).isEmpty)
    #expect(Set(try b.doc().content(for: w.page).elements.map(\.id)) == [s1.id, s0.id])
    await b.sync()   // completes: nothing was collected, so nothing goes
    #expect(!b.coordinator.refetching && !b.store.sync.isStale)
    #expect(Set(try b.doc().content(for: w.page).elements.map(\.id)) == [s1.id, s0.id])
    await w.rounds(4)
    #expect(try a.snapshot() == b.snapshot())
}

/// Finding 1: a stale device whose zone was deleted, or emptied, keeps everything and sends it all again: an
/// empty server is a lost one, not one where every record was collected.
@Test @MainActor func aStaleDeviceFindingItsZoneDeletedOrEmptyKeepsEverythingAndSendsItAgain() async throws {
    for deleted in [true, false] {
        let w = try World(devices: 1, gc: true)
        let a = w.devices[0]
        a.coordinator.start()
        let s1 = stroke(1)
        try a.doc().apply(.add([s1]), to: w.page)
        let folder = try a.store.createFolder(name: "F")
        await w.rounds()
        let uploaded = Set(w.server.entries.keys)
        if deleted { w.server.deleteZone() } else { w.server.wipeRecords() }
        w.clock.now += SyncGC.horizon + 86_400
        #expect(a.store.sync.isStale)
        await w.rounds(5)
        #expect(!a.coordinator.refetching && !a.store.sync.isStale, "deleted: \(deleted)")
        #expect(try a.doc().content(for: w.page).elements.map(\.id) == [s1.id], "deleted: \(deleted)")
        #expect(a.store.folders.contains { $0.id == folder.id }, "deleted: \(deleted)")
        #expect(Set(w.server.entries.keys) == uploaded, "deleted: \(deleted)")
    }
}

@Test @MainActor func aDrainedInboxRestartsTheEngineFromItsSavedStateAndIgnoresTheOldOne() async throws {
    let (w, a) = try await World.withOneSyncedDevice()
    final class Starts { var states: [Data?] = [] }
    let starts = Starts()
    let c = try w.emptyDevice { starts.states.append($0) }
    c.coordinator.inbox.limit = (count: 1, bytes: Int.max)
    let saved = try JSONEncoder().encode([0, w.server.generation])
    await c.coordinator.handle(.state(saved))
    let all = w.server.changes(since: 0)
    func kind(_ r: CKRecord) -> RecordKey.Kind? { CloudRecords.key(r.recordID)?.kind }
    #expect(all.filter { kind($0) == .page }.count >= 2)
    await c.coordinator.handle(.fetched(all.filter { kind($0) == .page }))   // one parked, one doesn't fit: held
    await c.coordinator.handle(.state(Data([7])))
    let old = c.engine
    await c.coordinator.handle(.didFetch)   // the inbox is still full: stays held
    #expect(c.coordinator.engine === old)
    await c.coordinator.handle(.fetched(all.filter { kind($0) == .notebook }))
    #expect(c.coordinator.inbox.names.isEmpty)
    await c.coordinator.handle(.didFetch)   // drained: a new engine from the saved state
    #expect(c.coordinator.engine !== old && starts.states.count == 2 && starts.states.last == saved)
    await c.coordinator.handle(.state(Data([9])), from: old)   // a late event of the old engine
    #expect(try Data(contentsOf: c.coordinator.stateURL) == saved)
    await c.sync()
    #expect(try c.snapshot() == a.snapshot())
    #expect(c.coordinator.problem == nil)
}

/// Review #1: a stale start forgets the engine state, so CKSyncEngine sends `signIn`. That must not end the refetch
/// (marking everything pending would resend what others collected, and the stale check would restart it forever).
@Test @MainActor func aSignInDuringAStaleRefetchKeepsTheRefetch() async throws {
    let w = try World(devices: 1, gc: true)
    let a = w.devices[0]
    a.coordinator.start()
    await a.coordinator.handle(.account(.signIn(user: "a")))
    await a.sync()
    try a.doc().apply(.add([stroke(1)]), to: w.page)
    w.clock.now += SyncGC.horizon + 86_400
    a.coordinator.stop()
    a.coordinator.start()
    #expect(a.coordinator.refetching)
    await a.coordinator.handle(.account(.signIn(user: "a")))
    #expect(a.coordinator.refetching && a.coordinator.problem == nil)
    #expect(a.coordinator.nextBatch(a.engine.pending).isEmpty)
    await a.sync()
    #expect(!a.coordinator.refetching && !a.store.sync.isStale)
    await a.sync()
    #expect(a.store.sync.outstanding.isEmpty)
}

/// ADR-032: a notebook repaired while sync runs. Everything is fetched again before anything is sent, so the title the
/// repair lost comes back and the server's record is never replaced by a guess.
@Test @MainActor func aRepairedNotebookIsFetchedAgainBeforeItIsSent() async throws {
    let w = try World(devices: 2)
    let (a, b) = (w.devices[0], w.devices[1])
    for d in w.devices { d.coordinator.start() }
    let s1 = stroke(1)
    try a.doc().apply(.add([s1]), to: w.page)
    try a.doc().setTitle("Physics")
    await w.rounds()
    let pages = try a.doc().notebook.pages.map(\.id)

    // B restarts with a damaged notebook.json: a new store, because an open notebook would write it again.
    try Data("garbage".utf8).write(to: Layout.notebookFile(Layout.package(b.root, w.notebook)))
    let b2 = try w.restarted(b)
    let before = b2.engine
    #expect(throws: StorageError.self) { try b2.doc() }
    try b2.store.repairNotebook(w.notebook)
    b2.store.sync.markPending(b2.store.allSyncKeys())
    #expect(b2.store.outgoingRecords(for: b2.store.sync.pending).isEmpty)
    b2.coordinator.schedule()
    #expect(b2.engine !== before && before.cancelled && !b2.store.sync.needsRefetch)

    for _ in 0..<3 { await b2.sync(); await a.sync() }
    #expect(try a.doc().notebook.title == "Physics" && a.doc().notebook.pages.map(\.id) == pages)
    #expect(try a.snapshot() == b2.snapshot())
    #expect(b2.store.sync.outstanding.isEmpty)
}
