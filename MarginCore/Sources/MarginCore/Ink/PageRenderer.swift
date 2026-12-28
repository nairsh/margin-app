import CoreGraphics
import Foundation

/// A cache shared by the threads that draw tiles. `limit` counts entries; `costLimit` adds up what each says it costs.
final class BoundedCache<Key: Hashable, Value>: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private let costLimit: Int
    private let cost: @Sendable (Key) -> Int
    private var entries: [Key: Value] = [:]
    private var total = 0

    init(limit: Int, costLimit: Int = .max, cost: @escaping @Sendable (Key) -> Int = { _ in 0 }) {
        self.limit = limit
        self.costLimit = costLimit
        self.cost = cost
        entries.reserveCapacity(limit)
    }

    func get(_ key: Key) -> Value? {
        lock.withLock { entries[key] }
    }

    func set(_ key: Key, _ value: Value) {
        set([(key, value)])
    }

    /// Looks up many keys under one lock.
    func get(_ keys: [Key?]) -> [Value?] {
        lock.withLock { keys.map { key in key.flatMap { entries[$0] } } }
    }

    /// Adds many values under one lock. A full cache drops half its entries: cheaper than keeping an order of use.
    func set(_ new: [(Key, Value)]) {
        lock.withLock {
            if entries.count + new.count > limit {
                for key in Array(entries.keys.prefix(max(new.count, entries.count / 2))) { remove(key) }
            }
            let added = new.reduce(0) { $0 + cost($1.0) }
            if total + added > costLimit {
                for key in Array(entries.keys) {
                    guard total > 0, total + added > costLimit / 2 else { break }
                    remove(key)
                }
            }
            for (key, value) in new where entries.updateValue(value, forKey: key) == nil { total += cost(key) }
        }
    }

    private func remove(_ key: Key) {
        if entries.removeValue(forKey: key) != nil { total -= cost(key) }
    }

    func removeAll() {
        lock.withLock { entries.removeAll(keepingCapacity: false); total = 0 }
    }

    /// Entries and their cost, for tests.
    var size: (count: Int, cost: Int) { lock.withLock { (entries.count, total) } }
}

/// Everything the outline depends on, without comparing every point.
private struct StrokeOutlineKey: Hashable {
    let id: UUID
    let tool: InkTool
    let penStyle: PenStyle
    let lineStyle: LineStyle
    let width: Float
    let pointCount: Int
    let bounds: CGRect
    /// Bit patterns: a damaged file can hold NaN, and a key that isn't equal to itself could never be found or dropped.
    let firstX, firstY, lastX, lastY: UInt32

    /// nil for a short stroke, which is quicker to build than to look up.
    init?(_ s: Stroke) {
        guard s.points.count >= 8, let first = s.points.first, let last = s.points.last else { return nil }
        (id, tool, penStyle, lineStyle, width, pointCount, bounds) = (s.id, s.tool, s.penStyle, s.lineStyle, s.width, s.points.count, s.bounds)
        (firstX, firstY, lastX, lastY) = (first.x.bitPattern, first.y.bitPattern, last.x.bitPattern, last.y.bitPattern)
    }
}

/// Draws a page with CoreGraphics. Shared by iOS and macOS views, thumbnails and export.
///
/// Coordinates: the context must already map page points with origin top-left and
/// y down. UIKit view contexts already do; on macOS use a flipped `NSView`
/// (`isFlipped = true`); `thumbnail` sets up its own bitmap. CoreText and image
/// drawing assume y up, so each text/image element is flipped locally.
public enum PageRenderer {
    private static let strokeCache = BoundedCache<StrokeOutlineKey, CGPath>(limit: 16384, costLimit: 1_500_000) { $0.pointCount }

    /// Frees cached fonts, text layouts and stroke outlines. Call on memory warnings.
    public static func clearCaches() {
        fontCache.removeAll()
        textLayoutCache.removeAll()
        strokeCache.removeAll()
    }

    /// Draws the part of the page inside `rect` (page coordinates): paper, then the PDF page
    /// (when `page.pdfBacking` is set and `pdf` returns its document), then elements in array order, with highlights
    /// under the ink and text (ADR-038).
    /// Elements outside `rect` are skipped. `pdf` is usually `PDFPageRenderer.document(_:at:)`.
    /// `part`: on screen a PDF page's highlights are drawn apart from its ink, so the canvas can multiply them with the PDF
    /// under them, which is another layer.
    /// `hiddenElementIDs` skips elements (an open text box, a selection being dragged) without copying `content.elements`.
    public static func draw(page: PageInfo, content: PageContent, in ctx: CGContext, rect: CGRect,
                            image: (AssetRef.ID) -> CGImage?,
                            pdf: (AssetRef.ID) -> CGPDFDocument? = { _ in nil },
                            drawBackground: Bool = true,
                            part: Part = .all,
                            hiddenElementIDs: Set<UUID> = [],
                            clipsToPage: Bool = true,
                            dotRadius: CGFloat = PageRenderer.dotRadius) {
        let pageRect = CGRect(x: 0, y: 0, width: page.size.width, height: page.size.height)
        let visible = clipsToPage ? rect.intersection(pageRect) : rect
        guard !visible.isNull, !visible.isEmpty else { return }

        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: visible)
        if drawBackground { drawPaper(page.paper, pageSize: pageRect.size, in: ctx, rect: visible, dotRadius: dotRadius) }
        if drawBackground, let ref = page.pdfBacking, let doc = pdf(ref.assetID), let pdfPage = doc.page(index: ref.pageIndex) {
            withExtendedLifetime(doc) {   // a CGPDFPage does not keep its document alive
                PDFSupport.draw(pdfPage, rotation: ref.rotation, in: ctx)
                if PDFBrightness.isDark(ref) == nil, content.elements.contains(where: \.dependsOnPaper) { PDFBrightness.measure(ref, pdfPage) }
            }
        }
        // On dark paper black ink is drawn light, and highlights lighten the paper: multiplied with it they would be nearly black.
        let darkPaper = page.hasDarkPaper
        let items = inDrawOrder(content.elements, part: part, hidden: hiddenElementIDs, visible: visible, darkPaper: darkPaper)

        // The ink colour and blend mode stay set from stroke to stroke; nil = the context's own, for text and images.
        var activeStyle: InkStyle?
        func setInk(_ style: InkStyle?) {
            guard style != activeStyle else { return }
            let blend = style?.blend ?? .normal
            if blend != activeStyle?.blend ?? .normal { ctx.setBlendMode(blend) }
            if let style { ctx.setFillColor(CGColor(srgbRed: style.r, green: style.g, blue: style.b, alpha: style.alpha)) }
            activeStyle = style
        }

        /// Cut to what lies inside `inside`, or outside each of `outside`.
        func clipped(inside: [CGRect]?, outside: [CGRect], _ draw: () -> Void) {
            guard inside != nil || !outside.isEmpty else { return draw() }
            let style = activeStyle
            ctx.saveGState()
            if let inside { inside.forEach { ctx.addRect($0) }; ctx.clip() }
            for cover in outside {
                ctx.addRect(visible.union(cover))
                ctx.addRect(cover)
                ctx.clip(using: .evenOdd)
            }
            draw()
            ctx.restoreGState()
            activeStyle = style   // the context's colour and blending are back at what they were
        }
        /// Ink and text that show light on dark paper keep their colour on the photos and sticky notes under them.
        func eachPaper(_ item: Item, _ draw: (CanvasElement) -> Void) {
            guard let light = item.light else { return clipped(inside: item.inside.map { [$0] }, outside: item.paperOutside ?? []) { draw(item.element) } }
            clipped(inside: nil, outside: item.covers) { draw(light) }
            if !item.covers.isEmpty { clipped(inside: item.covers, outside: []) { draw(item.element) } }
        }

        for (item, outline) in zip(items, outlines(of: items.map(\.element))) {
            switch item.element {
            case .stroke(let s):
                guard let outline, !outline.isEmpty else { continue }
                eachPaper(item) { shown in
                    guard case .stroke(let s) = shown else { return }
                    setInk(InkStyle(s, onDark: darkPaper && item.inside == nil))
                    ctx.addPath(outline)
                    ctx.fillPath()
                }
                if s.tool == .pencil { drawPencilGrain(in: outline, ctx) }
            case .text:
                setInk(nil)
                eachPaper(item) { if case .text(let t) = $0 { drawText(t, in: ctx, visible: visible) } }
            case .image(let i):
                setInk(nil)
                drawImage(i, image(i.assetID), in: ctx)
            }
        }
    }

    /// `highlights`: what lies on the paper or PDF itself. `ink`: all the rest, with highlights where they lie on photos
    /// and sticky notes.
    public enum Part: Sendable { case all, highlights, ink }

    /// One thing to draw. A highlight can be several: what lies on the paper, and what lies on each photo or sticky note.
    private struct Item {
        let element: CanvasElement
        /// A highlight on the paper: these photos and notes are left out. nil for everything else.
        var paperOutside: [CGRect]?
        /// A highlight on this photo or note.
        var inside: CGRect?
        /// On dark paper: how black ink or text shows there. On `covers`, the photos and notes under it, it stays black.
        var light: CanvasElement?
        var covers: [CGRect] = []
    }

    /// What to draw, bottom first. Highlights go under everything on the paper, and right above each photo or sticky note
    /// they were drawn over, on that one only. So a highlight beside a photo is behind the ink whatever the photo does,
    /// and what a tile shows never depends on something outside it.
    private static func inDrawOrder(_ all: [CanvasElement], part: Part, hidden: Set<UUID>, visible: CGRect, darkPaper: Bool) -> [Item] {
        var covers: [(index: Int, frame: CGRect)] = []
        var paper: [Item] = [], others: [Item] = [], indices: [Int] = []
        var onCovers: [(cover: Int, item: Item)] = []
        for (index, element) in all.enumerated() where hidden.isEmpty || !hidden.contains(element.id) {
            if case .stroke(let s) = element, s.isHighlighter {
                guard mayPaint(element, in: visible) else { continue }
                let under = covers.filter { $0.frame.intersects(s.bounds) }
                if part != .ink { paper.append(Item(element: element, paperOutside: under.map(\.frame))) }
                if part != .highlights { onCovers += under.map { ($0.index, Item(element: element, inside: $0.frame)) } }
            } else {
                if let cover = element.coveredFrame { covers.append((index, cover)) }
                guard part != .highlights, mayPaint(element, in: visible) else { continue }
                let light = darkPaper ? element.onDarkPaper : nil
                others.append(Item(element: element, light: light, covers: light == nil ? [] : covers.map(\.frame).filter { $0.overlaps(visible) }))
                indices.append(index)
            }
        }
        guard !onCovers.isEmpty else { return paper + others }
        // By photo or note; on the same one, highlights keep their order.
        var next = onCovers.enumerated().sorted { ($0.element.cover, $0.offset) < ($1.element.cover, $1.offset) }.map(\.element)[...]
        var ordered = paper
        for (index, item) in zip(indices, others) {
            while let first = next.first, first.cover < index { ordered.append(first.item); next.removeFirst() }
            ordered.append(item)
        }
        return ordered + next.map(\.item)
    }

    /// Whether the element may paint inside `visible`. Text may be taller than its frame, so `drawText` checks its bottom.
    private static func mayPaint(_ element: CanvasElement, in visible: CGRect) -> Bool {
        switch element {
        case .stroke(let s):
            s.bounds.width > 0 && s.bounds.height > 0 && s.bounds.overlaps(visible)
        case .image(let i):
            i.frame.overlaps(visible)
        case .text(let t):
            t.frame.minX <= visible.maxX + textPadding && t.frame.maxX >= visible.minX - textPadding
                && t.frame.minY <= visible.maxY + textPadding
        }
    }

    /// The outline of each stroke in `elements` (nil for the others). The cache is locked once to look all of them up
    /// and once to add the missing ones, not per stroke.
    private static func outlines(of elements: [CanvasElement]) -> [CGPath?] {
        let keys = elements.map { element in
            if case .stroke(let s) = element { StrokeOutlineKey(s) } else { nil as StrokeOutlineKey? }
        }
        var outlines = strokeCache.get(keys)
        var built: [(StrokeOutlineKey, CGPath)] = []
        for (i, element) in elements.enumerated() where outlines[i] == nil {
            guard case .stroke(let s) = element else { continue }
            let outline = StrokeGeometry.path(for: s)
            outlines[i] = outline
            if let key = keys[i] { built.append((key, outline)) }
        }
        if !built.isEmpty { strokeCache.set(built) }
        return outlines
    }

    /// Whole-page image whose longer side is `maxPixelSize` pixels (rounded up for the shorter side).
    public static func thumbnail(page: PageInfo, content: PageContent, maxPixelSize: Int,
                                 image: (AssetRef.ID) -> CGImage? = { _ in nil },
                                 pdf: (AssetRef.ID) -> CGPDFDocument? = { _ in nil }) -> CGImage? {
        let w = page.size.width, h = page.size.height
        guard maxPixelSize > 0, w > 0, h > 0, w.isFinite, h.isFinite else { return nil }
        let scale = CGFloat(maxPixelSize) / max(w, h)
        let pw = w >= h ? maxPixelSize : max(1, Int((w * scale).rounded(.up)))
        let ph = h >= w ? maxPixelSize : max(1, Int((h * scale).rounded(.up)))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        // Bitmap contexts are y up: flip to the page's top-left origin.
        ctx.translateBy(x: 0, y: CGFloat(ph))
        // Per-axis scale so the rounded-up pixel size is fully covered (no half-transparent last row/column).
        ctx.scaleBy(x: CGFloat(pw) / w, y: -CGFloat(ph) / h)
        ctx.interpolationQuality = .high
        // At this size a dot is a fraction of a pixel, and dotted paper looked blank (UX-100).
        draw(page: page, content: content, in: ctx, rect: CGRect(x: 0, y: 0, width: w, height: h), image: image, pdf: pdf,
             dotRadius: min(2, max(dotRadius, 1.1 / scale)))
        return ctx.makeImage()
    }

    /// Only `elements`, on nothing, cut to `area` (page points): what a dragged selection looks like under the finger.
    /// `scale` is pixels per point; a big area gets a coarser picture (16 million pixels at most).
    public static func picture(of elements: [CanvasElement], on page: PageInfo, area: CGRect, scale: CGFloat,
                               image: (AssetRef.ID) -> CGImage? = { _ in nil }) -> CGImage? {
        guard area.width > 0, area.height > 0, area.width.isFinite, area.height.isFinite, scale > 0 else { return nil }
        let scale = min(scale, (16_000_000 / (area.width * area.height)).squareRoot())
        let width = max(1, Int((area.width * scale).rounded(.up))), height = max(1, Int((area.height * scale).rounded(.up)))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: CGFloat(width) / area.width, y: -CGFloat(height) / area.height)
        ctx.translateBy(x: -area.minX, y: -area.minY)
        draw(page: page, content: PageContent(pageID: page.id, elements: elements), in: ctx, rect: area, image: image,
             drawBackground: false, clipsToPage: false)
        return ctx.makeImage()
    }

    /// The paper's tooth: fine pale noise that belongs to the page, not to the stroke, so lines next to each other share
    /// it and it stays put when a stroke is cut. (It was a row of dots along the samples, which looked like a rope.)
    private static func drawPencilGrain(in path: CGPath, _ ctx: CGContext) {
        guard let grain = pencilGrain else { return }
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.draw(grain, in: CGRect(x: 0, y: 0, width: 40, height: 40), byTiling: true)
        ctx.restoreGState()
    }

    /// Soft pale specks for 40 page points, the same on every device and launch. Round and in random places: levels on a
    /// grid showed as square pixels at 800 %. Made once.
    private static let pencilGrain: CGImage? = {
        let side = 512
        var seed: UInt32 = 0x9E37_79B9
        func random(_ limit: Int) -> Int { seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5; return Int(seed >> 8) % limit }
        var pixels = [UInt8](repeating: 0, count: side * side * 2)   // premultiplied white: grey and alpha are the same byte
        for _ in 0..<9000 {
            let x = random(side), y = random(side), radius = 2 + random(4), strength = 25 + random(65)
            for dy in -radius...radius { for dx in -radius...radius {
                let fade = max(0, 1 - Float(dx * dx + dy * dy) / Float((radius + 1) * (radius + 1)))
                let i = ((y + dy + side) % side * side + (x + dx + side) % side) * 2, level = max(pixels[i], UInt8(fade * Float(strength)))
                pixels[i] = level; pixels[i + 1] = level
            } }
        }
        guard let data = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 16, bytesPerRow: side * 2, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }()

    /// How a stroke is filled: sRGB colour (0...1), alpha, and blending.
    private struct InkStyle: Equatable {
        var r, g, b, alpha: CGFloat
        var blend: CGBlendMode

        init(_ s: Stroke, onDark: Bool) {
            let c = s.color, a = CGFloat(c.a) / 255
            let scale: CGFloat = switch s.tool {
            case .pen: 1
            case .pencil: 0.85
            // Multiply + capped alpha keeps the text underneath readable even with an opaque colour.
            case .highlighter: min(1, 0.5 / max(a, 0.01))
            }
            (r, g, b, alpha) = (CGFloat(c.r) / 255, CGFloat(c.g) / 255, CGFloat(c.b) / 255, a * scale)
            blend = !s.isHighlighter ? .normal : onDark ? .screen : .multiply
        }
    }

    private static func drawImage(_ element: ImageElement, _ img: CGImage?, in ctx: CGContext) {
        let f = element.frame
        guard let img else {
            ctx.setFillColor(gray: 0.85, alpha: 1)
            ctx.fill(f)
            return
        }
        ctx.saveGState()
        ctx.translateBy(x: 0, y: f.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: CGRect(x: f.minX, y: 0, width: f.width, height: f.height))
        ctx.restoreGState()
    }
}

private extension CanvasElement {
    /// Drawn differently on dark paper.
    var dependsOnPaper: Bool {
        if case .stroke(let s) = self, s.isHighlighter { return true }
        return onDarkPaper != nil
    }
}

private extension CGRect {
    /// `intersects` for rectangles with positive sizes: it runs for every element of a page, for every tile.
    func overlaps(_ other: CGRect) -> Bool {
        origin.x < other.origin.x + other.size.width && other.origin.x < origin.x + size.width
            && origin.y < other.origin.y + other.size.height && other.origin.y < origin.y + size.height
    }
}
