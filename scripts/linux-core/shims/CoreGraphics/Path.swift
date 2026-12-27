import Foundation

public enum CGPathElementType: Int32, Sendable { case moveToPoint, addLineToPoint, addQuadCurveToPoint, addCurveToPoint, closeSubpath }
public struct CGPathElement {
    public var type: CGPathElementType
    public var points: UnsafeMutablePointer<CGPoint>
}
public enum CGLineCap: Int32, Sendable { case butt, round, square }
public enum CGLineJoin: Int32, Sendable { case miter, round, bevel }
public enum CGPathFillRule: Int, Sendable { case winding, evenOdd }

/// Real path geometry: elements, bounding boxes and hit tests. Arcs and ellipses become cubic curves of at most
/// 90 degrees, as in CoreGraphics, but the split points (so the exact element list of an arc) may differ from Apple's.
public class CGPath: Hashable, @unchecked Sendable {
    enum Element: Hashable {
        case move(CGPoint), line(CGPoint), quad(CGPoint, CGPoint), cubic(CGPoint, CGPoint, CGPoint), close
        static func == (l: Element, r: Element) -> Bool {
            switch (l, r) {
            case let (.move(a), .move(b)), let (.line(a), .line(b)): a == b
            case let (.quad(a, b), .quad(c, d)): a == c && b == d
            case let (.cubic(a, b, c), .cubic(d, e, f)): a == d && b == e && c == f
            case (.close, .close): true
            default: false
            }
        }
        func hash(into h: inout Hasher) { for p in points { h.combine(p.x); h.combine(p.y) } }
        var points: [CGPoint] {
            switch self {
            case .move(let p), .line(let p): [p]
            case .quad(let c, let p): [c, p]
            case .cubic(let a, let b, let p): [a, b, p]
            case .close: []
            }
        }
        func applying(_ t: CGAffineTransform) -> Element {
            switch self {
            case .move(let p): .move(p.applying(t))
            case .line(let p): .line(p.applying(t))
            case .quad(let c, let p): .quad(c.applying(t), p.applying(t))
            case .cubic(let a, let b, let p): .cubic(a.applying(t), b.applying(t), p.applying(t))
            case .close: .close
            }
        }
    }

    var elements: [Element] = []
    var start = CGPoint.zero
    var current = CGPoint.zero

    init(elements: [Element]) { self.elements = elements }
    public convenience init(rect: CGRect, transform: UnsafePointer<CGAffineTransform>?) {
        let p = CGMutablePath()
        p.addRect(rect, transform: transform?.pointee ?? .identity)
        self.init(elements: p.elements)
        start = p.start; current = p.current
    }
    public convenience init(ellipseIn rect: CGRect, transform: UnsafePointer<CGAffineTransform>?) {
        let p = CGMutablePath()
        p.addEllipse(in: rect, transform: transform?.pointee ?? .identity)
        self.init(elements: p.elements)
        start = p.start; current = p.current
    }

    public static func == (l: CGPath, r: CGPath) -> Bool { l === r || l.elements == r.elements }
    public func hash(into h: inout Hasher) { h.combine(elements) }

    public var isEmpty: Bool { elements.isEmpty }
    public var currentPoint: CGPoint { current }

    public func applyWithBlock(_ block: (UnsafePointer<CGPathElement>) -> Void) {
        for e in elements {
            let type: CGPathElementType = switch e {
            case .move: .moveToPoint
            case .line: .addLineToPoint
            case .quad: .addQuadCurveToPoint
            case .cubic: .addCurveToPoint
            case .close: .closeSubpath
            }
            var points = e.points
            points.withUnsafeMutableBufferPointer { buffer in
                // A close has no points; hand out a valid (unused) address like CoreGraphics does.
                var spare = CGPoint.zero
                withUnsafeMutablePointer(to: &spare) { sparePointer in
                    var element = CGPathElement(type: type, points: buffer.baseAddress ?? sparePointer)
                    withUnsafePointer(to: &element) { block($0) }
                }
            }
        }
    }

    /// Box of every point, control points included.
    public var boundingBox: CGRect { Self.box(elements.flatMap(\.points)) }

    /// The tight box: curves count by their extremes, not their control points.
    public var boundingBoxOfPath: CGRect {
        var points: [CGPoint] = [], at = CGPoint.zero, first = CGPoint.zero
        for e in elements {
            switch e {
            case .move(let p): points.append(p); at = p; first = p
            case .line(let p): points.append(p); at = p
            case .quad(let c, let p):
                points.append(p)
                for (p0, p1, p2) in [(at.x, c.x, p.x), (at.y, c.y, p.y)] {
                    let den = p0 - 2 * p1 + p2
                    guard den != 0 else { continue }
                    let t = (p0 - p1) / den
                    if t > 0, t < 1 { points.append(Self.quad(at, c, p, t)) }
                }
                at = p
            case .cubic(let c1, let c2, let p):
                points.append(p)
                for (p0, p1, p2, p3) in [(at.x, c1.x, c2.x, p.x), (at.y, c1.y, c2.y, p.y)] {
                    // B'(t) = 0
                    let a = -p0 + 3 * p1 - 3 * p2 + p3, b = 2 * (p0 - 2 * p1 + p2), c = p1 - p0
                    var roots: [CGFloat] = []
                    if abs(a) < 1e-12 {
                        if b != 0 { roots = [-c / b] }
                    } else {
                        let disc = b * b - 4 * a * c
                        if disc >= 0 { let s = disc.squareRoot(); roots = [(-b + s) / (2 * a), (-b - s) / (2 * a)] }
                    }
                    for t in roots where t > 0 && t < 1 { points.append(Self.cubic(at, c1, c2, p, t)) }
                }
                at = p
            case .close: at = first
            }
        }
        return Self.box(points)
    }

    public func contains(_ point: CGPoint, using rule: CGPathFillRule = .winding, transform: CGAffineTransform = .identity) -> Bool {
        let p = point.applying(transform)
        var winding = 0, crossings = 0
        for sub in flattened() {
            guard var a = sub.last else { continue }   // open subpaths are closed for filling
            for b in sub {
                if (a.y <= p.y) != (b.y <= p.y) {
                    let x = a.x + (p.y - a.y) / (b.y - a.y) * (b.x - a.x)
                    if x > p.x { crossings += 1; winding += b.y > a.y ? 1 : -1 }
                }
                a = b
            }
        }
        return rule == .winding ? winding != 0 : crossings % 2 == 1
    }

    public func copy() -> CGPath? { let c = CGPath(elements: elements); c.start = start; c.current = current; return c }
    public func mutableCopy() -> CGMutablePath? { let c = CGMutablePath(); c.elements = elements; c.start = start; c.current = current; return c }
    public func copy(using transform: UnsafePointer<CGAffineTransform>?) -> CGPath? {
        let c = CGMutablePath()
        c.addPath(self, transform: transform?.pointee ?? .identity)
        return c
    }

    public func copy(dashingWithPhase phase: CGFloat, lengths: [CGFloat], transform: CGAffineTransform = .identity) -> CGPath {
        appleOnly("copy(dashingWithPhase:)")
    }

    /// The outline of a stroked line, as one box per segment plus a wedge on the outside of each turn, all wound the
    /// same way. It covers the same area as CoreGraphics' outline but is split into more subpaths.
    /// Only butt caps and round joins (what the highlighter uses).
    public func copy(strokingWithWidth width: CGFloat, lineCap: CGLineCap, lineJoin: CGLineJoin, miterLimit: CGFloat,
                     transform: CGAffineTransform = .identity) -> CGPath {
        guard lineCap == .butt, lineJoin == .round else { appleOnly("copy(strokingWithWidth:) with this cap or join") }
        for e in elements { if case .close = e { appleOnly("copy(strokingWithWidth:) of a closed path") } }
        let out = CGMutablePath(), r = width / 2
        for sub in flattened() {
            var previous: CGPoint?   // unit direction of the segment before
            for (a, b) in zip(sub, sub.dropFirst()) {
                let dx = b.x - a.x, dy = b.y - a.y, length = CGFloat(hypot(Double(dx), Double(dy)))
                guard length > 0 else { continue }
                let d = CGPoint(x: dx / length, y: dy / length), n = CGPoint(x: -d.y * r, y: d.x * r)
                out.move(to: CGPoint(x: a.x - n.x, y: a.y - n.y), transform: transform)
                out.addLine(to: CGPoint(x: b.x - n.x, y: b.y - n.y), transform: transform)
                out.addLine(to: CGPoint(x: b.x + n.x, y: b.y + n.y), transform: transform)
                out.addLine(to: CGPoint(x: a.x + n.x, y: a.y + n.y), transform: transform)
                out.closeSubpath()
                if let p = previous {
                    let turn = atan2(Double(p.x * d.y - p.y * d.x), Double(p.x * d.x + p.y * d.y))
                    if turn != 0 {
                        // Outside of the turn: right of the line for a positive turn, left for a negative one.
                        let from = turn > 0 ? CGPoint(x: p.y, y: -p.x) : CGPoint(x: -d.y, y: d.x)
                        out.move(to: a, transform: transform)
                        out.addRelativeArc(center: a, radius: r, startAngle: CGFloat(atan2(Double(from.y), Double(from.x))),
                                           delta: CGFloat(abs(turn)), transform: transform)
                        out.closeSubpath()
                    }
                }
                previous = d
            }
        }
        return out
    }

    /// Straight pieces only: 64 for every curve, whatever the threshold.
    public func flattened(threshold: CGFloat) -> CGPath {
        let out = CGMutablePath()
        for sub in flattened() { out.addLines(between: sub) }
        return out
    }

    private func flattened() -> [[CGPoint]] {
        var out: [[CGPoint]] = [], sub: [CGPoint] = [], first = CGPoint.zero
        func end() { if sub.count > 1 { out.append(sub) }; sub = [] }
        for e in elements {
            if sub.isEmpty { sub = [first] }
            switch e {
            case .move(let p): end(); sub = [p]; first = p
            case .line(let p): sub.append(p)
            case .quad(let c, let p): let a = sub.last!; for i in 1...64 { sub.append(Self.quad(a, c, p, CGFloat(i) / 64)) }
            case .cubic(let c1, let c2, let p): let a = sub.last!; for i in 1...64 { sub.append(Self.cubic(a, c1, c2, p, CGFloat(i) / 64)) }
            case .close: end()
            }
        }
        end()
        return out
    }

    private static func quad(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        let u = 1 - t
        return CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x, y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
    }
    private static func cubic(_ a: CGPoint, _ c1: CGPoint, _ c2: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        let u = 1 - t, w0 = u * u * u, w1 = 3 * u * u * t, w2 = 3 * u * t * t, w3 = t * t * t
        return CGPoint(x: w0 * a.x + w1 * c1.x + w2 * c2.x + w3 * b.x, y: w0 * a.y + w1 * c1.y + w2 * c2.y + w3 * b.y)
    }
    private static func box(_ p: [CGPoint]) -> CGRect {
        guard var x0 = p.first?.x, var y0 = p.first?.y else { return .null }
        var x1 = x0, y1 = y0
        for q in p { x0 = min(x0, q.x); x1 = max(x1, q.x); y0 = min(y0, q.y); y1 = max(y1, q.y) }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}

public final class CGMutablePath: CGPath, @unchecked Sendable {
    public init() { super.init(elements: []) }

    private func add(_ e: Element, _ t: CGAffineTransform) {
        let e = t.isIdentity ? e : e.applying(t)
        switch e {
        case .move(let p): start = p; current = p
        case .line(let p), .quad(_, let p), .cubic(_, _, let p):
            precondition(!elements.isEmpty, "CGPath: no current point")
            current = p
        case .close:
            guard !elements.isEmpty else { return }
            current = start
        }
        elements.append(e)
    }

    public func move(to p: CGPoint, transform: CGAffineTransform = .identity) { add(.move(p), transform) }
    public func addLine(to p: CGPoint, transform: CGAffineTransform = .identity) { add(.line(p), transform) }
    public func addQuadCurve(to p: CGPoint, control: CGPoint, transform: CGAffineTransform = .identity) { add(.quad(control, p), transform) }
    public func addCurve(to p: CGPoint, control1: CGPoint, control2: CGPoint, transform: CGAffineTransform = .identity) { add(.cubic(control1, control2, p), transform) }
    public func closeSubpath() { add(.close, .identity) }
    public func addLines(between points: [CGPoint], transform: CGAffineTransform = .identity) {
        guard let first = points.first else { return }
        move(to: first, transform: transform)
        for p in points.dropFirst() { addLine(to: p, transform: transform) }
    }
    public func addRect(_ r: CGRect, transform: CGAffineTransform = .identity) {
        guard !r.isNull else { return }
        move(to: r.origin, transform: transform)
        addLine(to: CGPoint(x: r.origin.x + r.size.width, y: r.origin.y), transform: transform)
        addLine(to: CGPoint(x: r.origin.x + r.size.width, y: r.origin.y + r.size.height), transform: transform)
        addLine(to: CGPoint(x: r.origin.x, y: r.origin.y + r.size.height), transform: transform)
        closeSubpath()
    }
    public func addEllipse(in r: CGRect, transform: CGAffineTransform = .identity) {
        guard !r.isNull else { return }
        let unit = CGAffineTransform(r.width / 2, 0, 0, r.height / 2, r.midX, r.midY).concatenating(transform)
        move(to: CGPoint(x: 1, y: 0), transform: unit)
        curves(center: .zero, radius: 1, start: 0, delta: 2 * .pi, unit)
        closeSubpath()
    }
    public func addRelativeArc(center: CGPoint, radius: CGFloat, startAngle: CGFloat, delta: CGFloat, transform: CGAffineTransform = .identity) {
        let first = CGPoint(x: center.x + radius * CGFloat(cos(Double(startAngle))), y: center.y + radius * CGFloat(sin(Double(startAngle))))
        if elements.isEmpty { move(to: first, transform: transform) } else { addLine(to: first, transform: transform) }
        curves(center: center, radius: radius, start: startAngle, delta: delta, transform)
    }
    public func addArc(center: CGPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat, clockwise: Bool, transform: CGAffineTransform = .identity) {
        var delta = endAngle - startAngle
        let turn = 2 * CGFloat.pi
        if clockwise { if delta > 0 { delta = delta.truncatingRemainder(dividingBy: turn) - turn } else if delta < -turn { delta = -turn } }
        else { if delta < 0 { delta = delta.truncatingRemainder(dividingBy: turn) + turn } else if delta > turn { delta = turn } }
        addRelativeArc(center: center, radius: radius, startAngle: startAngle, delta: delta, transform: transform)
    }
    public func addPath(_ p: CGPath, transform: CGAffineTransform = .identity) { for e in p.elements { add(e, transform) } }

    private func curves(center: CGPoint, radius: CGFloat, start: CGFloat, delta: CGFloat, _ t: CGAffineTransform) {
        let n = max(1, Int((abs(Double(delta)) / (.pi / 2) - 1e-9).rounded(.up)))
        guard delta != 0 else { return }
        let step = Double(delta) / Double(n), k = 4.0 / 3 * tan(step / 4)
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: center.x + radius * CGFloat(x), y: center.y + radius * CGFloat(y)) }
        for i in 0..<n {
            let a0 = Double(start) + step * Double(i), a1 = a0 + step
            addCurve(to: at(cos(a1), sin(a1)), control1: at(cos(a0) - k * sin(a0), sin(a0) + k * cos(a0)),
                     control2: at(cos(a1) + k * sin(a1), sin(a1) - k * cos(a1)), transform: t)
        }
    }
}
