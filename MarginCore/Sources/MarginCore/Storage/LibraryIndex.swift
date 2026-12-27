import Foundation

/// `index.bin`: what the library grid needs from every notebook, so a launch opens none of them (ADR-034).
///
/// Layout: magic, version, `[(notebook id, lastOpenedAt)]`, the summaries, the unreadable packages. The dates come first,
/// and that part never changes, because they are the one thing here that can't be rebuilt from the notebooks: opening a
/// notebook writes its date only here. So they are read whatever the version, and even if the rest is damaged.
struct LibraryIndex: Sendable {
    var notebooks: [NotebookSummary]
    /// Packages whose notebook.json couldn't be read.
    var unreadable: [UUID]

    static let version: UInt8 = 3
    static let magic = "MRGI"

    func encoded() -> Data {
        var w = BinaryWriter(capacity: 64 + notebooks.count * 200 + unreadable.count * 16)
        w.writeHeader(magic: Self.magic, version: Self.version)
        let opened = notebooks.compactMap { s in s.lastOpenedAt.map { (s.id, $0) } }
        w.writeList(opened) { w, item in
            w.writeUUID(item.0)
            w.writeDate(item.1)
        }
        w.writeList(notebooks) { $0.writeSummary($1) }
        w.writeList(unreadable) { $0.writeUUID($1) }
        return w.data
    }

    /// `index` is nil if the file is missing, damaged or of another version: then it is rebuilt from the notebooks, and
    /// `opened` has the dates to keep.
    static func read(_ url: URL) -> (index: LibraryIndex?, opened: [UUID: Date]) {
        var opened: [UUID: Date] = [:]
        guard let data = try? Layout.readIfExists(url) else { return (nil, opened) }
        let index = try? data.withUnsafeBytes { raw in
            var r = BinaryReader(raw: raw)
            let found = try r.readHeader(magic: magic)
            let dates = try r.readList(itemBytes: 24) { r in (try r.readUUID(), try r.readDate()) }
            opened = Dictionary(dates, uniquingKeysWith: max)
            guard found == version else { throw BinaryError.unsupportedVersion(found) }
            let notebooks = try r.readList(itemBytes: 81) { try $0.readSummary(opened: opened) }
            let unreadable = try r.readList(itemBytes: 16) { try $0.readUUID() }
            try r.requireEnd()
            return LibraryIndex(notebooks: notebooks, unreadable: unreadable)
        }
        return (index, opened)
    }
}

/// Writes the index in the order the changes were made: a slower background write never replaces a newer index.
final class IndexWriter: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: UInt64 = 0

    func write(_ index: LibraryIndex, to url: URL, generation: UInt64) throws {
        try lock.withLock {
            guard generation >= latest else { return }
            try index.encoded().write(to: url, options: .atomic)
            latest = generation
        }
    }
}

private let patterns: [PaperStyle.Pattern] = [.blank, .lined, .grid, .dotted, .cornell, .checklist, .music]

private extension BinaryWriter {
    mutating func writeSummary(_ s: NotebookSummary) {
        writeUUID(s.id)
        writeString(s.title)
        writeColor(s.coverColor)
        writeIDs(s.folderIDs)
        writeIDs(s.tagIDs)
        writeBool(s.isFavorite)
        writeDate(s.createdAt)
        writeDate(s.modifiedAt)
        writeOptional(s.deletedAt) { $0.writeDate($1) }
        writeU32(UInt32(s.pageCount))
        writeOptional(s.firstPageID) { $0.writeUUID($1) }
        writeCase(s.defaultPaper.pattern, of: patterns)
        writeDouble(s.defaultPaper.spacing)
        writeColor(s.defaultPaper.lineColor)
        writeColor(s.defaultPaper.backgroundColor)
        writeList(s.annotatedPages) { w, page in
            w.writeUUID(page.pageID)
            w.writeU32(UInt32(page.index))
            w.writeIDs(page.tagIDs)
            w.writeList(page.links) { $0.writeLink($1) }
        }
        writeBool(s.hasPDF)
        writeIDs(s.trashedPageTagIDs)
    }

    mutating func writeLink(_ link: PageLink) {
        writeUUID(link.id)
        writeRect(link.rect)
        writeUUID(link.target.notebookID)
        writeOptional(link.target.pageID) { $0.writeUUID($1) }
        writeOptional(link.target.rect) { $0.writeRect($1) }
    }

    mutating func writeIDs(_ ids: Set<UUID>) { writeList(ids) { $0.writeUUID($1) } }
}

private extension BinaryReader {
    mutating func readSummary(opened: [UUID: Date]) throws -> NotebookSummary {
        let id = try readUUID()
        return NotebookSummary(
            id: id,
            title: try readString(),
            coverColor: try readColor(),
            folderIDs: try readIDs(),
            tagIDs: try readIDs(),
            isFavorite: try readBool(),
            createdAt: try readDate(),
            modifiedAt: try readDate(),
            lastOpenedAt: opened[id],
            deletedAt: try readOptional { try $0.readDate() },
            pageCount: Int(try readU32()),
            firstPageID: try readOptional { try $0.readUUID() },
            defaultPaper: PaperStyle(pattern: try readCase(of: patterns), spacing: try readDouble(),
                                     lineColor: try readColor(), backgroundColor: try readColor()),
            annotatedPages: try readList(itemBytes: 28) { r in
                AnnotatedPage(pageID: try r.readUUID(), index: Int(try r.readU32()), tagIDs: try r.readIDs(),
                              links: try r.readList(itemBytes: 66) { try $0.readLink() })
            },
            hasPDF: try readBool(),
            trashedPageTagIDs: try readIDs()
        )
    }

    mutating func readLink() throws -> PageLink {
        PageLink(id: try readUUID(), rect: try readRect(),
                 target: LinkTarget(notebookID: try readUUID(), pageID: try readOptional { try $0.readUUID() },
                                    rect: try readOptional { try $0.readRect() }))
    }

    mutating func readIDs() throws -> Set<UUID> { Set(try readList(itemBytes: 16) { try $0.readUUID() }) }
}
