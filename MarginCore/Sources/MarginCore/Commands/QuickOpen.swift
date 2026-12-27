import Foundation

/// The ⌘K palette's document rows (Figma M9 `140:16515`). Order follows design plan §10: an exact title first,
/// then recently opened matches, then other title matches; content matches and actions come after (the caller
/// appends `CommandPalette.rank` output for the Actions section). An empty query lists recent documents.
public enum QuickOpen {

    /// How close a document's title is to the query. Lower tier lists earlier.
    enum Tier: Int, Comparable {
        case exact = 0, prefix, wordStart, contains
        static func < (a: Tier, b: Tier) -> Bool { a.rawValue < b.rawValue }
    }

    /// Documents matching `query`, best first. Trashed notebooks are left out. With a blank query the most
    /// recently opened documents come back (the palette's resting state).
    public static func rankDocuments(_ query: String, in notebooks: [NotebookSummary]) -> [NotebookSummary] {
        let live = notebooks.filter { $0.deletedAt == nil }
        let needle = CommandPalette.normalize(query)
        guard !needle.isEmpty else { return live.sorted(by: recentFirst) }
        return live
            .compactMap { summary in tier(of: summary.title, needle: needle).map { (summary, $0) } }
            .sorted { a, b in
                if a.1 != b.1 { return a.1 < b.1 }
                let order = recentFirst(a.0, b.0)
                return order || (!recentFirst(b.0, a.0) && a.0.title.localizedStandardCompare(b.0.title) == .orderedAscending)
            }
            .map(\.0)
    }

    /// The tier of one title against the normalized query, nil when it doesn't match. Mirrors
    /// `CommandPalette.score`: exact → prefix → every query word starts a title word → the query sits inside
    /// the title.
    static func tier(of title: String, needle: String) -> Tier? {
        let normalized = CommandPalette.normalize(title)
        if normalized == needle { return .exact }
        if normalized.hasPrefix(needle) { return .prefix }
        let titleWords = normalized.words
        if needle.words.allSatisfy({ q in titleWords.contains { $0.hasPrefix(q) } }) { return .wordStart }
        if normalized.contains(needle) { return .contains }
        return nil
    }

    /// Last opened first; never opened falls back to last modified.
    public static func recentFirst(_ a: NotebookSummary, _ b: NotebookSummary) -> Bool {
        (a.lastOpenedAt ?? a.modifiedAt) > (b.lastOpenedAt ?? b.modifiedAt)
    }
}
