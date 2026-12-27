#if os(macOS)
import MarginCore
import SwiftUI

/// Which options popover is open. One at a time, anchored to the control that opened it.
enum ChromePopover: Hashable {
    case pen, pencil, highlighter, penWidth, colour, eraserStyle, textSize, font, highlight, align
}

extension ColorRGBA {
    /// Presets of the colour panel (ref 043): eight bright, eight dark, five neutrals.
    static let chromeBrights: [UInt32] = [0xF33F3F, 0xF6852B, 0xF7CA1D, 0x4CC64E, 0x46B9D3, 0x53AAFF, 0xB989EA, 0xEE6AAF]
    static let chromeDarks: [UInt32] = [0x9B2421, 0x9C3F19, 0x925C00, 0x07711C, 0x006781, 0x305BB0, 0x6F44A3, 0x95356F]
    static let chromeNeutrals: [UInt32] = [0xFFFFFF, 0xE4E2DC, 0xA8A6A1, 0x5D5C59, 0x1E1B1B]
}

/// The floating lower tool tray (refs 032, 059, 076/078). Which row shows depends on the selected tool:
/// writing (pen, highlighter), eraser, text. The lasso has no tray (ref 056).
struct EditorToolTray: View {
    @Bindable var editor: EditorState
    /// Writing button collapses and expands the tray (ref: "Writing exposes lower row").
    var expanded = true
    @State private var popover: ChromePopover?

    var body: some View {
        Group {
            if expanded && editor.tool != .lasso && editor.tool != .laser {
                DSToolTray { row }.transition(DS.motion.fade)
            }
        }
        .animation(DS.motion.quick, value: editor.tool)
        .animation(DS.motion.quick, value: expanded)
    }

    @ViewBuilder private var row: some View {
        switch editor.tool {
        case .pen, .pencil, .highlighter: writingRow
        case .shapes: shapesRow
        case .sticky: stickyRow
        case .eraser: eraserRow
        case .text: textRow
        case .lasso, .laser: EmptyView()
        }
    }

    // MARK: Writing row

    @ViewBuilder private var writingRow: some View {
        toolCell(.pen, symbol: "pencil.tip", panel: .pen)
        toolCell(.pencil, symbol: "pencil", panel: .pencil)
        toolCell(.highlighter, symbol: "highlighter", panel: .highlighter)
        drawShapeCell
        DSTrayDivider()
        widthCells
        DSTrayDivider()
        colourCells
    }

    private func toolCell(_ tool: EditorTool, symbol: String, panel: ChromePopover) -> some View {
        let selected = editor.tool == tool
        return DSTrayCell(selected: selected, tint: DS.chrome.traySelection, width: selected ? 38 : DS.metric.trayCell, action: {
            if selected { popover = panel } else { withAnimation(DS.motion.quick) { editor.selectTool(tool) } }
        }) {
            HStack(spacing: 2) {
                Image(systemName: symbol).font(.system(size: DS.metric.glyph))
                if selected { Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(DS.token.textSecondary) }
            }
        }
        .dsTooltip(tool.label, shortcut: tool.shortcutLabel)
        .accessibilityLabel(tool.title).accessibilityIdentifier(tool.identifier)
        .accessibilityValue(editor.chromeToolValue(tool))
        .accessibilityHint(selected ? "Opens \(tool.title) options" : "")
        .chromePopover($popover, panel) {
            // V3.5 phase 5a: the pen and highlighter open the same pop-ups as the iPad (N2, T2b). The pencil keeps
            // its pre-V3.5 panel.
            if tool == .pencil { strokePanel(title: "Standard Pencil") } else { ToolPopover(editor: editor, tool: tool) }
        }
    }

    /// "Draw shape": Margin's shape-snapping toggle (`shapeToolButton`).
    private var drawShapeCell: some View {
        DSTrayCell(selected: editor.shapeTool, tint: DS.chrome.traySelection, action: { editor.toggleShapeSnap() }) { Image(systemName: "pencil.tip.crop.circle").font(.system(size: DS.metric.glyph)) }
        .dsTooltip("Draw Shape").accessibilityLabel("Draw Shape").accessibilityValue(editor.shapeTool ? "On" : "Off")
        .accessibilityIdentifier("shapeToolButton")
    }

    private var widthCells: some View {
        ForEach(Array(editor.tool.widthPresets.enumerated()), id: \.offset) { index, width in
            let selected = editor.width == width
            DSTrayCell(selected: selected, action: {
                if selected { popover = .penWidth } else { editor.width = width }
            }) { DSWidthSample(thickness: CGFloat(index * 2 + 2)) }
            .dsTooltip("\(["Thin", "Medium", "Thick"][index]) width")
            .accessibilityLabel("\(["Thin", "Medium", "Thick"][index]) width")
            .accessibilityValue("\(String(format: "%.1f", width)) points")
            .accessibilityIdentifier("quickWidth\(index)")
            .chromePopover($popover, .penWidth, enabled: selected) { strokePanel(title: "\(editor.tool.title) Width", width: DS.metric.narrowOptionsPanelWidth) }
        }
    }

    private var colourCells: some View {
        HStack(spacing: DS.space.xxs) {
            ForEach(Array(editor.quickColours.enumerated()), id: \.offset) { index, color in
                let selected = editor.color == color
                DSTraySwatch(color: color.swiftUIColor, label: "\(color.name) ink", selected: selected) {
                    if selected { popover = .colour } else { editor.pickColor(color) }
                }
                .dsTooltip("Color").accessibilityIdentifier("quickColour\(index)")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .chromePopover($popover, .colour, enabled: selected) { ColourPanel(editor: editor) }
            }
            DSTrayAddSlot { editor.favoriteColor() }
                .dsTooltip("Save color").accessibilityLabel("Save color to favorites")
        }
    }

    // MARK: Eraser row

    @ViewBuilder private var eraserRow: some View {
        DSTrayCell(selected: false, width: 112, action: { popover = .eraserStyle }) {
            HStack(spacing: DS.space.xs) {
                Image(systemName: "eraser").font(.system(size: DS.metric.glyph))
                Text(editor.pixelEraser ? "Pixel" : "Stroke").mText(.macBodyEmphasised)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(DS.token.textSecondary)
            }
        }
        .dsTooltip("Eraser Style").accessibilityLabel("Eraser style").accessibilityValue(editor.pixelEraser ? "Pixel" : "Stroke")
        .accessibilityIdentifier("eraserStyleButton")
        // V3.5 phase 5a: the same T2a pop-up as the iPad.
        .chromePopover($popover, .eraserStyle) { ToolPopover(editor: editor, tool: .eraser) }
        DSTrayDivider()
        ForEach(Array(editor.tool.widthPresets.enumerated()), id: \.offset) { index, width in
            let selected = editor.width == width
            DSTrayCell(selected: selected, action: { editor.width = width }) {
                Circle().fill(DS.chrome.trayGlyph.opacity(0.85)).frame(width: [8, 14, 22][index], height: [8, 14, 22][index])
            }
            .dsTooltip("\(["Small", "Medium", "Large"][index]) eraser")
            .accessibilityLabel("\(["Thin", "Medium", "Thick"][index]) width")
            .accessibilityValue("\(String(format: "%.1f", width)) points")
            .accessibilityIdentifier("quickWidth\(index)")
        }
    }

    // MARK: Text row

    /// Font, size, B/I/U/S, colour, highlight, alignment and bullets (ADR-030). With a box open they style the
    /// selection (or what you type next); the colour and size also set the default for new boxes.
    @ViewBuilder private var textRow: some View {
        let style = editor.rich.current
        let editing = editor.rich.isEditing
        DSTrayCell(selected: false, width: 118, action: { popover = .font }) {
            HStack(spacing: DS.space.xs) {
                Text(style.font ?? "System").font(.custom(style.font ?? "", size: 13, relativeTo: .body)).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(DS.token.textSecondary)
            }.padding(.horizontal, DS.space.xs)
        }
        .disabled(!editing).dsTooltip("Font").accessibilityLabel("Font").accessibilityValue(style.font ?? "System")
        .accessibilityIdentifier("textFontButton")
        .chromePopover($popover, .font) { fontPanel }
        DSTrayCell(selected: false, width: 56, action: { popover = .textSize }) {
            HStack(spacing: DS.space.xs) {
                Text("\(Int(editor.fontSize))").mText(.macBodyEmphasised).monospacedDigit()
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(DS.token.textSecondary)
            }
        }
        .dsTooltip("Font Size").accessibilityLabel("Text size").accessibilityValue("\(Int(editor.fontSize)) points")
        .accessibilityIdentifier("textSizeButton")
        .chromePopover($popover, .textSize) { textSizePanel }
        DSTrayDivider()
        styleCell("bold", "Bold", "⌘B", \.bold, on: style.bold)
        styleCell("italic", "Italic", "⌘I", \.italic, on: style.italic)
        styleCell("underline", "Underline", "⌘U", \.underline, on: style.underline)
        styleCell("strikethrough", "Strikethrough", nil, \.strikethrough, on: style.strikethrough)
        DSTrayDivider()
        let ink = style.color ?? editor.textDraft?.color ?? editor.color
        DSTraySwatch(color: ink.swiftUIColor, label: "\(ink.name) text", selected: true) { popover = .colour }
            .dsTooltip("Color").accessibilityIdentifier("quickColour0")
            .chromePopover($popover, .colour) { ColourPanel(editor: editor) }
        DSTrayCell(selected: style.highlight != nil, action: { popover = .highlight }) {
            Image(systemName: "highlighter").font(.system(size: DS.metric.glyph))
                .overlay(alignment: .bottom) { Rectangle().fill((style.highlight ?? .highlighterYellow).swiftUIColor).frame(height: 3).offset(y: 4) }
        }
        .disabled(!editing).dsTooltip("Highlight").accessibilityLabel("Highlight color").accessibilityIdentifier("textHighlightButton")
        .chromePopover($popover, .highlight) { highlightPanel }
        DSTrayDivider()
        DSTrayCell(selected: false, action: { popover = .align }) {
            Image(systemName: Self.alignSymbol(style.align ?? .left)).font(.system(size: DS.metric.glyph))
        }
        .disabled(!editing).dsTooltip("Alignment").accessibilityLabel("Alignment").accessibilityValue((style.align ?? .left).rawValue)
        .accessibilityIdentifier("textAlignButton")
        .chromePopover($popover, .align) { alignPanel }
        DSTrayCell(selected: editing && editor.rich.bulletsOn, action: { editor.rich.toggleBullets() }) {
            Image(systemName: "list.bullet").font(.system(size: DS.metric.glyph))
        }
        .disabled(!editing).dsTooltip("Bulleted List").accessibilityLabel("Bulleted list").accessibilityIdentifier("textBulletsButton")
    }

    private func styleCell(_ symbol: String, _ label: String, _ shortcut: String?, _ key: WritableKeyPath<TextRun, Bool>, on: Bool) -> some View {
        DSTrayCell(selected: on, action: { editor.rich.toggle(key) }) {
            Image(systemName: symbol).font(.system(size: DS.metric.glyph, weight: .medium))
        }
        .disabled(!editor.rich.isEditing).dsTooltip(label, shortcut: shortcut).accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier("text\(label)Button")
    }

    static func alignSymbol(_ a: TextAlign) -> String {
        switch a { case .left: "text.alignleft"; case .center: "text.aligncenter"; case .right: "text.alignright"; case .justified: "text.justify" }
    }

    private var fontPanel: some View {
        DSOptionPanel(title: "Font", width: DS.metric.narrowOptionsPanelWidth) {
            DSGroupedCard {
                ForEach(RichTextBridge.families, id: \.self) { family in
                    Button { editor.rich.setFont(family); popover = nil } label: {
                        HStack {
                            Text(family ?? "System").font(family.map { .custom($0, size: 15) } ?? .system(size: 15)).foregroundStyle(DS.token.textPrimary)
                            Spacer()
                            if editor.rich.current.font == family { Image(systemName: "checkmark").foregroundStyle(DS.token.accentBlue) }
                        }.padding(.horizontal, DS.space.md).frame(height: 30).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("font_\(family ?? "System")")
                }
            }
        }
    }

    private var highlightPanel: some View {
        DSOptionPanel(title: "Highlight", width: DS.metric.narrowOptionsPanelWidth) {
            HStack(spacing: DS.space.sm) {
                Button { editor.rich.setHighlight(nil); popover = nil } label: {
                    Image(systemName: "nosign").font(.system(size: 20)).foregroundStyle(DS.token.textSecondary).frame(width: 28, height: 28)
                }.buttonStyle(.plain).dsTooltip("No highlight").accessibilityLabel("No highlight")
                ForEach(RichTextBridge.highlights, id: \.self) { c in
                    Button { editor.rich.setHighlight(c); popover = nil } label: {
                        Circle().fill(c.swiftUIColor).frame(width: 26, height: 26)
                            .overlay(Circle().strokeBorder(editor.rich.current.highlight == c ? DS.token.accentBlue : .clear, lineWidth: 2))
                    }.buttonStyle(.plain).accessibilityLabel("Highlight")
                }
            }.padding(DS.space.sm)
        }
    }

    private var alignPanel: some View {
        DSOptionPanel(title: "Alignment", width: DS.metric.narrowOptionsPanelWidth) {
            HStack(spacing: DS.space.xs) {
                ForEach(TextAlign.allCases, id: \.self) { a in
                    DSTrayCell(selected: (editor.rich.current.align ?? .left) == a, action: { editor.rich.setAlign(a); popover = nil }) {
                        Image(systemName: Self.alignSymbol(a)).font(.system(size: DS.metric.glyph))
                    }.accessibilityLabel("Align \(a.rawValue)").accessibilityIdentifier("align_\(a.rawValue)")
                }
            }.padding(DS.space.sm)
        }
    }

    // MARK: Panels

    private var shapesRow: some View {
        Group {
            ForEach(DrawnShape.allCases, id: \.self) { shape in
                DSTrayCell(selected: editor.drawnShape == shape, action: { editor.drawnShape = shape }) {
                    Image(systemName: shape.symbol).font(.system(size: DS.metric.glyph))
                }.dsTooltip(shape.rawValue.capitalized).accessibilityLabel(shape.rawValue.capitalized)
                    .accessibilityIdentifier("shape_\(shape.rawValue)")
            }
            DSTrayDivider()
            // One compact thickness cell and one colour well, like the reference (ref 070); both open their panel.
            DSTrayCell(selected: false, action: { popover = .penWidth }) { DSWidthSample(thickness: CGFloat(min(max(editor.width, 1), 6))) }
                .dsTooltip("Thickness").accessibilityLabel("Thickness").accessibilityValue("\(String(format: "%.1f", editor.width)) points")
                .accessibilityIdentifier("quickWidth1")
                .chromePopover($popover, .penWidth) { strokePanel(title: "\(editor.tool.title) Width", width: DS.metric.narrowOptionsPanelWidth) }
            DSTraySwatch(color: editor.color.swiftUIColor, label: "\(editor.color.name) ink", selected: false) { popover = .colour }
                .dsTooltip("Color").accessibilityIdentifier("quickColour0")
                .chromePopover($popover, .colour) { ColourPanel(editor: editor) }
        }
    }

    private var stickyRow: some View {
        Group {
            ForEach(ColorRGBA.stickyNotes, id: \.self) { fill in
                DSTraySwatch(color: fill.swiftUIColor, label: "Sticky paper", selected: editor.stickyFill == fill) {
                    editor.stickyFill = fill; editor.textDraft?.fillColor = fill
                }
            }
            DSTrayDivider()
            textRow
        }
    }

    /// A live stroke preview and the thickness, Margin's one stroke setting here (ref 041).
    private func strokePanel(title: String, width: CGFloat = DS.metric.optionsPanelWidth) -> some View {
        DSOptionPanel(title: title, width: width) {
            DSStrokePreview(color: editor.color.swiftUIColor, width: CGFloat(min(editor.width, 28)))
            DSGroupedCard {
                DSLabelledSlider(title: "Thickness", valueText: String(format: "%.1f pt", editor.width),
                                 value: Binding(get: { Double(editor.width) }, set: { editor.width = Float($0) }),
                                 range: 0.5...(editor.tool == .highlighter ? 48 : 12), step: 0.5)
            }
        }
    }

    /// Ref 060: size slider and a stepper.
    private var textSizePanel: some View {
        DSOptionPanel(title: "Font Size", width: DS.metric.narrowOptionsPanelWidth) {
            DSGroupedCard {
                DSLabelledSlider(title: "Text size", valueText: "\(Int(editor.fontSize)) pt",
                                 value: Binding(get: { Double(editor.fontSize) }, set: { editor.fontSize = CGFloat($0) }),
                                 range: 10...64, step: 1)
            }
        }
    }
}

private extension View {
    /// Native popover below its control; `enabled` keeps one popover per anchor when several cells share a panel.
    @ViewBuilder func chromePopover<Content: View>(_ selection: Binding<ChromePopover?>, _ panel: ChromePopover,
                                                   enabled: Bool = true, @ViewBuilder content: @escaping () -> Content) -> some View {
        if enabled {
            popover(isPresented: Binding(get: { selection.wrappedValue == panel }, set: { if !$0, selection.wrappedValue == panel { selection.wrappedValue = nil } }),
                    arrowEdge: .bottom, content: content)
        } else { self }
    }
}

/// Colour presets / custom / history (refs 043–045).
struct ColourPanel: View {
    @Bindable var editor: EditorState
    @State private var segment = 0
    @State private var custom = Color.black
    @State private var editing = false
    private var alpha: UInt8 { editor.tool == .highlighter ? 110 : 255 }

    var body: some View {
        DSOptionPanel(title: editor.tool == .highlighter ? "Highlighter Color" : editor.tool == .text || editor.tool == .sticky ? "Text Color" : "Pen Color", width: 316,
                      settingsAction: { segment = 1 }, editAction: { editing.toggle(); segment = 2 }, editTitle: editing ? "Done" : "Edit") {
            MSegmented(["Presets", "Custom", "History"], selection: $segment, fillsWidth: true)
            switch segment {
            case 0: presets
            case 1: customPicker
            default: history
            }
        }
    }

    private var presets: some View {
        VStack(alignment: .leading, spacing: DS.metric.presetGap) {
            ForEach([ColorRGBA.chromeBrights, ColorRGBA.chromeDarks, ColorRGBA.chromeNeutrals], id: \.self) { row in
                HStack(spacing: DS.metric.presetGap) {
                    ForEach(row, id: \.self) { hex in swatch(ColorRGBA(hex: hex, alpha: alpha), id: String(format: "%06X", hex)) }
                    // The last row ends with the add slot (ref 043): saves the current colour to History.
                    if row == ColorRGBA.chromeNeutrals { DSTrayAddSlot { editor.favoriteColor() }.dsTooltip("Save color to History") }
                }
            }
        }
    }

    private func swatch(_ color: ColorRGBA, id: String) -> some View {
        DSPresetSwatch(color: color.swiftUIColor, label: color.name, selected: editor.color == color) {
            editor.pickColor(color)
        }.accessibilityIdentifier("inkColour\(id)")
    }

    private var customPicker: some View {
        DSGroupedCard {
            ColorPicker("Custom ink color", selection: $custom, supportsOpacity: false)
                .mText(.macBody).padding(.horizontal, DS.space.md).frame(minHeight: DS.metric.popoverRow)
                .onChange(of: custom) { _, value in
                    editor.pickColor(ColorRGBA(value, alpha: alpha))
                }
        }
    }

    private var history: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(DS.metric.presetCell), spacing: DS.metric.presetGap), count: 8), alignment: .leading, spacing: DS.metric.presetGap) {
            ForEach(editor.favorites, id: \.self) { color in
                DSPresetSwatch(color: color.swiftUIColor, label: "\(color.name) ink", selected: editor.color == color) {
                    if editing { editor.removeFavorite(color) }
                    else { editor.pickColor(color) }
                }.accessibilityIdentifier("favoriteColour\(color.name)")
            }
            Button { editor.favoriteColor() } label: {
                Image(systemName: "plus.circle").font(.system(size: DS.metric.glyph)).foregroundStyle(DS.token.textSecondary)
                    .frame(width: DS.metric.swatch, height: DS.metric.swatch)
            }.buttonStyle(.plain).accessibilityLabel("Save color to favorites")
        }
    }
}

/// Laser pointer options (ref 074): a dot, or a fading line that follows the pointer. Never saved to the page.
struct LaserPanel: View {
    @Bindable var editor: EditorState
    var body: some View {
        DSOptionPanel(title: "Laser Pointer", width: DS.metric.narrowOptionsPanelWidth) {
            HStack(spacing: DS.space.xs) {
                DSChoiceTile(title: "Dot", symbol: "circle.fill", selected: !editor.laserLine) { editor.laserLine = false }
                    .accessibilityIdentifier("laserDot")
                DSChoiceTile(title: "Line", symbol: "waveform.path", selected: editor.laserLine) { editor.laserLine = true }
                    .accessibilityIdentifier("laserLine")
            }
        }
    }
}

/// Lasso options (ref 057): freehand or rectangle, the two selection shapes Margin supports.
struct LassoPanel: View {
    @Bindable var editor: EditorState
    var body: some View {
        DSOptionPanel(title: "Lasso", width: DS.metric.narrowOptionsPanelWidth) {
            HStack(spacing: DS.space.xs) {
                DSChoiceTile(title: "Freehand", symbol: "lasso", selected: !editor.rectangularLasso) { editor.rectangularLasso = false }
                    .accessibilityIdentifier("lassoFreehand")
                DSChoiceTile(title: "Rectangle", symbol: "rectangle.dashed", selected: editor.rectangularLasso) { editor.rectangularLasso = true }
                    .accessibilityIdentifier("lassoRectangle")
            }
        }
    }
}
#endif
