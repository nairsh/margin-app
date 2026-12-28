import MarginCore
import SwiftUI

extension PageContent {
    var canvasDescription: String {
        let images = elements.compactMap { element -> ImageElement? in
            if case .image(let image) = element { return image }; return nil
        }
        let imageDescription = images.last.map { "; images=\(images.count); lastImage=\($0.frame.coordinateDescription)" } ?? ""
        let texts = elements.compactMap { element -> TextElement? in
            if case .text(let text) = element { return text }; return nil
        }
        let textDescription = texts.last.map { "; texts=\(texts.count); lastText=\($0.text)" } ?? ""
        let last = elements.reversed().compactMap { element -> Stroke? in
            if case .stroke(let stroke) = element { return stroke }; return nil
        }.first
        guard let last else { return "\(elements.count) elements\(imageDescription)\(textDescription)" }
        return "\(elements.count) elements; lastStroke=\(last.bounds.coordinateDescription); colour=\(last.color.r),\(last.color.g),\(last.color.b); width=\(last.width); timed=\(last.startedAt != nil); samples=\(last.points.count)\(last.lineStyle == .solid ? "" : "; line=\(last.lineStyle.rawValue)")\(TestHooks.current.strokePoints ? "; points=" + last.points.map { String(format: "%.1f,%.1f,%.2f", $0.x, $0.y, $0.timeOffset) }.joined(separator: " ") : "")\(imageDescription)\(textDescription)"
    }
}

extension CGRect {
    var coordinateDescription: String { String(format: "%.1f,%.1f,%.1f,%.1f", minX, minY, width, height) }
}

/// The selection while it is dragged or resized: drawn once as a picture that follows the finger (THE-136).
struct SelectionLift: Equatable {
    let elements: [CanvasElement]
    let ids: Set<UUID>
    /// From where the elements are saved to where they show, in page points.
    var transform = CGAffineTransform.identity
    /// Let go: the page's revision with the change in it. The picture stays until the canvas shows that one.
    var landsAt: UInt64?

    init(_ elements: [CanvasElement]) {
        self.elements = elements
        ids = Set(elements.map(\.id))
    }

    /// nil once `revision` is on screen.
    func showing(over revision: UInt64?) -> SelectionLift? {
        guard let landsAt else { return self }
        return revision.map { $0 < landsAt } == true ? self : nil
    }
}

/// One page's canvas: a `TouchCanvas` on iOS, a `MouseCanvas` on the Mac.
@MainActor
struct PlatformCanvas {
    let page: PageInfo
    let snapshot: PageSnapshot
    var content: PageContent { snapshot.content }
    let images: [String: RenderedThumbnail]
    let pdfURL: URL?
    let pdfRenderer: PDFPageRenderer
    let input: StrokeInput
    let drawWithFinger: Bool
    let activity: (Bool) -> Void
    let fitWidth: () -> Void
    /// What a highlight with these points becomes on the text of this PDF page; nil when it doesn't follow text.
    let textHighlight: (([StrokePoint]) -> [Stroke]?)?
    let finish: (FinishedStroke) -> Void
    let tapText: (CGPoint) -> Void
    /// iOS only (Mac clicks reach `finish`): a finger tap (page points) while finger drawing is off, when the canvas
    /// ignores fingers: spelling underlines, lines and shapes.
    let fingerTap: (CGPoint) -> Void
    /// iOS only: whether a finger touch starting here (page points) is on a spelling underline, a line or a shape. Only those reach
    /// `fingerTap`, so a finger drag elsewhere goes straight to the scroll view.
    let fingerTapTarget: (CGPoint) -> Bool
    /// iOS only, under the same conditions: whether a finger that starts here (page points) drags the tapped line instead of
    /// scrolling, and how far it is dragged (nil: the drag was cut off).
    let fingerDragTarget: (CGPoint) -> Bool
    let fingerDrag: (_ by: CGPoint?, _ ended: Bool) -> Void
    /// iOS only: a finger held still on the page (page points).
    let openMenu: (CGPoint) -> Void
    /// VoiceOver: "Page 3 of 30", the OCR and PDF words on the page, and a page turn that returns what to announce.
    let pageLabel: String
    let pageText: String
    let turnPage: (Int) -> String?
    /// iOS only: VoiceOver turned to this page, so move the VoiceOver cursor here once, then call `focusTaken`. On the
    /// Mac the turn is announced and the next turn counts from the page on screen.
    let takeFocus: Bool
    let focusTaken: () -> Void
    /// The open text box, which its editor shows instead of the tiles.
    let editingTextID: UUID?
    /// The selection under the finger.
    let lift: SelectionLift?
    /// Left out of the tiles, without copying `content.elements`.
    private var hiddenElementIDs: Set<UUID> {
        guard let editingTextID else { return lift?.ids ?? [] }
        return (lift?.ids ?? []).union([editingTextID])
    }
    /// The notebook is being opened: ends with this canvas's first tile.
    let opening: Signposts.Interval?

    /// Built when VoiceOver or a UI test asks, not on every update: it walks all of the page's elements.
    var accessibilityValue: String {
        TestHooks.current.debugValues
            ? content.canvasDescription + "; paper=\(page.paper.pattern.rawValue); size=\(page.size.width)x\(page.size.height)"
            : content.spokenDescription(words: pageText, pdf: page.pdfBacking != nil)
    }

    func needsRedraw(after previous: PlatformCanvas?) -> Bool {
        guard let previous else { return true }
        return previous.page != page
            || previous.snapshot.revision != snapshot.revision
            || previous.hiddenElementIDs != hiddenElementIDs
            || previous.pdfURL != pdfURL
            || previous.images.count != images.count
            || previous.content != content
    }

    func draw(in drawing: CanvasLayers, size: CGSize, displayScale: CGFloat) {
        drawing.update(page: page, snapshot: snapshot, images: images, size: size, displayScale: displayScale,
                       pdfURL: pdfURL, renderer: pdfRenderer, hiddenElementIDs: hiddenElementIDs)
    }

    /// Before `draw`: a drag moves only this, not the tiles.
    func showLift(in drawing: CanvasLayers, after previous: PlatformCanvas?, size: CGSize, displayScale: CGFloat) {
        guard lift != previous?.lift else { return }
        drawing.setLift(lift, page: page, images: images, scale: displayScale * size.width / max(1, page.size.width))
    }

    /// A point in a view of this size, in page points.
    func pagePoint(_ point: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: point.x * page.size.width / max(size.width, 1), y: point.y * page.size.height / max(size.height, 1))
    }
}

#if os(iOS)
import UIKit

extension PlatformCanvas: UIViewRepresentable {
    func makeUIView(context: Context) -> TouchCanvas { TouchCanvas() }
    func updateUIView(_ view: TouchCanvas, context: Context) { view.configure(self) }
    static func dismantleUIView(_ view: TouchCanvas, coordinator: ()) { view.releasePDF() }
    /// Fingers draw when the user chose so, or when the tool places something with a tap.
    fileprivate var fingersDraw: Bool { drawWithFinger || [.text, .sticky, .laser].contains(input.tool) }
}

final class TouchCanvas: UIView, UIGestureRecognizerDelegate {
    private let gesture = StrokeGesture()
    private var drawing: CanvasLayers { gesture.drawing }
    private var config: PlatformCanvas?
    /// The page the Pencil is writing on, in any window.
    private(set) static weak var pencilCanvas: TouchCanvas?
    private static var pencilLifted: TimeInterval = 0
    /// The page a Pencil or a finger is writing on.
    private static weak var canvasInUse: TouchCanvas?
    static func isWriting(in scroll: UIScrollView) -> Bool { canvasInUse?.enclosingScrollView === scroll }
    private var activeTouch: UITouch? {
        didSet {
            if oldValue?.type == .pencil { Self.pencilLifted = ProcessInfo.processInfo.systemUptime }
            if activeTouch?.type == .pencil { Self.pencilCanvas = self } else if Self.pencilCanvas === self { Self.pencilCanvas = nil }
            if activeTouch != nil { Self.canvasInUse = self; PagePlace.land(in: enclosingScrollView) } else if Self.canvasInUse === self { Self.canvasInUse = nil }
        }
    }
    /// Two taps fit the page. Off while fingers write: two short strokes in a row are a "t" or an "i", not a double tap.
    private let fit = UITapGestureRecognizer()
    private let fingerTap = UITapGestureRecognizer()
    /// Moves the tapped line while the Pencil goes on writing: only fingers, and only on the line (THE-150).
    private let fingerDrag = UIPanGestureRecognizer()
    /// Where that finger landed, in page points.
    private var fingerDragStart = CGPoint.zero
    private lazy var feedback = UICanvasFeedbackGenerator(view: self)
    /// Opens the page's menu while the Pencil draws. Fingers that draw do it in `touchesEnded`.
    private let fingerHold = UILongPressGestureRecognizer()
    private var fingerHoldStart = CGPoint.zero

    init() {
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        isOpaque = true
        for sublayer in drawing.layers { layer.addSublayer(sublayer) }
        // Felt in a Pencil Pro, and in the iPhone.
        gesture.snappedAt = { [weak self] point in
            guard let self, let config = self.gesture.canvas else { return }
            let size = config.page.size
            self.feedback.alignmentOccurred(at: CGPoint(x: point.x * self.bounds.width / size.width, y: point.y * self.bounds.height / size.height))
        }
        isAccessibilityElement = true
        accessibilityIdentifier = "pageCanvas"
        // No `.allowsDirectInteraction`: with it, a VoiceOver flick across the page would draw or erase ink.
        // Page turns use the actions below, the three-finger swipe and the rotor.
        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "Next page") { [weak self] _ in self?.turn(1) ?? false },
            UIAccessibilityCustomAction(name: "Previous page") { [weak self] _ in self?.turn(-1) ?? false },
            UIAccessibilityCustomAction(name: "Insert or paste") { [weak self] _ in
                guard let self, let config = self.config else { return false }
                config.openMenu(self.pagePoint(CGPoint(x: self.bounds.midX, y: self.bounds.midY)))
                return true
            }
        ]
        fit.addTarget(self, action: #selector(fitPage))
        fit.numberOfTapsRequired = 2
        fit.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        fit.delaysTouchesBegan = false
        fit.delaysTouchesEnded = true
        addGestureRecognizer(fit)
        fingerTap.addTarget(self, action: #selector(tapWithFinger))
        fingerTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        // Single finger, short and still (UIKit fails a tap that moves), and only on an underline or a line (the delegate):
        // never delays or cancels a scroll, a pinch or the canvas's own touches.
        fingerTap.numberOfTapsRequired = 1
        fingerTap.numberOfTouchesRequired = 1
        fingerTap.cancelsTouchesInView = false
        fingerTap.delaysTouchesBegan = false
        fingerTap.delaysTouchesEnded = false
        fingerTap.delegate = self
        fingerTap.require(toFail: fit)
        addGestureRecognizer(fingerTap)
        fingerDrag.addTarget(self, action: #selector(dragWithFinger))
        fingerDrag.allowedTouchTypes = fingerTap.allowedTouchTypes
        fingerDrag.maximumNumberOfTouches = 1
        fingerDrag.cancelsTouchesInView = false
        fingerDrag.delegate = self
        addGestureRecognizer(fingerDrag)
        fingerHold.addTarget(self, action: #selector(holdWithFinger))
        fingerHold.allowedTouchTypes = fingerTap.allowedTouchTypes
        fingerHold.minimumPressDuration = Self.holdTime
        fingerHold.cancelsTouchesInView = false
        fingerHold.delegate = self
        addGestureRecognizer(fingerHold)
    }
    /// How long, and within how many points, a finger must stay to open the page's menu.
    private static let holdTime = 0.5, holdSlack: CGFloat = 6
    /// Opens when the finger lifts, and only if it never moved: a stroke or a scroll that starts slowly stays one.
    @objc private func holdWithFinger(_ hold: UILongPressGestureRecognizer) {
        let now = hold.location(in: self)
        if hold.state == .began { fingerHoldStart = now }
        guard hold.state == .ended, hypot(now.x - fingerHoldStart.x, now.y - fingerHoldStart.y) <= Self.holdSlack, !Self.pencilIsNear else { return }
        config?.openMenu(pagePoint(now))
    }
    /// Someone is writing with the Pencil: what rests on the page is a palm.
    private static var pencilIsNear: Bool { pencilCanvas != nil || ProcessInfo.processInfo.systemUptime - pencilLifted < 2 }
    /// A finger that draws, held where it landed: a dot nobody meant.
    private func isHold(_ touch: UITouch, on config: PlatformCanvas) -> Bool {
        touch.type == .direct && [.pen, .pencil, .highlighter, .lasso, .shapes].contains(config.input.tool)
            && gesture.offset(of: touch.timestamp) >= Float(Self.holdTime)
            && gesture.travel * bounds.width / max(1, config.page.size.width) <= Self.holdSlack
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func fitPage() { cancelStroke(); config?.fitWidth() }
    @objc private func tapWithFinger(_ tap: UITapGestureRecognizer) {
        guard let config else { return }
        config.fingerTap(config.pagePoint(tap.location(in: self), in: bounds.size))
    }
    @objc private func dragWithFinger(_ pan: UIPanGestureRecognizer) {
        guard let config else { return }
        // Not `translation`: it leaves out the way to where the drag began, and the line would trail the finger by that.
        let now = config.pagePoint(pan.location(in: self), in: bounds.size)
        let by = CGPoint(x: now.x - fingerDragStart.x, y: now.y - fingerDragStart.y)
        switch pan.state {
        case .began, .changed: config.fingerDrag(by, false)
        case .ended: config.fingerDrag(by, true)
        default: config.fingerDrag(nil, true)
        }
    }
    /// Switching a recogniser off cancels it.
    private func cancelFingerDrag() {
        guard fingerDrag.isEnabled else { return }
        fingerDrag.isEnabled = false
        fingerDrag.isEnabled = true
    }

    func configure(_ config: PlatformCanvas) {
        let prev = self.config
        self.config = config
        if prev == nil, let opening = config.opening { drawing.endOnFirstTile(opening, pdf: config.page.pdfBacking != nil) }
        fit.isEnabled = !config.fingersDraw
        // Fingers that draw (or place text) reach `finish` already.
        fingerTap.isEnabled = !config.drawWithFinger && config.input.tool != .text
        fingerDrag.isEnabled = !config.fingersDraw
        fingerHold.isEnabled = !config.fingersDraw
        if prev?.pageLabel != config.pageLabel { accessibilityLabel = config.pageLabel }
        let needsVisualUpdate = config.needsRedraw(after: prev)
        // Only the page under the VoiceOver cursor: UIKit hears of its new value. Any other is asked when the cursor gets there.
        if UIAccessibility.isVoiceOverRunning, needsVisualUpdate || prev?.pageText != config.pageText, accessibilityElementIsFocused() {
            accessibilityValue = config.accessibilityValue
        }
        if config.takeFocus {
            // After this update, so the state change doesn't land inside a SwiftUI view update.
            DispatchQueue.main.async { [weak self] in
                config.focusTaken()
                if UIAccessibility.isVoiceOverRunning, let self, self.window != nil { UIAccessibility.post(notification: .layoutChanged, argument: self) }
            }
        }
        if prev?.page.paper.backgroundColor != config.page.paper.backgroundColor {
            backgroundColor = UIColor(config.page.paper.backgroundColor.swiftUIColor)
        }
        if bounds.width > 0 { config.showLift(in: drawing, after: prev, size: bounds.size, displayScale: window?.screen.scale ?? drawing.lastDisplayScale) }
        if needsVisualUpdate {
            if bounds.width > 0 {
                config.draw(in: drawing, size: bounds.size, displayScale: window?.screen.scale ?? drawing.lastDisplayScale)
            } else {
                setNeedsLayout()
            }
        }
        if prev?.drawWithFinger != config.drawWithFinger || prev?.input.tool != config.input.tool {
            updateScrollPolicy()
        }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        if let config, bounds.width > 0 {
            config.draw(in: drawing, size: bounds.size, displayScale: window?.screen.scale ?? drawing.lastDisplayScale)
        }
        updateScrollPolicy()
    }
    func releasePDF() { drawing.releasePDF() }
    override var accessibilityValue: String? {
        get { config?.accessibilityValue }
        set { super.accessibilityValue = newValue }
    }
    private func turn(_ delta: Int) -> Bool {
        guard let message = config?.turnPage(delta) else { return false }
        UIAccessibility.post(notification: .pageScrolled, argument: message)
        return true
    }
    /// VoiceOver's three-finger swipe moves a page at a time.
    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        switch direction {
        case .down, .next: turn(1)
        case .up, .previous: turn(-1)
        default: false
        }
    }
    private var enclosingScrollView: UIScrollView? {
        var ancestor = superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView { return scroll }
            ancestor = view.superview
        }
        return nil
    }
    private func updateScrollPolicy() {
        guard let scroll = enclosingScrollView else { return }
        // A moving palm must not start a finger pan that cancels an active
        // Pencil stroke. Finger scrolling resumes as soon as the Pencil lifts.
        scroll.panGestureRecognizer.isEnabled = Self.pencilCanvas?.enclosingScrollView !== scroll
        let fingerTool = config?.input.tool == .sticky || config?.input.tool == .laser
        scroll.panGestureRecognizer.minimumNumberOfTouches = config?.drawWithFinger == true || fingerTool ? 2 : 1
        scroll.panGestureRecognizer.allowedTouchTypes = config?.drawWithFinger == true
            ? [UITouch.TouchType.direct, .pencil, .indirect].map { NSNumber(value: $0.rawValue) }
            : [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        scroll.delaysContentTouches = false
    }
    /// The first finger of a possible tap must land on something to tap; a second finger (a pinch, a two-finger
    /// tap) is let in so the one-finger tap fails.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === fingerHold {
            // Not a palm beside the Pencil, and not a finger that stops a moving page. A wide touch is a resting hand only for
            // someone who writes with a Pencil: the reported size differs between devices, and a thumb can be wide too.
            let mayBePalm = Self.pencilLifted > 0 && touch.majorRadius >= 30
            return !mayBePalm && !Self.pencilIsNear && enclosingScrollView?.isDecelerating != true && config?.fingerTapTarget(location(touch)) == false
        }
        guard gestureRecognizer === fingerTap || gestureRecognizer === fingerDrag else { return true }
        if gestureRecognizer.numberOfTouches > 0 { return true }
        guard let config else { return false }
        guard gestureRecognizer === fingerDrag else { return config.fingerTapTarget(location(touch)) }
        fingerDragStart = location(touch)
        return config.fingerDragTarget(fingerDragStart)
    }
    /// The hold never stops a scroll or a pinch that follows it.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gestureRecognizer === fingerHold
    }
    private func location(_ touch: UITouch) -> CGPoint {
        pagePoint(touch.location(in: self))
    }
    private func pagePoint(_ point: CGPoint) -> CGPoint { config?.pagePoint(point, in: bounds.size) ?? point }
    private func sample(_ touch: UITouch) -> StrokePoint {
        let input = (gesture.canvas ?? config)?.input
        let pencil = touch.type == .pencil
        // Ink from the Pencil takes the finer position (THE-144); everything else is a place on the screen.
        let draws = pencil && [.pen, .pencil, .highlighter].contains(input?.tool)
        let point = draws ? pagePoint(touch.preciseLocation(in: self)) : location(touch)
        let sensitive = input?.options.pressureSensitive ?? true
        return StrokePoint(x: Float(point.x), y: Float(point.y), pressure: pencil && sensitive && touch.maximumPossibleForce > 0 ? Float(touch.force / touch.maximumPossibleForce) : 1,
            altitude: pencil ? Float(touch.altitudeAngle) : .pi / 2,
            azimuth: pencil ? Float(touch.azimuthAngle(in: self)) : 0, timeOffset: gesture.offset(of: touch.timestamp))
    }
    /// While the Pencil writes, on this page or another, no other gesture may begin: with a resting palm it looks like a
    /// pinch, and recognising that would cancel the stroke; a palm that taps twice would jump to fit width. UIKit asks
    /// the touched view about the gestures of the views around it too. The Pencil's own tap still reaches those: it makes
    /// this split pane the active one.
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        let pencilsOwn = Self.pencilCanvas === self && gestureRecognizer.view !== self && gestureRecognizer.numberOfTouches < 2
        return (Self.pencilCanvas == nil || pencilsOwn) && super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let config else { return }
        let down = (event?.allTouches ?? touches).filter { $0.phase != .ended && $0.phase != .cancelled }
        let pencil = touches.first { $0.type == .pencil }
        // Two touches are a pinch, or the Pencil and a palm, on this page or two: neither drags the line.
        if down.count > 1 { for case let canvas as TouchCanvas in down.map(\.view) { canvas.cancelFingerDrag() } }
        switch TouchLanding(pencilDrawing: down.subtracting(touches).contains { $0.type == .pencil },
                            pencilLanded: pencil != nil,
                            fingers: config.fingersDraw ? down.filter { $0.type != .pencil }.count : 0) {
        case .ignore: return
        case .cancel: cancelStrokes(of: down); return
        case .draw: cancelStrokes(of: down)
        }
        guard let touch = pencil ?? touches.first else { return }
        activeTouch = touch
        updateScrollPolicy()
        gesture.begin(on: config, at: location(touch), time: touch.timestamp)
        gesture.add([sample(touch)])
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let activeTouch, touches.contains(activeTouch) else { return }
        let samples = samples(activeTouch, event)
        guard gesture.move(to: location(activeTouch), time: activeTouch.timestamp, samples: samples) else { return }
        gesture.add(samples, predicted: (event?.predictedTouches(for: activeTouch) ?? []).map(sample))
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let activeTouch, touches.contains(activeTouch), let config = gesture.canvas else { return }
        if isHold(activeTouch, on: config) {
            let point = location(activeTouch)
            cancelStroke()
            config.openMenu(point)
            return
        }
        if let stroke = gesture.finish(at: location(activeTouch), time: activeTouch.timestamp, lastSamples: { samples(activeTouch, event) }) {
            config.finish(stroke)
        }
        self.activeTouch = nil
        updateScrollPolicy()
        gesture.end()
    }
    private func samples(_ touch: UITouch, _ event: UIEvent?) -> [StrokePoint] {
        (event?.coalescedTouches(for: touch) ?? [touch]).map(sample)
    }
    /// Also on other pages: the palm can rest on one while the Pencil writes on the next.
    private func cancelStrokes(of touches: Set<UITouch>) {
        cancelStroke()
        for case let canvas as TouchCanvas in touches.map(\.view) where canvas !== self { canvas.cancelStroke() }
    }
    private func cancelStroke() {
        activeTouch = nil
        updateScrollPolicy()
        gesture.cancel()
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let activeTouch, touches.contains(activeTouch) { cancelStroke() }
    }
    override func didMoveToWindow() { super.didMoveToWindow(); if window == nil { cancelStroke() } }
}
#else
import AppKit

extension Notification.Name { static let marginFinishPendingClick = Notification.Name("MarginFinishPendingClick") }

extension PlatformCanvas: NSViewRepresentable {
    func makeNSView(context: Context) -> MouseCanvas { MouseCanvas() }
    func updateNSView(_ view: MouseCanvas, context: Context) { view.configure(self) }
    static func dismantleNSView(_ view: MouseCanvas, coordinator: ()) { view.releasePDF() }
}

final class MouseCanvas: NSView {
    private let gesture = StrokeGesture()
    private var drawing: CanvasLayers { gesture.drawing }
    private var config: PlatformCanvas?
    private var pendingClick: Task<Void, Never>?
    private var clickToCommit: (() -> Void)?
    private var fitting = false
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.isGeometryFlipped = true
        for sublayer in drawing.layers { layer?.addSublayer(sublayer) }
        gesture.snappedAt = { _ in NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        setAccessibilityElement(true)
        setAccessibilityIdentifier("pageCanvas")
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "Next page") { [weak self] in self?.turn(1) ?? false },
            NSAccessibilityCustomAction(name: "Previous page") { [weak self] in self?.turn(-1) ?? false }
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(flushPendingClick), name: .marginFinishPendingClick, object: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func configure(_ config: PlatformCanvas) {
        let prev = self.config
        self.config = config
        if prev == nil, let opening = config.opening { drawing.endOnFirstTile(opening, pdf: config.page.pdfBacking != nil) }
        if prev?.pageLabel != config.pageLabel { setAccessibilityLabel(config.pageLabel) }
        let needsVisualUpdate = config.needsRedraw(after: prev)
        if NSWorkspace.shared.isVoiceOverEnabled, needsVisualUpdate || prev?.pageText != config.pageText {
            NSAccessibility.post(element: self, notification: .valueChanged)
        }
        if prev?.page.paper.backgroundColor != config.page.paper.backgroundColor {
            layer?.backgroundColor = config.page.paper.backgroundColor.cgColor
        }
        if bounds.width > 0 { config.showLift(in: drawing, after: prev, size: bounds.size, displayScale: window?.backingScaleFactor ?? drawing.lastDisplayScale) }
        if needsVisualUpdate {
            if bounds.width > 0 {
                config.draw(in: drawing, size: bounds.size, displayScale: window?.backingScaleFactor ?? drawing.lastDisplayScale)
            } else {
                needsLayout = true
            }
        }
    }
    override func layout() {
        super.layout()
        if let config, bounds.width > 0 {
            config.draw(in: drawing, size: bounds.size, displayScale: window?.backingScaleFactor ?? drawing.lastDisplayScale)
        }
    }
    /// The window went to a screen with another scale.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }
    func releasePDF() { drawing.releasePDF() }
    override func accessibilityValue() -> Any? { config?.accessibilityValue }
    private func turn(_ delta: Int) -> Bool {
        guard let message = config?.turnPage(delta) else { return false }
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        return true
    }
    private func location(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return config?.pagePoint(point, in: bounds.size) ?? point
    }
    private func sample(_ event: NSEvent) -> StrokePoint {
        let p = location(event)
        let tablet = event.subtype == .tabletPoint
        let sensitive = (gesture.canvas ?? config)?.input.options.pressureSensitive ?? true
        return StrokePoint(x: Float(p.x), y: Float(p.y), pressure: tablet && sensitive ? max(0.01, event.pressure) : 1, timeOffset: gesture.offset(of: event.timestamp))
    }
    override func mouseDown(with event: NSEvent) {
        guard let config else { return }
        if pendingClick != nil {
            if event.clickCount == 2 {
                pendingClick?.cancel(); pendingClick = nil
                clickToCommit = nil
                gesture.end()
            } else { flushPendingClick() }
        }
        // Still active: its mouse-up never came. End it, or autosave keeps waiting for it.
        gesture.end()
        fitting = event.clickCount == 2
        if fitting { drawing.cancel(); config.fitWidth(); return }
        window?.makeFirstResponder(self)
        gesture.begin(on: config, at: location(event), time: event.timestamp)
        gesture.add([sample(event)])
    }
    override func mouseDragged(with event: NSEvent) {
        guard gesture.isActive else { return }
        let samples = [sample(event)]
        guard gesture.move(to: location(event), time: event.timestamp, samples: samples) else { return }
        gesture.add(samples)
    }
    override func mouseUp(with event: NSEvent) {
        guard !fitting, let config = gesture.canvas else { return }
        if let stroke = gesture.finish(at: location(event), time: event.timestamp, lastSamples: { [sample(event)] }) {
            if let first = stroke.points.first, let last = stroke.points.last, hypot(last.x - first.x, last.y - first.y) < 2 {
                // Reserve a stationary click for double-click-to-fit. Drags commit
                // immediately; fitting never leaves two unwanted ink dots behind.
                clickToCommit = { config.finish(stroke) }
                pendingClick = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval)) } catch { return }
                    self?.flushPendingClick()
                }
                return
            }
            config.finish(stroke)
        }
        gesture.end()
    }
    @objc private func flushPendingClick() {
        guard let commit = clickToCommit else { return }
        pendingClick?.cancel(); pendingClick = nil; clickToCommit = nil
        commit()
        gesture.end()
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            // Complete an isolated click rather than dropping it on close.
            flushPendingClick()
            gesture.end()
        }
        super.viewWillMove(toWindow: newWindow)
    }
}
#endif
