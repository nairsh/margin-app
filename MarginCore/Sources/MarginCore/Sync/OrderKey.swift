import Foundation

/// A fractional index: a string that sorts between its neighbours, so inserting or moving one item
/// rewrites only that item's key. Ties between equal keys are always broken by UUID.
struct OrderKey: Comparable, Hashable, Codable, Sendable {
    let raw: String

    init(_ raw: String) { self.raw = raw }
    fileprivate init(_ bytes: [UInt8]) { raw = String(decoding: bytes, as: UTF8.self) }

    static func < (a: OrderKey, b: OrderKey) -> Bool { a.raw.utf8.lexicographicallyPrecedes(b.raw.utf8) }

    /// Decoding validates, so a malformed remote key throws instead of trapping in `between`.
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        raw = try c.decode(String.self)
        guard FI.isValid(Array(raw.utf8)) else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "bad order key \(raw)") }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(raw)
    }
}

extension OrderKey {
    /// rocicorp generateKeyBetween: integer-head keys ("a0", "a1", ... "b00"), base-62 digits 0-9A-Za-z.
    /// Precondition: a < b.
    static func between(_ a: OrderKey?, _ b: OrderKey?) -> OrderKey {
        OrderKey(FI.keyBetween(a.map { Array($0.raw.utf8) }, b.map { Array($0.raw.utf8) }))
    }

    /// rocicorp generateNKeysBetween, optionally jittered: with jitter, the batch goes into a random
    /// narrow slot just after `between(a, b)`, so two devices filling the same gap don't interleave.
    static func keys(_ n: Int, after a: OrderKey?, before b: OrderKey?, jitter: inout (some RandomNumberGenerator)?) -> [OrderKey] {
        let ab = a.map { Array($0.raw.utf8) }, bb = b.map { Array($0.raw.utf8) }
        if n > 0, jitter != nil {
            let k = FI.keyBetween(ab, bb)
            if bb.map({ !$0.starts(with: k) }) ?? true {
                let d1 = Int.random(in: 0...61, using: &jitter!), d2 = Int.random(in: 1...60, using: &jitter!)
                let lo = k + [FI.digits[d1], FI.digits[d2]], hi = k + [FI.digits[d1], FI.digits[d2 + 1]]
                return FI.nKeysBetween(lo, hi, n).map(OrderKey.init)
            }
        }
        return FI.nKeysBetween(ab, bb, n).map(OrderKey.init)
    }
}

/// Fills in missing keys in an array that must end up sorted by (key, id). `items` is in final order;
/// nil = needs a key. For each run of nils, lower = the left neighbour's key and upper = the first key to
/// the right strictly greater than lower; keyed items in between (key <= lower) join the run and are
/// re-keyed too, so `between(k, k)` is never called. Returns only the ids that got a new key.
func assignKeys(_ items: [(id: UUID, key: OrderKey?)], jitter: inout (some RandomNumberGenerator)?) -> [UUID: OrderKey] {
    var out: [UUID: OrderKey] = [:]
    var lower: (key: OrderKey, id: UUID)?
    var i = 0
    while i < items.count {
        // Keyed and after its left neighbour by (key, id): keep. (Out-of-order input is re-keyed, never trusted.)
        if let k = items[i].key, lower.map({ keyedLess($0, (k, items[i].id)) }) ?? true {
            lower = (k, items[i].id)
            i += 1
            continue
        }
        var j = i
        // Nil, or keyed at or below lower: joins the run.
        while j < items.count, items[j].key.map({ k in lower.map { !($0.key < k) } ?? false }) ?? true { j += 1 }
        let keys = OrderKey.keys(j - i, after: lower?.key, before: j < items.count ? items[j].key : nil, jitter: &jitter)
        for (o, k) in zip(i..<j, keys) { out[items[o].id] = k }
        lower = (keys.last!, items[j - 1].id)
        i = j
    }
    return out
}

/// Port of rocicorp/fractional-indexing (CC0), on ASCII bytes.
private enum FI {
    static let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".utf8)
    static let index: [UInt8: Int] = Dictionary(uniqueKeysWithValues: digits.enumerated().map { ($1, $0) })
    static let zero = digits[0], smallestInteger = [UInt8(ascii: "A")] + Array(repeating: digits[0], count: 26)
    static let a = UInt8(ascii: "a"), z = UInt8(ascii: "z"), A = UInt8(ascii: "A"), Z = UInt8(ascii: "Z")

    static func isValid(_ key: [UInt8]) -> Bool {
        guard let h = key.first, let n = intLength(h), n <= key.count, key != smallestInteger,
              key.allSatisfy({ index[$0] != nil }) else { return false }
        return key.count == n || key.last != zero
    }

    static func intLength(_ head: UInt8) -> Int? {
        if head >= a && head <= z { return Int(head - a) + 2 }
        if head >= A && head <= Z { return Int(Z - head) + 2 }
        return nil
    }

    static func split(_ key: [UInt8]) -> ([UInt8], [UInt8]) {
        let n = intLength(key[0])!
        return (Array(key[..<n]), Array(key[n...]))
    }

    static func less(_ x: [UInt8], _ y: [UInt8]) -> Bool { x.lexicographicallyPrecedes(y) }

    static func midpoint(_ a: [UInt8], _ b: [UInt8]?) -> [UInt8] {
        if let b {
            var n = 0
            while n < b.count, (n < a.count ? a[n] : zero) == b[n] { n += 1 }
            if n > 0 { return Array(b[..<n]) + midpoint(n < a.count ? Array(a[n...]) : [], Array(b[n...])) }
        }
        let da = a.first.map { index[$0]! } ?? 0
        let db = b.map { index[$0[0]]! } ?? digits.count
        if db - da > 1 { return [digits[(da + db + 1) / 2]] }
        if let b, b.count > 1 { return [b[0]] }
        return [digits[da]] + midpoint(a.isEmpty ? [] : Array(a.dropFirst()), nil)
    }

    static func increment(_ x: [UInt8]) -> [UInt8]? {
        var head = x[0], digs = Array(x.dropFirst()), carry = true
        var i = digs.count - 1
        while carry && i >= 0 {
            let d = index[digs[i]]! + 1
            if d == digits.count { digs[i] = zero } else { digs[i] = digits[d]; carry = false }
            i -= 1
        }
        guard carry else { return [head] + digs }
        if head == Z { return [a, zero] }
        if head == z { return nil }
        head += 1
        if head > a { digs.append(zero) } else { digs.removeLast() }
        return [head] + digs
    }

    static func decrement(_ x: [UInt8]) -> [UInt8]? {
        var head = x[0], digs = Array(x.dropFirst()), borrow = true
        var i = digs.count - 1
        while borrow && i >= 0 {
            let d = index[digs[i]]! - 1
            if d == -1 { digs[i] = digits.last! } else { digs[i] = digits[d]; borrow = false }
            i -= 1
        }
        guard borrow else { return [head] + digs }
        if head == a { return [Z, digits.last!] }
        if head == A { return nil }
        head -= 1
        if head < Z { digs.append(digits.last!) } else { digs.removeLast() }
        return [head] + digs
    }

    static func keyBetween(_ a: [UInt8]?, _ b: [UInt8]?) -> [UInt8] {
        if let a, let b { precondition(less(a, b), "OrderKey.between needs a < b") }
        guard let a else {
            guard let b else { return [Self.a, zero] }
            let (ib, fb) = split(b)
            if ib == smallestInteger { return ib + midpoint([], fb) }
            if less(ib, b) { return ib }
            return decrement(ib)!
        }
        let (ia, fa) = split(a)
        guard let b else { return increment(ia) ?? (ia + midpoint(fa, nil)) }
        let (ib, fb) = split(b)
        if ia == ib { return ia + midpoint(fa, fb) }
        let i = increment(ia)!
        return less(i, b) ? i : ia + midpoint(fa, nil)
    }

    static func nKeysBetween(_ a: [UInt8]?, _ b: [UInt8]?, _ n: Int) -> [[UInt8]] {
        if n <= 0 { return [] }
        if n == 1 { return [keyBetween(a, b)] }
        if b == nil {
            var c = keyBetween(a, nil), out = [c]
            for _ in 1..<n { c = keyBetween(c, nil); out.append(c) }
            return out
        }
        if a == nil {
            var c = keyBetween(nil, b), out = [c]
            for _ in 1..<n { c = keyBetween(nil, c); out.append(c) }
            return out.reversed()
        }
        let mid = n / 2, c = keyBetween(a, b)
        return nKeysBetween(a, c, mid) + [c] + nKeysBetween(c, b, n - mid - 1)
    }
}
