import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

private func sampleStroke(_ style: PenStyle = .fountain) -> Stroke {
    Stroke(tool: .pen, color: .inkBlue, width: 5,
        points: [StrokePoint(x: 100, y: 100, pressure: 0.2), StrokePoint(x: 200, y: 150, pressure: 0.2)], penStyle: style)
}

@Test @MainActor func thumbnailSnapshotNeverWritesOrChangesRecency() throws {
    let library = try freshStore(), root = library.rootURL
    let (doc, page) = try library.newNotebook("Read only")
    let id = doc.notebook.id
    try doc.apply(.add([inkStroke()]), to: page)
    try doc.save()
    let package = Layout.package(root, id)
    let urls = [Layout.notebookFile(package), Layout.pageFile(package, page), root.appending(path: "index.bin")]
    let before = try urls.map { (try Data(contentsOf: $0), try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) }
    for _ in 0..<3 {
        let snapshot = try LibraryStore.firstPageSnapshot(rootURL: root, notebookID: id)
        #expect(snapshot?.content == (try doc.content(for: page)))
    }
    for (url, old) in zip(urls, before) {
        #expect(try Data(contentsOf: url) == old.0)
        #expect(try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == old.1)
    }
    #expect(try Layout.readNotebook(package).lastOpenedAt == doc.notebook.lastOpenedAt)
    let badPage = Layout.pageFile(package, page)
    let corrupt = Data("unreadable page".utf8)
    try corrupt.write(to: badPage)
    #expect(throws: StorageError.corruptPage(page)) { try LibraryStore.firstPageSnapshot(rootURL: root, notebookID: id) }
    #expect(try Data(contentsOf: badPage) == corrupt)
}

@Test @MainActor func backgroundSaveRetainsEditsMadeWhileWriting() async throws {
    let store = try freshStore(), root = store.rootURL
    let (doc, page) = try store.newNotebook("Save race")
    let id = doc.notebook.id
    let initial = (0..<500).map { _ in inkStroke() }
    try doc.apply(.add(initial), to: page)
    let saving = Task { try await doc.saveInBackground() }
    await Task.yield()
    let latest = inkStroke(1)
    try doc.apply(.add([latest]), to: page)
    try await saving.value
    while doc.hasUnsavedChanges { try await doc.saveInBackground() }
    #expect(try freshStore(root).openNotebook(id).content(for: page).elements == initial + [latest])
    #expect(!doc.hasUnsavedChanges)
    // Completion includes the index write; reloading the library cannot show a stale title.
    try doc.setTitle("Saved title")
    async let one: Void = doc.saveInBackground()
    async let two: Void = doc.saveInBackground()
    try await one
    try await two
    #expect(try freshStore(root).notebooks.first?.title == "Saved title")
}

@Test @MainActor func saveRequestedDuringAWriteAlsoSavesNewerEdits() async throws {
    let store = try freshStore(), root = store.rootURL
    let (doc, page) = try store.newNotebook("Joined save")
    let id = doc.notebook.id
    try doc.apply(.add((0..<500).map { _ in inkStroke() }), to: page)
    let first = Task { try await doc.saveInBackground() }
    await Task.yield()
    let latest = inkStroke(1)
    try doc.apply(.add([latest]), to: page)
    // One call, no retry loop: when it returns, the edit made during the first write is on disk.
    try await doc.saveInBackground()
    try await first.value
    #expect(!doc.hasUnsavedChanges)
    #expect(try freshStore(root).openNotebook(id).content(for: page).elements.last == latest)
}

@Test func olderSnapshotCannotOverwriteNewerSave() throws {
    let root = testTempURL("MarginHardening")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let writer = NotebookWriter()
    let old = Notebook(title: "Old"), new = Notebook(title: "New")
    func snapshot(_ n: Notebook, _ generation: UInt64) -> NotebookSaveSnapshot {
        NotebookSaveSnapshot(package: root, notebook: n, notebookDirty: true, generation: generation, pages: [], removed: [],
                             captures: [], routine: false, now: .now)
    }
    _ = try writer.write(snapshot(new, 2))
    #expect(try writer.write(snapshot(old, 1)) == .stale)
    #expect(try Layout.readNotebook(root).title == "New")
    writer.invalidate()
    #expect(throws: StorageError.notebookDeleted(new.id)) {
        try writer.write(snapshot(new, 3))
    }
}

@Test @MainActor func asynchronousLoadNeverReplacesEditedContent() async throws {
    let store = try freshStore()
    let (doc, page) = try store.newNotebook("Load")
    let loading = Task { try await doc.loadContent(for: page) }
    await Task.yield()
    try doc.apply(.add([inkStroke()]), to: page)
    _ = try await loading.value
    #expect(try doc.content(for: page).elements.count == 1)
    try doc.removePage(page)
    await #expect(throws: StorageError.pageNotFound(page)) { try await doc.loadContent(for: page) }
    let next = try doc.addPage().id
    let cancelled = Task { try await doc.loadContent(for: next) }
    cancelled.cancel()
    await #expect(throws: CancellationError.self) { try await cancelled.value }
}

@Test @MainActor func undoReportsAffectedPageAndRestoresDeletedInkAfterSave() async throws {
    let store = try freshStore()
    let doc = try store.newNotebook("Undo").doc
    let page = try doc.addPage().id
    let ink = inkStroke()
    try doc.apply(.add([ink]), to: page)
    #expect(try doc.undo()?.pageID == page)
    #expect(try doc.redo()?.pageID == page)
    try doc.removePage(page)
    try await doc.saveInBackground()
    #expect(try doc.undo()?.pageID == page)
    #expect(try doc.content(for: page).elements == [ink])
}

@Test func penStylesRoundTripAndScale() throws {
    for style in PenStyle.allCases {
        let stroke = sampleStroke(style)
        #expect(try JSONDecoder().decode(Stroke.self, from: JSONEncoder().encode(stroke)) == stroke)
    }
    #expect(StrokeGeometry.path(for: sampleStroke(.ball)).boundingBoxOfPath.height > StrokeGeometry.path(for: sampleStroke(.brush)).boundingBoxOfPath.height)
    let original = sampleStroke(.brush)
    let scaled = PageEditing.scale([.stroke(original)], by: 2, around: .zero, scaleInkWidth: false)
    guard case .stroke(let result) = scaled.first else { Issue.record("Missing scaled stroke"); return }
    #expect(result.id == original.id && result.width == original.width && result.penStyle == .brush)
    #expect(result.points[0].x == original.points[0].x * 2)
    #expect(PageEditing.elementIDs(inSelectionRect: CGRect(x: 50, y: 50, width: 200, height: 200), in: [.stroke(original)]) == [original.id])
    #expect(PageEditing.elementIDs(inSelectionRect: CGRect(x: 300, y: 300, width: 10, height: 10), in: [.stroke(original)]).isEmpty)
    let page = PageInfo()
    let fountain = PageContent(pageID: page.id, elements: [.stroke(sampleStroke())])
    let brush = PageContent(pageID: page.id, elements: [.stroke(sampleStroke(.brush))])
    #expect(SearchIndexer.hash(.handwriting, page: page, content: fountain) != SearchIndexer.hash(.handwriting, page: page, content: brush))
}

@Test @MainActor func textDraftSurvivesDeletedElementAndDeletedPage() throws {
    let store = try freshStore()
    let (doc, page) = try store.newNotebook("Draft")
    let text = TextElement(frame: CGRect(x: 10, y: 10, width: 200, height: 100), text: "Before")
    try doc.apply(.add([.text(text)]), to: page)
    var draft = text
    draft.text = "Words typed in another window"
    try doc.apply(.remove([text.id]), to: page)
    try doc.commitTextDraft(draft, on: page, original: text)
    #expect(try doc.content(for: page).elements == [.text(draft)])
    try doc.removePage(page)
    let result = try doc.commitTextDraft(draft, on: page, original: text)
    #expect(result.recoveredPage && result.pageID != page)
    #expect(try doc.content(for: result.pageID).elements == [.text(draft)])
}

@Test @MainActor func textDraftKeepsConcurrentGeometryAndConflictingWords() throws {
    let store = try freshStore()
    let (doc, page) = try store.newNotebook("Merge")
    let original = TextElement(frame: CGRect(x: 10, y: 10, width: 200, height: 100), text: "Before")
    var current = original, draft = original
    current.frame.origin.x = 80
    current.color = .inkBlue
    draft.text = "My words"
    try doc.apply(.add([.text(current)]), to: page)
    try doc.commitTextDraft(draft, on: page, original: original)
    var expected = current
    expected.text = draft.text
    #expect(try doc.content(for: page).elements == [.text(expected)])
    current.text = "Their words"
    try doc.apply(.update([.text(current)]), to: page)
    try doc.commitTextDraft(draft, on: page, original: original)
    let boxes = try doc.content(for: page).elements.compactMap { if case .text(let t) = $0 { return t }; return nil }
    #expect(Set(boxes.map(\.text)) == ["My words", "Their words"])
    #expect(Set(boxes.map(\.id)).count == 2)
}
