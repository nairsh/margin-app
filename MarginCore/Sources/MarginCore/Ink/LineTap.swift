import CoreGraphics
import Foundation

/// A tap on a straight line or a tidy shape opens its small toolbar (THE-133). Handwriting has none: a snapped or drawn
/// shape is told apart by its samples, which `ShapeRecognizer.cleanStroke` gives one pressure and an exact course.
public enum LineTap {
    /// The topmost line or shape within `reach` page points of `point`.
    public static func stroke(at point: CGPoint, in elements: [CanvasElement], reach: CGFloat) -> Stroke? {
        for element in elements.reversed() {
            // What covers it takes the tap.
            if let cover = element.coveredFrame, cover.contains(point) { return nil }
            guard case .stroke(let stroke) = element,
                  stroke.bounds.insetBy(dx: -reach, dy: -reach).contains(point),
                  isLineOrShape(stroke), PageEditing.reaches(stroke, from: [.init(a: point, b: point)], radius: reach) else { continue }
            return stroke
        }
        return nil
    }

    /// Straight sides with corners, or a curve as even as only a drawn ellipse is.
    static func isLineOrShape(_ stroke: Stroke) -> Bool {
        let points = stroke.points.filter { $0.x.isFinite && $0.y.isFinite }
        guard points.count >= 2, let pressure = points.first?.pressure, points.allSatisfy({ $0.pressure == pressure }) else {
            // A line drawn along a ruler by hand, or by "Straight" (two samples of different pressure).
            return points.count >= 2 && isStraight(points)
        }
        if isStraight(points) { return true }
        // Even steps: a mouse or a finger has one pressure too, but never moves this evenly.
        let steps = zip(points, points.dropFirst()).map { hypot(CGFloat($1.x - $0.x), CGFloat($1.y - $0.y)) }.filter { $0 > 0.01 }
        guard steps.count >= 8, let longest = steps.max() else { return false }
        let even = zip(steps, steps.dropFirst()).count { abs($0 - $1) <= 0.02 * longest + 0.01 }
        return Double(even) >= 0.8 * Double(steps.count - 1)
    }

    /// No sample is further from the line between the ends than 1.5 % of its length (at least half a point).
    private static func isStraight(_ points: [StrokePoint]) -> Bool { ends(of: points, minLength: shortest) != nil }

    /// Shorter is a dash, an i or an l.
    public static let shortest: CGFloat = 40

    /// Where a straight stroke starts and ends; nil for a bent one, or one shorter than `minLength`.
    public static func ends(of stroke: Stroke, minLength: CGFloat = shortest) -> (start: CGPoint, end: CGPoint)? {
        ends(of: stroke.points.filter { $0.x.isFinite && $0.y.isFinite }, minLength: minLength)
    }

    private static func ends(of points: [StrokePoint], minLength: CGFloat) -> (start: CGPoint, end: CGPoint)? {
        let all = points.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }
        guard let a = all.first, let b = all.last else { return nil }
        let length = hypot(b.x - a.x, b.y - a.y)
        guard length >= minLength else { return nil }
        let line = PageEditing.Segment(a: a, b: b), limit = max(0.5, 0.015 * length)
        return all.allSatisfy { PageEditing.distance($0, line) <= limit } ? (a, b) : nil
    }
}

extension PageEditing {
    /// The strokes of `elements` with another width or line style; everything else as it is.
    public static func restyled(_ elements: [CanvasElement], width: Float? = nil, lineStyle: LineStyle? = nil) -> [CanvasElement] {
        elements.map { element in
            guard case .stroke(var stroke) = element else { return element }
            if let width { stroke.width = width }
            if let lineStyle { stroke.lineStyle = lineStyle }
            return .stroke(stroke)
        }
    }
}
