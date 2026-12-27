import CoreGraphics
import Foundation

// M6 organisation: page tags, links between pages, smart folders (ADR-010, docs/organisation.md).

// MARK: Links

/// What a link points at. The core never validates it: the target may not have synced here yet.
public struct LinkTarget: Codable, Hashable, Sendable {
    public var notebookID: UUID
    /// nil = the notebook itself.
    public var pageID: PageInfo.ID?
    /// Where to scroll or zoom on the target page, in page points.
    public var rect: CGRect?

    public init(notebookID: UUID, pageID: PageInfo.ID? = nil, rect: CGRect? = nil) {
        self.notebookID = notebookID
        self.pageID = pageID
        self.rect = rect
    }
}

/// A link stored on its source page (`PageInfo.links`). Syncs as one register: a concurrent retarget and
/// anchor move resolve to one whole link.
public struct PageLink: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    /// The tappable anchor on the source page, in page points.
    public var rect: CGRect
    public var target: LinkTarget

    public init(id: UUID = UUID(), rect: CGRect, target: LinkTarget) {
        self.id = id
        self.rect = rect
        self.target = target
    }
}

/// One live page that has tags or links. Stored in `NotebookSummary` (index.bin), rebuilt from notebook.json.
public struct AnnotatedPage: Hashable, Sendable {
    public var pageID: PageInfo.ID
    /// Page number - 1 at the last save.
    public var index: Int
    /// Raw ids: may include deleted tags. Readers filter by live tags.
    public var tagIDs: Set<Tag.ID>
    public var links: [PageLink]
}

public struct Backlink: Hashable, Sendable {
    public var notebookID: UUID
    public var pageID: PageInfo.ID
    public var pageIndex: Int
    /// `link.rect` is the spot on the source page to jump to.
    public var link: PageLink
}

public enum LinkState: Hashable, Sendable {
    /// nil when the target is a whole notebook.
    case ok(pageIndex: Int?)
    /// In Recently Deleted: `LibraryStore.restoreNotebook` brings it back.
    case notebookTrashed
    /// In the notebook's page trash: `NotebookDocument.restoreTrashedPage` brings it back.
    case pageTrashed
    /// The notebook was deleted for good (on any device): nothing will bring it back.
    case purged
    /// Not on this device, and a fetch that started after the last complete one is still under way: it may arrive.
    case notSynced
    /// Not on this device after a complete fetch: a bad id, an imported link into another library, a page whose
    /// tombstone GC collected (ADR-024), or a target its device hasn't uploaded yet (the next fetch fixes that).
    case notFound
    /// A package from a newer app, or corrupt (`LibraryStore.unreadableNotebookIDs`).
    case unreadable
}

// MARK: Queries

public struct PageMatch: Hashable, Sendable {
    public var notebookID: UUID
    public var pageID: PageInfo.ID
    public var pageIndex: Int
    /// The page's own live tags.
    public var tagIDs: Set<Tag.ID>
}

public struct LibraryMatches: Hashable, Sendable {
    /// Newest modified first, like `LibraryStore.notebooks`.
    public var notebooks: [NotebookSummary]
    /// By notebook (same order), then page index.
    public var pages: [PageMatch]
    /// The query has a rule this build doesn't know: nothing is returned rather than a partial result.
    public var needsNewerApp: Bool
}

/// `lastDays` (when set) replaces `from` with now - days × 86,400 s: whole days, not calendar days.
public struct DateRange: Codable, Hashable, Sendable {
    public var from: Date?
    public var to: Date?
    public var lastDays: Int?

    public init(from: Date? = nil, to: Date? = nil, lastDays: Int? = nil) {
        self.from = from
        self.to = to
        self.lastDays = lastDays
    }
}

/// One smart-folder rule. Format rule (ADR-010): never add fields to, or change the meaning of, an existing
/// rule type; a new meaning is a new type name. That is what makes `.unknown` safe without a version bump.
public enum QueryRule: Hashable, Sendable {
    /// At least one of these tags (dead ids ignored).
    case tagsAny(Set<Tag.ID>)
    /// Every one of these live tags; a rule whose ids are all dead matches nothing.
    case tagsAll(Set<Tag.ID>)
    case folder(Folder.ID, includeSubfolders: Bool)
    case favorite(Bool)
    case modified(DateRange)
    case created(DateRange)
    /// Any live page sits on a PDF.
    case hasPDF(Bool)
    /// Text in the search index (typed, handwriting, PDF, title).
    case text(String)
    /// From a newer app: kept as-is on save, matches nothing.
    case unknown(JSONValue)
}

extension QueryRule: Codable {
    private enum K: String, CodingKey { case type, tags, folder, subfolders, value, from, to, lastDays, text }

    /// Never throws for well-formed JSON: an unknown type, or a known type with bad fields, becomes `.unknown`.
    public init(from decoder: Decoder) throws {
        let raw = try JSONValue(from: decoder)
        self = (try? Self.known(decoder)) ?? .unknown(raw)
    }

    private static func known(_ decoder: Decoder) throws -> QueryRule {
        let c = try decoder.container(keyedBy: K.self)
        func range() throws -> DateRange {
            DateRange(from: try c.decodeIfPresent(Date.self, forKey: .from), to: try c.decodeIfPresent(Date.self, forKey: .to),
                      lastDays: try c.decodeIfPresent(Int.self, forKey: .lastDays))
        }
        switch try c.decode(String.self, forKey: .type) {
        case "tagsAny": return .tagsAny(Set(try c.decode([UUID].self, forKey: .tags)))
        case "tagsAll": return .tagsAll(Set(try c.decode([UUID].self, forKey: .tags)))
        case "folder": return .folder(try c.decode(UUID.self, forKey: .folder), includeSubfolders: try c.decode(Bool.self, forKey: .subfolders))
        case "favorite": return .favorite(try c.decode(Bool.self, forKey: .value))
        case "modified": return .modified(try range())
        case "created": return .created(try range())
        case "hasPDF": return .hasPDF(try c.decode(Bool.self, forKey: .value))
        case "text": return .text(try c.decode(String.self, forKey: .text))
        default: throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "unknown rule type")
        }
    }

    public func encode(to encoder: Encoder) throws {
        if case .unknown(let v) = self { return try v.encode(to: encoder) }
        var c = encoder.container(keyedBy: K.self)
        func sorted(_ ids: Set<UUID>) -> [UUID] { ids.sorted { $0.uuidString < $1.uuidString } }
        func range(_ r: DateRange) throws {
            try c.encodeIfPresent(r.from, forKey: .from)
            try c.encodeIfPresent(r.to, forKey: .to)
            try c.encodeIfPresent(r.lastDays, forKey: .lastDays)
        }
        switch self {
        case .tagsAny(let ids): try c.encode("tagsAny", forKey: .type); try c.encode(sorted(ids), forKey: .tags)
        case .tagsAll(let ids): try c.encode("tagsAll", forKey: .type); try c.encode(sorted(ids), forKey: .tags)
        case .folder(let id, let sub):
            try c.encode("folder", forKey: .type); try c.encode(id, forKey: .folder); try c.encode(sub, forKey: .subfolders)
        case .favorite(let b): try c.encode("favorite", forKey: .type); try c.encode(b, forKey: .value)
        case .modified(let r): try c.encode("modified", forKey: .type); try range(r)
        case .created(let r): try c.encode("created", forKey: .type); try range(r)
        case .hasPDF(let b): try c.encode("hasPDF", forKey: .type); try c.encode(b, forKey: .value)
        case .text(let s): try c.encode("text", forKey: .type); try c.encode(s, forKey: .text)
        case .unknown: break
        }
    }
}

public struct LibraryQuery: Codable, Hashable, Sendable {
    /// All must hold (AND); OR across tags is `tagsAny`. Empty = every live notebook.
    public var rules: [QueryRule]
    public var hasUnknownRules: Bool { rules.contains { if case .unknown = $0 { true } else { false } } }

    /// What the "text contains" rules look for.
    public var texts: [String] { rules.compactMap { if case .text(let text) = $0 { text } else { nil } } }

    public init(rules: [QueryRule]) { self.rules = rules }
}

/// A saved query, stored in library.json. Deleted ones stay as tombstones, like folders.
public struct SmartFolder: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var query: LibraryQuery
    public var createdAt: Date
    /// Lets a future library-sync migration derive stamps deterministically.
    public var modifiedAt: Date
    public var deletedAt: Date?

    public init(id: UUID = UUID(), name: String, query: LibraryQuery, createdAt: Date = .now) {
        self.id = id
        self.name = name
        self.query = query
        self.createdAt = createdAt
        self.modifiedAt = createdAt
    }
}

/// Any JSON value: keeps rules from a newer app byte-for-byte meaningful across a rewrite of library.json.
public enum JSONValue: Codable, Hashable, Sendable {
    /// `int` keeps whole numbers above 2^53 exact; other numbers are `number`.
    case null, bool(Bool), int(Int64), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int64.self) { self = .int(i) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .int(let i): try c.encode(i)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

// MARK: Evaluator

/// Pure: callable off the main actor, and benchmarkable without disk.
public enum LibraryQueryEvaluator {
    private enum Resolved {
        case tags(any: Bool, Set<Tag.ID>)
        case folders(Set<Folder.ID>)
        case favorite(Bool)
        case date(created: Bool, from: Date?, to: Date?)
        case pdf(Bool)
        case text([UUID: Set<UUID>]?)
    }

    /// Notebooks match on their own fields. Pages are candidates only when the query has a tags rule; a page's
    /// tags are its own (never inherited), every other rule except `text` is checked on its notebook, and a page
    /// is listed even when its notebook also matched. `textMatches` returns notebook → matching pages (nil = no
    /// index: nothing matches); each distinct string is asked once.
    // ponytail: linear scan of summaries; add an inverted tag->notebook map or SQLite tables if libraries pass
    // ~50k notebooks or tag views pass 10 ms.
    public static func evaluate(_ q: LibraryQuery, summaries: some Collection<NotebookSummary>, folders: [Folder],
                                liveTagIDs: Set<Tag.ID>, now: Date,
                                textMatches: (String) throws -> [UUID: Set<UUID>]?) rethrows -> LibraryMatches {
        guard !q.hasUnknownRules else { return LibraryMatches(notebooks: [], pages: [], needsNewerApp: true) }
        let live = folders.filter { $0.deletedAt == nil }
        let children = Dictionary(grouping: live.filter { $0.parentID != nil }, by: { $0.parentID! })
        var texts: [String: [UUID: Set<UUID>]?] = [:]
        var rules: [Resolved] = []
        for rule in q.rules {
            switch rule {
            case .tagsAny(let ids): rules.append(.tags(any: true, ids.intersection(liveTagIDs)))
            case .tagsAll(let ids): rules.append(.tags(any: false, ids.intersection(liveTagIDs)))
            case .folder(let id, let sub):
                var set: Set<Folder.ID> = []
                if live.contains(where: { $0.id == id }) {
                    var queue = [id]
                    while let f = queue.popLast() {
                        guard set.insert(f).inserted else { continue }
                        if sub { queue += (children[f] ?? []).map(\.id) }
                    }
                }
                rules.append(.folders(set))
            case .favorite(let b): rules.append(.favorite(b))
            case .modified(let r), .created(let r):
                let from = r.lastDays.map { now.addingTimeInterval(-Double($0) * 86_400) } ?? r.from
                if case .created = rule { rules.append(.date(created: true, from: from, to: r.to)) }
                else { rules.append(.date(created: false, from: from, to: r.to)) }
            case .hasPDF(let b): rules.append(.pdf(b))
            case .text(let s):
                if !texts.keys.contains(s) { texts[s] = .some(try textMatches(s)) }
                rules.append(.text(texts[s]!))
            case .unknown: break
            }
        }
        let wantPages = rules.contains { if case .tags = $0 { true } else { false } }

        func holds(_ r: Resolved, _ s: NotebookSummary, _ page: AnnotatedPage?) -> Bool {
            switch r {
            case .tags(let any, let ids):
                let tags = page?.tagIDs ?? s.tagIDs
                return any ? !tags.isDisjoint(with: ids) : !ids.isEmpty && ids.isSubset(of: tags)
            case .folders(let set): return !s.folderIDs.isDisjoint(with: set)
            case .favorite(let b): return s.isFavorite == b
            case .date(let created, let from, let to):
                let d = created ? s.createdAt : s.modifiedAt
                return (from.map { $0 <= d } ?? true) && (to.map { d <= $0 } ?? true)
            case .pdf(let b): return s.hasPDF == b
            case .text(let m):
                guard let hit = m?[s.id] else { return false }
                return page.map { hit.contains($0.pageID) } ?? true
            }
        }

        var hits: [(s: NotebookSummary, matched: Bool, pages: [PageMatch])] = []
        for s in summaries where s.deletedAt == nil {
            let matched = rules.allSatisfy { holds($0, s, nil) }
            var pages: [PageMatch] = []
            if wantPages {
                for p in s.annotatedPages where !p.tagIDs.isEmpty && rules.allSatisfy({ holds($0, s, p) }) {
                    pages.append(PageMatch(notebookID: s.id, pageID: p.pageID, pageIndex: p.index, tagIDs: p.tagIDs.intersection(liveTagIDs)))
                }
            }
            if matched || !pages.isEmpty { hits.append((s, matched, pages.sorted { $0.pageIndex < $1.pageIndex })) }
        }
        hits.sort { $0.s.modifiedAt != $1.s.modifiedAt ? $0.s.modifiedAt > $1.s.modifiedAt : UUID.precedes($0.s.id, $1.s.id) }
        return LibraryMatches(notebooks: hits.filter(\.matched).map(\.s), pages: hits.flatMap(\.pages), needsNewerApp: false)
    }
}
