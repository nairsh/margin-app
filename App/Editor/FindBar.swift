import MarginCore
import SwiftUI

// Figma: 139:74421 (✓ 3.5·T4 · iPad — Search in document); the bar is 139:74427 (Find bar).

/// In-document find on regular width (V3.5 phase 5d). Sits under the toolbar: query field with "2 of 5", previous
/// and next, the All / Handwriting / Typed chips and Done. Compact width keeps `NotebookSearch`.
/// The matches and their order live in MarginCore (`DocumentFind`); this view runs the search and shows them.
struct FindBar: View {
    @Bindable var editor: EditorState
    let session: AppSession
    let dismiss: () -> Void
    @State private var error: String?

    private var pageOrder: [UUID] { editor.document.notebook.pages.map(\.id) }

    var body: some View {
        HStack(spacing: 10) {
            MSearchField(text: $editor.find.query, prompt: "Find in document", identifier: "findField",
                         autofocus: editor.findTakesFocus, onSubmit: { step(1) },
                         count: countLabel, countIdentifier: "findCount", focusRequest: editor.findFocusRequest,
                         inlineFind: true)
                .frame(maxWidth: .infinity)
            MToolButton(symbol: "chevron.up", label: "Previous match", shortcut: "⇧⌘G") { step(-1) }
                .disabled(editor.find.matches.isEmpty).accessibilityIdentifier("findPrevious")
            MToolButton(symbol: "chevron.down", label: "Next match", shortcut: "⌘G") { step(1) }
                .disabled(editor.find.matches.isEmpty).accessibilityIdentifier("findNext")
            MSegmented(items: FindScope.allCases.map {
                MSegmented<FindScope>.Item(id: $0, title: $0.title, identifier: "findScope_\($0.rawValue)")
            }, selection: scopeBinding)
            Button("Done") { dismiss() }
                .buttonStyle(.mPlain).accessibilityIdentifier("findDone")
        }
        .padding(.leading, 14).padding(.trailing, 12).padding(.vertical, 8)
        .background(DS.token.surfaceWindow)
        .overlay(alignment: .bottom) { Rectangle().fill(DS.token.borderSeparator).frame(height: 1) }
        .accessibilityElement(children: .contain).accessibilityIdentifier("findBar")
        .background { shortcuts }
        .task(id: "\(editor.find.query)-\(session.shared.searchState)") { await run() }
        // Another find UI (compact bar, sidebar) draws its own highlight: these matches go with the bar.
        .onDisappear { editor.clearFindMatches() }
    }

    /// "2 of 5" once there is a query; "Search failed" when the search itself failed.
    private var countLabel: String? {
        if error != nil { return "Search failed" }
        return editor.find.query.isEmpty ? nil : editor.find.countText
    }

    /// ⌘G, ⇧⌘G, ⇧Return and Esc. Zero-size and hidden from VoiceOver: they only carry the keys.
    private var shortcuts: some View {
        VStack {
            Button { step(1) } label: { EmptyView() }.paneShortcut("g", modifiers: .command)
            Button { step(-1) } label: { EmptyView() }.paneShortcut("g", modifiers: [.command, .shift])
            Button { step(-1) } label: { EmptyView() }.paneShortcut(.return, modifiers: .shift)
            Button { dismiss() } label: { EmptyView() }.paneShortcut(.cancelAction)
        }
        .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
    }

    private var scopeBinding: Binding<FindScope> {
        Binding(get: { editor.find.scope }, set: { scope in
            editor.find.setScope(scope)
            if let hit = editor.find.current { editor.showFindMatch(hit) } else { editor.searchHit = nil }
            announce()
        })
    }

    private func step(_ delta: Int) {
        guard let hit = editor.find.move(by: delta) else { return }
        editor.showFindMatch(hit)
        announce()
    }

    /// VoiceOver hears the count and place whenever it changes ("Match 2 of 5, page 1").
    private func announce() {
        AccessibilityNotification.Announcement(editor.find.announcement(pageOrder: pageOrder)).post()
    }

    /// Debounced search of this notebook: every match, per source, so scope chips and counts are complete
    /// (`SearchIndex.find`). Only a new query or an opened result moves the reader, not an edit or
    /// indexing progress (`DocumentFind.place`).
    private func run() async {
        let query = editor.find.query
        do {
            try await Task.sleep(for: .milliseconds(150))
            let results = try await session.shared.search.find(query, notebookID: editor.document.notebook.id)
            try Task.checkCancellation()
            error = nil
            if editor.find.update(results, pageOrder: pageOrder) {
                if let hit = editor.find.current { editor.showFindMatch(hit, scrolls: editor.find.scrollsToCurrent) } else { editor.searchHit = nil }
                if !query.isEmpty { announce() }
            }
        } catch is CancellationError {} catch { self.error = "Search isn't working right now. Try again." }
    }
}

/// "Also on page 3 (3 matches)": floats over the page when the current match's page has no other matches (T4).
struct FindHint: View {
    let text: String
    var body: some View {
        Text(text).mText(.caption).foregroundStyle(DS.token.textSecondary)
            .padding(.horizontal, 12).frame(height: 28)
            .background(DS.token.surfaceRaised, in: RoundedRectangle(cornerRadius: DS.radius.card))
            .overlay(RoundedRectangle(cornerRadius: DS.radius.card).strokeBorder(DS.token.borderSeparator, lineWidth: 1))
            .accessibilityIdentifier("findHint")
    }
}
