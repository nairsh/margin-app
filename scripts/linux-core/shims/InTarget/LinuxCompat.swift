// Compiled into MarginCore on Linux only: things Apple's Foundation has and Linux's lacks.
import CoreGraphics
import CShims
import Foundation
import Glibc

func autoreleasepool<R>(invoking body: () throws -> R) rethrows -> R { try body() }

// MARK: `x as NSData` and friends. Without Objective-C there is no `as` bridging; prepare.sh rewrites it to these.

extension Data {
    func linuxAsNSData() -> NSData { _bridgeToObjectiveC() }
    func linuxAsCFData() -> CFData { self }
    func linuxAsData() -> Data { self }
}
extension NSData {
    func linuxAsNSData() -> NSData { self }
    func linuxAsCFData() -> CFData { Data(referencing: self) }
    func linuxAsData() -> Data { Data(referencing: self) }
}
extension String {
    func linuxAsNSString() -> NSString { _bridgeToObjectiveC() }
    func linuxAsCFString() -> CFString { self }
}
extension URL {
    func linuxAsNSURL() -> NSURL { _bridgeToObjectiveC() }
    func linuxAsCFURL() -> CFURL { self }
}
extension Array { func linuxAsNSArray() -> NSArray { _bridgeToObjectiveC() } }
extension Dictionary {
    func linuxAsNSDictionary() -> NSDictionary { _bridgeToObjectiveC() }
    func linuxAsCFDictionary() -> CFDictionary { _bridgeToObjectiveC() }
}
extension NSDictionary {
    func linuxAsNSDictionary() -> NSDictionary { self }
    func linuxAsCFDictionary() -> CFDictionary { self }
}

// MARK: NSData compression, with the real algorithms (zlib's raw DEFLATE, Apple's open-source LZFSE)

extension NSData {
    enum CompressionAlgorithm: Int { case lzfse, lz4, lzma, zlib }

    func compressed(using a: CompressionAlgorithm) throws -> NSData { try code(a, margin_lzfse_encode, margin_deflate, .init(rawValue: 5376)) }
    func decompressed(using a: CompressionAlgorithm) throws -> NSData { try code(a, margin_lzfse_decode, margin_inflate, .init(rawValue: 5377)) }

    private typealias Coder = @Sendable (UnsafePointer<UInt8>?, Int, UnsafeMutablePointer<Int>?) -> UnsafeMutablePointer<UInt8>?
    private func code(_ a: CompressionAlgorithm, _ lzfse: @escaping Coder, _ zlib: @escaping Coder, _ failure: CocoaError.Code) throws -> NSData {
        let coder: Coder = switch a {
        case .lzfse: lzfse
        case .zlib: zlib
        case .lz4, .lzma: appleOnly("NSData.compressed(lz4/lzma)")
        }
        var n = 0
        guard let out = coder(bytes.assumingMemoryBound(to: UInt8.self), length, &n) else { throw CocoaError(failure) }
        return NSData(bytesNoCopy: out, length: n, freeWhenDone: true)
    }
}

// MARK: Darwin threads and file-system names

enum Darwin { static func stat() -> Glibc.stat { Glibc.stat() } }
func pthread_main_np() -> Int32 { Thread.isMainThread ? 1 : 0 }
extension Glibc.stat { var st_mtimespec: timespec { st_mtim } }
extension dirent {
    var d_namlen: Int { withUnsafeBytes(of: d_name) { $0.firstIndex(of: 0) ?? $0.count } }
}
extension URL {
    static var documentsDirectory: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
}

// MARK: Text

/// Same option set as Apple's; swift-foundation leaves the attribute out on Linux.
struct InlinePresentationIntent: OptionSet, Hashable, Codable, Sendable {
    let rawValue: UInt
    static let emphasized = InlinePresentationIntent(rawValue: 1 << 0)
    static let stronglyEmphasized = InlinePresentationIntent(rawValue: 1 << 1)
}
struct LinuxAttributes: AttributeScope {
    enum Intent: AttributedStringKey { typealias Value = InlinePresentationIntent; static let name = "NSInlinePresentationIntent" }
    let inlinePresentationIntent: Intent
}
extension AttributeDynamicLookup {
    subscript<T: AttributedStringKey>(dynamicMember keyPath: KeyPath<LinuxAttributes, T>) -> T { self[T.self] }
}

/// Linux has no word breaker behind `enumerateSubstrings(.byWords)`. Only the Vision path uses it.
enum LinuxWordEnumeration { case byWords }
extension String {
    func enumerateSubstrings(in range: some RangeExpression<String.Index>, options: LinuxWordEnumeration,
                             _ body: (String?, Range<String.Index>, Range<String.Index>, inout Bool) -> Void) {
        appleOnly("enumerateSubstrings(.byWords)")
    }
}
