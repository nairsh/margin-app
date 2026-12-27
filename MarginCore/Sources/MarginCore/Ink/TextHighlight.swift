import CoreGraphics

/// A highlight drawn along the text of a PDF becomes one straight stroke per line of text, as high as the line (THE-101).
public enum TextHighlight {
    /// The drag, when it can be meant for text: a fairly straight one. nil for a dot, a loop or a drawing.
    public static func ends(of points: [StrokePoint]) -> (from: CGPoint, to: CGPoint)? {
        let path = points.filter { $0.x.isFinite && $0.y.isFinite }.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }
        guard let first = path.first, let last = path.last else { return nil }
        let straight = hypot(last.x - first.x, last.y - first.y)
        let length = zip(path, path.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
        return straight >= 8 && straight >= 0.8 * length ? (first, last) : nil
    }

    private static func isUpright(_ line: CGRect) -> Bool { line.width >= line.height }   // else the page is turned and its lines run up or down

    /// Half a line above and below, and two lines before and after.
    private static func isOn(_ p: CGPoint, _ line: CGRect, upright: Bool) -> Bool {
        let beside = 2 * (upright ? line.height : line.width), over = beside / 4
        return line.insetBy(dx: upright ? -beside : -over, dy: upright ? -over : -beside).contains(p)
    }

    /// A hand drifts: a drag along `line` (the text line it starts on) that rises or falls a little means that line, not the
    /// end of the one above. Both ends are then put on the middle of the line. Not when it ends well on another line
    /// (`endLine`, the text line nearest to its end): then it means the text from one to the other, also from the end of
    /// one line back to the start of the next.
    public static func leveled(from: CGPoint, to: CGPoint, line: CGRect, endLine: CGRect?) -> (from: CGPoint, to: CGPoint) {
        let upright = isUpright(line), dx = abs(to.x - from.x), dy = abs(to.y - from.y)
        let (along, drift) = upright ? (dx, dy) : (dy, dx)
        guard isOn(from, line, upright: upright), along >= 2 * drift else { return (from, to) }
        // How far the end is from the middle of the line, against the way to the other line's middle. Not the lines' own
        // heights: in some fonts and layouts they are larger than that way. With no other line there, one line's height.
        let middle = upright ? line.midY : line.midX, off = abs((upright ? to.y : to.x) - middle)
        let other: CGFloat = endLine.map { abs((upright ? $0.midY : $0.midX) - middle) } ?? 0
        guard off < (other > 1 ? 0.75 * other : upright ? line.height : line.width) else { return (from, to) }
        return upright ? (CGPoint(x: from.x, y: line.midY), CGPoint(x: to.x, y: line.midY))
            : (CGPoint(x: line.midX, y: from.y), CGPoint(x: line.midX, y: to.y))
    }

    /// `lines`: the text between the ends, a box per line in reading order, in page points. nil when the drag didn't
    /// start and end on that text, or a photo or sticky note hides it: the highlight stays as it was drawn.
    public static func strokes(from: CGPoint, to: CGPoint, lines: [CGRect], like stroke: Stroke, over elements: [CanvasElement] = []) -> [Stroke]? {
        guard !elements.contains(where: { $0.coveredFrame?.intersects(stroke.bounds) ?? false }) else { return nil }
        let lines = lines.filter { $0.width > 0 && $0.height > 0 }
        guard let first = lines.first, let last = lines.last, let widest = lines.max(by: { max($0.width, $0.height) < max($1.width, $1.height) }) else { return nil }
        let upright = isUpright(widest)
        func isOn(_ p: CGPoint, _ line: CGRect) -> Bool { Self.isOn(p, line, upright: upright) }
        guard isOn(from, first) && isOn(to, last) || isOn(from, last) && isOn(to, first) else { return nil }
        // From one column into the next, reading order takes in all the text between: more than the drag went over.
        let reach = CGRect(x: min(from.x, to.x), y: min(from.y, to.y), width: abs(to.x - from.x), height: abs(to.y - from.y))
            .insetBy(dx: -(upright ? 0 : widest.width), dy: -(upright ? widest.height : 0))
        guard lines.allSatisfy({ upright ? reach.minY <= $0.midY && $0.midY <= reach.maxY : reach.minX <= $0.midX && $0.midX <= reach.maxX }) else { return nil }
        // Each line gets its part of the drag's time. That also ties them together: `HighlightCards` makes one card of them.
        let time = max(stroke.points.last?.timeOffset ?? 0, 0.001 * Float(lines.count))
        return lines.enumerated().map { i, line in
            let (a, b) = upright ? (CGPoint(x: line.minX, y: line.midY), CGPoint(x: line.maxX, y: line.midY))
                : (CGPoint(x: line.midX, y: line.minY), CGPoint(x: line.midX, y: line.maxY))
            return Stroke(tool: .highlighter, color: stroke.color, width: Float(upright ? line.height : line.width),
                          points: [StrokePoint(x: Float(a.x), y: Float(a.y), timeOffset: time * Float(i) / Float(lines.count)),
                                   StrokePoint(x: Float(b.x), y: Float(b.y), timeOffset: time * Float(i + 1) / Float(lines.count))],
                          startedAt: stroke.startedAt)
        }
    }
}
