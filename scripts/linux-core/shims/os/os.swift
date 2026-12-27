/// Logging: messages go to stderr when MARGIN_LINUX_LOG is set.
import Foundation

public struct OSLogPrivacy: Sendable { public static let `public` = OSLogPrivacy(), `private` = OSLogPrivacy(), auto = OSLogPrivacy() }
public struct OSLogMessage: ExpressibleByStringInterpolation {
    public struct StringInterpolation: StringInterpolationProtocol {
        var text = ""
        public init(literalCapacity: Int, interpolationCount: Int) {}
        public mutating func appendLiteral(_ s: String) { text += s }
        public mutating func appendInterpolation<T>(_ v: @autoclosure () -> T, privacy: OSLogPrivacy = .auto) { text += "\(v())" }
    }
    let text: String
    public init(stringLiteral s: String) { text = s }
    public init(stringInterpolation i: StringInterpolation) { text = i.text }
}
public struct Logger: Sendable {
    private static let on = ProcessInfo.processInfo.environment["MARGIN_LINUX_LOG"] != nil
    let prefix: String
    public init(subsystem: String, category: String) { prefix = "\(subsystem).\(category)" }
    private func log(_ level: String, _ m: OSLogMessage) {
        if Self.on { FileHandle.standardError.write(Data("[\(prefix)] \(level): \(m.text)\n".utf8)) }
    }
    public func debug(_ m: OSLogMessage) { log("debug", m) }
    public func info(_ m: OSLogMessage) { log("info", m) }
    public func notice(_ m: OSLogMessage) { log("notice", m) }
    public func warning(_ m: OSLogMessage) { log("warning", m) }
    public func error(_ m: OSLogMessage) { log("error", m) }
    public func fault(_ m: OSLogMessage) { log("fault", m) }
}

// Signposts: never enabled, as when nobody records.
public enum OSLog { public struct Category: Sendable { public static let dynamicTracing = Category() } }
public typealias SignpostMetadata = OSLogMessage
public struct OSSignpostID: Sendable {}
public final class OSSignpostIntervalState: Sendable {}
public struct OSSignposter: Sendable {
    public init(subsystem: String, category: OSLog.Category) {}
    public var isEnabled: Bool { false }
    public func makeSignpostID() -> OSSignpostID { OSSignpostID() }
    public func beginInterval(_ name: StaticString, id: OSSignpostID) -> OSSignpostIntervalState { OSSignpostIntervalState() }
    public func endInterval(_ name: StaticString, _ state: OSSignpostIntervalState) {}
    public func endInterval(_ name: StaticString, _ state: OSSignpostIntervalState, _ message: SignpostMetadata) {}
}
