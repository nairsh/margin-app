import MarginCore
import Observation
import SwiftUI

enum EditorTool: String, CaseIterable {
    case pen, pencil, highlighter, eraser, lasso, text, shapes, sticky, laser
    /// Raw-value title: feeds accessibility labels, so it must not change.
    var title: String { rawValue.capitalized }
    /// Its button's UI-test identifier in every toolbar. Written out: `scripts/check.sh` looks for them.
    var identifier: String {
        switch self {
        case .pen: "toolPen"
        case .pencil: "toolPencil"
        case .highlighter: "toolHighlighter"
        case .eraser: "toolEraser"
        case .lasso: "toolLasso"
        case .text: "toolText"
        case .shapes: "toolShapes"
        case .sticky: "toolSticky"
        case .laser: "toolLaser"
        }
    }
    /// What people read (menu, tooltips).
    var label: String {
        switch self { case .shapes: "Shape"; case .sticky: "Sticky Note"; case .laser: "Laser Pointer"; default: title }
    }
    var symbol: String {
        switch self { case .pen: "pencil.tip"; case .pencil: "pencil"; case .highlighter: "highlighter"; case .eraser: "eraser"; case .lasso: "lasso"; case .text: "textformat"; case .shapes: "square.on.circle"; case .sticky: "note.text"; case .laser: "laser.burst" }
    }
    var shortcut: Character { switch self { case .lasso: "v"; case .laser: "l"; case .pencil: "2"; case .shapes: "s"; case .sticky: "n"; default: rawValue.first! } }
    /// The shortcut as tooltips show it.
    var shortcutLabel: String { String(shortcut).uppercased() }
    var widthPresets: [Float] {
        self == .highlighter ? [10, 18, 28] : self == .eraser ? [6, 12, 24] : [1.5, 2.5, 5]
    }
    var defaultFavorites: [ColorRGBA] {
        self == .highlighter ? Array(ColorRGBA.highlighterPalette.prefix(4)) : [.black, .inkBlue, .inkRed]
    }
    /// The Figma icon, where there is one (`symbol` otherwise).
    var iconAsset: String? {
        switch self {
        case .pen: "EditorToolbarPen"
        case .highlighter: "EditorToolbarHighlighter"
        case .eraser: "EditorToolbarEraser"
        case .lasso: "EditorToolbarLasso"
        case .shapes: "EditorToolbarShapes"
        case .text: "EditorToolbarText"
        default: nil
        }
    }
    /// The width a new tool starts with (and legacy favourite colours migrate to).
    var defaultWidth: Float { self == .highlighter ? 18 : self == .eraser ? 12 : 2.5 }
    /// N2: the presets a tool starts with. The iPad toolbar shows the pen's and, while it is active, the highlighter's.
    var defaultPresets: [PenPreset] {
        #if os(iOS)
        if self == .pen && UIDevice.current.userInterfaceIdiom == .pad {
            return [
                PenPreset(color: .black, width: defaultWidth),
                PenPreset(color: ColorRGBA.inkPalette[2], width: 1.5),    // blue
                PenPreset(color: ColorRGBA.inkPalette[6], width: 3.5),    // red
                PenPreset(color: ColorRGBA.inkPalette[4], width: 1.5),    // green
            ]
        }
        #endif
        var colors = defaultFavorites
        #if os(iOS)
        if self == .pen { colors.append(.inkGreen) }
        #endif
        return colors.map { PenPreset(color: $0, width: defaultWidth) }
    }
    var defaultOptions: EditorState.Options {
        EditorState.Options(color: self == .highlighter ? ColorRGBA.highlighterPalette[0] : .black, width: defaultWidth)
    }
}

struct EditorNotice: Equatable {
    /// `undoable` shows an Undo button; `skipped` (an undo that kept another device's edit) must not, since Undo
    /// there would run an older step; `info` is a hint with nothing to undo.
    enum Kind { case info, undoable, skipped }
    let text: String
    var kind: Kind = .info
    /// "Undo" for something outside this notebook (another one was moved to Recently Deleted). An edit here doesn't end it.
    var undo: (@MainActor @Sendable () -> Void)?
    var offersUndo: Bool { kind == .undoable || undo != nil }
    /// A repeated notice with the same text is still a new one (VoiceOver announces it again).
    let id = UUID()

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

@MainActor @Observable
final class EditorState {
    let document: NotebookDocument
    let pdfRenderer = PDFPageRenderer()
    @ObservationIgnored private let pdfText = PDFTextLines()
    var tilePages: Set<UUID> = []
    /// Runs from the tap that opened the notebook until its first tile is drawn (docs/benchmarks.md).
    @ObservationIgnored var opening: Signposts.Interval?
    var searchHit: SearchHit?
    /// The one find model (V3.5 phase 5d): query, scope, matches, current match and whether find is open. The find
    /// bar, the compact search bar and the Mac sidebar all read it, so resizing or switching tabs can't strand
    /// highlights or a query. `searchHit` is its current match.
    var find = DocumentFind()
    /// Bumped by ⌘F so an open find bar takes focus again.
    var findFocusRequest = 0
    private var highlightTask: Task<Void, Never>?

    /// The find bar takes the keyboard when it opens. Not when a result of the library's search brought it: the page is to be read.
    @ObservationIgnored private(set) var findTakesFocus = true
    /// While All Pages is open, the page the person came from and goes back to: Undo there changes the pages, not the place.
    @ObservationIgnored var placeToKeep: UUID?

    /// A result of the library's search: its page, with find open on the same words, so the other matches are a tap away
    /// and Done clears the marks.
    func openFind(_ query: String, at hit: SearchHit) {
        showSearchHit(hit)
        findTakesFocus = false
        find.open(query, startingOn: hit.pageID)
    }

    /// The find bar's current match: scrolls to it and keeps it highlighted while the bar is open (no 6 s timeout).
    func showFindMatch(_ hit: SearchHit, scrolls: Bool = true) {
        highlightTask?.cancel()
        searchHit = hit
        if scrolls { scrollRequest = hit.pageID ?? document.notebook.pages.first?.id }
    }

    /// ⌘F and the find buttons: open find, or focus its field again when it is already open.
    func openFind() {
        findTakesFocus = true
        find.open()
        findFocusRequest += 1
    }

    /// Done, Esc and close: find closes and every highlight goes. The query stays for the next ⌘F.
    func endFind() {
        highlightTask?.cancel()
        searchHit = nil
        find.close()
    }

    /// The find UI that drew the matches went away (resize, tab switch): drop them and the highlight. The query
    /// stays and find stays open, so the UI that shows next searches again and restores them, on the page being read by then.
    func clearFindMatches() {
        highlightTask?.cancel()
        searchHit = nil
        find.leave(on: currentPageID)
    }

    /// The document title menu's commands that need the open editor. The tab row has the same menu, outside the editor's view.
    var titleCommands: CommandHandlers {
        var h = CommandHandlers()
        h.add(.findInDocument, identifier: "notebookSearchButton") { [self] in openFind() }
        // Read when it runs, not here: the workspace would be drawn again at every page turn.
        h.add(.pageTemplate) { [self] in if let currentPageID { panel = .template([currentPageID]) } }
        // The editor's export knows the current page; it wins over the library's sheet for the open document.
        h.add(.export, identifier: "exportMenuButton") { [self] in open(.export) }
        return h
    }

    func showSearchHit(_ hit: SearchHit, scrolls: Bool = true) {
        searchHit = hit
        if scrolls { scrollRequest = hit.pageID ?? document.notebook.pages.first?.id }
        fadeSearchHit()
    }
    /// The mark goes after 6 s. A passage Ask AI cites stays while its answer is open: closing that starts the 6 s.
    private func fadeSearchHit() {
        highlightTask?.cancel()
        guard askAI == nil else { return }
        highlightTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            self?.searchHit = nil
        }
    }
    var tool = EditorTool.pen {
        didSet {
            guard tool != oldValue else { return }
            previousTool = oldValue
            toolBeforeImage = nil
            previousDrewShapes = shapeTool
            shapeTool = false
            canvasMenu = nil
        }
    }
    /// The tool before this one, for the Pencil's double-tap and squeeze.
    private(set) var previousTool = EditorTool.pen
    /// The pen before this tool was drawing shapes.
    @ObservationIgnored private var previousDrewShapes = false
    /// The Pencil asks the toolbar on screen for the tool's pop-up; the toolbar clears it.
    var toolOptionsRequest: UUID?
    /// The per-tool options model lives in MarginCore (V3.5 phase 5a: presets, eraser mode, highlighter mode).
    typealias Options = ToolOptions
    /// Shared by every tab and window.
    private let toolOptions: ToolOptionsStore
    private var options: [String: Options] {
        get { toolOptions.options }
        set { toolOptions.options = newValue }
    }
    /// Any tool's options, whichever tool is selected. `ToolOptionsStore` fills in every tool.
    subscript(options tool: EditorTool) -> Options {
        get { options[tool.rawValue] ?? tool.defaultOptions }
        set { options[tool.rawValue] = newValue }
    }
    private(set) var currentOptions: Options {
        get { self[options: tool] }
        set { self[options: tool] = newValue }
    }
    var strokeInput: StrokeInput {
        StrokeInput(tool: tool, options: currentOptions, drawnShape: drawnShape, shapeTool: shapeTool, laserLine: laserLine, rectangularLasso: rectangularLasso, lassoKinds: lassoKinds)
    }
    /// Erasing has no ink colour. The toolbar sets the ink for the pen you return to.
    var toolbarInkColor: ColorRGBA {
        get { tool == .eraser ? self[options: .pen].color : color }
        set {
            if tool == .eraser { self[options: .pen].color = newValue }
            else { color = newValue }
        }
    }
    var color: ColorRGBA { get { currentOptions.color } set { currentOptions.color = newValue } }
    var width: Float { get { currentOptions.width } set { currentOptions.width = newValue } }
    var penStyle: PenStyle { get { currentOptions.penStyle } set { currentOptions.penStyle = newValue } }
    /// The default for new boxes; with a box open it styles the selection instead (ADR-030).
    var fontSize: CGFloat {
        get { rich.isEditing ? CGFloat(rich.current.fontSize ?? textDraft?.fontSize ?? 17) : currentOptions.fontSize }
        set { currentOptions.fontSize = newValue; if !rich.setSize(Double(newValue)) { textDraft?.fontSize = newValue } }
    }
    /// Colour from the tray, panel or toolbar: the selection's colour while a box is open.
    func applyTextColor(_ c: ColorRGBA) { if !rich.setColor(c) { textDraft?.color = c } }
    /// A tapped swatch or a picked custom colour: the tool's ink, and the open text box.
    func pickColor(_ c: ColorRGBA) {
        color = c
        applyTextColor(c)
    }
    var favorites: [ColorRGBA] { favorites(for: tool) }
    /// A tool's favourites are its presets' colours (V3.5 phase 5a); an empty list falls back to the defaults.
    func favorites(for tool: EditorTool) -> [ColorRGBA] {
        let saved = self[options: tool].presets
        return saved.isEmpty ? tool.defaultFavorites : saved.map(\.color)
    }
    func favoriteColor() {
        if !favorites.contains(color) { currentOptions.addPreset() }
    }
    func removeFavorite(_ value: ColorRGBA) {
        let remaining = favorites.filter { $0 != value }
        if !remaining.isEmpty { currentOptions.presets.removeAll { $0.color == value } }
    }

    // MARK: V3.5 tool pop-ups (N2, T2a, T2b)

    /// Whose presets the iPad toolbars show: the highlighter's while it is active (T2b), otherwise the pen's.
    var presetTool: EditorTool { tool == .highlighter ? .highlighter : .pen }
    var toolbarPresetOptions: Options { options[presetTool.rawValue] ?? presetTool.defaultOptions }

    func isToolbarPresetSelected(_ preset: PenPreset) -> Bool {
        tool == presetTool && color == preset.color && width == preset.width && penStyle == preset.penStyle
    }

    func applyToolbarPreset(_ preset: PenPreset) {
        let target = presetTool
        if tool != target { selectTool(target) }   // another pen for the shapes: they go on
        if tool == target { applyPreset(preset) }
    }

    func addToolbarPreset() {
        var changed = toolbarPresetOptions
        changed.addPreset()
        options[presetTool.rawValue] = changed
    }

    /// The toolbar always keeps at least one chip.
    func removeToolbarPreset(_ preset: PenPreset) {
        var changed = toolbarPresetOptions
        guard changed.presets.count > 1 else { return }
        changed.removePreset(id: preset.id)
        options[presetTool.rawValue] = changed
    }

    /// N2 "Pens in toolbar": the current tool's presets, in order.
    var presets: [PenPreset] { currentOptions.presets }
    /// One tap on a preset switches type, colour and width together (and recolours an open text box).
    func applyPreset(_ preset: PenPreset) {
        currentOptions.apply(preset)
        applyTextColor(preset.color)
    }
    /// N2 "Add pen": the current settings become a preset.
    func addCurrentPreset() { currentOptions.addPreset() }
    /// N2 "Edit": remove a preset. The toolbar always keeps at least one chip.
    func removePreset(_ preset: PenPreset) {
        guard currentOptions.presets.count > 1 else { return }
        currentOptions.removePreset(id: preset.id)
    }
    /// N2: off = every sample draws at full width, whatever the pen's pressure.
    var pressureSensitive: Bool { get { currentOptions.pressureSensitive } set { currentOptions.pressureSensitive = newValue } }
    /// Scribbling over ink with the pen or pencil erases it.
    var scribbleErases: Bool {
        get { self[options: .pen].scribbleErases ?? false }
        set { self[options: .pen].scribbleErases = newValue }
    }
    var pixelEraser: Bool { self[options: .eraser].eraserMode == .partial }
    /// T2b: a highlight along the text of a PDF follows its lines.
    var highlighterSnapsToText: Bool {
        get { self[options: .highlighter].snapsToText ?? true }
        set { self[options: .highlighter].snapsToText = newValue }
    }
    /// "Snap Drawn Shapes": the pen draws clean shapes. A tool like the others: picking one, the pen too, ends it.
    private(set) var shapeTool = false
    func toggleShapeSnap() {
        guard commitText() else { return }
        guard !shapeTool else { shapeTool = false; return }
        selectTool(.pen)
        shapeTool = tool == .pen
    }
    /// The tool whose button shows as chosen. Drawing shapes has a button of its own, so the pen's doesn't then.
    func isChosen(_ value: EditorTool) -> Bool { tool == value && !(value == .pen && shapeTool) }
    var drawnShape = DrawnShape.rectangle
    var laserLine = false
    var stickyFill = ColorRGBA(r: 250, g: 231, b: 120)
    var rectangularLasso = false
    /// What the lasso picks up; never empty.
    var lassoKinds = Set(LassoKind.allCases)
    var drawWithFinger: Bool { get { toolOptions.drawWithFinger } set { toolOptions.drawWithFinger = newValue } }
    var scrollRequest: UUID?
    /// The page sidebar's tab (Pages / Bookmarks / Outline); N10 "Bookmarks" sets it before opening the sidebar.
    var pageSidebarSegment: PageNavigator.Segment = .pages
    /// The page a VoiceOver page turn went to; its canvas takes the VoiceOver cursor once it is on screen.
    var voiceOverFocusPage: UUID?
    var notice: EditorNotice?
    @ObservationIgnored private var announcedNotice: UUID?
    func undoNotice() {
        guard let undo = notice?.undo else { return self.undo() }
        notice = nil
        undo()
    }
    /// The notice as a toast. Only "done, and you can undo it" goes by itself: the others explain something.
    func noticeToast(undo: String, _ identifier: String) -> MToastItem? {
        notice.map { notice in
            let canUndo = notice.offersUndo
            return MToastItem(id: notice.id.uuidString, message: notice.text, actionTitle: canUndo ? "Undo" : nil,
                              actionIdentifier: undo, action: { [weak self] in self?.undoNotice() }, stays: !canUndo,
                              announces: false, identifier: identifier)
        }
    }
    /// The notice's text for VoiceOver, once per notice: each new view asks (the next tab, a split or resized window).
    func takeUnannouncedNotice() -> String? {
        guard let notice, notice.id != announcedNotice else { return nil }
        announcedNotice = notice.id
        return notice.text
    }
    var panel: EditorPanel?
    /// Asks the editor to start renaming the notebook (an alert; the tab menu renames in its own name field).
    var renameRequested = false
    /// The page most on screen, mirrored from the editor view so the tab menu can say "Pages 2 of 5".
    var currentPageID: UUID? { didSet { pageToStartOn = currentPageID } }
    /// The same, for `EditorView.init`: it runs in the body around the view, which must not follow every page turn.
    @ObservationIgnored private(set) var pageToStartOn: UUID?
    /// The Ask AI panel's scope; nil = closed. Shown only while `AskAI.gate` allows (`LibraryStore.showsAI`).
    var askAI: AIScope? {
        didSet {
            if askAI != oldValue { askAIDetent = .large }
            if askAI == nil, oldValue != nil, searchHit != nil, !find.isOpen { fadeSearchHit() }
        }
    }
    /// The Ask AI sheet's height in compact width; a citation jump lowers it so the page shows (iPhone; iPad sheets
    /// ignore detents, so there the jump closes the sheet and `askAILast` brings the answer back on reopening).
    var askAIDetent = PresentationDetent.large
    /// The last answer, shown again when Ask AI reopens with the same scope. Memory only; cleared when AI turns off.
    @ObservationIgnored var askAILast: (scope: AIScope, answer: AIAnswer, title: String)?
    /// The question being typed. Here and not in the panel, which is a new one for each scope.
    var askAIQuestion = ""
    /// Misspelled handwriting per page, from the page's spelling pass (`SpellingLayer`).
    var misspellings: [UUID: [Misspelling]] = [:]
    /// The system checker's answer per word (nil = spelled right), so re-checks only look up new words.
    @ObservationIgnored var spellingCache: [String: [String]?] = [:]
    /// The word whose spelling popover is open.
    var spelling: SpellingTarget?
    /// Words the user chose to ignore while this notebook is open.
    var ignoredWords: Set<String> = []
    var syncTrashNotices: Set<UUID> = []

    /// Called by `SharedLibrary` after a sync merge into this notebook has been saved, with its `trashNotices`.
    func didApplySyncMerge(trashNotices: Set<UUID>) {
        syncTrashNotices.formUnion(trashNotices)
        syncTrashNotices.formIntersection(Set(document.trashedPages.map(\.id)))
        reconcilePages()
        refreshSelection()
        revision += 1
    }
    var errorMessage: String?
    var selection: [CanvasElement] = []
    var selectionPageID: UUID?
    var clipboard: [CanvasElement] = [] {
        didSet { clipboardChangeCount = ImageImport.clipboardChangeCount }
    }
    var clipboardChangeCount: Int?
    /// The menu a finger held on the page opened (`CanvasMenu`); the next touch closes it.
    var canvasMenu: CanvasPlace?
    var textDraft: TextElement? {
        // Typing is a later edit too, as in `change`: closing the box makes an undo step, and the notice's Undo would
        // take back the words instead of what it says.
        didSet { if oldValue == nil, textDraft != nil, notice?.kind == .undoable { notice = nil } }
    }
    var textPageID: UUID?
    var textOriginal: TextElement?
    /// The width handle is dragged, or was a moment ago: the end of that touch may still come to the page.
    var isResizingText: Bool { ProcessInfo.processInfo.systemUptime - lastTextResize < 0.3 }
    func textResized() { lastTextResize = ProcessInfo.processInfo.systemUptime }
    @ObservationIgnored private var lastTextResize: TimeInterval = 0
    /// The open box's native text view and its formatting actions.
    let rich = RichTextController()
    var revision = 0
    /// Saves this notebook, and keeps retrying after this editor closes. `change` and `gestureActivity` feed it.
    @ObservationIgnored private let saver: DocumentSaver
    /// The pages on screen, and which page views show each. When a split closes, the same page moves to a new view, and
    /// the old one can report that it went after the new one came: counted per view, the page stays visible.
    private var pageViews: [UUID: Set<UUID>] = [:]
    var visiblePages: Set<UUID> { Set(pageViews.keys) }

    /// Recording and playback for this notebook (docs/study-ai.md).
    let audio: AudioController

    init(document: NotebookDocument, library: LibraryStore, saver: DocumentSaver, toolOptions: ToolOptionsStore) {
        self.document = document
        self.toolOptions = toolOptions
        self.saver = saver
        audio = AudioController(library: library, document: document)
        saver.connect { [weak self] in self?.errorMessage = $0; return self != nil }
        audio.report = { [weak self] in self?.errorMessage = $0 }
        audio.notify = { [weak self] in self?.notice = EditorNotice(text: $0) }
        rich.draft = { [weak self] in self?.textDraft }
        rich.write = { [weak self] text, runs in
            self?.textDraft?.text = text; self?.textDraft?.runs = runs
            self?.saveOpenTextSoon()
        }
        rich.start = { [weak self] in self.flatMap { $0.tool == .text && $0.textOriginal == nil ? $0.startTextStyle : nil } }
        rich.showsLight = { [weak self] in
            guard let self, let draft = textDraft, draft.fillColor == nil, let page = page(textPageID) else { return false }
            return page.shownInk(.black, at: draft.frame.origin, over: (try? document.content(for: page.id).elements) ?? []) != .black
        }
        rich.done = { [weak self] in _ = self?.commitText() }
    }

    /// The saved "Draw with finger" choice; by default on for iPhone (and the simulator), off for iPad with Pencil.
    static var storedDrawWithFinger: Bool {
        if let saved = Prefs.drawWithFinger.stored { return saved }
        #if os(iOS)
        #if targetEnvironment(simulator)
        return true
        #else
        return UIDevice.current.userInterfaceIdiom == .phone
        #endif
        #else
        return true
        #endif
    }

    /// Back from the eraser, or with the Pencil's double-tap: the pen draws shapes again if it did. Choosing the pen itself ends that.
    func goBack(to value: EditorTool) {
        guard value != tool else { return }
        let shapes = value == previousTool && previousDrewShapes
        selectTool(value)
        if tool == value { shapeTool = shapes }
    }
    func selectTool(_ value: EditorTool) {
        if value == tool { shapeTool = false }
        guard value != tool, commitText() else { return }
        clearSelection()
        tool = value
    }

    @discardableResult func change(_ action: () throws -> Void) -> Bool {
        defer { refreshSelection() }
        // A later edit makes an Undo notice stale: its button would undo that edit instead.
        if notice?.kind == .undoable { notice = nil }
        do {
            try action()
            revision += 1
            saver.edited()
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    /// `change` once the open text box is saved. False when that fails: the box stays open and nothing else changes.
    @discardableResult func commitAndChange(_ action: () throws -> Void) -> Bool { commitText() && change(action) }
    /// Opens a panel once the open text box is saved.
    func open(_ panel: EditorPanel) { if commitText() { self.panel = panel } }

    /// nil once the page is gone.
    func page(_ id: UUID?) -> PageInfo? { document.notebook.pages.first { $0.id == id } }
    /// The page's place in the notebook; nil once it is gone.
    func pageIndex(of id: UUID?) -> Int? { document.notebook.pages.firstIndex { $0.id == id } }
    /// What people read; 1 for a page that is gone.
    func pageNumber(of id: UUID?) -> Int { (pageIndex(of: id) ?? 0) + 1 }

    /// A new page at `index` (nil: at the end), scrolled to. Saving the open text box can add a recovered page, so
    /// `index` is looked up after that.
    @discardableResult func addPage(at index: @autoclosure () -> Int?, paper: PaperStyle?, size: PageSize?, backing: PDFPageRef? = nil) -> Bool {
        commitAndChange { scrollRequest = try document.addPage(at: index(), paper: paper, size: size, backing: backing).id }
    }
    /// One tap, no sheet: the new page copies the template of the page before it, like Goodnotes. "New Page from
    /// Template…" picks one.
    func addPage(after id: UUID?, templates: PaperTemplates) {
        guard commitText() else { return }
        let page = self.page(id)
        addPage(at: pageIndex(of: id).map { $0 + 1 }, paper: page?.paper, size: page?.size, backing: templates.backing(like: page))
    }

    @discardableResult func apply(_ edit: NotebookDocument.PageEdit, pageID: UUID) -> Bool { change { try document.apply(edit, to: pageID) } }
    func undo() { step { try document.undo() } }
    func redo() { step { try document.redo() } }
    private func step(_ run: () throws -> UndoResult?) {
        guard commitText() else { return }
        clearSelection()
        var result: UndoResult?
        let placeWasGone = page(placeToKeep) == nil
        change { result = try run() }
        notice = nil
        guard let result else { return }
        if placeToKeep == nil { scrollRequest = result.pageID }
        else if placeWasGone, page(placeToKeep) != nil { scrollRequest = placeToKeep }   // deleted there, and back again
        if result.skipped > 0 {
            let text = "Part of this change was edited on another device, so it was kept."
            notice = EditorNotice(text: text + (result.kept > 0 ? " The rest is in Version History." : ""), kind: .skipped)
        }
    }
    func reconcilePages() {
        if let id = selectionPageID, page(id) == nil { clearSelection() }
        if let id = textPageID, page(id) == nil { _ = commitText() }
    }
    /// The tool in use when an image was added. Adding it takes the lasso, to place the image; a tap beside it or deleting
    /// it gives this one back. Choosing a tool or using the lasso for something else ends that.
    /// `previous`: what the Pencil's "previous tool" was then, because the lasso wasn't chosen by hand.
    private var toolBeforeImage: (tool: EditorTool, drewShapes: Bool, previous: EditorTool, previousDrewShapes: Bool)?
    /// Selects a newly added image, ready to be moved and resized.
    func place(_ image: CanvasElement, on pageID: UUID) {
        clearSelection()
        let before = toolBeforeImage ?? (tool, shapeTool, previousTool, previousDrewShapes)
        tool = .lasso
        toolBeforeImage = before.tool == .lasso ? nil : before
        selection = [image]
        selectionPageID = pageID
    }
    private func leavePlacedImage() {
        guard let before = toolBeforeImage else { return }
        tool = before.tool
        shapeTool = before.drewShapes
        previousTool = before.previous
        previousDrewShapes = before.previousDrewShapes
    }
    /// Whether the toolbar shows actions for the selection: not for one tapped line, which has its own small toolbar, nor
    /// for images alone, whose menu on the page has everything (and a color does nothing). The other tools stay in place then.
    var showsSelectionInToolbar: Bool {
        tool == .lasso && !showsLineToolbar && selectionTakesColor
    }
    var selectionTakesColor: Bool {
        selection.contains { if case .image = $0 { false } else { true } }
    }
    func clearSelection() { selection = []; selectionPageID = nil; showsLineToolbar = false }
    /// The selection is one tapped line or shape, with its small toolbar (`LineToolbar`, THE-133).
    private(set) var showsLineToolbar = false
    /// The line or shape a tap at `point` (page points) means; `scale`: view points per page point.
    func line(at point: CGPoint, on pageID: UUID, scale: CGFloat) -> Stroke? {
        guard let elements = try? document.content(for: pageID).elements else { return nil }
        return LineTap.stroke(at: point, in: elements, reach: 12 / max(scale, 0.1))
    }
    /// A tap opens the toolbar of the line under it, and beside one closes what is open. A finger's tap with any tool; the
    /// Pencil's and the mouse's only with the lasso, so that dots stay dots.
    func tapLine(at point: CGPoint, on pageID: UUID, scale: CGFloat) {
        let line = line(at: point, on: pageID, scale: scale)
        clearSelection()
        leavePlacedImage()
        guard let line, commitText() else { return }
        selection = [.stroke(line)]
        selectionPageID = pageID
        showsLineToolbar = true
    }
    /// Thickness and line style of the selected strokes, one undo step.
    func restyleSelection(width: Float? = nil, lineStyle: LineStyle? = nil) {
        guard let id = selectionPageID else { return }
        apply(.update(PageEditing.restyled(selection, width: width, lineStyle: lineStyle)), pageID: id)
    }
    /// The selection is a copy: after any edit or merge, take the page's current values, so the next move, resize or
    /// recolour can't write old ones back (THE-30).
    private func refreshSelection() {
        guard let id = selectionPageID, !selection.isEmpty else { return }
        selection = document.current(selection, on: id)
        if selection.isEmpty { clearSelection() }
    }

    /// The open text box, fitted to its words. An unedited box keeps its stored height, so opening and closing one changes
    /// nothing; a sticky note never shrinks below its square.
    private var fittedDraft: TextElement? {
        guard var draft = textDraft else { return nil }
        if draft.text != textOriginal?.text || draft.runs != textOriginal?.runs || draft.frame.width != textOriginal?.frame.width {
            let fit = PageRenderer.fittingHeight(draft)
            draft.frame.size.height = draft.fillColor == nil ? fit : max(textOriginal?.frame.height ?? draft.frame.height, fit)
        }
        return draft
    }

    @ObservationIgnored private var openTextSave: Task<Void, Never>?
    /// Text that is being typed is saved every 5 s, with the box still open: a killed app would lose all of it.
    private func saveOpenTextSoon() {
        guard openTextSave == nil else { return }
        openTextSave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            self?.openTextSave = nil
            self?.saveOpenText()
        }
    }
    func saveOpenText() {
        guard let draft = fittedDraft, let id = textPageID else { return }
        // A box that can't be saved now stays open; closing it tries again and says why.
        if (try? document.saveOpenText(draft, on: id, original: textOriginal)) == true { saver.edited() }
    }

    @discardableResult func commitText() -> Bool {
        rich.sync()
        guard let draft = fittedDraft, let id = textPageID else { return true }
        guard change({
            let result = try document.commitTextDraft(draft, on: id, original: textOriginal)
            if result.recoveredPage {
                scrollRequest = result.pageID
                notice = EditorNotice(text: "Your text was recovered on a new page because its page was deleted.")
            }
        }) else { return false }
        textDraft = nil
        textPageID = nil
        textOriginal = nil
        return true
    }

    /// "Rotate page" (ADR-028) for the current page or the sidebar's selected pages: one undo step. The lasso
    /// selection and a search highlight on a turned page hold the old geometry, so they are cleared.
    func rotatePages(_ ids: [UUID], clockwise: Bool) {
        guard !ids.isEmpty, commitText() else { return }
        if let page = selectionPageID, ids.contains(page) { clearSelection() }
        if let page = searchHit?.pageID, ids.contains(page) { searchHit = nil }
        change { try document.rotatePages(ids, clockwise: clockwise) }
    }

    /// "Some ink is outside this page" (ADR-028): turns the ink a turn left off the page back onto it, as if it was
    /// written before the page turned `quarterTurns` clockwise. One undo step, synced like any edit.
    func bringInkOntoPage(_ id: UUID, quarterTurns: Int) {
        guard commitText() else { return }
        if selectionPageID == id { clearSelection() }
        change { _ = try document.bringInkOntoPage(id, quarterTurns: quarterTurns) }
    }

    /// Puts text (an answer of Ask AI) in a new text box on the page being read, under what is there. One undo step.
    func insertText(_ text: String) {
        guard !text.isEmpty, commitText(), let id = currentPageID, let page = page(id) else { return }
        let margin: CGFloat = 40, left = min(80, page.size.width * 0.14), height = CGFloat(page.size.height)
        let bottom = (try? document.content(for: id))?.elements.map(\.bounds.maxY).max() ?? 0
        var box = TextElement(frame: CGRect(x: left, y: 0, width: page.size.width - left - margin, height: 10), text: text)
        box.frame.size.height = PageRenderer.fittingHeight(box)
        // Longer than the page: smaller letters, down to a size that still reads.
        while box.frame.height > height - 2 * margin, box.fontSize > 10 {
            box.fontSize -= 1
            box.frame.size.height = PageRenderer.fittingHeight(box)
        }
        guard box.frame.height <= height - 2 * margin else {
            notice = EditorNotice(text: "This text is too long for one page. Copy it and paste the parts you need.")
            return
        }
        let below = max(bottom + 16, margin), lowest = max(margin, height - margin - box.frame.height)
        box.frame.origin.y = min(below, lowest)
        // No free place, or a PDF, whose own words aren't known here: on a note, so it can be read and moved.
        if below > lowest || page.pdfBacking != nil { box.fillColor = stickyFill; box.color = .black }
        guard apply(.add([.text(box)]), pageID: id) else { return }
        notice = EditorNotice(text: "Added to page \(pageNumber(of: id)).", kind: .undoable)
    }

    /// T2a "Clear page…": removes every element of the page as one undo step. The pop-up asks for
    /// confirmation first; Undo (button, ⌘Z or the toast) brings it all back.
    func clearPage(_ id: UUID) {
        guard commitText() else { return }
        clearSelection()
        if searchHit?.pageID == id { searchHit = nil }
        let number = pageNumber(of: id)
        do {
            let ids = try document.content(for: id).elements.map(\.id)
            guard !ids.isEmpty else {
                notice = EditorNotice(text: "Page \(number) is already empty.")
                return
            }
            guard change({ try document.apply(.remove(ids), to: id) }) else { return }
        } catch { errorMessage = error.localizedDescription; return }
        notice = EditorNotice(text: "Page \(number) cleared.", kind: .undoable)
    }

    func deletePage(_ id: UUID) {
        guard document.notebook.pages.count > 1 else { return }
        guard commitText() else { return }
        clearSelection()
        let number = pageNumber(of: id)
        guard change({ try document.removePage(id) }) else { return }
        notice = EditorNotice(text: "Page \(number) deleted.", kind: .undoable)
        reconcilePages()
    }

    // MARK: Several pages (T5 Manage pages, B11). Each is one undo step; the toast offers Undo.

    /// Moves the pages as one block to the insertion gap (`PageArrangement`).
    @discardableResult func movePages(_ ids: [UUID], toGap gap: Int) -> Bool {
        guard commitText() else { return false }
        var moved = false
        guard change({ moved = try document.movePages(ids, toGap: gap) }), moved else { return false }
        let first = (document.notebook.pages.firstIndex { ids.contains($0.id) } ?? 0) + 1
        notice = EditorNotice(text: ids.count == 1 ? "Moved to page \(first)." : "\(ids.count) pages moved.", kind: .undoable)
        return true
    }

    func duplicatePages(_ ids: [UUID]) {
        guard commitText(), !ids.isEmpty else { return }
        var copies: [PageInfo] = []
        guard change({ copies = try document.duplicatePages(ids) }) else { return }
        notice = EditorNotice(text: copies.count == 1 ? "Page duplicated." : "\(copies.count) pages duplicated.", kind: .undoable)
    }

    /// Several pages at once; the caller confirms first. A notebook keeps one page.
    func deletePages(_ ids: [UUID]) {
        guard PageArrangement.canDelete(Set(ids), from: document.notebook.pages.map(\.id)), commitText() else { return }
        clearSelection()
        guard change({ try document.removePages(ids) }) else { return }
        notice = EditorNotice(text: ids.count == 1 ? "Page deleted." : "\(ids.count) pages deleted.", kind: .undoable)
        reconcilePages()
    }

    func toggleBookmarks(_ ids: [UUID]) {
        let pages = document.notebook.pages.filter { ids.contains($0.id) }
        let on = PageArrangement.bookmarkTurnsOn(pages)
        guard change({ try document.setBookmarked(on, forPages: ids) }) else { return }
        notice = EditorNotice(text: on ? "Bookmarked." : "Bookmark removed.", kind: .undoable)
    }

    func finishGesture(_ stroke: FinishedStroke, on pageID: UUID, scale: CGFloat = 1) {
        #if DEBUG
        let points = TestHooks.current.scribble && stroke.input.tool == .pen ? ScribbleFixture.scribble(stroke.points) : stroke.points
        #else
        let points = stroke.points
        #endif
        let startedAt = stroke.startedAt
        let tool = stroke.input.tool, options = stroke.input.options
        let pixelEraser = options.eraserMode == .partial
        guard !points.isEmpty else { return }
        // Ephemeral pointer input must never reach document edits or spelling actions.
        guard tool != .laser else { return }
        // Writing on: a found or cited passage was read. The find bar keeps its own marks.
        if !find.isOpen, searchHit != nil { highlightTask?.cancel(); searchHit = nil }
        if showsLineToolbar { clearSelection() }
        // A tap on a misspelled word's underline opens its suggestions instead of leaving a dot. Not the eraser:
        // tapping a word to erase it is a real action.
        if tool != .eraser, tool != .sticky, tool != .shapes, isTap(points), let first = points.first,
           openSpelling(at: CGPoint(x: CGFloat(first.x), y: CGFloat(first.y)), on: pageID) { return }
        let color = options.color, width = options.width, penStyle = options.penStyle
        let locations = points.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }
        switch tool {
        case .pen, .pencil, .highlighter:
            // T2b "Straight": the canvas showed it like this too, the highlight is the ruler-straight line from touchdown to pen-up.
            let points = tool == .highlighter && options.highlighterMode == .straight ? StrokeGeometry.straightened(points) : points
            let original = Stroke(tool: tool == .highlighter ? .highlighter : tool == .pencil ? .pencil : .pen, color: color, width: width, points: points, penStyle: penStyle, startedAt: startedAt)
            if tool == .highlighter, !stroke.snap, options.snapsToText ?? true, let lines = textHighlight(original, on: pageID) {
                apply(.add(lines.map { .stroke($0) }), pageID: pageID)
                return
            }
            guard apply(.add([.stroke(original)]), pageID: pageID) else { return }
            #if os(iOS)
            // While shapes are drawn too: a scribble over ink is no shape. Not after a hold, which asks for one.
            if tool != .highlighter, stroke.shape == nil, scribbleErases, eraseScribbled(by: original, on: pageID) { return }
            #endif
            // Two history steps: undoing the snap returns the actual input, then undo removes it.
            if stroke.snap, let clean = stroke.shape.map({ ShapeRecognizer.cleanStroke(original, as: $0) }) ?? ShapeRecognizer.snap(original), clean != original { apply(.update([.stroke(clean)]), pageID: pageID) }
        case .eraser:
            // T2a "Erase highlighter only": the same filter drives the live preview (CanvasLayers) and the commit.
            var erased = false
            let changed = change {
                let elements = try document.content(for: pageID).elements
                // What the canvas showed, or the drag again when the page changed under it.
                let session = PageEditing.EraserSession.finished(
                    stroke.erased,
                    points: locations,
                    elements: elements,
                    radius: CGFloat(width),
                    pixelEraser: pixelEraser,
                    eraseHighlighterOnly: options.eraseHighlighterOnly
                )
                let result = session.commitResult()
                erased = !result.removedIDs.isEmpty
                guard erased else { return }
                if pixelEraser {
                    try document.apply(.replace(remove: result.removedIDs, add: result.replacementPieces), to: pageID)
                } else {
                    try document.apply(.remove(result.removedIDs), to: pageID)
                }
            }
            // T2a: "Switch back to the pen after erasing" (only when the gesture erased something).
            if changed, erased, options.switchBackToPen { goBack(to: .pen) }
        case .lasso:
            let kinds = stroke.input.lassoKinds
            if isTap(points), let first = locations.first {
                if kinds.contains(.handwriting) { tapLine(at: first, on: pageID, scale: scale) } else { clearSelection(); leavePlacedImage() }
                return
            }
            toolBeforeImage = nil
            do {
                let elements = try document.content(for: pageID).elements
                let ids = Set(stroke.input.rectangularLasso
                    ? PageEditing.elementIDs(inSelectionRect: locations.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }, in: elements)
                    : PageEditing.elementIDs(insideLasso: locations, in: elements))
                let found = elements.filter { ids.contains($0.id) }
                selection = found.filter { kinds.contains(LassoKind($0)) }
                selectionPageID = pageID
                if selection.isEmpty, !found.isEmpty {
                    notice = EditorNotice(text: "The lasso selects only \(LassoKind.list(kinds)). Tap it again to change that.")
                }
            } catch { errorMessage = error.localizedDescription }
        case .shapes:
            // A click without a drag is not a shape.
            if let a = locations.first, let b = locations.last, hypot(b.x - a.x, b.y - a.y) >= 4 {
                apply(.add([.stroke(stroke.input.drawnShape.stroke(from: a, to: b, color: color, width: width, startedAt: startedAt))]), pageID: pageID)
            }
        case .sticky:
            guard commitText(), let point = locations.first,
                  let page = self.page(pageID) else { return }
            textPageID = pageID
            textOriginal = nil
            textDraft = TextElement(frame: CGRect(x: max(0, min(point.x, page.size.width - 180)), y: max(0, min(point.y, page.size.height - 180)), width: 180, height: 180), text: "", fontSize: options.fontSize, color: color, fillColor: stickyFill)
        case .text, .laser: break // Inline text editing is presented by PageView.
        }
    }

    /// Whether the highlighter follows the lines of text on this page: it shows them while it draws.
    func highlightsText(on page: PageInfo) -> Bool { tool == .highlighter && highlighterSnapsToText && page.pdfBacking != nil }
    func textHighlight(_ points: [StrokePoint], on pageID: UUID) -> [Stroke]? {
        let options = self[options: .highlighter]
        return textHighlight(Stroke(tool: .highlighter, color: options.color, width: options.width, points: points), on: pageID)
    }

    /// Opens the PDF for the first highlight on this page, off the main thread: during the stroke it would hold up the ink.
    func prepareTextHighlight(on page: PageInfo) async {
        guard highlightsText(on: page), let ref = page.pdfBacking else { return }
        await pdfText.prepare(ref, assetURL: document.assetURL(ref.assetID))
    }

    /// The highlight as one stroke per line of the PDF's text; nil when it isn't along text.
    private func textHighlight(_ stroke: Stroke, on pageID: UUID) -> [Stroke]? {
        guard let ref = page(pageID)?.pdfBacking,
              let ends = TextHighlight.ends(of: stroke.points), let elements = try? document.content(for: pageID).elements else { return nil }
        let text = pdfText.text(from: ends.from, to: ends.to, on: ref, assetURL: document.assetURL(ref.assetID))
        return TextHighlight.strokes(from: text.from, to: text.to, lines: text.lines, like: stroke, over: elements)
    }

    /// Scribble to erase (THE-102), a step of its own after the stroke was added, like shape snap: if it was meant as ink,
    /// one Undo brings everything back, the new stroke included.
    private func eraseScribbled(by scribble: Stroke, on pageID: UUID) -> Bool {
        guard let elements = try? document.content(for: pageID).elements else { return false }
        let ids = ScribbleErase.strokeIDs(under: scribble.points, in: elements.filter { $0.id != scribble.id })
        guard !ids.isEmpty, apply(.remove(ids + [scribble.id]), pageID: pageID) else { return false }
        notice = EditorNotice(text: "Scribbled out.", kind: .undoable)
        return true
    }

    /// Under 4 pt of movement and 0.3 s.
    func isTap(_ points: [StrokePoint]) -> Bool {
        guard let first = points.first, let last = points.last else { return false }
        return last.timeOffset - first.timeOffset < 0.3 && points.allSatisfy { hypot($0.x - first.x, $0.y - first.y) < 4 }
    }

    /// Opens the suggestions for a tap (page points) on an underline zone: the word's lower quarter and just below
    /// it, so dots and fixes written into the word itself still draw. Also the canvas's finger tap while finger
    /// drawing is off. False when no underline is there.
    @discardableResult func openSpelling(at point: CGPoint, on pageID: UUID) -> Bool {
        guard let word = misspelling(at: point, on: pageID) else { return false }
        spelling = SpellingTarget(pageID: pageID, word: word)
        return true
    }

    /// The underlined word whose tap zone holds this point (page points), if any.
    func misspelling(at point: CGPoint, on pageID: UUID) -> Misspelling? {
        guard let words = misspellings[pageID] else { return nil }
        return words.first { (word: Misspelling) -> Bool in SpellingTarget.tapZone(word.rect).contains(point) }
    }

    /// The canvas's finger tap only takes touches that start on an underline, so finger scrolls, pinches and taps
    /// elsewhere never wait for it.
    func hasMisspelling(at point: CGPoint, on pageID: UUID) -> Bool {
        misspelling(at: point, on: pageID) != nil
    }

    func moveSelection(dx: CGFloat, dy: CGFloat) {
        guard let id = selectionPageID else { return }
        let moved = PageEditing.translate(selection, dx: dx, dy: dy)
        if carryLinks(.update(moved), pageID: id, applying: CGAffineTransform(translationX: dx, y: dy)) { selection = moved }
    }
    func deleteSelection() {
        if let id = selectionPageID { apply(.remove(selection.map(\.id)), pageID: id) }
        clearSelection()
        leavePlacedImage()
    }
    func cutSelection() { clipboard = selection; deleteSelection() }
    func duplicateSelection() {
        guard let id = selectionPageID else { return }
        clipboard = selection
        paste(into: id)
    }
    /// In page points; null without a selection.
    var selectionBounds: CGRect { selection.reduce(CGRect.null) { $0.union($1.bounds) } }
    func selectAll(on pageID: UUID) {
        do {
            selection = try document.content(for: pageID).elements
            selectionPageID = pageID
            showsLineToolbar = false
        } catch { errorMessage = error.localizedDescription }
    }
    /// A resize from the menu (`around` nil = the old fixed anchor) or from a corner-handle drag, where
    /// `around` is the opposite corner. The factor clamps to 0.1…10 (`PageEditing.handleScale`).
    func resizeSelection(by factor: CGFloat, around anchor: CGPoint? = nil) {
        guard let id = selectionPageID else { return }
        let at = anchor ?? selectionBounds.origin
        let clamped = min(max(factor, 0.1), 10)
        let resized = PageEditing.scale(selection, by: clamped, around: at, scaleInkWidth: false)
        if carryLinks(.update(resized), pageID: id, applying: PageEditing.scaling(by: clamped, around: at)) { selection = resized }
    }
    /// N3 "Move to page": the selection lands on another page, keeping its positions; one undo step
    /// (`NotebookDocument.moveElements`), and the toast offers Undo.
    func moveSelection(toPage target: UUID) {
        guard commitText(), let source = selectionPageID, source != target else { return }
        var moved = 0
        guard change({ moved = try document.moveElements(Set(selection.map(\.id)), from: source, to: target) }), moved > 0 else { return }
        clearSelection()
        notice = EditorNotice(text: "Moved to page \(pageNumber(of: target)).", kind: .undoable)
    }
    /// N3 "Move to page ▸ New Page": inserts a page right after this one and moves the selection there.
    /// Two undo steps (the new page, then the move), so Undo first brings the ink back here.
    func moveSelectionToNewPage() {
        guard let source = selectionPageID else { return }
        var page: PageInfo?
        guard change({ page = try document.addPage(at: pageNumber(of: source)) }), let page else { return }
        moveSelection(toPage: page.id)
    }
    /// The edit plus the links inside the selection, moved the same way, as one undo step (ADR-019).
    private func carryLinks(_ edit: NotebookDocument.PageEdit, pageID: UUID, applying t: CGAffineTransform) -> Bool {
        let links = page(pageID)?.links ?? []
        return change { try document.apply(edit, to: pageID, links: PageEditing.links(links, inside: selectionBounds, applying: t)) }
    }
    /// `point`: the middle of what is pasted, moved so that all of it is on the page if it fits; nil: a little beside where it was copied.
    func paste(into id: UUID, at point: CGPoint? = nil) {
        // A copy is a new element. Existing ids are preserved for all updates.
        let copied = clipboard.map { $0.withNewID() }
        let box = copied.reduce(CGRect.null) { $0.union($1.bounds) }
        var by = CGPoint(x: 20, y: 20)
        if let point, !box.isNull {
            let page = page(id).map { CGSize(width: $0.size.width, height: $0.size.height) }
            func start(_ middle: CGFloat, _ length: CGFloat, _ room: CGFloat?) -> CGFloat {
                guard let room, length <= room else { return middle - length / 2 }
                return min(max(0, middle - length / 2), room - length)
            }
            by = CGPoint(x: start(point.x, box.width, page?.width) - box.minX, y: start(point.y, box.height, page?.height) - box.minY)
        }
        selection = box.isNull ? [] : PageEditing.translate(copied, dx: by.x, dy: by.y)
        selectionPageID = id
        apply(.add(selection), pageID: id)
    }
    func recolorSelection(_ color: ColorRGBA) {
        guard let id = selectionPageID else { return }
        selection = selection.map { element in
            switch element {
            case .stroke(var s): s.color = color; return .stroke(s)
            case .text(var t): t.color = color; return .text(t)
            case .image: return element
            }
        }
        apply(.update(selection), pageID: id)
    }

    func pageVisibility(_ id: UUID, visible: Bool, in view: UUID) {
        if visible { pageViews[id, default: []].insert(view) } else { pageViews[id]?.remove(view) }
        if pageViews[id]?.isEmpty == true { pageViews[id] = nil }
        let visiblePages = self.visiblePages
        let pages = document.notebook.pages
        var keeping = Set<UUID>()
        for (index, page) in pages.enumerated() where visiblePages.contains(page.id) {
            for neighbor in max(0, index - 2)...min(pages.count - 1, index + 2) { keeping.insert(pages[neighbor].id) }
        }
        document.trimCache(keeping: keeping)
        // Every page view reads it: assign only a real change, or each scroll event redraws them all.
        if tilePages != keeping { tilePages = keeping }
    }

    func gestureActivity(_ active: Bool, on pageID: UUID) {
        if active { canvasMenu = nil; drawnPageID = pageID }
        saver.gestureActivity(active)
        if isDrawing != saver.isGestureActive { isDrawing = saver.isGestureActive }
    }
    /// A stroke is being drawn. Observable, unlike the saver's.
    private(set) var isDrawing = false
    /// The page under the pen while `isDrawing`; then the last one written on.
    @ObservationIgnored private(set) var drawnPageID: UUID?
    /// The user's hand is on it: a stroke or a recording that something from outside must not cut off.
    var isBusy: Bool { isDrawing || audio.recordingSince != nil }

    /// Its pages are shown in some window. Editors are shared by all of them.
    var isOnScreen: Bool { !visiblePages.isEmpty }
    /// What keeps this editor in memory while its tab is hidden (`TabsModel.releasable`).
    var holds: EditorHolds {
        var holds: EditorHolds = []
        if !saver.isOnDisk { holds.insert(.unsaved) }
        if textDraft != nil { holds.insert(.textDraft) }
        if audio.isInUse { holds.insert(.audio) }
        if panel != nil || askAI != nil || errorMessage != nil || audio.showList || audio.micDenied { holds.insert(.sheet) }
        if notice != nil && notice?.id != announcedNotice || !syncTrashNotices.isEmpty { holds.insert(.message) }
        if isOnScreen { holds.insert(.onScreen) }
        return holds
    }

    /// An image or PDF can finish loading after its notebook was trashed and closed. Adding it would bring the notebook
    /// back, so it is dropped, and `session`, the window it was started in, says so.
    func dropsImport(in session: AppSession) -> Bool {
        guard document.notebook.deletedAt != nil else { return false }
        session.show(TrashRetention.droppedImportNotice(title: document.notebook.title), about: document.notebook.id)
        return true
    }

    /// Commits the open text box and saves without waiting for the autosave. True when everything is on disk.
    /// A save error is shown once until a save succeeds, however often this runs; `alertAgain` shows it every time,
    /// for when the user is putting the document away.
    @discardableResult func saveNow(alertAgain: Bool = false) async -> Bool {
        toolOptions.flushOptionsSave()
        guard commitText() else { return false }
        guard await saver.save() else {
            if alertAgain, let error = saver.lastError { errorMessage = error }
            return false
        }
        // The stroke being drawn isn't in the document yet: not done, but the rest is safe.
        return !saver.isGestureActive
    }

    /// Trims in-memory page and PDF caches (keeping dirty pages intact) when backgrounded or under memory pressure.
    func trimMemory(keepVisible: Bool) {
        pdfRenderer.removeAll()
        pdfText.close()
        if keepVisible {
            document.trimCache(keeping: visiblePages)
        } else {
            document.trimCache(keeping: [])
        }
    }
}
