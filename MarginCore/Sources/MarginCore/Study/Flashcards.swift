import CoreGraphics
import Foundation

/// Where a card came from: the highlighted area of a page.
public struct CardSource: Codable, Hashable, Sendable {
    public var pageID: UUID
    /// Page points, origin top-left. nil when unknown.
    public var rect: CGRect?

    public init(pageID: UUID, rect: CGRect? = nil) {
        self.pageID = pageID
        self.rect = rect
    }
}

/// A flashcard. Each notebook has one deck: the cards in its package's `study.json` (docs/study-ai.md).
public struct Card: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var front: String
    public var back: String
    public var source: CardSource?
    public var createdAt: Date

    public init(id: UUID = UUID(), front: String, back: String = "", source: CardSource? = nil, createdAt: Date = .now) {
        self.id = id
        self.front = front
        self.back = back
        self.source = source
        self.createdAt = createdAt
    }
}

/// How well the user remembered a card.
public enum Grade: String, Codable, CaseIterable, Sendable {
    case again, hard, good, easy

    /// SM-2 quality, 0...5.
    var quality: Double {
        switch self {
        case .again: 0
        case .hard: 3
        case .good: 4
        case .easy: 5
        }
    }
}

/// SM-2 scheduling state of one card.
public struct Review: Codable, Hashable, Sendable {
    public var due: Date
    /// Days until the next review after a successful one. 0 = new or relearning.
    public var interval: Double
    /// SM-2 easiness factor, never below 1.3.
    var ease: Double
    /// Successful reviews in a row.
    var repetitions: Int
    var lapses: Int
    var lastReviewedAt: Date?

    /// A new card, due right away.
    public init(due: Date) {
        self.due = due
        interval = 0
        ease = 2.5
        repetitions = 0
        lapses = 0
        lastReviewedAt = nil
    }
}

/// SM-2 (SuperMemo 2) with an "again" step of 10 minutes. Pure: the clock is a parameter.
public enum Scheduler {
    static let relearnDelay: TimeInterval = 600
    static let day: TimeInterval = 86_400

    /// The state after answering with `grade` at `now`. "Again" restarts the card and shows it again in 10 minutes.
    /// Days until the next review, for hard, good and easy:
    /// - first: 1, 2, 4. SM-2 says 1 for all three, which made the choice look pointless (THE-121);
    /// - second: 3 (or × 1.2 when that is more), 6, 8;
    /// - later: the previous interval × 1.2, × ease, × ease × 1.3. "Hard" also lowers the ease and "easy" raises it.
    public static func review(_ r: Review, grade: Grade, now: Date) -> Review {
        var n = r
        n.lastReviewedAt = now
        guard grade != .again else {
            n.repetitions = 0
            n.interval = 0
            n.lapses += 1
            n.ease = max(1.3, r.ease - 0.2)
            n.due = now.addingTimeInterval(relearnDelay)
            return n
        }
        switch r.repetitions {
        case 0: n.interval = grade == .hard ? 1 : grade == .good ? 2 : 4
        case 1: n.interval = grade == .hard ? max(3, (r.interval * 1.2).rounded()) : grade == .good ? 6 : 8
        // At least a day: an imported or hand-edited card can have repetitions ≥ 2 with interval 0.
        default:
            // Always a day more than the harder answer, also for a short interval with a low ease.
            let hard = max(1, (r.interval * 1.2).rounded()), good = max(hard + 1, (r.interval * r.ease).rounded())
            n.interval = grade == .hard ? hard : grade == .good ? good : max(good + 1, (good * 1.3).rounded())
        }
        let q = grade.quality
        n.ease = max(1.3, r.ease + 0.1 - (5 - q) * (0.08 + (5 - q) * 0.02))
        n.repetitions = r.repetitions + 1
        // ponytail: whole days of 86,400 s, not calendar days (a DST night shifts the hour); fine for "due today".
        n.due = now.addingTimeInterval(n.interval * day)
        return n
    }

    /// All live cards, the ones that went worst first: practice before an exam, when nothing has to be due.
    public static func practice(_ cards: [CardState]) -> [CardState] {
        cards.filter { $0.deletedAt == nil }.sorted {
            ($0.review.ease, $0.review.interval, $0.card.id.uuidString) < ($1.review.ease, $1.review.interval, $1.card.id.uuidString)
        }
    }

    static func isDue(_ card: CardState, now: Date) -> Bool { card.deletedAt == nil && card.review.due <= now }

    /// Live cards due at `now`, most overdue first.
    public static func due(_ cards: [CardState], now: Date) -> [CardState] {
        cards.filter { isDue($0, now: now) }
            .sorted { ($0.review.due, $0.card.id.uuidString) < ($1.review.due, $1.card.id.uuidString) }
    }
}

/// Sync state of one card: per-field registers (stamps "front", "back", "source", "review", "deleted").
/// Two devices editing the front and the back both keep their edit. Two devices reviewing the same card
/// concurrently keep the later review (one register for the whole schedule).
public struct CardState: Hashable, Sendable, Codable, SidecarItem {
    public var card: Card
    public var review: Review
    public var deletedAt: Date?
    var stamps: [String: Stamp]

    static let fileName = "study.json"
    static let recordKind = RecordKey.Kind.card
    static let fields: [StampedField<CardState>] = [
        StampedField("front", \.card.front), StampedField("back", \.card.back), StampedField("source", \.card.source),
        StampedField("review", \.review), StampedField("deleted", \.deletedAt),
    ]
    var itemID: UUID { card.id }

    init(card: Card, stamp h: Stamp = .zero) {
        self.card = card
        review = Review(due: card.createdAt)
        deletedAt = nil
        stamps = ["front": h, "back": h, "source": h, "review": h]
    }

    public func joined(_ o: CardState) -> CardState {
        precondition(card.id == o.card.id, "joining different cards")
        var r = self
        r.stamps = Self.fields.join(&r, stamps, with: o, o.stamps)
        r.card.createdAt = min(card.createdAt, o.card.createdAt)
        return r
    }

    /// The cards not deleted, oldest first.
    static func live(_ items: [CardState]) -> [CardState] {
        items.filter { $0.deletedAt == nil }
            .sorted { ($0.card.createdAt, $0.card.id.uuidString) < ($1.card.createdAt, $1.card.id.uuidString) }
    }
}

// MARK: Cards from highlights

/// Text under one highlight, ready to become a card.
public struct CardCandidate: Hashable, Sendable {
    public var text: String
    public var source: CardSource
}

public enum HighlightCards {
    /// One candidate per highlight: the words whose centre lies under a highlighter stroke, in the order given.
    /// Strokes that cover the same words, or are the lines of one drag (`TextHighlight`), merge into one candidate.
    /// `words` are the page's other text sources (OCR of handwriting and PDF, from `SearchIndex.words`); typed text boxes
    /// on the page are added here.
    /// The source rect is the union of the words' boxes.
    public static func candidates(pageID: UUID, elements: [CanvasElement], words extra: [IndexedWord]) -> [CardCandidate] {
        let typed = elements.flatMap { e -> [IndexedWord] in if case .text(let t) = e { t.searchWords } else { [] } }
        let words = typed + extra
        var groups: [Set<Int>] = []
        // The last line of each drag so far: when it ended and one of its words. The drag's next lines start then or later.
        // A pasted copy keeps the times of its original, so it goes back in time and isn't joined to it.
        var drags: [Date: (end: Float, word: Int)] = [:]
        for case .stroke(let s) in elements where s.tool == .highlighter {
            let segments = PageEditing.segments(s.points.compactMap(PageEditing.cgPoint))
            guard !segments.isEmpty else { continue }
            let reach = CGFloat(s.width.isFinite ? max(s.width, 0) : 0) / 2
            var covered: Set<Int> = []
            for (i, w) in words.enumerated() where s.bounds.contains(CGPoint(x: w.rect.midX, y: w.rect.midY)) {
                let c = CGPoint(x: w.rect.midX, y: w.rect.midY)
                if segments.contains(where: { PageEditing.distance(c, $0) <= reach }) { covered.insert(i) }
            }
            guard let word = covered.first else { continue }
            if let drag = s.startedAt, let first = s.points.first, let last = s.points.last {
                if let before = drags[drag], first.timeOffset > 0, first.timeOffset >= before.end { covered.insert(before.word) }
                drags[drag] = (last.timeOffset, word)
            }
            // Merge with every group it overlaps (a word highlighted twice joins the two highlights).
            let overlapping = groups.indices.filter { !groups[$0].isDisjoint(with: covered) }
            let merged = overlapping.reduce(covered) { $0.union(groups[$1]) }
            for i in overlapping.reversed() { groups.remove(at: i) }
            groups.append(merged)
        }
        return groups.sorted { $0.min()! < $1.min()! }.map { g in
            let picked = g.sorted().map { words[$0] }
            let rect = picked.reduce(CGRect.null) { $0.union($1.rect) }
            return CardCandidate(text: picked.map(\.text).joined(separator: " "), source: CardSource(pageID: pageID, rect: rect))
        }
    }
}

/// Text to choose cards from on a page without highlights.
public enum PageTextCards {
    /// One candidate per line: the lines of the text boxes, then the lines of handwriting and PDF text (`words`, in the
    /// search index's order, a line at a time).
    public static func candidates(pageID: UUID, elements: [CanvasElement], words: [IndexedWord]) -> [CardCandidate] {
        var out: [CardCandidate] = []
        for case .text(let box) in elements {
            for line in box.text.split(whereSeparator: \.isNewline) {
                let text = line.trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { out.append(CardCandidate(text: text, source: CardSource(pageID: pageID, rect: box.frame))) }
            }
        }
        var line: [String] = [], rect = CGRect.null
        func finish() {
            if !line.isEmpty { out.append(CardCandidate(text: line.joined(separator: " "), source: CardSource(pageID: pageID, rect: rect))) }
            line = []
            rect = .null
        }
        for word in words {
            // The next word is on the same line when its middle is at the height of the one before, and it doesn't go back.
            if let last = line.isEmpty ? nil : rect, !(word.rect.midY > last.minY && word.rect.midY < last.maxY && word.rect.minX >= last.maxX - word.rect.width) { finish() }
            line.append(word.text)
            rect = rect.union(word.rect)
        }
        finish()
        return out
    }
}

// MARK: Storage

extension LibraryStore {
    /// Every live card of a notebook with its schedule, oldest first.
    public func cards(in notebookID: UUID) throws -> [CardState] {
        CardState.live(try sidecar(notebookID))
    }

    /// Live cards due at `now`, most overdue first.
    public func dueCards(in notebookID: UUID, now: Date = .now) throws -> [CardState] {
        Scheduler.due(try cards(in: notebookID), now: now)
    }

    /// Due-card counts for library tiles, read straight from the package files so it can run off the main thread.
    /// Notebooks with nothing due (or no readable deck) are left out. A cancelled task
    /// gets only part of them.
    nonisolated public static func dueCounts(rootURL: URL, notebookIDs: [UUID], now: Date = .now) -> [UUID: Int] {
        var out: [UUID: Int] = [:]
        for id in notebookIDs {
            if Task.isCancelled { break }
            guard let items: [CardState] = try? Sidecar.read(Layout.package(rootURL, id)) else { continue }
            let due = items.count { Scheduler.isDue($0, now: now) }
            if due > 0 { out[id] = due }
        }
        return out
    }

    /// Adds new cards (due at their `createdAt`). Ids already in the deck are left alone.
    public func addCards(_ cards: [Card], to notebookID: UUID) throws {
        try updateSidecar(notebookID) { (items: inout [CardState]) in
            let known = Set(items.map(\.card.id))
            items += cards.filter { !known.contains($0.id) }.map { CardState(card: $0) }
        }
    }

    /// Edits front, back and source.
    /// A card that was deleted meanwhile (another window or device) comes back as a new one: the words are the user's.
    public func updateCard(_ card: Card, in notebookID: UUID) throws {
        let found: Void? = try updateSidecarItem(card.id, in: notebookID) { (item: inout CardState) in
            item.card.front = card.front
            item.card.back = card.back
            item.card.source = card.source
        }
        if found == nil { try addCards([Card(front: card.front, back: card.back, source: card.source)], to: notebookID) }
    }

    /// Records an answer and returns the new schedule (nil if the card is gone).
    @discardableResult
    public func review(_ cardID: UUID, grade: Grade, in notebookID: UUID, now: Date = .now) throws -> Review? {
        try updateSidecarItem(cardID, in: notebookID) { (item: inout CardState) in
            item.review = Scheduler.review(item.review, grade: grade, now: now)
            return item.review
        }
    }

    public func deleteCard(_ cardID: UUID, in notebookID: UUID, at date: Date = .now) throws {
        try updateSidecarItem(cardID, in: notebookID) { (item: inout CardState) in item.deletedAt = date }
    }
}
