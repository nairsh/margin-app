import CoreGraphics
import Foundation

/// Default ink palette, close to what Goodnotes users expect.
extension ColorRGBA {
    public static let inkBlue = ColorRGBA(r: 20, g: 90, b: 200)
    public static let inkRed = ColorRGBA(r: 215, g: 40, b: 40)
    public static let inkGreen = ColorRGBA(r: 30, g: 140, b: 70)
    static let inkGray = ColorRGBA(r: 120, g: 120, b: 120)
    public static let highlighterGreen = ColorRGBA(r: 120, g: 230, b: 110, a: 110)
    public static let highlighterPink = ColorRGBA(r: 255, g: 120, b: 190, a: 110)
    public static let highlighterBlue = ColorRGBA(r: 100, g: 190, b: 255, a: 110)
    /// Vertical margin rule on lined paper.
    static let marginRed = ColorRGBA(r: 235, g: 150, b: 150)
    /// The V3.5 app accent (`accent/blue`, #2563EB) for canvas overlays such as the lasso path.
    public static let marginAccent = ColorRGBA(r: 0x25, g: 0x63, b: 0xEB)

    public static let penPalette: [ColorRGBA] = [.black, .inkBlue, .inkRed, .inkGreen, .inkGray]
    /// V3.5 T2b: the six highlighter colours of the pop-up (Figma values, Margin's highlighter alpha).
    public static let highlighterPalette: [ColorRGBA] = [
        ColorRGBA(r: 0xF5, g: 0xC5, b: 0x42, a: 110),   // yellow
        ColorRGBA(r: 0x7E, g: 0xE0, b: 0x8F, a: 110),   // green
        ColorRGBA(r: 0xFF, g: 0x8F, b: 0xB0, a: 110),   // pink
        ColorRGBA(r: 0x8C, g: 0xC4, b: 0xFF, a: 110),   // blue
        ColorRGBA(r: 0xC4, g: 0xA5, b: 0xFF, a: 110),   // purple
        ColorRGBA(r: 0xFF, g: 0xB0, b: 0x70, a: 110),   // orange
    ]
    /// V3.5 N2 colour grid (Figma order, two rows of seven + custom). The legacy `penPalette` stays for the
    /// pre-V3.5 panels; new UI uses this one.
    public static let inkPalette: [ColorRGBA] = [
        ColorRGBA(r: 0x1A, g: 0x1A, b: 0x1A),   // black
        ColorRGBA(r: 0x6B, g: 0x6B, b: 0x6B),   // grey
        ColorRGBA(r: 0x2F, g: 0x6F, b: 0xEB),   // blue
        ColorRGBA(r: 0x5A, g: 0xC8, b: 0xFA),   // light blue
        ColorRGBA(r: 0x2D, g: 0xA4, b: 0x4E),   // green
        ColorRGBA(r: 0xA3, g: 0xD9, b: 0x77),   // light green
        ColorRGBA(r: 0xE5, g: 0x48, b: 0x4D),   // red
        ColorRGBA(r: 0xFF, g: 0x8F, b: 0xA3),   // pink
        ColorRGBA(r: 0xE8, g: 0x83, b: 0x3A),   // orange
        ColorRGBA(r: 0xF5, g: 0xC5, b: 0x42),   // yellow
        ColorRGBA(r: 0x8E, g: 0x5C, b: 0xF7),   // purple
        ColorRGBA(r: 0xC6, g: 0xA6, b: 0xF2),   // light purple
        ColorRGBA(r: 0x8B, g: 0x5A, b: 0x2B),   // brown
        .white,
    ]

    /// sRGB. Computed, not cached: CGColor isn't Sendable.
    public var cgColor: CGColor {
        CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: CGFloat(a) / 255)
    }
}

extension ColorRGBA {
    /// The cover colours a new notebook or folder offers.
    public static let covers: [ColorRGBA] = [.inkBlue, .init(r: 222, g: 164, b: 180), .init(r: 172, g: 190, b: 158), .init(r: 184, g: 166, b: 210), .init(r: 207, g: 174, b: 138)]
    public var name: String { Self.names[self] ?? "Custom color" }

    /// The names of every palette. A colour in several has its name from the first.
    private static let names: [ColorRGBA: String] = {
        let palettes: [([ColorRGBA], [String])] = [
            ([.black, .white], ["Black", "White"]),
            (covers, ["Blue", "Rose", "Sage", "Lavender", "Tan"]),
            // The legacy highlighter favourites (the six-colour V3.5 palette replaced them).
            ([.highlighterYellow, .highlighterGreen, .highlighterPink, .highlighterBlue], ["Yellow", "Green", "Pink", "Blue"]),
            (penPalette, ["Black", "Blue", "Red", "Green", "Gray"]),
            (highlighterPalette, ["Yellow", "Green", "Pink", "Blue", "Purple", "Orange"]),
            (inkPalette, ["Black", "Gray", "Blue", "Light Blue", "Green", "Light Green", "Red", "Pink", "Orange", "Yellow", "Purple",
                          "Light Purple", "Brown", "White"]),
        ]
        return Dictionary(palettes.flatMap { zip($0.0, $0.1) }, uniquingKeysWith: { first, _ in first })
    }()
}

extension ColorRGBA {
    /// Too close to the app's dark (or light) surfaces to be seen on them: under 3:1 against `surface/raised` in dark,
    /// near white in light. Such a swatch needs a visible edge.
    public func vanishes(onDark dark: Bool) -> Bool {
        func linear(_ c: UInt8) -> Double {
            let v = Double(c) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        return dark ? luminance < 0.17 : luminance > 0.9
    }

    /// `ColorRGBA(hex: 0xF33F3F)`: a 0xRRGGBB value, opaque unless `alpha` says otherwise.
    public init(hex: UInt32, alpha: UInt8 = 255) {
        self.init(r: UInt8((hex >> 16) & 255), g: UInt8((hex >> 8) & 255), b: UInt8(hex & 255), a: alpha)
    }
}
