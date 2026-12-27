import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import MarginCore

// How ink looks up close, checked on the renderer itself (no simulator). 800 % on a 13-inch iPad is about 26 pixels
// per page point, so an error of 0.04 pt is one pixel.

/// Joined-up loops with changing pressure; `gap` is roughly the distance between samples (a slow pen: under 1 pt, a fast one: 8 pt or more).
private func loops(_ tool: InkTool, _ style: PenStyle = .fountain, width: Float, gap: Float) -> Stroke {
    let count = Int(420 / gap)
    return Stroke(tool: tool, color: tool == .highlighter ? .highlighterYellow : .black, width: width, points: (0...count).map { i in
        let t = Float(i) / Float(count), a = t * 6 * .pi
        return StrokePoint(x: 20 + t * 160 + 16 * sin(a), y: 60 - 20 * (1 - cos(a)), pressure: 0.6 + 0.4 * sin(a * 0.7))
    }, penStyle: style)
}
/// A wave: unlike loops it keeps changing its bending direction.
private func wave(_ tool: InkTool, _ style: PenStyle = .fountain, width: Float, gap: Float, height: Float = 6, length: Float = 30) -> Stroke {
    let count = Int(120 / gap)
    return Stroke(tool: tool, color: .black, width: width, points: (0...count).map { i in
        let x = 120 * Float(i) / Float(count), a = x / length * 2 * .pi
        return StrokePoint(x: 20 + x, y: 40 + height * sin(a), pressure: 0.6 + 0.4 * sin(a * 0.7))
    }, penStyle: style)
}
/// (name, stroke): every pen but the highlighter (CoreGraphics builds its outline), thin and thick, slow and fast.
private var strokes: [(String, Stroke)] {
    pens.filter { $0.0 != .highlighter }.flatMap { tool, style in
        [Float(1), 6].flatMap { width in [Float(0.8), 3, 10].flatMap { gap in
            [("loops", loops(tool, style, width: width, gap: gap)), ("wave", wave(tool, style, width: width, gap: gap)),
             ("ripple", wave(tool, style, width: width, gap: min(gap, 3), height: 1.3, length: 12))]
                .map { ("\($0.0) \(tool) \(style), width \(width), \(gap) pt between samples", $0.1) }
        } }
    }
}
private let pens: [(InkTool, PenStyle)] = [(.pen, .fountain), (.pen, .ball), (.pen, .brush), (.pencil, .fountain), (.highlighter, .fountain)]

/// The outline as it is drawn: curves cut into pieces far below a pixel, as polygons.
private func polygons(_ path: CGPath) -> [[CGPoint]] {
    var out: [[CGPoint]] = []
    path.flattened(threshold: 0.0005).applyWithBlock { e in
        switch e.pointee.type {
        case .moveToPoint: out.append([e.pointee.points[0]])
        case .addLineToPoint:
            let p = e.pointee.points[0]
            if let last = out[out.count - 1].last, hypot(last.x - p.x, last.y - p.y) > 0.002 { out[out.count - 1].append(p) }
        default: break
        }
    }
    return out
}

@Test func inkHasNoFlatFacetsAt800Percent() {
    for (name, stroke) in strokes {
        // The largest corner of the outline. On a smooth curve it's only what cutting it into pieces leaves (2-4°; straight pieces gave 20-37°).
        var worst: CGFloat = 0
        for polygon in polygons(StrokeGeometry.path(for: stroke)) where polygon.count > 2 {
            for i in 1..<(polygon.count - 1) {
                let a = polygon[i - 1], b = polygon[i], c = polygon[i + 1]
                // Pieces shorter than a pixel can't show a corner.
                guard min(hypot(b.x - a.x, b.y - a.y), hypot(c.x - b.x, c.y - b.y)) > 0.04 else { continue }
                var turn = atan2(c.y - b.y, c.x - b.x) - atan2(b.y - a.y, b.x - a.x)
                if turn > .pi { turn -= 2 * .pi } else if turn < -.pi { turn += 2 * .pi }
                worst = max(worst, abs(turn) * 180 / .pi)
            }
        }
        #expect(worst < 6, "\(name)")
    }
}

/// The outline is the pen's circle moved along the smoothed line: full width everywhere (no dents), nothing outside (no
/// bumps), and inside `Stroke.bounds`, which tiles are culled by.
@Test func inkOutlineKeepsItsWidthEverywhere() {
    for (name, stroke) in strokes {
        let path = StrokeGeometry.path(for: stroke)
        let samples = StrokeGeometry.smoothedSamples(stroke.points[...], tool: stroke.tool, width: stroke.width, fromStart: true, penStyle: stroke.penStyle)
        #expect(stroke.bounds.insetBy(dx: -0.05, dy: -0.05).contains(path.boundingBoxOfPath), "\(name)")
        var dents = 0
        for i in 1..<(samples.count - 1) {
            let s = samples[i], dx = samples[i + 1].p.x - samples[i - 1].p.x, dy = samples[i + 1].p.y - samples[i - 1].p.y
            let reach = (s.r - 0.1) / hypot(dx, dy)
            for side in [reach, -reach] where s.r > 0.1 && !path.contains(CGPoint(x: s.p.x - dy * side, y: s.p.y + dx * side)) { dents += 1 }
        }
        #expect(dents == 0, "\(name)")
        // How far each outline point is from the nearest piece of the line, less the radius there.
        let bump = polygons(path).joined().enumerated().filter { $0.offset % 5 == 0 }.map { _, q in
            zip(samples, samples.dropFirst()).map { a, b -> CGFloat in
                let dx = b.p.x - a.p.x, dy = b.p.y - a.p.y
                let t = min(1, max(0, ((q.x - a.p.x) * dx + (q.y - a.p.y) * dy) / (dx * dx + dy * dy)))
                return hypot(q.x - a.p.x - t * dx, q.y - a.p.y - t * dy) - a.r - t * (b.r - a.r)
            }.min()!
        }.max()!
        #expect(bump < 0.25, "\(name)")
    }
}

/// Pressure that rises faster than the pen moves (the dot of an i): the bigger circle is whole.
@Test func aDotWithRisingPressureHasNoNotch() {
    for points in [[(0, 0, 0.05), (0.08, 0.02, 0.2), (0.15, 0.05, 0.45), (0.22, 0.06, 0.6)], [(0, 0, 0), (0.5, 0, 1)], [(0, 0, 1), (0.5, 0, 0)]] {
        let points = points.map { StrokePoint(x: Float($0.0), y: Float($0.1), pressure: Float($0.2)) }
        let path = StrokeGeometry.path(for: Stroke(tool: .pen, color: .black, width: 6, points: points))
        for p in points {
            let r = StrokeGeometry.radius(tool: .pen, width: 6, pressure: p.pressure) - 0.06
            for k in 0..<24 {
                let a = CGFloat(k) / 24 * 2 * .pi
                #expect(path.contains(CGPoint(x: CGFloat(p.x) + r * cos(a), y: CGFloat(p.y) + r * sin(a))), "\(points.count) points, \(p.pressure), \(k)")
            }
        }
    }
}

/// While writing, `CanvasLayers` shows settled pieces and a tip. Together they are the saved stroke, so nothing moves at pen-up.
@Test func liveInkIsTheSavedStroke() throws {
    for (name, stroke) in strokes where stroke.penStyle != .fountain || stroke.tool == .pen {
        let points = stroke.points, saved = StrokeGeometry.path(for: stroke)
        var pieces: [CGPath] = [], ink = LiveInk()
        func piece(_ range: ArraySlice<StrokePoint>, settled: Bool) {
            pieces.append(StrokeGeometry.segmentPath(points: range, tool: stroke.tool, width: stroke.width, penStyle: stroke.penStyle, settled: settled))
        }
        for start in stride(from: 0, to: points.count, by: 4) {   // a frame brings a few samples
            let drawn = ink.settled.count
            ink.add(Array(points[start..<min(points.count, start + 4)]))
            if ink.settled.count > max(drawn, 1) { piece(ink.settled[max(0, drawn - 2)...], settled: true) }
        }
        piece(([ink.settled[0]] + ink.settled.suffix(2) + ink.tail())[1...], settled: false)
        // Both drawn at 400 % (13 pixels per point): nowhere full ink in one and almost none in the other, so no edge moves by a
        // pixel. (Thinning may move it by 0.03 pt, and it thins the short live pieces less.)
        func coverage(_ paths: [CGPath]) throws -> [UInt8] {
            let width = 500, height = 700
            var pixels = [UInt8](repeating: 0, count: width * height)
            try pixels.withUnsafeMutableBytes { bytes in
                let ctx = try #require(CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                                 space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
                ctx.scaleBy(x: 13, y: 13); ctx.translateBy(x: -12, y: -15)
                ctx.setFillColor(gray: 1, alpha: 1)
                for path in paths { ctx.addPath(path); ctx.fillPath() }
            }
            return pixels
        }
        let a = try coverage([saved]), b = try coverage(pieces)
        #expect(a.contains(255), "\(name)")
        let moved = zip(a, b).reduce(0) { $0 + (($1.0 == 255 && $1.1 < 64) || ($1.1 == 255 && $1.0 < 64) ? 1 : 0) }
        #expect(moved == 0, "\(moved) pixels change at pen-up: \(name)")
    }
}

/// The samples of a pen with a coarse position: `exact`, rounded to a grid of `grid` page points, with a little jitter.
private func recorded(_ exact: [CGPoint], grid: CGFloat = 0.3) -> [StrokePoint] {
    var seed: UInt32 = 7
    func jitter() -> CGFloat { seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5; return CGFloat(seed % 1000) / 1000 * 0.06 - 0.03 }
    return exact.map { StrokePoint(x: Float((($0.x + jitter()) / grid).rounded() * grid), y: Float((($0.y + jitter()) / grid).rounded() * grid)) }
}

/// The samples `LiveInk` hands out are exactly the ones the saved stroke is drawn from, however they arrive, and a settled one never changes.
@Test func liveInkSettlesOnTheSavedSamples() {
    let clean = (0..<90).map { (i: Int) -> CGPoint in
        let t = CGFloat(i), angle = t * 0.15, x = 60 + t * 0.2
        return CGPoint(x: x + 4 * cos(angle), y: 60 + 4 * sin(angle))
    }
    var shaky = recorded(clean)
    shaky.insert(shaky[20], at: 21); shaky.insert(StrokePoint(x: .nan, y: 5), at: 40)
    func distinct(_ points: [StrokePoint]) -> [StrokePoint] {
        points.reduce(into: []) { if StrokeGeometry.isDistinct($1, after: $0.last) { $0.append($1) } }
    }
    for count in [1, 2, 3, 7, 13, shaky.count] {
        let points = Array(shaky[..<count])
        var ink = LiveInk(), next = 0, turn = 0
        while next < count {
            let batch = [0, 1, 3, 0, 7, 2, 5][turn % 7]; turn += 1
            let before = ink.settled, end = min(count, next + batch)
            ink.add(Array(points[next..<end])); next = end
            #expect(ink.settled.starts(with: before), "\(count) samples")
            #expect(distinct(ink.settled + ink.tail()) == distinct(StrokeGeometry.steadied(Array(points[..<end]))), "\(end) of \(count) samples")
        }
    }
    let saved = Stroke(tool: .pen, color: .black, width: 2, points: shaky)
    #expect(StrokeGeometry.steadied(shaky) != distinct(shaky))
    #expect(StrokeGeometry.path(for: saved) == StrokeGeometry.segmentPath(points: StrokeGeometry.steadied(shaky)[...], tool: .pen, width: 2))
}

/// THE-144: the rounding and jitter of the samples must not show as lumps. Goes along the drawn line and compares its direction
/// with that of the line the pen really made.
@Test func roundedSamplesDrawACleanLine() {
    for gap in [0.3, 0.6, 1] {
        let line = (0...Int(24 / gap)).map { CGPoint(x: 20 + CGFloat($0) * gap * 0.45, y: 20 + CGFloat($0) * gap * 0.89) }
        let circle = (0...Int(50 / gap)).map { CGPoint(x: 60 + 10 * cos(CGFloat($0) * gap / 10), y: 60 + 10 * sin(CGFloat($0) * gap / 10)) }
        for (name, exact, center) in [("line", line, nil), ("circle", circle, CGPoint(x: 60, y: 60))] {
            let samples = StrokeGeometry.smoothedSamples(recorded(exact)[...], tool: .pen, width: 2, fromStart: true)
            var sum: CGFloat = 0, length: CGFloat = 0
            for (a, b) in zip(samples, samples.dropFirst()) {
                let d = CGPoint(x: b.p.x - a.p.x, y: b.p.y - a.p.y), step = hypot(d.x, d.y)
                let along = center.map { atan2(a.p.x + d.x / 2 - $0.x, -(a.p.y + d.y / 2 - $0.y)) } ?? atan2(0.89, 0.45)
                let off = remainder(atan2(d.y, d.x) - along, 2 * .pi) * 180 / .pi
                sum += off * off * step; length += step
            }
            let wobble = (sum / length).squareRoot()
            #expect(wobble < 4, "\(name), \(gap) pt between samples: \(wobble)° off on average")   // without steadying 5-10° at 0.3 and 0.6 pt
        }
    }
}

/// Steadying is small and only for drawing: the ends stay, nothing moves far, small letters keep their size, fast strokes with
/// samples further apart are untouched, and the corners of shapes (a sample every 2 pt) stay sharp.
@Test func steadyingKeepsTheShape() {
    for (name, stroke) in strokes {
        let steady = StrokeGeometry.steady(stroke.points)
        #expect(steady.first == stroke.points.first && steady.last == stroke.points.last, "\(name)")
        let moved = zip(steady, stroke.points).map { hypot($0.x - $1.x, $0.y - $1.y) }.max()!
        #expect(moved <= StrokeGeometry.steadyLimit + 0.001, "\(name)")
    }
    let shaky = recorded((0...200).map { CGPoint(x: 60 + 4 * cos(CGFloat($0) * 0.1), y: 60 + 4 * sin(CGFloat($0) * 0.1)) })
    #expect(Stroke.bounds(of: shaky, width: 2).contains(Stroke.bounds(of: StrokeGeometry.steady(shaky), width: 2)))
    func corner(_ gap: Float) -> [StrokePoint] { stride(from: -6 * gap, through: 6 * gap, by: gap).map { StrokePoint(x: 20 + min(0, $0), y: 20 + max(0, $0)) } }
    #expect(StrokeGeometry.steady(corner(4)) == corner(4))
    for (a, b) in zip(StrokeGeometry.steady(corner(2)), corner(2)) { #expect(hypot(a.x - b.x, a.y - b.y) < 0.1) }
    let letter = (0...30).map { StrokePoint(x: 2 * cos(Float($0) * 0.2), y: 2 * sin(Float($0) * 0.2)) }   // an "o" 4 pt high
    for p in StrokeGeometry.steady(letter) { #expect(abs(hypot(p.x, p.y) - 2) < 0.1) }
}

/// With `MARGIN_INK_SHEET=<folder>`: one picture per pen, thin and thick, slow and fast, at 25 % to 800 %, light and dark.
@Test func inkSheet() throws {
    guard let folder = ProcessInfo.processInfo.environment["MARGIN_INK_SHEET"] else { return }
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    for (tool, style) in pens {
        for width: Float in [1, 6] {
            for gap: Float in [0.8, 10] {
                for dark in [false, true] {
                    let cell = 420, zooms: [CGFloat] = [0.25, 1, 2, 8]
                    let ctx = try #require(CGContext(data: nil, width: cell * zooms.count, height: cell, bitsPerComponent: 8, bytesPerRow: 0,
                                                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                    var stroke = loops(tool, style, width: tool == .highlighter ? width * 3 : width, gap: gap)
                    if dark { stroke.color = .white }
                    let page = PageInfo(size: PageSize(width: 2000, height: 2000), paper: PaperStyle(pattern: .blank, backgroundColor: dark ? .black : .white))
                    for (i, zoom) in zooms.enumerated() {
                        ctx.saveGState()
                        ctx.clip(to: CGRect(x: i * cell, y: 0, width: cell - 4, height: cell))
                        let scale = zoom * 3.3
                        // Up close: the top of the second loop.
                        let origin = zoom == 8 ? CGPoint(x: 38, y: 14) : .zero
                        ctx.translateBy(x: CGFloat(i * cell), y: CGFloat(cell))
                        ctx.scaleBy(x: scale, y: -scale)
                        ctx.translateBy(x: -origin.x, y: -origin.y)
                        PageRenderer.draw(page: page, content: PageContent(pageID: page.id, elements: [.stroke(stroke)]), in: ctx,
                                          rect: CGRect(x: 0, y: 0, width: 2000, height: 2000), image: { _ in nil })
                        ctx.restoreGState()
                    }
                    let name = "\(tool)-\(style)-w\(Int(width))-\(gap < 1 ? "slow" : "fast")\(dark ? "-dark" : "").png"
                    let file = try #require(CGImageDestinationCreateWithURL(URL(filePath: folder).appending(path: name) as CFURL, "public.png" as CFString, 1, nil))
                    CGImageDestinationAddImage(file, try #require(ctx.makeImage()), nil)
                    #expect(CGImageDestinationFinalize(file))
                }
            }
        }
    }
}
