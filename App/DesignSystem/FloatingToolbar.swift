import MarginCore
import SwiftUI

// Figma: V3.5/FloatingToolbar `118:1459` — the focus-mode toolbar (phase 6, prototype #1: docking).
// One glass pill in four dock states: a drag grip, the editor's tools (pen, highlighter, eraser,
// lasso, shapes), the quick colours, undo/redo and the focus-exit button. Docking, minimising and
// the drag grip's menu are the drag alternatives for VoiceOver (accessibility actions below).

/// The floating toolbar itself. The same tool buttons and options pop-ups as the editor toolbar
/// (`iPadEditorTopBar`, `MacEditorTopBar`), on the glass material; `dock` picks the axis (top / leading / trailing) or
/// the minimised pill.
struct MFloatingToolbar: View {
    @Bindable var editor: EditorState
    let dock: FocusDock
    /// How much of the tools shows, along the dock's axis, when the window is too small for all: the rest scrolls.
    var toolsLength: CGFloat? = nil
    /// Drag translation owned by the overlay that positions this toolbar.
    @Binding var drag: CGSize
    var onDragEnded: (CGSize) -> Void
    var onDock: (FocusDock) -> Void
    var onExpand: () -> Void
    var onExit: () -> Void

    @State private var optionsTool: EditorTool?
    @Environment(\.mMetrics) private var metrics

    private var vertical: Bool { dock == .leading || dock == .trailing }
    private var usesColour: Bool { ![.eraser, .lasso, .laser].contains(editor.tool) }

    var body: some View {
        Group {
            if dock == .minimised { minimised } else { expanded.showsRequestedToolOptions(editor, in: $optionsTool) }
        }
        .padding(vertical ? .vertical : .horizontal, Self.endPadding)
        .padding(vertical ? .horizontal : .vertical, 8)
        .mGlass(in: RoundedRectangle(cornerRadius: 30))
        .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
        .animation(DS.motion.standard, value: dock)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Floating toolbar, \(dock.dockName)")
        .accessibilityValue(dock.rawValue)
        .accessibilityIdentifier("floatingToolbar")
    }

    // MARK: Expanded (the full pill, along its dock axis)

    private static let endPadding: CGFloat = 14, dividerLength: CGFloat = 17
    /// The grip along the dock's axis: its dots, and the gap to the tools.
    private static func gripLength(vertical: Bool, isMac: Bool) -> (dots: CGFloat, gap: CGFloat) {
        isMac ? (44, 0) : (vertical ? 14 : 16, 10)
    }
    /// What the pill needs besides its tools: the room at its ends, the grip, a divider and Exit (44).
    static func lengthWithoutTools(vertical: Bool, isMac: Bool) -> CGFloat {
        let grip = gripLength(vertical: vertical, isMac: isMac)
        return 2 * endPadding + grip.dots + grip.gap + dividerLength + 44
    }

    private var expanded: some View {
        axis {
            grip
            if let toolsLength {
                ScrollView(vertical ? .vertical : .horizontal, showsIndicators: false) { axis { tools } }
                    .frame(width: vertical ? nil : toolsLength, height: vertical ? toolsLength : nil)
            } else { tools }
            divider
            MToolButton(symbol: "arrow.down.right.and.arrow.up.left", label: "Exit Focus Mode") { onExit() }
                .accessibilityIdentifier("exitFocusModeButton")
        }
    }

    @ViewBuilder private var tools: some View {
        toolButton(.pen)
        toolButton(.highlighter)
        toolButton(.eraser)
        toolButton(.lasso)
        toolButton(.shapes)
        divider
        if metrics.isMac { colours } else { presets }
        divider
        MToolButton(symbol: "arrow.uturn.backward", label: "Undo", shortcut: "⌘Z") { editor.undo() }
            .disabled(!editor.document.canUndo).undoShortcut()
            .accessibilityIdentifier("undoButton")
        MToolButton(symbol: "arrow.uturn.forward", label: "Redo", shortcut: "⇧⌘Z") { editor.redo() }
            .disabled(!editor.document.canRedo).undoShortcut(redo: true)
            .accessibilityIdentifier("redoButton")
    }

    /// The same buttons the editor toolbar renders: selecting a tool, and
    /// a second tap on the selected pen, highlighter or eraser opening its options pop-up.
    private func toolButton(_ tool: EditorTool) -> some View {
        let chosen = editor.isChosen(tool)
        return MToolButton(symbol: tool.symbol, label: tool.label, iconAsset: metrics.isMac ? nil : tool.iconAsset, isActive: chosen,
                           shortcut: String(tool.shortcut).uppercased(), showsOptions: chosen && !metrics.isMac) {
            if chosen {
                optionsTool = optionsTool == tool ? nil : tool
            } else {
                editor.selectTool(tool)
            }
        }
        .accessibilityIdentifier(tool.identifier)
        .accessibilityValue(editor.chromeToolValue(tool))
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .modifier(ToolOptionsPopover(editor: editor, tool: tool, shown: $optionsTool))
    }

    /// The toolbar's quick colours (`MacEditorTopBar.colours`): the favourites, with the current
    /// colour kept in place of the last slot.
    private var colours: some View {
        axis {
            ForEach(Array(editor.quickColours.enumerated()), id: \.offset) { index, color in
                let selected = usesColour && editor.color == color
                Button { editor.color = color; editor.textDraft?.color = color } label: {
                    Circle().fill(color.swiftUIColor).frame(width: 20, height: 20)
                        .overlay(MSwatchEdge(ink: color, width: 0.5))
                        .overlay(Circle().strokeBorder(selected ? DS.token.accentBlue : .clear, lineWidth: 1.5))
                        .frame(width: 36, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(usesColour ? 1 : 0.35).disabled(!usesColour)
                .accessibilityLabel("\(color.name) ink")
                .accessibilityIdentifier("barColour\(index)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private var presets: some View {
        axis {
            ForEach(editor.toolbarPresetOptions.presets.prefix(4)) { preset in
                MPenPresetChip(preset: preset, selected: editor.isToolbarPresetSelected(preset),
                               highlighter: editor.presetTool == .highlighter) { editor.applyToolbarPreset(preset) }
                .frame(width: vertical ? 44 : 36)
                .accessibilityIdentifier("focusPenPreset")
            }
        }
    }

    private var divider: some View {
        // Darker than a hairline: the glass lets the page through.
        Rectangle().fill(DS.token.textTertiary)
            .frame(width: vertical ? 26 : 1, height: vertical ? 1 : 26)
            .frame(width: vertical ? 44 : Self.dividerLength, height: vertical ? Self.dividerLength : 44)
            .accessibilityHidden(true)
    }

    /// The drag grip (`118:1182`): six dots. Dragging it moves the toolbar; its menu is the
    /// same dock choices as the VoiceOver actions.
    private var grip: some View {
        let length = Self.gripLength(vertical: vertical, isMac: metrics.isMac)
        return MGripDots()
        .frame(width: vertical ? 44 : length.dots, height: vertical ? length.dots : 44)
        .padding(vertical ? .bottom : .trailing, length.gap)
        .contentShape(Rectangle())
        .gesture(dragGesture)
        .contextMenu {
            Button("Dock Left", systemImage: "sidebar.left") { onDock(.leading) }
                .accessibilityIdentifier("focusDockButton_leading").contextMenuIcon()
            Button("Dock Right", systemImage: "sidebar.right") { onDock(.trailing) }
                .accessibilityIdentifier("focusDockButton_trailing").contextMenuIcon()
            Button("Dock Top", systemImage: "arrow.up.to.line") { onDock(.horizontal) }
                .accessibilityIdentifier("focusDockButton_horizontal").contextMenuIcon()
            Button("Minimize", systemImage: "arrow.down.to.line") { onDock(.minimised) }
                .accessibilityIdentifier("focusDockButton_minimised").contextMenuIcon()
        }
        .accessibilityLabel("Drag to dock, or open the dock menu")
        .accessibilityIdentifier("floatingToolbarGrip")
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { drag = $0.translation }
            .onEnded { value in let end = value.translation; drag = .zero; onDragEnded(end) }
    }

    // MARK: Minimised (the current tool, and expand)

    private var minimised: some View {
        // Two 44 pt targets.
        HStack(spacing: metrics.isMac ? 6 : 0) {
            MToolButton(symbol: editor.tool.symbol, label: editor.tool.label, iconAsset: metrics.isMac ? nil : editor.tool.iconAsset, isActive: true) { onExpand() }
                .accessibilityIdentifier(metrics.isMac ? "tool\(editor.tool.title)" : "expandFocusToolbarButton")
                .accessibilityHint("Expands the floating toolbar")
            if metrics.isMac {
                MToolButton(symbol: "arrow.up.left.and.arrow.down.right", label: "Expand toolbar") { onExpand() }
                    .accessibilityIdentifier("expandFocusToolbarButton")
            } else {
                MToolButton(symbol: "arrow.down.right.and.arrow.up.left", label: "Exit Focus Mode") { onExit() }
                    .accessibilityIdentifier("exitFocusModeButton")
            }
        }
        .gesture(dragGesture)
    }

    @ViewBuilder private func axis<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if vertical {
            VStack(spacing: 0) { content() }
        } else {
            HStack(spacing: 0) { content() }
        }
    }
}

/// Positions `MFloatingToolbar` in the editor while focus mode is on: docked to an edge, or
/// following the grip while it is dragged. Dropping it snaps to the nearest edge
/// (`FocusDock.snap`) and the choice is remembered on this device.
struct FocusModeOverlay: View {
    @Bindable var editor: EditorState
    let session: AppSession
    @State private var drag: CGSize = .zero
    @State private var measured: CGSize? = nil

    @Environment(\.mMetrics) private var metrics
    @Environment(\.mWindowButtons) private var windowButtons

    private var state: FocusToolbarState { session.focusToolbarState }

    var body: some View {
        GeometryReader { geometry in
            // The pill is laid out at its top-leading corner and offset to the docked origin, its
            // own real size measured: `position` would measure it against the whole container.
            // While the size is unknown (the first frame) it sits hidden until it measures.
            let size = measured ?? Self.estimate(for: state.dock)
            let docked = state.dock == .minimised && !metrics.isMac
                ? CGPoint(x: max(0, geometry.size.width - size.width), y: max(0, (geometry.size.height - size.height) / 2))
                : state.origin(container: geometry.size, toolbarSize: size)
            // In a small window it would cover the window's buttons in the corner, so it stays below them.
            let room = CGSize(width: geometry.size.width, height: geometry.size.height - (windowButtons > 0 ? 40 : 0))
            let origin = windowButtons > 0 && docked.x < windowButtons + 12 ? CGPoint(x: docked.x, y: max(40, docked.y)) : docked
            Color.clear
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                .overlay(alignment: .topLeading) {
                    MFloatingToolbar(editor: editor, dock: state.dock, toolsLength: Self.toolsLength(state.dock, in: room, isMac: metrics.isMac), drag: $drag,
                                     onDragEnded: { translation in snapped(container: geometry.size, origin: origin, size: size, translation: translation) },
                                     onDock: { session.focusToolbarState.dock(to: $0) },
                                     onExpand: { session.focusToolbarState.expand() },
                                     onExit: { session.setFocusMode(false) })
                        .fixedSize()
                        .offset(x: origin.x + drag.width, y: origin.y + drag.height)
                        .opacity(measured == nil ? 0 : 1)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { measured = $0 }
                        .transition(DS.motion.pop(.topLeading))
                }
                .animation(DS.motion.standard, value: state.dock)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Floating toolbar, \(state.dock.dockName)")
        .accessibilityValue(state.dock.rawValue)
        .accessibilityIdentifier("focusModeOverlay")
        .accessibilityActions {
            Button("Dock Left") { session.focusToolbarState.dock(to: .leading) }
            Button("Dock Right") { session.focusToolbarState.dock(to: .trailing) }
            Button("Dock Top") { session.focusToolbarState.dock(to: .horizontal) }
            if state.dock == .minimised {
                Button("Expand") { session.focusToolbarState.expand() }
            } else {
                Button("Minimize") { session.focusToolbarState.minimise() }
            }
            Button("Exit Focus Mode") { session.setFocusMode(false) }
        }
    }

    private func snapped(container: CGSize, origin: CGPoint, size: CGSize, translation: CGSize) {
        let center = CGPoint(x: origin.x + size.width / 2 + Double(translation.width),
                             y: origin.y + size.height / 2 + Double(translation.height))
        let dock = FocusDock.snap(center: center, container: container, previous: state.dock)
        session.focusToolbarState.dock(to: dock)
    }

    /// nil when the whole toolbar fits, with 16 pt to spare around it.
    private static func toolsLength(_ dock: FocusDock, in container: CGSize, isMac: Bool) -> CGFloat? {
        let whole = estimate(for: dock)
        let rest = MFloatingToolbar.lengthWithoutTools(vertical: dock != .horizontal, isMac: isMac) + 16
        switch dock {
        case .horizontal: return whole.width + 16 > container.width ? max(88, container.width - rest) : nil
        case .leading, .trailing: return whole.height + 16 > container.height ? max(88, container.height - rest) : nil
        case .minimised: return nil
        }
    }

    /// Before the first measurement.
    private static func estimate(for dock: FocusDock) -> CGSize {
        switch dock {
        case .horizontal: CGSize(width: 593, height: 60)
        case .leading, .trailing: CGSize(width: 60, height: 617)
        case .minimised: CGSize(width: 122, height: 60)
        }
    }
}

/// Figma: Icon/grip `2:162`. Six dots: drag here.
struct MGripDots: View {
    var body: some View {
        VStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { _ in
                HStack(spacing: 3) {
                    ForEach(0..<2, id: \.self) { _ in Circle().fill(DS.token.textSecondary).frame(width: 2.5, height: 2.5) }
                }
            }
        }
    }
}
