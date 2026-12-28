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
                ForEach(ColorRGBA.inkPalette, id: \.self) { color in
                    // By name: older lines have an older black, which is this palette's black to the person.
                    MMenuChoice(title: color.name, preview: AnyView(dot(color)), chosen: color.name == stroke.color.name) { editor.recolorSelection(color) }
                }
            } label: {
                Circle().fill(stroke.color.swiftUIColor).overlay(Circle().strokeBorder(DS.token.borderSeparator)).frame(width: 20, height: 20).modifier(Slot())
            }
            .accessibilityLabel("Color").accessibilityValue(stroke.color.name).accessibilityIdentifier("lineToolbar_color")
            MMenu {
                ForEach(widths, id: \.self) { width in
                    MMenuChoice(title: inkWidthText(width), preview: AnyView(sample(width: CGFloat(width))), chosen: width == stroke.width) { editor.restyleSelection(width: width) }
                }
            } label: { Image(systemName: "lineweight").modifier(Slot()) }
                .accessibilityLabel("Thickness").accessibilityValue(inkWidthText(stroke.width)).accessibilityIdentifier("lineToolbar_thickness")
            MMenu {
                ForEach(LineStyle.allCases, id: \.self) { style in
                    MMenuChoice(title: style.rawValue.capitalized, preview: AnyView(sample(width: 2.5, style: style)), chosen: style == stroke.lineStyle) { editor.restyleSelection(lineStyle: style) }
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

    private func dot(_ color: ColorRGBA) -> some View {
        Circle().fill(color.swiftUIColor).overlay(MSwatchEdge(ink: color)).frame(width: 20, height: 20)
    }

    /// A short line as it will look, in the menus' text color.
    private func sample(width: CGFloat, style: LineStyle = .solid) -> some View {
        let dash: [CGFloat] = switch style { case .solid: []; case .dashed: [8, 6]; case .dotted: [0.1, 6] }
        return Path { $0.move(to: CGPoint(x: 5, y: 10)); $0.addLine(to: CGPoint(x: 39, y: 10)) }
            .stroke(DS.token.textPrimary, style: StrokeStyle(lineWidth: width, lineCap: .round, dash: dash)).frame(width: 44, height: 20)
    }

    private struct Slot: ViewModifier {
        func body(content: Content) -> some View {
            content.font(.system(size: 17)).foregroundStyle(DS.token.textPrimary).frame(width: 44, height: 44).contentShape(Rectangle())
        }
    }
}
