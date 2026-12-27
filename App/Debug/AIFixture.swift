#if DEBUG
import CoreGraphics
import Foundation
import MarginCore

/// Ask AI and spellcheck fixtures (`-MarginAIFixture YES`), only in a disposable UI-test library. Pages 2 and 3 get typed text
/// (photosynthesis, cell walls). `-MarginAIOn YES` and `-MarginSpellcheckOn YES` turn those settings on.
/// After the first index pass, page 1's handwriting OCR words become "The best seasn is autum" over its first
/// stroke (y 208–234), so spellcheck has two misspelled words without depending on real OCR.
@MainActor enum AIFixture {
    static var enabled: Bool { TestHooks.current.ai }

    static func seed(library: LibraryStore, document: NotebookDocument) throws {
        guard enabled else { return }
        for text in ["Photosynthesis turns sunlight into energy in the leaf.", "Cell walls keep plant cells firm."] {
            let page = try document.addPage()
            try document.apply(.add([.text(TextElement(frame: CGRect(x: 80, y: 85, width: 430, height: 70), text: text, fontSize: 22))]), to: page.id)
        }
        try document.save()
        try library.updateSettings {
            $0.ai.aiEnabled = TestHooks.current.aiOn
            $0.spellcheck = TestHooks.current.spellcheckOn
        }
    }

    static func seedHandwriting(search: SearchController, library: LibraryStore, notebookID: UUID) {
        guard enabled, !TestHooks.current.resume,
              let page = try? library.openNotebook(notebookID).notebook.pages.first?.id else { return }
        let words = [("The", 85.0, 40.0), ("best", 135, 50), ("seasn", 195, 70), ("is", 275, 20), ("autum", 305, 80)]
            .map { IndexedWord(text: $0.0, rect: CGRect(x: $0.1, y: 208, width: $0.2, height: 26)) }
        Task { await search.seedHandwriting(library, notebookID: notebookID, pageID: page, words: words) }
    }
}

/// UI tests only (`-MarginFakeAI YES` in a disposable test library): answers at once, citing the first and the last
/// passage. `-MarginFakeAIDelay <seconds>` holds the answer back, for the cancel test. `-MarginFakeAITooLongOnce`
/// makes the first request overflow the context window, for the retry test.
struct FakeAnswerProvider: AnswerProvider {
    static var enabled: Bool { TestHooks.current.fakeAI }
    /// Main-actor state: launch arguments override anything written back to UserDefaults.
    @MainActor private static var overflowed = false
    /// True the first time only.
    @MainActor private static func overflowFirst() -> Bool {
        defer { overflowed = true }
        return !overflowed
    }
    var isCloud: Bool { false }

    func answer(prompt: String, context: AIContext) async throws -> AIAnswer {
        let delay = TestHooks.current.fakeAIDelay
        try await Task.sleep(for: .seconds(delay > 0 ? delay : 0.3))
        if TestHooks.current.fakeAITooLongOnce, await Self.overflowFirst() {
            throw AIProviderError(message: "There's too much text for the on-device model.", contextTooLong: true)
        }
        let last = context.passages.count
        let text: String
        if prompt.hasPrefix("Summarise") { text = "These notes are about plants and cells [1]. They end with how cells stay firm [\(last)]." }
        else if prompt.hasPrefix("Write an outline") { text = "- Main idea [1]\n  - Detail [\(last)]" }
        else { text = "Your notes say this [1]." }
        return AIAnswer.fromMarkers(text, context: context)
    }
}
#endif
