import CloudKit
import Foundation
@testable import MarginCloud
@testable import MarginCore

/// A stand-in for the CloudKit server: one zone, records by name, a version per record.
/// Only CloudKit can set a change tag, so the fake keeps a record's version in its zone owner name ("v3"). The
/// coordinator stores and reuses whatever system fields it is given, so a stale cache shows up here as a stale owner
/// name, and a record built without a cache has the default owner: version 0, a new record.
@MainActor final class FakeServer {
    struct Entry {
        var version: Int
        var seq: Int
        var record: CKRecord
    }

    private(set) var entries: [String: Entry] = [:]
    private(set) var seq = 0
    /// Bumped when the zone is deleted.
    private(set) var generation = 0
    var zoneExists = true
    /// One-shot failures by record name.
    var failures: [String: CKError.Code] = [:]
    private(set) var conflicts = 0
    let dir = cloudTempDir()

    func save(_ sent: CKRecord) -> Result<CKRecord, CKError> {
        let name = sent.recordID.recordName
        guard zoneExists else { return .failure(CKError(.zoneNotFound)) }
        if let code = failures.removeValue(forKey: name) { return .failure(CKError(code)) }
        let current = entries[name]?.version ?? 0, base = Int(sent.recordID.zoneID.ownerName.dropFirst()) ?? 0
        // A tag for a record the server doesn't have.
        if base != 0 && entries[name] == nil { return .failure(CKError(.unknownItem)) }
        guard base == current else {
            conflicts += 1
            // Like CloudKit, the server copy in the error never has its asset bytes.
            let server = copy(entries[name]!.record, version: current, assets: false)
            return .failure(CKError(.serverRecordChanged, userInfo: [CKRecordChangedErrorServerRecordKey: server]))
        }
        seq += 1
        let stored = copy(sent, version: current + 1, assets: true)
        entries[name] = Entry(version: current + 1, seq: seq, record: stored)
        return .success(stored)
    }

    /// Fresh copies, asset files too, like a real download: the coordinator may move a fetched asset file away.
    func changes(since cursor: Int) -> [CKRecord] {
        entries.values.filter { $0.seq > cursor }.sorted { $0.seq < $1.seq }.map { copy($0.record, version: $0.version, assets: true) }
    }

    /// A missing record is `unknownItem`, like CloudKit.
    func delete(_ id: CKRecord.ID) -> CKError? {
        guard zoneExists else { return CKError(.zoneNotFound) }
        if let code = failures.removeValue(forKey: id.recordName) { return CKError(code) }
        return entries.removeValue(forKey: id.recordName) == nil ? CKError(.unknownItem) : nil
    }

    func deleteZone() {
        entries = [:]
        zoneExists = false
        generation += 1
    }

    /// Every record gone, the zone still there (a server that lost its data without saying so).
    func wipeRecords() { entries = [:] }

    private func copy(_ r: CKRecord, version: Int, assets: Bool) -> CKRecord {
        let id = CKRecord.ID(recordName: r.recordID.recordName, zoneID: CKRecordZone.ID(zoneName: CloudRecords.zoneName, ownerName: "v\(version)"))
        let out = CKRecord(recordType: r.recordType, recordID: id)
        for field in r.allKeys() {
            if let asset: CKAsset = r[field] {
                guard assets, let url = asset.fileURL else { continue }
                let dest = dir.appending(path: UUID().uuidString)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? FileManager.default.copyItem(at: url, to: dest)
                out[field] = CKAsset(fileURL: dest)
            } else {
                out.setObject(r.object(forKey: field), forKey: field)
            }
        }
        return out
    }
}

/// Behaves like CKSyncEngine where the coordinator can tell: pending saves in order, batches through
/// `nextBatch`, transient errors kept pending, a zone save before record saves, a change cursor as its state.
@MainActor final class FakeEngine: CloudEngine {
    /// CKSyncEngine tries these again by itself.
    private static let transient: Set<CKError.Code> = [.networkFailure, .networkUnavailable, .serviceUnavailable, .zoneBusy, .requestRateLimited]
    let server: FakeServer
    weak var coordinator: SyncCoordinator?
    private(set) var pending: [CKRecord.ID] = []
    private(set) var pendingDeletes: [CKRecord.ID] = []
    private(set) var zoneSaveRequested = false
    private(set) var cancelled = false
    private var cursor = 0, generation: Int
    /// Records past this many in a batch are saved but never answered (a lost reply).
    var answerLimit = Int.max
    /// The next fetch delivers this many records, then the zone fetch fails (`.zoneFetchFailed`).
    var failZoneFetchAfter: Int?

    init(server: FakeServer, state: Data?) {
        self.server = server
        generation = server.generation
        if let state, let s = try? JSONDecoder().decode([Int].self, from: state), s.count == 2 {
            cursor = s[0]
            generation = s[1]
        }
    }

    func addSaves(_ ids: [CKRecord.ID]) {
        for id in ids where !pending.contains(id) { pending.append(id) }
    }

    func removeSaves(_ ids: [CKRecord.ID]) { pending.removeAll { ids.contains($0) } }

    func addDeletes(_ ids: [CKRecord.ID]) {
        for id in ids where !pendingDeletes.contains(id) { pendingDeletes.append(id) }
    }

    func saveZone(_ zone: CKRecordZone) { zoneSaveRequested = true }

    func cancel() { cancelled = true }

    func fetchChanges() async throws {
        guard let c = coordinator, !cancelled else { return }
        if generation != server.generation {
            generation = server.generation
            cursor = 0
            await c.handle(.zoneDeleted, from: self)
        }
        var changed = server.changes(since: cursor)
        if let n = failZoneFetchAfter {
            // One-shot: the zone fetch breaks off after n records; the cursor stays after the last one delivered.
            failZoneFetchAfter = nil
            changed = Array(changed.prefix(n))
            if !changed.isEmpty { await c.handle(.fetched(changed), from: self) }
            cursor = changed.last.flatMap { server.entries[$0.recordID.recordName]?.seq } ?? cursor
            await c.handle(.zoneFetchFailed(CKError(.networkFailure)), from: self)
            await c.handle(.state(try JSONEncoder().encode([cursor, generation])), from: self)
            await c.handle(.didFetch, from: self)
            return
        }
        if !changed.isEmpty { await c.handle(.fetched(changed), from: self) }
        cursor = server.seq
        await c.handle(.state(try JSONEncoder().encode([cursor, generation])), from: self)
        await c.handle(.didFetch, from: self)
    }

    func sendChanges() async throws {
        guard let c = coordinator else { return }
        for _ in 0..<20 where !cancelled {
            if zoneSaveRequested {
                server.zoneExists = true
                zoneSaveRequested = false
            }
            let batch = c.nextBatch(pending, from: self)
            let deleting = batch.count < SyncCoordinator.batchLimit ? c.nextDeletes(pendingDeletes, from: self) : []
            if batch.isEmpty && deleting.isEmpty { break }
            let names = Set(batch.map(\.recordID.recordName))
            pending.removeAll { names.contains($0.recordName) }
            pendingDeletes.removeAll { deleting.contains($0) }
            var deleted: [CKRecord.ID] = [], failedDeletes: [(id: CKRecord.ID, error: CKError)] = []
            for id in deleting {
                if let e = server.delete(id) {
                    failedDeletes.append((id, e))
                    if Self.transient.contains(e.code) {
                        addDeletes([id])
                    }
                } else {
                    deleted.append(id)
                }
            }
            var saved: [CKRecord] = [], failed: [(record: CKRecord, error: CKError)] = []
            for (i, record) in batch.enumerated() {
                let result = server.save(record)
                guard i < answerLimit else { continue }
                switch result {
                case .success(let s): saved.append(s)
                case .failure(let e):
                    failed.append((record, e))
                    if Self.transient.contains(e.code) {
                        addSaves([record.recordID])
                    }
                }
            }
            await c.handle(.sent(saved: saved, failed: failed, deleted: deleted, failedDeletes: failedDeletes), from: self)
        }
        await c.handle(.didSend, from: self)
    }
}

/// The devices' wall clock, for the coordinator and the store (stamps, tombstone GC).
final class TestClock: @unchecked Sendable {
    var now = Date()
    var millis: UInt64 { UInt64(now.timeIntervalSince1970 * 1000) }
}

extension SyncCoordinator {
    /// An event from the current engine (tests that play the engine's part).
    func handle(_ event: CloudEvent) async { await handle(event, from: engine!) }
    /// A batch for the current engine.
    func nextBatch(_ candidates: [CKRecord.ID]) -> [CKRecord] { nextBatch(candidates, from: engine!) }
}

/// One device: its own library folder, store and coordinator, on the shared fake server.
@MainActor final class Device {
    let root: URL
    let store: LibraryStore
    let coordinator: SyncCoordinator
    let notebook: UUID

    init(root: URL, notebook: UUID, server: FakeServer, clock: TestClock, gc: Bool = false, onStart: ((Data?) -> Void)? = nil) throws {
        self.root = root
        self.notebook = notebook
        store = LibraryStore(rootURL: root, now: { clock.millis }, gc: gc)
        try store.load()
        coordinator = SyncCoordinator(store: store, now: { clock.now }) { state, c in
            onStart?(state)
            let engine = FakeEngine(server: server, state: state)
            engine.coordinator = c
            return engine
        }
    }

    var engine: FakeEngine { coordinator.engine as! FakeEngine }

    func doc() throws -> NotebookDocument { try store.openNotebook(notebook, touch: false) }

    func sync() async {
        coordinator.schedule()
        await coordinator.syncNow()
    }

    /// What must converge: the title, pages in order, element ids per page, card fronts.
    func snapshot() throws -> String {
        let doc = try doc()
        let pages = try doc.notebook.pages.map { p in
            let ids = try doc.content(for: p.id).elements.map(\.id.uuidString)
            return p.id.uuidString + ":" + ids.joined(separator: ",")
        }
        let cards = try store.cards(in: notebook).map(\.card.front).sorted()
        return ([doc.notebook.title] + pages + cards).joined(separator: "\n")
    }
}

/// A notebook with two pages, copied onto `count` devices that share one fake server.
@MainActor final class World {
    let server = FakeServer()
    let clock = TestClock()
    let notebook: UUID
    let page: UUID
    private(set) var devices: [Device] = []
    private let origin: URL
    /// Tombstone GC on every device (`SyncTracker.gcEnabled`); off by default, like the app.
    let gc: Bool

    init(devices count: Int, gc: Bool = false) throws {
        let origin = cloudTempDir()
        self.origin = origin
        self.gc = gc
        let store = LibraryStore(rootURL: origin)
        try store.load()
        notebook = try store.createNotebook(title: "Shared", coverColor: .black).id
        let doc = try store.openNotebook(notebook, touch: false)
        page = try doc.addPage().id
        try doc.addPage()
        try doc.save()
        for _ in 0..<count { devices.append(try addDevice(withNotebook: true)) }
    }

    /// A device with this library folder (a restart), or a fresh one with or without the notebook.
    func addDevice(withNotebook: Bool, root: URL? = nil, onStart: ((Data?) -> Void)? = nil) throws -> Device {
        let root = root ?? cloudTempDir()
        if withNotebook && !FileManager.default.fileExists(atPath: root.appending(path: "Notebooks/\(notebook.uuidString).margin").path) {
            let dst = root.appending(path: "Notebooks", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: origin.appending(path: "Notebooks/\(notebook.uuidString).margin"),
                                             to: dst.appending(path: "\(notebook.uuidString).margin"))
        }
        return try Device(root: root, notebook: notebook, server: server, clock: clock, gc: gc, onStart: onStart)
    }

    func rounds(_ n: Int = 3) async {
        for _ in 0..<n { for d in devices { await d.sync() } }
    }

    /// One device that syncs and is up to date.
    static func withOneSyncedDevice(gc: Bool = false) async throws -> (World, Device) {
        let w = try World(devices: 1, gc: gc), a = w.devices[0]
        a.coordinator.start()
        await a.sync()
        return (w, a)
    }

    /// Two devices that sync and are up to date.
    static func withTwoSyncedDevices(gc: Bool = false) async throws -> (World, Device, Device) {
        let w = try World(devices: 2, gc: gc)
        for d in w.devices { d.coordinator.start() }
        await w.rounds()
        return (w, w.devices[0], w.devices[1])
    }

    /// The same library after a relaunch of the app.
    func restarted(_ device: Device, onStart: ((Data?) -> Void)? = nil) throws -> Device {
        let again = try addDevice(withNotebook: true, root: device.root, onStart: onStart)
        again.coordinator.start()
        return again
    }

    /// A device that has just started to sync and has no notebooks yet.
    func emptyDevice(onStart: ((Data?) -> Void)? = nil) throws -> Device {
        let device = try addDevice(withNotebook: false, onStart: onStart)
        device.coordinator.start()
        return device
    }
}

func stroke(_ x: Float) -> CanvasElement {
    .stroke(Stroke(tool: .pen, color: .black, width: 2, points: (0..<3).map { StrokePoint(x: x + Float($0), y: Float($0)) }))
}
