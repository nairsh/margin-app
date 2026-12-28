import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

// Actions on many items at once: the same result as one by one, with less work.

/// Every way elements can leave and enter a page gives what taking out and putting in one by one gives.
@Test func changingManyElementsEqualsOneByOne() {
    var random = SplitMix(seed: 7)
    for _ in 0..<2000 {
        let old = (0..<Int.random(in: 0...12, using: &random)).map { inkStroke(Float($0)) }
        let removed = old.indices.filter { _ in Bool.random(using: &random) }.map { ElementDiff.Placed(index: $0, element: old[$0]) }
        var inserted: [ElementDiff.Placed] = []
        if Bool.random(using: &random) {
            inserted = removed.map { .init(index: $0.index, element: inkStroke(Float(100 + $0.index), id: $0.element.id)) }
        } else {
            var count = old.count - removed.count
            for i in 0..<Int.random(in: 0...5, using: &random) {
                let from = inserted.last.map { $0.index + 1 } ?? 0
                guard from <= count else { break }
                inserted.append(.init(index: Int.random(in: from...count, using: &random), element: inkStroke(Float(200 + i))))
                count += 1
            }
        }
        var expected = old
        for p in removed.reversed() { expected.remove(at: p.index) }
        for p in inserted { expected.insert(p.element, at: p.index) }
        var changed = old
        ElementDiff(removed: removed, inserted: inserted).apply(to: &changed)
        #expect(changed == expected)
    }
}

/// Deterministic, so a failure comes back.
private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// More ink than one save of the copy holds: every page arrives, with new ids, also after a relaunch.
@Test @MainActor func duplicatingALongNotebookKeepsEveryPage() throws {
    let root = testTempURL("Bulk")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try freshStore(root)
    let doc = try store.newNotebook("Long").doc
    for i in 0..<9 {
        let page = i == 0 ? doc.notebook.pages[0] : try doc.addPage()
        if i != 4 { try doc.apply(.add((0..<1500).map { inkStroke(Float(i * 10_000 + $0)) }), to: page.id) }   // page 5 stays empty
    }
    try doc.save()
    let id = try store.duplicateNotebook(doc.notebook.id).id

    let copy = try freshStore(root).openNotebook(id)
    #expect(copy.notebook.pages.count == 9)
    for (page, twin) in zip(doc.notebook.pages, copy.notebook.pages) {
        let a = try doc.content(for: page.id).elements, b = try copy.content(for: twin.id).elements
        #expect(a.map(\.bounds) == b.map(\.bounds))
        #expect(Set(a.map(\.id)).isDisjoint(with: b.map(\.id)))
    }
}

/// An action on a selection writes the library's index once, and what it wrote is right after a relaunch.
@Test @MainActor func actionsOnASelectionWriteTheIndexOnce() throws {
    let root = testTempURL("Bulk")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try freshStore(root)
    let ids = Set(try (0..<5).map { try store.createNotebook(title: "\($0)", coverColor: .black).id })
    let folder = try store.createFolder(name: "Folder"), tag = try store.createTag(name: "Tag")
    func once(_ action: () throws -> Void) throws {
        let before = store.indexGeneration
        try action()
        #expect(store.indexGeneration == before + 1)
    }
    try once { try store.toggleFavorite(ids) }
    try once { try store.toggleTag(tag.id, on: ids) }
    try once { try store.moveNotebooks(ids, toFolder: folder.id) }
    try once { try store.trashNotebooks(ids) }
    #expect(try freshStore(root).trashedNotebooks.count == 5)
    try once { try store.restoreNotebooks(ids) }
    let again = try freshStore(root)
    #expect(again.lastLoadUsedIndex)
    #expect(again.notebooks.count == 5)
    #expect(again.notebooks.allSatisfy { $0.isFavorite && $0.tagIDs == [tag.id] && $0.folderIDs == [folder.id] })
}

/// `SearchWorker.indexChanges` moves when a search may find something else, and not after a pass that read nothing new.
@Test @MainActor func theIndexSaysWhenItsWordsChanged() async throws {
    let store = try freshStore(), worker = SearchWorker()
    func changed() async throws -> Bool {
        let before = worker.indexChanges
        _ = try await worker.reconcile(root: store.rootURL, summaries: store.savedNotebooks) { _, _ in }
        return worker.indexChanges != before
    }
    #expect(worker.indexChanges == 0)
    let doc = try store.newNotebook("Biology").doc
    let first = try await changed()
    #expect(first)
    // The similar words load in the background after the first pass, which counts as a change of its own.
    worker.currentIndex()?.waitForSimilarTerms()
    let same = try await changed()
    #expect(!same)
    try doc.apply(.add([.text(TextElement(frame: CGRect(x: 0, y: 0, width: 200, height: 40), text: "Osmosis"))]), to: doc.notebook.pages[0].id)
    try doc.save()
    let typed = try await changed()
    #expect(typed)
    try store.trashNotebook(doc.notebook.id)
    let trashed = try await changed()
    #expect(trashed)
}
