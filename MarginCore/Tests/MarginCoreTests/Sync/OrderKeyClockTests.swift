import Foundation
import Testing
@testable import MarginCore

private var noJitter: SplitMix64? { nil }

// MARK: OrderKey

@Test func orderKeyMatchesRocicorpReferenceValues() {
    let k = { OrderKey($0) }
    #expect(OrderKey.between(nil, nil).raw == "a0")
    #expect(OrderKey.between(k("a0"), nil).raw == "a1")
    #expect(OrderKey.between(nil, k("a0")).raw == "Zz")
    #expect(OrderKey.between(k("az"), nil).raw == "b00")
    #expect(OrderKey.between(k("a0"), k("a1")).raw == "a0V")
    #expect(OrderKey.between(k("a0V"), k("a1")).raw == "a0l")
    #expect(OrderKey.between(k("Zz"), k("a0")).raw == "ZzV")
    #expect(OrderKey.between(k("a1"), k("a2")).raw == "a1V")
    var none = noJitter
    #expect(OrderKey.keys(3, after: nil, before: nil, jitter: &none).map(\.raw) == ["a0", "a1", "a2"])
    #expect(OrderKey.keys(2, after: k("a0"), before: k("a1"), jitter: &none).map(\.raw) == ["a0G", "a0V"])
}

@Test func orderKeyBetweenIsStrictlyBetweenOverRandomPairs() {
    var rng = SplitMix64(seed: 7)
    var none = noJitter
    var keys = OrderKey.keys(10, after: nil, before: nil, jitter: &none)
    for _ in 0..<2_000 {
        let i = Int.random(in: 0...keys.count, using: &rng)
        let a = i > 0 ? keys[i - 1] : nil, b = i < keys.count ? keys[i] : nil
        let k = OrderKey.between(a, b)
        #expect(a.map { $0 < k } ?? true)
        #expect(b.map { k < $0 } ?? true)
        keys.insert(k, at: i)
    }
    #expect(zip(keys, keys.dropFirst()).allSatisfy { $0 < $1 })
    for _ in 0..<500 {
        let i = Int.random(in: 0..<keys.count - 1, using: &rng), j = Int.random(in: (i + 1)..<keys.count, using: &rng)
        let n = Int.random(in: 1...20, using: &rng)
        let batch = OrderKey.keys(n, after: keys[i], before: keys[j], jitter: &none)
        #expect(batch.count == n)
        #expect(([keys[i]] + batch + [keys[j]]).adjacentPairsIncrease)
    }
}

@Test func tenThousandAppendsStayShort() {
    var k: OrderKey?
    var longest = 0
    for _ in 0..<10_000 {
        let next = OrderKey.between(k, nil)
        if let k { #expect(k < next) }
        longest = max(longest, next.raw.count)
        k = next
    }
    #expect(longest <= 5)
}

@Test func jitteredBatchesInTheSameGapDoNotInterleave() {
    let (a, b) = (OrderKey("a1"), OrderKey("a2"))
    for seed in 0..<20 as Range<UInt64> {
        var r1: SplitMix64? = SplitMix64(seed: seed * 2 + 1), r2: SplitMix64? = SplitMix64(seed: seed * 2 + 1000)
        let x = OrderKey.keys(30, after: a, before: b, jitter: &r1), y = OrderKey.keys(30, after: a, before: b, jitter: &r2)
        #expect(x.adjacentPairsIncrease && y.adjacentPairsIncrease)
        #expect(x.allSatisfy { a < $0 && $0 < b } && y.allSatisfy { a < $0 && $0 < b })
        #expect(x.last! < y.first! || y.last! < x.first!, "seed \(seed)")
    }
    // Jitter when the plain midpoint is a prefix of the upper bound falls back to plain keys.
    var r: SplitMix64? = SplitMix64(seed: 1)
    let k = OrderKey.keys(5, after: nil, before: OrderKey("a0V"), jitter: &r)
    #expect((k + [OrderKey("a0V")]).adjacentPairsIncrease)
}

@Test func assignKeysOverEqualNeighboursNeverTrapsAndSorts() {
    var rng = SplitMix64(seed: 3)
    let pool = ["a0", "a1", "a1", "a1", "a3", "a3V", "b00"].map(OrderKey.init)
    for _ in 0..<500 {
        // Keyed items sorted by (key, id), with nils sprinkled in, plus the odd out-of-order key.
        var items: [(id: UUID, key: OrderKey?)] = (0..<Int.random(in: 1...15, using: &rng)).map { _ in
            (UUID(), pool.randomElement(using: &rng)!)
        }
        items.sort { keyedLess(($0.key!, $0.id), ($1.key!, $1.id)) }
        for i in items.indices where Int.random(in: 0..<3, using: &rng) == 0 { items[i].key = nil }
        if Int.random(in: 0..<5, using: &rng) == 0, items.count > 1 { items.swapAt(0, items.count - 1) }
        var none = noJitter
        let got = assignKeys(items, jitter: &none)
        let final = items.map { (got[$0.id] ?? $0.key!, $0.id) }
        #expect(zip(final, final.dropFirst()).allSatisfy { keyedLess($0, $1) })
        #expect(items.filter { $0.key == nil }.allSatisfy { got[$0.id] != nil })
    }
}

@Test func malformedOrderKeyFailsToDecode() throws {
    for bad in ["\"\"", "\"a\"", "\"a00\"", "\"!0\"", "\"A00000000000000000000000000\""] {
        #expect(throws: (any Error).self) { try JSONDecoder().decode(OrderKey.self, from: Data(bad.utf8)) }
    }
    #expect(try JSONDecoder().decode(OrderKey.self, from: Data("\"a0V\"".utf8)).raw == "a0V")
}

extension Array where Element == OrderKey {
    var adjacentPairsIncrease: Bool { zip(self, dropFirst()).allSatisfy { $0 < $1 } }
}

// MARK: Clock

@Test func clockKeepsIncreasingWhenTheWallClockJumpsBack() {
    let time = FakeTime(10_000)
    var clock = HybridClock(replica: 9, now: time.now)
    var last = Stamp.zero
    for ms in [10_000, 10_000, 4_000, 4_000, 12_000, 1, 12_000] as [UInt64] {
        time.ms = ms
        let s = clock.tick()
        #expect(s > last)
        #expect(s.replica == 9)
        last = s
    }
}

@Test func observeThenTickBeatsTheObservedStamp() {
    var clock = HybridClock(replica: 1, now: { 5 })
    let future = Stamp(millis: 9_000_000, counter: 7, replica: .max)
    clock.observe(future)
    let s = clock.tick()
    #expect(s > future)
    #expect(s.millis == future.millis && s.counter == 8)
    // A migration stamp (replica 0) with the same time is beaten too.
    clock.observe(Stamp(millis: 9_000_000, counter: 100, replica: 0))
    #expect(clock.tick() > Stamp(millis: 9_000_000, counter: 100, replica: 0))
}

@Test func clockCounterOverflowCarriesIntoMillis() {
    var clock = HybridClock(last: Stamp(millis: 50, counter: .max, replica: 2), replica: 2, now: { 50 })
    let s = clock.tick()
    #expect(s.millis == 51 && s.counter == 0)
    #expect(s > Stamp(millis: 50, counter: .max, replica: .max))
}

@Test func stampHexSortsLikeStamps() throws {
    var rng = SplitMix64(seed: 11)
    let stamps = (0..<500).map { _ in
        Stamp(millis: UInt64.random(in: 0...Stamp.maxMillis, using: &rng) >> UInt64.random(in: 0...47, using: &rng),
              counter: UInt16.random(in: 0...3, using: &rng), replica: UInt64.random(in: 0...UInt64.max, using: &rng) >> UInt64.random(in: 0...63, using: &rng))
    }
    #expect(stamps.sorted().map(\.description) == stamps.map(\.description).sorted())
    for s in stamps {
        let data = try JSONEncoder().encode(s)
        #expect(String(data: data, encoding: .utf8)!.count == 34)
        #expect(try JSONDecoder().decode(Stamp.self, from: data) == s)
    }
    #expect(Stamp(millis: 1 << 50, counter: 0, replica: 0).millis == 0)   // only 48 bits kept
    #expect(throws: (any Error).self) { try JSONDecoder().decode(Stamp.self, from: Data("\"00\"".utf8)) }
}

/// Review fix: a stamp near the 48-bit limit must not make tick() wrap to 0.
@Test func stampsPastYear9999FailToDecodeAndTickNeverWraps() throws {
    #expect(throws: (any Error).self) { try JSONDecoder().decode(Stamp.self, from: Data("\"ffffffffffffffff0000000000000001\"".utf8)) }
    let top = Stamp(millis: Stamp.maxMillis, counter: .max, replica: 1)
    #expect(try JSONDecoder().decode(Stamp.self, from: JSONEncoder().encode(top)) == top)
    var clock = HybridClock(replica: 2, now: { .max })
    let first = clock.tick()   // a wall clock past the ceiling still gives a decodable stamp
    #expect(try JSONDecoder().decode(Stamp.self, from: JSONEncoder().encode(first)) == first)
    clock.observe(top)
    #expect(clock.tick() > top)
    // Absurd dates still give decodable migration stamps.
    let s = Stamp(millis: millis(.distantFuture), counter: 0, replica: 0)
    #expect(try JSONDecoder().decode(Stamp.self, from: JSONEncoder().encode(s)) == s)
}
