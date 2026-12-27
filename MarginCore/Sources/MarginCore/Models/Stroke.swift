import CoreGraphics
import Foundation

/// One raw sample from the pen. Stores what the hardware measured, not how it looks,
/// so brushes can be retuned later without rewriting old notes.
/// Fields mirror `PKStrokePoint`, so converting to/from PencilKit is lossless.
public struct StrokePoint: Hashable, Sendable {
    /// Page coordinates in points, origin top-left.
    public var x: Float
    public var y: Float
    /// 0...1 normalised force. 1 for input without pressure (mouse, finger).
    public var pressure: Float
    /// Radians. π/2 = pen perpendicular to the screen.
    public var altitude: Float
    /// Radians, direction the pen is pointing.
    public var azimuth: Float
    /// Seconds since the stroke started.
    public var timeOffset: Float

    public init(x: Float, y: Float, pressure: Float = 1, altitude: Float = .pi / 2, azimuth: Float = 0, timeOffset: Float = 0) {
        self.x = x; self.y = y
        self.pressure = pressure
        self.altitude = altitude
        self.azimuth = azimuth
        self.timeOffset = timeOffset
    }
}

public enum InkTool: String, Codable, CaseIterable, Sendable { case pen, pencil, highlighter }
public enum PenStyle: String, Codable, CaseIterable, Sendable { case fountain, ball, brush }
/// How the line of a stroke is broken up (THE-133). Only its look: erasing, selecting and search see the whole line.
public enum LineStyle: String, Codable, CaseIterable, Sendable { case solid, dashed, dotted }

public struct Stroke: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var tool: InkTool
    public var color: ColorRGBA
    public var penStyle: PenStyle
    public var lineStyle: LineStyle
    /// Maximum rendered width in points. Renderers scale down from this with pressure.
    public var width: Float { didSet { bounds = Self.bounds(of: points, width: width) } }
    public var points: [StrokePoint] { didSet { bounds = Self.bounds(of: points, width: width) } }
    /// Area the stroke can paint, padded by half the width. Derived, never stored.
    public private(set) var bounds: CGRect
    /// Wall-clock time of the first sample (`timeOffset` 0). Lets audio replay find the stroke (docs/study-ai.md).
    /// nil for strokes from before M7 and for imported ink without it. Syncs with the geometry group.
    public var startedAt: Date?

    /// T2a "Erase highlighter only" hits just these.
    var isHighlighter: Bool { tool == .highlighter }

    public init(id: UUID = UUID(), tool: InkTool, color: ColorRGBA, width: Float, points: [StrokePoint], penStyle: PenStyle = .fountain,
                lineStyle: LineStyle = .solid, startedAt: Date? = nil) {
        self.id = id
        self.tool = tool
        self.color = color
        self.penStyle = penStyle
        self.lineStyle = lineStyle
        self.width = width
        self.points = points
        self.bounds = Self.bounds(of: points, width: width)
        self.startedAt = startedAt
    }

    /// Skips non-finite points so one bad sample can't poison culling, hit tests or equality.
    static func bounds(of points: some Sequence<StrokePoint>, width: Float) -> CGRect {
        var minX = Float.infinity, maxX = -Float.infinity
        var minY = Float.infinity, maxY = -Float.infinity
        var any = false
        for p in points where p.x.isFinite && p.y.isFinite {
            any = true
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y }
            if p.y > maxY { maxY = p.y }
        }
        guard any else { return .null }
        let pad = width.isFinite ? CGFloat(max(width, 0)) / 2 : 0
        return CGRect(x: CGFloat(minX) - pad, y: CGFloat(minY) - pad,
                      width: CGFloat(maxX - minX) + 2 * pad, height: CGFloat(maxY - minY) + 2 * pad)
    }
}

extension Stroke: Codable {
    private enum CodingKeys: String, CodingKey { case id, tool, color, width, points, penStyle, lineStyle, startedAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(UUID.self, forKey: .id),
            tool: try c.decode(InkTool.self, forKey: .tool),
            color: try c.decode(ColorRGBA.self, forKey: .color),
            width: try c.decode(Float.self, forKey: .width),
            points: try StrokePointCodec.decode(c.decode(Data.self, forKey: .points)),
            penStyle: try c.decode(PenStyle.self, forKey: .penStyle),
            lineStyle: try c.decodeIfPresent(LineStyle.self, forKey: .lineStyle) ?? .solid,
            startedAt: try c.decodeIfPresent(Date.self, forKey: .startedAt)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(tool, forKey: .tool)
        try c.encode(penStyle, forKey: .penStyle)
        if lineStyle != .solid { try c.encode(lineStyle, forKey: .lineStyle) }
        try c.encode(color, forKey: .color)
        try c.encode(width, forKey: .width)
        try c.encode(StrokePointCodec.encode(points), forKey: .points)
        try c.encodeIfPresent(startedAt, forKey: .startedAt)
    }
}

/// Packed point format: 1 version byte, then 6 little-endian Float32 per point
/// (x, y, pressure, altitude, azimuth, timeOffset) = 24 bytes/point vs ~100 as JSON.
/// `StrokePoint` is laid out just like that in memory, so points are copied and hashed as one block. The first model test
/// for this checks the bytes.
enum StrokePointCodec {
    static let version: UInt8 = 1
    static let bytesPerPoint = MemoryLayout<StrokePoint>.stride

    enum DecodingError: Error, Equatable {
        case empty
        case unsupportedVersion(UInt8)
        case truncated
    }

    static func encode(_ points: [StrokePoint]) -> Data {
        var w = BinaryWriter(capacity: 1 + points.count * bytesPerPoint)
        w.writeU8(version)
        w.writePoints(points)
        return w.data
    }

    static func decode(_ data: Data) throws -> [StrokePoint] {
        guard let v = data.first else { throw DecodingError.empty }
        guard v == version else { throw DecodingError.unsupportedVersion(v) }
        guard (data.count - 1) % bytesPerPoint == 0 else { throw DecodingError.truncated }
        return try data.dropFirst().withUnsafeBytes { raw in
            var r = BinaryReader(raw: raw)
            return try r.readPoints(count: raw.count / bytesPerPoint)
        }
    }
}
