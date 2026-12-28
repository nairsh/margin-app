import MarginCore
import SwiftUI

/// The document tab row, shown only with two or more open documents. iPad (Figma R1, B9; 44 pt instead of 40, for the touch areas): a 44 pt `surface/window` row
/// above the toolbar. Mac (V3.5/MacTabStrip `119:1392`): a 36 pt strip under the toolbar with 180 pt tabs, + right
/// after the last tab and "N tabs ▾" at the trailing end. When the tabs no longer fit, the overflow lists every tab.
struct V35TabRow: View {
    let session: AppSession
    let commands: CommandHandlers
    var newTab: () -> Void = {}
    @State private var folderSheet: FolderSheetRequest?
    @State private var width: CGFloat = 0
    @Environment(\.mMetrics) private var metrics
    @Environment(\.mWindowButtons) private var windowButtons
    @Environment(\.mPhoneLayout) private var phoneLayout
    /// A narrow window shows one document at a time: the pair are two tabs there.
    private var split: SplitLayout? { phoneLayout ? nil : session.split }

    private var tabs: [NotebookSummary] {
        // In split view the pair shows as one paired tab, so neither document also gets its own tab.
        let paired: Set<UUID> = split.map { [$0.leftID, $0.rightID] } ?? []
        return session.openTabs.compactMap { id in
            paired.contains(id) ? nil : session.library.summary(id)
        }
    }

    var body: some View {
        let tabs = tabs
        let mac = metrics.isMac
        let current = session.editor?.document.notebook.id
        // The buttons after the tabs, the row's paddings, and in split view the paired tab.
        let room = Double(width) - 120 - Double(windowButtons) - (split == nil ? 0 : Double(MSplitTab.width(mac: mac)) + 4)
        let layout = TabRowLayout(count: tabs.count, room: room, hasActive: split == nil)
        let macWidth: CGFloat = tabs.count > 5 ? 124 : 180
        let overflows = mac ? CGFloat(tabs.count) * (macWidth + 4) + 120 > width : layout.overflows
        HStack(spacing: 4) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        if split != nil { MSplitTab(session: session, commands: commands) }
                        ForEach(Array(tabs.enumerated()), id: \.element.id) { index, notebook in
                            tab(notebook, index: index, width: mac ? macWidth : CGFloat(notebook.id == current ? layout.active : layout.inactive))
                                .id(notebook.id).transition(DS.motion.fade)
                        }
                        if !overflows { newButton }
                    }
                    .animation(DS.motion.standard, value: tabs.map(\.id))
                }
                .onChange(of: current) { _, id in
                    if let id { withAnimation(DS.motion.quick) { proxy.scrollTo(id) } }
                }
                // Opening a document makes a new row, which starts at its first tab.
                .task(id: "\(tabs.count) \(width)") { if let current { proxy.scrollTo(current) } }
            }
            if overflows || mac {
                if overflows { newButton }
                if mac { Spacer(minLength: 0) }
                MMenu {
                    ForEach(tabs) { notebook in
                        Button { session.open(notebook.id) } label: { Label(notebook.title, image: notebook.hasPDF ? "DocPDF" : "DocNotebook") }
                    }
                    Divider()
                    Button("Close Other Tabs") {
                        let current = session.editor?.document.notebook.id
                        for other in session.openTabs where other != current { session.closeTab(other) }
                    }
                } label: { MTabOverflowLabel(count: tabs.count) }
                .buttonStyle(.plain).fixedSize()
                .accessibilityLabel(tabs.count == 1 ? "1 tab" : "All \(tabs.count) tabs").accessibilityIdentifier("tabOverflowButton")
            }
        }
        .padding(.leading, (mac ? 10 : 12) + windowButtons).padding(.trailing, mac ? 8 : 12)
        .frame(maxWidth: .infinity, alignment: .leading).frame(height: mac ? 36 : 44)
        .background(DS.token.surfaceWindow)
        .overlay(alignment: .bottom) { if mac { DS.token.borderSeparator.frame(height: 1) } }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .accessibilityElement(children: .contain).accessibilityIdentifier("documentTabs")
        .mTypeRole(.tabRow)
        .folderSheet($folderSheet, session: session)
    }

    /// The split's own tab row takes this one's place. The menu goes first: without its tab it hung empty over the split.
    private func openInSplit(_ id: UUID) {
        #if os(iOS)
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            session.openInSplit(id)
        }
        #else
        session.openInSplit(id)
        #endif
    }

    private var newButton: some View {
        MToolButton(symbol: "plus", label: "New notebook", size: .compact, shortcut: metrics.isMac ? "⌥⌘N" : nil, action: newTab)
            .mHitOutset()
            .accessibilityIdentifier("newTabButton")
    }

    private func tab(_ notebook: NotebookSummary, index: Int, width: CGFloat) -> some View {
        let id = notebook.id
        let active = session.editor?.document.notebook.id == id
        return MTab(title: notebook.title, pdf: notebook.hasPDF, active: active, width: width,
                    identifier: "documentTab_\(id.uuidString)", closeIdentifier: "closeTab_\(id.uuidString)",
                    select: { session.open(id) }, close: { session.closeTab(id) }) {
            CommandMenuContent(layout: CommandMenus.documentTitle, handlers: commands)
        }
        .accessibilityAction(named: "Move tab left") { session.moveTab(id, to: index - 1) }
        .accessibilityAction(named: "Move tab right") { session.moveTab(id, to: index + 1) }
        .draggable(id.uuidString)
        .dropDestination(for: String.self) { values, _ in
            guard let value = values.first, let source = UUID(uuidString: value), session.openTabs.contains(source) else { return false }
            session.moveTab(source, to: index)
            return true
        }
        .contextMenu {
            Group {
                if !phoneLayout, session.split?.contains(id) != true {
                    Button("Open in Split", systemImage: "rectangle.split.2x1") { openInSplit(id) }
                        .accessibilityIdentifier("openInSplitButton")
                }
                Button("Move…", systemImage: "folder") { folderSheet = .move([id]) }
                Button("Also Show In…", systemImage: "folder.badge.plus") { folderSheet = .alsoShow(id) }
                Divider()
                Button("Move Tab Left", systemImage: "arrow.left") { session.moveTab(id, to: index - 1) }.disabled(index == 0)
                Button("Move Tab Right", systemImage: "arrow.right") { session.moveTab(id, to: index + 1) }.disabled(index == session.openTabs.count - 1)
                Divider()
                Button("Close Tab", systemImage: "xmark") { session.closeTab(id) }
                Button("Close Other Tabs", systemImage: "xmark.square") {
                    for other in session.openTabs where other != id { session.closeTab(other) }
                }.disabled(session.openTabs.count < 2)
            }.contextMenuIcon()
        }
    }
}
