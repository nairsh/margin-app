#if DEBUG
import CoreGraphics
import Foundation
import MarginCore

/// Audio and flashcard fixtures (`-MarginAudioCardsFixture YES`), only in a disposable UI-test library. On the demo page:
/// a highlight over "A little room", two strokes (y 420 and 480) written 0.5 s and 5 s into a 6 s recording, and 3 due cards.
/// `-MarginFollowPageTest YES` also adds a page 2 with a stroke written 3.5 s in, so the writing goes page 1, 2, 1. 3.5 s is late
/// enough that opening the player, which starts playback (about 2 s on CI before the test's pause lands), can't reach page 2 first.
/// It also moves page 1's second stroke to 7.5 s and makes the recording 10 s, so page 2 is the page being written for 4 s: XCTest
/// checks a condition only about every 1–2 s, and the 1.5 s the 6 s recording gave it was missed (an AudioRecordingUITests flake on CI).
@MainActor enum AudioCardsFixture {
    static func seed(library: LibraryStore, document: NotebookDocument) throws {
        guard TestHooks.current.audioCards else { return }
        let follow = TestHooks.current.followPage
        let backToPageOne: TimeInterval = follow ? 7.5 : 5
        let length: TimeInterval = follow ? 10 : 6
        let page = document.notebook.pages[0].id
        let start = Date().addingTimeInterval(-120)
        func line(y: Float, tool: InkTool = .pen, from: Float = 100, to: Float = 400, width: Float = 4, at offset: TimeInterval? = nil) -> CanvasElement {
            let points = (0...30).map { i in
                StrokePoint(x: from + (to - from) * Float(i) / 30, y: y, timeOffset: Float(i) / 30)
            }
            return .stroke(Stroke(tool: tool, color: tool == .highlighter ? .highlighterYellow : .black, width: width, points: points,
                                  startedAt: offset.map { start.addingTimeInterval($0) }))
        }
        // The demo text's first line is at y 85–114 (24 pt): "A little room" ends at x 202, "for" starts at 208.
        try document.apply(.add([line(y: 99, tool: .highlighter, from: 80, to: 205, width: 18),
                                 line(y: 420, at: 0.5), line(y: 480, at: backToPageOne)]), to: page)
        if follow {
            let second = try document.addPage().id
            try document.apply(.add([line(y: 300, at: 3.5)]), to: second)
        }
        try document.save()
        let audio = FileManager.default.temporaryDirectory.appending(path: "MarginSeed-\(UUID().uuidString).m4a")
        try AudioCapture.writeTone(to: audio, seconds: length)
        try library.addRecording(notebookID: document.notebook.id, fileAt: audio, startedAt: start, duration: length)
        try? FileManager.default.removeItem(at: audio)
        let created = Date().addingTimeInterval(-3600)
        try library.addCards([
            Card(front: "Mitochondria", back: "Where cells make energy", source: CardSource(pageID: page, rect: CGRect(x: 80, y: 85, width: 160, height: 29)), createdAt: created),
            // Later than Mitochondria, so review order is fixed (equal due dates tie-break on random ids).
            Card(front: "Osmosis", back: "Water moving through a membrane", createdAt: created.addingTimeInterval(60)),
            Card(front: "Enzyme", back: "A protein that speeds up a reaction", createdAt: created.addingTimeInterval(120)),
        ], to: document.notebook.id)
    }
}
#endif
