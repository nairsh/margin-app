import MarginCore
import SwiftUI

/// V3.5 library search (Figma R4 `136:29573`). The field lives in the sidebar (it replaces the sidebar's search
/// button while search is open); the main area shows "Results for “…”", the count line, the scope segments and the
/// match-type chips, then the Documents and Inside documents sections. With an empty query it lists recent searches
/// and recently opened documents. Grouping, counts, highlights and recents come from MarginCore `SearchPresentation`.
extension LibraryView {
    var recentSearches: RecentSearches {
        (try? JSONDecoder().decode(RecentSearches.self, from: recentSearchesData)) ?? RecentSearches()
    }

    func updateRecentSearches(_ change: (inout RecentSearches) -> Void) {
        var recents = recentSearches
        change(&recents)
        if let data = try? JSONEncoder().encode(recents) { recentSearchesData = data }
    }

    /// Opens a hit at its page and remembers the query.
    func openSearchHit(_ hit: SearchHit) {
        updateRecentSearches { $0.record(search.query) }
        search.openedNotebook = hit.notebookID
        let editor = session.openFromLibrary(hit)
        #if os(iOS)
        // A title or a bookmark has no words on the page to step through.
        if hit.source != .title, hit.source != .bookmark { editor?.openFind(search.trimmedQuery, at: hit) }
        #endif
    }

    /// From a document back to the library, at the page it was on: the folder, the tag, or the results the document was
    /// opened from (UX-045). Home itself is in the sidebar.
    func leaveDocument() {
        if !returnsToResults { search.close() }
        compactSidebarShown = false
        showLibrary()
    }
    private var returnsToResults: Bool { search.active && session.split == nil && session.activeID != nil && search.openedNotebook == session.activeID }
    /// Where `leaveDocument` goes.
    var leavesTo: String { returnsToResults ? "Search Results" : page.title(in: session.library) }

    /// Sidebar field (R4) or, when the sidebar is away, the same field at the top of the page.
    var librarySearchField: some View {
        MSearchField(text: $search.query, prompt: "Search", identifier: "librarySearchField", autofocus: true) {
            updateRecentSearches { $0.record(search.query) }
        }
        .accessibilityLabel("Search all notes")
    }

    // B5 uses a thin blue bar with a visible percentage for background progress.
    @ViewBuilder var indexingStatus: some View {
        let index = session.shared.search
        // Only while searching: that is when results may be missing.
        if search.active || !search.trimmedQuery.isEmpty, let progress = index.progress, progress.total > 0 {
            let fraction = min(1, Double(progress.done) / Double(progress.total))
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Getting your notes ready to search…")
                    Spacer()
                    Text(fraction.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                }
                .mText(.caption).foregroundStyle(DS.token.textSecondary)
                LibraryProgressBar(fraction: fraction, height: 4)
                    .accessibilityHidden(true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("indexingProgress")
        }
        if index.errorMessage != nil {
            Label("Search can’t find all your notes right now. Your notes are safe.", systemImage: "exclamationmark.circle")
                .mText(.callout).foregroundStyle(DS.token.textSecondary)
                .accessibilityIdentifier("indexingError")
        } else if search.failed {
            Label("Search isn’t working right now. Try again in a moment.", systemImage: "exclamationmark.circle")
                .mText(.callout).foregroundStyle(DS.token.textSecondary)
        }
    }

    /// The sidebar isn't there, or only as a drawer over the page.
    var searchFieldOnPage: Bool { sidebarHidden || workspaceSize == .compact }

    @ViewBuilder var searchPage: some View {
        let trimmed = search.trimmedQuery
        if searchFieldOnPage {
            HStack(spacing: 8) {
                librarySearchField.frame(maxWidth: 420)
                Button("Done") { search.close() }.buttonStyle(.mSecondary).accessibilityIdentifier("searchCancelButton")
            }
        }
        if trimmed.isEmpty {
            searchRestingState
        } else {
            let found = SearchGrouping.group(search.hits, summaries: session.library.notebooks, scope: search.scope, source: search.source)
            // Nothing to show yet, but the search hasn't answered: no "No results" that the results then replace.
            let waiting = !search.answered && found.documents.isEmpty && found.matches.isEmpty
            VStack(alignment: .leading, spacing: 4) {
                Text("Results for “\(trimmed)”").mText(.titleMedium).foregroundStyle(DS.token.textPrimary)
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("searchResultsTitle")
                // Empty without a hit: the page below says so.
                Text(waiting ? " " : SearchGrouping.countText(documents: found.documents.count, matches: found.matches.count, more: search.hasMore))
                    .mText(.footnote).foregroundStyle(DS.token.textSecondary)
            }
            searchFilters
            if !waiting && found.documents.isEmpty && found.matches.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 28)).foregroundStyle(DS.token.textTertiary)
                        .accessibilityHidden(true)
                    Text(noResultsTitle)
                        .mText(.headlineSmall).foregroundStyle(DS.token.textPrimary).accessibilityAddTraits(.isHeader)
                    Text(noResultsAdvice).mText(.footnote).foregroundStyle(DS.token.textSecondary)
                }
                .frame(maxWidth: .infinity).padding(.top, 48)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("searchNoResults")
            }
            if !found.documents.isEmpty {
                MSectionTitle(title: "Documents")
                searchCard(found.documents) { searchDocumentRow($0) }
            }
            if !found.matches.isEmpty {
                MSectionTitle(title: "Inside documents")
                let documents = SearchGrouping.byDocument(found.matches, page: search.pageNumber(ofPage:))
                ForEach(documents.exact, id: \.notebookID) { documentMatches($0, similar: false) }
                if !documents.similar.isEmpty {
                    MSectionTitle(title: "Similar words")
                    ForEach(documents.similar, id: \.notebookID) { documentMatches($0, similar: true) }
                }
            }
        }
    }

    /// One document's matches: its name and how many, the first ones, and a button for the rest.
    private func documentMatches(_ document: SearchGrouping.DocumentMatches, similar: Bool) -> some View {
        let count = document.hits.count, limit = 3
        let all = count <= limit + 1 || search.expanded.contains(document.notebookID)
        return VStack(alignment: .leading, spacing: 8) {
            Text("\(session.library.summary(document.notebookID)?.title ?? "Notebook") · \(SearchGrouping.matchText(count, more: search.hasMore))")
                .mText(.bodyMedium).foregroundStyle(DS.token.textPrimary).lineLimit(1)
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier(similar ? "similarDocument" : "searchDocument")
            searchCard(all ? document.hits : Array(document.hits.prefix(limit))) { searchMatchRow($0) }
            if !all {
                Button(search.hasMore ? "Show \(count)" : "Show all \(count)") { search.expanded.insert(document.notebookID) }
                    .buttonStyle(.mPlain).accessibilityIdentifier("searchShowAll")
            }
        }
    }

    var noResultsTitle: String {
        if search.query.count > 1024 { return "Use a shorter search (up to 1,024 characters)." }
        return readsNotes ? "No results yet for “\(search.trimmedQuery)”" : "No results for “\(search.trimmedQuery)”"
    }
    private var noResultsAdvice: String {
        if readsNotes { return "Margin is still reading your notes. Results show up here as it finds them." }
        return search.scope == .everywhere && search.source == nil ? "Check the spelling, or try another word." : "Try another word, or search Everywhere with All."
    }
    /// Pages are still being read, so the word may be on one of them (`indexingStatus` shows how far it is).
    private var readsNotes: Bool { (session.shared.search.progress?.total ?? 0) > 0 }

    /// R4 filters: scope segments (Everywhere / the folder search started from) and match-type chips.
    @ViewBuilder var searchFilters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                if searchSegments.count > 1 {
                    MSegmented(items: searchSegments, selection: $search.scope)
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("Search scope")
                        .accessibilityIdentifier("searchScope")
                }
                HStack(spacing: 6) {
                    MChip(title: "All", selected: search.source == nil) { search.source = nil }
                    MChip(title: "Handwriting", selected: search.source == .handwriting) { toggleSource(.handwriting) }
                    MChip(title: "Typed", selected: search.source == .typed) { toggleSource(.typed) }
                    MChip(title: "PDF text", selected: search.source == .pdf) { toggleSource(.pdf) }
                    MChip(title: "Titles", selected: search.source == .title) { toggleSource(.title) }
                }
            }
            .padding(.vertical, 2)
        }
    }

    /// Everywhere, and the folder and the document that were open when search started.
    private var searchSegments: [MSegmented<LibrarySearchScope>.Item] {
        var items: [MSegmented<LibrarySearchScope>.Item] = [.init(id: .everywhere, title: "Everywhere")]
        if let id = search.startFolder, let folder = session.library.folder(for: id) {
            items.append(.init(id: .folder(id), title: folder.name))
        }
        if let id = search.startNotebook {
            items.append(.init(id: .document(id), title: "This document"))
        }
        return items
    }

    private func toggleSource(_ source: SearchSource) { search.source = search.source == source ? nil : source }

    @ViewBuilder var searchRestingState: some View {
        let recents = recentSearches.queries
        if !recents.isEmpty {
            HStack {
                MSectionTitle(title: "Recent searches")
                Spacer()
                Button("Clear") { updateRecentSearches { $0.clear() } }.buttonStyle(.mPlain).accessibilityIdentifier("clearRecentSearches")
            }
            VStack(spacing: 0) {
                ForEach(Array(recents.enumerated()), id: \.offset) { index, recent in
                    if index > 0 { Divider().overlay(DS.token.borderSeparator) }
                    Button { search.query = recent } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "clock.arrow.circlepath").foregroundStyle(DS.token.textSecondary).accessibilityHidden(true)
                            Text(recent).mText(.body).foregroundStyle(DS.token.textPrimary).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14).frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(MPressStyle())
                    .accessibilityLabel("Recent search, \(recent)").accessibilityIdentifier("recentSearch")
                }
            }
            .wsCard(fill: DS.token.surfaceRaised)
        }
        let recent = session.library.notebooks.sorted(by: QuickOpen.recentFirst).prefix(8)
        if !recent.isEmpty {
            MSectionTitle(title: "Recently opened")
            documentList(Array(recent))
        }
        if recents.isEmpty && recent.isEmpty {
            WSEmpty(symbol: "magnifyingglass", title: "Search all your notes", message: "Handwriting, typed text, PDF text and titles.")
        }
    }

    func searchCard(_ hits: [SearchHit], @ViewBuilder row: @escaping (SearchHit) -> some View) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(hits.enumerated()), id: \.offset) { index, hit in
                if index > 0 { Divider().overlay(DS.token.borderSeparator) }
                row(hit)
            }
        }
        .wsCard(fill: DS.token.surfaceRaised)
    }

    /// "University › Semester 1 › Mathematik" for a notebook's first folder.
    func searchFolderPath(_ summary: NotebookSummary?) -> String {
        let folder = session.library.primaryFolder(in: summary?.folderIDs ?? [])
        return session.library.folderPathText(to: folder?.id) ?? "Library"
    }

    func searchDocumentRow(_ hit: SearchHit) -> some View {
        let summary = session.library.summary(hit.notebookID)
        let title = summary?.title ?? "Notebook"
        let page = search.pageNumber(of: hit)
        let isBookmark = hit.source == .bookmark
        let bookmark = String(hit.snippet.characters)
        var line = MatchHighlight.attributed(title, query: search.query)
        if isBookmark { line += AttributedString(" · “") + MatchHighlight.attributed(bookmark, query: search.query) + AttributedString("”") }
        let path = searchFolderPath(summary) + (isBookmark ? " · page \(page ?? 1)" : "")
        return Button { openSearchHit(hit) } label: {
            HStack(spacing: 12) {
                MDocIcon(pdf: summary?.hasPDF ?? false, size: 22).foregroundStyle(DS.token.textSecondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(line).mText(.body).foregroundStyle(DS.token.textPrimary).lineLimit(1)
                    Text(path).mText(.caption).foregroundStyle(DS.token.textSecondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(RecencyLabel.short(summary?.modifiedAt ?? .now)).mText(.caption).foregroundStyle(DS.token.textSecondary)
            }
            .padding(.horizontal, 14).frame(minHeight: 62).contentShape(Rectangle())
        }
        .buttonStyle(MPressStyle())
        .contextMenu { searchHitMenu(hit) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isBookmark ? "\(title), Bookmark \(bookmark), Page \(page ?? 1)" : "\(title), document")
        .accessibilityHint(path)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("librarySearchResult")
    }

    func searchMatchRow(_ hit: SearchHit) -> some View {
        let summary = session.library.summary(hit.notebookID)
        let title = summary?.title ?? "Notebook"
        let page = search.pageNumber(of: hit)
        var snippet = hit.snippet
        for run in snippet.runs where run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true {
            snippet[run.range].foregroundColor = DS.token.textPrimary
        }
        let kind = switch hit.source { case .handwriting: "Handwriting"; case .pdf: "PDF text"; default: "Typed" }
        return Button { openSearchHit(hit) } label: {
            HStack(alignment: .center, spacing: 14) {
                if let summary { SearchPagePicture(hit: hit, notebook: summary, rootURL: session.library.rootURL) }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(page.map { "Page \($0)" } ?? title).mText(.bodyMedium).foregroundStyle(DS.token.textPrimary).lineLimit(1)
                        Text(kind).mText(.caption).foregroundStyle(DS.token.textSecondary)
                            .padding(.horizontal, 6).padding(.vertical, 1).background(DS.token.controlActive, in: RoundedRectangle(cornerRadius: 4))
                        if hit.isSimilar { SimilarMatchLabel() }
                    }
                    Text(snippet).mText(.callout).foregroundStyle(DS.token.textSecondary).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 10).contentShape(Rectangle())
        }
        .buttonStyle(MPressStyle())
        .contextMenu { searchHitMenu(hit) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title)\(page.map { ", Page \($0)" } ?? ""), \(kind)\(hit.isSimilar ? ", similar match" : ""): \(String(hit.snippet.characters))")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("librarySearchResult")
    }
}

/// The page a match is on, small, with the match marked. A page icon until it is drawn, or when it can't be.
private struct SearchPagePicture: View {
    let hit: SearchHit
    let notebook: NotebookSummary
    let rootURL: URL
    @State private var picture: RenderedThumbnail?

    var body: some View {
        let box = CGSize(width: 54, height: 70), shape = RoundedRectangle(cornerRadius: DS.radius.row / 2)
        ZStack {
            if let picture, let image = picture.image, picture.pageSize.width > 0, picture.pageSize.height > 0 {
                let scale = min(box.width / picture.pageSize.width, box.height / picture.pageSize.height)
                Image(decorative: image, scale: 1).resizable()
                    .frame(width: picture.pageSize.width * scale, height: picture.pageSize.height * scale)
                    .overlay(alignment: .topLeading) {
                        if let match = hit.matchRects.first {
                            // At least big enough to see: a word is a few points wide here.
                            let width = max(match.width * scale + 4, 12), height = max(match.height * scale + 2, 6)
                            Rectangle().fill(DS.token.accentBlue.opacity(0.3))
                                .border(DS.token.accentBlue)
                                .frame(width: width, height: height)
                                .offset(x: match.midX * scale - width / 2, y: match.midY * scale - height / 2)
                        }
                    }
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(DS.token.borderSubtle))
            } else {
                Image(systemName: "doc.text").foregroundStyle(DS.token.textTertiary)
            }
        }
        .frame(width: box.width, height: box.height)
        .accessibilityHidden(true)
        .task(id: "\(hit.pageID?.uuidString ?? "")-\(notebook.modifiedAt.timeIntervalSinceReferenceDate)") {
            guard let pageID = hit.pageID else { return }
            let drawn = try? await ThumbnailCache.shared.image(rootURL: rootURL, notebook: notebook, pageID: pageID)
            if !Task.isCancelled { picture = drawn }
        }
    }
}
