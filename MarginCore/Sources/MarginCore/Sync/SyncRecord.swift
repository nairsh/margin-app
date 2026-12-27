import Foundation

/// Names one record. Maps 1:1 onto a CKRecord.ID (zone + record name) plus its record type.
public struct RecordKey: Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case notebook, page, inkChunk, asset, folder, tag, recording, card, smartFolder, purge

        /// Merge and send order: a tombstone first, then the notebook (so its children never wait), the library,
        /// pages, ink, sidecar items, and assets last.
        public var rank: Int {
            switch self {
            case .purge: 0
            case .notebook: 1
            case .folder, .tag, .smartFolder: 2
            case .page: 3
            case .inkChunk: 4
            case .recording, .card: 5
            case .asset: 6
            }
        }
    }
    /// "Library" | "NB-<NotebookUUID>"
    public var zone: String
    public var kind: Kind
    /// UUID | "<pageUUID>.<chunk>" | asset sha256. Recordings and cards (ADR-013 sidecar items): their UUID.
    public var name: String

    public init(zone: String, kind: Kind, name: String) { self.zone = zone; self.kind = kind; self.name = name }

    static let libraryZone = "Library"
    public static func zone(_ notebook: UUID) -> String { "NB-\(notebook.uuidString)" }
    public static func notebook(_ id: UUID) -> RecordKey { RecordKey(zone: zone(id), kind: .notebook, name: id.uuidString) }
    public static func page(_ nb: UUID, _ page: UUID) -> RecordKey { RecordKey(zone: zone(nb), kind: .page, name: page.uuidString) }
    public static func inkChunk(_ nb: UUID, page: UUID, chunk: String) -> RecordKey {
        RecordKey(zone: zone(nb), kind: .inkChunk, name: "\(page.uuidString).\(chunk)")
    }
    public static func asset(_ nb: UUID, sha: String) -> RecordKey { RecordKey(zone: zone(nb), kind: .asset, name: sha) }
    public static func recording(_ nb: UUID, _ id: UUID) -> RecordKey { RecordKey(zone: zone(nb), kind: .recording, name: id.uuidString) }
    public static func card(_ nb: UUID, _ id: UUID) -> RecordKey { RecordKey(zone: zone(nb), kind: .card, name: id.uuidString) }
    /// A purged notebook's tombstone (ADR-015), in that notebook's zone.
    public static func purge(_ nb: UUID) -> RecordKey { RecordKey(zone: zone(nb), kind: .purge, name: nb.uuidString) }
    public static func folder(_ id: UUID) -> RecordKey { RecordKey(zone: libraryZone, kind: .folder, name: id.uuidString) }
    public static func tag(_ id: UUID) -> RecordKey { RecordKey(zone: libraryZone, kind: .tag, name: id.uuidString) }
    static func smartFolder(_ id: UUID) -> RecordKey { RecordKey(zone: libraryZone, kind: .smartFolder, name: id.uuidString) }

    /// The notebook a "NB-<uuid>" zone belongs to; nil for the library zone.
    public var notebookID: UUID? { zone.hasPrefix("NB-") ? UUID(uuidString: String(zone.dropFirst(3))) : nil }

    /// (page, chunk) of an inkChunk key.
    var chunkParts: (page: UUID, chunk: String)? {
        let parts = name.split(separator: ".", maxSplits: 1)
        guard kind == .inkChunk, parts.count == 2, let page = UUID(uuidString: String(parts[0])) else { return nil }
        return (page, String(parts[1]))
    }

    static func sortsBefore(_ a: RecordKey, _ b: RecordKey) -> Bool {
        (a.zone, a.kind.rawValue, a.name) < (b.zone, b.kind.rawValue, b.name)
    }
}

/// What goes over the wire. The adapter copies `payload` into one CKRecord field (or a CKAsset when large).
public struct SyncRecord: Sendable, Equatable {
    /// The schema every record is written with. A reader refuses (holds) a record with a newer schema, so a future
    /// format change bumps this; nothing older is read.
    public static let currentSchema = 7
    public var key: RecordKey
    public var schema: Int
    /// lzfse(JSON(value)); empty for assets.
    public var payload: Data
    /// Asset bytes (assets/<sha>), sent as a CKAsset.
    public var file: URL?
    /// The adapter puts the payload in a CKAsset (CloudKit records max out at 1 MB).
    public var shipAsAsset: Bool { payload.count > 700_000 }

    public init(key: RecordKey, schema: Int = currentSchema, payload: Data, file: URL? = nil) {
        self.key = key; self.schema = schema; self.payload = payload; self.file = file
    }
}

enum RecordValue: Sendable, Equatable {
    case notebook(NotebookState)
    case page(PageState)
    case inkChunk(pageID: UUID, [ElementState])
    case asset(sha: String, URL)
    case folder(LibraryItemState<Folder>)
    case tag(LibraryItemState<Tag>)
    case recording(RecordingState)
    case card(CardState)
    case smartFolder(LibraryItemState<SmartFolder>)
    case purge(PurgeState)

    var maxStamp: Stamp {
        switch self {
        case .notebook(let s): (s.stamps.values.max() ?? .zero).maxed(s.folders.values.map(\.s)).maxed(s.tags.values.map(\.s))
        case .page(let s): s.meta.maxStamp
        case .inkChunk(_, let states): states.map(\.meta.maxStamp).max() ?? .zero
        case .asset: .zero
        case .folder(let s): s.stamps.values.max() ?? .zero
        case .tag(let s): s.stamps.values.max() ?? .zero
        case .recording(let s): s.maxStamp
        case .card(let s): s.maxStamp
        case .smartFolder(let s): s.stamps.values.max() ?? .zero
        case .purge(let s): s.s
        }
    }
}

extension Stamp {
    func maxed(_ others: [Stamp]) -> Stamp { others.reduce(self, max) }
}

enum RecordCodec {
    static func encode(_ v: RecordValue, key: RecordKey) throws -> SyncRecord {
        let value: any Encodable
        switch v {
        case .notebook(let s): value = s
        case .page(let s): value = s
        case .inkChunk(_, let s): value = s
        case .folder(let s): value = s
        case .tag(let s): value = s
        case .recording(let s): value = s
        case .card(let s): value = s
        case .smartFolder(let s): value = s
        case .purge(let s): value = s
        case .asset(_, let url): return SyncRecord(key: key, payload: Data(), file: url)
        }
        return SyncRecord(key: key, payload: try (sortedJSON(value) as NSData).compressed(using: .lzfse) as Data)
    }

    /// A newer schema throws `SyncError.newerSchema`: hold the record, never resave it.
    static func decode(_ r: SyncRecord) throws -> RecordValue {
        guard r.schema <= SyncRecord.currentSchema else { throw SyncError.newerSchema(r.schema) }
        let bad = SyncError.badRecord(r.key.name)
        func payload<T: Decodable>() throws -> T {
            try JSONDecoder().decode(T.self, from: (r.payload as NSData).decompressed(using: .lzfse) as Data)
        }
        /// The payload, which must be the one its key names.
        func value<T: Decodable>(_ id: (T) -> UUID) throws -> T {
            let s: T = try payload()
            guard id(s).uuidString == r.key.name else { throw bad }
            return s
        }
        /// Also the one of its zone: a purge must never delete another notebook.
        func zoneValue<T: Decodable>(_ id: (T) -> UUID) throws -> T {
            guard r.key.notebookID?.uuidString == r.key.name else { throw bad }
            return try value(id)
        }
        func libraryValue<Item: LibraryItem>() throws -> LibraryItemState<Item> {
            guard r.key.zone == RecordKey.libraryZone else { throw bad }
            return try value(\.item.id)
        }
        switch r.key.kind {
        case .notebook: return .notebook(try zoneValue(\.id))
        case .purge: return .purge(try zoneValue(\.id))
        case .page: return .page(try value(\.info.id))
        case .recording: return .recording(try value(\.recording.id))
        case .card: return .card(try value(\.card.id))
        case .folder: return .folder(try libraryValue())
        case .tag: return .tag(try libraryValue())
        case .smartFolder: return .smartFolder(try libraryValue())
        case .inkChunk:
            guard let (page, chunk) = r.key.chunkParts else { throw bad }
            let states: [ElementState] = try payload()
            guard states.allSatisfy({ $0.meta.chunk == chunk }) else { throw bad }
            return .inkChunk(pageID: page, states)
        case .asset:
            guard let file = r.file else { throw bad }
            return .asset(sha: r.key.name, file)
        }
    }
}

enum RecordMapper {
    /// Builds the current local state for each key of this notebook. nil = no longer exists here (drop the key).
    /// Keys of other zones, and of pages whose content can't be read, are left out (they stay pending).
    /// Ink chunks are grouped per page in ONE pass over that page's elements and removed list.
    /// Recording and card keys need `package` (their sidecar files live there); without it they are left out.
    static func records(for keys: Set<RecordKey>, notebook: Notebook, content: (UUID) throws -> PageContent,
                        assetURL: (String) -> URL, package: URL? = nil) throws -> [RecordKey: SyncRecord?] {
        let zone = RecordKey.zone(notebook.id)
        var out: [RecordKey: SyncRecord?] = [:]
        var chunks: [UUID: Set<String>] = [:]
        lazy var pages = pageStates(notebook)
        // An unreadable or newer sidecar (ADR-005) leaves only its own keys out (they stay pending), as no entry: an
        // entry with nil means gone, and the key would be dropped.
        lazy var recordings: [String: RecordingState]? = package.flatMap { try? sidecarItems($0) }
        lazy var cards: [String: CardState]? = package.flatMap { try? sidecarItems($0) }
        func put(_ key: RecordKey, _ value: RecordValue?) throws {
            out.updateValue(try value.map { try RecordCodec.encode($0, key: key) }, forKey: key)
        }
        for key in keys where key.zone == zone {
            switch key.kind {
            case .notebook:
                try put(key, key.name == notebook.id.uuidString ? .notebook(notebookState(notebook)) : nil)
            case .page:
                try put(key, UUID(uuidString: key.name).flatMap { pages[$0] }.map(RecordValue.page))
            case .inkChunk:
                if let (page, chunk) = key.chunkParts { chunks[page, default: []].insert(chunk) } else { try put(key, nil) }
            case .asset:
                let url = assetURL(key.name)
                try put(key, FileManager.default.fileExists(atPath: url.path) ? .asset(sha: key.name, url) : nil)
            case .recording:
                guard let recordings else { continue }
                try put(key, recordings[key.name].map(RecordValue.recording))
            case .card:
                guard let cards else { continue }
                try put(key, cards[key.name].map(RecordValue.card))
            case .folder, .tag, .smartFolder, .purge:
                continue   // library zone and tombstones: built by LibraryStore.outgoingRecords
            }
        }
        for (pageID, wanted) in chunks {
            // A page this notebook never kept (e.g. made, then lost to a relaunch without saving) is gone: nil acks
            // its chunks. A known page that can't be read keeps them pending.
            if let s = notebook.sync, s.pages[pageID] == nil {
                for chunk in wanted { try put(.inkChunk(notebook.id, page: pageID, chunk: chunk), nil) }
                continue
            }
            guard let c = try? content(pageID), let sync = c.sync else { continue }
            var groups: [String: [ElementState]] = [:]
            for list in [c.elements, sync.removed] {
                for e in list { if let m = sync.meta[e.id], wanted.contains(m.chunk) { groups[m.chunk, default: []].append(ElementState(element: e, meta: m)) } }
            }
            for chunk in wanted {
                let key = RecordKey.inkChunk(notebook.id, page: pageID, chunk: chunk)
                try put(key, groups[chunk].map { .inkChunk(pageID: pageID, $0.sorted { UUID.precedes($0.element.id, $1.element.id) }) })
            }
        }
        return out
    }

    private static func sidecarItems<Item: SidecarItem>(_ package: URL) throws -> [String: Item] {
        let items: [Item] = try Sidecar.read(package)
        return Dictionary(items.map { ($0.itemID.uuidString, $0) }, uniquingKeysWith: { $0.joined($1) })
    }

    /// Every key this notebook has: for a first upload, or when pending.json was lost (`needsFullResend`).
    /// With `package`, also every recording and card (deleted ones too) and every recording's audio asset.
    static func allKeys(notebook: Notebook, content: (UUID) throws -> PageContent, package: URL? = nil) -> Set<RecordKey> {
        let id = notebook.id
        var keys: Set<RecordKey> = [.notebook(id)]
        for (pageID, _) in notebook.sync?.pages ?? [:] {
            keys.insert(.page(id, pageID))
            guard let c = try? content(pageID) else { continue }
            for m in (c.sync?.meta ?? [:]).values { keys.insert(.inkChunk(id, page: pageID, chunk: m.chunk)) }
            for case .image(let i) in c.elements + (c.sync?.removed ?? []) { keys.insert(.asset(id, sha: i.assetID)) }
        }
        for p in notebook.pages + (notebook.sync?.trashedPages ?? []) { if let pdf = p.pdfBacking { keys.insert(.asset(id, sha: pdf.assetID)) } }
        if let package {
            // An unreadable sidecar adds nothing here; its own writes refuse to touch it (ADR-005).
            let recordings: [RecordingState] = (try? Sidecar.read(package)) ?? []
            let cards: [CardState] = (try? Sidecar.read(package)) ?? []
            for r in recordings { keys.formUnion(r.syncKeys(notebook: id)) }
            for c in cards { keys.formUnion(c.syncKeys(notebook: id)) }
        }
        return keys
    }
}
