import MarginCore
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import PhotosUI
#endif

struct EditorView: View {
    @Environment(\.mWidthClass) var workspaceSize
    @Bindable var editor: EditorState
    var document: NotebookDocument { editor.document }
    let session: AppSession
    /// Split view (frames N12/M5): only the active pane publishes its commands to the Mac menu bar.
    var publishesCommands = true
    /// Split view: the floating Mac tool tray would sit under the PaneHeader, so panes hide it.
    var showsToolTray = true
    /// iPad split view: this pane's part of the one shared toolbar (N12). nil: the editor has its own.
    var splitToolbar: SplitToolbar?
    /// Saved, but each pane has its own: with `@AppStorage` both halves of a split view would open together.
    @State private var showsPages = Prefs.showPages.value
    /// Animated here, for every way to change it: inside the navigation stack `.animation(_:value:)` misses a state kept outside.
    var showPages: Bool {
        get { showsPages }
        nonmutating set { withAnimation(DS.motion.panel) { showsPages = newValue } }
    }
    @State var renaming = false
    @State var insertPDF = false
    @State private var lockedPDF: LockedPDF?
    @State var scanning = false
    @State var imageMenu = false
    @State private var imageFile = false
    @State var imageTarget: UUID?
    /// Where on that page, when the page's own menu asked; set with every request, so a picker that was cancelled leaves nothing behind.
    @State private var imagePoint: CGPoint?
    #if os(iOS)
    @State private var photoPicker = false
    @State private var photo: PhotosPickerItem?
    #endif
    /// The Writing button in the Mac top bar collapses and expands the lower tool tray.
    @State var trayExpanded = false
    @State private var presenting = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.windowErrors) private var windowErrors
    @State var title = ""
    @State var zoom: CGFloat = 1
    /// The page area's size, so menu zoom (no geometry of its own) keeps the middle of the screen in place.
    @State private var pageAreaSize: CGSize = .zero
    @State private var pinch = PinchZoom()
    #if os(iOS)
    /// The pages that have views in `pageStackView`: those near the screen. Empty before the first layout: the first three.
    @State private var builtPages: Set<UUID> = []
    @State private var pull = PagePull()
    @State private var fastScroll = PageFastScroll()
    #else
    @State private var pinchStart: CGFloat?
    @State private var pinchAnchor: ZoomAnchor?
    #endif
    /// V3.5 banners the person closed this session ("icloud", "offline").
    @State private var dismissedBanners: Set<String> = []
    @State private var deviceStorageFull = false
    @Environment(\.openURL) private var openURL
    #if os(macOS)
    /// Top-bar popovers: Add Page, Share and Export, More (ref 085, 087, 088).
    @State var popover: EditorPopover?
    #endif
    @State var currentPageID: UUID?
    /// The page to start on, until the view has gone there; nil for page 1. Its own, not `editor.scrollRequest`: when a split
    /// or Focus Mode builds this view again, the view it replaces can still be there and take the request.
    @State private var startPage: UUID?
    /// Where the pages are asked to go next.
    private var requestedPage: UUID? { editor.scrollRequest ?? startPage }
    @State var pendingDeletePage: UUID?
    @State private var deferredDeletePage: UUID?
    @State private var deferredPanel: EditorPanel?
    @State private var frames: [UUID: CGRect] = [:]
    #if os(iOS)
    /// The page jump being checked against the real frames (see `checkJump`), and the task that checks it.
    @State private var pendingJump: PendingJump?
    @State private var jumpCheck: Task<Void, Never>?
    #endif
    // No initial edge: SwiftUI re-applies an initial `edge: .top` on later layout passes (the Ask AI inspector adds
    // one at launch) and resolves it against the scroll target stack inside the 24 pt padding, scrolling the
    // page flush to the top-left corner.
    @State private var scrollPosition = ScrollPosition(idType: UUID.self)
    /// The recording and find bars between the toolbar and the pages.
    /// Nil until they are first measured: a bar that is there from the start moved nothing.
    @State private var barsHeight: CGFloat?
    private struct ZoomAnchor { let pageID: UUID; let fraction: CGPoint; let location: CGPoint }
    /// The Pages sheet, for windows and split panes without room for the sidebar. `showPages` (saved) is the regular-width sidebar only, so a window that turns
    /// narrow never opens the sheet by itself.
    @State var showPagesSheet = false
    /// N4a page strip (from the page pill) and N4b/T5 all pages (phase 5c). Regular widths only; iPhone keeps the sheet.
    @State private var showStrip = false
    #if os(iOS)
    @State private var showGoToPage = false
    #endif
    @State private var showAllPages = false
    /// N10 "…" popover and N9 Customize toolbar sheet (phase 5, regular-width iPad).
    @State var showDocumentMore = false
    @State var customizeToolbar = false
    /// The saved toolbar layout for the iPad toolbar (`ToolbarLayout.stored`).
    @AppStorage(Prefs.toolbarLayout) private var toolbarLayout
    @AppStorage(Prefs.pageDirection) private var pageDirection
    @State private var windowWidth: CGFloat = 1000
    /// Set in the iPad and Mac workspace: sidebar, Home and the library's commands for this document.
    @Environment(\.workspaceChrome) var chrome
    @Environment(\.mPhoneLayout) private var phoneLayout
    /// The V3.5 workspace (always on the Mac): toolbar, tabs, banners, page pill and toasts. The phone layout, also
    /// used by the narrowest iPad windows, keeps its navigation bar and tool row.
    var inWorkspace: Bool { !phoneLayout }
    /// No room for a page sidebar or strip beside the page: the phone layout, or a small workspace window. A full-screen
    /// iPad mini in portrait (744 pt) keeps them.
    /// The Mac toolbar moves extra buttons into its own overflow menu.
    var compact: Bool {
        #if os(iOS)
        phoneLayout || windowWidth < DS.metric.editorPanesMinimum
        #else
        false
        #endif
    }
    /// 288 pt on the Mac (ref 079); iOS keeps its narrower column.
    private var sidebarWidth: CGFloat {
        #if os(macOS)
        DS.metric.navigator
        #else
        218
        #endif
    }
    /// Mac: document search lives in the sidebar (ref 089), with its results list and Bookmarks scope; the iPad
    /// gets the T4 find bar (phase 5d). Whether the Mac moves to the bar too is an open owner question.
    private var searchInSidebar: Bool {
        #if os(macOS)
        !compact && windowWidth >= sidebarWidth + 400
        #else
        false
        #endif
    }
    /// Find's visibility lives in the editor's find model, so it survives resizing and tab switches.
    var searching: Bool { editor.find.isOpen }
    /// Focus mode (phase 6): only the page, the page pill and the floating toolbar. Regular-width
    /// workspace screens only; compact keeps its current chrome.
    private var showsFocus: Bool { session.focusMode && inWorkspace && session.split == nil }
    /// Opens the page sidebar on Bookmarks. Focus mode hides that sidebar, so it ends focus first (the PDF page pill
    /// still opens Go to page in focus mode).
    func openBookmarks() {
        if showsFocus {
            if sidebarFits { Prefs.showPages.save(true) }   // a split that comes back builds a new view, which reads this
            session.setFocusMode(false)
        }
        editor.pageSidebarSegment = .bookmarks
        if sidebarFits { showPages = true } else { showPagesSheet = true }
    }
    /// Whether the page area (a split pane can be narrow) has room for the page sidebar. Without it, Pages opens the sheet.
    var sidebarFits: Bool { !compact && (pageAreaSize.width == 0 || pageAreaSize.width >= sidebarWidth + 400) }
    /// The Pages button. A narrow window or split pane has no room for the page column: it opens the sheet instead.
    var pagesShown: Binding<Bool> {
        Binding(get: { showPages && sidebarFits }, set: { if sidebarFits { showPages = $0 } else { showPagesSheet = true } })
    }
    /// The page sidebar only when the page keeps at least 400 pt beside it (the Ask AI panel also takes room).
    private func showsSidebar(_ size: CGSize) -> Bool { (showPages || (searching && searchInSidebar)) && !compact && !showsFocus && size.width >= sidebarWidth + 400 }

    init(editor: EditorState, session: AppSession, publishesCommands: Bool = true, showsToolTray: Bool = true, splitToolbar: SplitToolbar? = nil) {
        self.editor = editor
        self.session = session
        self.publishesCommands = publishesCommands
        self.showsToolTray = showsToolTray
        self.splitToolbar = splitToolbar
        // The page this document was on, also in the view that this one replaces.
        let first = editor.document.notebook.pages.first?.id, last = editor.page(editor.pageToStartOn)?.id ?? first
        _currentPageID = State(initialValue: last)
        _startPage = State(initialValue: last == first ? nil : last)
    }

    /// iPad starts with "Draw with Finger" off. Said once per device, so a finger that only scrolls doesn't look broken.
    private func explainFingerOnce() {
        #if os(iOS)
        let key = "MarginSaidFingerScrolls"
        guard !editor.drawWithFinger, !TestHooks.current.reset, editor.notice == nil, !Prefs.store.bool(forKey: key) else { return }
        Prefs.store.set(true, forKey: key)
        editor.notice = EditorNotice(text: "Apple Pencil writes and your finger scrolls. To write with a finger, turn on Draw with Finger in the … menu.")
        #endif
    }

    var body: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            // Outside the navigation stack, which would clip it to this pane.
            if let splitToolbar, inWorkspace { sharedToolbar(splitToolbar).zIndex(1) }
            #endif
            navigation
        }
        // The whole editor window, outside the Ask AI panel, so opening the panel doesn't change the toolbar.
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
    }

    #if os(iOS)
    private func sharedToolbar(_ bar: SplitToolbar) -> some View {
        Color.clear.frame(height: MPlatformMetrics.current.toolbarHeight)
            .overlay(alignment: bar.edge) {
                if publishesCommands { iPadToolbar.frame(width: bar.width).environment(\.toolbarLayout, $toolbarLayout) }
            }
    }
    #endif

    /// Only the phone layout has a navigation bar. In the workspace the stack's hidden bar came back at times, over the tabs
    /// and with a second set of buttons; without a stack there is none to come back.
    private var usesNavigationStack: Bool {
        #if os(iOS)
        !inWorkspace
        #else
        true
        #endif
    }

    private var navigation: some View {
        PhoneNavigationStack(isOn: usesNavigationStack) {
            editorWithSheets
                .onAppear { explainFingerOnce() }
            .confirmationDialog("Insert Image", isPresented: $imageMenu, titleVisibility: .visible) { imageSources { $0() } }
            .fileImporter(isPresented: $imageFile, allowedContentTypes: [.image], allowsMultipleSelection: false) { result in
                guard let target = imageTarget else { return }
                let point = imagePoint
                Task {
                    defer { session.showError(of: editor) }
                    do {
                        guard let url = try result.get().first else { return }
                        await editor.insertImage(try await PickedFile.read(url), on: target, at: point, in: session)
                    } catch { editor.errorMessage = error.localizedDescription }
                }
            }
            #if os(iOS)
            .photosPicker(isPresented: $photoPicker, selection: $photo, matching: .images)
            .onChange(of: photo) { _, item in
                guard let item, let target = imageTarget else { return }
                let point = imagePoint
                Task {
                    defer { session.showError(of: editor) }
                    do {
                        guard let data = try await item.loadTransferable(type: Data.self) else { throw CocoaError(.fileReadCorruptFile) }
                        await editor.insertImage(data, on: target, at: point, in: session)
                    } catch { editor.errorMessage = error.localizedDescription }
                    photo = nil
                }
            }
            #endif
            #if os(iOS)
            .fullScreenCover(isPresented: $showAllPages) { allPagesView.mMeasuresWindowButtons().windowSheet() }
            #else
            .sheet(isPresented: $showAllPages) { allPagesView.windowSheet() }
            #endif
            .confirmationDialog("Delete page \(editor.pageNumber(of: pendingDeletePage))?", isPresented: Binding(get: { pendingDeletePage != nil }, set: { if !$0 { pendingDeletePage = nil } }), titleVisibility: .visible) {
                Button("Delete Page \(editor.pageNumber(of: pendingDeletePage))", role: .destructive) {
                    if let id = pendingDeletePage { editor.deletePage(id) }
                    pendingDeletePage = nil
                }.accessibilityIdentifier("confirmDeletePageButton")
                Button("Cancel", role: .cancel) { pendingDeletePage = nil }
            } message: { Text("Undo restores this page, even after you reopen the notebook.") }
            .onChange(of: pendingDeletePage != nil) { _, asks in if asks { session.dropPassingNotices() } }
            .onChange(of: document.notebook.pages.map(\.id)) { _, pages in
                editor.reconcilePages()
                if !pages.contains(where: { $0 == currentPageID }) { currentPageID = pages.first }
            }
            .onChange(of: showPages) { _, value in if sidebarFits { Prefs.showPages.save(value) } }
            // A split pane that lost its page sidebar to a rotation doesn't open it again by itself, beside another active pane.
            .onChange(of: sidebarFits) { _, fits in if !fits, session.split != nil { showsPages = false } }
            .onChange(of: showAllPages) { _, shown in if !shown { editor.placeToKeep = nil } }
            .onChange(of: session.focusMode) { _, on in
                if on { editor.endFind(); showStrip = false }
            }
            .onChange(of: currentPageID, initial: true) { _, id in editor.currentPageID = id }
            // Notices often appear just after a sheet closes, when VoiceOver focus is elsewhere.
            // `initial`: one that explains why this document opened is there before its view.
            .onChange(of: editor.notice, initial: true) { _, _ in
                if let text = editor.takeUnannouncedNotice() { AccessibilityNotification.Announcement(text).post() }
            }
            .onChange(of: editor.syncTrashNotices.isEmpty) { _, empty in
                if !empty { AccessibilityNotification.Announcement("Pages with changes were deleted on another device.").post() }
            }
            #if os(iOS)
            .fullScreenCover(isPresented: $presenting, onDismiss: { session.shared.presentation.stop() }) {
                PresentationView(state: session.shared.presentation, controls: true) { presenting = false }.mMeasuresWindowButtons()
            }
            #endif
            .background { if publishesCommands { selectionShortcuts } }
            .environment(\.paneCommandsEnabled, publishesCommands)
            .pencilGestures(editor, isActive: publishesCommands)
            .onDisappear {
                // Not the end of a recording: a resized, split or swapped window rebuilds this view. `AppSession` stops
                // the audio when the notebook leaves the window, `RecordingBar` when a Mac window closes.
                if editor.commitText() { document.checkpoint() }
                editor.pdfRenderer.removeAll()
                // Keep ThumbnailCache warm across editor close (thumbnails are keyed by modifiedAt).
                Task { await editor.saveNow() }
            }
        }
    }

    // The body is split into stages: one long modifier chain is too much for the Swift 6.3 type checker.
    private var editorColumn: some View {
        VStack(spacing: 0) {
            if !showsFocus {
                #if os(macOS)
                macTopBar
                #else
                if inWorkspace {
                    iPadTopBar.zIndex(1).transition(DS.motion.bar)   // over the page
                } else {
                    EditorToolbar(editor: editor) { imageTarget = currentPageID; imageMenu = true }
                    Rectangle().fill(DS.token.borderSeparator).frame(height: DS.line.hairline).accessibilityHidden(true)
                }
                #endif
            }
            VStack(spacing: 0) {
                if let since = editor.audio.recordingSince { RecordingBar(audio: editor.audio, since: since) }
                else if !inWorkspace || session.focusMode, let other = session.inactiveSplitEditor, let since = other.audio.recordingSince {
                    // A narrow window and Focus Mode hide the other split pane; its recording goes on and can still be stopped.
                    RecordingBar(audio: other.audio, since: since, title: other.document.notebook.title)
                }
                if searching && !searchInSidebar && !showsFocus {
                    // Regular width: the find bar (T4). Compact width keeps the old top bar (owner decision 5).
                    if compact { NotebookSearch(editor: editor, session: session) { editor.endFind() } }
                    else { FindBar(editor: editor, session: session, dismiss: { editor.endFind() }) }
                }
            }
            .zIndex(1)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barsHeight = $0 }
            GeometryReader { geometry in
                Group {
                    pagesArea(geometry).background { if publishesCommands { zoomShortcuts(geometry.size) } }
                    .overlay {
                        ZStack { if showsFocus { FocusModeOverlay(editor: editor, session: session).transition(DS.motion.givesWay) } }
                            .animation(DS.motion.panel, value: showsFocus)
                    }
                }
                #if os(macOS)
                .overlay(alignment: .top) { if showsToolTray && !showsFocus { macToolTray(geometry.size) } }
                #endif
                #if os(iOS)
                .onChange(of: barsHeight) { old, new in if let old, let new { barsResized(by: new - old, size: geometry.size) } }
                #endif
                .onChange(of: editor.audio.followPageID) { _, id in followWriting(to: id, size: geometry.size) }
                .onGeometryChange(for: CGSize.self) { proxy in proxy.size } action: { size in pageAreaSize = size }
            }
            if let recording = editor.audio.current { PlayerBar(audio: editor.audio, recording: recording, editor: editor) }
            #if os(iOS) && DEBUG
            if inWorkspace { BenchmarkMemory(editor: editor).font(.caption) }
            #endif
            if !inWorkspace { compactNoticeArea }
        }
        #if os(macOS)
        // Frame M1: the toolbar is the title bar (the traffic lights sit in the sidebar, or in the toolbar's leading space).
        .ignoresSafeArea(.container, edges: .top)
        #endif
    }

    private func ask(_ place: CanvasPlace?) {
        imageTarget = place?.pageID ?? currentPageID
        imagePoint = place?.point
    }

    /// Where an image can come from: the toolbar button's menu on iPad, a dialog elsewhere.
    /// `run` first closes what the buttons are in, if that has to go before a picker can open.
    @ViewBuilder func imageSources(at place: CanvasPlace? = nil, _ run: @escaping (@escaping () -> Void) -> Void) -> some View {
        #if os(iOS)
        Button("Photos", systemImage: "photo.on.rectangle") { run { ask(place); photoPicker = true } }.accessibilityIdentifier("imagePhotosButton")
        #endif
        Button("Choose File", systemImage: "folder") { run { ask(place); imageFile = true } }.accessibilityIdentifier("imageFileButton")
        Button("Paste Image", systemImage: "doc.on.clipboard") { run { if let id = place?.pageID ?? currentPageID { editor.pasteImage(on: id, at: place?.point, in: session) } } }
        #if DEBUG
        if TestHooks.current.testImage {
            Button("Insert image fixture") {
                if let id = place?.pageID ?? currentPageID {
                    do { let data = try ImageImport.fixture(); Task { await editor.insertImage(data, on: id, at: place?.point, in: session) } }
                    catch { editor.errorMessage = error.localizedDescription }
                }
            }.accessibilityIdentifier("insertImageFixture")
        }
        #endif
    }

    @ViewBuilder private var compactNoticeArea: some View {
        if let notice = editor.notice {
            ViewThatFits(in: .horizontal) {
                HStack { noticeText(notice); Spacer(); noticeButtons }
                VStack(alignment: .leading, spacing: 4) { noticeText(notice); HStack { Spacer(); noticeButtons } }
            }.padding(.horizontal, 10).background(.bar).accessibilityElement(children: .contain).accessibilityIdentifier("editorNotice")
        }
        if !editor.syncTrashNotices.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack { syncTrashText; Spacer(); syncTrashButtons }
                VStack(alignment: .leading, spacing: 4) { syncTrashText; HStack { Spacer(); syncTrashButtons } }
            }.padding(.horizontal, 12).padding(.vertical, 2).background(.bar)
        }
    }

    /// Commands only the editor can run; the library adds the document commands (CommandRouting.swift).
    var editorCommands: CommandHandlers {
        var h = editor.titleCommands
        h.add(.zoomIn) { commandZoom(EditorZoom.zoomIn(zoom)) }
        h.add(.zoomOut) { commandZoom(EditorZoom.zoomOut(zoom)) }
        h.add(.fitWidth) { commandZoom(1) }
        // Focus mode (⇧⌘F): the command exists in the catalog; only the workspace editor can run it.
        if inWorkspace { h.add(.focusMode, active: session.focusMode) { session.setFocusMode(!session.focusMode) } }
        h.add(.undo, enabled: document.canUndo) { editor.undo() }
        h.add(.redo, enabled: document.canRedo) { editor.redo() }
        for tool in EditorTool.allCases {
            // Single-letter keys: off while text is being typed (design plan §12).
            h.add(tool.commandID, enabled: editor.textDraft == nil, active: editor.tool == tool) { editor.selectTool(tool) }
        }
        return h
    }

    private var editorWithToolbar: some View {
        editorColumn
            .navigationBarTitleDisplayModeCompat()
            #if os(macOS)
            .focusedSceneValue(\.marginEditorCommands, publishesCommands ? editorCommands : nil)
            .focusedSceneValue(\.marginPage, publishesCommands ? currentPageID : nil)
            #endif
            #if os(macOS)
            .toolbarBackground(.hidden, for: .windowToolbar)
            .toolbar(removing: .title)
            .onChange(of: editor.renameRequested) { _, requested in
                if requested { startRenaming(); editor.renameRequested = false }
            }
            #else
            .toolbar { if !inWorkspace { editorToolbar } }
            #endif
            .selectsAlertText(while: renaming)
            .alert("Rename Notebook", isPresented: $renaming) {
                TextField("Title", text: $title)
                Button("Cancel", role: .cancel) {}
                Button("Save") { editor.change { try document.setTitle(title.trimmingCharacters(in: .whitespacesAndNewlines)) } }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
    }

    private var editorWithSheets: some View {
        editorWithToolbar
            .sheet(item: $editor.panel) { panel in panelView(panel).windowSheet() }
            .inspector(isPresented: Binding(get: { editor.askAI != nil && session.library.showsAI }, set: { if !$0 { editor.askAI = nil } })) {
                if let scope = editor.askAI {
                    AskAIPanel(scope: scope, editor: editor, session: session).id(scope)
                        .inspectorColumnWidth(min: 300, ideal: 340, max: 440)
                        .presentationDetents([.medium, .large], selection: Binding(get: { editor.askAIDetent }, set: { editor.askAIDetent = $0 }))
                        .presentationBackgroundInteraction(.enabled(upThrough: .medium))   // scroll to a cited passage
                        .windowSheet(isSheet: compact)   // beside the page when there is room
                }
            }
            // AI turned off (Settings, another window): close the panel, which cancels a running request. Settings
            // also clears every other open notebook (`SharedLibrary.closeAskAI`), so none reopens when AI comes back.
            .onChange(of: session.library.showsAI) { _, on in if !on { editor.askAI = nil } }
            .sheet(isPresented: Binding(get: { editor.audio.showList }, set: { editor.audio.showList = $0 }), onDismiss: {
                guard editor.audio.recordsAfterList else { return }
                editor.audio.recordsAfterList = false
                editor.audio.recordAndAnnounce()
            }) { RecordingsList(audio: editor.audio).windowSheet() }
            .sheet(isPresented: $customizeToolbar) { CustomizeToolbarSheet(presentingWidth: splitToolbar?.width ?? windowWidth).environment(\.toolbarLayout, $toolbarLayout).windowSheet() }
            .environment(\.toolbarLayout, $toolbarLayout)
            .microphoneDeniedAlert(editor.audio)
            .fileImporter(isPresented: $insertPDF, allowedContentTypes: [.pdf], allowsMultipleSelection: false) { insertPDFPages($0.map(\.first)) }
            #if DEBUG
            // No test can use the Files picker: it closes again, and the generated PDF is what was picked.
            .onChange(of: insertPDF) { _, picking in
                guard picking, TestHooks.current.lockedPDF else { return }
                insertPDF = false
                insertPDFPages(Result { try PDFFixture.make() })
            }
            #endif
            .pdfPasswordAlert($lockedPDF) { file, password in
                insertPages(after: file.after) {
                    do {
                        let copy = try await UnlockedPDF.write(file.url, password: password)
                        defer { try? FileManager.default.removeItem(at: copy) }
                        return try await document.preparePDF(at: copy)
                    } catch PDFError.passwordProtected {
                        editor.errorMessage = "That password didn’t open “\(file.name)”. Insert it again to try another one."
                        return nil
                    }
                }
            }
            .documentScanner(isPresented: $scanning, failed: { editor.errorMessage = $0 }) { scan in
                insertPages {
                    let url = try await scan.writePDF()
                    defer { try? FileManager.default.removeItem(at: url) }
                    return try await document.preparePDF(at: url)
                } failed: { session.imports.open(scan, into: nil) }   // as its own document: the pages exist nowhere else
            }
    }

    private func insertPDFPages(_ picked: Result<URL?, any Error>) {
        let after = currentPageID
        insertPages(after: after) {
            guard let url = try picked.get() else { return nil }
            do { return try await PickedFile.withAccess(to: url) { try await document.preparePDF(at: url) } }
            catch PDFError.passwordProtected { lockedPDF = LockedPDF(url: url, after: after); return nil }
        }
    }

    /// A PDF's or a scan's pages go in after the page on screen when it was asked for.
    private func insertPages(_ prepare: @escaping () async throws -> PreparedPDF?, failed: @escaping () -> Void = {}) {
        insertPages(after: currentPageID, prepare, failed: failed)
    }
    private func insertPages(after: UUID?, _ prepare: @escaping () async throws -> PreparedPDF?, failed: @escaping () -> Void = {}) {
        Task {
            var inserted = false
            defer {
                session.showError(of: editor)
                if !inserted { failed() }   // for any reason: an error, a trashed notebook, a text box that can't be saved
            }
            do {
                guard let pdf = try await prepare(), !editor.dropsImport(in: session) else { return }
                inserted = editor.commitAndChange {
                    let first = try document.insertPDFPages(pdf, after: after)[0].id
                    if after == nil || currentPageID == after { editor.scrollRequest = first }   // still there: show what was added
                }
                // The notebook may have been closed meanwhile: save now rather than rely on its autosave.
                if inserted { _ = await editor.saveNow() }
            } catch {
                if !editor.dropsImport(in: session) { editor.errorMessage = error.localizedDescription }
            }
        }
    }

    @ViewBuilder private func panelView(_ panel: EditorPanel) -> some View {
        switch panel {
        case .history(let id): PageHistoryView(editor: editor, pageID: id)
        case .deleted: DeletedPagesView(editor: editor)
        case .tags(let id): TagPickerView(library: session.library, selected: editor.page(id)?.tagIDs ?? []) { tags in
            editor.commitAndChange { try document.setTags(tags, forPage: id) }
        }.id("page-tags-\(id)")
        case .link(let id, let rect): LinkPickerView(session: session, editor: editor, pageID: id, rect: rect)
        case .backlinks(let id): BacklinksView(session: session, pageID: id)
        case .export: ExportView(session: session, notebookID: document.notebook.id, currentPageID: currentPageID)
        case .shareImage(let id): PageImageShareView(editor: editor, pageID: id)
        case .template(let ids):
            ChangeTemplateView(editor: editor, pageIDs: ids)
        case .newPage(let after):
            let index = editor.pageIndex(of: after)
            TemplatePicker(title: "New Page", confirmTitle: "Add", allowsSize: true, apply: { paper, size, atEnd in
                editor.addPage(at: atEnd ? nil : editor.pageIndex(of: after).map { $0 + 1 }, paper: paper, size: size)
            }, templates: session.shared.templates, applyOwn: { template, atEnd in
                insertPages(after: atEnd ? document.notebook.pages.last?.id : after) { try await document.preparePDF(at: session.shared.templates.url(for: template.id)) }
            }, afterPage: index.flatMap { $0 + 1 < document.notebook.pages.count ? $0 + 1 : nil }, paper: document.notebook.defaultPaper, size: document.notebook.defaultPageSize)
        case .sendPages(let ids, let moving): SendPagesSheet(editor: editor, session: session, pageIDs: ids, moving: moving)
        case .makeCards(let id, let strokes): MakeCardsSheet(session: session, document: document, pageID: id, strokeIDs: strokes)
        case .convertText(let id, let elements): ConvertTextSheet(editor: editor, pageID: id, selection: elements)
        case .flashcards:
            StudyDeckView(session: session, notebookID: document.notebook.id, page: currentPageID.map { (document, $0) }) { source in
                editor.panel = nil
                session.open(SearchHit(notebookID: document.notebook.id, pageID: source.pageID, source: .typed, matchRects: source.rect.map { [$0] } ?? []))
            }
        }
    }

    /// Free space changes slowly; once a minute is enough to notice a full device.
    func watchDeviceStorage() async {
        while !Task.isCancelled {
            // The system can take a while to add up what it could free.
            deviceStorageFull = await Task.detached(priority: .utility) { DeviceFreeSpace.isNearlyFull() }.value
            try? await Task.sleep(for: .seconds(60))
        }
    }

    /// V3.5/Banner under the toolbar (B6, S2a, 3.5-9): device storage, iCloud storage, offline, and pages deleted on
    /// another device. Real states only: `SyncStatus` and the device's free space.
    @ViewBuilder var statusBanners: some View {
        let status = session.shared.syncStatus(notebook: document.notebook.id)
        #if os(iOS)
        let device = "iPad"
        let storage = { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
        let iCloud = storage
        #else
        let device = "Mac"
        let storage = { if let url = URL(string: "x-apple.systempreferences:com.apple.settings.Storage") { openURL(url) } }
        let iCloud = { if let url = URL(string: "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings") { openURL(url) } }
        #endif
        if deviceStorageFull {
            MBanner(kind: .critical, symbol: "exclamationmark.triangle", message: SyncCopyTable.bannerDeviceStorageFull(device),
                    actionTitle: SyncCopyTable.bannerManageStorage, actionIdentifier: "manageStorageButton", action: storage)
                .accessibilityIdentifier("storageFullBanner")
        }
        if status == .error(.quotaExceeded) && !dismissedBanners.contains("icloud") {
            MBanner(kind: .warning, symbol: "exclamationmark.triangle", iconAsset: "SyncWarning", minHeight: 57,
                    message: SyncCopyTable.bannerICloudFull,
                    actionTitle: SyncCopyTable.bannerManageICloud, actionIdentifier: "manageICloudButton", action: iCloud,
                    dismiss: { dismissedBanners.insert("icloud") })
                .accessibilityIdentifier("iCloudFullBanner")
        }
        if status == .offline && !dismissedBanners.contains("offline") {
            MBanner(kind: .neutral, symbol: "icloud.slash", message: SyncCopyTable.offlineBanner,
                    dismiss: { dismissedBanners.insert("offline") })
                .accessibilityIdentifier("offlineBanner")
        }
        if !editor.syncTrashNotices.isEmpty {
            MBanner(kind: .warning, symbol: "trash", message: SyncCopyTable.bannerPagesDeleted,
                    actionTitle: SyncCopyTable.bannerReviewRestore, actionIdentifier: "syncTrashRestoreButton", action: { editor.panel = .deleted },
                    dismissLabel: "Dismiss deleted page notice", dismiss: { editor.syncTrashNotices = [] })
        }
    }

    /// Debug: the benchmark UI test's jump to the last page (the first row of the "…" menu, so a test never scrolls for it).
    @ViewBuilder var benchmarkItems: some View {
        #if DEBUG
        if TestHooks.current.pdfPages == 500 {
            Button("Benchmark last page") { editor.scrollRequest = document.notebook.pages.last?.id }.accessibilityIdentifier("benchmarkLastPage")
        }
        #endif
    }

    func present() {
        guard editor.commitText() else { return }
        document.checkpoint()
        session.shared.presentation.start(editor: editor, pageID: currentPageID)
        #if os(iOS)
        // The page is there from the first moment, not a spinner on black.
        Task {
            await session.shared.presentation.prepare()
            if session.shared.presentation.editor === editor { presenting = true }
        }
        #else
        Task { await session.shared.presentation.prepare() }
        openWindow(id: "presentation")
        #endif
    }

    /// Straight to a zoom level, up to 800 % (fit width = 100 %).
    var zoomPresetItems: some View {
        ForEach(EditorZoom.presets, id: \.self) { (level: CGFloat) in
            MMenuChoice(title: EditorZoom.label(level), chosen: abs(zoom - level) < 0.005) { zoomTo(level) }.accessibilityIdentifier("zoomPreset\(Int(level * 100))")
        }
    }

    private func noticeText(_ notice: EditorNotice) -> some View { Text(notice.text).font(.callout).fixedSize(horizontal: false, vertical: true) }
    @ViewBuilder private var noticeButtons: some View {
        if let notice = editor.notice, notice.kind == .undoable || notice.undo != nil {
            Button { editor.undoNotice() } label: { Text("Undo").tapTarget() }
                .disabled(notice.undo == nil && !document.canUndo).accessibilityIdentifier("noticeUndoButton")
        }
        Button { editor.notice = nil } label: { Image(systemName: "xmark").tapTarget() }.accessibilityLabel("Dismiss message")
    }
    private var syncTrashText: some View {
        Text("Pages with changes were deleted on another device.").font(.callout).fixedSize(horizontal: false, vertical: true)
    }
    @ViewBuilder private var syncTrashButtons: some View {
        Button("Review & Restore") { editor.panel = .deleted }.accessibilityIdentifier("syncTrashRestoreButton")
        Button { editor.syncTrashNotices = [] } label: { Image(systemName: "xmark").tapTarget() }.accessibilityLabel("Dismiss deleted page notice")
    }

    func askAboutPage() {
        guard let id = currentPageID else { return }
        editor.askAI = .page(notebookID: document.notebook.id, pageID: id)
    }
    func askAboutNotebook() {
        editor.askAI = .notebook(notebookID: document.notebook.id, pageIDs: document.notebook.pages.map(\.id))
    }

    /// VoiceOver page turn. Counts from the page on screen, not from the canvas VoiceOver is on (it can still be the
    /// old page), so turns keep going. Returns what to announce, or nil at either end.
    private func turnPage(_ delta: Int) -> String? {
        let pages = document.notebook.pages
        guard let index = pages.firstIndex(where: { $0.id == currentPageID }), pages.indices.contains(index + delta) else { return nil }
        let target = pages[index + delta].id
        // Set now: a quick second turn starts here before the scroll reports the new page.
        currentPageID = target
        editor.scrollRequest = target
        editor.voiceOverFocusPage = target
        return "Page \(index + delta + 1) of \(pages.count)"
    }
    /// Audio follow: playback (or the scrubber) reached writing on another page, so show that page. It acts only
    /// when the page being written changes, so scrolling around within the shown page is never pulled back.
    private func followWriting(to id: UUID?, size: CGSize) {
        // Not under a stroke: it would be bent, or lost with its page.
        guard let id, id != currentPageID, !editor.isDrawing, document.notebook.pages.contains(where: { $0.id == id }) else { return }
        scrollToPage(id, size: size, animation: DS.motion.panel)
    }
    var currentPageNumber: Int { editor.pageNumber(of: currentPageID) }
    // The page area is split into small views: one long modifier chain is too much for the Swift 6.3 type checker.
    @ViewBuilder private func pageCell(_ page: PageInfo, _ geometry: GeometryProxy) -> some View {
        let width = fitWidth(geometry.size) * zoom
        PageView(page: page, editor: editor, session: session, fitWidth: {
            zoom = 1
            scrollToPage(page.id, size: geometry.size, zoom: 1)
        }, turnPage: turnPage)
            .environment(\.insertImageMenu, InsertImageMenu(notebookID: document.notebook.id) { place, run in AnyView(imageSources(at: place, run)) })
            .frame(width: width, height: width * page.size.height / page.size.width)
            .dsShadow(DS.shadow.page)
            // The shadow vanishes in dark mode; the hairline keeps the page edge.
            .overlay(Rectangle().strokeBorder(DS.token.borderSeparator, lineWidth: DS.line.hairline).allowsHitTesting(false).accessibilityHidden(true))
            .overlay(alignment: .topTrailing) {
                if page.bookmark != nil {
                    Image(systemName: "bookmark.fill").font(.title2).foregroundStyle(.red).padding(.trailing, 28).offset(y: -3)
                        .accessibilityLabel("Bookmarked").accessibilityIdentifier("pageBookmarkRibbon").allowsHitTesting(false)
                }
            }
            #if os(iOS)
            .background { PageGlide() }
            #endif
            .id(page.id)
    }

    #if os(iOS)
    /// Every page at its exact place, with views only for those near the screen. Not a LazyVStack: that one gave the pages
    /// their new size some frames after the scroll offset, guessed the heights of pages it hadn't built, and threw the
    /// zoomed page away (with its open text box) when it was laid out again far down a notebook (THE-123).
    private func pageStackView(_ geometry: GeometryProxy, _ stack: PageStackGeometry) -> some View {
        let pages = document.notebook.pages
        return ZStack(alignment: .topLeading) {
            ForEach(pages.enumerated().filter { builtPages.isEmpty ? $0 < 3 : builtPages.contains($1.id) }, id: \.element.id) { index, page in
                pageCell(page, geometry).offset(x: stack.left(ofPage: index), y: stack.top(ofPage: index))
            }
        }
        .frame(width: stack.contentSize.width, height: stack.contentSize.height, alignment: .topLeading)
        // New places take effect at once, also when what caused them is animated (the sidebar): the scroll offset does too.
        .transaction(value: stack) { $0.animation = nil }
        .modifier(PinchTransform(pinch: pinch))
    }
    private struct PagePlaces: Equatable { let ids: [UUID]; let stack: PageStackGeometry }
    /// Pages were added, deleted, turned or moved (here, by an undo or by another device), or the view changed size.
    private func pagesMoved(from old: PagePlaces, to new: PagePlaces, size: CGSize) {
        if old.stack.viewport.width != new.stack.viewport.width { viewResized(from: old, size: size); return }
        if pinch.engaged { showPinch(size: size); return }
        var offset = pinch.landing ?? pinch.scrolled
        let changed = old.ids != new.ids || old.stack.pageSizes != new.stack.pageSizes
        // A jump to a page that is gone (Undo took it away) goes nowhere.
        let jumping = [requestedPage, pendingJump?.pageID].contains { id in id.map { new.ids.contains($0) } ?? false }
        guard changed, !jumping, old.stack.pageWidth == new.stack.pageWidth, new.stack.direction == old.stack.direction else {
            buildPages(at: pinch.scrolled, in: new.stack)
            return
        }
        cancelJumpCheck()
        // The page being read stays where it is on screen when pages above it change.
        if let id = currentPageID, let before = old.ids.firstIndex(of: id), let after = new.ids.firstIndex(of: id) {
            let to = new.stack.origin(ofPage: after), from = old.stack.origin(ofPage: before)
            if hypot(to.x - from.x, to.y - from.y) > 0.5 {
                offset = new.stack.clamped(CGPoint(x: offset.x + to.x - from.x, y: offset.y + to.y - from.y))
                buildPages(at: offset, in: new.stack, landing: true)
                scrollPosition.scrollTo(point: scrollPoint(offset))
                return
            }
        }
        // The last page went while it was on screen: the pages before it come back into view, instead of the empty space it left.
        let end = new.stack.clamped(offset)
        if offset.x - end.x > 0.5 || offset.y - end.y > 0.5 {
            buildPages(at: end, in: new.stack, landing: true)
            withAnimation(DS.motion.panel) { scrollPosition.scrollTo(point: scrollPoint(end)) }
            return
        }
        buildPages(at: pinch.scrolled, in: new.stack)
    }
    /// The recording or the find bar came or went above the pages: the pages scroll by as much, so the lines stay under the pen.
    /// Not left to right, where a page that fits has nowhere to scroll to.
    private func barsResized(by height: CGFloat, size: CGSize) {
        #if os(iOS)
        let stack = pageStack(size, zoom: zoom)
        guard abs(height) > 0.5, stack.direction == .vertical || stack.scrollsDown, !pinch.engaged, !jumpPending, requestedPage == nil else { return }
        let offset = pinch.landing ?? pinch.scrolled
        let target = stack.clamped(CGPoint(x: offset.x, y: offset.y + height))
        buildPages(at: target, in: stack, landing: true)
        withAnimation(nil) { scrollPosition.scrollTo(point: scrollPoint(target)) }
        #endif
    }
    /// The iPad turned, the window changed, or the page sidebar or Ask AI opened or closed: the same place stays in view.
    /// Worked out from the exact layouts and not from the pages' frames, which can be a step behind while a panel slides.
    private func viewResized(from old: PagePlaces, size: CGSize) {
        // What was held belongs to the old size.
        dropPinch()
        let stack = pageStack(size, zoom: zoom), offset = pinch.landing ?? pinch.scrolled
        if let jump = pendingJump, editor.page(jump.pageID) != nil {
            scrollToPage(jump.pageID, anchor: UnitPoint(x: jump.anchor.x, y: jump.anchor.y), size: size)
            return
        }
        guard requestedPage == nil, old.ids == document.notebook.pages.map(\.id) else { buildPages(at: offset, in: stack); return }
        // Left to right a page fills the view, so another width moves them all: the one being read stays.
        if stack.direction == .horizontal, stack.pageWidth + 2 * stack.padding <= stack.viewport.width + 0.5 {
            // From the old layout: `currentPageID` may already follow the new one, where the old offset lies on another page.
            let middle = CGPoint(x: offset.x + old.stack.viewport.width / 2, y: offset.y)
            let read = old.stack.viewport.width > 0 ? old.stack.page(at: middle).map { old.ids[$0] } : nil
            if let id = read ?? currentPageID { scrollToPage(id, size: size) }
            return
        }
        let target = old.stack.viewport.width > 0
            ? pinch.resizes.offset(to: stack, from: old.stack, scrolledTo: offset, keeping: spotInUse,
                                    used: [editor.revision, editor.searchHit.map(AnyHashable.init), editor.textDraft.map { AnyHashable($0.text) }])
            : stack.clamped(CGPoint(x: (stack.contentSize.width - stack.viewport.width) / 2, y: offset.y))
        cancelJumpCheck()
        buildPages(at: target, in: stack, landing: true)
        // At once, also when the panel is animated: a pen may land meanwhile.
        withAnimation(nil) { scrollPosition.scrollTo(point: scrollPoint(target)) }
    }
    /// What the person looks at, as a part of its page: a found or cited passage, the open text box, or the last thing written.
    private var spotInUse: (page: Int, part: CGRect)? {
        func spot(_ id: UUID?, _ rect: CGRect?) -> (page: Int, part: CGRect)? {
            guard let rect, let index = editor.pageIndex(of: id) else { return nil }
            let size = document.notebook.pages[index].size
            let shown = rect.intersection(CGRect(x: 0, y: 0, width: size.width, height: size.height))
            guard !shown.isNull, size.width > 0, size.height > 0 else { return nil }
            return (index, CGRect(x: shown.minX / size.width, y: shown.minY / size.height, width: shown.width / size.width, height: shown.height / size.height))
        }
        if let found = spot(editor.searchHit?.pageID, editor.searchHit?.matchRects.first) { return found }
        if let typing = spot(editor.textPageID, editor.textDraft?.frame) { return typing }
        guard let id = currentPageID, let content = try? document.content(for: id) else { return nil }
        return spot(id, content.elements.last?.bounds)
    }
    /// `landing`: about to scroll there. Until the scroll view arrives it may still report the old offset, which with the new
    /// page size belongs to other pages; both sets are kept, or the zoomed page would lose its view for a moment.
    private func buildPages(at offset: CGPoint, in stack: PageStackGeometry, landing: Bool = false) {
        var near = Set(stack.pages(near: offset))
        if landing { pinch.landing = hypot(pinch.scrolled.x - offset.x, pinch.scrolled.y - offset.y) < 2 ? nil : offset } else if let goal = pinch.landing {
            if hypot(goal.x - offset.x, goal.y - offset.y) < 2 { pinch.landing = nil } else { near.formUnion(stack.pages(near: goal)) }
        }
        let pages = document.notebook.pages, ids = Set(near.filter { $0 < pages.count }.map { pages[$0].id })
        if ids != builtPages { builtPages = ids }
        // On its way to a place, the page there counts; where a jump ended, the page that was asked for.
        let place = pinch.landing ?? offset
        let jump = pinch.arrival.flatMap { arrival in pages.firstIndex { $0.id == arrival.pageID }.map { (page: $0, offset: arrival.offset) } }
        if let offset = jump?.offset, hypot(offset.x - place.x, offset.y - place.y) >= 2 { pinch.arrival = nil }
        if let index = stack.currentPage(at: place, jump: jump), pages.indices.contains(index), pages[index].id != currentPageID {
            currentPageID = pages[index].id
        }
    }
    #else
    @ViewBuilder private func pageStackView(_ geometry: GeometryProxy, _ stack: PageStackGeometry) -> some View {
        if pageDirection == .horizontal {
            LazyHStack(spacing: 0) {
                ForEach(document.notebook.pages) { pageCell($0, geometry).padding(.horizontal, 24) }
            }.scrollTargetLayout().padding(.top, pagesTop).padding(.bottom, 24)
                .frame(minWidth: viewportWidth(geometry.size), minHeight: geometry.size.height)
        } else { pageColumn(geometry) }
    }
    private func pageColumn(_ geometry: GeometryProxy) -> some View {
        LazyVStack(spacing: DS.metric.pageGap) {
            // Keep the leading and top margins inside scroll targets.
            ForEach(document.notebook.pages) { page in
                pageCell(page, geometry).padding(.horizontal, 24)
                    .padding(.top, page.id == document.notebook.pages.first?.id ? pagesTop : 0)
            }
        }.scrollTargetLayout().padding(.bottom, 24).frame(minWidth: viewportWidth(geometry.size))
    }
    #endif

    private func pageScroll(_ geometry: GeometryProxy) -> some View {
        // Sideways scrolling only while the pages are wider than the view, so a page that fits always sits
        // centred. With both axes, iOS 26.5 left a page that fits flush left (24 pt off-centre) after a window
        // turned narrow, even though `onChange(of: viewportWidth)` scrolls it back to the middle.
        let sideways = fitWidth(geometry.size) * zoom + 48 > viewportWidth(geometry.size) + 0.5
        let stack = pageStack(geometry.size, zoom: zoom), row = pageDirection == .horizontal
        let axes: Axis.Set = row ? (stack.scrollsDown ? [.horizontal, .vertical] : .horizontal) : sideways ? [.vertical, .horizontal] : .vertical
        return ScrollView(axes) { pageStackView(geometry, stack) }
        .coordinateSpace(name: "pages")
        .scrollTargetBehavior(RestsOnPages(stack: stack))
        // Left to right, also a document of one page gives way: that is how the next one is pulled in.
        .scrollBounceBehavior(row ? .always : .automatic, axes: row ? .horizontal : .vertical)
        #if os(iOS)
        // Its own handle takes the place of the system's bar.
        .scrollIndicators(hasFastScroll ? .hidden : .automatic, axes: .vertical)
        #endif
        .onChange(of: pageDirection) {
            if let id = currentPageID { scrollToPage(id, size: geometry.size) }
            #if os(iOS)
            if row, publishesCommands, editor.drawWithFinger, document.notebook.pages.count > 1 {
                editor.notice = EditorNotice(text: "Swipe with two fingers to turn pages while Draw with Finger is on.")
            }
            #endif
        }
        #if os(iOS)
        .modifier(PinchStopsScrolling(pinch: pinch))
        .onScrollGeometryChange(for: CGPoint.self) { $0.contentOffset } action: { _, offset in
            pinch.scrolled = offset
            if pinch.engaged { showPinch(size: geometry.size) } else { buildPages(at: offset, in: stack) }
            pull.scrolled(past: pinch.engaged ? 0 : stack.past(offset))
            fastScroll.scrolled(to: stack.progress(at: offset))
        }
        // A finger stopped the jump: it won't arrive, so the pages there need no views.
        .onScrollPhaseChange { _, phase in
            if phase == .interacting {
                if pinch.landing != nil {
                    pinch.landing = nil
                    if !pinch.engaged { buildPages(at: pinch.scrolled, in: stack) }   // the page number is of here
                }
                pull.touched()
            } else if pull.released(), !pinch.engaged {
                // Adding takes a moment on the main thread: the hint is off the screen before that.
                Task { try? await Task.sleep(for: .milliseconds(30)); appendPage() }
            }
            if phase == .interacting { fastScroll.moves() } else if phase == .idle { fastScroll.rests() }
        }
        .onChange(of: PagePlaces(ids: document.notebook.pages.map(\.id), stack: stack), initial: true) { old, new in
            pagesMoved(from: old, to: new, size: geometry.size)
            runScrollRequest(size: geometry.size)
        }
        #endif
        .scrollPosition($scrollPosition)
        .accessibilityRotor("Bookmarked pages") {
            ForEach(document.notebook.bookmarkedPages) { page in
                AccessibilityRotorEntry("Page \(editor.pageNumber(of: page.id))", id: page.id) { scrollToPage(page.id, size: geometry.size) }
            }
        }
    }

    #if os(iOS)
    /// Left to right, the arrows beside the page number and Go to Page do this.
    private var hasFastScroll: Bool { pageDirection == .vertical && document.notebook.pages.count >= PageScrub.fewestPages }
    @ViewBuilder private func fastScrollHandle(_ size: CGSize) -> some View {
        if hasFastScroll {
            PageFastScrollHandle(scroll: fastScroll, stack: pageStack(size, zoom: zoom), isDrawing: { editor.isDrawing }, go: { progress in
                guard !editor.isDrawing, editor.commitText() else { return false }
                dropPinch(); cancelJumpCheck()
                let stack = pageStack(size, zoom: zoom), offset = stack.offset(atProgress: progress, x: pinch.scrolled.x)
                buildPages(at: offset, in: stack, landing: true)
                withAnimation(nil) { scrollPosition.scrollTo(point: scrollPoint(offset)) }
                return true
            }, showPage: { showPage(at: $0) })
            .padding(.top, 8).padding(.bottom, 72)   // above the page pill
        }
    }
    #endif

    /// Hidden buttons for the zoom keyboard shortcuts; they zoom about the middle of the page area.
    private func zoomShortcuts(_ size: CGSize) -> some View {
        HStack {
            // Mac: the View menu owns ⌘= and ⌘-. A menu item never matches an unshifted ⌘+ key event, so this alias stays.
            #if os(iOS)
            Button("Zoom In") { zoomAboutCentre(to: EditorZoom.zoomIn(zoom), size: size) }.keyboardShortcut("=", modifiers: .command)
            Button(EditorZoom.wholeTitle) { commandZoom(1) }.keyboardShortcut("0", modifiers: .command)
            Button("Zoom Out") { zoomAboutCentre(to: EditorZoom.zoomOut(zoom), size: size) }.keyboardShortcut("-", modifiers: .command)
            #endif
            Button("Zoom In") { zoomAboutCentre(to: EditorZoom.zoomIn(zoom), size: size) }.keyboardShortcut("+", modifiers: .command)
        }.hidden()
    }

    private func zoomAboutCentre(to value: CGFloat, size: CGSize) {
        let centre = CGPoint(x: viewportWidth(size) / 2, y: size.height / 2)
        setZoom(value, anchor: anchor(at: centre, size: size), size: size)
    }

    /// Menu zoom: about the middle of the page area once it has a size, else plain.
    func zoomTo(_ value: CGFloat) {
        guard pageAreaSize.width > 0, pageAreaSize.height > 0 else { pinch.reset(); zoom = EditorZoom.clamped(value); return }
        zoomAboutCentre(to: value, size: pageAreaSize)
    }

    /// View menu and Fit Width: on the Mac the lazy list keeps the page by itself; the iPad's exact places need the scroll.
    private func commandZoom(_ value: CGFloat) {
        #if os(macOS)
        zoom = value
        #else
        zoomTo(value)
        #endif
    }

    private func pagesArea(_ geometry: GeometryProxy) -> some View {
        HStack(spacing: 0) {
            pageScroll(geometry)
                // The sidebar slides; the canvas doesn't re-render at every step of the width change.
                .transaction(value: showsSidebar(geometry.size)) { $0.animation = nil }
                #if os(macOS)
                // The page size also follows the window height (fit to height), so watch both. The iPad: `viewResized`.
                .onChange(of: [viewportWidth(geometry.size), fitWidth(geometry.size)]) { oldValues, newValues in
                    // What was held belongs to the old size.
                    dropPinch()
                    let old = oldValues[0], new = newValues[0]
                    // Left to right a page fills the view, so another width moves them all: the one being read stays.
                    if pageDirection == .horizontal, newValues[1] * zoom + 48 <= new + 0.5 {
                        if let id = currentPageID, !jumpPending { scrollToPage(id, size: geometry.size) }
                        return
                    }
                    // A page that is as wide as before and fits sideways stays centred without help (the Mac fits the
                    // height, so a sidebar toggle often changes only the viewport). Re-pinning from stale frames would jump.
                    if abs(oldValues[1] - newValues[1]) < 0.5, newValues[1] * zoom + 48 <= new + 0.5 { return }
                    // On a resize (sidebar toggle, rotation, window resize) SwiftUI re-pins the tracked page's
                    // top-leading corner, which drops the side margin. Keep the same spot, centred sideways.
                    // `frames` still holds the old layout here.
                    // The Mac window's height settles over the first frames (the fit size follows it), and the old frames can then
                    // lie outside the new viewport middle; a point off every page isn't a spot to keep.
                    guard let spot = anchor(at: CGPoint(x: old / 2, y: geometry.size.height / 2), size: geometry.size), (0...1).contains(spot.fraction.y) else {
                        // No page frames yet (first layout at launch): centre sideways, keep the vertical spot.
                        // A pending jump to a page (search result) already centres it; don't overwrite it.
                        // The centring offset, as a scroll point (see `scrollPoint`).
                        if !jumpPending, pageDirection == .vertical { scrollPosition.scrollTo(x: scrollPoint(CGPoint(x: max(0, (fitWidth(geometry.size) * zoom + 48 - new) / 2), y: 0)).x) }
                        return
                    }
                    // At once, also when the sidebar is animated: a pen may land meanwhile.
                    withAnimation(nil) { setZoom(zoom, anchor: ZoomAnchor(pageID: spot.pageID, fraction: spot.fraction, location: CGPoint(x: new / 2, y: spot.location.y)), size: geometry.size) }
                }
                #endif
                #if os(iOS)
                .overlay(alignment: .trailing) { fastScrollHandle(geometry.size) }
                #endif
                .onPreferenceChange(PageFrames.self) { values in
                    frames = values
                    #if os(macOS)
                    let viewport = CGRect(x: 0, y: 0, width: viewportWidth(geometry.size), height: geometry.size.height)
                    if let id = mostVisiblePage(document.notebook.pages.map(\.id), frames: values, viewport: viewport) {
                        currentPageID = id
                    }
                    #endif
                }
                .onChange(of: editor.scrollRequest, initial: true) { runScrollRequest(size: geometry.size) }
                .sheet(isPresented: $showPagesSheet, onDismiss: {
                    if let id = deferredDeletePage { pendingDeletePage = id; deferredDeletePage = nil }
                    if let panel = deferredPanel { editor.panel = panel; deferredPanel = nil }
                }) {
                    NavigationStack {
                        PageNavigator(editor: editor, currentPageID: currentPageID, requestDelete: { id in deferredDeletePage = id; showPagesSheet = false }, openPanel: { deferredPanel = $0; showPagesSheet = false },
                                      appendPage: { appendPage() },
                                      segmentRequest: $editor.pageSidebarSegment) { id in
                            showPagesSheet = false
                            scrollToPage(id, size: geometry.size)
                        }.mSheetPage("Pages", confirm: { showPagesSheet = false })
                    }.macSheetFrame(minWidth: 340, minHeight: 480).presentationDetents([.medium, .large]).windowSheet()
                }
                .background(inWorkspace ? AnyShapeStyle(DS.token.surfaceCanvas) : AnyShapeStyle(.primary.opacity(0.07)))
                .overlay(alignment: .bottom) { pageStripLayer }
                .overlay(alignment: .bottom) { canvasCapsules }
                #if os(iOS)
                .overlay(alignment: pageDirection == .vertical ? .bottom : .trailing) { PagePullHint(pull: pull, direction: pageDirection).padding(20) }
                #endif
                // "Page deleted" · Undo, floating above the bottom of the canvas.
                .mToast(inWorkspace ? editor.noticeToast(undo: "noticeUndoButton", "editorNotice") : nil, bottom: noticeBottom) { editor.notice = nil }
                #if os(iOS)
                .gesture(PagePinch { pinched(spread: $0, at: $1, size: geometry.size) } ended: { endPinch(size: geometry.size) })
                #else
                .simultaneousGesture(MagnifyGesture().onChanged { value in
                    if pinchStart == nil {
                        pinchStart = zoom
                        pinchAnchor = anchor(at: CGPoint(x: value.startAnchor.x * viewportWidth(geometry.size), y: value.startAnchor.y * geometry.size.height), size: geometry.size)
                    }
                    setZoom((pinchStart ?? 1) * value.magnification, anchor: pinchAnchor, size: geometry.size)
                }.onEnded { _ in
                    setZoom(EditorZoom.released(zoom), anchor: pinchAnchor, size: geometry.size)
                    pinchStart = nil; pinchAnchor = nil
                })
                #endif
            Color.clear.frame(width: geometry.size.width - viewportWidth(geometry.size))   // the page sidebar
        }
        // On the right, under its button; the library's sidebar is on the left. As in `workspaceRoot` it moves in a stack of its
        // own, and the pages take their new place at once: on its way out it slides over them.
        .overlay(alignment: .topTrailing) {
            // As wide without the sidebar: in a stack that shrinks to nothing it would leave from the wrong place.
            HStack(spacing: 0) {
                if showsSidebar(geometry.size) {
                    sidebarColumn.frame(width: sidebarWidth)
                        .overlay(alignment: .leading) { DSSeparator(vertical: true) }
                        .modifier(SlidesIn(width: sidebarWidth, atOnce: pageAreaSize == .zero))
                }
            }
            .frame(width: sidebarWidth, alignment: .topLeading)
            .frame(maxHeight: .infinity, alignment: .top)
            // Not over what is beside the pages (Ask AI, the other split pane). Higher than the stack, for backgrounds under the bars.
            .clipShape(Rectangle().scale(x: 1, y: 3))
            .animation(DS.motion.panel, value: showsSidebar(geometry.size))
        }
        #if os(iOS)
        .background { GlidesPages(state: [showsSidebar(geometry.size)]) }
        #endif
    }

    /// Page navigator, or document search while it is open (Mac).
    @ViewBuilder private var sidebarColumn: some View {
        if searching && searchInSidebar {
            DocumentSearchSidebar(editor: editor, session: session) { editor.endFind() }
        } else {
            PageNavigator(editor: editor, currentPageID: currentPageID, requestDelete: { pendingDeletePage = $0 }, openPanel: { editor.panel = $0 },
                          appendPage: { appendPage() }, managePages: { openAllPages() }, close: { showPages = false },
                          segmentRequest: $editor.pageSidebarSegment) { id in scrollToPage(id, size: pageAreaSize) }
        }
    }

    /// The "n / m" pill under the page (Figma 2004:2), with the zoom beside it while that changes. It stays in the
    /// accessibility tree: UI tests and VoiceOver read the page number there.
    @ViewBuilder private var canvasCapsules: some View {
        let count = document.notebook.pages.count
        if inWorkspace {
            #if os(iOS)
            let canGoToPage = !compact && workspaceSize != .compact && UIDevice.current.userInterfaceIdiom == .pad
            let pdfNavigation = canGoToPage && document.notebook.pages.contains { $0.pdfBacking != nil }
            #else
            let pdfNavigation = false
            #endif
            ZoomReader(pinch: pinch, zoom: zoom) { shown in MPagePill(page: currentPageNumber, count: count, zoomLabel: EditorZoom.label(shown),
                      showsZoom: !EditorZoom.isFitWidth(shown), fit: { zoomTo(1) },
                      showPages: {
                          #if os(iOS)
                          if pdfNavigation { openGoToPage(); return }
                          #endif
                          togglePageStrip()
                      }, pagesLabel: pdfNavigation ? "Go to page" : "Show pages", turn: pageDirection == .horizontal ? { showPage(at: currentPageNumber - 1 + $0) } : nil) {
                #if os(iOS)
                if canGoToPage {
                    if pdfNavigation {
                        Button("Show Pages", systemImage: "square.grid.2x2") { setStrip(true) }
                            .accessibilityIdentifier("showPagesButton")
                    } else if count > 1 {
                        Button("Go to Page…", systemImage: "arrow.right.square") { openGoToPage() }
                            .accessibilityIdentifier("goToPageButton")
                    }
                    Divider()
                }
                #endif
                Button(EditorZoom.wholeTitle, systemImage: EditorZoom.wholeSymbol) { zoomTo(1) }
                #if os(macOS)
                Button("Fit Width", systemImage: "arrow.left.and.right") { zoomTo(fitWidthZoom) }
                #endif
                Button("Zoom In", systemImage: "plus.magnifyingglass") { zoomTo(EditorZoom.zoomIn(zoom)) }
                Button("Zoom Out", systemImage: "minus.magnifyingglass") { zoomTo(EditorZoom.zoomOut(zoom)) }
                Divider()
                zoomLevelPicker
            } }
            #if os(iOS)
            .popover(isPresented: $showGoToPage, arrowEdge: .bottom) {
                GoToPagePopover(editor: editor, currentPage: currentPageNumber, toggleBookmark: { toggleBookmark() }) { openBookmarks() }
            }
            #endif
            #if DEBUG
            // The workspace pill replaces the status strip that carries the index probe.
            .background { SearchIndexProbe(search: session.shared.search) }
            #endif
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, MPlatformMetrics.current.pagePillInset).padding(.bottom, MPlatformMetrics.current.isMac ? 14 : 20)
            #if os(iOS)
            .opacity(showStrip && !compact ? 0 : 1)
            .allowsHitTesting(!showStrip || compact)
            .accessibilityHidden(showStrip && !compact)
            #endif
        } else {
            let sideways = pageDirection == .horizontal
            HStack(spacing: 0) {
                if sideways { PageTurnButton(delta: -1, enabled: currentPageNumber > 1) { showPage(at: currentPageNumber - 2) } }
                DSPageCapsule(text: "\(currentPageNumber) / \(count)", label: "Page \(currentPageNumber) of \(count)", identifier: "currentPageLabel") { showPagesSheet = true }
                if sideways { PageTurnButton(delta: 1, enabled: currentPageNumber < count) { showPage(at: currentPageNumber) } }
            }
                .overlay(alignment: .trailing) {
                    // Stays while zoomed, so "back to fit" is always one tap away.
                    ZoomReader(pinch: pinch, zoom: zoom) { shown in
                        DSZoomCapsule(text: EditorZoom.label(shown), shown: !EditorZoom.isFitWidth(shown)) { zoomTo(1) }
                    }
                        .fixedSize().alignmentGuide(.trailing) { $0[.leading] - DS.space.xs }
                }
                #if DEBUG && os(iOS)
                .background { SearchIndexProbe(search: session.shared.search) }
                #endif
                .padding(.bottom, 14)
        }
    }

    /// A picker, so the pill's menu marks the level the page is at.
    private var zoomLevelPicker: some View {
        let level: Binding<CGFloat?> = Binding(get: { EditorZoom.presets.first { abs(zoom - $0) < 0.005 } }, set: { if let level = $0 { zoomTo(level) } })
        return Picker("Zoom Level", selection: level) {
            ForEach(EditorZoom.presets, id: \.self) { (preset: CGFloat) in Text(EditorZoom.label(preset)).tag(CGFloat?.some(preset)) }
        }.pickerStyle(.inline)
    }

    private func showPage(at index: Int) {
        let pages = document.notebook.pages
        guard pages.indices.contains(index) else { return }
        // Set now: a quick second tap starts here, before the scroll reports the new page.
        currentPageID = pages[index].id
        scrollToPage(pages[index].id, size: pageAreaSize, animation: DS.motion.panel)
    }

    private var stripBottom: CGFloat { MPlatformMetrics.current.isMac ? 52 : 5 }
    /// Above the page strip while it is open: a notice without Undo stays until it is closed, and lay over the thumbnails.
    private var noticeBottom: CGFloat { showStrip && !compact ? stripBottom + PageStrip.height + 12 : 72 }

    /// N4a: the strip floats above the bottom of the canvas; a tap outside it closes it (like a popover).
    @ViewBuilder private var pageStripLayer: some View {
        if showStrip && !compact {
            ZStack(alignment: .bottom) {
                Color.black.opacity(0.001).contentShape(Rectangle()).onTapGesture { setStrip(false) }
                    .accessibilityHidden(true)
                PageStrip(editor: editor, currentPageID: currentPageID, jump: { scrollToPage($0, size: pageAreaSize) },
                          addPage: { appendPage() }, showAll: { openAllPages() },
                          changeTemplate: MPlatformMetrics.current.isMac ? nil : { id in
                              setStrip(false)
                              editor.panel = .template([id])
                          }, requestDelete: MPlatformMetrics.current.isMac ? nil : { id in
                              setStrip(false)
                              pendingDeletePage = id
                          }, goToPage: stripJumpAction)
                    .padding(.bottom, stripBottom)
                    .transition(DS.motion.slide(.bottom))
            }
            #if os(macOS)
            .onExitCommand { setStrip(false) }
            #endif
        }
    }

    private var stripJumpAction: (() -> Void)? {
        #if os(iOS)
        if document.notebook.pages.count >= 100 { return openGoToPage }
        #endif
        return nil
    }

    #if os(iOS)
    private func openGoToPage() {
        guard editor.commitText() else { return }
        showStrip = false
        guard showGoToPage else { showGoToPage = true; return }
        // Still marked as open although the tap got here, so nothing is on screen: open it again.
        showGoToPage = false
        Task { showGoToPage = true }
    }
    #endif

    private func togglePageStrip() {
        if compact {
            showPagesSheet = true
        } else {
            #if os(iOS)
            if !showStrip { showPages = false }
            #endif
            setStrip(!showStrip)
        }
    }

    private func setStrip(_ shown: Bool) {
        withAnimation(DS.motion.standard) { showStrip = shown }
    }

    private func openAllPages() {
        guard editor.commitText() else { return }
        showStrip = false
        editor.placeToKeep = currentPageID
        showAllPages = true
    }

    @ViewBuilder private var allPagesView: some View {
        AllPagesView(editor: editor, session: session, currentPageID: currentPageID,
                     jump: { id in showAllPages = false; scrollToPage(id, size: pageAreaSize) },
                     addPage: { appendPage() }, close: { showAllPages = false })
            #if os(macOS)
            .frame(minWidth: 860, idealWidth: 1100, minHeight: 600, idealHeight: 760)
            #endif
    }

    func viewportWidth(_ size: CGSize) -> CGFloat { max(0, size.width - (showsSidebar(size) ? sidebarWidth : 0)) }
    /// Width of a page at 100 %. The Mac fits the whole page, centred (ref 031/032): the tallest page fits the height, and a
    /// landscape page fits the width instead. iOS fits the width.
    func fitWidth(_ size: CGSize) -> CGFloat {
        let byWidth = max(100, viewportWidth(size) - 48)
        #if os(macOS)
        let tallest = CGFloat(document.notebook.pages.map { $0.size.height / $0.size.width }.max() ?? 1)
        guard size.height > pagesTop + 24, tallest > 0 else { return byWidth }
        return max(100, min(byWidth, (size.height - pagesTop - 24) / tallest))
        #else
        return byWidth
        #endif
    }
    /// The zoom that makes the current page fit the view's height (N10 "Fit page"): fit width × view height / page
    /// height, clamped to the zoom limits. 1 when the page already fits or when the view has no size yet.
    var fitPageZoom: CGFloat {
        guard pageAreaSize.width > 0, pageAreaSize.height > 0 else { return 1 }
        let page = document.notebook.pages.first { $0.id == currentPageID } ?? document.notebook.pages.first
        guard let page, page.size.width > 0, viewportWidth(pageAreaSize) > 48 else { return 1 }
        let ratio = (pageAreaSize.height - pagesTop - 24) / ((viewportWidth(pageAreaSize) - 48) * page.size.height / page.size.width)
        return min(1, EditorZoom.clamped(ratio))
    }
    /// The zoom that makes the page as wide as the view (Fit Width). 1 when the page already is.
    var fitWidthZoom: CGFloat {
        guard pageAreaSize.width > 0, pageAreaSize.height > 0 else { return 1 }
        return EditorZoom.clamped(max(100, viewportWidth(pageAreaSize) - 48) / fitWidth(pageAreaSize))
    }
    var currentBookmarked: Bool { editor.page(currentPageID)?.bookmark != nil }
    func toggleBookmark() {
        guard let id = currentPageID else { return }
        editor.commitAndChange { try document.setBookmark(currentBookmarked ? nil : "", forPage: id) }
    }
    /// The page's PDF, without what was written on it, becomes a paper in "My templates".
    func saveAsTemplate(_ ref: PDFPageRef) {
        let name = "\(document.notebook.title), page \(currentPageNumber)"
        Task {
            do {
                try await session.shared.templates.add(pdfAt: document.assetURL(ref.assetID), page: ref.pageIndex, rotation: ref.rotation, name: name)
                editor.notice = EditorNotice(text: "Saved in My templates. Choose it for a new page or document.")
            } catch { editor.errorMessage = error.localizedDescription }
        }
    }
    /// The "New" cell in the sidebar: a page at the end, in the last page's template.
    private func appendPage() {
        guard editor.commitText() else { return }
        let last = document.notebook.pages.last
        editor.addPage(at: nil, paper: last?.paper, size: last?.size, backing: session.shared.templates.backing(like: last))
    }
    func startRenaming() {
        title = document.notebook.title
        renaming = true
    }
    private func anchor(at point: CGPoint, size: CGSize) -> ZoomAnchor? {
        #if os(iOS)
        // From the layout, not the frames: at a second quick press those can still be the ones from before the first.
        let offset = pinch.landing ?? pinch.scrolled
        guard let grip = pageStack(size, zoom: zoom).grip(at: CGPoint(x: point.x + offset.x, y: point.y + offset.y)) else { return nil }
        return ZoomAnchor(pageID: document.notebook.pages[grip.page].id, fraction: grip.fraction,
                          location: CGPoint(x: grip.point.x - offset.x, y: grip.point.y - offset.y))
        #else
        guard let id = frames.first(where: { $0.value.contains(point) })?.key ?? currentPageID, let frame = frames[id], frame.width > 0, frame.height > 0 else { return nil }
        return ZoomAnchor(pageID: id, fraction: CGPoint(x: (point.x - frame.minX) / frame.width, y: (point.y - frame.minY) / frame.height), location: point)
        #endif
    }
    private func setZoom(_ value: CGFloat, anchor: ZoomAnchor?, size: CGSize) {
        pinch.reset()
        zoom = EditorZoom.clamped(value)
        cancelJumpCheck()
        guard let anchor, let index = document.notebook.pages.firstIndex(where: { $0.id == anchor.pageID }) else { return }
        // The page point under `anchor.location` stays there (pinch centre, view middle, resize).
        let stack = pageStack(size, zoom: zoom), offset = stack.offset(page: index, fraction: anchor.fraction, at: anchor.location)
        #if os(iOS)
        buildPages(at: offset, in: stack, landing: true)
        #endif
        scrollPosition.scrollTo(point: scrollPoint(offset))
    }
    /// Something else moves the pages. Fingers that already let go keep the zoom they left.
    private func dropPinch() {
        let goal = pinch.goal
        pinch.reset()
        if let goal { zoom = goal }
    }

    #if os(iOS)
    private func pinched(spread: CGFloat, at location: CGPoint, size: CGSize) {
        if !pinch.engaged || pinch.settling != nil {
            // Two fingers that scroll never keep exactly the same distance.
            guard abs(spread - 1) > 0.1, spread > 0 else { return }
            let pages = document.notebook.pages
            // As the pages are on screen now: laid out, or still easing to their resting place.
            var level = zoom, stack = pageStack(size, zoom: zoom), offset = pinch.scrolled
            if let hold = pinch.hold, let index = pages.firstIndex(where: { $0.id == hold.pageID }) {
                level = hold.level; stack = pageStack(size, zoom: level)
                offset = stack.freeOffset(page: index, fraction: hold.fraction, at: hold.location)
            }
            guard let grip = stack.grip(at: CGPoint(x: location.x + offset.x, y: location.y + offset.y), among: { builtPages.contains(pages[$0].id) }) else { return }
            cancelJumpCheck()
            pinch.take(.init(pageID: pages[grip.page].id, fraction: grip.fraction, location: CGPoint(x: grip.point.x - offset.x, y: grip.point.y - offset.y), level: level),
                       spread: spread, fingers: location)
        }
        pinch.update(spread: spread, fingers: location)
        showPinch(size: size)
    }
    private func showPinch(size: CGSize) {
        // The page can be deleted in mid-pinch, here or on another device.
        guard let hold = pinch.hold, let index = document.notebook.pages.firstIndex(where: { $0.id == hold.pageID }) else { dropPinch(); return }
        let target = pageStack(size, zoom: hold.level)
        pinch.show(hold, page: index, laidOutBy: pageStack(size, zoom: zoom), as: target)
        // Zooming out brings more pages into view.
        buildPages(at: target.freeOffset(page: index, fraction: hold.fraction, at: hold.location), in: target)
    }
    /// The fingers are up, or the system took the touches away.
    private func endPinch(size: CGSize) {
        guard let hold = pinch.hold, pinch.settling == nil else { return }
        guard let index = document.notebook.pages.firstIndex(where: { $0.id == hold.pageID }) else { pinch.reset(); return }
        // Hardly any zoom: it was a scroll.
        let level = abs(hold.level / zoom - 1) < 0.03 ? zoom : EditorZoom.released(hold.level)
        let rest = pageStack(size, zoom: level).restingLocation(page: index, fraction: hold.fraction, at: hold.location)
        let land = { setZoom(level, anchor: ZoomAnchor(pageID: hold.pageID, fraction: hold.fraction, location: rest), size: size) }
        if level == hold.level, hypot(rest.x - hold.location.x, rest.y - hold.location.y) < 0.5 { land(); return }
        pinch.settle(to: level, at: rest, waits: { editor.isDrawing }, step: { showPinch(size: size) }, done: land)
    }
    #endif

    /// Goes to the page asked for (a new page, a search hit, the page to open on). Waits until the view has a size.
    private func runScrollRequest(size: CGSize) {
        guard let id = requestedPage, size.width > 0, size.height > 0 else { return }
        if let page = document.notebook.pages.first(where: { $0.id == id }) {
            if let hit = editor.searchHit, hit.pageID == id, let rect = hit.matchRects.first {
                scrollToPage(id, anchor: UnitPoint(x: min(1, max(0, rect.midX / page.size.width)), y: min(1, max(0, rect.midY / page.size.height))), size: size)
            } else { scrollToPage(id, size: size) }
        }
        startPage = nil
        editor.scrollRequest = nil
    }

    /// Space above page 1. In a split, the pane's name floats there (10 pt down, 36 pt high).
    private var pagesTop: CGFloat { session.split == nil || phoneLayout ? 24 : 56 }

    /// The page stack in a page area of `size` (shared geometry, `PageStackGeometry` in MarginCore).
    private func pageStack(_ size: CGSize, zoom level: CGFloat) -> PageStackGeometry {
        PageStackGeometry(pageSizes: document.notebook.pages.map { CGSize(width: $0.size.width, height: $0.size.height) },
                          pageWidth: fitWidth(size) * level, gap: DS.metric.pageGap, padding: 24, topPadding: pagesTop,
                          viewport: CGSize(width: viewportWidth(size), height: size.height), direction: pageDirection)
    }

    /// Scrolls so the page's `anchor` point sits at the same relative spot of the page area, inside the padding:
    /// `.top` shows the page's top edge `pagesTop` below the top, centred sideways, exactly as page 1 sits at launch.
    /// Clamped, so a short last page never leaves blank space under it.
    private func scrollToPage(_ id: UUID, anchor unit: UnitPoint = .top, size: CGSize, zoom level: CGFloat? = nil, animation: Animation? = nil) {
        if level == nil { dropPinch() } else { pinch.reset() }
        #if os(macOS)
        // The Mac keeps SwiftUI's jump by id: the bottom-aligned landing below was seen on iOS 26.5, and the Mac pages
        // fit the window height at 100 %. (Zoomed in, Mac pages are taller than the view too; not changed here.)
        withAnimation(animation) { scrollPosition.scrollTo(id: id, anchor: unit) }
        #else
        // iOS jumps by offset. `scrollTo(id:anchor: .top)` on iOS 26.5 left a page taller than the view bottom-aligned:
        // an added page, a jump or audio follow showed only the page's lower part.
        guard let index = document.notebook.pages.firstIndex(where: { $0.id == id }), size.width > 0, size.height > 0 else { return }
        let jump = PendingJump(pageID: id, anchor: CGPoint(x: unit.x, y: unit.y), size: size, zoom: level ?? zoom)
        let offset = pageStack(size, zoom: jump.zoom).jumpOffset(page: index, anchor: jump.anchor)
        let shown = builtPages
        pinch.arrival = (id, offset)
        buildPages(at: offset, in: pageStack(size, zoom: jump.zoom), landing: true)
        if animation != nil { builtPages.formUnion(shown) }   // the pages it moves away from are still on screen
        withAnimation(animation) { scrollPosition.scrollTo(point: scrollPoint(offset)) }
        checkJump(jump, offset: offset, after: animation == nil ? 0.15 : 0.45)
        #endif
    }

    #if os(iOS)
    /// A jump whose landing is still to be checked against the page's real frame.
    private struct PendingJump: Equatable {
        let pageID: UUID
        let anchor: CGPoint
        let size: CGSize
        let zoom: CGFloat
    }

    /// Checks a jump against the target page's own frame and corrects it, at most twice (`PageJumpCheck`, MarginCore).
    /// The offset adds up exact page heights, but LazyVStack sizes rows it hasn't built from an estimate, so with mixed
    /// page sizes (a scanned PDF, a landscape page) a long jump can land off target until they are built. Only fresh
    /// frames are measured (from a layout pass after the last scroll): the target's own, or, while its row isn't built,
    /// once the nearest built page's. A frame from before the scroll, measured under a busy main thread, pushed past
    /// the target. Ends by itself about a second after `delay`, so `jumpPending` can't stick.
    private func checkJump(_ jump: PendingJump, offset: CGPoint, after delay: Double) {
        jumpCheck?.cancel()
        pendingJump = jump
        guard let index = document.notebook.pages.firstIndex(where: { $0.id == jump.pageID }) else { pendingJump = nil; return }
        // Page id to index as of this jump, to hand the built rows' frames to `PageJumpCheck` by index.
        let indices: [UUID: Int] = Dictionary(document.notebook.pages.enumerated().map { i, page in (page.id, i) }, uniquingKeysWith: { first, _ in first })
        // `frames` still holds the layout from before this scroll here.
        let framesAtJump = Self.framesByIndex(frames, indices)
        jumpCheck = Task { @MainActor in
            var check = PageJumpCheck(page: index, offset: offset, framesAtJump: framesAtJump)
            let deadline = ContinuousClock.now + .seconds(delay + 1)
            try? await Task.sleep(for: .seconds(delay))
            checking: while !Task.isCancelled, pendingJump == jump, !scrollPosition.isPositionedByUser, ContinuousClock.now < deadline {
                switch check.next(frames: Self.framesByIndex(frames, indices), stack: pageStack(jump.size, zoom: jump.zoom)) {
                case .done: break checking
                case .wait: try? await Task.sleep(for: .milliseconds(100))
                case .scroll(let corrected):
                    scrollPosition.scrollTo(point: scrollPoint(corrected))
                    try? await Task.sleep(for: .seconds(delay))
                }
            }
            if !Task.isCancelled, pendingJump == jump { pendingJump = nil }
        }
    }

    /// The built rows' frames keyed by page index (`indices`: page id to index), as `PageJumpCheck` takes them.
    private static func framesByIndex(_ frames: [UUID: CGRect], _ indices: [UUID: Int]) -> [Int: CGRect] {
        var out: [Int: CGRect] = [:]
        for (id, frame) in frames { if let i = indices[id] { out[i] = frame } }
        return out
    }
    #endif

    private func cancelJumpCheck() {
        #if os(iOS)
        jumpCheck?.cancel()
        jumpCheck = nil
        pendingJump = nil
        #endif
    }

    /// A content offset (`PageStackGeometry`, padding included) as the point `ScrollPosition.scrollTo(point:)` takes.
    /// Measured on iOS 26.5 with CI diagnostics for #28, vertical-only and two-axis: the point is the content offset
    /// itself. (Subtracting 24, as zoom did since 257fecd, moved the zoomed page 24 pt off the pinch centre.) Not
    /// measured on the Mac, which keeps its old conversion.
    private func scrollPoint(_ offset: CGPoint) -> CGPoint {
        #if os(macOS)
        CGPoint(x: offset.x - 24, y: offset.y - 24)
        #else
        offset
        #endif
    }

    /// A jump to a page is on its way and a first-layout re-centre mustn't replace it. The iOS jump check clears itself.
    private var jumpPending: Bool {
        #if os(macOS)
        scrollPosition.viewID != nil
        #else
        scrollPosition.viewID != nil || pendingJump != nil
        #endif
    }
    /// Which keys reach the ink now. The Mac's own Edit menu checks its text fields (MarginCommands).
    private var keys: EditorKeys {
        #if os(iOS)
        let typing = editor.textDraft != nil || TextFocus.shared.isTyping
        #else
        let typing = editor.textDraft != nil
        #endif
        return EditorKeys(hasSelection: !editor.selection.isEmpty, isTyping: typing, sheetIsOpen: windowErrors?.sheets.isEmpty == false)
    }
    private var selectionShortcuts: some View {
        let keys = self.keys
        return HStack {
            // On Mac the Edit menu owns delete/copy/cut/paste (MarginCommands); only Escape has no menu item.
            #if os(iOS)
            Button("Delete selection") { editor.deleteSelection() }.keyboardShortcut(.delete, modifiers: []).disabled(!keys.reachSelection)
            Button("Copy") { editor.clipboard = editor.selection }.keyboardShortcut("c", modifiers: .command).disabled(!keys.reachSelection)
            Button("Cut") { editor.cutSelection() }.keyboardShortcut("x", modifiers: .command).disabled(!keys.reachSelection)
            Button("Paste") {
                if let id = currentPageID { editor.pasteFromClipboard(into: id, in: session) }
            }.keyboardShortcut("v", modifiers: .command).disabled(!keys.reachPage)
            #endif
            #if os(iOS)
            // Focus mode's shortcut (⇧⌘F); the Mac menu bar binds it instead, so it is not registered twice.
            Button("Focus Mode") { session.setFocusMode(!session.focusMode) }
                .keyboardShortcut("f", modifiers: [.command, .shift]).disabled(!inWorkspace)
            #endif
            Button("Clear selection") { editor.clearSelection() }.keyboardShortcut(.escape, modifiers: [])
                .disabled(!keys.reachSelection)   // otherwise it takes Esc from the ⌘K palette or the find bar
            // Esc leaves focus mode, but a selection clears first.
            Button("Exit focus mode") { session.setFocusMode(false) }.keyboardShortcut(.escape, modifiers: [])
                .disabled(!showsFocus || !editor.selection.isEmpty || !keys.reachPage)   // while typing, Esc is the field's
        }.disabled(editor.textDraft != nil).hidden()
        #if DEBUG
        .overlay { SelectionKeysProbe(title: document.notebook.title, reachSelection: keys.reachSelection) }
        #endif
    }
}

private extension View {
    @ViewBuilder func navigationBarTitleDisplayModeCompat() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}

/// Left to right, a scroll ends on a whole page (`PageStackGeometry.resting`).
private struct RestsOnPages: ScrollTargetBehavior {
    let stack: PageStackGeometry
    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        if let place = stack.resting(near: target.rect.origin, from: context.originalTarget.rect.origin, flicked: abs(context.velocity.dx) > 0.1) {
            target.rect.origin = place
        }
    }
}

#if os(macOS)
/// The page that counts as current: the one with the largest visible area. Pages within 1% of the largest count as
/// tied and the topmost wins, so two whole pages in a narrow window don't pick the lower one by a rounding difference.
/// nil when no page is visible.
private func mostVisiblePage(_ pages: [UUID], frames: [UUID: CGRect], viewport: CGRect) -> UUID? {
    var visible: [(id: UUID, area: CGFloat)] = []
    for id in pages {
        guard let frame = frames[id] else { continue }
        let intersection: CGRect = frame.intersection(viewport)
        if !intersection.isNull { visible.append((id, intersection.width * intersection.height)) }
    }
    guard let best = visible.map(\.area).max(), best > 0 else { return nil }
    let threshold: CGFloat = best * 0.99
    return visible.first(where: { $0.area >= threshold })?.id
}
#endif

extension EnvironmentValues {
    @Entry var paneCommandsEnabled = true
}

private struct PaneShortcut: ViewModifier {
    @Environment(\.paneCommandsEnabled) private var enabled
    let shortcut: KeyboardShortcut

    func body(content: Content) -> some View {
        content.keyboardShortcut(enabled ? shortcut : nil)
    }
}

extension View {
    func paneShortcut(_ key: KeyEquivalent, modifiers: EventModifiers) -> some View {
        modifier(PaneShortcut(shortcut: KeyboardShortcut(key, modifiers: modifiers)))
    }

    func paneShortcut(_ shortcut: KeyboardShortcut) -> some View {
        modifier(PaneShortcut(shortcut: shortcut))
    }
}

private struct PhoneNavigationStack<Content: View>: View {
    let isOn: Bool
    @ViewBuilder let content: () -> Content
    var body: some View {
        if isOn { NavigationStack(root: content) } else { content() }
    }
}
