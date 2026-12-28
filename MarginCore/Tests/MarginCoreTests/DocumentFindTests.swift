import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

private extension DocumentFind {
    @discardableResult
    mutating func update(_ hits: [SearchHit], pageOrder: [UUID]) -> Bool {
        update(NotebookFindResult(hits: hits), pageOrder: pageOrder)
    }
}

// The in-document find bar's logic (DocumentFind.swift, V3.5 phase 5d, Figma T4).
@Suite struct DocumentFindTests {

    private let notebook = UUID()
    private let page1 = UUID(), page2 = UUID(), page3 = UUID()
    private var pages: [UUID] { [page1, page2, page3] }

    private func hit(_ page: UUID?, _ source: SearchSource, _ rects: [CGRect], similar: Bool = false) -> SearchHit {
        SearchHit(notebookID: notebook, pageID: page, source: source, matchRects: rects, isSimilar: similar)
    }

    private func rect(_ x: CGFloat, _ y: CGFloat) -> CGRect { CGRect(x: x, y: y, width: 40, height: 20) }

    @Test func occurrencesSplitPerRectAndSortByPageThenPosition() {
        let hits = [
            hit(page2, .typed, [rect(10, 50), rect(10, 10)]),
            hit(page1, .handwriting, [rect(5, 100)]),
            hit(page3, .bookmark, []),
        ]
        let found = DocumentFind.occurrences(of: hits, pageOrder: pages)
        #expect(found.map(\.pageID) == [page1, page2, page2, page3])
        #expect(found[1].matchRects == [rect(10, 10)])
        #expect(found[2].matchRects == [rect(10, 50)])
        #expect(found.allSatisfy { $0.matchRects.count <= 1 })
    }

    @Test func findOpenedFromAResultStartsOnItsPage() {
        var find = DocumentFind(query: "old")
        find.setScope(.handwriting)
        find.open("cell", startingOn: page2)
        #expect(find.isOpen && find.query == "cell" && find.scope == .all && find.current == nil)
        find.update([], pageOrder: pages)   // nothing yet: still that page once the results are in
        let first = [hit(page1, .typed, [rect(0, 0)]), hit(page2, .typed, [rect(0, 9), rect(0, 90)])]
        find.update(first, pageOrder: pages)
        #expect(find.current?.pageID == page2 && find.countText == "2 of 3")
        #expect(find.scrollsToCurrent)
        // Once only: another query starts at the first match.
        find.query = "cells"
        find.update([hit(page1, .typed, [rect(3, 3)]), hit(page2, .typed, [rect(0, 9)])], pageOrder: pages)
        #expect(find.current?.pageID == page1 && find.scrollsToCurrent)
    }

    @Test func titleHitsAndPagesOutsideTheNotebookAreDropped() {
        let stranger = UUID()
        let hits = [hit(nil, .title, []), hit(stranger, .typed, [rect(0, 0)]), hit(page1, .typed, [rect(0, 0)])]
        #expect(DocumentFind.occurrences(of: hits, pageOrder: pages).count == 1)
    }

    @Test func updateReportsChangesAndKeepsThePlaceWhenNothingChanged() {
        var find = DocumentFind()
        let hits = [hit(page1, .typed, [rect(0, 0), rect(50, 0)]), hit(page2, .typed, [rect(0, 0)])]
        let changed = find.update(hits, pageOrder: pages)
        #expect(changed)
        #expect(find.countText == "1 of 3")
        find.move(by: 1)
        #expect(find.countText == "2 of 3")
        // Progress from unrelated pages returns the same occurrences: the current match stays.
        let unchanged = find.update(hits, pageOrder: pages)
        #expect(!unchanged)
        #expect(find.countText == "2 of 3")
    }

    @Test func waitsForTheAnswerBeforeSayingNoResults() {
        var find = DocumentFind()
        #expect(!find.isWaiting)
        find.query = "zyz"
        #expect(find.isWaiting)
        find.update([], pageOrder: pages)
        #expect(!find.isWaiting && find.countText == "No results")
        find.query = "zyzz"
        #expect(find.isWaiting)
        find.update([], pageOrder: pages)
        find.close()
        find.open()
        #expect(find.isWaiting, "reopening searches again")
    }

    @Test func pdfScopeIsOfferedOnlyWithAPDF() {
        #expect(FindScope.offered(hasPDF: false, chosen: .all) == [.all, .handwriting, .typed])
        #expect(FindScope.offered(hasPDF: true, chosen: .all).last == .pdf)
        #expect(FindScope.offered(hasPDF: false, chosen: .pdf).contains(.pdf))
    }

    @Test func manyOtherPagesAreCountedNotListed() {
        let many = (0..<6).map { _ in UUID() }
        var find = DocumentFind()
        find.update(many.map { hit($0, .typed, [rect(0, 0), rect(50, 0)]) }, pageOrder: many)
        #expect(find.otherPagesHint(pageOrder: many) == "10 more matches on 5 other pages")
    }

    @Test func nextAndPreviousWrapAround() {
        var find = DocumentFind()
        find.update([hit(page1, .typed, [rect(0, 0), rect(50, 0), rect(90, 0)]), hit(page2, .typed, [rect(0, 0), rect(50, 0)])], pageOrder: pages)
        #expect(find.countText == "1 of 5")
        find.move(by: -1)
        #expect(find.countText == "5 of 5")
        #expect(find.current?.pageID == page2)
        find.move(by: 1)
        #expect(find.countText == "1 of 5")
        find.move(by: 1)
        #expect(find.countText == "2 of 5")
        #expect(find.current?.pageID == page1)
    }

    @Test func noMatchesMeansNoCurrentMatchAndNoMove() {
        var find = DocumentFind()
        let changed = find.update([], pageOrder: pages)
        #expect(changed == false)
        #expect(find.countText == "No results")
        let moved = find.move(by: 1)
        #expect(moved == nil)
        #expect(find.current == nil)
        #expect(find.otherPagesHint(pageOrder: pages) == nil)
    }

    @Test func eachScopeShowsItsOwnKind() {
        var find = DocumentFind()
        find.update([hit(page1, .handwriting, [rect(0, 0)]), hit(page2, .typed, [rect(0, 0)]), hit(page3, .pdf, [rect(0, 0)])], pageOrder: pages)
        #expect(find.countText == "1 of 3")
        find.setScope(.handwriting)
        #expect(find.countText == "1 of 1")
        #expect(find.current?.source == .handwriting)
        find.setScope(.typed)
        #expect(find.countText == "1 of 1")
        #expect(find.matches.map(\.source) == [.typed])
        find.setScope(.pdf)
        #expect(find.matches.map(\.source) == [.pdf])
        find.setScope(.typed)
        // The current match (page 2, typed) stays current when the scope widens again.
        find.setScope(.all)
        #expect(find.countText == "2 of 3")
        #expect(find.current?.pageID == page2)
    }

    @Test func changingScopeKeepsTheCurrentMatchWhenItIsStillShown() {
        var find = DocumentFind()
        find.update([hit(page1, .handwriting, [rect(0, 0)]), hit(page2, .typed, [rect(0, 0)]), hit(page3, .typed, [rect(0, 0)])], pageOrder: pages)
        find.move(by: 2)
        #expect(find.current?.pageID == page3)
        find.setScope(.typed)
        #expect(find.countText == "2 of 2")
        #expect(find.current?.pageID == page3)
        // The current match is hidden by the new scope: the first visible match becomes current.
        find.setScope(.handwriting)
        #expect(find.countText == "1 of 1")
        #expect(find.current?.pageID == page1)
    }

    @Test func otherPagesHintNamesThePagesWithMatches() {
        var find = DocumentFind()
        find.update([hit(page1, .typed, [rect(0, 0), rect(50, 0)]), hit(page3, .typed, [rect(0, 0), rect(50, 0), rect(90, 0)])], pageOrder: pages)
        #expect(find.otherPagesHint(pageOrder: pages) == "Also on page 3 (3 matches)")
        find.move(by: 2)
        #expect(find.current?.pageID == page3)
        #expect(find.otherPagesHint(pageOrder: pages) == "Also on page 1 (2 matches)")
    }

    @Test func otherPagesHintListsSeveralPagesAndSingularMatch() {
        let page4 = UUID(), page5 = UUID()
        var find = DocumentFind()
        find.update([hit(page1, .typed, [rect(0, 0)]), hit(page3, .typed, [rect(0, 0), rect(50, 0)]), hit(page4, .typed, [rect(0, 0)]), hit(page5, .typed, [rect(0, 0)])],
                    pageOrder: pages + [page4, page5])
        #expect(find.otherPagesHint(pageOrder: pages + [page4, page5]) == "Also on pages 3, 4 and 5 (4 matches)")
        find.setScope(.handwriting)
        #expect(find.otherPagesHint(pageOrder: pages) == nil)
        var single = DocumentFind()
        single.update([hit(page1, .typed, [rect(0, 0)]), hit(page2, .typed, [rect(0, 0)])], pageOrder: pages)
        #expect(single.otherPagesHint(pageOrder: pages) == "Also on page 2 (1 match)")
    }

    @Test func announcementSaysMatchAndPageAndSimilar() {
        var find = DocumentFind()
        find.update([hit(page1, .typed, [rect(0, 0), rect(50, 0)]), hit(page2, .handwriting, [rect(0, 0)], similar: true)], pageOrder: pages)
        #expect(find.announcement(pageOrder: pages) == "Match 1 of 3, page 1")
        find.move(by: 2)
        #expect(find.announcement(pageOrder: pages) == "Match 3 of 3, page 2, similar match")
        find.setScope(.typed)
        #expect(find.announcement(pageOrder: pages) == "Match 1 of 2, page 1")
    }
}

extension DocumentFindTests {
    @Test func closingClearsHighlightsAndKeepsTheQueryForReopening() {
        var find = DocumentFind(query: "fox")
        find.open()
        find.setScope(.typed)
        find.update([hit(page1, .typed, [rect(0, 0), rect(50, 0)]), hit(page2, .typed, [rect(0, 0)])], pageOrder: pages)
        #expect(find.matches(onPage: page1).count == 2)
        #expect(find.matches(onPage: page3).isEmpty)
        find.close()
        #expect(!find.isOpen)
        #expect(find.matches.isEmpty && find.matchesByPage.isEmpty && find.current == nil)
        #expect(find.query == "fox" && find.scope == .typed)
        // Reopening and searching again gives the same matches back.
        find.open()
        let changed = find.update([hit(page1, .typed, [rect(0, 0), rect(50, 0)]), hit(page2, .typed, [rect(0, 0)])], pageOrder: pages)
        #expect(changed)
        #expect(find.countText == "1 of 3")
    }
}

extension DocumentFindTests {
    private var results: NotebookFindResult {
        NotebookFindResult(hits: [hit(page1, .typed, [rect(0, 0), rect(50, 0)]), hit(page3, .typed, [rect(0, 0)])])
    }

    @Test func aFindBarThatComesBackKeepsThePage() {
        var find = DocumentFind()
        find.open("fox", startingOn: page1)
        find.update(results, pageOrder: pages)
        #expect(find.scrollsToCurrent, "the result that was opened")
        // Another tab and back, after reading on to page 2: the next match from there, and no jump.
        find.leave(on: page2)
        #expect(find.matches.isEmpty && find.isOpen)
        find.update(results, pageOrder: pages)
        #expect(find.countText == "3 of 3")
        #expect(!find.scrollsToCurrent)
        // Past the last match it starts again at the first.
        find.leave(on: nil)
        find.update(results, pageOrder: pages)
        #expect(find.countText == "1 of 3")
    }

    @Test func typingAfterTheFindBarCameBackGoesToTheFirstMatch() {
        var find = DocumentFind()
        find.open("nothing", startingOn: nil)
        find.leave(on: page3)
        find.query = "fox"
        find.update(results, pageOrder: pages)
        #expect(find.countText == "1 of 3")
        #expect(find.scrollsToCurrent)
    }

    @Test func anEditNearAMatchKeepsItWithoutScrolling() {
        var find = DocumentFind()
        find.open("fox", startingOn: page2)
        find.update([hit(page1, .typed, [rect(0, 0)]), hit(page2, .typed, [rect(0, 40), rect(0, 200)])], pageOrder: pages)
        find.move(by: 1)
        #expect(find.countText == "3 of 3")
        // A line typed above moves the word down, and another match appears before it.
        find.update([hit(page1, .typed, [rect(0, 0), rect(0, 90)]), hit(page2, .typed, [rect(0, 40), rect(0, 220)])], pageOrder: pages)
        #expect(find.countText == "4 of 4" && !find.scrollsToCurrent)
        // Its page has none left: the next one after it, or else the first.
        find.update([hit(page1, .typed, [rect(0, 0)]), hit(page3, .typed, [rect(0, 0)])], pageOrder: pages)
        #expect(find.countText == "2 of 2" && !find.scrollsToCurrent)
        find.update([hit(page1, .typed, [rect(0, 0)])], pageOrder: pages)
        #expect(find.countText == "1 of 1" && !find.scrollsToCurrent)
        // The word is gone and written again: still no jump.
        find.update([], pageOrder: pages)
        find.update([hit(page1, .typed, [rect(0, 0)])], pageOrder: pages)
        #expect(find.countText == "1 of 1" && !find.scrollsToCurrent)
    }

    @Test func anotherQueryWithTheSameMatchesIsSettledToo() {
        var find = DocumentFind(query: "fox")
        find.update(results, pageOrder: pages)
        find.query = "fox "
        find.update(results, pageOrder: pages)
        find.update([hit(page3, .typed, [rect(0, 0)])], pageOrder: pages)
        #expect(!find.scrollsToCurrent)
    }
}
