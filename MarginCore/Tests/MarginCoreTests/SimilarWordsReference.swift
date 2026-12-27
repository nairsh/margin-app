import Foundation
@testable import MarginCore

extension SimilarWords {
    /// The distance from `a` to `b` in half edits as `SimilarWords` defines it, or nil when it is over `limit`: the whole
    /// table, no band and no early exit. The reference `SimilarTerms.matches` is tested against.
    static func distance(_ a: [UInt32], _ b: [UInt32], limit: Int) -> Int? {
        var d = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = 2 * i }
        for j in 0...b.count { d[0][j] = 2 * j }
        for i in 1..<max(1, a.count + 1) {
            for j in 1..<max(1, b.count + 1) {
                let x = a[i - 1], y = b[j - 1]
                let substitution = x == y ? 0 : x < 128 && y < 128 ? Int(pairCost[Int(x) * 128 + Int(y)]) : 2
                var best = min(d[i - 1][j] + 2, d[i][j - 1] + 2, d[i - 1][j - 1] + substitution)
                if i > 1, j > 1, x == b[j - 2], a[i - 2] == y { best = min(best, d[i - 2][j - 2] + 2) } // swapped neighbours
                if i > 1, isMerge(a[i - 2], x, y) { best = min(best, d[i - 2][j - 1] + 1) }
                if j > 1, isMerge(b[j - 2], y, x) { best = min(best, d[i - 1][j - 2] + 1) }
                d[i][j] = best
            }
        }
        return d[a.count][b.count] <= limit ? d[a.count][b.count] : nil
    }

    /// With the limit for `a`'s length.
    static func distance(_ a: String, _ b: String) -> Int? {
        let x = fold(a).unicodeScalars.map(\.value), y = fold(b).unicodeScalars.map(\.value)
        return distance(x, y, limit: limit(letters: x.count))
    }
}

extension SimilarTerms {
    /// Every term in the set, sorted.
    func allTerms() -> [String] {
        func terms(below node: Int, _ prefix: String) -> [String] {
            var out: [String] = []
            var child = Int(nodes[node].firstChild)
            while child >= 0 {
                let word = prefix + String(Unicode.Scalar(nodes[child].label)!)
                if nodes[child].isTerm { out.append(word) }
                if nodes[child].live > 0 { out += terms(below: child, word) }
                child = Int(nodes[child].nextSibling)
            }
            return out
        }
        return terms(below: 0, "").sorted()
    }
}

extension SearchIndex {
    /// Waits until the OCR terms are in memory, starting the load if needed.
    func waitForSimilarTerms() {
        prepareSimilarTerms()
        while lock.withLock({ termsLoad == .running }) { Thread.sleep(forTimeInterval: 0.002) }
    }
}
