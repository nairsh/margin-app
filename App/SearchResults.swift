import MarginCore
import SwiftUI

/// Marks a hit found through a similar word: handwriting or PDF text that OCR probably misread (ADR-026).
struct SimilarMatchLabel: View {
    var body: some View {
        Text("Similar match").mText(.caption).foregroundStyle(DS.token.textSecondary)
            .accessibilityIdentifier("similarMatchLabel")
    }
}

/// The matches the Mac's search sidebar steps through. (The find bar has its own rules:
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
