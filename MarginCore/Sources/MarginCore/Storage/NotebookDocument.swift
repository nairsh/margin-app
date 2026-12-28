import Foundation
import Observation

/// One open notebook. Page content loads lazily and is cached; edits stay in memory until `save()`.
/// Get one from `LibraryStore.openNotebook(_:)`.
@MainActor @Observable
public final class NotebookDocument {
    /// A change to one page's elements. Element ids never change; array order is draw order.
    public enum PageEdit: Sendable {
        /// Appended on top.
        case add([CanvasElement])
        case remove([UUID])
        /// Added elements take the draw position of the first removed one (e.g. eraser splitting a stroke).
        case replace(remove: [UUID], add: [CanvasElement])
        /// Same ids, new values (move, recolor). Draw order is kept.
        case update([CanvasElement])
    }

    static let undoLimit = 200

    public internal(set) var notebook: Notebook
    public private(set) var hasUnsavedChanges = false { didSet { noteUnwritten() } }
    public var canUndo: Bool { !undoSteps.isEmpty }
    public var canRedo: Bool { !redoSteps.isEmpty }

    let packageURL: URL
    @ObservationIgnored private let onSave: @MainActor (Notebook) -> Void
    @ObservationIgnored private let onBackgroundSave: @MainActor (Notebook) async -> Void
    /// Lets the store hold this document strongly while `isUnwritten`. Called when that changes.
    @ObservationIgnored private let onUnwrittenChange: @MainActor (NotebookDocument) -> Void
    /// Something here would be lost with the document: unsaved changes, queued versions, or undo steps not in
    /// undo.json yet (THE-86). Wider than `hasUnsavedChanges`, which is about the user's content only.
    @ObservationIgnored private(set) var isUnwritten = false
    @ObservationIgnored var cache: [PageInfo.ID: PageContent] = [:]
    @ObservationIgnored var dirtyPages: Set<PageInfo.ID> = []
    /// Pages whose files get deleted on the next save (unless an undo brought them back).
    @ObservationIgnored var removedPages: Set<PageInfo.ID> = []
    /// The notebook was purged (here or by sync) while open: every edit and save throws `notebookDeleted`.
    @ObservationIgnored public private(set) var isDeleted = false
    @ObservationIgnored var generation: UInt64 = 0
    @ObservationIgnored let writer = NotebookWriter()
    @ObservationIgnored private var pendingSave: Task<Void, Error>?
    var isSaving: Bool { pendingSave != nil }
    /// History capture clock. Injectable for tests.
    @ObservationIgnored var now: () -> Date = Date.init
    struct PageClock { var lastCapture: Date; var lastChange: Date; var dirtySinceCapture: Bool }
    @ObservationIgnored var clocks: [UUID: PageClock] = [:]
    /// Removed only when the writer confirms the id.
    @ObservationIgnored var captureQueue: [VersionCapture] = [] { didSet { noteUnwritten() } }
    static let pause: TimeInterval = 60, interval: TimeInterval = 300
    /// The newest history error still open, nil once every page's history has recovered.
    public private(set) var lastHistoryError: String?
    /// The cause already reported per page that is still failing, so a retry that fails the same way stays quiet.
    @ObservationIgnored private var reportedHistoryErrors: [UUID: String] = [:]
    /// The page `lastHistoryError` is about.
    @ObservationIgnored private var shownHistoryErrorPage: UUID?
    /// Called once per page when a save meets a new history error there, whether or not the save itself succeeded.
    @ObservationIgnored var onHistoryError: ((String) -> Void)?
    var undoSteps: [UndoStep] = []
    var redoSteps: [UndoStep] = []
    /// Bumps on every stack change; undo.json is current when it equals `undoSavedVersion` (ADR-017).
    @ObservationIgnored var undoVersion: UInt64 = 0 { didSet { noteUnwritten() } }
    @ObservationIgnored var undoSavedVersion: UInt64 = 0 { didSet { noteUnwritten() } }
    /// The next save writes undo.json whole. Set by `checkpoint` when saves have appended to it, or may.
    @ObservationIgnored var undoWhole = false { didSet { noteUnwritten() } }
    @ObservationIgnored var undoLoad: Task<Void, Never>?
    /// undo.json is written only after it was read, so a save can't replace stored entries with this session's.
    @ObservationIgnored var undoLoaded = false
    /// Other devices' writes this session wrote over before undo.json was read, per page (`noteOverwritten`).
    @ObservationIgnored var overwrittenEarly: [UUID: [UUID: RemoteWrite]] = [:]
    #if DEBUG
    /// Test seam: the pages (still known) the last undo or redo skipped parts on, and the `undoSkipped` captures it
    /// queued.
    @ObservationIgnored var lastSkippedPages: Set<UUID> = []
    @ObservationIgnored var lastSkipCaptures: [(page: UUID, id: UUID)] = []
    /// Test seam: counts page file writes.
    @ObservationIgnored private(set) var pageWriteCount = 0
    #endif
    /// Size cap of undo.json in bytes (`CanvasElement.estimatedBytes`). Tests lower it.
    @ObservationIgnored var undoFileBudget = 8 << 20
    /// Stamps local edits for sync. Set by `LibraryStore.openNotebook`.
    @ObservationIgnored var tracker: SyncTracker?
    /// How often each page has left the cache, so a slow read can tell that its page came and went (`loadContent(for:)`).
    @ObservationIgnored private var cacheExits: [UUID: UInt64] = [:]
    /// Per page: a revision counter, so SwiftUI views (`PageView`, `PageThumbnail`) only reload the page that changed, and
    /// what the last change covered, so `CanvasLayers` skips O(elements) dictionary diffing.
    private var pageRevisions: [UUID: (revision: UInt64, dirtyRect: CGRect?)] = [:]
    /// Cached O(1) lookup from page ID to index in `notebook.pages`.
    @ObservationIgnored private var pageIndexMap: [UUID: Int] = [:]
    /// Text boxes still open in an editor whose text `saveOpenText` has put on the page.
    @ObservationIgnored private var openTexts: [UUID: OpenText] = [:]
    private struct OpenText { let page: UUID, saved: TextElement, original: TextElement? }
    @ObservationIgnored var pageIndexDirty = true
    /// For pages with >= 128 elements that have only received tail `.add(...)` edits since their last save,
    /// stores the element count before those appends so `NotebookWriter` can persist a tiny `.delta` instead
    /// of rewriting the full multi-megabyte page file. Cleared on any non-append edit or save completion.
    @ObservationIgnored var pureAppendFromCount: [PageInfo.ID: Int] = [:]

    /// Current revision token for a single page. Increments whenever that page's elements, paper, or shape change.
    public func pageRevision(for pageID: PageInfo.ID) -> UInt64 {
        pageRevisions[pageID]?.revision ?? 0
    }

    /// Exact dirty rect for the latest edit on `pageID`, if `revision` matches the latest page revision.
    public func lastDirtyRect(for pageID: PageInfo.ID) -> (revision: UInt64, rect: CGRect)? {
        pageRevisions[pageID].flatMap { last in last.dirtyRect.map { (last.revision, $0) } }
    }

    public func pageIndex(of pageID: PageInfo.ID) -> Int? {
        if pageIndexDirty {
            pageIndexMap.removeAll(keepingCapacity: true)
            pageIndexMap.reserveCapacity(notebook.pages.count)
            for (i, p) in notebook.pages.enumerated() { pageIndexMap[p.id] = i }
            pageIndexDirty = false
        }
        return pageIndexMap[pageID]
    }

    /// A page of the notebook, not one in the trash.
    func livePage(_ id: PageInfo.ID) throws -> PageInfo {
        guard let index = pageIndex(of: id) else { throw StorageError.pageNotFound(id) }
        return notebook.pages[index]
    }

    /// The live pages with these ids, in page order. An unknown id throws; a repeated one counts once.
    private func livePages(_ ids: [PageInfo.ID]) throws -> [PageInfo] {
        for id in ids { _ = try livePage(id) }
        let wanted = Set(ids)
        return notebook.pages.filter { wanted.contains($0.id) }
    }

    func bumpPageRevision(_ pageID: PageInfo.ID, dirtyRect: CGRect? = nil) {
        pageRevisions[pageID] = (pageRevision(for: pageID) &+ 1, dirtyRect)
    }

    /// The document has something to save. A save already in flight must not clear that: it sees the new generation.
    func noteChange() {
        generation &+= 1
        hasUnsavedChanges = true
    }

    init(packageURL: URL, notebook: Notebook,
         onSave: @escaping @MainActor (Notebook) -> Void,
         onBackgroundSave: (@MainActor (Notebook) async -> Void)? = nil,
         onUnwrittenChange: @escaping @MainActor (NotebookDocument) -> Void = { _ in }) {
        self.packageURL = packageURL
        self.notebook = notebook
        self.onSave = onSave
        self.onBackgroundSave = onBackgroundSave ?? { notebook in onSave(notebook) }
        self.onUnwrittenChange = onUnwrittenChange
    }

    /// Undo steps count from the first change, also before undo.json was read: they can only be written after that.
    private func noteUnwritten() {
        let unwritten = !isDeleted && (hasUnsavedChanges || !captureQueue.isEmpty || (notebook.sync != nil && (undoVersion != undoSavedVersion || undoWhole)))
        guard unwritten != isUnwritten else { return }
        isUnwritten = unwritten
        onUnwrittenChange(self)
    }

    // MARK: Page content

    /// Missing page file = empty page. An unreadable file throws and is never overwritten.
    /// Trashed pages (kept for sync) load too.
    public func content(for pageID: PageInfo.ID) throws -> PageContent {
        try loadContent(pageID, allowUnlisted: false)
    }

    /// `allowUnlisted`: sync may write ink for a page whose Page record hasn't arrived yet (an orphan file, ADR-004).
    func loadContent(_ pageID: PageInfo.ID, allowUnlisted: Bool) throws -> PageContent {
        if let cached = cache[pageID] { return cached }
        guard allowUnlisted || pageIndex(of: pageID) != nil || notebook.sync?.pages[pageID] != nil else {
            throw StorageError.pageNotFound(pageID)
        }
        return keep(try Self.readContent(at: Layout.pageFile(packageURL, pageID), pageID: pageID))
    }

    /// Caches a page as its file has it.
    private func keep(_ loaded: PageContent) -> PageContent {
        var content = loaded
        addSyncMeta(&content)
        cache[content.pageID] = content
        // Only metadata is added: the values are exactly the file's.
        writer.noteLoaded(content)
        return content
    }

    /// Decode on a worker, then check again: edits or page deletion can happen while reading.
    /// `includingTrashed`: also load a page in sync's trash (the trashed-page preview).
    public func loadContent(for pageID: PageInfo.ID, includingTrashed: Bool = false) async throws -> PageContent {
        func listed() -> Bool {
            pageIndex(of: pageID) != nil || (includingTrashed && notebook.sync?.pages[pageID] != nil)
        }
        try Task.checkCancellation()
        guard listed() else { throw StorageError.pageNotFound(pageID) }
        if let cached = cache[pageID] { return cached }
        let url = Layout.pageFile(packageURL, pageID)
        while true {
            let exits = cacheExits[pageID]
            let read = await Task.detached(priority: .userInitiated) {
                Result { try Self.readContent(at: url, pageID: pageID) }
            }.value
            try Task.checkCancellation()
            guard listed() else { throw StorageError.pageNotFound(pageID) }
            if let cached = cache[pageID] { return cached }
            // Loaded, changed, saved and dropped again meanwhile: what was read can be older than the file, and the
            // next save would write the page without the newer ink. Read it again.
            if cacheExits[pageID] == exits { return keep(try read.get()) }
        }
    }

    /// Loads a page's content for thumbnail rendering without polluting the document's in-memory page cache.
    /// If the page is already cached (e.g. visible or dirty), returns the cached content immediately.
    public func loadContentForThumbnail(for pageID: PageInfo.ID) async throws -> PageContent {
        try Task.checkCancellation()
        guard pageIndex(of: pageID) != nil else { throw StorageError.pageNotFound(pageID) }
        if let cached = cache[pageID] { return cached }
        let url = Layout.pageFile(packageURL, pageID)
        return try await Task.detached(priority: .utility) {
            try Self.readContent(at: url, pageID: pageID)
        }.value
    }

    /// A page without sync meta (a missing file, or raw JSON) gets it on load; every loader goes through here, so the
    /// tracker never meets an element without meta.
    private func addSyncMeta(_ content: inout PageContent) {
        guard content.sync == nil else { return }
        let pageID = content.pageID
        let info = pageIndex(of: pageID).map { notebook.pages[$0] } ?? notebook.trashedPage(pageID)
            ?? PageInfo(id: pageID, createdAt: .distantPast)
        content.sync = .initial(content, stamp: Stamp(millis: millis(info.modifiedAt), counter: 0, replica: 0))
    }

    /// A page file and its delta. A save can replace the first between the two reads; its newest strokes would be missing
    /// then (or the pair would look damaged), so it is read again.
    public nonisolated static func readContent(at url: URL, pageID: UUID) throws -> PageContent {
        for _ in 0..<3 {
            let before = PageCodec.StatSig.of(url)
            let read = Result { try readContentOnce(at: url, pageID: pageID) }
            if PageCodec.StatSig.of(url) == before { return try read.get() }
        }
        return try readContentOnce(at: url, pageID: pageID)
    }

    private nonisolated static func readContentOnce(at url: URL, pageID: UUID) throws -> PageContent {
        guard let data = try Layout.readIfExists(url) else { return PageContent(pageID: pageID) }
        var content = try PageCodec.decode(data, pageID: pageID)
        let deltaURL = PageCodec.deltaURL(for: url)
        if let deltaData = try Layout.readIfExists(deltaURL), let baseStat = PageCodec.StatSig.of(url) {
            do { try PageCodec.applyDelta(deltaData, expectedBaseStat: baseStat, to: &content) }
            catch { throw StorageError.corruptPage(pageID) }
        }
        return content
    }

    /// Throws if the page can't be loaded, so an unreadable page is never replaced by an edited empty one.
    public func apply(_ edit: PageEdit, to pageID: PageInfo.ID) throws { try apply(edit, to: pageID, undoable: true) }

    private func apply(_ edit: PageEdit, to pageID: PageInfo.ID, undoable: Bool) throws {
        // Only live pages take edits; trashed ones load for sync but stay read-only.
        _ = try livePage(pageID)
        guard !isDeleted else { throw StorageError.notebookDeleted(notebook.id) }
        if cache[pageID] == nil { _ = try content(for: pageID) }
        // `elements` is only borrowed: another reference to it would make the change below copy the whole page.
        let diff = ElementDiff(edit, on: cache[pageID]!.elements)
        guard !diff.isEmpty else { return }
        willChange(pageID)
        if case .add = edit {
            let count = cache[pageID]!.elements.count
            if !dirtyPages.contains(pageID), count >= 128 { pureAppendFromCount[pageID] = count }
        } else {
            pureAppendFromCount[pageID] = nil
        }
        let inverse = applyElements(diff, to: pageID)
        noteChange()
        tracker?.didApplyElements(self, SyncTracker.ElementChange(pageID: pageID, diff: diff))
        if undoable { pushUndo(inverse) }
    }

    /// Puts the text of a box that is still open on its page, so an app that is killed loses the last seconds of typing
    /// and not all of it. No undo step: closing the box (`commitTextDraft`) makes one for everything typed. False, changing
    /// nothing, when there is nothing new, or when something else changed the box: closing it sorts that out.
    @discardableResult
    public func saveOpenText(_ draft: TextElement, on pageID: UUID, original: TextElement?) throws -> Bool {
        guard !draft.text.isEmpty, notebook.pages.contains(where: { $0.id == pageID }) else { return false }
        let known = openTexts[draft.id]?.saved ?? original
        let current = try content(for: pageID).elements.first { $0.id == draft.id }
        guard current == known.map(CanvasElement.text), current != .text(draft) else { return false }
        try apply(current == nil ? .add([.text(draft)]) : .update([.text(draft)]), to: pageID, undoable: false)
        openTexts[draft.id] = OpenText(page: pageID, saved: draft, original: original)
        return true
    }

    /// Takes back what `saveOpenText` wrote. When something else changed the box since, nothing is taken back and what was
    /// written is returned: the text that change was made to.
    private func withdrawOpenText(_ id: UUID) throws -> TextElement? {
        guard let open = openTexts[id], notebook.pages.contains(where: { $0.id == open.page }) else { return nil }
        guard try content(for: open.page).elements.contains(.text(open.saved)) else { openTexts[id] = nil; return open.saved }
        try apply(open.original.map { .update([.text($0)]) } ?? .remove([id]), to: open.page, undoable: false)
        openTexts[id] = nil
        return nil
    }

    /// Changes the cached page in place, so a pen stroke doesn't copy a page of 5,000. Returns what reverses it.
    func applyElements(_ diff: ElementDiff, to pageID: PageInfo.ID) -> UndoOp {
        let insert = diff.removed.map { p in
            IDDiff.Insert(element: p.element, after: p.index > 0 ? cache[pageID]!.elements[p.index - 1].id : nil, index: p.index)
        }
        var dirty = CGRect.null
        for p in diff.removed { dirty = dirty.union(p.element.bounds) }
        for p in diff.inserted { dirty = dirty.union(p.element.bounds) }
        diff.apply(to: &cache[pageID]!.elements)
        dirtyPages.insert(pageID)
        if let index = pageIndex(of: pageID) { notebook.touchPage(at: index) }
        bumpPageRevision(pageID, dirtyRect: dirty.isNull ? nil : dirty.insetBy(dx: -2, dy: -2))
        return .elements(page: pageID, IDDiff(remove: diff.inserted.map(\.element), insert: insert, whole: diff.whole ? true : nil))
    }

    /// An element edit and the page's links as one undo step: a lasso move or resize carries the links inside it
    /// (`PageEditing.links`). Links are cleaned like `setLinks`.
    public func apply(_ edit: PageEdit, to pageID: PageInfo.ID, links: [PageLink]) throws {
        let page = try livePage(pageID)
        let diff = ElementDiff(edit, on: try content(for: pageID).elements)
        let links = Self.cleaned(links)
        var ops: [Change] = []
        if !diff.isEmpty { ops.append(.elements(pageID, diff)) }
        if links != page.links { ops.append(.pageLinks(pageID, links)) }
        if ops.count == 1 { try self.edit(ops[0]) } else { try self.edit(ops) }
    }

    /// "Move to page" (V3.5 N3): moves elements from one live page to another as one undo step. They land
    /// on the target with new ids, like cut and paste: the source keeps the old ids as removed (sync tombstones
    /// are per page), so a concurrent edit of the old element on another device can never leave one id live on
    /// two pages. They land on top of the target page, in their old positions (ink past the target's edge
    /// is reported by `PageRotation.offPageElements`, never dropped). The links anchored inside the moved
    /// bounds go with them (ADR-019), keeping their ids and rects. Returns how many elements moved;
    /// 0 (and no undo entry) when there is nothing to move or the pages are the same.
    @discardableResult
    public func moveElements(_ ids: Set<UUID>, from source: PageInfo.ID, to target: PageInfo.ID) throws -> Int {
        guard source != target else { return 0 }
        let sourcePage = try livePage(source), targetPage = try livePage(target)
        let sourceElements = try content(for: source).elements
        let moved = sourceElements.filter { ids.contains($0.id) }
        guard !moved.isEmpty else { return 0 }
        let bounds = moved.reduce(CGRect.null) { $0.union($1.bounds) }
        let carried = sourcePage.links.filter { PageEditing.isCarried($0, by: bounds) }
        var ops: [Change] = [.elements(source, ElementDiff(.remove(moved.map(\.id)), on: sourceElements))]
        let add = ElementDiff(.add(moved.map { $0.withNewID() }), on: try content(for: target).elements)
        if !add.isEmpty { ops.append(.elements(target, add)) }
        if !carried.isEmpty {
            let carriedIDs = Set(carried.map(\.id))
            ops.append(.pageLinks(source, sourcePage.links.filter { !carriedIDs.contains($0.id) }))
            ops.append(.pageLinks(target, Self.cleaned(targetPage.links + carried)))
        }
        try edit(ops)
        return moved.count
    }

    /// Commit words without silently overwriting another edit. Deleted elements
    /// are re-added; a deleted page gets a recovery page. Concurrent text changes
    /// survive as separate boxes, while geometry/colour changes are kept in place.
    @discardableResult
    public func commitTextDraft(_ draft: TextElement, on pageID: UUID, original: TextElement?) throws -> (pageID: UUID, recoveredPage: Bool) {
        let original = try withdrawOpenText(draft.id) ?? original
        var draft = draft, target = pageID
        let recovered = !notebook.pages.contains { $0.id == pageID }
        if recovered {
            guard !draft.text.isEmpty || draft.fillColor != nil else { return (pageID, false) }
            target = try addPage().id
        }
        let existing = try content(for: target).elements.first { $0.id == draft.id }
        if case .text(let current) = existing, let baseline = original, current != baseline {
            // Words and runs are one value (their offsets index the words), as in the sync text register.
            let changedHere = current.text != baseline.text || current.runs != baseline.runs
            if changedHere && (current.text != draft.text || current.runs != draft.runs) && (draft.text != baseline.text || draft.runs != baseline.runs) {
                guard !draft.text.isEmpty || draft.fillColor != nil else { return (target, recovered) }
                draft = draft.copy()
            } else {
                draft.frame = current.frame
                if draft.color == baseline.color { draft.color = current.color }
                if draft.fillColor == baseline.fillColor { draft.fillColor = current.fillColor }
                if draft.fontSize == baseline.fontSize { draft.fontSize = current.fontSize }
                if draft.text == baseline.text && draft.runs == baseline.runs { draft.text = current.text; draft.runs = current.runs }
            }
        }
        if !draft.text.isEmpty || draft.fillColor != nil {
            if existing != .text(draft) {
                let exists = try content(for: target).elements.contains { $0.id == draft.id }
                try apply(exists ? .update([.text(draft)]) : .add([.text(draft)]), to: target)
            }
        } else if existing != nil { try apply(.remove([draft.id]), to: target) }
        return (target, recovered)
    }

    /// Drops cached content for pages not in `keeping`. Unsaved pages stay cached.
    public func trimCache(keeping: Set<PageInfo.ID>) {
        let kept = cache.filter { keeping.contains($0.key) || dirtyPages.contains($0.key) }
        let dropped = Set(cache.keys).subtracting(kept.keys)
        for id in dropped { cacheExits[id, default: 0] &+= 1 }
        writer.forget(dropped)
        cache = kept
    }

    // MARK: Pages

    /// `index` nil = append. `paper` nil = the notebook's default (e.g. a template from `PaperStyle.catalog`).
    @discardableResult
    public func addPage(at index: Int? = nil, paper: PaperStyle? = nil, size: PageSize? = nil, backing: PDFPageRef? = nil) throws -> PageInfo {
        let page = PageInfo(size: size ?? notebook.defaultPageSize, paper: paper ?? notebook.defaultPaper, pdfBacking: backing)
        try edit(.insertPage(page, at: index ?? notebook.pages.count, content: nil))
        return page
    }

    public func removePage(_ pageID: PageInfo.ID) throws {
        _ = try livePage(pageID)
        try edit(.removePage(pageID))
    }

    public func movePage(from source: Int, to destination: Int) throws {
        guard notebook.pages.indices.contains(source) else { return }
        try edit(.movePage(from: source, to: destination))
    }

    @discardableResult
    public func duplicatePage(_ pageID: PageInfo.ID) throws -> PageInfo { try duplicatePages([pageID])[0] }

    // MARK: Several pages at once (T5 Manage pages, B11). Each is one undo step; sync sees ordinary page changes.

    /// Moves `pageIDs` (kept in page order) as one block to the insertion gap `gap` (`PageArrangement`). Returns
    /// false when nothing moved. Unknown ids throw and change nothing.
    @discardableResult
    public func movePages(_ pageIDs: [PageInfo.ID], toGap gap: Int) throws -> Bool {
        let moving = Set(try livePages(pageIDs).map(\.id))
        let moves = PageArrangement.moves(notebook.pages.map(\.id), moving: moving, gap: gap)
        return try edit(moves.map { .movePage(from: $0.from, to: $0.to) })
    }

    /// Inserts a copy of each page right after it, one undo step. Copied elements and links get new ids; tags are copied
    /// (ADR-019). Returns the copies in page order. Repeated ids count once; unknown ids throw and change nothing.
    @discardableResult
    public func duplicatePages(_ pageIDs: [PageInfo.ID]) throws -> [PageInfo] {
        var ops: [Change] = [], copies: [PageInfo] = []
        for page in try livePages(pageIDs) {
            let copy = Self.copyInfo(page)
            let elements = try content(for: page.id).elements.map { $0.withNewID() }
            // Each earlier copy shifts this original one place down.
            ops.append(.insertPage(copy, at: pageIndex(of: page.id)! + 1 + copies.count, content: PageContent(pageID: copy.id, elements: elements)))
            copies.append(copy)
        }
        try edit(ops)
        return copies
    }

    /// Deletes several pages as one undo step (each goes to sync's trash, as `removePage`). A notebook keeps at
    /// least one page: deleting every page throws `StorageError.lastPage` and changes nothing.
    public func removePages(_ pageIDs: [PageInfo.ID]) throws {
        let pages = try livePages(pageIDs)
        guard pages.isEmpty || pages.count < notebook.pages.count else { throw StorageError.lastPage }
        try edit(pages.map { .removePage($0.id) })
    }

    /// Bookmarks (untitled; titles are kept) or un-bookmarks several pages, one undo step. Pages already in that
    /// state are skipped.
    public func setBookmarked(_ on: Bool, forPages pageIDs: [PageInfo.ID]) throws {
        try edit(try livePages(pageIDs).filter { ($0.bookmark != nil) != on }.map { .page($0.id, .bookmark(on ? "" : nil)) })
    }

    /// Inserts one page per PDF page at `index` (nil = append), as a single undo step.
    /// The bytes are stored once, unchanged; nothing is rendered. Bad data throws `PDFError` and changes nothing.
    /// For small PDFs already in memory; picked files go through `preparePDF`.
    @discardableResult
    public func insertPDFPages(data: Data, at index: Int? = nil) throws -> [PageInfo] {
        let sizes = try PDFSupport.pageSizes(data)
        return try insertPDFPages(PreparedPDF(asset: try Layout.stageAsset(data, kind: .pdf, in: packageURL), sizes: sizes), at: index)
    }

    /// Step 1 of inserting a picked PDF, off the main actor: copies it into this notebook's assets under a temp name,
    /// hashes and checks it. The notebook doesn't change, and dropping the result removes the copy.
    public func preparePDF(at url: URL) async throws -> PreparedPDF {
        guard !isDeleted else { throw StorageError.notebookDeleted(notebook.id) }
        return try await PreparedPDF.read(url, into: packageURL)
    }

    /// Step 2: the pages go in after `pageID` (nil: at the end), wherever that page is by now; deleted meanwhile, where
    /// it was.
    @discardableResult
    public func insertPDFPages(_ pdf: PreparedPDF, after pageID: PageInfo.ID?) throws -> [PageInfo] {
        try insertPDFPages(pdf, at: pageID.map { id in notebook.pages.firstIndex { $0.id == id }.map { $0 + 1 } ?? slotForTrashed(id) })
    }

    private func insertPDFPages(_ pdf: PreparedPDF, at index: Int?) throws -> [PageInfo] {
        _ = try addAsset(pdf.asset)
        let start = min(max(index ?? notebook.pages.count, 0), notebook.pages.count)
        let pages = pdf.pages()
        try edit(pages.enumerated().map { .insertPage($1, at: start + $0, content: nil) })
        return pages
    }

    /// Bundle import (`LibraryStore.importBundle`): appends pages with their content as one tracked step, stamped
    /// like duplicated pages. No undo entry and no history baseline: there is nothing before it to go back to.
    func appendImportedPages(_ pages: [(PageInfo, PageContent?)]) throws {
        let start = notebook.pages.count
        try syncEdit(.batch(pages.enumerated().map { .insertPage($1.0, at: start + $0, content: $1.1) }))
    }

    /// A change stamped and sent like an edit, with no undo entry (import, a stale prune's copies).
    func syncEdit(_ change: Change) throws {
        _ = try tracked(change.contentPages) { try self.perform(change, &$0) }
    }

    public func setTitle(_ title: String) throws {
        guard title != notebook.title else { return }
        try edit(.title(title))
    }

    /// Changes one page's template without changing the notebook's defaults.
    public func setPaper(_ paper: PaperStyle, for pageID: PageInfo.ID) throws { try setPaper(paper, forPages: [pageID]) }

    /// Applies one template to several live pages as a single undo step. Unknown ids throw and change nothing;
    /// pages that already have it are skipped.
    public func setPaper(_ paper: PaperStyle, forPages pageIDs: [PageInfo.ID]) throws {
        try edit(try livePages(pageIDs).filter { $0.paper != paper }.map { .page($0.id, .paper(paper)) })
    }

    /// "Rotate page" (ADR-028): turns live pages a quarter turn, clockwise or not, as one undo step. The page's width
    /// and height swap; its strokes, text boxes, images and link anchors turn with it (text and images stay upright);
    /// a PDF behind it turns through `PDFPageRef.rotation`. Links from other pages of this notebook that point at a
    /// spot on a turned page follow that spot. Unknown ids throw and change nothing; repeated ids count once.
    /// Coordinates land on a 1/1024 pt grid, so four turns give back identical content (`PageRotation`).
    public func rotatePages(_ pageIDs: [PageInfo.ID], clockwise: Bool) throws {
        try rotatePages(pageIDs, quarterTurns: clockwise ? 1 : 3)
    }

    /// `rotatePages(_:clockwise:)` by any number of clockwise quarter turns (2 = a half turn, negative = the other
    /// way), still one undo step and one stamp. A multiple of 4 changes nothing (after checking the ids).
    public func rotatePages(_ pageIDs: [PageInfo.ID], quarterTurns: Int) throws {
        let turns: Int = PageRotation.normalized(quarterTurns)
        let pages = try livePages(pageIDs)
        guard !pages.isEmpty, turns != 0 else { return }
        var ops: [Change] = []
        for page in pages {
            let elements = try content(for: page.id).elements
            let turned = elements.map { PageRotation.turned($0, in: page.size, quarterTurns: turns) }
            let diff = ElementDiff(from: elements, to: turned)
            if !diff.isEmpty { ops.append(.elements(page.id, diff)) }
            ops.append(.page(page.id, .shape(PageShape(page).turned(turns, hasPDF: page.pdfBacking != nil))))
        }
        let sizes = Dictionary(pages.map { ($0.id, $0.size) }, uniquingKeysWith: { first, _ in first })
        // Link anchors on turned pages, and link targets (in this notebook) that point at a spot on a turned page.
        for page in notebook.pages {
            let links = page.links.map { link in
                var out = link
                if let size = sizes[page.id] { out.rect = PageRotation.turned(link.rect, in: size, quarterTurns: turns) }
                if link.target.notebookID == notebook.id, let target = link.target.pageID, let size = sizes[target], let rect = link.target.rect {
                    out.target.rect = PageRotation.turned(rect, in: size, quarterTurns: turns)
                }
                return out
            }
            let cleaned = Self.cleaned(links)
            if cleaned != page.links { ops.append(.pageLinks(page.id, cleaned)) }
        }
        try edit(ops)
    }

    /// "Some ink is outside this page" (ADR-028): turns the elements a turn left off the page (`PageRotation
    /// .offPageElements`) as if they were written before the page turned `quarterTurns` clockwise
    /// (`PageRotation.fittingTurns` lists the ones that fit). One undo step; an ordinary edit, so every device gets the
    /// same result. Ink on the page is not touched. Returns how many elements moved (0 = nothing was off the page).
    @discardableResult
    public func bringInkOntoPage(_ pageID: PageInfo.ID, quarterTurns: Int) throws -> Int {
        let page = try livePage(pageID)
        let q = PageRotation.normalized(quarterTurns)
        let elements = try content(for: pageID).elements
        let off = Set(PageRotation.offPageElements(elements, page: page))
        guard q != 0, !off.isEmpty else { return 0 }
        let moved = elements.filter { off.contains($0.id) }.map { PageRotation.broughtBack($0, page: page.size, quarterTurns: q) }
        try apply(.update(moved), to: pageID)
        return moved.count
    }

    /// Bookmarks a live page (`title` "" = untitled) or clears its bookmark (nil). Undoable and synced like page
    /// tags; not versioned by page history. List them with `notebook.bookmarkedPages`.
    public func setBookmark(_ title: String?, forPage pageID: PageInfo.ID) throws {
        let page = try livePage(pageID)
        guard page.bookmark != title else { return }
        try edit(.page(pageID, .bookmark(title)))
    }

    /// A live page's own tags. Undoable and synced; not versioned by page history (ADR-010).
    public func setTags(_ tagIDs: Set<Tag.ID>, forPage pageID: PageInfo.ID) throws {
        let page = try livePage(pageID)
        guard page.tagIDs != tagIDs else { return }
        try edit(.pageTags(pageID, tagIDs))
    }

    /// A live page's links. Duplicate ids: the last one wins. Stored sorted by id, so a local edit and a merged
    /// copy produce the same bytes. Undoable and synced; a lasso move carries links with `apply(_:to:links:)`.
    /// JSON can't hold NaN or infinity: a link with a non-finite anchor is dropped, and a non-finite target rect becomes nil.
    public func setLinks(_ links: [PageLink], forPage pageID: PageInfo.ID) throws {
        let page = try livePage(pageID)
        let links = Self.cleaned(links)
        guard page.links != links else { return }
        try edit(.pageLinks(pageID, links))
    }

    static func cleaned(_ links: [PageLink]) -> [PageLink] {
        func finite(_ r: CGRect) -> Bool { [r.minX, r.minY, r.width, r.height].allSatisfy(\.isFinite) }
        return Dictionary(links.compactMap { l -> (UUID, PageLink)? in
            guard finite(l.rect) else { return nil }
            var l = l
            if let r = l.target.rect, !finite(r) { l.target.rect = nil }
            return (l.id, l)
        }, uniquingKeysWith: { _, b in b }).values.sorted { UUID.precedes($0.id, $1.id) }
    }

    /// Not undoable: library-level changes (favorite, folders, trash) made while the notebook is open.
    func updateMetadata(_ change: (inout Notebook) -> Void) {
        let before = notebook
        change(&notebook)
        guard notebook != before else { return }
        noteChange()
        tracker?.didApply(self, before: before, elements: [])
    }

    /// Reopened while the store kept it. Not an edit: the next save writes it, as after a normal open.
    func noteOpened(at date: Date) { notebook.lastOpenedAt = date }

    func markDeleted() { isDeleted = true; captureQueue.removeAll(); writer.invalidate() }

    // MARK: Sync hooks (no undo entries)

    func syncSetNotebook(_ n: Notebook) {
        notebook = n
        pageIndexDirty = true
        noteChange()
    }

    /// Raises one page's sync content stamp in place without copying `notebook.pages`.
    func syncRaisePageContent(_ pageID: UUID, stamp: Stamp) {
        notebook.sync?.pages[pageID]?.content = stamp
        if notebook.deletedAt != nil { notebook.deriveDeletedAt() }
        noteChange()
    }

    /// Tombstone GC (ADR-024): pages already gone from `notebook.sync`. Their files and history go at the next save,
    /// through the writer.
    func syncForgetPages(_ ids: Set<PageInfo.ID>) {
        for id in ids { cache[id] = nil; dirtyPages.remove(id); clocks[id] = nil; pageRevisions[id] = nil; pureAppendFromCount[id] = nil }
        captureQueue.removeAll { ids.contains($0.pageID) }
        removedPages.formUnion(ids)
        noteChange()
    }

    /// Mutates a cached page in place (no copy of a 5k-element page) and marks it dirty. nil if not cached.
    func syncUpdateContent<R>(_ pageID: PageInfo.ID, _ body: (inout PageContent) throws -> R) rethrows -> R? {
        guard cache[pageID] != nil else { return nil }
        dirtyPages.insert(pageID)
        noteChange()
        return try body(&cache[pageID]!)
    }

    /// Called after a sync merge changes pages so SwiftUI page views watching `pageRevision` reload.
    func noteSyncPagesChanged(_ pageIDs: Set<UUID>) {
        for id in pageIDs { pureAppendFromCount[id] = nil; bumpPageRevision(id) }
    }

    func cachedContent(_ pageID: PageInfo.ID) -> PageContent? { cache[pageID] }

    // MARK: Save

    private var needsSave: Bool { hasUnsavedChanges || !captureQueue.isEmpty || undoDirty }

    /// Writes dirty pages, then notebook.json, then deletes removed pages' files. Free when nothing changed.
    /// Deleting last means a crash or failed write leaves at worst an orphan file, never a listed page without its file.
    public func save() throws {
        guard needsSave else { return }
        guard !isDeleted else { throw StorageError.notebookDeleted(notebook.id) }
        let timing = Signposts.begin("save")
        // Pending record keys first, like an outbox: a crash after this resends, never forgets.
        try tracker?.persist()
        let snapshot = saveSnapshot(routine: false)
        defer { noteHistoryError() }
        finishSave(snapshot, try writer.write(snapshot))
        timing?.end()
    }

    /// Snapshot on the owning actor; encoding and atomic file writes run off it.
    /// A newer edit keeps its dirty flag. A caller that arrives while a write is in flight
    /// waits for it, then saves whatever changed meanwhile, so returning always means "saved".
    public func saveInBackground() async throws {
        while let pendingSave { try await pendingSave.value }
        guard needsSave else { return }
        let t = now()
        if await loadPagesToCapture(where: { t.timeIntervalSince($0.lastCapture) >= Self.interval }) {
            while let pendingSave { try await pendingSave.value }   // another save may have begun meanwhile
            guard needsSave else { return }
        }
        guard !isDeleted else { throw StorageError.notebookDeleted(notebook.id) }
        let timing = Signposts.begin("save.background")
        try tracker?.persist()
        let snapshot = saveSnapshot(routine: true), writer = writer
        let task = Task { @MainActor in
            defer { pendingSave = nil; noteHistoryError() }
            let result = try await Task.detached(priority: .utility) { try writer.write(snapshot) }.value
            let current = finishSave(snapshot, result, notify: false)
            if current && snapshot.notebookDirty { await onBackgroundSave(snapshot.notebook) }
        }
        pendingSave = task
        try await task.value
        timing?.end()
    }

    /// `routine` (background saves only): also queues `.interval` post-images and lets the writer run GC.
    private func saveSnapshot(routine: Bool) -> NotebookSaveSnapshot {
        let t = now()
        if routine {
            captureChanged(.interval, at: t) { t.timeIntervalSince($0.lastCapture) >= Self.interval }
        }
        // Every dirty page is written, including sync-trashed and not-yet-listed ones. Removed pages'
        // files are deleted unless sync still holds them (trashed pages keep their files).
        let live = Set(notebook.pages.map(\.id)), synced = notebook.sync?.pages
        let removed = removedPages.filter { !live.contains($0) && synced?[$0] == nil }
        let undo = UndoSnapshot(notebook: notebook.id, undo: undoSteps, redo: redoSteps, budget: undoFileBudget, whole: undoWhole)
        return NotebookSaveSnapshot(package: packageURL, notebook: notebook, notebookDirty: hasUnsavedChanges, generation: generation,
            pages: dirtyPages.subtracting(removed).compactMap { cache[$0] }, removed: removed,
            captures: captureQueue, routine: routine, now: t, undo: undoDirty ? undo : nil, undoVersion: undoVersion,
            appendStart: pureAppendFromCount)
    }

    @discardableResult
    private func finishSave(_ snapshot: NotebookSaveSnapshot, _ result: WriteResult, notify: Bool = true) -> Bool {
        if case .written(let pages, let captured) = result {
            #if DEBUG
            pageWriteCount += pages
            #endif
            // Confirmed captures leave the queue whatever the generation: they are on disk.
            if !captured.isEmpty { captureQueue.removeAll { captured.contains($0.id) } }
        }
        // undo.json was written for that version of the stacks. After a failure they stay unwritten, so the store keeps
        // the document when its tab closes, and the next save tries again.
        if case .written = result, let undo = snapshot.undo, writer.undoError == nil {
            undoSavedVersion = max(undoSavedVersion, snapshot.undoVersion)
            if undo.whole { undoWhole = false }
        }
        guard !isDeleted, generation == snapshot.generation else { return false }
        dirtyPages.removeAll()
        removedPages.removeAll()
        pureAppendFromCount.removeAll()
        hasUnsavedChanges = false
        // A stale save must publish neither old metadata nor newer, unsaved metadata.
        if notify && snapshot.notebookDirty { onSave(notebook) }
        return true
    }

    private func noteHistoryError() {
        let open = writer.currentHistoryErrors.sorted { UUID.precedes($0.key, $1.key) }
        let new = open.filter { reportedHistoryErrors[$0.key] != $0.value.cause }
        reportedHistoryErrors = Dictionary(uniqueKeysWithValues: open.map { ($0.key, $0.value.cause) })
        // Nothing new: stay on the page shown while it is still failing.
        let shown = new.last ?? open.first { $0.key == shownHistoryErrorPage } ?? open.last
        shownHistoryErrorPage = shown?.key
        if shown?.value.message != lastHistoryError { lastHistoryError = shown?.value.message }
        for e in new { onHistoryError?(e.value.message) }
    }

    // MARK: Assets

    /// Stores the bytes under their SHA-256. Importing the same file twice stores it once.
    /// Written immediately (not on save) so it can be shown right away; assets are never modified.
    public func addAsset(_ data: Data, kind: AssetRef.Kind) throws -> AssetRef {
        guard !isDeleted else { throw StorageError.notebookDeleted(notebook.id) }
        return try Layout.storeAsset(data, kind: kind, in: packageURL)
    }

    /// `addAsset` with the hash and the write off the main actor; `addAsset(_: StagedAsset)` finishes it. Dropped before
    /// that, it leaves nothing.
    public func stageAsset(_ data: Data, kind: AssetRef.Kind) async throws -> StagedAsset {
        guard !isDeleted else { throw StorageError.notebookDeleted(notebook.id) }
        let package = packageURL
        return try await Task.detached(priority: .userInitiated) { try Layout.stageAsset(data, kind: kind, in: package) }.value
    }

    public func addAsset(_ staged: StagedAsset) throws -> AssetRef {
        guard !isDeleted else { throw StorageError.notebookDeleted(notebook.id) }
        try staged.commit()
        return staged.ref
    }

    /// `addAsset` for a file that may be large: copied and hashed in pieces, never loaded whole.
    func addAsset(fileAt url: URL, kind: AssetRef.Kind) throws -> AssetRef {
        guard !isDeleted else { throw StorageError.notebookDeleted(notebook.id) }
        return try Layout.storeAsset(fileAt: url, kind: kind, in: packageURL)
    }

    public func assetURL(_ id: AssetRef.ID) -> URL {
        Layout.assetsDir(packageURL).appending(path: id)
    }
}

/// A resolved edit: elements removed at their old indices, then elements inserted at their new ones.
struct ElementDiff {
    struct Placed { var index: Int; var element: CanvasElement }

    /// Ascending indices into the elements before the edit.
    var removed: [Placed] = []
    /// Ascending indices into the elements after the edit.
    var inserted: [Placed] = []
    /// A replace (the pixel eraser splitting a stroke into pieces): undo and redo take its removed and added ids as
    /// one unit, never piece by piece (`IDDiff.whole`).
    var whole = false

    var isEmpty: Bool { removed.isEmpty && inserted.isEmpty }

    init(removed: [Placed], inserted: [Placed]) {
        self.removed = removed
        self.inserted = inserted
    }

    /// Goes through the page at most once. Taking out and putting back one by one moves everything behind each element,
    /// which adds up for a large selection on a full page.
    func apply(to elements: inout [CanvasElement]) {
        // New values in the same places: a move, a resize, another colour.
        if removed.count == inserted.count, zip(removed, inserted).allSatisfy({ $0.index == $1.index }) {
            for p in inserted { elements[p.index] = p.element }
            return
        }
        // A pen stroke: nothing else on the page is touched.
        if removed.isEmpty, inserted.first?.index == elements.count {
            elements.append(contentsOf: inserted.map(\.element))
            return
        }
        var out: [CanvasElement] = []
        out.reserveCapacity(elements.count - removed.count + inserted.count)
        var gone = removed[...], new = inserted[...]
        func putNew() {
            while let p = new.first, p.index == out.count { out.append(p.element); new.removeFirst() }
        }
        for (i, element) in elements.enumerated() {
            if gone.first?.index == i { gone.removeFirst(); continue }
            putNew()
            out.append(element)
        }
        putNew()
        elements = out
    }

    /// The edit that turns `old` into `new`. Kept: ids in both with the same value (equal refs, never `==`),
    /// along one longest run already in target order. Everything else is removed or inserted.
    init(from old: [CanvasElement], to new: [CanvasElement]) {
        var target: [UUID: Int] = [:]
        for (j, e) in new.enumerated() where target[e.id] == nil { target[e.id] = j }
        let pairs = old.indices.compactMap { i in target[old[i].id].flatMap { j in ElementBlob.same(old[i], new[j]) ? (i, j) : nil } }
        let keep = longestIncreasing(pairs.map(\.1), by: <).map { pairs[$0] }
        let keptOld = Set(keep.map(\.0)), keptNew = Set(keep.map(\.1))
        removed = old.indices.filter { !keptOld.contains($0) }.map { Placed(index: $0, element: old[$0]) }
        inserted = new.indices.filter { !keptNew.contains($0) }.map { Placed(index: $0, element: new[$0]) }
    }

    init(_ edit: NotebookDocument.PageEdit, on elements: [CanvasElement]) {
        func placed(_ ids: [UUID]) -> [Placed] {
            let ids = Set(ids)
            return elements.enumerated().filter { ids.contains($0.element.id) }.map { Placed(index: $0.offset, element: $0.element) }
        }
        func appended(_ new: [CanvasElement], at start: Int) -> [Placed] {
            new.enumerated().map { Placed(index: start + $0.offset, element: $0.element) }
        }
        switch edit {
        case .add(let new):
            inserted = appended(new, at: elements.count)
        case .remove(let ids):
            removed = placed(ids)
        case .replace(let ids, let new):
            removed = placed(ids)
            inserted = appended(new, at: removed.first?.index ?? elements.count)
            whole = !removed.isEmpty && !inserted.isEmpty
        case .update(let new):
            let byID = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
            for (i, old) in elements.enumerated() {
                guard let value = byID[old.id] else { continue }
                removed.append(Placed(index: i, element: old))
                inserted.append(Placed(index: i, element: value))
            }
        }
    }
}

extension CanvasElement {
    /// A copy with a new id (paste, duplicate). Strokes keep `startedAt`, so audio replay still lines up.
    public func withNewID() -> CanvasElement {
        switch self {
        case .stroke(let s): .stroke(Stroke(tool: s.tool, color: s.color, width: s.width, points: s.points, penStyle: s.penStyle, lineStyle: s.lineStyle,
                                            startedAt: s.startedAt))
        case .text(let t): .text(t.copy())
        case .image(let i): .image(ImageElement(frame: i.frame, assetID: i.assetID))
        }
    }
}
