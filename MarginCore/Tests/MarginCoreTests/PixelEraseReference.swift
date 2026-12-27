import CoreGraphics
@testable import MarginCore

extension PageEditing {
    /// The pixel eraser as one pass over a finished drag: the reference `EraserSession` is compared with.
    ///
    /// Removes the part of `stroke` under the eraser. Returns `[stroke]` unchanged if
    /// nothing is covered, `[]` if everything is, otherwise the surviving pieces as new
    /// strokes (new ids, same tool/colour/width). Pieces with fewer than 2 points are dropped.
    /// A point is covered when the eraser reaches its ink edge (`radius + ink radius`).
    /// Strokes with 3+ points are cut along the drawn (smoothed) curve, so a sparse corner
    /// that is drawn rounded erases where it is seen (ADR-022); their pieces store points on that curve.
    static func pixelErase(stroke: Stroke, eraserPoints: [CGPoint], radius: CGFloat) -> [Stroke] {
        let eraser = segments(eraserPoints.filter { $0.x.isFinite && $0.y.isFinite })
        guard !eraser.isEmpty else { return [stroke] }
        let eraserBox = eraser.reduce(CGRect.null) { $0.union($1.box) }.insetBy(dx: -radius, dy: -radius)
        guard stroke.bounds.intersects(eraserBox) else { return [stroke] }

        let reach = radius + CGFloat(stroke.width) / 2
        func covered(_ c: CGPoint, _ p: StrokePoint) -> Bool {
            let r = radius + StrokeGeometry.radius(tool: stroke.tool, width: stroke.width, pressure: p.pressure, penStyle: stroke.penStyle)
            return eraser.contains { distance(c, $0) <= r }
        }

        // Long segments can pass under the eraser with both ends outside it,
        // so split segments the eraser touches into short steps first.
        let base = stroke.points.count >= 3 ? StrokeGeometry.smoothedPoints(stroke.points) : stroke.points
        let step = max(radius / 2, 0.5)
        var points: [(p: StrokePoint, added: Bool)] = []
        points.reserveCapacity(base.count)
        for (i, p) in base.enumerated() {
            if i > 0, let a = cgPoint(base[i - 1]), let b = cgPoint(p) {
                let seg = Segment(a: a, b: b)
                let len = hypot(b.x - a.x, b.y - a.y)
                if len > step, eraser.contains(where: { distance(seg, $0) <= reach }) {
                    let n = min(Int(len / step), 10_000)
                    for k in 1..<max(n, 1) { points.append((lerp(base[i - 1], p, Float(k) / Float(n)), true)) }
                }
            }
            points.append((p, false))
        }

        var pieces: [[(p: StrokePoint, added: Bool)]] = [[]]
        var anyCovered = false
        for q in points {
            guard let c = cgPoint(q.p) else { continue } // non-finite samples are dropped, not split on
            if covered(c, q.p) {
                anyCovered = true
                if !pieces[pieces.count - 1].isEmpty { pieces.append([]) }
            } else {
                pieces[pieces.count - 1].append(q)
            }
        }
        guard anyCovered else { return [stroke] }
        // A surviving dot is never split, so it never reaches here; fragments need 2+ points.
        // Added points sit on straight segments of `base`, so only the ones at a cut change the shape.
        return pieces.filter { $0.count >= 2 }.map { piece in
            let kept = piece.indices.filter { !piece[$0].added || $0 == 0 || $0 == piece.count - 1 }.map { piece[$0].p }
            return Stroke(tool: stroke.tool, color: stroke.color, width: stroke.width, points: kept, penStyle: stroke.penStyle,
                          startedAt: stroke.startedAt)   // pieces keep their original timeOffsets
        }
    }
}
