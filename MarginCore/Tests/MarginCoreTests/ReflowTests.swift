import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

// Handwriting reflow (ADR-020), on synthetic handwriting: each word is two strokes filling its box, as Vision
// would box it.

private struct Word {
    var box: CGRect
    var strokes: [Stroke]
}

/// A word `w` wide and 20 high at (x, y): a zigzag over its left half and one over its right half.
private func word(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat) -> Word {
    func zigzag(_ from: CGFloat, _ to: CGFloat) -> Stroke {
        let n = 6
        return Stroke(tool: .pen, color: .black, width: 2, points: (0...n).map { i in
            StrokePoint(x: Float(from + (to - from) * CGFloat(i) / CGFloat(n)), y: Float(y + (i % 2 == 0 ? 1 : 19)))
        })
    }
    return Word(box: CGRect(x: x, y: y, width: w, height: 20), strokes: [zigzag(x + 1, x + w / 2), zigzag(x + w / 2, x + w - 1)])
}

/// Lines of words 50, 40, 60 and 45 wide with 15 pt gaps (each line 240 wide), 35 pt apart, from (100, top).
private func text(lines: Int, top: CGFloat = 100) -> [Word] {
    (0..<lines).flatMap { l in
        var x: CGFloat = 100
        return [50, 40, 60, 45].map { (w: CGFloat) -> Word in
            defer { x += w + 15 }
            return word(x, top + CGFloat(l) * 35, w)
        }
    }
}

private func elements(_ words: [Word], extra: [Stroke] = []) -> [CanvasElement] {
    (words.flatMap(\.strokes) + extra).map { .stroke($0) }
}

private func stroke(_ e: CanvasElement) -> Stroke {
    guard case .stroke(let s) = e else { fatalError("not a stroke") }
    return s
}

/// How far each stroke moved, by id (from its first point).
private func moves(_ before: [CanvasElement], _ after: [CanvasElement]) -> [UUID: CGVector] {
    Dictionary(uniqueKeysWithValues: zip(before, after).map { b, a in
        let p = stroke(b).points[0], q = stroke(a).points[0]
        return (b.id, CGVector(dx: CGFloat(q.x - p.x), dy: CGFloat(q.y - p.y)))
    })
}

/// Each word's box after the reflow, checking its strokes moved together (rigidly, not reshaped).
private func newBoxes(_ words: [Word], _ moved: [UUID: CGVector], sourceLocation: SourceLocation = #_sourceLocation) -> [CGRect] {
    words.map { w in
        let m = moved[w.strokes[0].id]!
        for s in w.strokes {
            let v = moved[s.id]!
            #expect(abs(v.dx - m.dx) < 1e-3 && abs(v.dy - m.dy) < 1e-3, "a word's strokes moved apart", sourceLocation: sourceLocation)
        }
        return w.box.offsetBy(dx: m.dx, dy: m.dy)
    }
}

/// Word indices in reading order (lines by middle, then left to right), and the number of lines.
private func readingOrder(_ boxes: [CGRect]) -> (order: [Int], lines: Int) {
    var lines: [(mid: CGFloat, items: [Int])] = []
    for i in boxes.indices.sorted(by: { boxes[$0].midY < boxes[$1].midY }) {
        if let l = lines.firstIndex(where: { abs($0.mid - boxes[i].midY) < 8 }) { lines[l].items.append(i) }
        else { lines.append((boxes[i].midY, [i])) }
    }
    return (lines.sorted { $0.mid < $1.mid }.flatMap { $0.items.sorted { boxes[$0].minX < boxes[$1].minX } }, lines.count)
}

@Test func reflowToHalfWidthWrapsInReadingOrder() throws {
    let words = text(lines: 3)
    let input = elements(words)
    let out = try #require(HandwritingReflow.reflow(input, words: words.map(\.box), width: 120))
    #expect(out.map(\.id) == input.map(\.id))   // same ids, same order
    let moved = moves(input, out)
    let boxes = newBoxes(words, moved)
    let (order, lineCount) = readingOrder(boxes)
    #expect(order == Array(words.indices))
    #expect(lineCount == 6)   // two words per line
    // No word overlaps another; every word is inside the column, which starts at the selection's top-left.
    for a in boxes.indices { for b in boxes.indices where b > a { #expect(!boxes[a].insetBy(dx: 0.5, dy: 0.5).intersects(boxes[b])) } }
    let left = input.map(\.bounds).reduce(CGRect.null) { $0.union($1) }.minX
    for b in boxes { #expect(b.minX >= left - 0.01 && b.maxX <= left + 120 + 1.01) }
    #expect(abs(boxes[0].minY - words[0].box.minY) < 0.01 && abs(boxes[0].minX - words[0].box.minX) < 0.01)
    // Strokes are only moved: same shape, width and points relative to each other.
    for (a, b) in zip(input, out) {
        let s = stroke(a), t = stroke(b)
        #expect(s.width == t.width && s.points.count == t.points.count)
    }
}

@Test func reflowAtTheOriginalWidthKeepsTheLayout() throws {
    let words = text(lines: 3)
    let input = elements(words)
    let width = input.map(\.bounds).reduce(CGRect.null) { $0.union($1) }.width
    let out = try #require(HandwritingReflow.reflow(input, words: words.map(\.box), width: width))
    for v in moves(input, out).values { #expect(abs(v.dx) < 0.01 && abs(v.dy) < 0.01) }
    // Wider: lines join up, still in reading order.
    let wide = try #require(HandwritingReflow.reflow(input, words: words.map(\.box), width: 1000))
    let (order, lines) = readingOrder(newBoxes(words, moves(input, wide)))
    #expect(order == Array(words.indices) && lines == 1)
}

@Test func iDotsGoWithTheirWordAndDoodlesFlowAsABlock() throws {
    let words = text(lines: 2)
    // An i-dot 6 pt above word 5 (outside its box), and a doodle of two crossing strokes after line 1.
    let dot = Stroke(tool: .pen, color: .black, width: 3, points: [StrokePoint(x: 120, y: 129), StrokePoint(x: 121, y: 129)])
    let doodle = [
        Stroke(tool: .pen, color: .black, width: 2, points: [StrokePoint(x: 360, y: 95), StrokePoint(x: 385, y: 120)]),
        Stroke(tool: .pen, color: .black, width: 2, points: [StrokePoint(x: 385, y: 95), StrokePoint(x: 360, y: 120)]),
    ]
    let input = elements(words, extra: [dot] + doodle)
    let out = try #require(HandwritingReflow.reflow(input, words: words.map(\.box), width: 130))
    let moved = moves(input, out)
    let boxes = newBoxes(words, moved)
    let w5 = moved[words[4].strokes[0].id]!
    #expect(moved[dot.id] == w5)
    let d = moved[doodle[0].id]!
    #expect(moved[doodle[1].id] == d)
    let doodleBox = doodle.map(\.bounds).reduce(CGRect.null) { $0.union($1) }.offsetBy(dx: d.dx, dy: d.dy)
    for b in boxes { #expect(!b.intersects(doodleBox)) }
    #expect(doodleBox.minX >= 99 && doodleBox.maxX <= 100 + 130 + 1.01)
    // The doodle sits after the last word of line 1 in reading order (it was at the end of that line).
    let (order, _) = readingOrder(boxes + [doodleBox])
    #expect(order == [0, 1, 2, 3, 8, 4, 5, 6, 7])
}

@Test func reflowKeepsParagraphBreaks() throws {
    // Paragraph 2 starts three line pitches below paragraph 1.
    let first = text(lines: 2), second = text(lines: 2, top: 100 + 35 + 35 * 3)
    let words = first + second
    let input = elements(words)
    let out = try #require(HandwritingReflow.reflow(input, words: words.map(\.box), width: 1000))
    let boxes = newBoxes(words, moves(input, out))
    // Each paragraph becomes one line; the gap between them stays three pitches.
    #expect(abs(boxes[4].midY - boxes[0].midY) < 0.01 && abs(boxes[8].midY - boxes[0].midY - 105) < 0.01)
    #expect(abs(boxes[8].minX - 100) < 0.01)
    let (order, lines) = readingOrder(boxes)
    #expect(order == Array(words.indices) && lines == 2)

    // An indented line (more than two word heights) starts a paragraph too, one pitch down.
    let indented = text(lines: 2) + text(lines: 1, top: 170).map { Word(box: $0.box.offsetBy(dx: 50, dy: 0), strokes: $0.strokes.map {
        Stroke(id: $0.id, tool: .pen, color: .black, width: $0.width, points: $0.points.map { StrokePoint(x: $0.x + 50, y: $0.y) })
    }) }
    let input2 = elements(indented)
    let out2 = try #require(HandwritingReflow.reflow(input2, words: indented.map(\.box), width: 1000))
    let boxes2 = newBoxes(indented, moves(input2, out2))
    #expect(abs(boxes2[8].midY - boxes2[0].midY - 35) < 0.01 && abs(boxes2[8].minX - 100) < 0.01)
}

@Test func reflowNeedsUsableWordBoxes() {
    let words = text(lines: 1)
    let input = elements(words)
    #expect(HandwritingReflow.reflow(input, words: [], width: 100) == nil)
    #expect(HandwritingReflow.reflow(input, words: [.null, .zero, CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10),
                                                   CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 5)], width: 100) == nil)
    #expect(HandwritingReflow.reflow(input, words: [CGRect(x: 2000, y: 2000, width: 50, height: 20)], width: 100) == nil)
    #expect(HandwritingReflow.reflow(input, words: words.map(\.box), width: 0) == nil)
    #expect(HandwritingReflow.reflow(input, words: words.map(\.box), width: CGFloat.nan) == nil)
    #expect(HandwritingReflow.reflow([], words: words.map(\.box), width: 100) == nil)
    // Only text boxes under the words: nothing handwritten to reflow.
    let text = CanvasElement.text(TextElement(frame: words[0].box, text: "typed"))
    #expect(HandwritingReflow.reflow([text], words: words.map(\.box), width: 100) == nil)
}

@Test func reflowSplitsLineBoxesIntoWords() throws {
    // Vision sometimes gives every word on a line the line's box: split by the gaps in the ink instead.
    let words = text(lines: 3)
    let input = elements(words)
    let lineBoxes = (0..<3).flatMap { l in
        (0..<4).map { k in CGRect(x: 100 + CGFloat(k % 2), y: 100 + CGFloat(l) * 35, width: 240, height: 20 + CGFloat(k % 2)) }
    }
    let out = try #require(HandwritingReflow.reflow(input, words: lineBoxes, width: 120))
    let boxes = newBoxes(words, moves(input, out))
    let (order, lines) = readingOrder(boxes)
    #expect(order == Array(words.indices) && lines == 6)
}
