import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import MarginCore

// Convert to Text (ADR-027). The Vision tests trace Helvetica glyph outlines as pen strokes,
// so the real path runs: the selection's ink alone, Vision, line grouping, layout, one undo step.

/// Each glyph outline of `text` as pen strokes in `color`, as if someone traced the letters. `firstGlyph`, when
/// set, colours the strokes of the first letter instead.
func tracedStrokes(_ text: String, size: CGFloat, baseline: CGPoint, color: ColorRGBA = .black, firstGlyph: ColorRGBA? = nil) -> [CanvasElement] {
    var strokes: [CanvasElement] = []
    var glyphIndex = 0
    for run in CTLineGetGlyphRuns(textLine(text, size: size)) as! [CTRun] {
        let count = CTRunGetGlyphCount(run)
        var glyphs = [CGGlyph](repeating: 0, count: count), positions = [CGPoint](repeating: .zero, count: count)
        CTRunGetGlyphs(run, CFRange(), &glyphs)
        CTRunGetPositions(run, CFRange(), &positions)
        for (glyph, pos) in zip(glyphs, positions) {
            let ink = glyphIndex == 0 ? (firstGlyph ?? color) : color
            glyphIndex += 1
            var t = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: baseline.x + pos.x, ty: baseline.y)
            guard let path = CTFontCreatePathForGlyph(helvetica(size), glyph, &t) else { continue }
            var points: [CGPoint] = [], current = CGPoint.zero
            func flush() {
                if points.count > 1 {
                    strokes.append(.stroke(Stroke(tool: .pen, color: ink, width: 3,
                                                  points: points.map { StrokePoint(x: Float($0.x), y: Float($0.y)) })))
                }
                points = []
            }
            path.applyWithBlock { e in
                let p = e.pointee.points
                switch e.pointee.type {
                case .moveToPoint: flush(); current = p[0]; points = [current]
                case .addLineToPoint: current = p[0]; points.append(current)
                case .addQuadCurveToPoint:
                    let a = current
                    for i in 1...8 {
                        let s = CGFloat(i) / 8, u = 1 - s
                        let x: CGFloat = u * u * a.x + 2 * u * s * p[0].x + s * s * p[1].x
                        let y: CGFloat = u * u * a.y + 2 * u * s * p[0].y + s * s * p[1].y
                        points.append(CGPoint(x: x, y: y))
                    }
                    current = p[1]
                case .addCurveToPoint:
                    let a = current
                    for i in 1...8 {
                        let s = CGFloat(i) / 8, u = 1 - s
                        let x = u * u * u * a.x + 3 * u * u * s * p[0].x + 3 * u * s * s * p[1].x + s * s * s * p[2].x
                        let y = u * u * u * a.y + 3 * u * u * s * p[0].y + 3 * u * s * s * p[1].y + s * s * s * p[2].y
                        points.append(CGPoint(x: x, y: y))
                    }
                    current = p[2]
                case .closeSubpath: if let first = points.first { points.append(first) }; flush()
                @unknown default: break
                }
            }
            flush()
        }
    }
    return strokes
}

private func union(_ elements: [CanvasElement]) -> CGRect {
    elements.dropFirst().reduce(elements[0].bounds) { (box: CGRect, e: CanvasElement) -> CGRect in box.union(e.bounds) }
}

private struct NothingRecognised: Error {}

private func recognition(_ outcome: HandwritingConversion.Outcome) throws -> HandwritingConversion.Recognition {
    guard case .recognized(let r) = outcome else { throw NothingRecognised() }
    return r
}

/// A notebook whose first page holds `elements` (plus a typed note that must survive), saved.
@MainActor
private struct Fixture {
    let root: URL
    let store: LibraryStore
    let doc: NotebookDocument
    let clock: FakeClock
    let note: CanvasElement
    var page: UUID { doc.notebook.pages[0].id }

    init(_ elements: [CanvasElement]) throws {
        root = testTempURL("MarginConvertTests")
        clock = FakeClock()
        note = .text(TextElement(frame: CGRect(x: 40, y: 40, width: 200, height: 30), text: "Typed note"))
        store = try freshStore(root)
        doc = try store.openNotebook(try store.createNotebook(title: "Convert", coverColor: .black).id)
        doc.now = { [clock] in clock.now }
        try doc.apply(.add([note] + elements), to: doc.notebook.pages[0].id)
        try doc.save()
    }

}

/// Two hand-boxed words with two zigzag strokes each, on one line from (100, 200); `pieces` are their boxes.
private func zigzagWords(color: ColorRGBA = .inkRed) -> (strokes: [CanvasElement], pieces: [IndexedWord]) {
    func zigzag(_ from: CGFloat, _ to: CGFloat) -> CanvasElement {
        .stroke(Stroke(tool: .pen, color: color, width: 2, points: (0...6).map { i in
            StrokePoint(x: Float(from + (to - from) * CGFloat(i) / 6), y: Float(200 + (i % 2 == 0 ? 2 : 28)))
        }))
    }
    let strokes = [zigzag(101, 150), zigzag(150, 199), zigzag(221, 260), zigzag(260, 299)]
    let pieces = [IndexedWord(text: "Buy", rect: CGRect(x: 100, y: 198, width: 100, height: 32)),
                  IndexedWord(text: "milk,", rect: CGRect(x: 220, y: 198, width: 80, height: 32))]
    return (strokes, pieces)
}

// MARK: Vision

@Test(.enabled(if: visionAvailable, "Vision text recognition is unavailable here")) @MainActor
func convertsGardenPartyToTextAtTheSelectionInTheInkColour() async throws {
    let ink = tracedStrokes("garden party", size: 60, baseline: CGPoint(x: 80, y: 400), color: .inkBlue, firstGlyph: .inkRed)
    let f = try Fixture(ink)
    // Vision sees only the selection: the typed note and other ink stay out of the picture.
    let outcome = try await HandwritingConversion.recognize(ink)
    let r = try recognition(outcome)
    #expect(r.text.lowercased() == "garden party", "read: \(r.text)")
    #expect(r.lines.count == 1)
    #expect(r.color == .inkBlue, "the red g is a small share of the ink")
    #expect(Set(r.strokeIDs) == Set(ink.map(\.id)))
    let inkBox = union(ink)
    #expect(r.inkBounds == inkBox)
    // About as big as the writing: 60 pt Helvetica's line box is roughly one em.
    #expect(r.fontSize >= 40 && r.fontSize <= 75, "font size \(r.fontSize)")

    f.clock.advance(120)   // so the edit after the pause is captured in page history, like any other
    let box = try #require(try f.doc.convertHandwriting(r, text: r.text, keepHandwriting: false, on: f.page))
    #expect(box.frame.origin == inkBox.origin, "at the selection's top-left")
    #expect(box.frame.width >= HandwritingConversion.textSize(box.text, fontSize: CGFloat(box.fontSize), width: 10_000).width)
    #expect(box.frame.height >= CGFloat(box.fontSize) && box.frame.height < CGFloat(box.fontSize) * 2.5, "one line tall")
    #expect(box.color == .inkBlue)
    let after = try f.doc.content(for: f.page).elements
    #expect(after == [f.note, .text(box)], "the strokes are gone and the box takes their place")

    // Page history holds the handwriting from before the conversion.
    let versions = await f.doc.versions(of: f.page)
    let paused = try #require(versions.first { $0.reason == .pause })
    let kept = try await f.doc.content(of: paused)
    #expect(Set(kept.elements.map(\.id)) == Set(([f.note] + ink).map(\.id)))
}

@Test(.enabled(if: visionAvailable, "Vision text recognition is unavailable here")) @MainActor
func cancellingRecognitionThrowsAndWritesNothing() async throws {
    var ink: [CanvasElement] = []
    for i in 0..<10 { ink += tracedStrokes("the quick brown fox jumps", size: 26, baseline: CGPoint(x: 30, y: 60 + CGFloat(i) * 46), color: .black) }
    let f = try Fixture(ink)
    let before = try f.doc.content(for: f.page)
    let run = Task { try await HandwritingConversion.recognize(ink) }
    run.cancel()
    await #expect(throws: CancellationError.self) { _ = try await run.value }
    #expect(try f.doc.content(for: f.page) == before)
    #expect(!f.doc.hasUnsavedChanges)
}

// MARK: Grouping and layout (no Vision)

@Test func piecesGroupIntoLinesTopToBottomLeftToRight() {
    let pieces = [
        IndexedWord(text: "lunch", rect: CGRect(x: 150, y: 152, width: 60, height: 30)),
        IndexedWord(text: "party", rect: CGRect(x: 180, y: 100, width: 60, height: 30)),
        IndexedWord(text: "garden", rect: CGRect(x: 100, y: 104, width: 70, height: 30)),
        IndexedWord(text: "at", rect: CGRect(x: 100, y: 150, width: 30, height: 30)),
        IndexedWord(text: "  ", rect: CGRect(x: 300, y: 100, width: 30, height: 30)),          // blank: dropped
        IndexedWord(text: "nan", rect: CGRect(x: CGFloat.nan, y: 100, width: 30, height: 30)),  // unusable: dropped
    ]
    let lines = HandwritingConversion.lines(pieces)
    #expect(lines.map { $0.map(\.text) } == [["garden", "party"], ["at", "lunch"]])
    // Two lines 49 pt apart: the typed lines must fit that pitch (49 / 1.2 ≈ 41), but no bigger than the writing (median line box 33).
    #expect(HandwritingConversion.fontSize(lines) == 33)
    let tight = HandwritingConversion.lines([IndexedWord(text: "a", rect: CGRect(x: 0, y: 0, width: 20, height: 40)),
                                             IndexedWord(text: "b", rect: CGRect(x: 0, y: 36, width: 20, height: 40))])
    #expect(tight.count == 2)
    #expect(HandwritingConversion.fontSize(tight) == 30, "36 pt pitch / 1.2")
}

@Test @MainActor func oneUndoRestoresTheStrokesExactly() throws {
    let (strokes, pieces) = zigzagWords()
    let f = try Fixture(strokes)
    let before = try f.doc.content(for: f.page).elements
    let r = try recognition(HandwritingConversion.outcome(strokes, lines: pieces))
    #expect(r.text == "Buy milk,", "punctuation from Vision's line string is kept")
    #expect(r.color == .inkRed)
    let box = try #require(try f.doc.convertHandwriting(r, text: "Buy milk, eggs", keepHandwriting: false, on: f.page))
    #expect(box.text == "Buy milk, eggs")
    #expect(try f.doc.content(for: f.page).elements == [f.note, .text(box)])
    _ = try f.doc.undo()
    #expect(try f.doc.content(for: f.page).elements == before, "same strokes, same values, same draw order")
    _ = try f.doc.redo()
    #expect(try f.doc.content(for: f.page).elements == [f.note, .text(box)])
}

@Test @MainActor func keepHandwritingAddsTheBoxBelowAndKeepsTheStrokes() throws {
    let (strokes, pieces) = zigzagWords()
    let f = try Fixture(strokes)
    let before = try f.doc.content(for: f.page).elements
    let r = try recognition(HandwritingConversion.outcome(strokes, lines: pieces))
    let box = try #require(try f.doc.convertHandwriting(r, text: r.text, keepHandwriting: true, on: f.page))
    #expect(try f.doc.content(for: f.page).elements == before + [.text(box)])
    #expect(box.frame.minY > r.inkBounds.maxY && box.frame.minX == r.inkBounds.minX, "below the ink")
    _ = try f.doc.undo()
    #expect(try f.doc.content(for: f.page).elements == before)

    // At the page's foot the box goes beside the ink instead, still on the page.
    let low = HandwritingConversion.Recognition(lines: r.lines, text: r.text, strokeIDs: r.strokeIDs,
                                                inkBounds: CGRect(x: 100, y: 760, width: 200, height: 32), fontSize: r.fontSize, color: r.color)
    let side = try #require(HandwritingConversion.textElement(r.text, for: low, keepHandwriting: true, pageSize: .a4))
    #expect(side.frame.minX >= 300 && side.frame.minY == 760 && side.frame.maxX <= CGFloat(PageSize.a4.width))
}

@Test @MainActor func nothingRecognisedChangesNothing() async throws {
    let (strokes, _) = zigzagWords()
    let highlight = CanvasElement.stroke(Stroke(tool: .highlighter, color: .highlighterYellow, width: 18,
                                                points: [StrokePoint(x: 100, y: 300), StrokePoint(x: 300, y: 300)]))
    let f = try Fixture(strokes + [highlight])
    let before = try f.doc.content(for: f.page)
    #expect(HandwritingConversion.outcome(strokes, lines: []) == .noHandwriting)
    // Words far from the selected ink don't count.
    #expect(HandwritingConversion.outcome(strokes, lines: [IndexedWord(text: "far", rect: CGRect(x: 500, y: 700, width: 40, height: 20))]) == .noHandwriting)
    // No ink to read: highlighter and typed text only. Vision is never asked.
    #expect(try await HandwritingConversion.recognize([highlight, f.note]) == .noHandwriting)
    #expect(try await HandwritingConversion.recognize([]) == .noHandwriting)
    // A blank edit converts nothing.
    let r = try recognition(HandwritingConversion.outcome(strokes, lines: zigzagWords().pieces))
    #expect(try f.doc.convertHandwriting(r, text: " \n ", keepHandwriting: false, on: f.page) == nil)
    #expect(try f.doc.content(for: f.page) == before)
    #expect(!f.doc.hasUnsavedChanges && !f.doc.canRedo)
}
