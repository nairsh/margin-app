import Foundation

// CoreFoundation names. On Linux there is no toll-free bridging, so they are the Swift types themselves;
// `prepare.sh` rewrites `x as CFData` to `x.linuxAsCFData()` (see README.md).
public typealias CFString = String
public typealias CFURL = URL
public typealias CFData = Data
public typealias CFMutableData = NSMutableData
public typealias CFDictionary = NSDictionary
public typealias CFArray = [Any]
public typealias CFIndex = Int
public struct CFRange: Hashable, Sendable {
    public var location: CFIndex, length: CFIndex
    public init() { location = 0; length = 0 }
    public init(location: CFIndex, length: CFIndex) { self.location = location; self.length = length }
}
