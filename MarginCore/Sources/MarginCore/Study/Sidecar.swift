import Foundation

/// One stamped item in a per-notebook sidecar file (ADR-013). Items merge as a set: union by id, then `joined` per id.
/// `joined` must be commutative, associative and idempotent (ADR-008).
protocol SidecarItem: Codable, Sendable, Equatable {
    /// The file in the notebook's package that holds the items of this type.
    static var fileName: String { get }
    /// The sync record kind of one item (one record per item, in the notebook's zone).
    static var recordKind: RecordKey.Kind { get }
    /// Every field that syncs.
    static var fields: [StampedField<Self>] { get }
    var itemID: UUID { get }
    /// Tombstone: a deleted item stays in the file so the delete can travel to other devices.
    var deletedAt: Date? { get set }
    /// One stamp per field written so far. A new item has one, `.zero`, for every field but "deleted".
    var stamps: [String: Stamp] { get set }
    func joined(_ other: Self) -> Self
    /// Assets the item needs on the other device (a recording's audio).
    var assetIDs: [String] { get }
}

extension SidecarItem {
    var assetIDs: [String] { [] }
    var maxStamp: Stamp { stamps.values.max() ?? .zero }

    func key(in notebook: UUID) -> RecordKey {
        RecordKey(zone: RecordKey.zone(notebook), kind: Self.recordKind, name: itemID.uuidString)
    }

    /// The item's record and its assets' records.
    func syncKeys(notebook id: UUID) -> Set<RecordKey> { Set([key(in: id)] + assetIDs.map { .asset(id, sha: $0) }) }

    /// Puts `h` on every field that differs from `before`, or on the whole item when it is new.
    mutating func stamp(_ h: Stamp, since before: Self? = nil) {
        guard let before else { stamps = stamps.mapValues { _ in h }; return }
        for field in Self.fields where field.differs(before, self) { stamps[field.name] = h }
    }
}

/// `{"format": 1, "items": [...]}`, items sorted by id, keys sorted, so equal states are equal bytes.
enum Sidecar {
    static let format = 1

    private struct File<Item: SidecarItem>: Codable { var format: Int; var items: [Item] }
    private struct Probe: Decodable { var format: Int }

    /// Missing file = no items. A newer format or an unreadable file throws and is never overwritten (ADR-005).
    static func read<Item: SidecarItem>(_ package: URL) throws -> [Item] {
        let url = package.appending(path: Item.fileName)
        guard let data = try Layout.readIfExists(url) else { return [] }
        let version = try Layout.decode(Probe.self, data, from: url).format
        guard version <= format else { throw StorageError.unsupportedFormatVersion(found: version, supported: format) }
        return try Layout.decode(File<Item>.self, data, from: url).items
    }

    /// Atomic. Never creates the package folder, so a purged notebook can't come back.
    static func write<Item: SidecarItem>(_ items: [Item], to package: URL) throws {
        try sortedJSON(File(format: format, items: sorted(items)))
            .write(to: package.appending(path: Item.fileName), options: .atomic)
    }

    /// Set merge: every id from both sides, joined per id.
    static func merged<Item: SidecarItem>(_ a: [Item], _ b: [Item]) -> [Item] {
        var byID = Dictionary(a.map { ($0.itemID, $0) }, uniquingKeysWith: { $0.joined($1) })
        for item in b { byID[item.itemID] = byID[item.itemID].map { $0.joined(item) } ?? item }
        return sorted(Array(byID.values))
    }

    static func sorted<Item: SidecarItem>(_ items: [Item]) -> [Item] { items.sorted { UUID.precedes($0.itemID, $1.itemID) } }

    /// The merge path for fetched items: joins them into the file at once (atomic) and writes only a real change.
    /// A newer or unreadable file throws and is left alone.
    @MainActor static func apply<Item: SidecarItem>(_ incoming: [Item], to package: URL, tracker: SyncTracker) throws {
        guard !incoming.isEmpty else { return }
        let local: [Item] = try read(package)
        let merged = Sidecar.merged(local, incoming)
        guard merged != sorted(local) else { return }
        try tracker.persist()   // the clock already observed these stamps
        try write(merged, to: package)
    }
}

extension LibraryStore {
    /// The recordings or cards of a notebook, deleted ones too. Throws when the notebook's package is gone.
    func sidecar<Item: SidecarItem>(_ notebookID: UUID) throws -> [Item] {
        let package = Layout.package(rootURL, notebookID)
        guard FileManager.default.fileExists(atPath: package.path) else { throw StorageError.notebookNotFound(notebookID) }
        return try Sidecar.read(package)
    }

    /// Read, change, put one fresh stamp on the changed fields, mark changed items pending, persist the clock and pending
    /// keys, write. The stamps already in the file are observed first (S3), so an edit made after seeing another device's
    /// edit wins even on a slow clock. Pending is persisted before the file is written (the outbox rule).
    func updateSidecar<Item: SidecarItem, R>(_ notebookID: UUID, _ change: (inout [Item]) -> R) throws -> R {
        var items: [Item] = try sidecar(notebookID)
        for item in items { sync.observe(item.maxStamp) }
        let before = Dictionary(items.map { ($0.itemID, $0) }, uniquingKeysWith: { a, _ in a })
        let result = change(&items), h = sync.tick()
        for i in items.indices where before[items[i].itemID] != items[i] {
            items[i].stamp(h, since: before[items[i].itemID])
            sync.markPending(items[i].syncKeys(notebook: notebookID))
        }
        try sync.persist()
        try Sidecar.write(items, to: Layout.package(rootURL, notebookID))
        return result
    }

    /// Changes one item. nil, and nothing changes, when it is deleted or gone.
    @discardableResult
    func updateSidecarItem<Item: SidecarItem, R>(_ id: UUID, in notebookID: UUID, _ change: (inout Item) -> R) throws -> R? {
        try updateSidecar(notebookID) { (items: inout [Item]) in
            items.firstIndex { $0.itemID == id && $0.deletedAt == nil }.map { change(&items[$0]) }
        }
    }
}
