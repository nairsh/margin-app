import MarginCore
import SwiftUI

struct SearchResultRow: View {
    let hit: SearchHit
    let summary: NotebookSummary?
    let pageNumber: Int?
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(summary?.title ?? "Notebook").mText(.headline)
            if let pageNumber { Text("Page \(pageNumber)").mText(.caption).foregroundStyle(DS.token.textSecondary) }
            if hit.source == .bookmark {
                // The snippet is the bookmark's title, so say where it came from.
                Label { Text("Bookmark").foregroundStyle(DS.token.textSecondary) } icon: { Image(systemName: "bookmark.fill").foregroundStyle(.red) }
                    .mText(.caption)
            }
            Text(hit.snippet).lineLimit(3).mText(.callout)
            if hit.isSimilar { SimilarMatchLabel() }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6).contentShape(Rectangle())
    }
}

/// Marks a hit found through a similar word: handwriting or PDF text that OCR probably misread (ADR-026).
struct SimilarMatchLabel: View {
    var body: some View {
        Text("Similar match").mText(.caption).foregroundStyle(DS.token.textSecondary)
            .accessibilityIdentifier("similarMatchLabel")
    }
}

/// The matches the compact search bar and the Mac's search sidebar step through. (The find bar has its own rules:
/// `DocumentFind`.)
@MainActor @Observable
final class NotebookMatches {
    private(set) var hits: [SearchHit] = []
    private(set) var selected = 0
    private(set) var error: String?
    var countText: String { hits.isEmpty ? "0 results" : "\(selected + 1) of \(hits.count)" }

    /// Searches after a short pause in typing: one hit per match rectangle, in reading order. True when the matches
    /// changed. Progress from unrelated pages must not reset next/previous or pull the user back to the first match
    /// while they are scrolling.
    func search(in editor: EditorState, session: AppSession) async -> Bool {
        do {
            try await Task.sleep(for: .milliseconds(150))
            let results = try await session.shared.search.search(editor.find.query, notebookID: editor.document.notebook.id)
            try Task.checkCancellation()
            let matches = results.filter { $0.pageID == nil || editor.pageIndex(of: $0.pageID) != nil }.flatMap { hit in
                if hit.matchRects.isEmpty { return [hit] }
                return hit.matchRects.sorted { $0.minY == $1.minY ? $0.minX < $1.minX : $0.minY < $1.minY }.map { rect in
                    var occurrence = hit
                    occurrence.matchRects = [rect]
                    return occurrence
                }
            }
            error = nil
            guard matches != hits else { return false }
            let place = editor.find.place(among: matches, previous: hits.indices.contains(selected) ? hits[selected] : nil,
                                          pageOrder: editor.document.notebook.pages.map(\.id))
            hits = matches
            selected = place ?? 0
            if place != nil { editor.showSearchHit(hits[selected], scrolls: editor.find.scrollsToCurrent) } else { editor.searchHit = nil }
            return true
        } catch is CancellationError {} catch { self.error = "Search isn't working right now. Try again." }
        return false
    }

    func select(_ index: Int, in editor: EditorState) {
        guard hits.indices.contains(index) else { return }
        selected = index
        editor.showSearchHit(hits[index])
    }
    /// The next or previous match, round the ends.
    func move(_ delta: Int, in editor: EditorState) {
        guard !hits.isEmpty else { return }
        select((selected + delta + hits.count) % hits.count, in: editor)
    }
    /// Moving between matches only scrolls the page, so VoiceOver says where you are.
    func announcement(in editor: EditorState) -> String {
        guard hits.indices.contains(selected) else { return "No results" }
        let page = editor.pageIndex(of: hits[selected].pageID).map { ", page \($0 + 1)" } ?? ""
        return "Match \(selected + 1) of \(hits.count)\(page)"
    }
}

struct NotebookSearch: View {
    @Bindable var editor: EditorState
    let session: AppSession
    @State private var matches = NotebookMatches()
    @FocusState private var focused: Bool
    let dismiss: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                TextField("Search this notebook", text: $editor.find.query).textFieldStyle(.roundedBorder)
                    .focused($focused).accessibilityIdentifier("notebookSearchField")
                if isSimilar { SimilarMatchLabel() }
                Text(matches.countText).mText(.caption).monospacedDigit()
                Button { move(-1) } label: { Image(systemName: "chevron.up").tapTarget() }.disabled(matches.hits.isEmpty).accessibilityLabel("Previous match")
                Button { move(1) } label: { Image(systemName: "chevron.down").tapTarget() }.disabled(matches.hits.isEmpty).accessibilityLabel("Next match")
                Button { editor.searchHit = nil; dismiss() } label: { Image(systemName: "xmark").tapTarget() }.accessibilityLabel("Close search")
            }
            if let error = matches.error { Text(error).mText(.caption).foregroundStyle(DS.token.accentRed) }
            if editor.find.query.count > 1024 { Text("Use a shorter search (up to 1,024 characters).").mText(.caption) }
        }.padding(10).background(.bar)
            .onAppear { focused = editor.findTakesFocus }
            // ⌘F again while open: take focus back.
            .onChange(of: editor.findFocusRequest) { _, _ in focused = true }
            // Its highlight goes with it (resize to the find bar, tab switch, close).
            .onDisappear { editor.clearFindMatches() }
            .task(id: "\(editor.find.query)-\(session.shared.searchState)") {
                if await matches.search(in: editor, session: session), !editor.find.query.isEmpty { announceMatch() }
            }
    }
    private var isSimilar: Bool { matches.hits.indices.contains(matches.selected) && matches.hits[matches.selected].isSimilar }
    private func move(_ delta: Int) {
        guard !matches.hits.isEmpty else { return }
        matches.move(delta, in: editor)
        announceMatch()
    }
    private func announceMatch() {
        AccessibilityNotification.Announcement(matches.announcement(in: editor) + (isSimilar ? ", similar match" : "")).post()
    }
}
