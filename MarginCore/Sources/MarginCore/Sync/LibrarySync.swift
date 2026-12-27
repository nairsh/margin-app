import Foundation

// Library zone sync (ADR-015): folders, tags and smart folders are per-field LWW registers stamped like notebook
// fields, with tombstones. Their stamps live in library.json's `sync` block. A deleted folder never deletes notebooks:
// they just show at the top level of a device that hasn't removed the folder from them.

/// A folder, tag or smart folder.
protocol LibraryItem: Identifiable, Codable, Hashable, Sendable where ID == UUID {
    var deletedAt: Date? { get set }
    static var kind: RecordKey.Kind { get }
    /// Every field that syncs.
    static var fields: [StampedField<Self>] { get }
    /// Where the store keeps them.
    @MainActor static var list: ReferenceWritableKeyPath<LibraryStore, [Self]> { get }
    /// Takes over the dates that have no stamp: the earlier creation, the later change.
    mutating func joinDates(_ other: Self)
}

extension LibraryItem {
    var key: RecordKey { RecordKey(zone: RecordKey.libraryZone, kind: Self.kind, name: id.uuidString) }
}

extension Folder: LibraryItem {
    static let kind = RecordKey.Kind.folder
    static let fields: [StampedField<Folder>] = [
        StampedField("name", \.name), StampedField("parent", \.parentID), StampedField("color", \.color),
        StampedField("symbol", \.symbol), StampedField("deleted", \.deletedAt),
    ]
    static var list: ReferenceWritableKeyPath<LibraryStore, [Folder]> { \.allFolders }

    mutating func joinDates(_ other: Folder) {
        createdAt = min(createdAt, other.createdAt)
        modifiedAt = [modifiedAt, other.modifiedAt].compactMap { $0 }.max()
    }
}

extension Tag: LibraryItem {
    static let kind = RecordKey.Kind.tag
    static let fields: [StampedField<Tag>] = [
        StampedField("name", \.name), StampedField("color", \.color), StampedField("deleted", \.deletedAt),
    ]
    static var list: ReferenceWritableKeyPath<LibraryStore, [Tag]> { \.allTags }

    mutating func joinDates(_ other: Tag) {}
}

/// A query rule this build doesn't know stays a `JSONValue`, so it joins and round-trips unchanged.
extension SmartFolder: LibraryItem {
    static let kind = RecordKey.Kind.smartFolder
    static let fields: [StampedField<SmartFolder>] = [
        StampedField("name", \.name), StampedField("query", \.query), StampedField("deleted", \.deletedAt),
    ]
    static var list: ReferenceWritableKeyPath<LibraryStore, [SmartFolder]> { \.allSmartFolders }

    mutating func joinDates(_ other: SmartFolder) {
        createdAt = min(createdAt, other.createdAt)
        modifiedAt = max(modifiedAt, other.modifiedAt)
    }
}

/// The record value of a library item: the item and the stamp of each of its `fields`.
struct LibraryItemState<Item: LibraryItem>: Hashable, Sendable, Codable {
    var item: Item
    var stamps: [String: Stamp]

    func joined(_ o: Self) -> Self {
        precondition(item.id == o.item.id, "joining different library items")
        var r = self
        r.stamps = Item.fields.join(&r.item, stamps, with: o.item, o.stamps)
        r.item.joinDates(o.item)
        return r
    }
}

/// library.json's `sync` block: one stamp per field of every folder, tag and smart folder, keyed by uuid string.
struct LibrarySyncMeta: Codable, Hashable, Sendable {
    var folders: [String: [String: Stamp]] = [:]
    var tags: [String: [String: Stamp]] = [:]
    var smartFolders: [String: [String: Stamp]] = [:]

    subscript(key: RecordKey) -> [String: Stamp]? {
        get {
            switch key.kind {
            case .folder: folders[key.name]
            case .tag: tags[key.name]
            case .smartFolder: smartFolders[key.name]
            default: nil
            }
        }
        set {
            switch key.kind {
            case .folder: folders[key.name] = newValue
            case .tag: tags[key.name] = newValue
            case .smartFolder: smartFolders[key.name] = newValue
            default: break
            }
        }
    }

    func contains(where matches: (Stamp) -> Bool) -> Bool {
        [folders, tags, smartFolders].contains { $0.values.contains { $0.values.contains(where: matches) } }
    }
}

extension LibraryStore {
    func stamps<Item: LibraryItem>(_ item: Item) -> [String: Stamp] { librarySync[item.key] ?? [:] }

    /// The only way folders, tags and smart folders change here. Stamps every field `change` changed with one new stamp
    /// (after observing the stamps it overwrites, S3), marks those items pending, persists the outbox, then writes
    /// library.json. On failure memory goes back, so it never runs ahead of the file.
    func changeLibrary(_ change: () -> Void) throws {
        try requireLibrary()
        let before = library
        change()
        var touched: [(key: RecordKey, fields: [String], old: [String: Stamp])] = []
        func compare<Item: LibraryItem>(_ old: [Item]) {
            let byID = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for item in self[keyPath: Item.list] {
                let was = byID[item.id], stamps = was.map(stamps) ?? [:]
                let changed = Item.fields.filter { field in was.map { field.differs($0, item) } ?? true }
                guard !changed.isEmpty else { continue }
                // An item without stamps gets one for every field.
                touched.append((item.key, (stamps.isEmpty ? Item.fields : changed).map(\.name), stamps))
            }
        }
        compare(before.folders)
        compare(before.tags)
        compare(before.smartFolders)
        // Only a local date moved (no field): undo it, so memory never runs ahead of the file or of other devices.
        guard !touched.isEmpty else { library = before; return }
        for t in touched { for f in t.fields { sync.observe(t.old[f] ?? .zero) } }
        let h = sync.tick()
        for t in touched {
            librarySync[t.key] = t.old.merging(t.fields.map { ($0, h) }) { _, new in new }
        }
        sync.markPending(Set(touched.map(\.key)))
        try persistLibrary(orBackTo: before)
    }

    /// Changes one live item. Nothing is stamped or sent when no field changes.
    func update<Item: LibraryItem>(_ id: Item.ID, _ change: (inout Item) -> Void) throws {
        try changeLibrary {
            guard let i = self[keyPath: Item.list].firstIndex(where: { $0.id == id && $0.deletedAt == nil }) else { return }
            change(&self[keyPath: Item.list][i])
        }
    }

    /// The outbox and the clock first, then library.json.
    private func persistLibrary(orBackTo before: LibraryFile) throws {
        do {
            try sync.persist()
            try saveLibrary()
        } catch {
            library = before
            throw error
        }
    }

    /// Fetched library records: joined per item and saved at once. While library.json can't be read they are held.
    func applyLibrary(_ values: [(key: RecordKey, value: RecordValue)], _ result: inout IncomingResult) {
        guard libraryLoaded else {
            for v in values { result.held[v.key] = "\(StorageError.libraryNotLoaded)" }
            return
        }
        func merge<Item: LibraryItem>(_ incoming: LibraryItemState<Item>) {
            guard let i = self[keyPath: Item.list].firstIndex(where: { $0.id == incoming.item.id }) else {
                self[keyPath: Item.list].append(incoming.item)
                librarySync[incoming.item.key] = incoming.stamps
                return
            }
            let mine = self[keyPath: Item.list][i]
            let joined = LibraryItemState(item: mine, stamps: stamps(mine)).joined(incoming)
            self[keyPath: Item.list][i] = joined.item
            librarySync[mine.key] = joined.stamps
        }
        let before = library
        var keys: Set<RecordKey> = []
        for (key, value) in values {
            sync.observe(value.maxStamp)
            switch value {
            case .folder(let s): merge(s)
            case .tag(let s): merge(s)
            case .smartFolder(let s): merge(s)
            default:
                result.held[key] = "not a library record"
                continue
            }
            keys.insert(key)
        }
        // New stamps save, but only a moved field is a change the UI needs to see.
        let changed = before.folders != allFolders || before.tags != allTags || before.smartFolders != allSmartFolders
        if changed || before.sync != librarySync {
            do { try persistLibrary(orBackTo: before) } catch {
                for key in keys { result.held[key] = "\(error)" }
                return
            }
            if changed { result.libraryChanged = true }
        }
        result.applied.formUnion(keys)
    }

    /// Library records for `keys`. An unknown item is nil (nothing to send). While library.json can't be read,
    /// nothing: the keys stay pending.
    func libraryRecords(for keys: [RecordKey]) -> [RecordKey: SyncRecord?] {
        guard libraryLoaded else { return [:] }
        func state<Item: LibraryItem>(_ key: RecordKey) -> LibraryItemState<Item>? {
            let id = UUID(uuidString: key.name)
            return self[keyPath: Item.list].first { $0.id == id }.map { LibraryItemState(item: $0, stamps: stamps($0)) }
        }
        var out: [RecordKey: SyncRecord?] = [:]
        for key in keys {
            let value: RecordValue? = switch key.kind {
            case .folder: state(key).map(RecordValue.folder)
            case .tag: state(key).map(RecordValue.tag)
            case .smartFolder: state(key).map(RecordValue.smartFolder)
            default: nil
            }
            guard let value else { out.updateValue(nil, forKey: key); continue }
            if let r = try? RecordCodec.encode(value, key: key) { out[key] = r }
        }
        return out
    }

    /// Drops the items `isGone` picks, with their stamps, and saves library.json. Returns their keys. Only tombstone GC
    /// drops an item: everything else marks it deleted.
    func dropLibraryItems(where isGone: (RecordKey, any LibraryItem, [String: Stamp]) -> Bool) throws -> Set<RecordKey> {
        guard libraryLoaded else { return [] }
        var keys: Set<RecordKey> = []
        func drop<Item: LibraryItem>(_: Item.Type) {
            for item in self[keyPath: Item.list] where isGone(item.key, item, stamps(item)) { keys.insert(item.key) }
            self[keyPath: Item.list].removeAll { keys.contains($0.key) }
        }
        drop(Folder.self)
        drop(Tag.self)
        drop(SmartFolder.self)
        guard !keys.isEmpty else { return [] }
        for key in keys { librarySync[key] = nil }
        try saveLibrary()
        return keys
    }

    /// Tags merged by a rename (`renameOrMergeTag`): the merged-away tag is tombstoned and every reference to it, in
    /// smart folders, notebooks and pages, moves to the tag it merged into. The map is kept (`SyncTracker.twins`), so a
    /// reference that arrives later (a page from a device that hadn't merged yet) is re-pointed by the next call.
    /// Run after every fetch.
    @discardableResult
    func applyTagAliases() throws -> Bool {
        guard libraryLoaded, !sync.twins.tags.isEmpty else { return false }
        let raw = sync.twins.tags
        func follow(_ id: UUID) -> UUID {
            var x = id, hops = 0
            while let y = raw[x], hops < 64 { x = y; hops += 1 }
            return x
        }
        let tags = raw.mapValues(follow)
        let before = library, now = Date.now
        try changeLibrary {
            for i in allTags.indices where tags[allTags[i].id] != nil && allTags[i].deletedAt == nil { allTags[i].deletedAt = now }
            for i in allSmartFolders.indices {
                allSmartFolders[i].query.rules = allSmartFolders[i].query.rules.map { rule in
                    switch rule {
                    case .tagsAny(let s): .tagsAny(Set(s.map { tags[$0] ?? $0 }))
                    case .tagsAll(let s): .tagsAll(Set(s.map { tags[$0] ?? $0 }))
                    default: rule
                    }
                }
            }
        }
        let hit = summaries.values.filter { !$0.allTagIDs.isDisjoint(with: tags.keys) }.map(\.id)
        try withOneIndexWrite { for id in hit { try updateNotebook(id) { $0.replaceTagIDs(tags) } } }
        return !hit.isEmpty || before.tags != allTags || before.smartFolders != allSmartFolders
    }

    /// Every library item's key (none while library.json can't be read).
    func libraryKeys() -> Set<RecordKey> {
        guard libraryLoaded else { return [] }
        return Set(allFolders.map(\.key) + allTags.map(\.key) + allSmartFolders.map(\.key))
    }
}
