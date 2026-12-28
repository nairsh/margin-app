import MarginCore
import SwiftUI

// The pen preset chip of the N2 pop-up (phase 5a). Colours are `DS.token`, type is `MTextStyle`.

/// Figma: PenPreset `25:3079`. A full pen (type + colour + width) as a mini stroke on a small round chip: white in light
/// mode, dark in dark mode, and the other way round for ink that couldn't be seen on it. A 30 pt circle; selected =
/// 2 pt `accent/blue` ring around it, 34 pt wide, so it stays clear of the next chip. 36 × 44 pt.
struct MPenPresetChip: View {
    let preset: PenPreset
    var selected = false
    /// Edit mode (N2 "Edit"): shows the remove badge instead of applying.
    var editing = false
    /// T2b: a wide marker stroke in the full colour instead of a pen line.
    var highlighter = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            MPenPresetMark(color: preset.color, width: preset.width, selected: selected, highlighter: highlighter)
                .overlay(alignment: .topTrailing) {
                    if editing {
                        Image(systemName: "minus.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(DS.token.accentRed, DS.token.surfaceRaised)
                            .offset(x: 3, y: 1)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(MPressStyle())
        .mHitOutset()   // 36 pt chip: 44 pt hit region on iPad
        .accessibilityLabel("\(preset.color.name) \(highlighter ? "highlighter" : preset.penStyle.rawValue + " pen"), \(inkWidthText(preset.width))")
        // Selected is the Selected trait (not a value word), as in the other selected controls.
        .accessibilityValue(editing ? "Editing" : "")
        .accessibilityHint(editing ? "Removes this pen" : highlighter ? "Applies this highlighter" : "Applies this pen")
        .accessibilityAddTraits(selected && !editing ? .isSelected : [])
    }
}

/// The chip's drawing: a pen's colour and width as a small rising stroke.
struct MPenPresetMark: View {
    let color: ColorRGBA
    let width: Float
    var selected = false
    var highlighter = false
    @Environment(\.mStroke) private var stroke
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let ring = selected ? stroke.focusRingWidth : 1
        ZStack {
            Circle().fill(DS.token.surfaceRaised).frame(width: 30, height: 30)
                .environment(\.colorScheme, dark != color.vanishes(onDark: dark) ? .dark : .light)
            Circle().strokeBorder(selected ? DS.token.accentBlue : DS.token.borderSeparator, lineWidth: ring)
                .frame(width: 30 + 2 * ring, height: 30 + 2 * ring)
            Path { path in
                path.move(to: CGPoint(x: 11, y: 29))
                path.addCurve(to: CGPoint(x: 18, y: 21), control1: CGPoint(x: 14, y: 23), control2: CGPoint(x: 17, y: 22))
                path.addCurve(to: CGPoint(x: 25, y: 15), control1: CGPoint(x: 20, y: 19), control2: CGPoint(x: 22, y: 16))
            }
            .stroke(highlighter ? ColorRGBA(r: color.r, g: color.g, b: color.b).swiftUIColor : color.swiftUIColor,
                    style: StrokeStyle(lineWidth: highlighter ? 6 : max(1.5, min(CGFloat(width), 4)), lineCap: highlighter ? .butt : .round))
        }
        .frame(width: 36, height: 44)
    }
}

/// The edge of an ink swatch: a hairline, or a clear line where the ink would vanish into the surface (black ink in dark
/// mode, white in light).
struct MSwatchEdge: View {
    let ink: ColorRGBA
    var width: CGFloat = 1
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let vanishes = ink.vanishes(onDark: scheme == .dark)
        Circle().strokeBorder(vanishes ? DS.token.textTertiary : DS.token.borderSubtle, lineWidth: vanishes ? max(1, width) : width)
    }
}
