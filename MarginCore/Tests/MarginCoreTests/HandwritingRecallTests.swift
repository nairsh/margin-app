import CoreGraphics
import Foundation
import Testing
@testable import MarginCore

// Handwriting search recall (milestone M3 acceptance: at least 90 percent on 50 pages of printed-style handwriting).
//
// The pages are written by synthetic writers: single-stroke Hershey letters (Fixtures/Handwriting) with per-writer
// slant, size, spacing, line drift and a wobbly pen. They go through the real path: strokes, the OCR render,
// Vision, the search index, and a search for each word as a user types it. A word counts as found only when a hit on
// its page has a match rect on the word itself, so prefix matches of other words don't count. Recall is counted per
// distinct word on a page: a word written twice on a page counts once, found if either copy is.
//
// This is a stand-in for real handwriting, which needs real Pencil pages (docs/search.md). Runs only with
// MARGIN_RECALL=1 (CI sets it), since 60 pages of Vision take a minute or two.

private let recallEnabled = ProcessInfo.processInfo.environment["MARGIN_RECALL"] == "1"
private let handwritingFixtures = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/Handwriting")

/// A Hershey font: pen-down polylines in font units (y down), for ASCII 32 upwards.
struct HersheyFont {
    struct Glyph {
        var left: Double
        var right: Double
        var strokes: [[CGPoint]]
    }

    let name: String
    let glyphs: [Character: Glyph]
    let capLine: Double
    let baseLine: Double

    init(named name: String) throws {
        self.name = name
        let text = try String(contentsOf: handwritingFixtures.appending(path: "\(name).jhf"), encoding: .utf8)
        var glyphs: [Character: Glyph] = [:]
        var cap = -12.0, base = 9.0
        var code: UInt32 = 32
        let r = Int(UInt8(ascii: "R"))
        for line in text.split(separator: "\n") {
            if line.hasPrefix("#") {
                let json = Data(line.dropFirst().utf8)
                if let meta = try? JSONSerialization.jsonObject(with: json) as? [String: Any] {
                    if let v = meta["define_cap_line"] as? NSNumber { cap = v.doubleValue }
                    if let v = meta["define_base_line"] as? NSNumber { base = v.doubleValue }
                }
                continue
            }
            let bytes: [UInt8] = Array(line.utf8)
            guard bytes.count >= 10 else { continue }
            var strokes: [[CGPoint]] = []
            var current: [CGPoint] = []
            var i = 10
            while i + 1 < bytes.count {
                if bytes[i] == UInt8(ascii: " ") && bytes[i + 1] == UInt8(ascii: "R") {
                    if current.count > 1 { strokes.append(current) }
                    current = []
                } else {
                    let x = Double(Int(bytes[i]) - r), y = Double(Int(bytes[i + 1]) - r)
                    current.append(CGPoint(x: x, y: y))
                }
                i += 2
            }
            if current.count > 1 { strokes.append(current) }
            if let scalar = Unicode.Scalar(code) {
                glyphs[Character(scalar)] = Glyph(left: Double(Int(bytes[8]) - r), right: Double(Int(bytes[9]) - r), strokes: strokes)
            }
            code += 1
        }
        self.glyphs = glyphs
        capLine = cap
        baseLine = base
    }
}

/// One person's handwriting: a font plus the habits that make each writer different.
struct SyntheticWriter {
    let font: HersheyFont
    let joined: Bool
    /// Points from the cap line to the baseline.
    let capHeight: Double
    /// Horizontal lean: x moves by `slant` points per point above the baseline.
    let slant: Double
    /// Extra space after each letter and between words, in font units.
    let tracking: Double
    let wordGap: Double
    /// Amplitude of the slow drift of the pen tip along a stroke, in points.
    let wobble: Double
    let width: Float
    let penStyle: PenStyle

    init(font: HersheyFont, joined: Bool, rng: inout SplitMix64) {
        self.font = font
        self.joined = joined
        capHeight = Double.random(in: 16...28, using: &rng)
        slant = Double.random(in: -0.08...0.32, using: &rng)
        tracking = joined ? 0 : Double.random(in: 0...3, using: &rng)
        wordGap = Double.random(in: 9...16, using: &rng)
        wobble = Double.random(in: 0.2...0.9, using: &rng) * capHeight / 20
        width = Float.random(in: 1.4...3.0, using: &rng)
        penStyle = PenStyle.allCases.randomElement(using: &rng) ?? .ball
    }

    /// Writes `word` with its baseline starting at `origin` (page points), the line tilted by `tilt` radians.
    /// Returns the strokes, the word's ink bounds and where the next word starts.
    func write(_ word: String, at origin: CGPoint, tilt: Double, rng: inout SplitMix64) -> (strokes: [Stroke], box: CGRect, next: CGPoint) {
        let unit = capHeight / (font.baseLine - font.capLine)
        var cursor = 0.0
        var strokes: [Stroke] = []
        var box = CGRect.null
        let (cosT, sinT) = (cos(tilt), sin(tilt))
        for ch in word {
            guard let glyph = font.glyphs[ch] else { continue }
            let size = unit * Double.random(in: 0.93...1.07, using: &rng)
            let lift = Double.random(in: -0.07...0.07, using: &rng) * capHeight
            for line in glyph.strokes {
                var local: [CGPoint] = []
                for p in line {
                    let y = (Double(p.y) - font.baseLine) * size + lift
                    let x = cursor * unit + (Double(p.x) - glyph.left) * size - slant * y
                    local.append(CGPoint(x: x, y: y))
                }
                let pen = penPath(local, rng: &rng)
                var points: [StrokePoint] = []
                for (k, p) in pen.enumerated() {
                    let (lx, ly) = (Double(p.x), Double(p.y))
                    let px: Double = Double(origin.x) + lx * cosT - ly * sinT
                    let py: Double = Double(origin.y) + lx * sinT + ly * cosT
                    box = box.union(CGRect(x: px, y: py, width: 0, height: 0))
                    let pressure = Float(0.65 + 0.25 * sin(Double(k) / 7))
                    points.append(StrokePoint(x: Float(px), y: Float(py), pressure: pressure, timeOffset: Float(k) * 0.008))
                }
                strokes.append(Stroke(tool: .pen, color: .black, width: width, points: points, penStyle: penStyle))
            }
            cursor += glyph.right - glyph.left + tracking
        }
        let advance = (cursor + wordGap) * unit
        let next = CGPoint(x: Double(origin.x) + advance * cosT, y: Double(origin.y) + advance * sinT)
        return (strokes, box, next)
    }

    /// Resamples a polyline about every 1.5 pt and moves it by a slow, smooth wobble, like a hand.
    private func penPath(_ line: [CGPoint], rng: inout SplitMix64) -> [CGPoint] {
        let phase = (Double.random(in: 0...6.28, using: &rng), Double.random(in: 0...6.28, using: &rng))
        let freq = Double.random(in: 0.08...0.2, using: &rng)
        var out: [CGPoint] = []
        var travelled = 0.0
        for (a, b) in zip(line, line.dropFirst()) {
            let dx = Double(b.x - a.x), dy = Double(b.y - a.y)
            let length = (dx * dx + dy * dy).squareRoot()
            let steps = max(1, Int(length / 1.5))
            for s in 0..<steps {
                let t = Double(s) / Double(steps)
                let d = travelled + length * t
                let wx = wobble * sin(d * freq + phase.0), wy = wobble * cos(d * freq * 1.3 + phase.1)
                out.append(CGPoint(x: Double(a.x) + dx * t + wx, y: Double(a.y) + dy * t + wy))
            }
            travelled += length
        }
        if let last = line.last {
            out.append(CGPoint(x: Double(last.x) + wobble * sin(travelled * freq + phase.0),
                               y: Double(last.y) + wobble * cos(travelled * freq * 1.3 + phase.1)))
        }
        return out
    }
}

/// Everyday note-taking words, 3 letters or more.
private let vocabulary: [String] = """
    meeting agenda project budget review summary notes lecture chapter history biology chemistry physics market \
    customer design sketch draft final report deadline monday tuesday friday weekend morning evening question answer \
    example problem solution method result theory energy water plant garden kitchen recipe butter sugar flour \
    travel flight hotel ticket museum station bridge river mountain forest island village city street office \
    window paper pencil marker folder letter number figure table column total average percent price invoice \
    student teacher school course exam grade study reading writing language english french spanish poetry novel \
    music piano guitar concert movie camera photo picture colour orange purple yellow green black white silver \
    doctor nurse health exercise running swimming football tennis coffee dinner lunch breakfast bread cheese apple \
    lemon cherry tomato onion carrot potato family friend brother sister mother father birthday holiday summer \
    winter spring autumn weather cloud storm planet rocket engine machine computer keyboard screen network server \
    update version release feature backlog sprint goal plan idea insight research survey interview quote source \
    citation memory focus habit routine journal diary simple careful quick strong bright quiet happy useful \
    important urgent later today tomorrow yesterday always never often maybe because before after between under \
    above around inside outside through during against without within about other every first second third
    """.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init).filter { $0.count >= 3 }

private struct WrittenPage {
    let style: String
    let info: PageInfo
    let content: PageContent
    /// Lowercased word -> the ink box of each place it was written.
    let words: [String: [CGRect]]
}

private func writePage(_ writer: SyntheticWriter, style: String, rng: inout SplitMix64) -> WrittenPage {
    let info = PageInfo(size: .a4, paper: .lined)
    let margin = 48.0, right = Double(info.size.width) - margin, bottom = Double(info.size.height) - 60
    let lineHeight = writer.capHeight * Double.random(in: 2.0...2.6, using: &rng)
    var elements: [CanvasElement] = []
    var words: [String: [CGRect]] = [:]
    var baselineY = 80 + writer.capHeight
    while baselineY < bottom {
        let tilt = Double.random(in: -0.015...0.015, using: &rng)
        var position = CGPoint(x: margin + Double.random(in: 0...14, using: &rng), y: baselineY)
        var wordsOnLine = 0
        while true {
            let word = vocabulary[Int.random(in: 0..<vocabulary.count, using: &rng)]
            let written = writer.write(word, at: position, tilt: tilt, rng: &rng)
            if written.box.maxX > right { break }
            elements += written.strokes.map { CanvasElement.stroke($0) }
            words[word.lowercased(), default: []].append(written.box)
            position = written.next
            wordsOnLine += 1
        }
        if wordsOnLine == 0 { break }
        baselineY += lineHeight
    }
    return WrittenPage(style: style, info: info, content: PageContent(pageID: info.id, elements: elements), words: words)
}

@Test(.enabled(if: recallEnabled, "set MARGIN_RECALL=1 to run the handwriting recall test"), .timeLimit(.minutes(20)))
func handwritingSearchRecall() async throws {
    var rng = SplitMix64(seed: 2026)
    let printFonts = try [HersheyFont(named: "futural"), HersheyFont(named: "rowmans")]
    let joinedFonts = try [HersheyFont(named: "scripts"), HersheyFont(named: "cursive")]
    var pages: [WrittenPage] = []
    // 50 pages of printed-style handwriting (the acceptance set), 10 joined ones (reported, not yet a target).
    for n in 0..<50 {
        let font = printFonts[n % printFonts.count]
        pages.append(writePage(SyntheticWriter(font: font, joined: false, rng: &rng), style: "print", rng: &rng))
    }
    for n in 0..<10 {
        let font = joinedFonts[n % joinedFonts.count]
        pages.append(writePage(SyntheticWriter(font: font, joined: true, rng: &rng), style: "joined", rng: &rng))
    }

    let nb = UUID()
    let indexer = SearchIndexer(index: try SearchIndex(rootURL: testTempURL("MarginRecall")))
    let clock = ContinuousClock(), started = clock.now
    for start in stride(from: 0, to: pages.count, by: 4) {
        let batch = Array(pages[start..<min(start + 4, pages.count)])
        try await withThrowingTaskGroup(of: Void.self) { group in
            for page in batch {
                group.addTask { _ = try await indexer.indexPage(notebookID: nb, page: page.info, content: page.content, pdfURL: nil) }
            }
            try await group.waitForAll()
        }
    }
    let elapsed = clock.now - started

    // Recall three ways: as typed only, plus Vision's hidden alternates, plus similar words (what the app does).
    let byID = Dictionary(uniqueKeysWithValues: pages.map { ($0.info.id, $0) })
    indexer.index.waitForSimilarTerms() // as the app has them once the background load is done
    var results: [SearchIndex.Matching: [String: RecallTally]] = [:]
    let allModes: [SearchIndex.Matching] = [.exact, .alternates, .similar]
    for matching in allModes {
        results[matching] = try measureRecall(pages, byID: byID, index: indexer.index, notebookID: nb, matching: matching)
    }
    let modes: [(SearchIndex.Matching, String)] = [(.exact, "exact"), (.alternates, "+alternates"), (.similar, "+similar")]
    for (matching, name) in modes {
        for style in ["print", "joined"] {
            let t = results[matching]?[style] ?? RecallTally()
            let n = Double(max(1, t.words))
            print(String(format: "[recall] %@ %@: %d distinct words on %d pages; found at the word %.1f%%, on the page %.1f%%; %.2f similar hits per search on pages without the word",
                         name, style, t.words, pages.filter { $0.style == style }.count, Double(t.located) / n * 100,
                         Double(t.onPage) / n * 100, Double(t.similarElsewhere) / n))
            if matching != .alternates {
                print("[recall] \(name) \(style) misses (word→what OCR read there): \(t.missed.prefix(40).joined(separator: ", "))")
            }
        }
    }
    print(String(format: "[recall] OCR + index of %d pages: %.1f s", pages.count,
                       Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18))

    let exact = results[.exact] ?? [:], similar = results[.similar] ?? [:]
    let printed = similar["print"] ?? RecallTally(), joined = similar["joined"] ?? RecallTally()
    #expect(printed.words >= 1000, "the 50 printed pages should hold at least 1,000 distinct page-words")
    // Match rects are word boxes, not whole lines (else "at the word" would only mean "on the line").
    let ratios = printed.widthRatios.sorted()
    let median = ratios.isEmpty ? 0 : ratios[ratios.count / 2]
    print(String(format: "[recall] median match-rect width / written word width: %.2f", median))
    #expect(median > 0.5 && median < 3, "match rects should be about one word wide (median ratio \(median))")
    #expect(Double(printed.located) >= 0.9 * Double(printed.words),
            "printed-style recall \(printed.located)/\(printed.words) is under the 90% target")
    // Joined script was 93.7% before similar matching (2026-11-16); it must not fall back below 93%.
    #expect(Double(joined.located) >= 0.93 * Double(joined.words),
            "joined-script recall \(joined.located)/\(joined.words) is under 93%")
    for style in ["print", "joined"] {
        let before = exact[style]?.located ?? 0, after = similar[style]?.located ?? 0
        #expect(after >= before, "similar matching lost \(style) words: \(after) < \(before)")
    }
}

private struct RecallTally {
    var words = 0, onPage = 0, located = 0
    /// Similar hits on pages where the word was never written: the noise similar matching adds.
    var similarElsewhere = 0
    var missed: [String] = []
    var widthRatios: [Double] = []
}

/// Searches every written word as typed and tallies, per writing style, whether a hit on its page lands on it.
private func measureRecall(_ pages: [WrittenPage], byID: [UUID: WrittenPage], index: SearchIndex, notebookID nb: UUID,
                           matching: SearchIndex.Matching) throws -> [String: RecallTally] {
    var tallies: [String: RecallTally] = [:]
    for page in pages {
        var tally = tallies[page.style] ?? RecallTally()
        let read = try index.words(notebookID: nb, pageID: page.info.id)[.handwriting] ?? []
        for (word, boxes) in page.words.sorted(by: { $0.key < $1.key }) {
            tally.words += 1
            let hits = try index.search(query: word, notebookID: nb, limit: 500, matching: matching)
            tally.similarElsewhere += hits.filter { hit in
                hit.isSimilar && hit.pageID.flatMap { byID[$0]?.words[word] } == nil
            }.count
            guard let hit = hits.first(where: { $0.pageID == page.info.id && $0.source == .handwriting }) else {
                let near = read.filter { r in boxes.contains { $0.insetBy(dx: -3, dy: -3).intersects(r.rect) } }.map(\.text)
                tally.missed.append("\(word)→\(near.isEmpty ? "∅" : near.joined(separator: " "))")
                continue
            }
            tally.onPage += 1
            let onWord = hit.matchRects.first { rect in boxes.contains { $0.insetBy(dx: -4, dy: -4).intersects(rect) } }
            if let onWord, let box = boxes.first(where: { $0.insetBy(dx: -4, dy: -4).intersects(onWord) }) {
                tally.located += 1
                tally.widthRatios.append(Double(onWord.width) / max(1, Double(box.width)))
            } else { tally.missed.append("\(word)→(elsewhere)") }
        }
        tallies[page.style] = tally
    }
    return tallies
}

@Test func hersheyFontsParseAndCoverLetters() throws {
    for name in ["futural", "rowmans", "scripts", "cursive"] {
        let font = try HersheyFont(named: name)
        #expect(font.baseLine - font.capLine == 21, "\(name)")
        for ch in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ" {
            let glyph = try #require(font.glyphs[ch], "\(name) has no \(ch)")
            #expect(!glyph.strokes.isEmpty && glyph.right > glyph.left, "\(name) \(ch)")
        }
        #expect(font.glyphs[" "]?.strokes.isEmpty == true)
    }
    // A writer is deterministic for a seed, and its word box holds every point it drew.
    var a = SplitMix64(seed: 7), b = SplitMix64(seed: 7)
    let font = try HersheyFont(named: "futural")
    let w1 = SyntheticWriter(font: font, joined: false, rng: &a), w2 = SyntheticWriter(font: font, joined: false, rng: &b)
    let x = w1.write("garden", at: CGPoint(x: 50, y: 100), tilt: 0.01, rng: &a)
    let y = w2.write("garden", at: CGPoint(x: 50, y: 100), tilt: 0.01, rng: &b)
    #expect(x.box == y.box && x.strokes.count == y.strokes.count)
    // "garden": d reaches up to about the cap line, g hangs below the baseline.
    #expect(x.box.width > 3 * w1.capHeight && x.box.minY < 100 - 0.6 * w1.capHeight)
    #expect(x.box.maxY > 100 && x.box.maxY < 100 + 0.7 * w1.capHeight)
    #expect(x.next.x > x.box.maxX)
}
