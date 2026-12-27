import Foundation
import Testing
@testable import MarginCore

// MARK: Records

@Test @MainActor func everyRecordValueRoundTrips() throws {
    let store = try freshStore()
    let (doc, page) = try store.newNotebook("R")
    try doc.apply(.add([inkStroke(), .text(TextElement(frame: .init(x: 1, y: 2, width: 3, height: 4), text: "hi"))]), to: page)
    try doc.setTitle("R2")
    let asset = try doc.addAsset(Data("bytes".utf8), kind: .image)
    var pending = store.sync.pending
    pending.insert(.asset(doc.notebook.id, sha: asset.id))
    let built = try records(pending, of: doc)
    #expect(built.count == pending.count && built.values.allSatisfy { $0 != nil })
    for record in built.values.compactMap({ $0 }) {
        let value = try RecordCodec.decode(record)
        #expect(try RecordCodec.encode(value, key: record.key) == record)
    }
    let folder = LibraryItemState(item: Folder(name: "F"), stamps: ["name": Stamp(millis: 1, counter: 0, replica: 1)])
    var deleted = Tag(name: "T", color: .white)
    deleted.deletedAt = .now
    let tag = LibraryItemState(item: deleted, stamps: ["deleted": Stamp(millis: 2, counter: 0, replica: 1)])
    for (v, key) in [(RecordValue.folder(folder), RecordKey(zone: RecordKey.libraryZone, kind: .folder, name: folder.item.id.uuidString)),
                     (.tag(tag), RecordKey(zone: RecordKey.libraryZone, kind: .tag, name: tag.item.id.uuidString))] {
        #expect(try RecordCodec.decode(RecordCodec.encode(v, key: key)) == v)
    }
    // A record whose key doesn't match its value is refused.
    var wrong = try #require(built[.notebook(doc.notebook.id)] ?? nil)
    wrong.key = .notebook(UUID())
    #expect(throws: SyncError.badRecord(wrong.key.name)) { try RecordCodec.decode(wrong) }
}

@Test func newerSchemaIsRefused() throws {
    let key = RecordKey(zone: RecordKey.libraryZone, kind: .tag, name: UUID().uuidString)
    var r = try RecordCodec.encode(.tag(LibraryItemState(item: Tag(name: "x"), stamps: [:])), key: key)
    r.schema = SyncRecord.currentSchema + 1
    #expect(throws: SyncError.newerSchema(r.schema)) { try RecordCodec.decode(r) }
}

@Test @MainActor func inkChunksStayNear256KiBOnA5kStrokePage() throws {
    let store = try freshStore()
    let (doc, page) = try store.newNotebook("Big")
    try doc.apply(.add((0..<5_000).map { inkStroke(Float($0), points: 100) }), to: page)
    let start = ContinuousClock.now
    let built = try records(store.sync.pending, of: doc)
    let elapsed = ContinuousClock.now - start
    let chunks = built.values.compactMap { $0 }.filter { $0.key.kind == .inkChunk }
    let raw = try chunks.map { try ($0.payload as NSData).decompressed(using: .lzfse).length }
    print("[bench] build \(built.count) record payloads for a 5k-stroke page: \(elapsed); \(chunks.count) chunks, raw \(raw.min()! / 1024)-\(raw.max()! / 1024) KiB, payload max \(chunks.map(\.payload.count).max()! / 1024) KiB")
    #expect(elapsed < .milliseconds(1_500))
    #expect(chunks.count > 40 && chunks.count < 120)
    #expect(raw.filter { $0 <= 128 * 1024 || $0 >= 400 * 1024 }.count <= 1)   // only the open (last) chunk is partial
    #expect(chunks.allSatisfy { $0.payload.count <= 1_000_000 || $0.shipAsAsset })
}

// MARK: Merging into an open document

@Test @MainActor func remoteChunkMergesIntoADirtyOpenPage() throws {
    let (sa, a, sb, b, page) = try twoDevices()
    let (mine, theirs) = (inkStroke(1), inkStroke(2))
    try a.apply(.add([mine]), to: page)          // dirty, unsaved
    try b.apply(.add([theirs]), to: page)
    let sent = sb.sync.pending
    let changed = try push(sb, b, into: sa, a)
    #expect(changed == [page])
    #expect(a.canUndo)                           // undo survives remote changes (ADR-017)
    try a.save()
    let reopened = try freshStore(sa.rootURL).openNotebook(a.notebook.id)
    #expect(Set(try reopened.content(for: page).elements.map(\.id)) == [mine.id, theirs.id])
    try checkInvariants(reopened)

    // Duplicate delivery changes nothing: no dirty page, no cleared undo.
    try a.apply(.add([inkStroke(3)]), to: page)
    try a.save()
    sb.sync.markPending(sent)
    #expect(try push(sb, b, into: sa, a).isEmpty)
    #expect(a.canUndo && !a.hasUnsavedChanges)
}

/// A remote change merged while a background save is writing must stay dirty and reach disk.
@Test @MainActor func remoteMergeDuringBackgroundSaveIsSaved() async throws {
    let (sa, a, sb, b, page) = try twoDevices()
    try a.apply(.add((0..<500).map { inkStroke(Float($0)) }), to: page)
    let theirs = inkStroke(9999)
    try b.apply(.add([theirs]), to: page)
    let first = Task { try await a.saveInBackground() }
    await Task.yield()
    _ = try push(sb, b, into: sa, a)
    try await first.value
    #expect(a.hasUnsavedChanges)
    try await a.saveInBackground()
    let reopened = try freshStore(sa.rootURL).openNotebook(a.notebook.id)
    #expect(try reopened.content(for: page).elements.contains(theirs))
}

@Test @MainActor func corruptLocalPageIsNeverWritten() throws {
    let (sa, a, sb, b, page) = try twoDevices()
    let garbage = Data("garbage".utf8)
    try garbage.write(to: Layout.pageFile(a.packageURL, page))
    try b.apply(.add([inkStroke()]), to: page)
    let values = try records(sb.sync.pending, of: b).values.compactMap { $0 }.map(RecordCodec.decode)
    let result = try SyncMerge.apply(values, to: a, tracker: sa.sync)
    #expect(result.failed.keys.map(\.kind) == [.inkChunk])
    #expect(result.changedPages.isEmpty)
    try a.save()
    #expect(try Data(contentsOf: Layout.pageFile(a.packageURL, page)) == garbage)
}

@Test @MainActor func inkBeforeItsPageRecordIsKeptAsAnOrphan() throws {
    let (sa, a, sb, b, _) = try twoDevices()
    let newPage = try b.addPage().id
    let ink = inkStroke()
    try b.apply(.add([ink]), to: newPage)
    let values = try records(sb.sync.pending, of: b).values.compactMap { $0 }.map(RecordCodec.decode)
    _ = try SyncMerge.apply(values.filter { if case .inkChunk = $0 { true } else { false } }, to: a, tracker: sa.sync)
    try a.save()
    #expect(FileManager.default.fileExists(atPath: Layout.pageFile(a.packageURL, newPage).path))
    #expect(!a.notebook.pages.contains { $0.id == newPage })
    _ = try SyncMerge.apply(values.filter { if case .inkChunk = $0 { false } else { true } }, to: a, tracker: sa.sync)
    #expect(a.notebook.pages.map(\.id).last == newPage)
    #expect(try a.content(for: newPage).elements == [ink])
    try checkInvariants(a)
}

@Test @MainActor func trashedNotebookRevivesOnNewerContentButNotOnFavourite() throws {
    let (sa, a, sb, b, page) = try twoDevices()
    try sa.trashNotebook(a.notebook.id)
    #expect(a.notebook.deletedAt != nil)
    try sb.setFavorite(b.notebook.id, true)
    _ = try push(sb, b, into: sa, a)
    #expect(a.notebook.deletedAt != nil && a.notebook.isFavorite)
    try b.apply(.add([inkStroke()]), to: page)
    _ = try push(sb, b, into: sa, a)
    #expect(a.notebook.deletedAt == nil)
    try checkInvariants(a)
}
