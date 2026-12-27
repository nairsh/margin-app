import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

/// THE-74: pen-up saves what the eraser showed during the drag. These compare a drag fed sample by sample with the whole
/// drag erased at once, on random pages.
@MainActor
struct EraserSessionTests {
    struct Drag: Sendable {
        var radius: CGFloat, pixel: Bool, highlighterOnly: Bool
        var points: [CGPoint]

        func session(on elements: [CanvasElement], points: [CGPoint]? = nil) -> PageEditing.EraserSession {
            let session = PageEditing.EraserSession(elements: elements, radius: radius, pixelEraser: pixel, eraseHighlighterOnly: highlighterOnly)
            if let points { session.advance(with: points) }
            return session
        }
        func finished(_ live: PageEditing.EraserSession?, on elements: [CanvasElement]) -> PageEditing.EraserSession {
            .finished(live, points: points, elements: elements, radius: radius, pixelEraser: pixel, eraseHighlighterOnly: highlighterOnly)
        }
    }

    /// Strokes of every tool and pen style, sparse and dense, some with a broken sample, plus text and photos.
    /// `whole`: whole-number coordinates and straight highlights along `directions`, so strokes and eraser often touch
    /// exactly edge to edge, where rounding and box tests decide.
    /// Whole-number steps of length 5.
    nonisolated static let directions = [(5, 0), (0, 5), (4, 3), (3, 4), (4, -3), (3, -4)].map { CGPoint(x: $0.0, y: $0.1) }

    nonisolated static func page(_ rng: inout SplitMix64, whole: Bool) -> [CanvasElement] {
        func number(_ range: ClosedRange<Float>) -> Float { let v = Float.random(in: range, using: &rng); return whole ? v.rounded() : v }
        return (0..<Int.random(in: 0...25, using: &rng)).map { _ in
            let frame = CGRect(x: Double(number(0...250)), y: Double(number(0...250)), width: 40, height: 20)
            switch Int.random(in: 0..<12, using: &rng) {
            case 0: return .text(TextElement(frame: frame, text: "note"))
            case 1: return .image(ImageElement(frame: frame, assetID: "a"))
            case 2...7 where whole:
                let x = number(50...250), y = number(50...250), step = directions.randomElement(using: &rng)!, length = number(1...20)
                return .stroke(Stroke(tool: .highlighter, color: .highlighterYellow, width: 2 * number(1...10), points: [
                    StrokePoint(x: x, y: y), StrokePoint(x: x + Float(step.x) * length, y: y + Float(step.y) * length)]))
            default:
                let spread: Float = [2, 8, 60].randomElement(using: &rng)!
                var x = number(0...300), y = number(0...300)
                var points = (0..<Int.random(in: 1...30, using: &rng)).map { i in
                    x += number(-spread...spread); y += number(-spread...spread)
                    return StrokePoint(x: x, y: y, pressure: whole ? 1 : .random(in: 0...1, using: &rng), timeOffset: Float(i) / 60)
                }
                if Int.random(in: 0..<10, using: &rng) == 0 { points[points.count / 2].x = .nan }
                return .stroke(Stroke(tool: [InkTool.pen, .pencil, .highlighter].randomElement(using: &rng)!, color: .black, width: max(1, number(1...20)),
                                      points: points, penStyle: PenStyle.allCases.randomElement(using: &rng)!))
            }
        }
    }

    nonisolated static func drag(_ rng: inout SplitMix64, whole: Bool) -> Drag {
        func number(_ range: ClosedRange<Double>) -> Double { let v = Double(Float.random(in: Float(range.lowerBound)...Float(range.upperBound), using: &rng)); return whole ? v.rounded() : v }
        var at = CGPoint(x: number(0...300), y: number(0...300))
        let pace = [3.0, 12, 40].randomElement(using: &rng)!
        let points = (0..<Int.random(in: 1...40, using: &rng)).map { _ in
            if whole {
                let step = directions.randomElement(using: &rng)!, length = number(-pace / 3...pace / 3)
                at.x += step.x * length; at.y += step.y * length
            } else { at.x += number(-pace...pace); at.y += number(-pace...pace) }
            return Int.random(in: 0..<60, using: &rng) == 0 ? CGPoint(x: CGFloat.nan, y: at.y) : at
        }
        return Drag(radius: [4, 6, 12, 24].randomElement(using: &rng)!, pixel: .random(using: &rng),
                    highlighterOnly: Int.random(in: 0..<4, using: &rng) == 0, points: points)
    }

    /// Equal apart from the ids of new pieces.
    nonisolated static func same(_ a: [CanvasElement], _ b: [CanvasElement], page: Set<UUID>) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { a, b in
            if page.contains(a.id) || page.contains(b.id) { return a.id == b.id }
            guard case .stroke(let s) = a, case .stroke(let t) = b else { return false }
            return s.tool == t.tool && s.color == t.color && s.width == t.width && s.penStyle == t.penStyle && s.startedAt == t.startedAt && s.points == t.points
        }
    }

    @Test(arguments: [false, true])
    func theLivePreviewIsTheWholeDragErasedAtOnce(whole: Bool) {
        var rng = SplitMix64(seed: whole ? 74 : 75), erased = 0
        for round in 0..<600 {
            let page = Self.page(&rng, whole: whole), drag = Self.drag(&rng, whole: whole), ids = Set(page.map(\.id))
            let live = drag.session(on: page)
            var fed = 0
            while fed < drag.points.count {
                let next = min(drag.points.count, fed + Int.random(in: 1...4, using: &rng))
                live.advance(with: Array(drag.points[fed..<next]))
                fed = next
                let atOnce = drag.session(on: page, points: Array(drag.points[..<fed]))
                guard Self.same(live.previewElements(), atOnce.previewElements(), page: ids),
                      live.commitResult().removedIDs == atOnce.commitResult().removedIDs else {
                    Issue.record("round \(round), sample \(fed): the preview is not the whole drag erased at once"); return
                }
            }
            #expect(drag.finished(live, on: page) === live, "an unchanged page saves the live result")
            if !live.commitResult().removedIDs.isEmpty { erased += 1 }
        }
        #expect(erased > 200)
    }

    /// The session has its own copy of the cutting rules: its pieces are the ones `pixelErase` cuts, point for point, also
    /// on sparse strokes, where the cut falls between two samples.
    @Test func theSessionCutsWherePixelEraseDoes() {
        var rng = SplitMix64(seed: 62), cut = 0, newPoints = 0
        for round in 0..<600 {
            let page = Self.page(&rng, whole: false)
            var drag = Self.drag(&rng, whole: false)
            drag.pixel = true; drag.highlighterOnly = false
            let live = drag.session(on: page)
            for point in drag.points { live.advance(with: [point]) }
            var removed: [UUID] = [], pieces: [CanvasElement] = []
            for case .stroke(let stroke) in page {
                let left = PageEditing.pixelErase(stroke: stroke, eraserPoints: drag.points, radius: drag.radius)
                if left.map(\.id) == [stroke.id] { continue }
                removed.append(stroke.id)
                pieces += left.map(CanvasElement.stroke)
                let drawn = stroke.points.count >= 3 ? StrokeGeometry.smoothedPoints(stroke.points) : stroke.points
                newPoints += left.flatMap(\.points).filter { !drawn.contains($0) }.count
            }
            let result = live.commitResult()
            guard result.removedIDs == removed, Self.same(result.replacementPieces, pieces, page: Set(page.map(\.id))) else {
                Issue.record("round \(round): the session and pixelErase cut differently"); return
            }
            cut += removed.count
        }
        #expect(cut > 500)
        #expect(newPoints > 50, "some cuts fall between two samples")
    }

    /// The page on screen during the drag, ids and drawing order included, is the page after pen-up; one undo brings it back.
    @Test func thePreviewIsThePageAfterPenUp() throws {
        let store = try freshStore()
        let doc = try store.newNotebook("Erase").doc
        var rng = SplitMix64(seed: 7), erased = 0
        for _ in 0..<150 {
            let id = try doc.addPage().id
            try doc.apply(.add(Self.page(&rng, whole: false)), to: id)
            let before = try doc.content(for: id).elements
            let drag = Self.drag(&rng, whole: false), live = drag.session(on: before)
            for point in drag.points { live.advance(with: [point]) }
            let result = drag.finished(live, on: try doc.content(for: id).elements).commitResult()
            guard !result.removedIDs.isEmpty else { continue }
            erased += 1
            try doc.apply(drag.pixel ? .replace(remove: result.removedIDs, add: result.replacementPieces) : .remove(result.removedIDs), to: id)
            #expect(try doc.content(for: id).elements.map(\.id) == live.previewElements().map(\.id))
            try doc.undo()
            #expect(try doc.content(for: id).elements.map(\.id) == before.map(\.id))
        }
        #expect(erased > 40)
    }

    /// A sync merge, another window or an undo changes the page in the middle of the drag: its change stays, and the
    /// eraser works on the page as it is now.
    @Test func aPageChangedDuringTheDragIsErasedAsItIsNow() {
        var rng = SplitMix64(seed: 11), kept = 0
        for _ in 0..<400 {
            let page = Self.page(&rng, whole: false), drag = Self.drag(&rng, whole: false)
            guard !page.isEmpty, drag.points.count > 1 else { continue }
            let half = drag.points.count / 2, live = drag.session(on: page, points: Array(drag.points[..<half]))
            var now = page
            let at = Int.random(in: now.indices, using: &rng)
            switch Int.random(in: 0..<3, using: &rng) {
            case 0: now.remove(at: at)
            case 1: now[at] = PageEditing.translate([now[at]], dx: 9, dy: -4)[0]
            default: now.append(.stroke(Stroke(tool: .pen, color: .inkRed, width: 3, points: drag.points.prefix(5).map { StrokePoint(x: Float($0.x), y: Float($0.y)) })))
            }
            let ids = Set(now.map(\.id)), expected = drag.session(on: now, points: drag.points)

            // The canvas hears of the change and goes on with the drag on the new page.
            let shown = live.restarted(on: now)
            for point in drag.points[half...] { shown.advance(with: [point]) }
            #expect(Self.same(shown.previewElements(), expected.previewElements(), page: ids))
            #expect(drag.finished(shown, on: now) === shown)

            // The canvas has not heard of it yet: the live result is for the old page and must not be used.
            live.advance(with: Array(drag.points[half...]))
            let saved = drag.finished(live, on: now)
            #expect(saved !== live)
            #expect(Self.same(saved.previewElements(), expected.previewElements(), page: ids))
            kept += 1
        }
        #expect(kept > 300)
    }

    /// The eraser slides exactly along a highlight's edge, then reaches over it past the line's end. Whether touching boxes
    /// intersect differs by platform, so only the end is fixed; the preview is the drag erased at once either way.
    @Test(arguments: [false, true]) func slidingAlongAnEdgeCountsTheSameSampleBySample(pixel: Bool) {
        let line = CanvasElement.stroke(Stroke(tool: .highlighter, color: .highlighterYellow, width: 14, points: [StrokePoint(x: 40, y: 100), StrokePoint(x: 90, y: 100)]))
        let drag = Drag(radius: 10, pixel: pixel, highlighterOnly: false, points: [CGPoint(x: 50, y: 117), CGPoint(x: 60, y: 117), CGPoint(x: 300, y: 50)])
        let live = drag.session(on: [line])
        for count in 1...3 {
            live.advance(with: [drag.points[count - 1]])
            let atOnce = drag.session(on: [line], points: Array(drag.points[..<count]))
            #expect(Self.same(live.previewElements(), atOnce.previewElements(), page: [line.id]))
        }
        #expect(live.commitResult().removedIDs == [line.id])
    }

    @Test func aLiveResultForOtherSettingsOrAnotherPathIsNotUsed() {
        var rng = SplitMix64(seed: 3)
        let page = Self.page(&rng, whole: false)
        let drag = Drag(radius: 6, pixel: true, highlighterOnly: false, points: [CGPoint(x: 10, y: 10), CGPoint(x: 90, y: 90)])
        let live = drag.session(on: page, points: drag.points)
        #expect(drag.finished(live, on: page) === live)
        var other = drag; other.radius = 12
        #expect(other.finished(live, on: page) !== live)
        other = drag; other.pixel = false
        #expect(other.finished(live, on: page) !== live)
        other = drag; other.highlighterOnly = true
        #expect(other.finished(live, on: page) !== live)
        other = drag; other.points.append(CGPoint(x: 200, y: 90))
        #expect(other.finished(live, on: page) !== live)
        #expect(drag.finished(nil, on: page).commitResult().removedIDs == live.commitResult().removedIDs)
    }

    /// The lasso's quick tests (banded edges, early exits) select what its definition says: a fifth of a stroke's points, the
    /// centre of anything else.
    @Test func theLassoSelectsWhatItsDefinitionSays() {
        var rng = SplitMix64(seed: 5), selected = 0
        for _ in 0..<600 {
            let page = Self.page(&rng, whole: false)
            let polygon = (0..<Int.random(in: 3...60, using: &rng)).map { _ in
                CGPoint(x: Double(Float.random(in: 0...300, using: &rng)), y: Double(Float.random(in: 0...300, using: &rng)))
            }
            let box = polygon.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
            func ids(_ inside: (CGPoint) -> Bool) -> [UUID] {
                page.filter { element in
                    guard case .stroke(let s) = element else { return inside(CGPoint(x: element.bounds.midX, y: element.bounds.midY)) }
                    let points = s.points.compactMap(PageEditing.cgPoint)
                    return !points.isEmpty && points.filter(inside).count * 5 >= points.count
                }.map(\.id)
            }
            let free = PageEditing.elementIDs(insideLasso: polygon, in: page)
            #expect(free == ids { Self.contains(polygon, $0) })
            #expect(PageEditing.elementIDs(inSelectionRect: box, in: page) == ids { box.contains($0) })
            selected += free.count
        }
        #expect(selected > 500)
    }

    /// Even-odd ray casting.
    private static func contains(_ poly: [CGPoint], _ p: CGPoint) -> Bool {
        var inside = false
        var j = poly.count - 1
        for i in poly.indices {
            let a = poly[i], b = poly[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }
}
