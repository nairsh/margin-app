import CoreGraphics
import Foundation

/// Turning a page by quarter turns ("Rotate page", ADR-028). The page's width and height swap; ink, text boxes,
/// images and link anchors turn with it; a PDF page behind it turns through `PDFPageRef.rotation`.
///
/// **Exact by design.** Every coordinate a turn writes is on a grid of 1/1024 pt (box sizes 1/512 pt), and on that
/// grid every turn is exact arithmetic. So four turns, or a turn and its opposite, give back identical values.
/// Only the first turn of a page can move a coordinate, by at most 1/1024 pt (a 3x screen at 800 % has 24 pixels per
/// point, so that is under 1/40 of a pixel). Without the grid, `height - y` in Float32 rounds a little differently
/// every time, and a page turned round would never come back to the same bytes.
///
/// Text boxes and images have no rotation of their own in the format: they keep their size and stay upright, and
/// their centre turns with the page. Strokes turn point by point; `azimuth` is kept as recorded (no renderer uses it).
public enum PageRotation {
    /// Any number of clockwise quarter turns as 0...3 (negative = counter-clockwise).
    public static func normalized(_ quarterTurns: Int) -> Int { ((quarterTurns % 4) + 4) % 4 }

    /// The page size after `quarterTurns` clockwise quarter turns: width and height swap for odd turns.
    static func rotatedSize(_ size: PageSize, quarterTurns: Int) -> PageSize {
        normalized(quarterTurns) % 2 == 1 ? PageSize(width: size.height, height: size.width) : size
    }

    /// Maps the unturned page space onto the turned page (both y down, origin top-left). Concatenate it, then draw
    /// the unturned page. `width` and `height` are the unturned size.
    public static func transform(quarterTurns: Int, width: CGFloat, height: CGFloat) -> CGAffineTransform {
        switch normalized(quarterTurns) {
        case 1: return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: height, ty: 0)
        case 2: return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: width, ty: height)
        case 3: return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: width)
        default: return .identity
        }
    }

    // MARK: Grid

    static let grid: Double = 1024

    /// The nearest multiple of 1/1024. Non-finite values are kept as they are.
    static func snap(_ v: Double) -> Double {
        guard v.isFinite else { return v }
        let scaled: Double = v * grid + 0.5
        return scaled.rounded(.down) / grid
    }

    /// The nearest multiple of 1/512, so half of it is still on the 1/1024 grid (a box's centre).
    static func snapSize(_ v: Double) -> Double {
        guard v.isFinite else { return v }
        let half: Double = grid / 2
        let scaled: Double = v * half + 0.5
        return scaled.rounded(.down) / half
    }

    /// Turns a point that is already on the grid. `width` and `height`: the unturned page size, already snapped.
    static func turnSnapped(x: Double, y: Double, width: Double, height: Double, quarterTurns: Int) -> (x: Double, y: Double) {
        switch normalized(quarterTurns) {
        case 1: return (height - y, x)
        case 2: return (width - x, height - y)
        case 3: return (y, width - x)
        default: return (x, y)
        }
    }

    // MARK: Content

    /// One element on a page of `size` (unturned), after `quarterTurns` clockwise quarter turns.
    public static func turned(_ element: CanvasElement, in size: PageSize, quarterTurns: Int) -> CanvasElement {
        let q: Int = normalized(quarterTurns)
        guard q != 0 else { return element }
        let w: Double = snap(size.width), h: Double = snap(size.height)
        switch element {
        case .stroke(var stroke):
            stroke.points = stroke.points.map { (p: StrokePoint) -> StrokePoint in
                let t = turnSnapped(x: snap(Double(p.x)), y: snap(Double(p.y)), width: w, height: h, quarterTurns: q)
                var out: StrokePoint = p
                out.x = Float(t.x)
                out.y = Float(t.y)
                return out
            }
            return .stroke(stroke)
        case .text(var text):
            text.frame = uprightFrame(text.frame, width: w, height: h, quarterTurns: q)
            return .text(text)
        case .image(var image):
            image.frame = uprightFrame(image.frame, width: w, height: h, quarterTurns: q)
            return .image(image)
        }
    }

    /// A rect that turns with the page (a link anchor or a link target): its width and height swap for odd turns.
    public static func turned(_ rect: CGRect, in size: PageSize, quarterTurns: Int) -> CGRect {
        let q: Int = normalized(quarterTurns)
        guard q != 0 else { return rect }
        let r: CGRect = rect.standardized
        let values: [Double] = [Double(r.minX), Double(r.minY), Double(r.width), Double(r.height)]
        guard values.allSatisfy(\.isFinite) else { return rect }
        let w: Double = snap(size.width), h: Double = snap(size.height)
        let x0: Double = snap(values[0]), y0: Double = snap(values[1])
        let x1: Double = x0 + snap(values[2]), y1: Double = y0 + snap(values[3])
        let a = turnSnapped(x: x0, y: y0, width: w, height: h, quarterTurns: q)
        let b = turnSnapped(x: x1, y: y1, width: w, height: h, quarterTurns: q)
        let minX: Double = min(a.x, b.x), minY: Double = min(a.y, b.y)
        return CGRect(x: minX, y: minY, width: max(a.x, b.x) - minX, height: max(a.y, b.y) - minY)
    }

    /// A text box or image: same size, still upright; its centre turns with the page.
    static func uprightFrame(_ frame: CGRect, width w: Double, height h: Double, quarterTurns q: Int) -> CGRect {
        let values: [Double] = [Double(frame.origin.x), Double(frame.origin.y), Double(frame.size.width), Double(frame.size.height)]
        guard values.allSatisfy(\.isFinite) else { return frame }
        let fw: Double = snapSize(values[2]), fh: Double = snapSize(values[3])
        let cx: Double = snap(values[0]) + fw / 2, cy: Double = snap(values[1]) + fh / 2
        let c = turnSnapped(x: cx, y: cy, width: w, height: h, quarterTurns: q)
        return CGRect(x: c.x - fw / 2, y: c.y - fh / 2, width: fw, height: fh)
    }
}

// MARK: Ink off the page

/// Ink a turn left behind (ADR-028 "Ink off the page"). Element registers know nothing about turns, so ink another
/// device wrote at the same moment as a turn, or an undo that puts ink back over a remote turn, lands in the old
/// orientation and can sit beyond the edge of the turned page. Nothing deletes or moves it on its own: every device
/// holds the same state, so they all list the same elements. The editor shows "Some ink is outside this page", and
/// `NotebookDocument.bringInkOntoPage(_:quarterTurns:)` turns it back on as an ordinary edit that syncs like any other.
extension PageRotation {
    /// Ids of the elements that can't be seen at all: their bounds miss the page box. Ink that only sticks out over an
    /// edge is still visible and lassoable, so it is not listed.
    public static func offPageElements(_ elements: [CanvasElement], page: PageInfo) -> [UUID] {
        let size: PageSize = page.size
        return elements.filter { (e: CanvasElement) -> Bool in !isOnPage(e, size: size) }.map { (e: CanvasElement) -> UUID in e.id }
    }

    /// The clockwise quarter turns (1, 3 or 2, in that order) that put every off-page element back on the page, each
    /// read as "it was written before the page turned this much". Empty when nothing is off the page or no turn fits.
    public static func fittingTurns(_ elements: [CanvasElement], page: PageInfo) -> [Int] {
        let off: Set<UUID> = Set(offPageElements(elements, page: page))
        guard !off.isEmpty else { return [] }
        let size: PageSize = page.size
        let lost: [CanvasElement] = elements.filter { (e: CanvasElement) -> Bool in off.contains(e.id) }
        let candidates: [Int] = [1, 3, 2]
        return candidates.filter { (q: Int) -> Bool in
            lost.allSatisfy { (e: CanvasElement) -> Bool in isOnPage(broughtBack(e, page: size, quarterTurns: q), size: size) }
        }
    }

    /// An element written on the page before it turned `quarterTurns` clockwise, turned with it now. `page`: the size
    /// the page has now.
    static func broughtBack(_ element: CanvasElement, page: PageSize, quarterTurns: Int) -> CanvasElement {
        // The size it was written on: odd turns swap width and height, and a swap is its own inverse.
        let written: PageSize = rotatedSize(page, quarterTurns: quarterTurns)
        return turned(element, in: written, quarterTurns: quarterTurns)
    }

    /// Some part of the element's bounds is on the page. Bounds that aren't finite (an empty stroke) count as on it:
    /// there is nothing to bring back.
    static func isOnPage(_ element: CanvasElement, size: PageSize) -> Bool {
        let b: CGRect = element.bounds
        guard !b.isNull else { return true }
        let minX: Double = Double(b.minX), minY: Double = Double(b.minY)
        let maxX: Double = Double(b.maxX), maxY: Double = Double(b.maxY)
        guard minX.isFinite, minY.isFinite, maxX.isFinite, maxY.isFinite else { return true }
        let inX: Bool = maxX >= 0 && minX <= size.width
        let inY: Bool = maxY >= 0 && minY <= size.height
        return inX && inY
    }
}
