import CoreGraphics
import CoreText
import Foundation

/// A text box laid out by CoreText.
struct TextLayout: @unchecked Sendable {
    let fittedHeight: CGFloat
    let frameHeight: CGFloat
    let frame: CTFrame
    /// The lines and their origins, only when a run has a highlight or a line through or under it.
    let decoratedLines: [(CTLine, CGPoint)]
}

struct FontKey: Hashable {
    let size: CGFloat
    let family: String?
    let bold: Bool
    let italic: Bool
}

extension PageRenderer {
    static let fontCache = BoundedCache<FontKey, CTFont>(limit: 128)
    /// By letters too: each key typed in a long box lays out all of its text anew.
    static let textLayoutCache = BoundedCache<TextElement, TextLayout>(limit: 512, costLimit: 400_000) { $0.text.utf16.count }
    /// Letters may reach this far outside their box.
    static let textPadding: CGFloat = 4

    /// The font text boxes are drawn with (also used to size converted handwriting, `HandwritingConversion`).
    /// `family` nil, or one the device lacks, is the system font. Bold/italic fall back to the plain face when it has none.
    public static func textFont(_ size: CGFloat, family: String? = nil, bold: Bool = false, italic: Bool = false) -> CTFont {
        let key = FontKey(size: size, family: family, bold: bold, italic: italic)
        if let cached = fontCache.get(key) { return cached }
        let named = family.flatMap { name -> CTFont? in
            let d = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: name] as CFDictionary)
            let f = CTFontCreateWithFontDescriptor(d, size, nil)
            return CTFontCopyFamilyName(f) as String == name ? f : nil
        }
        let base = named ?? CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        var traits = CTFontSymbolicTraits()
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        let styled = traits.isEmpty ? base : CTFontCreateCopyWithSymbolicTraits(base, size, nil, traits, traits)
            ?? CTFontCreateCopyWithSymbolicTraits(base, size, nil, traits.intersection(.traitBold), traits.intersection(.traitBold))
            ?? base
        fontCache.set(key, styled)
        return styled
    }

    // Decorations are drawn from line metrics, not left to CoreText (whether CTFrameDraw draws them varies).
    private static let underlineKey = NSAttributedString.Key("MarginUnderline")
    private static let strikeKey = NSAttributedString.Key("MarginStrikethrough")
    private static let highlightKey = NSAttributedString.Key("MarginHighlight")
    private static let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
    private static let colorKey = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
    private static let paragraphStyleKey = NSAttributedString.Key(kCTParagraphStyleAttributeName as String)

    /// Not mutated after creation, so any thread may use them.
    nonisolated(unsafe) private static let paragraphStyles: [TextAlign: CTParagraphStyle] = {
        func style(_ alignment: CTTextAlignment) -> CTParagraphStyle {
            withUnsafeBytes(of: alignment) { bytes in
                var setting = CTParagraphStyleSetting(spec: .alignment, valueSize: bytes.count, value: bytes.baseAddress!)
                return CTParagraphStyleCreate(&setting, 1)
            }
        }
        return [.left: style(.left), .center: style(.center), .right: style(.right), .justified: style(.justified)]
    }()

    /// The box as CoreText attributes: defaults from the box, overrides from its runs.
    static func attributedText(_ t: TextElement) -> NSAttributedString {
        func attributes(_ r: TextRun) -> [NSAttributedString.Key: Any] {
            var a: [NSAttributedString.Key: Any] = [
                fontKey: textFont(CGFloat(r.fontSize ?? t.fontSize), family: r.font, bold: r.bold, italic: r.italic),
                colorKey: (r.color ?? t.color).cgColor,
                paragraphStyleKey: paragraphStyles[r.align ?? .left]!,
            ]
            if r.underline { a[underlineKey] = true }
            if r.strikethrough { a[strikeKey] = true }
            if let h = r.highlight { a[highlightKey] = h.cgColor }
            return a
        }
        let s = NSMutableAttributedString(string: t.text, attributes: attributes(TextRun(start: 0, length: 0)))
        for r in t.runs { s.setAttributes(attributes(r), range: NSRange(location: r.start, length: r.length)) }
        return s
    }

    /// Height the box needs at its width. An empty box or a trailing newline still gets its last line.
    public static func fittingHeight(_ t: TextElement) -> CGFloat {
        t.text.isEmpty ? height(framesetter(t, lastLineFilled: true), of: t) : textLayout(for: t).fittedHeight
    }

    /// `lastLineFilled` puts a letter at the end: CoreText gives an empty last line no height.
    private static func framesetter(_ t: TextElement, lastLineFilled: Bool = false) -> CTFramesetter {
        var t = t
        if lastLineFilled {
            if let last = t.runs.last, last.start + last.length == t.text.utf16.count { t.runs[t.runs.count - 1].length += 1 }
            t.text += "X"
        }
        return CTFramesetterCreateWithAttributedString(attributedText(t))
    }

    private static func height(_ framesetter: CTFramesetter, of t: TextElement) -> CGFloat {
        ceil(CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(location: 0, length: 0), nil,
                                                          CGSize(width: max(1, t.frame.width), height: .greatestFiniteMagnitude), nil).height)
    }

    /// `keep` false: reading a whole library's text must not push the pages on screen out of the cache.
    private static func textLayout(for t: TextElement, keep: Bool = true) -> TextLayout {
        var key = t
        key.frame.origin.y = 0   // the layout doesn't depend on it
        if let cached = textLayoutCache.get(key) { return cached }

        let framesetter = framesetter(t)
        let fittedHeight = height(t.text.hasSuffix("\n") ? self.framesetter(t, lastLineFilled: true) : framesetter, of: t)
        // Taller than the frame: CoreText drops lines that don't fit, and a merged font size may outgrow the stored height.
        let frameHeight = max(t.frame.height, fittedHeight) + 1
        let box = CGRect(x: t.frame.minX, y: 0, width: t.frame.width, height: frameHeight)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), CGPath(rect: box, transform: nil), nil)
        let decorated = t.runs.contains { $0.highlight != nil || $0.underline || $0.strikethrough }
        let layout = TextLayout(fittedHeight: fittedHeight, frameHeight: frameHeight, frame: frame, decoratedLines: decorated ? lines(of: frame) : [])
        if keep { textLayoutCache.set(key, layout) }
        return layout
    }

    /// The lines, and where each one's baseline starts.
    private static func lines(of frame: CTFrame) -> [(CTLine, CGPoint)] {
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        return Array(zip(lines, origins))
    }

    #if !os(Linux)
    /// Where `drawText` draws these parts of the box's text, in page points. `ranges` go from the start of the text to
    /// its end. A part that is broken over lines gets the box of its first piece.
    static func boxes(of ranges: [NSRange], in t: TextElement) -> [CGRect] {
        guard !ranges.isEmpty else { return [] }
        let layout = textLayout(for: t, keep: false)
        var lines = lines(of: layout.frame)[...], start = 0, letters: [CGRect] = []
        return ranges.map { range in
            while start + letters.count <= range.location, let (line, origin) = lines.popFirst() {
                start = CTLineGetStringRange(line).location
                letters = letterBoxes(line, at: CGPoint(x: t.frame.minX + origin.x, y: t.frame.minY + layout.frameHeight - origin.y))
            }
            let first = range.location - start, end = min(NSMaxRange(range) - start, letters.count)
            let box = first >= 0 && first < end ? letters[first..<end].reduce(CGRect.null) { $0.union($1) } : .null
            // No line holds it (a box without width): still found by search, somewhere in its box.
            return box.isNull ? t.frame : box
        }
    }

    /// One box per UTF-16 unit of the line's text, `.null` for one without a glyph of its own. From the glyphs, because a
    /// word's first and last caret aren't its edges where the direction of the text changes. `start`: the baseline, y down.
    private static func letterBoxes(_ line: CTLine, at start: CGPoint) -> [CGRect] {
        let text = CTLineGetStringRange(line), all = CFRange(location: 0, length: 0)
        var boxes = [CGRect](repeating: .null, count: text.length)
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let count = CTRunGetGlyphCount(run)
            var positions = [CGPoint](repeating: .zero, count: count), advances = [CGSize](repeating: .zero, count: count)
            var indices = [CFIndex](repeating: 0, count: count)
            CTRunGetPositions(run, all, &positions); CTRunGetAdvances(run, all, &advances); CTRunGetStringIndices(run, all, &indices)
            var ascent: CGFloat = 0, descent: CGFloat = 0
            CTRunGetTypographicBounds(run, all, &ascent, &descent, nil)
            for i in 0..<count where boxes.indices.contains(indices[i] - text.location) {
                boxes[indices[i] - text.location] = boxes[indices[i] - text.location]
                    .union(CGRect(x: start.x + positions[i].x, y: start.y - ascent, width: advances[i].width, height: ascent + descent))
            }
        }
        return boxes
    }
    #endif

    static func drawText(_ t: TextElement, in ctx: CGContext, visible: CGRect) {
        let layout = t.text.isEmpty ? nil : textLayout(for: t)
        guard t.frame.minY + (layout?.frameHeight ?? t.frame.height) >= visible.minY - textPadding else { return }
        if let fill = t.fillColor {
            ctx.saveGState()
            ctx.setFillColor(fill.cgColor)
            ctx.fill(t.frame)
            ctx.restoreGState()
        }
        guard let layout else { return }
        ctx.saveGState()
        ctx.translateBy(x: 0, y: t.frame.minY + layout.frameHeight)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity

        func eachDecoratedRun(_ body: (NSDictionary, CGPoint, CGFloat, CGFloat, CGFloat) -> Void) {
            for (line, origin) in layout.decoratedLines {
                for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                    var ascent: CGFloat = 0, descent: CGFloat = 0
                    let width = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), &ascent, &descent, nil))
                    let x = t.frame.minX + origin.x + CTLineGetOffsetForStringIndex(line, CTRunGetStringRange(run).location, nil)
                    body(CTRunGetAttributes(run), CGPoint(x: x, y: origin.y), width, ascent, descent)
                }
            }
        }
        eachDecoratedRun { a, p, width, ascent, descent in
            guard let h = a[highlightKey] else { return }
            ctx.setFillColor(h as! CGColor)
            ctx.fill(CGRect(x: p.x, y: p.y - descent, width: width, height: ascent + descent))
        }
        CTFrameDraw(layout.frame, ctx)
        eachDecoratedRun { a, p, width, _, _ in
            let under = a[underlineKey] != nil, strike = a[strikeKey] != nil
            guard under || strike, let fontRef = a[fontKey] else { return }
            let font = fontRef as! CTFont
            let thickness = max(0.5, CTFontGetUnderlineThickness(font))
            ctx.setFillColor((a[colorKey] as! CGColor))
            if under { ctx.fill(CGRect(x: p.x, y: p.y + CTFontGetUnderlinePosition(font) - thickness / 2, width: width, height: thickness)) }
            if strike { ctx.fill(CGRect(x: p.x, y: p.y + CTFontGetXHeight(font) / 2 - thickness / 2, width: width, height: thickness)) }
        }
        ctx.restoreGState()
    }
}
