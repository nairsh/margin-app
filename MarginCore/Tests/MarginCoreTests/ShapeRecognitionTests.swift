import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

// MARK: Shapes

/// Uniform in [0, 1) from the raw generator, so the noise is reproducible outside Swift (the thresholds were tuned
/// on these exact seeds).
private func unit(_ rng: inout SplitMix64) -> Double { Double(rng.next() >> 11) * 0x1p-53 }

/// `v` traced every 3pt with ±1.5pt of jitter: a steady hand on a tablet.
private func noisy(_ v: [(Double, Double)], _ rng: inout SplitMix64, jitter: Double = 1.5, spacing: Double = 3) -> [StrokePoint] {
    var out: [StrokePoint] = []
    func add(_ x: Double, _ y: Double) {
        let jx = (unit(&rng) * 2 - 1) * jitter
        let jy = (unit(&rng) * 2 - 1) * jitter
        out.append(StrokePoint(x: Float(x + jx), y: Float(y + jy), pressure: 0.6))
    }
    for (a, b) in zip(v, v.dropFirst()) {
        let n = max(1, Int((hypot(b.0 - a.0, b.1 - a.1) / spacing).rounded(.up)))
        for k in 0..<n {
            let t = Double(k) / Double(n)
            add(a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t)
        }
    }
    if let last = v.last { add(last.0, last.1) }
    return out
}

private let shapeSeeds: Range<UInt64> = 0..<40

private func recognizeNoisy(_ v: [(Double, Double)]) -> [RecognizedShape?] {
    shapeSeeds.map { seed in
        var rng = SplitMix64(seed: seed)
        return ShapeRecognizer.recognize(noisy(v, &rng))
    }
}

private func near(_ p: CGPoint, _ q: (Double, Double), _ tol: Double) -> Bool { hypot(Double(p.x) - q.0, Double(p.y) - q.1) <= tol }
private func degrees(_ r: Double) -> Double { r * 180 / .pi }
private func rotated(_ c: (Double, Double), _ x: Double, _ y: Double, _ t: Double) -> (Double, Double) {
    (c.0 + x * cos(t) - y * sin(t), c.1 + x * sin(t) + y * cos(t))
}
private func around(_ c: (Double, Double), _ r: Double, _ n: Int, sweep: Double = 2 * .pi) -> [(Double, Double)] {
    (0...n).map { k in (c.0 + r * cos(sweep * Double(k) / Double(n)), c.1 + r * sin(sweep * Double(k) / Double(n))) }
}
private func ellipsePoints(_ c: (Double, Double), _ a: Double, _ b: Double, _ t: Double) -> [(Double, Double)] {
    (0...64).map { k in rotated(c, a * cos(2 * .pi * Double(k) / 64), b * sin(2 * .pi * Double(k) / 64), t) }
}
private func rectPoints(_ c: (Double, Double), _ w: Double, _ h: Double, _ t: Double) -> [(Double, Double)] {
    let corners = [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].map { sx, sy in rotated(c, sx * w / 2, sy * h / 2, t) }
    return corners + [corners[0]]
}
/// Shaft, then one wing, back to the tip, then the other wing.
private func arrowPoints(_ a: (Double, Double), _ b: (Double, Double)) -> [(Double, Double)] {
    let len = hypot(a.0 - b.0, a.1 - b.1), back = ((a.0 - b.0) / len * 40, (a.1 - b.1) / len * 40), w = 30 * Double.pi / 180
    return [a, b, rotated(b, back.0, back.1, w), b, rotated(b, back.0, back.1, -w)]
}

@Test func noisyLinesAreRecognizedAndSnapped() {
    // 3° off horizontal: snaps level, keeping the midpoint and length.
    let a = (100.0, 300.0), b = (400.0, 300 + 300 * tan(3 * Double.pi / 180))
    let mid = ((a.0 + b.0) / 2, (a.1 + b.1) / 2), half = hypot(b.0 - a.0, b.1 - a.1) / 2
    for r in recognizeNoisy([a, b]) {
        guard case .line(let from, let to)? = r else { Issue.record("not a line: \(String(describing: r))"); continue }
        #expect(from.y == to.y)
        #expect(near(from, (mid.0 - half, mid.1), 3) && near(to, (mid.0 + half, mid.1), 3))
    }
    // 3° off vertical snaps upright.
    let top = (300.0, 100.0), bottom = (300 + 300 * tan(3 * Double.pi / 180), 400.0)
    let vmid = ((top.0 + bottom.0) / 2, (top.1 + bottom.1) / 2), vhalf = hypot(bottom.0 - top.0, bottom.1 - top.1) / 2
    for r in recognizeNoisy([top, bottom]) {
        guard case .line(let from, let to)? = r else { Issue.record("not a line: \(String(describing: r))"); continue }
        #expect(from.x == to.x)
        #expect(near(from, (vmid.0, vmid.1 - vhalf), 3) && near(to, (vmid.0, vmid.1 + vhalf), 3))
    }
    // 30° is left alone.
    let c = (100 + 300 * cos(Double.pi / 6), 100 + 300 * sin(Double.pi / 6))
    for r in recognizeNoisy([(100, 100), c]) {
        guard case .line(let from, let to)? = r else { Issue.record("not a line: \(String(describing: r))"); continue }
        #expect(near(from, (100, 100), 3) && near(to, c, 3))
        #expect(abs(degrees(atan2(Double(to.y - from.y), Double(to.x - from.x))) - 30) < 1.5)
    }
}

@Test func noisyRectanglesAndTrianglesAreRecognized() {
    for r in recognizeNoisy(rectPoints((300, 300), 200, 120, 0)) {
        guard case .rectangle(let c, let size, let rot)? = r else { Issue.record("not a rectangle: \(String(describing: r))"); continue }
        #expect(rot == 0 && near(c, (300, 300), 3))
        #expect(abs(size.width - 200) < 5 && abs(size.height - 120) < 5)
    }
    // A 3° tilt snaps square to the page.
    for r in recognizeNoisy(rectPoints((300, 300), 200, 120, 3 * .pi / 180)) {
        guard case .rectangle(let c, _, let rot)? = r else { Issue.record("not a rectangle: \(String(describing: r))"); continue }
        #expect(rot == 0 && near(c, (300, 300), 4))
    }
    for r in recognizeNoisy(rectPoints((300, 300), 200, 120, .pi / 6)) {
        guard case .rectangle(let c, let size, let rot)? = r else { Issue.record("not a rectangle: \(String(describing: r))"); continue }
        #expect(abs(degrees(rot) - 30) < 2 && near(c, (300, 300), 3))
        #expect(abs(size.width - 200) < 5 && abs(size.height - 120) < 5)
    }
    let triangle = [(100.0, 400.0), (300, 400), (200, 230)]
    for r in recognizeNoisy(triangle + [triangle[0]]) {
        guard case .polygon(let v)? = r else { Issue.record("not a polygon: \(String(describing: r))"); continue }
        #expect(v.count == 3)
        #expect(v.allSatisfy { p in triangle.contains { near(p, $0, 7) } })
    }
}

@Test func noisyCirclesAndEllipsesAreRecognized() {
    for r in recognizeNoisy(around((300, 300), 80, 64)) {
        guard case .ellipse(let c, let radii, let rot)? = r else { Issue.record("not an ellipse: \(String(describing: r))"); continue }
        #expect(radii.width == radii.height && rot == 0)
        #expect(abs(radii.width - 80) < 2 && near(c, (300, 300), 2))
    }
    for r in recognizeNoisy(ellipsePoints((300, 300), 150, 60, 40 * .pi / 180)) {
        guard case .ellipse(let c, let radii, let rot)? = r else { Issue.record("not an ellipse: \(String(describing: r))"); continue }
        #expect(abs(degrees(rot) - 40) < 1 && near(c, (300, 300), 2))
        #expect(abs(radii.width - 150) < 3 && abs(radii.height - 60) < 3)
    }
    for r in recognizeNoisy(ellipsePoints((300, 300), 150, 60, 0)) {
        guard case .ellipse(_, let radii, let rot)? = r else { Issue.record("not an ellipse: \(String(describing: r))"); continue }
        #expect(rot == 0 && abs(radii.width - 150) < 3 && abs(radii.height - 60) < 3)
    }
    // Upright: snaps to rotation 0 with the radii swapped, so x is the short one.
    for r in recognizeNoisy(ellipsePoints((300, 300), 150, 60, .pi / 2)) {
        guard case .ellipse(let c, let radii, let rot)? = r else { Issue.record("not an ellipse: \(String(describing: r))"); continue }
        #expect(rot == 0 && abs(radii.width - 60) < 3 && abs(radii.height - 150) < 3 && near(c, (300, 300), 2))
    }
}

@Test func noisyArrowsAndPolylinesAreRecognized() {
    for r in recognizeNoisy(arrowPoints((100, 500), (350, 500))) {
        guard case .arrow(let from, let to, _)? = r else { Issue.record("not an arrow: \(String(describing: r))"); continue }
        #expect(from.y == to.y && near(from, (100, 500), 3) && near(to, (350, 500), 4))
    }
    for r in recognizeNoisy(arrowPoints((100, 100), (300, 250))) {
        guard case .arrow(let from, let to, let head)? = r else { Issue.record("not an arrow: \(String(describing: r))"); continue }
        #expect(near(from, (100, 100), 3) && near(to, (300, 250), 4) && head > 0)
    }
    let zig = [(100.0, 100.0), (200, 180), (300, 100), (400, 180)]
    for r in recognizeNoisy(zig) {
        guard case .polyline(let v)? = r else { Issue.record("not a polyline: \(String(describing: r))"); continue }
        #expect(v.count == 4 && zip(v, zig).allSatisfy { near($0, $1, 8) })
    }
}

@Test func scribblesAndCurvesAreNotShapes() {
    func walk(_ rng: inout SplitMix64, steps: Int, step: Double, closed: Bool) -> [(Double, Double)] {
        var p = [(300.0, 300.0)]
        for _ in 0..<steps {
            let a = unit(&rng) * 2 * .pi
            p.append((p[p.count - 1].0 + step * cos(a), p[p.count - 1].1 + step * sin(a)))
        }
        return closed ? p + [(300, 300)] : p
    }
    let fixed: [String: [(Double, Double)]] = [
        "zigzag": (0...10).map { k -> (Double, Double) in (100 + 15 * Double(k), k % 2 == 1 ? 160 : 100) },
        "spiral": (0..<160).map { k in let t = Double(k) * 0.1; return (300 + (10 + 12 * t) * cos(t), 300 + (10 + 12 * t) * sin(t)) },
        "semicircle": around((300, 300), 100, 32, sweep: .pi),
        "arc300": around((300, 300), 100, 48, sweep: 300 * .pi / 180),
        "short": [(0, 0), (5, 5)],
    ]
    for (name, v) in fixed {
        #expect(recognizeNoisy(v).allSatisfy { $0 == nil }, "\(name)")
    }
    for seed in shapeSeeds {
        var rng = SplitMix64(seed: seed)
        let open = walk(&rng, steps: 40, step: 25, closed: false)
        #expect(ShapeRecognizer.recognize(noisy(open, &rng)) == nil, "walk \(seed)")
        rng = SplitMix64(seed: seed)
        let blob = walk(&rng, steps: 30, step: 30, closed: true)
        #expect(ShapeRecognizer.recognize(noisy(blob, &rng)) == nil, "blob \(seed)")
    }
    // Garbage in: too few points, NaN.
    #expect(ShapeRecognizer.recognize([]) == nil)
    #expect(ShapeRecognizer.recognize([StrokePoint(x: .nan, y: 0), StrokePoint(x: 100, y: 0)]) == nil)
}

@Test func cleanStrokeKeepsIdentityAndDrawsThePerfectShape() throws {
    let raw = (0..<20).map { StrokePoint(x: Float($0) * 5, y: 3, pressure: 0.6, altitude: 1, azimuth: 0.5, timeOffset: Float($0) * 0.05) }
    let stroke = Stroke(tool: .pencil, color: .ruleBlue, width: 3, points: raw, penStyle: .brush)
    let clean = ShapeRecognizer.cleanStroke(stroke, as: .rectangle(center: CGPoint(x: 100, y: 100), size: CGSize(width: 80, height: 40), rotation: 0))
    #expect(clean.id == stroke.id && clean.tool == .pencil && clean.color == .ruleBlue && clean.width == 3 && clean.penStyle == .brush)
    let pts = clean.points
    #expect(pts.contains { $0.x == 60 && $0.y == 80 } && pts.contains { $0.x == 140 && $0.y == 120 })   // corners kept
    #expect(pts.first?.x == pts.last?.x && pts.first?.y == pts.last?.y)                              // closed
    #expect(zip(pts, pts.dropFirst()).allSatisfy { hypot($1.x - $0.x, $1.y - $0.y) <= 2.0001 })
    #expect(pts.allSatisfy { abs($0.pressure - 0.6) < 1e-5 && $0.altitude == 1 && $0.azimuth == 0.5 })
    #expect(pts.first?.timeOffset == 0 && abs((pts.last?.timeOffset ?? 0) - 0.95) < 1e-5)

    // An ellipse: every sample on the curve.
    let (a, b, t) = (100.0, 50.0, 0.5)
    let oval = ShapeRecognizer.cleanStroke(stroke, as: .ellipse(center: CGPoint(x: 200, y: 200), radii: CGSize(width: a, height: b), rotation: t))
    #expect(oval.points.count > 100)
    for p in oval.points {
        let (dx, dy) = (Double(p.x) - 200, Double(p.y) - 200)
        let (u, w) = (dx * cos(t) + dy * sin(t), -dx * sin(t) + dy * cos(t))
        #expect(abs((u * u / (a * a) + w * w / (b * b)).squareRoot() - 1) < 0.01)
    }

    // Huge shapes stay bounded.
    let line = ShapeRecognizer.cleanStroke(stroke, as: .line(from: .zero, to: CGPoint(x: 10_000_000, y: 0)))
    #expect(line.points.count <= ShapeRecognizer.maxTracePoints + 2)
    let big = ShapeRecognizer.cleanStroke(stroke, as: .ellipse(center: .zero, radii: CGSize(width: 1e7, height: 1e7), rotation: 0))
    #expect(big.points.count <= ShapeRecognizer.maxTracePoints + 722)

    // Recognise and clean in one go.
    var rng = SplitMix64(seed: 1)
    let circle = Stroke(tool: .pen, color: .black, width: 2, points: noisy(around((300, 300), 80, 64), &rng))
    let snapped = try #require(ShapeRecognizer.snap(circle))
    #expect(snapped.id == circle.id)
    #expect(snapped.points.allSatisfy { abs(hypot(Double($0.x) - 300, Double($0.y) - 300) - 80) < 3 })
    #expect(ShapeRecognizer.snap(Stroke(tool: .pen, color: .black, width: 2, points: [StrokePoint(x: 0, y: 0)])) == nil)
}

@Test func holdingAHighlightStraightensIt() {
    // A wavy line, 200 wide, that ends 40 lower: no shape on its own.
    let wave = (0...50).map { i in
        StrokePoint(x: Float(i) * 4, y: 40 * Float(i) / 50 + 9 * sin(Float(i) / 3), timeOffset: Float(i) / 60)
    }
    guard case .line(let from, let to)? = ShapeRecognizer.recognizeHighlight(wave) else { Issue.record("no line"); return }
    #expect(abs(from.x) < 1 && abs(to.x - 200) < 1)
    #expect(abs(to.y - CGFloat(wave[50].y)) < 1)
    // A ring around a word stays a ring.
    let ring = (0...60).map { i in
        let angle = Float(i) / 60 * 2 * Float.pi
        return StrokePoint(x: 100 + 80 * cos(angle), y: 100 + 30 * sin(angle), timeOffset: Float(i) / 60)
    }
    guard case .ellipse? = ShapeRecognizer.recognizeHighlight(ring) else { Issue.record("no ellipse"); return }
    #expect(ShapeRecognizer.recognizeHighlight(Array(wave.prefix(2))) == nil, "a dot")
}
