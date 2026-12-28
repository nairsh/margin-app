import MarginCore
import SwiftUI

// While the text tool is chosen its controls take the place of the pens in the iPad's toolbar. With a box open they
// style the selected words, or what is typed next; without one they set how the next new box starts.

extension EditorState {
    /// How words look at the cursor, or in the next new box.
    var textStyle: TextRun { rich.isEditing ? rich.current : startTextStyle }
    /// What a new box starts with. Size and color are the text tool's own.
    var startTextStyle: TextRun { self[options: .text].textStyle ?? TextRun(start: 0, length: 0) }

    func toggleTextStyle(_ key: WritableKeyPath<TextRun, Bool>) {
        if rich.isEditing { rich.toggle(key) } else { changeStartStyle { $0[keyPath: key].toggle() } }
    }
    func setTextFont(_ family: String?) {
        if rich.isEditing { rich.setFont(family) } else { changeStartStyle { $0.font = family } }
    }
    func setTextAlign(_ align: TextAlign) {
        if rich.isEditing { rich.setAlign(align) } else { changeStartStyle { $0.align = align == .left ? nil : align } }
    }
    private func changeStartStyle(_ change: (inout TextRun) -> Void) {
        var style = startTextStyle
        change(&style)
        self[options: .text].textStyle = style
    }
    /// The color at the cursor, or the text tool's.
    var textColor: ColorRGBA { rich.isEditing ? rich.current.color ?? textDraft?.color ?? color : color }
}

extension TextAlign {
    var symbol: String {
        switch self { case .left: "text.alignleft"; case .center: "text.aligncenter"; case .right: "text.alignright"; case .justified: "text.justify" }
    }
    var title: String {
        switch self { case .left: "Align Left"; case .center: "Center"; case .right: "Align Right"; case .justified: "Justify" }
    }
}

/// The menus' contents, shared by the toolbar and the text tool's pop-up.
private struct TextFontItems: View {
    let editor: EditorState
    var body: some View {
        ForEach(RichTextBridge.families, id: \.self) { family in
            MMenuChoice(title: family ?? "System", chosen: editor.textStyle.font == family) { editor.setTextFont(family) }
                .accessibilityIdentifier("font_\(family ?? "System")")
        }
    }
}
private struct TextSizeItems: View {
    let editor: EditorState
    var body: some View {
        ForEach([10, 12, 14, 17, 20, 24, 32, 48, 64], id: \.self) { size in
            MMenuChoice(title: "\(size) pt", chosen: Int(editor.fontSize) == size) { editor.fontSize = CGFloat(size) }
                .accessibilityIdentifier("textSize_\(size)")
        }
    }
}
private struct TextColorItems: View {
    let editor: EditorState
    var body: some View {
        ForEach(ColorRGBA.inkPalette, id: \.self) { color in
            MMenuChoice(title: color.name, preview: AnyView(Circle().fill(color.swiftUIColor).overlay(MSwatchEdge(ink: color)).frame(width: 20, height: 20)),
                        chosen: color.name == editor.textColor.name) { editor.pickColor(color) }
        }
    }
}
private struct TextAlignItems: View {
    let editor: EditorState
    var body: some View {
        ForEach(TextAlign.allCases, id: \.self) { align in
            MMenuChoice(title: align.title, symbol: align.symbol, chosen: (editor.textStyle.align ?? .left) == align) { editor.setTextAlign(align) }
                .accessibilityIdentifier("align_\(align.rawValue)")
        }
    }
}

/// A new box's font, bold, italic and alignment, in the text tool's pop-up.
struct TextStartStyleRow: View {
    let editor: EditorState
    var body: some View {
        HStack(spacing: 2) {
            TextFontButton(editor: editor)
            Spacer(minLength: 4)
            TextStyleButton(editor: editor, key: \.bold, symbol: "bold", label: "Bold")
            TextStyleButton(editor: editor, key: \.italic, symbol: "italic", label: "Italic")
            TextAlignButton(editor: editor)
        }
    }
}

private struct TextFontButton: View {
    let editor: EditorState
    var body: some View {
        MMenu { TextFontItems(editor: editor) } label: {
            HStack(spacing: 4) {
                Text(editor.textStyle.font ?? "System").mText(.callout).lineLimit(1)
                Image(systemName: "chevron.down").mText(.caption).accessibilityHidden(true)
            }
            .foregroundStyle(DS.token.textSecondary).frame(maxWidth: 124).padding(.horizontal, 6).frame(height: 44).contentShape(Rectangle())
        }
        .buttonStyle(MPressStyle())
        .accessibilityLabel("Font").accessibilityValue(editor.textStyle.font ?? "System").accessibilityIdentifier("textFontButton")
    }
}

private struct TextStyleButton: View {
    let editor: EditorState
    let key: WritableKeyPath<TextRun, Bool>
    let symbol: String, label: String
    var body: some View {
        MToolButton(symbol: symbol, label: label, isActive: editor.textStyle[keyPath: key], size: .regular) { editor.toggleTextStyle(key) }
            .accessibilityIdentifier("text\(label)Button")
    }
}

private struct TextAlignButton: View {
    let editor: EditorState
    var body: some View {
        let align = editor.textStyle.align ?? .left
        MMenu { TextAlignItems(editor: editor) } label: { Image(systemName: align.symbol) }
            .buttonStyle(MToolButtonStyle())
            .accessibilityLabel("Alignment").accessibilityValue(align.title).accessibilityIdentifier("textAlignButton")
    }
}

#if os(iOS)
/// The toolbar's text controls. What doesn't fit is in the "Aa" menu at the end, which has them all.
struct TextFormatBar: View {
    let editor: EditorState
    let room: CGFloat

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                TextFontButton(editor: editor)
                sizeMenu
                colorMenu
                bold
                italic
                bullets
                TextAlignButton(editor: editor)
            }
            HStack(spacing: 0) { sizeMenu; bold; italic; bullets; allMenu }
            HStack(spacing: 0) { bold; bullets; allMenu }
            allMenu
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: max(44, room), alignment: .leading)
        .mTypeRole(.toolbar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("textFormatBar")
    }

    private var bold: some View { TextStyleButton(editor: editor, key: \.bold, symbol: "bold", label: "Bold") }
    private var italic: some View { TextStyleButton(editor: editor, key: \.italic, symbol: "italic", label: "Italic") }
    private var bullets: some View {
        MToolButton(symbol: "list.bullet", label: "Bulleted List", isActive: editor.rich.bulletsOn) { editor.rich.toggleBullets() }
            .disabled(!editor.rich.isEditing).accessibilityIdentifier("textBulletsButton")
    }
    private var sizeMenu: some View {
        MMenu { TextSizeItems(editor: editor) } label: {
            HStack(spacing: 4) {
                Text("\(Int(editor.fontSize))").mText(.callout).monospacedDigit()
                Image(systemName: "chevron.down").mText(.caption).accessibilityHidden(true)
            }
            .foregroundStyle(DS.token.textSecondary).padding(.horizontal, 6).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(MPressStyle())
        .accessibilityLabel("Text size").accessibilityValue("\(Int(editor.fontSize)) points").accessibilityIdentifier("textSizeButton")
    }
    private var colorMenu: some View {
        MMenu { TextColorItems(editor: editor) } label: {
            Circle().fill(editor.textColor.swiftUIColor).overlay(MSwatchEdge(ink: editor.textColor)).frame(width: 20, height: 20)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(MPressStyle())
        .accessibilityLabel("Text color").accessibilityValue(editor.textColor.name).accessibilityIdentifier("textColorButton")
    }
    private var allMenu: some View {
        MMenu {
            MSubmenu("Font", systemImage: "textformat") { TextFontItems(editor: editor) }
            MSubmenu("Size", systemImage: "textformat.size") { TextSizeItems(editor: editor) }
            MSubmenu("Color", systemImage: "paintpalette") { TextColorItems(editor: editor) }
            MSubmenu("Alignment", systemImage: "text.alignleft") { TextAlignItems(editor: editor) }
            Divider()
            MMenuChoice(title: "Bold", symbol: "bold", chosen: editor.textStyle.bold) { editor.toggleTextStyle(\.bold) }
            MMenuChoice(title: "Italic", symbol: "italic", chosen: editor.textStyle.italic) { editor.toggleTextStyle(\.italic) }
            MMenuChoice(title: "Underline", symbol: "underline", chosen: editor.textStyle.underline) { editor.toggleTextStyle(\.underline) }
            MMenuChoice(title: "Bulleted List", symbol: "list.bullet", chosen: editor.rich.bulletsOn) { editor.rich.toggleBullets() }
                .disabled(!editor.rich.isEditing)
        } label: {
            Image(systemName: "textformat")
        }
        .buttonStyle(MToolButtonStyle())
        .accessibilityLabel("Text format").accessibilityIdentifier("textFormatButton")
    }
}
#endif
