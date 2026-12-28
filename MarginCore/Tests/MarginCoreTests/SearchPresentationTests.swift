import Foundation
import Testing
@testable import MarginCore

// The R4 search page's grouping, counts, highlighting and recent searches (SearchPresentation.swift).
@Suite struct SearchPresentationTests {

    private func summary(_ title: String, id: UUID, folders: Set<UUID> = []) -> NotebookSummary {
        var notebook = Notebook(id: id, title: title)
        notebook.folderIDs = folders
        return NotebookSummary(notebook)
    }

    private func hit(_ notebookID: UUID, _ source: SearchSource) -> SearchHit {
        SearchHit(notebookID: notebookID, pageID: source == .title ? nil : UUID(), source: source)
    }

    @Test func groupSplitsDocumentsFromMatches() {
        let a = UUID(), b = UUID()
        let hits = [hit(a, .title), hit(a, .typed), hit(b, .bookmark), hit(b, .handwriting), hit(b, .pdf)]
        let grouped = SearchGrouping.group(hits, summaries: [], scope: .everywhere, source: nil)
        #expect(grouped.documents.map(\.source) == [.title, .bookmark])
        #expect(grouped.matches.map(\.source) == [.typed, .handwriting, .pdf])
    }

    @Test func matchesByDocumentAreInPageOrderWithSimilarWordsApart() {
        let a = UUID(), b = UUID(), pages = (0..<4).map { _ in UUID() }
        func match(_ notebook: UUID, _ page: Int, similar: Bool = false) -> SearchHit {
            SearchHit(notebookID: notebook, pageID: pages[page], source: .typed, isSimilar: similar)
        }
        let hits = [match(b, 2), match(a, 3), match(b, 0), match(a, 1), match(b, 1, similar: true)]
        let found = SearchGrouping.byDocument(hits) { pages.firstIndex(of: $0).map { $0 + 1 } }
        #expect(found.exact.map(\.notebookID) == [b, a], "the best match's document first")
        #expect(found.exact.map { $0.hits.map(\.pageID) } == [[pages[0], pages[2]], [pages[1], pages[3]]])
        #expect(found.similar.map(\.notebookID) == [b] && found.similar[0].hits.count == 1)
    }

    @Test func folderAndDocumentScopesFilter() {
        let folder = UUID(), a = UUID(), b = UUID()
        let summaries = [summary("A", id: a, folders: [folder]), summary("B", id: b)]
        let hits = [hit(a, .typed), hit(b, .typed)]
        let inFolder = SearchGrouping.group(hits, summaries: summaries, scope: .folder(folder), source: nil)
        #expect(inFolder.matches.map(\.notebookID) == [a])
        let inDocument = SearchGrouping.group(hits, summaries: summaries, scope: .document(b), source: nil)
        #expect(inDocument.matches.map(\.notebookID) == [b])
    }

    @Test func titlesChipKeepsTitlesAndBookmarks() {
        let a = UUID()
        let hits = [hit(a, .title), hit(a, .bookmark), hit(a, .typed), hit(a, .handwriting), hit(a, .pdf)]
        let grouped = SearchGrouping.group(hits, summaries: [], scope: .everywhere, source: .title)
        #expect(grouped.documents.count == 2)
        #expect(grouped.matches.isEmpty)
        let handwriting = SearchGrouping.group(hits, summaries: [], scope: .everywhere, source: .handwriting)
        #expect(handwriting.documents.isEmpty)
        #expect(handwriting.matches.map(\.source) == [.handwriting])
    }

    @Test func countTextSingularAndPlural() {
        #expect(SearchGrouping.countText(documents: 2, matches: 4) == "2 documents · 4 matches inside documents")
        #expect(SearchGrouping.countText(documents: 1, matches: 1) == "1 document · 1 match inside documents")
        #expect(SearchGrouping.countText(documents: 0, matches: 1) == "1 match inside documents")
        #expect(SearchGrouping.countText(documents: 1, matches: 100, more: true) == "1 document · 100+ matches inside documents")
    }

    @Test func highlightMatchesWordPrefixes() {
        let ranges = MatchHighlight.ranges(in: "Analysis — Limits", query: "limit")
        #expect(ranges.count == 1)
        #expect(ranges.first.map { String("Analysis — Limits"[$0]) } == "Limit")
    }

    @Test func highlightIgnoresCaseAndAccentsAndPartialWords() {
        let text = "Résumé of the summit"
        #expect(MatchHighlight.ranges(in: text, query: "resume").count == 1)   // accents fold
        #expect(MatchHighlight.ranges(in: text, query: "SUMMIT").count == 1)   // case folds
        #expect(MatchHighlight.ranges(in: text, query: "ummi").isEmpty)        // not a word prefix
    }

    @Test func highlightEveryQueryWord() {
        let ranges = MatchHighlight.ranges(in: "Kurvendiskussion · “Limits at infinity” (heading)", query: "limits head")
        #expect(ranges.map { String("Kurvendiskussion · “Limits at infinity” (heading)"[$0]) } == ["Limits", "head"])
    }

    @Test func attributedBoldRuns() {
        let attributed = MatchHighlight.attributed("Analysis — Limits", query: "limit")
        let bold = attributed.runs.filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
        #expect(bold.count == 1)
        #expect(bold.first.map { String(attributed[$0.range].characters) } == "Limit")
    }

    @Test func recentSearchesDedupesTrimsAndCaps() {
        var recent = RecentSearches()
        recent.record("  ")
        #expect(recent.queries.isEmpty)
        recent.record("Limit")
        recent.record("integral")
        recent.record("limit")   // case-insensitive duplicate moves to the front
        #expect(recent.queries == ["limit", "integral"])
        for i in 0..<10 { recent.record("q\(i)") }
        #expect(recent.queries.count == RecentSearches.limit)
        #expect(recent.queries.first == "q9")
        recent.remove("Q8")
        #expect(!recent.queries.contains("q8"))
        recent.clear()
        #expect(recent.queries.isEmpty)
    }

    @Test func recentSearchesCodable() throws {
        var recent = RecentSearches()
        recent.record("limit")
        let decoded = try JSONDecoder().decode(RecentSearches.self, from: JSONEncoder().encode(recent))
        #expect(decoded == recent)
    }
}

@Test func theLibrarySearchPausesBehindAnOpenNotebook() {
    func run(_ revision: Int, open: Bool, query: String = "osmosis") -> LibrarySearchRun {
        LibrarySearchRun(query: query, notebookID: nil, state: "\(revision)", editorOpen: open)
    }
    #expect(run(1, open: true) == .paused)
    #expect(run(1, open: true) == run(2, open: true), "the index changing behind the notebook runs nothing")
    #expect(run(1, open: false) != run(2, open: false))
    #expect(run(1, open: false, query: "cell") != run(1, open: false))
    #expect(run(1, open: true) != run(1, open: false), "going back always refreshes the list")
}

@MainActor
@Test func hitsTheLibraryNoLongerHasAreDropped() throws {
    let root = testTempURL("SearchHitPages")
    defer { try? FileManager.default.removeItem(at: root) }
    let library = LibraryStore(rootURL: root)
    try library.load()
    let id = try library.createNotebook(title: "Biology", coverColor: .inkBlue).id
    let document = try library.openNotebook(id)
    try document.addPage()
    try document.save()
    let (first, second) = (document.notebook.pages[0].id, document.notebook.pages[1].id)
    try library.setBookmark(notebookID: id, pageID: second, "Osmosis")
    let gone = UUID()

    let pages = SearchHitPages(rootURL: root, notebooks: [id, gone])
    #expect(pages.numbers == [first: 1, second: 2])
    let kept = [SearchHit(notebookID: id, pageID: nil, source: .title), SearchHit(notebookID: id, pageID: first, source: .typed),
                SearchHit(notebookID: id, pageID: second, source: .bookmark)]
    let stale = [SearchHit(notebookID: gone, pageID: nil, source: .title), SearchHit(notebookID: id, pageID: UUID(), source: .typed),
                 SearchHit(notebookID: id, pageID: first, source: .bookmark)]
    #expect(pages.confirmed(kept + stale, live: [id]) == kept)
    #expect(pages.confirmed(kept, live: []).isEmpty, "a notebook moved to Recently Deleted")
}
