import Foundation
import Testing
@testable import MarginCore

// MARK: Helpers

private func ids(_ c: PageContent) -> [UUID] { c.elements.map(\.id) }

@MainActor
private func timed<T>(_ label: String, _ work: () throws -> T) rethrows -> (T, Double) {
    let start = ContinuousClock.now
    let result = try work()
    let elapsed = ms(ContinuousClock.now - start)
    print("[bench] \(label): \(String(format: "%.1f", elapsed)) ms")
    return (result, elapsed)
}

// MARK: Round trip & index

@Test @MainActor func pagePaperIsUndoableAndPersists() throws {
    let store = try freshStore(), root = store.rootURL
    let (doc, page) = try store.newNotebook("Templates")
    let id = doc.notebook.id
    try doc.setPaper(.lined, for: page)
    #expect(doc.notebook.pages[0].paper == .lined)
    #expect(doc.notebook.defaultPaper == .blank)
    try doc.undo()
    #expect(doc.notebook.pages[0].paper == .blank)
    try doc.redo()
    try doc.save()
    let reopened = try freshStore(root).openNotebook(id)
    #expect(reopened.notebook.pages[0].paper == .lined)
    let missing = UUID()
    #expect(throws: StorageError.pageNotFound(missing)) { try doc.setPaper(.lined, for: missing) }
}

@Test @MainActor func openSucceedsWhenPackageIsReadOnly() throws {
    let root = syncRoot()
    let id = try freshStore(root).createNotebook(title: "Read only", coverColor: .black).id
    let package = Layout.package(root, id)
    let before = try Data(contentsOf: Layout.notebookFile(package))
    let store = try freshStore(root)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: package.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: package.path) }

    let doc = try store.openNotebook(id)
    _ = try doc.content(for: doc.notebook.pages[0].id)
    #expect(store.notebooks.first { $0.id == id }?.lastOpenedAt != nil)
    #expect(try Data(contentsOf: Layout.notebookFile(package)) == before)
}

@Test @MainActor func createSaveLoadRoundTrip() throws {
    let store = try freshStore(), root = store.rootURL
    let summary = try store.createNotebook(title: "Physics", paper: .lined, coverColor: .ruleBlue)
    #expect(summary.pageCount == 1)

    let doc = try store.openNotebook(summary.id)
    let page = doc.notebook.pages[0].id
    let elements = [inkStroke(), .text(TextElement(frame: .init(x: 1, y: 2, width: 3, height: 4), text: "hi"))]
    try doc.apply(.add(elements), to: page)
    try doc.setTitle("Physics 101")
    #expect(doc.hasUnsavedChanges)
    try doc.save()
    #expect(!doc.hasUnsavedChanges)
    #expect(store.notebooks.first?.title == "Physics 101")

    let reloaded = try freshStore(root)
    #expect(reloaded.lastLoadUsedIndex)
    #expect(reloaded.notebooks.map(\.id) == [summary.id])
    let doc2 = try reloaded.openNotebook(summary.id)
    #expect(doc2.notebook.title == "Physics 101")
    #expect(try doc2.content(for: page).elements == elements)
}

@Test @MainActor func openingTwiceReturnsSameDocument() throws {
    let store = try freshStore()
    let id = try store.createNotebook(title: "A", coverColor: .black).id
    let a = try store.openNotebook(id)
    #expect(try store.openNotebook(id) === a)

    // A library rename while open must survive the document's next save.
    try store.renameNotebook(id, to: "B")
    try a.apply(.add([inkStroke()]), to: a.notebook.pages[0].id)
    try a.save()
    #expect(a.notebook.title == "B")
    #expect(try Layout.readNotebook(a.packageURL).title == "B")
}

@Test @MainActor func indexRebuildsWhenMissingCorruptOrStale() throws {
    let store = try freshStore(), root = store.rootURL
    let a = try store.createNotebook(title: "A", coverColor: .black)
    let b = try store.createNotebook(title: "B", coverColor: .black)
    let index = root.appending(path: "index.bin")

    try FileManager.default.removeItem(at: index)
    var s = try freshStore(root)
    #expect(!s.lastLoadUsedIndex)
    #expect(Set(s.notebooks.map(\.id)) == [a.id, b.id])
    #expect(try freshStore(root).lastLoadUsedIndex)

    try Data("{not json".utf8).write(to: index)
    s = try freshStore(root)
    #expect(!s.lastLoadUsedIndex)
    #expect(s.notebooks.count == 2)

    // Package removed behind our back (e.g. crash mid-purge) -> stale index is detected.
    try FileManager.default.removeItem(at: Layout.package(root, b.id))
    s = try freshStore(root)
    #expect(!s.lastLoadUsedIndex)
    #expect(s.notebooks.map(\.id) == [a.id])
}

@Test @MainActor func unreadablePackageIsReportedAndDoesNotForceRebuildEveryLaunch() throws {
    let store = try freshStore(), root = store.rootURL
    let good = try store.createNotebook(title: "Good", coverColor: .black)
    let bad = try store.createNotebook(title: "Bad", coverColor: .black)
    let badFile = Layout.notebookFile(Layout.package(root, bad.id))
    let original = try Data(contentsOf: badFile)
    try Data("garbage".utf8).write(to: badFile)
    try FileManager.default.removeItem(at: root.appending(path: "index.bin"))

    let first = try freshStore(root)
    #expect(!first.lastLoadUsedIndex)
    #expect(first.notebooks.map(\.id) == [good.id])
    #expect(first.unreadableNotebookIDs == [bad.id])
    #expect(first.unreadableNotice == "1 notebook couldn't be read. Its files are kept.")
    #expect(LibraryStore.unreadableNotice(2) == "2 notebooks couldn't be read. Their files are kept.")

    let second = try freshStore(root)
    #expect(second.lastLoadUsedIndex)
    #expect(second.unreadableNotebookIDs == [bad.id])
    #expect(try Data(contentsOf: badFile) == Data("garbage".utf8))

    // Repaired (e.g. by sync or an app update): it comes back without a full rebuild.
    try original.write(to: badFile)
    let third = try freshStore(root)
    #expect(third.lastLoadUsedIndex)
    #expect(third.unreadableNotebookIDs.isEmpty && third.unreadableNotice == nil)
    #expect(Set(third.notebooks.map(\.id)) == [good.id, bad.id])
    #expect(try freshStore(root).unreadableNotebookIDs.isEmpty)
}

// MARK: Data safety

@Test @MainActor func corruptPageIsReportedNotErased() throws {
    let store = try freshStore()
    let (doc, page) = try store.newNotebook()
    let file = Layout.pageFile(doc.packageURL, page)
    let garbage = Data("{\"pageID\": oops".utf8)
    try garbage.write(to: file)

    #expect(throws: StorageError.corruptPage(page)) { try doc.content(for: page) }
    #expect(throws: StorageError.corruptPage(page)) { try doc.apply(.add([inkStroke()]), to: page) }
    try doc.setTitle("Edited")
    try doc.save()
    #expect(try Data(contentsOf: file) == garbage)
}

/// The id inside is damaged, or the file was copied from another page: it still opens under its own name, takes edits, and
/// never touches the page it names.
@Test(arguments: [true, false]) @MainActor func aPageFileThatNamesAnotherPageStaysItsOwnPage(binary: Bool) throws {
    let store = try freshStore()
    let doc = try store.openNotebook(try store.createNotebook(title: "A", coverColor: .black).id)
    let page = doc.notebook.pages[0].id, other = try doc.addPage().id
    try doc.save()
    let copied = PageContent(pageID: other, elements: [inkStroke()])
    try (binary ? PageCodec.encode(copied) : JSONEncoder().encode(copied)).write(to: Layout.pageFile(doc.packageURL, page))

    let again = try store.openNotebook(doc.notebook.id)
    try again.apply(.add([inkStroke()]), to: other)
    #expect(try again.content(for: page).pageID == page)
    try again.apply(.add([inkStroke()]), to: page)
    try again.save()
    let saved = try freshStore(store.rootURL).openNotebook(doc.notebook.id)
    #expect(try saved.content(for: page).elements.count == 2)
    #expect(try saved.content(for: other).elements.count == 1)
}

@Test @MainActor func newerFormatVersionIsRefusedAndNotOverwritten() throws {
    let store = try freshStore(), root = store.rootURL
    let id = try store.createNotebook(title: "Future", coverColor: .black).id
    let file = Layout.notebookFile(Layout.package(root, id))
    var json = try readJSON(file)
    json["formatVersion"] = 99
    json["someNewField"] = "x"
    let future = try JSONSerialization.data(withJSONObject: json)
    try future.write(to: file)

    let refused = StorageError.unsupportedFormatVersion(found: 99, supported: Notebook.currentFormatVersion)
    #expect(throws: refused) { try store.openNotebook(id) }
    #expect(throws: refused) { try store.renameNotebook(id, to: "Overwrite?") }
    #expect(try Data(contentsOf: file) == future)

    try FileManager.default.removeItem(at: root.appending(path: "index.bin"))
    #expect(try freshStore(root).unreadableNotebookIDs == [id])
}

@Test @MainActor func corruptLibraryFileBlocksWrites() throws {
    let root = syncRoot()
    let id = try freshStore(root).createNotebook(title: "Kept", coverColor: .black).id
    let file = root.appending(path: "library.json")
    try Data("broken".utf8).write(to: file)
    let store = LibraryStore(rootURL: root)
    #expect(throws: StorageError.corruptFile(file)) { try store.load() }
    #expect(throws: StorageError.libraryNotLoaded) { try store.createFolder(name: "X") }
    #expect(try Data(contentsOf: file) == Data("broken".utf8))
    // Notebooks stay reachable even though folders and tags are locked.
    #expect(store.notebooks(inFolder: nil).map(\.id) == [id])
    _ = try store.openNotebook(id)
}

@Test @MainActor func removingCorruptPageKeepsItsFile() throws {
    let store = try freshStore()
    let doc = try store.newNotebook().doc
    try doc.addPage()
    let page = doc.notebook.pages[0].id
    let file = Layout.pageFile(doc.packageURL, page)
    let garbage = Data("{\"pageID\": oops".utf8)
    try garbage.write(to: file)

    try doc.removePage(page)
    try doc.save()
    #expect(try Data(contentsOf: file) == garbage)
    try doc.undo()
    try doc.save()
    #expect(doc.notebook.pages.map(\.id).contains(page))
    #expect(try Data(contentsOf: file) == garbage)
}

@Test @MainActor func failedSaveKeepsRemovedPageFileAndRetries() throws {
    let store = try freshStore()
    let (doc, page) = try store.newNotebook()
    try doc.apply(.add([inkStroke()]), to: page)
    try doc.save()
    let pageFile = Layout.pageFile(doc.packageURL, page)
    let notebookFile = try DamagedFile.blocked(Layout.notebookFile(doc.packageURL))
    try doc.removePage(page)
    #expect(throws: (any Error).self) { try doc.save() }
    #expect(FileManager.default.fileExists(atPath: pageFile.path))

    try notebookFile.repair()
    try doc.save()
    // The page is in sync's trash, so its file is kept.
    #expect(FileManager.default.fileExists(atPath: pageFile.path))
    #expect(doc.notebook.sync?.trashedPages.map(\.id) == [page])
}

@Test @MainActor func droppedDocumentKeepsUnsavedEdits() throws {
    let store = try freshStore(), root = store.rootURL
    let id = try store.createNotebook(title: "A", coverColor: .black).id
    let page: PageInfo.ID
    do {
        let doc = try store.openNotebook(id)
        page = doc.notebook.pages[0].id
        try doc.apply(.add([inkStroke()]), to: page)
    }
    let again = try store.openNotebook(id)
    #expect(again.hasUnsavedChanges)
    #expect(try again.content(for: page).elements.count == 1)

    try store.saveAll()
    #expect(!again.hasUnsavedChanges)
    #expect(try freshStore(root).openNotebook(id).content(for: page).elements.count == 1)
}

// MARK: Library operations

@Test @MainActor func trashRestoreAndPurge() throws {
    let store = try freshStore(), root = store.rootURL
    let a = try store.createNotebook(title: "A", coverColor: .black).id
    let b = try store.createNotebook(title: "B", coverColor: .black).id

    try store.trashNotebook(a)
    #expect(store.notebooks.map(\.id) == [b])
    #expect(store.trashedNotebooks.map(\.id) == [a])
    #expect(store.notebooks(inFolder: nil).map(\.id) == [b])

    try store.restoreNotebook(a)
    #expect(store.trashedNotebooks.isEmpty)

    try store.trashNotebook(a)
    try store.purgeTrash(before: .distantPast) { $1 }
    #expect(store.trashedNotebooks.count == 1)
    try store.purgeTrash(before: .distantFuture) { $1 }
    #expect(store.trashedNotebooks.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: Layout.package(root, a).path))
    #expect(try freshStore(root).notebooks.map(\.id) == [b])
}

@Test @MainActor func purgingAnOpenNotebookStopsItFromSavingBack() throws {
    let store = try freshStore(), root = store.rootURL
    let id = try store.createNotebook(title: "A", coverColor: .black).id
    let doc = try store.openNotebook(id)
    try doc.apply(.add([inkStroke()]), to: doc.notebook.pages[0].id)
    try store.purgeNotebook(id)
    #expect(throws: StorageError.notebookDeleted(id)) { try doc.save() }
    #expect(!FileManager.default.fileExists(atPath: Layout.package(root, id).path))
}

@Test @MainActor func deletingFolderMovesNotebooksToTopLevel() throws {
    let store = try freshStore()
    let school = try store.createFolder(name: "School")
    let math = try store.createFolder(name: "Math", parent: school.id)
    let work = try store.createFolder(name: "Work")
    let onlySchool = try store.createNotebook(title: "1", coverColor: .black, folderID: school.id).id
    let inMath = try store.createNotebook(title: "2", coverColor: .black, folderID: math.id).id
    let both = try store.createNotebook(title: "3", coverColor: .black, folderID: school.id).id
    try store.moveNotebook(both, toFolders: [school.id, work.id])

    #expect(throws: StorageError.folderCycle) { try store.moveFolder(school.id, into: math.id) }
    #expect(store.notebooks(inFolder: nil).isEmpty)

    try store.deleteFolder(school.id)
    #expect(store.folders.map(\.id) == [work.id])
    #expect(Set(store.notebooks(inFolder: nil).map(\.id)) == [onlySchool, inMath])
    #expect(store.notebooks(inFolder: work.id).map(\.id) == [both])
    #expect(store.notebooks.first { $0.id == both }?.folderIDs == [work.id])
}

@Test @MainActor func tagsAreUniqueAndDeletingUntags() throws {
    let store = try freshStore(), root = store.rootURL
    let tag = try store.createTag(name: "Math")
    #expect(throws: StorageError.tagNameTaken(" math ")) { try store.createTag(name: " math ") }
    let other = try store.createTag(name: "Bio")
    #expect(throws: StorageError.tagNameTaken("MATH")) { try store.renameTag(other.id, to: "MATH") }
    try store.renameTag(tag.id, to: "Maths")

    let id = try store.createNotebook(title: "A", coverColor: .black).id
    try store.setTags(id, [tag.id, other.id])
    try store.deleteTag(tag.id)
    #expect(store.notebooks[0].tagIDs == [other.id])

    let reloaded = try freshStore(root)
    #expect(reloaded.tags.map(\.name) == ["Bio"])
}

// MARK: Editing & undo

@Test @MainActor func undoRedoElementEditsKeepIDsAndDrawOrder() throws {
    let store = try freshStore()
    let (doc, page) = try store.newNotebook()
    let (a, b, c) = (inkStroke(0), inkStroke(10), inkStroke(20))

    try doc.apply(.add([a, b, c]), to: page)
    let start = try doc.content(for: page)
    #expect(ids(start) == [a.id, b.id, c.id])

    // Remove the middle one; undo puts it back in the middle.
    try doc.apply(.remove([b.id]), to: page)
    #expect(ids(try doc.content(for: page)) == [a.id, c.id])
    try doc.undo()
    #expect(try doc.content(for: page).elements == start.elements)   // stamps are new after an undo, on purpose
    try doc.redo()
    #expect(ids(try doc.content(for: page)) == [a.id, c.id])
    try doc.undo()

    // Eraser splits b into two pieces that take b's draw position.
    let (b1, b2) = (inkStroke(11), inkStroke(12))
    try doc.apply(.replace(remove: [b.id], add: [b1, b2]), to: page)
    #expect(ids(try doc.content(for: page)) == [a.id, b1.id, b2.id, c.id])
    try doc.undo()
    #expect(try doc.content(for: page).elements == start.elements)   // stamps are new after an undo, on purpose
    try doc.redo()
    #expect(ids(try doc.content(for: page)) == [a.id, b1.id, b2.id, c.id])
    try doc.undo()

    // Move: same ids, new values.
    try doc.apply(.update([a.moved(by: 100)]), to: page)
    #expect(try doc.content(for: page).elements == [a.moved(by: 100), b, c])
    try doc.undo()
    #expect(try doc.content(for: page).elements == start.elements)   // stamps are new after an undo, on purpose

    // A new edit clears redo; undoing everything empties the page.
    try doc.apply(.remove([c.id]), to: page)
    #expect(!doc.canRedo)
    try doc.undo()
    try doc.undo()
    #expect(try doc.content(for: page).elements.isEmpty)
    #expect(!doc.canUndo)
}

@Test @MainActor func undoRedoPageStructure() throws {
    let store = try freshStore()
    let (doc, p0) = try store.newNotebook("A")
    let p1 = try doc.addPage().id
    let p2 = try doc.addPage().id
    func order() -> [UUID] { doc.notebook.pages.map(\.id) }
    #expect(order() == [p0, p1, p2])

    try doc.movePage(from: 0, to: 2)
    #expect(order() == [p1, p2, p0])
    try doc.undo()
    #expect(order() == [p0, p1, p2])
    try doc.redo()
    try doc.undo()

    try doc.movePage(from: 2, to: 99)   // clamped; undo still restores
    try doc.undo()
    #expect(order() == [p0, p1, p2])

    // Removing a page with unsaved ink, saving, then undoing brings the ink back.
    let ink = inkStroke()
    try doc.apply(.add([ink]), to: p1)
    try doc.removePage(p1)
    try doc.save()
    #expect(order() == [p0, p2])
    try doc.undo()
    #expect(order() == [p0, p1, p2])
    #expect(try doc.content(for: p1).elements == [ink])
    try doc.save()
    #expect(FileManager.default.fileExists(atPath: Layout.pageFile(doc.packageURL, p1).path))

    let copy = try doc.duplicatePage(p1)
    #expect(order() == [p0, p1, copy.id, p2])
    let copied = try doc.content(for: copy.id).elements
    #expect(copied.count == 1 && copied[0].id != ink.id)
    try doc.undo()
    #expect(order() == [p0, p1, p2])

    try doc.setTitle("B")
    try doc.undo()
    #expect(doc.notebook.title == "A")
}

@Test @MainActor func undoStackIsCapped() throws {
    let store = try freshStore()
    let (doc, page) = try store.newNotebook()
    for i in 0..<(NotebookDocument.undoLimit + 50) { try doc.apply(.add([inkStroke(Float(i))]), to: page) }
    var undos = 0
    while doc.canUndo { try doc.undo(); undos += 1 }
    #expect(undos == NotebookDocument.undoLimit)
    #expect(try doc.content(for: page).elements.count == 50)
}

// MARK: Save behaviour, cache, assets

@Test @MainActor func saveWritesOnlyDirtyPages() throws {
    let store = try freshStore()
    let (doc, p0) = try store.newNotebook()
    let p1 = try doc.addPage().id
    try doc.apply(.add([inkStroke()]), to: p0)
    try doc.apply(.add([inkStroke()]), to: p1)
    try doc.save()
    #expect(doc.pageWriteCount == 2)

    try doc.save()   // nothing dirty: free
    #expect(doc.pageWriteCount == 2)

    // Plant a sentinel in p1's file: an untouched page must not be rewritten.
    let sentinel = Data("sentinel".utf8)
    try sentinel.write(to: Layout.pageFile(doc.packageURL, p1))
    try doc.apply(.add([inkStroke()]), to: p0)
    try doc.save()
    #expect(doc.pageWriteCount == 3)
    #expect(try Data(contentsOf: Layout.pageFile(doc.packageURL, p1)) == sentinel)
}

@Test @MainActor func trimCacheKeepsUnsavedPages() throws {
    let store = try freshStore()
    let (doc, p0) = try store.newNotebook()
    let p1 = try doc.addPage().id
    let ink = inkStroke()
    try doc.apply(.add([ink]), to: p0)
    try doc.apply(.add([inkStroke()]), to: p1)
    try doc.save()
    try doc.apply(.add([inkStroke()]), to: p1)   // p1 dirty again

    // Prove eviction: change p0 on disk; a reload must see the change.
    try Layout.write(PageContent(pageID: p0), to: Layout.pageFile(doc.packageURL, p0))
    doc.trimCache(keeping: [])
    #expect(try doc.content(for: p0).elements.isEmpty)
    #expect(try doc.content(for: p1).elements.count == 2)
}

@Test @MainActor func assetsAreDedupedByHash() throws {
    let store = try freshStore()
    let doc = try store.newNotebook().doc
    let bytes = Data("fake pdf bytes".utf8)
    let a = try doc.addAsset(bytes, kind: .pdf)
    let b = try doc.addAsset(bytes, kind: .pdf)
    #expect(a == b)
    #expect(try Data(contentsOf: doc.assetURL(a.id)) == bytes)
    let files = try FileManager.default.contentsOfDirectory(atPath: Layout.assetsDir(doc.packageURL).path)
    #expect(files == [a.id])
}

/// THE-88: a crash between writing an asset's temp file and renaming it.
@Test @MainActor func staleAssetTempFilesAreSweptAndNothingElse() throws {
    let store = try freshStore()
    let doc = try store.newNotebook().doc
    let assets = Layout.assetsDir(doc.packageURL), fm = FileManager.default
    let asset = try doc.addAsset(Data("kept".utf8), kind: .image)
    let temps = [".\(UUID().uuidString).tmp", ".dat.nosync1A2B.Xy12Zz"]
    let others = [".DS_Store", ".tmp", ".notes.tmp", "\(UUID().uuidString).tmp", ".dat.other", String(repeating: "a", count: 64)]
    let folder = ".\(UUID().uuidString).tmp"
    // As `copyItem` does on a Mac: the copy keeps the source's old modification date.
    for n in temps + others {
        try Data("x".utf8).write(to: assets.appending(path: n))
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)], ofItemAtPath: assets.appending(path: n).path)
    }
    try fm.createDirectory(at: assets.appending(path: folder), withIntermediateDirectories: false)
    func names() throws -> Set<String> { Set(try fm.contentsOfDirectory(atPath: assets.path)) }
    let all = Set(temps + others + [folder, asset.id])
    #expect(try names() == all)

    Layout.sweepStaleAssetTemps(in: doc.packageURL)
    #expect(try names() == all, "written a moment ago, so a write may still be running, whatever its modification date says")
    Layout.sweepStaleAssetTemps(in: doc.packageURL, now: .now - 3_000_000)
    #expect(try names() == all, "the clock went back: not old")
    Layout.sweepStaleAssetTemps(in: doc.packageURL, now: .now + Layout.staleTempAge + 60)
    #expect(try names() == all.subtracting(temps))
    #expect(try Data(contentsOf: doc.assetURL(asset.id)) == Data("kept".utf8))
}

@Test @MainActor func openingANotebookSweepsItsStaleAssetTempFiles() async throws {
    let root = syncRoot()
    let id = try freshStore(root).createNotebook(title: "A", coverColor: .black).id
    let temp = Layout.assetsDir(Layout.package(root, id)).appending(path: ".\(UUID().uuidString).tmp")
    try Data("x".utf8).write(to: temp)
    let store = try freshStore(root)
    store.assetTempAge = -60   // everything counts as old
    let doc = try store.openNotebook(id)
    for _ in 0..<400 where FileManager.default.fileExists(atPath: temp.path) { try await Task.sleep(for: .milliseconds(5)) }
    #expect(!FileManager.default.fileExists(atPath: temp.path))
    withExtendedLifetime(doc) {}
}

// MARK: Benchmarks (debug build numbers; generous bounds)

@Test @MainActor func benchmarkLargePageSaveAndLoad() throws {
    let store = try freshStore(), root = store.rootURL
    let (doc, page) = try store.newNotebook("Big")
    let id = doc.notebook.id
    let strokes = (0..<5_000).map { inkStroke(Float($0), points: 100) }
    try doc.apply(.add(strokes), to: page)

    let (_, save) = try timed("save page 5,000 strokes x 100 pts") { try doc.save() }
    let size = try FileManager.default.attributesOfItem(atPath: Layout.pageFile(doc.packageURL, page).path)[.size] as! Int
    print("[bench] page file size: \(size / 1024) KB")

    let added = inkStroke(0, points: 100)
    try doc.apply(.add([added]), to: page)
    let (_, strokeSave) = try timed("save one more stroke on that page") { try doc.save() }

    let doc2 = try freshStore(root).openNotebook(id)
    let (loaded, load) = try timed("load page 5,000 strokes x 100 pts") { try doc2.content(for: page) }
    #expect(loaded.elements.count == 5_001)
    #expect(loaded.elements == strokes + [added])
    #expect(save < 10_000 && strokeSave < 10_000 && load < 10_000)
}

@Test @MainActor func benchmarkOpen500PageNotebookWithoutTouchingPages() throws {
    let store = try freshStore(), root = store.rootURL
    let id = try store.createNotebook(title: "Textbook", coverColor: .black).id
    let doc = try store.openNotebook(id)
    for _ in 1..<500 { try doc.addPage() }
    try doc.save()
    // Garbage in every page file: opening must succeed, proving no page file is read.
    for page in doc.notebook.pages { try Data("x".utf8).write(to: Layout.pageFile(doc.packageURL, page.id)) }

    let fresh = try freshStore(root)
    let (opened, elapsed) = try timed("open 500-page notebook") { try fresh.openNotebook(id) }
    #expect(opened.notebook.pages.count == 500)
    #expect(elapsed < 1_000)
}

@Test @MainActor func benchmarkLibraryLoad300Notebooks() throws {
    let store = try freshStore(), root = store.rootURL
    for i in 0..<300 { try store.createNotebook(title: "Notebook \(i)", coverColor: .black) }

    let (viaIndex, indexMs) = try timed("library load 300 notebooks via index") { try freshStore(root) }
    #expect(viaIndex.lastLoadUsedIndex && viaIndex.notebooks.count == 300)

    try FileManager.default.removeItem(at: root.appending(path: "index.bin"))
    let (rebuilt, rebuildMs) = try timed("library load 300 notebooks via rebuild") { try freshStore(root) }
    #expect(!rebuilt.lastLoadUsedIndex && rebuilt.notebooks.count == 300)
    #expect(indexMs < 1_000 && rebuildMs < 5_000)
}
