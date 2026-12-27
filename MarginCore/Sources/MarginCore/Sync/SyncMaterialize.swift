import Foundation

// Moves between the stored model (v1 fields + `sync` blocks) and record values, keeping sync rules M1–M5 (docs/sync.md "Invariants"):
// M1  content.elements is exactly the live states, sorted by (meta.z, id).
// M2  every element in elements or sync.removed has an entry in sync.meta.
// M3  notebook.pages is exactly the live PageMeta entries, sorted by (order, id); trashedPages holds the rest.
// M4  formatVersion == Notebook.currentFormatVersion whenever sync != nil.
// M5  for every live or trashed page: info.tagIDs == on members of meta.tags, the ids of info.links == on members
//     of meta.links, and info.links is sorted by id and unique.

extension UUID {
    /// Byte order (= uppercase uuidString order). The same on every device.
    static func precedes(_ a: UUID, _ b: UUID) -> Bool {
        withUnsafeBytes(of: a.uuid) { x in withUnsafeBytes(of: b.uuid) { y in x.lexicographicallyPrecedes(y) } }
    }
}

/// Order by (key, id).
func keyedLess(_ a: (OrderKey, UUID), _ b: (OrderKey, UUID)) -> Bool {
    a.0 != b.0 ? a.0 < b.0 : UUID.precedes(a.1, b.1)
}

/// Milliseconds since 1970, clamped at 0. Deterministic for a given Date.
func millis(_ d: Date) -> UInt64 {
    let m = (d.timeIntervalSince1970 * 1000).rounded(.down)
    return m.isFinite && m > 0 ? min(UInt64(m), Stamp.maxMillis) : 0
}

/// Inserts into an array kept sorted by id; replaces an element with the same id.
func insertSortedByID(_ a: inout [CanvasElement], _ e: CanvasElement) {
    var lo = 0, hi = a.count
    while lo < hi { let mid = (lo + hi) / 2; if UUID.precedes(a[mid].id, e.id) { lo = mid + 1 } else { hi = mid } }
    if lo < a.count, a[lo].id == e.id { a[lo] = e } else { a.insert(e, at: lo) }
}

/// The element with this id in an array sorted by id.
func findSortedByID(_ a: [CanvasElement], _ id: UUID) -> CanvasElement? {
    var lo = 0, hi = a.count
    while lo < hi { let mid = (lo + hi) / 2; if UUID.precedes(a[mid].id, id) { lo = mid + 1 } else { hi = mid } }
    return lo < a.count && a[lo].id == id ? a[lo] : nil
}

// MARK: Page content

/// Assembles the states of only the asked ids.
func states(_ c: PageContent, ids: some Sequence<UUID>) -> [UUID: ElementState] {
    guard let sync = c.sync else { return [:] }
    let want = Set(ids)
    var out: [UUID: ElementState] = [:]
    for e in [c.elements, sync.removed].joined() where want.contains(e.id) {
        if let m = sync.meta[e.id] { out[e.id] = ElementState(element: e, meta: m) }
    }
    return out
}

extension PageContent {
    /// What other devices last wrote to the erased elements among `ids` (`ours`: this device wrote that stamp).
    func remoteWrites(toErased ids: some Sequence<UUID>, ours: (Stamp) -> Bool) -> [UUID: RemoteWrite] {
        guard let sync, !sync.removed.isEmpty else { return [:] }
        return ids.reduce(into: [:]) { out, id in
            guard let m = sync.meta[id], m.removed, let copy = findSortedByID(sync.removed, id) else { return }
            let groups = ElementGroup.allCases.filter { !ours(m[$0]) }
            if !groups.isEmpty { out[id] = RemoteWrite(element: copy, groups: Set(groups)) }
        }
    }

    /// Replaces the states of those ids, keeping sync rules M1 and M2. Each live one is binary-inserted by (z, id).
    mutating func put(_ new: [ElementState]) {
        guard !new.isEmpty else { return }
        var sync = self.sync ?? PageSyncMeta(meta: [:], removed: [])
        self.sync = nil   // keep the dictionary uniquely referenced, so it mutates in place
        let ids = Set(new.map(\.element.id))
        elements.removeAll { ids.contains($0.id) }
        sync.removed.removeAll { ids.contains($0.id) }
        for s in new { sync.meta[s.element.id] = s.meta }
        for s in new {
            guard s.isLive else { insertSortedByID(&sync.removed, s.element); continue }
            let key = (s.meta.z, s.element.id)
            var lo = 0, hi = elements.count
            while lo < hi {
                let mid = (lo + hi) / 2, e = elements[mid]
                // A missing meta breaks sync rule M2; sort it first rather than trap.
                if let z = sync.meta[e.id]?.z, !keyedLess((z, e.id), key) { hi = mid } else { lo = mid + 1 }
            }
            elements.insert(s.element, at: lo)
        }
        self.sync = sync
    }
}

// MARK: Notebook

/// Every page of the notebook, live or trashed, or only the asked ones.
func pageStates(_ n: Notebook, ids: Set<UUID>? = nil) -> [UUID: PageState] {
    guard let sync = n.sync else { return [:] }
    var out: [UUID: PageState] = [:]
    out.reserveCapacity(ids?.count ?? sync.pages.count)
    for p in [n.pages, sync.trashedPages].joined() where ids?.contains(p.id) != false && out[p.id] == nil {
        if let m = sync.pages[p.id] { out[p.id] = PageState(info: p, meta: m) }
    }
    return out
}

func notebookState(_ n: Notebook) -> NotebookState {
    let s = n.sync
    return NotebookState(id: n.id, createdAt: n.createdAt, title: n.title, coverColor: n.coverColor,
                         defaultPageSize: n.defaultPageSize, defaultPaper: n.defaultPaper, isFavorite: n.isFavorite,
                         trashedAt: s?.trashedAt ?? n.deletedAt, stamps: s?.stamps ?? [:],
                         folders: s?.folders ?? [:], tags: s?.tags ?? [:])
}

extension Notebook {
    /// `deletedAt` is derived: nil while the notebook is live (see `NotebookSyncMeta.isLive`).
    mutating func deriveDeletedAt() {
        if let s = sync { deletedAt = s.isLive ? nil : s.trashedAt }
    }

    /// Keeps sync rule M3. Pages whose value changed get modifiedAt = now; incoming modifiedAt is ignored.
    mutating func putPages(_ new: [PageState]) {
        guard !new.isEmpty, var sync = self.sync else { return }
        let current = pageStates(self)
        var live = Dictionary(pages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var trashed = Dictionary(sync.trashedPages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for s in new {
            var s = s.derivingAnnotations()   // Sync rule M5, also for pages seen here for the first time
            let id = s.info.id
            if let old = current[id] {
                var same = s
                same.info.modifiedAt = old.info.modifiedAt
                s.info.modifiedAt = same == old ? old.info.modifiedAt : .now
            } else {
                s.info.modifiedAt = .now
            }
            sync.pages[id] = s.meta
            live[id] = nil
            trashed[id] = nil
            if s.meta.isLive { live[id] = s.info } else { trashed[id] = s.info }
        }
        sync.trashedPages = trashed.values.sorted { UUID.precedes($0.id, $1.id) }
        let order = sync.pages
        setPagesForSync(live.values.sorted {
            guard let a = order[$0.id]?.order, let b = order[$1.id]?.order else { return UUID.precedes($0.id, $1.id) }
            return keyedLess((a, $0.id), (b, $1.id))
        })
        self.sync = sync
        modifiedAt = .now
        deriveDeletedAt()
    }

    mutating func put(_ s: NotebookState) {
        title = s.title
        coverColor = s.coverColor
        defaultPageSize = s.defaultPageSize
        defaultPaper = s.defaultPaper
        isFavorite = s.isFavorite
        createdAt = s.createdAt
        folderIDs = Set(s.folders.filter(\.value.on).keys)
        tagIDs = Set(s.tags.filter(\.value.on).keys)
        sync?.stamps = s.stamps
        sync?.trashedAt = s.trashedAt
        sync?.folders = s.folders
        sync?.tags = s.tags
        modifiedAt = .now
        deriveDeletedAt()
    }
}

// MARK: First sync data

extension NotebookSyncMeta {
    /// Sync data for a notebook made on this device: every field, page and membership stamped `h`, pages keyed in order.
    static func initial(_ n: Notebook, stamp h: Stamp) -> NotebookSyncMeta {
        var none: SystemRandomNumberGenerator? = nil
        let keys = OrderKey.keys(n.pages.count, after: nil, before: nil, jitter: &none)
        var pages: [UUID: PageMeta] = [:]
        for (i, p) in n.pages.enumerated() {
            var m = PageMeta(order: keys[i], stamp: h)
            m.tags = Dictionary(uniqueKeysWithValues: p.tagIDs.map { ($0, Member(on: true, s: h)) })
            m.links = Dictionary(p.links.map { ($0.id, Member(on: true, s: h)) }, uniquingKeysWith: { a, _ in a })
            if p.bookmark != nil { m.bookmarkS = h }
            pages[p.id] = m
        }
        return NotebookSyncMeta(stamps: Dictionary(uniqueKeysWithValues: ["title", "cover", "pageSize", "paper", "favorite", "trash"].map { ($0, h) }),
                                trashedAt: n.deletedAt,
                                folders: Dictionary(uniqueKeysWithValues: n.folderIDs.map { ($0, Member(on: true, s: h)) }),
                                tags: Dictionary(uniqueKeysWithValues: n.tagIDs.map { ($0, Member(on: true, s: h)) }),
                                pages: pages, trashedPages: [])
    }
}

extension PageSyncMeta {
    /// Meta for a page file that has none (a missing file, or ink written straight to disk): every element stamped `h`,
    /// in file order, in chunks of about `SyncTracker.chunkBytes`. Deterministic, so two devices agree.
    static func initial(_ c: PageContent, stamp h: Stamp) -> PageSyncMeta {
        var none: SystemRandomNumberGenerator? = nil
        let keys = OrderKey.keys(c.elements.count, after: nil, before: nil, jitter: &none)
        var meta: [UUID: ElementMeta] = [:]
        var bucket = 0, bytes = 0
        for (i, e) in c.elements.enumerated() {
            if bytes >= SyncTracker.chunkBytes { bucket += 1; bytes = 0 }
            bytes += e.estimatedBytes
            meta[e.id] = ElementMeta(z: keys[i], stamp: h, chunk: "m\(bucket)")
        }
        return PageSyncMeta(meta: meta, removed: [])
    }
}
