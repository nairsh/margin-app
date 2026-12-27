/// sRGB colour, 8 bits per channel. UI-framework free so `MarginCore` stays testable.
public struct ColorRGBA: Codable, Hashable, Sendable {
    public var r, g, b, a: UInt8

    public init(r: UInt8, g: UInt8, b: UInt8, a: UInt8 = 255) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    public static let black = ColorRGBA(r: 0, g: 0, b: 0)
    public static let white = ColorRGBA(r: 255, g: 255, b: 255)
    public static let ruleBlue = ColorRGBA(r: 168, g: 196, b: 230)
    public static let highlighterYellow = ColorRGBA(r: 255, g: 230, b: 0, a: 110)
}
