import CoreGraphics
import Foundation

enum BinaryError: Error, Equatable {
    case truncated
    case unsupportedVersion(UInt8)
    case badValue
}

/// Writes the app's binary files (pages, page deltas, the library index): little-endian numbers, UTF-8 text, and a u32
/// count in front of every list and string.
struct BinaryWriter {
    private(set) var data = Data()

    init(capacity: Int) { data.reserveCapacity(capacity) }

    mutating func writeHeader(magic: String, version: UInt8) {
        data.append(contentsOf: magic.utf8)
        writeU8(version)
    }

    @inline(__always) private mutating func writeBytes<T>(of value: T) {
        withUnsafeBytes(of: value) { data.append(contentsOf: $0) }
    }

    @inline(__always) mutating func writeU8(_ v: UInt8) { data.append(v) }
    @inline(__always) mutating func writeU16(_ v: UInt16) { writeBytes(of: v.littleEndian) }
    @inline(__always) mutating func writeU32(_ v: UInt32) { writeBytes(of: v.littleEndian) }
    @inline(__always) mutating func writeU64(_ v: UInt64) { writeBytes(of: v.littleEndian) }
    @inline(__always) mutating func writeBool(_ v: Bool) { writeU8(v ? 1 : 0) }
    @inline(__always) mutating func writeDouble(_ v: Double) { writeU64(v.bitPattern) }
    @inline(__always) mutating func writeDate(_ d: Date) { writeDouble(d.timeIntervalSinceReferenceDate) }
    @inline(__always) mutating func writeUUID(_ id: UUID) { writeBytes(of: id.uuid) }

    mutating func writeColor(_ c: ColorRGBA) {
        writeU8(c.r)
        writeU8(c.g)
        writeU8(c.b)
        writeU8(c.a)
    }

    mutating func writeRect(_ r: CGRect) {
        writeDouble(r.origin.x)
        writeDouble(r.origin.y)
        writeDouble(r.size.width)
        writeDouble(r.size.height)
    }

    mutating func writeStamp(_ s: Stamp) {
        writeU64(s.millis)
        writeU16(s.counter)
        writeU64(s.replica)
    }

    mutating func writeString(_ s: String) {
        writeU32(UInt32(s.utf8.count))
        data.append(contentsOf: s.utf8)
    }

    /// The value's place in `table`. The tables are part of the file format: only ever add at the end.
    mutating func writeCase<T: Equatable>(_ value: T, of table: [T]) {
        writeU8(UInt8(table.firstIndex(of: value)!))
    }

    mutating func writeOptional<T>(_ value: T?, _ write: (inout Self, T) -> Void) {
        writeBool(value != nil)
        if let value { write(&self, value) }
    }

    mutating func writeList<C: Collection>(_ items: C, _ write: (inout Self, C.Element) -> Void) {
        writeU32(UInt32(items.count))
        for item in items { write(&self, item) }
    }

    /// Without a count: `StrokePoint`'s memory is the file format (see `StrokePointCodec`).
    mutating func writePoints(_ points: [StrokePoint]) {
        points.withUnsafeBytes { data.append(contentsOf: $0) }
    }
}

/// Reads what `BinaryWriter` writes. Never reads past the end and never reserves room for more than the bytes that are
/// left could hold, so a damaged file throws instead of crashing.
struct BinaryReader {
    let raw: UnsafeRawBufferPointer
    private(set) var offset = 0

    init(raw: UnsafeRawBufferPointer) { self.raw = raw }

    var remaining: Int { raw.count - offset }

    /// Checks the magic and returns the version.
    mutating func readHeader(magic: String) throws -> UInt8 {
        for byte in magic.utf8 {
            guard try readU8() == byte else { throw BinaryError.badValue }
        }
        return try readU8()
    }

    mutating func readHeader(magic: String, version: UInt8) throws {
        let found = try readHeader(magic: magic)
        guard found == version else { throw BinaryError.unsupportedVersion(found) }
    }

    func requireEnd() throws {
        guard remaining == 0 else { throw BinaryError.badValue }
    }

    /// Moves past `count` bytes and returns where they start.
    @inline(__always) private mutating func take(_ count: Int) throws -> Int {
        guard count <= remaining else { throw BinaryError.truncated }
        defer { offset += count }
        return offset
    }

    @inline(__always) mutating func readU8() throws -> UInt8 { raw[try take(1)] }
    @inline(__always) mutating func readU16() throws -> UInt16 {
        UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: try take(2), as: UInt16.self))
    }
    @inline(__always) mutating func readU32() throws -> UInt32 {
        UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: try take(4), as: UInt32.self))
    }
    @inline(__always) mutating func readU64() throws -> UInt64 {
        UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: try take(8), as: UInt64.self))
    }
    @inline(__always) mutating func readBool() throws -> Bool {
        let v = try readU8()
        guard v <= 1 else { throw BinaryError.badValue }
        return v == 1
    }
    @inline(__always) mutating func readDouble() throws -> Double { Double(bitPattern: try readU64()) }
    @inline(__always) mutating func readDate() throws -> Date { Date(timeIntervalSinceReferenceDate: try readDouble()) }
    @inline(__always) mutating func readUUID() throws -> UUID {
        UUID(uuid: raw.loadUnaligned(fromByteOffset: try take(16), as: uuid_t.self))
    }

    mutating func readColor() throws -> ColorRGBA {
        ColorRGBA(r: try readU8(), g: try readU8(), b: try readU8(), a: try readU8())
    }

    mutating func readRect() throws -> CGRect {
        CGRect(x: try readDouble(), y: try readDouble(), width: try readDouble(), height: try readDouble())
    }

    mutating func readStamp() throws -> Stamp {
        Stamp(millis: try readU64(), counter: try readU16(), replica: try readU64())
    }

    mutating func readString() throws -> String {
        let count = Int(try readU32())
        let start = try take(count)
        return String(decoding: raw[start..<start + count], as: UTF8.self)
    }

    mutating func readCase<T>(of table: [T]) throws -> T {
        let index = Int(try readU8())
        guard table.indices.contains(index) else { throw BinaryError.badValue }
        return table[index]
    }

    mutating func readOptional<T>(_ read: (inout Self) throws -> T) throws -> T? {
        try readBool() ? try read(&self) : nil
    }

    /// `itemBytes`: the fewest bytes one item can take. A count the rest of the file has no room for is refused.
    mutating func readList<T>(itemBytes: Int, _ read: (inout Self) throws -> T) throws -> [T] {
        let count = Int(try readU32())
        guard count <= remaining / itemBytes else { throw BinaryError.badValue }
        var items: [T] = []
        items.reserveCapacity(min(count, 65_536))   // an item is larger in memory than in the file
        for _ in 0..<count { items.append(try read(&self)) }
        return items
    }

    mutating func readPoints(count: Int) throws -> [StrokePoint] {
        guard count <= remaining / StrokePointCodec.bytesPerPoint else { throw BinaryError.truncated }
        guard count > 0 else { return [] }
        let byteCount = count * StrokePointCodec.bytesPerPoint
        let start = try take(byteCount)
        return [StrokePoint](unsafeUninitializedCapacity: count) { buffer, initialized in
            memcpy(buffer.baseAddress!, raw.baseAddress! + start, byteCount)
            initialized = count
        }
    }
}
