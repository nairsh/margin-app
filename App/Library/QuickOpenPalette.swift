import MarginCore
import SwiftUI

/// One row of the ⌘K palette: a document or a command.
enum QuickOpenRow: Identifiable {
    case document(NotebookSummary)
    case command(CommandSpec)

    var id: String {
        switch self {
        case .document(let summary): "doc-\(summary.id)"
        case .command(let spec): "cmd-\(spec.id.rawValue)"
        }
    }
}

extension LibraryView {
    func toggleQuickOpen() { quickOpenShown = quickOpenKey.press(shown: quickOpenShown)
        #if os(iOS)
        DiagKeys.add("toggle -> \(quickOpenShown)")
        #endif
    }

    /// The ⌘K palette over the whole workspace (library or editor), with a dim backdrop that closes it.
    @ViewBuilder var quickOpenOverlay: some View {
        if quickOpenShown {
            DS.token.overlayDim.ignoresSafeArea()
                .onTapGesture { quickOpenShown = false }
                .accessibilityHidden(true)
                .transition(DS.motion.fade)
            QuickOpenPalette(notebooks: session.library.notebooks,
                             handlers: commandHandlers,
                             open: { id in quickOpenShown = false; session.openFromLibrary(id) },
                             run: { id in quickOpenShown = false; commandHandlers.run(id) },
                             close: { quickOpenShown = false })
                .padding(.top, 96).padding(.horizontal, 16)
                .frame(maxHeight: .infinity, alignment: .top)
                .transition(DS.motion.pop(.top))
        }
    }
}

/// Figma: M9 Quick Open (`140:16515`, Mac page `134:1397`). A centred 560 pt panel on `surface/raised`: the search
/// field, then Documents (exact title → recent → other titles, `QuickOpen.rankDocuments`) and Commands
/// (`CommandPalette.rank`, with shortcut hints). ↑/↓ move the selection, Return opens it, Esc closes.
struct QuickOpenPalette: View {
    let notebooks: [NotebookSummary]
    let handlers: CommandHandlers
    let open: (UUID) -> Void
    let run: (CommandID) -> Void
    let close: () -> Void

    @State private var query = ""
    @State private var selection = 0
    @FocusState private var focused: Bool
    @Environment(\.mMetrics) private var metrics

    private var documents: [NotebookSummary] { Array(QuickOpen.rankDocuments(query, in: notebooks).prefix(query.isEmpty ? 6 : 8)) }
    private var commands: [CommandSpec] {
        let available = handlers.available.subtracting([.quickOpen])
        return Array(CommandPalette.rank(query, in: AppCommands.catalog, available: available).prefix(6))
    }

    var body: some View {
        let mac = metrics.isMac
        // Once for the whole body: each ranks the entire library.
        let documents = documents, commands = commands
        let rows = documents.map(QuickOpenRow.document) + commands.map(QuickOpenRow.command)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(DS.token.textSecondary).accessibilityHidden(true)
                TextField("Search documents and commands", text: $query)
                    .textFieldStyle(.plain).mText(mac ? .headlineSmall : .headline).foregroundStyle(DS.token.textPrimary)
                    .focused($focused)
                    .submitLabel(.go)
                    .onSubmit { activate(rows) }
                    .onKeyPress(.upArrow) { move(-1, count: rows.count); return .handled }
                    .onKeyPress(.downArrow) { move(1, count: rows.count); return .handled }
                    .onKeyPress(.escape) { close(); return .handled }
                    .accessibilityLabel("Quick Open")
                    .accessibilityHint(selectionHint(count: rows.count))
                    .accessibilityIdentifier("quickOpenField")
                if HardwareKeyboard.shared.attached { Text("esc").mText(.caption).foregroundStyle(DS.token.textTertiary).accessibilityHidden(true) }
            }
            .padding(.horizontal, 16).frame(height: mac ? 44 : 52)
            Divider().overlay(DS.token.borderSeparator)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if rows.isEmpty {
                            Text(query.isEmpty ? "No documents yet" : "No matches for “\(query)”")
                                .mText(.callout).foregroundStyle(DS.token.textSecondary)
                                .frame(maxWidth: .infinity).padding(.vertical, 24)
                                .accessibilityIdentifier("quickOpenEmpty")
                        }
                        if !documents.isEmpty {
                            MSectionLabel(title: query.isEmpty ? "Recent" : "Documents").padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 4)
                        }
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            if index == documents.count && !commands.isEmpty {
                                MSectionLabel(title: "Commands").padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 4)
                            }
                            rowView(row, selected: index == selection).id(index)
                                .onTapGesture { selection = index; activate(rows) }
                        }
                    }
                    .padding(.bottom, 8)
                }
                .frame(maxHeight: 380)
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: selection) { _, new in proxy.scrollTo(new) }
            }
        }
        .frame(maxWidth: 560)
        .mPanel(cornerRadius: 14, elevation: .popover)
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(DS.token.borderSubtle))
        .background {
            // iPad hardware keyboards don't route these keys to the field's onKeyPress; the Mac uses onKeyPress first.
            Group {
                Button("Close Quick Open") { close() }.keyboardShortcut(.escape, modifiers: [])
                Button("Previous result") { move(-1, count: rows.count) }.keyboardShortcut(.upArrow, modifiers: [])
                Button("Next result") { move(1, count: rows.count) }.keyboardShortcut(.downArrow, modifiers: [])
            }
            .hidden().accessibilityHidden(true)
        }
        // Next turn: on the Mac the page behind keeps the keys otherwise, and letters pick its tools.
        .onAppear { DispatchQueue.main.async { focused = true } }
        .onChange(of: query) { selection = 0 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quickOpenPalette")
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel("Quick Open")
        // Tapping a row is the only way to open it with touch; VoiceOver activates rows as buttons, and
        // "Close Quick Open" is a custom action so the palette can be dismissed without a keyboard.
        .accessibilityAction(named: "Close Quick Open", close)
    }

    /// Tells VoiceOver what each row does and that Return opens the highlighted one.
    private func selectionHint(count: Int) -> String {
        guard count > 0 else { return "No results" }
        return "\(count) \(count == 1 ? "result" : "results"). Double-tap a row to open it; Return opens the highlighted one."
    }

    @ViewBuilder private func rowView(_ row: QuickOpenRow, selected: Bool) -> some View {
        let mac = metrics.isMac
        HStack(spacing: 10) {
            switch row {
            case .document(let summary):
                MDocIcon(pdf: summary.hasPDF, size: 18).foregroundStyle(DS.token.textSecondary).accessibilityHidden(true)
                Text(MatchHighlight.attributed(summary.title, query: query)).mText(mac ? .macBody : .body)
                    .foregroundStyle(DS.token.textPrimary).lineLimit(1)
                Spacer(minLength: 8)
                Text(summary.pagesText).mText(.caption).foregroundStyle(DS.token.textSecondary)
            case .command(let spec):
                Image(systemName: spec.symbol ?? "command").frame(width: 18).foregroundStyle(DS.token.textSecondary).accessibilityHidden(true)
                Text(spec.title).mText(mac ? .macBody : .body).foregroundStyle(DS.token.textPrimary).lineLimit(1)
                Spacer(minLength: 8)
                if HardwareKeyboard.shared.attached, let shortcut = spec.shortcut {
                    Text(shortcut.display).mText(.caption).foregroundStyle(DS.token.textTertiary)
                }
            }
        }
        // 44 pt rows on iPad (Figma draws 40): the touch target for each result.
        .padding(.horizontal, 10).frame(height: mac ? 30 : 44)
        .background(selected ? DS.token.controlSelected : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label(for: row))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(row.isDocument ? "quickOpenDocument" : "quickOpenCommand")
    }

    private func label(for row: QuickOpenRow) -> String {
        switch row {
        case .document(let s): "\(s.title), document, \(s.pagesText)"
        case .command(let spec): "\(spec.title), command\(spec.shortcut.map { ", \($0.display)" } ?? "")"
        }
    }

    private func move(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        selection = (selection + delta + count) % count
    }

    private func activate(_ rows: [QuickOpenRow]) {
        guard rows.indices.contains(selection) else { return }
        switch rows[selection] {
        case .document(let summary): open(summary.id)
        case .command(let spec): run(spec.id)
        }
    }
}

extension QuickOpenRow {
    var isDocument: Bool { if case .document = self { true } else { false } }
}
