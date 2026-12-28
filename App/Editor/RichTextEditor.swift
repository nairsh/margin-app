import MarginCore
import SwiftUI
#if os(macOS)
import AppKit
typealias PlatformFont = NSFont
typealias PlatformColor = NSColor
typealias PlatformTextView = NSTextView
#else
import UIKit
typealias PlatformFont = UIFont
typealias PlatformColor = UIColor
typealias PlatformTextView = UITextView
#endif

/// Converts a text box to the native text view's attributes and back (ADR-030). The view holds the text in page
/// points (zoom scales the view, not the fonts), so a box opened and closed unedited reads back exactly as stored.
enum RichTextBridge {
    /// Families that ship on both iOS and macOS. nil = the system font.
    static let families: [String?] = [nil, "Helvetica Neue", "Avenir Next", "Futura", "Gill Sans", "Georgia", "Times New Roman",
                                      "Palatino", "Baskerville", "American Typewriter", "Courier New", "Menlo", "Marker Felt", "Noteworthy"]
    static let highlights: [ColorRGBA] = [.highlighterYellow, ColorRGBA(r: 124, g: 227, b: 139, a: 110), ColorRGBA(r: 124, g: 200, b: 255, a: 110),
                                          ColorRGBA(r: 255, g: 158, b: 207, a: 110), ColorRGBA(r: 255, g: 176, b: 102, a: 110)]
    static let bullet = "• "
    /// The box's own colour where black is shown light on dark paper: 0xRRGGBB.
    private static let chosenInk = NSAttributedString.Key("MarginChosenInk")

    /// The colour to save. Text pasted from a dark page may have lost its own: that was black.
    private static func color(_ a: [NSAttributedString.Key: Any]) -> ColorRGBA? {
        guard let shown = (a[.foregroundColor] as? PlatformColor).flatMap({ ColorRGBA(cg: $0.cgColor) }) else { return nil }
        guard ColorRGBA(r: shown.r, g: shown.g, b: shown.b) == .lightInk else { return shown }
        return ColorRGBA(hex: (a[chosenInk] as? NSNumber)?.uint32Value ?? 0, alpha: shown.a)
    }

    static func attributes(_ r: TextRun, box: TextElement, light: Bool) -> [NSAttributedString.Key: Any] {
        // CTFont is toll-free bridged to NSFont/UIFont.
        let font = unsafeBitCast(PageRenderer.textFont(CGFloat(r.fontSize ?? box.fontSize), family: r.font, bold: r.bold, italic: r.italic), to: PlatformFont.self)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = switch r.align ?? .left { case .left: .left; case .center: .center; case .right: .right; case .justified: .justified }
        let color = r.color ?? box.color, shown = light ? color.onDarkPaper : color
        var a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: PlatformColor(cgColor: shown.cgColor), .paragraphStyle: paragraph]
        if shown != color { a[chosenInk] = NSNumber(value: UInt32(color.r) << 16 | UInt32(color.g) << 8 | UInt32(color.b)) }
        if r.underline { a[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if r.strikethrough { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let h = r.highlight { a[.backgroundColor] = PlatformColor(cgColor: h.cgColor) }
        return a
    }

    static func attributed(_ t: TextElement, light: Bool) -> NSAttributedString {
        let s = NSMutableAttributedString(string: t.text, attributes: attributes(TextRun(start: 0, length: 0), box: t, light: light))
        for r in t.runs { s.setAttributes(attributes(r, box: t, light: light), range: NSRange(location: r.start, length: r.length)) }
        return s
    }

    /// Typing at the end carries on the last character's style, as in Word.
    static func endAttributes(_ s: NSAttributedString, box: TextElement, light: Bool) -> [NSAttributedString.Key: Any] {
        s.length > 0 ? s.attributes(at: s.length - 1, effectiveRange: nil) : attributes(TextRun(start: 0, length: 0), box: box, light: light)
    }

    /// The style of one attribute run; fields equal to the box's defaults stay unset.
    static func style(_ a: [NSAttributedString.Key: Any], box: TextElement) -> TextRun {
        var r = TextRun(start: 0, length: 0)
        if let font = a[.font] as? PlatformFont {
            let ct = unsafeBitCast(font, to: CTFont.self)
            let traits = CTFontGetSymbolicTraits(ct)
            r.bold = traits.contains(.traitBold)
            r.italic = traits.contains(.traitItalic)
            let family = CTFontCopyFamilyName(ct) as String
            r.font = family.hasPrefix(".") ? nil : family
            // Exact size, so re-reading never drifts a stored 23.29; a panel's 16.999… still counts as the box size.
            let size = Double(font.pointSize)
            r.fontSize = abs(size - box.fontSize) < 0.01 ? nil : size
        }
        if let c = color(a), c != box.color { r.color = c }
        if let c = (a[.backgroundColor] as? PlatformColor).flatMap({ ColorRGBA(cg: $0.cgColor) }), c.a > 0 { r.highlight = c }
        r.underline = (a[.underlineStyle] as? Int ?? 0) != 0
        r.strikethrough = (a[.strikethroughStyle] as? Int ?? 0) != 0
        switch (a[.paragraphStyle] as? NSParagraphStyle)?.alignment {
        case .center?: r.align = .center
        case .right?: r.align = .right
        case .justified?: r.align = .justified
        default: r.align = nil
        }
        return r
    }

    /// Text and runs from the view's storage. Paragraph alignment is taken from each paragraph's first character,
    /// which is how the page draws it, so the screen and the saved box agree.
    static func read(_ s: NSAttributedString, box: TextElement) -> (text: String, runs: [TextRun]) {
        let ns = s.string as NSString
        var runs: [TextRun] = []
        s.enumerateAttributes(in: NSRange(location: 0, length: s.length)) { a, range, _ in
            var r = style(a, box: box)
            r.start = range.location; r.length = range.length
            runs.append(r)
        }
        var at = 0
        while at < ns.length {
            let paragraph = ns.paragraphRange(for: NSRange(location: at, length: 0))
            let align = runs.first { $0.start <= paragraph.location && paragraph.location < $0.start + $0.length }?.align
            runs = runs.flatMap { r -> [TextRun] in
                let lower = max(r.start, paragraph.location), upper = min(r.start + r.length, NSMaxRange(paragraph))
                guard upper > lower, r.align != align else { return [r] }
                var parts: [TextRun] = []
                if r.start < lower { var p = r; p.length = lower - r.start; parts.append(p) }
                var mid = r; mid.start = lower; mid.length = upper - lower; mid.align = align; parts.append(mid)
                if upper < r.start + r.length { var p = r; p.start = upper; p.length = r.start + r.length - upper; parts.append(p) }
                return parts
            }
            at = NSMaxRange(paragraph)
        }
        return (s.string, TextRun.normalized(runs, length: ns.length))
    }
}

extension ColorRGBA {
    init?(cg: CGColor) {
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let c = cg.converted(to: srgb, intent: .defaultIntent, options: nil)?.components, c.count >= 3 else { return nil }
        func byte(_ v: CGFloat) -> UInt8 { UInt8((min(max(v, 0), 1) * 255).rounded()) }
        self.init(r: byte(c[0]), g: byte(c[1]), b: byte(c[2]), a: byte(c.count > 3 ? c[3] : 1))
    }
}

/// The open text box's native view and the formatting actions the tray, menus and toolbar call (ADR-030).
/// While a box is open, the view owns its characters and runs; `textDraft` keeps the box-level fields.
@MainActor @Observable final class RichTextController {
    /// Style at the caret or the selection's start: what the tray shows as on.
    private(set) var current = TextRun(start: 0, length: 0)
    @ObservationIgnored weak var view: PlatformTextView? { didSet { isEditing = view != nil } }
    /// A box is open (the tray enables its formatting buttons).
    private(set) var isEditing = false
    /// The box the view shows; the controller reads defaults from it and writes text/runs back.
    @ObservationIgnored var draft: () -> TextElement? = { nil }
    @ObservationIgnored var write: (String, [TextRun]) -> Void = { _, _ in }
    @ObservationIgnored var done: () -> Void = {}
    /// How a new, empty box starts to write.
    @ObservationIgnored var start: () -> TextRun? = { nil }
    /// The paragraph at the cursor has a bullet.
    private(set) var bulletsOn = false

    /// What is typed next in a box that has just opened.
    func startAttributes(_ text: NSAttributedString, box: TextElement) -> [NSAttributedString.Key: Any] {
        guard text.length == 0, let style = start() else { return RichTextBridge.endAttributes(text, box: box, light: light) }
        return RichTextBridge.attributes(style, box: box, light: light)
    }
    /// Whether black text shows light where the open box lies. Asked once, when the view takes the box.
    @ObservationIgnored var showsLight: () -> Bool = { false }
    @ObservationIgnored fileprivate(set) var light = false

    private var storage: NSTextStorage? { view?.textStorage }
    private var selection: NSRange {
        #if os(macOS)
        view?.selectedRange() ?? NSRange(location: 0, length: 0)
        #else
        view?.selectedRange ?? NSRange(location: 0, length: 0)
        #endif
    }

    /// Pushes the view's text and runs into the draft.
    func sync() {
        guard let storage, let box = draft() else { return }
        let read = RichTextBridge.read(storage, box: box)
        if read.text != box.text || read.runs != box.runs { write(read.text, read.runs) }
        refreshCurrent()
    }

    func refreshCurrent() {
        guard let view, let box = draft() else { return }
        let range = selection
        let attrs: [NSAttributedString.Key: Any]
        if range.length == 0 || (storage?.length ?? 0) == 0 {
            attrs = view.typingAttributes
        } else {
            attrs = storage?.attributes(at: range.location, effectiveRange: nil) ?? [:]
        }
        current = RichTextBridge.style(attrs, box: box)
        let bullets = hasBullet
        if bullets != bulletsOn { bulletsOn = bullets }
    }

    /// Changes the selection's style, or the typing style when nothing is selected. False when no box is open.
    @discardableResult func apply(_ change: (inout TextRun) -> Void) -> Bool {
        guard let view, let storage, let box = draft() else { return false }
        let range = selection
        if range.length == 0 {
            var style = RichTextBridge.style(view.typingAttributes, box: box)
            change(&style)
            view.typingAttributes = RichTextBridge.attributes(style, box: box, light: light)
        } else {
            edit(range) {
                storage.enumerateAttributes(in: range) { a, sub, _ in
                    var style = RichTextBridge.style(a, box: box)
                    change(&style)
                    storage.setAttributes(RichTextBridge.attributes(style, box: box, light: light), range: sub)
                }
            }
        }
        sync()
        return true
    }

    func toggle(_ key: WritableKeyPath<TextRun, Bool>) {
        let on = !current[keyPath: key]
        apply { $0[keyPath: key] = on }
    }

    @discardableResult func setColor(_ c: ColorRGBA) -> Bool { apply { $0.color = c } }
    @discardableResult func setSize(_ size: Double) -> Bool { apply { $0.fontSize = size } }
    func setFont(_ family: String?) { apply { $0.font = family } }
    func setHighlight(_ c: ColorRGBA?) { apply { $0.highlight = c } }

    /// Alignment belongs to whole paragraphs.
    func setAlign(_ align: TextAlign) {
        guard let view, let storage, let box = draft() else { return }
        let range = (storage.string as NSString).paragraphRange(for: selection)
        if range.length > 0 {
            edit(range) {
                storage.enumerateAttributes(in: range) { a, sub, _ in
                    var style = RichTextBridge.style(a, box: box)
                    style.align = align == .left ? nil : align
                    storage.setAttributes(RichTextBridge.attributes(style, box: box, light: light), range: sub)
                }
            }
        }
        var typing = RichTextBridge.style(view.typingAttributes, box: box)
        typing.align = align == .left ? nil : align
        view.typingAttributes = RichTextBridge.attributes(typing, box: box, light: light)
        sync()
    }

    /// Adds a bullet to every selected paragraph, or removes them when all have one. Bullets are ordinary text.
    func toggleBullets() {
        guard let storage else { return }
        let ns = storage.string as NSString
        let whole = ns.paragraphRange(for: selection)
        var starts: [Int] = []
        var at = whole.location
        repeat {
            let p = ns.paragraphRange(for: NSRange(location: at, length: 0))
            starts.append(p.location)
            at = NSMaxRange(p)
        } while at < NSMaxRange(whole)
        let all = starts.allSatisfy { ns.substring(from: $0).hasPrefix(RichTextBridge.bullet) }
        // Back to front, so earlier offsets stay valid.
        for start in starts.reversed() {
            let has = ns.substring(from: start).hasPrefix(RichTextBridge.bullet)
            if all { replace(NSRange(location: start, length: (RichTextBridge.bullet as NSString).length), with: "") }
            else if !has { replace(NSRange(location: start, length: 0), with: RichTextBridge.bullet) }
        }
        sync()
    }

    private var hasBullet: Bool {
        guard let storage else { return false }
        let ns = storage.string as NSString
        return ns.substring(from: ns.paragraphRange(for: selection).location).hasPrefix(RichTextBridge.bullet)
    }

    /// Return in a bulleted paragraph continues the list; on an empty bullet it ends it. True when handled.
    func handleReturn() -> Bool {
        guard let storage else { return false }
        let ns = storage.string as NSString
        let range = selection
        let p = ns.paragraphRange(for: range)
        let line = ns.substring(with: p).trimmingCharacters(in: .newlines)
        guard line.hasPrefix(RichTextBridge.bullet) else { return false }
        if line == RichTextBridge.bullet { replace(NSRange(location: p.location, length: (RichTextBridge.bullet as NSString).length), with: "") }
        else { replace(range, with: "\n" + RichTextBridge.bullet) }
        sync()
        return true
    }

    /// One undoable change of attributes.
    private func edit(_ range: NSRange, _ body: () -> Void) {
        #if os(macOS)
        guard let view, view.shouldChangeText(in: range, replacementString: nil) else { return }
        storage?.beginEditing(); body(); storage?.endEditing()
        view.didChangeText()
        #else
        // ponytail: attribute changes on iOS aren't on the undo stack; register them if users ask.
        storage?.beginEditing(); body(); storage?.endEditing()
        #endif
    }

    /// Undoable text replacement that keeps the typing style.
    private func replace(_ range: NSRange, with text: String) {
        guard let view else { return }
        #if os(macOS)
        view.insertText(text, replacementRange: range)
        #else
        if let start = view.position(from: view.beginningOfDocument, offset: range.location),
           let end = view.position(from: start, offset: range.length), let r = view.textRange(from: start, to: end) {
            view.replace(r, withText: text)
        }
        #endif
    }
}

/// The open box's native rich text view, at page-point size, scaled by the zoom.
#if os(macOS)
struct RichTextView: NSViewRepresentable {
    let controller: RichTextController
    let draft: TextElement
    let scale: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(controller) }

    func makeNSView(context: Context) -> Container {
        let view = Container()
        let text = NSTextView(frame: .zero)
        text.isRichText = true
        text.importsGraphics = false
        text.allowsUndo = true
        text.usesFontPanel = true
        text.drawsBackground = false
        text.textContainerInset = .zero
        text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.widthTracksTextView = false
        text.isVerticallyResizable = false
        text.isHorizontallyResizable = false
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.delegate = context.coordinator
        text.textStorage?.delegate = context.coordinator
        text.setAccessibilityIdentifier("inlineTextEditor")
        view.text = text
        view.addSubview(text)
        load(text, context: context)
        DispatchQueue.main.async { text.window?.makeFirstResponder(text) }
        return view
    }

    func updateNSView(_ view: Container, context: Context) {
        view.scale = scale
        view.text.textContainer?.containerSize = CGSize(width: draft.frame.width, height: .greatestFiniteMagnitude)
        if context.coordinator.loaded != draft.id { load(view.text, context: context) }
        view.needsLayout = true
    }

    static func dismantleNSView(_ view: Container, coordinator: Coordinator) {
        if coordinator.controller.view === view.text { coordinator.controller.view = nil }
    }

    private func load(_ text: NSTextView, context: Context) {
        context.coordinator.loaded = draft.id
        context.coordinator.controller.view = text
        let controller = context.coordinator.controller, light = controller.showsLight()
        controller.light = light
        let string = RichTextBridge.attributed(draft, light: light)
        text.textStorage?.setAttributedString(string)
        text.setSelectedRange(NSRange(location: string.length, length: 0))
        text.typingAttributes = controller.startAttributes(string, box: draft)
        context.coordinator.controller.refreshCurrent()
    }

    /// Lays the text view out in page points: bounds = frame ÷ zoom.
    final class Container: NSView {
        var text: NSTextView!
        var scale: CGFloat = 1
        override var isFlipped: Bool { true }
        override func layout() {
            super.layout()
            text.frame = bounds
            text.setBoundsSize(CGSize(width: bounds.width / max(scale, 0.01), height: bounds.height / max(scale, 0.01)))
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate, @preconcurrency NSTextStorageDelegate {
        let controller: RichTextController
        var loaded: UUID?
        /// Per box, so Cmd-Z inside the box never reaches page edits and closing the box drops its steps.
        private var undo: UndoManager?
        init(_ controller: RichTextController) { self.controller = controller }
        @MainActor func undoManager(for view: NSTextView) -> UndoManager? {
            if undo == nil { undo = UndoManager() }
            return undo
        }
        func textStorage(_ storage: NSTextStorage, didProcessEditing edited: NSTextStorageEditActions, range: NSRange, changeInLength: Int) {
            // After TextKit finishes the edit; the font panel and the Format menu land here too.
            DispatchQueue.main.async { [controller] in controller.sync() }
        }
        func textViewDidChangeSelection(_ notification: Notification) { controller.refreshCurrent() }
        func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.cancelOperation(_:)) { controller.done(); return true }
            if selector == #selector(NSResponder.insertNewline(_:)) { return controller.handleReturn() }
            return false
        }
        func textView(_ view: NSTextView, shouldChangeTextIn range: NSRange, replacementString text: String?) -> Bool {
            // No attachments: the page can't draw them and the format has no place for them.
            !(text ?? "").contains("\u{FFFC}")
        }
    }
}
#else
struct RichTextView: UIViewRepresentable {
    let controller: RichTextController
    let draft: TextElement
    let scale: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(controller) }

    func makeUIView(context: Context) -> Container {
        let view = Container()
        let text = UITextView()
        text.allowsEditingTextAttributes = true
        text.isScrollEnabled = false
        text.backgroundColor = .clear
        text.textContainerInset = .zero
        text.textContainer.lineFragmentPadding = 0
        text.delegate = context.coordinator
        text.textStorage.delegate = context.coordinator
        text.accessibilityIdentifier = "inlineTextEditor"
        addKeyboardButtons(to: text)
        view.text = text
        view.addSubview(text)
        load(text, context: context)
        DispatchQueue.main.async { text.becomeFirstResponder() }
        return view
    }

    /// Bullets and Done on the keyboard's own bar, one tap each. The iPhone's keyboard has no bar, so it gets one.
    private func addKeyboardButtons(to text: UITextView) {
        let bullets = UIBarButtonItem(title: "Bulleted List", image: UIImage(systemName: "list.bullet"),
                                      primaryAction: UIAction { [weak controller] _ in controller?.toggleBullets() })
        // The action's empty title and image take the place of the item's.
        bullets.image = UIImage(systemName: "list.bullet")
        bullets.accessibilityLabel = "Bulleted List"
        bullets.accessibilityIdentifier = "keyboardBullets"
        let done = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak controller] _ in controller?.done() })
        done.accessibilityIdentifier = "keyboardDone"
        if UIDevice.current.userInterfaceIdiom == .pad {
            text.inputAssistantItem.trailingBarButtonGroups += [UIBarButtonItemGroup(barButtonItems: [bullets, done], representativeItem: nil)]
        } else {
            let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
            bar.items = [bullets, .flexibleSpace(), done]
            bar.sizeToFit()
            text.inputAccessoryView = bar
        }
    }

    func updateUIView(_ view: Container, context: Context) {
        view.scale = scale
        view.pageWidth = draft.frame.width
        context.coordinator.container = view
        if context.coordinator.loaded != draft.id { load(view.text, context: context) }
        view.setNeedsLayout()
    }

    static func dismantleUIView(_ view: Container, coordinator: Coordinator) {
        if coordinator.controller.view === view.text { coordinator.controller.view = nil }
    }

    private func load(_ text: UITextView, context: Context) {
        context.coordinator.loaded = draft.id
        context.coordinator.controller.view = text
        let controller = context.coordinator.controller, light = controller.showsLight()
        controller.light = light
        let string = RichTextBridge.attributed(draft, light: light)
        text.attributedText = string
        text.selectedRange = NSRange(location: string.length, length: 0)
        text.typingAttributes = controller.startAttributes(string, box: draft)
        context.coordinator.controller.refreshCurrent()
    }

    /// The text view keeps page-point bounds and is scaled by a transform.
    final class Container: UIView {
        var text: UITextView!
        var scale: CGFloat = 1
        var pageWidth: CGFloat = 1
        /// The cursor moved, or the keyboard did: the next layout brings the line being typed into view. Not every layout,
        /// or the pages would jump back when someone scrolls away from an open box.
        private var showsCaret = false
        private var keyboard: NSObjectProtocol?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let keyboard { NotificationCenter.default.removeObserver(keyboard) }
            // Once it has arrived: by then the pages have the room they can scroll in.
            keyboard = window == nil ? nil : NotificationCenter.default.addObserver(forName: UIResponder.keyboardDidChangeFrameNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.revealCaret() }
            }
        }
        func revealCaret() { showsCaret = true; setNeedsLayout() }

        private func scrollToCaret() {
            guard showsCaret, text.isFirstResponder, let window, let selection = text.selectedTextRange else { return }
            showsCaret = false
            // Only a cursor is followed. With text selected the pages stay: its end can be far from the handle being dragged.
            guard selection.isEmpty,
                  let scroll = sequence(first: self as UIView, next: \.superview).lazy.compactMap({ $0 as? UIScrollView }).first, !scroll.isTracking,
                  let parent = scroll.superview else { return }
            let caret = text.convert(text.caretRect(for: selection.end), to: window), inset = scroll.adjustedContentInset
            let pages = parent.convert(scroll.frame, to: window), top = pages.minY + inset.top
            // No keyboard at the bottom (a hardware one, or it floats): down to the end of the pages.
            let bottom = TextFocus.shared.keyboard.map { min(pages.maxY, window.convert($0, from: window.screen.coordinateSpace).minY) } ?? pages.maxY
            guard caret.minY.isFinite, caret.maxY.isFinite, caret.maxY >= caret.minY, bottom > top else { return }
            let first = -inset.top, last = max(first, scroll.contentSize.height + inset.bottom - scroll.bounds.height)
            let by = CaretReveal.scroll(caret: caret.minY...caret.maxY, visible: top...bottom, offset: scroll.contentOffset.y, range: first...last)
            guard abs(by) > 0.5 else { return }
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: scroll.contentOffset.y + by), animated: !UIAccessibility.isReduceMotionEnabled)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let s = max(scale, 0.01)
            text.transform = .identity
            // As tall as UIKit's own lines need. They can be a little taller than the page's (`PageRenderer.fittingHeight`, the
            // box's height), and a text view leaves out a last line that doesn't fit.
            let needed = text.sizeThatFits(CGSize(width: pageWidth, height: .greatestFiniteMagnitude)).height
            text.frame = CGRect(x: 0, y: 0, width: pageWidth, height: max(bounds.height / s, needed.rounded(.up)))
            text.transform = CGAffineTransform(scaleX: s, y: s)
            text.center = CGPoint(x: text.bounds.width * s / 2, y: text.bounds.height * s / 2)   // the first line stays at the top
            // At most about 100 MB of pixels (4 bytes each), and no side longer than a layer can have. Only a box that fills
            // much of the page reaches this, from about 200 %; it is then a little soft while it is open. In steps of a half,
            // so not every new line draws the whole box again.
            let area = max(1, text.bounds.width * text.bounds.height), side = max(1, text.bounds.width, text.bounds.height)
            let screen = window?.screen.scale ?? 2, most = max(screen, (min(sqrt(25_000_000 / area), 16_000 / side) * 2).rounded(.down) / 2)
            text.layoutIfNeeded()   // makes the views of the lines, which start at the screen's scale
            sharpen(text, min(screen * s, most))
            scrollToCaret()
        }
        /// Draws at the zoomed size. A transform alone enlarges what was drawn at page size, so the words looked soft while
        /// typing. Runs again after every edit (`draft` changes), because UIKit adds views for new lines.
        private func sharpen(_ view: UIView, _ scale: CGFloat) {
            if view.contentScaleFactor != scale { view.contentScaleFactor = scale; view.setNeedsDisplay() }
            for subview in view.subviews { sharpen(subview, scale) }
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate, @preconcurrency NSTextStorageDelegate {
        let controller: RichTextController
        var loaded: UUID?
        weak var container: Container?
        init(_ controller: RichTextController) { self.controller = controller }
        func textStorage(_ storage: NSTextStorage, didProcessEditing edited: NSTextStorage.EditActions, range: NSRange, changeInLength: Int) {
            DispatchQueue.main.async { [controller] in controller.sync() }
        }
        /// The keyboard may be up already, from another box or field.
        func textViewDidBeginEditing(_ view: UITextView) { container?.revealCaret() }
        /// After the new line has its place on the page.
        func textViewDidChange(_ view: UITextView) { DispatchQueue.main.async { [weak container] in container?.revealCaret() } }
        func textViewDidChangeSelection(_ view: UITextView) { controller.refreshCurrent(); container?.revealCaret() }
        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            if text.contains("\u{FFFC}") { return false }
            if text == "\n" { return !controller.handleReturn() }
            return true
        }
    }
}
#endif
