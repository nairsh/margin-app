#if DEBUG
import Foundation
import MarginCore

/// Convert to Text fixture (ADR-027): two handwritten-looking words on page 1, and a stand-in for Vision that
/// "reads" them as "garden party", so the UI test doesn't depend on the simulator's text recognition (the real
/// path is covered by `ConvertToTextTests` in MarginCore). Never enabled in a user's library.
@MainActor enum ConvertTextFixture {
    static var enabled: Bool { TestHooks.current.convertText }
    /// Inside the rectangle `ConvertToTextUITests` lassoes (the same area as the reflow fixture).
    static let words: [CGRect] = [CGRect(x: 312, y: 296, width: 112, height: 34), CGRect(x: 440, y: 296, width: 104, height: 34)]

    static func seed(document: NotebookDocument) throws {
        guard enabled else { return }
        let page = document.notebook.pages[0].id
        try document.apply(.remove(try document.content(for: page).elements.map(\.id)), to: page)
        let strokes: [CanvasElement] = words.map { box in
            .stroke(.wave(x: Float(box.minX), y: Float(box.midY), count: 28, step: Float(box.width) / 27,
                          height: Float(box.height) * 0.4, frequency: 0.9, color: .inkBlue, width: 2.5))
        }
        try document.apply(.add(strokes), to: page)
        try document.save()
    }

    /// The fixture's reading of `selection`, after a pause long enough to cancel it once the sheet has slid in. nil when the fixture
    /// is off: the sheet then runs real recognition.
    static func recognize(_ selection: [CanvasElement]) async throws -> HandwritingConversion.Outcome? {
        guard enabled else { return nil }
        try await Task.sleep(for: .milliseconds(2500))
        let read = [IndexedWord(text: "garden", rect: words[0]), IndexedWord(text: "party", rect: words[1])]
        return HandwritingConversion.outcome(selection, lines: read)
    }
}
#endif
