import MarginCore
import SwiftUI

/// The small pill over a tapped line or shape (THE-133): color, thickness, line style, duplicate, delete. The tapped stroke
/// is the selection, so every edit, Undo and a merge from another device work as for any selection.
struct LineToolbar: View {
    let editor: EditorState
    let stroke: Stroke

    private var widths: [Float] { stroke.tool == .highlighter ? EditorTool.highlighter.widthPresets : [1, 1.5, 2.5, 4, 6, 10] }

    var body: some View {
        HStack(spacing: 0) {
            MMenu {
                ForEach(ColorRGBA.penPalette, id: \.self) { color in
                    MMenuChoice(title: color.name, chosen: color == stroke.color) { editor.recolorSelection(color) }
                }
            } label: {
                Circle().fill(stroke.color.swiftUIColor).overlay(Circle().strokeBorder(DS.token.borderSeparator)).frame(width: 20, height: 20).modifier(Slot())
            }
            .accessibilityLabel("Color").accessibilityValue(stroke.color.name).accessibilityIdentifier("lineToolbar_color")
            MMenu {
                ForEach(widths, id: \.self) { width in
                    MMenuChoice(title: "\(width.formatted()) pt", chosen: width == stroke.width) { editor.restyleSelection(width: width) }
                }
            } label: { Image(systemName: "lineweight").modifier(Slot()) }
                .accessibilityLabel("Thickness").accessibilityValue("\(stroke.width.formatted()) points").accessibilityIdentifier("lineToolbar_thickness")
            MMenu {
                ForEach(LineStyle.allCases, id: \.self) { style in
                    MMenuChoice(title: style.rawValue.capitalized, chosen: style == stroke.lineStyle) { editor.restyleSelection(lineStyle: style) }
                }
            } label: {
                Path { $0.move(to: CGPoint(x: 1, y: 10)); $0.addLine(to: CGPoint(x: 21, y: 10)) }
                    .stroke(DS.token.textPrimary, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [4, 5])).frame(width: 22, height: 20).modifier(Slot())
            }
            .accessibilityLabel("Line style").accessibilityValue(stroke.lineStyle.rawValue.capitalized).accessibilityIdentifier("lineToolbar_style")
            Rectangle().fill(DS.token.borderSubtle).frame(width: 1, height: 20).accessibilityHidden(true)
            Button { editor.duplicateSelection() } label: { Image(systemName: "plus.square.on.square").modifier(Slot()) }
                .accessibilityLabel("Duplicate").accessibilityIdentifier("lineToolbar_duplicate")
            Button { editor.deleteSelection() } label: { Image(systemName: "trash").foregroundStyle(DS.token.accentRed).modifier(Slot()) }
                .accessibilityLabel("Delete").accessibilityIdentifier("lineToolbar_delete")
        }
        .buttonStyle(MPressStyle())
        .padding(.horizontal, 6)
        .background(DS.token.surfaceRaised, in: Capsule())
        .overlay(Capsule().strokeBorder(DS.token.borderSubtle))
        .mElevation(.popover)
        .fixedSize()
    }

    private struct Slot: ViewModifier {
        func body(content: Content) -> some View {
            content.font(.system(size: 17)).foregroundStyle(DS.token.textPrimary).frame(width: 44, height: 44).contentShape(Rectangle())
        }
    }
}
