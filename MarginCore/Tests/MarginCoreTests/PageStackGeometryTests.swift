import CoreGraphics
import Testing
@testable import MarginCore

// The editor's page stack geometry (zoom anchors and page jumps), on a 13-inch iPad's page area: 1032 x 1119.5 pt,
// pages 984 pt wide at 100 %, 6 pt gaps, 24 pt padding.

private let portrait = CGSize(width: 595.28, height: 841.89)
private let landscape = CGSize(width: 841.89, height: 595.28)
private let letter = CGSize(width: 612, height: 792)
private let view = CGSize(width: 1032, height: 1119.5)

private func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.001 }

@Test func pageTopsAddEachEarlierPageOwnHeightAndGap() {
    let stack = PageStackGeometry(pageSizes: [portrait, landscape, letter, portrait, portrait], pageWidth: 984, gap: 6, viewport: view)
    let portraitHeight = 984 * 841.89 / 595.28, landscapeHeight = 984 * 595.28 / 841.89, letterHeight = 984 * 792 / 612.0
    #expect(near(stack.height(ofPage: 1), landscapeHeight))
    #expect(near(stack.top(ofPage: 0), 24))
    #expect(near(stack.top(ofPage: 1), 24 + portraitHeight + 6))
    #expect(near(stack.top(ofPage: 3), 24 + portraitHeight + 6 + landscapeHeight + 6 + letterHeight + 6))
    #expect(near(stack.contentSize.height, 48 + 3 * portraitHeight + landscapeHeight + letterHeight + 4 * 6))
    // A jump to the letter page after the landscape one puts its top 24 pt down, not where a uniform height would.
    let jump = stack.jumpOffset(page: 2, anchor: CGPoint(x: 0.5, y: 0))
    #expect(near(jump.y, stack.top(ofPage: 2) - 24))
    #expect(near(jump.x, 0), "a page that fits stays centred")
}

@Test func jumpToFirstPageMatchesLaunch() {
    let stack = PageStackGeometry(pageSizes: [portrait, portrait], pageWidth: 984, gap: 6, viewport: view)
    #expect(stack.jumpOffset(page: 0, anchor: CGPoint(x: 0.5, y: 0)) == .zero)
    #expect(stack.jumpLocation(CGPoint(x: 0.5, y: 0)) == CGPoint(x: 516, y: 24))
    #expect(stack.jumpLocation(CGPoint(x: 0.5, y: 1)) == CGPoint(x: 516, y: 1119.5 - 24), "a bottom anchor keeps the bottom padding")
}

@Test func splitPaneKeepsPagesBelowItsHeader() {
    let stack = PageStackGeometry(pageSizes: [portrait, portrait], pageWidth: 984, gap: 6, topPadding: 56, viewport: view)
    #expect(near(stack.top(ofPage: 0), 56))
    #expect(stack.jumpOffset(page: 0, anchor: CGPoint(x: 0.5, y: 0)) == .zero)
    #expect(near(stack.jumpOffset(page: 1, anchor: CGPoint(x: 0.5, y: 0)).y, stack.top(ofPage: 1) - 56))
    #expect(near(stack.contentSize.height, 56 + 24 + 2 * stack.height(ofPage: 0) + 6))
    #expect(near(stack.left, 24), "only the top grows")
}

@Test func jumpToShortLastPageIsClampedToTheContentEnd() {
    let stack = PageStackGeometry(pageSizes: [portrait, portrait, landscape], pageWidth: 984, gap: 6, viewport: view)
    let jump = stack.jumpOffset(page: 2, anchor: CGPoint(x: 0.5, y: 0))
    #expect(stack.top(ofPage: 2) - 24 > stack.maxOffset.y, "unclamped, the landscape page would leave blank space under it")
    #expect(near(jump.y, stack.maxOffset.y))
    #expect(near(jump.y + view.height, stack.contentSize.height), "the content's end meets the view's bottom edge")
    // Never above the content either.
    #expect(stack.offset(page: 0, fraction: .zero, at: CGPoint(x: 0, y: 500)) == .zero)
}

@Test func zoomedStackScrollsSidewaysAndClampsBothAxes() {
    let stack = PageStackGeometry(pageSizes: [portrait, portrait, portrait], pageWidth: 984 * 2, gap: 6, viewport: view)
    #expect(near(stack.left, 24))
    #expect(near(stack.contentSize.width, 1968 + 48))
    #expect(near(stack.maxOffset.x, 1968 + 48 - 1032))
    // A jump centres the wide page sideways.
    #expect(near(stack.jumpOffset(page: 1, anchor: CGPoint(x: 0.5, y: 0)).x, (1968 + 48 - 1032) / 2))
    // Zoom keeps a page point under the same spot: page 2 at (25 %, 50 %) under (300, 600) in the view.
    let pinned = stack.offset(page: 1, fraction: CGPoint(x: 0.25, y: 0.5), at: CGPoint(x: 300, y: 600))
    #expect(near(pinned.x, 24 + 0.25 * 1968 - 300))
    #expect(near(pinned.y, stack.top(ofPage: 1) + 0.5 * stack.height(ofPage: 1) - 600))
    // Past either edge, clamped.
    let edge = stack.offset(page: 2, fraction: CGPoint(x: 1, y: 1), at: CGPoint(x: 0, y: 0))
    #expect(edge == stack.maxOffset)
}

// MARK: Checking a jump (PageJumpCheck)

/// Where the stack says page `index` sits in the view at `offset`, moved by `error`: a laid-out frame for the checks.
private func laidOut(_ stack: PageStackGeometry, page index: Int, offset: CGPoint, error: CGPoint = .zero) -> CGRect {
    CGRect(x: stack.left - offset.x + error.x, y: stack.top(ofPage: index) - offset.y + error.y,
           width: stack.pageWidth, height: stack.height(ofPage: index))
}

@Test func landingErrorIsZeroWhereTheGeometrySaysAndFollowsTheFrame() {
    let stack = PageStackGeometry(pageSizes: [portrait, landscape, portrait], pageWidth: 984, gap: 6, viewport: view)
    let offset = stack.jumpOffset(page: 2, anchor: CGPoint(x: 0.5, y: 0))
    let exact = stack.landingError(page: 2, offset: offset, frame: laidOut(stack, page: 2, offset: offset))
    #expect(near(exact.x, 0) && near(exact.y, 0))
    // LazyVStack sized the landscape row like a portrait one: page 3 sits lower than the exact heights say.
    let error = stack.landingError(page: 2, offset: offset, frame: laidOut(stack, page: 2, offset: offset, error: CGPoint(x: 0, y: 420)))
    #expect(near(error.x, 0) && near(error.y, 420))
}

@Test func aJumpIsCorrectedOnlyFromAFreshFrameOfItsOwnPage() {
    let stack = PageStackGeometry(pageSizes: [portrait, landscape, portrait, portrait, portrait, portrait], pageWidth: 984, gap: 6, viewport: view)
    let offset = stack.jumpOffset(page: 3, anchor: CGPoint(x: 0.5, y: 0))
    // The target's frame from before the jump (say it was in the row cache): not laid out since the scroll.
    let before = laidOut(stack, page: 3, offset: .zero)
    var check = PageJumpCheck(page: 3, offset: offset, framesAtJump: [3: before])
    #expect(check.next(frames: [:], stack: stack) == .wait, "no row built: nothing to measure")
    #expect(check.next(frames: [3: before], stack: stack) == .wait, "measuring a frame from before the scroll would push past the target")
    #expect(check.corrections == 0 && check.offset == offset)

    // Laid out 300 pt too low: one correction by exactly that much.
    let low = laidOut(stack, page: 3, offset: offset, error: CGPoint(x: 0, y: 300))
    guard case .scroll(let corrected) = check.next(frames: [3: low], stack: stack) else { Issue.record("expected a correction"); return }
    #expect(near(corrected.x, offset.x) && near(corrected.y, offset.y + 300))
    #expect(corrected == check.offset)
    // Until the correction is laid out, that frame is stale too: no second correction from it.
    #expect(check.next(frames: [3: low], stack: stack) == .wait)
    #expect(check.corrections == 1)
    // Laid out on target: done.
    #expect(check.next(frames: [3: laidOut(stack, page: 3, offset: offset)], stack: stack) == .done)
}

/// A long jump in a notebook of mixed page sizes (slides between portrait pages) lands pages early, so the target's
/// row is never built: one correction from the nearest built page, once a newer layout pass has run, then the next
/// from the target's own frame.
@Test func aJumpWhoseTargetIsNeverBuiltIsCorrectedFromAFreshNeighbourOnce() {
    let sizes = (0..<40).map { $0 % 3 == 1 ? landscape : portrait }
    let stack = PageStackGeometry(pageSizes: sizes, pageWidth: 984, gap: 6, viewport: view)
    let offset = stack.jumpOffset(page: 38, anchor: CGPoint(x: 0.5, y: 0))
    let atJump: [Int: CGRect] = [0: laidOut(stack, page: 0, offset: .zero), 1: laidOut(stack, page: 1, offset: .zero)]
    var check = PageJumpCheck(page: 38, offset: offset, framesAtJump: atJump)
    #expect(check.next(frames: atJump, stack: stack) == .wait, "no layout pass since the jump: those frames are stale")

    // The newer pass built pages 36 and 37 (indices 35, 36), 1,000 pt lower than the exact heights say.
    let miss = CGPoint(x: 0, y: 1000)
    let landed: [Int: CGRect] = [35: laidOut(stack, page: 35, offset: offset, error: miss),
                                 36: laidOut(stack, page: 36, offset: offset, error: miss)]
    guard case .scroll(let first) = check.next(frames: landed, stack: stack) else { Issue.record("expected a correction from a neighbour"); return }
    #expect(near(first.y, stack.clamped(CGPoint(x: offset.x, y: offset.y + 1000)).y))
    #expect(check.next(frames: landed, stack: stack) == .wait, "not laid out since the correction")
    let neighbourOnly: [Int: CGRect] = [37: laidOut(stack, page: 37, offset: check.offset, error: CGPoint(x: 0, y: 40))]
    #expect(check.next(frames: neighbourOnly, stack: stack) == .wait, "one correction from a neighbour; the next is from the target")

    // The target's row is built now, 40 pt off: the second and last correction, from its own frame.
    let target: [Int: CGRect] = [38: laidOut(stack, page: 38, offset: offset, error: CGPoint(x: 0, y: 40))]
    guard case .scroll(let second) = check.next(frames: target, stack: stack) else { Issue.record("expected a correction from the target"); return }
    #expect(near(second.y, stack.clamped(CGPoint(x: first.x, y: first.y + 40)).y))
    #expect(check.corrections == PageJumpCheck.maxCorrections)
    #expect(check.next(frames: [38: laidOut(stack, page: 38, offset: second, error: CGPoint(x: 0, y: 10))], stack: stack) == .done)
}

@Test func aJumpIsCorrectedAtMostTwice() {
    let stack = PageStackGeometry(pageSizes: Array(repeating: portrait, count: 6), pageWidth: 984, gap: 6, viewport: view)
    let offset = stack.jumpOffset(page: 2, anchor: CGPoint(x: 0.5, y: 0))
    var check = PageJumpCheck(page: 2, offset: offset, framesAtJump: [:])
    var steps: [PageJumpCheck.Step] = []
    for miss in [CGFloat(200), 100, 50] {
        steps.append(check.next(frames: [2: laidOut(stack, page: 2, offset: offset, error: CGPoint(x: 0, y: miss))], stack: stack))
    }
    #expect(steps.filter { if case .scroll = $0 { true } else { false } }.count == 2)
    #expect(steps.last == .done)
    #expect(check.corrections == PageJumpCheck.maxCorrections)
    #expect(near(check.offset.y, offset.y + 300))
    // Within a point: on target, nothing to correct.
    var close = PageJumpCheck(page: 2, offset: offset, framesAtJump: [:])
    #expect(close.next(frames: [2: laidOut(stack, page: 2, offset: offset, error: CGPoint(x: 0.5, y: -0.8))], stack: stack) == .done)
    // A page that is gone: stop.
    var gone = PageJumpCheck(page: 9, offset: offset, framesAtJump: [:])
    #expect(gone.next(frames: [2: laidOut(stack, page: 2, offset: offset)], stack: stack) == .done)
}

@Test func lastPageCorrectionCanExceedTheCalculatedStackHeight() {
    let stack = PageStackGeometry(pageSizes: Array(repeating: CGSize(width: 612, height: 792), count: 500),
                                  pageWidth: 984, gap: 6, viewport: CGSize(width: 1032, height: 1132.5))
    let offset = stack.jumpOffset(page: 499, anchor: CGPoint(x: 0.5, y: 0))
    var check = PageJumpCheck(page: 499, offset: offset, framesAtJump: [:])
    let low = laidOut(stack, page: 499, offset: offset, error: CGPoint(x: 0, y: 1019))
    let corrected = CGPoint(x: offset.x, y: offset.y + 1019)
    #expect(corrected.y > stack.maxOffset.y)
    #expect(check.next(frames: [499: low], stack: stack) == .scroll(corrected))
    #expect(check.next(frames: [499: laidOut(stack, page: 499, offset: offset)], stack: stack) == .done)
}

/// A pinch shows the laid-out pages scaled and moved: the held page must be exactly where the real layout puts it, wherever
/// the content is scrolled and also when LazyVStack placed the page off its exact spot (`slip`). That is at its resting place.
@Test func aMagnifiedPageIsWhereItsLayoutWillPutIt() {
    let sizes = [portrait, landscape, portrait, portrait]
    func stack(_ zoom: CGFloat) -> PageStackGeometry { PageStackGeometry(pageSizes: sizes, pageWidth: 984 * zoom, gap: 6, viewport: view) }
    for (from, to): (CGFloat, CGFloat) in [(1, 3), (1, 8), (4, 1), (1, 0.5), (2, 2)] {
        for page in 0..<4 {
            for slip: CGFloat in [0, 300] {
                let now = stack(from), target = stack(to), fraction = CGPoint(x: 0.3, y: 0.7)
                let location = target.restingLocation(page: page, fraction: fraction, at: CGPoint(x: 400, y: 500))
                let origin = CGPoint(x: now.left, y: now.top(ofPage: page) + slip), scrolled = CGPoint(x: 20, y: origin.y - 100)
                let (scale, move) = target.magnify(page: page, fraction: fraction, at: location, laidOutAt: origin, width: now.pageWidth, scrolledTo: scrolled)
                let goal = target.offset(page: page, fraction: fraction, at: location)
                #expect(near(now.pageWidth * scale, target.pageWidth))
                #expect(near(origin.x * scale + move.width - scrolled.x, target.left - goal.x), "\(from) to \(to), page \(page)")
                #expect(near(origin.y * scale + move.height - scrolled.y, target.top(ofPage: page) - goal.y), "\(from) to \(to), page \(page)")
            }
        }
    }
}

/// THE-145: while the fingers are down the page goes with them, off-centre and past the ends; let go, it comes to rest centred
/// and inside the ends.
@Test func aHeldPageFollowsTheFingersAndRestsInTheMiddle() {
    let sizes = [portrait, portrait], fraction = CGPoint(x: 0.3, y: 0.4)
    let now = PageStackGeometry(pageSizes: sizes, pageWidth: 984, gap: 6, viewport: view)
    let small = PageStackGeometry(pageSizes: sizes, pageWidth: 492, gap: 6, viewport: view)
    let origin = now.origin(ofPage: 0), scrolled = CGPoint(x: 0, y: 40)
    for fingers in [CGPoint(x: 160, y: 300), CGPoint(x: 700, y: 900), CGPoint(x: 900, y: 80)] {
        let (scale, move) = small.magnify(page: 0, fraction: fraction, at: fingers, laidOutAt: origin, width: now.pageWidth, scrolledTo: scrolled)
        #expect(near((origin.x + fraction.x * now.pageWidth) * scale + move.width - scrolled.x, fingers.x))
        #expect(near((origin.y + fraction.y * now.height(ofPage: 0)) * scale + move.height - scrolled.y, fingers.y))
        let rest = small.restingLocation(page: 0, fraction: fraction, at: fingers)
        #expect(near(rest.x - fraction.x * 492 + 246, view.width / 2), "centred")
        let offset = small.offset(page: 0, fraction: fraction, at: rest), free = small.freeOffset(page: 0, fraction: fraction, at: rest)
        #expect(near(offset.x, free.x) && near(offset.y, free.y), "nothing left to move when the pages are laid out there")
    }
    // Zoomed in, a page that fills the view rests where the fingers left it.
    let big = PageStackGeometry(pageSizes: sizes, pageWidth: 1968, gap: 6, viewport: view), held = CGPoint(x: 400, y: 500)
    let rest = big.restingLocation(page: 0, fraction: fraction, at: held)
    #expect(near(rest.x, held.x) && near(rest.y, held.y))
}

@Test func fingersBesideAPageHoldItsEdge() throws {
    let stack = PageStackGeometry(pageSizes: [portrait, portrait], pageWidth: 492, gap: 6, viewport: view)
    let inside = try #require(stack.grip(at: CGPoint(x: 270 + 123, y: 24 + stack.height(ofPage: 0) / 2)))
    #expect(inside.page == 0 && near(inside.fraction.x, 0.25) && near(inside.fraction.y, 0.5))
    #expect(near(inside.point.x, 393))
    let beside = try #require(stack.grip(at: CGPoint(x: 100, y: 5)))
    #expect(beside.page == 0 && beside.fraction == .zero && beside.point == CGPoint(x: 270, y: 24))
    #expect(try #require(stack.grip(at: CGPoint(x: 516, y: 5000))).fraction.y == 1)
    #expect(PageStackGeometry(pageSizes: [], pageWidth: 492, gap: 6, viewport: view).grip(at: .zero) == nil)
}

@Test func pagesNearAnOffsetAreThoseInViewAndOneMoreOnEachSide() {
    let stack = PageStackGeometry(pageSizes: Array(repeating: portrait, count: 10), pageWidth: 984, gap: 6, viewport: view)
    #expect(stack.pages(near: .zero) == 0..<2)
    // Page 5's top edge at the top of the view: page 4 is out of view, and built as the neighbour.
    #expect(stack.pages(near: CGPoint(x: 0, y: stack.top(ofPage: 5))) == 4..<7)
    #expect(stack.pages(near: CGPoint(x: 0, y: stack.top(ofPage: 5) - 100)) == 3..<7)
    #expect(stack.pages(near: stack.maxOffset) == 8..<10)
    // Bounced past the ends, and a notebook without pages.
    #expect(stack.pages(near: CGPoint(x: 0, y: -5000)) == 0..<2)
    #expect(stack.pages(near: CGPoint(x: 0, y: 1e6)) == 8..<10)
    #expect(PageStackGeometry(pageSizes: [], pageWidth: 984, gap: 6, viewport: view).pages(near: .zero).isEmpty)
}

// MARK: Another width

private func stack(_ size: CGSize, pages: Int = 3) -> PageStackGeometry {
    PageStackGeometry(pageSizes: Array(repeating: portrait, count: pages), pageWidth: size.width - 48, gap: 6, viewport: size)
}
private let upright = CGSize(width: 1032, height: 1280), sideways = CGSize(width: 1376, height: 936)

@Test func anotherWidthKeepsTheTopOfTheView() {
    let old = stack(upright), new = stack(sideways)
    #expect(new.offset(from: old, scrolledTo: .zero) == .zero, "the space above page 1 stays")
    let read = CGPoint(x: 0, y: old.top(ofPage: 1) + 300)
    let turned = new.offset(from: old, scrolledTo: read)
    #expect(near(turned.y, new.top(ofPage: 1) + 300 * new.pageWidth / old.pageWidth))
    #expect(near(old.offset(from: new, scrolledTo: turned).y, read.y), "and back")
}

@Test func anotherWidthKeepsTheWritingInView() {
    let old = stack(upright), new = stack(sideways)
    func place(_ stack: PageStackGeometry, _ offset: CGPoint, _ y: CGFloat) -> CGFloat { stack.top(ofPage: 0) + y * stack.height(ofPage: 0) - offset.y }
    // Written two thirds down page 1: in view upright, below the edge of a view that only keeps its top.
    let part = CGRect(x: 0.2, y: 0.62, width: 0.5, height: 0.05)
    #expect(place(new, .zero, part.maxY) > sideways.height)
    let kept = new.offset(from: old, scrolledTo: .zero, keeping: (0, part))
    #expect(place(new, kept, part.minY) > 0 && place(new, kept, part.maxY) < sideways.height)
    // Still in view, or not in view before: nothing extra.
    #expect(new.offset(from: old, scrolledTo: .zero, keeping: (0, CGRect(x: 0, y: 0.1, width: 1, height: 0.1))) == .zero)
    #expect(new.offset(from: old, scrolledTo: .zero, keeping: (2, part)) == .zero)
    // Taller than the view: its beginning.
    let tall = new.offset(from: old, scrolledTo: .zero, keeping: (0, CGRect(x: 0, y: 0.1, width: 1, height: 0.75)))
    #expect(place(new, tall, 0.1) >= 0 && place(new, tall, 0.1) < 200)
}

@Test func anotherWidthKeepsAPassageAtTheTopWhenAPanelCloses() {
    let narrow = PageStackGeometry(pageSizes: Array(repeating: portrait, count: 3), pageWidth: 1036 - 48, gap: 6, viewport: CGSize(width: 1036, height: 936))
    let wide = stack(sideways), offset = CGPoint(x: 0, y: narrow.top(ofPage: 1) - 24)
    let closed = wide.offset(from: narrow, scrolledTo: offset, keeping: (1, CGRect(x: 0.1, y: 0.05, width: 0.6, height: 0.03)))
    let y = wide.top(ofPage: 1) + 0.05 * wide.height(ofPage: 1) - closed.y
    #expect(y > 0 && y < 200)
}

@Test func anotherWidthWhileZoomedKeepsTheMiddleSideways() {
    var old = stack(upright), new = stack(sideways)
    old.pageWidth *= 3; new.pageWidth *= 3
    let offset = CGPoint(x: 700, y: 900), turned = new.offset(from: old, scrolledTo: offset)
    let before = (offset.x + upright.width / 2 - old.left(ofPage: 0)) / old.pageWidth
    #expect(near((turned.x + sideways.width / 2 - new.left(ofPage: 0)) / new.pageWidth, before))
}

// MARK: Left to right (THE-134)

private func row(_ sizes: [CGSize], width: CGFloat = 984, viewport: CGSize = view) -> PageStackGeometry {
    PageStackGeometry(pageSizes: sizes, pageWidth: width, gap: 6, viewport: viewport, direction: .horizontal)
}

@Test func leftToRightEachPageIsOneViewFurther() {
    let stack = row([portrait, landscape, portrait])
    #expect(near(stack.left(ofPage: 0), 24) && near(stack.left(ofPage: 2), 24 + 2 * 1032))
    #expect(near(stack.contentSize.width, 3 * 1032))
    #expect(near(stack.top(ofPage: 0), 24), "taller than the view: from the top")
    #expect(near(stack.top(ofPage: 1) + stack.height(ofPage: 1) / 2, 24 + (view.height - 48) / 2), "lower than the view: in the middle")
    #expect(stack.scrollsSideways && stack.scrollsDown)
    for page in 0..<3 {
        let jump = stack.jumpOffset(page: page, anchor: CGPoint(x: 0.5, y: 0))
        #expect(near(jump.x, CGFloat(page) * 1032) && near(jump.y, 0))
    }
    #expect(stack.pages(near: .zero) == 0..<2 && stack.pages(near: CGPoint(x: 1032, y: 0)).contains(1))
    #expect(stack.page(at: CGPoint(x: 1032 + 500, y: 700)) == 1)
    #expect(near(stack.past(CGPoint(x: 2 * 1032 + 70, y: 0)), 70))
}

@Test func leftToRightAFlickTurnsOnePageAndStopsOnIt() {
    let stack = row(Array(repeating: portrait, count: 5))
    let flick = stack.resting(near: CGPoint(x: 3700, y: 40), from: CGPoint(x: 1032, y: 0), flicked: true)
    #expect(flick == CGPoint(x: 2064, y: 40))
    #expect(stack.resting(near: CGPoint(x: 1300, y: 0), from: CGPoint(x: 1032, y: 0), flicked: false)?.x == 1032)
    #expect(stack.resting(near: CGPoint(x: 1600, y: 0), from: CGPoint(x: 1032, y: 0), flicked: false)?.x == 2064)
    #expect(row(Array(repeating: portrait, count: 5), width: 2000).resting(near: .zero, from: .zero, flicked: true) == nil, "zoomed in")
    #expect(row(Array(repeating: portrait, count: 5), width: 400).resting(near: .zero, from: .zero, flicked: true) == nil, "several in view")
    #expect(PageStackGeometry(pageSizes: [portrait], pageWidth: 984, gap: 6, viewport: view).resting(near: .zero, from: .zero, flicked: true) == nil)
}

@Test func leftToRightZoomKeepsThePointUnderTheFingers() {
    let now = row(Array(repeating: portrait, count: 5)), target = row(Array(repeating: portrait, count: 5), width: 984 * 2)
    let fraction = CGPoint(x: 0.4, y: 0.5), at = CGPoint(x: 500, y: 600), scrolled = CGPoint(x: 2064, y: 30)
    let offset = target.offset(page: 2, fraction: fraction, at: at)
    #expect(near(target.left(ofPage: 2) + fraction.x * target.pageWidth - offset.x, at.x))
    let (scale, move) = target.magnify(page: 2, fraction: fraction, at: at, laidOutAt: now.origin(ofPage: 2), width: now.pageWidth, scrolledTo: scrolled)
    let x = (now.left(ofPage: 2) + fraction.x * now.pageWidth) * scale + move.width - scrolled.x
    #expect(near(x, at.x))
}

/// Turned to landscape, the old offset lies between two pages of the wider layout: which page was being read, only the old one says.
@Test func leftToRightThePageBeingReadComesFromTheLayoutBeforeTheTurn() {
    let sizes = Array(repeating: portrait, count: 5)
    let before = PageStackGeometry(pageSizes: sizes, pageWidth: 984, gap: 48, viewport: view, direction: .horizontal)
    let wide = CGSize(width: 1376, height: 775)
    let after = PageStackGeometry(pageSizes: sizes, pageWidth: 1328, gap: 48, viewport: wide, direction: .horizontal)
    let offset = before.jumpOffset(page: 2, anchor: CGPoint(x: 0.5, y: 0))
    #expect(before.page(at: CGPoint(x: offset.x + view.width / 2, y: offset.y)) == 2)
    #expect(after.left(ofPage: 1) < offset.x + wide.width / 2 - after.pageWidth / 2)
    #expect(offset.x < after.left(ofPage: 1) + after.pageWidth, "page 2 is in view too, at the old offset")
}

/// Writing at 55 % of the page is below the screen while the page is wide, and comes into view when a panel makes it smaller.
@Test func aPanelOpenedAndClosedAgainLeavesThePagesWhereTheyWere() {
    let sizes = [CGSize](repeating: CGSize(width: 595, height: 842), count: 3)
    func stack(_ width: CGFloat) -> PageStackGeometry {
        PageStackGeometry(pageSizes: sizes, pageWidth: min(width - 48, 1000), gap: 24, viewport: CGSize(width: width, height: 936))
    }
    let wide = stack(1376), narrow = stack(700), narrower = stack(500), spot = (page: 0, part: CGRect(x: 0.1, y: 0.55, width: 0.3, height: 0.02))
    var trail = ResizeTrail()
    let open = trail.offset(to: narrow, from: wide, scrolledTo: .zero, keeping: spot)
    #expect(trail.offset(to: wide, from: narrow, scrolledTo: open, keeping: spot) == .zero)
    // Two panels, closed in the same order.
    let one = trail.offset(to: narrow, from: wide, scrolledTo: CGPoint(x: 0, y: 10), keeping: spot)
    let two = trail.offset(to: narrower, from: narrow, scrolledTo: one, keeping: spot)
    #expect(trail.offset(to: wide, from: narrower, scrolledTo: two, keeping: spot) == CGPoint(x: 0, y: 10))
    // Scrolled in between: from there.
    let again = trail.offset(to: narrow, from: wide, scrolledTo: .zero, keeping: spot)
    let read = CGPoint(x: again.x, y: again.y + 700)
    #expect(trail.offset(to: wide, from: narrow, scrolledTo: read, keeping: spot) == wide.offset(from: narrow, scrolledTo: read, keeping: spot))
}

/// Where two pages meet, the smaller pages can make the next one the current page, with other writing on it.
@Test func aPanelLeavesThePagesWhereTheyWereWhenTheCurrentPageChanges() {
    let sizes = [CGSize](repeating: CGSize(width: 595, height: 842), count: 3)
    func stack(_ width: CGFloat) -> PageStackGeometry {
        PageStackGeometry(pageSizes: sizes, pageWidth: width - 48, gap: 6, viewport: CGSize(width: width, height: 936))
    }
    let wide = stack(1376), narrow = stack(1036), start = CGPoint(x: 0, y: wide.top(ofPage: 1) - 500)
    func part(_ y: CGFloat) -> CGRect { CGRect(x: 0.1, y: y, width: 0.3, height: 0.02) }
    for y in [0.2, 0.25, 0.3, 0.35, 0.4] {
        var trail = ResizeTrail()
        let open = trail.offset(to: narrow, from: wide, scrolledTo: start, keeping: (0, part(0.9)), used: [1, nil])
        #expect(trail.offset(to: wide, from: narrow, scrolledTo: open, keeping: (1, part(y)), used: [1, nil]) == start)
        // Something was written in between, or a passage found: that stays in view.
        for used: [AnyHashable?] in [[2, nil], [1, "passage"]] {
            trail = ResizeTrail()
            let open = trail.offset(to: narrow, from: wide, scrolledTo: start, keeping: (0, part(0.9)), used: [1, nil])
            #expect(trail.offset(to: wide, from: narrow, scrolledTo: open, keeping: (1, part(y)), used: used)
                == wide.offset(from: narrow, scrolledTo: open, keeping: (1, part(y))))
        }
    }
    // The mark on a passage goes by itself after a while: nothing new was found.
    var trail = ResizeTrail()
    let open = trail.offset(to: narrow, from: wide, scrolledTo: start, used: [1, "passage"])
    #expect(trail.offset(to: wide, from: narrow, scrolledTo: open, used: [1, nil]) == start)
}

// MARK: The page that counts as current

@Test func theCurrentPageIsTheOneWithTheMostInView() {
    let stack = PageStackGeometry(pageSizes: Array(repeating: portrait, count: 13), pageWidth: 984, gap: 6, viewport: view)
    #expect(stack.mostVisiblePage(at: .zero) == 0)
    // Page 5 (index 4) fills three quarters of the view, page 4 the rest.
    let y = stack.top(ofPage: 4) - view.height / 4
    #expect(stack.mostVisiblePage(at: CGPoint(x: 0, y: y)) == 4)
    #expect(stack.mostVisiblePage(at: CGPoint(x: 0, y: stack.top(ofPage: 4) - view.height * 0.6)) == 3)
    #expect(stack.mostVisiblePage(at: stack.maxOffset) == 12)
    var none = stack
    none.viewport = .zero
    #expect(none.mostVisiblePage(at: .zero) == nil)
    let turning = row([portrait, portrait])
    #expect(turning.mostVisiblePage(at: CGPoint(x: 400, y: 0)) == 0 && turning.mostVisiblePage(at: CGPoint(x: 700, y: 0)) == 1)
}

/// A low page on its side at the end shares the view with a taller part of the page above it.
@Test func aJumpedToPageIsCurrentUntilTheViewLeavesIt() {
    let landscape = CGSize(width: portrait.height, height: portrait.width)
    let stack = PageStackGeometry(pageSizes: [portrait, portrait, portrait, landscape], pageWidth: 720, gap: 6, viewport: CGSize(width: 768, height: 1240))
    let offset = stack.jumpOffset(page: 3, anchor: CGPoint(x: 0.5, y: 0)), jump = (page: 3, offset: offset)
    #expect(offset == stack.maxOffset && stack.mostVisiblePage(at: offset) == 2)
    #expect(stack.currentPage(at: offset, jump: jump) == 3)
    #expect(stack.currentPage(at: offset, jump: nil) == 2)
    #expect(stack.currentPage(at: CGPoint(x: offset.x, y: offset.y - 30), jump: jump) == 2, "scrolled on")
    #expect(stack.currentPage(at: offset, jump: (page: 0, offset: offset)) == 2, "not in view")
    #expect(stack.currentPage(at: offset, jump: (page: 9, offset: offset)) == 2, "no such page")
}

@Test func twoWholePagesInViewCountAsTheFirst() {
    let stack = PageStackGeometry(pageSizes: [portrait, portrait], pageWidth: 300, gap: 6, viewport: view)
    #expect(stack.mostVisiblePage(at: .zero) == 0)
}

@Test func theHandleReachesEveryPage() {
    let scrub = PageScrub(travel: 900), stack = PageStackGeometry(pageSizes: Array(repeating: portrait, count: 500), pageWidth: 984, gap: 6, viewport: view)
    #expect(stack.page(atProgress: scrub.progress(handleTop: -20)) == 0 && stack.page(atProgress: scrub.progress(handleTop: 2000)) == 499)
    #expect(Set((0...1800).map { stack.page(atProgress: scrub.progress(handleTop: CGFloat($0) / 2)) }).count == 500)
    #expect(PageScrub(travel: 0).progress(handleTop: 5) == 0)
}

/// Taking hold of the handle moves nothing: it is on the page in view, also when the pages differ in height.
@Test func theHandleIsOnThePageInViewWithMixedHeights() {
    let slide = CGSize(width: 960, height: 540)
    let stack = PageStackGeometry(pageSizes: Array(repeating: portrait, count: 100) + Array(repeating: slide, count: 100), pageWidth: 984, gap: 6, viewport: view)
    for step in 0...1000 {
        let offset = CGPoint(x: 0, y: stack.maxOffset.y * CGFloat(step) / 1000), progress = stack.progress(at: offset)
        #expect(near(stack.offset(atProgress: progress).y, offset.y))
        #expect(stack.page(atProgress: progress) == stack.mostVisiblePage(at: offset))
    }
    #expect(stack.page(atProgress: stack.progress(at: CGPoint(x: 0, y: stack.top(ofPage: 100)))) == 100)
    #expect(stack.offset(atProgress: .nan) == .zero && stack.progress(at: CGPoint(x: 0, y: -50)) == 0)
    let short = PageStackGeometry(pageSizes: [slide], pageWidth: 300, gap: 6, viewport: view)
    #expect(short.progress(at: .zero) == 0 && short.page(atProgress: 1) == 0)
}
