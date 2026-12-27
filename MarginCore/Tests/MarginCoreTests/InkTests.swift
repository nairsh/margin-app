import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

private func line(from a: CGPoint, to b: CGPoint, count: Int, tool: InkTool = .pen, width: Float = 4) -> Stroke {
    let pts = (0..<count).map { i -> StrokePoint in
        let t = count > 1 ? Float(i) / Float(count - 1) : 0
        return StrokePoint(x: Float(a.x) + Float(b.x - a.x) * t, y: Float(a.y) + Float(b.y - a.y) * t, pressure: 1)
    }
    return Stroke(tool: tool, color: .inkBlue, width: width, points: pts)
}

private func strokes(of elements: [CanvasElement]) -> [Stroke] {
    elements.compactMap { if case .stroke(let s) = $0 { s } else { nil } }
}

// MARK: Stroke model

@Test func separateInkLayerLeavesPDFBackgroundVisible() throws {
    let context = try #require(CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 400,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let page = PageInfo(size: PageSize(width: 100, height: 100))
    let stroke = line(from: CGPoint(x: 20, y: 50), to: CGPoint(x: 80, y: 50), count: 2, width: 6)
    PageRenderer.draw(page: page, content: PageContent(pageID: page.id, elements: [.stroke(stroke)]), in: context,
        rect: CGRect(x: 0, y: 0, width: 100, height: 100), image: { _ in nil }, drawBackground: false)
    let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    #expect(data[3] == 0) // Paper must not cover the independent PDF layer.
    #expect(data[(50 * 100 + 50) * 4 + 3] == 255) // Ink is still drawn.
}

@Test func boundsUpdateWhenWidthChanges() {
    var s = line(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 20, y: 10), count: 2, width: 2)
    #expect(s.bounds == CGRect(x: 9, y: 9, width: 12, height: 2))
    s.width = 10
    #expect(s.bounds == CGRect(x: 5, y: 5, width: 20, height: 10))
}

@Test func nanPointsDoNotPoisonBoundsOrEquality() throws {
    let s = Stroke(tool: .pen, color: .black, width: 2, points: [
        StrokePoint(x: 0, y: 0), StrokePoint(x: .nan, y: 5), StrokePoint(x: 10, y: 0),
    ])
    #expect(s.bounds == CGRect(x: -1, y: -1, width: 12, height: 2))
    #expect(s.bounds == (try JSONDecoder().decode(Stroke.self, from: JSONEncoder().encode(s))).bounds)
    let path = StrokeGeometry.path(for: s).boundingBoxOfPath
    #expect(path.minX.isFinite && path.width > 10)
}

// MARK: Geometry

@Test func degenerateStrokesProduceSaneOutlines() {
    #expect(StrokeGeometry.path(for: Stroke(tool: .pen, color: .black, width: 4, points: [])).isEmpty)

    // One point = round dot of the pressure radius.
    let dot = StrokeGeometry.path(for: Stroke(tool: .pen, color: .black, width: 4, points: [StrokePoint(x: 10, y: 10)]))
    #expect(dot.boundingBoxOfPath.equalTo(CGRect(x: 8, y: 8, width: 4, height: 4)))

    // Repeated points collapse to a dot too.
    let same = StrokeGeometry.path(for: Stroke(tool: .pen, color: .black, width: 4,
                                               points: Array(repeating: StrokePoint(x: 10, y: 10), count: 5)))
    #expect(same.boundingBoxOfPath.equalTo(dot.boundingBoxOfPath))

    // Two points: round caps reach past both ends (proves arc direction), and fill is inside.
    let two = StrokeGeometry.path(for: line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 0), count: 2))
    let box = two.boundingBoxOfPath
    #expect(abs(box.minX + 2) < 0.01 && abs(box.maxX - 102) < 0.01 && abs(box.height - 4) < 0.01)
    #expect(two.contains(CGPoint(x: 50, y: 1.5)) && two.contains(CGPoint(x: -1.5, y: 0)))
    #expect(!two.contains(CGPoint(x: 50, y: 2.5)))

    // Highlighter: flat ends, constant width, stays inside Stroke.bounds.
    let hl = line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 0), count: 2, tool: .highlighter, width: 20)
    let hlBox = StrokeGeometry.path(for: hl).boundingBoxOfPath
    #expect(abs(hlBox.minX) < 0.01 && abs(hlBox.height - 20) < 0.01)
    #expect(hl.bounds.contains(hlBox))
}

@Test func outlineHasNoHolesOnLoopsAndHairpins() {
    // A circle, then a hairpin back along itself: every centreline point must be filled.
    var pts = (0...60).map { i -> StrokePoint in
        let a = Float(i) / 60 * 2 * .pi
        return StrokePoint(x: 50 + 30 * cos(a), y: 50 + 30 * sin(a), pressure: 0.2 + 0.8 * Float(i % 7) / 7)
    }
    pts += [StrokePoint(x: 90, y: 50), StrokePoint(x: 60, y: 50.5), StrokePoint(x: 95, y: 51)]
    let stroke = Stroke(tool: .pen, color: .black, width: 6, points: pts)
    let path = StrokeGeometry.path(for: stroke)
    for p in StrokeGeometry.smoothedSamples(pts[...], tool: .pen, width: 6, fromStart: true) {
        #expect(path.contains(p.p, using: .winding))
    }
    #expect(stroke.bounds.contains(path.boundingBoxOfPath.insetBy(dx: 0.01, dy: 0.01)))
}

@Test func pressureChangesWidth() {
    let light = Stroke(tool: .pen, color: .black, width: 10, points: [StrokePoint(x: 0, y: 0, pressure: 0), StrokePoint(x: 50, y: 0, pressure: 0)])
    let heavy = Stroke(tool: .pen, color: .black, width: 10, points: [StrokePoint(x: 0, y: 0, pressure: 1), StrokePoint(x: 50, y: 0, pressure: 1)])
    #expect(abs(StrokeGeometry.path(for: light).boundingBoxOfPath.height - 3.5) < 0.01)
    #expect(abs(StrokeGeometry.path(for: heavy).boundingBoxOfPath.height - 10) < 0.01)
    let pencil = Stroke(tool: .pencil, color: .black, width: 10, points: heavy.points)
    #expect(StrokeGeometry.path(for: pencil).boundingBoxOfPath.height < 10)
}

@Test func liveSegmentsContinueTheFullCurve() {
    let pts = [StrokePoint(x: 0, y: 0), StrokePoint(x: 10, y: 0), StrokePoint(x: 20, y: 10), StrokePoint(x: 30, y: 10)]
    // Not the stroke start: begins at the midpoint of the first two points (15, 5).
    let tail = StrokeGeometry.segmentPath(points: pts[1...], tool: .pen, width: 2)
    #expect(abs(tail.boundingBoxOfPath.minX - 14) < 0.5)
    // Settled: ends at the midpoint before the last point (25, 10), where the next piece begins.
    #expect(abs(StrokeGeometry.segmentPath(points: pts[1...], tool: .pen, width: 2, settled: true).boundingBoxOfPath.maxX - 26) < 0.01)
    // Stroke start: begins at the first point.
    let head = StrokeGeometry.segmentPath(points: pts[0...1], tool: .pen, width: 2)
    #expect(abs(head.boundingBoxOfPath.minX + 1) < 0.01)

    let dirty = StrokeGeometry.dirtyRect(points: pts[2...], width: 2)
    #expect(dirty == CGRect(x: 18, y: 8, width: 14, height: 4))
    #expect(StrokeGeometry.dirtyRect(points: [], width: 2).isNull)
}

// MARK: Erasing and selection

@Test func strokeEraserHitTest() {
    let s = line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 0), count: 2, width: 4)
    let other = line(from: CGPoint(x: 0, y: 200), to: CGPoint(x: 100, y: 200), count: 10)
    let elements: [CanvasElement] = [.stroke(s), .stroke(other), .text(TextElement(frame: CGRect(x: 0, y: 0, width: 10, height: 10), text: "t"))]

    // Eraser path crosses the segment between its two points.
    #expect(PageEditing.strokeIDs(hitBy: [CGPoint(x: 50, y: -20), CGPoint(x: 50, y: 20)], radius: 1, in: elements) == [s.id])
    // Single tap within radius + half width.
    #expect(PageEditing.strokeIDs(hitBy: [CGPoint(x: 50, y: 6)], radius: 4.5, in: elements) == [s.id])
    // Just out of reach, and empty input.
    #expect(PageEditing.strokeIDs(hitBy: [CGPoint(x: 50, y: 8)], radius: 4.5, in: elements).isEmpty)
    #expect(PageEditing.strokeIDs(hitBy: [], radius: 10, in: elements).isEmpty)
}

@Test func strokeEraserFollowsDrawnCurveNotRawPoints() {
    // Sparse V: smoothing turns the raw vertex (200, 140) into a U whose bottom is near (200, 115).
    let s = Stroke(tool: .pen, color: .inkRed, width: 6, points: [
        StrokePoint(x: 150, y: 40), StrokePoint(x: 200, y: 140), StrokePoint(x: 250, y: 40),
    ])
    #expect(PageEditing.strokeIDs(hitBy: [CGPoint(x: 200, y: 115)], radius: 5, in: [.stroke(s)]) == [s.id])
    #expect(PageEditing.strokeIDs(hitBy: [CGPoint(x: 200, y: 140)], radius: 5, in: [.stroke(s)]).isEmpty)
}

@Test func pixelEraseSplitsStrokeIntoTwo() {
    for count in [101, 2] { // dense stroke, and a 2-point line erased mid-segment
        let s = line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 0), count: count, width: 2)
        let pieces = PageEditing.pixelErase(stroke: s, eraserPoints: [CGPoint(x: 50, y: -10), CGPoint(x: 50, y: 10)], radius: 5)
        #expect(pieces.count == 2)
        #expect(Set(pieces.map(\.id)).count == 2 && !pieces.contains { $0.id == s.id })
        #expect(pieces.allSatisfy { $0.tool == s.tool && $0.color == s.color && $0.width == s.width && $0.points.count >= 2 })
        #expect(pieces[0].points.first?.x == 0 && pieces[1].points.last?.x == 100)
        #expect(pieces[0].points.allSatisfy { $0.x < 44 } && pieces[1].points.allSatisfy { $0.x > 56 })
        if count == 2 { #expect(pieces.allSatisfy { $0.points.count == 2 }) } // no interior filler points kept
    }

    // A sparse V is drawn as a U whose bottom is near (200, 115): erasing there cuts it in two (ADR-022).
    let v = Stroke(tool: .pen, color: .inkRed, width: 6, points: [
        StrokePoint(x: 150, y: 40), StrokePoint(x: 200, y: 140), StrokePoint(x: 250, y: 40),
    ])
    #expect(PageEditing.pixelErase(stroke: v, eraserPoints: [CGPoint(x: 200, y: 115)], radius: 5).count == 2)
    #expect(PageEditing.pixelErase(stroke: v, eraserPoints: [CGPoint(x: 200, y: 140)], radius: 5) == [v]) // raw vertex: no ink there

    let s = line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 0), count: 11)
    #expect(PageEditing.pixelErase(stroke: s, eraserPoints: [CGPoint(x: 50, y: 50)], radius: 5) == [s]) // untouched
    #expect(PageEditing.pixelErase(stroke: s, eraserPoints: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0)], radius: 5).isEmpty)
    let dot = Stroke(tool: .pen, color: .black, width: 2, points: [StrokePoint(x: 5, y: 5)])
    #expect(PageEditing.pixelErase(stroke: dot, eraserPoints: [CGPoint(x: 5, y: 6)], radius: 2).isEmpty)
    #expect(PageEditing.pixelErase(stroke: dot, eraserPoints: [CGPoint(x: 50, y: 50)], radius: 2) == [dot])
}

@Test func pixelErasePiecesStayOnTheDrawnCurve() {
    // Sparse zig-zag with varying pressure.
    let raw = [StrokePoint(x: 0, y: 0, pressure: 0.2), StrokePoint(x: 40, y: 60, pressure: 1), StrokePoint(x: 80, y: 0, pressure: 0.5),
               StrokePoint(x: 120, y: 60, pressure: 0.9), StrokePoint(x: 160, y: 0, pressure: 0.3)]
    let s = Stroke(tool: .pen, color: .black, width: 4, points: raw)
    let curve = PageEditing.segments(StrokeGeometry.smoothedSamples(raw[...], tool: .pen, width: 4, fromStart: true).map(\.p))
    let pieces = PageEditing.pixelErase(stroke: s, eraserPoints: [CGPoint(x: 80, y: -10), CGPoint(x: 80, y: 40)], radius: 4)
    #expect(pieces.count == 2)
    for p in pieces.flatMap(\.points) {
        let c = CGPoint(x: CGFloat(p.x), y: CGFloat(p.y))
        #expect(curve.map { PageEditing.distance(c, $0) }.min()! <= 0.01)
    }

    // The pen style's radius is used: at low pressure a ball pen (full width) is reached where a fountain pen is thin.
    let light = (0...20).map { StrokePoint(x: Float($0) * 5, y: 0, pressure: 0.1) }
    let eraser = [CGPoint(x: 50, y: 4.5)]
    #expect(PageEditing.pixelErase(stroke: Stroke(tool: .pen, color: .black, width: 10, points: light, penStyle: .ball), eraserPoints: eraser, radius: 2).count == 2)
    let fountain = Stroke(tool: .pen, color: .black, width: 10, points: light, penStyle: .fountain)
    #expect(PageEditing.pixelErase(stroke: fountain, eraserPoints: eraser, radius: 2) == [fountain])

    // A dense stroke's pieces stay about as dense as the input.
    let dense = line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 30), count: 200)
    let densePieces = PageEditing.pixelErase(stroke: dense, eraserPoints: [CGPoint(x: 50, y: 15)], radius: 3)
    #expect(densePieces.count == 2)
    #expect(densePieces.map(\.points.count).reduce(0, +) <= 2 * dense.points.count + 2)
}

@Test func lassoSelectsMostlyInsideStrokesAndCentres() {
    let lasso = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 100), CGPoint(x: 0, y: 100)]
    let inside = line(from: CGPoint(x: 10, y: 50), to: CGPoint(x: 90, y: 50), count: 10)
    let mostly = line(from: CGPoint(x: 10, y: 20), to: CGPoint(x: 130, y: 20), count: 12)   // 8 of 12 inside
    let barely = line(from: CGPoint(x: 80, y: 80), to: CGPoint(x: 200, y: 80), count: 12)   // 2 of 12 inside
    let partly = line(from: CGPoint(x: 50, y: 40), to: CGPoint(x: 250, y: 40), count: 12)  // 3 of 12: part of a long line
    let text = TextElement(frame: CGRect(x: 60, y: 60, width: 80, height: 20), text: "in") // centre (100,70) on edge
    let textIn = TextElement(frame: CGRect(x: 20, y: 20, width: 20, height: 20), text: "in")
    let image = ImageElement(frame: CGRect(x: 90, y: 90, width: 100, height: 100), assetID: "a")
    let ids = PageEditing.elementIDs(insideLasso: lasso, in: [.stroke(inside), .stroke(mostly), .stroke(barely), .stroke(partly),
                                                               .text(text), .text(textIn), .image(image)])
    #expect(Set(ids) == [inside.id, mostly.id, partly.id, textIn.id])
    #expect(PageEditing.elementIDs(insideLasso: [.zero, CGPoint(x: 1, y: 1)], in: [.stroke(inside)]).isEmpty)
}

@Test func handleScaleMeasuresTheDragFromTheAnchor() {
    let anchor = CGPoint(x: 0, y: 0), corner = CGPoint(x: 30, y: 40)   // 50 pt away
    #expect(PageEditing.handleScale(corner: corner, draggedTo: corner, anchor: anchor) == 1)
    #expect(PageEditing.handleScale(corner: corner, draggedTo: CGPoint(x: 60, y: 80), anchor: anchor) == 2)
    // A drag far past the anchor clamps instead of exploding the ink.
    #expect(PageEditing.handleScale(corner: corner, draggedTo: CGPoint(x: -600, y: -800), anchor: anchor) == 10)
    #expect(PageEditing.handleScale(corner: corner, draggedTo: anchor, anchor: anchor) == 0.1)
    // A zero-size selection (the corner starts on the anchor) never scales.
    #expect(PageEditing.handleScale(corner: anchor, draggedTo: CGPoint(x: 50, y: 50), anchor: anchor) == 1)
    let nan = PageEditing.handleScale(corner: corner, draggedTo: CGPoint(x: CGFloat.nan, y: 0), anchor: anchor)
    #expect(nan == 1)
}

@Test func aSelectionCarriesLinksWithinItsPadding() {
    let bounds = CGRect(x: 100, y: 100, width: 50, height: 50)
    func link(_ x: CGFloat, _ y: CGFloat) -> PageLink {
        PageLink(rect: CGRect(x: x, y: y, width: 10, height: 10), target: LinkTarget(notebookID: UUID()))
    }
    // Centres inside bounds padded 5 pt carry; the rest stay.
    let inside = link(110, 110)          // centre (115,115)
    let edge = link(92, 110)             // centre (97,115): inside the 5 pt padding
    let outside = link(80, 80)           // centre (85,85)
    #expect([inside, edge, outside].map { PageEditing.isCarried($0, by: bounds) } == [true, true, false])
    #expect(!PageEditing.isCarried(inside, by: .null))
}

@Test func moveAndScaleKeepIDs() {
    let s = line(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 20, y: 10), count: 2, width: 2)
    let t = TextElement(frame: CGRect(x: 0, y: 0, width: 10, height: 10), text: "t", fontSize: 10)
    let moved = PageEditing.translate([.stroke(s), .text(t)], dx: 5, dy: -5)
    #expect(moved.map(\.id) == [s.id, t.id])
    #expect(strokes(of: moved)[0].bounds == s.bounds.offsetBy(dx: 5, dy: -5))

    let scaled = PageEditing.scale([.stroke(s), .text(t)], by: 2, around: CGPoint(x: 10, y: 10))
    #expect(scaled.map(\.id) == [s.id, t.id])
    let st = strokes(of: scaled)[0]
    #expect(st.points.map(\.x) == [10, 30] && st.width == 4)
    if case .text(let tt) = scaled[1] { #expect(tt.frame == CGRect(x: -10, y: -10, width: 20, height: 20) && tt.fontSize == 20) }
    for bad in [0, .nan, .infinity] as [CGFloat] {
        #expect(strokes(of: PageEditing.scale([.stroke(s)], by: bad, around: .zero)) == [s])
    }
}

// MARK: Rendering

@Test func thumbnailHasRightSizeAndInk() throws {
    let page = PageInfo(size: .a4, paper: .blank)
    let s = line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 595, y: 841), count: 50, width: 20)
    let content = PageContent(pageID: page.id, elements: [
        .stroke(s),
        .text(TextElement(frame: CGRect(x: 20, y: 20, width: 200, height: 40), text: "Hello")),
        .image(ImageElement(frame: CGRect(x: 300, y: 100, width: 100, height: 100), assetID: "missing")),
    ])
    let img = try #require(PageRenderer.thumbnail(page: page, content: content, maxPixelSize: 200))
    #expect(img.height == 200 && img.width == Int((595.28 * 200 / 841.89).rounded(.up)))

    // Read back pixels: some must differ from white paper.
    let w = img.width, h = img.height
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = try #require(CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    let inked = stride(from: 0, to: px.count, by: 4).filter { px[$0] < 200 || px[$0 + 1] < 200 }.count
    #expect(inked > 100)
    // Top-left corner pixel sits on the stroke (page origin is top-left). Row 0 in memory is the top.
    #expect(px[2] > 150 && px[0] < 100) // blue ink
    // Bottom-left corner is paper.
    let bl = (h - 1) * w * 4
    #expect(px[bl] == 255 && px[bl + 1] == 255 && px[bl + 2] == 255)
    // Last column is fully covered by the page (shorter side is rounded up).
    #expect(px[(w - 1) * 4 + 3] == 255 && px[bl + (w - 1) * 4 + 3] == 255)
}

private func subpathCount(_ path: CGPath) -> Int {
    var n = 0
    path.applyWithBlock { if $0.pointee.type == .moveToPoint { n += 1 } }
    return n
}

@Test func paperPatternLineCounts() {
    let a4 = CGSize(width: 595.28, height: 841.89)
    let full = CGRect(origin: .zero, size: a4)
    // Lined: rows every 24pt starting below a 3-row header (72pt): 72...840 = 33 lines.
    #expect(subpathCount(PageRenderer.patternPath(.lined, pageSize: a4, rect: full)) == 33)
    // Grid: 35 horizontal (24...840) + 24 vertical (24...576).
    #expect(subpathCount(PageRenderer.patternPath(PaperStyle(pattern: .grid), pageSize: a4, rect: full)) == 59)
    #expect(subpathCount(PageRenderer.patternPath(PaperStyle(pattern: .dotted), pageSize: a4, rect: full)) == 35 * 24)
    #expect(PageRenderer.patternPath(.blank, pageSize: a4, rect: full).isEmpty)
    // Culling: a 50pt tall strip only gets the rows inside it (120, 144).
    #expect(subpathCount(PageRenderer.patternPath(.lined, pageSize: a4, rect: CGRect(x: 0, y: 100, width: 50, height: 50))) == 2)
    // Silly spacing doesn't hang.
    #expect(PageRenderer.patternPath(PaperStyle(pattern: .grid, spacing: 0), pageSize: a4, rect: full).isEmpty)
}

// MARK: Benchmarks (debug builds are much slower than release; bounds are generous)

private func scribble(seed: Int, count: Int = 40) -> Stroke {
    var rng = SystemRandomNumberGenerator()
    let ox = Float(seed % 50) * 11, oy = Float(seed / 50 % 100) * 8
    let pts = (0..<count).map { i in
        StrokePoint(x: ox + Float(i) * 0.6, y: oy + 4 * sin(Float(i) / 3), pressure: Float.random(in: 0.3...1, using: &rng))
    }
    return Stroke(tool: seed % 10 == 0 ? .highlighter : .pen, color: .black, width: 2, points: pts)
}

private func seconds(_ body: () -> Void) -> Double {
    let start = DispatchTime.now().uptimeNanoseconds
    body()
    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
}

@Test func benchmarkEraserHitTest5000Strokes() {
    let elements = (0..<5000).map { CanvasElement.stroke(scribble(seed: $0)) }
    let eraser = (0..<60).map { CGPoint(x: 20 + Double($0) * 9, y: 100 + 300 * sin(Double($0) / 10)) }
    var hits = 0
    let t = seconds { hits = PageEditing.strokeIDs(hitBy: eraser, radius: 8, in: elements).count }
    print("[bench] eraser hit-test, 5000 strokes x 60-point eraser path: \(String(format: "%.2f", t * 1000)) ms, \(hits) hits")
    #expect(hits > 0)
    #expect(t < 2)
}

@Test func benchmarkRenderPage2000Strokes() throws {
    let page = PageInfo(size: .a4, paper: .lined)
    let content = PageContent(pageID: page.id, elements: (0..<2000).map { .stroke(scribble(seed: $0)) })
    let scale: CGFloat = 2
    let w = Int(page.size.width * scale), h = Int(page.size.height * scale)
    let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.translateBy(x: 0, y: CGFloat(h))
    ctx.scaleBy(x: scale, y: -scale)
    let t = seconds {
        PageRenderer.draw(page: page, content: content, in: ctx, rect: CGRect(x: 0, y: 0, width: page.size.width, height: page.size.height)) { _ in nil }
    }
    print("[bench] render A4 page, 2000 strokes x 40 points, 2x bitmap (\(w)x\(h)): \(String(format: "%.1f", t * 1000)) ms")
    #expect(ctx.makeImage() != nil)
    #expect(t < 5)
}
