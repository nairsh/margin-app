import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

/// Paused and named recordings, cards from a page's text, practice, and the citation excerpts.
@MainActor @Suite struct StudyToolsTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func stroke(at seconds: TimeInterval) -> Stroke {
        var s = Stroke(tool: .pen, color: .black, width: 2, points: [StrokePoint(x: 10, y: 10), StrokePoint(x: 20, y: 20)])
        s.startedAt = start.addingTimeInterval(seconds)
        return s
    }

    @Test func inkStaysInStepAfterPauses() {
        // 10 s of audio, 60 s pause, 10 s, 30 s pause, 10 s.
        let r = AudioRecording(assetID: "a", startedAt: start, duration: 30, pauses: [.init(at: 10, length: 60), .init(at: 20, length: 30)])
        #expect(r.endedAt == start.addingTimeInterval(120))
        func time(_ s: TimeInterval) -> TimeInterval? { AudioSync.position(of: stroke(at: s), in: [r])?.time }
        #expect(time(4) == 4)
        #expect(time(40) == 10, "written during the pause")
        #expect(time(75) == 15)
        #expect(time(90) == 20)
        #expect(time(115) == 25)
        #expect(time(121) == nil)
        #expect(!AudioSync.isVisible(stroke(at: 75), at: 14, in: r))
        #expect(AudioSync.isVisible(stroke(at: 75), at: 15, in: r))
    }

    @Test func brokenPausesAreIgnored() {
        let r = AudioRecording(assetID: "a", startedAt: start, duration: 10, pauses: [.init(at: .nan, length: 5), .init(at: 2, length: -3)])
        #expect(r.endedAt == start.addingTimeInterval(10))
        #expect(r.time(at: start.addingTimeInterval(7)) == 7)
    }

    @Test func namesMergeWithoutTouchingTheRecording() throws {
        let recording = AudioRecording(assetID: "a", startedAt: start, duration: 5)
        var mine = RecordingState(recording: recording), theirs = mine
        mine.title = "Lecture 1"
        mine.stamps["title"] = Stamp(millis: 5, counter: 0, replica: 1)
        theirs.deletedAt = nil
        #expect(mine.joined(theirs) == theirs.joined(mine))
        #expect(RecordingState.live([mine.joined(theirs)]).first?.title == "Lecture 1")
        theirs.deletedAt = start
        theirs.stamps["deleted"] = Stamp(millis: 6, counter: 0, replica: 1)
        #expect(RecordingState.live([mine.joined(theirs)]).isEmpty)
        // A file from before names and pauses.
        let old = Data("""
        {"recording":{"id":"\(UUID().uuidString)","assetID":"a","startedAt":0,"duration":5},"stamps":{}}
        """.utf8)
        let read = try JSONDecoder().decode(RecordingState.self, from: old)
        #expect(read.title == nil && read.recording.pauses == nil)
    }

    @Test func pausesSurviveACrash() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = RecordingFile(notebookID: UUID(), stage: .running), url = folder.appending(path: file.name)
        try Data([1, 2, 3]).write(to: url)
        let pauses = [RecordingPause(at: 3, length: 8)]
        try RecordingRecovery.savePauses(pauses, of: file, in: folder)
        let found = RecordingRecovery.found(in: folder)
        #expect(found.count == 1 && found.first?.pauses == pauses)
        try RecordingRecovery.remove(file, at: url)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func cardsFromAPageWithoutHighlights() {
        let page = UUID()
        let box = TextElement(frame: CGRect(x: 0, y: 0, width: 200, height: 60), text: "Mitosis\n\n Cell division ", fontSize: 17)
        func word(_ t: String, _ x: CGFloat, _ y: CGFloat) -> IndexedWord { IndexedWord(text: t, rect: CGRect(x: x, y: y, width: 40, height: 20)) }
        let found = PageTextCards.candidates(pageID: page, elements: [.text(box)],
                                             words: [word("The", 0, 100), word("leaf", 50, 104), word("Next", 0, 130), word("one", 50, 128)])
        #expect(found.map(\.text) == ["Mitosis", "Cell division", "The leaf", "Next one"])
        #expect(found[2].source.rect == CGRect(x: 0, y: 100, width: 90, height: 24))
        #expect(PageTextCards.candidates(pageID: page, elements: [], words: []).isEmpty)
    }

    @Test func practiceTakesTheHardestFirstAndLeavesTheScheduleAlone() {
        var easy = CardState(card: Card(front: "easy")), hard = CardState(card: Card(front: "hard")), gone = CardState(card: Card(front: "gone"))
        easy.review = Scheduler.review(easy.review, grade: .easy, now: start)
        hard.review = Scheduler.review(hard.review, grade: .again, now: start)
        gone.deletedAt = start
        #expect(Scheduler.practice([easy, gone, hard]).map(\.card.front) == ["hard", "easy"])
    }

    @Test func excerptStartsNearTheAskedWord() {
        let words = "one two three four photosynthesis turns sunlight into energy in the leaf".split(separator: " ").map(String.init)
        #expect(AIRetrieval.excerpt(words, terms: ["photosynthesis"]) == "…three four photosynthesis turns sunlight into energy in…")
        #expect(AIRetrieval.excerpt(["Cell", "walls"], terms: []) == "Cell walls")
        #expect(AIRetrieval.excerpt([], terms: []) == nil)
    }

    @Test func pageRange() {
        #expect(StudyFormat.pages([]) == nil)
        #expect(StudyFormat.pages([3]) == "Page 3")
        #expect(StudyFormat.pages([3, 1, 2, 2]) == "Pages 1–3")
        #expect(StudyFormat.pages([9, 1]) == "Pages 1, 9")
        #expect(StudyFormat.pages([4, 1, 2]) == "Pages 1–2, 4")
        #expect(StudyFormat.pages([1, 3, 5, 7, 9]) == "Pages 1, 3, 5, 7…")
    }

    @Test func toolsThatDontFitLeaveRoomForTheirButton() {
        func fits(_ count: Int, _ width: Double, _ maximum: Int? = nil) -> Int { ToolbarLayout.fittingTools(count, width: width, tool: 46, reserved: 69, maximum: maximum) }
        #expect(fits(7, 0) == 7)
        #expect(fits(7, 391) == 7)
        #expect(fits(7, 390) == 5)
        #expect(fits(9, 391) == 6)
        #expect(fits(9, 40) == 1)
        #expect(fits(9, 1000, 7) == 7)
    }
}
