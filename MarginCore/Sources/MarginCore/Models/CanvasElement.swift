import CoreGraphics
import Foundation

public struct TextElement: Identifiable, Hashable, Sendable {
    public let id: UUID
    /// Page coordinates in points.
    public var frame: CGRect
    public var text: String
    /// Defaults for characters no run overrides.
    public var fontSize: Double
    public var color: ColorRGBA
    /// Nil for ordinary text; a solid paper fill for sticky notes. Old files decode as nil.
    public var fillColor: ColorRGBA?
    /// Per-character styling (format 7, ADR-030). Empty = plain text, encoded exactly as before.
    /// Offsets index `text` in UTF-16 code units, so they belong to the text sync register.
    public var runs: [TextRun]

    public init(id: UUID = UUID(), frame: CGRect, text: String, fontSize: Double = 17, color: ColorRGBA = .black, fillColor: ColorRGBA? = nil,
                runs: [TextRun] = []) {
        self.id = id
        self.frame = frame
        self.text = text
        self.fontSize = fontSize
        self.color = color
        self.fillColor = fillColor
        self.runs = TextRun.normalized(runs, length: text.utf16.count)
    }

    /// A copy with a fresh id (duplicate, conflict copy): every field but the id.
    public func copy(id: UUID = UUID()) -> TextElement {
        TextElement(id: id, frame: frame, text: text, fontSize: fontSize, color: color, fillColor: fillColor, runs: runs)
    }
}

extension TextElement: Codable {
    private enum Key: String, CodingKey { case id, frame, text, fontSize, color, fillColor, runs }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        self.init(id: try c.decode(UUID.self, forKey: .id), frame: try c.decode(CGRect.self, forKey: .frame), text: try c.decode(String.self, forKey: .text),
                  fontSize: try c.decode(Double.self, forKey: .fontSize), color: try c.decode(ColorRGBA.self, forKey: .color),
                  fillColor: try c.decodeIfPresent(ColorRGBA.self, forKey: .fillColor), runs: try c.decodeIfPresent([TextRun].self, forKey: .runs) ?? [])
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(id, forKey: .id); try c.encode(frame, forKey: .frame); try c.encode(text, forKey: .text)
        try c.encode(fontSize, forKey: .fontSize); try c.encode(color, forKey: .color)
        try c.encodeIfPresent(fillColor, forKey: .fillColor)
        if !runs.isEmpty { try c.encode(runs, forKey: .runs) }
    }
}

/// Paragraph alignment. Carried on runs: the paragraph takes its first character's value.
public enum TextAlign: String, Codable, Hashable, Sendable, CaseIterable { case left, center, right, justified }

/// Styling for `text[start ..< start + length]` (UTF-16 code units). Unset fields use the box's defaults.
public struct TextRun: Hashable, Sendable {
    public var start: Int
    public var length: Int
    public var bold = false
    public var italic = false
    public var underline = false
    public var strikethrough = false
    /// Font family name; nil = the system font. A family the device lacks draws in the system font.
    public var font: String?
    public var fontSize: Double?
    public var color: ColorRGBA?
    /// Marker colour behind the characters.
    public var highlight: ColorRGBA?
    public var align: TextAlign?

    public init(start: Int, length: Int, bold: Bool = false, italic: Bool = false, underline: Bool = false, strikethrough: Bool = false,
                font: String? = nil, fontSize: Double? = nil, color: ColorRGBA? = nil, highlight: ColorRGBA? = nil, align: TextAlign? = nil) {
        self.start = start; self.length = length
        self.bold = bold; self.italic = italic; self.underline = underline; self.strikethrough = strikethrough
        self.font = font; self.fontSize = fontSize; self.color = color; self.highlight = highlight; self.align = align
    }

    /// Same styling, ignoring the range.
    func sameStyle(_ o: TextRun) -> Bool {
        var a = self, b = o
        a.start = 0; a.length = 0; b.start = 0; b.length = 0
        return a == b
    }

    /// Nothing differs from the box's defaults.
    var isPlain: Bool { sameStyle(TextRun(start: 0, length: 0)) }

    /// Runs from another device or an imported file: clamped to the text, sorted, non-overlapping, no plain or empty runs,
    /// neighbours with the same style joined. A bad range would otherwise crash the text view.
    public static func normalized(_ runs: [TextRun], length: Int) -> [TextRun] {
        guard !runs.isEmpty else { return runs }
        var out: [TextRun] = []
        var end = 0
        for var r in runs.sorted(by: { $0.start < $1.start }) {
            if let size = r.fontSize, !(size.isFinite && size > 0) { r.fontSize = nil }
            if r.align == .left { r.align = nil }
            let lower = max(r.start, end, 0), upper = min(r.start.addingReportingOverflow(max(r.length, 0)).overflow ? length : r.start + max(r.length, 0), length)
            guard upper > lower, !r.isPlain else { continue }
            r.start = lower; r.length = upper - lower
            if let last = out.last, last.start + last.length == r.start, last.sameStyle(r) { out[out.count - 1].length += r.length }
            else { out.append(r) }
            end = upper
        }
        return out
    }
}

/// Only set fields are written, so the JSON stays small and stable (sorted keys keep sync payloads deterministic).
extension TextRun: Codable {
    private enum Key: String, CodingKey { case start, length, bold, italic, underline, strikethrough, font, fontSize, color, highlight, align }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        func flag(_ k: Key) throws -> Bool { try c.decodeIfPresent(Bool.self, forKey: k) ?? false }
        self.init(start: try c.decode(Int.self, forKey: .start), length: try c.decode(Int.self, forKey: .length),
                  bold: try flag(.bold), italic: try flag(.italic), underline: try flag(.underline), strikethrough: try flag(.strikethrough),
                  font: try c.decodeIfPresent(String.self, forKey: .font), fontSize: try c.decodeIfPresent(Double.self, forKey: .fontSize),
                  color: try c.decodeIfPresent(ColorRGBA.self, forKey: .color), highlight: try c.decodeIfPresent(ColorRGBA.self, forKey: .highlight),
                  // An alignment a newer build adds reads as left rather than failing the page.
                  align: try c.decodeIfPresent(String.self, forKey: .align).flatMap(TextAlign.init(rawValue:)))
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(start, forKey: .start); try c.encode(length, forKey: .length)
        if bold { try c.encode(true, forKey: .bold) }
        if italic { try c.encode(true, forKey: .italic) }
        if underline { try c.encode(true, forKey: .underline) }
        if strikethrough { try c.encode(true, forKey: .strikethrough) }
        try c.encodeIfPresent(font, forKey: .font); try c.encodeIfPresent(fontSize, forKey: .fontSize)
        try c.encodeIfPresent(color, forKey: .color); try c.encodeIfPresent(highlight, forKey: .highlight)
        try c.encodeIfPresent(align, forKey: .align)
    }
}

public struct ImageElement: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var frame: CGRect
    public var assetID: AssetRef.ID

    public init(id: UUID = UUID(), frame: CGRect, assetID: AssetRef.ID) {
        self.id = id
        self.frame = frame
        self.assetID = assetID
    }
}

/// Anything placed on a page. Erasers are operations, not elements:
/// a pixel eraser replaces one stroke with new split strokes.
public enum CanvasElement: Identifiable, Hashable, Sendable {
    case stroke(Stroke)
    case text(TextElement)
    case image(ImageElement)

    public var id: UUID {
        switch self {
        case .stroke(let s): s.id
        case .text(let t): t.id
        case .image(let i): i.id
        }
    }

    public var bounds: CGRect {
        switch self {
        case .stroke(let s): s.bounds
        case .text(let t): t.frame
        case .image(let i): i.frame
        }
    }

    /// The area this paints over: a photo or a sticky note. nil for see-through text and ink.
    var coveredFrame: CGRect? {
        switch self {
        case .image(let i): i.frame
        case .text(let t): t.fillColor == nil ? nil : t.frame
        case .stroke: nil
        }
    }
}

/// Encoded as `{"type": "stroke", ...fields}` so the open file format stays readable.
extension CanvasElement: Codable {
    private enum TypeKey: String, CodingKey { case type }
    private enum Kind: String, Codable { case stroke, text, image }

    public init(from decoder: Decoder) throws {
        switch try decoder.container(keyedBy: TypeKey.self).decode(Kind.self, forKey: .type) {
        case .stroke: self = .stroke(try Stroke(from: decoder))
        case .text: self = .text(try TextElement(from: decoder))
        case .image: self = .image(try ImageElement(from: decoder))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: TypeKey.self)
        switch self {
        case .stroke(let s): try c.encode(Kind.stroke, forKey: .type); try s.encode(to: encoder)
        case .text(let t): try c.encode(Kind.text, forKey: .type); try t.encode(to: encoder)
        case .image(let i): try c.encode(Kind.image, forKey: .type); try i.encode(to: encoder)
        }
    }
}
