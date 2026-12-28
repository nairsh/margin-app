import MarginCore
import SwiftUI

// Figma: 139:74421 (✓ 3.5·T4 · iPad — Search in document); the bar is 139:74427 (Find bar).

/// In-document find (V3.5 phase 5d). Sits under the toolbar: query field with "2 of 5", previous and next, the
/// All / Handwriting / Typed chips and Done. Where they don't fit one row, the field and Done keep the first.
/// The matches and their order live in MarginCore (`DocumentFind`); this view runs the search and shows them.
struct FindBar: View {
    @Bindable var editor: EditorState
    let session: AppSession
    let dismiss: () -> Void
    @State private var error: String?
    @State private var width: CGFloat = 0

    private var pageOrder: [UUID] { editor.document.notebook.pages.map(\.id) }

    private var hasPDF: Bool { editor.document.notebook.pages.contains { $0.pdfBacking != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            controls
            // Its line is always there, so the page doesn't move when the hint comes and goes.
            Text(editor.find.otherPagesHint(pageOrder: pageOrder) ?? " ").mText(.caption).foregroundStyle(DS.token.textSecondary)
                .lineLimit(1).accessibilityIdentifier("findHint")
                .accessibilityHidden(editor.find.otherPagesHint(pageOrder: pageOrder) == nil)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .padding(.leading, 14).padding(.trailing, 12).padding(.top, 8).padding(.bottom, 4)
        .background(DS.token.surfaceWindow)
        .overlay(alignment: .bottom) { Rectangle().fill(DS.token.borderSeparator).frame(height: 1) }
        .accessibilityElement(children: .contain).accessibilityIdentifier("findBar")
        .background { shortcuts }
        .task(id: "\(editor.find.query)-\(session.shared.searchState)") { await run() }
        // Another find UI (the sidebar) draws its own highlight: these matches go with the bar.
        .onDisappear { editor.clearFindMatches() }
    }

    private var controls: some View {
        FindBarLayout {
            MSearchField(text: $editor.find.query, prompt: "Find in document", identifier: "findField",
                         autofocus: editor.findTakesFocus, onSubmit: { step(1) },
                         count: countLabel, countIdentifier: "findCount", focusRequest: editor.findFocusRequest,
                         inlineFind: true)
            MToolButton(symbol: "chevron.up", label: "Previous match", shortcut: "⇧⌘G") { step(-1) }
                .disabled(editor.find.matches.count <= 1).accessibilityIdentifier("findPrevious")
            MToolButton(symbol: "chevron.down", label: "Next match", shortcut: "⌘G") { step(1) }
                .disabled(editor.find.matches.count <= 1).accessibilityIdentifier("findNext")
            MSegmented(items: FindScope.offered(hasPDF: hasPDF, chosen: editor.find.scope).map {
                MSegmented<FindScope>.Item(id: $0, title: $0.title, identifier: "findScope_\($0.rawValue)")
            }, selection: scopeBinding, compactTrack: width > 0 && width < 350)
            Button("Done") { dismiss() }
                .buttonStyle(.mPlain).accessibilityIdentifier("findDone")
        }
    }

    /// "2 of 5" once there is a query; "Search failed" when the search itself failed. Nothing while the first answer is
    /// on its way: "No results" is only for a search that found none.
    private var countLabel: String? {
        if error != nil { return "Search failed" }
        if editor.find.query.isEmpty || editor.find.isWaiting && editor.find.matches.isEmpty { return nil }
        // Found through a similar word that OCR probably misread (ADR-026).
        return editor.find.countText + (editor.find.current?.isSimilar == true ? " · Similar" : "")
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

/// Field, previous, next, scope, Done in one row. Where the field would get too narrow (Ask AI open, a split pane), the
/// scope goes on a line of its own; narrower still (a phone), previous and next go there too, at its end. A `Layout`, so
/// the field stays the same view and keeps the keyboard.
private struct FindBarLayout: Layout {
    private let spacing: CGFloat = 10, minimumField: CGFloat = 220
    private let field = 0, steps = [1, 2], scope = 3

    private struct Row { var frames: [CGRect]; var size: CGSize }

    private func arrange(_ width: CGFloat?, _ subviews: Subviews) -> Row {
        var sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        func fixed(_ indices: [Int]) -> CGFloat { indices.reduce(0) { $0 + sizes[$1].width + spacing } }
        let others = subviews.indices.filter { $0 != field }
        let width = width ?? minimumField + fixed(others)
        let oneRow = width >= minimumField + fixed(others)
        let stepsBelow = !oneRow && width < minimumField + fixed(others.filter { $0 != scope })
        let row = subviews.indices.filter { oneRow || $0 != scope && !(stepsBelow && steps.contains($0)) }
        sizes[field].width = max(0, width - fixed(row.filter { $0 != field }))
        sizes[field].height = subviews[field].sizeThatFits(ProposedViewSize(width: sizes[field].width, height: nil)).height
        let height = row.map { sizes[$0].height }.max() ?? 0
        var frames = [CGRect](repeating: .zero, count: subviews.count), x: CGFloat = 0
        for index in row {
            frames[index] = CGRect(origin: CGPoint(x: x, y: (height - sizes[index].height) / 2), size: sizes[index])
            x += sizes[index].width + spacing
        }
        guard !oneRow else { return Row(frames: frames, size: CGSize(width: width, height: height)) }
        var end = width, below = sizes[scope].height
        if stepsBelow {
            below = max(below, steps.map { sizes[$0].height }.max() ?? 0)
            for index in steps.reversed() {
                end -= sizes[index].width
                frames[index] = CGRect(origin: CGPoint(x: end, y: height + 6 + (below - sizes[index].height) / 2), size: sizes[index])
            }
        }
        frames[scope] = CGRect(x: 0, y: height + 6 + (below - sizes[scope].height) / 2, width: max(0, min(end, sizes[scope].width)), height: sizes[scope].height)
        return Row(frames: frames, size: CGSize(width: width, height: height + 6 + below))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal.width.flatMap { $0.isFinite ? $0 : nil }, subviews).size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, arrange(bounds.width, subviews).frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}
