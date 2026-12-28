import Foundation

// V3.5 phase 5a: per-tool options behind the tool pop-ups (N2 pen, T2a eraser, T2b highlighter,
// Margin's Figma file). The model and its rules live here so `swift test` covers them;
// the app persists `[tool rawValue: ToolOptions]` as JSON in UserDefaults (the RecentSearches pattern).

/// T2a: the eraser removes the whole stroke it touches, or only the part under the eraser.
public enum EraserMode: String, Codable, CaseIterable, Sendable {
    case stroke, partial
}

/// T2b: a freehand highlighter follows the pen, and holding still at the end straightens it; a straight one draws a ruler-straight line from the
/// first to the last touch point.
public enum HighlighterMode: String, Codable, CaseIterable, Sendable {
    case freehand, straight
}

/// What the lasso can pick up; its pop-up turns each on or off.
public enum LassoKind: String, CaseIterable, Sendable {
    case handwriting, highlights, text, images

    public init(_ element: CanvasElement) {
        switch element {
        case .stroke(let stroke): self = stroke.isHighlighter ? .highlights : .handwriting
        case .text: self = .text
        case .image: self = .images
        }
    }

    public var title: String { self == .text ? "Text boxes" : rawValue.capitalized }

    /// "handwriting and images", in the pop-up's order.
    public static func list(_ kinds: Set<LassoKind>) -> String {
        allCases.filter(kinds.contains).map { $0.title.lowercased() }.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
    }
}

/// N2 "Pens in toolbar" (PenPreset `25:3079`): a full pen — type, colour and width — so one tap switches
/// between e.g. a black writing pen and a red correction pen. Each tool keeps its own list.
public struct PenPreset: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var penStyle: PenStyle
    public var color: ColorRGBA
    public var width: Float

    public init(id: UUID = UUID(), penStyle: PenStyle = .fountain, color: ColorRGBA, width: Float) {
        self.id = id
        self.penStyle = penStyle
        self.color = color
        self.width = width
    }
}

/// One tool's saved choices.
public struct ToolOptions: Codable, Equatable, Sendable {
    /// Presets a tool can keep (N2 shows four plus "Add pen").
    static let presetLimit = 8

    public var color: ColorRGBA
    public var width: Float
    public var penStyle: PenStyle
    public var fontSize: CGFloat
    /// The tool's pens in the toolbar, in order. Never empty for a colour tool: removing the last one
    /// leaves the current colour, so the toolbar always has a chip to select.
    public var presets: [PenPreset]
    /// N2: off = every sample draws at full width, whatever the pen's pressure.
    public var pressureSensitive: Bool
    /// Pen only, for pen and pencil: a scribble over ink erases it (`ScribbleErase`). nil = off: a wrong guess takes someone's
    /// drawing away, and the rule isn't tuned on real Pencil strokes yet.
    public var scribbleErases: Bool?
    // T2a (eraser only):
    public var eraserMode: EraserMode
    public var eraseHighlighterOnly: Bool
    public var switchBackToPen: Bool
    // T2b (highlighter only):
    public var highlighterMode: HighlighterMode {
        get { highlightMode ?? .freehand }
        set { highlightMode = newValue == .freehand ? nil : newValue }
    }
    /// nil = freehand. Not the name it was saved under while straight was the default: that value was hardly ever chosen.
    private var highlightMode: HighlighterMode?
    /// Text only: how a new box starts to write (font, bold, alignment, …). nil = plain.
    public var textStyle: TextRun?
    /// Follow the text lines of a PDF. nil (saved before this existed) = on.
    public var snapsToText: Bool?

    public init(color: ColorRGBA, width: Float, penStyle: PenStyle = .fountain, fontSize: CGFloat = 17,
                presets: [PenPreset] = [], pressureSensitive: Bool = true,
                eraserMode: EraserMode = .stroke, eraseHighlighterOnly: Bool = false,
                switchBackToPen: Bool = false, highlighterMode: HighlighterMode = .freehand) {
        self.color = color
        self.width = width
        self.penStyle = penStyle
        self.fontSize = fontSize
        self.presets = presets
        self.pressureSensitive = pressureSensitive
        self.eraserMode = eraserMode
        self.eraseHighlighterOnly = eraseHighlighterOnly
        self.switchBackToPen = switchBackToPen
        self.highlighterMode = highlighterMode
    }

    /// N2 "Add pen": the current settings become a preset. A duplicate (same style, colour and width)
    /// moves to the end instead of adding a copy; the list never grows past `presetLimit`.
    public mutating func addPreset() {
        presets.removeAll(where: matches)
        presets.append(PenPreset(penStyle: penStyle, color: color, width: width))
        if presets.count > Self.presetLimit { presets.removeFirst(presets.count - Self.presetLimit) }
    }

    /// The preset has the type, colour and width in use: its chip shows as selected.
    public func matches(_ preset: PenPreset) -> Bool {
        penStyle == preset.penStyle && color == preset.color && width == preset.width
    }

    public mutating func removePreset(id: PenPreset.ID) {
        presets.removeAll { $0.id == id }
    }

    /// One tap on a preset (N2 note): type, colour and width change together.
    public mutating func apply(_ preset: PenPreset) {
        penStyle = preset.penStyle
        color = preset.color
        width = preset.width
    }
}
