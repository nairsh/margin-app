import MarginCore
import SwiftUI

// V3.5 phase 5a: the editor's tool pop-ups (docs/UI/implementation-plan.md phase 5). Each is the content
// column of a V3.5/Popover (`MPopover`): presented in a system popover from the iPad toolbar, and in a plain
// popover from the Mac tool tray. On iPad the columns use 17 pt sides including the border,
// with 14 pt gaps between rows. `MPopover` contributes 6 pt of the vertical padding.

/// The column of a pop-up: the tool's name beside its mode switch, then its rows.
private struct ToolPopupColumn<Mode: View, Rows: View>: View {
    let title: String
    var titleStyle = MTextStyle.headline
    let modeLabel: String
    let identifier: String
    /// iPad's bottom padding; the Mac always has 10.
    var bottom: CGFloat = 9
    @ViewBuilder var mode: () -> Mode
    @ViewBuilder var rows: () -> Rows
    @Environment(\.mMetrics) private var metrics

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PopupHeader(title: title, style: titleStyle) {
                mode()
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(modeLabel)
            }
            rows()
        }
        .padding(.horizontal, metrics.isMac ? 16 : 17).padding(.top, metrics.isMac ? 8 : 9).padding(.bottom, metrics.isMac ? 10 : bottom)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - N2 Pen pop-up

/// Figma: ✓ 3.5·N2 "Pen pop-up" `135:11578`. Header (title + pen type), a live stroke preview drawn by the
/// real ink engine, the 14-colour grid plus custom colour, the tool's pen presets with Edit / Add pen,
/// the width slider (value in mm) and the pressure switch.
private struct PenPopup: View {
    @Bindable var editor: EditorState
    @State private var editingPresets = false
    /// The iPhone's tool row has no pens of its own: there they are only saved.
    @Environment(\.mPhoneLayout) private var phoneLayout
    @Environment(\.colorScheme) private var scheme
    @Environment(\.mMetrics) private var metrics

    var body: some View {
        ToolPopupColumn(title: "Pen", titleStyle: .headlineSmall, modeLabel: "Pen type", identifier: "penPopover", bottom: 11) {
            MSegmented(items: PenStyle.allCases.map {
                MSegmented.Item(id: $0, title: $0.rawValue.capitalized, identifier: "penType_\($0.rawValue)")
            }, selection: $editor.penStyle, compactTrack: !metrics.isMac)
        } rows: {
            strokePreview
            MSectionLabel(title: "Color")
            InkColourGrid(editor: editor)
            HStack {
                MSectionLabel(title: phoneLayout ? "Saved pens" : "Pens in toolbar")
                Spacer(minLength: 8)
                Button(editingPresets ? "Done" : "Edit") { editingPresets.toggle() }
                    .buttonStyle(MPressStyle())
                    .mText(.footnoteMedium).foregroundStyle(DS.token.accentBlue)
                    .mHitOutset()
                    .accessibilityLabel(editingPresets ? "Done editing pens" : "Edit pens")
                    .accessibilityHint(editingPresets ? "Stops removing pens" : phoneLayout ? "Tap a pen to remove it" : "Tap a pen to remove it from the toolbar")
                    .accessibilityIdentifier("penPresetsEdit")
            }
            presetsRow
            InkWidthSlider(editor: editor, range: 0.5...12, presets: [0.4, 0.8, 1.5])
            PopupSwitch(title: "Pressure sensitivity", isOn: $editor.pressureSensitive, identifier: "penPressure")
            ScribbleToEraseSwitch(editor: editor)
        }
    }

    /// A wavy stroke with the current colour, width and pen style, drawn by the ink engine itself
    /// (N2 note: "live stroke preview"). The pressure ramp shows what the pressure switch does.
    private var strokePreview: some View {
        let stroke = previewStroke()
        return Path(StrokeGeometry.path(for: stroke))
            .fill(editor.color.swiftUIColor)
            .offset(x: metrics.isMac ? 0 : 12, y: metrics.isMac ? 0 : 8)
            .frame(maxWidth: .infinity).frame(height: 60)
            // Ink that can't be seen on this canvas (black in dark mode, white in light) sits on the other mode's canvas.
            .background {
                RoundedRectangle(cornerRadius: DS.radius.button).fill(DS.token.surfaceCanvas)
                    .environment(\.colorScheme, (scheme == .dark) != editor.color.vanishes(onDark: scheme == .dark) ? .dark : .light)
            }
            .accessibilityHidden(true)
    }

    private func previewStroke() -> Stroke {
        let count = 96, width = metrics.isMac || phoneLayout ? 250.0 : 312, height = 24.0   // the iPad pop-up is wider
        let points = (0...count).map { i -> StrokePoint in
            let t = Float(i) / Float(count)
            let pressure: Float = editor.pressureSensitive ? Float(0.45 + 0.55 * sin(Double(t) * .pi)) : 1
            return StrokePoint(x: Float(t) * Float(width), y: Float(height / 2) + Float(sin(Double(t) * .pi * 8)) * Float(height * 0.42),
                               pressure: pressure)
        }
        return Stroke(tool: .pen, color: editor.color, width: min(editor.width, 10), points: points, penStyle: editor.penStyle)
    }

    private var presetsRow: some View {
        // On iPad 44 pt from one to the next, and a second row when the first is full. The chip is 36 pt wide.
        let cell: CGFloat = metrics.isMac ? 42 : 44
        return CellGrid(cell: CGSize(width: cell, height: 44)) {
            ForEach(editor.presets) { preset in
                MPenPresetChip(preset: preset, selected: !editingPresets && editor.currentOptions.matches(preset),
                               editing: editingPresets) {
                    if editingPresets { editor.removePreset(preset) } else { editor.applyPreset(preset) }
                }
                .accessibilityIdentifier("penPreset_\(editor.presets.firstIndex(of: preset) ?? 0)")
            }
            // Figma "Add pen": the current settings become a preset.
            Button {
                editor.addCurrentPreset()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(DS.token.textSecondary)
                    .frame(width: 34, height: 34)
                    .frame(width: 36, height: 44)
                    .contentShape(Rectangle())
                    .accessibilityHidden(true)   // the button's own label below
            }
            .buttonStyle(MPressStyle())
            .mHitOutset()   // 36 pt chip: 44 pt hit region on iPad
            .disabled(editingPresets)
            .opacity(editingPresets ? 0.4 : 1)
            .accessibilityLabel(phoneLayout ? "Save this pen" : "Add pen to the toolbar")
            .accessibilityIdentifier("penPresetAdd")
        }
        .padding(.horizontal, (36 - cell) / 2)
    }
}

// MARK: - T2a Eraser pop-up

/// Figma: ✓ 3.5·T2a "Eraser pop-up" `137:69210`. Header (title + Whole stroke / Partial), three sizes,
/// the options card (erase highlighter only, switch back to the pen) and "Clear Page N…" (confirmation,
/// undoable — see `EditorState.clearPage`).
private struct EraserPopup: View {
    @Bindable var editor: EditorState
    @State private var confirmClear = false
    @Environment(\.dismiss) private var dismiss

    private var currentPage: (id: UUID, number: Int)? {
        guard let id = editor.currentPageID,
              let index = editor.pageIndex(of: id) else { return nil }
        return (id, index + 1)
    }

    var body: some View {
        ToolPopupColumn(title: "Eraser", modeLabel: "Eraser mode", identifier: "eraserPopover") {
            MSegmented(items: [
                MSegmented.Item(id: EraserMode.stroke, title: "Whole stroke", identifier: "eraserMode_stroke"),
                MSegmented.Item(id: EraserMode.partial, title: "Partial", identifier: "eraserMode_partial"),
            ], selection: $editor[options: .eraser].eraserMode)
        } rows: {
            HStack {
                MSectionLabel(title: "Size")
                Spacer(minLength: 8)
                Text(sizeName).mText(.caption).foregroundStyle(DS.token.textSecondary)
                    .accessibilityIdentifier("eraserSizeName")
            }
            HStack(spacing: 14) {
                ForEach(Array(EditorTool.eraser.widthPresets.enumerated()), id: \.offset) { index, width in
                    let selected = editor.width == width
                    let ring: CGFloat = [6.5, 12.5, 20.5][index]
                    Button { editor.width = width } label: {
                        Circle()
                            .strokeBorder(DS.token.textSecondary, lineWidth: 1.5)
                            .frame(width: ring, height: ring)
                            .frame(width: 40, height: 40)
                            .background(selected ? DS.token.controlActive : .clear, in: Circle())
                            .contentShape(Rectangle())
                            .mHitOutset()
                    }
                    .buttonStyle(MPressStyle())
                    .accessibilityLabel("\(["Small", "Medium", "Large"][index]) eraser")
                    .accessibilityValue(inkWidthText(width))
                    .accessibilityIdentifier("eraserSize_\(["small", "medium", "large"][index])")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            PopupSwitch(title: "Erase highlighter only", isOn: $editor[options: .eraser].eraseHighlighterOnly, identifier: "eraserHighlighterOnly")
            PopupSwitch(title: "Switch back to the pen after erasing", isOn: $editor[options: .eraser].switchBackToPen, identifier: "eraserSwitchBack")
            if let page = currentPage {
                Button {
                    confirmClear = true
                } label: {
                    Text("Clear Page \(page.number)…")
                        .mText(.calloutMedium).foregroundStyle(DS.token.accentRed)
                        .padding(.vertical, 2)
                        .mHitOutset()
                }
                .buttonStyle(MPressStyle())
                .accessibilityIdentifier("eraserClearPage")
                .alert("Clear Page \(page.number)?", isPresented: $confirmClear) {
                    Button("Clear Page", role: .destructive) {
                        editor.clearPage(page.id)
                        dismiss()
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Everything on this page will be removed. You can undo it.")
                }
            }
        }
    }

    private var sizeName: String {
        guard let index = EditorTool.eraser.widthPresets.firstIndex(of: editor.width) else { return "Custom" }
        return ["Small", "Medium", "Large"][index]
    }
}

// MARK: - T2b Highlighter pop-up

/// Figma: ✓ 3.5·T2b "Highlighter pop-up" `137:70375`. Header (title + Freehand / Straight), a preview of
/// the current colour over text on paper, the six highlighter colours, the width and "Snap to text lines (PDF)". The
/// iPhone layout adds the custom and saved colours its tool row shows. The frame's "Draw behind ink" isn't a choice:
/// highlights always do (ADR-038).
private struct HighlighterPopup: View {
    @Bindable var editor: EditorState
    @Environment(\.mPhoneLayout) private var phoneLayout

    var body: some View {
        ToolPopupColumn(title: "Highlighter", modeLabel: "Highlighter mode", identifier: "highlighterPopover") {
            MSegmented(items: [
                MSegmented.Item(id: HighlighterMode.freehand, title: "Freehand", identifier: "highlighterMode_freehand"),
                MSegmented.Item(id: HighlighterMode.straight, title: "Straight", identifier: "highlighterMode_straight"),
            ], selection: $editor[options: .highlighter].highlighterMode)
        } rows: {
            // The preview sits on paper, not on the pop-up surface, so the translucent colour reads true (§9).
            Text("vertical asymptote")
                .font(.custom(MTextStyle.family, size: 17, relativeTo: .body)).lineLimit(1).minimumScaleFactor(0.5)
                .foregroundStyle(ColorRGBA(r: 0x1A, g: 0x1A, b: 0x1A).swiftUIColor)
                .padding(.horizontal, 2)
                .background {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(editor.color.swiftUIColor)
                        .padding(.vertical, -3)
                }
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 54)
                .background(DS.token.surfacePaper, in: RoundedRectangle(cornerRadius: DS.radius.button))
                .overlay(RoundedRectangle(cornerRadius: DS.radius.button).strokeBorder(DS.token.borderSeparator))
                .environment(\.colorScheme, .light)   // pages stay white in dark mode
                .accessibilityHidden(true)
            MSectionLabel(title: "Color")
            ColourGrid {
                ForEach(ColorRGBA.highlighterPalette, id: \.self) { color in
                    MColourChip(color: color, size: 28, selected: editor.color == color || legacyColour(for: color) == editor.color,
                                opaque: true) {
                        editor.color = color
                    }
                    .accessibilityIdentifier("highlighterColor_\(color.name.noSpaces)")
                }
                if phoneLayout {
                    CustomColourChip(label: "Custom highlighter color", identifier: "highlighterColor_Custom", alpha: 110) { editor.color = $0 }   // 110: the palette's
                }
            }
            if phoneLayout { SavedColours(editor: editor) }
            InkWidthSlider(editor: editor, range: 0.5...48)
            PopupSwitch(title: "Snap to text lines (PDF)", isOn: $editor.highlighterSnapsToText, identifier: "highlighterSnapToText")
        }
    }

    private func legacyColour(for color: ColorRGBA) -> ColorRGBA? {
        switch color {
        case ColorRGBA.highlighterPalette[0]: .highlighterYellow
        case ColorRGBA.highlighterPalette[1]: .highlighterGreen
        case ColorRGBA.highlighterPalette[2]: .highlighterPink
        case ColorRGBA.highlighterPalette[3]: .highlighterBlue
        default: nil
        }
    }
}

// MARK: - The other tools

/// Pencil, lasso, shapes, text, sticky note and laser: no frame in Figma, so the same column as N2 with the rows the
/// tool has. Its header control picks the kind; colour, saved colours and width or text size follow.
private struct ToolPopup: View {
    @Bindable var editor: EditorState
    let tool: EditorTool

    var body: some View {
        ToolPopupColumn(title: tool.label, modeLabel: tool == .lasso ? "Selection shape" : "Laser pointer", identifier: "toolPopover", bottom: 11) {
            kind
        } rows: {
            if tool == .shapes { shapes }
            if tool == .sticky {
                MSectionLabel(title: "Paper")
                ColourGrid {
                    ForEach(Array(ColorRGBA.stickyNotes.enumerated()), id: \.offset) { index, fill in
                        MColourChip(color: fill, size: 28, selected: editor.stickyFill == fill, opaque: true, label: "Paper color \(index + 1)") { setPaper(fill) }
                    }
                    CustomColourChip(label: "Custom paper color", identifier: "stickyColor_Custom") { setPaper($0) }
                }
            }
            if tool != .lasso {
                MSectionLabel(title: tool == .text || tool == .sticky ? "Text color" : "Color")
                InkColourGrid(editor: editor)
                SavedColours(editor: editor)
                if tool == .text {
                    MSectionLabel(title: editor.rich.isEditing ? "Style" : "New text boxes start with")
                    TextStartStyleRow(editor: editor)
                }
                if tool == .text || tool == .sticky { textSize } else { InkWidthSlider(editor: editor, range: 0.5...48) }
            }
            if tool == .pencil { ScribbleToEraseSwitch(editor: editor) }
            if tool == .lasso {
                MSectionLabel(title: "Select")
                LassoKindSwitches(editor: editor)
            }
        }
    }

    private func setPaper(_ fill: ColorRGBA) { editor.stickyFill = fill; editor.textDraft?.fillColor = fill }

    @ViewBuilder private var kind: some View {
        switch tool {
        case .lasso:
            MSegmented(items: [.init(id: false, title: "Freehand", identifier: "lassoFreehand"), .init(id: true, title: "Rectangle", identifier: "lassoRectangle")],
                       selection: $editor.rectangularLasso)
        case .laser:
            MSegmented(items: [.init(id: false, title: "Dot", identifier: "laserDot"), .init(id: true, title: "Line", identifier: "laserLine")],
                       selection: $editor.laserLine)
        default: EmptyView()
        }
    }

    private var shapes: some View {
        HStack(spacing: 2) {
            ForEach(DrawnShape.allCases, id: \.self) { shape in
                MToolButton(symbol: shape.symbol, label: shape.title, isActive: editor.drawnShape == shape) { editor.drawnShape = shape }
                    .accessibilityIdentifier("shape_\(shape.rawValue)")
            }
        }
    }

    @ViewBuilder private var textSize: some View {
        HStack {
            MSectionLabel(title: "Text size")
            Spacer(minLength: 8)
            Text("\(Int(editor.fontSize)) pt").mText(.footnoteMedium).foregroundStyle(DS.token.textSecondary)
                .monospacedDigit().accessibilityHidden(true)   // read by the slider as its value
        }
        Slider(value: $editor.fontSize, in: 10...64, step: 1)
            .tint(DS.token.textPrimary).mContrastTrack().frame(height: 22)
            .accessibilityLabel("Text size").accessibilityValue("\(Int(editor.fontSize)) points")
    }
}

/// Any tool's pop-up in its popover, for the iPad toolbar and the Mac tool tray.
struct ToolPopover: View {
    let editor: EditorState
    let tool: EditorTool
    private var width: CGFloat {
        // One width for every tool, so the pop-up doesn't jump from one to the next. iPad: 372 holds eight 44 pt colour cells.
        let common: CGFloat = MPlatformMetrics.current.isMac ? 328 : 372
        return tool == .shapes ? max(common, 356) : common
    }

    var body: some View {
        MPopover(width: width) { AnyToolPopup(editor: editor, tool: tool) }
            .presentationBackground(DS.token.surfaceRaised)
    }
}

/// Any tool's pop-up, without a surface of its own: the iPhone's options sheet has one.
struct AnyToolPopup: View {
    let editor: EditorState
    let tool: EditorTool

    var body: some View {
        switch tool {
        case .pen: PenPopup(editor: editor)
        case .highlighter: HighlighterPopup(editor: editor)
        case .eraser: EraserPopup(editor: editor)
        default: ToolPopup(editor: editor, tool: tool)
        }
    }
}

extension DrawnShape {
    var symbol: String {
        switch self {
        case .line: "line.diagonal"; case .arrow: "arrow.up.right"; case .rectangle: "rectangle"
        case .ellipse: "oval"; case .triangle: "triangle"; case .diamond: "diamond"; case .roundedRectangle: "app"
        }
    }
    var title: String { self == .roundedRectangle ? "Rounded rectangle" : rawValue.capitalized }
}

extension ColorRGBA {
    /// The sticky tool's paper colours.
    static let stickyNoteHex: [UInt32] = [0xFFAEB2, 0xFFCE9D, 0xFAE778, 0xACF595, 0xA9EFEC, 0xCDE5FF, 0xEBD8FF, 0xFDCCE9, 0xE4E2DC]
    static let stickyNotes: [ColorRGBA] = stickyNoteHex.map { ColorRGBA(hex: $0) }
}

// MARK: - Shared rows

/// A switch with its title in the pop-ups' text style.
private struct PopupSwitch: View {
    let title: String
    @Binding var isOn: Bool
    let identifier: String
    var hint = ""

    var body: some View {
        HStack {
            Text(title).mText(.callout).foregroundStyle(DS.token.textPrimary)
                .accessibilityHidden(true)   // the switch keeps the title as its VoiceOver label
            Spacer(minLength: 8)
            Toggle(title, isOn: $isOn)
                .labelsHidden().toggleStyle(.marginSwitch)
                .accessibilityHint(hint)
                .accessibilityIdentifier(identifier)
        }
    }
}

/// What the lasso picks up. The last one can't be switched off: a lasso that selects nothing looks broken.
struct LassoKindSwitches: View {
    @Bindable var editor: EditorState

    var body: some View {
        ForEach(LassoKind.allCases, id: \.self) { kind in
            PopupSwitch(title: kind.title, isOn: Binding(get: { editor.lassoKinds.contains(kind) }, set: { on in
                if on { editor.lassoKinds.insert(kind) } else if editor.lassoKinds.count > 1 { editor.lassoKinds.remove(kind) }
            }), identifier: "lassoKind_\(kind.rawValue)")
            .disabled(editor.lassoKinds == [kind])
        }
    }
}

/// Colour chips in rows. Mac: eight, in the 36 pt pitch of the frame. iPad and iPhone: a 44 pt cell for each, so no
/// chip's touch area lies over the next one's; as many as fit (eight in the pop-up), the first chip on the column's edge.
private struct ColourGrid<Chips: View>: View {
    @ViewBuilder let chips: () -> Chips
    @Environment(\.mMetrics) private var metrics

    var body: some View {
        // The chip is 30 pt: half of what is left of the cell sits before the first one.
        let cell: CGFloat = metrics.isMac ? 36 : 44
        CellGrid(cell: CGSize(width: cell, height: cell)) { chips() }.padding((30 - cell) / 2)
    }
}

/// Cells of one size, as many beside each other as fit. Unlike a lazy grid it keeps its views while a pop-up closes.
private struct CellGrid: Layout {
    let cell: CGSize

    private func fitting(_ width: CGFloat?) -> Int { max(1, Int(((width ?? cell.width * 8) + 0.5) / cell.width)) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let columns = proposal.width == .infinity ? subviews.count : fitting(proposal.width)
        let rows = (subviews.count + columns - 1) / max(1, columns)
        return CGSize(width: CGFloat(min(columns, subviews.count)) * cell.width, height: CGFloat(rows) * cell.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let columns = fitting(bounds.width)
        for (index, view) in subviews.enumerated() {
            view.place(at: CGPoint(x: bounds.minX + (CGFloat(index % columns) + 0.5) * cell.width,
                                   y: bounds.minY + (CGFloat(index / columns) + 0.5) * cell.height),
                       anchor: .center, proposal: .unspecified)
        }
    }
}

/// The tool's name with its choice (pen type, eraser mode, …) beside it, or below it where large text leaves no room for both.
private struct PopupHeader<Choice: View>: View {
    let title: String
    var style: MTextStyle = .headline
    @ViewBuilder let choice: () -> Choice

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) { name; Spacer(minLength: 8); choice() }
            VStack(alignment: .leading, spacing: 8) { name; choice() }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var name: some View {
        Text(title).mText(style).foregroundStyle(DS.token.textPrimary)
            .lineLimit(1).minimumScaleFactor(0.5).accessibilityAddTraits(.isHeader)
    }
}

/// N2's 14 ink colours plus "Custom color".
private struct InkColourGrid: View {
    @Bindable var editor: EditorState

    var body: some View {
        ColourGrid {
            ForEach(ColorRGBA.inkPalette, id: \.self) { color in
                // By name: the pen starts with an older black, which is this palette's black to the person.
                MColourChip(color: color, selected: editor.color.name == color.name) {
                    editor.color = color
                    editor.applyTextColor(color)
                }
                .accessibilityIdentifier("penColor_\(color.name.noSpaces)")
            }
            // Figma "Custom color".
            CustomColourChip(label: "Custom ink color", identifier: "penColor_Custom") { editor.pickColor($0) }
        }
    }
}

/// The colours this tool keeps; a narrow window shows them beside its tools.
private struct SavedColours: View {
    @Bindable var editor: EditorState

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            MSectionLabel(title: "Saved colors")
            ColourGrid {
                ForEach(editor.favorites, id: \.self) { color in
                    MColourChip(color: color, selected: editor.color == color, opaque: true) { editor.pickColor(color) }
                        .accessibilityIdentifier("favoriteColour\(color.name)")
                }
                MToolButton(symbol: "plus", label: "Save this color", size: .compact) { editor.favoriteColor() }
                    .mHitOutset().accessibilityIdentifier("saveColour")
            }
        }
    }
}

/// The plus chip opens the system colour picker (an invisible ColorPicker on top).
private struct CustomColourChip: View {
    let label: String
    let identifier: String
    var alpha: UInt8 = 255
    let pick: (ColorRGBA) -> Void
    @State private var chosen = Color.black
    @Environment(\.mMetrics) private var metrics

    var body: some View {
        ZStack {
            Image(systemName: "plus")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(DS.token.textSecondary)
                .frame(width: 30, height: 30)
                .background(metrics.isMac ? DS.token.controlActive : .clear, in: RoundedRectangle(cornerRadius: DS.radius.tool))
                .accessibilityHidden(true)
            ColorPicker("", selection: $chosen, supportsOpacity: false)
                .labelsHidden()
                .opacity(0.02)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
                .mHitOutset()   // 30 pt chip: 44 pt hit region on iPad
                .accessibilityLabel(label)
                .accessibilityIdentifier(identifier)
        }
        .onChange(of: chosen) { _, value in pick(ColorRGBA(value, alpha: alpha)) }
    }
}

/// Pen and pencil share it. Not on the Mac, where nobody scribbles.
private struct ScribbleToEraseSwitch: View {
    @Bindable var editor: EditorState

    var body: some View {
        #if os(iOS)
        PopupSwitch(title: "Scribble to erase", isOn: $editor.scribbleErases, identifier: "penScribbleErases",
                    hint: "Scribbling over ink with the pen or pencil deletes it")
        #endif
    }
}

/// A pen's width as people read and hear it: 1.5 points is "0.5 mm".
func inkWidthText(_ points: Float) -> String { String(format: "%.1f mm", Double(points) * 25.4 / 72) }

/// "Width" with its value in mm, and the slider.
private struct InkWidthSlider: View {
    @Bindable var editor: EditorState
    let range: ClosedRange<Double>
    /// One tap each, in mm.
    var presets: [Double] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                MSectionLabel(title: "Width")
                Spacer(minLength: 8)
                Text(inkWidthText(editor.width))
                    .mText(.footnoteMedium).foregroundStyle(DS.token.textSecondary)
                    .monospacedDigit().accessibilityIdentifier("penWidthValue")
                    .accessibilityHidden(true)   // read by the slider as its value
            }
            if !presets.isEmpty {
                HStack(spacing: 8) { ForEach(presets, id: \.self) { preset($0) } }
            }
            Slider(value: Binding(get: { Double(editor.width) }, set: { editor.width = Float($0) }),
                   in: range, step: 0.5)
                .tint(DS.token.textPrimary)
                .mContrastTrack()
                .frame(height: 22)
                .accessibilityLabel(editor.tool == .pen ? "Pen width" : "Width")
                .accessibilityValue(inkWidthText(editor.width))
                .accessibilityIdentifier("penWidthSlider")
        }
    }
}

private extension InkWidthSlider {
    func preset(_ mm: Double) -> some View {
        let width = Float(mm * 72 / 25.4), chosen = inkWidthText(editor.width) == inkWidthText(width)
        return Button { editor.width = width } label: {
            HStack(spacing: 8) {
                Capsule().frame(width: 16, height: CGFloat(width)).accessibilityHidden(true)
                Text(inkWidthText(width)).mText(.footnoteMedium).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(chosen ? DS.token.accentBlue : DS.token.textPrimary)
            .frame(maxWidth: .infinity, minHeight: 34)
            .background(chosen ? DS.token.toolSelectedFill : DS.token.controlActive, in: Capsule())
            .overlay(Capsule().strokeBorder(chosen ? DS.token.toolSelectedRing : .clear))
            .contentShape(Capsule())
        }
        .buttonStyle(MPressStyle())
        .mHitOutset()
        .accessibilityLabel("Width \(inkWidthText(width))")
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("penWidth_\(String(format: "%.1f", mm))")
    }
}

// MARK: - Shared colour chip

/// The pop-ups' colour swatch (N2 ColorChip `2:220`, T2b colour row): a filled circle with a hairline
/// edge; selected draws a `text/primary` ring 3 pt outside it, over the edge of the layout box.
private struct MColourChip: View {
    let color: ColorRGBA
    var size: CGFloat = 30
    let selected: Bool
    var opaque = false
    /// VoiceOver; nil: the ink's name.
    var label: String? = nil
    let action: () -> Void
    @Environment(\.mMetrics) private var metrics

    var body: some View {
        // A plain styled button with its own content shape: a SwiftUI `Button` here ignored `mHitOutset()` on
        // iPad (the colour grid stayed 30 × 30 pt to accessibility and touch, under the 44 pt target).
        let dotSize = opaque || metrics.isMac ? size : 20
        Text("")
            .frame(width: dotSize, height: dotSize)
            .background(Circle().fill(opaque ? ColorRGBA(r: color.r, g: color.g, b: color.b).swiftUIColor : color.swiftUIColor))
            .overlay(MSwatchEdge(ink: color))
            .overlay(Circle().stroke(DS.token.textPrimary, lineWidth: selected ? 2 : 0).padding(opaque ? 1 : -3))
            .frame(width: size, height: size)
            .contentShape(Circle())
            .mHitOutset()   // 30 pt chip in a 44 pt cell on iPad
            .onTapGesture(perform: action)
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(label ?? "\(color.name) ink")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityAction { action() }
    }
}

private extension String {
    /// Accessibility identifiers carry no spaces ("Light Blue" → `penColor_LightBlue`).
    var noSpaces: String { replacingOccurrences(of: " ", with: "") }
}
