import MarginCore
import SwiftUI

// Figma: 136:37742 (N9 Customize toolbar)

extension EnvironmentValues {
    /// The saved toolbar layout, shared by the N9 sheet and the iPad toolbar. Saved locally like `MarginHomeSections`
    /// (`MarginToolbarLayout` in the app's preferences); decoding and the rules live in MarginCore `ToolbarLayout`.
    /// The editor sets it; previews can leave it constant.
    @Entry var toolbarLayout: Binding<String> = .constant(ToolbarLayout.defaultValue)
}

/// Figma: ✓ 3.5·N9 "iPad — Customize toolbar" `136:37742`. A sheet (MSheet + MSheetHeader: Reset / Customize toolbar /
/// Done) with two rows of tiles: "In the toolbar" (each tile has a red – to remove it) and "More tools" (a green + to
/// add it). Drag a tile onto another to reorder (in the toolbar row) or to add/remove (across rows); VoiceOver gets
/// Move Up / Move Down (in the toolbar row), Add or Remove. "Select text", "Ruler" and "Zoom window" have no feature
/// behind them yet and are left out. Every change saves at once, like Customize Home; Reset restores defaults.
struct CustomizeToolbarSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.toolbarLayout) private var stored
    var presentingWidth: CGFloat = 0
    @State private var dropTarget: MarginCore.ToolbarItem?
    @State private var showsAdditional = false
    @State private var contentHeight: CGFloat = 420

    private var layout: ToolbarLayout { ToolbarLayout(stored.wrappedValue) }

    var body: some View {
        #if os(iOS)
        if presentingWidth >= 752 {
            // As tall as the tiles need, up to where it scrolls; Figma's 402 cuts the "Additional tools" row, which the frame doesn't have.
            sheet.frame(width: 720, height: min(max(420, contentHeight + 92), 640))
                .presentationSizing(.fitted)
                .presentationCornerRadius(20)
        } else {
            sheet.presentationSizing(.page)
        }
        #else
        sheet.frame(width: 720)
        #endif
    }

    private var sheet: some View {
        let layout = layout
        let suggestedItems = MarginCore.ToolbarItem.customizeSuggestions
        let removedDefaults = layout.moreTools.filter { MarginCore.ToolbarItem.defaultShown.contains($0) }
        let available = MarginCore.ToolbarItem.available
        let suggestions = (suggestedItems.filter { !layout.isEnabled($0) } + removedDefaults).filter(available)
        let additional = layout.moreTools.filter { !suggestions.contains($0) && available($0) }
        return MSheet {
            MSheetHeader(title: "Customize Toolbar", cancelTitle: "Reset", cancel: { set(ToolbarLayout()) },
                         confirmTitle: "Done", confirm: { dismiss() },
                         cancelIdentifier: "customizeToolbarReset", confirmIdentifier: "customizeToolbarDone")
        } content: {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Drag tools in, out or into another order. Choose the pens in the pen's pop-up.")
                        .mText(.callout).foregroundStyle(DS.token.textSecondary).fixedSize(horizontal: false, vertical: true)
                    MSectionLabel(title: "In the toolbar")
                    tiles(layout.shown, inToolbar: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .contain).accessibilityIdentifier("toolbarRow_inToolbar")
                    // The pens belong to the toolbar above, not to the tools below.
                    Toggle(isOn: Binding(get: { layout.showsPenPresets }, set: { visible in
                        change { $0.showsPenPresets = visible }
                    })) {
                        Text("Show pens next to the tools").mText(.callout)
                    }
                    .toggleStyle(.marginSwitch).padding(.trailing, 2)   // the switch's edge isn't cut by the scroll view
                    .accessibilityIdentifier("toolbarShowPenPresets")
                    DS.token.borderSubtle.frame(height: 1).accessibilityHidden(true)
                    MSectionLabel(title: "More tools")
                    tiles(suggestions, inToolbar: false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .contain).accessibilityIdentifier("toolbarRow_moreTools")
                    if !additional.isEmpty {
                        DisclosureGroup("Additional tools", isExpanded: $showsAdditional) {
                            tiles(additional, inToolbar: false)
                                .padding(.top, 8).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .accessibilityIdentifier("toolbarAdditionalTools")
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicatorsFlash(trigger: showsAdditional)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("customizeToolbarSheet")
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(DS.token.surfaceRaised)
        .presentationBackground(DS.token.surfaceRaised)
    }

    private func tiles(_ items: [MarginCore.ToolbarItem], inToolbar: Bool) -> some View {
        FlowLayout(spacing: 16) {
            ForEach(items) { item in tile(item, inToolbar: inToolbar) }
        }
    }

    private func set(_ layout: ToolbarLayout) {
        let value = layout.stored
        if stored.wrappedValue != value { stored.wrappedValue = value }
    }

    // MARK: Tile (Figma Tool/Pen `136:37758`: 82 × 68 window tile, radius 12, icon 22, Caption label, badge top trailing)

    private func tile(_ item: MarginCore.ToolbarItem, inToolbar: Bool) -> some View {
        let row = layout.shown
        let index = row.firstIndex(of: item) ?? 0
        let canToggle = !inToolbar || layout.shown.count > 1   // the toolbar keeps at least one item
        let toggle = { change { _ = $0.setEnabled(item, !inToolbar) } }
        return ToolTile(item: item, inToolbar: inToolbar, dropTarget: dropTarget == item, canToggle: canToggle, toggle: toggle)
            .draggable(item.rawValue)
            .dropDestination(for: String.self) { values, _ in
                guard let moved = values.first.flatMap(MarginCore.ToolbarItem.init(rawValue:)) else { return false }
                drop(moved, onto: item)
                return true
            } isTargeted: { over in
                if over { dropTarget = item } else if dropTarget == item { dropTarget = nil }
            }
            .accessibilityActions {
                if inToolbar {
                    if index > 0 { Button("Move Up") { change { _ = $0.swapInRow(item, by: -1) } } }
                    if index < row.count - 1 { Button("Move Down") { change { _ = $0.swapInRow(item, by: 1) } } }
                }
                if canToggle { Button(inToolbar ? "Remove from Toolbar" : "Add to Toolbar", action: toggle) }
            }
    }

    /// Changes the layout: in-toolbar items move within the toolbar order (landing on the target's place);
    /// a drag across rows adds or removes the item.
    private func drop(_ moved: MarginCore.ToolbarItem, onto target: MarginCore.ToolbarItem) {
        guard moved != target, MarginCore.ToolbarItem.available(moved) else { return }
        change { layout in
            let targetShown = layout.isEnabled(target)
            if layout.isEnabled(moved) != targetShown {
                layout.setEnabled(moved, targetShown)
            } else if targetShown, let index = layout.order.firstIndex(of: target) {
                layout.move(moved, to: index)
            }
        }
    }

    private func change(_ edit: (inout ToolbarLayout) -> Void) {
        var next = layout
        edit(&next)
        set(next)
    }
}

/// One tile of the N9 sheet. Icon 22 and Caption label on `surface/window`, `border/subtle`, radius 12; a 20 pt
/// badge (red – remove, green + add) overlapping the top trailing corner; 44 pt hit target around the 82 × 68 box
/// through the whole tile.
private struct ToolTile: View {
    let item: MarginCore.ToolbarItem
    let inToolbar: Bool
    let dropTarget: Bool
    let canToggle: Bool
    /// Adds the tool to the toolbar, or removes it.
    let toggle: () -> Void

    private var iconAsset: String? {
        #if os(iOS)
        switch item {
        case .pen, .highlighter, .eraser, .lasso, .shapes, .text, .image, .laser, .search:
            "CustomizeToolbar\(item.rawValue.capitalized)"
        case .addPage: "CustomizeToolbarInsertpage"
        default: nil
        }
        #else
        nil
        #endif
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.radius.card)
        VStack(spacing: 6) {
            Group {
                if let iconAsset { Image(iconAsset) }
                else { Image(systemName: item.symbol).font(.system(size: 20, weight: .regular)) }
            }
                .foregroundStyle(DS.token.textSecondary).frame(width: 22, height: 22)
                .accessibilityHidden(true)
            Text(item.title).mText(.caption).foregroundStyle(DS.token.textSecondary).lineLimit(1)
        }
        .frame(width: 82, height: 68)
        .background(DS.token.surfaceWindow, in: shape)
        .overlay(shape.strokeBorder(dropTarget ? DS.token.accentBlue : DS.token.borderSubtle, lineWidth: dropTarget ? 2 : 1))
        // The badge is scenery for VoiceOver (the tile's own Remove from Toolbar / Add to Toolbar actions and the
        // buttons' identifiers below do the work); it stays a separate element in the tree for UI tests.
        .overlay(alignment: .topTrailing) {
            Button(action: toggle) {
                Image(systemName: inToolbar ? "minus" : "plus")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(DS.token.textOnAccent)
                    .frame(width: 20, height: 20)
                    .background(inToolbar ? DS.token.accentRed : Color(red: 0x2E / 255, green: 0xB8 / 255, blue: 0x5A / 255), in: Circle())
                    .frame(width: 44, height: 44)   // 44 pt target, visually centred on the corner
                    .contentShape(Rectangle())
            }
            .buttonStyle(MPressStyle())
            .disabled(!canToggle)
            .opacity(canToggle ? 1 : 0.35)
            .offset(x: 12, y: -12)
            .accessibilityLabel(inToolbar ? "Remove \(item.title) from the toolbar" : "Add \(item.title) to the toolbar")
            .accessibilityIdentifier(inToolbar ? "toolbarTile_remove_\(item.rawValue)" : "toolbarTile_add_\(item.rawValue)")
        }
        // The tile's label and state sit on a child element (the badge is a second child), so the badge keeps its own
        // identifier and axButton type, and the tile reads as one element: title, then its state.
        .background {
            Color.clear
                .accessibilityElement()
                .accessibilityIdentifier("toolbarTile_\(item.rawValue)")
                .accessibilityLabel(item.title)
                .accessibilityValue(inToolbar ? "In the toolbar" : "In more tools")
                .accessibilityHint(inToolbar ? "Drag to reorder. Remove with its minus button or the Remove from Toolbar action." : "Add with its plus button or the Add to Toolbar action.")
        }
        .mFocusRing(shape)
    }
}

/// Wraps tiles onto as many lines as the sheet is wide (iPad: seven tiles in the first row, a second row below).
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            maxX = max(maxX, x - spacing)
        }
        return CGSize(width: min(maxX, width == .infinity ? maxX : width), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX { x = bounds.minX; y += rowHeight + spacing; rowHeight = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

#if os(iOS)
// MARK: - The iPad workspace toolbar's tools, from the saved layout

/// Figma: V3.5/EditorToolbar `117:1017` centre with N9 Customize toolbar applied. Draws the shown items of
/// `ToolbarLayout.shown` in the person's order (tools, Insert Image, Sticky Note, Laser, audio, snap shapes, history;
/// Add page and Search when added), then the N3 selection actions or the pen preset chips. Each button keeps the accessibility identifier the old fixed row gave it (`tool<Eraser>`, …),
/// so every UI test finds its button wherever the person put it.
struct iPadCustomizableTools: View {
    @Bindable var editor: EditorState
    @Environment(\.mWidthClass) private var workspaceSize
    @Environment(\.mPhoneLayout) private var phoneLayout
    @State private var showingTools = false
    @State private var showingPresets = false
    @State private var toolButtonsWidth: CGFloat = 0
    let layout: ToolbarLayout
    let toolsWidth: CGFloat
    @Binding var optionsTool: EditorTool?
    var insertImage: () -> Void
    @Environment(\.insertImageMenu) private var insertImageMenu
    var addPage: () -> Void

    /// The saved row without Recordings while there are none: it draws nothing, so it needs no room.
    private var items: [MarginCore.ToolbarItem] {
        layout.shown.filter { $0 != .recordings || !editor.audio.recordings.isEmpty }
    }
    /// The tools that fit beside the pens (at least the pen in use and its chevron); the rest go in "More tools".
    private var visibleToolLimit: Int {
        // The text controls need a divider and spacers (33) and one button (44), also with the pens switched off.
        let hasText = phoneLayout || items.contains { $0 == .text || $0 == .sticky }
        let reserved: Double = hasText ? 77 : layout.showsPenPresets ? 69 : 8
        guard phoneLayout else {
            return ToolbarLayout.fittingTools(items.count, width: toolsWidth, tool: 46, reserved: reserved,
                                              maximum: workspaceSize == .compact ? (toolsWidth < 370 ? 4 : 7) : nil)
        }
        // In a row of their own, as many as fit beside "More tools", which also has the tools that aren't in the toolbar.
        return min(items.count, ToolbarLayout.fittingTools(items.count + (toolsOutside.isEmpty ? 0 : 1), width: toolsWidth, tool: 46, reserved: reserved))
    }
    /// The width of the tool buttons, "More tools" included.
    private var toolRowWidth: CGFloat {
        let limit = visibleToolLimit
        return CGFloat(hiddenItems.isEmpty ? limit : limit + 1) * 46
    }

    /// Behind "More tools": what the row has no room for. In a narrow window also what isn't in the toolbar, so recording,
    /// sticky notes, the laser and shape snapping are there without Customize Toolbar.
    private var hiddenItems: [MarginCore.ToolbarItem] {
        items.dropFirst(visibleToolLimit) + toolsOutside
    }
    private var toolsOutside: [MarginCore.ToolbarItem] {
        guard phoneLayout else { return [] }
        return layout.moreTools.filter { MarginCore.ToolbarItem.available($0) && ($0 != .recordings || !editor.audio.recordings.isEmpty) }
    }

    private var visiblePresets: [PenPreset] { Array(editor.toolbarPresetOptions.presets.suffix(4)) }
    /// A full-screen iPad in portrait has room for a few pens but not for all four and the "+".
    private var fittingPresets: [PenPreset] {
        guard workspaceSize != .compact else { return [] }
        let room = toolsWidth - toolRowWidth - 25 - 28   // the divider and spacers, then the chevron
        let used = editor.toolbarPresetOptions
        return ToolbarLayout.fittingPens(visiblePresets, count: Int(room / 36)) { used.matches($0) }
    }

    var body: some View {
        HStack(spacing: 2) {
            // The N9 items in the saved order. The row is stable: items never swap in or out by themselves, so a
            // tap on the selected tool always opens its pop-up at the same place.
            let items = items, limit = visibleToolLimit
            HStack(spacing: 2) {
                ForEach(items.prefix(limit)) { item in
                    itemButton(item)
                }
                let hidden = hiddenItems
                if !hidden.isEmpty {
                    // Lit while the tool in use is in there, so there is always one. Not for the pencil when the pen button stands in for it.
                    let penStandsIn = editor.tool == .pencil && items.prefix(limit).contains(.pen)
                    let toolInUseInside = !penStandsIn && hidden.contains { $0 == .shapesSnap ? editor.shapeTool : tool(for: $0) == editor.tool && !editor.shapeTool }
                    WSToolButton(symbol: "ellipsis.circle", label: "More tools", selected: toolInUseInside) { showingTools.toggle() }
                        .accessibilityIdentifier("accessoriesMenu")
                        .background {
                            // Behind this button they have no button of their own for their keys and options.
                            ForEach(hidden) { item in
                                if let tool = tool(for: item) {
                                    Button(tool.label) { editor.selectTool(tool) }.toolKeyboardShortcut(tool).hidden().accessibilityHidden(true)
                                }
                            }
                            Color.clear.modifier(ToolOptionsPopover(editor: editor, tool: editor.tool, shown: Binding(
                                get: { !showingTools && hidden.contains { tool(for: $0) == optionsTool } ? optionsTool : nil }, set: { optionsTool = $0 })))
                        }
                        // The Pencil asks for a hidden tool's options while More tools is open: that closes first.
                        .onChange(of: optionsTool) { _, tool in
                            guard showingTools, let tool, hidden.contains(where: { self.tool(for: $0) == tool }) else { return }
                            optionsTool = nil
                            run(true) { optionsTool = tool }
                        }
                        .popover(isPresented: $showingTools) {
                            LazyVGrid(columns: Array(repeating: GridItem(.fixed(44)), count: 4)) {
                                ForEach(hidden) { item in itemButton(item, inMore: true) }
                            }
                            .padding().frame(width: 244)
                            .presentationCompactAdaptation(.popover)
                        }
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { toolButtonsWidth = $0 }
            if editor.showsSelectionInToolbar && (!phoneLayout || toolsWidth - toolButtonsWidth - 33 >= 160) {
                // In a narrow row they'd be cut off: the selection's "›" menu has them all.
                divider
                // Measured: the tool buttons, the divider and the bar's 4 pt end spacers leave this much room.
                FittingSelectionToolbarActions(editor: editor, remainingWidth: toolsWidth - toolButtonsWidth - 33)
            } else if editor.tool == .text || editor.tool == .sticky && editor.rich.isEditing {
                divider
                TextFormatBar(editor: editor, room: toolsWidth - toolButtonsWidth - 33)
            } else if layout.showsPenPresets {
                divider
                if workspaceSize != .compact && toolsWidth >= toolRowWidth + 200 {
                    presetRow(visiblePresets)
                } else {
                    let pens = fittingPresets
                    // The pop-up holds the same pens, so VoiceOver reads them only there while it is open.
                    if !pens.isEmpty { presetRow(pens, showAdd: false).accessibilityHidden(showingPresets) }
                    Button { showingPresets.toggle() } label: {
                        // N16a: the pen in use when no other fits, and a chevron for the rest.
                        let options = editor.toolbarPresetOptions
                        HStack(spacing: 0) {
                            if pens.isEmpty {
                                MPenPresetMark(color: options.color, width: options.width, selected: editor.tool == editor.presetTool,
                                               highlighter: editor.presetTool == .highlighter)
                            }
                            Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(DS.token.textSecondary)
                                .frame(width: pens.isEmpty ? 12 : 28, height: 44)
                        }
                        .mHitOutset()
                    }
                    .buttonStyle(.plain)
                    .accessibilityShowsLargeContentViewer {
                        Label(editor.presetTool == .highlighter ? "Highlighter presets" : "Pen presets", systemImage: editor.presetTool.symbol)
                    }
                    .accessibilityLabel(editor.presetTool == .highlighter ? "Highlighter presets" : "Pen presets")
                    .accessibilityIdentifier("penPresetsButton")
                    .popover(isPresented: $showingPresets) {
                        VStack(alignment: .leading, spacing: 6) {
                            let all = editor.toolbarPresetOptions.presets
                            presetRow(Array(all.prefix(4)), showAdd: all.count <= 4, spacing: 6)
                            if all.count > 4 { presetRow(Array(all.dropFirst(4)), spacing: 6) }
                        }
                        .padding()
                        .presentationCompactAdaptation(.popover)
                    }
                }
            }
        }
    }

    private func presetRow(_ presets: [PenPreset], showAdd: Bool = true, spacing: CGFloat = 0) -> some View {
        let all = editor.toolbarPresetOptions.presets
        return HStack(spacing: spacing) {
            ForEach(presets) { preset in
                MPenPresetChip(preset: preset, selected: editor.isToolbarPresetSelected(preset),
                               highlighter: editor.presetTool == .highlighter) { editor.applyToolbarPreset(preset) }
                .contextMenu {
                    Button("Remove from Toolbar", systemImage: "minus.circle", role: .destructive) { editor.removeToolbarPreset(preset) }
                        .disabled(all.count <= 1)
                        .accessibilityIdentifier("toolbarPresetRemove").contextMenuIcon(destructive: true)
                }
                .accessibilityIdentifier("toolbarPenPreset_\(all.firstIndex(of: preset) ?? 0)")
            }
            if showAdd {
                Button { editor.addToolbarPreset() } label: {
                    Image(systemName: "plus").font(.system(size: 16, weight: .medium))
                        .foregroundStyle(DS.token.textSecondary)
                        .frame(width: 36, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MPressStyle())
                .mHitOutset()
                .accessibilityLabel(editor.presetTool == .highlighter ? "Add highlighter" : "Add pen")
                .accessibilityIdentifier("toolbarPenPresetAdd")
            }
        }
    }

    private var divider: some View {
        Rectangle().fill(DS.token.borderSubtle).frame(width: 1, height: 16).padding(.horizontal, 6)
    }

    @ViewBuilder private func itemButton(_ item: MarginCore.ToolbarItem, inMore: Bool = false) -> some View {
        switch item {
        case .pen, .pencil, .highlighter, .eraser, .lasso, .shapes, .text, .sticky, .laser:
            if let tool = tool(for: item) { toolButton(tool, inMore: inMore) }
        case .image:
            if let insertImageMenu {
                MMenu {
                    insertImageMenu.items(nil) { action in run(inMore, action) }
                } label: {
                    Image("EditorToolbarImage").foregroundStyle(DS.token.textSecondary)
                        .frame(width: 36 + DS.workspace.touchExtra, height: 36 + DS.workspace.touchExtra)
                }
                .buttonStyle(WSToolStyle())
                .accessibilityShowsLargeContentViewer { Label("Insert Image", image: "EditorToolbarImage") }
                .help("Insert Image").accessibilityLabel("Insert Image").accessibilityIdentifier("insertImageButton")
                .mHitOutset()
            } else {
                WSToolButton(symbol: "photo", label: "Insert Image", width: 36, height: 36, iconAsset: "EditorToolbarImage") { run(inMore, insertImage) }
                    .accessibilityIdentifier("insertImageButton")
            }
        case .shapesSnap:
            shapeSnapButton(inMore)
        case .audio:
            audioButton(inMore)
        case .recordings:
            if !editor.audio.recordings.isEmpty { recordingsButton(inMore) }
        case .versionHistory:
            historyButton(inMore)
        case .addPage:
            WSToolButton(symbol: "plus.rectangle.portrait", label: "Add page") { run(inMore, addPage) }
                .accessibilityIdentifier("addPageButton")
        case .search:
            // Find in Document (T4): the editor's title-menu command.
            WSToolButton(symbol: "magnifyingglass", label: "Find in Document") { run(inMore) { editor.openFind() } }
                .accessibilityIdentifier("notebookSearchButton")
        case .selectText, .ruler, .zoomWindow:
            EmptyView()   // coming soon: never shown
        }
    }

    /// Runs what opens something of its own. A picker, sheet or alert can't open over the More tools pop-over: close that first.
    private func run(_ inMore: Bool, _ action: @escaping () -> Void) {
        guard inMore else { action(); return }
        showingTools = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { action() }
    }

    private func tool(for item: MarginCore.ToolbarItem) -> EditorTool? { EditorTool(rawValue: item.rawValue) }

    /// A tool button with the iPad's identifiers (`toolPen`, `toolHighlighter`, …). Tapping the selected tool opens
    /// its N2 / T2a / T2b pop-up (a second tap closes it); a tool being used shows as selected.
    @ViewBuilder private func toolButton(_ tool: EditorTool, inMore: Bool) -> some View {
        // While the pencil is in use and has no button of its own in the row, the pen button stands in for it.
        let showsPencil = tool == .pen && editor.tool == .pencil && !items.prefix(visibleToolLimit).contains(.pencil)
        let chosen = editor.isChosen(tool), selected = chosen || showsPencil
        let iconAsset = showsPencil ? nil : tool.iconAsset
        let button = WSToolButton(symbol: tool.symbol, label: tool.label, selected: selected, width: 36, height: 36,
                                  selectionRing: true, iconAsset: iconAsset, showsOptions: selected, shortcut: String(tool.shortcut).uppercased()) {
            if chosen { run(inMore) { optionsTool = optionsTool == tool && !inMore ? nil : tool } }   // More shows them itself
            else {
                withAnimation(DS.motion.quick) { editor.selectTool(tool) }
                if inMore { showingTools = false }   // or the first stroke would only close it
            }
        }
        .accessibilityIdentifier(tool.identifier)
        .accessibilityValue(editor.chromeToolValue(tool))
        .accessibilityHint(chosen ? "Opens \(tool.label) options" : "")
        if inMore { button } else {
            button.modifier(ToolOptionsPopover(editor: editor, tool: tool, shown: $optionsTool))
                .background { Button(tool.label) { editor.selectTool(tool) }.toolKeyboardShortcut(tool).hidden() }
        }
    }

    private func shapeSnapButton(_ inMore: Bool) -> some View {
        Button {
            editor.toggleShapeSnap()
            if inMore { showingTools = false }   // or the first stroke would only close it
        } label: {
            Image(systemName: MarginCore.ToolbarItem.shapesSnap.symbol).font(.system(size: DS.workspace.toolGlyph))
                .foregroundStyle(editor.shapeTool ? DS.token.accentBlue : DS.token.textSecondary)
                .frame(width: DS.workspace.tool.width + DS.workspace.touchExtra, height: DS.workspace.tool.height + DS.workspace.touchExtra)
        }
        .buttonStyle(WSToolStyle(selected: editor.shapeTool, selectionRing: true))
        .help("Snap Drawn Shapes")
        .accessibilityLabel("Snap Drawn Shapes").accessibilityValue(editor.shapeTool ? "On" : "Off")
        .accessibilityIdentifier("shapeToolButton")
        .accessibilityShowsLargeContentViewer { Label("Snap Drawn Shapes", systemImage: MarginCore.ToolbarItem.shapesSnap.symbol) }
        .accessibilityAddTraits(editor.shapeTool ? .isSelected : [])
        .mHitOutset()   // 36 pt workspace tool: 44 pt hit region on iPad
    }

    private func audioButton(_ inMore: Bool) -> some View {
        let recording = editor.audio.recordingSince != nil
        // Stopping closes nothing; the microphone alert can't open over the pop-over.
        return Button { recording ? editor.audio.toggleRecording() : run(inMore) { editor.audio.toggleRecording() } } label: {
            Image(systemName: recording ? "stop.circle.fill" : "mic").font(.system(size: DS.workspace.toolGlyph))
                .foregroundStyle(recording ? DS.token.accentRed : DS.token.textSecondary)
                .frame(width: DS.workspace.tool.width + DS.workspace.touchExtra, height: DS.workspace.tool.height + DS.workspace.touchExtra)
        }
        .buttonStyle(WSToolStyle())
        .help(recording ? "Stop Recording" : "Record Audio")
        .accessibilityLabel(recording ? "Stop Recording" : "Record Audio").accessibilityIdentifier("recordButton")
        .accessibilityShowsLargeContentViewer { Label(recording ? "Stop Recording" : "Record Audio", systemImage: recording ? "stop.circle.fill" : "mic") }
        .mHitOutset()   // 36 pt workspace tool: 44 pt hit region on iPad
    }

    private func recordingsButton(_ inMore: Bool) -> some View {
        WSToolButton(symbol: "waveform", label: "Recordings", shortcut: nil) { run(inMore) { editor.audio.showList = true } }
            .accessibilityValue("\(editor.audio.recordings.count)")
            .accessibilityIdentifier("recordingsButton")
    }

    private func historyButton(_ inMore: Bool) -> some View {
        WSToolButton(symbol: "clock.arrow.circlepath", label: "Version History", shortcut: nil) {
            run(inMore) { if let id = editor.currentPageID { editor.panel = .history(id) } }
        }
        .accessibilityIdentifier("versionHistoryButton")
    }
}
#endif

#if os(iOS)
extension View {
    func toolKeyboardShortcut(_ tool: EditorTool) -> some View {
        paneShortcut(KeyEquivalent(tool.shortcut), modifiers: [])
    }
}
#endif

extension EnvironmentValues {
    /// The items under the toolbar's Insert Image button; nil where the button opens a dialog instead.
    @Entry var insertImageMenu: InsertImageMenu?
}

/// Equal for the same notebook, so a redraw of the editor doesn't redraw the toolbar for it.
struct InsertImageMenu: Equatable {
    let notebookID: UUID
    /// `place`: where the image goes; nil: the middle of the page being read. Runs a button's action through `run`, so its
    /// container can close first.
    let items: (_ place: CanvasPlace?, _ run: @escaping (@escaping () -> Void) -> Void) -> AnyView
    static func == (a: Self, b: Self) -> Bool { a.notebookID == b.notebookID }
}
