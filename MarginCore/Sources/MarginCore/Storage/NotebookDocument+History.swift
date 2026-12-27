import Foundation

extension NotebookDocument {
    // MARK: History capture (ADR-009)

    /// Call with the page as it is *before* a change. O(1): queues a copy-on-write reference, no copy.
    /// `shape`: the page's size and PDF turn that go with that content, when the notebook already holds newer ones
    /// (a merge applies Page records before ink); nil = the page's own.
    func willChange(_ p: UUID, force: VersionReason? = nil, shape: PageShape? = nil) {
        let t = now()
        var reason: VersionReason?
        if let c = clocks[p] {
            switch force {
            case .beforeRestore?: reason = .beforeRestore
            // About one per minute while two devices draw live.
            case .beforeSync?: if c.dirtySinceCapture && t.timeIntervalSince(c.lastCapture) >= Self.pause { reason = .beforeSync }
            // The first edit after a pause: the state the page sat in.
            default: if c.dirtySinceCapture && t.timeIntervalSince(c.lastChange) >= Self.pause { reason = force ?? .pause }
            }
        } else {
            reason = force ?? .baseline   // first change this session: migration and crash net
        }
        var c = clocks[p] ?? PageClock(lastCapture: t, lastChange: t, dirtySinceCapture: false)
        if let reason, enqueue(p, reason, at: t, shape: shape) { c.lastCapture = t }
        c.lastChange = t
        c.dirtySinceCapture = true
        clocks[p] = c
    }

    /// Close or background capture: a post-image of every page changed since its last capture.
    /// `LibraryStore.saveAll` calls it; the app should also call it when an editor closes.
    public func checkpoint() {
        pureAppendFromCount.removeAll()
        if writer.undoHasAppended || undoVersion != undoSavedVersion { undoWhole = true }
        captureChanged(.close, at: now()) { _ in true }
    }

    /// Queues a post-image of every page changed since its last capture for which `due` holds.
    func captureChanged(_ reason: VersionReason, at t: Date, where due: (PageClock) -> Bool) {
        for (p, c) in clocks where c.dirtySinceCapture && due(c) {
            if enqueue(p, reason, at: t) { clocks[p] = PageClock(lastCapture: t, lastChange: c.lastChange, dirtySinceCapture: false) }
        }
    }

    /// `checkpoint` for an editor being left: pages scrolled out of memory since they were changed are read off the main
    /// actor first. Until it returns, `checkpoint` hasn't happened; the ink itself doesn't depend on it.
    public func checkpointInBackground() async {
        await loadPagesToCapture(where: { _ in true })
        checkpoint()
    }

    /// A version needs its page's content. Reads the pages that have left the cache, which are as they are on disk.
    /// One that can't be read is left to `enqueue`. True when it had to wait, so the document may have changed.
    @discardableResult
    func loadPagesToCapture(where due: (PageClock) -> Bool) async -> Bool {
        let missing = clocks.filter { $0.value.dirtySinceCapture && cache[$0.key] == nil && due($0.value) }.map(\.key)
        for p in missing where !isDeleted { _ = try? await loadContent(for: p, includingTrashed: true) }
        return !missing.isEmpty
    }

    /// `shape` nil = the page's own size and PDF turn (ADR-028: a restore turns the version to the page's turn).
    private func enqueue(_ p: UUID, _ reason: VersionReason, at t: Date, shape: PageShape? = nil) -> Bool {
        guard !isDeleted, let content = cache[p] ?? (try? loadContent(p, allowUnlisted: true)) else { return false }
        queueCapture(content, reason, at: t, shape: shape)
        return true
    }

    @discardableResult
    func queueCapture(_ content: PageContent, _ reason: VersionReason, at t: Date, shape: PageShape? = nil) -> UUID {
        let info = notebook.anyPage(content.pageID)
        let capture = VersionCapture(id: UUID(), pageID: content.pageID, at: t, reason: reason, content: content, links: info?.links,
                                     paper: info?.paper ?? notebook.defaultPaper, shape: shape ?? info.map { PageShape($0) })
        captureQueue.append(capture)
        return capture.id
    }

    // MARK: History (read and restore)

    /// Newest first. Saves queued captures first, so they are listed. Never throws: [] on a history error.
    public func versions(of pageID: UUID) async -> [PageVersion] {
        try? await saveInBackground()
        let writer = writer, package = packageURL
        let records = await Task.detached(priority: .userInitiated) { writer.records(pageID, package: package) }.value
        return records.reversed().sorted { $0.at > $1.at }.map {
            PageVersion(id: $0.id, pageID: pageID, at: $0.at, reason: $0.reason, elementCount: $0.elementCount)
        }
    }

    /// The newest version at or before `date`: the "1 week ago" chip.
    public func version(of pageID: UUID, asOf date: Date) async -> PageVersion? {
        await versions(of: pageID).first { $0.at <= date }
    }

    /// The version's elements, resolved off main. Partial (`missing > 0`) if history storage was damaged.
    public func content(of v: PageVersion) async throws -> VersionContent {
        let writer = writer, package = packageURL
        return try await Task.detached(priority: .userInitiated) { try writer.versionContent(v.pageID, id: v.id, package: package) }.value
    }

    /// Whether the page looks like `content` already, so restoring it would change nothing. False when the page can't be read.
    public func shows(_ content: VersionContent, on pageID: UUID) async -> Bool {
        guard content.missing == 0, notebook.pages.contains(where: { $0.id == pageID }),
              let now = try? await loadContent(for: pageID), let info = notebook.anyPage(pageID) else { return false }
        // What `restore` would write.
        let fit = Self.fitted(content.elements, links: content.links, recorded: content.shape, on: info, notebookID: notebook.id)
        return ElementDiff(from: now.elements, to: fit.elements).isEmpty && info.paper == content.paper
            && fit.links.map { $0 == info.links } ?? true && fit.shape.map { $0 == PageShape(info) } ?? true
    }

    /// Makes the page look like `v` (as this device knew it), in place, as one undo step. The state it replaces
    /// is kept as a pinned version first. A trashed page comes back in the same step. Concurrent remote ink survives.
    public func restore(_ v: PageVersion) async throws {
        let t = try await content(of: v)
        guard t.missing == 0 else { throw HistoryError.incompleteVersion(missing: t.missing) }   // a copy still works
        // Diffs against the page as it is now, turned to the page's turn (ADR-028).
        try restore(v.pageID, to: t.elements, paper: t.paper, links: t.links, shape: t.shape)
    }

    /// `links` nil (a version from before links were recorded) leaves the page's links alone. `shape`: the page's
    /// size and PDF turn when the version was recorded (nil = not recorded: the content is used as it is); see `fitted`.
    func restore(_ p: UUID, to target: [CanvasElement], paper: PaperStyle, links: [PageLink]? = nil, shape: PageShape? = nil) throws {
        // No pin, no in-place restore. ponytail: checked before, not after; a pin write that fails in the
        // next save still goes unnoticed (undo has the state until relaunch). Confirm the pin if that bites.
        guard writer.canPin(p, package: packageURL, now: now()) else { throw HistoryError.historyUnavailable }
        var ops: [Change] = []
        if !notebook.pages.contains(where: { $0.id == p }) {
            guard let info = notebook.trashedPage(p), restorable(p) else { throw StorageError.pageNotFound(p) }
            ops.append(.insertPage(info, at: slotForTrashed(p), content: nil))
        }
        guard let info = notebook.anyPage(p) else { throw StorageError.pageNotFound(p) }
        let fit = Self.fitted(target, links: links, recorded: shape, on: info, notebookID: notebook.id)
        let page = try content(for: p), current = page.elements
        // Ink whose delete may be collected elsewhere comes back as new strokes, never under its old id.
        let live = Set(current.map(\.id))
        let target = fit.elements.map { !live.contains($0.id) && isGone($0.id, in: page) ? $0.withNewID() : $0 }
        willChange(p, force: .beforeRestore)
        let diff = ElementDiff(from: current, to: target)
        if !diff.isEmpty { ops.append(.elements(p, diff)) }
        if info.paper != paper { ops.append(.page(p, .paper(paper))) }
        if let links = fit.links, info.links != links { ops.append(.pageLinks(p, links)) }
        if let back = fit.shape, PageShape(info) != back { ops.append(.page(p, .shape(back))) }
        try edit(ops)   // the tracker stamps it, so it syncs
    }

    /// A version's elements and links for the page as it is now (ADR-028). `recorded`: the page's size and PDF turn
    /// when the version was recorded; nil (a version from before they were recorded) = used as they are.
    /// - A PDF page keeps its turn: the version is turned to it (the PDF is the page's fixed background, and the ink
    ///   was written on it). Link anchors turn too, and links that point at a spot on this page.
    /// - A plain page has no orientation apart from its ink, and its turns' direction is not recorded, so it takes
    ///   the version's size back with the version (`shape` in the result: set the page to it). Same for a PDF page
    ///   whose size doesn't match a turn of the recorded one.
    /// Both are exact on the 1/1024 pt grid, so the ink always lands on the page.
    static func fitted(_ elements: [CanvasElement], links: [PageLink]?, recorded: PageShape?, on page: PageInfo, notebookID: UUID)
        -> (elements: [CanvasElement], links: [PageLink]?, shape: PageShape?) {
        guard let recorded else { return (elements, links, nil) }
        let now: PageShape = PageShape(page)
        guard recorded != now else { return (elements, links, nil) }
        if page.pdfBacking != nil, let q: Int = recorded.quarterTurns(to: now) {
            func turned(_ rect: CGRect) -> CGRect { PageRotation.turned(rect, in: recorded.size, quarterTurns: q) }
            let turnedLinks = links?.map { link in
                var out = link
                out.rect = turned(link.rect)
                if link.target.notebookID == notebookID, link.target.pageID == page.id { out.target.rect = link.target.rect.map(turned) }
                return out
            }
            return (elements.map { PageRotation.turned($0, in: recorded.size, quarterTurns: q) }, turnedLinks, nil)
        }
        let back: PageShape = PageShape(size: recorded.size, pdfRotation: page.pdfBacking == nil ? 0 : recorded.pdfRotation)
        return (elements, links, back)
    }

    /// A new page holding the version, after the original (at the end if the original is trashed), with the
    /// original's tags and the version's links (the original's for an older version), with new link ids. Partial versions are allowed.
    /// The version fits the copy as an in-place restore fits the page (`fitted`): turned to a PDF's turn, or a plain
    /// page's copy at the version's size.
    @discardableResult
    public func restoreAsCopy(_ v: PageVersion) async throws -> PageInfo {
        let t = try await content(of: v)
        guard let original = notebook.anyPage(v.pageID) else { throw StorageError.pageNotFound(v.pageID) }
        let fit = Self.fitted(t.elements, links: t.links, recorded: t.shape, on: original, notebookID: notebook.id)
        var size: PageSize = original.size
        var pdf: PDFPageRef? = original.pdfBacking
        if let back = fit.shape {
            size = back.size
            if pdf != nil { pdf?.rotation = PageRotation.normalized(back.pdfRotation) }
        }
        let copy = PageInfo(size: size, paper: t.paper, pdfBacking: pdf,
                            tagIDs: original.tagIDs, links: Self.copied(fit.links ?? original.links))
        let index = notebook.pages.firstIndex { $0.id == v.pageID }.map { $0 + 1 } ?? notebook.pages.count
        let content = PageContent(pageID: copy.id, elements: fit.elements.map { $0.withNewID() })
        try edit(.insertPage(copy, at: index, content: content))
        return copy
    }

    /// A page's copy: new id, same look and tags, links copied.
    static func copyInfo(_ p: PageInfo) -> PageInfo {
        PageInfo(size: p.size, paper: p.paper, pdfBacking: p.pdfBacking, tagIDs: p.tagIDs, links: copied(p.links))
    }

    /// Links for a copied page: new ids (a link id belongs to one page), same anchors and targets, sorted like `setLinks`.
    static func copied(_ links: [PageLink]) -> [PageLink] {
        links.map { PageLink(rect: $0.rect, target: $0.target) }.sorted { UUID.precedes($0.id, $1.id) }
    }

    /// Pages in sync's trash (removed here or on another device), newest trash first. Their files are kept.
    /// A page trashed longer ago than the GC horizon is not listed: it may be collected already (`restorable`).
    public var trashedPages: [TrashedPage] {
        guard let s = notebook.sync else { return [] }
        return s.trashedPages.filter { restorable($0.id) }.map { TrashedPage(info: $0, trashedAt: s.pages[$0.id]?.trashedAt) }
            .sorted { ($0.trashedAt ?? .distantPast) > ($1.trashedAt ?? .distantPast) }
    }

    /// A delete older than the tombstone GC horizon may already be collected on another device (ADR-024), so nothing
    /// brings it back under its id: not undo, not the page trash, not a version restore (that one uses new ids).
    /// Counted with a margin (`SyncGC.skewMarginMillis`) for a clock here running behind the collector's.
    /// Never with GC off (`SyncTracker.gcEnabled`): nothing is collected, so everything can still come back.
    func isPastHorizon(_ s: Stamp) -> Bool {
        let limit = SyncGC.horizonMillis - SyncGC.skewMarginMillis
        guard let tracker, tracker.gcEnabled, case let now = tracker.clock.now(), now > limit else { return false }
        return s.millis < now - limit
    }

    /// A trashed page whose trash isn't past the horizon (live pages and unsynced notebooks: always).
    func restorable(_ page: UUID) -> Bool { notebook.sync?.pages[page].map { !isPastHorizon($0.trs) } ?? true }

    /// An element id that can't come back on `page`: collected here (no sync entry) or removed past the horizon.
    /// Never with GC off: nothing is collected.
    func isGone(_ id: UUID, in page: PageContent) -> Bool {
        guard tracker?.gcEnabled == true, let meta = page.sync?.meta else { return false }   // not migrated to sync yet
        guard let m = meta[id] else { return true }
        return m.removed && isPastHorizon(m.rs)
    }

    /// Brings a trashed page back, by default where it was. One undo step; syncs as a revive.
    @discardableResult
    public func restoreTrashedPage(_ id: UUID, at index: Int? = nil) throws -> PageInfo {
        guard let info = notebook.trashedPage(id), restorable(id) else { throw StorageError.pageNotFound(id) }
        try edit(.insertPage(info, at: index ?? slotForTrashed(id), content: nil))
        return info
    }

    /// Before the first live page whose (order, id) sorts after the trashed page's: it keeps its order key,
    /// so the tracker re-keys no other page.
    func slotForTrashed(_ id: UUID) -> Int {
        guard let pages = notebook.sync?.pages, let key = pages[id]?.order else { return notebook.pages.count }
        return notebook.pages.firstIndex { p in pages[p.id].map { keyedLess((key, id), ($0.order, p.id)) } ?? false } ?? notebook.pages.count
    }
}
