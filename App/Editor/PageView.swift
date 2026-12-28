import MarginCore
import SwiftUI

struct PageView: View {
    let page: PageInfo
    let editor: EditorState
    let session: AppSession
    let fitWidth: () -> Void
    /// VoiceOver page turn (EditorView counts from the page on screen): returns what to announce, or nil at either end.
    let turnPage: (Int) -> String?
    @State private var display = PageDisplay<RenderedThumbnail>()
    @State private var active = false
    @State private var viewID = UUID()
    @State private var reportedLoadError: String?
    /// The selection being dragged or resized on this page, until the page shows where it landed.
    @State private var lift: SelectionLift?
    @Environment(\.mPhoneLayout) private var phoneLayout
    /// Follow mode: the strokes to draw at the playback position; nil draws all.
    @State private var followIDs: Set<UUID>?
    /// Recognised handwriting and PDF text, read by VoiceOver with the page.
    @State private var pageText = ""
    /// "Reflow…" in progress for the selection on this page (ADR-020).
    @State private var reflow: ReflowState?
    /// Cached quarter-turn options when ink lies outside the page edge (nil = no off-page ink).
    /// Computed when page content or dimensions change instead of scanning all elements on every body pass.
    @State private var offPageTurns: [Int]?
    private var pages: [PageInfo] { editor.document.notebook.pages }
    private var pageLabel: String { "Page \((editor.document.pageIndex(of: page.id) ?? 0) + 1) of \(pages.count)" }
    private var pageRevision: UInt64 { editor.document.pageRevision(for: page.id) }
    private var editingTextID: UUID? { editor.textPageID == page.id ? editor.textDraft?.id : nil }
    private var shown: PageSnapshot? {
        // Text editing hides its box via `hiddenElementIDs` in the renderer (zero array copy on keystrokes).
        // Only audio follow mode filters strokes.
        display.snapshot?.showing(strokes: followIDs)
    }
    private struct PageLoadKey: Hashable {
        let pageID: UUID
        let pageRevision: UInt64
        let active: Bool
        let width: CGFloat
        let height: CGFloat
        let rotation: Int
    }
    private static var needsSpokenWords: Bool {
        #if os(iOS)
        TestHooks.current.debugValues || UIAccessibility.isVoiceOverRunning
        #else
        TestHooks.current.debugValues || NSWorkspace.shared.isVoiceOverEnabled
        #endif
    }

    var body: some View {
        GeometryReader { geometry in
            let scale = geometry.size.width / page.size.width
            ZStack(alignment: .topLeading) {
                if let snapshot = shown, active, editor.tilePages.contains(page.id) {
                    PlatformCanvas(page: page, snapshot: snapshot, images: display.images,
                                   pdfURL: page.pdfBacking.map { editor.document.assetURL($0.assetID) }, pdfRenderer: editor.pdfRenderer,
                                   input: editor.strokeInput, drawWithFinger: editor.drawWithFinger,
                                   activity: { editor.gestureActivity($0) }, fitWidth: fitWidth,
                                   textHighlight: editor.highlightsText(on: page) ? { editor.textHighlight($0, on: page.id) } : nil,
                                   // The canvas keeps the closures of the touch-down, so these know whether a box was open then.
                                   finish: { [boxWasOpen = editor.textPageID != nil, menuWasOpen = editor.canvasMenu != nil] stroke in
                                       // A tap beside the page's menu only closes it.
                                       if menuWasOpen, editor.isTap(stroke.points) { return }
                                       // Closing a sticky note, by its tick or beside it, doesn't start another (THE-116).
                                       if boxWasOpen, stroke.input.tool == .sticky { editor.commitText(); return }
                                       editor.finishGesture(stroke, on: page.id, scale: scale)
                                       session.activateSplitPane(of: editor)
                                   },
                                   tapText: { [boxWasOpen = editor.textPageID != nil, menuWasOpen = editor.canvasMenu != nil,
                                               open = editingTextID.flatMap { _ in editor.textDraft }] in
                                       if menuWasOpen { return }
                                       // The width handle's touches reach the page too: they don't close the box.
                                       if let open, editor.isResizingText || TextBoxEditor.handleArea(of: open, scale: scale).contains($0) { return }
                                       editText(at: $0, content: snapshot.content, boxWasOpen: boxWasOpen, tick: open.map { TextBoxEditor.tickArea(of: $0.frame, scale: scale) })
                                   },
                                   fingerTap: { if editor.canvasMenu != nil { editor.canvasMenu = nil } else if !editor.openSpelling(at: $0, on: page.id) { editor.tapLine(at: $0, on: page.id, scale: scale) } },
                                   fingerTapTarget: { editor.canvasMenu != nil || editor.showsLineToolbar || editor.hasMisspelling(at: $0, on: page.id) || editor.line(at: $0, on: page.id, scale: scale) != nil },
                                   fingerDragTarget: { point in
                                       guard editor.showsLineToolbar, editor.selectionPageID == page.id else { return false }
                                       let outline = SelectionOutline(of: editor, scale: scale)
                                       // A shape's box can be most of the page: there a finger goes on scrolling.
                                       return outline.line != nil && outline.touchArea.contains(CGPoint(x: point.x * scale, y: point.y * scale))
                                   },
                                   fingerDrag: { by, ended in
                                       guard let by else { return $lift.cancelDrag() }
                                       let move = CGAffineTransform(translationX: by.x, y: by.y)
                                       guard ended else { return $lift.drag(editor.selection, by: move) }
                                       $lift.drop(by: move, on: page.id, of: editor) {
                                           editor.moveSelection(dx: $0.tx, dy: $0.ty)
                                           session.activateSplitPane(of: editor)
                                       }
                                   },
                                   openMenu: { [boxWasOpen = editor.textPageID != nil, menuWasOpen = editor.canvasMenu != nil] in
                                       // Held to close a box or the menu: nothing new opens.
                                       guard editor.commitText(), !boxWasOpen, !menuWasOpen else { editor.canvasMenu = nil; return }
                                       editor.clearSelection()
                                       editor.canvasMenu = CanvasPlace(pageID: page.id, point: $0)
                                   },
                                   pageLabel: pageLabel + (page.bookmark != nil ? ", bookmarked" : ""), pageText: pageText, turnPage: turnPage,
                                   takeFocus: editor.voiceOverFocusPage == page.id,
                                   focusTaken: { if editor.voiceOverFocusPage == page.id { editor.voiceOverFocusPage = nil } },
                                   editingTextID: editingTextID, lift: lift?.showing(over: snapshot.revision), opening: editor.opening)
                    .accessibilityIdentifier("pageCanvas")
                } else {
                    Rectangle().fill(page.paper.backgroundColor.swiftUIColor)
                        .overlay { if let picture = PagePictures.picture(of: page) { Image(decorative: picture, scale: 1).resizable() } }
                        .accessibilityElement().accessibilityLabel("\(pageLabel), loading")
                        .accessibilityAction(named: "Next page") { _ = turnPage(1) }
                        .accessibilityAction(named: "Previous page") { _ = turnPage(-1) }
                }
                if editor.audio.current != nil, let content = shown?.content {
                    // Player open: tap ink to hear what was said when it was written. Writing waits until the player closes.
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { location in
                            let point = CGPoint(x: location.x / scale, y: location.y / scale)
                            if let moment = AudioSync.seek(tapAt: point, radius: 8 / min(1, scale), in: content, recordings: editor.audio.recordings) { editor.audio.jump(to: moment) }
                        }
                        .accessibilityHidden(true)
                }
                if active { SpellingLayer(page: page, editor: editor, session: session, scale: scale) }
                // Above the tap-to-seek layer, so page links still work while the player is open.
                PageLinkOverlay(page: page, editor: editor, session: session, scale: scale)
                // Ink a turn left beyond the page's edge (ADR-028): say so, and offer to turn it back on.
                if active, let choices = offPageTurns { OffPageInkBanner(page: page, choices: choices, editor: editor) }
                // Find bar (V3.5 phase 5d, T4): every match on this page, the current one orange, the others blue: yellow is
                // what most people highlight with.
                // Only this page's matches, grouped once per result in `DocumentFind.matchesByPage`.
                ForEach(Array(editor.find.matches(onPage: page.id).enumerated()), id: \.offset) { _, hit in
                    if let rect = hit.matchRects.first {
                        let current = hit == editor.searchHit
                        MatchMark(rect: rect, scale: scale, current: current)
                            .accessibilityIdentifier(current ? "searchHighlight" : "searchMatch")
                    }
                }
                // Compact width keeps the single-match highlight from the top search bar.
                if editor.find.matches.isEmpty, let hit = editor.searchHit, hit.pageID == page.id {
                    ForEach(Array(hit.matchRects.enumerated()), id: \.offset) { _, rect in
                        MatchMark(rect: rect, scale: scale, current: true).accessibilityIdentifier("searchHighlight")
                    }
                }
                if editor.selectionPageID == page.id, !editor.selection.isEmpty {
                    // N3's selection chrome (box, handles, EditMenu) in the workspace; the iPhone layout keeps the
                    // pre-V3.5 overlay (owner decision 5: the iPhone keeps its current UI this pass).
                    if !phoneLayout || editor.showsLineToolbar {
                        LassoSelectionOverlay(page: page, editor: editor, session: session, scale: scale, reflow: $reflow, lift: $lift)
                    } else {
                        selectionOverlay(scale: scale)
                    }
                    if reflow?.ids == editor.selection.map(\.id) {
                        ReflowOverlay(page: page, editor: editor, session: session, scale: scale, state: $reflow)
                    }
                }
                if let place = editor.canvasMenu, place.pageID == page.id {
                    CanvasMenu(page: page, place: place, editor: editor, session: session, scale: scale)
                }
                if editor.textPageID == page.id, let draft = editor.textDraft {
                    TextBoxEditor(editor: editor, draft: draft, scale: scale, pageWidth: page.size.width, paper: page.paper.backgroundColor)
                        .id(draft.id)
                        .offset(x: draft.frame.minX * scale - TextBoxEditor.inset, y: draft.frame.minY * scale - TextBoxEditor.inset)
                }
            }
            .clipped()
            .background { FollowClock(audio: editor.audio, content: display.snapshot?.content, ids: $followIDs) }
        }
        // Read in a view of its own: its place changes at every step of a scroll, and in the reader above each step ran this
        // whole page's body again (THE-141).
        .background { GeometryReader { Color.clear.preference(key: PageFrames.self, value: [page.id: $0.frame(in: .named("pages"))]) } }
        .onAppear { active = true; editor.pageVisibility(page.id, visible: true, in: viewID) }
        .onDisappear { if editor.textPageID == page.id { editor.commitText() }; active = false; display.clear(); offPageTurns = nil; editor.pageVisibility(page.id, visible: false, in: viewID) }
        .task(id: PageLoadKey(pageID: page.id, pageRevision: pageRevision, active: active, width: page.size.width, height: page.size.height, rotation: page.pdfBacking?.rotation ?? 0)) {
            guard active else { return }
            do {
                let loaded = try await editor.document.loadContent(for: page.id)
                guard !Task.isCancelled, active else { return }
                // Read with the content, before the next `await`: together they are one state of the page.
                let snapshot = PageSnapshot(content: loaded, revision: pageRevision, hint: editor.document.lastDirtyRect(for: page.id))
                let lost = PageRotation.offPageElements(loaded.elements, page: page)
                let turns: [Int]?
                if !lost.isEmpty {
                    let fits = PageRotation.fittingTurns(loaded.elements, page: page)
                    turns = fits.isEmpty ? [1, 3, 2] : fits
                } else {
                    turns = nil
                }
                let missing = display.show(snapshot) { ImageAssetCache.shared.cached(editor.document.assetURL($0)) }
                offPageTurns = turns; reportedLoadError = nil
                // The page is up; each photo it doesn't hold yet follows when decoded.
                for id in missing {
                    let photo = await ImageAssetCache.shared.load(editor.document.assetURL(id))
                    guard !Task.isCancelled else { return }
                    if let photo { display.add(photo, for: id) }
                }
                // Only query SQLite for spoken page words when VoiceOver or debug instrumentation is active.
                if Self.needsSpokenWords {
                    let words = await session.shared.search.words(notebookID: editor.document.notebook.id, pageID: page.id)
                    if !Task.isCancelled { pageText = words.prefix(100).map(\.text).joined(separator: " ") }
                }
            } catch {
                if !Task.isCancelled { editor.opening?.cancel() }
                // Reload runs when this page changes; a damaged page reports its error once.
                let message = error.localizedDescription
                if !Task.isCancelled, message != reportedLoadError, editor.document.notebook.pages.contains(where: { $0.id == page.id }) {
                    reportedLoadError = message
                    editor.errorMessage = message
                }
            }
        }
        // `selectTool` has saved the box already, and may have opened a new one since.
        .onChange(of: editor.tool) { _, tool in if ![.text, .sticky].contains(tool) { editor.commitText() } }
        .task(id: active && editor.highlightsText(on: page)) { if active { await editor.prepareTextHighlight(on: page) } }
        .onChange(of: editor.selection.map(\.id)) { _, ids in if reflow?.ids != ids { reflow = nil } }
        // An edit on this page (a drag of the selection, an undo, a merge) leaves the OCR boxes and preview out of date.
        .onChange(of: pageRevision) { _, _ in if reflow != nil { reflow = nil } }
        // The threshold is a fraction of the page's own area. A page zoomed past ~3x can never show 10 % of itself in
        // the window (800 % shows about 1.5 %), so 0.1 marked it "not visible" and dropped its tiles for good.
        // Any sliver counts as visible; CATiledLayer still draws only the exposed 512 px tiles.
        .onScrollVisibilityChange(threshold: 0.001) { visible in
            editor.pageVisibility(page.id, visible: visible, in: viewID)
        }
    }

    /// A tap of the text tool: opens the box under it, or a new one. With a box open it closes that one, and opens only
    /// another box, never a new one. A tap on the open box's tick reaches the page too and opens nothing (THE-116).
    private func editText(at point: CGPoint, content: PageContent, boxWasOpen: Bool, tick: CGRect?) {
        guard editor.commitText(), tick?.contains(point) != true else { return }
        // As the page is now, not as it was at touch-down: the box that just closed may be gone from it, or shorter.
        let elements = (try? editor.document.content(for: page.id).elements) ?? content.elements
        let existing = elements.reversed().lazy.compactMap { element -> TextElement? in
            if case .text(let text) = element, text.frame.contains(point) { return text }; return nil
        }.first
        guard existing != nil || !boxWasOpen else { return }
        editor.textPageID = page.id
        if let existing { editor.textDraft = existing; editor.textOriginal = existing }
        else {
            editor.textDraft = editor.newTextBox(at: CanvasPlace(pageID: page.id, point: point))
            editor.textOriginal = nil
        }
    }

    private func selectionOverlay(scale: CGFloat) -> some View {
        let bounds = editor.paddedSelectionBounds.applying(lift.flatMap { $0.landsAt == nil ? $0.transform : nil } ?? .identity)
        return Rectangle().fill(.blue.opacity(0.05)).overlay(Rectangle().stroke(.blue, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])))
            .frame(width: max(20, bounds.width * scale), height: max(20, bounds.height * scale))
            .overlay(alignment: .topTrailing) {
                MMenu {
                    Button("Cut") { editor.cutSelection() }
                    Button("Copy") { editor.clipboard = editor.selection }
                    Button("Paste") { editor.paste(into: page.id) }.disabled(editor.clipboard.isEmpty)
                    Button("Delete", role: .destructive) { editor.deleteSelection() }
                    Button("Duplicate") { editor.duplicateSelection() }
                    SelectionActionItems(page: page, editor: editor, session: session, reflow: $reflow)
                    SelectionColourAndResize(editor: editor)
                } label: { Image(systemName: "ellipsis.circle.fill").font(.title2).background(.background, in: Circle()).tapTarget() }
                .padding(4).accessibilityLabel("Selection actions").accessibilityIdentifier("selectionActions")
            }
            .accessibilityElement(children: .contain).accessibilityIdentifier("selectionBox")
            .accessibilityLabel(editor.selection.count == 1 ? "Selection, 1 item" : "Selection, \(editor.selection.count) items")
            .accessibilityValue(TestHooks.current.debugValues ? bounds.coordinateDescription : "")
            .modifier(SelectionDrag(editor: editor, pageID: page.id, lift: $lift, transform: { value in
                CGAffineTransform(translationX: value.translation.width / scale, y: value.translation.height / scale)
            }, commit: { t in
                editor.moveSelection(dx: t.tx, dy: t.ty)
                session.activateSplitPane(of: editor)
            }))
            .offset(x: bounds.minX * scale, y: bounds.minY * scale)
    }
}

struct PageFrames: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) { value.merge(nextValue(), uniquingKeysWith: { _, new in new }) }
}

/// "Some ink is outside this page" (ADR-028): ink that sits wholly beyond the page's edge after a turn (another
/// device's ink written at the same moment, or an undo that met a remote turn). It is never deleted; the menu turns
/// it back on, as if it was written before the page turned that way. Every device lists the same ink.
private struct OffPageInkBanner: View {
    let page: PageInfo
    let choices: [Int]
    let editor: EditorState

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
            Text("Some ink is outside this page.").font(.callout)
            Spacer(minLength: 8)
            MMenu {
                ForEach(choices, id: \.self) { (q: Int) in
                    Button(Self.label(q)) { editor.bringInkOntoPage(page.id, quarterTurns: q) }
                }
            } label: { Text("Bring It Back").tapTarget() }
            .accessibilityIdentifier("bringInkBackMenu")
        }
        .padding(.horizontal, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DS.radius.row))
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("offPageInkBanner")
    }

    static func label(_ quarterTurns: Int) -> String {
        switch quarterTurns {
        case 1: return "Turn Clockwise"
        case 3: return "Turn Counterclockwise"
        default: return "Turn Upside Down"
        }
    }
}

/// Reads the playback clock (10 times a second) so only this empty view re-renders; the page redraws only when
/// the set of strokes to show changes.
private struct FollowClock: View {
    let audio: AudioController
    let content: PageContent?
    @Binding var ids: Set<UUID>?
    var body: some View {
        Color.clear.onChange(of: audio.followIDs(content), initial: true) { _, value in ids = value }
    }
}

/// The open text box: see-through (a sticky note keeps its paper), as tall as its words, with a width handle
/// on the right edge and a small Done check. Clicking elsewhere, Escape or another tool also finishes it.
private struct TextBoxEditor: View {
    static let inset: CGFloat = 4
    let editor: EditorState
    let draft: TextElement
    let scale: CGFloat
    let pageWidth: CGFloat
    let paper: ColorRGBA
    @State private var startWidth: CGFloat?
    /// Where the tick below takes taps, in page points: 44 x 44 pt around and up to the right of the box's corner.
    static func tickArea(of frame: CGRect, scale: CGFloat) -> CGRect {
        CGRect(x: frame.maxX + (inset - 6) / scale, y: frame.minY - (inset + 38) / scale, width: 44 / scale, height: 44 / scale)
    }
    /// Where the width handle takes its touches, in page points: 44 x 44 pt from the box's right edge outwards, below the
    /// tick's area, so neither takes the other's.
    static func handleArea(of draft: TextElement, scale: CGFloat) -> CGRect {
        let top = handleTop(height: height(of: draft) * scale + 2 * inset)
        return CGRect(x: draft.frame.maxX - 4 / scale, y: draft.frame.minY + (top - inset) / scale, width: 44 / scale, height: 44 / scale)
    }
    private static func height(of draft: TextElement) -> CGFloat {
        max(PageRenderer.fittingHeight(draft), draft.fillColor == nil ? 0 : draft.frame.height)
    }
    private static func handleTop(height: CGFloat) -> CGFloat { max(6, height / 2 - 22) }
    private func setWidth(_ width: CGFloat) { editor.textDraft?.frame.size.width = min(max(40, width), pageWidth - draft.frame.minX) }

    var body: some View {
        let height = Self.height(of: draft)
        let shown = height * scale + 2 * Self.inset, top = Self.handleTop(height: shown)
        RichTextView(controller: editor.rich, draft: draft, scale: scale)
            .frame(width: draft.frame.width * scale, height: height * scale)
            .background(draft.fillColor?.swiftUIColor ?? .clear)
            .padding(Self.inset)
            // What is under the box stays visible, but doesn't get in the way of the words.
            .background { if draft.fillColor == nil { paper.swiftUIColor.opacity(0.8) } }
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.accentColor.opacity(0.75), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            .overlay(alignment: .topTrailing) {
                Color.clear.frame(width: 44, height: 44).contentShape(Rectangle())
                    .overlay(alignment: .leading) {
                        Capsule().fill(.white).overlay(Capsule().strokeBorder(Color.accentColor, lineWidth: 1))
                            .frame(width: 7, height: 20)
                            .offset(x: 4.5, y: shown / 2 - top - 22)   // on the box's edge, in its middle
                    }
                    .gesture(DragGesture(coordinateSpace: .global).onChanged { value in
                        let start = startWidth ?? draft.frame.width
                        startWidth = start
                        editor.textResized()
                        setWidth(start + value.translation.width / scale)
                    }.onEnded { _ in startWidth = nil; editor.textResized() })
                    .accessibilityElement()
                    .accessibilityLabel("Text box width").accessibilityValue("\(Int(draft.frame.width)) points")
                    .accessibilityIdentifier("textWidthHandle")
                    .accessibilityAdjustableAction { setWidth(draft.frame.width + ($0 == .increment ? 20 : -20)) }
                    #if os(macOS)
                    .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                    #endif
                    .offset(x: 36, y: top)
            }
            .overlay(alignment: .topTrailing) {
                Button { editor.commitText() } label: {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.accentColor)
                        // 44 pt to tap, up and to the right of the box: its text and the width handle keep their touches.
                        .padding(.top, 26).padding(.trailing, 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain).offset(x: 38, y: -38).dsTooltip("Done")
                .accessibilityLabel("Done").accessibilityIdentifier("finishTextButton")
            }
    }
}

/// A found or cited passage. An outline as well as a tint, and a little wider than the words, so it stands out over ink,
/// highlighter and dark paper and cuts no letter off.
private struct MatchMark: View {
    let rect: CGRect
    let scale: CGFloat
    let current: Bool

    var body: some View {
        let tint: Color = current ? .orange : DS.token.accentBlue
        let shape = RoundedRectangle(cornerRadius: DS.radius.row / 2)
        shape.fill(tint.opacity(current ? 0.35 : 0.16))
            .overlay(shape.strokeBorder(tint, lineWidth: current ? 2 : 1))
            .frame(width: (rect.width + 8) * scale, height: (rect.height + 2) * scale)
            .offset(x: (rect.minX - 4) * scale, y: (rect.minY - 1) * scale)
            .allowsHitTesting(false).accessibilityElement().accessibilityLabel("Search match")
    }
}
