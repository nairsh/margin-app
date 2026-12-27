import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Editor chrome: tabs, top toolbar and the floating tool tray (refs 031, 032, 130–171).
/// Values are sampled from the reference screenshots; names stay semantic so a re-skin only edits this file.
extension DS.metric {
    static let trayHeight: CGFloat = 36
    static let trayCell: CGFloat = 33
    static let trayTop: CGFloat = 6
    static let optionsPanelWidth: CGFloat = 303
    static let narrowOptionsPanelWidth: CGFloat = 247
    static let previewHeight: CGFloat = 96
    /// Colour panel swatch: 33 pt cell at 37 pt pitch, 20 pt dot (ref 043).
    static let presetCell: CGFloat = 33
    static let presetDot: CGFloat = 20
    static let presetGap: CGFloat = 4
}

extension DS.chrome {
    static let tray = DS.adaptive(0xF5F5F5, 0x2A2C2D)
    static let trayStroke = DS.adaptive(0xDCDCDE, 0x3C3E40)
    /// The selected writing tool in the tray (ref 032: teal tint on dark, pale cyan on light).
    static let traySelection = DS.adaptive(0xBBDCE7, 0x4F8191)
    static let trayControlSelected = DS.adaptive(0xE3E3E5, 0x494A4E)
    static let trayHover = DS.adaptive(0x7B8082, 0x7B8082, lightAlpha: 0.16, darkAlpha: 0.28)
    static let trayGlyph = DS.adaptive(0x1E1B1B, 0xFFFFFF)
    static let trayDivider = DS.adaptive(0xD0D0D2, 0x4A4C4E)
    static let swatchEdge = DS.adaptive(0x000000, 0xFFFFFF, lightAlpha: 0.22, darkAlpha: 0.30)
}

/// The floating capsule under the top toolbar (ref 032). A rounded rectangle, not a full-width strip.
struct DSToolTray<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        HStack(spacing: DS.space.xxs, content: content)
            .padding(.horizontal, DS.space.xs).frame(height: DS.metric.trayHeight)
            .background(DS.chrome.tray, in: RoundedRectangle(cornerRadius: DS.radius.capsule))
            .overlay(RoundedRectangle(cornerRadius: DS.radius.capsule).strokeBorder(DS.chrome.trayStroke, lineWidth: DS.line.hairline))
            .dsShadow(DS.shadow.popover)
            .accessibilityElement(children: .contain)
    }
}

struct DSTrayDivider: View {
    var body: some View {
        Rectangle().fill(DS.chrome.trayDivider).frame(width: DS.line.hairline, height: DS.metric.smallToolbar.height)
            .padding(.horizontal, DS.space.xs).accessibilityHidden(true)
    }
}

/// One 33 pt cell in the tray: tool glyph, width sample, size glyph, colour well. `fill` is the selected background.
struct DSTrayCell<Content: View>: View {
    var selected = false
    var tint: Color? = nil
    var width: CGFloat = DS.metric.trayCell
    var action: () -> Void
    @ViewBuilder var content: () -> Content
    var body: some View {
        Button(action: action) {
            content().frame(width: width, height: DS.metric.trayCell).contentShape(Rectangle())
        }
        .buttonStyle(TrayCellStyle(selected: selected, tint: tint))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct TrayCellStyle: ButtonStyle {
    let selected: Bool
    let tint: Color?
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(DS.chrome.trayGlyph)
            .background {
                RoundedRectangle(cornerRadius: DS.radius.tool)
                    .fill(configuration.isPressed ? DS.token.controlActive : selected ? (tint ?? DS.chrome.trayControlSelected) : hovered ? DS.chrome.trayHover : .clear)
            }
            .animation(DS.motion.quick, value: selected)
            .onHover { hovered = $0 }
    }
}

/// Width choice: a short stroke of the preset's relative thickness.
struct DSWidthSample: View {
    let thickness: CGFloat
    var body: some View {
        Capsule().frame(width: 18, height: thickness)
    }
}

/// A colour slot in the tray. The selected slot shows a small chevron (it reopens the colour panel), as in ref 032.
struct DSTraySwatch: View {
    let color: Color
    let label: String
    var selected = false
    var action: () -> Void
    var body: some View {
        DSTrayCell(selected: false, action: action) {
            Circle().fill(color).frame(width: 23, height: 23)
                .overlay(Circle().strokeBorder(DS.chrome.swatchEdge, lineWidth: DS.line.hairline))
                .overlay {
                    if selected {
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                            .foregroundStyle(DS.token.textOnAccent).shadow(radius: 1)
                    }
                }
        }
        .accessibilityLabel(label)
        .accessibilityValue(selected ? "Selected" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .mHitOutset()   // 33 pt cell: 44 pt hit region on iPad
    }
}

/// Dashed "+" slot that saves the current colour (ref 032, Add Slot 27 × 27).
struct DSTrayAddSlot: View {
    var action: () -> Void
    var body: some View {
        DSTrayCell(action: action) {
            Circle().strokeBorder(DS.token.textSecondary, style: StrokeStyle(lineWidth: 1, dash: [3, 2.5])).frame(width: 23, height: 23)
                .overlay(Image(systemName: "plus").font(.system(size: 10, weight: .medium)).foregroundStyle(DS.token.textSecondary))
        }
        .accessibilityLabel("Add color slot")
    }
}

/// Uppercase caption, value on the right, slider below: the grouped slider card in the pen panel (ref 033).
struct DSLabelledSlider: View {
    let title: String
    let valueText: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: DS.space.xs) {
            HStack {
                Text(title.uppercased()).mText(.macSection).accessibilityHidden(true)
                Spacer()
                Text(valueText).mText(.macSection).monospacedDigit().accessibilityHidden(true)
            }
            Group {
                if let step { Slider(value: $value, in: range, step: step) } else { Slider(value: $value, in: range) }
            }.labelsHidden().tint(DS.token.accentFill).accessibilityLabel(title).accessibilityValue(valueText)
        }.foregroundStyle(DS.token.textPrimary).padding(.horizontal, DS.space.md).padding(.vertical, DS.space.sm)
    }
}

/// Icon over a label, 3-up selector (Fountain / Ball / Brush, Precision / Standard / Stroke; refs 033, 083).
struct DSChoiceTile: View {
    let title: String
    let symbol: String
    var selected = false
    var action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            VStack(spacing: DS.space.sm) {
                Image(systemName: symbol).font(.system(size: DS.metric.glyph)).foregroundStyle(selected ? DS.token.accentBlue : DS.token.textPrimary)
                Text(title).mText(.macCaption)
            }
            .foregroundStyle(DS.token.textPrimary).frame(maxWidth: .infinity).frame(height: 78).contentShape(Rectangle())
            .background(selected ? DS.token.surfaceRaised : hovered ? DS.token.controlHover : .clear, in: RoundedRectangle(cornerRadius: DS.radius.card))
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A stroke preview strip at the top of a pen panel: shows the real width, colour and style.
struct DSStrokePreview: View {
    let color: Color
    let width: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.self) private var environment
    /// Ink that would vanish into the panel (black ink in dark mode, white in light) previews in the text colour.
    private var shown: Color {
        let c = color.resolve(in: environment)
        let luminance = 0.2126 * c.linearRed + 0.7152 * c.linearGreen + 0.0722 * c.linearBlue
        return (scheme == .dark && luminance < 0.02) || (scheme == .light && luminance > 0.9) ? DS.token.textPrimary : color
    }
    var body: some View {
        Canvas { context, size in
            var path = Path()
            path.move(to: CGPoint(x: size.width * 0.12, y: size.height * 0.62))
            path.addCurve(to: CGPoint(x: size.width * 0.88, y: size.height * 0.4),
                          control1: CGPoint(x: size.width * 0.35, y: size.height * 1.05),
                          control2: CGPoint(x: size.width * 0.55, y: size.height * 0.05))
            context.stroke(path, with: .color(shown), style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
        .frame(height: DS.metric.previewHeight).accessibilityHidden(true)
    }
}

/// Body of an options popover: the native popover supplies arrow, material and the 13 pt wrapper margin
/// (refs 033…084), so this has a title row and content only.
struct DSOptionPanel<Content: View>: View {
    let title: String
    var width = DS.metric.optionsPanelWidth
    var settingsAction: (() -> Void)? = nil
    var editAction: (() -> Void)? = nil
    var editTitle = "Edit"
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: DS.space.sm) {
            HStack {
                if let settingsAction {
                    Button(action: settingsAction) { Image(systemName: "gearshape").frame(width: 28, height: 28).contentShape(Rectangle()) }
                        .buttonStyle(.plain).accessibilityLabel("Color settings").mHitOutset()
                }
                Text(title).mText(.macBodyEmphasised).frame(maxWidth: .infinity).accessibilityAddTraits(.isHeader)
                if let editAction {
                    Button(editTitle, action: editAction).buttonStyle(.plain).foregroundStyle(DS.token.accentBlue).mHitOutset()
                }
            }.frame(height: DS.metric.header - DS.space.sm)
            content()
        }
        .foregroundStyle(DS.token.textPrimary).padding(.horizontal, DS.space.xs).padding(.bottom, DS.space.xs)
        .frame(width: width)
        #if os(macOS)
        // Flat panel colour, not the popover's translucent material (refs 033, 043).
        .background(DS.token.surfaceWindow, ignoresSafeAreaEdges: .all)
        #endif
        .padding(DS.space.panelWrapper)
    }
}

/// A colour in the Presets / History grid: filled dot, a check when it is the current ink (ref 043).
struct DSPresetSwatch: View {
    let color: Color
    let label: String
    var selected = false
    var action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            Circle().fill(color).frame(width: DS.metric.presetDot, height: DS.metric.presetDot)
                .overlay(Circle().strokeBorder(DS.chrome.swatchEdge, lineWidth: DS.line.hairline))
                .overlay { if selected { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white).shadow(radius: 1) } }
                .frame(width: DS.metric.presetCell, height: DS.metric.presetCell).contentShape(Circle())
                .background(Circle().fill(hovered ? DS.chrome.trayHover : .clear))
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
        .accessibilityLabel(label).accessibilityAddTraits(selected ? .isSelected : [])
        .mHitOutset()   // 33 pt cell: 44 pt hit region on iPad
    }
}
