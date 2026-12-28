import MarginCore
import SwiftUI

/// The Margin workspace look: a soft window, a 240 pt sidebar that stays put, and the main area as an opaque card.
/// Colours come from `DS.token`; the two below have no V3.5 token with the same values yet. All type is Instrument
/// Sans (OFL, `App/Fonts`), as in the V3.5 freeze.
extension DS {
    enum workspace {
        // MARK: Colour
        static let star = DS.adaptive(0xE0A82E, 0xF0BE4A)
        static let thumbLine = DS.adaptive(0xDBDEE5, 0x3A3A44)

        // MARK: Type
        static let cardTitle = ui(15, .semibold, .headline)
        static let rowTitle = ui(15, .medium, .body)
        static let body = ui(15, .regular, .body)
        static let date = ui(13, .regular, .subheadline)

        static func ui(_ size: CGFloat, _ weight: Font.Weight, _ style: Font.TextStyle) -> Font {
            Font.custom(MTextStyle.family, size: size, relativeTo: style).weight(weight)
        }
        /// For an SF Symbol: a fixed size, because symbols are not text.
        static func glyph(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight) }

        // MARK: Metrics
        static let pagePadding = EdgeInsets(top: 28, leading: 40, bottom: 28, trailing: 40)
        static let cardRadius: CGFloat = 12
        static let tool = CGSize(width: 28, height: 28)
        static let toolGlyph: CGFloat = 15
        /// Touch screens get 8 pt more per tool: 36 pt, still compact, easier to hit with a finger than the Mac's 28.
        #if os(iOS)
        static let touchExtra: CGFloat = 8
        #else
        static let touchExtra: CGFloat = 0
        #endif
    }
}

// MARK: - Surfaces

extension View {
    /// A card with the 1 pt hairline border and 12 pt corners (folder cards, lists, search results).
    func wsCard(fill: Color = DS.token.surfacePaper) -> some View {
        background(fill, in: RoundedRectangle(cornerRadius: DS.workspace.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: DS.workspace.cardRadius).strokeBorder(DS.token.borderSubtle))
    }
}

/// A template image from the asset catalog ("Margin" + name), tinted by the caller.
struct WSAsset: View {
    let name: String
    var size: CGFloat? = nil
    init(_ name: String, size: CGFloat? = nil) { self.name = name; self.size = size }
    var body: some View {
        if let size {
            Image(decorative: "Margin" + name).resizable().renderingMode(.template).scaledToFit().frame(width: size, height: size)
        } else {
            Image(decorative: "Margin" + name).renderingMode(.template)
        }
    }
}

// MARK: - Folder art

/// Back, front and glyph colours of a folder. Folders keep a single stored colour (the front); older libraries'
/// colours snap to the nearest of these.
struct WSFolderPalette {
    let name: String
    let front: ColorRGBA
    let back: ColorRGBA
    let glyph: ColorRGBA

    static let all: [WSFolderPalette] = [
        .init(name: "Lilac", front: .init(hex: 0xC6A6F2), back: .init(hex: 0xA97FE6), glyph: .init(hex: 0x7A55B8)),
        .init(name: "Lemon", front: .init(hex: 0xF5E382), back: .init(hex: 0xEBCB4F), glyph: .init(hex: 0x9A8530)),
        .init(name: "Sky", front: .init(hex: 0x8EBCF6), back: .init(hex: 0x5C9BEA), glyph: .init(hex: 0x3D6FAE)),
        .init(name: "Mint", front: .init(hex: 0xA6E0B8), back: .init(hex: 0x6CC488), glyph: .init(hex: 0x3C8A55)),
        .init(name: "Rose", front: .init(hex: 0xF4B3C8), back: .init(hex: 0xE57FA0), glyph: .init(hex: 0xA8466A)),
        .init(name: "Apricot", front: .init(hex: 0xF8C99A), back: .init(hex: 0xEE9A4F), glyph: .init(hex: 0xA9622A)),
    ]

    static func `for`(_ color: ColorRGBA?, id: UUID) -> WSFolderPalette {
        guard let color else { return all[Int(id.uuid.0) % all.count] }
        func distance(_ p: WSFolderPalette) -> Int {
            let dr = Int(p.front.r) - Int(color.r), dg = Int(p.front.g) - Int(color.g), db = Int(p.front.b) - Int(color.b)
            return dr * dr + dg * dg + db * db
        }
        return all.min { distance($0) < distance($1) }!
    }
}

/// The folder's tab and body (Figma 60 × 46), drawn so any palette and size works.
private struct WSFolderBack: Shape {
    func path(in rect: CGRect) -> Path {
        let s = rect.width / 60
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
        var path = Path()
        path.move(to: p(0, 40))
        path.addLine(to: p(0, 7))
        path.addQuadCurve(to: p(5, 2), control: p(0, 2))
        path.addLine(to: p(19.5, 2))
        path.addQuadCurve(to: p(22.5, 3.3), control: p(21.3, 2))
        path.addLine(to: p(24.9, 5.7))
        path.addQuadCurve(to: p(27.9, 7), control: p(26.1, 7))
        path.addLine(to: p(55, 7))
        path.addQuadCurve(to: p(60, 12), control: p(60, 7))
        path.addLine(to: p(60, 40))
        path.closeSubpath()
        return path
    }
}

struct WSFolderIcon: View {
    let folder: Folder
    let width: CGFloat

    var body: some View {
        let s = width / 60
        let palette = WSFolderPalette.for(folder.color, id: folder.id)
        ZStack(alignment: .topLeading) {
            WSFolderBack().fill(palette.back.swiftUIColor)
            RoundedRectangle(cornerRadius: 5 * s).fill(palette.front.swiftUIColor)
                .frame(width: width, height: 34 * s).offset(y: 12 * s)
            Capsule().fill(.white.opacity(0.45)).frame(width: 59 * s, height: 1.2 * s).offset(x: 0.5 * s, y: 12.5 * s)
            if let symbol = folder.symbol { WSFolderGlyph(symbol: symbol, size: 16 * s).foregroundStyle(palette.glyph.swiftUIColor).offset(x: 22 * s, y: 21 * s) }
        }
        .frame(width: width, height: 46 * s)
        .shadow(color: .black.opacity(0.10), radius: 1.5 * s, y: 1.5 * s)
        .accessibilityHidden(true)
    }
}

/// Margin's own subject glyphs where they exist (Σ, atom, leaf), SF Symbols for the rest.
struct WSFolderGlyph: View {
    let symbol: String
    let size: CGFloat
    var body: some View {
        switch symbol {
        case "sum": WSAsset("Sigma", size: size)
        case "atom": WSAsset("Atom", size: size)
        case "leaf": WSAsset("Leaf", size: size)
        default: Image(systemName: symbol).font(DS.workspace.glyph(size * 0.78, .medium)).frame(width: size, height: size)
        }
    }
}

// MARK: - Document type icons

/// Figma: Icon/notebook `2:170` and Icon/pdf `2:183`. What a document is, wherever its name shows (title, tabs, cards,
/// lists). Takes the foreground style around it.
struct MDocIcon: View {
    let pdf: Bool
    var size: CGFloat = 16
    var body: some View {
        Image(decorative: pdf ? "DocPDF" : "DocNotebook").resizable().renderingMode(.template).frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

extension NotebookSummary {
    /// "PDF" or "Notes": what the library's type filter and row meta lines call a document.
    var kindName: String { hasPDF ? "PDF" : "Notebook" }
    var pagesText: String { pageCountText(pageCount) }
}

/// "1 page", "12 pages".
func pageCountText(_ count: Int) -> String { count == 1 ? "1 page" : "\(count) pages" }

// MARK: - Controls

/// A 28 pt toolbar button with a 15 pt glyph (editor tools row, tab bar).
struct WSToolButton: View {
    let symbol: String
    let label: String
    var selected = false
    var width: CGFloat = DS.workspace.tool.width
    var height: CGFloat = DS.workspace.tool.height
    var selectionRing = false
    var iconAsset: String? = nil
    /// A small arrow beside the icon: another tap opens options (THE-130).
    var showsOptions = false
    /// Shown in the tooltip only; VoiceOver reads the plain label.
    var shortcut: String? = nil
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Group {
                if let iconAsset { Image(iconAsset) }
                else { Image(systemName: symbol).font(DS.workspace.glyph(DS.workspace.toolGlyph)) }
            }
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(selected ? DS.token.accentBlue : DS.token.textSecondary)
                // Both inside the button's own frame, so the row doesn't move when the tool changes.
                .offset(x: showsOptions ? -4 : 0)
                .frame(width: width + DS.workspace.touchExtra, height: height + DS.workspace.touchExtra)
                .overlay(alignment: .trailing) {
                    if showsOptions { MOptionsArrow() }
                }
        }
        .buttonStyle(WSToolStyle(selected: selected, selectionRing: selectionRing))
        .help(shortcut.map { "\(label) (\($0))" } ?? label).accessibilityLabel(label).accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityShowsLargeContentViewer {
            Label { Text(label) } icon: { if let iconAsset { Image(iconAsset) } else { Image(systemName: symbol) } }
        }
        .mHitOutset()   // 36 pt workspace tool: 44 pt hit region on iPad
    }
}

/// On the chosen tool's button: another tap opens its options.
struct MOptionsArrow: View {
    var body: some View {
        Image(systemName: "chevron.down").font(DS.workspace.glyph(7, .bold)).foregroundStyle(DS.token.accentBlue)
            .padding(.trailing, 7).allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct WSToolStyle: ButtonStyle {
    var selected = false
    var selectionRing = false
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.mStroke) private var stroke

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: selectionRing ? 9 : 7)
        let fill = selected ? (selectionRing ? DS.token.toolSelectedFill : DS.token.controlSelected)
            : configuration.isPressed ? DS.token.controlActive : hovered && enabled ? DS.token.controlHover : .clear
        configuration.label
            .background {
                shape.fill(fill)
                    .overlay {
                        if selected && selectionRing {
                            shape.strokeBorder(DS.token.toolSelectedRing, lineWidth: stroke.toolRingWidth)
                        }
                    }
                    .padding(selectionRing ? 4 : 0)
            }
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .opacity(enabled ? 1 : DS.metric.disabledOpacity)
    }
}

/// Page header: Title/Large.
struct WSPageHeader: View {
    let title: String
    var body: some View {
        Text(title).mText(.titleLarge).foregroundStyle(DS.token.textPrimary).lineLimit(1).accessibilityAddTraits(.isHeader)
    }
}

/// A heading inside a page: "Recent", "Folders", "Documents".
struct MSectionTitle: View {
    let title: String
    var style = MTextStyle.headline
    var body: some View {
        Text(title).mText(style).foregroundStyle(DS.token.textPrimary).accessibilityAddTraits(.isHeader)
    }
}

/// The empty state for a page with nothing in it yet.
struct WSEmpty: View {
    let symbol: String
    let title: String
    let message: String
    @ScaledMetric(relativeTo: .title) private var iconSize: CGFloat = 30
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(DS.workspace.glyph(iconSize, .light)).foregroundStyle(DS.token.textTertiary)
                .accessibilityHidden(true)
            Text(title).font(DS.workspace.cardTitle).foregroundStyle(DS.token.textPrimary).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
            Text(message).font(DS.workspace.date).foregroundStyle(DS.token.textSecondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.horizontal, 24).padding(.vertical, 48)
    }
}

extension View {
    /// A system List, Form or page in a sheet: the app's type, background and accent under the same header as `MSheet`.
    /// The buttons sit where every other sheet has them: Cancel at the left, the one blue button at the right. Return
    /// doesn't press the blue button here, because these pages have fields where Return ends the typing. Inside a
    /// `NavigationStack` a pushed page calls it too, with "Back" as its `cancelTitle`.
    func mSheetPage(_ title: String, cancelTitle: String = "Cancel", cancel: (() -> Void)? = nil,
                    confirmTitle: String = "Done", confirmDisabled: Bool = false, confirm: (() -> Void)? = nil,
                    cancelIdentifier: String = "", confirmIdentifier: String = "") -> some View {
        font(MTextStyle.body.font)
            .scrollContentBackground(.hidden).background(DS.token.surfaceWindow)
            .contentMargins(.top, 4, for: .scrollContent)   // a form leaves room for a large title otherwise
            .safeAreaInset(edge: .top, spacing: 0) {
                MSheetHeader(title: title, cancelTitle: cancelTitle, cancel: cancel, confirmTitle: confirmTitle,
                             confirmDisabled: confirmDisabled, confirm: confirm, cancelIdentifier: cancelIdentifier,
                             confirmIdentifier: confirmIdentifier, confirmOnReturn: false)
                    .padding(.top, 16).padding(.horizontal, 24).padding(.bottom, 10)
                    .background(DS.token.surfaceWindow)
            }
            .tint(DS.token.accentBlue)
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            #else
            // The Mac's own form style puts labels in a column that a narrow sheet cuts off.
            .formStyle(.grouped)
            #endif
    }
}

// Use the native switch and keep the workspace accent on other controls.
struct MarginSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(isOn: configuration.$isOn) { configuration.label }
            .toggleStyle(.switch)
            #if os(iOS)
            .tint(Color(uiColor: .systemGreen))
            // The system's switch takes touches only on its own 28 pt. A 44 pt area behind it, at the row's end, takes
            // the ones just above and below, and VoiceOver gets a frame of that height.
            .mAccessibilityOutset()
            .background(alignment: .trailing) {
                Color.clear.frame(width: 64, height: 44).contentShape(Rectangle())
                    .onTapGesture { withAnimation(DS.motion.quick) { configuration.isOn.toggle() } }
                    .accessibilityHidden(true)
            }
            #endif
    }
}

extension ToggleStyle where Self == MarginSwitchStyle {
    static var marginSwitch: Self { Self() }
}
