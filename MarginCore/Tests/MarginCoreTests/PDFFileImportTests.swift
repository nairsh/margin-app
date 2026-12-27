import Foundation
import Testing
@testable import MarginCore

/// Picked PDF files (THE-50): `importPDF(at:)` and `preparePDF(at:)` work off the main actor and leave nothing behind.

private func tempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "MarginPDFFileImportTests-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func fileURL(_ data: Data, in root: URL, _ name: String = "Picked.pdf") throws -> URL {
    let url = root.appending(path: name)
    try data.write(to: url)
    return url
}

/// A source that is still being read until the test says so: a FIFO, held open by the returned handle.
private func slowFile(in root: URL) throws -> (url: URL, feed: FileHandle) {
    let url = root.appending(path: "Slow-\(UUID()).pdf")
    guard mkfifo(url.path, 0o600) == 0 else { throw CocoaError(.fileWriteUnknown) }
    return (url, FileHandle(fileDescriptor: open(url.path, O_RDWR), closeOnDealloc: true))
}

/// Lets the main actor turn until `task` has begun writing into `dir` (a temp file, or a staging package).
@MainActor private func waitForTemp(in dir: URL) async throws {
    let started = await eventually {
        let names = FileManager.default.enumerator(atPath: dir.path)?.compactMap { $0 as? String } ?? []
        return names.contains { $0.hasSuffix(".tmp") }
    }
    if !started { Issue.record("the import never started writing") }
}

@MainActor private func assetNames(_ doc: NotebookDocument) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: Layout.assetsDir(doc.packageURL).path)
}

@Test @MainActor func pickedPDFImportsLikeOneInMemory() async throws {
    let root = try tempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try freshStore(root)
    let folder = try store.createFolder(name: "Papers")
    let data = makePDF([Spec(), Spec(media: CGRect(x: 0, y: 0, width: 200, height: 400)), Spec()])
    let source = try fileURL(data, in: root)

    let summary = try await store.importPDF(at: source, title: "Paper", folderID: folder.id)
    #expect(summary.title == "Paper" && summary.pageCount == 3 && summary.folderIDs == [folder.id])
    let pages = try store.openNotebook(summary.id).notebook.pages
    #expect(pages.map(\.size) == [PageSize(width: 400, height: 200), PageSize(width: 200, height: 400), PageSize(width: 400, height: 200)])
    #expect(pages.map { $0.pdfBacking?.pageIndex } == [0, 1, 2])
    let sha = AssetRef(data: data, kind: .pdf).id
    #expect(try assetNames(store.openNotebook(summary.id)) == [sha])
    #expect(try Data(contentsOf: store.openNotebook(summary.id).assetURL(sha)) == data)
    #expect(try Data(contentsOf: source) == data)
    #expect(store.sync.pending.contains(.asset(summary.id, sha: sha)) && store.sync.pending.contains(.notebook(summary.id)))
    #expect(try freshStore(root).notebooks(inFolder: folder.id).map(\.id) == [summary.id], "survives a relaunch")
}

@Test @MainActor func pickedPDFGoesToTheTopLevelWhenItsFolderIsDeletedMeanwhile() async throws {
    let root = try tempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try freshStore(root)
    let folder = try store.createFolder(name: "Gone")
    let slow = try slowFile(in: root)
    let importing = Task { try await store.importPDF(at: slow.url, title: "Kept", folderID: folder.id) }
    try await waitForTemp(in: Layout.notebooksDir(root))
    try store.deleteFolder(folder.id)
    try slow.feed.write(contentsOf: makePDF([Spec()]))
    try slow.feed.close()
    let summary = try await importing.value
    #expect(summary.folderIDs.isEmpty && store.notebooks(inFolder: nil).map(\.id) == [summary.id])
}

@Test @MainActor func badPickedPDFsLeaveNothing() async throws {
    let root = try tempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try freshStore(root)
    let doc = try store.openNotebook(store.createNotebook(title: "Open", coverColor: .black).id)
    let pending = store.sync.pending
    let junk = try fileURL(Data("not a pdf at all".utf8), in: root)
    await #expect(throws: PDFError.unreadable) { try await store.importPDF(at: junk, title: "Bad") }
    await #expect(throws: PDFError.unreadable) { _ = try await doc.preparePDF(at: junk) }
    let missing = root.appending(path: "Missing.pdf")
    let error = await #expect(throws: CocoaError.self) { try await store.importPDF(at: missing, title: "Bad") }
    #expect(error?.code == .fileReadNoSuchFile)
    #expect(try assetNames(doc).isEmpty && doc.notebook.pages.count == 1 && !doc.canUndo)
    try expectNoTraceOfImport(store, notebooksBefore: 1, pendingBefore: pending)
}

@Test @MainActor func cancellingAPickedPDFLeavesNothing() async throws {
    let root = try tempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try freshStore(root)
    let doc = try store.openNotebook(store.createNotebook(title: "Open", coverColor: .black).id)
    let pending = store.sync.pending

    // The main actor turns while the copy runs: that is how this test gets to cancel it.
    let first = try slowFile(in: root)
    let importing = Task { try await store.importPDF(at: first.url, title: "Slow") }
    try await waitForTemp(in: Layout.notebooksDir(root))
    importing.cancel()
    try first.feed.write(contentsOf: makePDF([Spec()]))
    try first.feed.close()
    let imported = await importing.result
    #expect(throws: CancellationError.self) { try imported.get() }

    let second = try slowFile(in: root)
    let inserting = Task { _ = try await doc.preparePDF(at: second.url) }
    try await waitForTemp(in: Layout.assetsDir(doc.packageURL))
    inserting.cancel()
    try second.feed.write(contentsOf: makePDF([Spec()]))
    try second.feed.close()
    let inserted = await inserting.result
    #expect(throws: CancellationError.self) { try inserted.get() }

    #expect(try assetNames(doc).isEmpty && doc.notebook.pages.count == 1)
    try expectNoTraceOfImport(store, notebooksBefore: 1, pendingBefore: pending)
}

@Test @MainActor func preparedPDFPagesFollowTheirPage() async throws {
    let root = try tempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try freshStore(root)
    let doc = try store.openNotebook(store.createNotebook(title: "Open", coverColor: .black).id)
    let a = doc.notebook.pages[0].id, b = try doc.addPage().id, c = try doc.addPage().id
    let source = try fileURL(makePDF([Spec(), Spec()]), in: root)

    // Pages were added in front of the anchor while the file was read.
    let first = try await doc.preparePDF(at: source)
    let z = try doc.addPage(at: 0).id
    let one = try doc.insertPDFPages(first, after: b).map(\.id)
    #expect(doc.notebook.pages.map(\.id) == [z, a, b] + one + [c])
    try doc.undo()
    #expect(doc.notebook.pages.map(\.id) == [z, a, b, c], "one undo step")

    // The anchor was deleted: the pages go where it was. The same file is stored once.
    let second = try await doc.preparePDF(at: source)
    try doc.removePage(b)
    let two = try doc.insertPDFPages(second, after: b).map(\.id)
    #expect(doc.notebook.pages.map(\.id) == [z, a] + two + [c])
    #expect(try assetNames(doc).count == 1)
    try doc.save()
    #expect(try freshStore(root).openNotebook(doc.notebook.id).notebook.pages.map(\.id) == [z, a] + two + [c])
}

@Test @MainActor func stagedAssetsAreRemovedUnlessTheyAreUsed() async throws {
    let root = try tempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try freshStore(root)
    let doc = try store.openNotebook(store.createNotebook(title: "Open", coverColor: .black).id)
    let bytes = Data("photo".utf8)
    do {
        let dropped = try await doc.stageAsset(bytes, kind: .image)
        #expect(try assetNames(doc) == [dropped.temp.lastPathComponent])
    }
    #expect(try assetNames(doc).isEmpty)

    let staged = try await doc.stageAsset(bytes, kind: .image)
    #expect(try doc.addAsset(staged) == AssetRef(data: bytes, kind: .image))
    #expect(try Data(contentsOf: doc.assetURL(staged.ref.id)) == bytes)

    // Purged while the bytes were written: refused, and the package doesn't come back.
    let late = try await doc.stageAsset(Data("late".utf8), kind: .image)
    try store.trashNotebook(doc.notebook.id)
    try store.purgeNotebook(doc.notebook.id)
    #expect(throws: StorageError.notebookDeleted(doc.notebook.id)) { try doc.addAsset(late) }
    #expect(!FileManager.default.fileExists(atPath: doc.packageURL.path))
}
