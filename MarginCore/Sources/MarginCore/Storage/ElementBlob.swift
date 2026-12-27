import CryptoKit
import Foundation

/// A content address: the first 16 bytes of SHA-256 of a blob, as two big-endian halves.
/// Two element values are "the same" iff their refs are equal (never `==`: NaN points, -0 vs +0).
struct Ref: Hashable, Sendable {
    var hi: UInt64
    var lo: UInt64

    init(hi: UInt64, lo: UInt64) { self.hi = hi; self.lo = lo }

    /// From 16 bytes (or more: the rest is ignored).
    init(_ bytes: some Sequence<UInt8>) {
        var hi: UInt64 = 0, lo: UInt64 = 0, i = 0
        for b in bytes {
            if i < 8 { hi = hi << 8 | UInt64(b) } else if i < 16 { lo = lo << 8 | UInt64(b) } else { break }
            i += 1
        }
        self.hi = hi; self.lo = lo
    }

    init(of data: Data) { self.init(SHA256.hash(data: data)) }

    var bytes: [UInt8] { (0..<16).map { i in UInt8(truncatingIfNeeded: (i < 8 ? hi >> (56 - 8 * i) : lo >> (120 - 8 * i))) } }
}

/// One element value as page history stores it (docs/history.md): a version byte, then the bytes a page file has for the
/// element. Only this version is read.
enum ElementBlob {
    static let version: UInt8 = 6

    static func encode(_ e: CanvasElement) -> Data {
        var w = BinaryWriter(capacity: 1 + PageCodec.size([e]))
        w.writeU8(version)
        w.writeElement(e)
        return w.data
    }

    static func decode(_ data: Data) throws -> CanvasElement {
        try data.withUnsafeBytes { raw in
            var r = BinaryReader(raw: raw)
            let found = try r.readU8()
            guard found == version else { throw BinaryError.unsupportedVersion(found) }
            let element = try r.readElement()
            try r.requireEnd()
            return element
        }
    }

    static func ref(_ e: CanvasElement) -> Ref { Ref(of: encode(e)) }

    /// True when `b` provably has the same blob as `a` without hashing: same id and bit-identical
    /// fields, with strokes sharing one points buffer (copy-on-write keeps it shared until a real change).
    static func sameBits(_ a: CanvasElement, _ b: CanvasElement) -> Bool {
        func bits(_ r: CGRect) -> [UInt64] { [r.origin.x, r.origin.y, r.size.width, r.size.height].map { Double($0).bitPattern } }
        switch (a, b) {
        case let (.stroke(s), .stroke(t)):
            return s.id == t.id && s.tool == t.tool && s.penStyle == t.penStyle && s.lineStyle == t.lineStyle && s.color == t.color
                && s.width.bitPattern == t.width.bitPattern && s.points.count == t.points.count
                && s.startedAt?.timeIntervalSinceReferenceDate.bitPattern == t.startedAt?.timeIntervalSinceReferenceDate.bitPattern
                && s.points.withUnsafeBufferPointer { p in t.points.withUnsafeBufferPointer { p.baseAddress == $0.baseAddress } }
        case let (.text(s), .text(t)):
            return s.id == t.id && bits(s.frame) == bits(t.frame) && s.fontSize.bitPattern == t.fontSize.bitPattern
                && s.color == t.color && s.fillColor == t.fillColor && s.runs == t.runs && s.text.utf8.elementsEqual(t.text.utf8)
        case let (.image(s), .image(t)):
            return s.id == t.id && bits(s.frame) == bits(t.frame) && s.assetID.utf8.elementsEqual(t.assetID.utf8)
        default:
            return false
        }
    }

    /// The same-value rule: equal refs. Cheap when the values share storage.
    static func same(_ a: CanvasElement, _ b: CanvasElement) -> Bool { sameBits(a, b) || ref(a) == ref(b) }
}

/// Writer-side hash memo for one page: the last value seen per id and its ref. Holding the value keeps
/// its points buffer alive, so a matching buffer address really is the same storage.
struct HashMemo {
    private var memo: [UUID: (value: CanvasElement, ref: Ref)] = [:]

    mutating func ref(_ e: CanvasElement) -> Ref {
        if let m = memo[e.id], ElementBlob.sameBits(m.value, e) { return m.ref }
        let r = ElementBlob.ref(e)
        memo[e.id] = (e, r)
        return r
    }
}
