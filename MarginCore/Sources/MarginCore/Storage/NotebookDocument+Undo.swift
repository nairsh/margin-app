import Foundation

extension NotebookDocument {
    // MARK: Undo (ADR-017)

    /// Undoes the newest entry. Parts changed since (on another device, or by a merge) are left alone and
    /// counted in `skipped`; skipped ink is kept as an `undoSkipped` page version. nil = nothing to undo.
    /// An entry is used up once tried, even if every part was skipped. A real error (corrupt page) throws and
    /// leaves the entry in place.
    @discardableResult public func undo() throws -> UndoResult? { try step(from: \.undoSteps, to: \.redoSteps) }
    @discardableResult public func redo() throws -> UndoResult? { try step(from: \.redoSteps, to: \.undoSteps) }

    private typealias Stack = ReferenceWritableKeyPath<NotebookDocument, [UndoStep]>

    private func step(from: Stack, to: Stack) throws -> UndoResult? {
        guard let op = self[keyPath: from].last?.op else { return nil }
        let out = try tracked(op.contentPages.filter(isKnown)) { try self.run(op, &$0) }
        self[keyPath: from].removeLast()
        if let inverse = out.inverse { push(inverse, on: to) }   // only applied parts can be redone
        stacksChanged()
        #if DEBUG
        lastSkipCaptures = out.run.captures
        lastSkippedPages = out.run.skippedPages
        #endif
        return UndoResult(pageID: out.inverse?.pageID ?? op.pageID, skipped: out.run.skipped, kept: out.run.captures.count)
    }

    private func push(_ op: UndoOp, on stack: Stack) {
        self[keyPath: stack].append(UndoStep(op))
        if self[keyPath: stack].count > Self.undoLimit { self[keyPath: stack].removeFirst() }
    }

    func pushUndo(_ inverse: UndoOp) {
        push(inverse, on: \.undoSteps)
        redoSteps.removeAll()
        stacksChanged()
    }

    func edit(_ change: Change) throws {
        let out = try tracked(change.contentPages) { try self.perform(change, &$0) }
        guard let inverse = out.inverse else { return }
        pushUndo(inverse)
    }

    /// Several changes as one undo step. False, and no step, when there are none.
    @discardableResult
    func edit(_ changes: [Change]) throws -> Bool {
        guard !changes.isEmpty else { return false }
        try edit(.batch(changes))
        return true
    }

    /// The tracker is about to stamp over what another device wrote here. Undoing past this edit must still give that
    /// back, so every entry that puts one of these elements back takes it over. (Its own value there is older: an entry
    /// made after the write arrived holds the same value already.) Stored entries not read yet take it in `landUndo`.
    func noteOverwritten(_ writes: [UUID: RemoteWrite], on page: UUID) {
        guard !writes.isEmpty else { return }
        func taking(_ step: UndoStep) -> UndoStep { step.op.taking(writes, on: page).map(UndoStep.init) ?? step }
        undoSteps = undoSteps.map(taking)
        redoSteps = redoSteps.map(taking)
        if !undoLoaded {
            overwrittenEarly[page, default: [:]].merge(writes) { RemoteWrite(element: $1.over($0.element), groups: $0.groups.union($1.groups)) }
        }
    }

    /// Written by this device, now or in an earlier launch.
    func isOurs(_ s: Stamp) -> Bool { tracker?.isOurs(s) ?? true }

    private func stacksChanged() {
        undoVersion &+= 1
        generation &+= 1   // keeps an older in-flight save from writing older stacks over these
    }

    /// Live, or known to sync (trashed).
    private func isKnown(_ p: UUID) -> Bool { pageIndex(of: p) != nil || notebook.sync?.pages[p] != nil }

    struct Run {
        /// Element changes in the order they ran, for the sync tracker.
        var changes: [SyncTracker.ElementChange] = []
        var skipped = 0
        var captures: [(page: UUID, id: UUID)] = []
        var skippedPages: Set<UUID> = []
        /// Pages taken out, as they were when they went: what sync keeps in its trash.
        var trashed: [UUID: PageInfo] = [:]
    }

    /// Every edit, undo and redo comes through here. The sync hook sits outside `perform`, so a rolled-back
    /// batch never stamps anything; a run that applied nothing is not stamped either.
    func tracked(_ pages: Set<UUID>, _ body: (inout Run) throws -> UndoOp?) throws -> (inverse: UndoOp?, run: Run) {
        // None may be stamped for a purged notebook (it can't be saved).
        guard !isDeleted else { throw StorageError.notebookDeleted(notebook.id) }
        for p in pages { pureAppendFromCount[p] = nil; willChange(p) }
        let before = notebook
        let saved = (cache, dirtyPages, removedPages, captureQueue.count)
        var run = Run()
        var inverse: UndoOp?
        do {
            inverse = try body(&run)
        } catch {
            // All or nothing.
            notebook = before
            pageIndexDirty = true
            (cache, dirtyPages, removedPages) = (saved.0, saved.1, saved.2)
            captureQueue.removeSubrange(min(saved.3, captureQueue.count)...)
            throw error
        }
        if inverse != nil {
            tracker?.didApply(self, before: before, elements: run.changes, trashed: run.trashed)
            // The trash stamps this change just got: undoing it later checks no other device trashed or restored since.
            let pages = notebook.sync?.pages
            var parts: Set<UUID> = []
            inverse = inverse?.withTrashStamps { parts.insert($0); return pages?[$0]?.trs }
            // This device's own trash or restore is what every older entry for that page now builds on (add, delete,
            // undo, undo must still remove the page), so they take the new stamp too.
            let moved = parts.filter { pages?[$0]?.trs != before.sync?.pages[$0]?.trs }
            if !moved.isEmpty {
                let fresh = { (id: UUID) in moved.contains(id) ? pages?[id]?.trs : nil }
                undoSteps = undoSteps.map { UndoStep($0.op.withTrashStamps(fresh)) }
                redoSteps = redoSteps.map { UndoStep($0.op.withTrashStamps(fresh)) }
            }
        }
        return (inverse, run)
    }

    /// An exact change to apply now, built from user input or by `resolve` from a stored entry.
    enum Change {
        case elements(PageInfo.ID, ElementDiff)
        /// `content` nil = leave whatever is on disk.
        case insertPage(PageInfo, at: Int, content: PageContent?)
        case removePage(PageInfo.ID)
        case movePage(from: Int, to: Int)
        case title(String)
        case page(PageInfo.ID, PageValue)
        /// Tags and links are organisation, not content: no history capture (not in `contentPages`).
        case pageTags(PageInfo.ID, Set<Tag.ID>)
        case pageLinks(PageInfo.ID, [PageLink])
        /// Several changes undone and redone as one step.
        case batch([Change])

        /// Pages whose content or paper this changes: the history capture points.
        var contentPages: Set<UUID> {
            switch self {
            case .elements(let id, _): [id]
            case .page(let id, let value): value.isContent ? [id] : []
            case .batch(let changes): changes.reduce(into: []) { $0.formUnion($1.contentPages) }
            default: []
            }
        }
    }

    /// A stored entry, part by part: each part is checked against the page as it is now (after the parts before it).
    private func run(_ op: UndoOp, _ r: inout Run) throws -> UndoOp? {
        if case .batch(let ops) = op {
            // A cross-page move (`moveElements`) undone or redone after its destination page left (trashed
            // elsewhere): ink can't be put there, so it is not taken off the other page either (nor its links).
            // Otherwise the only visible copy would end up on a trashed page.
            let inserted = Set(ops.compactMap { o -> UUID? in if case .insertPage(let info, _, _, _, _) = o { info.id } else { nil } })
            let homeless = Set(ops.compactMap { o -> UUID? in
                guard case .elements(let p, let d) = o, !d.insert.isEmpty, !inserted.contains(p),
                      !notebook.pages.contains(where: { $0.id == p }) else { return nil }
                return p
            })
            var inverses: [UndoOp] = []
            for o in ops {
                if !homeless.isEmpty, case .elements(let p, let d) = o, !homeless.contains(p), d.insert.isEmpty, !d.remove.isEmpty {
                    let parts = Set(d.remove.map(\.id)).count
                    r.skipped += parts; r.skippedPages.insert(p)
                    continue
                }
                // The links that moved with that ink stay with it too.
                if !homeless.isEmpty, case .pageLinks(let p, let remove, _) = o, !homeless.contains(p), !remove.isEmpty {
                    r.skipped += remove.count
                    continue
                }
                if let i = try run(o, &r) { inverses.append(i) }
            }
            return inverses.isEmpty ? nil : .batch(inverses.reversed())
        }
        guard let change = try resolve(op, &r) else { return nil }
        return try perform(change, &r)
    }

    /// Applies `change` exactly and returns the id-based entry that reverses it.
    func perform(_ change: Change, _ r: inout Run) throws -> UndoOp {
        defer { noteChange() }
        func before(_ ids: [UUID], _ i: Int) -> UUID? { i > 0 ? ids[i - 1] : nil }
        switch change {
        case .elements(let pageID, let diff):
            _ = try content(for: pageID)
            r.changes.append(SyncTracker.ElementChange(pageID: pageID, diff: diff))
            return applyElements(diff, to: pageID)

        case .insertPage(let page, let index, let content):
            notebook.insertPage(page, at: index)
            pageIndexDirty = true
            removedPages.remove(page.id)
            if let content {
                cache[page.id] = content
                dirtyPages.insert(page.id)
            }
            bumpPageRevision(page.id)
            return .removePage(page.id, expect: pageDigest(page.id))

        case .removePage(let pageID):
            guard let index = pageIndex(of: pageID) else { throw StorageError.pageNotFound(pageID) }
            // Keep the content (including unsaved edits) so undo can bring the page back after its file is deleted.
            let content = try? content(for: pageID)
            let page = notebook.removePage(id: pageID)!
            pageIndexDirty = true
            r.trashed[pageID] = page
            // The page goes to sync's trash: its cache entry and unsaved ink stay and get saved.
            let wasDirty = dirtyPages.contains(pageID)
            // An unreadable page's file is the user's only copy: leave it on disk (orphaned) so undo
            // (nil content = keep what's on disk) or manual recovery can still get it back.
            if content != nil { removedPages.insert(pageID) }
            // A saved empty page needs no content to come back (no file = empty), so redoing a big
            // insert doesn't write hundreds of empty page files.
            let restore = content.flatMap { $0.elements.isEmpty && !wasDirty ? nil : $0 }
            return .insertPage(page, after: before(notebook.pages.map(\.id), index), index: index, content: restore)

        case .movePage(let source, let destination):
            let id = notebook.pages[source].id, was = before(notebook.pages.map(\.id), source)
            notebook.movePage(from: source, to: destination)
            pageIndexDirty = true
            let ids = notebook.pages.map(\.id)
            return .movePage(id, after: was, index: source, expectAfter: before(ids, ids.firstIndex(of: id)!))

        case .title(let title):
            let old = notebook.title
            notebook.title = title   // not `modifiedAt`: see `LibraryStore.renameNotebook`
            return .title(expect: title, set: old)

        case .page(let id, let value):
            var page = try livePage(id)
            let old = value.current(on: page)
            value.apply(to: &page)
            notebook.updatePage(page)
            if value.isContent { bumpPageRevision(id) }
            return .page(id, expect: value.current(on: page), set: old)

        case .pageTags(let id, let tags):
            var page = try livePage(id)
            let old = page.tagIDs
            page.tagIDs = tags
            notebook.updatePage(page)
            return .pageTags(id, add: old.subtracting(tags).sorted(by: UUID.precedes), remove: tags.subtracting(old).sorted(by: UUID.precedes))

        case .pageLinks(let id, let links):
            var page = try livePage(id)
            let old = page.links
            page.links = links
            notebook.updatePage(page)
            let was = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let now = Dictionary(links.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            return .pageLinks(id, remove: links.filter { was[$0.id] != $0 }, insert: old.filter { now[$0.id] != $0 })

        case .batch(let changes):
            var inverses: [UndoOp] = []
            for c in changes { inverses.append(try perform(c, &r)) }
            return .batch(inverses.reversed())
        }
    }

    /// What the page holds now, hashed, without caching it (a 500-page PDF insert must not load 500 pages).
    private func pageDigest(_ id: UUID) -> Data {
        UndoOp.digest(cache[id]?.elements ?? (try? Self.readContent(at: Layout.pageFile(packageURL, id), pageID: id).elements) ?? [])
    }

    /// Checks one stored part against the current state. nil = nothing to apply (already so, or skipped).
    private func resolve(_ op: UndoOp, _ r: inout Run) throws -> Change? {
        func live(_ id: UUID) -> PageInfo? { try? livePage(id) }
        func slot(_ after: UUID?, _ index: Int, in ids: [UUID]) -> Int {
            guard let after else { return 0 }
            return ids.firstIndex(of: after).map { $0 + 1 } ?? min(max(index, 0), ids.count)
        }
        func skip() -> Change? { r.skipped += 1; return nil }
        /// Trashed or restored on another device (or by a merge) since this entry was made.
        func trashMoved(_ id: UUID, _ trs: Stamp?) -> Bool {
            guard let trs, let now = notebook.sync?.pages[id]?.trs else { return false }
            return now != trs
        }
        switch op {
        case .elements(let p, let d):
            return try resolveElements(p, d, &r)

        case .insertPage(let info, let after, let index, let content, let trs):
            guard live(info.id) == nil, !trashMoved(info.id, trs) else { return skip() }
            let page: PageInfo, body: PageContent?
            if let trashed = notebook.trashedPage(info.id) {
                guard restorable(info.id) else { return skip() }   // may be collected elsewhere (ADR-024)
                (page, body) = (trashed, nil)   // sync's copy: tags and ink merged since stay
            } else if notebook.sync == nil {
                (page, body) = (info, content)  // never stamped: a notebook without sync, in memory only
            } else {
                return skip()                    // gone for good (purged from the trash, or collected by GC)
            }
            return .insertPage(page, at: slot(after, index, in: notebook.pages.map(\.id)), content: body)

        case .removePage(let id, let expect, let trs):
            // Another device's ink blocks it, and so does a trash and restore there since.
            guard live(id) != nil, !trashMoved(id, trs), pageDigest(id) == expect else { return skip() }
            return .removePage(id)

        case .movePage(let id, let after, let index, let expectAfter):
            var ids = notebook.pages.map(\.id)
            guard let at = ids.firstIndex(of: id), (at > 0 ? ids[at - 1] : nil) == expectAfter else { return skip() }
            ids.remove(at: at)
            let to = slot(after, index, in: ids)
            return to == at ? nil : .movePage(from: at, to: to)

        case .title(let expect, let set):
            if notebook.title == set { return nil }
            return notebook.title == expect ? .title(set) : skip()

        case .page(let id, let expect, let set):
            guard let page = live(id) else { return skip() }
            let now = set.current(on: page)
            if now == set { return nil }
            return now == expect ? .page(id, set) : skip()

        case .pageTags(let id, let add, let remove):
            // Per tag: on or off is all there is, so a tag already in the wanted state is simply done.
            guard let page = live(id) else { return skip() }
            let tags = page.tagIDs.union(add).subtracting(remove)
            return tags == page.tagIDs ? nil : .pageTags(id, tags)

        case .pageLinks(let id, let remove, let insert):
            // Per link id, by whole value: a link changed since is left alone.
            guard let page = live(id) else { return skip() }
            var links = Dictionary(page.links.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let put = Dictionary(insert.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var blocked: Set<UUID> = []
            for l in remove {
                guard let current = links[l.id] else { continue }
                if current == l { links[l.id] = nil } else if put[l.id] != current { blocked.insert(l.id) }
            }
            for l in insert where !blocked.contains(l.id) {
                if let current = links[l.id] { if current != l { blocked.insert(l.id) } } else { links[l.id] = l }
            }
            r.skipped += blocked.count
            let result = links.values.sorted { UUID.precedes($0.id, $1.id) }
            return result == page.links ? nil : .pageLinks(id, result)

        case .batch:
            return nil   // `run` takes batches apart
        }
    }

    private func resolveElements(_ p: UUID, _ d: IDDiff, _ r: inout Run) throws -> Change? {
        guard isKnown(p) else {   // purged from the trash: nothing to apply to or keep it in
            let parts = Set(d.remove.map(\.id)).union(d.insert.map(\.element.id)).count
            r.skipped += parts
            return nil
        }
        let current = try content(for: p)   // a corrupt page throws: the entry stays
        let remote = current.remoteWrites(toErased: d.insert.lazy.map(\.element.id), ours: isOurs)
        // Ink whose delete may be collected elsewhere never comes back (ADR-024): those parts are skipped, and a
        // replace (`whole`) that needs one is skipped as a whole.
        let live = Set(current.elements.map(\.id)), full = d
        let gone = Set(d.insert.map(\.element.id).filter { !live.contains($0) && isGone($0, in: current) })
        var d = d, goneParts = 0
        if !gone.isEmpty {
            goneParts = d.whole == true ? Set(d.remove.map(\.id)).union(d.insert.map(\.element.id)).count : gone.count
            if d.whole == true { d = IDDiff(remove: [], insert: []) }
            d.insert.removeAll { gone.contains($0.element.id) }
            d.remove.removeAll { gone.contains($0.id) }
        }
        let checked = Self.target(current.elements, d, remote: remote, force: false)
        let isLive = notebook.pages.contains { $0.id == p }
        // Element parts on a page in the trash are always skipped (bringing the page back is a page part).
        let skipped = (isLive ? checked.skipped : checked.applied + checked.skipped) + goneParts
        if skipped > 0 {
            r.skipped += skipped
            r.skippedPages.insert(p)
            keepSkipped(p, Self.target(current.elements, full, remote: remote, force: true).elements, &r)
        }
        guard isLive, checked.applied > 0 else { return nil }
        var diff = ElementDiff(from: current.elements, to: checked.elements)
        diff.whole = d.whole == true   // so redoing an undone replace is one unit too
        return diff.isEmpty ? nil : .elements(p, diff)
    }

    /// Skipped ink is not lost: the page as the undo asked for it becomes a pinned `undoSkipped` version
    /// (Page History). Without history for the page (`!canPin`) it can't be kept; the safe parts still apply.
    private func keepSkipped(_ p: UUID, _ elements: [CanvasElement], _ r: inout Run) {
        guard !isDeleted, writer.canPin(p, package: packageURL, now: now()) else { return }
        r.captures.append((p, queueCapture(PageContent(pageID: p, elements: elements), .undoSkipped, at: now())))
    }

    /// The page an id-based element diff asks for, built from `current`. `force`: apply every part as stored
    /// (the `undoSkipped` version). `applied`/`skipped` count element ids.
    /// - remove only: taken off if it still has the expected value; already gone is nothing to do.
    /// - insert only: put back if not on the page, with every group in sync's copy of it that another device wrote
    ///   (`remote`), after `after` if that is on the page, else at `index`.
    /// - in both (edited in place): each sync group (ADR-008) the edit changed is reverted if it still holds
    ///   what the edit wrote; a group changed since is kept. It moves only when its old neighbour is there and
    ///   differs from its current one (a restore that reordered); otherwise it stays in place.
    /// - `whole` (a replace): the remove-only and insert-only ids apply together, and only when every piece is
    ///   still on the page unchanged and no original is back. Otherwise all of them are skipped: putting a stroke
    ///   back whole would bring back ink another device erased from a piece, or double a piece it moved.
    static func target(_ current: [CanvasElement], _ d: IDDiff, remote: [UUID: RemoteWrite], force: Bool)
        -> (elements: [CanvasElement], applied: Int, skipped: Int) {
        var index: [UUID: Int] = [:]
        for (i, e) in current.enumerated() where index[e.id] == nil { index[e.id] = i }
        let expected = Dictionary(d.remove.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let inserting = Set(d.insert.map(\.element.id))
        var drop: Set<UUID> = [], replace: [UUID: CanvasElement] = [:], put: [IDDiff.Insert] = []
        var applied = 0, skipped = 0

        let removeOnly = d.remove.filter { !inserting.contains($0.id) }
        let blocked = d.whole == true && !force
            && !(removeOnly.allSatisfy { e in index[e.id].map { ElementBlob.same(current[$0], e) } == true }
                 && d.insert.allSatisfy { expected[$0.element.id] != nil || index[$0.element.id] == nil })
        if blocked { skipped += removeOnly.count + d.insert.filter { expected[$0.element.id] == nil }.count }

        for e in removeOnly where !blocked {
            guard let i = index[e.id] else { continue }
            if force || ElementBlob.same(current[i], e) { drop.insert(e.id); applied += 1 } else { skipped += 1 }
        }
        for var ins in d.insert {
            let id = ins.element.id
            if blocked && expected[id] == nil { continue }
            guard let i = index[id] else {
                if expected[id] != nil, !force { skipped += 1; continue }   // edited here, erased elsewhere
                if expected[id] == nil, let w = remote[id] { ins.element = w.over(ins.element) }
                put.append(ins); applied += 1
                continue
            }
            let cur = current[i]
            guard let old = expected[id] else {   // insert only, but it is on the page
                if ElementBlob.same(cur, ins.element) { continue }
                if force { drop.insert(id); put.append(ins) } else { skipped += 1 }
                continue
            }
            let groups = ElementGroup.allCases.filter { old.differs($0, from: ins.element) }
            var value = cur, reverted = false, conflict = false
            for g in groups {
                if force || !cur.differs(g, from: old) { value = value.splice(g, from: ins.element); reverted = true }
                else if cur.differs(g, from: ins.element) { conflict = true }
            }
            if conflict && !reverted { skipped += 1; continue }
            let pred = i > 0 ? current[i - 1].id : nil
            // Its old neighbour is there but moves itself: go with it (a restore can move several in a row).
            let moves = ins.after != pred ? ins.after.map { index[$0] != nil || inserting.contains($0) } ?? true
                : ins.after.map(drop.contains) ?? false
            guard reverted || (groups.isEmpty && moves) else { continue }   // already at the old value
            if moves {
                drop.insert(id)
                ins.element = value
                put.append(ins)
            } else {
                replace[id] = value
            }
            applied += 1
        }

        var out: [CanvasElement] = []
        out.reserveCapacity(current.count + put.count)
        for e in current where !drop.contains(e.id) { out.append(replace[e.id] ?? e) }
        var last: (id: UUID, at: Int)?
        for ins in put {   // ascending old index: an `after` that is itself put back is already placed
            let at: Int
            if let a = ins.after {
                if let l = last, l.id == a { at = l.at + 1 }
                else { at = out.firstIndex { $0.id == a }.map { $0 + 1 } ?? min(max(ins.index, 0), out.count) }
            } else {
                at = 0
            }
            out.insert(ins.element, at: at)
            last = (ins.element.id, at)
        }
        return (out, applied, skipped)
    }

    // MARK: Undo file

    /// Reads undo.json off the main actor; `LibraryStore.openNotebook` starts it. Stored undo entries go under
    /// this session's; stored redo is kept only if nothing happened here meanwhile. Opening never waits for it.
    func loadUndo() async {
        startLoadingUndo()
        await undoLoad?.value
    }

    func startLoadingUndo() {
        guard undoLoad == nil else { return }
        guard notebook.sync != nil else { undoLoaded = true; return }   // no sync block: memory only
        let package = packageURL, id = notebook.id
        undoLoad = Task { [weak self] in
            let file = await Task.detached(priority: .utility) { UndoFile.read(package, notebook: id) }.value
            self?.landUndo(file)
        }
    }

    private func landUndo(_ file: UndoFile?) {
        undoLoaded = true
        let early = overwrittenEarly
        overwrittenEarly = [:]
        guard var file, !isDeleted else { return }
        for (page, writes) in early { file.undo = file.undo.map { $0.taking(writes, on: page) ?? $0 } }
        let quiet = undoVersion == 0
        undoSteps = Array((file.undo.map(UndoStep.init) + undoSteps).suffix(Self.undoLimit))
        if quiet { redoSteps = Array(file.redo.map(UndoStep.init).suffix(Self.undoLimit)) }
        // A quiet session matches the file; otherwise the next save writes the merged stacks.
        if quiet { undoSavedVersion = undoVersion }
    }

    /// Stacks changed since undo.json was written (or it is to be written whole), and it may be written (read first; a
    /// sync block).
    var undoDirty: Bool { undoLoaded && notebook.sync != nil && (undoVersion != undoSavedVersion || undoWhole) }
}
