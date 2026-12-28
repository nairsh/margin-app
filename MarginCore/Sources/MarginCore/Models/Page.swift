import Foundation

/// Lightweight page details, kept in the notebook so it opens without loading any ink.
/// The page number is its position in `Notebook.pages`; it is never stored, so
/// reorders on two devices can't produce clashing numbers.
public struct PageInfo: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var size: PageSize
    public var paper: PaperStyle
    /// Set when this page sits on top of an imported PDF page.
    public var pdfBacking: PDFPageRef?
    public var createdAt: Date
    public var modifiedAt: Date
    /// Own tags only (never inherited from the notebook). Derived from `PageMeta.tags` (sync rule M5).
    public var tagIDs: Set<Tag.ID> = []
    /// Links from this page. Sorted by id (`UUID.precedes`), unique by id. Derived from `PageMeta.links` (sync rule M5).
    public var links: [PageLink] = []
    /// nil = not bookmarked; "" = bookmarked without a title. Syncs as one register (`PageMeta.bookmarkS`).
    public var bookmark: String? = nil

    public init(
        id: UUID = UUID(),
        size: PageSize = .a4,
        paper: PaperStyle = .blank,
        pdfBacking: PDFPageRef? = nil,
        createdAt: Date = .now,
        tagIDs: Set<Tag.ID> = [],
        links: [PageLink] = []
    ) {
        self.id = id
        self.size = size
        self.paper = paper
        self.pdfBacking = pdfBacking
        self.createdAt = createdAt
        self.modifiedAt = createdAt
        self.tagIDs = tagIDs
        self.links = links
    }
}

/// Hand-written so an untagged, unlinked, unbookmarked page encodes byte-identically to format v2: the new keys
/// are written only when set, and tags as an array sorted by uuidString (never Set order).
extension PageInfo: Codable {
    private enum CodingKeys: String, CodingKey { case id, size, paper, pdfBacking, createdAt, modifiedAt, tagIDs, links, bookmark }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        size = try c.decode(PageSize.self, forKey: .size)
        paper = try c.decode(PaperStyle.self, forKey: .paper)
        pdfBacking = try c.decodeIfPresent(PDFPageRef.self, forKey: .pdfBacking)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        modifiedAt = try c.decode(Date.self, forKey: .modifiedAt)
        tagIDs = Set(try c.decodeIfPresent([UUID].self, forKey: .tagIDs) ?? [])
        links = try c.decodeIfPresent([PageLink].self, forKey: .links) ?? []
        bookmark = try c.decodeIfPresent(String.self, forKey: .bookmark)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(size, forKey: .size)
        try c.encode(paper, forKey: .paper)
        try c.encodeIfPresent(pdfBacking, forKey: .pdfBacking)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(modifiedAt, forKey: .modifiedAt)
        if !tagIDs.isEmpty { try c.encode(tagIDs.sorted { $0.uuidString < $1.uuidString }, forKey: .tagIDs) }
        if !links.isEmpty { try c.encode(links, forKey: .links) }
        try c.encodeIfPresent(bookmark, forKey: .bookmark)
    }
}

/// The heavy part of a page, loaded on demand. Array order is draw order (last on top).
public struct PageContent: Codable, Hashable, Sendable {
    public let pageID: PageInfo.ID
    public var elements: [CanvasElement]
    /// Sync stamps and removed elements. nil in a page never written by the document; synthesized on load.
    var sync: PageSyncMeta? = nil

    public init(pageID: PageInfo.ID, elements: [CanvasElement] = []) {
        self.pageID = pageID
        self.elements = elements
    }

    /// Which parts (`PageRenderer.Part`) draw anything over a PDF. A highlight on a photo or sticky note is ink, and
    /// then that photo or note is there too.
    public var partsOverPDF: (highlights: Bool, ink: Bool) {
        var highlights = false, ink = false
        for element in elements {
            if case .stroke(let s) = element, s.isHighlighter { highlights = true } else { ink = true }
            if highlights, ink { break }
        }
        return (highlights, ink)
    }
}

extension PageInfo {
    /// Highlights lighten dark paper (`PageRenderer`). A PDF page counts as light until it was measured (`PDFBrightness`).
    public var hasDarkPaper: Bool {
        if let pdfBacking { return PDFBrightness.isDark(pdfBacking) ?? false }
        let c = paper.backgroundColor
        return 299 * Int(c.r) + 587 * Int(c.g) + 114 * Int(c.b) < 128_000
    }
}
