import CoreGraphics
import Foundation

extension PageEditing {
    /// Tracks live stroke/pixel erasing across a drag gesture using a uniform spatial grid built once.
    /// For pixel erasing, each touched stroke is smoothed once and cut incrementally against each new eraser
    /// segment, in O(k) time.
    /// The result never depends on how the drag was divided into `advance` calls, so pen-up can save what was shown.
    public final class EraserSession {
        public let pixelEraser: Bool
        public let eraseHighlighterOnly: Bool
        public let radius: CGFloat
        private let originalElements: [CanvasElement]
        private let spatialIndex: PageSpatialIndex
        /// The finite samples of the drag so far, and the box around them.
        private var points: [CGPoint] = []
        private var dragBox = CGRect.null
        /// The same drag as segments, in runs of 64 with a box around each, so a long drag isn't gone through again for
        /// every stroke it reaches.
        private var runs: [(box: CGRect, segments: [Segment])] = []

        private var cutStates: [Int: CutState] = [:]
        /// What replaces each element (by index): nil = untouched, empty = completely erased.
        private var replacements: [[CanvasElement]?]
        /// The lowest replaced index and the area of all replaced strokes.
        private var firstReplaced: Int?
        private var replacedBox = CGRect.null
        /// Strokes the drag has only touched edge to edge. They count once the drag reaches over that edge.
        private var edgeOnly: [Int: [CanvasElement]] = [:]

        public init(elements: [CanvasElement], radius: CGFloat, pixelEraser: Bool, eraseHighlighterOnly: Bool = false) {
            self.originalElements = elements
            self.radius = radius
            self.pixelEraser = pixelEraser
            self.eraseHighlighterOnly = eraseHighlighterOnly
            self.spatialIndex = PageSpatialIndex(elements: elements)
            self.replacements = Array(repeating: nil, count: elements.count)
        }

        /// The drag to save at pen-up: `live` itself, so the page gets exactly what was shown, if it ran along `points`
        /// with these settings on exactly these elements. Otherwise (the page changed during the drag: a sync merge,
        /// another window, an undo) the whole drag again on `elements`.
        public static func finished(_ live: EraserSession?, points: [CGPoint], elements: [CanvasElement], radius: CGFloat,
                                    pixelEraser: Bool, eraseHighlighterOnly: Bool) -> EraserSession {
            // Comparing is cheap: arrays that share their storage are equal without looking at the elements.
            if let live, live.radius == radius, live.pixelEraser == pixelEraser, live.eraseHighlighterOnly == eraseHighlighterOnly,
               live.points == points.filter({ $0.x.isFinite && $0.y.isFinite }), live.originalElements == elements { return live }
            let session = EraserSession(elements: elements, radius: radius, pixelEraser: pixelEraser, eraseHighlighterOnly: eraseHighlighterOnly)
            session.advance(with: points)
            return session
        }

        /// The same drag so far on other elements: the page changed under it.
        public func restarted(on elements: [CanvasElement]) -> EraserSession {
            Self.finished(self, points: points, elements: elements, radius: radius, pixelEraser: pixelEraser, eraseHighlighterOnly: eraseHighlighterOnly)
        }

        /// Processes new finite eraser points from the drag and returns the dirty rect covering changed strokes.
        /// Returns `.null` if no stroke changed.
        @discardableResult
        public func advance(with newPoints: [CGPoint]) -> CGRect {
            let finite = newPoints.filter { $0.x.isFinite && $0.y.isFinite }
            guard !finite.isEmpty else { return .null }
            let segs = PageEditing.segments(points.suffix(1) + finite)
            if points.count == 1 { runs = [] }   // only the zero-length segment of a single sample
            for seg in segs {
                if (runs.last?.segments.count ?? 64) == 64 { runs.append((.null, [])) }
                runs[runs.count - 1].segments.append(seg)
                runs[runs.count - 1].box = runs[runs.count - 1].box.union(seg.box)
            }
            points.append(contentsOf: finite)
            dragBox = segs.reduce(dragBox) { $0.union($1.box) }

            var dirty = CGRect.null
            for (idx, pieces) in edgeOnly { dirty = dirty.union(replace(idx, with: pieces)) }
            // 1 pt more than the eraser reaches, so rounding can't lose a stroke at its edge.
            let queryBox = segs.reduce(CGRect.null) { $0.union($1.box) }.insetBy(dx: -radius - 1, dy: -radius - 1)
            let candidates = spatialIndex.candidateIndices(intersecting: queryBox)
            for idx in candidates {
                guard case .stroke(let stroke) = originalElements[idx], !eraseHighlighterOnly || stroke.isHighlighter,
                      replacements[idx]?.isEmpty != true else { continue }   // empty: already completely erased
                let near = PageEditing.segments(segs, near: stroke, radius: radius)
                guard !near.isEmpty else { continue }
                if !pixelEraser {
                    if PageEditing.reaches(stroke, from: near, radius: radius) { dirty = dirty.union(replace(idx, with: [])) }
                } else if cutStates[idx, default: CutState(stroke)].cut(by: near, drag: drag(near: stroke), radius: radius) {
                    dirty = dirty.union(replace(idx, with: cutStates[idx]!.pieces.map(CanvasElement.stroke)))
                }
            }
            return dirty
        }

        /// The segments of the whole drag so far that could reach `stroke`.
        private func drag(near stroke: Stroke) -> [Segment] {
            runs.filter { PageEditing.isNear($0.box, stroke, radius: radius) }
                .flatMap { PageEditing.segments($0.segments, near: stroke, radius: radius) }
        }

        /// Records what is left of an element and returns the area to redraw.
        private func replace(_ idx: Int, with pieces: [CanvasElement]) -> CGRect {
            let bounds = originalElements[idx].bounds
            guard bounds.intersects(dragBox.insetBy(dx: -radius, dy: -radius)) else {
                edgeOnly[idx] = pieces
                return .null
            }
            edgeOnly[idx] = nil
            replacements[idx] = pieces
            replacedBox = replacedBox.union(bounds)
            if let firstReplaced, firstReplaced <= idx { return bounds }
            firstReplaced = idx
            return replacedBox   // every piece moves down to this stroke's place
        }

        /// The page as pen-up saves it: like `PageEdit.replace`, all pieces take the place of the first replaced stroke.
        public func previewElements() -> [CanvasElement] {
            guard let firstReplaced else { return originalElements }
            var out: [CanvasElement] = []
            out.reserveCapacity(originalElements.count)
            for idx in originalElements.indices {
                if replacements[idx] == nil { out.append(originalElements[idx]) }
                else if idx == firstReplaced { out.append(contentsOf: commitResult().replacementPieces) }
            }
            return out
        }

        /// Final commit result (IDs to remove in draw order, and replacement pieces, with the IDs the preview showed).
        public func commitResult() -> (removedIDs: [UUID], replacementPieces: [CanvasElement]) {
            guard firstReplaced != nil else { return ([], []) }
            var removed: [UUID] = []
            var pieces: [CanvasElement] = []
            for idx in originalElements.indices {
                guard let rep = replacements[idx] else { continue }
                removed.append(originalElements[idx].id)
                if pixelEraser { pieces.append(contentsOf: rep) }
            }
            return (removed, pieces)
        }
    }

    /// A stroke under the pixel eraser: its drawn (smoothed) curve, so a sparse corner that is drawn rounded erases where
    /// it is seen (ADR-022), and which of the curve's points the eraser covered.
    private struct CutState {
        struct Point {
            var p: StrokePoint
            /// Put in to cut a long segment, not part of the curve.
            var added = false
            var covered = false
        }

        let stroke: Stroke
        var points: [Point]

        init(_ stroke: Stroke) {
            self.stroke = stroke
            let curve = stroke.points.count >= 3 ? StrokeGeometry.smoothedPoints(stroke.points) : stroke.points
            points = curve.map { Point(p: $0) }
        }

        /// Covers the points under the new segments (`near`). Returns whether any point was newly covered.
        mutating func cut(by near: [Segment], drag: @autoclosure () -> [Segment], radius: CGFloat) -> Bool {
            var changed = split(by: near, drag: drag(), radius: radius)
            for i in points.indices where !points[i].covered && isCovered(points[i].p, by: near, radius: radius) {
                points[i].covered = true
                changed = true
            }
            return changed
        }

        /// Long segments can pass under the eraser with both ends outside it, so those it reaches are split into short
        /// steps, once. Returns whether a new point is covered.
        private mutating func split(by near: [Segment], drag: @autoclosure () -> [Segment], radius: CGFloat) -> Bool {
            let reach = radius + CGFloat(stroke.width) / 2, step = max(radius / 2, 0.5)
            let long = points.indices.dropFirst().filter { i in
                guard !points[i - 1].added, !points[i].added, let a = cgPoint(points[i - 1].p), let b = cgPoint(points[i].p),
                      hypot(b.x - a.x, b.y - a.y) > step else { return false }
                return near.contains { distance(Segment(a: a, b: b), $0) <= reach }
            }
            guard !long.isEmpty else { return false }
            // New points are tested against the whole drag: rounding can put one just inside an earlier sample's reach.
            let drag = drag()
            var out: [Point] = [], start = 0, anyCovered = false
            for i in long {
                out += points[start..<i]
                start = i
                let a = points[i - 1].p, b = points[i].p
                let steps = Int(min(10_000, hypot(CGFloat(b.x - a.x), CGFloat(b.y - a.y)) / step))
                for k in 1..<max(steps, 1) {
                    let p = lerp(a, b, Float(k) / Float(steps))
                    let covered = isCovered(p, by: drag, radius: radius)
                    out.append(Point(p: p, added: true, covered: covered))
                    if covered { anyCovered = true }
                }
            }
            points = out + points[start...]
            return anyCovered
        }

        /// A point is covered when the eraser reaches its ink edge.
        private func isCovered(_ p: StrokePoint, by eraser: [Segment], radius: CGFloat) -> Bool {
            guard let c = cgPoint(p) else { return false }
            let reach = radius + StrokeGeometry.radius(tool: stroke.tool, width: stroke.width, pressure: p.pressure, penStyle: stroke.penStyle)
            return eraser.contains { distanceSq(c, $0) <= reach * reach }
        }

        /// What is left: new strokes with the same look and the original time offsets. Points put in on straight segments
        /// change the shape only at a cut, so the others are dropped again; a piece needs 2 points.
        var pieces: [Stroke] {
            points.filter { cgPoint($0.p) != nil }.split(whereSeparator: \.covered).filter { $0.count >= 2 }.map { piece in
                let kept = piece.indices.filter { !piece[$0].added || $0 == piece.startIndex || $0 == piece.endIndex - 1 }
                return Stroke(tool: stroke.tool, color: stroke.color, width: stroke.width, points: kept.map { piece[$0].p },
                              penStyle: stroke.penStyle, lineStyle: stroke.lineStyle, startedAt: stroke.startedAt)
            }
        }
    }
}
