import MarginCore
import QuartzCore
import Foundation
import Synchronization

private final class InkTiles: CATiledLayer {
    override class func fadeDuration() -> CFTimeInterval { 0 }
}

/// CATiledLayer calls this delegate on workers. A locked value snapshot is the
/// only shared state; no view, document or mutable drawing context crosses threads.
private final class TileDrawing: NSObject, CALayerDelegate, Sendable {
    private struct State {
        var snapshot: (PageInfo, PageContent, [String: RenderedThumbnail], Set<UUID>)?
        var generation = 0
        var hasPendingHandoffs = false
        var opening: Signposts.Interval?
        var onDrawn: (@MainActor @Sendable (Int, CGRect) -> Void)?
    }
    private let state = Mutex(State())
    /// Draws only the highlights of a PDF page (`CanvasLayers.highlights`).
    private let highlights: Bool
    init(highlights: Bool = false) { self.highlights = highlights }
    /// The number of the content set last.
    var latest: Int { state.withLock { $0.generation } }

    /// Called on the main thread after a tile is drawn, with its place on the page, only when handoffs are waiting to retire.
    func setOnDrawn(_ onDrawn: @escaping @MainActor @Sendable (Int, CGRect) -> Void) {
        state.withLock { $0.onDrawn = onDrawn }
    }
    func set(page: PageInfo, content: PageContent, images: [String: RenderedThumbnail], hiddenElementIDs: Set<UUID> = []) {
        state.withLock {
            $0.snapshot = (page, content, images, hiddenElementIDs)
            $0.generation += 1
        }
    }
    func setHasPendingHandoffs(_ pending: Bool) {
        state.withLock { $0.hasPendingHandoffs = pending }
    }
    /// Ends with the first tile drawn; for later ones `end()` does nothing.
    func setOpening(_ interval: Signposts.Interval) {
        state.withLock { $0.opening = interval }
    }
    func draw(_ layer: CALayer, in context: CGContext) {
        let now = state.withLock { $0 }
        guard let snap = now.snapshot else { return }
        let (page, content, images, hiddenElementIDs) = snap
        let rect = context.boundingBoxOfClipPath
        PageRenderer.draw(page: page, content: content, in: context,
            rect: rect, image: { images[$0]?.image },
            drawBackground: page.pdfBacking == nil, part: page.pdfBacking == nil ? .all : highlights ? .highlights : .ink, hiddenElementIDs: hiddenElementIDs)
        now.opening?.end()
        if now.hasPendingHandoffs, let onDrawn = now.onDrawn {
            DispatchQueue.main.async { MainActor.assumeIsolated { onDrawn(now.generation, rect) } }
        }
    }
}

/// The last picture of each page that was on screen (about 5 MB each), so a page that comes back (another tab, a turned
/// iPad, scrolling) shows at once instead of white paper until its tiles are drawn.
@MainActor
enum PagePictures {
    private final class Entry { let page: PageInfo, image: CGImage; init(_ page: PageInfo, _ image: CGImage) { self.page = page; self.image = image } }
    private static let cache: NSCache<NSUUID, Entry> = { let cache = NSCache<NSUUID, Entry>(); cache.totalCostLimit = 48 * 1024 * 1024; return cache }()
    /// nil when the page changed since (an edit, a merge, an undo, a turn, another paper): never an old state of it.
    static func picture(of page: PageInfo) -> CGImage? {
        cache.object(forKey: page.id as NSUUID).flatMap { $0.page == page ? $0.image : nil }
    }
    static func keep(_ image: CGImage, of page: PageInfo) { cache.setObject(Entry(page, image), forKey: page.id as NSUUID, cost: image.bytesPerRow * image.height) }
    static func clear() { cache.removeAllObjects(); papers = [] }

    /// The paper alone, for a page without a picture (a new one): it arrives with its lines, not blank until its tiles are
    /// drawn. A notebook's pages mostly share one paper, so it is drawn once.
    static func paper(of page: PageInfo) -> CGImage? {
        guard page.pdfBacking == nil else { return nil }
        if let known = papers.first(where: { $0.page.paper == page.paper && $0.page.size == page.size }) { return known.image }
        guard let image = PageRenderer.thumbnail(page: page, content: PageContent(pageID: page.id), maxPixelSize: 1000) else { return nil }
        papers = Array(([Entry(page, image)] + papers).prefix(3))
        return image
    }
    private static var papers: [Entry] = []
}

/// Platform-neutral presentation cache. All saved content is drawn by MarginCore.
@MainActor
final class CanvasLayers {
    let pdf: CATiledLayer = InkTiles()
    /// The highlights of a PDF page, multiplied with the PDF under them, so its text stays black (THE-101). Other pages
    /// draw their paper and highlights in `committed`.
    let highlights: CATiledLayer = InkTiles()
    /// Holds the ink's tiles, and above them what stands in for them for a moment (a finished stroke, a dragged selection).
    let committed = CALayer()
    /// Hidden on a PDF page without ink: see-through tiles take as much memory as the PDF's.
    private let inkTiles: CATiledLayer = InkTiles()
    let live = CALayer()
    private let tiles = TileDrawing()
    private let highlightTiles = TileDrawing(highlights: true)
    private let pdfDrawing = PDFTileDrawing(cache: .shared)
    private var previewTask: Task<Void, Never>?
    private var pictureTask: Task<Void, Never>?
    /// Under the tiles: a small picture of the page. Core Animation drops tiles it hasn't needed for a while and shows
    /// nothing in their place until they are drawn again (a bar closes, a fast scroll or pinch); that was a white flash (THE-108).
    let placeholder = CALayer()
    /// Bottom to top.
    var layers: [CALayer] { [placeholder, pdf, highlights, committed, live] }
    private var pdfURL: URL?
    /// The live stroke's last bit: from the end of what more samples can't change to the pen, plus the predicted part.
    private let tip = CAShapeLayer()
    private let trace = CAShapeLayer()
    private var shown: PageDrawing?
    private var shownImages: [String: RenderedThumbnail] = [:]
    private var previousSize: CGSize = .zero
    private var previousDisplayScale: CGFloat = 0
    /// The last screen's: for a canvas that has no window for a moment.
    var lastDisplayScale: CGFloat { previousDisplayScale > 0 ? previousDisplayScale : 2 }
    /// Incremental spatial-grid eraser session during an eraser drag (O(k) per sample; preview == commit).
    private var eraserSession: PageEditing.EraserSession?
    private var points: [StrokePoint] = []
    /// The samples the ink is drawn from: `points`, steadied like the saved stroke.
    private var ink = LiveInk()
    /// The gesture being drawn.
    private var input = StrokeInput()
    private var tool: EditorTool { input.tool }
    /// As the finished stroke will show: black is light on dark paper.
    private var color: ColorRGBA { shownInk ?? input.options.color }
    private var shownInk: ColorRGBA?
    private var width: Float { input.options.width }
    private var penStyle: PenStyle { input.options.penStyle }
    private let merged = CAShapeLayer()
    private let shapePreview = CAShapeLayer()
    var endPoint: CGPoint? { points.last.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) } }

    /// Preview only; the original samples remain available for undo at pen-up.
    func previewShape(as shape: RecognizedShape? = nil) -> RecognizedShape? {
        // Asked again where the pen rests: the last answer can be from before it got there. Along text it is straight already.
        if shape == nil, tool == .highlighter { nextLookup = 0; showStraightHighlight() }
        guard tool == .pen || tool == .highlighter, textLines == nil,
              let shape = shape ?? (tool == .highlighter ? ShapeRecognizer.recognizeHighlight(points) : ShapeRecognizer.recognize(points)) else { return nil }
        let original = Stroke(tool: tool == .pen ? .pen : .highlighter, color: color, width: width, points: points, penStyle: penStyle)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        showInstead([ShapeRecognizer.cleanStroke(original, as: shape)])
        CATransaction.commit()
        return shape
    }

    /// A short glow around the shape a hold just made, so the change is seen as one. Reduce Motion keeps it: nothing moves.
    func pulseShape() {
        shapePreview.shadowColor = ColorRGBA.marginAccent.cgColor
        shapePreview.shadowOffset = .zero
        shapePreview.shadowRadius = 5
        let glow = CABasicAnimation(keyPath: "shadowOpacity")
        glow.fromValue = 1
        glow.toValue = 0
        glow.duration = 0.45
        shapePreview.add(glow, forKey: "pulse")
    }

    /// Hides the ink as drawn, until the next samples, and shows what it becomes.
    private func showInstead(_ strokes: [Stroke]) {
        live.sublayers?.forEach { $0.isHidden = true }
        let path = CGMutablePath()
        for stroke in strokes { path.addPath(StrokeGeometry.path(for: stroke)) }
        shapePreview.path = path
        shapePreview.fillColor = ColorRGBA(r: color.r, g: color.g, b: color.b).cgColor
        shapePreview.isHidden = false
        live.addSublayer(shapePreview)
    }

    /// The highlight shows while it is drawn as it will be saved: along the lines of a PDF's text, or ruler-straight.
    private func showStraightHighlight() {
        if let textHighlight, CACurrentMediaTime() >= nextLookup {
            let start = CACurrentMediaTime()
            textLines = textHighlight(points)
            let end = CACurrentMediaTime()
            nextLookup = end + 3 * (end - start)   // on a page where it is slow, most of the time stays free for the ink
        }
        if let textLines {
            showInstead(textLines)
        } else if input.options.highlighterMode == .straight, points.count > 1 {
            showInstead([Stroke(tool: .highlighter, color: color, width: width, points: StrokeGeometry.straightened(points), penStyle: penStyle)])
        }
    }

    /// Detail levels for both tile layers: 2^bias is the most a tile is magnified over the layer's own scale (page
    /// points x screen scale). The layer's transform holds fit width x zoom, which at 800 % reaches about 8 x 2.3 = 18 on
    /// a 13-inch iPad and 8 x 4.2 = 34 on a full-width 5K Mac window, so 2^7 = 128 leaves room for narrow pages.
    /// The QuartzCore header counts the magnified levels inside `levelsOfDetail`, so it is bias + 1 (1x up to 128x);
    /// the old pair (1 level, bias 5) left that ambiguous. Tiles are drawn at the zoomed scale, never upscaled, and the
    /// PDF tile delegate renders at the context's own scale. Memory stays bounded: tiles are 512 px and only the
    /// visible ones are drawn, so a screenful at 800 % is about as many tiles as at 100 % (ADR-028).
    static let detailBias = 7

    init() {
        pdf.delegate = pdfDrawing
        pdf.tileSize = CGSize(width: 512, height: 512)
        pdf.levelsOfDetail = Self.detailBias + 1
        pdf.levelsOfDetailBias = Self.detailBias
        for (layer, drawing) in [(inkTiles, tiles), (highlights, highlightTiles)] {
            layer.delegate = drawing
            layer.tileSize = CGSize(width: 512, height: 512)
            layer.levelsOfDetail = Self.detailBias + 1
            layer.levelsOfDetailBias = Self.detailBias
            layer.contentsScale = 2
            drawing.setOnDrawn { [weak self, weak drawing] generation, rect in if let drawing { self?.tilesDrew(drawing, generation, rect) } }
        }
        inkTiles.isHidden = true
        highlights.isHidden = true
        live.allowsGroupOpacity = true
        trace.fillColor = nil
        trace.strokeColor = ColorRGBA.inkBlue.cgColor
        trace.lineWidth = 1.5
        trace.lineDashPattern = [5, 3]
        committed.addSublayer(inkTiles)
        committed.addSublayer(trace)
    }

    /// Finished strokes stay on screen until the tiles showing them have drawn, so pen-up never blinks.
    /// `waiting`: the tile layers that still have to draw it, each with its content that includes the stroke (nil until
    /// the document update arrives) and how much of the stroke's box its tiles have covered since.
    private struct Handoff {
        let layer: CALayer
        let bounds: CGRect
        var waiting: [(tiles: TileDrawing, generation: Int?, cover: TileCover)]
        init(layer: CALayer, bounds: CGRect, page: CGRect, waiting: [TileDrawing]) {
            self.layer = layer; self.bounds = bounds
            self.waiting = waiting.map { ($0, nil, TileCover(bounds, on: page)) }
        }
    }
    private var handoffs: [Handoff] = []
    private var handoffDrop: DispatchWorkItem?
    private var partDrop: DispatchWorkItem?

    private func tilesDrew(_ drawing: TileDrawing, _ generation: Int, _ rect: CGRect) {
        for i in handoffs.indices {
            for j in handoffs[i].waiting.indices where handoffs[i].waiting[j].tiles === drawing && (handoffs[i].waiting[j].generation ?? .max) <= generation {
                handoffs[i].waiting[j].cover.add(rect)
            }
        }
        // Kept short because translucent ink (pencil, highlighter) shows double while both are up.
        let done = handoffs.filter { $0.waiting.allSatisfy(\.cover.isComplete) }.map(\.layer)
        if !done.isEmpty { drop(done, after: 0.035, &handoffDrop) }
        // Zoomed in, a stroke crosses several tiles, and dropped at the first one it would vanish and come back in pieces.
        // The tiles of a part off the screen are never drawn, so after a pause it goes all the same.
        let begun = handoffs.filter { $0.waiting.allSatisfy(\.cover.isBegun) }.map(\.layer)
        if begun.count > done.count { drop(begun, after: 0.2, &partDrop) }
    }
    /// A tile layer with nothing to show draws no tiles, so no held stroke may wait for them.
    private func stopWaitingForHiddenTiles() {
        guard !handoffs.isEmpty else { return }
        for i in handoffs.indices {
            handoffs[i].waiting.removeAll { $0.generation != nil && ($0.tiles === tiles ? inkTiles : highlights).isHidden }
        }
        let done = handoffs.filter { $0.waiting.allSatisfy(\.cover.isComplete) }.map(\.layer)   // also when none is left
        if !done.isEmpty { drop(done, after: 0.035, &handoffDrop) }
    }
    private func drop(_ layers: [CALayer], after seconds: Double, _ item: inout DispatchWorkItem?) {
        item?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.dropHandoffs(layers) } }
        item = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    // MARK: A selection being dragged (THE-136)

    /// The picture of the dragged selection, above the tiles, which leave those elements out meanwhile.
    private var lifted: (elements: [CanvasElement], layer: CALayer, frame: CGRect)?

    /// Call before `update`. Letting go (nil) comes with the page's new content: the picture then stays until the tiles
    /// have drawn that, like a finished stroke, so nothing blinks.
    func setLift(_ lift: SelectionLift?, page: PageInfo, images: [String: RenderedThumbnail], scale: CGFloat) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let lift else {
            guard let old = lifted else { return }
            lifted = nil
            handoffs.append(Handoff(layer: old.layer, bounds: old.layer.frame.union(old.frame), page: committed.bounds, waiting: [tiles, highlightTiles]))
            for drawing in [tiles, highlightTiles] { drawing.setHasPendingHandoffs(true) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                MainActor.assumeIsolated { self?.dropHandoffs([old.layer]) }
            }
            return
        }
        if lifted?.elements != lift.elements {
            lifted?.layer.removeFromSuperlayer()
            let frame = lift.elements.reduce(CGRect.null) { $0.union($1.bounds) }.insetBy(dx: -4, dy: -4)
            let layer = CALayer()
            layer.anchorPoint = .zero
            layer.bounds = CGRect(origin: .zero, size: frame.size)
            layer.contents = PageRenderer.picture(of: lift.elements, on: page, area: frame, scale: scale, image: { images[$0]?.image })
            committed.insertSublayer(layer, below: trace)
            lifted = (lift.elements, layer, frame)
        }
        guard let lifted else { return }
        // The transform is about the page's corner, the layer's about its own.
        lifted.layer.position = lifted.frame.origin.applying(lift.transform)
        lifted.layer.setAffineTransform(CGAffineTransform(scaleX: lift.transform.a, y: lift.transform.d))
    }

    private func dropHandoffs(_ layers: [CALayer]) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for layer in layers { layer.removeFromSuperlayer() }
        handoffs.removeAll { entry in layers.contains { $0 === entry.layer } }
        for drawing in [tiles, highlightTiles] { drawing.setHasPendingHandoffs(handoffs.contains { $0.waiting.contains { $0.tiles === drawing } }) }
    }

    /// Moves the visible live ink into a layer above the tiles. Shared layers are copied, since the next stroke reuses them.
    private func holdLiveInk() {
        let pieces = (live.sublayers ?? []).compactMap { $0 as? CAShapeLayer }.filter { !$0.isHidden }
        guard !pieces.isEmpty else { return }
        let bounds = pieces.reduce(CGRect.null) { box, piece in
            guard let path = piece.path else { return box }
            return box.union(path.boundingBoxOfPath.offsetBy(dx: piece.frame.minX, dy: piece.frame.minY))
        }
        let hold = CALayer()
        hold.frame = committed.bounds
        hold.opacity = live.opacity
        hold.compositingFilter = live.compositingFilter
        hold.allowsGroupOpacity = true
        for piece in pieces {
            if piece === merged || piece === shapePreview || piece === tip {
                let copy = CAShapeLayer()
                copy.frame = piece.frame; copy.path = piece.path; copy.fillColor = piece.fillColor
                hold.addSublayer(copy)
            } else { hold.addSublayer(piece) }
        }
        committed.insertSublayer(hold, below: trace)
        // On a PDF page a highlight can be in both: with the ink where it lies on a photo or sticky note.
        let waiting = tool == .highlighter && shown?.page.pdfBacking != nil ? [tiles, highlightTiles] : [tiles]
        handoffs.append(Handoff(layer: hold, bounds: bounds, page: committed.bounds, waiting: waiting))
        for drawing in waiting { drawing.setHasPendingHandoffs(true) }
        // Safety net when the stroke is dropped and no redraw follows.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated { self?.dropHandoffs([hold]) }
        }
    }

    /// The text box that was just closed: its editor is gone at once, the tiles still have to draw it.
    private func holdText(_ elements: [CanvasElement], page: PageInfo, images: [String: RenderedThumbnail], scale: CGFloat) {
        let frame = elements.reduce(CGRect.null) { $0.union($1.bounds) }.insetBy(dx: -4, dy: -4)
        guard let picture = PageRenderer.picture(of: elements, on: page, area: frame, scale: scale, image: { images[$0]?.image }) else { return }
        let hold = CALayer()
        hold.frame = frame
        hold.contents = picture
        committed.insertSublayer(hold, below: trace)
        handoffs.append(Handoff(layer: hold, bounds: frame, page: committed.bounds, waiting: [tiles]))
        tiles.setHasPendingHandoffs(true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated { self?.dropHandoffs([hold]) }
        }
    }

    /// "notebook.open" ends with this canvas's first tile: the PDF's on a PDF page, since its ink tiles are see-through.
    func endOnFirstTile(_ opening: Signposts.Interval, pdf: Bool) {
        if pdf { pdfDrawing.setOpening(opening) } else { tiles.setOpening(opening) }
    }

    private static func changedImages(_ new: [String: RenderedThumbnail], _ old: [String: RenderedThumbnail]) -> Set<String> {
        Set(new.keys).union(old.keys).filter { new[$0]?.image !== old[$0]?.image }
    }

    func update(page: PageInfo, snapshot: PageSnapshot, images: [String: RenderedThumbnail], size: CGSize, displayScale: CGFloat, pdfURL: URL?, renderer: PDFPageRenderer, hiddenElementIDs: Set<UUID> = []) {
        let timing = Signposts.begin("ui.canvas.update")
        defer { timing?.end() }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let pageRect = CGRect(x: 0, y: 0, width: page.size.width, height: page.size.height)
        if size != previousSize || shown?.page.size != page.size || displayScale != previousDisplayScale {
            for layer in layers {
                layer.bounds = pageRect
                layer.anchorPoint = .zero
                layer.position = .zero
                layer.setAffineTransform(CGAffineTransform(scaleX: size.width / pageRect.width, y: size.height / pageRect.height))
            }
            inkTiles.anchorPoint = .zero
            inkTiles.position = .zero
            inkTiles.bounds = pageRect
            // Tiling follows the layer's transform at native screen resolution, including
            // zoom. Each worker bitmap is 512 px, rather than a page-sized zoom bitmap.
            inkTiles.contentsScale = displayScale
            highlights.contentsScale = displayScale
            pdf.contentsScale = displayScale
            if previousDisplayScale != 0, displayScale != previousDisplayScale { dropTiles(hasPDF: page.pdfBacking != nil) }
            previousSize = size
            previousDisplayScale = displayScale
        }
        if self.pdfURL != pdfURL || shown?.page.pdfBacking != page.pdfBacking {
            self.pdfURL = pdfURL
            previewTask?.cancel()
            placeholder.contents = PagePictures.picture(of: page)
            pdfDrawing.set(ref: page.pdfBacking, url: pdfURL, renderer: renderer)
            pdf.setNeedsDisplay()
            if let ref = page.pdfBacking, let pdfURL {
                previewTask = Task { [weak self] in
                    let result = await Task.detached(priority: .userInitiated) {
                        RenderedThumbnail(image: try? renderer.placeholder(ref, assetURL: pdfURL))
                    }.value
                    guard !Task.isCancelled else { return }
                    self?.updateHighlightBlend()   // now it is known whether the page is dark
                    // The placeholder sits behind the tile layer, never over finished tiles. A picture with the ink stays.
                    if let self, self.placeholder.contents == nil { self.placeholder.contents = result.image }
                }
            }
        }
        // A new canvas, or a page that was turned.
        if shown?.page.size != page.size { placeholder.contents = PagePictures.picture(of: page) ?? PagePictures.paper(of: page) }
        let drawing = PageDrawing(page: page, snapshot: snapshot, hiddenElementIDs: hiddenElementIDs)
        let old = shown
        let area: CGRect?
        if let old { area = drawing.redrawArea(after: old, changedImages: Self.changedImages(images, shownImages)) } else { area = pageRect }
        // Always kept, also when nothing is drawn: the next edit's area counts from this revision.
        shown = drawing
        shownImages = images
        updateHighlightBlend()
        // The page changed during an eraser drag (sync, another window, an undo): the same drag on the new ink, as pen-up will save it.
        let session = eraserSession?.restarted(on: snapshot.content.elements)
        let restarted = session !== eraserSession
        eraserSession = session
        guard let area else { return }
        // A dragged selection comes back too, but it has its own picture (`setLift`).
        if let shownAgain = old?.hiddenElementIDs.subtracting(hiddenElementIDs), !shownAgain.isEmpty, !handoffs.contains(where: { $0.waiting.contains { $0.generation == nil } }) {
            let closed = snapshot.content.elements.filter { if case .text = $0 { shownAgain.contains($0.id) } else { false } }
            if !closed.isEmpty { holdText(closed, page: page, images: images, scale: displayScale * size.width / max(1, page.size.width)) }
        }
        var content = snapshot.content
        // Nothing that lands during an eraser drag may bring the ink erased so far back.
        if let eraserSession { content.elements = eraserSession.previewElements() }
        drawTiles(drawing, content: content, in: restarted ? pageRect : area)
        // Only the update that redraws a held stroke's area can retire it (not an unrelated sync edit).
        for i in handoffs.indices where area.intersects(handoffs[i].bounds) {
            for j in handoffs[i].waiting.indices where handoffs[i].waiting[j].generation == nil {
                handoffs[i].waiting[j].generation = handoffs[i].waiting[j].tiles.latest
            }
        }
        stopWaitingForHiddenTiles()
        updatePicture(Picture(page: page, content: content, images: images, pdfURL: pdfURL, renderer: renderer, complete: snapshot.revision != nil))
    }

    /// Tiles drawn for one screen scale show at the wrong size in another: twice as large when a Mac window comes to a
    /// screen that isn't Retina. A hidden layer has none, nor has the PDF's on a page without one.
    private func dropTiles(hasPDF: Bool) {
        for case let layer as InkTiles in layers + (committed.sublayers ?? []) where !layer.isHidden && (hasPDF || layer !== pdf) {
            layer.contents = nil
            layer.setNeedsDisplay()
        }
    }

    /// Highlights darken light paper and lighten dark paper, like `PageRenderer`.
    private var highlightBlend: String { shown?.page.hasDarkPaper == true ? "screenBlendMode" : "multiplyBlendMode" }
    private func updateHighlightBlend() {
        guard highlights.compositingFilter as? String != highlightBlend else { return }
        highlights.compositingFilter = highlightBlend
        if !highlights.isHidden { highlights.setNeedsDisplay() }
        if !inkTiles.isHidden { inkTiles.setNeedsDisplay() }   // black ink shows light on a dark page
    }

    /// Draws `content` instead of the page's own in `area`; nil = everywhere.
    private func drawTiles(_ drawing: PageDrawing, content: PageContent, in area: CGRect?) {
        /// Hidden, a layer takes no memory for its tiles.
        func draw(_ layer: CATiledLayer, _ tiles: TileDrawing, hidden: Bool) {
            let wasHidden = layer.isHidden
            layer.isHidden = hidden
            guard !hidden else { if !wasHidden { layer.contents = nil }; return }
            tiles.set(page: drawing.page, content: content, images: shownImages, hiddenElementIDs: drawing.hiddenElementIDs)
            if let area, !wasHidden { layer.setNeedsDisplay(area) } else { layer.setNeedsDisplay() }
        }
        let parts = drawing.page.pdfBacking == nil ? (highlights: false, ink: true) : content.partsOverPDF
        draw(inkTiles, tiles, hidden: !parts.ink)
        draw(highlights, highlightTiles, hidden: !parts.highlights)
    }

    /// What `placeholder` is drawn from. `complete`: all of the page, not the strokes up to a moment of a recording.
    private struct Picture: Sendable {
        let page: PageInfo, content: PageContent, images: [String: RenderedThumbnail]
        let pdfURL: URL?, renderer: PDFPageRenderer, complete: Bool

        /// nil on a PDF page whose file can't be read: its ink tiles are see-through, so a picture with white paper would show under them.
        func draw() -> CGImage? {
            var file: CGPDFDocument?
            if let ref = page.pdfBacking {
                file = pdfURL.flatMap { try? renderer.document(ref.assetID, at: $0) }
                if file == nil { return nil }
            }
            return PageRenderer.thumbnail(page: page, content: content, maxPixelSize: 1400, image: { images[$0]?.image }, pdf: { _ in file })
        }
    }
    private var nextPicture: Picture?

    /// Draws `placeholder` again once the page has been still for a moment, off the main thread and one at a time.
    private func updatePicture(_ picture: Picture) {
        // An open text box or a dragged selection is hidden in the tiles; the picture waits until it is part of the page again.
        guard shown?.hiddenElementIDs.isEmpty != false else { nextPicture = nil; return }
        nextPicture = picture
        guard pictureTask == nil else { return }
        pictureTask = Task { [weak self] in
            defer { self?.pictureTask = nil }
            while let picture = self?.nextPicture {
                self?.nextPicture = nil
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                if self?.nextPicture != nil { continue }   // still being written on
                let drawn = await Task.detached(priority: .utility) { RenderedThumbnail(image: picture.draw()) }.value
                guard !Task.isCancelled, let self else { return }
                guard nextPicture == nil, let image = drawn.image else { continue }
                CATransaction.begin(); CATransaction.setDisableActions(true)
                placeholder.contents = image
                CATransaction.commit()
                if picture.complete { PagePictures.keep(image, of: picture.page) }
            }
        }
    }

    /// Eraser drag: incrementally hides (or, for the pixel eraser, cuts) strokes under the new samples via
    /// `PageEditing.EraserSession` (O(k) per sample via uniform grid index; preview == commit).
    private func eraseLive(_ samples: [StrokePoint]) {
        guard let session = eraserSession, let shown else { return }
        let timing = Signposts.begin("ink.erase")
        defer { timing?.end() }
        let dirty = session.advance(with: samples.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) })
        guard !dirty.isNull else { return }
        var content = shown.snapshot.content
        content.elements = session.previewElements()
        drawTiles(shown, content: content, in: dirty.insetBy(dx: -2, dy: -2))
        stopWaitingForHiddenTiles()
    }

    /// The strokes a highlight becomes on the lines of the PDF's text; nil when it isn't along text. Only while one is drawn.
    private var textHighlight: (([StrokePoint]) -> [Stroke]?)?
    private var textLines: [Stroke]?
    private var nextLookup: CFTimeInterval = 0

    func releasePDF() {
        previewTask?.cancel()
        pictureTask?.cancel(); nextPicture = nil
        placeholder.contents = nil
        pdfDrawing.clear()
    }

    func begin(_ input: StrokeInput, textHighlight: (([StrokePoint]) -> [Stroke]?)? = nil) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        cancel()
        self.input = input
        self.textHighlight = textHighlight
        if tool == .eraser, let elements = shown?.snapshot.content.elements {
            eraserSession = PageEditing.EraserSession(elements: elements, radius: CGFloat(width), pixelEraser: input.options.eraserMode == .partial,
                                                      eraseHighlighterOnly: input.options.eraseHighlighterOnly)
        } else {
            eraserSession = nil
        }
        live.opacity = tool == .highlighter ? min(0.5, Float(color.a) / 255) : Float(color.a) / 255 * (tool == .pencil ? 0.85 : 1)
        live.compositingFilter = tool == .highlighter ? highlightBlend : nil
    }

    func append(_ new: [StrokePoint], predictions: [StrokePoint] = []) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let first = new.first else { return }
        if points.isEmpty, tool == .pen || tool == .pencil || tool == .shapes, let shown {
            shownInk = shown.page.shownInk(input.options.color, at: CGPoint(x: CGFloat(first.x), y: CGFloat(first.y)), over: shown.snapshot.content.elements)
        }
        shapePreview.removeFromSuperlayer()
        live.sublayers?.forEach { $0.isHidden = false }
        points.append(contentsOf: new)
        if tool == .laser {
            // Each short segment fades independently, removed via CATransaction completion (no per-event Task).
            let tail = input.laserLine ? Array(points.suffix(new.count + 1)) : Array(points.suffix(1))
            let pointer = CAShapeLayer()
            pointer.path = StrokeGeometry.path(for: Stroke(tool: .pen, color: .inkRed, width: input.laserLine ? 3 : 8, points: tail))
            pointer.fillColor = ColorRGBA.inkRed.cgColor
            pointer.shadowColor = ColorRGBA.inkRed.cgColor
            pointer.shadowOpacity = 1; pointer.shadowRadius = 5; pointer.shadowOffset = .zero
            live.addSublayer(pointer)
            CATransaction.begin()
            CATransaction.setCompletionBlock { pointer.removeFromSuperlayer() }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1; fade.toValue = 0; fade.duration = 1
            pointer.opacity = 0
            pointer.add(fade, forKey: "fade")
            CATransaction.commit()
            // A pointer never needs a growing copy of the gesture.
            points = Array(points.suffix(1))
        } else if tool == .shapes, let first = points.first, let last = points.last {
            let stroke = input.drawnShape.stroke(from: CGPoint(x: Double(first.x), y: Double(first.y)), to: CGPoint(x: Double(last.x), y: Double(last.y)), color: color, width: width)
            shapePreview.path = StrokeGeometry.path(for: stroke)
            shapePreview.fillColor = color.cgColor
            live.addSublayer(shapePreview)
        } else if tool == .pen || tool == .pencil || tool == .highlighter {
            let inkTool: InkTool = tool == .highlighter ? .highlighter : tool == .pencil ? .pencil : .pen
            let drawn = ink.settled.count
            ink.add(new)
            let settled = ink.settled
            let fill = ColorRGBA(r: color.r, g: color.g, b: color.b).cgColor
            // The highlighter's flat ends would leave hairlines between the pieces: each starts one sample early.
            let overlap = tool == .highlighter ? 3 : 2
            if settled.count > max(drawn, 1) {
                let piece = settled[max(0, drawn - overlap)...]
                // Each immutable piece paints only its small dirty rectangle. The container
                // applies opacity once, so translucent segment overlaps do not get darker.
                let dirty = StrokeGeometry.dirtyRect(points: piece, width: width)
                let layer = CAShapeLayer()
                var shift = CGAffineTransform(translationX: -dirty.minX, y: -dirty.minY)
                layer.path = StrokeGeometry.segmentPath(points: piece, tool: inkTool, width: width, penStyle: penStyle, settled: true).copy(using: &shift)
                layer.frame = dirty
                layer.fillColor = fill
                live.addSublayer(layer)
            }
            tip.removeFromSuperlayer()
            // From where the settled part ends. The element in front only makes it a slice that doesn't start the stroke.
            let starts = settled.count <= overlap
            let tail = (starts ? [] : [settled[0]]) + settled.suffix(overlap) + ink.tail(predicted: predictions)
            tip.path = StrokeGeometry.segmentPath(points: starts ? tail[...] : tail[1...], tool: inkTool, width: width, penStyle: penStyle)
            tip.fillColor = fill
            live.addSublayer(tip)
            if (live.sublayers?.count ?? 0) > 66 {
                // Bound the layer count during long strokes; keep the newest tail.
                let older = (live.sublayers ?? []).compactMap { $0 as? CAShapeLayer }.filter { $0 !== tip && $0 !== merged }
                let path = CGMutablePath()
                if let existing = merged.path { path.addPath(existing) }
                for piece in older {
                    if let p = piece.path { path.addPath(p, transform: CGAffineTransform(translationX: piece.frame.minX, y: piece.frame.minY)) }
                    piece.removeFromSuperlayer()
                }
                merged.path = path
                merged.fillColor = fill
                live.insertSublayer(merged, at: 0)
            }
            if tool == .highlighter { showStraightHighlight() }
        } else if tool == .eraser {
            eraseLive(new)
            // The eraser shows only its footprint (radius = width, as the hit test uses), never a dashed outline.
            trace.lineDashPattern = nil
            trace.lineWidth = 1
            trace.strokeColor = CGColor(gray: 0.45, alpha: 0.6)
            trace.fillColor = CGColor(gray: 0.5, alpha: 0.12)
            if let last = points.last {
                let r = CGFloat(width)
                trace.path = CGPath(ellipseIn: CGRect(x: CGFloat(last.x) - r, y: CGFloat(last.y) - r, width: r * 2, height: r * 2), transform: nil)
            }
        } else {
            let path = CGMutablePath()
            if let first = points.first { path.move(to: CGPoint(x: CGFloat(first.x), y: CGFloat(first.y))) }
            for point in points.dropFirst() { path.addLine(to: CGPoint(x: CGFloat(point.x), y: CGFloat(point.y))) }
            trace.lineDashPattern = [5, 3]
            trace.lineWidth = 1.5
            // N3: the lasso path and box use the V3.5 accent; other traces keep ink blue.
            trace.strokeColor = (tool == .lasso ? ColorRGBA.marginAccent : ColorRGBA.inkBlue).cgColor
            trace.fillColor = nil
            if tool == .lasso, input.rectangularLasso, let first = points.first, let last = points.last {
                trace.path = CGPath(rect: CGRect(x: CGFloat(min(first.x, last.x)), y: CGFloat(min(first.y, last.y)), width: CGFloat(abs(last.x - first.x)), height: CGFloat(abs(last.y - first.y))), transform: nil)
            } else { trace.path = path }
        }
    }

    /// The gesture's samples and, for the eraser, what it showed erased, so the save needs no second hit test.
    func finish() -> (points: [StrokePoint], erased: PageEditing.EraserSession?) {
        if tool == .laser { points = []; return ([], nil) }
        let result = points
        if [.pen, .pencil, .highlighter, .shapes].contains(tool) {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            holdLiveInk()
            CATransaction.commit()
        }
        let erased = eraserSession
        eraserSession = nil
        cancel(); return (result, erased)
    }
    func cancel() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if eraserSession != nil, let shown {
            // Cancelled eraser drag: show everything it hid again.
            eraserSession = nil
            drawTiles(shown, content: shown.snapshot.content, in: nil)
        }
        points.removeAll(keepingCapacity: true); ink = LiveInk(); shownInk = nil
        textHighlight = nil; textLines = nil; nextLookup = 0
        live.sublayers?.forEach { $0.removeFromSuperlayer() }
        // A shape preview hid them; the next stroke uses them again.
        tip.isHidden = false; merged.isHidden = false
        trace.path = nil
        merged.path = nil
    }
}
