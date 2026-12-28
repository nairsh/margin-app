import MarginCore
import SwiftUI

/// The library's search: what is asked, where, and what was found. Shown as the R4 page (`LibrarySearchPage`).
@MainActor @Observable final class LibrarySearch {
    var query = ""
    /// The R4 page is showing.
    private(set) var active = false
    var scope = LibrarySearchScope.everywhere
    /// Only this kind of match; nil for all.
    var source: SearchSource?
    /// The folder and the document that were open when search started: the scopes it offers beside Everywhere.
    private(set) var startFolder: UUID?
    private(set) var startNotebook: UUID?

    /// The document a result opened. Home from there comes back to the results.
    var openedNotebook: UUID?
    /// The documents that show all their matches.
    var expanded: Set<UUID> = []

    private(set) var hits: [SearchHit] = []
    /// The search stopped at its limit: there may be more matches than `hits`.
    private(set) var hasMore = false
    private var pages = SearchHitPages()
    private(set) var failed = false
    /// What `hits` answers. While it isn't the search in the field, an empty list means "not yet", not "no results".
    private var answeredQuery: String?
    private var answeredScope: UUID?
    var answered: Bool { answeredQuery == query && answeredScope == notebookID }

    var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var notebookID: UUID? { if case .document(let id) = scope { id } else { nil } }

    /// `folder`: the folder page search starts from, which it is then limited to. `documentFolder`: the open
    /// document's folder, offered as a scope.
    func start(folder: UUID?, notebook: UUID?, documentFolder: UUID?) {
        startNotebook = notebook
        startFolder = folder ?? documentFolder
        scope = folder.map(LibrarySearchScope.folder) ?? .everywhere
        active = true
    }

    func close() {
        active = false
        query = ""
        source = nil
        openedNotebook = nil
        expanded = []
    }

    func pageNumber(of hit: SearchHit) -> Int? { hit.pageID.flatMap(pageNumber(ofPage:)) }
    func pageNumber(ofPage id: UUID) -> Int? { pages.numbers[id] }

    /// The bookmark was just removed: the index catches up after its usual delay, the row goes now.
    func dropBookmarkHit(notebookID: UUID, pageID: UUID) {
        hits.removeAll { $0.source == .bookmark && $0.notebookID == notebookID && $0.pageID == pageID }
    }

    /// Changes whenever the results have to be looked up again.
    func run(state: String, editorOpen: Bool) -> LibrarySearchRun {
        LibrarySearchRun(query: query, notebookID: notebookID, state: state, editorOpen: editorOpen)
    }

    /// Looks up the results, after a short pause in typing.
    func update(in shared: SharedLibrary) async {
        let query = query, notebookID = notebookID
        do {
            try await Task.sleep(for: .milliseconds(150))
            let found = try await shared.search.search(query, notebookID: notebookID)
            let live = Set(shared.library.notebooks.map(\.id))
            let root = shared.library.rootURL
            let reading = Task.detached(priority: .userInitiated) {
                SearchHitPages(rootURL: root, notebooks: Set(found.map(\.notebookID)))
            }
            // The next letter was typed: these files needn't be read to the end.
            let pages = await withTaskCancellationHandler { await reading.value } onCancel: { reading.cancel() }
            try Task.checkCancellation()
            self.pages = pages
            hits = pages.confirmed(found, live: live)
            hasMore = found.count >= SearchWorker.searchLimit
            finish(query, notebookID, failed: false)
        } catch is CancellationError {} catch {
            if !Task.isCancelled { finish(query, notebookID, failed: true) }
        }
    }

    private func finish(_ query: String, _ notebookID: UUID?, failed: Bool) {
        if answeredQuery != query { expanded = [] }
        answeredQuery = query
        answeredScope = notebookID
        self.failed = failed
    }
}
