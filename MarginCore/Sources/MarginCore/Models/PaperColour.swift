/// The paper colours the app offers, each with lines that stay readable on it.
public enum PaperColour: String, CaseIterable, Sendable {
    case white, cream, dark

    public var title: String { rawValue.capitalized }

    public var background: ColorRGBA {
        switch self {
        case .white: .white
        case .cream: ColorRGBA(r: 255, g: 249, b: 225)
        case .dark: ColorRGBA(r: 35, g: 39, b: 47)
        }
    }

    public var line: ColorRGBA { self == .dark ? ColorRGBA(r: 100, g: 110, b: 125) : .ruleBlue }
}

public extension PaperStyle {
    /// nil for a colour of its own, such as one from an import.
    var colour: PaperColour? { PaperColour.allCases.first { $0.background == backgroundColor } }

    mutating func select(_ colour: PaperColour) {
        backgroundColor = colour.background
        lineColor = colour.line
    }
}

public extension PageInfo {
    /// The colour new ink and text get on this page: black can't be seen on dark paper, so there it is written in
    /// near-white. Colours stay as chosen.
    func ink(_ color: ColorRGBA) -> ColorRGBA {
        guard hasDarkPaper, max(color.r, color.g, color.b) < 0x40 else { return color }
        return ColorRGBA(r: 240, g: 240, b: 240, a: color.a)
    }
}
