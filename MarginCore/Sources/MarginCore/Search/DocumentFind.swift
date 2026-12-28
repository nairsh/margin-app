import CoreGraphics
import Foundation

// The in-document find bar (V3.5 phase 5d, Figma T4 `139:74421`): which matches exist, their order through the
// document, the scope chips, next / previous with wrap-around, the "N of M" count, the "Also on page N" hint and
// the VoiceOver announcement. Pure value work, so `swift test` covers it without a simulator. The search itself
// comes from `SearchIndex` (the same backend as the library search); this only arranges its hits.

/// The find bar's scope chips, named as in the library's search. "PDF text" is offered only in a document with PDF pages.
public enum FindScope: String, CaseIterable, Hashable, Sendable {
    case all, handwriting, typed, pdf

    /// The chips to show. A chosen one stays, also when the last PDF page goes.
    public static func offered(hasPDF: Bool, chosen: FindScope) -> [FindScope] {
        allCases.filter { $0 != .pdf || hasPDF || chosen == .pdf }
    }

    public var title: String {
        switch self {
        case .all: "All"
        case .handwriting: "Handwriting"
        case .typed: "Typed"
        case .pdf: "PDF text"
        }
    }

    public func includes(_ source: SearchSource) -> Bool {
        switch self {
        case .all: true
        case .handwriting: source == .handwriting
        case .typed: source == .typed
        case .pdf: source == .pdf
        }
    }
}

/// The matches of one find, in document order, with a current match. Matches are single rectangles (one
/// occurrence each), so next / previous step through every highlighted word.
/// It is the editor's one find model: the query, scope and whether find is open live here too, so the find bar,
/// the compact search bar and the Mac sidebar share them, and closing find always clears the highlights.
public struct DocumentFind: Equatable, Sendable {
    /// What the user typed. Kept when find closes, so reopening it searches again and restores the highlights.
    public var query: String {
        didSet { if query != oldValue { startPage = nil; hasPlace = false } }
    }
    /// Whether a find UI (bar, compact bar or sidebar) is open.
    public private(set) var isOpen = false
    public private(set) var scope: FindScope = .all
    /// Sources the search cut at its cap (`NotebookFindResult.truncated`); the count then reads "5000+".
    public private(set) var truncated: Set<SearchSource> = []
    /// `matches` grouped by page, built once per change so each visible page reads only its own.
    private(set) var matchesByPage: [UUID: [SearchHit]] = [:]
    /// Every occurrence in document order, before the scope chip filters them.
    private(set) var occurrences: [SearchHit] = []
    /// `occurrences` the scope lets through: what the count, the page highlights and next / previous use.
    public private(set) var matches: [SearchHit] = []
    /// Index into `matches` of the current match; nil when there are none.
    public private(set) var index: Int?

    /// The query the matches answer; nil before the first result.
    private var answeredQuery: String?
    /// The search for what is typed hasn't answered yet, so no matches doesn't mean "No results".
    public var isWaiting: Bool { !query.isEmpty && answeredQuery != query }

    /// The next results start on this page or after it: find opens on a match picked elsewhere (the library's search), or
    /// its UI comes back.
    private var startPage: UUID?
    /// The query's matches were shown already: when they come again, the page being read stays.
    private var hasPlace = false
    /// Whether the results that came in last should bring the current match into view.
    public private(set) var scrollsToCurrent = false

    public init(query: String = "") { self.query = query }

    /// Opens find for `query` with the match on `page` as the current one, once the results are in.
    public mutating func open(_ query: String, startingOn page: UUID?) {
        clearMatches()
        self.query = query
        scope = .all
        startPage = page; hasPlace = false
        isOpen = true
    }

    /// The matches on one page, in reading order.
    public func matches(onPage page: UUID) -> [SearchHit] { matchesByPage[page] ?? [] }

    /// Opens find. The caller runs the search for `query` again, which restores the highlights.
    public mutating func open() { isOpen = true }

    /// Which of `next`, the results that just came in, is the current one; nil when there are none. The find UIs that keep
    /// their own list of matches use it too. `previous`: the match that was current.
    /// A new query starts at the first match, a result picked elsewhere on its page. The same query searched again (an edit,
    /// indexing) keeps the current match, or the closest to it, and the page doesn't move (`scrollsToCurrent`).
    public mutating func place(among next: [SearchHit], previous: SearchHit?, pageOrder: [UUID]) -> Int? {
        scrollsToCurrent = false
        guard !next.isEmpty else { return nil }
        defer { startPage = nil; hasPlace = true }
        scrollsToCurrent = !hasPlace
        func first(from page: UUID?) -> Int? {
            guard let start = page.flatMap({ pageOrder.firstIndex(of: $0) }) else { return nil }
            let after = Set(pageOrder[start...])
            return next.firstIndex { $0.pageID.map(after.contains) ?? false }
        }
        if let startPage { return first(from: startPage) ?? 0 }
        guard hasPlace, let previous else { return 0 }
        let place = previous.matchRects.first?.origin ?? .zero
        func distance(_ hit: SearchHit) -> CGFloat {
            let origin = hit.matchRects.first?.origin ?? .zero
            return hypot(origin.x - place.x, origin.y - place.y)
        }
        return next.firstIndex(of: previous)
            ?? next.indices.filter { next[$0].pageID == previous.pageID }.min { distance(next[$0]) < distance(next[$1]) }
            ?? first(from: previous.pageID) ?? 0
    }

    /// The find UI goes away while find stays open (another tab, a resize) and `page` is being read: the matches go, and the
    /// UI that shows next finds them again without leaving that page.
    public mutating func leave(on page: UUID?) {
        clearMatches()
        guard isOpen else { return }
        startPage = page
        hasPlace = true
    }

    /// Closes find: no matches and no highlights remain. The query and scope stay for the next open.
    public mutating func close() {
        isOpen = false
        startPage = nil; hasPlace = false
        clearMatches()
    }

    /// Drops the matches (the find UI went away or changed); the query stays, so showing it again re-searches.
    public mutating func clearMatches() {
        answeredQuery = nil
        occurrences = []
        truncated = []
        setMatches([], keeping: nil)
    }

    /// Whether the count is a lower bound: a source the scope shows was cut at the cap.
    var isTruncated: Bool { truncated.contains { scope.includes($0) } }

    /// The highlighted match, or nil when there is none.
    public var current: SearchHit? { index.map { matches[$0] } }

    /// "2 of 5", or "No results" when nothing matches.
    public var countText: String {
        guard let index else { return "No results" }
        return "\(index + 1) of \(matches.count)\(isTruncated ? "+" : "")"
    }

    /// Takes a complete notebook find (`SearchIndex.find`). Hits on pages that are not in `pageOrder` are dropped.
    /// Returns true when something changed; the same occurrences (indexing progress from unrelated pages) change
    /// nothing, and other ones for the same query keep the user's place (`place`).
    @discardableResult
    public mutating func update(_ result: NotebookFindResult, pageOrder: [UUID]) -> Bool {
        answeredQuery = query
        let next = Self.occurrences(of: result.hits, pageOrder: pageOrder)
        scrollsToCurrent = false
        if next == occurrences, index != nil { hasPlace = true }   // another query that finds the same
        guard next != occurrences || result.truncated != truncated else { return false }
        truncated = result.truncated
        guard next != occurrences else { return true }
        occurrences = next
        let shown = next.filter { scope.includes($0.source) }
        let place = place(among: shown, previous: current, pageOrder: pageOrder)
        setMatches(shown, keeping: place.map { shown[$0] })
        return true
    }

    /// Switches the scope chip. The current match stays current when the new scope still shows it.
    public mutating func setScope(_ scope: FindScope) {
        guard scope != self.scope else { return }
        let kept = current
        self.scope = scope
        setMatches(occurrences.filter { scope.includes($0.source) }, keeping: kept)
    }

    private mutating func setMatches(_ next: [SearchHit], keeping kept: SearchHit?) {
        matches = next
        index = next.isEmpty ? nil : kept.flatMap { next.firstIndex(of: $0) } ?? 0
        matchesByPage = [:]
        for hit in next { if let page = hit.pageID { matchesByPage[page, default: []].append(hit) } }
    }

    /// Moves to the next (`step` 1) or previous (`step` -1) match, wrapping at either end. Returns the new current
    /// match, or nil when there are none.
    @discardableResult
    public mutating func move(by step: Int) -> SearchHit? {
        let count = matches.count
        guard count > 0 else { return nil }
        let start = index ?? 0
        index = ((start + step) % count + count) % count
        return current
    }

    /// The "Also on page 3 (3 matches)" hint: matches in the scope on pages other than the current match's page.
    /// Nil when every match is on the current page, or there is no current match.
    public func otherPagesHint(pageOrder: [UUID]) -> String? {
        guard let page = current?.pageID else { return nil }
        let others = pageOrder.enumerated().filter { $0.element != page && matchesByPage[$0.element] != nil }
        guard !others.isEmpty else { return nil }
        let numbers = others.map { "\($0.offset + 1)" }
        let total = others.reduce(0) { $0 + matches(onPage: $1.element).count }
        // A list of page numbers would fill the bar in a long document.
        if numbers.count > 3 { return "\(total) more matches on \(numbers.count) other pages" }
        let pages = numbers.count == 1 ? "page \(numbers[0])" : "pages \(Self.joined(numbers))"
        let matchesText = total == 1 ? "1 match" : "\(total) matches"
        return "Also on \(pages) (\(matchesText))"
    }

    /// What VoiceOver says after a move or a new result: "Match 2 of 5, page 1", or "No results". A similar match
    /// says so too (OCR probably misread the word).
    public func announcement(pageOrder: [UUID]) -> String {
        guard let current, let index else { return "No results" }
        let page = current.pageID.flatMap { pageOrder.firstIndex(of: $0) }.map { ", page \($0 + 1)" } ?? ""
        let similar = current.isSimilar ? ", similar match" : ""
        return "Match \(index + 1) of \(matches.count)\(page)\(similar)"
    }

    /// Splits each hit into one occurrence per match rectangle and orders them by page (in `pageOrder`), then top
    /// to bottom, then left to right.
    static func occurrences(of hits: [SearchHit], pageOrder: [UUID]) -> [SearchHit] {
        let pageIndex = Dictionary(pageOrder.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a })
        var found: [(page: Int, rect: CGRect, hit: SearchHit)] = []
        for hit in hits {
            guard let page = hit.pageID, let index = pageIndex[page], hit.source != .title else { continue }
            if hit.matchRects.isEmpty {
                found.append((index, .zero, hit))
            } else {
                for rect in hit.matchRects {
                    var occurrence = hit
                    occurrence.matchRects = [rect]
                    found.append((index, rect, occurrence))
                }
            }
        }
        // Stable sort keeps the search's own order for words at the same place.
        return found.enumerated().sorted { a, b in
            let (x, y) = (a.element, b.element)
            if x.page != y.page { return x.page < y.page }
            if x.rect.minY != y.rect.minY { return x.rect.minY < y.rect.minY }
            if x.rect.minX != y.rect.minX { return x.rect.minX < y.rect.minX }
            return a.offset < b.offset
        }.map(\.element.hit)
    }

    private static func joined(_ items: [String]) -> String {
        guard items.count > 1 else { return items.joined() }
        return items.dropLast().joined(separator: ", ") + " and " + items.last!
    }
}
