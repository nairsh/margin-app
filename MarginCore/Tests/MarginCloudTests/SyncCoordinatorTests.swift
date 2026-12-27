import CloudKit
import Foundation
import Testing
@testable import MarginCloud
@testable import MarginCore

// The coordinator against a fake engine and server: no iCloud, no network. Every loop is capped.

@Test @MainActor func twoDevicesConvergeThroughTheCoordinator() async throws {
    let (w, a, b) = try await World.withTwoSyncedDevices()
    #expect(try a.snapshot() == b.snapshot())

    // Concurrent edits: ink on the same page from both, a title and a card from B.
    try a.doc().apply(.add([stroke(1)]), to: w.page)
    try b.doc().apply(.add([stroke(2)]), to: w.page)
    try b.doc().setTitle("From B")
    try b.store.addCards([Card(front: "q", back: "a")], to: w.notebook)
    await w.rounds()

    #expect(try a.snapshot() == b.snapshot())
    #expect(try a.doc().content(for: w.page).elements.count == 2)
    #expect(try a.doc().notebook.title == "From B")
    for d in w.devices {
        #expect(d.store.sync.outstanding.isEmpty)
        #expect(d.coordinator.status == .synced)
        #expect(d.coordinator.status(notebook: w.notebook) == .synced)
    }
}

@Test @MainActor func aConflictMergesTheServerCopyAndTakesItsTag() async throws {
    let (w, a, b) = try await World.withTwoSyncedDevices()
    let key = RecordKey.notebook(w.notebook), name = CloudRecords.recordName(key)

    try a.doc().setTitle("From A")
    try a.doc().apply(.add([stroke(1)]), to: w.page)
    await a.sync()
    try b.doc().apply(.add([stroke(2)]), to: w.page)
    try b.doc().setTitle("From B")
    // B sends without fetching first: its notebook record is stale on the server.
    let before = w.server.conflicts
    b.coordinator.schedule()
    try await b.engine.sendChanges()
    #expect(w.server.conflicts > before)

    // B merged A's copy, took the server's tag and resent: nothing is left, and the cache has the latest tag.
    #expect(b.store.sync.outstanding.isEmpty)
    let fields = try #require(b.coordinator.cachedSystemFields(key))
    let cached = try #require(CloudRecords.record(systemFields: fields))
    #expect(cached.recordID.zoneID.ownerName == "v\(w.server.entries[name]!.version)")

    await a.sync()
    await b.sync()
    #expect(try a.snapshot() == b.snapshot())
    #expect(try a.doc().content(for: w.page).elements.count == 2)
}

@Test @MainActor func lostRepliesAreResentAndNeverCleared() async throws {
    let w = try World(devices: 2)
    let (a, b) = (w.devices[0], w.devices[1])
    a.coordinator.start()
    a.engine.answerLimit = 1   // the server saves every record but answers only the first of each batch
    await a.sync()
    #expect(!a.store.sync.outstanding.isEmpty)
    #expect(a.store.sync.inFlight.isEmpty)   // unanswered keys went back to pending at the end of the send
    #expect(a.coordinator.status == .syncing)

    a.engine.answerLimit = .max
    await a.sync()
    #expect(a.store.sync.outstanding.isEmpty)
    #expect(a.coordinator.status == .synced)

    b.coordinator.start()
    await w.rounds()
    #expect(try a.snapshot() == b.snapshot())
}

@Test @MainActor func anAckNeverClearsAnEditMadeDuringTheSend() async throws {
    let (w, a, b) = try await World.withTwoSyncedDevices()
    let key = RecordKey.notebook(w.notebook)

    try a.doc().setTitle("one")
    a.coordinator.schedule()
    let batch = a.coordinator.nextBatch(a.engine.pending)
    #expect(a.store.sync.inFlight.contains(key))
    try a.doc().setTitle("two")   // while "one" is on its way
    let saved = batch.compactMap { try? w.server.save($0).get() }
    await a.coordinator.handle(.sent(saved: saved, failed: []))
    await a.coordinator.handle(.didSend)
    #expect(a.store.sync.pending.contains(key))

    await a.sync()
    await b.sync()
    #expect(try b.doc().notebook.title == "two")
}

@Test @MainActor func aDeletedZoneIsMadeAgainWithEverything() async throws {
    let w = try World(devices: 2)
    let (a, b) = (w.devices[0], w.devices[1])
    for d in w.devices { d.coordinator.start() }
    try a.doc().apply(.add([stroke(1)]), to: w.page)
    await w.rounds()
    let count = w.server.entries.count

    w.server.deleteZone()   // e.g. the user deleted the app's data in Settings
    try b.doc().apply(.add([stroke(2)]), to: w.page)
    await a.sync()
    #expect(w.server.zoneExists)
    #expect(w.server.entries.count >= count)
    #expect(a.store.sync.outstanding.isEmpty)

    await w.rounds()
    #expect(try a.snapshot() == b.snapshot())
    #expect(try a.doc().content(for: w.page).elements.count == 2)
    for d in w.devices { #expect(d.coordinator.status == .synced) }
}

@Test @MainActor func aSendToAMissingZoneResetsIt() async throws {
    let (w, a) = try await World.withOneSyncedDevice()
    w.server.deleteZone()
    try a.doc().setTitle("after")
    a.coordinator.schedule()
    try await a.engine.sendChanges()   // no fetch first: the save fails with zoneNotFound
    await a.sync()
    #expect(w.server.entries[CloudRecords.recordName(.notebook(w.notebook))] != nil)
    #expect(a.store.sync.outstanding.isEmpty)
}

@Test @MainActor func quotaExceededBacksOffAndShowsIt() async throws {
    let (w, a) = try await World.withOneSyncedDevice()
    w.server.failures[CloudRecords.recordName(.notebook(w.notebook))] = .quotaExceeded
    try a.doc().setTitle("big")
    await a.sync()
    #expect(a.coordinator.status == .error(.quotaExceeded))
    #expect(a.coordinator.status(notebook: w.notebook) == .error(.quotaExceeded))

    a.coordinator.schedule()
    #expect(a.engine.pending.isEmpty)   // waits out the backoff
    w.clock.now += SyncCoordinator.quotaBackoff + 1
    await a.sync()
    #expect(a.coordinator.status == .synced)
}

@Test @MainActor func networkErrorsShowOfflineAndRetry() async throws {
    let (w, a) = try await World.withOneSyncedDevice()
    let key = RecordKey.notebook(w.notebook)
    w.server.failures[CloudRecords.recordName(key)] = .networkUnavailable
    try a.doc().setTitle("later")
    a.coordinator.schedule()
    var saved: [CKRecord] = [], failed: [(record: CKRecord, error: CKError)] = []
    for record in a.coordinator.nextBatch(a.engine.pending) {
        switch w.server.save(record) {
        case .success(let s): saved.append(s)
        case .failure(let e): failed.append((record, e))
        }
    }
    #expect(failed.map(\.error.code) == [.networkUnavailable])
    await a.coordinator.handle(.sent(saved: saved, failed: failed))
    #expect(a.coordinator.status == .offline)
    #expect(a.store.sync.pending.contains(key))
    await a.sync()
    #expect(a.coordinator.status == .synced)
}

/// Finding 6: an engine the coordinator replaced (account switch, restart) that still asks for a batch gets nothing,
/// and nothing moves to in-flight: only the current engine's answers can clear it, and it may be another account's.
@Test @MainActor func aReplacedEngineGetsNoBatchesOrDeletes() async throws {
    let (_, a) = try await World.withOneSyncedDevice()
    let old = a.engine
    await a.coordinator.handle(.account(.switchAccounts))
    a.coordinator.adoptCurrentAccount()
    #expect(a.coordinator.engine !== old)
    try a.doc().setTitle("new")
    a.coordinator.schedule()
    #expect(!a.store.sync.pending.isEmpty)
    #expect(a.coordinator.nextBatch(old.pending + a.engine.pending, from: old).isEmpty)
    #expect(a.coordinator.nextDeletes(old.pending, from: old).isEmpty)
    #expect(a.store.sync.inFlight.isEmpty)
    #expect(!a.coordinator.nextBatch(a.engine.pending, from: a.engine).isEmpty)
}

@Test @MainActor func accountChangesStopSyncAndKeepLocalData() async throws {
    let (_, a) = try await World.withOneSyncedDevice()

    await a.coordinator.handle(.account(.switchAccounts))
    #expect(a.coordinator.engine == nil)
    #expect(a.coordinator.status == .error(.accountChanged))
    a.coordinator.adoptCurrentAccount()
    #expect(a.coordinator.engine != nil)
    #expect(a.coordinator.status == .syncing)   // everything goes to the new account
    await a.sync()
    #expect(a.coordinator.status == .synced)

    await a.coordinator.handle(.account(.signOut(user: "a")))
    #expect(a.coordinator.status == .off)
    #expect(a.coordinator.engine == nil)
    #expect(!FileManager.default.fileExists(atPath: a.coordinator.stateURL.path))
    #expect(try a.doc().notebook.title == "Shared")
}

/// Review #3: after a sign-out the engine starts with no state. Nothing goes out until its `signIn` names the account;
/// a different one stops with `accountChanged`, as a switch does.
@Test @MainActor func aSignOutThenAnotherAccountAsksBeforeSending() async throws {
    let w = try World(devices: 2)
    let (a, b) = (w.devices[0], w.devices[1])
    a.coordinator.start()
    b.coordinator.start()
    await a.coordinator.handle(.account(.signIn(user: "a")))
    await a.sync()
    await a.coordinator.handle(.account(.signOut(user: "a")))
    let d = try a.doc()
    try d.setTitle("after")
    try d.save()

    let again = try w.restarted(a)
    #expect(again.coordinator.awaitingAccount && !again.engine.zoneSaveRequested)
    try b.doc().setTitle("from b")   // stands in for the other account's records
    await b.sync()
    let seq = w.server.seq
    await again.sync()   // no signIn yet: nothing sent, merged or saved
    #expect(w.server.seq == seq)
    #expect(try again.doc().notebook.title == "after")
    #expect(!FileManager.default.fileExists(atPath: again.coordinator.stateURL.path))
    await again.coordinator.handle(.account(.signIn(user: "b")))
    #expect(again.coordinator.status == .error(.accountChanged))
    #expect(again.coordinator.engine == nil)
    #expect(w.server.seq == seq)

    again.coordinator.adoptCurrentAccount()
    #expect(!again.coordinator.awaitingAccount)
    await again.coordinator.handle(.account(.signIn(user: "b")))
    await again.sync()
    #expect(again.coordinator.status == .synced)
    #expect(w.server.seq > seq)
}

/// The same account back after a sign-out: syncing resumes. The account comes from the sign-out itself (a library
/// that synced before accounts were kept).
@Test @MainActor func aSignOutThenTheSameAccountResumes() async throws {
    let (w, a) = try await World.withOneSyncedDevice()
    await a.coordinator.handle(.account(.signOut(user: "a")))
    try a.doc().setTitle("after")

    let again = try w.restarted(a)
    let seq = w.server.seq
    let first = again.engine
    await again.sync()   // a fetch before the signIn is dropped, so the engine starts again once it matches
    await again.coordinator.handle(.account(.signIn(user: "a")))
    #expect(again.coordinator.problem == nil && !again.coordinator.awaitingAccount)
    #expect(again.coordinator.engine !== first)
    await again.sync()
    #expect(again.coordinator.status == .synced)
    #expect(w.server.seq > seq)
}

/// Review #2: offline ends with a fetch that reaches the server, even with nothing new to fetch or send.
@Test @MainActor func offlineEndsWithAFetchThatHasNothingNew() async throws {
    let (_, a) = try await World.withOneSyncedDevice()
    await a.coordinator.handle(.zoneFetchFailed(CKError(.networkFailure)))
    await a.coordinator.handle(.didFetch)
    #expect(a.coordinator.status == .offline)
    await a.coordinator.syncNow()
    #expect(a.coordinator.status == .synced)
}

@Test @MainActor func engineStateIsSavedAndHandedBackOnRestart() async throws {
    let (w, a) = try await World.withOneSyncedDevice()
    let saved = try Data(contentsOf: a.coordinator.stateURL)
    a.coordinator.stop()

    var handed: Data?
    let again = try w.restarted(a) { handed = $0 }
    #expect(handed == saved)
    #expect(again.store.sync.outstanding.isEmpty)   // a restart with state does not resend everything
}

@Test @MainActor func recordsThatCantBeMergedYetAreKeptUntilTheyCan() async throws {
    let w = try World(devices: 1)
    let a = w.devices[0]
    a.coordinator.start()
    try a.doc().setTitle("From A")
    await a.sync()

    // A device without the notebook first gets everything but the Notebook record: all parked.
    let c = try w.emptyDevice()
    let all = w.server.changes(since: 0)
    let isNotebook = { (r: CKRecord) in CloudRecords.key(r.recordID)?.kind == .notebook }
    await c.coordinator.handle(.fetched(all.filter { !isNotebook($0) }))
    #expect(c.coordinator.inbox.names.count == all.count - 1)
    #expect(c.store.notebooks.isEmpty)

    // A kind from a newer build is parked too, never dropped.
    let future = CKRecord(recordType: "sticker", recordID: CKRecord.ID(recordName: "NB-x/sticker/1", zoneID: CloudRecords.zoneID))
    future["schema"] = Int64(9)
    future["payload"] = Data([1])
    await c.coordinator.handle(.fetched([future]))
    #expect(c.coordinator.inbox.names.contains("NB-x/sticker/1"))

    // The Notebook record arrives: the notebook is built from records alone and the parked ones merge on that fetch.
    await c.coordinator.handle(.fetched(all.filter(isNotebook)))
    #expect(c.coordinator.inbox.names == ["NB-x/sticker/1"])
    #expect(try c.snapshot() == a.snapshot())
    #expect(try c.doc().notebook.title == "From A")

    // A restart keeps what still can't be read.
    c.coordinator.stop()
    let restarted = try w.addDevice(withNotebook: false, root: c.root)
    restarted.coordinator.start()
    #expect(restarted.coordinator.inbox.names == ["NB-x/sticker/1"])
}

@Test @MainActor func aFreshDeviceBuildsTheNotebookInOneSync() async throws {
    let w = try World(devices: 1)
    let a = w.devices[0]
    a.coordinator.start()
    try a.doc().apply(.add([stroke(1), stroke(5)]), to: w.page)
    try a.doc().save()
    await a.sync()
    let c = try w.emptyDevice()
    await c.sync()
    #expect(c.coordinator.inbox.names.isEmpty)
    #expect(try c.snapshot() == a.snapshot())
}

@Test @MainActor func aFullInboxHoldsTheFetchInsteadOfDroppingARecord() async throws {
    let (w, _) = try await World.withOneSyncedDevice()
    let c = try w.emptyDevice()
    c.coordinator.inbox.limit = (count: 1, bytes: Int.max)
    let waiting = w.server.changes(since: 0).filter { CloudRecords.key($0.recordID)?.kind == .page }
    #expect(waiting.count >= 2)
    await c.coordinator.handle(.fetched(waiting))
    #expect(c.coordinator.inbox.names.count == 1)
    #expect(c.coordinator.problem != nil)
    // The engine state is not saved past the record that could not be kept, so a restart fetches it again.
    await c.coordinator.handle(.state(Data([7])))
    #expect(!FileManager.default.fileExists(atPath: c.coordinator.stateURL.path))
}

@Test @MainActor func aPurgeDeletesTheServerRecordsAndKeepsUnseenWorkInACopy() async throws {
    let w = try World(devices: 2)
    let (a, b) = (w.devices[0], w.devices[1])
    a.coordinator.start(); b.coordinator.start()
    await w.rounds(2)
    // B draws but has not sent it when A purges.
    try b.doc().apply(.add([stroke(9)]), to: w.page)
    try b.doc().save()
    try a.store.purgeNotebook(w.notebook)
    await a.sync()
    let zone = RecordKey.zone(w.notebook)
    #expect(w.server.entries.keys.filter { $0.hasPrefix(zone) } == ["\(zone)/purge/\(w.notebook.uuidString)"])
    #expect(a.store.sync.pendingDeletes.isEmpty && a.coordinator.status == .synced)

    await b.sync()
    #expect(b.store.notebooks.count == 1 && b.store.notebooks[0].id != w.notebook)
    let copy = try b.store.openNotebook(b.store.notebooks[0].id)
    #expect(try copy.notebook.pages.map { try copy.content(for: $0.id).elements.count }.reduce(0, +) == 1)
    await w.rounds(2)
    #expect(a.store.notebooks.map(\.id) == [copy.notebook.id])
    #expect(w.server.entries.keys.filter { $0.hasPrefix(zone) }.count == 1)
}

/// Review #5: a delete that fails for good is not handed straight back to the engine (a tight retry loop); it stays
/// pending and goes again with the next `schedule()`.
@Test @MainActor func aFailedDeleteWaitsForTheNextSchedule() async throws {
    let (w, a) = try await World.withOneSyncedDevice()
    try a.store.purgeNotebook(w.notebook)
    let key = try #require(a.store.sync.pendingDeletes.first)
    w.server.failures[CloudRecords.recordName(key)] = .permissionFailure
    await a.sync()
    #expect(a.store.sync.pendingDeletes.contains(key))
    #expect(!a.engine.pendingDeletes.contains(CloudRecords.recordID(key)))
    await a.sync()
    #expect(a.store.sync.pendingDeletes.isEmpty)
}

/// Review #4: a parked record takes its server tag when it merges from the inbox, so its next save doesn't conflict
/// (a payload sent as an asset could never get past that conflict).
@Test @MainActor func aRecordMergedFromTheInboxTakesItsServerTag() async throws {
    let (w, _) = try await World.withOneSyncedDevice()
    let c = try w.emptyDevice()
    let all = w.server.changes(since: 0)
    let page = try #require(all.first { CloudRecords.key($0.recordID)?.kind == .page })
    let key = try #require(CloudRecords.key(page.recordID))
    await c.coordinator.handle(.fetched([page]))   // waits for its notebook
    #expect(c.coordinator.inbox.names == [page.recordID.recordName])
    await c.coordinator.handle(.fetched(all.filter { $0.recordID != page.recordID }))
    #expect(c.coordinator.inbox.names.isEmpty)
    let cached = try #require(c.coordinator.cachedSystemFields(key).flatMap(CloudRecords.record(systemFields:)))
    #expect(cached.recordID.zoneID.ownerName == page.recordID.zoneID.ownerName)
}

@Test @MainActor func aLargeBacklogGoesOutInBatchesOfAtMostTheLimit() async throws {
    let (w, a) = try await World.withOneSyncedDevice()
    try a.store.addCards((0..<150).map { Card(front: "q\($0)") }, to: w.notebook)
    a.coordinator.schedule()
    #expect(a.engine.pending.count >= 150)
    #expect(a.coordinator.nextBatch(a.engine.pending).count == SyncCoordinator.batchLimit)
    await a.coordinator.handle(.didSend)   // that batch is never answered: back to pending
    await a.sync()
    #expect(a.store.sync.outstanding.isEmpty)
    #expect(try a.store.cards(in: w.notebook).count == 150)
    #expect(w.server.entries.keys.filter { $0.contains("/card/") }.count == 150)
}

@Test @MainActor func aTagTheServerNoLongerKnowsIsSentAsNew() async throws {
    let (w, a) = try await World.withOneSyncedDevice()
    w.server.failures[CloudRecords.recordName(.notebook(w.notebook))] = .unknownItem
    try a.doc().setTitle("again")
    // One send: unknownItem, tag dropped, resent as new, conflict, merged, resent with the server's tag, saved.
    await a.sync()
    #expect(a.store.sync.outstanding.isEmpty)
    #expect(a.coordinator.status == .synced)
}

@Test @MainActor func aSwitchedAccountStaysStoppedAcrossARestart() async throws {
    let (w, a) = try await World.withOneSyncedDevice()
    await a.coordinator.handle(.account(.switchAccounts))

    // The app restarts before the user answers: nothing may go to the new account.
    let again = try w.restarted(a)
    #expect(again.coordinator.engine == nil)
    #expect(again.coordinator.status == .error(.accountChanged))

    again.coordinator.adoptCurrentAccount()
    #expect(again.coordinator.engine != nil)
    await again.sync()
    #expect(again.coordinator.status == .synced)
}

@Test @MainActor func anUnreadableFetchedRecordKeepsTheEngineStateBeforeIt() async throws {
    let (w, a) = try await World.withOneSyncedDevice()
    let saved = try Data(contentsOf: a.coordinator.stateURL)

    // A known name with no schema field: it can be neither read nor parked.
    let bad = CKRecord(recordType: "notebook", recordID: CloudRecords.recordID(.notebook(w.notebook)))
    await a.coordinator.handle(.fetched([bad]))
    await a.coordinator.handle(.state(Data([9])))
    #expect(try Data(contentsOf: a.coordinator.stateURL) == saved)
    #expect(a.coordinator.problem != nil)

    // The next start begins from the state before that record, so it is fetched again.
    a.coordinator.stop()
    var handed: Data?
    let again = try w.restarted(a) { handed = $0 }
    #expect(handed == saved)
}

/// Building the notebook failed (a full disk): the parked Notebook record and its children are retried on the next
/// fetch, not only at the next start.
@Test @MainActor func aNotebookWhoseBuildFailedIsRetriedOnTheNextFetch() async throws {
    let w = try World(devices: 1)
    let a = w.devices[0]
    a.coordinator.start()
    try a.doc().apply(.add([stroke(1)]), to: w.page)
    await a.sync()
    let c = try w.emptyDevice()
    struct DiskFull: Error {}
    c.store.materializeFault = { _ in throw DiskFull() }
    await c.coordinator.handle(.fetched(w.server.changes(since: 0)))
    #expect(c.store.notebooks.isEmpty && !c.coordinator.inbox.names.isEmpty)
    c.store.materializeFault = nil
    await c.coordinator.handle(.fetched([]))   // any later fetch, even an empty one
    #expect(c.coordinator.inbox.names.isEmpty)
    #expect(try c.snapshot() == a.snapshot())
}

/// An inbox retry that overlaps a fetch never deletes the newer copy the fetch parked under the same name.
@Test @MainActor func anInboxRetryNeverRemovesANewerParkedCopy() async throws {
    let w = try World(devices: 1)
    let a = w.devices[0]
    a.coordinator.start()
    let d = try a.doc()
    for _ in 0..<120 { try d.addPage() }   // enough records for the fetch's merge to yield between slices
    try d.save()
    await a.sync()
    let c = try w.emptyDevice()
    let isPage = { (r: CKRecord) in CloudRecords.key(r.recordID)?.kind == .page }
    let old = try #require(w.server.changes(since: 0).first(where: isPage))
    await c.coordinator.handle(.fetched([old]))   // waits for its notebook
    #expect(c.coordinator.inbox.names == [old.recordID.recordName])
    // The same record again, from a newer build (held), with everything else: the notebook gets built.
    let rest = w.server.changes(since: 0)
    let newer = try #require(rest.first { $0.recordID == old.recordID })
    newer["schema"] = Int64(SyncRecord.currentSchema + 1)
    let fetch = Task { await c.coordinator.handle(.fetched(rest)) }
    await Task.yield()
    let retry = Task { await c.coordinator.retryInbox(all: true) }
    await fetch.value
    await retry.value
    #expect(c.store.notebooks.map(\.id) == [w.notebook])
    #expect(c.coordinator.inbox.names == [old.recordID.recordName])
}
