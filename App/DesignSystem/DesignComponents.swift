import SwiftUI

/// Hover and press fill shared by the toolbar icon button and the colour swatch.
private struct DSButtonStyle: ButtonStyle {
    let corner: CGFloat
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && configuration.isPressed
        let hover = enabled && hovered
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: corner).fill(pressed ? DS.token.controlActive : hover ? DS.token.controlHover : .clear)
            }
            .opacity(enabled ? 1 : DS.metric.disabledOpacity)
            .contentShape(RoundedRectangle(cornerRadius: corner))
            .onHover { hovered = $0 }
    }
}

/// Mac controls retain measured hit frames; touch platforms get at least 44 pt.
private extension View {
    func dsHitFrame(_ size: CGSize) -> some View {
        #if os(macOS)
        frame(width: size.width, height: size.height)
        #else
        frame(width: max(size.width, DS.metric.touchTarget), height: max(size.height, DS.metric.touchTarget))
        #endif
    }
}

struct DSToolbarIconButton: View {
    let symbol: String
    let label: String
    var small = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: small ? DS.metric.smallGlyph : DS.metric.glyph))
                .foregroundStyle(DS.token.textPrimary)
                .dsHitFrame(small ? DS.metric.smallToolbar : DS.metric.toolbar)
        }
        .buttonStyle(DSButtonStyle(corner: DS.radius.tool))
        .dsTooltip(label).accessibilityLabel(label)
        .mHitOutset()   // icon-only: 44 pt hit region on iPad over the source button list
    }
}

struct DSSeparator: View {
    var vertical = false
    var body: some View {
        Rectangle().fill(DS.token.borderSeparator)
            .frame(width: vertical ? DS.line.hairline : nil, height: vertical ? nil : DS.line.hairline)
            .accessibilityHidden(true)
    }
}

struct DSGroupedCard<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 0, content: content)
            .background(DS.token.surfaceRaised, in: RoundedRectangle(cornerRadius: DS.radius.card))
            .clipShape(RoundedRectangle(cornerRadius: DS.radius.card))
    }
}

struct DSColourSwatch: View {
    let color: Color
    let label: String
    var selected = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Circle().fill(color).padding(DS.metric.swatchInset)
                .overlay {
                    if selected { Circle().strokeBorder(DS.token.accentBlue, lineWidth: DS.line.ring) }
                }
                .frame(width: DS.metric.swatch, height: DS.metric.swatch)
                .dsHitFrame(DS.metric.smallToolbar)
        }
        .buttonStyle(DSButtonStyle(corner: DS.radius.capsule))
        .accessibilityLabel(label).accessibilityValue(selected ? "Selected" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .mHitOutset()   // 24–40 pt dots: 44 pt hit region on iPad
    }
}
