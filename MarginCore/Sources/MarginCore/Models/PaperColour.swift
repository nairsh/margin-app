import CoreGraphics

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

public extension ColorRGBA {
    /// What nearly black ink and text show as on dark paper. No colour the app offers: read back from a text view, it is that ink.
    static let lightInk = ColorRGBA(r: 240, g: 240, b: 241)

    /// How ink and text of this colour show on dark paper, where black can't be seen. Other colours stay as chosen. Only
    /// drawn so: the page keeps the chosen colour, which is right again on white paper.
    var onDarkPaper: ColorRGBA {
        guard Swift.max(r, g, b) < 0x40 else { return self }
        return ColorRGBA(r: Self.lightInk.r, g: Self.lightInk.g, b: Self.lightInk.b, a: a)
    }
}

public extension PageInfo {
    /// The colour that ink or text shows in when it starts at `point`. On a photo or a sticky note it stays as chosen.
    func shownInk(_ color: ColorRGBA, at point: CGPoint, over elements: [CanvasElement]) -> ColorRGBA {
        let light = color.onDarkPaper
        guard light != color, hasDarkPaper, !elements.contains(where: { $0.coveredFrame?.contains(point) ?? false }) else { return color }
        return light
    }
}

extension CanvasElement {
    /// This ink or text as it shows on dark paper; nil when that is the same. A sticky note is its own paper.
    var onDarkPaper: CanvasElement? {
        switch self {
        case .stroke(var s):
            guard !s.isHighlighter, s.color.onDarkPaper != s.color else { return nil }
            s.color = s.color.onDarkPaper
            return .stroke(s)
        case .text(var t):
            guard t.fillColor == nil else { return nil }
            let before = t
            t.color = t.color.onDarkPaper
            for i in t.runs.indices { t.runs[i].color = t.runs[i].color?.onDarkPaper }
            return t == before ? nil : .text(t)
        case .image: return nil
        }
    }
}
