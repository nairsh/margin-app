import CloudKit
import Foundation
import MarginCore
import Observation
import os

/// What the coordinator needs from CKSyncEngine. Small on purpose: tests fake it, `CloudKitEngine` is the real one.
@MainActor public protocol CloudEngine: AnyObject {
    /// Records to save. The engine asks for them later through `SyncCoordinator.nextBatch`.
    func addSaves(_ ids: [CKRecord.ID])
    func removeSaves(_ ids: [CKRecord.ID])
    /// Records to delete (a purged notebook's, ADR-015). The engine asks for them through `SyncCoordinator.nextDeletes`.
    func addDeletes(_ ids: [CKRecord.ID])
    func saveZone(_ zone: CKRecordZone)
    func fetchChanges() async throws
    func sendChanges() async throws
    /// Stop: the coordinator drops the engine right after.
    func cancel()
}

/// Engine events as plain values (CKSyncEngine's own events can't be made in tests).
public enum CloudEvent {
    /// The engine's `State.Serialization`, encoded.
    case state(Data)
    case account(AccountChange)
    /// Our zone is gone from the server: deleted, purged by the user, or reset with the encryption keys.
    case zoneDeleted
    /// Fetched records. Fetched deletions are ignored: only a purge deletes records, after its tombstone (ADR-015).
    case fetched([CKRecord])
    case sent(saved: [CKRecord], failed: [(record: CKRecord, error: CKError)],
              deleted: [CKRecord.ID] = [], failedDeletes: [(id: CKRecord.ID, error: CKError)] = [])
    case zoneSaveFailed(CKError)
    /// The end of a send. Records handed out and never answered go back to pending.
    case didSend
    /// Our zone's fetch ended with an error: this fetch is not complete, so it neither marks this device fresh nor
    /// ends a stale refetch (ADR-024: a prune trusts only a refetch that saw every record).
    case zoneFetchFailed(CKError)
    /// The end of a fetch (ADR-024): a complete one marks this device fresh, then runs the daily tombstone GC.
    case didFetch

    /// `user`: the account's user record name. CKSyncEngine also sends `signIn` when it starts with no state.
    public enum AccountChange: Sendable { case signIn(user: String), signOut(user: String), switchAccounts }
}

/// Runs CloudKit sync for one library, following the adapter rules in docs/sync.md:
/// 1. save before send; 2. on a conflict merge, save, keep pending and take the server's tag;
/// 3. on fetch merge and save before the engine state advances; 4. an ack clears only accepted keys.
/// Its own files live in `<library>/.sync/cloud/`, next to the core's pending.json and clock.json.
@MainActor @Observable
public final class SyncCoordinator {
    public typealias EngineFactory = @MainActor (_ state: Data?, _ coordinator: SyncCoordinator) -> any CloudEngine

    /// Started, and not signed out.
    public private(set) var isOn = false
    public private(set) var offline = false
    public private(set) var problem: SyncStatus.Reason?
    /// Unacknowledged local changes per notebook.
    public private(set) var outstanding: [UUID: Int] = [:]
    /// Unacknowledged library changes and record deletes.
    public private(set) var otherOutstanding = 0

    public var status: SyncStatus {
        .compute(isOn: isOn, outstanding: outstanding.values.reduce(0, +) + otherOutstanding, offline: offline, error: problem)
    }

    public func status(notebook id: UUID) -> SyncStatus {
        .compute(isOn: isOn, outstanding: outstanding[id] ?? 0, offline: offline, error: problem)
    }

    /// Called after fetched records are merged: changed pages (for the search indexer) and trash notices.
    @ObservationIgnored public var onIncoming: ((IncomingResult) -> Void)?

    /// Most records per batch, and bytes per batch: payloads and asset files (CloudKit caps a request's size).
    /// A record bigger than `batchBytes` (a large PDF or recording) goes alone.
    nonisolated static let batchLimit = 100, batchBytes = 1_500_000
    /// `LibraryStore.purgeListUnreadable`: notebooks new to this device wait, and nothing can be deleted forever.
    nonisolated static let purgeListProblem = SyncStatus.Reason.other("The list of notebooks deleted forever can't be read. New notebooks from other devices wait until it can.")
    /// Wait after `quotaExceeded` when CloudKit gives no retry time.
    nonisolated static let quotaBackoff: TimeInterval = 15 * 60

    public let store: LibraryStore
    private let makeEngine: EngineFactory
    private let now: () -> Date
    @ObservationIgnored private(set) var engine: (any CloudEngine)?
    @ObservationIgnored private(set) var retryAt: Date?
    /// System fields per key.zone, then per record name. Loaded on first use, written per event.
    @ObservationIgnored private var fields: [String: [String: Data]] = [:]
    @ObservationIgnored private var dirtyFields: Set<String> = []
    /// Records per batch now: halved on `limitExceeded`, back to `batchLimit` at start.
    @ObservationIgnored private var limit = SyncCoordinator.batchLimit
    /// A fetched record could be neither read nor parked: the engine state is not saved again this session, so the
    /// state on disk (from before that record, rule 3) makes the next start fetch it again. Joins are idempotent.
    @ObservationIgnored private var holdState = false
    /// `holdState` came from a full inbox: once the inbox drains, the engine restarts from the saved state, which
    /// fetches the record that didn't fit again.
    @ObservationIgnored private var heldByFullInbox = false
    /// A stale device (`SyncTracker.isStale`, ADR-024) fetches everything again from no engine state, sending nothing
    /// until it has pruned what others collected. `refetchKeys`: every record name that fetch delivered.
    @ObservationIgnored private(set) var refetching = false
    @ObservationIgnored private var refetchKeys: Set<RecordKey> = []
    /// This fetch had a zone error (`.zoneFetchFailed`): its `.didFetch` is not a complete fetch. A refetch keeps the
    /// keys it gathered; the engine resumes the zone from where it stopped, so the next clean fetch completes them.
    @ObservationIgnored private var fetchFailed = false
    /// Merges run one at a time (a fetch and an inbox retry would otherwise interleave at their slice yields, and
    /// one could unpark what the other just parked).
    @ObservationIgnored private var applyQueue: Task<Void, Never>?
    /// Started with no engine state while this library has synced with an account (`accountURL`): after a sign-out
    /// that may be someone else. Until the engine's `signIn` names the same account, nothing is sent, merged, or
    /// saved, and the zone is not made (`handle` drops every other event).
    @ObservationIgnored private(set) var awaitingAccount = false
    /// An event came before that `signIn` and was dropped: the engine has moved past it, so a matching `signIn`
    /// starts it again. ponytail: CKSyncEngine should send `signIn` first; check on a device.
    @ObservationIgnored private var droppedWhileAwaiting = false
    /// A `signIn` matched this session: a restart for `droppedWhileAwaiting` doesn't wait again.
    @ObservationIgnored private var accountChecked = false
    /// `start()` marked everything pending: the `signIn` that follows a start with no state need not do it again.
    @ObservationIgnored private var markedAtStart = false
    private let log = Logger(subsystem: "Margin", category: "cloudkit")

    let dir: URL
    let inbox: RecordInbox
    var stateURL: URL { dir.appending(path: "engine-state.json") }
    /// Written on `switchAccounts`, removed by `adoptCurrentAccount()`: a restart must not send this library to
    /// the new account before the user agrees.
    var accountChangedURL: URL { dir.appending(path: "account-changed") }
    /// The user record name of the account this library last synced with. Kept on sign-out (that is the point),
    /// removed only by `adoptCurrentAccount()`.
    var accountURL: URL { dir.appending(path: "account") }
    private var fieldsDir: URL { dir.appending(path: "fields", directoryHint: .isDirectory) }
    private var spillDir: URL { dir.appending(path: "spill", directoryHint: .isDirectory) }

    public init(store: LibraryStore, now: @escaping () -> Date = Date.init, makeEngine: @escaping EngineFactory) {
        self.store = store
        self.now = now
        self.makeEngine = makeEngine
        dir = store.rootURL.appending(path: ".sync/cloud", directoryHint: .isDirectory)
        inbox = RecordInbox(dir: dir.appending(path: "inbox", directoryHint: .isDirectory))
    }

    // MARK: Lifecycle

    public func start() {
        guard engine == nil else { return }
        isOn = true
        if FileManager.default.fileExists(atPath: accountChangedURL.path) {
            problem = .accountChanged
            return
        }
        limit = Self.batchLimit
        holdState = false
        heldByFullInbox = false
        fetchFailed = false
        try? FileManager.default.removeItem(at: spillDir)
        // Stale: forget the engine state so everything is fetched again, and send nothing (resending everything
        // would bring back what others collected) until the prune at the end of that fetch.
        refetching = store.sync.isStale
        refetchKeys = []
        // A repaired file (ADR-032): without engine state and tags everything is fetched again, and a record the server
        // has comes back as a conflict and is merged before it can be replaced.
        if refetching || store.sync.needsRefetch { forgetServer(); store.sync.clearRefetch() }
        let state = try? Data(contentsOf: stateURL)
        let engine = makeEngine(state, self)
        self.engine = engine
        markedAtStart = false
        awaitingAccount = state == nil && !accountChecked && syncedAccount != nil
        droppedWhileAwaiting = false
        if !refetching && !awaitingAccount && (state == nil || store.sync.needsFullResend) {
            // A first start (or a lost pending.json): the server may lack anything, so everything goes out.
            engine.saveZone(CKRecordZone(zoneID: CloudRecords.zoneID))
            markEverythingPending()
            store.sync.clearFullResend()
            markedAtStart = true
        }
        inbox.removeOrphanFiles()
        if store.purgeListUnreadable { problem = Self.purgeListProblem }
        schedule()
        // Every parked record once (an update may read them now); fetches then retry the zones that can merge.
        Task { await self.retryInbox(all: true) }
    }

    /// Sync turned off by the user. Local data and pending changes stay.
    public func stop() {
        stopEngine()
        isOn = false
        refreshCounts()
    }

    /// Local changes were saved: hand every pending key to the engine. Also retries after a quota backoff.
    public func schedule() {
        defer { refreshCounts() }
        guard let engine else { return }
        if store.sync.needsRefetch {   // a file was repaired while the engine runs
            stopEngine()
            start()
            return
        }
        if let retryAt, now() < retryAt { return }
        retryAt = nil
        if problem == .quotaExceeded { problem = nil }
        engine.addSaves(store.sync.pending.map(CloudRecords.recordID))
        engine.addDeletes(store.sync.pendingDeletes.map(CloudRecords.recordID))
    }

    /// Pull to refresh, and the tests' sync step.
    public func syncNow() async {
        do {
            try await engine?.fetchChanges()
            try await engine?.sendChanges()
        } catch {
            log.error("sync failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// After `.error(.accountChanged)`: the user chose to sync this library with the account now signed in.
    /// The old account's server copy is forgotten; everything here is sent to the new one.
    public func adoptCurrentAccount() {
        stopEngine()
        forgetServer()
        try? FileManager.default.removeItem(at: accountChangedURL)
        try? FileManager.default.removeItem(at: accountURL)   // the next `signIn` records the new one
        problem = nil
        start()
    }

    // MARK: Engine callbacks

    /// Records for the engine to send, built from `candidates` (the engine's pending saves) in order. `source`: the
    /// engine asking. A stopped or replaced one (account change, restart) gets nothing: its batch would move keys to
    /// in-flight that only the current engine's answers can clear, and could go to another account.
    public func nextBatch(_ candidates: [CKRecord.ID], from source: any CloudEngine) -> [CKRecord] {
        guard let engine, engine === source else { return [] }
        if let retryAt, now() < retryAt { return [] }
        if refetching || awaitingAccount || store.sync.isStale { return [] }   // ADR-024: prune first
        let pending = store.sync.pending
        var ready: [(index: Int, key: RecordKey)] = [], drop: [CKRecord.ID] = []
        for (i, id) in candidates.enumerated() {
            // A key no longer pending was sent and answered already, or is in another batch.
            if let key = CloudRecords.key(id), pending.contains(key) { ready.append((i, key)) } else { drop.append(id) }
        }
        // Merge order (a notebook before its pages, a purge first), so a receiver can build a notebook from records.
        ready.sort { $0.key.kind.rank != $1.key.kind.rank ? $0.key.kind.rank < $1.key.kind.rank : $0.index < $1.index }
        // ponytail: builds up to `limit` records, then the byte cap may send only a few of them; build in byte-sized
        // slices if a first upload of large pages is slow.
        let keys = ready.prefix(limit).map(\.key)
        let built = store.outgoingRecords(for: Set(keys))   // rule 1: saves each notebook first
        var out: [CKRecord] = [], sending: Set<RecordKey> = [], gone: Set<RecordKey> = [], bytes = 0
        for key in keys {
            guard let entry = built[key] else {
                drop.append(CloudRecords.recordID(key))   // unreadable now: stays pending here, offered again by schedule()
                continue
            }
            guard let record = entry else {
                gone.insert(key)
                drop.append(CloudRecords.recordID(key))
                continue
            }
            // Inline or spilled payload, plus the asset file: everything this record puts in the request.
            let fileSize = record.file.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } ?? 0
            let size = record.payload.count + fileSize
            if !out.isEmpty && bytes + size > Self.batchBytes { break }   // the rest waits for the next batch
            do {
                out.append(try CloudRecords.ckRecord(record, base: cachedRecord(key), spill: spillURL(key)))
                sending.insert(key)
                bytes += size
            } catch {
                log.error("can't build \(CloudRecords.recordName(key), privacy: .public): \(String(describing: error), privacy: .public)")
                drop.append(CloudRecords.recordID(key))
            }
        }
        store.sync.clearPending(gone)
        store.sync.beginSend(sending)
        do {
            try store.sync.persist()
        } catch {
            store.sync.requeue(sending)
            log.error("can't persist pending: \(String(describing: error), privacy: .public)")
            return []
        }
        engine.removeSaves(drop)
        refreshCounts()
        return out
    }

    /// Record deletes for the engine to send, from `candidates` (its pending deletes). Deleting a record the server
    /// no longer has is harmless (`unknownItem` counts as done), and a purged id never comes back. Only to the
    /// current engine (`nextBatch`).
    public func nextDeletes(_ candidates: [CKRecord.ID], from source: any CloudEngine) -> [CKRecord.ID] {
        guard let engine, engine === source else { return [] }
        if let retryAt, now() < retryAt { return [] }
        if refetching || awaitingAccount || store.sync.isStale { return [] }
        return Array(candidates.prefix(limit))
    }

    /// `source`: the engine that sent it. Late events of a stopped or replaced engine are ignored: nothing from
    /// another account merges before the user agrees, and a forgotten engine state is not written back.
    public func handle(_ event: CloudEvent, from source: any CloudEngine) async {
        guard let engine, engine === source else { return }
        defer { refreshCounts() }
        if awaitingAccount {
            guard case .account = event else { droppedWhileAwaiting = true; return }
        }
        switch event {
        case .state(let data):
            flushFields()   // the fields cache never lags the state that it goes with
            guard !holdState else { break }
            save(data, to: stateURL)
        case .account(.signIn(let user)):
            if let synced = syncedAccount, synced != user {
                accountSwitched()   // signed out, then someone else signed in
                break
            }
            saveAccount(user)
            accountChecked = true
            if awaitingAccount {
                awaitingAccount = false
                if droppedWhileAwaiting {
                    stopEngine()
                    start()
                    break
                }
            }
            // A stale refetch goes on: its prune decides what goes out (ADR-024). A start with no state marked
            // everything already, unless it was waiting for this.
            if !refetching && !markedAtStart {
                engine.saveZone(CKRecordZone(zoneID: CloudRecords.zoneID))
                markEverythingPending()
            }
            markedAtStart = false
            schedule()
        case .account(.signOut(let user)):
            if syncedAccount == nil { saveAccount(user) }   // a library that synced before the account was kept
            accountChecked = false
            stopEngine()
            forgetServer()
            isOn = false
            problem = nil
        case .account(.switchAccounts):
            accountSwitched()
        case .zoneDeleted:
            resetZone()
        case .fetched(let records):
            await fetched(records)
        case .sent(let saved, let failed, let deleted, let failedDeletes):
            await sent(saved: saved, failed: failed)
            sentDeletes(deleted: deleted, failed: failedDeletes)
        case .zoneSaveFailed(let error):
            if error.code == .quotaExceeded { backOff(error) } else if isNetwork(error.code) { offline = true } else {
                problem = .other(error.localizedDescription)
            }
        case .didSend:
            let leftovers = store.sync.inFlight
            store.sync.requeue(leftovers)
            persistTracker()
            if retryAt == nil { engine.addSaves(leftovers.map(CloudRecords.recordID)) }
        case .zoneFetchFailed(let error):
            fetchFailed = true
            if isNetwork(error.code) { offline = true }
            log.error("zone fetch failed: \(String(describing: error), privacy: .public)")
        case .didFetch:
            await fetchDone()
        }
    }

    /// The end of a fetch (ADR-024). A held fetch is not complete: the next start (or the restart once a full inbox
    /// drains) fetches again from the saved state.
    /// ponytail: assumes CKSyncEngine sends `.didFetchChanges` only after a fetch got to the end; check on a device.
    private func fetchDone() async {
        if !fetchFailed { offline = false }   // it reached the server, even with nothing new
        if holdState {
            if heldByFullInbox, inbox.hasRoom {
                if case .other? = problem { problem = nil }   // the hold's; start() shows an unreadable purge list again
                stopEngine()
                start()
            }
            return
        }
        if fetchFailed {
            // Not complete: no prune, not fresh, no GC. A stale device keeps sending nothing until a clean fetch.
            fetchFailed = false
            schedule()
            return
        }
        do {
            if refetching {
                let report = try store.pruneAfterFullRefetch(serverKeys: refetchKeys)
                if !report.isEmpty { log.info("stale refetch pruned \(report.ids.count) ids") }
                if !report.recovered.isEmpty {
                    // Purges collected while this device was away: its unseen work went to copies. Tell the app, as
                    // for a fetched purge, so it can say where the work went and switch an open editor to the copy.
                    var kept = IncomingResult()
                    kept.recovered = report.recovered
                    kept.purged = Set(report.recovered.keys)
                    onIncoming?(kept)
                }
                refetching = false
                refetchKeys = []
            } else if store.sync.isStale {
                // Asleep past the horizon with the engine running: what it fetched since may lack collected deletes.
                stopEngine()
                start()
                return
            }
            try store.sync.noteCompleteFetch()
            if store.sync.needsFullResend { markEverythingPending(); store.sync.clearFullResend() }
            if lastGC.map({ now().timeIntervalSince($0) >= 86_400 }) ?? true {
                let report = try store.collectTombstones()
                if !report.isEmpty { log.info("tombstone GC dropped \(report.ids.count) ids") }
                save(Data(String(now().timeIntervalSinceReferenceDate).utf8), to: gcURL)
            }
        } catch {
            log.error("after fetch: \(String(describing: error), privacy: .public)")
        }
        schedule()
    }

    /// Seconds since 2001, `Date`'s own value: it reads back exactly. Since 1970 could read back a hair later and
    /// make the next day's GC wait another day.
    private var gcURL: URL { dir.appending(path: "gc-at") }
    private var lastGC: Date? {
        (try? String(contentsOf: gcURL, encoding: .utf8)).flatMap(TimeInterval.init).map(Date.init(timeIntervalSinceReferenceDate:))
    }

    // MARK: Fetch (rule 3)

    private func fetched(_ records: [CKRecord]) async {
        var incoming: [SyncRecord] = [], tags: [RecordKey: Data] = [:]
        for ck in records {
            if refetching, let key = CloudRecords.key(ck.recordID) { refetchKeys.insert(key) }
            do {
                guard let record = try CloudRecords.syncRecord(ck) else {
                    // A newer build's kind.
                    try inbox.park(name: ck.recordID.recordName, CloudRecords.contents(ck), tag: CloudRecords.systemFields(ck))
                    continue
                }
                incoming.append(record)
                tags[record.key] = CloudRecords.systemFields(ck)
            } catch {
                // Not downloaded, unreadable, or the inbox can't be written: never let the cursor pass it.
                holdFetch("unreadable record \(ck.recordID.recordName)", error)
            }
        }
        await apply(incoming, tags: tags)
        // Parked records whose notebook (or library) can merge now: the Notebook record may just have arrived.
        await retryInbox(all: false, skipping: Set(tags.keys.map(CloudRecords.recordName)))
        offline = false
        schedule()   // conflicts that waited for this fetch go out again
    }

    /// Merges and saves (in the core), parks what is held, and reports the result. `tags`: each record's server
    /// system fields, taken only once its value is merged (a held record's go to the inbox with it).
    @discardableResult
    private func apply(_ records: [SyncRecord], tags: [RecordKey: Data]) async -> IncomingResult {
        await apply { (records, tags) }
    }

    /// `make` runs in its turn in the queue, so what it reads (the inbox) can't be replaced before it merges.
    private func apply(_ make: @escaping @MainActor () -> (records: [SyncRecord], tags: [RecordKey: Data])) async -> IncomingResult {
        let previous = applyQueue
        let task = Task { @MainActor in
            await previous?.value
            let (records, tags) = make()
            return records.isEmpty ? IncomingResult() : await self.applyNow(records, tags: tags)
        }
        applyQueue = Task { _ = await task.value }
        return await task.value
    }

    private func applyNow(_ records: [SyncRecord], tags: [RecordKey: Data]) async -> IncomingResult {
        let result = await store.applyIncoming(records)
        for record in records {
            let name = CloudRecords.recordName(record.key)
            if result.held[record.key] != nil {
                do { try inbox.park(name: name, (record.schema, record.payload, record.file), tag: tags[record.key]) } catch {
                    holdFetch("can't park \(name)", error)
                }
            } else {
                inbox.remove(name)
                if result.applied.contains(record.key), let tag = tags[record.key] { storeFields(tag, record.key) }
            }
        }
        flushFields()
        persistTracker()
        onIncoming?(result)
        return result
    }

    /// A fetched record would be lost: keep the engine state from passing it (see `holdState`) and show it.
    /// ponytail: a record that never becomes readable makes every start refetch from it, and on a stale device the
    /// refetch never ends, so it never sends again (ADR-024). Add a per-record quarantine before GC goes on
    /// (docs/backlog.md).
    private func holdFetch(_ what: String, _ error: Error) {
        log.error("\(what, privacy: .public): \(String(describing: error), privacy: .public)")
        heldByFullInbox = error is RecordInbox.Full && (!holdState || heldByFullInbox)   // only a full inbox: a restart helps
        holdState = true
        problem = .other("\(what): \(error.localizedDescription)")
    }

    // MARK: Send results (rules 2 and 4)

    private func sent(saved: [CKRecord], failed: [(record: CKRecord, error: CKError)]) async {
        var acked: Set<RecordKey> = [], retry: [CKRecord.ID] = [], zoneGone = false, tooBig = false
        if !saved.isEmpty {
            offline = false
            if case .other? = problem, !holdState, !store.purgeListUnreadable { problem = nil }   // a held fetch stays shown
        }
        for ck in saved {
            guard let key = CloudRecords.key(ck.recordID) else { continue }
            storeFields(CloudRecords.systemFields(ck), key)
            acked.insert(key)
            removeSpill(key)
        }
        store.sync.acknowledge(acked)
        for (ck, error) in failed {
            guard let key = CloudRecords.key(ck.recordID) else { continue }
            removeSpill(key)
            switch error.code {
            case .serverRecordChanged:
                guard let server = error.serverRecord else {
                    store.sync.requeue([key])
                    continue
                }
                if key.kind == .asset {
                    // Named by the hash of its bytes: the server already has the same file.
                    storeFields(CloudRecords.systemFields(server), key)
                    store.sync.acknowledge([key])
                    continue
                }
                store.sync.requeue([key])
                // serverRecord never carries asset bytes: a payload sent as an asset waits for the fetch.
                guard let record = try? CloudRecords.syncRecord(server) else { continue }
                if await apply([record], tags: [key: CloudRecords.systemFields(server)]).applied.contains(key) {
                    retry.append(ck.recordID)
                }
            case .zoneNotFound, .userDeletedZone:
                store.sync.requeue([key])
                zoneGone = true
            case .unknownItem:
                // Our cached tag names a record the server no longer has: send it as new.
                dropFields(key)
                store.sync.requeue([key])
                retry.append(ck.recordID)
            case .quotaExceeded:
                store.sync.requeue([key])
                backOff(error)
            case .limitExceeded where limit > 1:
                // The request was too large: retry in smaller batches. At one record per batch it is an error.
                store.sync.requeue([key])
                retry.append(ck.recordID)
                tooBig = true
            case let code where isNetwork(code) || code == .requestRateLimited || code == .zoneBusy:
                // The engine keeps these pending and retries them itself.
                store.sync.requeue([key])
                if isNetwork(code) { offline = true }
            default:
                store.sync.requeue([key])   // offered again by the next schedule()
                problem = .other(error.localizedDescription)
            }
        }
        if tooBig { limit = max(1, limit / 2) }   // once per batch, not per failed record
        flushFields()
        persistTracker()
        if zoneGone { resetZone() } else if retryAt == nil { engine?.addSaves(retry) }
    }

    /// Deletes answered (rule 4 for deletes): done ones leave the outbox; a missing record or zone is as good as
    /// deleted; anything else stays and goes again.
    private func sentDeletes(deleted: [CKRecord.ID], failed: [(id: CKRecord.ID, error: CKError)]) {
        guard !deleted.isEmpty || !failed.isEmpty else { return }
        if !deleted.isEmpty { offline = false }
        var done = Set(deleted.compactMap(CloudRecords.key))
        for (id, error) in failed {
            guard let key = CloudRecords.key(id) else { continue }
            switch error.code {
            case .unknownItem, .zoneNotFound, .userDeletedZone:
                done.insert(key)
            case .quotaExceeded:
                backOff(error)
            case let code where isNetwork(code) || code == .requestRateLimited || code == .zoneBusy:
                if isNetwork(code) { offline = true }   // the engine retries these itself
            default:
                problem = .other(error.localizedDescription)   // stays pending: offered again by the next schedule()
            }
        }
        store.sync.acknowledgeDeletes(done)
        persistTracker()
    }

    private func isNetwork(_ code: CKError.Code) -> Bool {
        [.networkUnavailable, .networkFailure, .serviceUnavailable].contains(code)
    }

    private func backOff(_ error: CKError) {
        retryAt = now().addingTimeInterval(error.retryAfterSeconds ?? Self.quotaBackoff)
        problem = .quotaExceeded
    }

    // MARK: Server resets

    /// The zone is gone (deleted, purged, encryption reset): make it again and send everything.
    private func resetZone() {
        dropAllFields()
        engine?.saveZone(CKRecordZone(zoneID: CloudRecords.zoneID))
        markEverythingPending()
        schedule()
    }

    private func markEverythingPending() {
        refetching = false   // the server is empty or another account's: nothing there to prune against
        store.sync.markPending(store.allSyncKeys())
        persistTracker()
    }

    /// Another account is signed in: stop until the user agrees to sync this library with it. Survives a restart.
    private func accountSwitched() {
        accountChecked = false
        stopEngine()
        problem = .accountChanged
        save(Data(), to: accountChangedURL)
    }

    private var syncedAccount: String? { (try? Data(contentsOf: accountURL)).map { String(decoding: $0, as: UTF8.self) } }

    private func saveAccount(_ user: String) {
        if syncedAccount != user { save(Data(user.utf8), to: accountURL) }
    }

    /// Forgets the engine state and every cached tag (a signed-out or replaced account).
    private func forgetServer() {
        try? FileManager.default.removeItem(at: stateURL)
        dropAllFields()
    }

    private func stopEngine() {
        engine?.cancel()
        engine = nil
        retryAt = nil
        store.sync.requeue(store.sync.inFlight)
        persistTracker()
    }

    private func persistTracker() {
        do { try store.sync.persist() } catch {
            log.error("can't persist pending: \(String(describing: error), privacy: .public)")
        }
    }

    private func refreshCounts() {
        var counts: [UUID: Int] = [:], other = store.sync.pendingDeletes.count
        for key in store.sync.outstanding { if let id = key.notebookID { counts[id, default: 0] += 1 } else { other += 1 } }
        if counts != outstanding { outstanding = counts }
        if other != otherOutstanding { otherOutstanding = other }
    }

    // MARK: System fields cache

    private func fieldsURL(_ zone: String) -> URL { fieldsDir.appending(path: "\(zone).plist") }

    private func zoneFields(_ zone: String) -> [String: Data] {
        if let cached = fields[zone] { return cached }
        let loaded = (try? Data(contentsOf: fieldsURL(zone))).flatMap { try? PropertyListDecoder().decode([String: Data].self, from: $0) } ?? [:]
        fields[zone] = loaded
        return loaded
    }

    /// The stored system fields of `key`, if any.
    func cachedSystemFields(_ key: RecordKey) -> Data? { zoneFields(key.zone)[CloudRecords.recordName(key)] }

    private func cachedRecord(_ key: RecordKey) -> CKRecord? { cachedSystemFields(key).flatMap(CloudRecords.record(systemFields:)) }

    private func storeFields(_ data: Data, _ key: RecordKey) {
        var zone = zoneFields(key.zone)
        zone[CloudRecords.recordName(key)] = data
        fields[key.zone] = zone
        dirtyFields.insert(key.zone)
    }

    private func dropFields(_ key: RecordKey) {
        var zone = zoneFields(key.zone)
        guard zone.removeValue(forKey: CloudRecords.recordName(key)) != nil else { return }
        fields[key.zone] = zone
        dirtyFields.insert(key.zone)
    }

    private func dropAllFields() {
        fields = [:]
        dirtyFields = []
        try? FileManager.default.removeItem(at: fieldsDir)
    }

    /// Written before the engine state that goes with them. A lost write only costs a conflict round trip.
    private func flushFields() {
        guard !dirtyFields.isEmpty else { return }
        do {
            try FileManager.default.createDirectory(at: fieldsDir, withIntermediateDirectories: true)
            for zone in dirtyFields {
                try PropertyListEncoder().encode(fields[zone] ?? [:]).write(to: fieldsURL(zone), options: .atomic)
            }
            dirtyFields = []
        } catch {
            log.error("can't save system fields: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: Files

    /// Record names hold "/", which can't be in a file name.
    private func spillURL(_ key: RecordKey) -> URL {
        spillDir.appending(path: CloudRecords.recordName(key).replacingOccurrences(of: "/", with: "|"))
    }

    private func removeSpill(_ key: RecordKey) { try? FileManager.default.removeItem(at: spillURL(key)) }

    /// Writes one of the coordinator's own files. A failure is only logged.
    private func save(_ data: Data, to url: URL) {
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            log.error("can't save \(url.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: Inbox: fetched records that could not be merged yet

    /// Tries parked records again: `all` of them (at start: an update may read them now), or only those of zones that
    /// can merge now (after each fetch: their notebook may have arrived, or its parked Notebook record can be built
    /// now, after a failed build), minus names in `skipping`. The inbox is read in the record's turn in the apply
    /// queue, so a newer copy parked meanwhile is never unparked by an older one.
    func retryInbox(all: Bool, skipping: Set<String> = []) async {
        _ = await apply { [inbox, store] in
            // Nothing is built while purged.json can't be read.
            inbox.records(skipping: skipping) { zone, hasNotebook in
                all || (hasNotebook && !store.purgeListUnreadable) || store.isResolvable(zone: zone)
            }
        }
    }
}
