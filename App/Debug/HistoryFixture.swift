#if DEBUG
import Foundation
import MarginCore

/// Version history fixtures (`-MarginHistoryFixture`): week-old versions of page 1, newer work to undo, a deleted
/// page and a notebook to link to. Only created in a disposable UI-test library.
@MainActor enum HistoryFixture {
    static func seed(library: LibraryStore, document: NotebookDocument) throws {
        guard TestHooks.current.history else { return }
        let page = document.notebook.pages[0].id
        document.checkpoint()
        try document.save()
        // Date the real writer's captures seven days ago, then discard its read cache.
        // Content refs and packs are untouched; restore still uses the production reader.
        let history = LibraryStore.packageURL(rootURL: library.rootURL, notebookID: document.notebook.id).appending(path: "history/\(page)/versions.json")
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: history)) as! [String: Any]
        var versions = json["versions"] as! [[String: Any]]
        for index in versions.indices {
            versions[index]["at"] = Date.now.addingTimeInterval(-7 * 86400 - Double(versions.count - index)).timeIntervalSinceReferenceDate
        }
        json["versions"] = versions
        try JSONSerialization.data(withJSONObject: json).write(to: history, options: .atomic)
        document.trimCache(keeping: [])
        try document.apply(.add([.text(TextElement(frame: CGRect(x: 80, y: 500, width: 350, height: 60), text: "Newer work to undo", fontSize: 24))]), to: page)
        document.checkpoint()
        try document.save()
        let deleted = try document.addPage()
        try document.apply(.add([.text(TextElement(frame: CGRect(x: 60, y: 80, width: 350, height: 80), text: "Recovered lecture notes", fontSize: 24))]), to: deleted.id)
        try document.removePage(deleted.id)
        try document.save()
        let target = try library.createNotebook(title: "Linked notebook", coverColor: .inkBlue)
        let targetDocument = try library.openNotebook(target.id)
        _ = try targetDocument.addPage()
        try targetDocument.save()
    }
}
#endif
