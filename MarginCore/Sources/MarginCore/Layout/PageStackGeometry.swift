import CoreGraphics

/// Which way the pages of a document go on (THE-134): one setting for the whole app.
public enum PageDirection: String, CaseIterable, Sendable {
    case vertical, horizontal
    public var title: String { self == .vertical ? "Top to bottom" : "Left to right" }
}

/// Where pages sit in the editor's page stack, and the scroll offsets that bring a page point to a spot in
/// the view. Pure geometry shared by zoom (keep the point under the fingers in place) and page jumps (add page, search
/// hits, audio follow, the navigator); no UI imports, so `swift test` covers it.
///
/// The stack: `padding` on every side, pages `pageWidth` wide (each page's height from its own aspect), `gap` between
/// pages. The content is at least as wide as the view, with the pages centred in it. Offsets are content offsets:
/// (0, 0) shows the top padding, as at launch.
///
/// Left to right (`direction`), the pages stand in a row with `padding` on both sides of each, so at 100 % the next page
/// starts exactly one view further. A page lower than the view is centred in it.
public struct PageStackGeometry: Sendable, Equatable {
    /// Each page's size in page points, in notebook order (only the aspect matters).
    public var pageSizes: [CGSize]
    /// Width of every page on screen: the fit width times the zoom.
    public var pageWidth: CGFloat
    public var gap: CGFloat
    public var padding: CGFloat
    /// Space above page 1, where a split pane's header floats. The same as `padding` elsewhere.
    public var topPadding: CGFloat
    /// The scroll view's visible size.
    public var viewport: CGSize
    public var direction: PageDirection

    public init(pageSizes: [CGSize], pageWidth: CGFloat, gap: CGFloat, padding: CGFloat = 24, topPadding: CGFloat? = nil, viewport: CGSize,
                direction: PageDirection = .vertical) {
        self.pageSizes = pageSizes
        self.pageWidth = pageWidth
        self.gap = gap
        self.padding = padding
        self.topPadding = topPadding ?? padding
        self.viewport = viewport
        self.direction = direction
    }

    /// A page's height on screen.
    public func height(ofPage index: Int) -> CGFloat {
        let size = pageSizes[index]
        return size.width > 0 ? pageWidth * size.height / size.width : 0
    }

    /// From one page's leading edge to the next one's, left to right.
    private var pitch: CGFloat { pageWidth + 2 * padding }

    /// Content y of a page's top edge: the top padding, then every earlier page and its gap.
    public func top(ofPage index: Int) -> CGFloat {
        if direction == .horizontal {
            return topPadding + max(0, viewport.height - topPadding - padding - height(ofPage: index)) / 2
        }
        var y = topPadding
        for earlier in 0..<index { y += height(ofPage: earlier) + gap }
        return y
    }

    /// Content x of the pages' leading edge: centred while they fit the view, otherwise after the padding.
    var left: CGFloat { max(padding, (viewport.width - pageWidth) / 2) }

    /// Content x of a page's leading edge. A row that is narrower than the view is centred in it.
    public func left(ofPage index: Int) -> CGFloat {
        guard direction == .horizontal else { return left }
        return padding + max(0, viewport.width - pitch * CGFloat(pageSizes.count)) / 2 + pitch * CGFloat(index)
    }
    public func origin(ofPage index: Int) -> CGPoint { CGPoint(x: left(ofPage: index), y: top(ofPage: index)) }

    /// Whether the content is wider than the view, and whether it is taller.
    public var scrollsSideways: Bool { contentSize.width > viewport.width + 0.5 }
    public var scrollsDown: Bool { contentSize.height > viewport.height + 0.5 }

    public var contentSize: CGSize {
        if direction == .horizontal {
            let tallest = pageSizes.indices.map { height(ofPage: $0) }.max() ?? 0
            return CGSize(width: max(viewport.width, pitch * CGFloat(pageSizes.count)), height: max(viewport.height, topPadding + tallest + padding))
        }
        var heights: CGFloat = 0
        for index in pageSizes.indices { heights += height(ofPage: index) }
        let gaps = gap * CGFloat(max(0, pageSizes.count - 1))
        return CGSize(width: max(viewport.width, pageWidth + 2 * padding), height: topPadding + padding + heights + gaps)
    }

    /// The pages in view when the content is scrolled to `offset`, and one more on each side.
    public func pages(near offset: CGPoint) -> Range<Int> {
        if direction == .horizontal {
            guard !pageSizes.isEmpty, pitch > 0 else { return 0..<0 }
            let start = left(ofPage: 0) - padding
            func page(at x: CGFloat) -> Int { min(pageSizes.count - 1, max(0, Int(((x - start) / pitch).rounded(.down)))) }
            return max(0, page(at: offset.x) - 1)..<min(pageSizes.count, page(at: offset.x + viewport.width - 0.5) + 2)
        }
        var first = pageSizes.count, last = -1, y = topPadding
        for index in pageSizes.indices {
            let bottom = y + height(ofPage: index)
            if bottom > offset.y, y < offset.y + viewport.height { first = min(first, index); last = index }
            y = bottom + gap
        }
        // Scrolled past either end (a bounce): the page there.
        if last < 0 { first = offset.y > 0 ? pageSizes.count - 1 : 0; last = first }
        return max(0, first - 1)..<max(0, min(pageSizes.count, last + 2))
    }

    /// The page with the most of it in view at `offset`: the one that counts as current. Pages within 1 % of the largest count
    /// as tied and the first wins, so two whole pages in a narrow window don't pick the lower one by a rounding difference.
    /// nil when no page is in view.
    public func mostVisiblePage(at offset: CGPoint) -> Int? {
        let view = CGRect(origin: offset, size: viewport)
        let areas: [(page: Int, area: CGFloat)] = pages(near: offset).map { index in
            let part = CGRect(origin: origin(ofPage: index), size: CGSize(width: pageWidth, height: height(ofPage: index))).intersection(view)
            return (index, part.isNull ? 0 : part.width * part.height)
        }
        guard let most = areas.map(\.area).max(), most > 0 else { return nil }
        return areas.first { $0.area >= most * 0.99 }?.page
    }

    /// The page that counts as current at `offset`: the one the last jump went to while the view is still where that jump ended,
    /// or else the one with the most in view. A low page at the end, or before a tall one, never has the most.
    public func currentPage(at offset: CGPoint, jump: (page: Int, offset: CGPoint)?) -> Int? {
        if let jump, pageSizes.indices.contains(jump.page), hypot(jump.offset.x - offset.x, jump.offset.y - offset.y) < 2,
           CGRect(origin: origin(ofPage: jump.page), size: CGSize(width: pageWidth, height: height(ofPage: jump.page))).intersects(CGRect(origin: offset, size: viewport)) {
            return jump.page
        }
        return mostVisiblePage(at: offset)
    }

    /// The largest offset that still fills the view: content size minus the view, never negative.
    public var maxOffset: CGPoint {
        let content = contentSize
        return CGPoint(x: max(0, content.width - viewport.width), y: max(0, content.height - viewport.height))
    }

    /// How far down the document `offset` is: 0 at its start, 1 at its end.
    public func progress(at offset: CGPoint) -> CGFloat {
        let end = maxOffset.y
        return end > 0 ? min(1, max(0, offset.y / end)) : 0
    }
    /// The way back: how far down that is. Sideways the pages stay where they are.
    public func offset(atProgress progress: CGFloat, x: CGFloat = 0) -> CGPoint {
        clamped(CGPoint(x: x, y: (progress.isFinite ? progress : 0) * maxOffset.y))
    }
    /// The page (from 0) that counts as current there.
    public func page(atProgress progress: CGFloat) -> Int { mostVisiblePage(at: offset(atProgress: progress)) ?? 0 }

    /// The offset kept between 0 and `maxOffset` on both axes, so no jump or zoom scrolls past the content.
    public func clamped(_ offset: CGPoint) -> CGPoint {
        let limit = maxOffset
        return CGPoint(x: min(limit.x, max(0, offset.x)), y: min(limit.y, max(0, offset.y)))
    }

    /// The offset that puts the point at `fraction` of the page (0...1 on each axis) at `location` in the view, clamped.
    public func offset(page index: Int, fraction: CGPoint, at location: CGPoint) -> CGPoint {
        clamped(freeOffset(page: index, fraction: fraction, at: location))
    }
    /// The same, not clamped: where fingers hold the page, also off-centre or past an end (THE-145).
    public func freeOffset(page index: Int, fraction: CGPoint, at location: CGPoint) -> CGPoint {
        CGPoint(x: left(ofPage: index) + fraction.x * pageWidth - location.x,
                y: top(ofPage: index) + fraction.y * height(ofPage: index) - location.y)
    }
    /// Where a page point that the fingers let go at `location` comes to rest: `offset` puts it there.
    public func restingLocation(page index: Int, fraction: CGPoint, at location: CGPoint) -> CGPoint {
        let free = freeOffset(page: index, fraction: fraction, at: location), rest = clamped(free)
        return CGPoint(x: location.x + free.x - rest.x, y: location.y + free.y - rest.y)
    }
    /// What fingers at a content point take hold of: the page there and the point of it nearest to them. Beside a page that
    /// is its edge: growing about a point off the page, the page would leave the view. `point`: that point in the content.
    public func grip(at touched: CGPoint, among built: (Int) -> Bool = { _ in true }) -> (page: Int, fraction: CGPoint, point: CGPoint)? {
        guard let index = page(at: touched, among: built) ?? pageSizes.indices.first else { return nil }
        let origin = origin(ofPage: index), height = height(ofPage: index)
        let point = CGPoint(x: min(origin.x + pageWidth, max(origin.x, touched.x)), y: min(origin.y + height, max(origin.y, touched.y)))
        return (index, CGPoint(x: (point.x - origin.x) / max(1, pageWidth), y: (point.y - origin.y) / max(1, height)), point)
    }

    /// Where a jump puts the page's `anchor` point in the view: the same relative spot, inside the padding vertically.
    /// Anchor (0.5, 0) puts the page's top edge `topPadding` below the view's top, centred sideways: a jump to page 1 shows
    /// exactly what launch shows (offset 0). Left to right, a page lower than the view sits in its middle.
    public func jumpLocation(_ anchor: CGPoint) -> CGPoint {
        CGPoint(x: anchor.x * viewport.width, y: topPadding + anchor.y * max(0, viewport.height - topPadding - padding))
    }

    /// The offset for a jump to `anchor` of a page (see `jumpLocation`), clamped: a short last page sits at the bottom
    /// of the content with no blank space under it.
    public func jumpOffset(page index: Int, anchor: CGPoint) -> CGPoint {
        if direction == .horizontal, topPadding + height(ofPage: index) + padding <= viewport.height {
            return offset(page: index, fraction: CGPoint(x: anchor.x, y: 0), at: CGPoint(x: anchor.x * viewport.width, y: top(ofPage: index)))
        }
        return offset(page: index, fraction: anchor, at: jumpLocation(anchor))
    }

    /// Where to scroll when the view gets another width (a rotation, a side panel) and the pages are laid out by this
    /// stack instead of `old`, which showed `offset`: what was at the top of the view stays there, centred as before.
    /// `ResizeTrail` also brings the view back when the old width returns.
    /// `spot` is what the person looks at, such as the last writing or a found passage, as a part (0...1) of its page. If
    /// that was in view and would no longer be, the pages move just far enough to show it.
    public func offset(from old: PageStackGeometry, scrolledTo offset: CGPoint, keeping spot: (page: Int, part: CGRect)? = nil) -> CGPoint {
        let middle = old.viewport.width / 2
        guard old.pageSizes == pageSizes, let grip = old.grip(at: CGPoint(x: offset.x + middle, y: offset.y)) else { return clamped(offset) }
        // While the space above page 1 shows, that stays.
        let y = offset.y <= old.topPadding && direction == .vertical ? topPadding - offset.y : grip.point.y - offset.y
        var next = self.offset(page: grip.page, fraction: grip.fraction, at: CGPoint(x: viewport.width / 2 + grip.point.x - offset.x - middle, y: y))
        guard let spot, pageSizes.indices.contains(spot.page) else { return next }
        func edges(_ stack: PageStackGeometry, _ offset: CGPoint) -> (top: CGFloat, bottom: CGFloat) {
            let top = stack.top(ofPage: spot.page) - offset.y, height = stack.height(ofPage: spot.page)
            return (top + spot.part.minY * height, top + spot.part.maxY * height)
        }
        let before = edges(old, offset), now = edges(self, next)
        guard before.top >= 0, before.bottom <= old.viewport.height, now.top < 0 || now.bottom > viewport.height else { return next }
        let margin = min(80, viewport.height / 6)
        // Its top wins when it is taller than the view.
        next.y += min(max(0, now.bottom - viewport.height + margin), now.top - margin)
        if now.top < 0 { next.y = self.offset(page: spot.page, fraction: CGPoint(x: 0, y: spot.part.minY), at: CGPoint(x: 0, y: margin)).y }
        return clamped(next)
    }

    /// The page at a content point (the last one that starts before it), of those in `built`.
    public func page(at point: CGPoint, among built: (Int) -> Bool = { _ in true }) -> Int? {
        pageSizes.indices.last { index in
            built(index) && (direction == .horizontal ? left(ofPage: index) - padding <= point.x : top(ofPage: index) <= point.y)
        }
    }

    /// How far the end of the last page is scrolled past its resting place, in reading direction.
    public func past(_ offset: CGPoint) -> CGFloat {
        direction == .horizontal ? offset.x - maxOffset.x : offset.y - maxOffset.y
    }

    /// Left to right, where a flick or a slow drag comes to rest: one whole page in the middle. A flick goes one page at a
    /// time. nil where pages scroll freely: top to bottom, zoomed in, or with several pages in view.
    public func resting(near offset: CGPoint, from start: CGPoint, flicked: Bool) -> CGPoint? {
        guard direction == .horizontal, !pageSizes.isEmpty, pitch <= viewport.width + 0.5, pitch * 1.5 > viewport.width else { return nil }
        func nearest(_ x: CGFloat) -> Int {
            min(pageSizes.count - 1, max(0, Int(((x + viewport.width / 2 - left(ofPage: 0) + padding) / pitch).rounded(.down))))
        }
        var index = nearest(offset.x)
        if flicked { index = min(nearest(start.x) + 1, max(nearest(start.x) - 1, index)) }
        return clamped(CGPoint(x: left(ofPage: index) + pageWidth / 2 - viewport.width / 2, y: offset.y))
    }

    /// Shows pages that are still laid out at another zoom as this stack will lay them out: how to scale them about the
    /// content's top-left corner, and how far to move them then, so that page `index` has its point `fraction` at `location`,
    /// wherever that is: the real layout is the same at a `restingLocation`.
    /// `origin` and `width`: the page in the content as it is laid out now; `scrolledTo`: the content offset now. Laying the
    /// pages out for every step of a pinch can't keep up with the fingers; a transform can. (Gaps and padding don't grow
    /// with the zoom, so the other pages are off by a few points until the real layout.)
    public func magnify(page index: Int, fraction: CGPoint, at location: CGPoint, laidOutAt origin: CGPoint, width: CGFloat,
                        scrolledTo offset: CGPoint) -> (scale: CGFloat, move: CGSize) {
        guard width > 0 else { return (1, .zero) }
        let scale = pageWidth / width, goal = freeOffset(page: index, fraction: fraction, at: location)
        return (scale, CGSize(width: (left(ofPage: index) - goal.x) - (origin.x * scale - offset.x),
                              height: (top(ofPage: index) - goal.y) - (origin.y * scale - offset.y)))
    }

    /// How far a page landed from where content offset `offset` puts it, in view points: the page's frame in the view as
    /// laid out, minus where this geometry says it should be. Zero when the layout matches. (The same for every point of
    /// the page, so it doesn't depend on the jump's anchor.)
    func landingError(page index: Int, offset: CGPoint, frame: CGRect) -> CGPoint {
        CGPoint(x: frame.minX - (left(ofPage: index) - offset.x), y: frame.minY - (top(ofPage: index) - offset.y))
    }
}

/// The check after a page jump on iOS, which scrolls by offset. The offset adds up exact page heights, but LazyVStack
/// sizes rows it hasn't built from an estimate, so with mixed page sizes a long jump can land off target until they are
/// built. The editor feeds this the frames of the built rows, by page index, and scrolls when it says so.
///
/// Rules:
/// - Measured on the target page's own frame when its row is built. A frame equal to the target's frame when the last
///   scroll was made (at the jump, then at each correction) is from before that scroll: the main thread hasn't laid out
///   since. Measuring it would apply the same error twice and push past the target, so that is `wait`.
/// - Target row not built (a long jump in a notebook of mixed page sizes can land pages away): once a newer layout pass
///   has run (the built frames differ from those at the last scroll, so all of them are fresh), one correction from the
///   nearest built page plus the exact geometry in between. That should bring the target's row in; the next correction
///   is from its own frame.
/// - At most `maxCorrections` corrections, with the scroll view enforcing its actual bottom edge.
///
/// The caller bounds the waiting (the editor gives up about a second after the jump).
public struct PageJumpCheck: Sendable, Equatable {
    static let maxCorrections = 2

    public enum Step: Sendable, Equatable {
        /// No fresh frame to measure yet: check again shortly.
        case wait
        /// On target (within `tolerance`), or out of corrections: stop checking.
        case done
        /// Scroll to this content offset, then check again once it has been laid out.
        case scroll(CGPoint)
    }

    public let page: Int
    /// The content offset the last scroll went to.
    public private(set) var offset: CGPoint
    private(set) var corrections = 0
    /// The built rows' frames (page index to frame) when the last scroll was made.
    private var lastFrames: [Int: CGRect]
    private let desiredOffset: CGPoint
    private var usedNeighbour = false

    /// `framesAtJump`: the built rows' frames by page index when the jump scrolled, so no frame from before the jump is
    /// ever measured.
    public init(page: Int, offset: CGPoint, framesAtJump: [Int: CGRect]) {
        self.page = page
        self.desiredOffset = offset
        self.offset = offset
        self.lastFrames = framesAtJump
    }

    /// The next step for the built rows' frames as now laid out (page index to frame, in view points).
    public mutating func next(frames: [Int: CGRect], stack: PageStackGeometry, tolerance: CGFloat = 1) -> Step {
        guard corrections < Self.maxCorrections, stack.pageSizes.indices.contains(page) else { return .done }
        let error: CGPoint
        if let frame = frames[page] {
            guard frame != lastFrames[page] else { return .wait }
            error = stack.landingError(page: page, offset: desiredOffset, frame: frame)
        } else {
            // One correction from a neighbour, and only from a newer layout pass than the last scroll's.
            guard !usedNeighbour, frames != lastFrames,
                  let nearest = frames.filter({ stack.pageSizes.indices.contains($0.key) })
                      .min(by: { (abs($0.key - page), $0.key) < (abs($1.key - page), $1.key) })
            else { return .wait }
            // The error is the same for every page the exact geometry places (`landingError`), so the neighbour's is the target's.
            error = stack.landingError(page: nearest.key, offset: desiredOffset, frame: nearest.value)
            usedNeighbour = true
        }
        guard abs(error.x) > tolerance || abs(error.y) > tolerance else { return .done }
        // Measure against the original landing spot on every pass. LazyVStack's estimated
        // height can exceed the sum of the page heights, so clamping to stack.maxOffset.y
        // can strand the last page below the viewport. The scroll view knows its real limit.
        offset = CGPoint(x: min(stack.maxOffset.x, max(0, offset.x + error.x)),
                         y: max(0, offset.y + error.y))
        lastFrames = frames
        corrections += 1
        return .scroll(offset)
    }
}

/// Where the view was before a panel opened or the iPad turned. When that is undone and nobody scrolled, zoomed or wrote in
/// between, the pages go back to exactly there. Worked out anew they could end up elsewhere: writing below the screen comes
/// into view on the smaller page, and would then be kept in view.
public struct ResizeTrail {
    private var before: [(stack: PageStackGeometry, offset: CGPoint)] = []
    private var landed: (stack: PageStackGeometry, offset: CGPoint)?
    private var used: [AnyHashable?] = []

    public init() {}

    /// `PageStackGeometry.offset(from:scrolledTo:keeping:)`, or the place `new` showed before.
    /// `used`: what the person wrote and found, always in the same order. A new value starts afresh, nil doesn't count.
    /// Not the `spot`: it can change by itself, because another page becomes the current one when all of them get smaller.
    public mutating func offset(to new: PageStackGeometry, from old: PageStackGeometry, scrolledTo offset: CGPoint,
                                keeping spot: (page: Int, part: CGRect)? = nil, used: [AnyHashable?] = []) -> CGPoint {
        // The scroll view rounds to its pixels.
        let untouched = landed.map { $0.stack == old && hypot($0.offset.x - offset.x, $0.offset.y - offset.y) < 2 } ?? false
        if self.used.count != used.count { self.used = used; before = [] }
        for (index, value) in used.enumerated() where value != nil && value != self.used[index] { self.used[index] = value; before = [] }
        if !untouched { before = [] }
        let next: CGPoint
        if let index = before.firstIndex(where: { $0.stack == new }) {
            next = before[index].offset
            before.removeSubrange(index...)
        } else {
            before.append((old, offset))
            next = new.offset(from: old, scrolledTo: offset, keeping: spot)
        }
        landed = (new, next)
        return next
    }
}
