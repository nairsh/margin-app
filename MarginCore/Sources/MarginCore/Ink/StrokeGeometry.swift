import CoreGraphics
import Foundation

/// Turns raw `StrokePoint`s into filled outlines. Pure geometry, no drawing, so a
/// Metal renderer can later tessellate the same outlines.
///
/// Coordinates are page points, origin top-left, y down (same as `StrokePoint`).
/// Fill every returned path with the non-zero rule (`CGContext.fillPath()` default).
public enum StrokeGeometry {
    /// Width as a fraction of `Stroke.width` at pressure 0 and 1.
    static func radius(tool: InkTool, width: Float, pressure: Float, penStyle: PenStyle = .fountain) -> CGFloat {
        let w = width.isFinite ? CGFloat(max(width, 0)) : 0
        let p = pressure.isFinite ? CGFloat(min(max(pressure, 0), 1)) : 1
        switch tool {
        case .pen:
            switch penStyle {
            case .fountain: return w / 2 * (0.35 + 0.65 * p)
            case .ball: return w / 2
            // Never a hairline: from a tenth of the width, a small loop had clubs at its top and notches beside them.
            case .brush: return w / 2 * (0.28 + 0.72 * p * p)
            }
        case .pencil: return w / 2 * 0.75 * (0.5 + 0.5 * p)
        case .highlighter: return w / 2
        }
    }

    public static func path(for stroke: Stroke) -> CGPath {
        broken(stroke) ?? segmentPath(points: steadied(stroke.points)[...], tool: stroke.tool, width: stroke.width, penStyle: stroke.penStyle)
    }

    /// The dashes or dots of a stroke: one width all along, the mean of what its pressure gives. nil for a solid one, and
    /// for one too short to break up.
    private static func broken(_ stroke: Stroke) -> CGPath? {
        guard stroke.lineStyle != .solid else { return nil }
        let line = smoothedSamples(stroke.points[...], tool: stroke.tool, width: stroke.width, fromStart: true, penStyle: stroke.penStyle)
        let width = 2 * radius(tool: stroke.tool, width: stroke.width, pressure: meanPressure(stroke.points), penStyle: stroke.penStyle)
        guard line.count > 1, width > 0 else { return nil }
        let path = CGMutablePath()
        path.addLines(between: line.map(\.p))
        // The round caps add half a width at both ends of each piece.
        let lengths = stroke.lineStyle == .dotted ? [0.01, width * 2] : [width * 2 + 2, width * 2 + 2]
        return path.copy(dashingWithPhase: 0, lengths: lengths).copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1)
    }

    /// T2b "Straight": a ruler-straight version of the gesture — the first touch point to the last,
    /// at the mean pressure, keeping the gesture's duration. Two points or fewer are already straight.
    public static func straightened(_ points: [StrokePoint]) -> [StrokePoint] {
        guard let first = points.first, let last = points.last, points.count > 2 else { return points }
        return [first, StrokePoint(x: last.x, y: last.y, pressure: meanPressure(points), altitude: last.altitude,
                                   azimuth: last.azimuth, timeOffset: max(0, last.timeOffset))]
    }

    static func meanPressure(_ points: [StrokePoint]) -> Float {
        let pressures = points.map(\.pressure).filter(\.isFinite)
        return pressures.isEmpty ? 1 : min(1, max(0, pressures.reduce(0, +) / Float(pressures.count)))
    }

    /// Outline of part of a stroke, for live drawing. `points` are as they are drawn: `steadied`, or `LiveInk`'s.
    ///
    /// The centreline is smoothed with quadratic curves through segment midpoints,
    /// so the piece between midpoints depends only on the three points around it.
    /// Rule: if `points.startIndex == 0` the outline starts at the first point;
    /// otherwise it starts at the midpoint of the slice's first two points, which is
    /// exactly where the full stroke's curve passes. It ends at the slice's last point, or with `settled` at the
    /// midpoint before it: the part more points can't change. So while the pen moves, keep the settled path of
    /// `points[max(0, drawnCount - 2)...]` (a slice of the live array, not a copy) and replace only the short tip after it.
    public static func segmentPath(points: ArraySlice<StrokePoint>, tool: InkTool, width: Float, penStyle: PenStyle = .fountain, settled: Bool = false) -> CGPath {
        let path = CGMutablePath()
        let nodes = outlineNodes(points, tool: tool, width: width, fromStart: points.startIndex == 0, toEnd: !settled, penStyle: penStyle)
        guard let first = nodes.first else { return path }

        if nodes.count == 1 {
            let r = first.r
            guard r > 0 else { return path }
            let box = CGRect(x: first.p.x - r, y: first.p.y - r, width: 2 * r, height: 2 * r)
            if tool == .highlighter { path.addRect(box) } else { path.addEllipse(in: box) }
            return path
        }

        let pieces = (1..<nodes.count).map { Piece(nodes[$0 - 1], nodes[$0]) }
        if tool == .highlighter {
            // Constant width: let CoreGraphics build the outline. Butt ends stay inside `Stroke.bounds`.
            let line = CGMutablePath()
            line.move(to: first.p)
            for piece in pieces { addCurve(to: line, from: piece.a.p, piece.t0, to: piece.b.p, piece.t1) }
            return line.copy(strokingWithWidth: first.r * 2, lineCap: .butt, lineJoin: .round, miterLimit: 1)
        }

        // Variable width: offset outline, split into runs at sharp turns and where the bend is tighter than the pen is
        // wide. Each run gets round caps, so the caps form round joins where runs meet.
        var runStart = 0
        for i in pieces.indices {
            let next = i + 1
            if next == pieces.count || pieces[i].folds || pieces[next].folds || !pieces[i].meets(pieces[next]) {
                addRun(pieces[runStart...i], to: path)
                runStart = next
            }
        }
        return path
    }

    /// Area a live segment covers: its points, padded by the max ink radius and 1pt for anti-aliasing.
    public static func dirtyRect(points: ArraySlice<StrokePoint>, width: Float) -> CGRect {
        Stroke.bounds(of: points, width: width).insetBy(dx: -1, dy: -1)
    }

    // MARK: - Internals

    struct Sample { var p: CGPoint; var r: CGFloat }

    /// A sample closer than this (page points) to the one before it is a repeat and doesn't shape the outline.
    static let minimumStep: Float = 0.05

    /// Finite points, without repeats.
    private static func distinct(_ raw: [StrokePoint]) -> [StrokePoint] {
        var pts: [StrokePoint] = []
        pts.reserveCapacity(raw.count)
        for p in raw where isDistinct(p, after: pts.last) { pts.append(p) }
        return pts
    }

    static func isDistinct(_ p: StrokePoint, after last: StrokePoint?) -> Bool {
        guard p.x.isFinite, p.y.isFinite else { return false }
        guard let last else { return true }
        let dx = p.x - last.x, dy = p.y - last.y
        return dx * dx + dy * dy >= minimumStep * minimumStep
    }

    // MARK: Steadying

    /// The samples a stroke is drawn, erased and exported from (THE-144). The saved ones carry the digitizer's rounding
    /// and jitter, a few tenths of a point; a slow pen puts several of them in one point of line, and a curve through all
    /// of them has lumpy edges when zoomed in. Only the drawing is steadied: `Stroke.points` stay as they were recorded.
    static func steadied(_ raw: [StrokePoint]) -> [StrokePoint] { steady(distinct(raw)) }

    /// A sample's place depends on this many samples before and after it (two passes of `steadyPairs`).
    static let steadyReach = 2 * steadyPairs
    private static let steadyPairs = 3
    /// No sample moves further than this (page points).
    static let steadyLimit: Float = 0.3

    /// Averages each sample with the pairs around it that are within 2.5 pt, then gives back what that took off the curve
    /// itself, so small letters keep their size. In pairs, a straight line stays where it is; the ends don't move, so the
    /// ink reaches the pen; samples further apart (fast strokes) are left alone, and shapes, a sample every 2 pt, hardly change. `pts` are `distinct`.
    static func steady(_ pts: [StrokePoint]) -> [StrokePoint] {
        let count = pts.count, last = count - 1
        guard count > 2 else { return pts }
        // How much each pair counts, the nearest first. Worked out once for both passes; plain numbers, as this runs for every stroke.
        var weights = [Float](repeating: 0, count: count * steadyPairs), anyNear = false
        for i in 1..<last {
            let x = pts[i].x, y = pts[i].y
            var k = 1
            while k <= steadyPairs, k <= i, k <= last - i {
                let ax = pts[i - k].x - x, ay = pts[i - k].y - y, bx = pts[i + k].x - x, by = pts[i + k].y - y
                let near = 1 - max(ax * ax + ay * ay, bx * bx + by * by) / 6.25
                guard near > 0 else { break }
                weights[i * steadyPairs + k - 1] = near * near
                anyNear = true
                k += 1
            }
        }
        guard anyNear else { return pts }
        func average(_ xs: [Float], _ ys: [Float]) -> (x: [Float], y: [Float]) {
            var outX = xs, outY = ys
            for i in 1..<last {
                var x = xs[i], y = ys[i], total: Float = 1, k = 1
                while k <= steadyPairs {
                    let w = weights[i * steadyPairs + k - 1]
                    guard w > 0 else { break }
                    x += w * (xs[i - k] + xs[i + k]); y += w * (ys[i - k] + ys[i + k])
                    total += 2 * w
                    k += 1
                }
                outX[i] = x / total; outY[i] = y / total
            }
            return (outX, outY)
        }
        let mean = average(pts.map(\.x), pts.map(\.y))
        var restX = mean.x, restY = mean.y
        for i in 0..<count { restX[i] = pts[i].x - restX[i]; restY[i] = pts[i].y - restY[i] }
        let rest = average(restX, restY)
        var out = pts
        for i in 1..<last where weights[i * steadyPairs] > 0 {
            var dx = mean.x[i] + rest.x[i] - pts[i].x, dy = mean.y[i] + rest.y[i] - pts[i].y
            let length = (dx * dx + dy * dy).squareRoot()
            if length > steadyLimit { dx *= steadyLimit / length; dy *= steadyLimit / length }
            // Never past the samples around it: the ink stays inside `Stroke.bounds`, which tiles are culled by.
            var minX = pts[i].x, maxX = minX, minY = pts[i].y, maxY = minY
            for j in max(0, i - steadyPairs)...min(last, i + steadyPairs) {
                minX = min(minX, pts[j].x); maxX = max(maxX, pts[j].x); minY = min(minY, pts[j].y); maxY = max(maxY, pts[j].y)
            }
            out[i].x = min(max(pts[i].x + dx, minX), maxX)
            out[i].y = min(max(pts[i].y + dy, minY), maxY)
        }
        return out
    }

    /// Finite points, without repeats, each with its radius.
    private static func distinctSamples(_ raw: ArraySlice<StrokePoint>, tool: InkTool, width: Float, penStyle: PenStyle) -> [Sample] {
        var pts: [Sample] = []
        pts.reserveCapacity(raw.count)
        for sp in raw where sp.x.isFinite && sp.y.isFinite {
            let px = CGFloat(sp.x), py = CGFloat(sp.y)
            if let last = pts.last {
                let dx = last.p.x - px, dy = last.p.y - py
                if dx * dx + dy * dy < CGFloat(minimumStep * minimumStep) { continue }
            }
            pts.append(Sample(p: CGPoint(x: px, y: py), r: radius(tool: tool, width: width, pressure: sp.pressure, penStyle: penStyle)))
        }
        return pts
    }

    /// Samples along the smoothed centreline, for hit tests (the outline itself is made of curves, `outlineNodes`).
    static func smoothedSamples(_ raw: ArraySlice<StrokePoint>, tool: InkTool, width: Float, fromStart: Bool, penStyle: PenStyle = .fountain) -> [Sample] {
        let pts = distinctSamples(steadied(Array(raw))[...], tool: tool, width: width, penStyle: penStyle)
        guard pts.count > 2 else {
            // A slice of two points that doesn't start the stroke starts at their midpoint.
            if pts.count == 2, !fromStart { return [mid(pts[0], pts[1]), pts[1]] }
            return pts
        }

        var out: [Sample] = []
        out.reserveCapacity(pts.count * 2)
        out.append(fromStart ? pts[0] : mid(pts[0], pts[1]))
        // Back-and-forth input can make curve samples coincide; zero-length segments have no normal.
        @inline(__always) func push(_ s: Sample) {
            if let last = out.last {
                let dx = last.p.x - s.p.x, dy = last.p.y - s.p.y
                if dx * dx + dy * dy < 0.0001 { return }
            }
            out.append(s)
        }
        for i in 1..<(pts.count - 1) {
            let a = mid(pts[i - 1], pts[i]), c = pts[i], b = mid(pts[i], pts[i + 1])
            if i > 1 || fromStart { push(a) }
            let d0x = c.p.x - a.p.x, d0y = c.p.y - a.p.y
            let d1x = b.p.x - c.p.x, d1y = b.p.y - c.p.y
            let l0Sq = d0x * d0x + d0y * d0y
            let l1Sq = d1x * d1x + d1y * d1y
            // Fast skip: if both half-chords are tiny (< 1.5 pt total), steps == 1 so no interior curve points needed.
            if l0Sq + l1Sq >= 1.125 {
                let len = l0Sq.squareRoot() + l1Sq.squareRoot()
                let steps = max(Int(min(16, len / 1.5)), 1)
                if steps > 1 {
                    let invSteps = 1.0 / CGFloat(steps)
                    for k in 1..<steps {
                        let t = CGFloat(k) * invSteps, u = 1 - t
                        let uu = u * u, twoUT = 2 * u * t, tt = t * t
                        push(Sample(
                            p: CGPoint(x: uu * a.p.x + twoUT * c.p.x + tt * b.p.x,
                                       y: uu * a.p.y + twoUT * c.p.y + tt * b.p.y),
                            r: uu * a.r + twoUT * c.r + tt * b.r))
                    }
                }
            }
        }
        push(mid(pts[pts.count - 2], pts[pts.count - 1]))
        push(pts[pts.count - 1])
        return out
    }

    // MARK: Outline

    /// A point on the smoothed centreline with its direction (unit) and how fast the radius changes along it.
    /// The outline is curves between nodes, so it stays smooth however far the page is zoomed in.
    private struct Node { var p: CGPoint; var r: CGFloat; var t: CGPoint; var dr: CGFloat }

    private static func outlineNodes(_ raw: ArraySlice<StrokePoint>, tool: InkTool, width: Float, fromStart: Bool, toEnd: Bool, penStyle: PenStyle) -> [Node] {
        let pts = distinctSamples(raw, tool: tool, width: width, penStyle: penStyle)
        guard pts.count > 1 else { return pts.map { Node(p: $0.p, r: $0.r, t: CGPoint(x: 1, y: 0), dr: 0) } }
        /// `v` is the derivative at `s`, `dr` the radius' own.
        @inline(__always) func node(_ s: Sample, _ v: CGPoint, _ dr: CGFloat) -> Node {
            let len = max((v.x * v.x + v.y * v.y).squareRoot(), 1e-6)
            return Node(p: s.p, r: s.r, t: CGPoint(x: v.x / len, y: v.y / len), dr: dr / len)
        }
        @inline(__always) func along(_ s: Sample, _ a: Sample, _ b: Sample) -> Node {
            node(s, CGPoint(x: b.p.x - a.p.x, y: b.p.y - a.p.y), b.r - a.r)
        }
        let last = pts.count - 1
        var out: [Node] = []
        out.reserveCapacity(pts.count * 2)
        out.append(along(fromStart ? pts[0] : mid(pts[0], pts[1]), pts[0], pts[1]))
        if fromStart { out.append(along(mid(pts[0], pts[1]), pts[0], pts[1])) }
        if last > 1 {
            for i in 1..<last {
                let a = mid(pts[i - 1], pts[i]), c = pts[i], b = mid(pts[i], pts[i + 1])
                let u = CGPoint(x: c.p.x - a.p.x, y: c.p.y - a.p.y), w = CGPoint(x: b.p.x - c.p.x, y: b.p.y - c.p.y)
                // One curve per 20° of turn.
                let steps = min(max(Int((abs(atan2(u.x * w.y - u.y * w.x, u.x * w.x + u.y * w.y)) / 0.35).rounded(.up)), 1), 9)
                if steps > 1 { for k in 1..<steps {
                    let t = CGFloat(k) / CGFloat(steps), s = 1 - t
                    let ss = s * s, st = 2 * s * t, tt = t * t
                    out.append(node(Sample(p: CGPoint(x: ss * a.p.x + st * c.p.x + tt * b.p.x, y: ss * a.p.y + st * c.p.y + tt * b.p.y),
                                           r: ss * a.r + st * c.r + tt * b.r),
                                    CGPoint(x: s * u.x + t * w.x, y: s * u.y + t * w.y), s * (c.r - a.r) + t * (b.r - c.r)))
                } }
                out.append(along(b, pts[i], pts[i + 1]))
            }
        }
        if toEnd { out.append(along(pts[last], pts[last - 1], pts[last])) }
        return out.count > 3 ? thinned(out) : out
    }

    /// Drops nodes the curve between their neighbours passes within `tolerance` of anyway (about a pixel at 800 %).
    /// At most `maxSpan` nodes are looked back on, so the work grows with the stroke's length only.
    private static func thinned(_ nodes: [Node]) -> [Node] {
        let tolerance: CGFloat = 0.03, maxSpan = 16
        var kept = [nodes[0]]
        kept.reserveCapacity(nodes.count / 2 + 2)
        // Length along the line, to know how far along the curve a node is.
        var lengths = [CGFloat](repeating: 0, count: nodes.count)
        for i in 1..<nodes.count { lengths[i] = lengths[i - 1] + distance(nodes[i - 1].p, nodes[i].p) }
        // Where the pen touches the two edges at each node: the edges are what is drawn, and across an S-bend they can be
        // well off while the line between them fits.
        let edges = [CGFloat(1), -1].map { side in nodes.map { edge($0, $0.t, side) } }
        var anchor = 0
        func fits(_ end: Int) -> Bool {
            guard end - anchor <= maxSpan else { return false }
            let a = nodes[anchor], b = nodes[end], span = lengths[end] - lengths[anchor]
            // Both ends within 35° of the straight line, as `Piece` wants them: a tighter turn stays as it is.
            let len = distance(a.p, b.p), chord = CGPoint(x: (b.p.x - a.p.x) / max(len, 1e-6), y: (b.p.y - a.p.y) / max(len, 1e-6))
            guard dot(a.t, chord) > Piece.straight, dot(b.t, chord) > Piece.straight else { return false }
            for edge in edges {
                let p = edge[anchor], q = edge[end], h = handles(p.p, p.t, q.p, q.t)
                for j in (anchor + 1)..<end {
                    let m = edge[j], t = (lengths[j] - lengths[anchor]) / span, u = 1 - t
                    let b0 = u * u * u, b1 = 3 * u * u * t, b2 = 3 * u * t * t, b3 = t * t * t
                    let x = b0 * p.p.x + b1 * (p.p.x + p.t.x * h.0) + b2 * (q.p.x - q.t.x * h.1) + b3 * q.p.x - m.p.x
                    let y = b0 * p.p.y + b1 * (p.p.y + p.t.y * h.0) + b2 * (q.p.y - q.t.y * h.1) + b3 * q.p.y - m.p.y
                    if dot(p.t, m.t) < 0.5 || abs(x * m.t.y - y * m.t.x) > tolerance { return false }
                }
            }
            return true
        }
        for i in 2..<nodes.count where !fits(i) {
            anchor = i - 1
            kept.append(nodes[anchor])
        }
        kept.append(nodes[nodes.count - 1])
        return kept
    }

    /// Where the pen's circle touches the outline on one side (1 left, -1 right) when it moves along `t`: the point, the
    /// outline's direction there (forwards) and the way out of the circle. A growing circle touches a little behind its
    /// middle, a shrinking one ahead of it.
    @inline(__always) private static func edge(_ node: Node, _ t: CGPoint, _ side: CGFloat) -> (p: CGPoint, t: CGPoint, out: CGPoint) {
        let sine = min(max(node.dr, -0.9), 0.9), cosine = (1 - sine * sine).squareRoot() * side
        let out = CGPoint(x: -t.y * cosine - t.x * sine, y: t.x * cosine - t.y * sine)
        return (CGPoint(x: node.p.x + out.x * node.r, y: node.p.y + out.y * node.r), CGPoint(x: out.y * side, y: -out.x * side), out)
    }

    /// The ink between two nodes. Its direction at each end is the node's own, or the straight line between them where
    /// that differs by over 35° (the tip of a hairpin).
    private struct Piece {
        var a: Node, b: Node
        var t0: CGPoint, t1: CGPoint
        static let straight: CGFloat = 0.82   // cos 35°
        /// Tighter bend than the pen's radius: the inner edge runs backwards, which would cancel ink of the pieces around it.
        var folds = false
        /// The pen grew or shrank by more than it moved: one circle holds the other, and there are no edges between them.
        var nested = false

        init(_ a: Node, _ b: Node) {
            self.a = a; self.b = b
            let len = max(distance(a.p, b.p), 1e-6), chord = CGPoint(x: (b.p.x - a.p.x) / len, y: (b.p.y - a.p.y) / len)
            t0 = dot(a.t, chord) > Self.straight ? a.t : chord
            t1 = dot(b.t, chord) > Self.straight ? b.t : chord
            nested = abs(b.r - a.r) >= 0.9 * len
            if nested { folds = true }
            for side: CGFloat in [1, -1] {
                let p = edge(start: true, side).p, q = edge(start: false, side).p
                if (q.x - p.x) * chord.x + (q.y - p.y) * chord.y < 0 { folds = true }
            }
        }

        func meets(_ next: Piece) -> Bool { dot(t1, next.t0) > 0.999 }

        func edge(start: Bool, _ side: CGFloat) -> (p: CGPoint, t: CGPoint, out: CGPoint) {
            StrokeGeometry.edge(start ? a : b, start ? t0 : t1, side)
        }
    }

    @inline(__always) private static func dot(_ a: CGPoint, _ b: CGPoint) -> CGFloat { a.x * b.x + a.y * b.y }
    @inline(__always) private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        return (dx * dx + dy * dy).squareRoot()
    }

    /// How far a cubic curve's control points sit from its ends: two thirds of the way to where the end directions cross,
    /// which is exact for the smoothed line's own quadratic curves. An S-bend has no such point and gets thirds.
    @inline(__always) private static func handles(_ a: CGPoint, _ t0: CGPoint, _ b: CGPoint, _ t1: CGPoint) -> (CGFloat, CGFloat) {
        let c = CGPoint(x: b.x - a.x, y: b.y - a.y), len = distance(a, b), turn = t0.x * t1.y - t0.y * t1.x
        if abs(turn) > 1e-4 {
            let h0 = (c.x * t1.y - c.y * t1.x) / turn, h1 = (t0.x * c.y - t0.y * c.x) / turn
            if h0 > 0, h1 > 0, h0 < 1.5 * len, h1 < 1.5 * len { return (h0 * 2 / 3, h1 * 2 / 3) }
        }
        return (len / 3, len / 3)
    }

    private static func addCurve(to path: CGMutablePath, from a: CGPoint, _ t0: CGPoint, to b: CGPoint, _ t1: CGPoint) {
        let c = CGPoint(x: b.x - a.x, y: b.y - a.y), straight = 0.99999 * distance(a, b)
        guard dot(t0, c) < straight || dot(t1, c) < straight else { path.addLine(to: b); return }
        let h = handles(a, t0, b, t1)
        path.addCurve(to: b, control1: CGPoint(x: a.x + t0.x * h.0, y: a.y + t0.y * h.0), control2: CGPoint(x: b.x - t1.x * h.1, y: b.y - t1.y * h.1))
    }

    /// The same drawn curve as `smoothedSamples(fromStart: true)`, but as full `StrokePoint`s:
    /// every field (pressure, tilt, time) is carried along the curve. The pixel eraser cuts these,
    /// so it removes exactly the ink that is drawn (ADR-022).
    static func smoothedPoints(_ raw: [StrokePoint]) -> [StrokePoint] {
        @inline(__always) func distSq(_ a: StrokePoint, _ b: StrokePoint) -> Float {
            let dx = a.x - b.x, dy = a.y - b.y
            return dx * dx + dy * dy
        }
        @inline(__always) func curve(_ a: StrokePoint, _ c: StrokePoint, _ b: StrokePoint, _ t: Float) -> StrokePoint {
            let u = 1 - t
            let uu = u * u, twoUT = 2 * u * t, tt = t * t
            return StrokePoint(
                x: uu * a.x + twoUT * c.x + tt * b.x,
                y: uu * a.y + twoUT * c.y + tt * b.y,
                pressure: uu * a.pressure + twoUT * c.pressure + tt * b.pressure,
                altitude: uu * a.altitude + twoUT * c.altitude + tt * b.altitude,
                azimuth: uu * a.azimuth + twoUT * c.azimuth + tt * b.azimuth,
                timeOffset: uu * a.timeOffset + twoUT * c.timeOffset + tt * b.timeOffset
            )
        }
        @inline(__always) func half(_ a: StrokePoint, _ b: StrokePoint) -> StrokePoint {
            StrokePoint(x: (a.x + b.x) * 0.5, y: (a.y + b.y) * 0.5, pressure: (a.pressure + b.pressure) * 0.5,
                        altitude: (a.altitude + b.altitude) * 0.5, azimuth: (a.azimuth + b.azimuth) * 0.5,
                        timeOffset: (a.timeOffset + b.timeOffset) * 0.5)
        }

        let pts = distinct(steadied(raw))
        guard pts.count > 2 else { return pts }

        var out: [StrokePoint] = []
        out.reserveCapacity(pts.count * 3)
        out.append(pts[0])
        @inline(__always) func push(_ s: StrokePoint) {
            if let last = out.last, distSq(last, s) < 0.0001 { return }
            out.append(s)
        }
        for i in 1..<(pts.count - 1) {
            let a = half(pts[i - 1], pts[i]), c = pts[i], b = half(pts[i], pts[i + 1])
            push(a)
            let l0Sq = distSq(a, c), l1Sq = distSq(c, b)
            if l0Sq + l1Sq >= 1.125 {
                let steps = max(Int(min(16, (l0Sq.squareRoot() + l1Sq.squareRoot()) / 1.5)), 1)
                if steps > 1 {
                    let invSteps = 1.0 / Float(steps)
                    for k in 1..<steps { push(curve(a, c, b, Float(k) * invSteps)) }
                }
            }
        }
        push(half(pts[pts.count - 2], pts[pts.count - 1]))
        push(pts[pts.count - 1])
        return out
    }

    @inline(__always) private static func mid(_ a: Sample, _ b: Sample) -> Sample {
        Sample(p: CGPoint(x: (a.p.x + b.p.x) * 0.5, y: (a.p.y + b.p.y) * 0.5), r: (a.r + b.r) * 0.5)
    }

    /// One closed outline: left side forward, round cap, right side back, round cap.
    /// Same construction for every run, so all runs share one orientation and
    /// non-zero fill unions them without holes.
    private static func addRun(_ pieces: ArraySlice<Piece>, to path: CGMutablePath) {
        guard let first = pieces.first, let last = pieces.last else { return }
        if first.nested {   // always a run of its own (`folds`)
            let big = first.a.r > first.b.r ? first.a : first.b
            path.move(to: CGPoint(x: big.p.x + big.r, y: big.p.y))
            path.addRelativeArc(center: big.p, radius: big.r, startAngle: 0, delta: -2 * .pi)
            path.closeSubpath()
            return
        }
        /// Half a circle from one side's touching point to the other's: more ahead of a growing pen, less behind it.
        func cap(_ node: Node, from out: CGPoint, turn: CGFloat) {
            path.addRelativeArc(center: node.p, radius: node.r, startAngle: atan2(out.y, out.x), delta: -.pi - 2 * turn * asin(min(max(node.dr, -0.9), 0.9)))
        }
        path.move(to: first.edge(start: true, 1).p)
        for piece in pieces {
            let a = piece.edge(start: true, 1), b = piece.edge(start: false, 1)
            addCurve(to: path, from: a.p, a.t, to: b.p, b.t)
        }
        cap(last.b, from: last.edge(start: false, 1).out, turn: 1)
        for piece in pieces.reversed() {
            let a = piece.edge(start: false, -1), b = piece.edge(start: true, -1)
            addCurve(to: path, from: a.p, CGPoint(x: -a.t.x, y: -a.t.y), to: b.p, CGPoint(x: -b.t.x, y: -b.t.y))
        }
        cap(first.a, from: first.edge(start: true, -1).out, turn: -1)
        path.closeSubpath()
    }
}

/// The samples of a stroke while it is being drawn, so that the live ink is the same line as the saved stroke.
public struct LiveInk {
    /// Samples more ink can't move any more: exactly the first ones of `StrokeGeometry.steadied`. Draw each new part once.
    public private(set) var settled: [StrokePoint] = []
    private var raw: [StrokePoint] = []
    private var done = 0

    public init() {}

    public mutating func add(_ new: [StrokePoint]) {
        for p in new where StrokeGeometry.isDistinct(p, after: raw.last) { raw.append(p) }
        let end = raw.count - StrokeGeometry.steadyReach
        guard end > done else { return }
        let from = max(0, done - StrokeGeometry.steadyReach)
        for p in StrokeGeometry.steady(Array(raw[from...]))[(done - from)..<(end - from)]
        where StrokeGeometry.isDistinct(p, after: settled.last) { settled.append(p) }
        done = end
    }

    /// The samples after `settled`, up to the pen (it doesn't lag behind) and on through `predicted`. Changes with every sample.
    public func tail(predicted: [StrokePoint] = []) -> [StrokePoint] {
        let from = max(0, done - StrokeGeometry.steadyReach)
        var all = Array(raw[from...])
        for p in predicted where StrokeGeometry.isDistinct(p, after: all.last) { all.append(p) }
        return Array(StrokeGeometry.steady(all).dropFirst(done - from))
    }
}
