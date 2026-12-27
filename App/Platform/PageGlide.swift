#if os(iOS)
import SwiftUI
import UIKit

// The pages glide when a sidebar or focus mode takes room from them or gives it back (THE-148). Only their picture moves: a
// Core Animation on the scroll view's layer, from where the page was on screen to where it now is. The pages themselves have
// their new place at once, and UIKit measures touches there, so a stroke is saved where the pen was whatever the picture
// does. (Moving the pages step by step instead saved strokes in the wrong place, PR #194.) When someone starts to write,
// the picture goes to its place at once: from then on the page is under the pen.

/// Behind something whose layout changes with `state`: when that changes, the pages in the window glide.
struct GlidesPages: UIViewRepresentable {
    let state: [Bool]
    final class Watcher: UIView {
        var state: [Bool]?
        /// The window at the last layout. A turned iPad or a resized window can change `state` too; the system animates that.
        var windowSize: CGSize?
        override func layoutSubviews() { super.layoutSubviews(); windowSize = window?.bounds.size }
    }
    func makeUIView(context: Context) -> Watcher { let view = Watcher(); view.isUserInteractionEnabled = false; return view }
    /// SwiftUI calls this before it gives any view its new place.
    func updateUIView(_ view: Watcher, context: Context) {
        if let old = view.state, old != state, view.window?.bounds.size == view.windowSize { PagePlace.pagesWillMove(in: view.window) }
        view.state = state
    }
}

/// Behind every page, as large as the page.
struct PageGlide: UIViewRepresentable {
    func makeUIView(context: Context) -> PagePlace { PagePlace() }
    func updateUIView(_ view: PagePlace, context: Context) {}
}

final class PagePlace: UIView {
    private static let all = NSHashTable<PagePlace>.weakObjects()
    private static let key = "MarginPageGlide"
    /// Where the page was on screen, while its new layout is on the way.
    private var start: (place: CGRect, window: CGSize, at: CFTimeInterval, until: CFTimeInterval)?
    private var scrolling: NSKeyValueObservation?
    /// The views that clip the pages. Not during a glide: the picture starts where the pages were, partly outside them.
    private var clipping: [UIView] = []
    private var run = 0

    init() { super.init(frame: .zero); isUserInteractionEnabled = false; Self.all.add(self) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var scroll: UIScrollView? {
        var ancestor = superview
        while let view = ancestor { if let scroll = view as? UIScrollView { return scroll }; ancestor = view.superview }
        return nil
    }

    static func pagesWillMove(in window: UIWindow?) {
        guard let window, DS.motion.panelSeconds != nil else { return }
        let now = CACurrentMediaTime(), pages = all.allObjects.filter { $0.window === window }
        // Split view has two scroll views.
        for (_, places) in Dictionary(grouping: pages, by: { $0.scroll.map(ObjectIdentifier.init) }) {
            // Focus mode changes the sidebars and the toolbar, one after the other: what was on screen is known already.
            guard let scroll = places.first?.scroll, !places.contains(where: { $0.start.map { now - $0.at < 0.1 } ?? false }), !TouchCanvas.isWriting(in: scroll),
                  let middle = scroll.superview?.convert(scroll.center, to: window) else { continue }
            func distance(_ place: CGRect) -> CGFloat {
                hypot(max(place.minX - middle.x, middle.x - place.maxX, 0), max(place.minY - middle.y, middle.y - place.maxY, 0))
            }
            // The page being read lands exactly. The gaps between pages don't scale, so others can be off by a few points until then.
            guard let read = places.map({ ($0, $0.placeOnScreen(in: scroll, window)) }).min(by: { distance($0.1) < distance($1.1) }) else { continue }
            for place in places { place.end() }
            read.0.start = (read.1, window.bounds.size, now, now + 0.5)
            read.0.scrolling = scroll.observe(\.contentOffset) { [weak place = read.0] _, _ in MainActor.assumeIsolated { place?.glide() } }
            read.0.setNeedsLayout()
        }
    }

    /// The pen is down.
    static func land(in scroll: UIScrollView?) {
        guard let scroll else { return }
        for place in all.allObjects where place.scroll === scroll { place.end() }
        scroll.layer.removeAnimation(forKey: key)
    }
    private func end() {
        run += 1; start = nil; scrolling = nil
        for view in clipping { view.clipsToBounds = true }
        clipping = []
    }

    override func layoutSubviews() { super.layoutSubviews(); glide() }

    /// Called for every step of the new layout: the page's size, then its scroll offset.
    private func glide() {
        guard let start else { return }
        // Later on the pages may move for another reason, such as a finger; in another window size the place means nothing.
        guard let window, let scroll, let seconds = DS.motion.panelSeconds, let middle = scroll.superview?.convert(scroll.center, to: window),
              start.until > CACurrentMediaTime(), !scroll.isTracking, start.window == window.bounds.size, bounds.width > 0 else { self.start = nil; scrolling = nil; return }
        let place = convert(bounds, to: window), scale = start.place.width / place.width
        // A layer is scaled about its middle.
        let move = CGPoint(x: start.place.minX - middle.x - (place.minX - middle.x) * scale, y: start.place.minY - middle.y - (place.minY - middle.y) * scale)
        guard abs(scale - 1) > 0.001 || hypot(move.x, move.y) > 0.5 else { scroll.layer.removeAnimation(forKey: Self.key); return }
        self.start?.until = min(start.until, CACurrentMediaTime() + 0.1)
        let glide = CASpringAnimation(perceptualDuration: seconds, bounce: 0)
        glide.keyPath = "transform"
        glide.fromValue = CATransform3DMakeAffineTransform(CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: move.x, ty: move.y))
        glide.toValue = CATransform3DIdentity
        glide.duration = glide.settlingDuration
        for view in sequence(first: scroll as UIView, next: \.superview) where view !== window && view.clipsToBounds { view.clipsToBounds = false; clipping.append(view) }
        run += 1
        CATransaction.begin()
        CATransaction.setCompletionBlock { [run] in if run == self.run { self.end() } }   // keeps the page's view until then
        scroll.layer.add(glide, forKey: Self.key)
        CATransaction.commit()
    }

    /// With the glide that may be going on, so a second tap turns the pages round from where they are.
    private func placeOnScreen(in scroll: UIScrollView, _ window: UIWindow) -> CGRect {
        guard scroll.layer.animationKeys()?.contains(Self.key) == true, let shown = scroll.layer.presentation(), let parent = scroll.superview else { return convert(bounds, to: window) }
        let place = convert(bounds, to: parent).offsetBy(dx: -scroll.center.x, dy: -scroll.center.y)
        return parent.convert(place.applying(CATransform3DGetAffineTransform(shown.transform)).offsetBy(dx: scroll.center.x, dy: scroll.center.y), to: window)
    }
}
#endif
