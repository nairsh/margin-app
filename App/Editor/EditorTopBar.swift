import MarginCore
import SwiftUI

#if os(iOS)
/// The iPad workspace's toolbar: title menu, the tools of the person's saved layout, then undo, redo, pages, share and
/// more. Share and More are slots so their popovers can change on their own.
///
/// Figma: V3.5/EditorToolbar `117:1017`, material Flat. Leading (sidebar, Home | title menu) stays put; the tools
/// scroll when the window is narrow; trailing (undo, redo | pages, share, more) stays pinned. Finger drawing and
/// Add Page moved to "…"; sync status shows in the sidebar footer. Focus is the last regular-width action.
struct iPadEditorTopBar<Share: View, More: View>: View {
    @Environment(\.mWidthClass) private var workspaceSize
    @Environment(\.mWindowButtons) private var windowButtons
    let editor: EditorState
    let session: AppSession
    @Binding var showPages: Bool
    var insertImage: () -> Void
    /// The open document's commands (library and editor), for the title menu.
    let commands: CommandHandlers
    @ViewBuilder var share: () -> Share
    @ViewBuilder var more: () -> More
    /// The options popover of a tool tapped again.
    @State private var optionsTool: EditorTool?
    /// N9 Customize toolbar: the saved layout (`ToolbarLayout.stored`) and the sheet.
    @Environment(\.toolbarLayout) private var toolbarLayout
    @State private var customizeToolbar = false
    @State private var barWidth: CGFloat = 0
    @State private var toolsWidth: CGFloat = 0
    @Environment(\.workspaceChrome) private var chrome

    var body: some View {
        HStack(spacing: 0) {
            leading
                // With two or more documents the tab row is in the window's corner instead.
                .padding(.leading, chrome?.showsTabs == true ? 0 : windowButtons)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    Spacer(minLength: 4)
                    // Its Add page button: a new page after the current one, in that page's template.
                    iPadCustomizableTools(editor: editor, layout: ToolbarLayout(toolbarLayout.wrappedValue),
                                          toolsWidth: toolsWidth, optionsTool: $optionsTool, insertImage: insertImage,
                                          addPage: { editor.addPage(after: editor.currentPageID, templates: session.shared.templates) })
                    Spacer(minLength: 4)
                }
                .frame(minWidth: toolsWidth)
            }
            .contextMenu {
                // N9 entry beside N10's "Customize Toolbar…": right-click / long-press on the tools.
                Button("Customize Toolbar…", systemImage: "slider.horizontal.3") { customizeToolbar = true }
                    .accessibilityIdentifier("customizeToolbarMenuItem")
            }
            .sheet(isPresented: $customizeToolbar) { CustomizeToolbarSheet(presentingWidth: barWidth).environment(\.toolbarLayout, toolbarLayout).windowSheet() }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { toolsWidth = $0 }
            trailing
        }
        .padding(.horizontal, 10)
        .frame(height: 56).frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { barWidth = $0 }
        .editorToolbarSurface()
        .editorToolbarElement(editor)
        .showsRequestedToolOptions(editor, in: $optionsTool)
    }

    private var leading: some View {
        HStack(spacing: 0) {
            // With the sidebar showing, its own hide button and All Documents do these jobs (and the tools need the room).
            if let chrome, chrome.sidebarHidden {
                SidebarAndHomeButtons(chrome: chrome)
                MToolbarDivider()
            }
            // R1: with the tab row showing, the tabs carry the title and the active tab's chevron opens this menu.
            if chrome?.showsTabs != true {
                let selecting = editor.tool == .lasso && !editor.selection.isEmpty
                DocumentTitleMenu(title: editor.document.notebook.title, subtitle: chrome?.location ?? "",
                                  pdf: editor.document.notebook.pages.contains { $0.pdfBacking != nil },
                                  handlers: commands, compact: workspaceSize == .compact || barWidth < 1100 || selecting,
                                  showsTitle: !(selecting && barWidth < 1100))
            }
        }
        .fixedSize()
    }

    private var trailing: some View {
        let status = session.shared.syncStatus(notebook: editor.document.notebook.id)
        return HStack(spacing: 0) {
            // B6: with the sidebar folded away the sync footer is hidden; a sync error keeps its status button
            // here, opening the same sync menu (Sync Now, Restore from Backup…, recovered notebooks). The workspace draws
            // the menu (LibraryWorkspace) so it sits above the pages and its scrim covers the whole window.
            if status.isError, let chrome, chrome.sidebarHidden {
                ToolbarSyncStatusButton(shared: session.shared, notebookID: editor.document.notebook.id, openMenu: chrome.openSyncMenu)
            }
            UndoButton(editor: editor)
            RedoButton(editor: editor, showsButton: workspaceSize != .compact)
            if workspaceSize != .compact {
                MToolbarDivider()
                PagesButton(showPages: $showPages)
                share()
            }
            more()
            if session.split == nil && workspaceSize != .compact {
                MToolbarDivider()
                WSToolButton(symbol: "arrow.up.left.and.arrow.down.right", label: "Enter Focus Mode", width: 36, height: 36,
                             iconAsset: "EditorToolbarFocus") {
                    session.setFocusMode(true)
                }
                .accessibilityIdentifier("toolbarFocusModeButton")
            }
        }
        .fixedSize()
    }
}
#else
/// The Mac editor's toolbar: title menu, undo, redo, the tools (pen▾, highlighter, eraser, lasso, shapes, text, image,
/// more tools), three quick colours and three widths, then add page, pages, share and more. Add, Share and More are
/// slots so their popovers can change on their own.
///
/// Figma: V3.5/MacToolbar `119:1271`, 52 pt on `surface/window`: title menu (title ▾ over location · edited) |
/// flexible space | undo, redo · tools, colours, widths · | flexible space | pages, share, more. Flat 28 pt items
/// separated by hairlines, no capsules. One layout, never swapped (swapping recreates the menus and closes them):
/// the tools scroll when the window is narrow and the quick colours and widths show when there's room.
struct MacEditorTopBar<Add: View, Share: View, More: View>: View {
    let editor: EditorState
    let session: AppSession
    @Binding var showPages: Bool
    @Binding var trayExpanded: Bool
    var insertImage: () -> Void
    var askAI: () -> Void
    var showHistory: () -> Void
    /// The open document's commands (library and editor), for the title menu.
    let commands: CommandHandlers
    @ViewBuilder var add: () -> Add
    @ViewBuilder var share: () -> Share
    @ViewBuilder var more: () -> More
    @State private var lassoOptions = false
    @State private var laserOptions = false
    @State private var barWidth: CGFloat = 0
    @State private var toolsWidth: CGFloat = 0
    @Environment(\.workspaceChrome) private var chrome

    private var usesColour: Bool { ![.eraser, .lasso, .laser].contains(editor.tool) }
    private var usesWidth: Bool { ![.lasso, .laser, .text, .sticky].contains(editor.tool) }

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                if let chrome, chrome.sidebarHidden {
                    Color.clear.frame(width: 64, height: 1)   // the traffic lights
                    SidebarAndHomeButtons(chrome: chrome)
                    separator.padding(.horizontal, 4)
                }
                DocumentTitleMenu(title: editor.document.notebook.title, subtitle: barWidth < 880 ? "" : chrome?.location ?? "",
                                  pdf: false, handlers: commands, compact: barWidth < 880)
            }
            .fixedSize()
            Spacer(minLength: 6)
            HStack(spacing: 2) {
                UndoButton(editor: editor)
                RedoButton(editor: editor, showsButton: barWidth >= 800)
            }
            .fixedSize()
            separator
            ScrollView(.horizontal, showsIndicators: false) {
                tools(quick: barWidth >= 840)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { toolsWidth = $0 }
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .frame(maxWidth: toolsWidth > 0 ? toolsWidth : nil)
            separator
            Spacer(minLength: 6)
            trailing.fixedSize()
        }
        .padding(.leading, 14).padding(.trailing, 10)
        .frame(height: MPlatformMetrics.current.toolbarHeight).frame(maxWidth: .infinity)
        .editorToolbarSurface()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { barWidth = $0 }
        .background { Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()) }
        .editorToolbarElement(editor)
    }

    /// Figma: the 1 × 18 pt `border/separator` hairline between Mac toolbar groups.
    private var separator: some View {
        Rectangle().fill(DS.token.borderSeparator).frame(width: 1, height: 18).accessibilityHidden(true)
    }

    private var divider: some View {
        Rectangle().fill(DS.token.borderSubtle).frame(width: 1, height: 16).padding(.horizontal, 6)
    }

    // MARK: Centre: tools | colours | widths

    private func tools(quick: Bool) -> some View {
        HStack(spacing: 2) {
            HStack(spacing: 2) {
                penButton
                // The tray has its own `toolHighlighter` cell.
                tool(.highlighter, id: "barHighlighter")
                tool(.eraser)
                tool(.lasso).popover(isPresented: $lassoOptions, arrowEdge: .bottom) { LassoPanel(editor: editor) }
                tool(.shapes, label: "Shapes")
                tool(.text)
                // Insert image is a command, not a mode: it never becomes the selected tool.
                WSToolButton(symbol: "photo", label: "Insert Image", action: insertImage).accessibilityIdentifier("insertImageButton")
                // Sticky notes and the laser live in the More Tools menu; while one is in use it shows here too.
                if editor.tool == .sticky { tool(.sticky) }
                if editor.tool == .laser {
                    tool(.laser).popover(isPresented: $laserOptions, arrowEdge: .bottom) { LaserPanel(editor: editor) }
                }
                moreTools
            }
            .fixedSize(horizontal: true, vertical: false)
            // N3: while the lasso holds a selection, its actions ("N selected", Colour, Duplicate,
            // Move to page) replace the dimmed quick colours and widths. The canvas EditMenu has them too.
            if editor.tool == .lasso && !editor.selection.isEmpty {
                divider
                SelectionToolbarActions(editor: editor, fit: quick ? .labelled : .icons)
            } else if quick {
                divider
                colours.opacity(usesColour ? 1 : 0.35).disabled(!usesColour)
                divider
                widths.opacity(usesWidth ? 1 : 0.35).disabled(!usesWidth)
            }
        }
    }

    /// A tool clicked while selected opens its options: the tray or a panel.
    private func reopen(_ tool: EditorTool) {
        switch tool {
        case .lasso: lassoOptions = true
        case .laser: laserOptions = true
        case .shapes, .text: break
        default: withAnimation(DS.motion.quick) { trayExpanded.toggle() }
        }
    }

    /// Pen with a caret: picks the pen; clicked again it opens or closes the pen tray (pen, pencil, widths, colour panel).
    private var penButton: some View {
        let writing = editor.tool == .pen || editor.tool == .pencil
        return Button {
            if writing { reopen(editor.tool) } else { select(.pen) }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: editor.tool == .pencil ? "pencil" : "pencil.tip").font(.system(size: DS.workspace.toolGlyph))
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
                    .rotationEffect(.degrees(writing && trayExpanded ? 180 : 0))
            }
            .foregroundStyle(writing ? DS.token.accentBlue : DS.token.textPrimary)
            .frame(width: 40, height: DS.workspace.tool.height)
        }
        .buttonStyle(WSToolStyle(selected: writing))
        .help(writing ? (trayExpanded ? "Hide pen options" : "Show pen options") : "Pen (P)")
        .accessibilityLabel("Pen").accessibilityIdentifier("toolWriting")   // the tray has its own `toolPen` cell
        .accessibilityValue(editor.chromeToolValue(editor.tool == .pencil ? .pencil : .pen))
        .accessibilityAddTraits(writing ? .isSelected : [])
        .accessibilityHint(writing ? "Shows or hides pen options" : "")
    }

    private func tool(_ tool: EditorTool, label: String? = nil, id: String? = nil) -> some View {
        WSToolButton(symbol: tool.symbol, label: label ?? tool.label, selected: editor.tool == tool, shortcut: tool.shortcutLabel) {
            if editor.tool == tool { reopen(tool) } else { select(tool) }
        }
        .accessibilityIdentifier(id ?? tool.identifier)
        .accessibilityValue(editor.chromeToolValue(tool))
    }

    private func select(_ tool: EditorTool) {
        withAnimation(DS.motion.quick) { editor.selectTool(tool) }
    }

    /// Sticky notes, laser, audio and Margin's study and AI tools, in one menu.
    private var moreTools: some View {
        let audio = editor.audio
        let recording = audio.recordingSince != nil
        return MMenu {
            Button("Sticky Note", systemImage: "note.text") { select(.sticky) }.accessibilityIdentifier("menuSticky")
            Button("Laser Pointer", systemImage: "laser.burst") { select(.laser) }.accessibilityIdentifier("menuLaser")
            Toggle(isOn: Binding(get: { editor.shapeTool }, set: { _ in editor.toggleShapeSnap() })) { Label("Snap Drawn Shapes", systemImage: "pencil.tip.crop.circle") }
                .accessibilityIdentifier("shapeToolButton")
            Divider()
            Button(recording ? "Stop Recording" : "Record Audio", systemImage: recording ? "stop.circle.fill" : "mic") { audio.toggleRecording() }
                .accessibilityIdentifier("recordButton")
            Button("Show Recordings\(audio.recordings.isEmpty ? "" : " (\(audio.recordings.count))")", systemImage: "waveform") { audio.showList = true }
                .accessibilityIdentifier("recordingsButton")
            Divider()
            if session.library.showsAI {
                Button("Ask AI", systemImage: "sparkles", action: askAI).accessibilityIdentifier("askAIButton")
            }
            Button("Version History", systemImage: "clock.arrow.circlepath", action: showHistory).accessibilityIdentifier("versionHistoryButton")
        } label: {
            Image(systemName: recording ? "record.circle" : "ellipsis.circle").font(.system(size: DS.workspace.toolGlyph))
                .foregroundStyle(recording ? DS.token.docPdf : DS.token.textPrimary)
                .frame(width: DS.workspace.tool.width, height: DS.workspace.tool.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(MPressStyle()).fixedSize()
        .help(recording ? "Recording… More tools" : "More tools").accessibilityLabel("More tools").accessibilityIdentifier("accessoriesMenu")
    }

    private var colours: some View {
        HStack(spacing: 2) {
            ForEach(Array(editor.quickColours.enumerated()), id: \.offset) { index, color in
                let selected = usesColour && editor.toolbarInkColor == color
                Button { editor.toolbarInkColor = color; editor.textDraft?.color = color } label: {
                    Circle().fill(color.swiftUIColor).frame(width: 14, height: 14)
                        .overlay(MSwatchEdge(ink: color, width: 0.5))
                        .padding(2.5)
                        .overlay(Circle().strokeBorder(selected ? DS.token.accentBlue : .clear, lineWidth: 1.5))
                        .frame(width: 22, height: DS.workspace.tool.height)
                }
                .buttonStyle(WSToolStyle())
                .help("\(color.name) ink").accessibilityLabel("\(color.name) ink")
                .accessibilityIdentifier("barColour\(index)").accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private var widths: some View {
        HStack(spacing: 2) {
            ForEach(Array(editor.tool.widthPresets.enumerated()), id: \.offset) { index, width in
                let selected = usesWidth && editor.width == width
                let name = ["Thin", "Medium", "Thick"][index]
                Button { editor.width = width } label: {
                    Capsule().fill(selected ? DS.token.accentBlue : DS.token.textPrimary)
                        .frame(width: 12, height: CGFloat(index * 2 + 2))
                        .frame(width: 22, height: DS.workspace.tool.height)
                }
                .buttonStyle(WSToolStyle(selected: selected))
                .help("\(name) width").accessibilityLabel("\(name) width")
                .accessibilityValue("\(String(format: "%.1f", width)) points").accessibilityIdentifier("barWidth\(index)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    // MARK: Right: add page, pages, share, more (and sync status)

    private var trailing: some View {
        let status = session.shared.syncStatus(notebook: editor.document.notebook.id)
        return HStack(spacing: 2) {
            // Frame M1 shows no sync state while all is well; offline, iCloud full and other problems keep the indicator
            // (and banners) so sync trouble is never silent.
            if status != .synced && status != .off {
                SyncIndicator(shared: session.shared, notebookID: editor.document.notebook.id, onChrome: true)
                    .frame(width: 28, height: 28)
                    .buttonStyle(MToolButtonStyle(size: .compact))
            }
            add()
            PagesButton(showPages: $showPages)
            share()
            more()
        }
    }
}
#endif

// MARK: - Shared by both bars

/// Shown while the sidebar is hidden.
private struct SidebarAndHomeButtons: View {
    let chrome: WorkspaceChrome
    var body: some View {
        MToolButton(symbol: "sidebar.left", label: "Show sidebar", action: chrome.toggleSidebar)
            .accessibilityIdentifier("toggleSidebarButton")
        MToolButton(symbol: "house", label: "Home", action: chrome.home).accessibilityIdentifier("libraryHomeButton")
    }
}

private struct UndoButton: View {
    let editor: EditorState
    var body: some View {
        MToolButton(symbol: "arrow.uturn.backward", label: "Undo", shortcut: "⌘Z") { editor.undo() }
            .disabled(!editor.document.canUndo).paneShortcut("z", modifiers: .command).accessibilityIdentifier("undoButton")
    }
}

private struct RedoButton: View {
    let editor: EditorState
    /// A narrow bar has no room for it; ⇧⌘Z keeps working.
    let showsButton: Bool
    var body: some View {
        if showsButton {
            MToolButton(symbol: "arrow.uturn.forward", label: "Redo", shortcut: "⇧⌘Z") { editor.redo() }
                .disabled(!editor.document.canRedo).paneShortcut("z", modifiers: [.command, .shift]).accessibilityIdentifier("redoButton")
        } else {
            Button("Redo") { editor.redo() }.paneShortcut("z", modifiers: [.command, .shift]).hidden().frame(width: 0)
        }
    }
}

private struct PagesButton: View {
    @Binding var showPages: Bool
    var body: some View {
        MToolButton(symbol: "square.grid.2x2", label: "Pages", isActive: showPages) {
            showPages.toggle()
        }
        .accessibilityIdentifier("pageSidebarButton")
    }
}

private extension View {
    func editorToolbarSurface() -> some View {
        background(DS.token.surfaceWindow)
            .overlay(alignment: .bottom) { Rectangle().fill(DS.token.borderSeparator).frame(height: 1) }
    }
    /// The bar as one element for UI tests and VoiceOver, with ⌘F: Find in Document lives in the title menu, and the
    /// Mac menu bar's item doesn't bind the key.
    func editorToolbarElement(_ editor: EditorState) -> some View {
        accessibilityElement(children: .contain).accessibilityIdentifier("editorToolbar")
            .background {
                Button("Find in Document") { editor.openFind() }.paneShortcut("f", modifiers: .command).hidden()
            }
    }
}

extension EditorState {
    /// What VoiceOver reads for the selected tool: only the settings that tool uses.
    func chromeToolValue(_ tool: EditorTool) -> String {
        guard self.tool == tool else { return "" }
        switch tool {
        case .pen, .pencil, .shapes, .highlighter: return "\(color.name), \(String(format: "%.1f", width)) points"
        case .eraser: return "\(String(format: "%.1f", width)) points"
        case .lasso: return ""
        case .text, .sticky: return "\(Int(fontSize)) point text"
        case .laser: return laserLine ? "Line" : "Dot"
        }
    }

    /// The three colour slots of the tools row and tray: the tool's favourites, and a colour picked from the panel
    /// stays visible and selected in place of the last slot.
    var quickColours: [ColorRGBA] {
        #if os(iOS)
        let palette = tool == .eraser ? favorites(for: .pen) : favorites
        let color = toolbarInkColor
        #else
        let palette = favorites
        let color = self.color
        #endif
        var slots = Array(palette.prefix(3))
        if !slots.contains(color) { if slots.count < 3 { slots.append(color) } else { slots[2] = color } }
        return slots
    }
}

/// iPad: a tool's options in a popover under its button (N2, T2a, T2b, and `ToolPopup` for the tools without a frame).
struct ToolOptionsPopover: ViewModifier {
    let editor: EditorState
    let tool: EditorTool
    @Binding var shown: EditorTool?
    func body(content: Content) -> some View {
        #if os(iOS)
        content.popover(isPresented: Binding(get: { shown == tool }, set: { if !$0 { shown = nil } })) {
            ToolPopover(editor: editor, tool: tool).presentationCompactAdaptation(horizontal: .sheet, vertical: .popover)
                .background { OptionsTapThrough.InPopover() }
        }
        // One tap switches to another tool while options are open. Without this the tap only closed them.
        .overlay {
            if let open = shown, open != tool {
                OptionsTapThrough {
                    shown = nil
                    withAnimation(DS.motion.quick) { editor.selectTool(tool) }
                }
                .accessibilityHidden(true)   // the button under it is the control
            }
        }
        #else
        content
        #endif
    }
}

#if os(iOS)
/// Lies over a tool button while another tool's options are open. A popover takes every touch outside it, except on the views
/// it is told to let through; a SwiftUI button has no view of its own to name there, so this one stands in for it.
private struct OptionsTapThrough: UIViewRepresentable {
    let action: () -> Void
    func makeUIView(context: Context) -> Target { Target() }
    func updateUIView(_ view: Target, context: Context) { view.action = action }

    private static let targets = NSHashTable<Target>.weakObjects()
    private static let popovers = NSHashTable<UIPopoverPresentationController>.weakObjects()
    /// The buttons and the popover come on screen in no fixed order.
    private static func update() {
        for popover in popovers.allObjects {
            let window = popover.presentingViewController.view.window
            popover.passthroughViews = targets.allObjects.filter { $0.window != nil && $0.window === window }
        }
    }

    final class Target: UIView {
        var action: () -> Void = {}
        init() {
            super.init(frame: .zero)
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap)))
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        @objc private func tap() { action() }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { OptionsTapThrough.targets.add(self) } else { OptionsTapThrough.targets.remove(self) }
            OptionsTapThrough.update()
        }
    }

    /// Behind the popover's content.
    struct InPopover: UIViewRepresentable {
        func makeUIView(context: Context) -> UIView { let view = Probe(); view.isUserInteractionEnabled = false; return view }
        func updateUIView(_ view: UIView, context: Context) {}

        private final class Probe: UIView {
            override func didMoveToWindow() { super.didMoveToWindow(); find() }
            override func layoutSubviews() { super.layoutSubviews(); find() }
            private func find() {
                guard window != nil else { return }
                let controller = sequence(first: self as UIResponder, next: \.next).lazy.compactMap { $0 as? UIViewController }.first
                // A sheet in a narrow window.
                guard let popover = controller?.activePresentationController as? UIPopoverPresentationController else { return }
                OptionsTapThrough.popovers.add(popover)
                OptionsTapThrough.update()
            }
        }
    }
}
#endif
