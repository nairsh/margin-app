import Foundation

struct NotebookSaveSnapshot: Sendable {
    let package: URL
    let notebook: Notebook
    /// False for a save that carries only history: notebook.json is not rewritten.
    let notebookDirty: Bool
    let generation: UInt64
    let pages: [PageContent]
    let removed: Set<UUID>
    /// The whole capture queue: everything not yet confirmed.
    let captures: [VersionCapture]
    /// Background save: GC allowed.
    let routine: Bool
    /// The document's clock (`NotebookDocument.now`), so GC follows a faked clock in tests.
    let now: Date
    /// undo.json, only when the stacks changed or it is to be written whole (ADR-017). Written after notebook.json; a
    /// failure never blocks the save.
    var undo: UndoSnapshot? = nil
    var undoVersion: UInt64 = 0
    /// For pages that only had elements appended since the previous save, the element count before those appends.
    var appendStart: [UUID: Int] = [:]
}

enum WriteResult: Sendable, Equatable {
    case stale
    case written(pages: Int, captured: Set<UUID>)
}

/// Why a page's history can't be written. `cause` stays the same while one problem lasts; `message` may not, since it
/// can name a new pack file on every try.
struct HistoryFailure: Sendable {
    let cause: String
    let message: String

    init(_ page: UUID, _ error: any Error) {
        let e = error as NSError
        cause = "\(e.domain) \(e.code)"
        message = "history for page \(page.uuidString): \(error)"
    }
}

/// `afterGainingPages`: the page files that only gain elements are written; those that lose some are not yet.
enum WriteStep: Sendable { case afterPack, afterBeforeRecords, afterGainingPages, afterPageFiles, afterNotebook, afterAfterRecords }

/// Serialises synchronous and background saves of one document. The lock only protects disk work;
/// editing never takes it. An older snapshot cannot overwrite a newer synchronous save (for example a
/// library rename). It is the only place page files are written, so it is where history packs any
/// value that leaves a page file (ADR-009).
final class NotebookWriter: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: UInt64 = 0
    private var deleted = false
    private var histories: [UUID: PageHistory] = [:]
    /// Accumulated append-only delta buffers per page so routine stroke saves write a ~3 KB `.delta` instead of
    /// rewriting a 12+ MB base page file. Compacted into `pages/<id>.json` after 64 elements or on non-append edits.
    private struct DeltaBuffer {
        var baseStat: PageCodec.StatSig
        var elements: [CanvasElement] = []
        var meta: [UUID: ElementMeta] = [:]
    }
    private var deltaBuffers: [UUID: DeltaBuffer] = [:]
    private static let maxDeltaElements = 64
    /// Pages whose GC failed: when to try again. Until then a routine save doesn't repeat it; it reads many packs.
    private var gcRetry: [UUID: Date] = [:]
    private static let gcRetryDelay: TimeInterval = 3_600
    private let policy = RetentionPolicy()
    #if DEBUG
    /// Test hook: throws at a step to simulate a crash there.
    var fault: ((WriteStep) throws -> Void)?
    /// Test hook: `PageHistory.readFault` of every page history loaded after it is set.
    var historyReadFault: ((String) throws -> Void)?
    #endif

    /// Calls the test hook `fault` (debug builds only).
    private func faultPoint(_ step: WriteStep) throws {
        #if DEBUG
        try fault?(step)
        #endif
    }

    /// True while a test armed `fault`; always false in release builds.
    private var faultArmed: Bool {
        #if DEBUG
        return fault != nil
        #else
        return false
        #endif
    }

    // The disk baseline: exactly what each page file holds. Its own small lock, so main never waits on a long write.
    private let baseLock = NSLock()
    private var onDisk: [UUID: PageContent] = [:]
    private var forgotten: Set<UUID> = []
    private var historyErrors: [UUID: HistoryFailure] = [:]
    /// Why the last undo.json write failed; nil once one succeeds. Its steps stay unwritten (`NotebookDocument.isUnwritten`).
    private var undoFailure: String?
    var undoError: String? { baseLock.withLock { undoFailure } }
    /// nil until this launch has written undo.json, and after a failed write: the next one writes it whole.
    private var undoOnDisk: UndoOnDisk?
    /// undo.json has changes appended to it.
    var undoHasAppended: Bool { baseLock.withLock { (undoOnDisk?.appended ?? 0) > 0 } }
    /// Pages whose history can't be decoded: off for this session.
    private var broken: Set<UUID> = []
    /// Pages whose last history write hit any other error (full disk, permissions). Retried by the next save.
    private var failing: Set<UUID> = []

    func invalidate() { lock.withLock { deleted = true } }

    /// From `loadContent`: what the file held when the document read it. Sets only if absent.
    func noteLoaded(_ c: PageContent) {
        baseLock.withLock { if onDisk[c.pageID] == nil { onDisk[c.pageID] = c } }
    }

    /// From `trimCache`: drops the baseline now, and the page's memo and history state too, or, while a save runs, at the next write.
    func forget(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        baseLock.withLock {
            for id in ids { onDisk[id] = nil }
            forgotten.formUnion(ids)
        }
        // A notebook that was just left isn't written again. Never waits: this is the main thread.
        guard lock.try() else { return }
        defer { lock.unlock() }
        dropForgotten()
    }

    /// For tests.
    var loadedHistories: Int { lock.withLock { histories.count } }

    /// Call under the lock.
    private func dropForgotten() {
        for id in baseLock.withLock({ () -> Set<UUID> in defer { forgotten = [] }; return forgotten }) { histories[id] = nil }
    }

    func diskBaseline(_ id: UUID) -> PageContent? { baseLock.withLock { onDisk[id] } }

    /// The pages whose history is failing now. A page leaves once it has recovered.
    var currentHistoryErrors: [UUID: HistoryFailure] { baseLock.withLock { historyErrors } }

    private func setDisk(_ id: UUID, _ c: PageContent?) { baseLock.withLock { onDisk[id] = c } }

    /// Deletes asset files under the write lock, so no save writes the package meanwhile. Returns the ids removed.
    func removeAssets(_ ids: Set<String>, in package: URL) throws -> Set<String> {
        try lock.withLock {
            guard !deleted else { return [] }
            var out: Set<String> = []
            for id in ids {
                let url = Layout.assetsDir(package).appending(path: id)
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                try FileManager.default.removeItem(at: url)
                out.insert(id)
            }
            return out
        }
    }

    // MARK: Write

    func write(_ s: NotebookSaveSnapshot) throws -> WriteResult {
        try lock.withLock {
            guard !deleted else { throw StorageError.notebookDeleted(s.notebook.id) }
            guard s.generation >= latest else { return .stale }
            dropForgotten()
            defer { for h in histories.values { h.endOperation() } }

            // Steps 2-4: classify captures and write one pack per page that needs one.
            let (plans, dealtWith) = try packHistory(s)
            var captured = dealtWith
            try faultPoint(.afterPack)
            // Step 5: "before" records point at the old file plus packs, so they go first.
            captured.formUnion(append(\.before, of: plans))
            try faultPoint(.afterBeforeRecords)

            // Step 6: the page files, notebook.json, removals.
            let directory = Layout.pagesDir(s.package)
            if !s.pages.isEmpty, !FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            }
            let (gaining, losing, losingAfterNotebook) = pageOrder(s)
            for page in gaining { try writePage(page, s) }
            try faultPoint(.afterGainingPages)
            if !losingAfterNotebook { for page in losing { try writePage(page, s) } }
            try faultPoint(.afterPageFiles)
            if s.notebookDirty { try Layout.write(s.notebook, to: Layout.notebookFile(s.package)) }
            if losingAfterNotebook { for page in losing { try writePage(page, s) } }
            try faultPoint(.afterNotebook)
            // Step 6b: undo.json. Its own file, so damage can't reach notebook.json; losing it loses only undo.
            if let undo = s.undo {
                var failure: String?, now: UndoOnDisk?
                do { now = try undo.payload().write(to: s.package, after: baseLock.withLock { undoOnDisk }, whole: undo.whole) } catch { failure = "undo.json: \(error)" }
                baseLock.withLock { undoFailure = failure; undoOnDisk = now }
            }
            for id in s.removed { removePage(id, s.package) }

            // Step 7: "after" records: their values are all in the page files just written.
            captured.formUnion(append(\.after, of: plans))
            try faultPoint(.afterAfterRecords)
            latest = s.generation

            // Step 9: routine GC.
            if s.routine { for plan in plans { collectIfDue(plan, s) } }
            return .written(pages: s.pages.count, captured: captured)
        }
    }

    /// Steps 2-4 for every page: what to record, with the packs written. `captured`: captures already dealt with.
    /// Throws, before any page file or record is written, when a page would lose a value that couldn't be packed.
    private func packHistory(_ s: NotebookSaveSnapshot) throws -> (plans: [Plan], captured: Set<UUID>) {
        let written = Dictionary(s.pages.map { ($0.pageID, $0) }, uniquingKeysWith: { _, b in b })
        let caps = Dictionary(grouping: s.captures, by: \.pageID)
        var plans: [Plan] = [], captured: Set<UUID> = []
        var held: (any Error)?
        for p in Set(written.keys).union(caps.keys) {
            let pageCaps = caps[p] ?? []
            if s.removed.contains(p) { captured.formUnion(pageCaps.map(\.id)); continue }
            if !broken.contains(p) { clearFailure(p) }   // try again; a new failure puts it back
            do {
                guard !broken.contains(p), let h = try history(p, s.package, now: s.now, create: !pageCaps.isEmpty), !h.readOnly else {
                    captured.formUnion(pageCaps.map(\.id))
                    continue
                }
                let base = try baseline(p, s.package)
                let pureAppend = s.appendStart[p] == base.elements.count
                    && (written[p].map { ($0.sync?.removed.count ?? 0) == (base.sync?.removed.count ?? 0) && $0.elements.count >= base.elements.count } ?? false)
                let plan = try prepare(p, h, base: base, new: written[p], captures: pageCaps, now: s.now, pureAppend: pureAppend)
                captured.formUnion(plan.dupes)
                plans.append(plan)
            } catch {
                fail(p, error)
                if broken.contains(p) {
                    captured.formUnion(pageCaps.map(\.id))
                } else if let new = written[p], dropsValues(p, new, s.package) {
                    // Nothing leaves a page file before history has packed it.
                    held = error
                }
                // Unconfirmed captures stay queued in the document, so the next save retries them.
            }
        }
        // Fails the whole save: pages stay dirty and are retried.
        // ponytail: one blocked page holds the whole notebook; hold just that page (and the others that
        // lose elements, for cross-page moves) if a lasting history error ever matters in practice.
        if let held { throw held }
        return (plans, captured)
    }

    /// Appends one side of each plan's records. Returns the captures now on disk; a page that fails is retried.
    private func append(_ records: KeyPath<Plan, [VersionRecord]>, of plans: [Plan]) -> Set<UUID> {
        var captured: Set<UUID> = []
        for plan in plans where !plan[keyPath: records].isEmpty {
            do {
                try plan.history.append(plan[keyPath: records])
                captured.formUnion(plan[keyPath: records].map(\.id))
            } catch { fail(plan.page, error) }
        }
        return captured
    }

    /// A cross-page move removes elements from one page and adds them to another in one save. Pages that
    /// keep every element they had on disk go first, so a crash between page files can duplicate moved
    /// elements but never lose them. A page file not on disk yet (a new page) is invisible until
    /// notebook.json lists it, so then the losing pages wait until after notebook.json.
    private func pageOrder(_ s: NotebookSaveSnapshot) -> (gaining: [PageContent], losing: [PageContent], losingAfterNotebook: Bool) {
        // One page can't be a cross-page move: skip the scan of its elements.
        guard s.pages.count > 1 else { return (s.pages, [], false) }
        var gaining: [PageContent] = [], losing: [PageContent] = []
        var newPageFile = false
        for page in s.pages {
            let oldElements = (try? baseline(page.pageID, s.package))?.elements ?? []
            let newIDs = Set(page.elements.map(\.id))
            if oldElements.allSatisfy({ newIDs.contains($0.id) }) {
                gaining.append(page)
                if !FileManager.default.fileExists(atPath: Layout.pageFile(s.package, page.pageID).path) { newPageFile = true }
            } else { losing.append(page) }
        }
        return (gaining, losing, newPageFile && s.notebookDirty)
    }

    private func writePage(_ page: PageContent, _ s: NotebookSaveSnapshot) throws {
        let id = page.pageID, file = Layout.pageFile(s.package, id), deltaFile = PageCodec.deltaURL(for: file)
        if try !appendDelta(page, s, file: file, deltaFile: deltaFile) {
            try PageCodec.encode(page).write(to: file, options: .atomic)
            if deltaBuffers[id] != nil || FileManager.default.fileExists(atPath: deltaFile.path) {
                try? FileManager.default.removeItem(at: deltaFile)
                deltaBuffers[id] = nil
            }
        }
        setDisk(id, page)
    }

    /// The fast path: when only a few elements were appended to a large page already on disk, writes a tiny atomic
    /// `.delta` file instead of re-encoding 12+ MB. False when the page has to be written whole.
    private func appendDelta(_ page: PageContent, _ s: NotebookSaveSnapshot, file: URL, deltaFile: URL) throws -> Bool {
        let id = page.pageID
        guard !faultArmed, let start = s.appendStart[id], start >= 128, start < page.elements.count,
              !s.captures.contains(where: { $0.pageID == id }),
              let baseStat = PageCodec.StatSig.of(file),
              diskBaseline(id)?.elements.count == start else { return false }
        let new = page.elements[start...]
        var buffer = deltaBuffers[id] ?? DeltaBuffer(baseStat: baseStat)
        guard buffer.baseStat == baseStat, buffer.elements.count + new.count <= Self.maxDeltaElements,
              // A delta this session didn't write is not known here: never written over.
              deltaBuffers[id] != nil || !FileManager.default.fileExists(atPath: deltaFile.path) else { return false }
        buffer.elements.append(contentsOf: new)
        for e in new { buffer.meta[e.id] = page.sync?.meta[e.id] }
        try PageCodec.encodeDelta(baseStat: baseStat, elements: buffer.elements, meta: buffer.meta).write(to: deltaFile, options: .atomic)
        deltaBuffers[id] = buffer
        return true
    }

    private func removePage(_ id: UUID, _ package: URL) {
        let file = Layout.pageFile(package, id)
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: PageCodec.deltaURL(for: file))
        try? FileManager.default.removeItem(at: Self.historyDir(package, id))
        deltaBuffers[id] = nil
        setDisk(id, nil)
        histories[id] = nil
        clearFailure(id)
    }

    /// GC at most daily per page (or when packs pile up). A gcAt in the future means the clock jumped back: collect
    /// now, which resets it. Packs inside the keep-all hour can't be collected, so a pile-up re-triggers only after 16
    /// more packs.
    private func collectIfDue(_ plan: Plan, _ s: NotebookSaveSnapshot) {
        let p = plan.page, h = plan.history
        guard !broken.contains(p), !failing.contains(p) else { return }
        let age = s.now.timeIntervalSince(h.gcAt)
        guard age > 86_400 || age < 0 || h.packs.count > max(16, h.packsAfterGC + 16) else { return }
        // More than the delay away: the clock went back.
        if let retry = gcRetry[p], (0...Self.gcRetryDelay).contains(retry.timeIntervalSince(s.now)) { return }
        collect(p, h, s.package, now: s.now, calendar: .current, trashedAt: s.notebook.sync?.pages[p]?.trashedAt)
    }

    /// What one save records for one page.
    private struct Plan {
        let page: UUID
        let history: PageHistory
        var before: [VersionRecord] = [], after: [VersionRecord] = []
        /// Captures recorded already.
        var dupes: [UUID] = []
    }

    /// Steps 2-4 for one page. `base` is the file on disk; `new` the content this save writes (nil: unchanged).
    /// When `pureAppend` is true, `base.elements` is an untouched prefix of `new.elements` and nothing was removed,
    /// so zero values are leaving the file — skip the O(elements) `ElementBlob.sameBits` scan.
    private func prepare(_ p: UUID, _ h: PageHistory, base b: PageContent, new: PageContent?, captures: [VersionCapture], now: Date,
                         pureAppend: Bool) throws -> Plan {
        var plan = Plan(page: p, history: h)
        let fresh = captures.filter { !h.recordIDs.contains($0.id) }
        plan.dupes = captures.filter { h.recordIDs.contains($0.id) }.map(\.id)
        let n = new ?? b

        // The B/N walk, keyed by id over live and removed values: an erase moves a value to `removed`
        // with the same bytes, which is not leaving the file. Only values that differ get hashed.
        var leaving: [CanvasElement] = []
        if new != nil && !pureAppend {
            // Positional first (append-only ink lines up), one id table on the first mismatch.
            var byID: [UUID: CanvasElement]?
            func counterpart(_ v: CanvasElement, _ i: Int, _ list: [CanvasElement]) -> CanvasElement? {
                if i < list.count, list[i].id == v.id { return list[i] }
                if byID == nil { byID = Dictionary(Self.values(n).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
                return byID![v.id]
            }
            for (old, new) in [(b.elements, n.elements), (b.sync?.removed ?? [], n.sync?.removed ?? [])] {
                for (i, v) in old.enumerated() {
                    guard let w = counterpart(v, i, new) else { leaving.append(v); continue }
                    if !ElementBlob.sameBits(v, w), h.memo.ref(v) != h.memo.ref(w) { leaving.append(v) }
                }
            }
        }

        // Classify captures. A post-image whose values aren't all in the new file is stale: treat it as "before".
        var inN = Holder(content: n), inB = Holder(content: b)
        var blobs: [Ref: (kind: UInt8, data: Data)] = [:]
        var captureRefs = Set<Ref>()
        func add(_ r: Ref, _ e: CanvasElement) { if blobs[r] == nil, !h.isStored(r) { blobs[r] = (0, ElementBlob.encode(e)) } }
        for c in fresh {
            let refs = c.content.elements.map { h.memo.ref($0) }
            captureRefs.formUnion(refs)
            let elements = c.content.elements
            let before = c.reason.isPreImage || elements.indices.contains { !inN.holds(elements[$0], refs[$0], at: $0, h) }
            if before {
                // (b) values the old file doesn't hold.
                for i in elements.indices where !inB.holds(elements[i], refs[i], at: i, h) { add(refs[i], elements[i]) }
            }
            // (c) ref chunks not stored yet, or only in a damaged pack.
            var chunkRefs = Data()
            for chunk in HistoryFormat.chunks(refs) {
                let r = Ref(of: chunk)
                chunkRefs.append(contentsOf: r.bytes)
                if blobs[r] == nil, !h.isStored(r) { blobs[r] = (1, chunk) }
            }
            let record = VersionRecord(id: c.id, at: c.at, reason: c.reason, elementCount: refs.count, paper: c.paper, chunks: chunkRefs, links: c.links,
                                       shape: c.shape)
            if before { plan.before.append(record) } else { plan.after.append(record) }
        }
        // (a) values leaving the file that a stored record or one of these captures references.
        if !leaving.isEmpty {
            let inUse = try h.loadInUse()
            for v in leaving {
                let r = h.memo.ref(v)
                if inUse.contains(r) || captureRefs.contains(r) { add(r, v) }
            }
        }
        try h.writePack(blobs.map { (ref: $0.key, kind: $0.value.kind, data: $0.value.data) }, now: now)
        return plan
    }

    /// Whether writing `new` would take a value out of the page file. Unknown (the file can't be read) counts as yes.
    private func dropsValues(_ p: UUID, _ new: PageContent, _ package: URL) -> Bool {
        guard let base = try? baseline(p, package) else { return true }
        let kept = Dictionary(Self.values(new).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return Self.values(base).contains { v in kept[v.id].map { !ElementBlob.same(v, $0) } ?? true }
    }

    private static func values(_ c: PageContent) -> [CanvasElement] { c.elements + (c.sync?.removed ?? []) }

    /// "Does this file hold that value?" Positional storage identity first, so a capture of the file
    /// itself needs no ref set; the set of the file's refs is built on the first miss.
    private struct Holder {
        let content: PageContent
        var refs: Set<Ref>?
        mutating func holds(_ e: CanvasElement, _ r: Ref, at i: Int, _ h: PageHistory) -> Bool {
            if i < content.elements.count, ElementBlob.sameBits(content.elements[i], e) { return true }
            if refs == nil { refs = Set(NotebookWriter.values(content).map { h.memo.ref($0) }) }
            return refs!.contains(r)
        }
    }

    static func historyDir(_ package: URL, _ id: UUID) -> URL {
        package.appending(path: "history", directoryHint: .isDirectory).appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    /// Lazy per page. nil when the page has no history and `create` is false: no record references anything.
    private func history(_ p: UUID, _ package: URL, now: Date, create: Bool) throws -> PageHistory? {
        if let h = histories[p] { return h.exists || create ? h : nil }
        let h = try PageHistory(dir: Self.historyDir(package, p), now: now)
        #if DEBUG
        h.readFault = historyReadFault
        #endif
        histories[p] = h
        return h.exists || create ? h : nil
    }

    /// What the page file holds: the baseline, or a decode (rare: a trimmed or never-loaded page). No file = empty.
    private func baseline(_ p: UUID, _ package: URL) throws -> PageContent {
        if let b = diskBaseline(p) { return b }
        return try NotebookDocument.readContent(at: Layout.pageFile(package, p), pageID: p)
    }

    /// Data that can't be decoded turns history off for this page for the session. Anything else is retried.
    /// The cached state is dropped either way (a failed write may leave it half updated), so it reloads from disk.
    private func fail(_ p: UUID, _ error: Error) {
        histories[p] = nil
        if Self.isDecodeError(error) { broken.insert(p) } else { failing.insert(p) }
        baseLock.withLock { historyErrors[p] = HistoryFailure(p, error) }
    }

    private func clearFailure(_ p: UUID) {
        failing.remove(p)
        baseLock.withLock { historyErrors[p] = nil }
    }

    private static func isDecodeError(_ error: any Error) -> Bool {
        if error is DecodingError || error is Pack.Failure { return true }
        switch error as? StorageError {
        case .corruptPage?, .corruptFile?: return true
        default: return false
        }
    }

    private func collect(_ p: UUID, _ h: PageHistory, _ package: URL, now: Date, calendar: Calendar, trashedAt: Date?) {
        do {
            let file = try baseline(p, package)
            let attributes = try? FileManager.default.attributesOfItem(atPath: Layout.pageFile(package, p).path)
            try h.collect(now: now, calendar: calendar, policy: policy, trashedAt: trashedAt,
                          fileRefs: Set(Self.values(file).map { h.memo.ref($0) }), pageFileBytes: attributes?[.size] as? Int ?? 0)
            gcRetry[p] = nil
        } catch {
            gcRetry[p] = now + Self.gcRetryDelay
            fail(p, error)
            failing.remove(p)   // a failed GC doesn't stop the next pin being written
        }
    }

    /// Whether a save can write a `beforeRestore` pin for the page now: history is not broken, failing or
    /// read-only. A page with no history yet counts as writable.
    func canPin(_ p: UUID, package: URL, now: Date) -> Bool {
        lock.withLock {
            guard !deleted, !broken.contains(p), !failing.contains(p),
                  let h = try? history(p, package, now: now, create: true) else { return false }
            return !h.readOnly
        }
    }

    // MARK: Read (call off main)

    func records(_ p: UUID, package: URL) -> [VersionRecord] {
        lock.withLock {
            guard !deleted, let h = try? history(p, package, now: Date(), create: false) else { return [] }
            return h.records
        }
    }

    /// Resolves each ref from the page file (live and removed values, via the memo), then from packs.
    /// A pack is always written before the page file that drops its values, so this order needs no save.
    func versionContent(_ p: UUID, id: UUID, package: URL) throws -> VersionContent {
        try lock.withLock {
            guard !deleted, let h = try history(p, package, now: Date(), create: false),
                  let record = h.records.first(where: { $0.id == id }) else { throw HistoryError.versionNotFound }
            defer { h.endOperation() }
            var base: [Ref: CanvasElement] = [:]
            for v in Self.values((try? baseline(p, package)) ?? PageContent(pageID: p)) { base[h.memo.ref(v)] = v }
            var elements: [CanvasElement] = [], missing = 0
            for c in record.chunkRefs {
                guard let refs = h.chunkRefs(c) else { missing += 1; continue }
                for r in refs {
                    if let e = base[r] ?? h.blob(r).flatMap({ try? ElementBlob.decode($0) }) { elements.append(e) } else { missing += 1 }
                }
            }
            if elements.count + missing < record.elementCount { missing = record.elementCount - elements.count }
            return VersionContent(elements: elements, paper: record.paper, missing: missing, links: record.links, shape: record.shape)
        }
    }

    /// GC every page with history now (test seam and maintenance).
    func compact(package: URL, now: Date, calendar: Calendar, trashedAt: [UUID: Date]) {
        lock.withLock {
            guard !deleted else { return }
            let dir = package.appending(path: "history", directoryHint: .isDirectory)
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
                guard let p = UUID(uuidString: name), !broken.contains(p),
                      let h = try? history(p, package, now: now, create: false) else { continue }
                collect(p, h, package, now: now, calendar: calendar, trashedAt: trashedAt[p])
                h.endOperation()
            }
        }
    }
}
