import SwiftUI

// Every animation in the app (THE-59). Three speeds and three ways to come and go, with Reduce Motion built in: nothing
// moves then, things only fade. All are springs without a bounce, so an animation that is reversed halfway turns round
// from where it is, at the speed it had. An animation never delays an action or blocks a touch.
//
//     Group { if shown { Panel().transition(DS.motion.slide(.bottom)) } }
//         .animation(DS.motion.standard, value: shown)
//
// - `.animation(_:value:)` goes outside the `if`, on the smallest container of what moves. It then plays both ways however
//   the state changed: a button, a binding, a task. `withAnimation` at one of the call sites is how things end up opening
//   smoothly and closing at once.
// - The transition goes on what the `if` itself adds. Two views in one `if` need one each.
// - Not in the transition itself (`.opacity.animation(…)`): what is around it then doesn't move with it.
extension DS.motion {
    /// A small change in place: a selection, a chevron, a tab.
    static var quick: Animation? { curve(0.2) }
    /// Pop-ups and toasts.
    static var standard: Animation? { curve(0.25) }
    /// Sidebars, bars that take room from the page, and changing the whole screen.
    static var panel: Animation? { curve(0.3) }
    /// The same for Core Animation (`PageGlide`); nil with Reduce Motion.
    static var panelSeconds: Double? { seconds(0.3) }

    private static func curve(_ duration: Double) -> Animation? { seconds(duration).map { .smooth(duration: $0) } }
    private static func seconds(_ duration: Double) -> Double? { reduced ? nil : TestHooks.current.slowMotion ? duration * 6 : duration }

    /// Read here and not from the environment, so no call site can forget it.
    private static var reduced: Bool {
        #if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        UIAccessibility.isReduceMotionEnabled
        #endif
    }

    /// In from `edge` and out the same way.
    static func slide(_ edge: Edge) -> AnyTransition { reduced ? fade : .move(edge: edge).combined(with: fade) }
    /// A bar or sidebar that takes room from the page. Only the bar slides: a page that slid along would bend a stroke that
    /// starts meanwhile, so it makes room at once, and at most its picture glides (`PageGlide`). Don't put an `.animation`
    /// around a bar and the page.
    static func bar(_ edge: Edge) -> AnyTransition { reduced ? fade : slide(edge).animation(DS.motion.panel) }
    /// Grows a little out of the control it belongs to.
    static func pop(_ anchor: UnitPoint = .center) -> AnyTransition {
        reduced ? fade : .scale(scale: 0.96, anchor: anchor).combined(with: fade)
    }
    /// With Reduce Motion the speeds above are nil, so here the fade brings its own.
    static var fade: AnyTransition {
        let fade: AnyTransition = reduced ? .opacity.animation(.easeInOut(duration: 0.15)) : .opacity
        return fade.combined(with: AnyTransition(LetsTouchesThrough()))
    }
}

/// A view on its way out no longer takes touches: a spring's last, invisible part is long, and the tap after "Done"
/// went to the closed sheet's dim layer instead of the button seen under it.
private struct LetsTouchesThrough: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View { content.allowsHitTesting(phase != .didDisappear) }
}

/// `DS.motion.slide(.trailing)` for the page sidebar. SwiftUI shows it in place at once when its button opens it, whatever
/// animation the change or the transition has (THE-148), so the way in starts when the view appears.
struct SlidesIn: ViewModifier {
    let width: CGFloat
    /// Open from the start: it is just there.
    let atOnce: Bool
    @State private var shown = false
    func body(content: Content) -> some View {
        let inPlace = shown || atOnce
        content.offset(x: inPlace || DS.motion.panel == nil ? 0 : width).opacity(inPlace ? 1 : 0)
            .onAppear { withAnimation(DS.motion.panel ?? .easeInOut(duration: 0.15)) { shown = true } }
            .transition(.asymmetric(insertion: .identity, removal: DS.motion.slide(.trailing)))
    }
}
