import Foundation
import CoreGraphics
import Testing
@testable import MarginCore

@Test func legacyFolderDecodesWithoutAppearance() throws {
    let original = Folder(name: "Old folder")
    var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
    json.removeValue(forKey: "color")
    json.removeValue(forKey: "symbol")
    json.removeValue(forKey: "modifiedAt")
    let folder = try JSONDecoder().decode(Folder.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(folder.id == original.id)
    #expect(folder.name == "Old folder")
    #expect(folder.color == nil && folder.symbol == nil && folder.modifiedAt == nil)
}

@Test @MainActor func folderAppearanceAndModificationPersist() throws {
    let store = try freshStore(), root = store.rootURL
    let folder = try store.createFolder(name: "Chemistry", color: .inkRed, symbol: "flask")
    #expect(folder.color == .inkRed && folder.symbol == "flask")
    try store.setFolderAppearance(folder.id, color: .ruleBlue, symbol: "star")
    try store.renameFolder(folder.id, to: "Science")
    let reopened = try freshStore(root)
    let saved = try #require(reopened.folders.first)
    #expect(saved.name == "Science" && saved.color == .ruleBlue && saved.symbol == "star")
    #expect(try #require(saved.modifiedAt) >= folder.createdAt)
}

@Test @MainActor func duplicateNotebookCopiesUnsavedContentAndAssetsWithIndependentIDs() throws {
    let store = try freshStore(), root = store.rootURL
    let folder = try store.createFolder(name: "School")
    let source = try store.openNotebook(store.createNotebook(title: "Notes", paper: .lined, coverColor: .inkBlue, folderID: folder.id).id)
    let data = Data("image asset".utf8)
    let asset = try source.addAsset(data, kind: .image)
    let image = ImageElement(frame: .init(x: 100, y: 120, width: 200, height: 100), assetID: asset.id)
    let text = TextElement(frame: .init(x: 20, y: 30, width: 100, height: 40), text: "Unsaved text")
    try source.apply(.add([.image(image), .text(text)]), to: source.notebook.pages[0].id)
    try source.addPage()
    let summary = try store.duplicateNotebook(source.notebook.id)
    let copy = try store.openNotebook(summary.id)
    #expect(copy.notebook.title == "Notes Copy")
    #expect(copy.notebook.id != source.notebook.id && copy.notebook.folderIDs == [folder.id])
    #expect(copy.notebook.pages.count == 2 && copy.notebook.defaultPaper == .lined)
    #expect(Set(copy.notebook.pages.map(\.id)).isDisjoint(with: source.notebook.pages.map(\.id)))
    let elements = try copy.content(for: copy.notebook.pages[0].id).elements
    #expect(elements.count == 2 && elements[0].id != image.id && elements[1].id != text.id)
    #expect(elements[0].bounds == image.frame)
    #expect(try Data(contentsOf: copy.assetURL(asset.id)) == data)
    #expect(store.sync.pending.contains { $0.zone == RecordKey.zone(summary.id) && $0.kind == .inkChunk })
    #expect(store.sync.pending.contains(.asset(summary.id, sha: asset.id)))
    try store.purgeNotebook(source.notebook.id)
    let reopened = try freshStore(root)
    #expect(try reopened.openNotebook(summary.id).content(for: copy.notebook.pages[0].id).elements == elements)
    #expect(try Data(contentsOf: copy.assetURL(asset.id)) == data)
}

@Test @MainActor func imageAssetsDeduplicateAndEditingIsUndoable() throws {
    let store = try freshStore()
    let (doc, page) = try store.newNotebook("Images")
    let data = Data("same image bytes".utf8)
    let first = try doc.addAsset(data, kind: .image)
    #expect(try doc.addAsset(data, kind: .image).id == first.id)
    #expect(try FileManager.default.contentsOfDirectory(at: doc.assetURL(""), includingPropertiesForKeys: nil).count == 1)
    let image = CanvasElement.image(ImageElement(frame: .init(x: 50, y: 60, width: 100, height: 80), assetID: first.id))
    try doc.apply(.add([image]), to: page)
    let moved = PageEditing.translate([image], dx: 10, dy: 20)
    let resized = PageEditing.scale(moved, by: 1.25, around: moved[0].bounds.origin)
    try doc.apply(.update(resized), to: page)
    #expect(try doc.content(for: page).elements[0].bounds == CGRect(x: 60, y: 80, width: 125, height: 100))
    try doc.undo()
    #expect(try doc.content(for: page).elements == [image])
    try doc.undo()
    #expect(try doc.content(for: page).elements.isEmpty)
    try doc.redo()
    #expect(try doc.content(for: page).elements == [image])
}

@Test @MainActor func duplicatePDFPreservesBackingAndCleansUpFailedCopies() throws {
    let store = try freshStore(), root = store.rootURL
    let bytes = blankPDF()
    let original = try store.openNotebook(store.importPDF(data: bytes, title: "PDF").id)
    let copy = try store.openNotebook(store.duplicateNotebook(original.notebook.id).id)
    let backing = try #require(copy.notebook.pages.first?.pdfBacking)
    #expect(backing == original.notebook.pages[0].pdfBacking)
    #expect(try Data(contentsOf: copy.assetURL(backing.assetID)) == bytes)
    try FileManager.default.removeItem(at: original.assetURL(backing.assetID))
    let ids = Set(store.notebooks.map(\.id))
    let pending = store.sync.pending
    #expect(throws: (any Error).self) { try store.duplicateNotebook(original.notebook.id) }
    #expect(Set(store.notebooks.map(\.id)) == ids)
    #expect(store.sync.pending == pending)
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "Notebooks").path).allSatisfy { !$0.hasPrefix(".duplicate-") })
}
