import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

// MARK: SM-2 scheduler (fixed dates, no real clock)

private let day0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
private func days(_ n: Double) -> Date { day0.addingTimeInterval(n * 86_400) }

@Test func sm2IntervalsAndEaseFollowTheAlgorithm() {
    var r = Review(due: day0)
    #expect(r.interval == 0 && r.ease == 2.5 && r.repetitions == 0)

    r = Scheduler.review(r, grade: .good, now: day0)
    #expect(r.interval == 2 && r.ease == 2.5 && r.repetitions == 1 && r.due == days(2) && r.lastReviewedAt == day0)
    r = Scheduler.review(r, grade: .good, now: days(2))
    #expect(r.interval == 6 && r.due == days(8))
    r = Scheduler.review(r, grade: .good, now: days(8))
    #expect(r.interval == 15 && r.due == days(23))   // 6 × 2.5
    r = Scheduler.review(r, grade: .hard, now: days(22))
    #expect(r.interval == 18 && abs(r.ease - 2.36) < 1e-9 && r.repetitions == 4)   // 15 × 1.2; ease − 0.14
    r = Scheduler.review(r, grade: .easy, now: days(40))
    #expect(r.interval == 55 && abs(r.ease - 2.46) < 1e-9)   // round(18 × 2.36) = 42, × 1.3 = 54.6 → 55
    #expect(r.due == days(95))

    r = Scheduler.review(r, grade: .again, now: days(95))
    #expect(r.interval == 0 && r.repetitions == 0 && r.lapses == 1 && abs(r.ease - 2.26) < 1e-9)
    #expect(r.due == days(95).addingTimeInterval(600), "again: back in 10 minutes")
    r = Scheduler.review(r, grade: .good, now: days(96))
    #expect(r.interval == 2 && r.lapses == 1 && r.due == days(98), "relearning starts over like a new card")

    // A card imported with repetitions but no interval still moves forward at least a day.
    var odd = Review(due: day0)
    odd.repetitions = 3
    #expect(Scheduler.review(odd, grade: .good, now: day0).interval == 2)
}

/// THE-121: at every step of a new card the four buttons promise something different, longer for an easier answer.
@Test func everyGradeGivesALongerIntervalThanTheOneBefore() {
    func intervals(_ r: Review) -> [Double] { [Grade.hard, .good, .easy].map { Scheduler.review(r, grade: $0, now: day0).interval } }
    let new = Review(due: day0)
    #expect(intervals(new) == [1, 2, 4])
    #expect(intervals(Scheduler.review(new, grade: .good, now: day0)) == [3, 6, 8])
    #expect(intervals(Scheduler.review(new, grade: .easy, now: day0)) == [5, 6, 8], "hard is never sooner than last time")
    // Every way to answer four times, also a card that was failed so often that its ease is the lowest.
    var failed = new
    failed.ease = 1.3
    var reviews = [new, failed]
    for _ in 0..<4 {
        for r in reviews {
            let next = intervals(r)
            #expect(next[0] < next[1] && next[1] < next[2] && next[0] > r.interval, "\(r) \(next)")
        }
        reviews = reviews.flatMap { r in [Grade.hard, .good, .easy].map { Scheduler.review(r, grade: $0, now: day0) } }
    }
}

@Test func easeNeverDropsBelowTheFloor() {
    var r = Review(due: day0)
    for i in 0..<10 { r = Scheduler.review(r, grade: i.isMultiple(of: 2) ? .again : .hard, now: days(Double(i))) }
    #expect(r.ease == 1.3)
}

@Test func dueListsLiveCardsMostOverdueFirst() {
    func state(_ due: Date, deleted: Bool = false) -> CardState {
        var s = CardState(card: Card(front: "q", createdAt: day0), stamp: .zero)
        s.review.due = due
        s.deletedAt = deleted ? day0 : nil
        return s
    }
    let late = state(days(3)), old = state(days(1)), gone = state(days(0), deleted: true), future = state(days(9))
    #expect(Scheduler.due([late, future, gone, old], now: days(5)).map(\.card.id) == [old.card.id, late.card.id])
    #expect(Scheduler.due([late], now: days(3)).count == 1, "due exactly now counts")
}

// MARK: Sync merge

@Test func cardStateJoinLaws() {
    let id = UUID(), page = UUID()
    for seed in 0..<200 as Range<UInt64> {
        var r = SplitMix64(seed: seed)
        let fronts = registerWrites(["a", "b", "c", "d"], &r), backs = registerWrites(["", "x", "y", "z"], &r)
        let sources: [(CardSource?, Stamp)] = registerWrites([nil, CardSource(pageID: page), nil, CardSource(pageID: page, rect: CGRect(x: 1, y: 2, width: 3, height: 4))], &r)
        let reviews = registerWrites([Review(due: day0), Scheduler.review(Review(due: day0), grade: .good, now: day0),
                                      Review(due: days(1)), Scheduler.review(Review(due: day0), grade: .again, now: day0)], &r)
        let deletes: [(Date?, Stamp)] = registerWrites([nil, day0, nil, days(1)], &r)
        checkJoinLaws(seed, { (rng: inout SplitMix64) -> CardState in
            let f = fronts.randomElement(using: &rng)!, b = backs.randomElement(using: &rng)!, s = sources.randomElement(using: &rng)!
            let rv = reviews.randomElement(using: &rng)!, d = deletes.randomElement(using: &rng)!
            var c = CardState(card: Card(id: id, front: f.0, back: b.0, source: s.0, createdAt: days(Double(Int.random(in: 0...2, using: &rng)))),
                              stamp: .zero)
            c.review = rv.0
            c.deletedAt = d.0
            c.stamps = ["front": f.1, "back": b.1, "source": s.1, "review": rv.1, "deleted": d.1]
            return c
        }, { $0.joined($1) })
    }
}

@Test func concurrentEditsToFrontAndBackBothSurvive() {
    let base = CardState(card: Card(front: "Q", back: "A", createdAt: day0), stamp: Stamp(millis: 1, counter: 0, replica: 1))
    var a = base, b = base
    a.card.front = "Question"
    a.stamps["front"] = Stamp(millis: 5, counter: 0, replica: 1)
    b.card.back = "Answer"
    b.stamps["back"] = Stamp(millis: 4, counter: 0, replica: 2)
    b.review = Scheduler.review(b.review, grade: .good, now: day0)
    b.stamps["review"] = Stamp(millis: 4, counter: 0, replica: 2)
    let merged = a.joined(b)
    #expect(merged == b.joined(a))
    #expect(merged.card.front == "Question" && merged.card.back == "Answer" && merged.review.repetitions == 1)
}

// MARK: Cards from highlights

private func line(_ from: CGPoint, _ to: CGPoint, width: Float, tool: InkTool = .highlighter) -> CanvasElement {
    .stroke(Stroke(tool: tool, color: .black, width: width,
                   points: [StrokePoint(x: Float(from.x), y: Float(from.y)), StrokePoint(x: Float(to.x), y: Float(to.y))]))
}

@Test func highlightsBecomeCardCandidates() {
    let page = UUID()
    // "powerhouse" wraps to the second line.
    let box = TextElement(frame: CGRect(x: 10, y: 20, width: 200, height: 50), text: "Mitochondria is the powerhouse", fontSize: 20)
    let text = CanvasElement.text(box), w = box.searchWords.map(\.rect)
    func at(_ i: Int) -> CGPoint { CGPoint(x: w[i].midX, y: w[i].midY) }
    let ocr = [IndexedWord(text: "ATP", rect: CGRect(x: 300, y: 300, width: 40, height: 20)),
               IndexedWord(text: "ignored", rect: CGRect(x: 300, y: 500, width: 80, height: 20))]
    let elements: [CanvasElement] = [
        text,
        line(at(0), at(1), width: 16),        // Mitochondria, is
        line(CGPoint(x: 290, y: 310), CGPoint(x: 360, y: 310), width: 10),    // ATP (handwriting OCR)
        line(at(1), at(2), width: 10),      // is, the: joins the first highlight
        line(CGPoint(x: w[3].minX, y: w[3].midY), CGPoint(x: w[3].maxX, y: w[3].midY), width: 10, tool: .pen),   // pen over "powerhouse": not a highlight
        line(CGPoint(x: 600, y: 600), CGPoint(x: 700, y: 600), width: 10),    // highlights nothing
    ]
    let cards = HighlightCards.candidates(pageID: page, elements: elements, words: ocr)
    #expect(cards.map(\.text) == ["Mitochondria is the", "ATP"])
    #expect(cards.first?.source == CardSource(pageID: page, rect: w[0].union(w[1]).union(w[2])))
    #expect(w[3].minY > w[0].midY, "powerhouse is on its own line")
    #expect(cards.last?.source.rect == CGRect(x: 300, y: 300, width: 40, height: 20))
    #expect(HighlightCards.candidates(pageID: page, elements: [text], words: ocr).isEmpty)
}

// MARK: Store API

@Test @MainActor func deckLivesInStudyJSONWithStampsAndTombstones() throws {
    let store = try freshStore(), root = store.rootURL
    let nb = try store.createNotebook(title: "Biology", coverColor: .black)
    let page = UUID()
    let one = Card(front: "Powerhouse of the cell?", back: "Mitochondria", source: CardSource(pageID: page), createdAt: day0)
    let two = Card(front: "ATP", createdAt: days(1))
    try store.addCards([two, one], to: nb.id)
    try store.addCards([Card(id: one.id, front: "duplicate id", createdAt: day0)], to: nb.id)
    #expect(try store.cards(in: nb.id).map(\.card) == [one, two], "oldest first; a known id is not added twice")
    #expect(try store.dueCards(in: nb.id, now: day0).map(\.card.id) == [one.id], "new cards are due at createdAt")

    let before = try #require(try store.cards(in: nb.id).first)
    var edited = one
    edited.back = "The mitochondrion"
    try store.updateCard(edited, in: nb.id)
    let after = try #require(try store.cards(in: nb.id).first)
    #expect(after.card == edited)
    #expect(after.stamps["back"]! > before.stamps["back"]! && after.stamps["front"] == before.stamps["front"], "only the changed field")

    let r = try #require(try store.review(one.id, grade: .hard, in: nb.id, now: day0))
    #expect(r.interval == 1 && r.due == days(1))
    #expect(try Set(freshStore(root).dueCards(in: nb.id, now: days(1)).map(\.card.id)) == [one.id, two.id], "both due on day 1")
    #expect(try store.dueCards(in: nb.id, now: days(0.5)).isEmpty)
    let empty = try store.createNotebook(title: "Empty", coverColor: .black)
    #expect(LibraryStore.dueCounts(rootURL: root, notebookIDs: [nb.id, empty.id, page], now: days(1)) == [nb.id: 2], "tile counts, off the store")
    #expect(LibraryStore.dueCounts(rootURL: root, notebookIDs: [nb.id], now: days(0.5)).isEmpty)

    try store.deleteCard(two.id, in: nb.id, at: days(2))
    #expect(try store.cards(in: nb.id).map(\.card.id) == [one.id])
    #expect(try store.review(two.id, grade: .good, in: nb.id, now: days(2)) == nil, "a deleted card can't be reviewed")
    let package = Layout.package(root, nb.id)
    let all: [CardState] = try Sidecar.read(package)
    #expect(all.count == 2 && all.first(where: { $0.card.id == two.id })?.deletedAt == days(2), "the tombstone stays for sync")
    #expect(throws: StorageError.notebookNotFound(page)) { try store.cards(in: page) }
}

@Test @MainActor func deckExportsAndImportsWithItsSchedule() async throws {
    let store = try freshStore(), root = store.rootURL
    let nb = try store.createNotebook(title: "Biology", coverColor: .black)
    let doc = try store.openNotebook(nb.id)
    let second = try doc.addPage()
    let box = CGRect(x: 10, y: 20, width: 30, height: 40)
    let sourced = Card(front: "ATP", back: "Energy", source: CardSource(pageID: second.id, rect: box), createdAt: day0)
    let orphan = Card(front: "Lost page", source: CardSource(pageID: UUID()), createdAt: days(1))
    let gone = Card(front: "Deleted", createdAt: days(2))
    try store.addCards([sourced, orphan, gone], to: nb.id)
    let review = try #require(try store.review(sourced.id, grade: .good, in: nb.id, now: day0))
    try store.deleteCard(gone.id, in: nb.id, at: days(3))

    let bundle = try await NotebookExporter.exportBundle(try store.exportSource(nb.id), into: root)
    let deck = try ExportFormat.decoder().decode(ExportFormat.DeckDTO.self, from: Data(contentsOf: bundle.appending(path: "cards.json")))
    #expect(deck.cards.map(\.front) == ["ATP", "Lost page"], "live cards only, oldest first")
    #expect(deck.cards.first?.source?.page == 2 && deck.cards.first?.source?.rect == [10, 20, 30, 40])
    #expect(deck.cards.last?.source == nil, "a source page that isn't in the notebook is left out")

    let imported = try await store.importBundle(at: bundle).notebook
    let copy = try store.openNotebook(imported.id)
    let cards = try store.cards(in: imported.id)
    #expect(cards.count == 2)
    let first = try #require(cards.first)
    #expect(first.card.id != sourced.id && first.card.front == "ATP" && first.card.back == "Energy" && first.card.createdAt == day0)
    #expect(first.card.source == CardSource(pageID: copy.notebook.pages[1].id, rect: box))
    #expect(first.review == review)
}

@Test func sidecarMergeIsASetUnionJoinedPerID() {
    let h1 = Stamp(millis: 1, counter: 0, replica: 1), h2 = Stamp(millis: 2, counter: 0, replica: 2)
    let shared = Card(front: "Q", createdAt: day0)
    var mine = CardState(card: shared, stamp: h1), theirs = CardState(card: shared, stamp: h1)
    theirs.deletedAt = day0
    theirs.stamps["deleted"] = h2
    mine.card.front = "Q?"
    mine.stamps["front"] = h2
    let onlyMine = CardState(card: Card(front: "A", createdAt: day0), stamp: h1)
    let merged = Sidecar.merged([mine, onlyMine], [theirs])
    #expect(merged == Sidecar.merged([theirs], [onlyMine, mine]))
    #expect(merged.count == 2)
    let s = merged.first(where: { $0.card.id == shared.id })
    #expect(s?.card.front == "Q?" && s?.deletedAt == day0)
}

// MARK: Labels for the study screens (batch 2 UI)

@Test func playbackSpeedsCycleAndLabel() {
    #expect(PlaybackSpeed.next(after: 1) == 1.5 && PlaybackSpeed.next(after: 1.5) == 2 && PlaybackSpeed.next(after: 2) == 1)
    #expect(PlaybackSpeed.next(after: 0.75) == 1, "an unknown speed goes back to 1x")
    #expect(PlaybackSpeed.all.map(PlaybackSpeed.label) == ["1x", "1.5x", "2x"])
}

@Test func clockAndIntervalLabels() {
    #expect(StudyFormat.clock(0) == "0:00" && StudyFormat.clock(5.9) == "0:05" && StudyFormat.clock(750) == "12:30")
    #expect(StudyFormat.clock(3723) == "1:02:03" && StudyFormat.clock(-3) == "0:00" && StudyFormat.clock(.nan) == "0:00")
    // The grade buttons preview Scheduler.review's next due date.
    let new = Review(due: day0)
    let labels = Grade.allCases.map { StudyFormat.interval(from: day0, to: Scheduler.review(new, grade: $0, now: day0).due) }
    #expect(labels == ["10 min", "1 day", "2 days", "4 days"])
    #expect(StudyFormat.interval(from: day0, to: days(6)) == "6 days" && StudyFormat.interval(from: day0, to: days(60)) == "2 mo")
    #expect(StudyFormat.interval(from: day0, to: days(400)) == "1 yr" && StudyFormat.interval(from: day0, to: day0) == "now")
    #expect(StudyFormat.interval(from: day0, to: day0.addingTimeInterval(3 * 3600)) == "3 h")
}

@Test func searchHitCanBeMadeByTheApp() {
    let hit = SearchHit(notebookID: UUID(), pageID: nil, source: .typed, matchRects: [CGRect(x: 1, y: 2, width: 3, height: 4)])
    #expect(hit.matchRects.count == 1 && hit.snippet.characters.isEmpty)
}
