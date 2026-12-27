import Foundation

/// Similar-word matching for OCR'd text (handwriting and PDF pages, never typed text). See ADR-026 and
/// `docs/search.md`.
///
/// Costs are in half edits: an ordinary insert, delete, substitution or swap of two neighbours costs 2, and a
/// common OCR confusion costs 1: a confusable letter pair ("a"/"o", "u"/"v", "g"/"q" …) or two letters read as one
/// ("rn"/"m", "cl"/"d" …). How far a query word may be: 4 letters, 2 half edits (one edit); 5–6 letters, 3 (one
/// edit plus one confusion, e.g. "review" read as "reviou"); 7 or more letters, 4 (two edits).
enum SimilarWords {
    /// Query words shorter than this are never matched loosely: too many short words are one edit apart.
    static let minLetters = 4

    /// The most a word of `letters` letters may differ, in half edits.
    static func limit(letters: Int) -> Int { letters >= 7 ? 4 : letters >= 5 ? 3 : 2 }

    /// Lowercased with accents removed, like the index's tokenizer (unicode61 remove_diacritics 2).
    static func fold(_ text: some StringProtocol) -> String {
        String(text).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// Tokens close to what FTS5 unicode61 makes of `text`: folded runs of letters and digits.
    static func tokens(_ text: some StringProtocol) -> [String] {
        fold(text).unicodeScalars.split { !CharacterSet.alphanumerics.contains($0) }.map(String.init)
    }

    /// The distinct tokens of an OCR row (its text and its hidden alternates) that similar-word matching looks at:
    /// 3 or more characters with at least one letter.
    static func terms(_ texts: [String?]) -> Set<String> {
        Set(texts.compactMap(\.self).flatMap(tokens).filter { token in
            token.unicodeScalars.count >= 3 && token.unicodeScalars.contains { CharacterSet.letters.contains($0) }
        })
    }

    /// Substitution cost for ASCII pairs, row-major 128 x 128: 0 same, 1 confusable, 2 other.
    static let pairCost: [UInt8] = {
        var table = [UInt8](repeating: 2, count: 128 * 128)
        for i in 0..<128 { table[i * 128 + i] = 0 }
        for pair in ["ao", "ae", "eo", "ce", "uv", "un", "gq", "il", "o0", "l1", "i1", "s5"] {
            let s: [Int] = pair.unicodeScalars.map { Int($0.value) }
            table[s[0] * 128 + s[1]] = 1
            table[s[1] * 128 + s[0]] = 1
        }
        return table
    }()

    /// True when OCR often reads the two letters `x`, `y` as the one letter `z`: rn→m, in→m, cl→d, vv→w, ii→u.
    /// Plain comparisons, no tuple pattern: this runs in the inner loop, and debug builds don't inline generic `~=`.
    @inline(__always)
    static func isMerge(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> Bool {
        if z == 109 { return y == 110 && (x == 114 || x == 105) } // rn, in → m
        if z == 100 { return x == 99 && y == 108 } // cl → d
        if z == 119 { return x == 118 && y == 118 } // vv → w
        if z == 117 { return x == 105 && y == 105 } // ii → u
        return false
    }

}

/// The OCR terms in the index (table `terms`) as a trie of Unicode scalars, for finding the terms a few half edits
/// from a query word.
///
/// A lookup runs one edit-distance table down the trie, one row per letter of the term (rows are term letters, columns
/// query letters). Terms that share a prefix share its rows. Only a band of `limit` cells either side of the diagonal is
/// computed: every step that changes the length costs at least 1, so cells further out are over the limit anyway. A branch
/// stops as soon as two rows in a row are over the limit (a two-letter merge reads two rows back). In the 10,000-page benchmark (109,500 terms, 334,000 nodes) a one-slip query visits 43,000–57,000
/// nodes, one table row each, where comparing every term ran several rows for each of the 109,500.
///
/// Removing a term only unmarks it: its nodes stay, with a count of the terms below them so empty branches are
/// skipped. The trie is built afresh from the table each time the app starts.
struct SimilarTerms: Sendable {
    struct Node {
        var label: UInt32
        var firstChild: Int32 = -1
        var nextSibling: Int32 = -1
        /// Terms in the set that end at this node or below it.
        var live: Int32 = 0
        var isTerm = false
    }

    /// Node 0 is the root: the empty prefix.
    private(set) var nodes: [Node] = [Node(label: 0)]
    private(set) var count = 0

    mutating func insert(_ term: String) {
        let values: [UInt32] = term.unicodeScalars.map(\.value)
        guard !values.isEmpty else { return }
        // Follow the existing nodes as far as they go. (Pointers: loading 100,000 terms in a debug build is mostly
        // this walk, and debug builds don't specialise array subscripts.)
        var node = 0
        var matched = 0
        nodes.withUnsafeBufferPointer { (buffer: UnsafeBufferPointer<Node>) in
            guard let all = buffer.baseAddress else { return }
            while matched < values.count {
                let value: UInt32 = values[matched]
                var child = Int(all[node].firstChild)
                while child >= 0 && all[child].label != value { child = Int(all[child].nextSibling) }
                if child < 0 { break }
                node = child
                matched += 1
            }
        }
        // Add the rest, each new node the first child of the one before.
        while matched < values.count {
            let child = nodes.count
            let sibling: Int32 = nodes[node].firstChild
            nodes.append(Node(label: values[matched], nextSibling: sibling))
            nodes[node].firstChild = Int32(child)
            node = child
            matched += 1
        }
        guard !nodes[node].isTerm else { return }
        nodes[node].isTerm = true
        // Count the term on every node of its path, root included.
        nodes.withUnsafeMutableBufferPointer { (buffer: inout UnsafeMutableBufferPointer<Node>) in
            guard let all = buffer.baseAddress else { return }
            all[0].live += 1
            var at = 0
            for value in values {
                var child = Int(all[at].firstChild)
                while all[child].label != value { child = Int(all[child].nextSibling) }
                all[child].live += 1
                at = child
            }
        }
        count += 1
    }

    mutating func remove(_ term: String) {
        var path: [Int] = [0]
        var node = 0
        for scalar in term.unicodeScalars {
            var child = Int(nodes[node].firstChild)
            while child >= 0 && nodes[child].label != scalar.value { child = Int(nodes[child].nextSibling) }
            guard child >= 0 else { return }
            node = child
            path.append(node)
        }
        guard node != 0, nodes[node].isTerm else { return }
        nodes[node].isTerm = false
        for step in path { nodes[step].live -= 1 }
        count -= 1
    }

    /// Indexed terms that `word` could be an OCR slip of, closest first, at most `maxCount`. Empty for words under
    /// `SimilarWords.minLetters` letters or with anything but letters. Terms that start with the word are left out:
    /// the prefix match already finds them.
    func similar(to word: String, maxCount: Int = 12) -> [String] {
        let folded = SimilarWords.fold(word)
        let query: [UInt32] = folded.unicodeScalars.map(\.value)
        guard query.count >= SimilarWords.minLetters,
              folded.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) }) else { return [] }
        return matches(query, limit: SimilarWords.limit(letters: query.count))
            .filter { !$0.term.starts(with: query) }
            .map { (cost: $0.cost, term: Self.string($0.term)) }
            .sorted { $0 < $1 }
            .prefix(maxCount).map(\.term)
    }

    /// Every term within `limit` half edits of `query` (folded scalars), with its distance, in no particular order.
    ///
    /// Raw pointers and no generic calls in the loop: debug builds don't specialise or inline those.
    func matches(_ query: [UInt32], limit: Int) -> [(term: [UInt32], cost: Int)] {
        var found: [(term: [UInt32], cost: Int)] = []
        let n = query.count
        guard n > 0, limit >= 0, nodes[0].live > 0 else { return found }
        let big = limit + 1
        let width = n + 1
        let maxDepth = n + limit
        // rows[p * width + j]: distance from the term's first p letters to the query's first j, capped at `big`.
        let rows = UnsafeMutablePointer<Int>.allocate(capacity: (maxDepth + 1) * width)
        let rowMin = UnsafeMutablePointer<Int>.allocate(capacity: maxDepth + 1)
        // cursor[p]: the next node to visit at depth p (walking a sibling list), or -1 when there is none.
        let cursor = UnsafeMutablePointer<Int>.allocate(capacity: maxDepth + 2)
        let path = UnsafeMutablePointer<UInt32>.allocate(capacity: maxDepth + 1)
        let q = UnsafeMutablePointer<UInt32>.allocate(capacity: n)
        defer {
            rows.deallocate()
            rowMin.deallocate()
            cursor.deallocate()
            path.deallocate()
            q.deallocate()
        }
        for i in 0..<n { q[i] = query[i] }
        for j in 0...n { rows[j] = 2 * j < big ? 2 * j : big }
        rowMin[0] = 0
        nodes.withUnsafeBufferPointer { (buffer: UnsafeBufferPointer<Node>) in
            SimilarWords.pairCost.withUnsafeBufferPointer { (table: UnsafeBufferPointer<UInt8>) in
                guard let all = buffer.baseAddress, let costs = table.baseAddress else { return }
                var p = 1
                cursor[1] = Int(all[0].firstChild)
                while p > 0 {
                    let k = cursor[p]
                    if k < 0 {
                        p -= 1
                        continue
                    }
                    let node: Node = all[k]
                    cursor[p] = Int(node.nextSibling)
                    if node.live == 0 { continue }
                    let t: UInt32 = node.label
                    path[p - 1] = t
                    let t2: UInt32 = p > 1 ? path[p - 2] : UInt32.max
                    let row = p * width
                    let up = row - width
                    let up2 = up - width
                    let lo = p - limit > 1 ? p - limit : 1
                    let hi = p + limit < n ? p + limit : n
                    let edge = p <= limit && 2 * p < big ? 2 * p : big
                    rows[row] = edge
                    // Cells just outside the band are read by this row and the next two: keep them over the limit.
                    var c = lo - 2 > 1 ? lo - 2 : 1
                    while c < lo {
                        rows[row + c] = big
                        c += 1
                    }
                    c = hi + 1
                    let clearTo = hi + 2 < n ? hi + 2 : n
                    while c <= clearTo {
                        rows[row + c] = big
                        c += 1
                    }
                    // Only m, d, w and u are ever read from two letters.
                    let canSplit = t == 109 || t == 100 || t == 119 || t == 117
                    var best = edge
                    var j = lo
                    while j <= hi {
                        let s: UInt32 = q[j - 1]
                        var v = rows[up + j] + 2
                        let insert = rows[row + j - 1] + 2
                        if insert < v { v = insert }
                        var cost = 2
                        if t == s {
                            cost = 0
                        } else if t < 128 && s < 128 {
                            cost = Int(costs[Int(t) * 128 + Int(s)])
                        }
                        let substitute = rows[up + j - 1] + cost
                        if substitute < v { v = substitute }
                        if p > 1 {
                            if j > 1 && t != s && t == q[j - 2] && t2 == s {
                                let swap = rows[up2 + j - 2] + 2
                                if swap < v { v = swap }
                            }
                            if SimilarWords.isMerge(t2, t, s) {
                                let merge = rows[up2 + j - 1] + 1
                                if merge < v { v = merge }
                            }
                        }
                        if canSplit && j > 1 && SimilarWords.isMerge(q[j - 2], s, t) {
                            let split = rows[up + j - 2] + 1
                            if split < v { v = split }
                        }
                        if v > big { v = big }
                        rows[row + j] = v
                        if v < best { best = v }
                        j += 1
                    }
                    rowMin[p] = best
                    // Every later row is built from this row and the one before: both over means nothing below matches.
                    if best > limit && rowMin[p - 1] > limit { continue }
                    if node.isTerm && p + limit >= n && rows[row + n] <= limit {
                        let term: [UInt32] = Array(UnsafeBufferPointer(start: UnsafePointer(path), count: p))
                        found.append((term: term, cost: rows[row + n]))
                    }
                    if p < maxDepth {
                        p += 1
                        cursor[p] = Int(node.firstChild)
                    }
                }
            }
        }
        return found
    }

    private static func string(_ scalars: [UInt32]) -> String {
        String(String.UnicodeScalarView(scalars.compactMap(Unicode.Scalar.init)))
    }
}
