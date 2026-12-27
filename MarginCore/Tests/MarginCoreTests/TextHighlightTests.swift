import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

/// Highlights that follow the text lines of a PDF (THE-101).
struct TextHighlightTests {
    private let lines = [CGRect(x: 200, y: 90, width: 220, height: 12), CGRect(x: 72, y: 104, width: 348, height: 12), CGRect(x: 72, y: 118, width: 80, height: 12)]
    private func drawn(_ points: [(Float, Float)]) -> Stroke {
        Stroke(tool: .highlighter, color: .highlighterGreen, width: 18, points: points.enumerated().map { StrokePoint(x: $1.0, y: $1.1, timeOffset: Float($0)) },
               startedAt: Date(timeIntervalSince1970: 5))
    }

    @Test func eachLineBecomesOneStrokeAsHighAsTheLine() throws {
        let stroke = drawn([(201, 97), (150, 125)])
        for (from, to) in [(CGPoint(x: 201, y: 97), CGPoint(x: 150, y: 125)), (CGPoint(x: 150, y: 125), CGPoint(x: 201, y: 97))] {
            let result = try #require(TextHighlight.strokes(from: from, to: to, lines: lines, like: stroke))
            #expect(result.map { $0.points.map { [$0.x, $0.y] } } == [[[200, 96], [420, 96]], [[72, 110], [420, 110]], [[72, 124], [152, 124]]])
            #expect(result.allSatisfy { $0.width == 12 && $0.color == .highlighterGreen && $0.isHighlighter && $0.startedAt == stroke.startedAt })
            #expect(Set(result.map(\.id)).count == 3)
        }
    }

    @Test func aDragThatStartsOrEndsOffTheTextStaysAsDrawn() {
        let line = [lines[1]], stroke = drawn([(100, 60), (300, 60)])
        #expect(TextHighlight.strokes(from: CGPoint(x: 100, y: 60), to: CGPoint(x: 300, y: 60), lines: line, like: stroke) == nil, "above")
        #expect(TextHighlight.strokes(from: CGPoint(x: 100, y: 110), to: CGPoint(x: 300, y: 180), lines: line, like: stroke) == nil, "runs off")
        #expect(TextHighlight.strokes(from: CGPoint(x: 100, y: 110), to: CGPoint(x: 300, y: 110), lines: [], like: stroke) == nil, "a scan")
        #expect(TextHighlight.strokes(from: CGPoint(x: 60, y: 113), to: CGPoint(x: 435, y: 108), lines: line, like: stroke) != nil, "a little beside the line is fine")
    }

    @Test func aDragAcrossTwoColumnsStaysAsDrawn() {
        // Reading order: down the left column, then the right one from its top.
        let left = (0..<8).map { CGRect(x: 72, y: 100 + 14 * CGFloat($0), width: 200, height: 12) }, right = left.map { $0.offsetBy(dx: 230, dy: 0) }
        let from = CGPoint(x: 100, y: 148), to = CGPoint(x: 400, y: 148), stroke = drawn([(100, 148), (400, 148)])
        #expect(TextHighlight.strokes(from: from, to: to, lines: Array(left[3...] + right[...3]), like: stroke) == nil)
        #expect(TextHighlight.strokes(from: from, to: CGPoint(x: 200, y: 148), lines: [left[3]], like: stroke) != nil)
    }

    @Test func textUnderAPhotoIsNotHighlighted() {
        let stroke = drawn([(100, 110), (300, 110)]), ends = (CGPoint(x: 100, y: 110), CGPoint(x: 300, y: 110))
        func strokes(_ x: CGFloat) -> [Stroke]? {
            TextHighlight.strokes(from: ends.0, to: ends.1, lines: [lines[1]], like: stroke,
                                  over: [.image(ImageElement(frame: CGRect(x: x, y: 60, width: 150, height: 100), assetID: "photo"))])
        }
        #expect(strokes(150) == nil)
        #expect(strokes(400) != nil, "a photo elsewhere")
    }

    /// The hand rises or falls a little on the way: still the line it started on.
    @Test(arguments: [-9.0, -6, 0, 6, 9]) func aSlantedDragStaysOnItsLine(drift: CGFloat) {
        let line = lines[1], next = line.offsetBy(dx: 0, dy: drift < 0 ? -14 : 14)   // y 104...116, 14 pt from line to line
        for (x1, x2) in [(100.0, 380.0), (380, 100)] {
            for end in [line, next, nil] {   // PDFKit names either line there, or none past the end of the text
                let ends = TextHighlight.leveled(from: CGPoint(x: x1, y: 110), to: CGPoint(x: x2, y: 110 + drift), line: line, endLine: end)
                #expect(ends.from == CGPoint(x: x1, y: 110) && ends.to == CGPoint(x: x2, y: 110))
            }
        }
        // The same on a page turned by a quarter: the line runs down.
        let turned = CGRect(x: 104, y: 72, width: 12, height: 348)
        for (y1, y2) in [(100.0, 380.0), (380, 100)] {
            let ends = TextHighlight.leveled(from: CGPoint(x: 112, y: y1), to: CGPoint(x: 110 + drift, y: y2), line: turned, endLine: turned.offsetBy(dx: drift < 0 ? -14 : 14, dy: 0))
            #expect(ends.from == CGPoint(x: 110, y: y1) && ends.to == CGPoint(x: 110, y: y2))
        }
    }

    @Test func aDragDownToAnotherLineOrOffTheTextIsNotLeveled() {
        func same(_ a: CGPoint, _ b: CGPoint, line: CGRect? = nil, pitch: CGFloat = 14) -> Bool {
            let line = line ?? lines[1]
            return TextHighlight.leveled(from: a, to: b, line: line, endLine: line.offsetBy(dx: 0, dy: b.y > a.y ? pitch : -pitch)) == (a, b)
        }
        #expect(same(CGPoint(x: 100, y: 110), CGPoint(x: 300, y: 124)), "to the next line")
        // A phrase that wraps, 2 pt off the middle of the next line, in type whose lines are higher than their distance.
        for (height, pitch) in [(13.5, 13.5), (11.5, 11.5), (17.8, 14.4)] as [(CGFloat, CGFloat)] {
            let tall = CGRect(x: 72, y: 110 - height / 2, width: 348, height: height)
            #expect(same(CGPoint(x: 400, y: 111), CGPoint(x: 90, y: 110 + pitch - 2), line: tall, pitch: pitch), "\(height) / \(pitch)")
        }
        #expect(same(CGPoint(x: 100, y: 110), CGPoint(x: 300, y: 124), pitch: 0), "off the last line, by more than a line")
        #expect(same(CGPoint(x: 100, y: 110), CGPoint(x: 112, y: 101)), "short and steep")
        #expect(same(CGPoint(x: 100, y: 60), CGPoint(x: 300, y: 62)), "PDFKit names the nearest line also far above the text")
    }

    /// A copy keeps the time it was drawn, but is a highlight of its own.
    @Test func aPastedHighlightIsACardOfItsOwn() throws {
        let words = [IndexedWord(text: "first", rect: lines[1]), IndexedWord(text: "second", rect: lines[1].offsetBy(dx: 0, dy: 60))], page = UUID()
        let original = try #require(TextHighlight.strokes(from: CGPoint(x: 80, y: 110), to: CGPoint(x: 400, y: 110), lines: [lines[1]], like: drawn([(80, 110), (400, 110)])))
        let copy = PageEditing.translate(original.map { CanvasElement.stroke($0).withNewID() }, dx: 0, dy: 60)
        #expect(HighlightCards.candidates(pageID: page, elements: original.map { .stroke($0) } + copy, words: words).map(\.text) == ["first", "second"])
    }

    /// One line without words that were recognised, or erased since, doesn't break the card in two.
    @Test func aLineWithoutWordsKeepsTheCardWhole() throws {
        let words = [0, 2].map { IndexedWord(text: "line\($0)", rect: lines[$0]) }, page = UUID()
        var strokes = try #require(TextHighlight.strokes(from: CGPoint(x: 201, y: 97), to: CGPoint(x: 150, y: 125), lines: lines, like: drawn([(201, 97), (150, 125)])))
        #expect(HighlightCards.candidates(pageID: page, elements: strokes.map { .stroke($0) }, words: words).map(\.text) == ["line0 line2"])
        strokes.remove(at: 1)
        #expect(HighlightCards.candidates(pageID: page, elements: strokes.map { .stroke($0) }, words: words).map(\.text) == ["line0 line2"])
    }

    /// A sentence over several lines is one flashcard, not one per line.
    @Test func theLinesOfOneDragMakeOneCard() throws {
        let words = lines.enumerated().map { IndexedWord(text: "line\($0)", rect: $1) }, page = UUID()
        let strokes = try #require(TextHighlight.strokes(from: CGPoint(x: 201, y: 97), to: CGPoint(x: 150, y: 125), lines: lines, like: drawn([(201, 97), (150, 125)])))
        #expect(HighlightCards.candidates(pageID: page, elements: strokes.map { .stroke($0) }, words: words).map(\.text) == ["line0 line1 line2"])
    }

    @Test func linesOfATurnedPageRunDown() throws {
        let result = try #require(TextHighlight.strokes(from: CGPoint(x: 50, y: 80), to: CGPoint(x: 50, y: 200), lines: [CGRect(x: 44, y: 78, width: 12, height: 124)],
                                                        like: drawn([(50, 80), (50, 200)])))
        #expect(result.map { $0.points.map { [$0.x, $0.y] } } == [[[50, 78], [50, 202]]])
        #expect(result[0].width == 12)
    }

    @Test func onlyAStraightDragIsMeantForText() {
        #expect(TextHighlight.ends(of: drawn([(10, 10), (50, 12), (100, 10)]).points) != nil)
        #expect(TextHighlight.ends(of: drawn([(10, 10), (12, 10)]).points) == nil, "a dot")
        #expect(TextHighlight.ends(of: drawn([(10, 10), (100, 10), (100, 60), (10, 60), (10, 20)]).points) == nil, "a loop")
        #expect(TextHighlight.ends(of: []) == nil)
    }

    /// The same mapping as drawing: a turned page's text lands where its picture is.
    @Test func theTextTransformMatchesTheDrawing() throws {
        let pdf = makePDF([Spec(media: CGRect(x: 0, y: 0, width: 200, height: 100))]) { _, _ in }
        let page = try #require(CGPDFDocument(CGDataProvider(data: pdf as CFData)!)?.page(at: 1))
        func map(_ turns: Int) -> CGRect { CGRect(x: 10, y: 10, width: 20, height: 5).applying(PDFPageRef(assetID: "a", pageIndex: 0, rotation: turns).transform(of: page)) }
        #expect(map(0) == CGRect(x: 10, y: 85, width: 20, height: 5))
        #expect(map(1) == CGRect(x: 10, y: 10, width: 5, height: 20))
    }
}
