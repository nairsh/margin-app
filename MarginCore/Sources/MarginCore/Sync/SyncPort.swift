import Foundation

// The public side of the sync core, for the CloudKit adapter (`MarginCloud`, ADR-014). It keeps the adapter rules
// (docs/sync.md) on the core side: records are built only from saved documents, and merges are saved before they
// return. No CloudKit here.

/// What a batch of fetched records did (`LibraryStore.applyIncoming`).
public struct IncomingResult: Sendable {
    /// Merged and saved (or, for a purged notebook, consumed).
    public var applied: Set<RecordKey> = []
    /// Not merged now, with the reason: the Notebook record hasn't arrived, a newer schema, a corrupt local page,
    /// an unreadable package. Keep the record and try again later; never drop it.
    public var held: [RecordKey: String] = [:]
    /// Per notebook: pages a merge trashed or changed while trashed. The UI offers "Restore".
    public var trashNotices: [UUID: Set<UUID>] = [:]
    /// Per notebook: pages whose content changed, for the search indexer.
    public var changedPages: [UUID: Set<UUID>] = [:]
    /// Notebooks built here from records alone.
    public var materialized: Set<UUID> = []
    /// Notebooks a purge record removed from this device.
    public var purged: Set<UUID> = []
    /// Purged notebook -> the copy that keeps work its purger never saw (ADR-015).
    public var recovered: [UUID: UUID] = [:]
    /// Library items (folders, tags, smart folders) changed.
    public var libraryChanged = false

    public init() {}

    /// A key held by any part stays held.
    mutating func formUnion(_ o: IncomingResult) {
        applied.formUnion(o.applied)
        held.merge(o.held) { a, _ in a }
        applied.subtract(held.keys)
        for (k, v) in o.trashNotices { trashNotices[k, default: []].formUnion(v) }
        for (k, v) in o.changedPages { changedPages[k, default: []].formUnion(v) }
        materialized.formUnion(o.materialized)
        purged.formUnion(o.purged)
        recovered.merge(o.recovered) { a, _ in a }
        libraryChanged = libraryChanged || o.libraryChanged
    }
}

/// The parts of the purge keep test (ADR-015). A test seam turns parts off to prove each one matters.
enum KeepReason: Hashable, CaseIterable {
    /// Keys of the notebook not yet sent from here.
    case outstanding
    /// An element write (add, move, restyle, text edit, z-order) in a chunk the purger never saw.
    case chunk
    /// A page the purger never saw.
    case unknownPage
    /// A page order, size or paper write the purger never saw (ink on it is `chunk`).
    case pageContent
    /// A title, cover, page size, paper or restore write, or a live recording or card write, the purger never saw.
    case fields
}

extension LibraryStore {
    /// Records for `keys` (adapter rule 1: each notebook is saved first, so whatever is sent is on disk).
    /// A value of nil means the thing is gone here (or its notebook was purged): acknowledge and drop the key.
    /// Keys left out stay pending: keys of a notebook that can't be read right now, library keys while library.json
    /// can't be read, and every key while a repaired file waits for a refetch.
    public func outgoingRecords(for keys: Set<RecordKey>) -> [RecordKey: SyncRecord?] {
        guard !sync.needsRefetch else { return [:] }
        var out: [RecordKey: SyncRecord?] = [:]
        for (id, group) in Dictionary(grouping: keys, by: \.notebookID) {
            guard let id else { out.merge(libraryRecords(for: group)) { a, _ in a }; continue }
            if importing.contains(id) { continue }   // still in staging: stays pending
            // A purged notebook sends only its tombstone; anything else of it is gone.
            if let p = purged[id] {
                for key in group {
                    if key.kind != .purge { out.updateValue(nil, forKey: key) }
                    else if let r = try? RecordCodec.encode(.purge(p), key: key) { out[key] = r }
                }
                continue
            }
            // No tombstone here. With purged.json unreadable there may be one: the key stays pending.
            for key in group where key.kind == .purge && !purgeListUnreadable { out.updateValue(nil, forKey: key) }
            let group = group.filter { $0.kind != .purge }
            guard !group.isEmpty else { continue }
            do {
                let doc = try openNotebook(id, touch: false)
                try doc.save()
                let built = try RecordMapper.records(for: Set(group), notebook: doc.notebook, content: { try doc.content(for: $0) },
                                                     assetURL: { doc.assetURL($0) }, package: doc.packageURL)
                out.merge(built) { a, _ in a }
            } catch StorageError.notebookNotFound(_) where !FileManager.default.fileExists(atPath: Layout.package(rootURL, id).path) {
                for key in group { out.updateValue(nil, forKey: key) }   // gone
            } catch {
                continue   // unreadable right now: stays pending
            }
        }
        return out
    }

    /// Adapter rules 2 and 3 on the core side: decodes, merges, saves, then returns. Every record ends up in exactly
    /// one of `applied` or `held`. Records merge in merge order (purge, notebook, library, page, ink, sidecar, asset),
    /// `sliceSize` at a time with a `Task.yield()` between slices, so a large first sync never blocks the main actor
    /// for long. The result is the same whatever the slice size.
    /// A purge of a notebook that is on this device goes last, after the batch's other records of that notebook have
    /// merged, so the keep test sees them (their sender may be gone by now). If any of them is held, the purge is
    /// held too and waits for them: purging first would consume them unmerged.
    public func applyIncoming(_ records: [SyncRecord], sliceSize: Int = 50) async -> IncomingResult {
        if !records.isEmpty { sync.fetchUnderway = true; try? sync.noteFetchStarted() }
        let outstandingBefore = sync.outstanding   // what this device itself hasn't sent, not what the batch brings
        let isLate = { (r: SyncRecord) in r.key.kind == .purge && r.key.notebookID.map { self.summaries[$0] != nil } == true }
        let late = records.filter(isLate)
        let sorted = records.filter { !isLate($0) }.sorted { a, b in
            a.key.kind.rank != b.key.kind.rank ? a.key.kind.rank < b.key.kind.rank : RecordKey.sortsBefore(a.key, b.key)
        }
        var result = IncomingResult()
        var start = 0
        while start < sorted.count {
            let end = min(start + max(1, sliceSize), sorted.count)
            let slice = Array(sorted[start..<end])
            // Off-main LZFSE decompression + JSON decoding so sync batches don't stall the UI thread.
            let decoded = slice.count < 4 ? Self.decodeRecords(slice)
                : await Task.detached(priority: .userInitiated) { Self.decodeRecords(slice) }.value
            withOneIndexWrite { result.formUnion(applyDecodedSlice(decoded)) }
            start = end
            if start < sorted.count { await Task.yield() }
        }
        for (zone, group) in Dictionary(grouping: late, by: \.key.zone).sorted(by: { $0.key < $1.key }) {
            var r = IncomingResult()
            if result.held.keys.contains(where: { $0.zone == zone }) {
                for p in group { r.held[p.key] = "waiting for this notebook's other records" }
            } else {
                withOneIndexWrite { r = applySlice(group, outstanding: outstandingBefore) }
            }
            result.formUnion(r)
        }
        // A page a later slice brought back is not trashed any more: only pages still not live keep their notice.
        for (id, pages) in result.trashNotices {
            let n = summaries[id] == nil ? nil : openDocs[id]?.doc?.notebook ?? (try? Layout.readNotebook(Layout.package(rootURL, id)))
            let still = n.map { pages.subtracting($0.pages.map(\.id)) } ?? []
            result.trashNotices[id] = still.isEmpty ? nil : still
        }
        // Merged tags: after the library or a notebook that may still point at a merged-away tag.
        if !result.applied.isEmpty, (try? applyTagAliases()) == true { result.libraryChanged = true }
        return result
    }

    /// True when records of `zone` can be merged here now (the library, a notebook on this device or a purged one),
    /// so the adapter retries records it parked for that zone.
    public func isResolvable(zone: String) -> Bool {
        guard let id = RecordKey(zone: zone, kind: .notebook, name: "").notebookID else { return zone == RecordKey.libraryZone }
        return summaries[id] != nil || purged[id] != nil
    }

    private typealias DecodedRecord = (key: RecordKey, result: Result<RecordValue, Error>)

    private nonisolated static func decodeRecords(_ records: [SyncRecord]) -> [DecodedRecord] {
        records.map { r in (r.key, Result { try RecordCodec.decode(r) }) }
    }

    /// One slice, in merge order, grouped by zone. `outstanding`: the keys the keep test counts as unsent here.
    func applySlice(_ records: [SyncRecord], outstanding: Set<RecordKey>? = nil) -> IncomingResult {
        applyDecodedSlice(Self.decodeRecords(records), outstanding: outstanding)
    }

    private func applyDecodedSlice(_ decoded: [DecodedRecord], outstanding: Set<RecordKey>? = nil) -> IncomingResult {
        var result = IncomingResult()
        var zones: [String] = [], groups: [String: [DecodedRecord]] = [:]
        for item in decoded {
            if groups[item.key.zone] == nil { zones.append(item.key.zone) }
            groups[item.key.zone, default: []].append(item)
        }
        for zone in zones {
            var values: [(key: RecordKey, value: RecordValue)] = []
            for item in groups[zone]! {
                switch item.result {
                case .success(let v): values.append((item.key, v))
                case .failure(let error): result.held[item.key] = "\(error)"
                }
            }
            guard !values.isEmpty else { continue }
            guard let id = values[0].key.notebookID else {
                if zone == RecordKey.libraryZone { applyLibrary(values, &result) }
                else { for v in values { result.held[v.key] = "unknown zone" } }
                continue
            }
            let keys = Set(values.map(\.key))
            let purges = values.compactMap { v -> PurgeState? in if case .purge(let s) = v.value { s } else { nil } }
            if let first = purges.first {
                do {
                    try receivePurge(purges.dropFirst().reduce(first) { $0.joined($1) }, outstanding: outstanding ?? sync.outstanding, &result)
                    consumePurged(keys, &result)
                } catch {
                    for key in keys { result.held[key] = "\(error)" }
                }
            } else if purged[id] != nil {
                consumePurged(keys, &result)
            } else if summaries[id] != nil {
                do {
                    let doc = try openNotebook(id, touch: false)
                    let merged = try SyncMerge.apply(values.map(\.value), to: doc, tracker: sync)
                    doc.noteSyncPagesChanged(merged.changedPages)
                    try doc.save()
                    note(id, keys, merged, &result)
                } catch {
                    for key in keys { result.held[key] = "\(error)" }
                }
            } else if FileManager.default.fileExists(atPath: Layout.package(rootURL, id).path) {
                for key in keys { result.held[key] = "the notebook here can't be read" }
            } else if purgeListUnreadable {
                // It may be a purged notebook: building it would bring it back.
                for key in keys { result.held[key] = "the list of deleted notebooks can't be read" }
            } else if values.contains(where: { $0.key.kind == .notebook }) {
                do { try materialize(id, values, &result) } catch { for key in keys { result.held[key] = "\(error)" } }
            } else {
                for key in keys { result.held[key] = "waiting for the notebook record" }
            }
        }
        return result
    }

    private func note(_ id: UUID, _ keys: Set<RecordKey>,
                      _ merged: (changedPages: Set<UUID>, failed: [RecordKey: Error], trashNotices: Set<UUID>),
                      _ result: inout IncomingResult) {
        for key in keys {
            if let e = merged.failed[key] { result.held[key] = "\(e)" } else { result.applied.insert(key) }
        }
        if !merged.trashNotices.isEmpty { result.trashNotices[id, default: []].formUnion(merged.trashNotices) }
        if !merged.changedPages.isEmpty { result.changedPages[id, default: []].formUnion(merged.changedPages) }
    }

    /// Builds a notebook that isn't on this device from its records alone (ADR-015). Everything is staged in
    /// `Notebooks/.incoming-<id>` and moved into place with one rename, so a crash leaves either nothing (the staging
    /// folder is removed on the next load) or the whole notebook. The records are held on any failure.
    private func materialize(_ id: UUID, _ values: [(key: RecordKey, value: RecordValue)], _ result: inout IncomingResult) throws {
        let states = values.compactMap { v -> NotebookState? in if case .notebook(let s) = v.value, s.id == id { s } else { nil } }
        guard let first = states.first else { throw SyncError.badRecord(id.uuidString) }
        let s = states.dropFirst().reduce(first) { $0.joined($1) }
        let staging = Layout.staging(rootURL, ".incoming-", id)
        try? FileManager.default.removeItem(at: staging)
        var doc: NotebookDocument?
        defer { doc?.markDeleted() }   // it points at the staging folder: never let it write again
        do {
            try Layout.createPackage(staging)
            var n = Notebook(id: id, title: s.title, createdAt: s.createdAt)
            n.sync = NotebookSyncMeta(stamps: [:], trashedAt: nil, folders: [:], tags: [:], pages: [:], trashedPages: [])
            n.put(s)
            #if DEBUG
            try materializeFault?("staged")
            #endif
            let staged = try stagedDocument(n, in: staging)
            doc = staged
            let merged = try SyncMerge.apply(values.map(\.value), to: staged, tracker: sync)
            try staged.save()
            #if DEBUG
            try materializeFault?("merged")
            try materializeFault?("beforeMove")
            #endif
            try place(staged)
            note(id, Set(values.map(\.key)), merged, &result)
            result.materialized.insert(id)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    /// Every key here, live or trashed, every library item and every purge tombstone: for a first upload, a signed-in
    /// account, a purged zone, or a lost pending.json (`SyncTracker.needsFullResend`).
    /// ponytail: opens and reads every page of every notebook; fine for a rare full resend, batch it per notebook
    /// if libraries get large.
    public func allSyncKeys() -> Set<RecordKey> {
        var keys = libraryKeys()
        for summary in notebooks + trashedNotebooks {
            guard let doc = try? openNotebook(summary.id, touch: false) else { continue }
            keys.formUnion(RecordMapper.allKeys(notebook: doc.notebook, content: { try doc.content(for: $0) }, package: doc.packageURL))
        }
        for id in purged.keys { keys.insert(.purge(id)) }
        return keys
    }

    // MARK: Purge (ADR-015)

    private var purgedURL: URL { rootURL.appending(path: ".sync/purged.json") }

    /// nil when the file is there but can't be read or decoded (not the same as no file: see `purgeListUnreadable`).
    func readPurged() -> [UUID: PurgeState]? {
        do {
            guard let data = try Layout.readIfExists(purgedURL) else { return [:] }
            let list = try JSONDecoder().decode([PurgeState].self, from: data)
            return Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { $0.joined($1) })
        } catch {
            return nil
        }
    }

    /// Writes the list, then takes it over.
    func writePurged(_ all: [UUID: PurgeState]) throws {
        // Writing now would replace every tombstone in the file we can't read.
        guard !purgeListUnreadable else { throw StorageError.corruptFile(purgedURL) }
        try FileManager.default.createDirectory(at: purgedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try sortedJSON(all.values.sorted { UUID.precedes($0.id, $1.id) }).write(to: purgedURL, options: .atomic)
        purged = all
    }

    private func notePurged(_ state: PurgeState) throws {
        var all = purged
        all[state.id] = state
        try writePurged(all)
    }

    /// Keeps the notebook's work in a copy under a new id.
    private func recoveredCopy(of doc: NotebookDocument) throws -> UUID {
        try duplicateNotebook(doc.notebook.id, title: doc.notebook.title + RecoveryNotice.titleSuffix, recovering: true).id
    }

    /// Deletes the notebook forever, on every device. The id is final: a tombstone (purge record) is sent, the
    /// server's records of it are deleted, and a device that holds work this one never saw keeps it in a recovered
    /// copy under a new id. An open document for it stops saving.
    public func purgeNotebook(_ id: UUID) throws {
        if purged[id] != nil { removePackage(id); return }
        guard let doc = try? openNotebook(id, touch: false) else {
            // Unreadable or half-made (a failed import): nothing to describe, so other devices keep whatever they have.
            try finishPurge(PurgeState(id: id, purgedAt: .now, s: sync.tick(), seen: [:]), doc: nil, resend: true)
            return
        }
        var seen: [String: [Stamp]] = [:]
        for (key, stamps) in recordStamps(doc).records {
            seen[PurgeState.seenKey(key)] = PurgeState.perReplica(stamps.map(\.stamp))
            for s in stamps { sync.observe(s.stamp) }
        }
        try finishPurge(PurgeState(id: id, purgedAt: .now, s: sync.tick(), seen: seen), doc: doc, resend: true)
    }

    /// Every stamp of every record of the notebook (as saved or unsaved here), each marked when it is work the keep
    /// test protects. Only stamps that travel inside their own record are listed: page `content` is raised only by
    /// local writes and Page record joins, never by an ink merge, so it belongs to the Page record.
    /// Work stamps are registers a later write replaces, not max-joins: `content` would read as unseen whenever the
    /// purger drew on the page after another device did (its own stamp replaces the other one), so element writes are
    /// checked per chunk instead.
    /// - notebook: every field and membership stamp; work = title, cover, page size, paper, and the trash stamp of a
    ///   live notebook (its last restore: a purger that never saw it must not undo it).
    /// - page: every register; work = order, size and paper.
    /// - ink chunk: every element register; work = position, z, style and text (an erase alone is not work).
    /// - recording, card: every register; work = all of them while the item is live.
    /// `unreadablePages`: pages whose content can't be read, so their chunks aren't listed.
    /// `unreadableSidecars`: audio.json or study.json can't be read, so its items aren't listed.
    private func recordStamps(_ doc: NotebookDocument)
        -> (records: [RecordKey: [(stamp: Stamp, work: Bool)]], unreadablePages: Bool, unreadableSidecars: Bool) {
        let n = doc.notebook, id = n.id
        guard let ns = n.sync else { return ([:], false, false) }
        var out: [RecordKey: [(stamp: Stamp, work: Bool)]] = [:], unreadable = false
        let reviving = Set(NotebookSyncMeta.revivingFields + (n.deletedAt == nil ? ["trash"] : []))
        out[.notebook(id)] = ns.stamps.map { ($0.value, reviving.contains($0.key)) }
            + (ns.folders.values.map(\.s) + ns.tags.values.map(\.s)).map { ($0, false) }
        for (pageID, m) in ns.pages {
            out[.page(id, pageID)] = [(m.os, true), (m.sizeS, true), (m.paperS, true)]
                + ([m.content, m.trs, m.bookmarkS] + m.tags.values.map(\.s) + m.links.values.map(\.s)).map { ($0, false) }
            // On a purger, an unreadable page lists no chunks, so a receiver's chunks there all count as unseen.
            guard let content = try? doc.loadContent(pageID, allowUnlisted: true) else { unreadable = true; continue }
            for (_, e) in content.sync?.meta ?? [:] {
                out[.inkChunk(id, page: pageID, chunk: e.chunk), default: []]
                    += [(e.zs, true), (e.gs, true), (e.ss, true), (e.ts, true), (e.rs, false)]
            }
        }
        var badSidecar = false
        func add<Item: SidecarItem>(_: Item.Type) {
            do {
                let items: [Item] = try Sidecar.read(doc.packageURL)
                for item in items { out[item.key(in: id)] = item.stamps.values.map { ($0, item.deletedAt == nil) } }
            } catch { badSidecar = true }
        }
        add(RecordingState.self)
        add(CardState.self)
        return (out, unreadable, badSidecar)
    }

    /// Which parts of the keep test fire for this notebook against a purge (empty: nothing here the purger missed).
    /// A work stamp is unseen when it is newer than the purger's newest stamp from the same replica in the same
    /// record, so a purger's own later writes, or a clock running ahead, never hide another device's work.
    func keepReasons(_ doc: NotebookDocument, _ p: PurgeState, outstanding: Set<RecordKey>? = nil) -> Set<KeepReason> {
        var r: Set<KeepReason> = []
        let zone = RecordKey.zone(doc.notebook.id)
        if (outstanding ?? sync.outstanding).contains(where: { $0.zone == zone && $0.kind != .purge }) { r.insert(.outstanding) }
        let here = recordStamps(doc)
        if here.unreadablePages { r.insert(.chunk) }   // its chunks can't be compared: keep
        // Its items can't be compared either: keep. The copy then fails to read the file, so the purge is held.
        if here.unreadableSidecars { r.insert(.fields) }
        for (key, stamps) in here.records {
            let k = PurgeState.seenKey(key)
            if key.kind == .page && p.seen[k] == nil { r.insert(.unknownPage); continue }
            guard stamps.contains(where: { $0.work && p.unseen($0.stamp, in: k) }) else { continue }
            switch key.kind {
            case .page: r.insert(.pageContent)
            case .inkChunk: r.insert(.chunk)
            default: r.insert(.fields)
            }
        }
        #if DEBUG
        r.subtract(keepTestOff)
        #endif
        return r
    }

    /// A fetched purge record: joins the tombstone; a notebook here is copied first when it holds unseen work, then
    /// removed. A notebook that can't be read is held, never deleted.
    private func receivePurge(_ incoming: PurgeState, outstanding: Set<RecordKey>, _ result: inout IncomingResult) throws {
        let id = incoming.id
        let joined = purged[id].map { $0.joined(incoming) } ?? incoming
        if summaries[id] != nil || FileManager.default.fileExists(atPath: Layout.package(rootURL, id).path) {
            guard !purgeListUnreadable else { throw StorageError.corruptFile(purgedURL) }
            let doc = try openNotebook(id, touch: false)
            if !keepReasons(doc, joined, outstanding: outstanding).isEmpty {
                let copy = try recoveredCopy(of: doc)
                result.recovered[id] = copy
                recoveredCopies[id] = copy
            }
            try finishPurge(joined, doc: doc, resend: joined != incoming)
            result.purged.insert(id)
        } else if joined != purged[id] {
            try notePurged(joined)
            if joined != incoming { sync.markPending([.purge(id)]); try sync.persist() }
        }
    }

    /// A stale device's notebook that is gone from the server, written there before the last synced point: its purge
    /// was collected (ADR-024). Purged here like a fetched purge whose purger saw every stamp up to `c`, so work written
    /// after it (or still outstanding) is kept in a recovered copy. No purge record is sent: the server has none.
    func purgeCollected(_ doc: NotebookDocument, synced c: Stamp) throws -> UUID? {
        var seen: [String: [Stamp]] = [:]
        for (key, stamps) in recordStamps(doc).records {
            seen[PurgeState.seenKey(key)] = PurgeState.perReplica(stamps.map(\.stamp).filter { $0 <= c })
        }
        let id = doc.notebook.id
        let p = PurgeState(id: id, purgedAt: Date(timeIntervalSince1970: Double(sync.clock.now()) / 1000), s: sync.tick(), seen: seen)
        let copy = keepReasons(doc, p).isEmpty ? nil : try recoveredCopy(of: doc)
        try finishPurge(p, doc: doc, resend: false)
        return copy
    }

    /// Records of a purged notebook: consumed, and deleted from the server (no device keeps them now).
    private func consumePurged(_ keys: Set<RecordKey>, _ result: inout IncomingResult) {
        let others = keys.filter { $0.kind != .purge }
        if !others.isEmpty {
            sync.markDeletes(others)
            guard (try? sync.persist()) != nil else { for key in keys { result.held[key] = "can't save the deletes" }; return }
        }
        result.applied.formUnion(keys)
    }

    /// purged.json first (from then on the id is final, even through a crash), then the outbox (deletes, the
    /// tombstone), then the package.
    private func finishPurge(_ state: PurgeState, doc: NotebookDocument?, resend: Bool) throws {
        let id = state.id, zone = RecordKey.zone(id)
        var keys = sync.outstanding.filter { $0.zone == zone && $0.kind != .purge }
        if let doc {
            keys.formUnion(RecordMapper.allKeys(notebook: doc.notebook, content: { try doc.loadContent($0, allowUnlisted: true) },
                                                package: doc.packageURL))
        }
        try notePurged(state)
        sync.dropOutstanding(zone: zone)
        sync.markDeletes(keys)
        if resend { sync.markPending([.purge(id)]) }
        try sync.persist()
        removePackage(id)
    }

    private func removePackage(_ id: UUID) {
        let package = Layout.package(rootURL, id)
        // First: it waits for a save that is running, which could otherwise put files back while the folder goes.
        openDocs.removeValue(forKey: id)?.doc?.markDeleted()
        if FileManager.default.fileExists(atPath: package.path) { try? FileManager.default.removeItem(at: package) }
        unsavedDocs[id] = nil
        didRemoveSummary(id)
    }

    /// A crash between purged.json and removing the package: finish the purge from what is on disk.
    func finishInterruptedPurges(_ packageIDs: Set<UUID>) {
        for id in packageIDs where purged[id] != nil {
            let package = Layout.package(rootURL, id)
            if let n = try? Layout.readNotebook(package) {
                sync.markDeletes(RecordMapper.allKeys(notebook: n, content: {
                    try NotebookDocument.readContent(at: Layout.pageFile(package, $0), pageID: $0)
                }, package: package))
            }
            sync.dropOutstanding(zone: RecordKey.zone(id))
            sync.markPending([.purge(id)])
            guard (try? sync.persist()) != nil else { continue }
            removePackage(id)
        }
    }
}
