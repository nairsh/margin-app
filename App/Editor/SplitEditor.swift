import MarginCore
import SwiftUI

/// Figma: ✓ 3.5·N12 iPad split view `136:40723`, ✓ 3.5-M5 Mac PDF + notebook split `129:2970`.
/// Two existing `EditorView`s side by side under one paired tab: a draggable divider with a grip, a
/// `MPaneHeader` floating at the top of each pane, and each pane's own page pill (drawn by its editor).
/// The focused side carries the accent PaneHeader ring and the 2 pt (3 pt in Increase Contrast) active
/// edge along the top of its canvas; the other side is never dimmed. Each pane keeps its own undo
/// history, scroll and zoom (its own `EditorState`), and document/page/selection/canvas commands act on
/// the active pane because `AppSession.editor` is the active pane's editor. ⌘⌥←/→ moves between panes.
struct SplitEditorView: View {
    let session: AppSession
    let sidebarHidden: Bool
    let chromeFor: (UUID) -> WorkspaceChrome
    /// The tab row's "+": the new notebook opens like any other tab.
    let newTab: () -> Void
    @State private var totalWidth: CGFloat = 0
    /// Where the divider was when the drag began.
    @GestureState private var dragStart: CGFloat?
    @State private var dividerMenu = false
    @Environment(\.mMetrics) private var metrics
    @Environment(\.mStroke) private var stroke

    private var split: SplitLayout? { session.split }

    var body: some View {
        Group {
            if let split, let left = session.splitEditor(for: .left), let right = session.splitEditor(for: .right) {
                VStack(spacing: 0) {
                    if session.openTabs.count >= 2 {
                        V35TabRow(session: session, commands: chromeFor(split.activeID).documentCommands, newTab: newTab)
                            .zIndex(1)   // over the pages, which glide
                    }
                    GeometryReader { proxy in
                        let fraction = split.fraction(forTotalWidth: Double(proxy.size.width))
                        let leftWidth = max(0, proxy.size.width * CGFloat(fraction) - 4)
                        HStack(spacing: 0) {
                            pane(.left, editor: left, split: split, toolbar: SplitToolbar(width: proxy.size.width, edge: .topLeading))
                                .frame(width: leftWidth)
                                .zIndex(split.activeSide == .left ? 1 : 0)   // its toolbar reaches over the other pane
                            divider(totalWidth: proxy.size.width, split: split)
                                .frame(width: 8)
                            pane(.right, editor: right, split: split, toolbar: SplitToolbar(width: proxy.size.width, edge: .topTrailing))
                                .frame(maxWidth: .infinity)
                                .zIndex(split.activeSide == .right ? 1 : 0)
                        }
                        .overlay(alignment: .leading) {
                            grip(totalWidth: proxy.size.width, split: split).offset(x: leftWidth + 4 - Self.gripWidth / 2)
                        }
                        .coordinateSpace(.named(Self.space))
                        .environment(\.mWindowButtons, 0)   // the tab row above has the window's corner
                        .onChange(of: proxy.size.width) { _, width in totalWidth = width }
                        .task { totalWidth = proxy.size.width }
                    }
                }
                .background(DS.token.surfaceWindow.ignoresSafeArea())
                .background {
                    // ⌘⌥← / ⌘⌥→ moves between panes (coverage report, split accessibility spec).
                    Button("Activate left pane") { session.activateSplitPane(.left) }
                        .keyboardShortcut(.leftArrow, modifiers: [.command, .option]).hidden()
                    Button("Activate right pane") { session.activateSplitPane(.right) }
                        .keyboardShortcut(.rightArrow, modifiers: [.command, .option]).hidden()
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("splitEditor")
            }
        }
    }

    /// One side: the existing editor view for that document, with its PaneHeader and (when active) edge.
    private func pane(_ side: SplitSide, editor: EditorState, split: SplitLayout, toolbar shared: SplitToolbar) -> some View {
        let active = split.activeSide == side
        let summary = session.library.summary(split.id(for: side))
        let toolbar = metrics.toolbarHeight
        return ZStack(alignment: .top) {
            EditorView(editor: editor, session: session, publishesCommands: active, showsToolTray: false,
                       splitToolbar: metrics.isMac ? nil : shared)
                .id(editor.document.notebook.id)
                .environment(\.workspaceChrome, chromeFor(split.id(for: side)))
            if active {
                DS.token.paneActiveEdge
                    .frame(height: stroke.paneEdgeWidth)
                    .frame(maxWidth: .infinity)
                    .padding(.top, toolbar)
                    .accessibilityHidden(true)
            }
            MPaneHeader(title: summary?.title ?? editor.document.notebook.title,
                        pdf: summary?.hasPDF == true,
                        isActive: active,
                        identifier: side == .left ? "paneHeader_left" : "paneHeader_right",
                        kindName: summary?.hasPDF == true ? "PDF" : "Notebook") {
                CommandMenuContent(layout: CommandMenus.split, handlers: session.splitCommands)
            }
            .padding(.top, toolbar + 10)
            .onTapGesture { session.activateSplitPane(side) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // No content shape: it would cut the shared toolbar's touches off at this pane's edge.
        .simultaneousGesture(TapGesture().onEnded { session.activateSplitPane(side) })
    }

    private static let space = "splitPanes"
    /// As wide as a finger needs without taking much of the pages beside it.
    private static let gripWidth: CGFloat = 32

    /// Over both pages, around the pill: a tap opens the split menu, a double tap makes both sides equal, a drag resizes.
    /// VoiceOver has the same as actions of the divider.
    private func grip(totalWidth: CGFloat, split: SplitLayout) -> some View {
        Color.clear.frame(width: Self.gripWidth, height: 64).contentShape(Rectangle())
            .gesture(resize(totalWidth: totalWidth, split: split))
            .simultaneousGesture(TapGesture(count: 2).onEnded { session.split?.divideEvenly() }
                .exclusively(before: TapGesture().onEnded { dividerMenu = true }))
            .popover(isPresented: $dividerMenu, arrowEdge: .leading) {
                MMenuPanel(identifier: "splitDividerMenu") { CommandMenuContent(layout: CommandMenus.split, handlers: session.splitCommands) }
                    .presentationCompactAdaptation(.popover)
            }
            .accessibilityHidden(true)
    }

    private func resize(totalWidth: CGFloat, split: SplitLayout) -> some Gesture {
        let place = totalWidth * CGFloat(split.fraction(forTotalWidth: Double(totalWidth)))
        return DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.space))
            .updating($dragStart) { _, start, _ in start = start ?? place }
            .onChanged { value in
                guard totalWidth > 0 else { return }
                let start = dragStart ?? place
                session.split?.setDivider(x: Double(start + value.translation.width), totalWidth: Double(totalWidth))
            }
    }

    /// The 8 pt divider with its grip pill (N12: a 4 × 44 grip centred in the divider). Drag to resize;
    /// VoiceOver adjusts it in 5 % steps. Neither pane goes below the model's minimum width.
    private func divider(totalWidth: CGFloat, split: SplitLayout) -> some View {
        ZStack {
            DS.token.borderSeparator.frame(width: 1)
            Capsule().fill(DS.token.textSecondary).frame(width: 4, height: 44)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DS.token.surfaceWindow)
        .contentShape(Rectangle())
        .gesture(resize(totalWidth: totalWidth, split: split))
        .accessibilityElement()
        .accessibilityLabel("Split divider")
        .accessibilityValue("\(Int((split.fraction(forTotalWidth: Double(totalWidth)) * 100).rounded())) percent")
        .accessibilityIdentifier("splitDivider")
        .accessibilityAdjustableAction { direction in
            var next = split
            let step = 0.05
            let current = split.fraction(forTotalWidth: Double(totalWidth))
            next.setDividerFraction(current + (direction == .increment ? step : -step),
                                    totalWidth: Double(totalWidth))
            session.split = next
        }
        .accessibilityAction(named: "Swap Sides") { session.swapSplitSides() }
        .accessibilityAction(named: "Make Both Sides Equal") { session.split?.divideEvenly() }
        .accessibilityAction(named: "Unsplit into Two Tabs") { session.unsplit() }
    }
}

/// Figma: V3.5/Tab Split state — iPad `118:1002` (299 × 36), Mac `118:1059` (240 × 28), in the N12 tab
/// row (`136:41840`) and the frame M5 tab strip. One paired tab for the two split documents: an icon and a
/// title for each with a close button of its own (the other document then fills the window), and a chevron on iPad opening
/// the split menu.
struct MSplitTab: View {
    /// Wider than drawn: Figma has one close button for both.
    static func width(mac: Bool) -> CGFloat { mac ? 264 : 340 }

    let session: AppSession
    let commands: CommandHandlers
    @Environment(\.mMetrics) private var metrics

    private var titles: (String, String)? {
        guard let split = session.split else { return nil }
        return (title(split.leftID), title(split.rightID))
    }
    private func title(_ id: UUID) -> String { session.library.summary(id)?.title ?? "Notebook" }

    /// One document of the pair: its icon, its name and its "×", half of the room, so both names always show.
    private func half(_ id: UUID, _ side: SplitSide, mac: Bool) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: mac ? 4 : 6) {
                MDocIcon(pdf: session.library.summary(id)?.hasPDF == true, size: mac ? 14 : 16).foregroundStyle(DS.token.textSecondary)
                Text(title(id)).mText(mac ? .macBodyEmphasised : .navigationEmphasised)
                    .foregroundStyle(DS.token.textPrimary)
                    .lineLimit(1).truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityHidden(true)
            Button { session.closeTab(id) } label: {
                Image(systemName: "xmark").font(.system(size: mac ? 9 : 11, weight: .semibold))
                    .foregroundStyle(DS.token.textSecondary)
                    .frame(width: mac ? 20 : 32, height: mac ? 20 : 32)
                    .mHitOutset()
            }
            .buttonStyle(MPressStyle())
            .accessibilityLabel("Close \(title(id))")
            .accessibilityIdentifier("closeSplitTab_\(side.rawValue)")
        }
    }

    var body: some View {
        let mac = metrics.isMac
        let shape = RoundedRectangle(cornerRadius: mac ? 6 : 9)
        HStack(spacing: mac ? 6 : 8) {
            if let split = session.split {
                half(split.leftID, .left, mac: mac)
                DS.token.borderSeparator.frame(width: 1, height: 16).accessibilityHidden(true)
                half(split.rightID, .right, mac: mac)
                if !mac {
                    MMenu {
                        CommandMenuContent(layout: CommandMenus.split, handlers: session.splitCommands)
                    } label: {
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                            .foregroundStyle(DS.token.textSecondary)
                            .frame(width: 28, height: 32).mHitOutset()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Split menu")
                    .accessibilityIdentifier("splitTabMenuButton")
                }
            }
        }
        .padding(.leading, mac ? 8 : 10).padding(.trailing, 4)
        .frame(width: Self.width(mac: mac), height: mac ? 28 : 44)
        .background(shape.fill(DS.token.surfaceRaised)
            .overlay(shape.strokeBorder(DS.token.borderSubtle))
            .shadow(color: .black.opacity(0.08), radius: 0.75, y: 1)
            .padding(.vertical, mac ? 0 : 4))
        .contentShape(Rectangle())
        .contextMenu { CommandMenuContent(layout: CommandMenus.split, handlers: session.splitCommands) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(titles.map { "\($0.0) and \($0.1), split tab" } ?? "Split tab")
        .accessibilityValue("split tab")
        .accessibilityAddTraits(.isSelected)
        .accessibilityIdentifier("splitTab")
    }
}

private extension AppSession {
    /// The split menu (N12 `136:40753`): Swap, 50 / 50, Unsplit, Close left, Close right.
    var splitCommands: CommandHandlers {
        var h = CommandHandlers()
        h.add(.unsplit) { self.unsplit() }
        h.add(.swapSplitSides) { self.swapSplitSides() }
        h.add(.splitEvenly) { self.split?.divideEvenly() }
        // Like the "×" beside each name: the document's tab closes too. Unsplit keeps both tabs.
        h.add(.closeLeftSplitSide) { if let split = self.split { self.closeTab(split.leftID) } }
        h.add(.closeRightSplitSide) { if let split = self.split { self.closeTab(split.rightID) } }
        return h
    }
}

/// iPad split view (N12): one toolbar over both panes, working on the active side. The active pane's editor draws it as
/// wide as both panes (its sheets, menus and page state are that editor's own); the other pane keeps the space free.
struct SplitToolbar {
    let width: CGFloat
    /// The window edge this pane touches.
    let edge: Alignment
}
