import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

/// Scribble to erase (THE-102): what deletes ink, and above all what must not.
struct ScribbleEraseTests {
    /// A polyline sampled every 2 pt with a little hand jitter, drawn in `seconds`.
    private func stroke(_ corners: [(Double, Double)], seconds: Double = 0.8, tool: InkTool = .pen, jitter: Double = 0.4) -> Stroke {
        var path: [(Double, Double)] = []
        for (a, b) in zip(corners, corners.dropFirst()) {
            let n = max(1, Int(hypot(b.0 - a.0, b.1 - a.1) / 2))
            for i in 0..<n { path.append((a.0 + (b.0 - a.0) * Double(i) / Double(n), a.1 + (b.1 - a.1) * Double(i) / Double(n))) }
        }
        path.append(corners[corners.count - 1])
        let points = path.enumerated().map { i, p in
            StrokePoint(x: Float(p.0 + jitter * sin(Double(i) * 1.7)), y: Float(p.1 + jitter * cos(Double(i) * 2.3)),
                        timeOffset: Float(seconds * Double(i) / Double(path.count)))
        }
        return Stroke(tool: tool, color: .black, width: 2, points: points)
    }
    /// Up and down between `top` and `bottom` while moving from `left` to `right`.
    private func zigzag(_ left: Double, _ right: Double, _ top: Double, _ bottom: Double, sweeps: Int, seconds: Double = 0.8) -> Stroke {
        stroke((0...sweeps).map { (i: Int) -> (Double, Double) in
            (left + (right - left) * Double(i) / Double(sweeps), i % 2 == 0 ? bottom : top)
        }, seconds: seconds)
    }
    private func circle(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double, turns: Double = 1, seconds: Double = 0.8) -> Stroke {
        stroke((0...Int(turns * 32)).map { (i: Int) -> (Double, Double) in
            let angle = Double(i) * .pi / 16
            return (x + rx * cos(angle), y + ry * sin(angle))
        }, seconds: seconds)
    }
    /// Straight sweeps between two values of one axis (`even` first) while the other moves on by `step`.
    /// Typed, one step per line: Xcode 26 gives up on type-checking the same as one expression.
    private func sweeps(_ count: Int, across even: Double, _ odd: Double, from start: Double, step: Double) -> [(Double, Double)] {
        (0...count).map { (i: Int) -> (Double, Double) in
            let x: Double = i % 2 == 0 ? even : odd
            let y: Double = start + step * Double(i)
            return (x, y)
        }
    }
    /// "lot" at x 100...150, 20 pt high.
    private var word: [Stroke] {
        [stroke([(103, 100), (103, 120)]), circle(120, 112, 7, 7), stroke([(140, 102), (140, 120)]), stroke([(134, 108), (147, 108)])]
    }
    private func erased(by gesture: Stroke, _ ink: [Stroke]) -> Set<UUID> {
        Set(ScribbleErase.strokeIDs(under: gesture.points, in: ink.map { .stroke($0) }))
    }

    @Test func aScribbleOverAWordErasesTheWholeWordAndNothingElse() {
        let word = word, neighbour = stroke([(180, 100), (180, 120), (195, 120)]), below = stroke([(100, 150), (150, 150)])
        let ids = Set(word.map(\.id))
        #expect(erased(by: zigzag(96, 154, 92, 128, sweeps: 12), word + [neighbour, below]) == ids, "up and down along the word")
        let sideways = stroke(sweeps(9, across: 92, 158, from: 97, step: 3))
        #expect(erased(by: sideways, word + [neighbour, below]) == ids, "from side to side")
    }

    @Test func aLeaningScribbleOverALongWordCounts() {
        let long = (0..<4).flatMap { i in [circle(110 + 40 * Double(i), 110, 7, 9), stroke([(130 + 40 * Double(i), 98), (128 + 40 * Double(i), 120)])] }
        let leaning = stroke((0...24).map { (i: Int) -> (Double, Double) in (92 + 7.2 * Double(i) + (i % 2 == 0 ? 0 : 14), i % 2 == 0 ? 126 : 94) }, seconds: 1.6)
        #expect(erased(by: leaning, long) == Set(long.map(\.id)))
    }

    /// Things drawn on a line on purpose.
    @Test func boldLinesWavesAndCircuitsKeepTheirLine() {
        let underline = stroke([(100, 130), (200, 130)]), bar = stroke([(100, 100), (100, 130)])
        #expect(erased(by: stroke(sweeps(8, across: 98, 202, from: 129, step: 0.3)), [underline]).isEmpty, "going over a line again")
        #expect(erased(by: stroke(sweeps(8, across: 98, 132, from: 99, step: 0.3).map { ($0.1, $0.0) }), [bar]).isEmpty)
        let axis = stroke([(80, 110), (270, 110)])
        let wave = stroke((0...150).map { (i: Int) -> (Double, Double) in (100 + Double(i), 110 + 20 * sin(Double(i) * .pi / 15)) })
        #expect(erased(by: wave, [axis]).isEmpty, "a wave on its axis")
        #expect(erased(by: zigzag(120, 184, 100, 120, sweeps: 8), [stroke([(118, 110), (186, 110)])]).isEmpty, "a resistor on its wire")
    }

    @Test func aScribbleErasesInkButNotHighlightsPhotosOrText() {
        let line = stroke([(100, 105), (120, 115), (150, 106)]), highlight = stroke([(100, 110), (150, 110)], tool: .highlighter)
        let elements: [CanvasElement] = [.stroke(line), .stroke(highlight), .text(TextElement(frame: CGRect(x: 100, y: 100, width: 50, height: 20), text: "a")),
                                         .image(ImageElement(frame: CGRect(x: 100, y: 100, width: 50, height: 20), assetID: "x"))]
        #expect(ScribbleErase.strokeIDs(under: zigzag(96, 154, 100, 120, sweeps: 14).points, in: elements) == [line.id])
    }

    @Test func emptyPaperNeverErases() {
        #expect(erased(by: zigzag(96, 154, 92, 128, sweeps: 12), []).isEmpty)
        #expect(erased(by: zigzag(300, 360, 92, 128, sweeps: 12), word).isEmpty)
    }

    /// Letters written over ink: too few sweeps, or curves.
    @Test func handwritingStaysHandwriting() {
        let word = word
        let w = stroke([(100, 100), (106, 120), (112, 104), (118, 120), (124, 100)])
        let m = stroke([(100, 120), (100, 102), (110, 104), (111, 120), (112, 104), (122, 103), (124, 120)])
        let cross = stroke([(98, 98), (152, 122)]), strike = stroke([(98, 110), (152, 110), (98, 112)])
        // "eee": loops moving to the right.
        let loops = stroke((0...160).map { (i: Int) -> (Double, Double) in
            let angle = Double(i) * .pi / 10
            return (100 + Double(i) * 0.3 + 6 * cos(angle), 110 + 9 * sin(angle))
        })
        for (i, gesture) in ([w, m, cross, strike, loops] + word).enumerated() { #expect(erased(by: gesture, word).isEmpty, "gesture \(i)") }
    }

    @Test func circlingOrUnderliningAWordKeepsIt() {
        #expect(erased(by: circle(125, 110, 40, 20, turns: 4), word).isEmpty)
        let underline = stroke(sweeps(8, across: 98, 152, from: 124, step: 0.4))
        #expect(erased(by: underline, word).isEmpty)
    }

    /// Shading: inside a frame, around a small label, across earlier shading, or simply slow.
    @Test func hatchingKeepsWhatItCovers() {
        let frame = stroke([(100, 100), (200, 100), (200, 160), (100, 160), (100, 100)])
        #expect(erased(by: zigzag(102, 198, 102, 158, sweeps: 24, seconds: 1.5), [frame]).isEmpty, "a frame filled up to its edge")
        let label = stroke([(148, 125), (148, 135)])
        #expect(erased(by: zigzag(102, 198, 102, 158, sweeps: 24, seconds: 1.5), [frame, label]).isEmpty, "a small label in a shaded area")
        let hatching = zigzag(100, 200, 100, 160, sweeps: 24)
        let across = stroke(sweeps(16, across: 98, 202, from: 98, step: 4), seconds: 1.5)
        #expect(erased(by: across, [hatching]).isEmpty, "cross-hatching")
        #expect(erased(by: zigzag(96, 154, 92, 128, sweeps: 12, seconds: 5), word).isEmpty, "careful shading")
        // Hatching in single lines is many strokes of one sweep.
        for i in 0..<10 { #expect(erased(by: stroke([(100 + 5 * Double(i), 125), (106 + 5 * Double(i), 95)], seconds: 0.1), word).isEmpty) }
    }

    /// Back and forth over a box at any slant, from line to line, a little short of its sides or over them.
    private func shading(_ box: CGRect, pitch: Double, angle: Double, over: Double) -> Stroke {
        let u = (cos(angle), sin(angle)), v = (-sin(angle), cos(angle)), reach = Double(hypot(box.width, box.height)) / 2 + 6
        var corners: [(Double, Double)] = []
        for (i, across) in stride(from: -reach, through: reach, by: pitch).enumerated() {
            let p = (Double(box.midX) + across * v.0, Double(box.midY) + across * v.1)
            var low = -2 * reach, high = 2 * reach
            for (at, along, from, to) in [(p.0, u.0, Double(box.minX), Double(box.maxX)), (p.1, u.1, Double(box.minY), Double(box.maxY))] {
                if abs(along) < 1e-9 {
                    if at < from || at > to { high = low }
                } else {
                    let ends = [(from - at) / along, (to - at) / along]
                    low = max(low, ends.min()!); high = min(high, ends.max()!)
                }
            }
            guard high > low else { continue }
            let end = i % 2 == 0 ? low - over : high + over
            corners.append((p.0 + end * u.0, p.1 + end * u.1))
        }
        return stroke(corners, seconds: 0.1 * Double(corners.count))
    }

    /// Filling a drawn shape must not delete its outline: a box of four lines or one, and a bubble, small and large.
    @Test func fillingAShapeKeepsItsOutline() {
        // With something written in the middle too.
        func label(_ box: CGRect) -> [Stroke] { [circle(box.midX - 6, box.midY, 5, 5), stroke([(box.midX + 4, box.midY - 6), (box.midX + 4, box.midY + 6)])] }
        var filled = 0, deleted: [String] = []
        for side in [10.0, 14, 20, 40, 90] { for ratio in [1.0, 0.6] { for angle in [0.0, 0.1, .pi / 4, .pi / 2 - 0.1, .pi / 2] { for over in [-2.0, 0, 2, 4] { for pitch in [2.0, 3.5, 5] {
            let box = CGRect(x: 100, y: 100, width: side, height: side * ratio), (l, t, r, b) = (100.0, 100.0, 100 + side, 100 + side * ratio)
            let fill = shading(box, pitch: pitch, angle: angle, over: over)
            let shapes: [String: [Stroke]] = [
                "four lines": [stroke([(l, t), (r, t)]), stroke([(r, t), (r, b)]), stroke([(r, b), (l, b)]), stroke([(l, b), (l, t)])],
                "one line": [stroke([(l, t), (r, t), (r, b), (l, b), (l, t)])],
                "bubble": [circle(100 + side / 2, 100 + side * ratio / 2, side / 2, side * ratio / 2)],
            ]
            for (name, outline) in shapes {
                filled += 1
                let ids = Set(outline.map(\.id)), full = side >= 40 ? outline + label(box) : outline
                if !erased(by: fill, outline).isEmpty || !erased(by: fill, full).isDisjoint(with: ids) { deleted.append("\(name) \(side) x \(side * ratio), \(angle), over \(over), pitch \(pitch)") }
            }
        } } } } }
        #expect(filled == 1800 && deleted.isEmpty, "\(deleted.count): \(deleted.prefix(5))")
    }

    /// What is drawn over or into a drawing keeps its lines (from the review of THE-132).
    @Test func wavesOnAxesAndShadedTablesKeepTheirLines() {
        #expect(waves(ScribbleErase.strokeIDs) == ["wave": 0, "zigzag": 0])
        // Of 750 each. Before small words could be erased it was 12 and 0.
        let gone = fills(ScribbleErase.strokeIDs)
        #expect(gone["table", default: 0] <= 14 && gone["box with a label", default: 0] <= 2, "\(gone)")
    }
    /// How often a wave and a zigzag drawn along an axis with ticks erase the axis.
    private func waves(_ rule: Rule) -> [String: Int] {
        var gone: [String: Int] = ["wave": 0, "zigzag": 0]
        for height: Double in [12, 18, 24, 30] { for half: Double in [6, 10] { for pace: Double in [0.1, 0.3] { for name in ["wave", "zigzag"] {
            var corners: [(Double, Double)] = []
            let steps = name == "wave" ? 8 : 1
            for i in 0...(8 * steps) {
                let turn = Double(i) / Double(steps)
                let side: Double = name == "wave" ? sin(turn * Double.pi) : (i % 2 == 0 ? -1.0 : 1.0)
                corners.append((100 + half * turn, 150 - height / 2 * side))
            }
            let gesture = stroke(corners, seconds: pace * 8).points, length = half * 8
            for ticks in 3...6 { for beyond: Double in [0, 4, 20] { for size: Double in [3, 5] {
                let axis = stroke([(100 - beyond, 150), (100 + length + beyond, 150)])
                var ink = [axis]
                for i in 0..<ticks {
                    let x: Double = 100 + length * (Double(i) + 0.5) / Double(ticks)
                    ink.append(stroke([(x, 150 - size), (x, 150 + size)]))
                }
                if rule(gesture, ink.map { CanvasElement.stroke($0) }).contains(axis.id) { gone[name]! += 1 }
            } } }
        } } } }
        return gone
    }
    /// How often shading a drawing of lines erases one of them.
    private func fills(_ rule: Rule) -> [String: Int] {
        var gone: [String: Int] = [:]
        for side: Double in [20, 30, 40, 60, 90] { for ratio: Double in [1, 0.6] {
            let l = 100.0, t = 100.0, r: Double = 100 + side, b: Double = 100 + side * ratio
            let x: Double = (l + r) / 2, y: Double = (t + b) / 2
            let sides = [stroke([(l, t), (r, t)]), stroke([(r, t), (r, b)]), stroke([(r, b), (l, b)]), stroke([(l, b), (l, t)])]
            let label = [circle(x - 5, y, 3, 3), stroke([(x, y - 4), (x, y + 4)]), circle(x + 5, y, 3, 3)]
            let table = sides + [stroke([(x, t), (x, b)]), stroke([(l, y), (r, y)])]
            let drawings: [(String, [Stroke], [Stroke])] = [("table", table, []), ("box with a label", sides, label)]
            for angle: Double in [0, 0.1, .pi / 4, .pi / 2 - 0.1, .pi / 2] { for over: Double in [-2, 0, 2, 4, 6] { for pitch: Double in [2, 3.5, 5] {
                let fill = shading(CGRect(x: l, y: t, width: side, height: side * ratio), pitch: pitch, angle: angle, over: over).points
                for (name, lines, extra) in drawings {
                    let erased = Set(rule(fill, (lines + extra).map { CanvasElement.stroke($0) }))
                    if !erased.isDisjoint(with: lines.map(\.id)) { gone[name, default: 0] += 1 }
                }
            } } }
        } }
        return gone
    }
    private typealias Rule = ([StrokePoint], [CanvasElement]) -> [UUID]

    /// The other way round: with some room around it a word goes, and never only half of it.
    @Test func aWordWithRoomAroundItGoesWhole() {
        let ink = word + word.map { s in stroke(s.points.map { (Double($0.x) + 60, Double($0.y)) }, jitter: 0) }
        for angle in [.pi / 2 - 0.3, .pi / 2, .pi / 2 + 0.3] { for pitch in [3.0, 4, 6] { for over in [6.0, 9] {
            let gone = erased(by: shading(CGRect(x: 100 - over, y: 100, width: 108 + 2 * over, height: 20), pitch: pitch, angle: angle, over: over), ink)
            #expect(gone == Set(ink.map(\.id)), "\(gone.count) of \(ink.count) at \(angle), pitch \(pitch), over \(over)")
        } } }
    }

    /// Uneven sweeps, rounded turns, 5 to 14 of them, some slow: about how a hand scribbles (made up, not recorded; THE-132).
    private func byHand(_ rng: inout SplitMix64, sideways: Bool, over target: CGRect) -> Stroke {
        func r(_ a: Double, _ b: Double) -> Double { a + (b - a) * Double(rng.next() >> 11) / Double(1 << 53) }
        let sweeps = Int(r(5, 14.99)), over = r(2, 10), lean = r(-0.35, 0.35)
        let box = target.insetBy(dx: -over, dy: -over)
        let long = Double(sideways ? box.height : box.width), short = Double(sideways ? box.width : box.height)
        var corners: [(Double, Double)] = []
        for i in 0...sweeps {
            let along = long * (Double(i) + r(-0.25, 0.25)) / Double(sweeps), side = (i % 2 == 0 ? 0.5 : -0.5) * short * r(0.75, 1.2)
            let a = along + side * tan(lean)
            corners.append(sideways ? (Double(box.midX) + side, Double(box.minY) + a) : (Double(box.minX) + a, Double(box.midY) + side))
        }
        let raw = stroke(corners, seconds: r(0.07, 0.24) * Double(sweeps))
        // Rounded turns.
        let n = Int(r(1, 5)); var pts = raw.points
        for i in pts.indices { let w = raw.points[max(0, i - n)...min(pts.count - 1, i + n)]
            pts[i] = StrokePoint(x: w.map(\.x).reduce(0, +) / Float(w.count), y: w.map(\.y).reduce(0, +) / Float(w.count), timeOffset: raw.points[i].timeOffset) }
        return Stroke(tool: .pen, color: .black, width: 2, points: pts)
    }

    /// 31 % went whole and 17 % in part before THE-132; now 66 % and 14 %.
    @Test func mostScribblesByHandEraseTheWholeWord() {
        var rng = SplitMix64(seed: 7), whole = 0, part = 0
        let word = word, ids = Set(word.map(\.id))
        for i in 0..<400 {
            let gone = erased(by: byHand(&rng, sideways: i % 2 == 1, over: CGRect(x: 100, y: 100, width: 50, height: 20)), word)
            if gone == ids { whole += 1 } else if !gone.isEmpty { part += 1 }
        }
        #expect(whole >= 260, "\(whole) of 400 whole")
        #expect(part <= 60, "\(part) of 400 in part")
    }

    /// A wide zigzag over "plant" in 36 pt letters, quick and slow, as recorded from the app. The first two sweeps
    /// start above the word and the last ends below it, so its edge covers much of the small letters.
    @Test(arguments: [0.8, 2.4], [1.0, 1.6]) func aZigzagOverASmallWordErasesItsLetters(seconds: Double, zoom: Double) {
        // Letters of the Hershey font, 21 units high: two bytes a point, each from "R" (82).
        let letters = ["p": #"LMLb RLPNNPMSMUNWPXSXUWXUZS[P[NZLX"#, "l": "RFR[", "a": #"XMX[ RXPVNTMQMONMPLSLUMXOZQ[T[VZXX"#,
                       "n": #"MMM[ RMQPNRMUMWNXQX["#, "t": #"RFRWSZU[W[ ROMVM"#]
        let place: [(String, Double)] = [("p", 200), ("l", 230.9), ("a", 244.6), ("n", 277.1), ("t", 309.7)]
        var word: [Stroke] = []
        for (letter, x) in place {
            for part in letters[letter]!.components(separatedBy: " R") {
                let b = Array(part.utf8).map { Double($0) - 82 }
                word.append(Stroke(tool: .pen, color: .black, width: 2, points: stride(from: 0, to: b.count - 1, by: 2).map {
                    StrokePoint(x: Float((x + (b[$0] + 9) * 36 / 21) / zoom), y: Float((440 + (b[$0 + 1] - 9) * 36 / 21) / zoom))
                }))
            }
        }
        let gesture = Stroke(tool: .pen, color: .black, width: 2, points: (0...70).map { k in
            let t = Double(k) / 70, side = abs((t * 7).truncatingRemainder(dividingBy: 2) - 1)
            return StrokePoint(x: Float((195 + 120 * side) / zoom), y: Float((402 + 40 * t) / zoom), timeOffset: Float(seconds * t))
        })
        #expect(erased(by: gesture, word).count >= 5, "of \(word.count)")
    }

    @Test func aStrokeOnlyTouchedStays() {
        let long = stroke([(20, 110), (400, 110)]), short = stroke([(100, 102), (125, 112), (150, 103)])
        #expect(erased(by: zigzag(96, 154, 92, 120, sweeps: 14), [long, short]) == [short.id])
    }

    @Test func brokenInputIsNoScribble() {
        #expect(ScribbleErase.strokeIDs(under: [], in: []).isEmpty)
        let nan = Array(repeating: StrokePoint(x: .nan, y: 1), count: 50), dot = Array(repeating: StrokePoint(x: 1, y: 1), count: 50)
        for points in [nan, dot] { #expect(ScribbleErase.strokeIDs(under: points, in: word.map { .stroke($0) }).isEmpty) }
    }
}
