import CoreGraphics
import Foundation

/// Eraser, lasso and move/scale operations. Pure functions: they return ids or new
/// values and never mutate, so the caller can record them for undo and sync.
public enum PageEditing {
    // MARK: Stroke eraser

    /// Strokes touched by an eraser dragged along `eraserPoints`.
    static func strokeIDs(hitBy eraserPoints: [CGPoint], radius: CGFloat, in elements: [CanvasElement]) -> [UUID] {
        let eraser = segments(eraserPoints.filter { $0.x.isFinite && $0.y.isFinite })
        let eraserBox = eraser.reduce(CGRect.null) { $0.union($1.box) }.insetBy(dx: -radius, dy: -radius)
        return elements.filter { element in
            guard case .stroke(let stroke) = element, stroke.bounds.intersects(eraserBox) else { return false }
            return reaches(stroke, from: segments(eraser, near: stroke, radius: radius), radius: radius)
        }.map(\.id)
    }

    /// Whether the drawn centreline of `stroke` comes within `radius + width/2` of the eraser. The smoothed curve is
    /// tested, because on sparse input it cuts corners far from the raw points.
    static func reaches(_ stroke: Stroke, from eraser: [Segment], radius: CGFloat) -> Bool {
        guard !eraser.isEmpty else { return false }
        let reach = radius + CGFloat(stroke.width) / 2
        let curve = segments(StrokeGeometry.smoothedSamples(stroke.points[...], tool: stroke.tool, width: stroke.width,
                                                            fromStart: true, penStyle: stroke.penStyle).map(\.p))
        return eraser.contains { e in
            let area = e.box.insetBy(dx: -reach, dy: -reach)
            return curve.contains { s in
                max(s.a.x, s.b.x) >= area.minX && min(s.a.x, s.b.x) <= area.maxX
                    && max(s.a.y, s.b.y) >= area.minY && min(s.a.y, s.b.y) <= area.maxY && distance(s, e) <= reach
            }
        }
    }

    // MARK: Lasso

    /// A non-horizontal polygon edge, precomputed for ray casting without divisions.
    private struct PolyEdge {
        let minY: CGFloat
        let maxY: CGFloat
        let xAtMinY: CGFloat
        let slope: CGFloat   // (xAtMaxY - xAtMinY) / (maxY - minY)
    }

    /// Even-odd ray casting against a polygon whose edges are sorted into horizontal bands, so a test looks at the few
    /// edges near its height instead of all of a freehand lasso's 200 or more.
    private struct LassoArea {
        let bounds: CGRect
        private let minX, maxX, minY, maxY, bandsPerPoint: CGFloat
        private var bands = [[PolyEdge]](repeating: [], count: 32)

        /// `polygon` must have some height.
        init(_ polygon: [CGPoint]) {
            bounds = polygon.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
            (minX, maxX, minY, maxY) = (bounds.minX, bounds.maxX, bounds.minY, bounds.maxY)
            bandsPerPoint = CGFloat(bands.count) / (maxY - minY)
            for (p, q) in zip(polygon, polygon.dropFirst() + polygon.prefix(1)) where p.y != q.y {
                let (a, b) = p.y < q.y ? (p, q) : (q, p)
                let edge = PolyEdge(minY: a.y, maxY: b.y, xAtMinY: a.x, slope: (b.x - a.x) / (b.y - a.y))
                for i in band(a.y)...band(b.y) { bands[i].append(edge) }
            }
        }

        private func band(_ y: CGFloat) -> Int {
            min(bands.count - 1, max(0, Int((y - minY) * bandsPerPoint)))
        }

        func contains(_ x: CGFloat, _ y: CGFloat) -> Bool {
            guard x >= minX, x <= maxX, y >= minY, y <= maxY else { return false }
            var inside = false
            for e in bands[band(y)] where y >= e.minY && y < e.maxY && x < e.xAtMinY + (y - e.minY) * e.slope { inside.toggle() }
            return inside
        }
    }

    /// Elements inside a closed lasso. A stroke is selected when at least a fifth of its
    /// points are inside, so circling part of a long line picks it up but a graze does not;
    /// text and images when their centre is inside.
    public static func elementIDs(insideLasso polygon: [CGPoint], in elements: [CanvasElement]) -> [UUID] {
        let polygon = polygon.filter { $0.x.isFinite && $0.y.isFinite }
        guard polygon.count >= 3 else { return [] }
        guard Set(polygon.map(\.y)).count > 1 else { return [] }   // a flat line surrounds nothing
        let area = LassoArea(polygon)
        return elements.filter { element in
            let bounds = element.bounds
            guard case .stroke(let stroke) = element else { return area.contains(bounds.midX, bounds.midY) }
            return bounds.intersects(area.bounds) && hasFifthOfPoints(of: stroke, in: area)
        }.map(\.id)
    }

    private static func hasFifthOfPoints(of stroke: Stroke, in area: LassoArea) -> Bool {
        var remaining = stroke.points.count(where: { $0.x.isFinite && $0.y.isFinite })
        guard remaining > 0 else { return false }
        var missing = (remaining + 4) / 5
        for p in stroke.points where p.x.isFinite && p.y.isFinite {
            if area.contains(CGFloat(p.x), CGFloat(p.y)) { missing -= 1 }
            remaining -= 1
            if missing == 0 { return true }
            if missing > remaining { return false }
        }
        return false
    }

    /// The same rule for a dragged rectangle.
    public static func elementIDs(inSelectionRect rect: CGRect, in elements: [CanvasElement]) -> [UUID] {
        guard !rect.isNull, !rect.isEmpty else { return [] }
        return elementIDs(insideLasso: [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                                        CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)], in: elements)
    }

    // MARK: Move / scale

    /// Moves elements; ids are kept so undo and sync see an edit, not a delete + insert.
    public static func translate(_ elements: [CanvasElement], dx: CGFloat, dy: CGFloat) -> [CanvasElement] {
        elements.map { transform($0, CGAffineTransform(translationX: dx, y: dy), sizeScale: 1) }
    }

    /// Scales elements around `anchor`. Ink width and font size scale too.
    /// A zero or non-finite factor (or anchor) would collapse or corrupt the data, so it returns `elements` unchanged.
    public static func scale(_ elements: [CanvasElement], by factor: CGFloat, around anchor: CGPoint, scaleInkWidth: Bool = true) -> [CanvasElement] {
        guard factor.isFinite, factor != 0, anchor.x.isFinite, anchor.y.isFinite else { return elements }
        let t = scaling(by: factor, around: anchor)
        return elements.map {
            let scaled = transform($0, t, sizeScale: abs(factor))
            if !scaleInkWidth, case .stroke(var stroke) = scaled, case .stroke(let original) = $0 {
                stroke.width = original.width
                return .stroke(stroke)
            }
            return scaled
        }
    }

    /// The transform `scale` applies.
    public static func scaling(by factor: CGFloat, around anchor: CGPoint) -> CGAffineTransform {
        CGAffineTransform(translationX: anchor.x, y: anchor.y).scaledBy(x: factor, y: factor).translatedBy(x: -anchor.x, y: -anchor.y)
    }

    /// Links that go with a lasso move or resize (ADR-019): the ones a selection carries get `t`, keeping their id.
    /// Returns every link.
    public static func links(_ links: [PageLink], inside bounds: CGRect, applying t: CGAffineTransform) -> [PageLink] {
        links.map { link in
            guard isCarried(link, by: bounds) else { return link }
            var link = link
            link.rect = link.rect.applying(t).standardized
            return link
        }
    }

    /// Whether a selection with these bounds takes the link along: its anchor's centre is inside `bounds` padded 5 pt
    /// (a link made from a selection is its bounds padded 5 pt).
    static func isCarried(_ link: PageLink, by bounds: CGRect) -> Bool {
        !bounds.isNull && !bounds.isInfinite
            && bounds.insetBy(dx: -5, dy: -5).contains(CGPoint(x: link.rect.midX, y: link.rect.midY))
    }

    /// The uniform scale of a corner-handle drag (V3.5 N3): how far the dragged corner is from the fixed
    /// opposite corner, over its starting distance. Clamped to 0.1…10 so a flick across the anchor can't
    /// flip or explode the ink; a corner that starts on the anchor (an empty selection) scales not at all.
    public static func handleScale(corner start: CGPoint, draggedTo current: CGPoint, anchor: CGPoint) -> CGFloat {
        let from = hypot(start.x - anchor.x, start.y - anchor.y)
        guard from.isFinite, from > 0.5 else { return 1 }
        let to = hypot(current.x - anchor.x, current.y - anchor.y)
        guard to.isFinite else { return 1 }
        return min(max(to / from, 0.1), 10)
    }

    private static func transform(_ element: CanvasElement, _ t: CGAffineTransform, sizeScale: CGFloat) -> CanvasElement {
        switch element {
        case .stroke(var s):
            s.points = s.points.map { p in
                var q = p
                let m = CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)).applying(t)
                q.x = Float(m.x); q.y = Float(m.y)
                return q
            }
            s.width *= Float(sizeScale)
            return .stroke(s)
        case .text(var tx):
            tx.frame = tx.frame.applying(t)
            tx.fontSize *= sizeScale
            for i in tx.runs.indices { tx.runs[i].fontSize? *= sizeScale }
            return .text(tx)
        case .image(var im):
            im.frame = im.frame.applying(t)
            return .image(im)
        }
    }

    // MARK: Geometry helpers

    struct Segment {
        var a, b: CGPoint
        var box: CGRect { CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)) }
    }

    /// The segments whose ink-wide surroundings touch `stroke`'s bounds: only these can reach it.
    static func segments(_ eraser: [Segment], near stroke: Stroke, radius: CGFloat) -> [Segment] {
        eraser.filter { isNear($0.box, stroke, radius: radius) }
    }

    static func isNear(_ box: CGRect, _ stroke: Stroke, radius: CGFloat) -> Bool {
        let reach = radius + CGFloat(stroke.width) / 2
        return box.insetBy(dx: -reach, dy: -reach).intersects(stroke.bounds)
    }

    /// Consecutive pairs; a single point becomes a zero-length segment.
    static func segments(_ pts: [CGPoint]) -> [Segment] {
        guard let first = pts.first else { return [] }
        guard pts.count > 1 else { return [Segment(a: first, b: first)] }
        return zip(pts, pts.dropFirst()).map { Segment(a: $0, b: $1) }
    }

    static func cgPoint(_ p: StrokePoint) -> CGPoint? {
        p.x.isFinite && p.y.isFinite ? CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)) : nil
    }

    @inline(__always)
    static func distanceSq(_ p: CGPoint, _ s: Segment) -> CGFloat {
        let dx = s.b.x - s.a.x, dy = s.b.y - s.a.y
        let len2 = dx * dx + dy * dy
        let t = len2 > 0 ? min(max(((p.x - s.a.x) * dx + (p.y - s.a.y) * dy) / len2, 0), 1) : 0
        let ex = p.x - (s.a.x + t * dx), ey = p.y - (s.a.y + t * dy)
        return ex * ex + ey * ey
    }

    static func distance(_ p: CGPoint, _ s: Segment) -> CGFloat {
        distanceSq(p, s).squareRoot()
    }

    static func distance(_ s: Segment, _ e: Segment) -> CGFloat {
        @inline(__always) func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat { (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x) }
        let d1 = cross(e.a, e.b, s.a), d2 = cross(e.a, e.b, s.b), d3 = cross(s.a, s.b, e.a), d4 = cross(s.a, s.b, e.b)
        if ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0)) { return 0 }
        return min(distanceSq(s.a, e), distanceSq(s.b, e), distanceSq(e.a, s), distanceSq(e.b, s)).squareRoot()
    }

    static func lerp(_ a: StrokePoint, _ b: StrokePoint, _ t: Float) -> StrokePoint {
        func m(_ x: Float, _ y: Float) -> Float { x + (y - x) * t }
        return StrokePoint(x: m(a.x, b.x), y: m(a.y, b.y), pressure: m(a.pressure, b.pressure),
                           altitude: m(a.altitude, b.altitude), azimuth: m(a.azimuth, b.azimuth),
                           timeOffset: m(a.timeOffset, b.timeOffset))
    }
}
