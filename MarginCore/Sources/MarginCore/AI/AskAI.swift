import CoreGraphics
import Foundation

// Ask your notes, summary and outline (M7, docs/study-ai.md). Core owns the gate, retrieval, prompts and citation
// checks; the App supplies the model as an `AnswerProvider` (Foundation Models on device, or an opt-in cloud model).

/// A place in the user's notes that an answer points to.
public struct Citation: Hashable, Sendable, Codable {
    public var notebookID: UUID
    public var pageID: UUID
    /// Page points, origin top-left. nil = the whole page.
    public var rect: CGRect?
    /// The first words of what is cited, for the button that shows it.
    public var excerpt: String?

    public init(notebookID: UUID, pageID: UUID, rect: CGRect? = nil, excerpt: String? = nil) {
        self.notebookID = notebookID
        self.pageID = pageID
        self.rect = rect
        self.excerpt = excerpt
    }
}

/// One piece of note text given to the model.
public struct Passage: Hashable, Sendable {
    /// 1-based; the prompt shows it as `[n]`.
    public var number: Int
    public var text: String
    public var citation: Citation
}

/// What the model may read: passages in priority order, under the character budget.
public struct AIContext: Hashable, Sendable {
    public var passages: [Passage]
    /// True when the budget left text out.
    public var truncated: Bool
}

/// What the model reads from.
public enum AIScope: Hashable, Sendable {
    /// A lassoed area of one page.
    case selection(notebookID: UUID, pageID: UUID, rect: CGRect)
    case page(notebookID: UUID, pageID: UUID)
    /// `pageIDs`: the notebook's live pages in order (`Notebook.pages`).
    case notebook(notebookID: UUID, pageIDs: [UUID])
}

public enum AIRequest: Hashable, Sendable {
    case question(String)
    case summary
    case outline

    var question: String? { if case .question(let q) = self { return q } else { return nil } }
}

public struct AIAnswer: Hashable, Sendable {
    public var text: String
    public var citations: [Citation]
    /// Set by `AskAI.run`: the scope had more text than the budget, so the model didn't read all of it.
    public var truncated = false

    public init(text: String, citations: [Citation], truncated: Bool = false) {
        self.text = text
        self.citations = citations
        self.truncated = truncated
    }

    /// For a provider that answers in plain text: the `[n]` and `[n, m]` markers become citations of those passages.
    /// Unknown numbers are ignored.
    public static func fromMarkers(_ text: String, context: AIContext) -> AIAnswer {
        let byNumber = Dictionary(context.passages.map { ($0.number, $0.citation) }, uniquingKeysWith: { a, _ in a })
        var citations: [Citation] = []
        for m in text.matches(of: /\[([0-9][0-9,\s]{0,40})\]/) {
            for n in m.1.split(separator: ",").compactMap({ Int($0.trimmingCharacters(in: .whitespaces)) }) {
                if let c = byNumber[n], !citations.contains(c) { citations.append(c) }
            }
        }
        return AIAnswer(text: text, citations: citations)
    }
}

/// The model, implemented by the App. Must honour Task cancellation.
public protocol AnswerProvider: Sendable {
    /// True when the prompt leaves the device. Such a provider runs only with `AISettings.cloudAllowed`.
    var isCloud: Bool { get }
    func answer(prompt: String, context: AIContext) async throws -> AIAnswer
}

public enum AIError: Error, Equatable, Sendable {
    /// `AISettings.aiEnabled` is off.
    case disabled
    /// A cloud provider without `AISettings.cloudAllowed`.
    case cloudNotAllowed
    /// The scope has no indexed text.
    case noContext
    /// The answer cited nothing that was in the context, so it is not shown (every answer must cite a page).
    case noValidCitations
}

public enum AskAI {
    /// The only way note text reaches a provider: gate, then retrieval, prompt, provider, citation check.
    /// The gate runs first, so with AI off (or a cloud provider without consent) no note is even read.
    public static func run(_ request: AIRequest, scope: AIScope, settings: AISettings, index: SearchIndex,
                           provider: some AnswerProvider, budget: Int = AIRetrieval.defaultBudget) async throws -> AIAnswer {
        try gate(settings, isCloud: provider.isCloud)
        let context = try AIRetrieval.context(for: scope, question: request.question, index: index, budget: budget)
        guard !context.passages.isEmpty else { throw AIError.noContext }
        try Task.checkCancellation()
        let raw = try await provider.answer(prompt: AIPrompt.build(request, context: context), context: context)
        try Task.checkCancellation()
        var answer = try validate(raw, context: context)
        answer.truncated = context.truncated
        return answer
    }

    /// Throws unless AI is on and, for a cloud provider, cloud use is allowed. The App also uses it to decide
    /// whether to show AI UI at all.
    public static func gate(_ settings: AISettings, isCloud: Bool) throws {
        guard settings.aiEnabled else { throw AIError.disabled }
        guard !isCloud || settings.cloudAllowed else { throw AIError.cloudNotAllowed }
    }

    /// Keeps the citations that point into the context (same notebook and page, and a rect that overlaps the
    /// passage's when both have one), without duplicates. Refuses an answer left with none.
    static func validate(_ answer: AIAnswer, context: AIContext) throws -> AIAnswer {
        var seen: Set<Citation> = []
        let valid = answer.citations.filter { c in
            context.passages.contains { p in
                guard p.citation.notebookID == c.notebookID, p.citation.pageID == c.pageID else { return false }
                guard let a = c.rect, let b = p.citation.rect else { return true }
                return a.intersects(b)
            } && seen.insert(c).inserted
        }
        guard !valid.isEmpty else { throw AIError.noValidCitations }
        var out = answer
        out.citations = valid
        return out
    }
}

// MARK: Retrieval

public enum AIRetrieval {
    /// Characters of note text per request, about 3,000 tokens: fits a small on-device model's window.
    public static let defaultBudget = 12_000
    static let windowWords = 60
    static let maxPassages = 200
    static let rankedPages = 20

    /// Passages for the scope, from the search index (typed text, handwriting OCR and PDF text; the index must be
    /// up to date). Page and selection scopes give the page's text in reading order. A notebook with a question
    /// gives the best-matching pages first (any term, bm25), and in them the passages that hold a question word
    /// first; without a question (summary, outline), pages in order. Internal: only `AskAI.run`, behind the gate,
    /// may build a context.
    static func context(for scope: AIScope, question: String?, index: SearchIndex, budget: Int) throws -> AIContext {
        let terms = question.map(queryTerms) ?? []
        let notebookID: UUID, pages: [UUID]
        var area: CGRect?, unranked = false
        switch scope {
        case .selection(let nb, let page, let rect):
            notebookID = nb
            pages = [page]
            area = rect
        case .page(let nb, let page):
            notebookID = nb
            pages = [page]
        case .notebook(let nb, let order):
            notebookID = nb
            var ranked: [UUID] = []
            if !terms.isEmpty {
                let live = Set(order)
                var seen: Set<UUID> = []
                // Exact only: a similar (OCR-slip) hit would narrow the pages read to loose guesses (ADR-026).
                ranked = try index.search(query: terms.joined(separator: " "), notebookID: nb, limit: rankedPages, anyTerm: true, matching: .exact)
                    .compactMap(\.pageID).filter { live.contains($0) && seen.insert($0).inserted }
            }
            pages = ranked.isEmpty ? order : ranked
            unranked = ranked.isEmpty && !terms.isEmpty
        }

        var withHits: [(page: UUID, words: [IndexedWord])] = [], without: [(page: UUID, words: [IndexedWord])] = []
        var chars = 0, spare = 0, dropped = false
        for page in pages {
            // Stop reading pages once there is enough text that can't be outranked. When the search matched no page,
            // a budget's worth of non-matching text is enough too, so a 500-page notebook isn't read whole.
            if chars >= budget || withHits.count >= maxPassages || (unranked && spare > budget) { dropped = true; break }
            let bySource = try index.words(notebookID: notebookID, pageID: page)
            var words = [SearchSource.typed, .handwriting, .pdf].flatMap { bySource[$0] ?? [] }
            if let area { words = words.filter { area.intersects($0.rect) } }
            for start in stride(from: 0, to: words.count, by: windowWords) {
                let window = Array(words[start..<min(start + windowWords, words.count)])
                let hit = terms.isEmpty || window.contains { w in
                    let key = w.text.folded
                    return terms.contains { key.hasPrefix($0) }
                }
                let size = window.reduce(0) { $0 + $1.text.count + 1 }
                if hit {
                    withHits.append((page, window))
                    chars += size
                } else if spare <= budget {
                    without.append((page, window))
                    spare += size
                } else {
                    dropped = true   // already a budget of non-matching text queued behind the hits: never used
                }
            }
        }

        var passages: [Passage] = [], used = 0, truncated = dropped
        for (page, window) in withHits + without {
            var text = window.map(\.text).joined(separator: " ")
            if used + text.count > budget || passages.count >= maxPassages {
                truncated = true
                guard passages.isEmpty, budget > 0 else { break }
                text = String(text.prefix(budget))   // one huge first window still gets in, cut to the budget
            }
            let boxes = window.map(\.rect).filter { $0 != .zero }.reduce(CGRect.null) { $0.union($1) }
            passages.append(Passage(number: passages.count + 1, text: text,
                                    citation: Citation(notebookID: notebookID, pageID: page, rect: boxes.isNull ? nil : boxes, excerpt: excerpt(window.map(\.text), terms: terms))))
            used += text.count
        }
        return AIContext(passages: passages, truncated: truncated)
    }

    /// About eight words of a passage, from just before the first word the question asks for.
    static func excerpt(_ words: [String], terms: [String]) -> String? {
        let hit = words.firstIndex { word in terms.contains { word.folded.hasPrefix($0) } } ?? 0
        let start = max(0, hit - 2), shown = words[start...].prefix(8)
        guard !shown.isEmpty else { return nil }
        return (start > 0 ? "…" : "") + shown.joined(separator: " ") + (shown.endIndex < words.endIndex ? "…" : "")
    }

    /// Question words of 3+ letters, folded like the index (case and accents ignored).
    static func queryTerms(_ question: String) -> [String] {
        var seen: Set<String> = []
        return question.words.map { String($0).folded }
            .filter { $0.count >= 3 && seen.insert($0).inserted }
    }
}

// MARK: Prompts

/// Prompt text for each request. Summary and outline go through the same gate, retrieval and citation check as
/// questions; only the instructions differ.
enum AIPrompt {
    static func build(_ request: AIRequest, context: AIContext) -> String {
        let task: String
        switch request {
        case .question(let q): task = "Answer the question using only the notes below.\nQuestion: \(q)"
        case .summary: task = "Summarise the notes below in a few short paragraphs."
        case .outline: task = "Write an outline of the notes below as a nested bullet list."
        }
        let rules = """
            Use only these notes, never outside knowledge. After every statement, cite the note it comes from by its \
            number in square brackets, like [2]. If the notes don't contain the answer, say so.
            """
        let notes = context.passages.map { "[\($0.number)] \($0.text)" }.joined(separator: "\n")
        return "\(task)\n\n\(rules)\n\nNotes:\n\(notes)"
    }
}
