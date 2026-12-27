import Foundation

// Tombstone GC (ADR-024, docs/sync.md "Tombstone GC"). A delete older than the horizon that nothing here still has to
// send is dropped, and its server records are deleted. Page values leave page files only through the document's save,
// so `NotebookWriter.write` packs whatever a history version still needs (ADR-009).
//
// A device that hasn't completed a fetch within the horizon may hold things others already collected. It refetches
// everything, then `pruneAfterFullRefetch` drops what the server no longer has, unless it was written after the
// device's last synced point (`SyncTracker.FetchMark.synced`), so it never resurrects a collected delete and never
// loses its own unsent work.

public enum SyncGC {
    /// How long a delete is kept. Every device that completes a fetch within this long has seen it.
    public static let horizon: TimeInterval = 90 * 86_400
    static var horizonMillis: UInt64 { UInt64(horizon * 1000) }
    /// Rule (a) refuses to bring a delete back under its id this long before the horizon, so a device whose clock
    /// runs up to two weeks behind the collector's still refuses first.
    static let skewMarginMillis: UInt64 = 14 * 86_400_000
}

/// What one GC pass removed (tests and diagnostics).
public struct GCReport: Equatable, Sendable {
    public var libraryItems = 0, purges = 0, pages = 0, chunks = 0
    /// Every element, page and library item id dropped.
    public var ids: Set<UUID> = []
    /// Stale prune: those of `ids` dropped because their work stays under new ids (rule (b)), not as collected.
    public var copied: Set<UUID> = []
    /// Notebook the server no longer has -> the copy that keeps work written here after the last synced point.
    public var recovered: [UUID: UUID] = [:]
    /// Stale prune: the server lacked data it had, so nothing was dropped and everything is sent again.
    public var serverLost = false
    public var isEmpty: Bool { libraryItems + purges + pages + chunks == 0 }

    fileprivate mutating func dropped(_ items: Set<RecordKey>) {
        libraryItems = items.count
        ids.formUnion(items.compactMap { UUID(uuidString: $0.name) })
    }
}

extension LibraryStore {
    /// Collects tombstones whose records are not pending or in flight here, once two things hold: every stamp on them
    /// is older than `SyncGC.horizon`, and a GC pass here found them dead that long ago (`SyncTracker.deadSince`: a
    /// tombstone uploaded late, or stamped by a clock running behind, still gets a full horizon from when this device
    /// had it). Queues their server deletes. Not while stale (refetch first) or while purged.json can't be read. Run
    /// it after a complete fetch, at most daily.
    /// With GC off (`SyncTracker.gcEnabled`) it only starts and keeps dead-since clocks: nothing is collected.
    /// ponytail: reads every page file of every notebook; keep it daily, or track pages with tombstones if it shows up.
    @discardableResult
    public func collectTombstones() throws -> GCReport {
        var report = GCReport()
        guard !sync.isStale, !purgeListUnreadable else { return report }
        let now = sync.clock.now()
        guard now > SyncGC.horizonMillis else { return report }
        let cutoff = now - SyncGC.horizonMillis, busy = sync.outstanding
        func old(_ s: Stamp) -> Bool { s.millis < cutoff }
        // Dead with nothing to send: starts (or keeps) its clock; collectable once that and its stamps are old. A key
        // this pass doesn't find dead (live again, busy, collected, or not read this time) starts over next time.
        let since = sync.deadSince, on = sync.gcEnabled
        var dead: [RecordKey: UInt64] = [:]
        func ripe(_ k: RecordKey, _ stampsOld: Bool) -> Bool {
            let at = since[k] ?? now
            dead[k] = at
            return on && stampsOld && at < cutoff
        }
        defer { try? sync.setDeadSince(dead) }

        // Library items: whole items, once their delete and every other field are old.
        let items = try dropLibraryItems { key, item, stamps in
            item.deletedAt != nil && !busy.contains(key) && ripe(key, stamps.values.allSatisfy(old))
        }
        if !items.isEmpty {
            sync.markDeletes(items)
            report.dropped(items)
        }

        // Purge tombstones, with their own record.
        let gone = purged.values.sorted { UUID.precedes($0.id, $1.id) }
            .filter { !busy.contains(.purge($0.id)) && ripe(.purge($0.id), old($0.s)) }.map(\.id)
        if !gone.isEmpty {
            var all = purged
            for id in gone { all[id] = nil }
            try writePurged(all)
            sync.markDeletes(gone.map(RecordKey.purge), purges: true)
            report.purges = gone.count; report.ids.formUnion(gone)
        }

        // Pages and whole dead ink chunks, notebook by notebook (trashed notebooks too), and the audio of recordings
        // deleted on other devices.
        for id in summaries.keys.sorted(by: UUID.precedes) {
            _ = try? sweepRecordingAudio(id)
            guard let doc = try? openNotebook(id, touch: false) else { continue }
            // Reads every page once more; with GC off nothing is collected, so nothing is compared.
            let before = on ? gcKeys(doc) : []
            let r = try doc.collectTombstones(old: old, ripe: ripe, busy: busy, serverDead: sync.serverDead)
            guard !r.isEmpty else { continue }
            try doc.save()
            let dropped = before.subtracting(gcKeys(doc))
            sync.markDeletes(dropped)
            sync.closeChunks(dropped)
            for k in dropped { dead[k] = nil }
            report.pages += r.pages; report.chunks += r.chunks; report.ids.formUnion(r.ids); report.copied.formUnion(r.copied)
        }
        for k in sync.pendingDeletes { dead[k] = nil }   // collected above
        try sync.persist()
        return report
    }

    /// Every record key of a notebook, reading pages without caching them.
    private func gcKeys(_ doc: NotebookDocument) -> Set<RecordKey> {
        RecordMapper.allKeys(notebook: doc.notebook, content: { try doc.peekContent($0) }, package: doc.packageURL)
    }

    /// For a stale device (`SyncTracker.isStale`), after a refetch of every record on the server that ended with no
    /// error (`serverKeys`: the keys of all of them) and merged them: drops what the server no longer has (another
    /// device collected it) and forgets those keys' unsent changes. Work here the server never saw survives under new
    /// ids (rule (b)): a live page as a copy in its place, live elements in a lost ink chunk as copies, so nothing
    /// collected comes back under its own id. A notebook the server no longer has goes through the purge keep test,
    /// so work never seen elsewhere is kept in a recovered copy.
    /// A server with no notebook at all, when this device knows one was there, lost its data (an iCloud reset, an
    /// empty zone): nothing is dropped, and everything is sent again. Call `noteCompleteFetch` after it.
    /// With GC off it does nothing: no device collects, so nothing the server lacks was collected.
    @discardableResult
    public func pruneAfterFullRefetch(serverKeys: Set<RecordKey>) throws -> GCReport {
        var report = GCReport()
        guard sync.gcEnabled, !purgeListUnreadable else { return report }
        let c = sync.fetchMark?.synced ?? .zero, busy = sync.outstanding
        /// Written at or before the synced point, so the server had it. `.zero` (never synced, or never written) never is.
        func sent(_ s: Stamp) -> Bool { c > .zero && s > .zero && s <= c }
        func gone(_ k: RecordKey) -> Bool { !serverKeys.contains(k) }

        // ponytail: every notebook purged everywhere and collected looks the same; that errs toward sending them again.
        // An empty server, while a library item here was sent, is the same (an app with folders and no notebooks).
        let libraryWasSent = librarySync.contains(where: sent)
        if !serverKeys.contains(where: { $0.kind == .notebook }), (serverKeys.isEmpty && libraryWasSent) || summaries.keys.contains(where: { id in
            purged[id] == nil && (try? openNotebook(id, touch: false))?.notebook.sync?.stamps.values.contains(where: sent) == true
        }) {
            sync.markPending(allSyncKeys())
            try sync.persist()
            report.serverLost = true
            return report
        }

        // Nothing to send, or our delete reached the server: dropped there, so collected.
        let items = try dropLibraryItems { key, _, stamps in
            gone(key) && (!busy.contains(key) || stamps["deleted"].map(sent) == true)
        }
        if !items.isEmpty {
            sync.forget(items)
            report.dropped(items)
        }

        for id in summaries.keys.sorted(by: UUID.precedes) where purged[id] == nil && gone(.purge(id)) {
            guard let doc = try? openNotebook(id, touch: false), let ns = doc.notebook.sync else { continue }
            if gone(.notebook(id)) {
                // Written before the synced point: the server had it, so its purge was collected. Otherwise it is new here.
                guard ns.stamps.values.contains(where: sent) else { continue }
                if let copy = try purgeCollected(doc, synced: c) { report.recovered[id] = copy }
                report.purges += 1
                continue
            }
            let before = gcKeys(doc)
            let r = try doc.prune(gone: gone, busy: busy, serverDead: sync.serverDead, synced: c)
            guard !r.isEmpty else { continue }
            try doc.save()
            let dropped = before.subtracting(gcKeys(doc))
            sync.closeChunks(dropped)
            sync.markDeletes(dropped.filter { !gone($0) })   // collected here (`revivedPastHorizon`)
            report.pages += r.pages; report.chunks += r.chunks; report.ids.formUnion(r.ids); report.copied.formUnion(r.copied)
        }
        try sync.persist()
        return report
    }
}

extension NotebookDocument {
    /// The cached page, or the file read without caching it.
    func peekContent(_ id: PageInfo.ID) throws -> PageContent {
        try cachedContent(id) ?? Self.readContent(at: Layout.pageFile(packageURL, id), pageID: id)
    }

    /// Drops collectable trashed pages and whole dead ink chunks (every element removed, the chunk not outstanding,
    /// and `ripe`: every stamp old and dead here long enough). Unsaved: the caller saves.
    /// ponytail: a chunk with any live element keeps all its tombstones (at most ~256 KiB of them a chunk), so a
    /// stale device can only meet whole missing chunks, never a chunk missing some of its elements.
    func collectTombstones(old: (Stamp) -> Bool, ripe: (RecordKey, _ stampsOld: Bool) -> Bool, busy: Set<RecordKey>,
                           serverDead: Set<RecordKey>) throws -> GCReport {
        var report = GCReport()
        guard let ns = notebook.sync else { return report }
        let nb = notebook.id, zone = RecordKey.zone(nb)
        var busyPages: Set<UUID> = [], busyChunks: Set<String> = []
        for k in busy where k.zone == zone {
            if k.kind == .page, let p = UUID(uuidString: k.name) { busyPages.insert(p) }
            if k.kind == .inkChunk, let parts = k.chunkParts { busyPages.insert(parts.page); busyChunks.insert(k.name) }
        }
        var pages: Set<UUID> = []
        for (id, m) in ns.pages {
            guard let content = try? peekContent(id), let meta = Self.gcMeta(content) else { continue }   // unreadable: keep
            if !m.isLive, !busyPages.contains(id),
               ripe(.page(nb, id), old(m.maxStamp) && meta.values.allSatisfy({ old($0.maxStamp) })) {
                pages.insert(id)
                report.ids.insert(id)
                report.ids.formUnion(meta.keys)
                continue
            }
            let live = Set(content.elements.map(\.id))
            let dead = Dictionary(grouping: meta, by: \.value.chunk).filter { chunk, items in
                !busyChunks.contains("\(id.uuidString).\(chunk)") && items.allSatisfy { !live.contains($0.key) }
                    && ripe(.inkChunk(nb, page: id, chunk: chunk), items.allSatisfy { old($0.value.maxStamp) })
            }
            guard !dead.isEmpty else { continue }
            let ids = Set(dead.values.flatMap { $0.map(\.key) })
            try syncDropElements(ids, on: id)
            report.chunks += dead.count
            report.ids.formUnion(ids)
        }
        let revived = try revivedPastHorizon(busy: busy, serverDead: serverDead, into: &report)
        pages.formUnion(revived)
        try keepUnderNewIDs(pages: pages, keeping: revived)
        report.pages = pages.count
        return report
    }

    /// Live pages kept live only by content this device hasn't sent, whose trash is past the horizon (rule (a)):
    /// another device may collect them any time, so sending that content would bring them back under their ids. The
    /// caller collects them here too, after their work moves to copies (convergence seed 8: a stale device refetched
    /// just before the collector dropped the page, then sent its old content).
    /// Only this device's: its content raise is unsent (the page record outstanding), and the last word from the server
    /// was that its copy is dead (`SyncTracker.serverDead`). A page the server has live is collected by no device, and
    /// dropping it here would only bring it back with the next edit elsewhere (convergence seeds 3, 6, 9). Local state
    /// can't tell: another device's sent revive may sit in a chunk this device has since edited too.
    func revivedPastHorizon(busy: Set<RecordKey>, serverDead: Set<RecordKey>, skipping: Set<UUID> = [],
                            into report: inout GCReport) throws -> Set<UUID> {
        guard let ns = notebook.sync else { return [] }
        let nb = notebook.id
        var out: Set<UUID> = []
        for p in notebook.pages.map(\.id) where busy.contains(.page(nb, p)) && serverDead.contains(.page(nb, p)) && !skipping.contains(p) {
            guard let m = ns.pages[p], m.trashedAt != nil, m.content > m.trs, isPastHorizon(m.trs) else { continue }
            let content = try peekContent(p), meta = content.sync?.meta ?? [:]
            out.insert(p)
            report.ids.insert(p); report.ids.formUnion(meta.keys)
            report.copied.insert(p); report.copied.formUnion(content.elements.map(\.id))
        }
        return out
    }

    /// Stale-device prune of one notebook the server still has. A page or ink chunk the server no longer has was
    /// collected by another device, so it is dropped, unless it holds work here not yet sent (something to send, and
    /// its liveness, a page's trash or content or an element's removed register or text edit, written after the
    /// synced point `c`). That work stays live: under its own id when it was created after `c` (new here, so no
    /// device knows the id), else under new ids (rule (b)), a page as a copy in its place, an element where it was.
    /// With no synced point (`.zero`) nothing here can tell new from collected, so that work is copied.
    /// Unsaved: the caller saves.
    /// ponytail: created after `c`, sent, and collected elsewhere before `c` moved past it (every complete fetch here
    /// had something outstanding) comes back under its id; per-key "the server had it" state would close that.
    func prune(gone: (RecordKey) -> Bool, busy: Set<RecordKey>, serverDead: Set<RecordKey>, synced c: Stamp) throws -> GCReport {
        var report = GCReport()
        guard let ns = notebook.sync else { return report }
        func sent(_ s: Stamp) -> Bool { c > .zero && s > .zero && s <= c }
        func new(_ first: Stamp) -> Bool { c > .zero && first > c }
        let id = notebook.id, live = Set(notebook.pages.map(\.id))
        var pages: Set<UUID> = [], copyPages: Set<UUID> = [], copyElements: [UUID: Set<UUID>] = [:]
        for (pageID, m) in ns.pages {
            guard let content = try? peekContent(pageID), let meta = Self.gcMeta(content) else { continue }
            let page = RecordKey.page(id, pageID)
            let idle = !busy.contains(page) && !busy.contains { $0.kind == .inkChunk && $0.chunkParts?.page == pageID && $0.zone == page.zone }
            let unsent = !idle && !sent(max(m.trs, m.content)) && live.contains(pageID)
            if gone(page), !unsent || !new(min(m.os, m.sizeS, m.paperS, m.trs, m.content)) {
                if unsent { copyPages.insert(pageID) }
                pages.insert(pageID)
                report.ids.insert(pageID)
                report.ids.formUnion(meta.keys)
                continue
            }
            let isText = Set((content.elements + (content.sync?.removed ?? [])).filter(\.isText).map(\.id))
            let liveElements = Set(content.elements.map(\.id))
            var ids: Set<UUID> = [], chunks: Set<String> = []
            for (eid, e) in meta {
                let key = RecordKey.inkChunk(id, page: pageID, chunk: e.chunk)
                guard gone(key) else { continue }
                let written = isText.contains(eid) ? max(e.rs, e.gs, e.ss, e.ts) : e.rs
                let unsent = busy.contains(key) && !sent(written) && liveElements.contains(eid)
                if unsent && new(min(e.gs, e.ss, e.ts, e.rs)) { continue }
                if unsent && live.contains(pageID) { copyElements[pageID, default: []].insert(eid) }
                ids.insert(eid); chunks.insert(e.chunk)
            }
            guard !ids.isEmpty else { continue }
            report.chunks += chunks.count
            report.ids.formUnion(ids)
            if copyElements[pageID] == nil { try syncDropElements(ids, on: pageID) }
            else { try keepUnderNewIDs(ids, keeping: copyElements[pageID]!, on: pageID) }
        }
        report.copied = copyPages.union(copyElements.values.joined())
        for p in copyPages { report.copied.formUnion(try content(for: p).elements.map(\.id)) }
        let revived = try revivedPastHorizon(busy: busy, serverDead: serverDead, skipping: pages, into: &report)
        pages.formUnion(revived); copyPages.formUnion(revived)
        try keepUnderNewIDs(pages: pages, keeping: copyPages)
        report.pages = pages.count
        return report
    }

    /// Drops `ids` from a page as sync data, then adds copies of `keeping` (some of them, live) under new ids where
    /// they were, stamped and sent like an edit, with no undo entry.
    private func keepUnderNewIDs(_ ids: Set<UUID>, keeping: Set<UUID>, on page: UUID) throws {
        // Inserted in order, each copy's slot counts the elements before it that stay or are copied too.
        let kept = try content(for: page).elements.filter { !ids.contains($0.id) || keeping.contains($0.id) }
            .enumerated().filter { keeping.contains($0.element.id) }
        try syncDropElements(ids, on: page)
        try syncEdit(.elements(page, ElementDiff(removed: [], inserted: kept.map { .init(index: $0.offset, element: $0.element.withNewID()) })))
    }

    /// Drops `pages` (live or trashed), then inserts copies of `keeping` (some of them, live) where they were: new
    /// page, element and link ids, stamped and sent like an edit, with no undo entry.
    private func keepUnderNewIDs(pages: Set<UUID>, keeping: Set<UUID>) throws {
        // Inserted in order, each copy's slot counts the pages before it that stay or are copied too.
        let order = notebook.pages.filter { !pages.contains($0.id) || keeping.contains($0.id) }
        let copies = try order.enumerated().filter { keeping.contains($0.element.id) }.map { i, info in
            let copy = Self.copyInfo(info)
            return Change.insertPage(copy, at: i, content: PageContent(pageID: copy.id, elements: try content(for: info.id).elements.map { $0.withNewID() }))
        }
        syncDropPages(pages)
        if !copies.isEmpty { try syncEdit(.batch(copies)) }
    }

    /// A page's element meta for GC. No file reads as empty; a v1 file not migrated yet (no meta) is left alone.
    static func gcMeta(_ c: PageContent) -> [UUID: ElementMeta]? { c.sync?.meta ?? (c.elements.isEmpty ? [:] : nil) }

    /// Drops elements (live or removed) and their meta from a page as sync data: no stamps, no undo entry.
    func syncDropElements(_ ids: Set<UUID>, on page: PageInfo.ID) throws {
        _ = try loadContent(page, allowUnlisted: true)
        syncUpdateContent(page) { c in
            c.elements.removeAll { ids.contains($0.id) }
            c.sync?.removed.removeAll { ids.contains($0.id) }
            for id in ids { c.sync?.meta[id] = nil }
        }
    }

    /// Drops pages (live or trashed) from the notebook and their files at the next save.
    func syncDropPages(_ ids: Set<PageInfo.ID>) {
        guard !ids.isEmpty, var ns = notebook.sync else { return }
        var n = notebook
        n.setPagesForSync(n.pages.filter { !ids.contains($0.id) })
        ns.trashedPages.removeAll { ids.contains($0.id) }
        for id in ids { ns.pages[id] = nil }
        n.sync = ns
        syncSetNotebook(n)
        syncForgetPages(ids)
    }
}
