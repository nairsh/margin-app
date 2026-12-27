import Foundation

/// Turns local edits into stamped sync state and pending record keys. One per library root.
/// Hooks sit at the top level (`record`/`step`/`updateMetadata`/the closed `LibraryStore` path), never
/// inside `perform`, so a rolled-back `.batch` stamps nothing.
@MainActor public final class SyncTracker {
    public nonisolated static func wallMillis() -> UInt64 { millis(Date()) }
    nonisolated static let chunkBytes = 256 * 1024

    struct ElementChange {
        let pageID: UUID
        let diff: ElementDiff
        var elements: [CanvasElement] { diff.removed.map(\.element) + diff.inserted.map(\.element) }
    }

    let rootURL: URL
    private(set) var clock: HybridClock
    /// Keys whose records must be (re)sent. Persisted to .sync/pending.json.
    public private(set) var pending: Set<RecordKey> = []
    /// pending.json was unreadable: the adapter must resend everything (`RecordMapper.allKeys`).
    public private(set) var needsFullResend = false
    /// Server records to delete: every record of a purged notebook (ADR-015). An outbox like `pending`, persisted to
    /// .sync/deletes.json. Never holds a `purge` key: tombstones stay on the server.
    public private(set) var pendingDeletes: Set<RecordKey> = []
    private var persisted: (pending: Set<RecordKey>, clock: Stamp, deletes: Set<RecordKey>)?
    /// This launch's open chunk per page, with its estimated size.
    private var openChunks: [UUID: (id: String, bytes: Int)] = [:]
    /// The open chunk per page across launches (.sync/chunks.json), oldest opened first, at most `maxChunkHints`.
    /// A cache: losing it only means a new chunk. The size is recounted from the page on first use after launch.
    private(set) var chunkHints: [ChunkHint] = []
    private var hintsDirty = false
    static let maxChunkHints = 512
    struct ChunkHint: Codable, Equatable { var page: UUID; var chunk: String }

    private var dir: URL { rootURL.appending(path: ".sync", directoryHint: .isDirectory) }

    private enum File: String {
        case clock = "clock.json", pending = "pending.json", deletes = "deletes.json", chunks = "chunks.json", launches = "launches.json"
        case refetch, fetched = "fetched.json", deadSince = "dead-since.json", twins = "twins.json", serverDead = "server-dead.json"
    }

    /// Tombstone GC switch (ADR-024), off by default and fixed for the tracker's life. Off, nothing is driven by the
    /// horizon: no tombstone is collected, no device goes stale (no refetch, prune or `purgeCollected`), check 1 never
    /// moves work to a copy, and nothing trashed or removed past the horizon stops coming back (page trash, undo,
    /// restore). Dead-since and server-dead state are still stamped and persisted, so turning it on needs no migration.
    /// On only once the CloudKit adapter has the server's record modification time (docs/sync.md "Tombstone GC").
    let gcEnabled: Bool

    /// .sync/launches.json: whose stamps are ours, for undo only (merging never asks). One stamp per launch, oldest
    /// first and this one last: its replica id, and the newest stamp it can have written *here*. The next launch raises
    /// that to clock.json, which is written before any page. A library copied while the app runs therefore doesn't take
    /// the original's later edits, in that same launch, for its own.
    /// The first entry has replica 0: up to there we can't tell (no list yet, or launches beyond `maxLaunches`).
    private let launches: [Stamp]
    private let sealed: [UInt64: Stamp], unsureUpTo: Stamp
    private var launchSaved = false
    static let maxLaunches = 512

    /// Written on this device, as far as we can tell.
    func isOurs(_ s: Stamp) -> Bool { s.replica == clock.replica || sealed[s.replica].map { s <= $0 } ?? false }
    /// Surely written on another device.
    func isRemote(_ s: Stamp) -> Bool { !isOurs(s) && s > unsureUpTo }

    /// Loads .sync/clock.json. The replica id is new every launch, so nothing a restore can duplicate.
    public init(rootURL: URL, now: @escaping @Sendable () -> UInt64 = SyncTracker.wallMillis, gc: Bool = false) {
        self.rootURL = rootURL
        gcEnabled = gc
        let dir = rootURL.appending(path: ".sync", directoryHint: .isDirectory)
        let last: Stamp? = Self.load(.clock, in: dir)
        clock = HybridClock(last: last ?? .zero, replica: UInt64.random(in: 1...UInt64.max), now: now)
        do {
            if let data = try Layout.readIfExists(dir.appending(path: File.pending.rawValue)) {
                pending = Set(try JSONDecoder().decode([RecordKey].self, from: data))
            }
        } catch {
            needsFullResend = true
        }
        // ponytail: an unreadable deletes.json reads as empty: its records stay on the server until a device fetches
        // them and discards them again (they never revive a purged notebook).
        pendingDeletes = Set(Self.load(.deletes, in: dir) ?? [RecordKey]())
        chunkHints = Self.load(.chunks, in: dir) ?? []
        let clockWas = clock.last
        func at(_ s: Stamp, _ replica: UInt64) -> Stamp { Stamp(millis: s.millis, counter: s.counter, replica: replica) }
        var list: [Stamp] = Self.load(.launches, in: dir) ?? []
        if list.first?.replica != 0 { list = [at(clockWas, 0)] }
        if list.count > 1 { let previous = list.removeLast(); list.append(max(previous, at(clockWas, previous.replica))) }
        while list.count > Self.maxLaunches { list[0] = max(list[0], at(list.remove(at: 1), 0)) }
        launches = list
        unsureUpTo = at(list[0], .max)
        sealed = Dictionary(list.dropFirst().map { ($0.replica, $0) }, uniquingKeysWith: max)
        persisted = (pending, clock.last, pendingDeletes)
    }

    /// A `.sync/` file, or nil when it is missing or unreadable (callers fall back to an empty value).
    private static func load<T: Decodable>(_ file: File, in dir: URL) -> T? {
        (try? Data(contentsOf: dir.appending(path: file.rawValue))).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func save(_ value: some Encodable, to file: File) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Layout.write(value, to: dir.appending(path: file.rawValue))
    }

    /// Keys whose records were built for a send that has not been answered yet (`beginSend`). An edit during the
    /// send puts the key back in `pending`, so an ack (`acknowledge`) can never clear a newer edit.
    /// Persisted together with `pending`: after a crash both are simply resent.
    public private(set) var inFlight: Set<RecordKey> = []

    /// Everything not yet acknowledged: `pending` and `inFlight`.
    public var outstanding: Set<RecordKey> { pending.union(inFlight) }

    /// The adapter calls this after a server ack (synchronous sends, as in the tests' fake cloud).
    public func clearPending(_ keys: Set<RecordKey>) { pending.subtract(keys); inFlight.subtract(keys); forgetServerDead(keys) }

    /// Asynchronous sends: moves the pending ones of `keys` to `inFlight` when their records are built.
    public func beginSend(_ keys: Set<RecordKey>) {
        let moving = keys.intersection(pending)
        pending.subtract(moving)
        inFlight.formUnion(moving)
    }

    /// The server accepted these records. A key edited again meanwhile stays in `pending`.
    public func acknowledge(_ keys: Set<RecordKey>) { inFlight.subtract(keys); forgetServerDead(keys) }

    /// A send failed or ended without an answer for these keys: back to `pending`.
    public func requeue(_ keys: Set<RecordKey>) {
        let back = keys.intersection(inFlight)
        inFlight.subtract(back)
        pending.formUnion(back)
    }

    public func clearFullResend() { needsFullResend = false }

    /// A library.json or notebook.json was rebuilt here (ADR-032): the parts it had to guess must never replace the
    /// server's copy, and what the server already delivered once has to come again. Nothing is built for sending until
    /// the adapter has forgotten the engine state and every change tag (`clearRefetch`): then the server sends
    /// everything again, and a record it has can't be overwritten without merging it first.
    /// A file, `.sync/refetch`, so it survives a crash or a sync that is turned on much later.
    public private(set) lazy var needsRefetch = FileManager.default.fileExists(atPath: dir.appending(path: File.refetch.rawValue).path)

    func setNeedsRefetch() throws {
        try save(true, to: .refetch)
        needsRefetch = true
    }

    /// The adapter forgot the engine state and the tags. A file that can't be removed only costs one more refetch.
    public func clearRefetch() {
        try? FileManager.default.removeItem(at: dir.appending(path: File.refetch.rawValue))
        needsRefetch = false
    }

    /// Marks keys to (re)send: `RecordMapper.allKeys` for a first upload, or after `needsFullResend`.
    public func markPending(_ keys: Set<RecordKey>) { pending.formUnion(keys) }

    /// Queues server deletes (records of a purged notebook, collected tombstones). A purge tombstone is deleted only
    /// when tombstone GC collects it (`purges`).
    func markDeletes(_ keys: some Sequence<RecordKey>, purges: Bool = false) {
        pendingDeletes.formUnion(keys.lazy.filter { purges || $0.kind != .purge })
    }

    /// Drops keys from the outbox without sending them (records a stale device found gone from the server).
    func forget(_ keys: Set<RecordKey>) { pending.subtract(keys); inFlight.subtract(keys) }

    // MARK: Fetch mark (tombstone GC, ADR-024)

    /// The last complete fetch: when (wall millis), and the clock at the last complete fetch that ended with nothing
    /// outstanding (`synced`): every stamp at or below it was on the server then.
    struct FetchMark: Codable, Equatable { var at: UInt64; var synced: Stamp }
    private(set) lazy var fetchMark: FetchMark? = Self.load(.fetched, in: dir)

    /// The adapter calls this after every fetch that reached the end of the server's changes, after the merge saved.
    public func noteCompleteFetch() throws {
        // Any replica: an observed stamp keeps the clock's (millis, counter) but not its replica. The next tick is above it.
        let synced = outstanding.isEmpty && pendingDeletes.isEmpty
            ? Stamp(millis: clock.last.millis, counter: clock.last.counter, replica: .max) : fetchMark?.synced ?? .zero
        try writeFetchMark(FetchMark(at: clock.now(), synced: synced))
        fetchUnderway = false
    }

    /// The first fetch that delivers anything starts the staleness clock, even if no fetch ever completes: a device
    /// whose fetches keep breaking off goes stale a horizon later like any other, with nothing known sent (`.zero`).
    func noteFetchStarted() throws {
        guard fetchMark == nil else { return }
        try writeFetchMark(FetchMark(at: clock.now(), synced: .zero))
    }

    private func writeFetchMark(_ mark: FetchMark) throws {
        try save(mark, to: .fetched)
        fetchMark = mark
    }

    /// When a GC pass first found each record dead with nothing to send (`.sync/dead-since.json`, this device's
    /// clock). A tombstone ages from here, not from its stamp, so one uploaded late, or stamped by a clock that runs
    /// behind, still gets a full horizon on this device before it is collected (ADR-024).
    private(set) lazy var deadSince: [RecordKey: UInt64] = {
        guard let list: [DeadSince] = Self.load(.deadSince, in: dir) else { return [:] }
        return Dictionary(list.map { ($0.key, $0.at) }, uniquingKeysWith: max)
    }()
    private struct DeadSince: Codable { var key: RecordKey; var at: UInt64 }

    func setDeadSince(_ new: [RecordKey: UInt64]) throws {
        guard new != deadSince else { return }
        try save(new.map { DeadSince(key: $0.key, at: $0.value) }.sorted { RecordKey.sortsBefore($0.key, $1.key) }, to: .deadSince)
        deadSince = new
    }

    /// Tag merges made here (`LibraryStore.applyTagAliases`): merged id → the id it merged into. Kept after tombstone
    /// GC collects the merged item, so a reference that arrives later (a notebook from a device that hadn't merged
    /// yet) is still re-pointed (`.sync/twins.json`).
    struct TwinAliases: Codable, Equatable { var tags: [UUID: UUID] = [:] }
    private(set) lazy var twins: TwinAliases = Self.load(.twins, in: dir) ?? TwinAliases()

    func setTwins(_ new: TwinAliases) throws {
        guard new != twins else { return }
        try save(new, to: .twins)
        twins = new
    }

    /// Records arrived since the last complete fetch (in memory: false at launch until the next fetch delivers).
    /// Link targets not here yet show as not synced rather than not found (`LinkState`).
    internal(set) var fetchUnderway = false

    /// No complete fetch for longer than the tombstone horizon: other devices may have collected tombstones this one
    /// never saw. Refetch everything and `pruneAfterFullRefetch` before sending. A device that never received anything
    /// isn't stale; one whose fetches never completed is, a horizon after the first (`noteFetchStarted`).
    /// With GC off no device collects, so none is ever stale.
    public var isStale: Bool {
        guard gcEnabled, let at = fetchMark?.at else { return false }
        return clock.now() > at + SyncGC.horizonMillis
    }

    /// The server deleted these records, or no longer had them.
    public func acknowledgeDeletes(_ keys: Set<RecordKey>) { pendingDeletes.subtract(keys); forgetServerDead(keys) }

    /// Pages whose server copy was dead (trashed, no content newer than the trash) when this device last heard: the
    /// last page record fetched for it said so, and nothing for it was sent since. Rule (a) check 1 acts only on
    /// these (`revivedPastHorizon`), never on a guess from local state. `.sync/server-dead.json`, a cache: if it is
    /// lost, check 1 just doesn't fire.
    private(set) lazy var serverDead: Set<RecordKey> = Set(Self.load(.serverDead, in: dir) ?? [RecordKey]())
    private var serverDeadDirty = false

    /// A fetched page record (all the server's versions in the batch, joined): live or dead there.
    func noteFetchedPage(_ key: RecordKey, live: Bool) {
        if live ? serverDead.remove(key) != nil : serverDead.insert(key).inserted { serverDeadDirty = true }
    }

    private func forgetServerDead(_ keys: Set<RecordKey>) {
        guard keys.contains(where: { $0.kind == .page }), !serverDead.isDisjoint(with: keys) else { return }
        serverDead.subtract(keys)
        serverDeadDirty = true
    }

    /// Forgets every unsent and in-flight key of one notebook zone (a purge: its records will never be built again).
    func dropOutstanding(zone: String) {
        pending = pending.filter { $0.zone != zone }
        inFlight = inFlight.filter { $0.zone != zone }
    }

    func observe(_ s: Stamp) { clock.observe(s) }
    /// One stamp for a write outside the document (M7 sidecar files). Observe the stamps it overwrites first (S3).
    func tick() -> Stamp { clock.tick() }

    /// Atomic writes of pending.json (pending and in-flight keys) and clock.json. Runs before any page or notebook
    /// write. The adapter also calls it after acks.
    /// Also writes deletes.json, launches.json once (first, so clock.json never moves on without this launch in it), and
    /// chunks.json when a chunk opened (a failed chunks write is ignored: a cache).
    public func persist() throws {
        let all = outstanding
        if serverDeadDirty {
            try? save(serverDead.sorted(by: RecordKey.sortsBefore), to: .serverDead)
            serverDeadDirty = false
        }
        if let p = persisted, p.pending == all, p.clock == clock.last, p.deletes == pendingDeletes, !hintsDirty { return }
        if !launchSaved {
            try save(launches + [Stamp(millis: clock.last.millis, counter: clock.last.counter, replica: clock.replica)], to: .launches)
            launchSaved = true
        }
        if persisted?.pending != all { try save(all.sorted(by: RecordKey.sortsBefore), to: .pending) }
        if persisted?.deletes != pendingDeletes { try save(pendingDeletes.sorted(by: RecordKey.sortsBefore), to: .deletes) }
        if persisted?.clock != clock.last { try save(clock.last, to: .clock) }
        persisted = (all, clock.last, pendingDeletes)
        if hintsDirty {
            try? save(chunkHints, to: .chunks)
            hintsDirty = false
        }
    }

    private func newChunkID() -> String {
        let s = String(UInt64.random(in: 0..<(1 << 48)), radix: 16)
        return String(repeating: "0", count: 12 - s.count) + s
    }

    /// The page's open chunk, or a new one once it holds `chunkBytes`. After a relaunch the chunk named in
    /// chunks.json is reused; `size` recounts its bytes from the page (elements whose meta names that chunk).
    /// Only this device adds to its chunks, and an element never changes chunk.
    private func chunk(for pageID: UUID, _ e: CanvasElement, size: (String) -> Int) -> String {
        var open: (id: String, bytes: Int)
        if let o = openChunks[pageID] { open = o }
        else if let hint = chunkHints.last(where: { $0.page == pageID }) { open = (hint.chunk, size(hint.chunk)) }
        else { open = (newChunkID(), 0); remember(pageID, open.id) }
        if open.bytes >= Self.chunkBytes { open = (newChunkID(), 0); remember(pageID, open.id) }
        open.bytes += e.estimatedBytes
        openChunks[pageID] = open
        return open.id
    }

    private func remember(_ page: UUID, _ chunk: String) {
        chunkHints.removeAll { $0.page == page }
        chunkHints.append(ChunkHint(page: page, chunk: chunk))
        if chunkHints.count > Self.maxChunkHints { chunkHints.removeFirst(chunkHints.count - Self.maxChunkHints) }
        hintsDirty = true
    }

    /// Tombstone GC dropped these records (ADR-024): an ink chunk among them is never added to again. Another device
    /// may still hold its tombstones (it collects later), and new ink in it would make that chunk differ for good.
    func closeChunks(_ keys: some Sequence<RecordKey>) {
        for k in keys where k.kind == .inkChunk {
            guard let (page, chunk) = k.chunkParts else { continue }
            if openChunks[page]?.id == chunk { openChunks[page] = nil }
            if chunkHints.contains(where: { $0.page == page && $0.chunk == chunk }) {
                chunkHints.removeAll { $0.page == page && $0.chunk == chunk }
                hintsDirty = true
            }
        }
    }


    // MARK: Open documents

    /// Fast O(changed elements) stamping path for pure single-page element edits (drawing, erasing, moving, text).
    /// Avoids copying `notebook.pages` and scanning all pages when no notebook or page-structure fields changed.
    func didApplyElements(_ doc: NotebookDocument, _ change: ElementChange) {
        guard doc.notebook.sync != nil else { return }
        let page = change.pageID
        observe(change, in: doc)
        let h = clock.tick()
        var assets: Set<String> = []
        let raised = stamp(change, in: doc, h: h, assets: &assets)
        for sha in assets { pending.insert(.asset(doc.notebook.id, sha: sha)) }
        if raised {
            doc.syncRaisePageContent(page, stamp: h)
            pending.insert(.page(doc.notebook.id, page))
        }
    }

    /// S3: the clock passes every stamp the change may replace.
    private func observe(_ change: ElementChange, in doc: NotebookDocument) {
        if let m = doc.notebook.sync?.pages[change.pageID] { observe(m.maxStamp) }
        guard let meta = doc.cachedContent(change.pageID)?.sync?.meta else { return }
        for e in change.elements { if let m = meta[e.id] { observe(m.maxStamp) } }
    }

    /// Stamps the elements in the document's page and queues their chunks. True when the page's content stamp must rise.
    private func stamp(_ change: ElementChange, in doc: NotebookDocument, h: Stamp, assets: inout Set<String>) -> Bool {
        let page = change.pageID
        var overwritten: [UUID: RemoteWrite] = [:]
        let chunks = doc.syncUpdateContent(page) { stampElements(change, in: &$0, h: h, assets: &assets, overwritten: &overwritten) } ?? []
        doc.noteOverwritten(overwritten, on: page)
        for chunk in chunks { pending.insert(.inkChunk(doc.notebook.id, page: page, chunk: chunk)) }
        return !chunks.isEmpty && raisesContent(change.diff)
    }

    /// Translates one user action on an open document into stamps. Uses one stamp for the whole action,
    /// taken after observing every register it overwrites (S3). O(changed) plus one O(n) key pass.
    /// `trashed`: each page this action took out of `pages`, as it was when it went (an undo can change a page's
    /// links, tags or paper and trash it in the same step).
    func didApply(_ doc: NotebookDocument, before: Notebook, elements changes: [ElementChange], trashed: [UUID: PageInfo] = [:]) {
        var n = doc.notebook
        guard var ns = n.sync else { return }
        let nb = n.id
        let idsChanged = before.pages.count != n.pages.count || !zip(before.pages, n.pages).allSatisfy { $0.id == $1.id }

        // S3: observe what may be overwritten, then tick once.
        observeNotebookFields(before: before, after: n, meta: ns)
        if idsChanged { for m in ns.pages.values { observe(m.maxStamp) } }
        else { for (a, b) in zip(before.pages, n.pages) where a != b { if let m = ns.pages[b.id] { observe(m.maxStamp) } } }
        // Trashed pages change only through updateMetadata (deleteTag, store.setPageTags): tags on a trashed page.
        var trashedChanged: [(old: PageInfo, new: PageInfo)] = []
        if let old = before.sync?.trashedPages, old != ns.trashedPages {
            let byID = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for p in ns.trashedPages { if let o = byID[p.id], o != p, let m = ns.pages[p.id] { trashedChanged.append((o, p)); observe(m.maxStamp) } }
        }
        for c in changes { observe(c, in: doc) }
        let h = clock.tick()

        var raised: Set<UUID> = [], touchedPages: Set<UUID> = [], assets: Set<String> = []
        for c in changes where stamp(c, in: doc, h: h, assets: &assets) { raised.insert(c.pageID) }

        // Pages: new, restored, trashed, moved.
        var prevInfo: [UUID: PageInfo] = [:]
        var changedAsTrashed: [(old: PageInfo, new: PageInfo)] = []
        if idsChanged {
            for p in before.pages { prevInfo[p.id] = p }
            let beforeIDs = Set(before.pages.map(\.id)), afterIDs = Set(n.pages.map(\.id))
            var fresh: Set<UUID> = []
            for p in n.pages where !beforeIDs.contains(p.id) || ns.pages[p.id] == nil {
                touchedPages.insert(p.id)
                if var m = ns.pages[p.id] {
                    m.trashedAt = nil; m.trs = h
                    ns.pages[p.id] = m
                    if let i = ns.trashedPages.firstIndex(where: { $0.id == p.id }) { prevInfo[p.id] = ns.trashedPages.remove(at: i) }
                } else {
                    fresh.insert(p.id)
                    ns.pages[p.id] = PageMeta(order: OrderKey("a0"), stamp: h)
                    if let pdf = p.pdfBacking { assets.insert(pdf.assetID) }
                    // A duplicated page arrives in the cache without sync data: every copied element is new.
                    for chunk in doc.syncUpdateContent(p.id, { stampCopied(&$0, h: h, assets: &assets) }) ?? [] {
                        pending.insert(.inkChunk(nb, page: p.id, chunk: chunk))
                    }
                }
            }
            for p in before.pages where !afterIDs.contains(p.id) {
                guard var m = ns.pages[p.id] else { continue }
                m.trashedAt = .now; m.trs = h
                ns.pages[p.id] = m
                let gone = trashed[p.id] ?? p
                if gone != p { changedAsTrashed.append((p, gone)) }
                if let i = ns.trashedPages.firstIndex(where: { $0.id == p.id }) {
                    if trashed[p.id] != nil { ns.trashedPages[i] = gone }
                } else {
                    ns.trashedPages.insert(gone, at: ns.trashedPages.firstIndex { UUID.precedes(p.id, $0.id) } ?? ns.trashedPages.count)
                }
                touchedPages.insert(p.id)
            }
            // Moves: keep the longest run already in key order, re-key the rest (fewest Page records re-sent).
            let keyed = n.pages.indices.filter { !fresh.contains(n.pages[$0].id) }
            let keep = Set(longestIncreasing(keyed.map { (ns.pages[n.pages[$0].id]!.order, n.pages[$0].id) }).map { keyed[$0] })
            var rng: SystemRandomNumberGenerator? = SystemRandomNumberGenerator()
            let items = n.pages.indices.map { (id: n.pages[$0].id, key: keep.contains($0) ? ns.pages[n.pages[$0].id]!.order : nil) }
            for (id, key) in assignKeys(items, jitter: &rng) {
                ns.pages[id]!.order = key; ns.pages[id]!.os = h
                raised.insert(id); touchedPages.insert(id)
            }
        }

        // Size, paper, tag, link or bookmark changes, also on a page trashed in this same action (its content stamp
        // then equals its trash stamp, so it stays trashed). Tags, links and bookmarks never raise content (they never revive a page).
        func stampFields(_ old: PageInfo?, _ p: PageInfo) {
            guard let old else {
                if stampAnnotations(old: nil, new: p, meta: &ns.pages[p.id]!, h: h) { touchedPages.insert(p.id) }
                return
            }
            guard old != p else { return }
            // A PDF page's turn is part of the size register (ADR-028): a half turn keeps the size but must sync.
            if old.size != p.size || (old.pdfBacking?.rotation ?? 0) != (p.pdfBacking?.rotation ?? 0) { ns.pages[p.id]!.sizeS = h; raised.insert(p.id) }
            if old.paper != p.paper { ns.pages[p.id]!.paperS = h; raised.insert(p.id) }
            if stampAnnotations(old: old, new: p, meta: &ns.pages[p.id]!, h: h) { touchedPages.insert(p.id) }
        }
        for (i, p) in n.pages.enumerated() { stampFields(idsChanged ? prevInfo[p.id] : before.pages[i], p) }
        for (old, p) in changedAsTrashed { stampFields(old, p) }
        for (old, p) in trashedChanged where stampAnnotations(old: old, new: p, meta: &ns.pages[p.id]!, h: h) { touchedPages.insert(p.id) }
        for id in raised { ns.pages[id]?.content = h }
        for id in touchedPages.union(raised) { pending.insert(.page(nb, id)) }
        for sha in assets { pending.insert(.asset(nb, sha: sha)) }

        if stampNotebookFields(before: before, after: n, meta: &ns, h: h) { pending.insert(.notebook(nb)) }
        n.sync = ns
        n.deriveDeletedAt()
        doc.syncSetNotebook(n)
    }

    /// Returns the chunks touched. Steps 1-5 of docs/sync.md "Change tracking". `overwritten`: what other devices wrote
    /// that `h` now replaces.
    private func stampElements(_ c: ElementChange, in content: inout PageContent, h: Stamp, assets: inout Set<String>,
                               overwritten: inout [UUID: RemoteWrite]) -> Set<String> {
        var ps = content.sync ?? PageSyncMeta(meta: [:], removed: [])
        content.sync = nil   // unique reference: the 5k-entry dictionary mutates in place
        defer { content.sync = ps }
        let removedByID = Dictionary(c.diff.removed.map { ($0.element.id, $0.element) }, uniquingKeysWith: { a, _ in a })
        let insertedIDs = Set(c.diff.inserted.map(\.element.id))
        var chunks: Set<String> = [], needsKey: Set<UUID> = [], restored: Set<UUID> = []

        for e in c.diff.removed.map(\.element) where !insertedIDs.contains(e.id) {   // remove only
            guard var m = ps.meta[e.id] else { continue }
            m.removed = true; m.rs = h
            ps.meta[e.id] = m
            insertSortedByID(&ps.removed, e)
            chunks.insert(m.chunk)
        }
        for e in c.diff.inserted.map(\.element) {
            if var m = ps.meta[e.id] {
                // Update (in both lists), or undo of a remove / redo of an add (insert only, meta exists).
                let old: CanvasElement?
                if let o = removedByID[e.id] { old = o } else {
                    let i = ps.removed.firstIndex { $0.id == e.id }
                    old = i.map { ps.removed.remove(at: $0) }
                    m.removed = false; m.rs = h
                    restored.insert(e.id)
                }
                var stamped = removedByID[e.id] == nil
                for g in ElementGroup.allCases where old.map({ e.differs(g, from: $0) }) ?? true {
                    if let old, isRemote(m[g]) { overwritten[e.id, default: RemoteWrite(element: old, groups: [])].groups.insert(g) }
                    m[g] = h
                    stamped = true
                }
                ps.meta[e.id] = m
                if stamped { chunks.insert(m.chunk) }
            } else {   // new
                let id = chunk(for: c.pageID, e) { id in
                    var bytes = 0
                    for x in content.elements where ps.meta[x.id]?.chunk == id { bytes += x.estimatedBytes }
                    for x in ps.removed where ps.meta[x.id]?.chunk == id { bytes += x.estimatedBytes }
                    return bytes
                }
                ps.meta[e.id] = ElementMeta(z: OrderKey("a0"), stamp: h, chunk: id)
                needsKey.insert(e.id)
                chunks.insert(ps.meta[e.id]!.chunk)
                if case .image(let i) = e { assets.insert(i.assetID) }
            }
        }
        // An update that also moved in draw order (a restore, a future "bring to front") keeps sync rule M1: check each
        // updated element against its nearest neighbours that keep their key. O(k) unless the order really changed.
        var zOnly: Set<UUID> = []
        let updated = c.diff.inserted.filter { removedByID[$0.element.id] != nil }
        if !updated.isEmpty {
            let elements = content.elements, skip = needsKey.union(restored)
            var position: [UUID: Int]?
            func index(_ hint: Int, _ id: UUID) -> Int? {
                // A batch's earlier indices can be stale; fall back to one id lookup table.
                if elements.indices.contains(hint), elements[hint].id == id { return hint }
                if position == nil { position = Dictionary(elements.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a }) }
                return position![id]
            }
            func key(_ i: Int) -> (OrderKey, UUID)? { ps.meta[elements[i].id].map { ($0.z, elements[i].id) } }
            for u in updated {
                guard let i = index(u.index, u.element.id), let me = key(i) else { continue }
                var l = i - 1, r = i + 1
                while l >= 0, skip.contains(elements[l].id) { l -= 1 }
                while r < elements.count, skip.contains(elements[r].id) { r += 1 }
                if (l >= 0 && key(l).map { !keyedLess($0, me) } == true) || (r < elements.count && key(r).map { !keyedLess(me, $0) } == true) {
                    zOnly = Set(updated.map(\.element.id))
                    break
                }
            }
        }
        guard !needsKey.isEmpty || !restored.isEmpty || !zOnly.isEmpty else { return chunks }

        func assign(_ items: [(id: UUID, key: OrderKey?)]) {
            var none: SystemRandomNumberGenerator? = nil
            for (id, key) in assignKeys(items, jitter: &none) {
                ps.meta[id]!.z = key; ps.meta[id]!.zs = h
                chunks.insert(ps.meta[id]!.chunk)
            }
        }
        // Drawing appends: those keys depend only on the element below, so the other 5,000 needn't be listed.
        let new = content.elements.suffix(needsKey.count)
        if restored.isEmpty, zOnly.isEmpty, new.allSatisfy({ needsKey.contains($0.id) }) {
            let below = content.elements.dropLast(needsKey.count).last.map { (id: $0.id, key: ps.meta[$0.id]?.z) }
            if below == nil || below?.key != nil {
                assign((below.map { [$0] } ?? []) + new.map { (id: $0.id, key: nil) })
                return chunks
            }
        }

        // Fill missing keys. A restored or re-ordered element keeps its old z when it still fits between its keyed neighbours.
        var items = content.elements.map { (id: $0.id, key: needsKey.contains($0.id) ? nil : ps.meta[$0.id]?.z) }
        let reinserted = items.indices.filter { restored.contains(items[$0].id) || zOnly.contains(items[$0].id) }
        for i in reinserted { items[i].key = nil }
        for i in reinserted {
            let z = ps.meta[items[i].id]!.z
            let left = items[..<i].last { $0.key != nil }, right = items[(i + 1)...].first { $0.key != nil }
            if left.map({ keyedLess(($0.key!, $0.id), (z, items[i].id)) }) ?? true,
               right.map({ keyedLess((z, items[i].id), ($0.key!, $0.id)) }) ?? true { items[i].key = z }
        }
        assign(items)
        return chunks
    }

    /// Any insert (new, restored or updated) raises; pure removes don't. An update with no differing group stamps nothing.
    private func raisesContent(_ diff: ElementDiff) -> Bool {
        let removed = Dictionary(diff.removed.map { ($0.element.id, $0.element) }, uniquingKeysWith: { a, _ in a })
        return diff.inserted.contains { removed[$0.element.id] != $0.element }
    }

    /// Stamps every element of a freshly copied page as new.
    private func stampCopied(_ content: inout PageContent, h: Stamp, assets: inout Set<String>) -> Set<String> {
        guard content.sync == nil else { return [] }
        var none: SystemRandomNumberGenerator? = nil
        let keys = OrderKey.keys(content.elements.count, after: nil, before: nil, jitter: &none)
        var meta: [UUID: ElementMeta] = [:], chunks: Set<String> = []
        for (e, z) in zip(content.elements, keys) {
            let m = ElementMeta(z: z, stamp: h, chunk: chunk(for: content.pageID, e) { _ in 0 })
            meta[e.id] = m
            chunks.insert(m.chunk)
            if case .image(let i) = e { assets.insert(i.assetID) }
        }
        content.sync = PageSyncMeta(meta: meta, removed: [])
        return chunks
    }

    /// S3 for `stampNotebookFields`. Trash also observes every page's content: liveness compares the trash
    /// stamp against it, so a trash ticked below a page's content would do nothing.
    private func observeNotebookFields(before: Notebook, after n: Notebook, meta ns: NotebookSyncMeta) {
        observe(ns.stamps.values.max() ?? .zero)
        for id in before.folderIDs.symmetricDifference(n.folderIDs) { if let m = ns.folders[id] { observe(m.s) } }
        for id in before.tagIDs.symmetricDifference(n.tagIDs) { if let m = ns.tags[id] { observe(m.s) } }
        if before.deletedAt != n.deletedAt { observe(ns.pages.values.map(\.content).max() ?? .zero) }
    }

    /// Stamps title/cover/pageSize/paper/favorite, folder and tag members, and trash. True if any changed.
    private func stampNotebookFields(before: Notebook, after n: Notebook, meta ns: inout NotebookSyncMeta, h: Stamp) -> Bool {
        var changed = false
        func field(_ name: String, _ differs: Bool) { if differs { ns.stamps[name] = h; changed = true } }
        field("title", before.title != n.title)
        field("cover", before.coverColor != n.coverColor)
        field("pageSize", before.defaultPageSize != n.defaultPageSize)
        field("paper", before.defaultPaper != n.defaultPaper)
        field("favorite", before.isFavorite != n.isFavorite)
        for id in before.folderIDs.symmetricDifference(n.folderIDs) { ns.folders[id] = Member(on: n.folderIDs.contains(id), s: h); changed = true }
        for id in before.tagIDs.symmetricDifference(n.tagIDs) { ns.tags[id] = Member(on: n.tagIDs.contains(id), s: h); changed = true }
        if before.deletedAt != n.deletedAt {
            ns.stamps["trash"] = h
            ns.trashedAt = n.deletedAt
            changed = true
        }
        return changed
    }

    // MARK: Closed notebooks and creation

    /// Stamps tag, link and bookmark registers that differ between `old` and `new` (old nil = new page). True if any changed.
    private func stampAnnotations(old: PageInfo?, new: PageInfo, meta m: inout PageMeta, h: Stamp) -> Bool {
        var changed = false
        for id in (old?.tagIDs ?? []).symmetricDifference(new.tagIDs) { m.tags[id] = Member(on: new.tagIDs.contains(id), s: h); changed = true }
        if old?.bookmark != new.bookmark { m.bookmarkS = h; changed = true }
        guard old?.links != new.links else { return changed }
        let was = Dictionary((old?.links ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let now = Dictionary(new.links.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for id in Set(was.keys).union(now.keys) where was[id] != now[id] { m.links[id] = Member(on: now[id] != nil, s: h); changed = true }
        return changed
    }

    /// LibraryStore's closed path: notebook fields, and tags and bookmarks on live or trashed pages (setPageTags,
    /// setBookmark, deleteTag).
    /// No page content is loaded.
    func didChangeClosed(before: Notebook, after n: inout Notebook) {
        guard var ns = n.sync else { return }
        observeNotebookFields(before: before, after: n, meta: ns)
        let old = Dictionary((before.pages + (before.sync?.trashedPages ?? [])).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let changed = (n.pages + ns.trashedPages).filter { p in ns.pages[p.id] != nil && old[p.id].map { $0 != p } == true }
        for p in changed { observe(ns.pages[p.id]!.maxStamp) }
        let h = clock.tick()
        for p in changed where stampAnnotations(old: old[p.id], new: p, meta: &ns.pages[p.id]!, h: h) { pending.insert(.page(n.id, p.id)) }
        if stampNotebookFields(before: before, after: n, meta: &ns, h: h) { pending.insert(.notebook(n.id)) }
        n.sync = ns
        n.deriveDeletedAt()
    }

    /// A notebook made on this device: real stamps, and every record pending so it uploads.
    func didCreate(_ n: inout Notebook) {
        let h = clock.tick()
        let meta = NotebookSyncMeta.initial(n, stamp: h)
        for k in meta.pages.keys { pending.insert(.page(n.id, k)) }
        for p in n.pages { if let pdf = p.pdfBacking { pending.insert(.asset(n.id, sha: pdf.assetID)) } }
        pending.insert(.notebook(n.id))
        n.sync = meta
        n.formatVersion = Notebook.currentFormatVersion
    }
}

/// Indices (into `xs`) of one longest strictly increasing subsequence by (key, id). O(n log n).
func longestIncreasing(_ xs: [(OrderKey, UUID)]) -> [Int] { longestIncreasing(xs, by: keyedLess) }

/// Indices (into `xs`) of one longest strictly increasing subsequence under `less`. O(n log n).
func longestIncreasing<T>(_ xs: [T], by less: (T, T) -> Bool) -> [Int] {
    var tails: [Int] = [], prev = [Int](repeating: -1, count: xs.count)
    for i in xs.indices {
        var lo = 0, hi = tails.count
        while lo < hi { let mid = (lo + hi) / 2; if less(xs[tails[mid]], xs[i]) { lo = mid + 1 } else { hi = mid } }
        if lo > 0 { prev[i] = tails[lo - 1] }
        if lo == tails.count { tails.append(i) } else { tails[lo] = i }
    }
    var out: [Int] = [], k = tails.last ?? -1
    while k >= 0 { out.append(k); k = prev[k] }
    return out.reversed()
}
