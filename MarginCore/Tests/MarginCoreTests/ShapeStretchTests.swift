import CoreGraphics
import Testing
@testable import MarginCore

@Suite struct ShapeStretchTests {
    @Test func lineEndFollowsPen() {
        let a = CGPoint(x: 20, y: 30), b = CGPoint(x: 100, y: 30), target = CGPoint(x: 150, y: 90)
        #expect(ShapeRecognizer.stretch(.line(from: a, to: b), from: b, to: target) == .line(from: a, to: target))
        #expect(ShapeRecognizer.stretch(.line(from: a, to: b), from: a, to: target) == .line(from: target, to: b))
    }

    @Test func rectangleKeepsOppositeCornerOnItsOwnAxes() {
        let rotation = Double.pi / 6
        let shape = RecognizedShape.rectangle(center: CGPoint(x: 100, y: 100), size: CGSize(width: 80, height: 40), rotation: rotation)
        let corners = ShapeRecognizer.outline(of: shape)
        let moved = ShapeRecognizer.stretch(shape, from: corners[2], to: CGPoint(x: corners[2].x + 50, y: corners[2].y + 60))
        let after = ShapeRecognizer.outline(of: moved)
        #expect(abs(after[0].x - corners[0].x) < 0.0001)
        #expect(abs(after[0].y - corners[0].y) < 0.0001)
        #expect(abs(after[2].x - corners[2].x - 50) < 0.0001)
        #expect(abs(after[2].y - corners[2].y - 60) < 0.0001)
    }

    @Test func penNearAnEdgeMiddleScalesOnlyTheOtherAxisAndStaysBounded() {
        // 200×100 rectangle, the stroke ended on the top edge 5 pt right of its middle.
        let shape = RecognizedShape.rectangle(center: .zero, size: CGSize(width: 200, height: 100), rotation: 0)
        guard case .rectangle(_, let size, _) = ShapeRecognizer.stretch(shape, from: CGPoint(x: 5, y: -50), to: CGPoint(x: 45, y: -60)) else {
            Issue.record("Expected a rectangle"); return
        }
        #expect(size.width == 200)                       // was 1000 when the x offset (5 pt) set the scale
        #expect(abs(size.height - 110) < 0.0001)         // the bottom edge stays, the top follows the pen
        // A right triangle held near its long leg: the height can't jump by 40×.
        let triangle = RecognizedShape.polygon([.zero, CGPoint(x: 200, y: 0), CGPoint(x: 0, y: 150)])
        let moved = ShapeRecognizer.outline(of: ShapeRecognizer.stretch(triangle, from: CGPoint(x: 0.5, y: 1), to: CGPoint(x: 0.5, y: 41)))
        #expect(moved.allSatisfy { abs($0.x) <= 400 && abs($0.y) <= 400 })
        // Any scale over the cap leaves the shape alone.
        let corner = CGPoint(x: 100, y: 50)
        #expect(ShapeRecognizer.stretch(shape, from: corner, to: CGPoint(x: 1e6, y: 1e6)) == shape)
    }

    @Test func jitterUnderTheDeadZoneKeepsTheSnappedShape() {
        let shape = RecognizedShape.rectangle(center: .zero, size: CGSize(width: 200, height: 100), rotation: 0.3)
        #expect(ShapeRecognizer.stretch(shape, from: CGPoint(x: 5, y: -50), to: CGPoint(x: 6, y: -51)) == shape)
        let line = RecognizedShape.line(from: .zero, to: CGPoint(x: 100, y: 0))
        #expect(ShapeRecognizer.stretch(line, from: CGPoint(x: 100, y: 0), to: CGPoint(x: 102, y: 1)) == line)
    }

    @Test func circleStaysRound() {
        let shape = RecognizedShape.ellipse(center: CGPoint(x: 50, y: 50), radii: CGSize(width: 30, height: 30), rotation: 0)
        guard case .ellipse(let center, let radii, _) = ShapeRecognizer.stretch(shape, from: CGPoint(x: 80, y: 50), to: CGPoint(x: 120, y: 90)) else { Issue.record("Expected a circle"); return }
        #expect(radii.width == radii.height)
        #expect(radii.width > 30)
        #expect(abs(hypot(center.x - 20, center.y - 50) - radii.width) < 0.0001)
        #expect(abs(hypot(center.x - 120, center.y - 90) - radii.width) < 0.0001)
        let huge = ShapeRecognizer.stretch(shape, from: CGPoint(x: 80, y: 50), to: CGPoint(x: 1e30, y: 1e30))
        #expect(ShapeRecognizer.outline(of: huge).count <= 721)
    }

    @Test func arrowAndPolylineRotateAndScale() {
        let a = CGPoint.zero, b = CGPoint(x: 100, y: 0), target = CGPoint(x: 0, y: 200)
        #expect(ShapeRecognizer.stretch(.arrow(from: a, to: b, headLength: 15), from: b, to: target) == .arrow(from: a, to: target, headLength: 30))
        let moved = ShapeRecognizer.stretch(.polyline([a, CGPoint(x: 50, y: 10), b]), from: b, to: target)
        #expect(moved == .polyline([a, CGPoint(x: -20, y: 100), target]))
    }

    @Test func degenerateAndNonFiniteInputIsUnchanged() {
        let shape = RecognizedShape.rectangle(center: .zero, size: CGSize(width: 80, height: 40), rotation: 0)
        let p = CGPoint(x: 40, y: 20)
        #expect(ShapeRecognizer.stretch(shape, from: p, to: CGPoint(x: CGFloat.infinity, y: 1)) == shape)
        #expect(ShapeRecognizer.stretch(shape, from: CGPoint(x: CGFloat.nan, y: 0), to: p) == shape)
        #expect(ShapeRecognizer.stretch(shape, from: .zero, to: p) == shape)
        let line = RecognizedShape.line(from: .zero, to: .zero)
        #expect(ShapeRecognizer.stretch(line, from: .zero, to: p) == line)
        let flat = RecognizedShape.rectangle(center: .zero, size: CGSize(width: 0, height: 20), rotation: 0)
        #expect(ShapeRecognizer.stretch(flat, from: p, to: .zero) == flat)
        #expect(ShapeRecognizer.stretch(.polygon([]), from: p, to: .zero) == .polygon([]))
    }
}
