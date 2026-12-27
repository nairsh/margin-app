#if DEBUG
import MarginCore

/// UI tests only (`-MarginScribbleTest`): XCTest draws straight lines, so a pen drag is turned into a quick up and down
/// 60 pt high between its ends.
enum ScribbleFixture {
    static func scribble(_ points: [StrokePoint]) -> [StrokePoint] {
        guard let first = points.first, let last = points.last else { return points }
        let sweeps = max(8, Int(abs(last.x - first.x) / 8))
        return (0...sweeps * 8).map { i in
            let along = Float(i) / Float(sweeps * 8), part = Float(i % 8) / 8, up = (i / 8) % 2 == 0
            return StrokePoint(x: first.x + (last.x - first.x) * along, y: first.y + (up ? 30 - 60 * part : -30 + 60 * part),
                               timeOffset: along * Float(sweeps) * 0.1)
        }
    }
}
#endif
