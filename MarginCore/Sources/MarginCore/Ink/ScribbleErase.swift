import CoreGraphics
import Foundation

/// Scribble to erase (THE-102): a quick, tight back and forth over ink deletes that ink. Deleting by mistake is worse
/// than not deleting, so every condition must hold; anything else stays a stroke. The numbers are tried on synthetic
/// strokes only, so it is off by default: tune them here with real Pencil recordings first.
public enum ScribbleErase {
    /// More than the maximum is shading, and would take long to compare with a full page.
    private static let sweepCount = 5...100
    /// Side to side, in points. Going over a line again and again to make it bold stays closer together.
    private static let minSpread: CGFloat = 8
    /// Seconds per sweep: a slow scribble takes about a third of a second. Careful shading is slower.
    private static let maxSweepTime: CGFloat = 0.36
    /// A sweep's path against its straight length. Half a circle is 1.57 and the loops of
    /// "eee" about 1.3, so circling a word or writing over it is no scribble.
    private static let maxCurve: CGFloat = 1.2
    /// Distance between sweeps against their length.
    private static let maxPitch: CGFloat = 0.55
    /// How much of a stroke must be crossed.
    private static let minCovered: CGFloat = 0.7
    /// How much of all the crossed ink must lie well inside the scribble. Shading a drawn box or bubble crosses its outline
    /// too, a few points over it, but only at the scribble's edge. Lower erases more words that were scribbled out with
    /// little room around them, and more outlines: at 0.5, 9 % of large ovals shaded at a slant went; at 0.75, 0.1 %;
    /// at 0.6 the first of the shapes in the tests goes.
    /// Each stroke that spans most of the scribble must also pass alone: a shaded box may have a label in it.
    private static let minInside: CGFloat = 0.7
    /// Enough instead for writing, because the edge is 5 pt on every side, which is most of a small word: every stroke has
    /// this much of its crossed ink inside, and three strokes or more lie side by side over this part of a sweep.
    /// `looksWritten` keeps drawings out: a line with ticks on it, a table, a box with a label.
    private static let writing: (strokes: Int, inside: CGFloat, width: CGFloat) = (3, 0.45, 0.5)
    /// Once a scribble erases something, a stroke that lies all within it goes too when this much of it is crossed well
    /// inside: half a word left behind is no use to anyone.
    private static let restInside: CGFloat = 0.15
    /// The edge, in points and as a part of a sweep.
    private static let edge: (points: CGFloat, part: CGFloat) = (5, 0.1)
    /// How far along the scribble, in width or height, the deleted ink must reach: shading around a small label isn't it.
    private static let minExtent: CGFloat = 0.5

    /// The pen and pencil strokes `points` scribbles out; empty when it is ordinary ink.
    public static func strokeIDs(under points: [StrokePoint], in elements: [CanvasElement]) -> [UUID] {
        guard let scribble = Zigzag(points), let last = points.last, let first = points.first,
              CGFloat(last.timeOffset - first.timeOffset) <= maxSweepTime * CGFloat(scribble.sweeps.count) else { return [] }
        var ids: [UUID] = [], rest: [UUID] = [], erased = CGRect.null, crossed: CGFloat = 0, inside: CGFloat = 0
        var isWriting = true, passes = true, crossedInk: [Stroke] = []
        for case .stroke(let stroke) in elements where !stroke.isHighlighter && stroke.bounds.intersects(scribble.box) {
            let cover = scribble.coverage(of: stroke)
            guard cover.crossed >= minCovered * cover.checked else {
                if cover.inside >= restInside * cover.checked, scribble.box.contains(stroke.bounds) { rest.append(stroke.id) }
                continue
            }
            // Hatching across hatching.
            if Zigzag(stroke.points) != nil { return [] }
            // A wave on its axis, a resistor on its wire, letters through a line. In a word it can be an "l".
            if scribble.runsAlong(stroke) { passes = false }
            ids.append(stroke.id)
            crossedInk.append(stroke)
            let spans = stroke.bounds.width >= 0.8 * scribble.box.width || stroke.bounds.height >= 0.8 * scribble.box.height
            if spans, cover.inside < minInside * cover.crossed { passes = false }
            if cover.inside < writing.inside * cover.crossed { isWriting = false }
            crossed += cover.crossed
            inside += cover.inside
            erased = erased.union(stroke.bounds)
        }
        let reached = erased.intersection(scribble.box)
        passes = passes && inside >= minInside * crossed
        if !passes, isWriting { passes = looksWritten(crossedInk, under: scribble) }
        guard !ids.isEmpty, passes, reached.width >= minExtent * scribble.box.width || reached.height >= minExtent * scribble.box.height else { return [] }
        return ids + rest
    }

    /// Letters beside each other: none around another, no straight line along the sweeps, as a table and a box have, and
    /// enough of them clear of every line that runs through the scribble. An axis has its ticks across it, an "l" doesn't.
    private static func looksWritten(_ ink: [Stroke], under scribble: Zigzag) -> Bool {
        let boxes = ink.map(\.bounds)
        guard !boxes.contains(where: { outline in boxes.contains { outline.insetBy(dx: 2, dy: 2).contains($0) } }) else { return false }
        let long = writing.width * scribble.sweepLength
        var lines: [ClosedRange<CGFloat>] = [], letters: [ClosedRange<CGFloat>] = []
        for stroke in ink {
            guard let reach = scribble.reachAlongSweeps(stroke) else { continue }
            if scribble.runsAlong(stroke) { lines.append(reach.range); continue }
            if reach.isStraight, reach.range.upperBound - reach.range.lowerBound >= long { return false }
            letters.append(reach.range)
        }
        letters.removeAll { letter in
            lines.contains { let middle = ($0.lowerBound + $0.upperBound) / 2; return letter.lowerBound + 1 < middle && middle < letter.upperBound - 1 }
        }
        guard letters.count >= writing.strokes, let low = letters.map(\.lowerBound).min(), let high = letters.map(\.upperBound).max() else { return false }
        return high - low >= long
    }

    /// A line that runs back and forth in nearly straight, close sweeps.
    private struct Zigzag {
        /// From one turning point to the next.
        private(set) var sweeps: [(a: CGPoint, b: CGPoint)] = []
        private(set) var box = CGRect.null
        /// The direction the sweeps move on in, where along it they begin, and how far they get.
        private var onward = CGPoint.zero
        private var start: CGFloat = 0
        private var spread: CGFloat = 0
        /// Half the gap between neighbouring sweeps on the same side: ink nearer than this to a sweep is crossed out.
        private var reach: CGFloat = 0
        /// The usual length of a sweep.
        private(set) var sweepLength: CGFloat = 0

        init?(_ samples: [StrokePoint]) {
            let points = samples.filter { $0.x.isFinite && $0.y.isFinite }.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }
            guard points.count >= sweepCount.lowerBound else { return nil }
            // The direction most of the line runs in, up and down counted alike (hence the doubled angle).
            var c: CGFloat = 0, s: CGFloat = 0, length: [CGFloat] = [0]
            for (a, b) in zip(points, points.dropFirst()) {
                let step = hypot(b.x - a.x, b.y - a.y), angle = 2 * atan2(b.y - a.y, b.x - a.x)
                c += step * cos(angle); s += step * sin(angle)
                length.append(length[length.count - 1] + step)
            }
            let axis = CGPoint(x: cos(atan2(s, c) / 2), y: sin(atan2(s, c) / 2))
            let across = points.map { $0.y * axis.x - $0.x * axis.y }
            // Without the steady progress of a scribble that leans, which can be more than one sweep over a long word.
            var along = points.map { $0.x * axis.x + $0.y * axis.y }
            let total = length[length.count - 1], progress = along[along.count - 1] - along[0]
            guard total > 0 else { return nil }
            for i in along.indices { along[i] -= progress * length[i] / total }
            guard let low = along.min(), let high = along.max(), let left = across.min(), let right = across.max() else { return nil }

            // Turning points: where the line has come back by a third of the whole.
            var turns = [0], extreme = 0, rising: Bool?
            for i in along.indices {
                let back = along[i] - along[extreme]
                switch rising {
                case nil: if abs(back) > (high - low) / 3 { rising = back > 0; extreme = i }
                case true?: if back >= 0 { extreme = i } else if -back > (high - low) / 3 { turns.append(extreme); rising = false; extreme = i }
                case false?: if back <= 0 { extreme = i } else if back > (high - low) / 3 { turns.append(extreme); rising = true; extreme = i }
                }
            }
            if extreme != turns.last { turns.append(extreme) }
            guard sweepCount.contains(turns.count - 1), right - left >= minSpread else { return nil }
            var chords: [CGFloat] = []
            for (i, j) in zip(turns, turns.dropFirst()) {
                let chord = hypot(points[j].x - points[i].x, points[j].y - points[i].y)
                sweeps.append((points[i], points[j]))
                chords.append(chord)
            }
            let typical = chords.sorted()[chords.count / 2], pitch = (right - left) / CGFloat(sweeps.count)
            guard typical >= 5, total <= maxCurve * chords.reduce(0, +), pitch <= maxPitch * typical else { return nil }
            reach = max(2, pitch)
            sweepLength = typical
            onward = CGPoint(x: -axis.y, y: axis.x)
            start = left
            spread = right - left
            for p in points { box = box.union(CGRect(origin: p, size: .zero)) }
        }

        /// A straight stroke through the whole scribble, from its first sweep to its last. The "l" of a word that is
        /// scribbled out from side to side is shorter.
        func runsAlong(_ stroke: Stroke) -> Bool {
            let points = stroke.points.filter { $0.x.isFinite && $0.y.isFinite }.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }
            guard let a = points.first, let b = points.last else { return false }
            let chord = hypot(b.x - a.x, b.y - a.y), through = abs((b.x - a.x) * onward.x + (b.y - a.y) * onward.y)
            guard chord > 0, through >= 0.9 * spread, through >= 0.9 * chord else { return false }
            return points.allSatisfy { abs(($0.x - a.x) * (b.y - a.y) - ($0.y - a.y) * (b.x - a.x)) <= 0.05 * chord * chord }
        }

        /// Where the stroke begins and ends in the direction of the sweeps, and whether it is a straight line in that direction.
        func reachAlongSweeps(_ stroke: Stroke) -> (range: ClosedRange<CGFloat>, isStraight: Bool)? {
            let points = stroke.points.filter { $0.x.isFinite && $0.y.isFinite }
            let along = points.map { CGFloat($0.x) * onward.y - CGFloat($0.y) * onward.x }, across = points.map { CGFloat($0.x) * onward.x + CGFloat($0.y) * onward.y }
            guard let low = along.min(), let high = along.max(), let top = across.min(), let bottom = across.max() else { return nil }
            return (low...high, bottom - top <= 0.35 * (high - low))
        }

        /// Points about 2 pt apart along the stroke: how many were checked, how many a sweep crosses, and how many of those
        /// lie well inside the scribble. Where a sweep turns never counts as crossed.
        func coverage(of stroke: Stroke) -> (checked: CGFloat, crossed: CGFloat, inside: CGFloat) {
            let points = stroke.points.filter { $0.x.isFinite && $0.y.isFinite }.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }
            var found: (checked: CGFloat, crossed: CGFloat, inside: CGFloat) = (0, 0, 0)
            func check(_ p: CGPoint) {
                found.checked += 1
                guard crosses(p) else { return }
                found.crossed += 1
                if isInside(p) { found.inside += 1 }
            }
            guard let first = points.first else { return (1, 0, 0) }
            check(first)
            // By length, so a long straight piece counts for what it is. 400 are enough for any stroke.
            var total: CGFloat = 0
            for (a, b) in zip(points, points.dropFirst()) { total += hypot(b.x - a.x, b.y - a.y) }
            let step = max(2, total / 400)
            var left = step
            for (a, b) in zip(points, points.dropFirst()) {
                let piece = hypot(b.x - a.x, b.y - a.y)
                var at = left
                while at <= piece, piece > 0 {
                    check(CGPoint(x: a.x + (b.x - a.x) * at / piece, y: a.y + (b.y - a.y) * at / piece))
                    at += step
                }
                left = at - piece
            }
            return found
        }

        /// Where `p` is along a sweep (0 to 1 between its turns) and how far beside it; nil for a sweep without a length.
        private func place(_ p: CGPoint, on sweep: (a: CGPoint, b: CGPoint)) -> (along: CGFloat, beside: CGFloat, length: CGFloat)? {
            let d = CGPoint(x: sweep.b.x - sweep.a.x, y: sweep.b.y - sweep.a.y), length = hypot(d.x, d.y)
            guard length > 0 else { return nil }
            let v = CGPoint(x: p.x - sweep.a.x, y: p.y - sweep.a.y)
            return ((v.x * d.x + v.y * d.y) / (length * length), abs(v.x * d.y - v.y * d.x) / length, length)
        }

        private func crosses(_ p: CGPoint) -> Bool {
            sweeps.contains { sweep in place(p, on: sweep).map { (0.1...0.9).contains($0.along) && $0.beside <= reach } ?? false }
        }

        /// Away from the first and last sweeps, and every sweep near `p` goes on well past it both ways. At a slanted or
        /// round outline some sweeps end there and their neighbours don't.
        private func isInside(_ p: CGPoint) -> Bool {
            let across = p.x * onward.x + p.y * onward.y - start
            guard min(across, spread - across) >= edge.points else { return false }
            return sweeps.allSatisfy { sweep in
                guard let at = place(p, on: sweep), at.beside <= reach else { return true }
                let turn = max(edge.points / at.length, edge.part)
                return turn <= at.along && at.along <= 1 - turn
            }
        }
    }
}
