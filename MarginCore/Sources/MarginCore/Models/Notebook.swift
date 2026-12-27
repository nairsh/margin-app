import Foundation

public struct Notebook: Identifiable, Codable, Hashable, Sendable {
    /// Bump when the stored shape changes incompatibly. A file of any other version is refused (ADR-005); nothing
    /// is upgraded.
    static let currentFormatVersion = 7

    public let id: UUID
    var formatVersion: Int
    public var title: String
    /// Ordered. A page's number is its index here.
    public private(set) var pages: [PageInfo]
    /// Used for new pages.
    public var defaultPageSize: PageSize
    public var defaultPaper: PaperStyle
    public var coverColor: ColorRGBA
    /// A notebook can live in several folders. Empty = top level.
    public var folderIDs: Set<Folder.ID>
    public var tagIDs: Set<Tag.ID>
    public var isFavorite: Bool
    public var createdAt: Date
    public var modifiedAt: Date
    var lastOpenedAt: Date?
    /// Non-nil = in Recently Deleted, still recoverable.
    public var deletedAt: Date?
    /// Sync stamps and trashed pages. nil only for a notebook built in memory (tests); set by `SyncTracker.didCreate`.
    var sync: NotebookSyncMeta? = nil

    /// Sync materializes the live page list from its order keys.
    mutating func setPagesForSync(_ p: [PageInfo]) { pages = p }

    public init(
        id: UUID = UUID(),
        title: String,
        defaultPageSize: PageSize = .a4,
        defaultPaper: PaperStyle = .blank,
        coverColor: ColorRGBA = .black,
        createdAt: Date = .now
    ) {
        self.id = id
        self.formatVersion = Self.currentFormatVersion
        self.title = title
        self.pages = []
        self.defaultPageSize = defaultPageSize
        self.defaultPaper = defaultPaper
        self.coverColor = coverColor
        self.folderIDs = []
        self.tagIDs = []
        self.isFavorite = false
        self.createdAt = createdAt
        self.modifiedAt = createdAt
    }

    /// Inserts a page using the notebook defaults. `index` nil = append.
    @discardableResult
    public mutating func addPage(at index: Int? = nil) -> PageInfo {
        let page = PageInfo(size: defaultPageSize, paper: defaultPaper)
        insertPage(page, at: index)
        return page
    }

    public mutating func insertPage(_ page: PageInfo, at index: Int? = nil) {
        pages.insert(page, at: min(max(index ?? pages.count, 0), pages.count))
        modifiedAt = .now
    }

    public mutating func movePage(from source: Int, to destination: Int) {
        guard pages.indices.contains(source) else { return }
        let page = pages.remove(at: source)
        pages.insert(page, at: min(max(destination, 0), pages.count))
        modifiedAt = .now
    }

    @discardableResult
    public mutating func removePage(id: PageInfo.ID) -> PageInfo? {
        guard let i = pages.firstIndex(where: { $0.id == id }) else { return nil }
        modifiedAt = .now
        return pages.remove(at: i)
    }

    mutating func updatePage(_ page: PageInfo) {
        guard let i = pages.firstIndex(where: { $0.id == page.id }) else { return }
        pages[i] = page
        pages[i].modifiedAt = .now
        modifiedAt = .now
    }

    /// O(1) timestamp bump at a known page index without scanning `pages` or replacing the struct.
    mutating func touchPage(at index: Int) {
        guard pages.indices.contains(index) else { return }
        let now = Date.now
        pages[index].modifiedAt = now
        modifiedAt = now
    }

    /// Live bookmarked pages, in page order.
    public var bookmarkedPages: [PageInfo] { pages.filter { $0.bookmark != nil } }

    /// PDF page index → the live page drawn on it, for one PDF asset (outline taps, `PDFOutline`).
    /// A PDF page shown twice (a duplicated page) maps to the first one in page order.
    public func pages(forPDF assetID: AssetRef.ID) -> [Int: PageInfo.ID] {
        var out: [Int: PageInfo.ID] = [:]
        for p in pages { if let ref = p.pdfBacking, ref.assetID == assetID, out[ref.pageIndex] == nil { out[ref.pageIndex] = p.id } }
        return out
    }

    /// A page in sync's trash.
    func trashedPage(_ id: UUID) -> PageInfo? { sync?.trashedPages.first { $0.id == id } }

    /// A live or trashed page.
    func anyPage(_ id: UUID) -> PageInfo? { pages.first { $0.id == id } ?? trashedPage(id) }

    /// Changes a live or trashed page. Live pages get modifiedAt like `updatePage`. False if not found.
    @discardableResult
    mutating func updateAnyPage(_ id: UUID, _ change: (inout PageInfo) -> Void) -> Bool {
        if let i = pages.firstIndex(where: { $0.id == id }) {
            var p = pages[i]
            change(&p)
            if p != pages[i] { updatePage(p) }
            return true
        }
        guard let i = sync?.trashedPages.firstIndex(where: { $0.id == id }) else { return false }
        change(&sync!.trashedPages[i])
        return true
    }

    /// Strips a deleted tag from the notebook, its live pages and its trashed pages. Leaves dates alone:
    /// a library-level change, like notebook tags.
    mutating func removeTagEverywhere(_ id: Tag.ID) {
        tagIDs.remove(id)
        for i in pages.indices where pages[i].tagIDs.contains(id) { pages[i].tagIDs.remove(id) }
        for i in sync?.trashedPages.indices ?? 0..<0 where sync!.trashedPages[i].tagIDs.contains(id) { sync!.trashedPages[i].tagIDs.remove(id) }
    }

    /// Takes a tag off the notebook's live pages only (the T1 tag editor's "remove from this document"); the
    /// notebook's own tags and trashed pages are left as they are.
    mutating func removeTagFromPages(_ id: Tag.ID) {
        for i in pages.indices where pages[i].tagIDs.contains(id) { pages[i].tagIDs.remove(id) }
    }

    /// Re-points merged tags (`LibraryStore.applyTagAliases`), on the notebook and every page.
    mutating func replaceTagIDs(_ tags: [Tag.ID: Tag.ID]) {
        func map(_ s: Set<UUID>) -> Set<UUID> { Set(s.map { tags[$0] ?? $0 }) }
        tagIDs = map(tagIDs)
        for i in pages.indices { pages[i].tagIDs = map(pages[i].tagIDs) }
        for i in sync?.trashedPages.indices ?? 0..<0 { sync!.trashedPages[i].tagIDs = map(sync!.trashedPages[i].tagIDs) }
    }
}
