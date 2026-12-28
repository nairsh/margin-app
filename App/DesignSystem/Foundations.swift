import MarginCore
import SwiftUI

// Foundations of the Figma V3.5 freeze (docs/UI): type, elevation, platform metrics, width classes, glass,
// focus and selection rings, hit regions. Colours are generated: `DS.token` in Tokens.generated.swift.
// New V3.5 components (`M*`) build only on these and on `DS.token`.

// MARK: - Type

/// A Figma text style. Instrument Sans for all app UI; sizes are the iPad default content size and scale with
/// Dynamic Type through `relativeTo`, all the way to AX5 (Figma B4 `139:84674` at AX3 and B4b `148:167854` at AX5).
/// On the Mac they stay fixed (system behaviour for custom fonts). Bars and toolbars cap their subtree with
/// `.mTypeRole(.toolbar)` / `.mTypeRole(.tabRow)` (`TypeRole`), so content text keeps the full
/// range while chrome keeps one line.
struct MTextStyle: Sendable {
    static let family = "Instrument Sans"

    let size: CGFloat
    let weight: Font.Weight
    /// Figma line height in points at the default size. SwiftUI has no exact line-height control before iOS 26;
    /// use it for fixed-height rows (`minHeight`), not for paragraph spacing.
    let lineHeight: CGFloat
    let relativeTo: Font.TextStyle
    var tracking: CGFloat = 0
    var uppercase = false

    var font: Font { Font.custom(Self.family, size: size, relativeTo: relativeTo).weight(weight) }
}

extension View {
    /// Applies a Figma text style: font, tracking and case.
    func mText(_ style: MTextStyle) -> some View {
        font(style.font).tracking(style.tracking).textCase(style.uppercase ? .uppercase : nil)
    }

    /// Clamps Dynamic Type for this subtree to the design-system cap for its role: content through AX5 (B4b),
    /// the toolbar at XXXL and the document tab row at XXL (handoff, "Type" and "Dynamic Type").
    func mTypeRole(_ role: TypeRole) -> some View {
        dynamicTypeSize(...role.maximum)
    }
}

#if os(iOS)
extension MTextStyle {
    /// Navigation bars draw their title with UIKit, so the app's typeface has to be set there once.
    @MainActor static func applyToNavigationBars() {
        func face(_ size: CGFloat, _ weight: UIFont.Weight, _ style: UIFont.TextStyle, atMost: CGFloat) -> UIFont {
            let descriptor = UIFontDescriptor(fontAttributes: [.family: family, .traits: [UIFontDescriptor.TraitKey.weight: weight]])
            return UIFontMetrics(forTextStyle: style).scaledFont(for: UIFont(descriptor: descriptor, size: size), maximumPointSize: atMost)
        }
        UINavigationBar.appearance().titleTextAttributes = [.font: face(headline.size, .semibold, .headline, atMost: 22)]
        UINavigationBar.appearance().largeTitleTextAttributes = [.font: face(titleLarge.size, .bold, .largeTitle, atMost: 44)]
    }
}
#endif

/// Where text lives decides how far it grows. Content scales through AX5 (handoff: "every UI style … scales to
/// AX5"; B4/B4b). Bars and toolbars cap where the design does so they keep a single line.
enum TypeRole {
    case content
    /// Editor and Mac toolbars (56 / 52 pt): caps at XXXL.
    case toolbar
    /// Document tab rows: caps at XXL.
    case tabRow

    var maximum: DynamicTypeSize {
        switch self {
        case .content: .accessibility5
        case .toolbar: .xxxLarge
        case .tabRow: .xxLarge
        }
    }
}

/// Layout changes the accessibility frames call for (B4 `139:84674` AX3, B4b `148:167854` AX5). Screens read it from
/// `\.mTypeMetrics`.
struct AdaptiveLayoutMetrics: Equatable {
    let category: DynamicTypeSize

    /// Grids give way to list rows at the accessibility sizes (B4/B4b "Document row"; handoff).
    var usesListLayout: Bool { category.isAccessibilitySize }

    /// Sidebar width: 260 pt at the standard sizes, 360 pt at AX1–AX3 (B4 = AX3) and 400 pt at AX4–AX5 (B4b).
    var sidebarWidth: Double {
        guard category.isAccessibilitySize else { return 260 }
        return category >= .accessibility4 ? 400 : 360
    }

    /// Sidebar row pitch: 44 pt at the standard sizes, 61 pt at AX3 (B4) and 72 pt at AX5 (B4b); the values between
    /// are interpolated.
    var sidebarRowHeight: Double {
        switch category {
        case .xLarge: 48
        case .xxLarge: 52
        case .xxxLarge: 56
        case .accessibility1: 57
        case .accessibility2: 59
        case .accessibility3: 61
        case .accessibility4: 66
        case .accessibility5: 72
        default: 44
        }
    }

    /// Sidebar row icon: 18 pt at the standard sizes, 30 pt at AX3 (B4) and 36 pt at AX5 (B4b).
    var sidebarIconSize: Double {
        switch category {
        case .accessibility1, .accessibility2: 28
        case .accessibility3: 30
        case .accessibility4: 33
        case .accessibility5: 36
        default: 18
        }
    }
}

// MARK: - Elevation

struct MShadow: Sendable {
    let x: CGFloat
    let y: CGFloat
    /// Figma blur. SwiftUI's shadow radius is about half of it.
    let blur: CGFloat
    let opacity: Double
}

struct MElevation: Sendable {
    let first: MShadow
    let second: MShadow?
    init(_ first: MShadow, _ second: MShadow? = nil) { self.first = first; self.second = second }
}

extension View {
    /// Figma effect style (Elevation/Card, Popover, Sheet). Shadows stay black in Dark mode, as in Figma.
    @ViewBuilder func mElevation(_ elevation: MElevation) -> some View {
        if let second = elevation.second { mShadow(elevation.first).mShadow(second) } else { mShadow(elevation.first) }
    }

    private func mShadow(_ s: MShadow) -> some View {
        shadow(color: .black.opacity(s.opacity), radius: s.blur / 2, x: s.x, y: s.y)
    }
}

// MARK: - Platform metrics

/// The sizes that differ between iPad and Mac. V3.5 components are one view each; they read these instead of
/// branching on the platform (handoff, recommendation 2).
struct MPlatformMetrics: Sendable, Equatable {
    /// Effective hit region for every control: 44 pt on iPad (`v35/size/hit-ipad`), 28 pt on Mac (`hit-mac`).
    let hitTarget: CGFloat
    /// Sidebar row pitch: 44 pt (34 pt visual pill) on iPad, 28 pt on Mac.
    let sidebarRow: CGFloat
    let sidebarWidth: CGFloat
    /// Editor toolbar: flat 56 pt bar on iPad, integrated 52 pt toolbar on Mac.
    let toolbarHeight: CGFloat
    /// Page pill distance from the trailing edge.
    let pagePillInset: CGFloat
    let isMac: Bool

    static let iPad = MPlatformMetrics(hitTarget: DS.token.sizeHitIpad, sidebarRow: DS.token.sizeSidebarRowIpad,
                                       sidebarWidth: 260, toolbarHeight: 56, pagePillInset: 16, isMac: false)
    static let mac = MPlatformMetrics(hitTarget: DS.token.sizeHitMac, sidebarRow: DS.token.sizeSidebarRowMac,
                                      sidebarWidth: 240, toolbarHeight: 52, pagePillInset: 14, isMac: true)
    #if os(macOS)
    static let current = mac
    #else
    static let current = iPad
    #endif
}

extension EnvironmentValues {
    /// iPad or Mac metrics. Previews and the component gallery can override it to show the other platform.
    @Entry var mMetrics: MPlatformMetrics = .current
    /// Layout class of the window's width. Set once near the root with `.mMeasuresWidthClass()`.
    @Entry var mWidthClass: WidthClass = .regular
    /// Room the window's close, minimise and full-screen buttons need at the top leading corner, beyond the usual side
    /// inset: iPadOS 26 draws them over the app while its window is smaller than the screen (Figma B1: 82 pt from the
    /// edge). 0 full screen, and for whatever isn't in that corner. Set with the width class.
    @Entry var mWindowButtons: CGFloat = 0
    /// iPhone, or an iPad window under `WidthClass.workspaceMinimum`: the library and the editor swap places instead of
    /// sharing the workspace. Set once by `MarginScene`. The only other width rule is `mWidthClass`; a view never reads
    /// `horizontalSizeClass`, which iPadOS reports as compact for windows that do get the workspace.
    @Entry var mPhoneLayout = false
    /// Stroke widths for the system Contrast setting (V3.5 freeze: 1.5 → 2 pt tool ring, 2 → 3 pt active pane edge and
    /// focus ring, 1 → 1.5 pt hairline; table in MarginCore `StrokeMetrics`). Set once near the root with `.mAccessibilityMetrics()`.
    @Entry var mStroke: StrokeMetrics = .standard
    /// Layout changes for the current Dynamic Type size (B4 AX3, B4b AX5). Set by `.mAccessibilityMetrics()`.
    @Entry var mTypeMetrics: AdaptiveLayoutMetrics = AdaptiveLayoutMetrics(category: .large)
    /// The system Reduce Transparency setting, so `.mGlass` and views share one value.
    @Entry var mReduceTransparency: Bool = false
}

extension StrokeMetrics {
    var hairlineWidth: CGFloat { CGFloat(hairline) }
    var focusRingWidth: CGFloat { CGFloat(focusRing) }
    var toolRingWidth: CGFloat { CGFloat(toolRing) }
    var paneEdgeWidth: CGFloat { CGFloat(paneEdge) }
    var selectionRingWidth: CGFloat { CGFloat(selectionRing) }
}

extension View {
    /// Publishes contrast, Dynamic Type layout and Reduce Transparency at the scene root.
    func mAccessibilityMetrics() -> some View {
        modifier(MAccessibilityMetricsModifier())
            #if os(iOS) && DEBUG
            .testTypeSize()
            #endif
    }
}

private struct MAccessibilityMetricsModifier: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        content
            #if DEBUG
            .overlay(alignment: .topLeading) { if TestHooks.current.reset { MAccessibilityProbe() } }
            #endif
            .environment(\.mStroke, StrokeMetrics(increasedContrast: contrast == .increased))
            .environment(\.mTypeMetrics, AdaptiveLayoutMetrics(category: typeSize))
            .environment(\.mReduceTransparency, reduceTransparency)
    }
}

extension View {
    /// Measures this view's width and publishes its `WidthClass` to the subtree.
    func mMeasuresWidthClass() -> some View { modifier(MWidthClassReader()) }
}

private struct MWidthClassReader: ViewModifier {
    @State private var widthClass: WidthClass = .regular
    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: WidthClass.self) { WidthClass(width: $0.size.width) } action: { widthClass = $0 }
            .environment(\.mWidthClass, widthClass)
            .modifier(MWindowButtonsReader())
    }
}

extension View {
    /// Publishes `\.mWindowButtons` to the subtree. The root has it; a full-screen cover needs its own.
    func mMeasuresWindowButtons() -> some View { modifier(MWindowButtonsReader()) }
}

private struct MWindowButtonsReader: ViewModifier {
    @State private var corner: CGFloat = 0
    func body(content: Content) -> some View {
        content
            .background {
                Color.clear.ignoresSafeArea().onGeometryChange(for: CGFloat.self) { proxy in
                    #if os(iOS)
                    if #available(iOS 26, *) { return proxy.containerCornerInsets.topLeading.width }
                    #endif
                    return 0
                } action: { corner = $0 }
            }
            // The system's inset ends 2 pt after its buttons: 8 pt more keeps the first icon about as far from them as from the next
            // icon. The bars add 12 pt themselves, which also clears the small inset of the screen's own round corners.
            .environment(\.mWindowButtons, isPad && corner > 40 ? corner + 8 - 12 : 0)
    }

    private var isPad: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }
}

// MARK: - Glass

extension View {
    /// The V3.5 floating material: focus toolbar, page pill, popover chrome. Never behind content or menu text.
    /// Native Liquid Glass on iOS/macOS 26 and later. The opaque `glass/solid` fallback is used on older systems,
    /// in dark mode, with Reduce Transparency, and with Increase Contrast (where the Figma glass tint is opaque).
    /// `opaque`: always the fallback, for small text over anything that can be on a page.
    func mGlass<S: Shape>(in shape: S, opaque: Bool = false) -> some View { modifier(MGlassModifier(shape: shape, opaque: opaque)) }
}

private struct MGlassModifier<S: Shape>: ViewModifier {
    let shape: S
    let opaque: Bool
    @Environment(\.mReduceTransparency) private var reduceTransparency
    @Environment(\.mStroke) private var stroke
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        // Reduce Transparency and Increase Contrast both use the opaque `glass/solid` token (handoff, "Materials"). Dark
        // mode too: the paper under it stays white, which makes system glass light and the white text on it unreadable.
        if opaque || reduceTransparency || scheme == .dark || contrast == .increased || stroke.increasedContrast {
            solid(content)
        } else if #available(iOS 26.0, macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            solid(content)
        }
    }

    private func solid(_ content: Content) -> some View {
        content
            .background(DS.token.glassSolid, in: shape)
            .overlay(shape.stroke(DS.token.glassEdge, lineWidth: stroke.hairlineWidth))
            .mElevation(.popover)
    }
}

// MARK: - Rings and edges

extension View {
    /// Keyboard focus ring (Full Keyboard Access, Tab on Mac): 2 pt `accent/blue`, drawn just outside the shape
    /// (Button, Segment, ToolButton) or `inside` it (SearchField, ActionBarItem), as in Figma. Apply inside the
    /// focusable view, e.g. in a ButtonStyle's body, so `isFocused` refers to that control.
    func mFocusRing<S: InsettableShape>(_ shape: S, inside: Bool = false) -> some View {
        modifier(MFocusRingModifier(shape: shape, inside: inside))
    }

    /// Makes the control hit-test at least the platform target (44 × 44 pt on iPad) without changing the layout: only
    /// the tappable shape grows past the visual edge, centred on it. For controls whose Figma size is under 44 pt
    /// (32 pt pop-up button, 34 pt segment track).
    func mHitOutset() -> some View { modifier(MHitOutsetModifier()) }

    /// The same size for VoiceOver only, where touches are handled another way (a switch).
    func mAccessibilityOutset() -> some View { contentShape(.accessibility, MHitShape(minSide: MPlatformMetrics.current.hitTarget)) }

    /// With Increase Contrast, an edge around a control that is otherwise only a pale fill (a field, a pop-up button).
    func mContrastEdge(_ shape: some InsettableShape) -> some View { modifier(MContrastEdgeModifier(shape: shape)) }

    /// With Increase Contrast, a line around a slider's track: the system draws the empty part very pale.
    func mContrastTrack() -> some View { modifier(MContrastTrackModifier()) }
}

private struct MContrastEdgeModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.mStroke) private var stroke
    func body(content: Content) -> some View {
        content.overlay {
            if stroke.increasedContrast { shape.strokeBorder(DS.token.borderSubtle, lineWidth: stroke.hairlineWidth).allowsHitTesting(false) }
        }
    }
}

private struct MContrastTrackModifier: ViewModifier {
    @Environment(\.mStroke) private var stroke
    func body(content: Content) -> some View {
        content.background {
            if stroke.increasedContrast { Capsule().fill(DS.token.borderSubtle).frame(height: 9) }
        }
    }
}

private struct MFocusRingModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let inside: Bool
    @Environment(\.isFocused) private var isFocused
    @Environment(\.mStroke) private var stroke
    func body(content: Content) -> some View {
        content.overlay {
            if isFocused {
                shape.inset(by: inside ? 0 : -stroke.focusRingWidth)
                    .strokeBorder(DS.token.accentBlue, lineWidth: stroke.focusRingWidth)
            }
        }
    }
}

private struct MHitOutsetModifier: ViewModifier {
    @Environment(\.mMetrics) private var metrics
    func body(content: Content) -> some View { content.contentShape(MHitShape(minSide: metrics.hitTarget)) }
}

/// The view's rectangle, grown on each axis that is shorter than `minSide`.
private struct MHitShape: Shape {
    let minSide: CGFloat
    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: -max(0, (minSide - rect.width) / 2), dy: -max(0, (minSide - rect.height) / 2)))
    }
}
