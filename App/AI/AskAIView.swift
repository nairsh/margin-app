import MarginCore
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

extension LibraryStore {
    /// Whether any AI UI may show: `AskAI.gate` for the on-device provider. Off = no button, menu item or panel.
    var showsAI: Bool { (try? AskAI.gate(settings.ai, isCloud: false)) != nil }
}

/// Ask AI about a selection, a page or the notebook: a question, Summarize or Make outline. The answer cites pages;
/// a citation chip jumps there and highlights the passage (the search highlight). Shown as an inspector: a side
/// panel in regular width, a sheet in compact width.
struct AskAIPanel: View {
    let scope: AIScope
    let editor: EditorState
    let session: AppSession
    /// The chip whose passage is marked on the page.
    @State private var shownCitation: Int?
    @State private var copied = false
    @State private var phase = Phase.idle
    @State private var task: Task<Void, Never>?
    /// The question on its way: back in the field when no answer comes, so it needn't be typed again.
    @State private var asked: String?
    @FocusState private var questionFocused: Bool
    /// VoiceOver moves to a new answer, so a user whose focus is still on the composer hears it's ready.
    @AccessibilityFocusState private var answerFocused: Bool
    @Environment(\.mPhoneLayout) private var compact

    enum Phase: Equatable {
        case idle, reading, writing, stopped
        case answer(AIAnswer, title: String)
        case failed(String)
        var running: Bool { self == .reading || self == .writing }
    }

    var body: some View {
        // Its own header, not a navigation bar: an inspector's toolbar items would merge into the editor's.
        VStack(spacing: 0) {
            HStack {
                Label("Ask AI", systemImage: "sparkles").mText(.headline)
                Spacer()
                if canClear { Button("Clear") { clear() }.buttonStyle(.mPlain).accessibilityLabel("Clear answer").accessibilityIdentifier("askAIClearButton") }
                MToolButton(symbol: "xmark", label: "Close Ask AI") { editor.askAI = nil }.accessibilityIdentifier("askAICloseButton")
            }
            .padding(.horizontal).padding(.vertical, 10)
            DS.token.borderSeparator.frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    MSegmented(items: scopeChoices, selection: scopeChoice, fillsWidth: true)
                        .disabled(phase.running)
                    Label(scopeTitle, systemImage: scopeSymbol).mText(.calloutMedium)
                        .accessibilityIdentifier("askAIScope")
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            DS.token.borderSeparator.frame(height: 1)
            composer.padding()
        }
        .font(MTextStyle.body.font).foregroundStyle(DS.token.textPrimary)
        .background(DS.token.surfaceSidebar)
        .animation(DS.motion.standard, value: phase)
        .onAppear {
            if phase == .idle, let last = editor.askAILast, last.scope == scope { phase = .answer(last.answer, title: last.title) }
        }
        .onDisappear {
            task?.cancel()
            giveQuestionBack()   // closed before the answer: the next panel has the question again
        }
        .onChange(of: phase) { _, phase in
            switch phase {
            case .reading: AccessibilityNotification.Announcement("Reading your notes").post()
            case .failed(let message): AccessibilityNotification.Announcement(message).post()
            default: break
            }
        }
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        switch phase {
        case .idle:
            Text(idleHint).foregroundStyle(DS.token.textSecondary).fixedSize(horizontal: false, vertical: true)
        case .reading, .writing:
            HStack(spacing: 10) {
                ProgressView()
                Text(phase == .reading ? "Reading your notes…" : "Writing the answer…")
                Spacer()
                Button("Cancel", role: .cancel) { cancel() }.buttonStyle(.mSecondary).accessibilityIdentifier("askAICancelButton")
            }
            .accessibilityElement(children: .contain).accessibilityIdentifier("askAIProgress")
        case .stopped:
            Label("Stopped. Nothing was kept.", systemImage: "stop.circle").foregroundStyle(DS.token.textSecondary)
                .accessibilityIdentifier("askAIStopped")
        case .failed(let message):
            // Orange only on the icon: orange text is too faint to read on white.
            Label { Text(message) } icon: { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange) }
                .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("askAIError")
        case .answer(let answer, let title):
            answerView(answer, title: title)
        }
    }

    private func answerView(_ answer: AIAnswer, title: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).mText(.headline)
            Text(Self.displayText(answer.text)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("askAIAnswer")
                .accessibilityFocused($answerFocused)
                // Set from the answer's own appearance: focus aimed at a view inserted in the same update can be dropped.
                .onAppear { answerFocused = true }
            if answer.truncated {
                Label("Some of your notes didn't fit, so this answer may miss parts. \(smallerHint)", systemImage: "scissors")
                    .mText(.footnote).foregroundStyle(DS.token.textSecondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("askAITruncated")
            }
            ViewThatFits(in: .horizontal) {
                HStack { answerButtons(answer) }
                VStack(alignment: .leading) { answerButtons(answer) }
            }
            if !answer.citations.isEmpty {
                Text("From your notes").mText(.callout).foregroundStyle(DS.token.textSecondary)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(answer.citations.enumerated()), id: \.offset) { offset, citation in chip(citation, offset: offset) }
                }
            }
        }
    }

    @ViewBuilder private func answerButtons(_ answer: AIAnswer) -> some View {
        Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
            Self.copy(Self.displayText(answer.text))
            copied = true
            AccessibilityNotification.Announcement("Copied").post()
        }
        .buttonStyle(.mSecondary).accessibilityIdentifier("askAICopyButton")
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
        Button("Insert on Page", systemImage: "text.badge.plus") {
            editor.insertText(Self.displayText(answer.text))
            uncoverPage()
        }
        .buttonStyle(.mSecondary).disabled(editor.currentPageID == nil).accessibilityIdentifier("askAIInsertButton")
    }

    private static func copy(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }

    private func chip(_ citation: Citation, offset: Int) -> some View {
        // Live page order; a page deleted since the answer gets a disabled chip.
        let number = editor.pageIndex(of: citation.pageID).map { $0 + 1 }
        let shown = shownCitation == offset && editor.searchHit != nil
        let shape = RoundedRectangle(cornerRadius: DS.radius.button)
        return Button { shownCitation = offset; jump(citation) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(number.map { "p. \($0)" } ?? "Deleted page").mText(.calloutMedium).foregroundStyle(shown ? DS.token.accentBlue : DS.token.textPrimary)
                if let excerpt = citation.excerpt {
                    Text("“\(excerpt)”").mText(.callout).foregroundStyle(DS.token.textSecondary).lineLimit(2).multilineTextAlignment(.leading)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .background(shown ? DS.token.controlSelected : DS.token.surfaceRaised, in: shape)
            .overlay(shape.strokeBorder(shown ? DS.token.accentBlue : DS.token.borderSubtle))
            .contentShape(shape)
        }
            .buttonStyle(MPressStyle()).disabled(number == nil).opacity(number == nil ? 0.5 : 1)
            .accessibilityLabel(number.map { "Source: page \($0)" } ?? "Source: a deleted page")
            .accessibilityValue(citation.excerpt ?? "").accessibilityAddTraits(shown ? .isSelected : [])
            .accessibilityIdentifier("citationChip\(offset)")
    }

    // MARK: Composer

    private var composer: some View {
        VStack(spacing: 10) {
            HStack {
                TextField("Ask about your notes", text: Binding(get: { editor.askAIQuestion }, set: { editor.askAIQuestion = $0 }))
                    .textFieldStyle(.plain).focused($questionFocused)
                    .padding(.horizontal, 12).frame(minHeight: 40)
                    .background(DS.token.surfaceRaised, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(DS.token.borderSubtle))
                    .onSubmit(ask).submitLabel(.send)
                    .accessibilityIdentifier("askAIQuestionField")
                Button(action: ask) { Image(systemName: "arrow.up.circle.fill").font(.title) }
                    .buttonStyle(.plain).foregroundStyle(canAsk ? DS.token.accentBlue : DS.token.textTertiary)
                    .disabled(!canAsk).accessibilityLabel("Ask").accessibilityIdentifier("askAISendButton")
            }
            ViewThatFits(in: .horizontal) {
                HStack { quickButtons }
                VStack(alignment: .leading) { quickButtons }
            }
            Text("Runs on this device. Your notes stay here.").mText(.caption).foregroundStyle(DS.token.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var quickButtons: some View {
        Button("Summarize", systemImage: "text.alignleft") { run(.summary, title: "Summary") }
            .buttonStyle(.mSecondary).disabled(phase.running).accessibilityIdentifier("askAISummarizeButton")
        Button("Make Outline", systemImage: "list.bullet.indent") { run(.outline, title: "Outline") }
            .buttonStyle(.mSecondary).disabled(phase.running).accessibilityIdentifier("askAIOutlineButton")
    }

    private var canAsk: Bool { !phase.running && !editor.askAIQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func ask() {
        guard canAsk else { return }
        let text = editor.askAIQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        questionFocused = false
        asked = text
        editor.askAIQuestion = ""
        run(.question(text), title: text)
    }

    // MARK: Running

    private func run(_ request: AIRequest, title: String) {
        task?.cancel()
        // No usable model: say so at once, before saving and indexing.
        let status = OnDeviceModel.status
        guard status == .available else { fail(OnDeviceModel.message(status)); return }
        phase = .reading
        shownCitation = nil
        copied = false
        let editor = editor, session = session, scope = currentScope
        task = Task {
            do {
                // Ask AI reads the search index, so unsaved ink is saved and indexed (OCR) first.
                guard await editor.saveNow() else { throw AIProviderError(message: "Your latest changes couldn't be saved, so they can't be read yet. Try again.") }
                guard let index = await session.shared.search.currentIndex(session.library) else {
                    throw AIProviderError(message: "Search isn't ready yet. Try again in a moment.")
                }
                try Task.checkCancellation()
                phase = .writing
                let answer: AIAnswer
                do {
                    answer = try await AskAI.run(request, scope: scope, settings: session.library.settings.ai, index: index, provider: AIProviders.current)
                } catch let error as AIProviderError where error.contextTooLong {
                    // The on-device window is small (about 4K tokens, shared with the answer); OCR and non-English
                    // text take more tokens per character. Once more with half the text; the answer says it was cut.
                    try Task.checkCancellation()
                    answer = try await AskAI.run(request, scope: scope, settings: session.library.settings.ai, index: index,
                                                 provider: AIProviders.current, budget: AIRetrieval.defaultBudget / 2)
                }
                try Task.checkCancellation()
                phase = .answer(answer, title: title)
                asked = nil
                editor.askAILast = (scope: self.scope, answer: answer, title: title)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                let tooLong = (error as? AIProviderError)?.contextTooLong == true
                fail(tooLong ? "There's too much text to read at once. \(smallerHint)" : Self.message(error))
            }
        }
    }

    private func cancel() {
        task?.cancel()
        task = nil
        phase = .stopped
        giveQuestionBack()
    }

    private func fail(_ message: String) {
        phase = .failed(message)
        giveQuestionBack()
    }

    private func giveQuestionBack() {
        if let asked, editor.askAIQuestion.isEmpty { editor.askAIQuestion = asked }
        asked = nil
    }

    private var canClear: Bool {
        switch phase {
        case .answer, .failed, .stopped: true
        case .idle, .reading, .writing: false
        }
    }
    private func clear() {
        phase = .idle
        editor.askAILast = nil
    }

    // MARK: What it reads

    private enum ScopeChoice { case asOpened, page, notebook }

    /// This page or the notebook, and first what the panel was opened for when that is neither: a selection, or a page
    /// that isn't on screen any more.
    private var scopeChoices: [MSegmented<ScopeChoice>.Item] {
        var items: [MSegmented<ScopeChoice>.Item] = []
        if chosen == .asOpened {
            var title = "Selection"
            if case .page = scope { title = pageNumber.map { "Page \($0)" } ?? "Deleted page" }
            items.append(.init(id: .asOpened, title: title, identifier: "askAIScope_opened"))
        }
        items.append(.init(id: .page, title: "This Page", identifier: "askAIScope_page"))
        items.append(.init(id: .notebook, title: "Notebook", identifier: "askAIScope_notebook"))
        return items
    }
    private var chosen: ScopeChoice {
        switch scope {
        case .selection: .asOpened
        case .page(_, let page): page == editor.currentPageID ? .page : .asOpened
        case .notebook: .notebook
        }
    }
    private var scopeChoice: Binding<ScopeChoice> {
        Binding(get: { chosen }, set: { choice in
            guard choice != chosen else { return }
            let notebook = editor.document.notebook
            switch choice {
            case .asOpened: break
            case .page: if let page = editor.currentPageID { editor.askAI = .page(notebookID: notebook.id, pageID: page) }
            case .notebook: editor.askAI = .notebook(notebookID: notebook.id, pageIDs: notebook.pages.map(\.id))
            }
        })
    }

    private func jump(_ citation: Citation) {
        uncoverPage()
        session.open(SearchHit(notebookID: citation.notebookID, pageID: citation.pageID, source: .typed, matchRects: citation.rect.map { [$0] } ?? []))
    }

    private func uncoverPage() {
        // The sheet covers the page. iPhone: lower it, keeping the answer. iPad ignores sheet heights, so close it;
        // reopening Ask AI shows the answer again (`askAILast`).
        #if os(iOS)
        if compact {
            if UIDevice.current.userInterfaceIdiom == .pad { editor.askAI = nil } else { editor.askAIDetent = .medium }
        }
        #endif
    }

    /// A notebook scope reads the pages as they are when the request starts.
    private var currentScope: AIScope {
        if case .notebook(let id, _) = scope { return .notebook(notebookID: id, pageIDs: editor.document.notebook.pages.map(\.id)) }
        return scope
    }


    private var pageNumber: Int? {
        let id: UUID
        switch scope {
        case .selection(_, let page, _), .page(_, let page): id = page
        case .notebook: return nil
        }
        return editor.pageIndex(of: id).map { $0 + 1 }
    }

    private var scopeTitle: String {
        switch scope {
        case .selection: "Your selection" + (pageNumber.map { " on page \($0)" } ?? "")
        case .page: pageNumber.map { "Page \($0)" } ?? "This page"
        case .notebook: "All of “\(editor.document.notebook.title)”"
        }
    }

    private var scopeSymbol: String {
        switch scope {
        case .selection: "lasso"
        case .page: "doc.text"
        case .notebook: "book.closed"
        }
    }

    private var smallerHint: String {
        switch scope {
        case .notebook: "Try a page or a selection."
        case .page: "Try a selection."
        case .selection: "Try a smaller selection."
        }
    }

    private var idleHint: String {
        switch scope {
        case .selection: "Ask a question about what you selected, or get a summary or an outline of it."
        case .page: "Ask a question about this page, or get a summary or an outline of it."
        case .notebook: "Ask a question about this notebook, or get a summary or an outline of it."
        }
    }

    // MARK: Text

    /// The answer without its `[n]` markers (the chips below show the pages). Same pattern as `AIAnswer.fromMarkers`.
    static func displayText(_ text: String) -> String {
        text.replacing(/[ \t]*\[([0-9][0-9,\s]{0,40})\]/, with: "")
    }

    static func message(_ error: Error) -> String {
        switch error {
        case let error as AIError: error.localizedDescription
        case let error as AIProviderError: error.message
        default: "Something went wrong: \(error.localizedDescription)"
        }
    }
}
