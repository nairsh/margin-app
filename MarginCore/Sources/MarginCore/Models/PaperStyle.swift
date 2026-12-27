/// Page size in points (1/72 inch), the same unit PDF uses.
public struct PageSize: Codable, Hashable, Sendable {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }

    public static let a4 = PageSize(width: 595.28, height: 841.89)
    public static let letter = PageSize(width: 612, height: 792)
}

/// Background template drawn under the ink.
public struct PaperStyle: Codable, Hashable, Sendable {
    /// cornell, checklist and music came with notebook format 4: older builds can't decode them.
    public enum Pattern: String, Codable, CaseIterable, Sendable {
        case blank, lined, grid, dotted
        /// Lined, with a cue column on the left and a summary band at the bottom.
        case cornell
        /// Lined, with a tick box at the start of each row.
        case checklist
        /// Five-line music staves.
        case music
    }

    public var pattern: Pattern
    /// Distance between lines/dots in points. Ignored for `.blank`. Music: the staff line gap is spacing / 3.
    public var spacing: Double
    public var lineColor: ColorRGBA
    public var backgroundColor: ColorRGBA

    public init(
        pattern: Pattern,
        spacing: Double = 24,
        lineColor: ColorRGBA = .ruleBlue,
        backgroundColor: ColorRGBA = .white
    ) {
        self.pattern = pattern
        self.spacing = spacing
        self.lineColor = lineColor
        self.backgroundColor = backgroundColor
    }

    public static let blank = PaperStyle(pattern: .blank)
    public static let lined = PaperStyle(pattern: .lined)

    /// Every template with default spacing and colours, in picker order. The App names them.
    public static let catalog: [PaperStyle] = Pattern.allCases.map { PaperStyle(pattern: $0) }
}
