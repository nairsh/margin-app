import Foundation

// Sync state is a set of last-writer-wins registers with tombstones. Every `joined` below is a
// field-wise max of (stamp, canonical JSON), so it is commutative, associative and idempotent:
// replicas that have seen the same records hold the same state, whatever the delivery order.

enum SyncError: Error, Equatable {
    /// Written by a newer app. Hold the record; never resave it.
    case newerSchema(Int)
    case badRecord(String)
}

/// S2 tie-break: canonical JSON (sorted keys), compared byte by byte. Never `hashValue` (seeded per process).
func canonicalJSON(_ v: some Encodable) -> Data { (try? sortedJSON(v)) ?? Data() }

/// JSON with sorted keys: the same value always gives the same bytes.
func sortedJSON(_ v: some Encodable) throws -> Data {
    let e = JSONEncoder()
    e.outputFormatting = .sortedKeys
    return try e.encode(v)
}

/// `base`, or "<base> 2", "<base> 3", … when taken.
func freeName(_ base: String, isTaken: (String) -> Bool) -> String {
    var name = base, n = 1
    while isTaken(name) { n += 1; name = "\(base) \(n)" }
    return name
}

/// One LWW register: the higher stamp wins; on equal stamps the larger canonical JSON wins.
func lww<V: Encodable & Equatable>(_ a: (V, Stamp), _ b: (V, Stamp)) -> (V, Stamp) {
    if a.1 != b.1 { return a.1 > b.1 ? a : b }
    if a.0 == b.0 { return a }
    return canonicalJSON(b.0).lexicographicallyPrecedes(canonicalJSON(a.0)) ? a : b
}

/// One field that syncs as a register of its own, with the stamp of the same name.
struct StampedField<Item>: Sendable {
    let name: String
    let differs: @Sendable (Item, Item) -> Bool
    /// Gives the first item the winning value.
    let join: @Sendable (inout Item, Stamp, Item, Stamp) -> Void

    init<V: Encodable & Equatable>(_ name: String, _ path: WritableKeyPath<Item, V> & Sendable) {
        self.name = name
        differs = { $0[keyPath: path] != $1[keyPath: path] }
        join = { mine, stamp, other, otherStamp in
            mine[keyPath: path] = lww((mine[keyPath: path], stamp), (other[keyPath: path], otherStamp)).0
        }
    }
}

extension Array {
    /// Joins every field of `other` into `mine` and returns the joined stamps.
    func join<Item>(_ mine: inout Item, _ stamps: [String: Stamp], with other: Item, _ otherStamps: [String: Stamp]) -> [String: Stamp]
        where Element == StampedField<Item> {
        for field in self { field.join(&mine, stamps[field.name] ?? .zero, other, otherStamps[field.name] ?? .zero) }
        return stamps.merging(otherStamps, uniquingKeysWith: Swift.max)
    }
}

/// A `[UUID: V]` coded as a JSON object with uuidString keys (JSONEncoder would write an alternating array).
@propertyWrapper
struct UUIDKeyed<V: Codable & Hashable & Sendable>: Codable, Hashable, Sendable {
    var wrappedValue: [UUID: V]
    init(wrappedValue: [UUID: V]) { self.wrappedValue = wrappedValue }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        var out: [UUID: V] = [:]
        for (k, v) in try c.decode([String: V].self) {
            guard let id = UUID(uuidString: k) else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "bad id \(k)") }
            out[id] = v
        }
        wrappedValue = out
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(Dictionary(uniqueKeysWithValues: wrappedValue.map { ($0.key.uuidString, $0.value) }))
    }
}

// MARK: Elements

/// Fields that sync as one register. stroke: geometry = points/startedAt, style = tool/color/width/lineStyle.
/// text: geometry = frame, style = fontSize/color/fillColor, text = text/runs (run offsets index the text). image: geometry = frame, style = assetID.
enum ElementGroup: CaseIterable, Sendable { case geometry, style, text }

extension CanvasElement {
    /// `self` with group `g` taken from `o`. Elements of different kinds are left unchanged.
    func splice(_ g: ElementGroup, from o: CanvasElement) -> CanvasElement {
        switch (self, o, g) {
        case (.stroke(var s), .stroke(let t), .geometry): s.points = t.points; s.startedAt = t.startedAt; return .stroke(s)
        case (.stroke(var s), .stroke(let t), .style): s.tool = t.tool; s.color = t.color; s.width = t.width; s.lineStyle = t.lineStyle; return .stroke(s)
        case (.text(var s), .text(let t), .geometry): s.frame = t.frame; return .text(s)
        case (.text(var s), .text(let t), .style): s.fontSize = t.fontSize; s.color = t.color; s.fillColor = t.fillColor; return .text(s)
        case (.text(var s), .text(let t), .text): s.text = t.text; s.runs = t.runs; return .text(s)
        case (.image(var s), .image(let t), .geometry): s.frame = t.frame; return .image(s)
        case (.image(var s), .image(let t), .style): s.assetID = t.assetID; return .image(s)
        default: return self
        }
    }

    func differs(_ g: ElementGroup, from o: CanvasElement) -> Bool {
        switch (self, o, g) {
        case let (.stroke(s), .stroke(t), .geometry): s.points != t.points || s.startedAt != t.startedAt
        case let (.stroke(s), .stroke(t), .style): s.tool != t.tool || s.color != t.color || s.width != t.width || s.lineStyle != t.lineStyle
        case (.stroke, .stroke, .text): false
        case let (.text(s), .text(t), .geometry): s.frame != t.frame
        case let (.text(s), .text(t), .style): s.fontSize != t.fontSize || s.color != t.color || s.fillColor != t.fillColor
        case let (.text(s), .text(t), .text): s.text != t.text || s.runs != t.runs
        case let (.image(s), .image(t), .geometry): s.frame != t.frame
        case let (.image(s), .image(t), .style): s.assetID != t.assetID
        case (.image, .image, .text): false
        default: self != o
        }
    }

    var isText: Bool { if case .text = self { true } else { false } }

    /// Rough encoded size, for filling ~256 KiB ink chunks.
    var estimatedBytes: Int {
        switch self {
        case .stroke(let s): s.points.count * 32 + 200
        case .text(let t): t.text.utf8.count + 200
        case .image: 200
        }
    }
}

struct ElementMeta: Hashable, Sendable {
    var z: OrderKey
    var zs: Stamp
    /// Group stamps. `ts` is unused for strokes and images.
    var gs: Stamp, ss: Stamp, ts: Stamp
    var removed: Bool
    var rs: Stamp
    /// 12 hex chars, or "m<N>" from migration. Never changes.
    var chunk: String

    init(z: OrderKey, stamp h: Stamp, chunk: String) {
        self.z = z; zs = h; gs = h; ss = h; ts = h; removed = false; rs = h; self.chunk = chunk
    }

    subscript(g: ElementGroup) -> Stamp {
        get { switch g { case .geometry: gs; case .style: ss; case .text: ts } }
        set { switch g { case .geometry: gs = newValue; case .style: ss = newValue; case .text: ts = newValue } }
    }

    var maxStamp: Stamp { max(zs, gs, ss, ts, rs) }
}

/// Disk form: {"z", "c", "h": gs, then "hz", "hs", "ht", "hr" only when != h, and "r": true only when removed}.
extension ElementMeta: Codable {
    private enum K: String, CodingKey { case z, c, h, hz, hs, ht, hr, r }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        z = try c.decode(OrderKey.self, forKey: .z)
        chunk = try c.decode(String.self, forKey: .c)
        guard (1...32).contains(chunk.utf8.count), chunk.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            throw DecodingError.dataCorruptedError(forKey: .c, in: c, debugDescription: "bad chunk")
        }
        gs = try c.decode(Stamp.self, forKey: .h)
        zs = try c.decodeIfPresent(Stamp.self, forKey: .hz) ?? gs
        ss = try c.decodeIfPresent(Stamp.self, forKey: .hs) ?? gs
        ts = try c.decodeIfPresent(Stamp.self, forKey: .ht) ?? gs
        rs = try c.decodeIfPresent(Stamp.self, forKey: .hr) ?? gs
        removed = try c.decodeIfPresent(Bool.self, forKey: .r) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode(z, forKey: .z)
        try c.encode(chunk, forKey: .c)
        try c.encode(gs, forKey: .h)
        if zs != gs { try c.encode(zs, forKey: .hz) }
        if ss != gs { try c.encode(ss, forKey: .hs) }
        if ts != gs { try c.encode(ts, forKey: .ht) }
        if rs != gs { try c.encode(rs, forKey: .hr) }
        if removed { try c.encode(true, forKey: .r) }
    }
}

struct ElementState: Hashable, Sendable, Codable {
    var element: CanvasElement
    var meta: ElementMeta
    private enum CodingKeys: String, CodingKey { case element = "e", meta = "m" }

    var contentStamp: Stamp { max(meta.gs, meta.ss, meta.ts) }
    /// Strokes and images: delete wins. Text: a newer edit brings it back.
    var isLive: Bool { !meta.removed || (element.isText && contentStamp > meta.rs) }

    /// Same id required. Each group takes the value and stamp with the higher stamp (S2 on ties);
    /// z keeps the higher zs, removed the higher rs, chunk the smaller name.
    func joined(_ o: ElementState) -> ElementState {
        precondition(element.id == o.element.id, "joining different elements")
        // Ids are minted with their kind, so a kind clash is corrupt input: keep one whole state, deterministically.
        guard sameKind(o.element) else {
            return canonicalJSON(self).lexicographicallyPrecedes(canonicalJSON(o)) ? o : self
        }
        var r = self
        for g in ElementGroup.allCases {
            let (sa, sb) = (meta[g], o.meta[g])
            let takeOther: Bool
            if sa != sb { takeOther = sb > sa }
            else if element.differs(g, from: o.element) {
                // Base-independent: both encodings share every field outside g, so the first differing byte is in g.
                takeOther = canonicalJSON(element).lexicographicallyPrecedes(canonicalJSON(element.splice(g, from: o.element)))
            } else { continue }
            if takeOther { r.element = r.element.splice(g, from: o.element); r.meta[g] = sb }
        }
        (r.meta.z, r.meta.zs) = lww((meta.z, meta.zs), (o.meta.z, o.meta.zs))
        (r.meta.removed, r.meta.rs) = lww((meta.removed, meta.rs), (o.meta.removed, o.meta.rs))
        r.meta.chunk = min(meta.chunk, o.meta.chunk)
        return r
    }

    private func sameKind(_ o: CanvasElement) -> Bool {
        switch (element, o) {
        case (.stroke, .stroke), (.text, .text), (.image, .image): true
        default: false
        }
    }
}

// MARK: Pages

struct PageMeta: Hashable, Sendable {
    var order: OrderKey
    var os: Stamp
    var sizeS: Stamp, paperS: Stamp
    var trashedAt: Date?
    var trs: Stamp
    /// Max-join: newest element add, revive or edit, or size/paper/order write.
    /// Removes, trash and restore do NOT raise it. Neither do tag, link and bookmark writes, so they never revive a page.
    var content: Stamp
    /// One register per tag id; `PageInfo.tagIDs` is the on members.
    var tags: [UUID: Member] = [:]
    /// One register per link id: on = present. The value lives in `PageInfo.links`.
    var links: [UUID: Member] = [:]
    /// Stamp of `PageInfo.bookmark`. `.zero` = never written. Like tags, it never raises `content`.
    var bookmarkS: Stamp = .zero

    init(order: OrderKey, stamp h: Stamp) {
        self.order = order; os = h; sizeS = h; paperS = h; trashedAt = nil; trs = h; content = h
    }

    var isLive: Bool { trashedAt == nil || content > trs }
    var maxStamp: Stamp { max(os, sizeS, paperS, trs, content, bookmarkS).maxed(tags.values.map(\.s)).maxed(links.values.map(\.s)) }
}

/// Hand-written so a page without tags, links or a bookmark write encodes byte-identically to format v2.
extension PageMeta: Codable {
    private enum CodingKeys: String, CodingKey { case order, os, sizeS, paperS, trashedAt, trs, content, tags, links, bookmarkS }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        order = try c.decode(OrderKey.self, forKey: .order)
        os = try c.decode(Stamp.self, forKey: .os)
        sizeS = try c.decode(Stamp.self, forKey: .sizeS)
        paperS = try c.decode(Stamp.self, forKey: .paperS)
        trashedAt = try c.decodeIfPresent(Date.self, forKey: .trashedAt)
        trs = try c.decode(Stamp.self, forKey: .trs)
        content = try c.decode(Stamp.self, forKey: .content)
        tags = try c.decodeIfPresent(UUIDKeyed<Member>.self, forKey: .tags)?.wrappedValue ?? [:]
        links = try c.decodeIfPresent(UUIDKeyed<Member>.self, forKey: .links)?.wrappedValue ?? [:]
        bookmarkS = try c.decodeIfPresent(Stamp.self, forKey: .bookmarkS) ?? .zero
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(order, forKey: .order)
        try c.encode(os, forKey: .os)
        try c.encode(sizeS, forKey: .sizeS)
        try c.encode(paperS, forKey: .paperS)
        try c.encodeIfPresent(trashedAt, forKey: .trashedAt)
        try c.encode(trs, forKey: .trs)
        try c.encode(content, forKey: .content)
        if !tags.isEmpty { try c.encode(UUIDKeyed(wrappedValue: tags), forKey: .tags) }
        if !links.isEmpty { try c.encode(UUIDKeyed(wrappedValue: links), forKey: .links) }
        if bookmarkS != .zero { try c.encode(bookmarkS, forKey: .bookmarkS) }
    }
}

struct PageState: Hashable, Sendable, Codable {
    var info: PageInfo
    var meta: PageMeta

    /// pdfBacking's asset and page index never change after creation; they join as a zero-stamp
    /// register only so corrupt input still converges. The PDF's turn (`PDFPageRef.rotation`, ADR-028) changes with the
    /// size, so it is part of the size register. modifiedAt is local-only (max keeps the join lawful).
    func joined(_ o: PageState) -> PageState {
        precondition(info.id == o.info.id, "joining different pages")
        var r = self
        let shape = Self.joinedShape(self, o)
        r.info.size = shape.size
        r.meta.sizeS = shape.stamp
        (r.info.paper, r.meta.paperS) = lww((info.paper, meta.paperS), (o.info.paper, o.meta.paperS))
        (r.meta.order, r.meta.os) = lww((meta.order, meta.os), (o.meta.order, o.meta.os))
        (r.meta.trashedAt, r.meta.trs) = lww((meta.trashedAt, meta.trs), (o.meta.trashedAt, o.meta.trs))
        (r.info.bookmark, r.meta.bookmarkS) = lww((info.bookmark, meta.bookmarkS), (o.info.bookmark, o.meta.bookmarkS))
        r.meta.content = max(meta.content, o.meta.content)
        r.info.createdAt = min(info.createdAt, o.info.createdAt)
        r.info.modifiedAt = max(info.modifiedAt, o.info.modifiedAt)
        r.info.pdfBacking = lww((Fixed(info), .zero), (Fixed(o.info), .zero)).0.pdf
        if r.info.pdfBacking != nil { r.info.pdfBacking?.rotation = shape.rotation }
        // Tags and links (ADR-010). Without these lines `var r = self` would keep self's values: not commutative.
        r.meta.tags = joinMembers(meta.tags, o.meta.tags)
        r.info.tagIDs = Set(r.meta.tags.filter(\.value.on).keys)
        var links: [PageLink] = []
        for id in Set(meta.links.keys).union(o.meta.links.keys) {
            // An `on` register with no value (corrupt input) joins as off: deterministic.
            func side(_ s: PageState) -> (PageLink?, Stamp) {
                guard let m = s.meta.links[id] else { return (nil, .zero) }
                return (m.on ? s.info.links.first { $0.id == id } : nil, m.s)
            }
            let w = lww(side(self), side(o))
            r.meta.links[id] = Member(on: w.0 != nil, s: w.1)
            if let l = w.0 { links.append(l) }
        }
        r.info.links = links.sorted { UUID.precedes($0.id, $1.id) }
        return r
    }

    /// Sync rule M5: `info.tagIDs` and `info.links` follow `meta`. Used on states first seen in a record, so a
    /// malformed one can't break it: a link without a register is dropped, an `on` register without a value turns off.
    func derivingAnnotations() -> PageState {
        var r = self
        r.info.tagIDs = Set(meta.tags.filter(\.value.on).keys)
        var links: [PageLink] = []
        for (id, m) in meta.links where m.on {
            if let l = info.links.first(where: { $0.id == id }) { links.append(l) } else { r.meta.links[id]!.on = false }
        }
        r.info.links = links.sorted { UUID.precedes($0.id, $1.id) }
        return r
    }

    /// The fields that never change; the PDF's turn is left out (it joins with the size).
    private struct Fixed: Codable, Equatable {
        var pdf: PDFPageRef?
        init(_ i: PageInfo) {
            var ref: PDFPageRef? = i.pdfBacking
            ref?.rotation = 0
            pdf = ref
        }
    }

    /// The size register: size and the PDF's turn as one value (ADR-028), so they never come from different writes.
    /// A max over (stamp, size as `lww` orders it, turn): the higher stamp wins; on equal stamps the size `lww` would
    /// keep, then the larger turn. With no turn anywhere it is exactly the old size register.
    private static func joinedShape(_ a: PageState, _ b: PageState) -> (size: PageSize, rotation: Int, stamp: Stamp) {
        let ra: Int = a.info.pdfBacking?.rotation ?? 0
        let rb: Int = b.info.pdfBacking?.rotation ?? 0
        let (size, stamp) = lww((a.info.size, a.meta.sizeS), (b.info.size, b.meta.sizeS))
        if a.meta.sizeS != b.meta.sizeS { return (size, a.meta.sizeS > b.meta.sizeS ? ra : rb, stamp) }
        if a.info.size != b.info.size { return (size, size == a.info.size ? ra : rb, stamp) }
        return (size, max(ra, rb), stamp)
    }
}

// MARK: Notebook, folders, tags

struct Member: Hashable, Sendable, Codable {
    var on: Bool
    var s: Stamp
    func joined(_ o: Member) -> Member { let w = lww((self.on, self.s), (o.on, o.s)); return Member(on: w.0, s: w.1) }
}

func joinMembers(_ a: [UUID: Member], _ b: [UUID: Member]) -> [UUID: Member] {
    a.merging(b) { $0.joined($1) }
}

/// Sync data stored beside `Notebook` (its `sync` block).
struct NotebookSyncMeta: Hashable, Sendable, Codable {
    /// Keys: "title", "cover", "pageSize", "paper", "favorite", "trash".
    var stamps: [String: Stamp]
    /// Value of the trash register (`Notebook.deletedAt` is derived from it).
    var trashedAt: Date?
    @UUIDKeyed var folders: [UUID: Member]
    @UUIDKeyed var tags: [UUID: Member]
    /// Live and trashed pages.
    @UUIDKeyed var pages: [UUID: PageMeta]
    /// Values of non-live pages, sorted by id.
    var trashedPages: [PageInfo]
    static let revivingFields = ["title", "cover", "pageSize", "paper"]

    /// Live when not trashed, or when a title/cover/pageSize/paper write or any page's content is newer than
    /// the trash. Favourite, membership, lastOpenedAt and modifiedAt never revive a notebook.
    var isLive: Bool {
        guard trashedAt != nil else { return true }
        let t = stamps["trash"] ?? .zero
        return Self.revivingFields.contains { (stamps[$0] ?? .zero) > t } || pages.values.contains { $0.content > t }
    }
}

/// Sync data stored beside `PageContent` (its `sync` block).
struct PageSyncMeta: Hashable, Sendable, Codable {
    /// Live and removed elements.
    @UUIDKeyed var meta: [UUID: ElementMeta]
    /// Payloads of non-live elements, sorted by id.
    var removed: [CanvasElement]
}

/// The Notebook record value. No page list: pages are their own records.
struct NotebookState: Hashable, Sendable, Codable {
    let id: UUID
    var createdAt: Date
    var title: String
    var coverColor: ColorRGBA
    var defaultPageSize: PageSize
    var defaultPaper: PaperStyle
    var isFavorite: Bool
    var trashedAt: Date?
    var stamps: [String: Stamp]
    @UUIDKeyed var folders: [UUID: Member]
    @UUIDKeyed var tags: [UUID: Member]

    private static let fields: [StampedField<NotebookState>] = [
        StampedField("title", \.title), StampedField("cover", \.coverColor), StampedField("pageSize", \.defaultPageSize),
        StampedField("paper", \.defaultPaper), StampedField("favorite", \.isFavorite), StampedField("trash", \.trashedAt),
    ]

    func joined(_ o: NotebookState) -> NotebookState {
        precondition(id == o.id, "joining different notebooks")
        var r = self
        r.stamps = Self.fields.join(&r, stamps, with: o, o.stamps)
        r.createdAt = min(createdAt, o.createdAt)
        r.folders = joinMembers(folders, o.folders)
        r.tags = joinMembers(tags, o.tags)
        return r
    }
}

/// A purged notebook's tombstone (ADR-015, ADR-016): the `purge` record, and an entry of .sync/purged.json. The id is
/// final: nothing revives it. `seen` is what the purging device held, so a device with work it never saw can tell,
/// whatever the clocks say, and keeps that work in a recovered copy under a new id.
struct PurgeState: Codable, Hashable, Sendable {
    let id: UUID
    var purgedAt: Date
    /// The purge write.
    var s: Stamp
    /// Per record of the notebook (`seenKey`: "<kind>/<name>"), the newest stamp the purger held from each replica,
    /// over every register in that record. A record is one value sent whole, so holding replica R's stamp s* in it
    /// means holding (or having overwritten) every write R made to it up to s*. A record that isn't listed was
    /// never seen. ponytail: grows with records x launches that wrote them (~35 bytes each); fine for notebooks of
    /// thousands of records, bound it if a purge record nears the 1 MB inline limit (it goes as an asset past 700 KB).
    var seen: [String: [Stamp]]

    init(id: UUID, purgedAt: Date, s: Stamp, seen: [String: [Stamp]]) {
        self.id = id; self.purgedAt = purgedAt; self.s = s; self.seen = seen
    }

    static func seenKey(_ k: RecordKey) -> String { "\(k.kind.rawValue)/\(k.name)" }

    /// One stamp per replica: the newest.
    static func perReplica(_ stamps: [Stamp]) -> [Stamp] {
        Dictionary(stamps.map { ($0.replica, $0) }, uniquingKeysWith: max).values.sorted()
    }

    /// True when `stamp` is newer than anything the purger held from its replica in record `key`.
    func unseen(_ stamp: Stamp, in key: String) -> Bool {
        stamp > (seen[key]?.first { $0.replica == stamp.replica } ?? .zero)
    }

    /// Keeps one whole value: the one with the smaller `s` (S2 on a tie). Every device then checks against the same one.
    func joined(_ o: PurgeState) -> PurgeState {
        precondition(id == o.id, "joining different purges")
        if s != o.s { return s < o.s ? self : o }
        if self == o { return self }
        return canonicalJSON(o).lexicographicallyPrecedes(canonicalJSON(self)) ? self : o
    }
}
