import CryptoKit
import Foundation

// Undo that survives relaunch and remote merges (ADR-017, docs/history.md "Undo").
//
// An undo entry names ids, never indices, and records the values it expects to find. Running one is an ordinary
// edit: `NotebookDocument` checks each part against the page as it is now, applies the parts that still fit and
// skips the rest (a skip never forces over another device's work), then stamps and saves it like any edit.

/// What one undo or redo did. `pageID`: the page to show. `skipped`: parts left alone because they were changed
/// since (on another device, or by a merge); element parts skipped this way are kept as an `undoSkipped` version.
public struct UndoResult: Sendable, Equatable {
    public let pageID: UUID?
    public let skipped: Int
    /// Page History versions actually queued by this step (not every skipped change has page content).
    public let kept: Int
}

/// An element change by id. An id in both lists is an edit in place (revert it); only in `remove` is an element
/// to take off; only in `insert` is one to put back.
struct IDDiff: Codable, Sendable, Equatable {
    struct Insert: Codable, Sendable, Equatable {
        var element: CanvasElement
        /// The element below it (nil = the bottom). `index` is the fallback when that one is gone.
        var after: UUID?
        var index: Int
    }
    /// Values expected on the page now.
    var remove: [CanvasElement]
    /// Values to put back.
    var insert: [Insert]
    /// true: the ids only in `remove` and those only in `insert` are one replace (a stroke and the pieces the pixel
    /// eraser cut it into). They apply together or not at all. nil (not written) = part by part.
    var whole: Bool? = nil
}

/// What other devices wrote to an element: its value, and the groups (ADR-008) in it that are theirs.
struct RemoteWrite {
    var element: CanvasElement
    var groups: Set<ElementGroup>

    func over(_ e: CanvasElement) -> CanvasElement { groups.reduce(e) { $0.splice($1, from: element) } }
}

/// One stored undo or redo step. Each case holds what it expects to find, so a change made since (here or on
/// another device) is detected and left alone. Tag ids are sorted arrays, so the file's bytes are stable.
indirect enum UndoOp: Codable, Sendable, Equatable {
    case elements(page: UUID, IDDiff)
    /// Brings a page back from sync's trash. `content` is used only by a notebook without a sync block (memory
    /// only); it is never written to undo.json. `trs`: the page's trash stamp right after this device's delete
    /// (`PageMeta.trs`); another value means it was restored or deleted again since, and the part is skipped.
    /// nil (no sync block, or an entry from before it was recorded) = not checked.
    case insertPage(PageInfo, after: UUID?, index: Int, content: PageContent?, trs: Stamp? = nil)
    /// `expect`: `digest` of the page's elements, so a page another device drew on is not removed. `trs`: as for
    /// `insertPage`, so a page another device trashed and restored since is not removed over that restore.
    case removePage(UUID, expect: Data, trs: Stamp? = nil)
    case movePage(UUID, after: UUID?, index: Int, expectAfter: UUID?)
    case title(expect: String, set: String)
    case page(UUID, expect: PageValue, set: PageValue)
    case pageTags(UUID, add: [UUID], remove: [UUID])
    case pageLinks(UUID, remove: [PageLink], insert: [PageLink])
    case batch([UndoOp])

    /// The page to show after running it.
    var pageID: UUID? {
        switch self {
        case .elements(let id, _), .removePage(let id, _, _), .movePage(let id, _, _, _), .page(let id, _, _),
             .pageTags(let id, _, _), .pageLinks(let id, _, _): id
        case .insertPage(let page, _, _, _, _): page.id
        case .batch(let ops): ops.lazy.compactMap(\.pageID).first
        case .title: nil
        }
    }

    /// Pages whose content or paper it changes: the history capture points.
    var contentPages: Set<UUID> {
        switch self {
        case .elements(let id, _): [id]
        case .page(let id, _, let value): value.isContent ? [id] : []
        case .batch(let ops): ops.reduce(into: []) { $0.formUnion($1.contentPages) }
        default: []
        }
    }

    /// Rough encoded size, for the undo.json cap.
    var estimatedBytes: Int {
        switch self {
        case .elements(_, let d): 100 + d.remove.reduce(0) { $0 + $1.estimatedBytes } + d.insert.reduce(0) { $0 + $1.element.estimatedBytes + 60 }
        case .pageLinks(_, let r, let i): 100 + 200 * (r.count + i.count)
        case .pageTags(_, let a, let r): 100 + 40 * (a.count + r.count)
        case .batch(let ops): ops.reduce(20) { $0 + $1.estimatedBytes }
        default: 400
        }
    }

    /// The form written to undo.json: no page content.
    var stored: UndoOp {
        switch self {
        case .insertPage(let p, let after, let index, _, let trs): .insertPage(p, after: after, index: index, content: nil, trs: trs)
        case .batch(let ops): .batch(ops.map(\.stored))
        default: self
        }
    }

    /// Sets each page part's trash stamp to `trs(page)` (the page's `PageMeta.trs`); nil keeps the one it has.
    func withTrashStamps(_ trs: (UUID) -> Stamp?) -> UndoOp {
        switch self {
        case .insertPage(let p, let after, let index, let content, let old):
            .insertPage(p, after: after, index: index, content: content, trs: trs(p.id) ?? old)
        case .removePage(let id, let expect, let old): .removePage(id, expect: expect, trs: trs(id) ?? old)
        case .batch(let ops): .batch(ops.map { $0.withTrashStamps(trs) })
        default: self
        }
    }

    /// The parts that put an erased element back on `page` take over what another device wrote to it. nil = nothing
    /// to change.
    func taking(_ writes: [UUID: RemoteWrite], on page: UUID) -> UndoOp? {
        switch self {
        case .elements(let p, var d) where p == page && d.insert.contains { writes[$0.element.id] != nil }:
            let inPlace = Set(d.remove.map(\.id))
            var changed = false
            for i in d.insert.indices where !inPlace.contains(d.insert[i].element.id) {
                guard let new = writes[d.insert[i].element.id]?.over(d.insert[i].element), new != d.insert[i].element else { continue }
                d.insert[i].element = new
                changed = true
            }
            return changed ? .elements(page: p, d) : nil
        case .batch(var ops):
            var changed = false
            for i in ops.indices { if let o = ops[i].taking(writes, on: page) { ops[i] = o; changed = true } }
            return changed ? .batch(ops) : nil
        default: return nil
        }
    }

    /// SHA-256 over the elements' refs in draw order.
    static func digest(_ elements: [CanvasElement]) -> Data {
        var h = SHA256()
        for e in elements { h.update(data: ElementBlob.ref(e).bytes) }
        return Data(h.finalize())
    }
}

/// A value of a page that is replaced as a whole.
enum PageValue: Codable, Sendable, Equatable {
    case paper(PaperStyle)
    /// nil = not bookmarked.
    case bookmark(String?)
    /// "Rotate page" (ADR-028). The turned elements and links are changes of their own.
    case shape(PageShape)

    /// Page content: page history keeps the page as it was before. A bookmark is organisation.
    var isContent: Bool { if case .bookmark = self { false } else { true } }

    /// What `page` has now in this value's place.
    func current(on page: PageInfo) -> PageValue {
        switch self {
        case .paper: .paper(page.paper)
        case .bookmark: .bookmark(page.bookmark)
        case .shape: .shape(PageShape(page))
        }
    }

    func apply(to page: inout PageInfo) {
        switch self {
        case .paper(let paper): page.paper = paper
        case .bookmark(let title): page.bookmark = title
        case .shape(let shape):
            page.size = shape.size
            page.pdfBacking?.rotation = PageRotation.normalized(shape.pdfRotation)
        }
    }
}

/// What "Rotate page" changes on the page itself (ADR-028): its size, and the extra turn of the PDF behind it
/// (always 0 for a page without a PDF).
public struct PageShape: Codable, Sendable, Hashable {
    public var size: PageSize
    var pdfRotation: Int

    public init(size: PageSize, pdfRotation: Int) {
        self.size = size
        self.pdfRotation = pdfRotation
    }

    public init(_ page: PageInfo) {
        self.init(size: page.size, pdfRotation: page.pdfBacking?.rotation ?? 0)
    }

    /// After `quarterTurns` more clockwise quarter turns. A page without a PDF keeps `pdfRotation` 0.
    func turned(_ quarterTurns: Int, hasPDF: Bool) -> PageShape {
        PageShape(size: PageRotation.rotatedSize(size, quarterTurns: quarterTurns),
                  pdfRotation: hasPDF ? PageRotation.normalized(pdfRotation + quarterTurns) : 0)
    }

    /// For a PDF page: the clockwise quarter turns (0...3) from this shape to `other`, read from the PDF turns, when
    /// the sizes agree with them; nil when they don't. A plain page's turns leave no record but its size, so this
    /// can't tell a quarter turn's direction there (`NotebookDocument.fitted` handles that case).
    public func quarterTurns(to other: PageShape) -> Int? {
        let q: Int = PageRotation.normalized(other.pdfRotation - pdfRotation)
        return PageRotation.rotatedSize(size, quarterTurns: q) == other.size ? q : nil
    }
}

/// `<package>/undo.json`. Local only: never synced, exported or copied. Oldest entries first.
///
/// While the user works, a save appends what changed as one more line (`UndoChange`) instead of writing up to 8 MB
/// again (THE-71). `NotebookDocument.checkpoint` (close, background) has the next save write the whole file again.
/// A version of the app that knows no such lines can't decode the file with them, so it starts with empty stacks: it
/// never runs steps older than the page.
struct UndoFile: Codable, Sendable, Equatable {
    static let currentFormat = 2
    var format = UndoFile.currentFormat
    var notebook: UUID
    var undo: [UndoOp]
    var redo: [UndoOp]

    static func url(_ package: URL) -> URL { package.appending(path: "undo.json") }

    /// nil when missing, unreadable, newer, or for another notebook: the stacks start empty and the file is
    /// replaced on the next write.
    static func read(_ package: URL, notebook: UUID) -> UndoFile? {
        guard let data = try? Layout.readIfExists(url(package)) else { return nil }
        let lines = data.split(separator: UndoChange.newline)   // JSON has no raw line break in a string
        guard let first = lines.first, var file = try? JSONDecoder().decode(UndoFile.self, from: first),
              file.format == currentFormat, file.notebook == notebook else { return nil }
        for line in lines.dropFirst() {
            // The app was ended while it appended this one: the stacks are those of the save before, as when it is
            // ended just before undo.json is written.
            guard let change = try? JSONDecoder().decode(UndoChange.self, from: line),
                  let undo = change.undo.applied(to: file.undo), let redo = change.redo.applied(to: file.redo) else { break }
            (file.undo, file.redo) = (undo, redo)
        }
        return file
    }

}

private extension Data {
    mutating func appendList(_ items: [Data]) {
        for (i, d) in items.enumerated() {
            if i > 0 { append(0x2C) }
            append(d)
        }
    }
}

/// A line appended to undo.json: how both stacks changed since the line before it.
struct UndoChange: Decodable {
    static let newline: UInt8 = 0x0A

    /// The new stack: the old one without its first `drop` entries, `keep` entries of that, then `add`.
    struct Splice: Decodable {
        var drop: Int, keep: Int
        var add: [UndoOp]

        /// nil when it doesn't fit the stack.
        func applied(to old: [UndoOp]) -> [UndoOp]? {
            guard drop >= 0, keep >= 0, drop <= old.count, keep <= old.count - drop else { return nil }
            return old[drop..<(drop + keep)] + add
        }
    }
    var undo: Splice
    var redo: Splice

    /// The line that turns `old` into `new`, with the line break before it.
    static func line(from old: UndoPayload, to new: UndoPayload) -> Data {
        var out = Data([newline])
        func append(_ old: [Data], _ new: [Data]) {
            let drop = new.first.flatMap { old.firstIndex(of: $0) } ?? old.count
            var keep = 0
            while drop + keep < old.count, keep < new.count, old[drop + keep] == new[keep] { keep += 1 }
            out.append(contentsOf: "{\"drop\":\(drop),\"keep\":\(keep),\"add\":[".utf8)
            out.appendList(Array(new[keep...]))
            out.append(contentsOf: "]}".utf8)
        }
        out.append(contentsOf: "{\"undo\":".utf8)
        append(old.undo, new.undo)
        out.append(contentsOf: ",\"redo\":".utf8)
        append(old.redo, new.redo)
        out.append(contentsOf: "}".utf8)
        return out
    }
}

/// One entry of the undo or redo stack. Its JSON is encoded once and reused by later saves: `NotebookWriter` alone reads
/// and writes it, under its lock, so no save encodes steps on the main actor. A changed entry is a new step.
final class UndoStep: @unchecked Sendable {
    let op: UndoOp
    private var json: Data?

    init(_ op: UndoOp) { self.op = op }

    /// Call under the writer's lock.
    fileprivate func encoded() throws -> Data {
        let data = try json ?? sortedJSON(op.stored)
        json = data
        return data
    }
    /// It no longer fits in undo.json. Call under the writer's lock.
    fileprivate func forgetJSON() { json = nil }
    /// Call when no save runs. For tests.
    var jsonBytes: Int { json?.count ?? 0 }
}

/// The stacks at the time of a save, oldest step first.
struct UndoSnapshot: Sendable {
    let notebook: UUID
    let undo: [UndoStep], redo: [UndoStep]
    let budget: Int
    /// Write the file whole, without appended changes.
    let whole: Bool

    /// What undo.json gets: the newest undo steps first, then redo, within `budget`. A step that doesn't fit stays in
    /// memory only. Call under the writer's lock.
    func payload() throws -> UndoPayload {
        var budget = budget
        func fit(_ steps: [UndoStep]) throws -> [Data] {
            var kept: [Data] = []
            for step in steps.reversed() {
                let size = step.op.estimatedBytes
                guard size <= budget else { step.forgetJSON(); continue }
                budget -= size
                kept.append(try step.encoded())
            }
            return kept.reversed()
        }
        let undo = try fit(undo)
        return UndoPayload(notebook: notebook, undo: undo, redo: try fit(redo))
    }
}

/// The steps in undo.json, each as JSON, so a save joins them instead of encoding 200 of them again.
struct UndoPayload: Sendable {
    let notebook: UUID
    let undo: [Data], redo: [Data]

    /// Appends to the file `old` describes, or replaces it (`whole`: always). Returns what the file is now.
    func write(to package: URL, after old: UndoOnDisk?, whole: Bool) throws -> UndoOnDisk {
        let url = UndoFile.url(package)
        if !whole, let old {
            let line = UndoChange.line(from: old.payload, to: self)
            // At most as much again as the file itself, so all the writing together stays about twice the steps.
            if old.appended + line.count <= max(UndoOnDisk.minAppend, old.base), old.append(line, to: url) {
                return UndoOnDisk(payload: self, base: old.base, appended: old.appended + line.count)
            }
        }
        let data = encoded()
        try data.write(to: url, options: .atomic)
        return UndoOnDisk(payload: self, base: data.count, appended: 0)
    }

    /// The bytes of `UndoFile` as sorted-key JSON.
    private func encoded() -> Data {
        var out = Data()
        out.reserveCapacity((undo + redo).reduce(80) { $0 + $1.count + 1 })
        out.append(contentsOf: "{\"format\":\(UndoFile.currentFormat),\"notebook\":\"\(notebook.uuidString)\",\"redo\":[".utf8)
        out.appendList(redo)
        out.append(contentsOf: "],\"undo\":[".utf8)
        out.appendList(undo)
        out.append(contentsOf: "]}".utf8)
        return out
    }
}

/// undo.json as this launch wrote it: the steps in it, the bytes of its first line and of the changes after that.
struct UndoOnDisk: Sendable {
    static let minAppend = 256 << 10
    let payload: UndoPayload
    let base: Int, appended: Int

    /// False when the file isn't the one this launch wrote or the disk is full. Half a line can be left then; readers
    /// stop there, and the caller replaces the file.
    fileprivate func append(_ line: Data, to url: URL) -> Bool {
        guard let file = try? FileHandle(forWritingTo: url) else { return false }
        defer { try? file.close() }
        do {
            guard try file.seekToEnd() == UInt64(base + appended) else { return false }
            try file.write(contentsOf: line)
            return true
        } catch { return false }
    }
}
