import Foundation

/// Ranks commands for the ⌘K palette's action rows. The palette puts documents first (exact title → recent → other
/// titles → content matches) and actions last (design plan §10); this orders the actions among themselves.
public enum CommandPalette {
    /// Commands that match `query`, best first. `available` is the set the current context can run; others are
    /// left out. An empty query matches nothing (the palette shows recents instead).
    public static func rank(_ query: String, in catalog: CommandCatalog, available: Set<CommandID>? = nil) -> [CommandSpec] {
        let needle = normalize(query)
        guard !needle.isEmpty else { return [] }
        // In steps: the compiler gives up on this as one expression.
        var found: [(spec: CommandSpec, score: Int)] = []
        for spec in catalog.specs where spec.inPalette && (available?.contains(spec.id) ?? true) {
            if let score = score(needle, spec) { found.append((spec, score)) }
        }
        found.sort { a, b in a.score != b.score ? a.score > b.score : a.spec.title.count < b.spec.title.count }
        return found.map(\.spec)
    }

    /// Exact title 1000 · title prefix 800 · every query word starts a title word 600 · keyword 400 · initials or
    /// in-order letters 200 · otherwise no match.
    static func score(_ needle: String, _ spec: CommandSpec) -> Int? {
        let titles = [spec.title, spec.activeTitle, spec.shortTitle].compactMap { $0 }.map(normalize)
        if titles.contains(needle) { return 1000 }
        if titles.contains(where: { $0.hasPrefix(needle) }) { return 800 }
        let queryWords = needle.words
        if titles.contains(where: { title in
            let titleWords = title.words
            return queryWords.allSatisfy { q in titleWords.contains { $0.hasPrefix(q) } }
        }) { return 600 }
        let keywords = spec.keywords.map(normalize)
        if queryWords.allSatisfy({ q in keywords.contains { $0.hasPrefix(q) } || titles[0].words.contains { $0.hasPrefix(q) } }),
           keywords.contains(where: { k in queryWords.contains { k.hasPrefix($0) } }) { return 400 }
        if needle.count >= 2, titles.contains(where: { isSubsequence(needle.filter { $0 != " " }, of: $0) }) { return 200 }
        return nil
    }

    /// Lowercased, accents folded, the trailing "…" and surrounding spaces dropped.
    static func normalize(_ text: String) -> String {
        text.folded.replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").trimmed
    }

    /// Letters of `needle` appear in `text` in order, and the first one starts a word ("mtrd" → "move to recently
    /// deleted", "dup" → "duplicate"), so random letters deep inside words don't match.
    private static func isSubsequence(_ needle: String, of text: String) -> Bool {
        guard let first = needle.first, text.words.contains(where: { $0.first == first }) else { return false }
        var remaining = needle[...]
        for character in text where character == remaining.first {
            remaining = remaining.dropFirst()
            if remaining.isEmpty { return true }
        }
        return false
    }
}
