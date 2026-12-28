import MarginCore
import SwiftUI

/// A pinch on the page area (iPad).
///
/// While the fingers move, the pages are only scaled and moved as a picture (`PinchTransform`) and laid out once at the
/// end: a new layout for every step can't keep up with the fingers, and the page slid up to 700 pt away from them (THE-123).
/// Its own observable object, so a step redraws the small views that read it and not the whole editor.
@MainActor @Observable
final class PinchZoom {
    /// The page point at `fraction` stays at `location` in the page area, at zoom `level`.
    struct Hold {
        let pageID: UUID
        let fraction: CGPoint
        var location: CGPoint
        var level: CGFloat
    }
    /// The transform of the laid-out pages.
    private(set) var transform = CGAffineTransform.identity
    /// The zoom on screen, while it isn't the layout's.
    private(set) var level: CGFloat?
    /// Fingers are down, or the page eases to its resting place: scrolling is off.
    private(set) var engaged = false

    @ObservationIgnored private(set) var hold: Hold?
    /// The fingers are up: easing to where the pages will be laid out.
    @ObservationIgnored private(set) var settling: CADisplayLink?
    /// The zoom it eases to: the document's, also when something ends the easing early.
    @ObservationIgnored private(set) var goal: CGFloat?
    /// Zoom and finger spread when the fingers took hold, and from the fingers to the point they hold (`PageStackGeometry.grip`).
    @ObservationIgnored private var start: (level: CGFloat, spread: CGFloat, reach: CGSize) = (1, 1, .zero)
    /// The scroll view's content offset, kept up to date by the scroll view.
    @ObservationIgnored var scrolled = CGPoint.zero
    /// Where the scroll view was told to go and hasn't reported to be yet.
    @ObservationIgnored var landing: CGPoint?
    /// The last page jumped to, and the offset that shows it: it counts as current until the view leaves that place.
    @ObservationIgnored var arrival: (pageID: UUID, offset: CGPoint)?
    /// The places before panels opened or the iPad turned, for when that is undone.
    @ObservationIgnored var resizes = ResizeTrail()

    /// Also in mid-settle: new fingers catch the page where it is.
    func take(_ hold: Hold, spread: CGFloat, fingers: CGPoint) {
        settling?.invalidate(); settling = nil; goal = nil
        self.hold = hold; engaged = true
        start = (EditorZoom.unstretched(hold.level), spread, CGSize(width: hold.location.x - fingers.x, height: hold.location.y - fingers.y))
    }
    func update(spread: CGFloat, fingers: CGPoint) {
        hold?.level = EditorZoom.stretched(start.level * spread / start.spread)
        hold?.location = CGPoint(x: fingers.x + start.reach.width, y: fingers.y + start.reach.height)
    }
    /// Shows page `index`, laid out by `now`, as `target` will lay it out.
    func show(_ hold: Hold, page index: Int, laidOutBy now: PageStackGeometry, as target: PageStackGeometry) {
        let origin = now.origin(ofPage: index)
        let (scale, move) = target.magnify(page: index, fraction: hold.fraction, at: hold.location, laidOutAt: origin, width: now.pageWidth, scrolledTo: scrolled)
        transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: move.width, ty: move.height); level = hold.level
    }
    #if os(iOS)
    /// The fingers lifted off-centre, past an end or past a zoom limit: eases to `level` with the held point at `location`,
    /// then calls `done`. Keeps still while `waits`: a page that moved under the Pencil would bend the stroke. Steps with the
    /// screen's frames, so a touch finds the page where it is shown.
    func settle(to level: CGFloat, at location: CGPoint, waits: @escaping () -> Bool, step: @escaping () -> Void, done: @escaping () -> Void) {
        guard let from = hold, settling == nil else { return }
        goal = level
        // Reduce Motion: straight there.
        let duration = DS.motion.standard == nil ? 0 : TestHooks.current.slowMotion ? 1.5 : 0.25
        var last = CACurrentMediaTime(), passed = 0.0
        let link = CADisplayLink(target: FrameTarget { [weak self] link in
            guard let self, settling === link else { link.invalidate(); return }
            let now = CACurrentMediaTime()
            defer { last = now }
            guard !waits() else { return }
            passed += now - last
            let t = passed < duration ? passed / duration : 1, eased = 1 - pow(1 - t, 3)
            hold?.level = from.level + (level - from.level) * eased
            hold?.location = CGPoint(x: from.location.x + (location.x - from.location.x) * eased,
                                     y: from.location.y + (location.y - from.location.y) * eased)
            step()
            // Not when the step found the page deleted.
            if t >= 1, settling === link { done() }
        }, selector: #selector(FrameTarget.frame))
        link.add(to: .main, forMode: .common)
        settling = link
    }
    @MainActor private final class FrameTarget: NSObject {
        let step: (CADisplayLink) -> Void
        init(_ step: @escaping (CADisplayLink) -> Void) { self.step = step }
        @objc func frame(_ link: CADisplayLink) { step(link) }
    }
    #endif
    func reset() {
        settling?.invalidate(); settling = nil; goal = nil
        hold = nil
        if engaged { engaged = false }
        if !transform.isIdentity { transform = .identity }
        if level != nil { level = nil }
    }
}

/// On the scroll view's content. One effect: with `scaleEffect` and `offset`, SwiftUI showed a new place with the old size
/// for some frames, and far down a notebook that is a blank view.
struct PinchTransform: ViewModifier {
    let pinch: PinchZoom
    func body(content: Content) -> some View {
        content.transformEffect(pinch.transform)
    }
}

/// On the scroll view: its two-finger pan would move the page a second time.
struct PinchStopsScrolling: ViewModifier {
    let pinch: PinchZoom
    func body(content: Content) -> some View { content.scrollDisabled(pinch.engaged) }
}

/// Hands `content` the zoom on screen.
struct ZoomReader<Content: View>: View {
    let pinch: PinchZoom
    let zoom: CGFloat
    @ViewBuilder let content: (CGFloat) -> Content
    var body: some View { content(EditorZoom.clamped(pinch.level ?? zoom)) }
}

#if os(iOS)
/// UIKit's pinch: unlike `MagnifyGesture` it says where the fingers are now, and that it was cancelled (a system gesture,
/// an alert). Fingers and trackpad only: a Pencil and the hand holding it are no pinch.
struct PagePinch: UIGestureRecognizerRepresentable {
    let changed: (_ spread: CGFloat, _ location: CGPoint) -> Void
    let ended: () -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
        /// Asked for touches only: a trackpad's pinch has none and always comes through.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool { touch.type == .direct }
        /// Not from a resting palm, wherever it lies, while the Pencil writes.
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool { TouchCanvas.pencilCanvas == nil }
    }
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }
    func makeUIGestureRecognizer(context: Context) -> UIPinchGestureRecognizer {
        let pinch = UIPinchGestureRecognizer()
        pinch.delegate = context.coordinator
        return pinch
    }
    func handleUIGestureRecognizerAction(_ pinch: UIPinchGestureRecognizer, context: Context) {
        switch pinch.state {
        // A pinch on a trackpad has 0 touches. One finger lifted: UIKit's pinch goes on until both are up, and its middle jumps to the finger that's left. The
        // next step with two fingers starts afresh. The Pencil can start to write after the fingers came down.
        case .began, .changed:
            if pinch.numberOfTouches != 1, TouchCanvas.pencilCanvas == nil { changed(pinch.scale, context.converter.localLocation) } else { ended() }
        default: ended()
        }
    }
}
#endif
