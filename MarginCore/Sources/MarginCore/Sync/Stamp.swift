import Foundation

/// A hybrid logical clock reading. Every synced register carries one; the higher stamp wins.
/// Stored as one fixed-width 32-char lowercase hex string (12 millis + 4 counter + 16 replica),
/// so string order equals stamp order.
struct Stamp: Comparable, Hashable, Codable, Sendable, CustomStringConvertible {
    /// Milliseconds since 1970. Only the low 48 bits are kept.
    var millis: UInt64
    var counter: UInt16
    /// Random and nonzero per app launch. 0 = synthesized by migration.
    var replica: UInt64

    static let zero = Stamp(millis: 0, counter: 0, replica: 0)
    static let millisMask: UInt64 = (1 << 48) - 1
    /// End of year 9999. Fixed (not "now + n"), so every device accepts the same records. Far enough below
    /// `millisMask` that `tick()` can never wrap.
    static let maxMillis: UInt64 = 253_402_300_799_999

    init(millis: UInt64, counter: UInt16, replica: UInt64) {
        self.millis = millis & Self.millisMask
        self.counter = counter
        self.replica = replica
    }

    static func < (a: Stamp, b: Stamp) -> Bool {
        (a.millis, a.counter, a.replica) < (b.millis, b.counter, b.replica)
    }

    var description: String {
        let m = String(millis, radix: 16), c = String(counter, radix: 16), r = String(replica, radix: 16)
        return String(repeating: "0", count: 12 - m.count) + m + String(repeating: "0", count: 4 - c.count) + c
            + String(repeating: "0", count: 16 - r.count) + r
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let s = try c.decode(String.self)
        guard s.utf8.count == 32, let m = UInt64(s.prefix(12), radix: 16), let n = UInt16(s.dropFirst(12).prefix(4), radix: 16),
              let r = UInt64(s.suffix(16), radix: 16), s == s.lowercased(), m <= Self.maxMillis
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "bad stamp \(s)") }
        self.init(millis: m, counter: n, replica: r)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}

/// Hybrid logical clock: wall-clock milliseconds plus a counter, so stamps keep increasing
/// even when the wall clock jumps backwards.
struct HybridClock: Sendable {
    private(set) var last: Stamp
    let replica: UInt64
    let now: @Sendable () -> UInt64

    init(last: Stamp = .zero, replica: UInt64, now: @escaping @Sendable () -> UInt64) {
        self.last = last
        self.replica = replica
        self.now = now
    }

    /// Strictly greater than every stamp ticked or observed before.
    mutating func tick() -> Stamp {
        // Observed stamps decode at most maxMillis, so m + 1 below stays under the mask.
        // ponytail: a stamp at exactly (maxMillis, 0xffff) makes the next tick undecodable elsewhere (fails loudly).
        var m = max(last.millis, min(now(), Stamp.maxMillis))
        var c: UInt16 = 0
        if m == last.millis {
            if last.counter == .max { m += 1 } else { c = last.counter + 1 }
        }
        last = Stamp(millis: m, counter: c, replica: replica)
        return last
    }

    mutating func observe(_ s: Stamp) {
        if (s.millis, s.counter) > (last.millis, last.counter) {
            last = Stamp(millis: s.millis, counter: s.counter, replica: last.replica)
        }
    }
}
