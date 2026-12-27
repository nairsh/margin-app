import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

// Page navigator and Manage pages (N4a/N4b/T5, B11): order planning and the several-page document operations.

/// The order after the planned moves are replayed the way `Notebook.movePage(from:to:)` does (remove, then insert).
private func reordered(_ order: [UUID], moving: Set<UUID>, gap: Int) -> [UUID] {
    var work = order
    for move in PageArrangement.moves(order, moving: moving, gap: gap) {
        #expect(moving.contains(work[move.from]))
        work.insert(work.remove(at: move.from), at: move.to)
    }
    return work
}

private func ids(_ n: Int) -> [UUID] { (0..<n).map { _ in UUID() } }

@Test func blockMoveKeepsEveryRelativeOrderForRandomSelectionsAndGaps() {
    var rng = SystemRandomNumberGenerator()
    for _ in 0..<400 {
        let order = ids(Int.random(in: 1...9, using: &rng))
        let moving = Set(order.filter { _ in Bool.random(using: &rng) })
        let gap = Int.random(in: 0...order.count, using: &rng)
        let result = reordered(order, moving: moving, gap: gap)
        #expect(Set(result) == Set(order) && result.count == order.count)
        let block = order.filter { moving.contains($0) }
        let rest = order.filter { !moving.contains($0) }
        // The block is contiguous, in its old order; the others keep theirs.
        #expect(result.filter { !moving.contains($0) } == rest)
        if let start = result.firstIndex(where: { moving.contains($0) }) {
            #expect(Array(result[start..<(start + block.count)]) == block)
            // It lands before the first non-moving page at or after the gap.
            let anchor = order[gap...].first { !moving.contains($0) }
            #expect((start + block.count < result.count ? result[start + block.count] : nil) == anchor)
        }
    }
}

@Test func movesSkipPagesAlreadyInPlace() {
    let o = ids(5)
    #expect(PageArrangement.moves(o, moving: [o[1], o[2]], gap: 1).isEmpty)   // gap inside / before the block
    #expect(PageArrangement.moves(o, moving: [o[1], o[2]], gap: 3).isEmpty)
    #expect(PageArrangement.moves(o, moving: [o[4]], gap: 5).isEmpty)
    #expect(reordered(o, moving: [o[0]], gap: 5) == [o[1], o[2], o[3], o[4], o[0]])
    #expect(PageArrangement.moves(o, moving: [o[0]], gap: 5).count == 1)
    #expect(PageArrangement.moves(o, moving: [o[0], o[3]], gap: 3).count == 1)   // o[3] is already in place
    #expect(reordered(o, moving: [o[0], o[3]], gap: 2) == [o[1], o[0], o[3], o[2], o[4]])
    #expect(reordered(o, moving: [], gap: 0) == o)
    #expect(reordered(o, moving: [o[2]], gap: 99) == [o[0], o[1], o[3], o[4], o[2]])   // clamped
}

@Test func moveToPositionAndNeighbourMovesForB11() {
    let o = ids(4)
    for from in 0..<4 {
        for position in 1...4 {
            let gap = PageArrangement.gap(moving: o[from], toPosition: position, in: o)
            if position - 1 == from { #expect(gap == nil); continue }
            #expect(reordered(o, moving: [o[from]], gap: gap!).firstIndex(of: o[from]) == position - 1)
        }
    }
    #expect(PageArrangement.gap(moving: o[0], toPosition: 99, in: o).map { reordered(o, moving: [o[0]], gap: $0).last } == o[0])
    #expect(PageArrangement.gap(moving: UUID(), toPosition: 1, in: o) == nil)

    // Page 2 of 3: "Move Before Page 1", "Move After Page 3" (the T5/B11 menu).
    let t = ids(3)
    let before = PageArrangement.neighbourMove(t[1], later: false, in: t)!
    #expect(before.passes == 1 && reordered(t, moving: [t[1]], gap: before.gap) == [t[1], t[0], t[2]])
    let after = PageArrangement.neighbourMove(t[1], later: true, in: t)!
    #expect(after.passes == 3 && reordered(t, moving: [t[1]], gap: after.gap) == [t[0], t[2], t[1]])
    #expect(PageArrangement.neighbourMove(t[0], later: false, in: t) == nil)
    #expect(PageArrangement.neighbourMove(t[2], later: true, in: t) == nil)
}

@Test func rangeSelectionAndDeleteRules() {
    let o = ids(6)
    #expect(PageArrangement.range(from: o[4], to: o[1], in: o) == Array(o[1...4]))
    #expect(PageArrangement.range(from: nil, to: o[2], in: o) == [o[2]])
    #expect(PageArrangement.range(from: UUID(), to: o[2], in: o) == [o[2]])
    #expect(PageArrangement.inOrder([o[5], o[0]], o) == [o[0], o[5]])
    #expect(PageArrangement.dropGap(onto: 2, trailingHalf: false) == 2 && PageArrangement.dropGap(onto: 2, trailingHalf: true) == 3)
    #expect(PageArrangement.canDelete([o[0]], from: o))
    #expect(!PageArrangement.canDelete(Set(o), from: o))
    #expect(!PageArrangement.canDelete([], from: o))
    var marked = PageInfo(), plain = PageInfo()
    marked.bookmark = ""
    plain.bookmark = nil
    #expect(PageArrangement.bookmarkTurnsOn([marked, plain]))
    #expect(!PageArrangement.bookmarkTurnsOn([marked]))
}

// MARK: Document operations

@Test @MainActor func movingSeveralPagesIsOneUndoStepAndSurvivesReopening() async throws {
    let store = try freshStore(), doc = try store.inkedNotebook(pages: 5)
    await doc.loadUndo()
    let o = doc.notebook.pages.map(\.id)
    let steps = doc.canUndo
    #expect(try doc.movePages([o[3], o[0]], toGap: 2))
    let moved = [o[1], o[0], o[3], o[2], o[4]]
    #expect(doc.notebook.pages.map(\.id) == moved)
    #expect(try doc.movePages([o[1]], toGap: 0) == false)   // already first
    #expect(steps)
    #expect(try doc.undo()?.skipped == 0)
    #expect(doc.notebook.pages.map(\.id) == o)
    try doc.redo()
    #expect(doc.notebook.pages.map(\.id) == moved)
    try doc.save()
    let reopened = try freshStore(store.rootURL).openNotebook(doc.notebook.id)
    #expect(reopened.notebook.pages.map(\.id) == moved)
    #expect(throws: StorageError.self) {
        try doc.movePages([UUID()], toGap: 0)
    }
}

@Test @MainActor func duplicatingSeveralPagesPutsEachCopyAfterItsOriginalInOneStep() async throws {
    let doc = try freshStore().inkedNotebook(pages: 4)
    let o = doc.notebook.pages.map(\.id)
    let copies = try doc.duplicatePages([o[2], o[0], o[0]])
    #expect(copies.count == 2)
    #expect(doc.notebook.pages.map(\.id) == [o[0], copies[0].id, o[1], o[2], copies[1].id, o[3]])
    // Same ink, new element ids.
    let original = try doc.content(for: o[2]).elements, copied = try doc.content(for: copies[1].id).elements
    #expect(copied.count == original.count && copied.map(\.id) != original.map(\.id))
    try doc.undo()
    #expect(doc.notebook.pages.map(\.id) == o)
    try doc.redo()
    #expect(doc.notebook.pages.count == 6)
}

@Test @MainActor func deletingSeveralPagesIsOneUndoableStepAndKeepsAPage() async throws {
    let doc = try freshStore().inkedNotebook(pages: 4)
    let o = doc.notebook.pages.map(\.id)
    let ink = try o.map { try doc.content(for: $0).elements }
    #expect(throws: StorageError.lastPage) { try doc.removePages(o) }
    #expect(doc.notebook.pages.map(\.id) == o)
    try doc.removePages([o[3], o[1]])
    #expect(doc.notebook.pages.map(\.id) == [o[0], o[2]])
    #expect(Set(doc.trashedPages.map(\.id)).isSuperset(of: [o[1], o[3]]))
    #expect(try doc.undo()?.skipped == 0)
    #expect(doc.notebook.pages.map(\.id) == o)
    #expect(try o.map { try doc.content(for: $0).elements } == ink)
}

@Test @MainActor func bookmarkingASelectionTogglesAsOneStep() throws {
    let doc = try freshStore().inkedNotebook(pages: 3)
    let o = doc.notebook.pages.map(\.id)
    try doc.setBookmark("Kept title", forPage: o[0])
    try doc.setBookmarked(true, forPages: [o[0], o[2]])
    #expect(doc.notebook.pages.map(\.bookmark) == ["Kept title", nil, ""])
    try doc.undo()
    #expect(doc.notebook.pages.map(\.bookmark) == ["Kept title", nil, nil])
    try doc.setBookmarked(false, forPages: o)
    #expect(doc.notebook.bookmarkedPages.isEmpty)
    try doc.undo()
    #expect(doc.notebook.pages.map(\.bookmark) == ["Kept title", nil, nil])
}

@Test @MainActor func exportOfSelectedPagesWritesOnlyThoseInOrder() async throws {
    let store = try freshStore(), doc = try store.inkedNotebook(pages: 4)
    let o = doc.notebook.pages.map(\.id)
    let source = try store.exportSource(doc.notebook.id).restricted(to: [o[3], o[1]])
    #expect(source.notebook.pages.map(\.id) == [o[1], o[3]])
    let out = store.rootURL.appending(path: "selected.pdf")
    try await NotebookExporter.exportPDF(source, to: out)
    let pdf = try #require(CGPDFDocument(out as CFURL))
    #expect(pdf.numberOfPages == 2)
}
