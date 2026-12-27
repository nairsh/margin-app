import CShims
import Foundation

/// CryptoKit's SHA256, computed by OpenSSL.
public struct SHA256: Sendable {
    public typealias Digest = SHA256Digest
    private var state = margin_sha256()
    public init() { margin_sha256_init(&state) }
    public mutating func update(bufferPointer b: UnsafeRawBufferPointer) { margin_sha256_update(&state, b.baseAddress, b.count) }
    public mutating func update<D: DataProtocol>(data: D) {
        for region in data.regions { region.withUnsafeBytes { update(bufferPointer: $0) } }
    }
    /// Doesn't consume the hasher: more data can be added afterwards, as in CryptoKit.
    public func finalize() -> SHA256Digest {
        var copy = state, bytes = [UInt8](repeating: 0, count: 32)
        margin_sha256_final(&copy, &bytes)
        return SHA256Digest(bytes: bytes)
    }
    public static func hash<D: DataProtocol>(data: D) -> SHA256Digest {
        var h = SHA256()
        h.update(data: data)
        return h.finalize()
    }
}

public struct SHA256Digest: Hashable, Sequence, Sendable, CustomStringConvertible {
    public static var byteCount: Int { 32 }
    let bytes: [UInt8]
    public func makeIterator() -> Array<UInt8>.Iterator { bytes.makeIterator() }
    public func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R { try bytes.withUnsafeBytes(body) }
    public var description: String { "SHA256 digest: " + bytes.map { String(format: "%02x", $0) }.joined() }
}
