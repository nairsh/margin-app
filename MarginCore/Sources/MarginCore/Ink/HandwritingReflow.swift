import CoreGraphics
import Foundation

/// Handwriting reflow (ADR-020): moves handwritten words into a narrower or wider column, like text wrapping.
/// Pure and on device. Word boxes come from handwriting OCR (`SearchIndex.words(…)[.handwriting]`).
/// ponytail: plain geometric heuristics on Vision's word boxes; tune the constants below against real Pencil
/// writing before reaching for anything smarter.
public enum HandwritingReflow {
    // Sizes marked "× h" are shares of the median word height; "× pitch" of the line pitch.
    /// A stroke belongs to a word when this share of its own box lies inside the word's box (or its centre does).
    static let ownWordShare: CGFloat = 0.3
    /// Word boxes overlapping this much (of the smaller box) are one box: Vision gave the line's box for each word.
    static let lineBoxOverlap: CGFloat = 0.8
    /// Inside a line box, a horizontal gap wider than this (× h) starts a new word.
    static let lineBoxWordGap: CGFloat = 0.25
    /// A stroke outside every word joins the nearest word whose box grown by this (× h) holds its centre:
    /// i-dots, t-crossbars, accents, commas.
    static let attachReach: CGFloat = 0.5
    /// Other strokes, text boxes and images group into blocks when their boxes grown by this (× h) touch.
    static let blockReach: CGFloat = 0.5
    /// A unit is on a line when its vertical middle is this close (× h) to the line's middle.
    static let sameLine: CGFloat = 0.6
    /// A new paragraph starts when the gap to the line above is more than this (× pitch)…
    static let paragraphGap: CGFloat = 1.8
    /// …or when a line starts indented more than this (× h).
    static let paragraphIndent: CGFloat = 2
    /// Used when the input has no word gaps (× h) or only one line (× h).
    static let fallbackWordGap: CGFloat = 0.35
    static let fallbackPitch: CGFloat = 1.5
    /// A paragraph gap is kept, clamped to this many line pitches.
    static let paragraphGapRange: ClosedRange<CGFloat> = 1...3

    /// Moves (never scales or reshapes) the selected elements so the handwriting flows into a column `width` wide,
    /// starting at the selection's top-left. Same ids and order, ready for `.update`. nil when no word box overlaps
    /// a selected stroke, or `width` isn't a positive number.
    public static func reflow(_ selection: [CanvasElement], words: [CGRect], width: CGFloat) -> [CanvasElement]? {
        guard width.isFinite, width > 0 else { return nil }
        let boxes = selection.map(\.bounds)
        let usable = boxes.indices.filter { finite(boxes[$0]) }
        guard let firstBox = usable.first.map({ boxes[$0] }) else { return nil }
        let area = usable.reduce(firstBox) { $0.union(boxes[$1]) }

        // 1. Words touching the selection. Boxes that are nearly the same are one line box.
        var groups: [(box: CGRect, count: Int)] = []
        for w in words where finite(w) && w.intersects(area) {
            if let k = groups.firstIndex(where: { overlapShare($0.box, w) >= lineBoxOverlap }) {
                groups[k].count += 1
                groups[k].box = groups[k].box.union(w)
            } else {
                groups.append((w, 1))
            }
        }
        guard !groups.isEmpty else { return nil }
        let h = median(groups.map(\.box.height))

        // 2. Strokes to words.
        var members = Array(repeating: [Int](), count: groups.count)
        var loose: [Int] = []
        for i in usable {
            if case .stroke = selection[i], let k = word(for: boxes[i], in: groups.map(\.box), reach: attachReach * h) {
                members[k].append(i)
            } else {
                loose.append(i)
            }
        }
        guard members.contains(where: { !$0.isEmpty }) else { return nil }
        var units: [[Int]] = []
        for (k, m) in members.enumerated() where !m.isEmpty {
            units += groups[k].count > 1 ? splitByGaps(m, boxes, gap: lineBoxWordGap * h) : [m]
        }
        // 3. Doodles, arrows, text boxes and images flow as blocks.
        units += clusters(loose, boxes, reach: blockReach * h)
        let unitBox = units.map { $0.dropFirst().reduce(boxes[$0[0]]) { $0.union(boxes[$1]) } }

        // 4. Lines, top to bottom; units left to right.
        let lines = lines(unitBox, height: h)

        // 5. Spacing from the input.
        let pitches = zip(lines, lines.dropFirst()).map { $1.mid - $0.mid }
        let pitch = pitches.isEmpty ? fallbackPitch * h : median(pitches)
        let gaps = lines.flatMap { line in zip(line.items, line.items.dropFirst()).map { max(0, unitBox[$1].minX - unitBox[$0].maxX) } }
        let wordGap = gaps.isEmpty ? fallbackWordGap * h : median(gaps)

        // 6. Greedy fill from the top-left. Each unit keeps its vertical offset from its old line's middle.
        let x0 = area.minX, limit = x0 + width + 0.01   // 0.01: float slack, so the original width keeps its breaks
        var x = x0, mid = lines[0].mid, empty = true
        var moves = Array(repeating: CGVector.zero, count: selection.count)
        for (li, line) in lines.enumerated() {
            if li > 0 {
                let gap = line.mid - lines[li - 1].mid
                let indent = unitBox[line.items[0]].minX - x0
                if gap > paragraphGap * pitch || indent > paragraphIndent * h {
                    mid += min(max(gap, paragraphGapRange.lowerBound * pitch), paragraphGapRange.upperBound * pitch)
                    x = x0
                    empty = true
                }
            }
            for u in line.items {
                let b = unitBox[u]
                if !empty, x + wordGap + b.width > limit {
                    mid += pitch
                    x = x0
                    empty = true
                }
                if !empty { x += wordGap }
                let move = CGVector(dx: x - b.minX, dy: mid - line.mid)
                for i in units[u] { moves[i] = move }
                x += b.width
                empty = false
                if b.width > width { x = .infinity }   // too wide for the column: alone on its line
            }
        }

        // 7. Translations only, same ids, same order.
        return selection.indices.map { i in
            let m = moves[i]
            return m == .zero ? selection[i] : PageEditing.translate([selection[i]], dx: m.dx, dy: m.dy)[0]
        }
    }

    /// Boxes grouped into lines by their middles: top to bottom, each line's boxes left to right. `height` is the usual
    /// height of a word (the boxes' median when nil).
    static func lines(_ boxes: [CGRect], height: CGFloat? = nil) -> [(mid: CGFloat, items: [Int])] {
        guard !boxes.isEmpty else { return [] }
        let reach = sameLine * (height ?? median(boxes.map(\.height)))
        var lines: [(mid: CGFloat, items: [Int])] = []
        for i in boxes.indices.sorted(by: { boxes[$0].midY < boxes[$1].midY }) {
            let mid = boxes[i].midY
            if let l = lines.indices.filter({ abs(lines[$0].mid - mid) <= reach })
                .min(by: { abs(lines[$0].mid - mid) < abs(lines[$1].mid - mid) }) {
                let n = CGFloat(lines[l].items.count)
                lines[l].mid = (lines[l].mid * n + mid) / (n + 1)
                lines[l].items.append(i)
            } else {
                lines.append((mid, [i]))
            }
        }
        lines.sort { $0.mid < $1.mid }
        for l in lines.indices { lines[l].items.sort { boxes[$0].minX < boxes[$1].minX } }
        return lines
    }

    static func finite(_ r: CGRect) -> Bool {
        !r.isNull && !r.isInfinite && r.minX.isFinite && r.minY.isFinite && r.width.isFinite && r.height.isFinite
            && r.width > 0 && r.height > 0
    }

    /// Intersection area as a share of the smaller box.
    static func overlapShare(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        guard !i.isNull else { return 0 }
        return i.width * i.height / max(min(a.width * a.height, b.width * b.height), .leastNonzeroMagnitude)
    }

    static func median(_ v: [CGFloat]) -> CGFloat {
        let s = v.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    /// The word a stroke with box `b` belongs to: most overlap (≥ `ownWordShare`, or its centre inside), else the
    /// nearest word within `reach` of its centre.
    static func word(for b: CGRect, in words: [CGRect], reach: CGFloat) -> Int? {
        let c = CGPoint(x: b.midX, y: b.midY), area = b.width * b.height
        func share(_ w: CGRect) -> CGFloat {
            let i = b.intersection(w)
            return i.isNull || area <= 0 ? 0 : i.width * i.height / area
        }
        if let k = words.indices.filter({ share(words[$0]) >= ownWordShare || words[$0].contains(c) })
            .max(by: { share(words[$0]) < share(words[$1]) }) {
            return k
        }
        func distance(_ w: CGRect) -> CGFloat {
            hypot(max(w.minX - c.x, 0, c.x - w.maxX), max(w.minY - c.y, 0, c.y - w.maxY))
        }
        return words.indices.filter { words[$0].insetBy(dx: -reach, dy: -reach).contains(c) }
            .min { distance(words[$0]) < distance(words[$1]) }
    }

    /// Splits one line box's strokes into words at horizontal gaps wider than `gap`.
    static func splitByGaps(_ items: [Int], _ boxes: [CGRect], gap: CGFloat) -> [[Int]] {
        var out: [[Int]] = [], right = -CGFloat.infinity
        for i in items.sorted(by: { boxes[$0].minX < boxes[$1].minX }) {
            if out.isEmpty || boxes[i].minX - right > gap { out.append([i]); right = boxes[i].maxX }
            else { out[out.count - 1].append(i); right = max(right, boxes[i].maxX) }
        }
        return out
    }

    /// Groups whose boxes, grown by `reach`, touch (directly or through others).
    /// ponytail: O(n²) pairs; fine for a lasso selection, use a grid if huge selections get slow.
    static func clusters(_ items: [Int], _ boxes: [CGRect], reach: CGFloat) -> [[Int]] {
        var parent = Array(items.indices)
        func root(_ i: Int) -> Int { var i = i; while parent[i] != i { i = parent[i] }; return i }
        for a in items.indices {
            for b in items.indices where b > a
                && boxes[items[a]].insetBy(dx: -reach, dy: -reach).intersects(boxes[items[b]].insetBy(dx: -reach, dy: -reach)) {
                parent[root(b)] = root(a)
            }
        }
        var groups: [Int: [Int]] = [:]
        for k in items.indices { groups[root(k), default: []].append(items[k]) }
        return groups.keys.sorted().map { groups[$0]! }
    }
}
