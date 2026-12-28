import CoreGraphics
import Foundation

/// A shape recognised from a draw-and-hold stroke, in page points.
public enum RecognizedShape: Equatable, Sendable {
    case line(from: CGPoint, to: CGPoint)
    /// Open, 3 or more vertices.
    case polyline([CGPoint])
    /// Closed, first vertex not repeated: a triangle, or four sides without right angles.
    case polygon([CGPoint])
    /// `rotation` in radians, in (-π/4, π/4]; 0 = axis-aligned.
    case rectangle(center: CGPoint, size: CGSize, rotation: Double)
    /// Radii along the rotated x and y axes. Equal radii with rotation 0 = a circle.
    case ellipse(center: CGPoint, radii: CGSize, rotation: Double)
    /// The head is at `to`.
    case arrow(from: CGPoint, to: CGPoint, headLength: Double)
}

/// Draw-and-hold shape recognition. Pure functions: `recognize` reads raw pen points, `cleanStroke` redraws a
/// stroke as the perfect shape. ponytail: plain geometric heuristics (simplify, then fit); swap in a learned
/// classifier only if real strokes show these thresholds failing.
public enum ShapeRecognizer {
    // Thresholds. "Relative" means a share of the stroke's bounding-box diagonal.
    /// Strokes with less ink than this (points of path) are never shapes.
    static let minPathLength = 20.0
    /// Recognition runs on this many evenly spaced samples, whatever the input size.
    static let sampleCount = 128
    /// The ends this close (relative) make a closed shape.
    static let closedGapRatio = 0.2
    /// Simplification tolerance (relative), and its floor in points.
    static let simplifyRatio = 0.06
    static let minSimplifyTolerance = 3.0
    /// Mean distance from the samples to the fitted shape (relative) above which we're unsure.
    static let fitTolerance = 0.02
    /// Open shapes: a side whose samples sit to one side of it by more than this on average (relative) is a curve.
    /// Measured against the diagonal, not the side, so the short sides of an arrow head aren't judged on jitter.
    static let maxBowRatio = 0.015
    /// Most vertices an open polyline may have.
    static let maxPolylineVertices = 6
    /// Rectangle: every corner within this many degrees of 90.
    static let rightAngleTolerance = 20.0
    /// Lines, rectangles, ellipse axes and arrow shafts within this many degrees of horizontal or vertical snap to it.
    static let axisSnapDegrees = 8.0
    /// An ellipse whose short radius is at least this share of the long one becomes a circle.
    static let circleRatio = 0.85
    /// Thinner than this (short / long radius) is a stroke drawn back and forth, not an ellipse.
    static let minEllipseAspect = 0.1
    /// Arrow: head points lie within this share of the shaft length from the tip.
    static let maxHeadRatio = 0.5
    /// Arrow: a head point this close to the tip (share of the shaft) is the pen passing back through it.
    static let tipReturnRatio = 0.1
    /// Arrow: wing angle either side of the shaft, in degrees, for the clean shape.
    static let arrowWingDegrees = 30.0
    /// Clean strokes: sample spacing in points, and a cap on samples.
    static let traceSpacing = 2.0
    static let maxTracePoints = 2048
    /// Stretch after the snap: pen movement under this (points) keeps the snapped shape exactly.
    static let stretchDeadZone = 4.0
    /// Stretch: a closed shape's axis only scales when the pen is at least this far (as a fraction of the half-size)
    /// from that axis' centre line; nearer, that axis keeps its size.
    static let stretchAxisLock: CGFloat = 0.35
    /// Stretch: a drag that would scale a shape more than this many times leaves it unchanged.
    static let stretchMaxScale = 50.0

    /// nil when unsure: keep the stroke as drawn.
    public static func recognize(_ points: [StrokePoint]) -> RecognizedShape? {
        let raw = points.compactMap { $0.x.isFinite && $0.y.isFinite ? CGPoint(x: Double($0.x), y: Double($0.y)) : nil }
        guard raw.count >= 2, length(raw) >= minPathLength else { return nil }
        let pts = resample(raw, count: sampleCount)
        let diag = diagonal(pts)
        guard diag > 0 else { return nil }
        let tol = max(minSimplifyTolerance, simplifyRatio * diag)
        let closed = distance(pts[0], pts[pts.count - 1]) <= closedGapRatio * diag
        return closed ? closedShape(pts, diag: diag, tol: tol) : openShape(pts, diag: diag, tol: tol)
    }

    /// What holding still makes of a highlight: a straight one from its first point to its last, however it was drawn, or
    /// the box or ring drawn around something. nil when it is too short.
    public static func recognizeHighlight(_ points: [StrokePoint]) -> RecognizedShape? {
        switch recognize(points) {
        case .rectangle?, .ellipse?, .polygon?: return recognize(points)
        default:
            guard let first = points.first, let last = points.last else { return nil }
            return recognize([first, last])
        }
    }

    /// `stroke` redrawn as `shape`: same id, tool, colour, width and pen style; evenly spaced samples (corners kept),
    /// constant pressure (the stroke's mean), the first sample's tilt, and the original duration.
    public static func cleanStroke(_ stroke: Stroke, as shape: RecognizedShape) -> Stroke {
        let pts = trace(outline(of: shape))
        let pressure = StrokeGeometry.meanPressure(stroke.points)
        let first = stroke.points.first
        let altitude = first.map(\.altitude).flatMap { $0.isFinite ? $0 : nil } ?? .pi / 2
        let azimuth = first.map(\.azimuth).flatMap { $0.isFinite ? $0 : nil } ?? 0
        let end = stroke.points.last?.timeOffset ?? 0
        let duration = end.isFinite && end > 0 ? end : 0
        var out = stroke
        out.points = pts.enumerated().map { i, p in
            StrokePoint(x: Float(p.x), y: Float(p.y), pressure: pressure, altitude: altitude, azimuth: azimuth,
                        timeOffset: duration * Float(i) / Float(max(1, pts.count - 1)))
        }
        return out
    }

    /// Recognise and clean in one step. nil when unsure.
    public static func snap(_ stroke: Stroke) -> Stroke? {
        recognize(stroke.points).map { cleanStroke(stroke, as: $0) }
    }

    /// The snapped shape after the pen kept moving from `from` (where the hold snapped) to `to`.
    /// Open shapes rotate and scale about the far end. Closed shapes scale on their own axes
    /// about the opposite outline point. Circles stay round. Invalid or collapsed input is unchanged.
    public static func stretch(_ shape: RecognizedShape, from: CGPoint, to: CGPoint) -> RecognizedShape {
        func finite(_ p: CGPoint) -> Bool { p.x.isFinite && p.y.isFinite }
        // Pen jitter at rest (and the Float rounding of the hold point) must not change the snapped shape.
        guard finite(from), finite(to), distance(from, to) >= stretchDeadZone else { return shape }
        let vertices = outline(of: shape)
        guard !vertices.isEmpty, vertices.allSatisfy(finite) else { return shape }
        func open(_ a: CGPoint, _ b: CGPoint, make: ((CGPoint) -> CGPoint, Double) -> RecognizedShape) -> RecognizedShape {
            guard distance(a, b) > 0.0001,
                  let turn = Turn(about: distance(a, from) > distance(b, from) ? a : b, from: from, to: to) else { return shape }
            return make(turn.apply, turn.scale)
        }
        func closed(center: CGPoint, half: CGSize, rotation: Double,
                    make: (CGPoint, CGSize, (CGPoint) -> CGPoint) -> RecognizedShape) -> RecognizedShape {
            guard rotation.isFinite, half.width.isFinite, half.height.isFinite, half.width > 0.0001, half.height > 0.0001 else { return shape }
            let local = rotate(from - center, by: -rotation)
            let normalized = CGPoint(x: local.x / half.width, y: local.y / half.height)
            let target = rotate(to - center, by: -rotation)
            // The bounding-box corner opposite the pen stays put. A pen held near an edge's middle changes only the
            // other axis, so a tiny offset from the centre line can't blow that axis up.
            func axis(_ n: CGFloat, _ h: CGFloat) -> CGFloat? { abs(n) < stretchAxisLock ? nil : (n < 0 ? h : -h) }
            let ax = axis(normalized.x, half.width), ay = axis(normalized.y, half.height)
            guard ax != nil || ay != nil else { return shape }
            let anchor = CGPoint(x: ax ?? 0, y: ay ?? 0)
            let before = local - anchor, after = target - anchor
            let sx = ax == nil ? 1 : Double(after.x / before.x)
            let sy = ay == nil ? 1 : Double(after.y / before.y)
            guard sx.isFinite, sy.isFinite, abs(sx) > 0.0001, abs(sy) > 0.0001,
                  abs(sx) <= stretchMaxScale, abs(sy) <= stretchMaxScale else { return shape }
            func transform(_ p: CGPoint) -> CGPoint {
                let d = rotate(p - center, by: -rotation) - anchor
                return center + rotate(anchor + CGPoint(x: d.x * sx, y: d.y * sy), by: rotation)
            }
            return make(transform(center), CGSize(width: half.width * abs(sx), height: half.height * abs(sy)), transform)
        }
        let result: RecognizedShape
        switch shape {
        case .line(let a, let b): result = open(a, b) { f, _ in .line(from: f(a), to: f(b)) }
        case .arrow(let a, let b, let head):
            guard head.isFinite, head > 0 else { return shape }
            result = open(a, b) { f, scale in .arrow(from: f(a), to: f(b), headLength: head * scale) }
        case .polyline(let points):
            guard points.count >= 2 else { return shape }
            result = open(points[0], points[points.count - 1]) { f, _ in .polyline(points.map(f)) }
        case .rectangle(let center, let size, let rotation):
            result = closed(center: center, half: CGSize(width: size.width / 2, height: size.height / 2), rotation: rotation) { c, h, _ in
                .rectangle(center: c, size: CGSize(width: h.width * 2, height: h.height * 2), rotation: rotation)
            }
        case .ellipse(let center, let radii, let rotation) where radii.width > 0.0001 && abs(radii.width - radii.height) < 0.0001:
            // A circle has no preferred axis: its diameter follows the pen in any direction, and the opposite point on it
            // stays put.
            let arm = from - center
            guard rotation.isFinite, norm(arm) > 0.0001 * radii.width,
                  let turn = Turn(about: center - unit(arm) * radii.width, from: from, to: to) else { return shape }
            result = .ellipse(center: turn.apply(center), radii: CGSize(width: radii.width * turn.scale, height: radii.height * turn.scale),
                              rotation: rotation)
        case .ellipse(let center, let radii, let rotation):
            result = closed(center: center, half: radii, rotation: rotation) { c, h, _ in .ellipse(center: c, radii: h, rotation: rotation) }
        case .polygon(let points):
            guard points.count >= 3, let a = points.first else { return shape }
            let edge = points[1] - a
            guard norm(edge) > 0.0001 else { return shape }
            let angle = atan2(Double(edge.y), Double(edge.x))
            let local = points.map { rotate($0 - a, by: -angle) }
            let minX = local.map(\.x).min()!, maxX = local.map(\.x).max()!
            let minY = local.map(\.y).min()!, maxY = local.map(\.y).max()!
            let center = a + rotate(CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2), by: angle)
            result = closed(center: center, half: CGSize(width: (maxX - minX) / 2, height: (maxY - minY) / 2), rotation: angle) { _, _, f in .polygon(points.map(f)) }
        }
        // Float is the saved stroke coordinate type. Do not let a huge drag overflow it.
        return outline(of: result).allSatisfy { finite($0) && abs($0.x) < CGFloat(Float.greatestFiniteMagnitude) && abs($0.y) < CGFloat(Float.greatestFiniteMagnitude) } ? result : shape
    }

    /// The rotation and scaling about `pivot` that takes `from` to `to`; nil when they are too close to it or too far apart.
    private struct Turn {
        let pivot: CGPoint
        let real, imaginary, scale: Double

        init?(about pivot: CGPoint, from: CGPoint, to: CGPoint) {
            let v = from - pivot, w = to - pivot, lengthSquared = dot(v, v)
            guard lengthSquared > 0.0001 else { return nil }
            self.pivot = pivot
            real = dot(v, w) / lengthSquared
            imaginary = cross(v, w) / lengthSquared
            scale = hypot(real, imaginary)
            guard scale.isFinite, scale > 0.0001, scale <= stretchMaxScale else { return nil }
        }

        func apply(_ p: CGPoint) -> CGPoint {
            let d = p - pivot
            return pivot + CGPoint(x: real * d.x - imaginary * d.y, y: imaginary * d.x + real * d.y)
        }
    }

    /// The shape as a vertex chain; closed shapes end where they start.
    public static func outline(of shape: RecognizedShape) -> [CGPoint] {
        switch shape {
        case .line(let a, let b): return [a, b]
        case .polyline(let v): return v
        case .polygon(let v): return v.isEmpty ? [] : v + [v[0]]
        case .rectangle(let c, let size, let rot):
            let (w, h) = (Double(size.width) / 2, Double(size.height) / 2)
            let signs: [(Double, Double)] = [(-1, -1), (1, -1), (1, 1), (-1, 1)]
            let corners: [CGPoint] = signs.map { (sx: Double, sy: Double) -> CGPoint in
                let corner = CGPoint(x: sx * w, y: sy * h)
                return c + rotate(corner, by: rot)
            }
            return corners + [corners[0]]
        case .ellipse(let c, let r, let rot):
            // Ramanujan's perimeter, so consecutive vertices sit about `traceSpacing` apart.
            let (a, b) = (Double(r.width), Double(r.height))
            let perimeter = Double.pi * (3 * (a + b) - ((3 * a + b) * (a + 3 * b)).squareRoot())
            let n = perimeter.isFinite ? Int(min(720, max(24, perimeter / traceSpacing))) : 24
            let v = (0..<n).map { k -> CGPoint in
                let t = 2 * Double.pi * Double(k) / Double(n)
                return c + rotate(CGPoint(x: a * cos(t), y: b * sin(t)), by: rot)
            }
            return v + [v[0]]
        case .arrow(let from, let to, let head):
            let back = unit(from - to) * head
            let wing = arrowWingDegrees * .pi / 180
            return [from, to, to + rotate(back, by: wing), to, to + rotate(back, by: -wing)]
        }
    }

    // MARK: Open shapes

    private static func openShape(_ pts: [CGPoint], diag: Double, tol: Double) -> RecognizedShape? {
        let idx = simplify(pts, tol: tol)
        let v = idx.map { pts[$0] }
        guard v.count <= maxPolylineVertices, meanDistance(pts, toPath: v) <= fitTolerance * diag else { return nil }
        // Every side must be straight: an arc simplifies to a few short sides that all bow the same way.
        for (i, j) in zip(idx, idx.dropFirst()) where bow(pts, i, j) > maxBowRatio * diag { return nil }
        if v.count == 2 {
            let (a, b) = snapSegment(v[0], v[1])
            return .line(from: a, to: b)
        }
        return arrow(v) ?? .polyline(v)
    }

    /// Shaft v0 → v1 (the tip), then the head: every later vertex near the tip, pointing back, wings on both sides.
    private static func arrow(_ v: [CGPoint]) -> RecognizedShape? {
        guard v.count >= 4 else { return nil }
        let tail = v[0], tip = v[1], shaft = distance(tail, tip)
        guard shaft > 0 else { return nil }
        let back = unit(tail - tip)
        var left = false, right = false, heads: [Double] = []
        for w in v.dropFirst(2) {
            let d = distance(w, tip)
            guard d <= maxHeadRatio * shaft else { return nil }
            if d < tipReturnRatio * shaft { continue }
            let o = w - tip
            guard dot(o, back) > 0 else { return nil }
            if cross(back, o) > 0 { left = true } else { right = true }
            heads.append(d)
        }
        guard left, right else { return nil }
        let (a, b) = snapSegment(tail, tip)
        let head = min(maxHeadRatio * shaft, max(tipReturnRatio * shaft, heads.reduce(0, +) / Double(heads.count)))
        return .arrow(from: a, to: b, headLength: head)
    }

    /// Keeps the midpoint and length; turns a nearly horizontal or vertical segment exactly so.
    private static func snapSegment(_ a: CGPoint, _ b: CGPoint) -> (CGPoint, CGPoint) {
        let angle = atan2(Double(b.y - a.y), Double(b.x - a.x))
        let quarter = (angle / (.pi / 2)).rounded()
        guard abs(angle - quarter * .pi / 2) <= axisSnapDegrees * .pi / 180 else { return (a, b) }
        let mid = (a + b) * 0.5, half = distance(a, b) / 2
        // Exact unit vectors: cos(π/2) is 6e-17, not 0.
        let (ux, uy): (Double, Double) = [(1, 0), (0, 1), (-1, 0), (0, -1)][(Int(quarter) % 4 + 4) % 4]
        let d = CGPoint(x: ux * half, y: uy * half)
        return (mid - d, mid + d)
    }

    /// Size of the mean signed offset, in points, of the samples strictly between i and j from their chord.
    /// Jitter averages out; a curve doesn't.
    private static func bow(_ p: [CGPoint], _ i: Int, _ j: Int) -> Double {
        let len = distance(p[i], p[j])
        guard j - i > 1, len > 0 else { return 0 }
        let chord = p[j] - p[i]
        let sum = (i + 1..<j).reduce(0.0) { $0 + cross(chord, p[$1] - p[i]) / len }
        return abs(sum / Double(j - i - 1))
    }

    // MARK: Closed shapes

    /// Fits an ellipse and, when the stroke simplifies to 3 or 4 corners, a polygon; the closer fit wins.
    private static func closedShape(_ pts: [CGPoint], diag: Double, tol: Double) -> RecognizedShape? {
        var best: (shape: RecognizedShape, error: Double)?
        func consider(_ shape: RecognizedShape, _ error: Double) {
            if error <= fitTolerance * diag, error < best?.error ?? .infinity { best = (shape, error) }
        }
        if let e = ellipse(pts) { consider(e.shape, e.error) }
        let corners = simplifyClosed(pts, tol: tol)
        if (3...4).contains(corners.count) {
            consider(rectangle(corners) ?? .polygon(corners), meanDistance(pts, toPath: corners + [corners[0]]))
        }
        return best?.shape
    }

    /// Four corners within `rightAngleTolerance` of 90°: the rectangle through them. Rotation is the length-weighted
    /// mean side direction modulo 90° (the angle-times-four trick), snapped to the axes.
    private static func rectangle(_ c: [CGPoint]) -> RecognizedShape? {
        guard c.count == 4 else { return nil }
        for i in 0..<4 {
            let u = c[(i + 3) % 4] - c[i], w = c[(i + 1) % 4] - c[i]
            let cosine = dot(u, w) / max(norm(u) * norm(w), 1e-9)
            guard abs(acos(min(1, max(-1, cosine))) * 180 / .pi - 90) <= rightAngleTolerance else { return nil }
        }
        var s = 0.0, k = 0.0
        for i in 0..<4 {
            let e = c[(i + 1) % 4] - c[i], th = atan2(Double(e.y), Double(e.x))
            s += norm(e) * sin(4 * th); k += norm(e) * cos(4 * th)
        }
        var rot = atan2(s, k) / 4
        if abs(rot) <= axisSnapDegrees * .pi / 180 { rot = 0 }
        let mid = c.reduce(CGPoint.zero, +) * 0.25
        let local = c.map { rotate($0 - mid, by: -rot) }
        let (x0, x1) = (local.map(\.x).min()!, local.map(\.x).max()!), (y0, y1) = (local.map(\.y).min()!, local.map(\.y).max()!)
        let center = mid + rotate(CGPoint(x: (x0 + x1) / 2, y: (y0 + y1) / 2), by: rot)
        return .rectangle(center: center, size: CGSize(width: x1 - x0, height: y1 - y0), rotation: rot)
    }

    /// Axes from the covariance, radii from the extents along them. The error is measured before snapping.
    private static func ellipse(_ pts: [CGPoint]) -> (shape: RecognizedShape, error: Double)? {
        let n = Double(pts.count)
        let m = pts.reduce(CGPoint.zero, +) * (1 / n)
        var sxx = 0.0, syy = 0.0, sxy = 0.0
        for p in pts { let (dx, dy) = (Double(p.x - m.x), Double(p.y - m.y)); sxx += dx * dx; syy += dy * dy; sxy += dx * dy }
        let theta = 0.5 * atan2(2 * sxy, sxx - syy)
        let local = pts.map { rotate($0 - m, by: -theta) }
        let (x0, x1) = (local.map(\.x).min()!, local.map(\.x).max()!), (y0, y1) = (local.map(\.y).min()!, local.map(\.y).max()!)
        var a = Double(x1 - x0) / 2, b = Double(y1 - y0) / 2
        guard a > 1, b > 1, min(a, b) >= minEllipseAspect * max(a, b) else { return nil }
        let center = m + rotate(CGPoint(x: (x0 + x1) / 2, y: (y0 + y1) / 2), by: theta)
        var error = 0.0
        for p in pts {
            let q = rotate(p - center, by: -theta), r = norm(q)
            let (u, w) = (Double(q.x) / a, Double(q.y) / b)
            let rho = (u * u + w * w).squareRoot()
            error += rho > 1e-9 ? abs(rho - 1) * r / rho : min(a, b)
        }
        error /= n
        var rot = theta
        if min(a, b) >= circleRatio * max(a, b) {
            (a, b, rot) = ((a + b) / 2, (a + b) / 2, 0)
        } else {
            let quarter = (theta / (.pi / 2)).rounded()
            if abs(theta - quarter * .pi / 2) <= axisSnapDegrees * .pi / 180 {
                if Int(quarter) % 2 != 0 { swap(&a, &b) }
                rot = 0
            }
        }
        return (RecognizedShape.ellipse(center: center, radii: CGSize(width: a, height: b), rotation: rot), error)
    }

    // MARK: Geometry

    /// Ramer–Douglas–Peucker. Indices of the kept samples, first and last included.
    static func simplify(_ p: [CGPoint], tol: Double) -> [Int] {
        guard p.count > 2 else { return Array(p.indices) }
        var keep = [Bool](repeating: false, count: p.count)
        keep[0] = true; keep[p.count - 1] = true
        var stack = [(0, p.count - 1)]
        while let span = stack.popLast() {
            let (i, j) = span
            var far = -1, best = tol
            for k in i + 1..<j {
                let d = segmentDistance(p[k], p[i], p[j])
                if d > best { best = d; far = k }
            }
            if far >= 0 { keep[far] = true; stack.append((i, far)); stack.append((far, j)) }
        }
        return p.indices.filter { keep[$0] }
    }

    /// Corners of a closed stroke: split at the sample farthest from the start, simplify both halves, then drop the
    /// vertex closest to the line through its neighbours while it is within `tol` (the start usually sits mid-side).
    static func simplifyClosed(_ p: [CGPoint], tol: Double) -> [CGPoint] {
        guard p.count > 3, let far = p.indices.max(by: { distance(p[0], p[$0]) < distance(p[0], p[$1]) }), far > 0 else { return [] }
        let head = Array(p[...far]), tail = Array(p[far...])
        var v = simplify(head, tol: tol).map { head[$0] } + simplify(tail, tol: tol).dropFirst().map { tail[$0] }
        v.removeLast()   // the end, back near the start: the loop closes to v[0]
        while v.count > 2 {
            let d = v.indices.map { segmentDistance(v[$0], v[($0 + v.count - 1) % v.count], v[($0 + 1) % v.count]) }
            guard let i = d.indices.min(by: { d[$0] < d[$1] }), d[i] <= tol else { break }
            v.remove(at: i)
        }
        return v
    }

    /// `count` samples evenly spaced along the path, first and last included.
    static func resample(_ p: [CGPoint], count n: Int) -> [CGPoint] {
        let step = length(p) / Double(n - 1)
        guard step > 0 else { return p }
        var out = [p[0]], prev = p[0], carried = 0.0
        for next in p.dropFirst() {
            var d = distance(prev, next)
            while carried + d >= step, out.count < n - 1 {
                let t = (step - carried) / d
                let q = prev + (next - prev) * t
                out.append(q)
                prev = q; d = distance(prev, next); carried = 0
            }
            carried += d
            prev = next
        }
        out.append(p[p.count - 1])
        return out
    }

    /// Evenly spaced samples along each side, so corners stay exact. At most about `maxTracePoints` + vertex count.
    static func trace(_ v: [CGPoint]) -> [CGPoint] {
        guard v.count >= 2 else { return v }
        let spacing = max(traceSpacing, length(v) / Double(maxTracePoints))
        var out: [CGPoint] = []
        for (a, b) in zip(v, v.dropFirst()) {
            let n = max(1, Int((distance(a, b) / spacing).rounded(.up)))
            for k in 0..<n { out.append(a + (b - a) * (Double(k) / Double(n))) }
        }
        out.append(v[v.count - 1])
        return out
    }

    static func meanDistance(_ pts: [CGPoint], toPath v: [CGPoint]) -> Double {
        guard v.count >= 2, !pts.isEmpty else { return .infinity }
        let total = pts.reduce(0.0) { sum, p in sum + zip(v, v.dropFirst()).map { segmentDistance(p, $0, $1) }.min()! }
        return total / Double(pts.count)
    }

    static func segmentDistance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> Double {
        let ab = b - a, l2 = dot(ab, ab)
        guard l2 > 0 else { return distance(p, a) }
        let t = min(1, max(0, dot(p - a, ab) / l2))
        return distance(p, a + ab * t)
    }

    static func length(_ p: [CGPoint]) -> Double { zip(p, p.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) } }

    static func diagonal(_ p: [CGPoint]) -> Double {
        let xs = p.map(\.x), ys = p.map(\.y)
        return Double(hypot(xs.max()! - xs.min()!, ys.max()! - ys.min()!))
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> Double { norm(a - b) }
    private static func norm(_ a: CGPoint) -> Double { Double(hypot(a.x, a.y)) }
    private static func dot(_ a: CGPoint, _ b: CGPoint) -> Double { Double(a.x * b.x + a.y * b.y) }
    private static func cross(_ a: CGPoint, _ b: CGPoint) -> Double { Double(a.x * b.y - a.y * b.x) }
    private static func unit(_ a: CGPoint) -> CGPoint { let n = norm(a); return n > 0 ? a * (1 / n) : .zero }
    private static func rotate(_ p: CGPoint, by angle: Double) -> CGPoint {
        let (c, s) = (CGFloat(cos(angle)), CGFloat(sin(angle)))
        return CGPoint(x: p.x * c - p.y * s, y: p.x * s + p.y * c)
    }
}

private func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
private func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
private func * (a: CGPoint, s: Double) -> CGPoint { CGPoint(x: a.x * CGFloat(s), y: a.y * CGFloat(s)) }
