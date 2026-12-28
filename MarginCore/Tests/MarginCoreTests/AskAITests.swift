import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

/// Records every call. Answers by citing the first passage, or with `reply` when given.
private final class SpyProvider: AnswerProvider, @unchecked Sendable {
    let isCloud: Bool
    private let lock = NSLock()
    private var prompts: [String] = []
    private let reply: @Sendable (AIContext) -> AIAnswer

    init(cloud: Bool = false, reply: @escaping @Sendable (AIContext) -> AIAnswer = { c in
        AIAnswer(text: "From the notes [1].", citations: c.passages.prefix(1).map(\.citation))
    }) {
        isCloud = cloud
        self.reply = reply
    }

    var calls: [String] { lock.withLock { prompts } }

    func answer(prompt: String, context: AIContext) async throws -> AIAnswer {
        lock.withLock { prompts.append(prompt) }
        return reply(context)
    }
}

private func words(_ list: [(String, CGRect)]) -> [IndexedWord] { list.map { IndexedWord(text: $0.0, rect: $0.1) } }

/// Notebook `nb`: page p1 has typed "Chapter one" and handwriting "photosynthesis converts light energy";
/// page p2 has PDF text "mitochondria make ATP".
private struct Fixture {
    let root = testTempURL("MarginAITests")
    let nb = UUID(), p1 = UUID(), p2 = UUID()
    let index: SearchIndex

    init() throws {
        index = try SearchIndex(rootURL: root)
        try index.upsert(notebookID: nb, pageID: p1, source: .typed, hash: "t",
                         words: words([("Chapter", CGRect(x: 10, y: 10, width: 60, height: 20)), ("one", CGRect(x: 80, y: 10, width: 30, height: 20))]))
        try index.upsert(notebookID: nb, pageID: p1, source: .handwriting, hash: "h", words: words([
            ("photosynthesis", CGRect(x: 10, y: 100, width: 120, height: 20)), ("converts", CGRect(x: 140, y: 100, width: 70, height: 20)),
            ("light", CGRect(x: 220, y: 100, width: 40, height: 20)), ("energy", CGRect(x: 270, y: 100, width: 50, height: 20)),
        ]))
        try index.upsert(notebookID: nb, pageID: p2, source: .pdf, hash: "p", words: words([
            ("mitochondria", CGRect(x: 10, y: 10, width: 100, height: 12)), ("make", CGRect(x: 115, y: 10, width: 40, height: 12)),
            ("ATP", CGRect(x: 160, y: 10, width: 30, height: 12)),
        ]))
    }

    var page: AIScope { .page(notebookID: nb, pageID: p1) }
}

private extension SearchIndex {
    /// `upsert` with the words last, so fixtures read top to bottom.
    func upsert(notebookID: UUID, pageID: UUID, source: SearchSource, hash: String, words: [IndexedWord]) throws {
        try upsert(notebookID: notebookID, pageID: pageID, source: source, words: words, hash: hash)
    }
}

private let on = AISettings(aiEnabled: true), cloudOK = AISettings(aiEnabled: true, cloudAllowed: true)

// MARK: The gate

@Test func nothingIsSentWhenAIIsOff() async throws {
    let f = try Fixture()
    let local = SpyProvider(), cloud = SpyProvider(cloud: true)
    for request in [AIRequest.question("What is photosynthesis?"), .summary, .outline] {
        await #expect(throws: AIError.disabled) { try await AskAI.run(request, scope: f.page, settings: AISettings(), index: f.index, provider: local) }
        // Cloud consent alone does nothing while the master switch is off.
        await #expect(throws: AIError.disabled) {
            try await AskAI.run(request, scope: f.page, settings: AISettings(cloudAllowed: true), index: f.index, provider: cloud)
        }
        await #expect(throws: AIError.cloudNotAllowed) { try await AskAI.run(request, scope: f.page, settings: on, index: f.index, provider: cloud) }
    }
    #expect(local.calls.isEmpty && cloud.calls.isEmpty)
    #expect(AISettings() == AISettings(aiEnabled: false, cloudAllowed: false), "both off by default")

    // The gate runs before any note is read: an empty index still reports `disabled`, not `noContext`.
    let empty = try SearchIndex(rootURL: testTempURL("MarginAITests"))
    await #expect(throws: AIError.disabled) { try await AskAI.run(.summary, scope: f.page, settings: AISettings(), index: empty, provider: local) }
    await #expect(throws: AIError.noContext) { try await AskAI.run(.summary, scope: f.page, settings: on, index: empty, provider: local) }
    #expect(local.calls.isEmpty)
}

@Test func providersRunOnlyWithTheRightSwitches() async throws {
    let f = try Fixture()
    let local = SpyProvider(), cloud = SpyProvider(cloud: true)
    let answer = try await AskAI.run(.question("photosynthesis?"), scope: f.page, settings: on, index: f.index, provider: local)
    #expect(answer.citations == [Citation(notebookID: f.nb, pageID: f.p1, rect: CGRect(x: 10, y: 10, width: 310, height: 110),
                                           excerpt: "Chapter one photosynthesis converts light energy")])
    _ = try await AskAI.run(.summary, scope: f.page, settings: cloudOK, index: f.index, provider: cloud)
    #expect(local.calls.count == 1 && cloud.calls.count == 1)
    #expect(throws: AIError.disabled) { try AskAI.gate(AISettings(), isCloud: false) }
    try AskAI.gate(on, isCloud: false)
    try AskAI.gate(cloudOK, isCloud: true)
}

@Test func cancelledRequestNeverReachesTheProvider() async throws {
    let f = try Fixture()
    let spy = SpyProvider()
    let scope = f.page, index = f.index
    let result = await Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await AskAI.run(.summary, scope: scope, settings: on, index: index, provider: spy)
    }.result
    #expect(throws: CancellationError.self) { try result.get() }
    #expect(spy.calls.isEmpty)
}

@Test func answerSaysWhenTheContextWasCut() async throws {
    let f = try Fixture()
    let spy = SpyProvider()
    let all = AIScope.notebook(notebookID: f.nb, pageIDs: [f.p1, f.p2])
    #expect(try await !AskAI.run(.summary, scope: all, settings: on, index: f.index, provider: spy).truncated)
    #expect(try await AskAI.run(.summary, scope: all, settings: on, index: f.index, provider: spy, budget: 20).truncated)
}

// MARK: Retrieval

@Test func pageAndSelectionContextsCiteTheirText() throws {
    let f = try Fixture()
    let page = try AIRetrieval.context(for: f.page, question: nil, index: f.index, budget: 1_000)
    #expect(page.passages == [Passage(number: 1, text: "Chapter one photosynthesis converts light energy",
                                      citation: Citation(notebookID: f.nb, pageID: f.p1, rect: CGRect(x: 10, y: 10, width: 310, height: 110),
                                                         excerpt: "Chapter one photosynthesis converts light energy"))])
    #expect(!page.truncated)

    let lasso = AIScope.selection(notebookID: f.nb, pageID: f.p1, rect: CGRect(x: 0, y: 90, width: 400, height: 40))
    let sel = try AIRetrieval.context(for: lasso, question: nil, index: f.index, budget: 1_000)
    #expect(sel.passages.map(\.text) == ["photosynthesis converts light energy"])
    #expect(sel.passages.first?.citation.rect == CGRect(x: 10, y: 100, width: 310, height: 20))
}

@Test func notebookContextPutsMatchingPagesFirst() throws {
    let f = try Fixture()
    let all = AIScope.notebook(notebookID: f.nb, pageIDs: [f.p1, f.p2])
    let asked = try AIRetrieval.context(for: all, question: "What do mitochondria make?", index: f.index, budget: 1_000)
    #expect(asked.passages.map(\.citation.pageID) == [f.p2])
    #expect(asked.passages.first?.text == "mitochondria make ATP")
    // No match: every page in order. Summary/outline (no question): the same.
    let miss = try AIRetrieval.context(for: all, question: "zebras?", index: f.index, budget: 1_000)
    let summary = try AIRetrieval.context(for: all, question: nil, index: f.index, budget: 1_000)
    #expect(miss.passages.map(\.citation.pageID) == [f.p1, f.p2] && summary == miss)
    #expect(summary.passages.map(\.number) == [1, 2])
    // A page no longer in the notebook is never used, even when it matches.
    let trashed = try AIRetrieval.context(for: .notebook(notebookID: f.nb, pageIDs: [f.p1]), question: "mitochondria", index: f.index, budget: 1_000)
    #expect(trashed.passages.map(\.citation.pageID) == [f.p1])
    #expect(AIRetrieval.queryTerms("What do Mitochondria make? Ça va, an a") == ["what", "mitochondria", "make"])
}

@Test func contextStaysUnderTheBudget() throws {
    let root = testTempURL("MarginAITests")
    let index = try SearchIndex(rootURL: root)
    let nb = UUID(), page = UUID()
    // 200 words of 4 letters: windows of 60 words are 299 characters.
    let list = (0..<200).map { IndexedWord(text: String(format: "w%03d", $0), rect: CGRect(x: $0, y: 0, width: 1, height: 1)) }
    try index.upsert(notebookID: nb, pageID: page, source: .handwriting, hash: "x", words: list)
    let scope = AIScope.page(notebookID: nb, pageID: page)

    let full = try AIRetrieval.context(for: scope, question: nil, index: index, budget: AIRetrieval.defaultBudget)
    #expect(full.passages.map { $0.text.count } == [299, 299, 299, 99] && !full.truncated)
    let small = try AIRetrieval.context(for: scope, question: nil, index: index, budget: 700)
    #expect(small.passages.count == 2 && small.truncated)
    let tiny = try AIRetrieval.context(for: scope, question: nil, index: index, budget: 100)
    #expect(tiny.passages.map { $0.text.count } == [100] && tiny.truncated, "one oversized window is cut, never dropped")
    let none = try AIRetrieval.context(for: scope, question: nil, index: index, budget: 0)
    #expect(none.passages.isEmpty)
    // A question moves the window holding its word to the front.
    let asked = try AIRetrieval.context(for: scope, question: "w150", index: index, budget: 300)
    #expect(asked.passages.count == 1 && asked.passages.first?.text.hasPrefix("w120 ") == true)
}

// MARK: Citations

@Test func validatorKeepsOnlyCitationsFromTheContext() throws {
    let nb = UUID(), page = UUID(), other = UUID()
    let box = CGRect(x: 0, y: 0, width: 100, height: 20)
    let context = AIContext(passages: [Passage(number: 1, text: "a", citation: Citation(notebookID: nb, pageID: page, rect: box))], truncated: false)
    let good = Citation(notebookID: nb, pageID: page, rect: CGRect(x: 50, y: 10, width: 10, height: 10))
    let wholePage = Citation(notebookID: nb, pageID: page)
    let answer = AIAnswer(text: "x", citations: [
        good, Citation(notebookID: nb, pageID: other), Citation(notebookID: other, pageID: page),
        Citation(notebookID: nb, pageID: page, rect: CGRect(x: 500, y: 500, width: 1, height: 1)), wholePage, good,
    ])
    #expect(try AskAI.validate(answer, context: context).citations == [good, wholePage])
    #expect(throws: AIError.noValidCitations) {
        try AskAI.validate(AIAnswer(text: "made up", citations: [Citation(notebookID: other, pageID: other)]), context: context)
    }
    #expect(throws: AIError.noValidCitations) { try AskAI.validate(AIAnswer(text: "no sources", citations: []), context: context) }
}

@Test func answersWithoutValidCitationsAreRefused() async throws {
    let f = try Fixture()
    let liar = SpyProvider { _ in AIAnswer(text: "Trust me.", citations: [Citation(notebookID: UUID(), pageID: UUID())]) }
    await #expect(throws: AIError.noValidCitations) {
        try await AskAI.run(.question("energy"), scope: f.page, settings: on, index: f.index, provider: liar)
    }
    #expect(liar.calls.count == 1)
}

@Test func markersBecomeCitations() {
    let c1 = Citation(notebookID: UUID(), pageID: UUID()), c2 = Citation(notebookID: UUID(), pageID: UUID())
    let context = AIContext(passages: [Passage(number: 1, text: "a", citation: c1), Passage(number: 2, text: "b", citation: c2)], truncated: false)
    let answer = AIAnswer.fromMarkers("Plants use light [2]. Cells make ATP [1, 2] [9]. Not a marker [x].", context: context)
    #expect(answer.citations == [c2, c1])
    #expect(AIAnswer.fromMarkers("nothing cited", context: context).citations.isEmpty)
}

@Test func summaryAndOutlineDifferOnlyInTheirInstructions() async throws {
    let f = try Fixture()
    let spy = SpyProvider()
    for request in [AIRequest.question("What is photosynthesis?"), .summary, .outline] {
        _ = try await AskAI.run(request, scope: f.page, settings: on, index: f.index, provider: spy)
    }
    let prompts = spy.calls
    #expect(prompts.count == 3 && Set(prompts).count == 3)
    #expect(prompts.allSatisfy { $0.hasSuffix("Notes:\n[1] Chapter one photosynthesis converts light energy") })
    #expect(prompts[0].contains("Question: What is photosynthesis?"))
    #expect(prompts[1].hasPrefix("Summarise") && prompts[2].hasPrefix("Write an outline"))
}

// MARK: Search index additions

@Test func indexReturnsAPagesWordsPerSource() throws {
    let f = try Fixture()
    let p1 = try f.index.words(notebookID: f.nb, pageID: f.p1)
    #expect(p1[.typed]?.map(\.text) == ["Chapter", "one"])
    #expect(p1[.handwriting]?.last == IndexedWord(text: "energy", rect: CGRect(x: 270, y: 100, width: 50, height: 20)))
    #expect(p1[.pdf] == nil)
    #expect(try f.index.words(notebookID: f.nb, pageID: UUID()).isEmpty)
    #expect(SearchIndex.ftsQuery("light energy", anyTerm: true) == #""light"* OR "energy"*"#)
    #expect(SearchIndex.ftsQuery("light energy") == #""light"* "energy"*"#)
    #expect(try f.index.search(query: "light mitochondria", notebookID: f.nb).isEmpty)
    #expect(try Set(f.index.search(query: "light mitochondria", notebookID: f.nb, anyTerm: true).compactMap(\.pageID)) == [f.p1, f.p2])
}

// MARK: Settings

@Test @MainActor func settingsDefaultOffAndPersistPerDevice() throws {
    let store = try freshStore(), root = store.rootURL
    let file = root.appending(path: "settings.json")
    #expect(store.settings == LibrarySettings() && !store.settings.ai.aiEnabled && !store.settings.ai.cloudAllowed)
    try store.updateSettings { _ in }
    #expect(!FileManager.default.fileExists(atPath: file.path), "no change, no file")

    try store.updateSettings {
        $0.ai.aiEnabled = true
        $0.userDictionary = ["Zettelkasten", "Anki"]
    }
    #expect(try freshStore(root).settings == LibrarySettings(ai: on, userDictionary: ["Anki", "Zettelkasten"]))
    #expect(try String(decoding: Data(contentsOf: file), as: UTF8.self)
        == #"{"ai":{"aiEnabled":true,"cloudAllowed":false},"spellcheck":false,"userDictionary":["Anki","Zettelkasten"]}"#)

    // Spellcheck is off by default, saved, and missing from older files reads as off.
    try store.updateSettings { $0.spellcheck = true }
    #expect(try freshStore(root).settings.spellcheck)
    try Data(#"{"ai":{"aiEnabled":true},"userDictionary":["Anki"]}"#.utf8).write(to: file)
    #expect(try freshStore(root).settings == LibrarySettings(ai: on, userDictionary: ["Anki"], spellcheck: false))

    // Missing keys read as off; an unreadable file gives the defaults.
    try Data(#"{"ai":{"cloudAllowed":true}}"#.utf8).write(to: file)
    #expect(try freshStore(root).settings == LibrarySettings(ai: AISettings(cloudAllowed: true)))
    try Data("not json".utf8).write(to: file)
    #expect(try freshStore(root).settings == LibrarySettings())
}
