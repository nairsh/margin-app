import CoreGraphics
import Foundation

/// The binary form of `pages/<id>.json` and `pages/<id>.delta`: about 30 times faster than JSON with base64 points, and a
/// third smaller (ADR-031). Pages written before it are still JSON; the first full save rewrites them.
enum PageCodec {
    static let magic = "MRGP"
    static let deltaMagic = "MRGD"
    static let version: UInt8 = 1

    /// Size and time of the page file, stored in its delta: a delta never goes on top of a file that was changed or
    /// damaged since.
    struct StatSig: Equatable, Sendable {
        let size: Int64
        let mtimeSec: Int64
        let mtimeNsec: Int64

        static func of(_ url: URL) -> StatSig? {
            var st = Darwin.stat()
            guard lstat(url.path, &st) == 0 else { return nil }
            return StatSig(size: Int64(st.st_size), mtimeSec: Int64(st.st_mtimespec.tv_sec), mtimeNsec: Int64(st.st_mtimespec.tv_nsec))
        }
    }

    // MARK: Pages

    static func isBinary(_ data: Data) -> Bool { data.starts(with: magic.utf8) }

    static func encode(_ content: PageContent) -> Data {
        let removed = content.sync?.removed ?? []
        var w = BinaryWriter(capacity: 64 + size(content.elements) + size(removed) + (content.sync?.meta.count ?? 0) * 120)
        w.writeHeader(magic: magic, version: version)
        w.writeUUID(content.pageID)
        w.writeList(content.elements) { $0.writeElement($1) }
        w.writeOptional(content.sync) { w, sync in
            w.writeMeta(sync.meta)
            w.writeList(sync.removed) { $0.writeElement($1) }
        }
        return w.data
    }

    /// `pageID` is the page the file is named after. It wins over the id inside: in a damaged or copied file that one can
    /// name another page, whose ink must not be replaced.
    static func decode(_ data: Data, pageID: UUID) throws -> PageContent {
        do {
            guard isBinary(data) else {
                let stored = try JSONDecoder().decode(PageContent.self, from: data)
                var page = PageContent(pageID: pageID, elements: stored.elements)
                page.sync = stored.sync
                return page
            }
            return try data.withUnsafeBytes { raw in
                var r = BinaryReader(raw: raw)
                try r.readHeader(magic: magic, version: version)
                _ = try r.readUUID()
                var page = PageContent(pageID: pageID, elements: try r.readElements())
                page.sync = try r.readOptional { PageSyncMeta(meta: try $0.readMeta(), removed: try $0.readElements()) }
                try r.requireEnd()
                return page
            }
        } catch {
            throw StorageError.corruptPage(pageID)
        }
    }

    /// Roughly the bytes these elements take, so the buffer rarely grows.
    static func size(_ elements: [CanvasElement]) -> Int {
        elements.reduce(elements.count * 64) { total, e in
            guard case .stroke(let s) = e else { return total }
            return total + s.points.count * StrokePointCodec.bytesPerPoint
        }
    }

    // MARK: Deltas

    static func deltaURL(for pageFile: URL) -> URL {
        pageFile.deletingPathExtension().appendingPathExtension("delta")
    }

    /// The elements added since the page file with this `baseStat` was written, and their sync metadata.
    static func encodeDelta(baseStat: StatSig, elements: [CanvasElement], meta: [UUID: ElementMeta]) -> Data {
        var w = BinaryWriter(capacity: 64 + size(elements) + meta.count * 120)
        w.writeHeader(magic: deltaMagic, version: version)
        w.writeU64(UInt64(bitPattern: baseStat.size))
        w.writeU64(UInt64(bitPattern: baseStat.mtimeSec))
        w.writeU64(UInt64(bitPattern: baseStat.mtimeNsec))
        w.writeList(elements) { $0.writeElement($1) }
        w.writeMeta(meta)
        return w.data
    }

    /// Adds a delta to its page. One for another version of the page file is ignored; a damaged one throws.
    /// The date alone doesn't make it another version: an iPad set up from a device backup, or a copied library, can have
    /// the same files with other dates. A page written anew after the delta holds its elements, live or erased.
    static func applyDelta(_ data: Data, expectedBaseStat: StatSig, to content: inout PageContent) throws {
        try data.withUnsafeBytes { raw in
            var r = BinaryReader(raw: raw)
            try r.readHeader(magic: deltaMagic, version: version)
            let baseStat = StatSig(size: Int64(bitPattern: try r.readU64()), mtimeSec: Int64(bitPattern: try r.readU64()),
                                   mtimeNsec: Int64(bitPattern: try r.readU64()))
            guard baseStat.size == expectedBaseStat.size else { return }
            let appended = try r.readElements()
            if baseStat != expectedBaseStat {
                let known = Set((content.elements + (content.sync?.removed ?? [])).map(\.id))
                guard !appended.contains(where: { known.contains($0.id) }) else { return }
            }
            let meta = try r.readMeta()
            try r.requireEnd()

            content.elements.append(contentsOf: appended)
            if !meta.isEmpty {
                var sync = content.sync ?? PageSyncMeta(meta: [:], removed: [])
                content.sync = nil   // one owner, so the merge below doesn't copy it
                sync.meta.merge(meta) { $1 }
                content.sync = sync
            }
        }
    }
}

private let tools: [InkTool] = [.pen, .pencil, .highlighter]
/// The pen style and the line style share a byte: the first three values, from before there were line styles, are solid.
private struct InkStyleByte: Equatable { let pen: PenStyle, line: LineStyle }
private let inkStyles: [InkStyleByte] = [LineStyle.solid, .dashed, .dotted].flatMap { line in
    [PenStyle.fountain, .ball, .brush].map { InkStyleByte(pen: $0, line: line) }
}
private let aligns: [TextAlign] = [.left, .center, .right, .justified]

/// Which styles a `TextRun` has: one bit each.
private struct RunFlags: OptionSet {
    let rawValue: UInt8
    static let bold = RunFlags(rawValue: 1 << 0)
    static let italic = RunFlags(rawValue: 1 << 1)
    static let underline = RunFlags(rawValue: 1 << 2)
    static let strikethrough = RunFlags(rawValue: 1 << 3)
    static let font = RunFlags(rawValue: 1 << 4)
    static let fontSize = RunFlags(rawValue: 1 << 5)
    static let color = RunFlags(rawValue: 1 << 6)
    static let highlight = RunFlags(rawValue: 1 << 7)
}

extension BinaryWriter {
    mutating func writeElement(_ e: CanvasElement) {
        switch e {
        case .stroke(let s):
            writeU8(0)
            writeUUID(s.id)
            writeCase(s.tool, of: tools)
            writeCase(InkStyleByte(pen: s.penStyle, line: s.lineStyle), of: inkStyles)
            writeColor(s.color)
            writeU32(s.width.bitPattern)
            writeOptional(s.startedAt) { $0.writeDate($1) }
            writeU32(UInt32(s.points.count))
            writePoints(s.points)
        case .text(let t):
            writeU8(1)
            writeUUID(t.id)
            writeRect(t.frame)
            writeDouble(t.fontSize)
            writeColor(t.color)
            writeOptional(t.fillColor) { $0.writeColor($1) }
            writeString(t.text)
            writeList(t.runs) { $0.writeRun($1) }
        case .image(let i):
            writeU8(2)
            writeUUID(i.id)
            writeRect(i.frame)
            writeString(i.assetID)
        }
    }

    private mutating func writeRun(_ r: TextRun) {
        var flags: RunFlags = []
        if r.bold { flags.insert(.bold) }
        if r.italic { flags.insert(.italic) }
        if r.underline { flags.insert(.underline) }
        if r.strikethrough { flags.insert(.strikethrough) }
        if r.font != nil { flags.insert(.font) }
        if r.fontSize != nil { flags.insert(.fontSize) }
        if r.color != nil { flags.insert(.color) }
        if r.highlight != nil { flags.insert(.highlight) }
        writeU32(UInt32(bitPattern: Int32(clamping: r.start)))
        writeU32(UInt32(bitPattern: Int32(clamping: r.length)))
        writeU8(flags.rawValue)
        writeCase(r.align, of: [nil] + aligns)
        if let font = r.font { writeString(font) }
        if let size = r.fontSize { writeDouble(size) }
        if let color = r.color { writeColor(color) }
        if let highlight = r.highlight { writeColor(highlight) }
    }

    /// Thousands of strokes share about ten chunk names, so those go in a table in front.
    fileprivate mutating func writeMeta(_ meta: [UUID: ElementMeta]) {
        let chunks = Array(Set(meta.values.lazy.map(\.chunk)))
        let index = Dictionary(uniqueKeysWithValues: chunks.enumerated().map { ($1, UInt32($0)) })
        writeList(chunks) { $0.writeString($1) }
        writeList(meta) { w, item in
            let m = item.value
            w.writeUUID(item.key)
            w.writeString(m.z.raw)
            w.writeStamp(m.zs)
            w.writeStamp(m.gs)
            w.writeStamp(m.ss)
            w.writeStamp(m.ts)
            w.writeBool(m.removed)
            w.writeStamp(m.rs)
            w.writeU32(index[m.chunk]!)
        }
    }
}

extension BinaryReader {
    fileprivate mutating func readElements() throws -> [CanvasElement] { try readList(itemBytes: 32) { try $0.readElement() } }

    mutating func readElement() throws -> CanvasElement {
        let kind = try readU8()
        let id = try readUUID()
        switch kind {
        case 0:
            let tool = try readCase(of: tools), style = try readCase(of: inkStyles)
            let color = try readColor(), width = Float(bitPattern: try readU32())
            let startedAt = try readOptional { try $0.readDate() }
            let points = try readPoints(count: Int(try readU32()))
            return .stroke(Stroke(id: id, tool: tool, color: color, width: width, points: points, penStyle: style.pen, lineStyle: style.line, startedAt: startedAt))
        case 1:
            let frame = try readRect(), fontSize = try readDouble(), color = try readColor()
            let fill = try readOptional { try $0.readColor() }
            return .text(TextElement(id: id, frame: frame, text: try readString(), fontSize: fontSize, color: color, fillColor: fill,
                                     runs: try readList(itemBytes: 10) { try $0.readRun() }))
        case 2:
            return .image(ImageElement(id: id, frame: try readRect(), assetID: try readString()))
        default:
            throw BinaryError.badValue
        }
    }

    private mutating func readRun() throws -> TextRun {
        let start = Int(Int32(bitPattern: try readU32())), length = Int(Int32(bitPattern: try readU32()))
        let flags = RunFlags(rawValue: try readU8())
        let align = try readCase(of: [nil] + aligns)
        return TextRun(
            start: start, length: length,
            bold: flags.contains(.bold), italic: flags.contains(.italic),
            underline: flags.contains(.underline), strikethrough: flags.contains(.strikethrough),
            font: flags.contains(.font) ? try readString() : nil,
            fontSize: flags.contains(.fontSize) ? try readDouble() : nil,
            color: flags.contains(.color) ? try readColor() : nil,
            highlight: flags.contains(.highlight) ? try readColor() : nil,
            align: align
        )
    }

    fileprivate mutating func readMeta() throws -> [UUID: ElementMeta] {
        let chunks = try readList(itemBytes: 4) { try $0.readString() }
        let items = try readList(itemBytes: 115) { r in
            let id = try r.readUUID(), z = OrderKey(try r.readString())
            var m = ElementMeta(z: z, stamp: try r.readStamp(), chunk: "")
            m.gs = try r.readStamp()
            m.ss = try r.readStamp()
            m.ts = try r.readStamp()
            m.removed = try r.readBool()
            m.rs = try r.readStamp()
            let chunk = Int(try r.readU32())
            guard chunks.indices.contains(chunk) else { throw BinaryError.badValue }
            m.chunk = chunks[chunk]
            return (id, m)
        }
        return Dictionary(items) { $1 }
    }
}
