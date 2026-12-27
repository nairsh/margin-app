import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

// Dashed and dotted lines, and the tap that opens a line's toolbar (THE-133).

private func line(_ style: LineStyle = .solid, width: Float = 4) -> Stroke {
    var s = DrawnShape.line.stroke(from: CGPoint(x: 20, y: 50), to: CGPoint(x: 220, y: 50), color: .black, width: width)
    s.lineStyle = style
    return s
}

@Test func brokenLinesHaveGapsAndStayAsWide() {
    for style in [LineStyle.dashed, .dotted] {
        let path = StrokeGeometry.path(for: line(style))
        let hits = stride(from: CGFloat(20), to: 220, by: 0.5).map { path.contains(CGPoint(x: $0, y: 50)) }
        #expect(hits.contains(true) && hits.contains(false))
        #expect(abs(path.boundingBoxOfPath.height - 4) < 0.1)
        #expect(line(style).bounds.insetBy(dx: -2, dy: -2).contains(path.boundingBoxOfPath))
    }
    let solid = StrokeGeometry.path(for: line())
    #expect(stride(from: CGFloat(20), to: 220, by: 0.5).allSatisfy { solid.contains(CGPoint(x: $0, y: 50)) })
}

@Test func lineStyleSurvivesEveryFormat() throws {
    for style in LineStyle.allCases {
        for pen in PenStyle.allCases {
            var stroke = line(style)
            stroke.penStyle = pen
            let element = CanvasElement.stroke(stroke)
            #expect(try ElementBlob.decode(ElementBlob.encode(element)) == element)
            #expect(try JSONDecoder().decode(CanvasElement.self, from: JSONEncoder().encode(element)) == element)
            #expect(try ExportFormat.element(ExportFormat.element(element), id: stroke.id, asset: { $0 }) == element)
            guard case .stroke(let copy) = element.withNewID() else { return }
            #expect(copy.lineStyle == style)
        }
    }
    // Solid ink is written as before there were line styles.
    #expect(!String(decoding: try JSONEncoder().encode(line()), as: UTF8.self).contains("lineStyle"))
    #expect(!ElementBlob.same(.stroke(line()), .stroke({ var s = line(); s.lineStyle = .dashed; return s }())))
}

@Test func aTapFindsLinesAndShapesButNoHandwriting() {
    let black = ColorRGBA.black
    for shape in DrawnShape.allCases {
        let s = shape.stroke(from: CGPoint(x: 300, y: 300), to: CGPoint(x: 420, y: 380), color: black, width: 3)
        let on = s.points[s.points.count / 3]
        #expect(LineTap.stroke(at: CGPoint(x: CGFloat(on.x) + 4, y: CGFloat(on.y)), in: [.stroke(s)], reach: 8)?.id == s.id, "\(shape)")
        #expect(LineTap.stroke(at: CGPoint(x: 100, y: 100), in: [.stroke(s)], reach: 8) == nil)
    }
    // A wavy word with a finger: one pressure, uneven steps.
    let word = Stroke(tool: .pen, color: black, width: 3, points: (0..<80).map { i in
        let t = Float(i)
        return StrokePoint(x: 20 + t * 2 + 3 * sin(t * 1.7), y: 50 + 9 * sin(t * 0.8) + 2 * cos(t * 2.3))
    })
    #expect(LineTap.stroke(at: CGPoint(x: CGFloat(word.points[40].x), y: CGFloat(word.points[40].y)), in: [.stroke(word)], reach: 8) == nil)
    // An l is too short to be meant as a line.
    let l = Stroke(tool: .pen, color: black, width: 3, points: [StrokePoint(x: 50, y: 50), StrokePoint(x: 50, y: 72)])
    #expect(LineTap.stroke(at: CGPoint(x: 50, y: 60), in: [.stroke(l)], reach: 8) == nil)
    // Under a photo, the photo has the tap; of two lines, the upper one.
    let photo = CanvasElement.image(ImageElement(frame: CGRect(x: 0, y: 0, width: 300, height: 100), assetID: "a"))
    #expect(LineTap.stroke(at: CGPoint(x: 100, y: 50), in: [.stroke(line()), photo], reach: 8) == nil)
    let top = line()
    #expect(LineTap.stroke(at: CGPoint(x: 100, y: 50), in: [.stroke(line()), .stroke(top)], reach: 8)?.id == top.id)
}

/// What the outline of a selected line hugs (THE-150).
@Test func onlyAStraightLineHasEnds() throws {
    let from = CGPoint(x: 300, y: 300), to = CGPoint(x: 420, y: 380)
    for shape in DrawnShape.allCases {
        let ends = LineTap.ends(of: shape.stroke(from: from, to: to, color: .black, width: 3))
        #expect((ends != nil) == (shape == .line), "\(shape)")
    }
    let ends = try #require(LineTap.ends(of: line()))
    #expect(ends.start == CGPoint(x: 20, y: 50) && ends.end == CGPoint(x: 220, y: 50))
    // Too short for a tap, but a tapped line can be made this short.
    let short = Stroke(tool: .pen, color: .black, width: 3, points: [StrokePoint(x: 50, y: 50), StrokePoint(x: 50, y: 72)])
    #expect(LineTap.ends(of: short) == nil && LineTap.ends(of: short, minLength: 1) != nil)
}

@Test func restylingTouchesOnlyStrokes() {
    let text = typedText("a")
    let out = PageEditing.restyled([.stroke(line()), text], width: 7, lineStyle: .dotted)
    guard case .stroke(let s) = out[0] else { return }
    #expect(s.width == 7 && s.lineStyle == .dotted && out[1] == text)
}
