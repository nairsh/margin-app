import Foundation

/// Applies fetched record values to an open document. Joins are idempotent, so duplicate or stale
/// deliveries change nothing (no dirty flag). Undo is kept: its entries check what they find (ADR-017).
@MainActor enum SyncMerge {
    /// Notebook and Page values first, then ink chunks, then assets. Returns the pages whose content changed
    /// (for `SearchIndexer`) and, per record, failures such as a corrupt local page: that record must not be
    /// acknowledged, and the page file is not written. Folder and tag values belong to the library, not a
    /// notebook: they are ignored here (library merge is cut from milestone M4).
    /// `trashNotices`: pages this merge trashed, trashed pages that just got ink from elsewhere, and pages first
    /// seen here already trashed while holding ink (whichever batch brought the ink). The UI or
    /// adapter shows "Page 4 was deleted on your iPad. Restore". Not persisted; the ink is safe either way.
    /// Adapter rule: `save()` must finish before the fetch callback returns.
    static func apply(_ values: [RecordValue], to doc: NotebookDocument, tracker: SyncTracker) throws
        -> (changedPages: Set<UUID>, failed: [RecordKey: Error], trashNotices: Set<UUID>) {
        tracker.observe(values.map(\.maxStamp).max() ?? .zero)
        var n = doc.notebook
        guard n.sync != nil else { return ([], [:], []) }
        // The pages as they were: a merge applies Page records (a turn among them) before ink, and a version of the
        // page's old ink must say the size and PDF turn it was drawn on (ADR-028).
        let pagesBefore: Notebook = n
        let liveBefore = Set(n.pages.map(\.id)), knownBefore = Set(n.sync!.pages.keys)
        let nb = n.id
        var notebookChanged = false, changedPages: Set<UUID> = [], failed: [RecordKey: Error] = [:]

        for case .notebook(let s) in values where s.id == nb {
            let local = notebookState(n), joined = local.joined(s)
            if joined != local { n.put(joined); notebookChanged = true }
        }

        var incomingPages: [UUID: PageState] = [:]
        for case .page(let s) in values { incomingPages[s.info.id] = incomingPages[s.info.id].map { $0.joined(s) } ?? s }
        for (id, s) in incomingPages { tracker.noteFetchedPage(.page(nb, id), live: s.meta.isLive) }
        if !incomingPages.isEmpty {
            let local = pageStates(n, ids: Set(incomingPages.keys))
            var put: [PageState] = []
            for (id, s) in incomingPages {
                guard let l = local[id] else { put.append(s); continue }
                var j = l.joined(s)
                j.info.modifiedAt = l.info.modifiedAt   // local-only
                if j != l { put.append(j) }
            }
            if !put.isEmpty { n.putPages(put); notebookChanged = true }
        }
        if notebookChanged { doc.syncSetNotebook(n) }

        var incomingInk: [UUID: [UUID: ElementState]] = [:]
        for case .inkChunk(let pageID, let list) in values {
            for s in list { incomingInk[pageID, default: [:]][s.element.id] = incomingInk[pageID]?[s.element.id].map { $0.joined(s) } ?? s }
        }
        for (pageID, incoming) in incomingInk {
            do {
                let local = states(try doc.loadContent(pageID, allowUnlisted: true), ids: incoming.keys)
                let changed = incoming.values.compactMap { s -> ElementState? in
                    let j = local[s.element.id].map { $0.joined(s) } ?? s
                    return j == local[s.element.id] ? nil : j
                }
                guard !changed.isEmpty else { continue }
                let was = pagesBefore.anyPage(pageID)
                doc.willChange(pageID, force: .beforeSync, shape: was.map { PageShape($0) })   // trashed pages too
                doc.syncUpdateContent(pageID) { $0.put(changed) }
                changedPages.insert(pageID)
            } catch {
                for chunk in Set(incoming.values.map(\.meta.chunk)) { failed[.inkChunk(nb, page: pageID, chunk: chunk)] = error }
            }
        }

        for case .asset(let sha, let url) in values {
            let dest = doc.assetURL(sha)
            guard !FileManager.default.fileExists(atPath: dest.path) else { continue }
            do {
                // Streamed: a large PDF or an hour of audio is never loaded whole. The kind is only a label on the
                // discarded ref. On a mismatch the stored file is left: it is named by its own hash, so its name
                // is right, and it may be a real asset that was already here.
                guard try doc.addAsset(fileAt: url, kind: .pdf).id == sha else { throw SyncError.badRecord(sha) }
            } catch {
                failed[.asset(nb, sha: sha)] = error
            }
        }

        // Sidecar items (ADR-013) join into audio.json and study.json in the package, each file written at once.
        // They never touch the document, its undo or its pages. A newer or unreadable file fails (holds) the records.
        func joinSidecar<Item: SidecarItem>(_ items: [Item]) {
            do { try Sidecar.apply(items, to: doc.packageURL, tracker: tracker) } catch {
                for item in items { failed[item.key(in: nb)] = error }
            }
        }
        joinSidecar(values.compactMap { v -> RecordingState? in if case .recording(let s) = v { s } else { nil } })
        joinSidecar(values.compactMap { v -> CardState? in if case .card(let s) = v { s } else { nil } })

        let liveAfter = Set(doc.notebook.pages.map(\.id))
        let inkOnTrash = changedPages.filter { !liveAfter.contains($0) && doc.notebook.sync?.pages[$0] != nil }
        // A page that arrives already trashed after its ink came in an earlier batch: the same notice as when
        // both come together, so delivery order doesn't decide it.
        let arrivedTrashed = Set(incomingPages.keys).subtracting(knownBefore).subtracting(liveAfter).filter {
            doc.notebook.sync?.pages[$0] != nil && !((try? doc.loadContent($0, allowUnlisted: true).elements.isEmpty) ?? true)
        }
        return (changedPages, failed, liveBefore.subtracting(liveAfter).union(inkOnTrash).union(arrivedTrashed))
    }
}
