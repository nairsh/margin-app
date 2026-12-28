import Foundation

// Presentation logic for the V3.5 library search (Figma R4 `136:29573`): scoping, grouping into the Documents and
// Inside documents sections, the header's count line, match highlighting in titles and the recent-searches list.
// Pure value work, so `swift test` covers it without a simulator.

/// Where the library search looks (Figma R4's scope segments). "This document" exists only while a document is
/// open (design plan §10).
public enum LibrarySearchScope: Hashable, Sendable {
    case everywhere
    case folder(UUID)
    /// Search only inside this notebook (the open document).
    case document(UUID)
}

/// What the library search has to run. The library stays alive behind an open notebook with its query, where every
/// change of the index would run a search nobody sees, and a search makes waiting pages be read at once
/// (`SearchWorker.inkSpacing`). `paused` then stands for every query and index state, so going back to the library is
/// always a change, and the list is brought up to date.
public enum LibrarySearchRun: Hashable, Sendable {
    case paused
    case search(query: String, notebookID: UUID?, state: String)

    public init(query: String, notebookID: UUID?, state: String, editorOpen: Bool) {
        self = editorOpen ? .paused : .search(query: query, notebookID: notebookID, state: state)
    }
}

/// How the R4 page splits and filters raw index hits.
public enum SearchGrouping {

    /// The two R4 sections: document hits (titles and bookmarks) and matches inside documents, after the scope
    /// and match-type chips filter `hits`. `summaries` resolves folder membership for the folder scope.
    public static func group(_ hits: [SearchHit], summaries: [NotebookSummary], scope: LibrarySearchScope,
                             source: SearchSource?) -> (documents: [SearchHit], matches: [SearchHit]) {
        let folders = Dictionary(summaries.map { ($0.id, $0.folderIDs) }, uniquingKeysWith: { a, _ in a })
        let scoped = hits.filter { hit in
            switch scope {
            case .everywhere: break
            case .folder(let id): guard folders[hit.notebookID]?.contains(id) == true else { return false }
            case .document(let id): guard hit.notebookID == id else { return false }
            }
            guard let source else { return true }
            // The "Titles" chip covers notebook titles and page bookmarks (both are word rows with no page boxes).
            return source == .title ? (hit.source == .title || hit.source == .bookmark) : hit.source == source
        }
        return (scoped.filter { $0.source == .title || $0.source == .bookmark },
                scoped.filter { $0.source != .title && $0.source != .bookmark })
    }

    /// The matches inside one document, in page order.
    public struct DocumentMatches: Equatable, Sendable {
        public let notebookID: UUID
        public let hits: [SearchHit]
    }

    /// `matches` by document, the one with the best match first. Similar words come apart from the exact matches, so a
    /// guess never sits between them. `page`: a page's number.
    public static func byDocument(_ matches: [SearchHit], page: (UUID) -> Int?) -> (exact: [DocumentMatches], similar: [DocumentMatches]) {
        func grouped(_ hits: [SearchHit]) -> [DocumentMatches] {
            var order: [UUID] = [], found: [UUID: [SearchHit]] = [:]
            for hit in hits {
                if found[hit.notebookID] == nil { order.append(hit.notebookID) }
                found[hit.notebookID, default: []].append(hit)
            }
            return order.map { id in
                let numbered = (found[id] ?? []).enumerated().map { (rank: $0.offset, page: $0.element.pageID.flatMap(page) ?? 0, hit: $0.element) }
                return DocumentMatches(notebookID: id, hits: numbered.sorted { ($0.page, $0.rank) < ($1.page, $1.rank) }.map(\.hit))
            }
        }
        return (grouped(matches.filter { !$0.isSimilar }), grouped(matches.filter(\.isSimilar)))
    }

    /// The R4 header line: "2 documents · 4 matches inside documents".
    /// `more`: the search stopped at its limit, so there may be more matches than these ("100+ matches").
    public static func countText(documents: Int, matches: Int, more: Bool = false) -> String {
        let docs = documents == 1 ? "1 document" : "\(documents) documents"
        let inside = matchText(matches, more: more) + " inside documents"
        return [documents > 0 ? docs : nil, matches > 0 ? inside : nil].compactMap(\.self).joined(separator: " · ")
    }

    public static func matchText(_ count: Int, more: Bool) -> String {
        more ? "\(count)+ matches" : count == 1 ? "1 match" : "\(count) matches"
    }
}

/// The match runs a title or snippet shows in bold (Figma R4: "Analysis — **Limit**s" for the query "limit").
public enum MatchHighlight {

    /// Ranges of `text` a query highlights: every word of the query matches the start of a word in `text`
    /// (prefix, like the FTS5 query), case and accents ignored. Ranges are in `text`'s own coordinates.
    public static func ranges(in text: String, query: String) -> [Range<String.Index>] {
        let needles = query.folded.words
        return text.words.compactMap { word in
            let foldedWord = String(word).folded
            guard let needle = needles.first(where: { foldedWord.hasPrefix($0) }) else { return nil }
            // Highlight only as many letters as the query word has ("Limit" in "Limits"), as in Figma.
            let end = text.index(word.startIndex, offsetBy: needle.count, limitedBy: word.endIndex) ?? word.endIndex
            return word.startIndex..<end
        }
    }

    /// `text` with the matched runs in bold, ready for a SwiftUI `Text`.
    public static func attributed(_ text: String, query: String) -> AttributedString {
        var result = AttributedString(text)
        for range in ranges(in: text, query: query) {
            if let lower = AttributedString.Index(range.lowerBound, within: result),
               let upper = AttributedString.Index(range.upperBound, within: result) {
                result[lower..<upper].inlinePresentationIntent = .stronglyEmphasized
            }
        }
        return result
    }
}

/// The queries the user ran lately, newest first (design plan §10: recent searches). Stored by the app
/// (UserDefaults as JSON); this is the model and its rules.
public struct RecentSearches: Codable, Equatable, Sendable {
    public static let limit = 8
    public private(set) var queries: [String] = []

    public init() {}

    /// Remembers a query: trimmed, case-insensitively unique, most recent first, at most `limit` entries.
    public mutating func record(_ query: String) {
        let trimmed = query.trimmed
        guard !trimmed.isEmpty else { return }
        remove(trimmed)
        queries = Array(([trimmed] + queries).prefix(Self.limit))
    }

    public mutating func remove(_ query: String) {
        queries.removeAll { $0.folded == query.folded }
    }

    public mutating func clear() { queries.removeAll() }
}
