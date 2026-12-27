import Foundation
import MarginCore
import XCTest

@MainActor
final class SearchWorkerTests: XCTestCase {
    func testSmartFolderTextRulesUseTheIndexAndKeepPageTagsIndependent() async throws {
        let library = try freshStore()
        let notebook = try library.createNotebook(title: "Biology", coverColor: .inkBlue)
        let tag = try library.createTag(name: "Study")
        let doc = try library.openNotebook(notebook.id)
        let first = doc.notebook.pages[0].id
        let second = try doc.addPage().id
        for (page, text) in [(first, "Mitochondria produce energy"), (second, "Osmosis moves water")] {
            try doc.apply(.add([typedText(text)]), to: page)
            try doc.setTags([tag.id], forPage: page)
        }
        try doc.save()
        let worker = SearchWorker()
      try await library.index(with: worker)
        let query = LibraryQuery(rules: [.tagsAny([tag.id]), .text("Mitochondria")])
        let text = try await worker.matchingPages(for: query)
        let matches = LibraryQueryEvaluator.evaluate(query, summaries: library.notebooks, folders: [], liveTagIDs: [tag.id], now: .now) { text[$0] }
        XCTAssertTrue(matches.notebooks.isEmpty, "A page's tag must not tag its notebook.")
        XCTAssertEqual(matches.pages.map(\.pageID), [first])
        XCTAssertEqual(matches.pages.map(\.notebookID), [notebook.id])
    }

    func testCancelledPartialIndexCannotLeaveDeletedPageOrNotebook() async throws {
        let library = try freshStore(), root = library.rootURL
        let worker = SearchWorker()
        try await library.index(with: worker, [])
        let summary = try library.createNotebook(title: "Research", coverColor: .inkBlue)
        let doc = try library.openNotebook(summary.id)
        let first = doc.notebook.pages[0].id
        let second = try doc.addPage().id
        try doc.apply(.add([typedText("Apricot")]), to: first)
        try doc.save()
        let summaries = library.notebooks
        let partial = Task {
            try await worker.reconcile(root: root, summaries: summaries) { done, _ in
                if done == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do { _ = try await partial.value; XCTFail("Pass should have been cancelled after its first write") }
        catch is CancellationError {} catch { throw error }
        let before = try await worker.search("Apricot", notebookID: summary.id)
        XCTAssertEqual(before.first?.pageID, first)
        try doc.removePage(first)
        try doc.save()
      try await library.index(with: worker)
        let after = try await worker.search("Apricot", notebookID: nil)
        XCTAssertTrue(after.isEmpty, "A cancelled pass must not leave a deleted page in the index")
        try doc.apply(.add([typedText("Peach")]), to: second)
        try doc.save()
      try await library.index(with: worker)
        let peach = try await worker.search("Peach", notebookID: nil)
        XCTAssertEqual(peach.count, 1)
        try library.trashNotebook(summary.id)
      try await library.index(with: worker)
        let trashed = try await worker.search("Peach", notebookID: nil)
        XCTAssertTrue(trashed.isEmpty)
    }

    func testSavedEditsRenameAndUnsearchableQueries() async throws {
        let library = try freshStore()
        let summary = try library.createNotebook(title: "Before", coverColor: .inkBlue)
        let worker = SearchWorker()
      try await library.index(with: worker)
        let doc = try library.openNotebook(summary.id)
        try doc.apply(.add([typedText("Nectarine")]), to: doc.notebook.pages[0].id)
        try doc.setTitle("After")
        try await doc.saveInBackground()
      try await library.index(with: worker)
        let text = try await worker.search("Nectarine", notebookID: summary.id)
        let title = try await worker.search("After", notebookID: nil)
        let oldTitle = try await worker.search("Before", notebookID: nil)
        XCTAssertEqual(text.count, 1)
        XCTAssertEqual(title.count, 1)
        XCTAssertTrue(oldTitle.isEmpty)
        for query in ["", "   \n", "!?-*", String(repeating: "word ", count: 2000)] {
            let hits = try await worker.search(query, notebookID: nil)
            XCTAssertTrue(hits.isEmpty)
        }
    }
}
