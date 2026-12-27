import CoreGraphics
import CoreText
import Foundation

/// Convert to Text (ADR-027): reads the handwriting in a lasso selection on device and turns it into one typed text
/// box, placed where the ink was, about as big as the writing, in the ink's main colour.
///
/// 1. `recognize(_:)` draws only the selected ink (black on white, no paper, PDF or other ink), off the main actor,
///    and runs Vision on it. Cancelling the task stops Vision and throws `CancellationError`.
/// 2. `outcome(_:lines:)` groups what was read into lines by their boxes and works out size and colour. Pure.
/// 3. `textElement(_:for:keepHandwriting:pageSize:)` lays out the (user-edited) text. Pure.
/// 4. `NotebookDocument.convertHandwriting(_:text:keepHandwriting:on:)` applies it as one undo step.
/// ponytail: geometric heuristics on Vision's line boxes; tune the constants below against real Pencil writing.
public enum HandwritingConversion {
    /// A handwritten line box (ascenders to descenders) is about one em of the matching font.
    static let emPerLineBox: CGFloat = 1.0
    /// Typed line height in ems (CoreText's system font: ascent + descent + leading is about 1.2 em).
    static let typedLineHeight: CGFloat = 1.2
    static let fontSizeRange: ClosedRange<CGFloat> = 8...96
    /// White space drawn around the ink for Vision, in points.
    static let renderPadding: CGFloat = 24
    /// Extra frame width (pt) and height (× font size), so rounding never wraps or drops the last line.
    static let widthSlack: CGFloat = 6
    static let heightSlack: CGFloat = 0.3
    /// In keep-handwriting mode the text sits this far (× font size) from the ink.
    static let keepGap: CGFloat = 0.5

    /// What reading a selection found.
    public struct Recognition: Sendable, Equatable {
        /// Recognised pieces grouped into lines, top to bottom, each left to right. Never empty.
        public var lines: [[IndexedWord]]
        /// The text to offer for editing: pieces joined by spaces, lines by newlines.
        public var text: String
        /// The ink strokes the conversion replaces: every selected stroke that isn't a highlighter, in page order.
        public var strokeIDs: [UUID]
        /// Their bounds in page points (the selection's ink, without highlighters, text or images).
        var inkBounds: CGRect
        /// A font size whose typed lines are about as tall as the handwritten ones.
        public var fontSize: Double
        /// The colour with the most ink (by stroke length).
        public var color: ColorRGBA
    }

    public enum Outcome: Sendable, Equatable {
        case recognized(Recognition)
        /// No ink in the selection, or nothing could be read in it. Nothing should change.
        case noHandwriting
    }

    // MARK: Reading

    /// Reads the selected ink with Vision. Runs off the main actor; honours cancellation (`CancellationError`).
    public static func recognize(_ selection: [CanvasElement]) async throws -> Outcome {
        try Task.checkCancellation()
        let strokes = inkStrokes(selection)
        guard let bounds = inkBounds(strokes) else { return .noHandwriting }
        let crop = bounds.insetBy(dx: -renderPadding, dy: -renderPadding)
        // `crop` moved to the origin: the image shows exactly that area.
        let moved = PageEditing.translate(strokes.map(CanvasElement.stroke), dx: -crop.minX, dy: -crop.minY)
        let size = PageSize(width: crop.width, height: crop.height)
        guard let image = HandwritingRecognizer.inkImage(moved, size: size) else { return .noHandwriting }
        try Task.checkCancellation()
        let found = try await HandwritingRecognizer.recognizeLines(image, pageSize: size)
        try Task.checkCancellation()
        let lines = found.map { IndexedWord(text: $0.text, rect: $0.rect.offsetBy(dx: crop.minX, dy: crop.minY)) }
        return outcome(selection, lines: lines)
    }

    /// Selected strokes that are handwriting (not highlighter), in page order, with usable bounds.
    static func inkStrokes(_ selection: [CanvasElement]) -> [Stroke] {
        selection.compactMap { element in
            guard case .stroke(let s) = element, s.tool != .highlighter, HandwritingReflow.finite(s.bounds) else { return nil }
            return s
        }
    }

    static func inkBounds(_ strokes: [Stroke]) -> CGRect? {
        strokes.isEmpty ? nil : strokes.reduce(CGRect.null) { $0.union($1.bounds) }
    }

    // MARK: Grouping

    /// What `lines` (Vision's line pieces or words, in page points) say about `selection`. Pieces that don't touch
    /// the selection's ink (grown by the render padding) are ignored. Pure.
    public static func outcome(_ selection: [CanvasElement], lines found: [IndexedWord]) -> Outcome {
        let strokes = inkStrokes(selection)
        guard let bounds = inkBounds(strokes) else { return .noHandwriting }
        let area = bounds.insetBy(dx: -renderPadding, dy: -renderPadding)
        let grouped = lines(found.filter { $0.rect.intersects(area) })
        guard !grouped.isEmpty else { return .noHandwriting }
        let text = grouped.map { $0.map(\.text).joined(separator: " ") }.joined(separator: "\n")
        return .recognized(Recognition(lines: grouped, text: text, strokeIDs: strokes.map(\.id), inkBounds: bounds,
                                       fontSize: Double(fontSize(grouped)), color: dominantColor(strokes)))
    }

    /// Pieces grouped into lines by their boxes: top to bottom, each left to right. Empty or unusable pieces are dropped.
    static func lines(_ pieces: [IndexedWord]) -> [[IndexedWord]] {
        let usable = pieces.filter { HandwritingReflow.finite($0.rect) && !$0.text.trimmed.isEmpty }
        return HandwritingReflow.lines(usable.map(\.rect)).map { line in line.items.map { usable[$0] } }
    }

    /// One em per handwritten line box (median over lines); with several lines, no bigger than the line pitch
    /// allows (pitch / 1.2), so the typed lines fit where the written ones were. Rounded, 8...96 pt.
    static func fontSize(_ lines: [[IndexedWord]]) -> CGFloat {
        let boxes = lines.map { line in line.reduce(CGRect.null) { $0.union($1.rect) } }
        var size = HandwritingReflow.median(boxes.map(\.height)) * emPerLineBox
        if boxes.count > 1 {
            let pitch = HandwritingReflow.median(zip(boxes, boxes.dropFirst()).map { $1.midY - $0.midY })
            if pitch > 0 { size = min(size, pitch / typedLineHeight) }
        }
        return min(max(size.rounded(), fontSizeRange.lowerBound), fontSizeRange.upperBound)
    }

    /// The colour with the most ink, measured by stroke length (the first one seen wins a tie).
    static func dominantColor(_ strokes: [Stroke]) -> ColorRGBA {
        var order: [ColorRGBA] = []
        var length: [ColorRGBA: Double] = [:]
        for s in strokes {
            var total = 0.0
            for (a, b) in zip(s.points, s.points.dropFirst()) where a.x.isFinite && a.y.isFinite && b.x.isFinite && b.y.isFinite {
                total += Double(hypot(b.x - a.x, b.y - a.y))
            }
            var color = s.color
            color.a = 255
            if length[color] == nil { order.append(color) }
            length[color, default: 0] += max(total, 0.001)
        }
        let most = length.values.max()
        return order.first { length[$0] == most } ?? .black
    }

    // MARK: Layout

    /// The text box for `text` (usually the recognised text after the user's fixes), or nil when it is blank.
    /// Replace: at the ink's top-left. Keep handwriting: below the ink, else to its right, else above it.
    /// At least as wide as the ink (so lines wrap where the writing did), wide enough for its longest line, and
    /// always inside the page.
    static func textElement(_ text: String, for r: Recognition, keepHandwriting: Bool, pageSize: PageSize) -> TextElement? {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let page = CGSize(width: pageSize.width, height: pageSize.height)
        guard !body.isEmpty, page.width > 0, page.height > 0, page.width.isFinite, page.height.isFinite else { return nil }
        let f = CGFloat(r.fontSize.isFinite && r.fontSize > 0 ? r.fontSize : 17)
        let ink = r.inkBounds
        let natural = textSize(body, fontSize: f, width: page.width)
        let width = min(page.width, max(natural.width + widthSlack, ink.width))
        let height = textSize(body, fontSize: f, width: width).height + f * heightSlack
        var origin = ink.origin
        if keepHandwriting {
            let gap = f * keepGap
            if ink.maxY + gap + height <= page.height { origin = CGPoint(x: ink.minX, y: ink.maxY + gap) }
            else if ink.maxX + gap + width <= page.width { origin = CGPoint(x: ink.maxX + gap, y: ink.minY) }
            else if ink.minY - gap - height >= 0 { origin = CGPoint(x: ink.minX, y: ink.minY - gap - height) }
            else { origin = CGPoint(x: ink.minX, y: page.height - height) }
        }
        let x = min(max(0, origin.x), max(0, page.width - width))
        let y = min(max(0, origin.y), max(0, page.height - height))
        return TextElement(frame: CGRect(x: x, y: y, width: width, height: height), text: body, fontSize: Double(f), color: r.color)
    }

    /// The size CoreText needs for `text` in the text-box font, wrapping at `width`.
    static func textSize(_ text: String, fontSize: CGFloat, width: CGFloat) -> CGSize {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): PageRenderer.textFont(fontSize),
        ]
        let setter = CTFramesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: 0), nil,
                                                                CGSize(width: width, height: CGFloat.greatestFiniteMagnitude), nil)
        return CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
    }
}

extension NotebookDocument {
    /// Convert to Text as one undo step (ADR-027). Replace: the recognised strokes still on the page go and the
    /// text box takes the draw position of the first of them (`.replace`, so undo brings back exactly those strokes
    /// and removes the box). Keep handwriting: only the box is added. Returns the box, or nil when `text` is blank
    /// (nothing changes). Like every edit, it is stamped for sync and captured by page history.
    @discardableResult
    public func convertHandwriting(_ recognition: HandwritingConversion.Recognition, text: String, keepHandwriting: Bool,
                                   on pageID: PageInfo.ID) throws -> TextElement? {
        guard let page = notebook.pages.first(where: { $0.id == pageID }) else { throw StorageError.pageNotFound(pageID) }
        guard let box = HandwritingConversion.textElement(text, for: recognition, keepHandwriting: keepHandwriting, pageSize: page.size) else {
            return nil
        }
        let present = Set(try content(for: pageID).elements.map(\.id))
        let ids = recognition.strokeIDs.filter { present.contains($0) }
        if keepHandwriting || ids.isEmpty {
            try apply(.add([.text(box)]), to: pageID)
        } else {
            try apply(.replace(remove: ids, add: [.text(box)]), to: pageID)
        }
        return box
    }
}
