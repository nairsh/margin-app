import CoreGraphics
import Foundation

/// Explicit drag shapes use ordinary ink samples, including the rounded rectangle.
public enum DrawnShape: String, CaseIterable, Sendable {
    case line, arrow, rectangle, ellipse, triangle, diamond, roundedRectangle

    public func stroke(from a: CGPoint, to b: CGPoint, color: ColorRGBA, width: Float, startedAt: Date? = nil) -> Stroke {
        let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        let center = CGPoint(x: r.midX, y: r.midY)
        let shape: RecognizedShape
        switch self {
        case .line: shape = .line(from: a, to: b)
        case .arrow: shape = .arrow(from: a, to: b, headLength: min(24, hypot(b.x - a.x, b.y - a.y) * 0.25))
        case .rectangle: shape = .rectangle(center: center, size: r.size, rotation: 0)
        case .ellipse: shape = .ellipse(center: center, radii: CGSize(width: r.width / 2, height: r.height / 2), rotation: 0)
        case .triangle: shape = .polygon([CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)])
        case .diamond: shape = .polygon([CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)])
        case .roundedRectangle:
            let radius = min(r.width, r.height) * 0.18
            var vertices: [CGPoint] = []
            for (x, y, start) in [(r.maxX - radius, r.minY + radius, -Double.pi / 2), (r.maxX - radius, r.maxY - radius, 0), (r.minX + radius, r.maxY - radius, Double.pi / 2), (r.minX + radius, r.minY + radius, Double.pi)] {
                for i in 0...12 {
                    let angle = start + Double(i) / 12 * .pi / 2
                    vertices.append(CGPoint(x: x + radius * cos(angle), y: y + radius * sin(angle)))
                }
            }
            shape = .polygon(vertices)
        }
        let original = Stroke(tool: .pen, color: color, width: width, points: [], penStyle: .ball, startedAt: startedAt)
        return ShapeRecognizer.cleanStroke(original, as: shape)
    }
}
