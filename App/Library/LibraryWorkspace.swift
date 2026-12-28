import MarginCloud
import MarginCore
import SwiftUI

/// The Mac and iPad layout (Figma V3.5 frames R1, R2, M1): a full-height sidebar and an edge-to-edge main area with the open
/// document or a library page.
extension LibraryView {
    // MARK: Root

    var workspaceRoot: some View {
        // The width is read during layout, so a crowded window never draws the sidebar first and then drops it.
        GeometryReader { proxy in
            // Focus mode (phase 6) hides the sidebar too: only the page and the floating toolbar stay.
            let hidden = sidebarCollapsed(width: proxy.size.width) || (session.focusMode && session.editor != nil) || (typingNeedsRoom(proxy) && !sidebarOverTyping)
            HStack(spacing: 0) {
                // V3.5 (frames R1, R2, M1): a full-height sidebar and an edge-to-edge main area; no card, and tabs only
                // inside the editor with two or more documents.
                HStack(spacing: 0) {
                    if !hidden && WidthClass(width: proxy.size.width) != .compact {
                        v35Sidebar.frame(width: librarySidebarWidth).transition(DS.motion.slide(.leading))
                    }
                }
                .frame(maxHeight: .infinity, alignment: .topLeading)   // empty, it would shrink to its middle and take the leaving sidebar along
                // The whole screen changes then: a sidebar still on its way would leave a gap beside the library or cover the page's tools.
                .animation(nil, value: session.editor == nil)
                .onChange(of: typingNeedsRoom(proxy), initial: true) { _, needed in
                    typingHidesSidebar = needed
                    if !needed { sidebarOverTyping = false }
                }
                // Here, not in `toggleSidebar`: focus mode moves the sidebar too.
                .animation(DS.motion.panel, value: hidden)
                .zIndex(1)   // on its way out it slides over the page, not under it
                v35Main(sidebarHidden: hidden)
                    // The library moves with it. An open page takes its new place at once: one that slid along would bend a
                    // stroke that starts meanwhile (THE-127).
                    .animation(session.editor == nil ? DS.motion.panel : nil, value: hidden)
                    .accessibilityHidden(!hidden && WidthClass(width: proxy.size.width) == .compact)   // behind the drawer
                    .environment(\.mWindowButtons, hidden || WidthClass(width: proxy.size.width) == .compact ? windowButtons : 0)   // else the sidebar has the corner
            }
            #if os(iOS)
            // An open page makes room at once, and the sidebar slides in after it: over its own colour, not over a gap.
            .background(alignment: .leading) {
                if !hidden && WidthClass(width: proxy.size.width) != .compact {
                    DS.token.surfaceSidebar.frame(width: librarySidebarWidth).ignoresSafeArea()
                }
            }
            #endif
            .overlay {
                // A stack of its own: an overlay's alignment places its views as one group, which left the sidebar centered.
                ZStack(alignment: .leading) {
                    if !hidden && WidthClass(width: proxy.size.width) == .compact {
                        Color.black.opacity(0.15).ignoresSafeArea().onTapGesture { toggleSidebar() }
                            .transition(DS.motion.fade)
                        v35Sidebar.frame(width: min(librarySidebarWidth, proxy.size.width - 56))   // room beside it to tap it away
                            .background(DS.token.surfaceWindow)
                            .transition(DS.motion.slide(.leading))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .animation(DS.motion.panel, value: hidden)
            }
            #if os(iOS)
            .background { GlidesPages(state: [hidden || WidthClass(width: proxy.size.width) == .compact, session.focusMode]) }
            #endif
        }
        .onChange(of: workspaceSize) { _, _ in compactSidebarShown = false }
        .onChange(of: session.editor == nil) { _, _ in compactSidebarShown = false }
        .foregroundStyle(DS.token.textPrimary)
        .background { workspaceBackground }
        #if os(macOS)
        .background(DSTransparentTitleBar())
        .ignoresSafeArea()
        .environment(\.windowIsCovered, windowCover != nil)
        .overlay { macOverlay.animation(DS.motion.standard, value: overlay) }
        // Only the Mac menu bar reads the table today; the iPad menu bar (phase 7) will publish it there too.
        .focusedSceneValue(\.marginCommands, commandHandlers)
        .focusedSceneValue(\.marginWindowCover, windowCover)
        // ⌘1 grid, ⌘2 list on the Mac library (frame M8 view switch). Hidden buttons: the keys only.
        .background {
            Group {
                Button("Grid view") { listMode = false }.keyboardShortcut("1", modifiers: .command)
                Button("List view") { listMode = true }.keyboardShortcut("2", modifiers: .command)
            }.disabled(windowCover != nil).hidden()
        }
        #else
        .onChange(of: session.editor == nil) { _, closed in if closed { sidebarPinned = false } }
        #endif
        .background {
            #if os(iOS)
            // iPad hardware keyboards; on the Mac the Go menu's Quick Open owns ⌘K.
            Button("Quick Open") { toggleQuickOpen() }.keyboardShortcut("k", modifiers: .command).hidden()
            #endif
            if search.active && !quickOpenShown && newMenu == nil { Button("Close search") { search.close() }.keyboardShortcut(.escape, modifiers: []).hidden() }
        }
        .overlay { newMenuOverlay.animation(DS.motion.quick, value: newMenu) }
        .overlay { quickOpenOverlay.animation(DS.motion.standard, value: quickOpenShown) }
        .overlay { syncMenuOverlay.animation(DS.motion.quick, value: syncMenu) }
        .onChange(of: quickOpenShown) { newMenu = nil }
        // Opened again while it fades out: the sheet is no longer wanted.
        .onChange(of: syncMenu) { if syncMenu != nil { restoresAfterSyncMenu = false } }
        .onChange(of: location) { endSelection(); newMenu = nil }
        // A document that left the page (its tag or star taken off, filtered out) is no longer selected, so the bar
        // never acts on one that isn't shown.
        .onChange(of: selecting ? selectableDocs.map(\.id) : []) { before, now in selectedDocs.subtract(Set(before).subtracting(now)) }
        .onChange(of: session.editor == nil) { endSelection(); newMenu = nil }
    }

    #if os(macOS)
    /// What is drawn over the whole window without being a sheet.
    private var windowCover: MarginWindowCover? {
        overlay != nil || session.tagEditor != nil ? .form : quickOpenShown ? .palette : nil
    }
    #endif

    /// The sync menu, above the pages. Its "Restore from Backup…" opens a system sheet, which is dropped when asked for
    /// in the same update as an overlay's removal: it waits for `onDisappear` and one run-loop pass.
    private var syncMenuOverlay: some View {
        Group {
            if let anchor = syncMenu {
                SyncMenuOverlay(session: session, anchor: anchor, close: { syncMenu = nil }, openRecovered: { openRecovered($0) }, openBackup: {
                    restoresAfterSyncMenu = true
                    syncMenu = nil
                })
                .onDisappear {
                    guard restoresAfterSyncMenu else { return }
                    restoresAfterSyncMenu = false
                    DispatchQueue.main.async { sheet = .restore(BackupSheetModel(shared: session.shared)) }
                }
                .transition(DS.motion.fade)
            }
        }
    }

    @ViewBuilder var workspaceBackground: some View {
        #if os(macOS)
        ZStack { DSSidebarBackground(); DS.token.surfaceWindow.opacity(0.55) }
        #else
        DS.token.surfaceWindow.ignoresSafeArea()
        #endif
    }

    /// The open document edge to edge, or the library page on `surface/paper`. With the sidebar away, the library
    /// keeps its toggle at the top leading corner (the editor has it in its toolbar); on the Mac it sits after the
    /// traffic lights.
    @ViewBuilder func v35Main(sidebarHidden: Bool) -> some View {
        Group {
            if showsSplit {
                // Frames N12/M5 split view: two editors side by side under one paired tab.
                SplitEditorView(session: session, sidebarHidden: sidebarHidden,
                                chromeFor: { workspaceChrome(for: $0, sidebarHidden: sidebarHidden) }, newTab: { newNotebookAction() })
                .background(DS.token.surfaceWindow.ignoresSafeArea())
            } else if let editor = session.editor {
                let chrome = workspaceChrome(for: editor.document.notebook.id, sidebarHidden: sidebarHidden)
                VStack(spacing: 0) {
                    #if os(iOS)
                    // Outside the editor, which is a new view for every document: the row stays where it is, and its tabs
                    // can open, close and move.
                    if chrome.showsTabs && !session.focusMode {
                        V35TabRow(session: session, commands: chrome.documentCommands.merging(editor.titleCommands)) { newNotebookAction() }
                            .animation(DS.motion.panel, value: sidebarHidden)   // beside the sidebar all the way
                            .zIndex(1).transition(DS.motion.bar)
                    }
                    #endif
                    EditorView(editor: editor, session: session).id(editor.document.notebook.id)
                        .environment(\.workspaceChrome, chrome)
                }
                .background(DS.token.surfaceWindow.ignoresSafeArea())
                .transition(DS.motion.fade)   // on its way out it takes no more ink
            } else {
                libraryPage
                    .safeAreaInset(edge: .top, spacing: 0) {
                        #if os(macOS)
                        if showsMacLibraryTitleBar {
                            // Frames M3 / M8: the Mac library's title bar (the page name, filter, sort, select, "+ New").
                            macLibraryTitleBar.background { Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()) }
                        } else {
                            // The title-bar row: always there (the window drags by it), with the toggle once the sidebar is away.
                            HStack(spacing: 0) {
                                if sidebarHidden {
                                    Color.clear.frame(width: 70, height: 1)   // the traffic lights
                                    MToolButton(symbol: "sidebar.left", label: "Show sidebar", action: toggleSidebar)
                                        .accessibilityIdentifier("toggleSidebarButton")
                                }
                                Spacer()
                                // N6: on a library page (Home, folder, collection) "New document…" opens the sheet; a notebook keeps the row for its own chrome.
                                if session.editor == nil {
                                    MToolButton(symbol: "plus", label: "New document") { newDocumentAction() }
                                        .accessibilityIdentifier("macNewDocumentButton")
                                }
                            }
                            .padding(.horizontal, 10).frame(height: 38)
                            .background { Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()) }
                        }
                        #else
                        if sidebarHidden {
                            HStack(spacing: 0) {
                                MToolButton(symbol: "sidebar.left", label: "Show sidebar", action: toggleSidebar)
                                    .accessibilityIdentifier("toggleSidebarButton")
                                Spacer()
                                // B2 (660 pt) has only the toggle. Narrower, the page's header has no room for New, and the
                                // sidebar covers most of the page: the two things people come for stay one tap away.
                                // The sidebar's footer names a sync problem, but it is closed here. (A recovered notebook has
                                // its banner on the page.)
                                if compact && session.shared.syncStatus().needsAttention {
                                    ToolbarSyncStatusButton(shared: session.shared) { syncMenu = .toolbar }
                                }
                                if compact && !search.active {
                                    MToolButton(symbol: "magnifyingglass", label: "Search all notes", action: startSearch)
                                        .accessibilityIdentifier("librarySearchButton")
                                    NewButton(iconOnly: true, filled: true, press: pressNew).accessibilityIdentifier("newButton")
                                        .padding(.leading, 4)
                                }
                            }
                            .padding(.leading, 12 + windowButtons).padding(.trailing, 12).padding(.top, 6)
                        }
                        #endif
                    }
                    .background((MPlatformMetrics.current.isMac ? DS.token.surfacePaper : DS.token.surfaceWindow).ignoresSafeArea())
                    .mToast(statusToast) { offlineToastDismissed = true }
                    .onChange(of: session.shared.syncStatus() == .offline) { _, offline in if offline { offlineToastDismissed = false } }
                    .overlay(alignment: .bottom) { ZStack { selectionActionBar }.animation(DS.motion.standard, value: selecting) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(DS.motion.panel, value: session.editor == nil)
        // Split view comes and goes at once: the same document would be on screen twice during a fade, and the old view
        // tidies up shared state (visible pages, find) when it goes.
    }

    /// Two pages side by side don't fit a phone or a narrow window: it shows the active one, and the other as a tab. The
    /// split is kept, and comes back when the window is wide enough.
    var showsSplit: Bool { session.split != nil && !compact }

    /// The sidebar toggle, Home and the open document's library commands, for the editor's toolbar and menus.
    func workspaceChrome(for id: UUID, sidebarHidden: Bool) -> WorkspaceChrome {
        let summary = session.library.summary(id)
        var location = summary.flatMap { session.library.primaryFolder(in: $0.folderIDs)?.name } ?? "Home"
        if let summary {
            let today = Calendar.current.isDateInToday(summary.modifiedAt)
            location += " · Edited " + summary.modifiedAt.formatted(date: today ? .omitted : .abbreviated, time: .shortened)
        }
        var chrome = WorkspaceChrome(sidebarHidden: sidebarHidden, toggleSidebar: toggleSidebar, home: leaveDocument, homeTitle: leavesTo, openSyncMenu: { syncMenu = .toolbar },
                                     documentCommands: summary.map(documentCommands(for:)) ?? CommandHandlers(), location: location)
        let liveCount = session.openTabs.reduce(0) { $0 + (session.library.summary($1) != nil ? 1 : 0) }
        // In split view the paired tab row belongs to the split editor, not to each pane's toolbar.
        if liveCount >= 2 && !showsSplit {
            chrome.showsTabs = true
            #if os(macOS)
            chrome.tabRow = { [session] commands in
                AnyView(V35TabRow(session: session, commands: commands) { newNotebookAction() })
            }
            #endif
        }
        return chrome
    }

    /// S2a: offline is a toast in the library (the editor shows a banner under its toolbar).
    private var statusToast: MToastItem? {
        if session.shared.syncStatus() == .offline && !offlineToastDismissed {
            MToastItem(id: "offline", message: SyncCopyTable.offlineToast, iconAsset: "CloudOff", stays: true, identifier: "offlineToast")
        } else { nil }
    }

    var libraryPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) { pageBody }
                // Selecting ends as its documents go: the headers, the marks and the cards would all cross each other.
                .animation(nil, value: selecting)
                // Documents and folders move to their new places when one is added, deleted or sorted. Not when
                // another page is shown: that is a new view.
                .animation(DS.motion.standard, value: documentOrder)
                .animation(DS.motion.standard, value: showsList)
                .padding(homePageInsets ?? DS.workspace.pagePadding)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        #if os(iOS)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 72 } action: { _, scrolled in pageScrolled = scrolled }
        .onAppear { pageScrolled = false }
        #endif
        .id(location)   // every page is a new view and starts at its top (THE-117)
        .scrollDismissesKeyboard(.interactively)
        // Frame M8: on the Mac the folder list starts closer to its header (8 pt below the title bar, like the frame).
        .contentMargins(.top, isMacFolderList ? 8 : nil, for: .scrollContent)
        #if os(iOS)
        // Before the banner's inset, so it is under the banner and not over it.
        .overlay(alignment: .top) { ZStack { if headerPinned { pinnedHeader.transition(DS.motion.fade) } }.animation(DS.motion.quick, value: headerPinned) }
        #endif
        .safeAreaInset(edge: .top, spacing: 0) { recoveryBanner }
        .animation(DS.motion.standard, value: session.shared.visibleRecoveryNotices.isEmpty)
        // The ActionBar floats over the page; the last row can still scroll above it.
        .safeAreaInset(edge: .bottom, spacing: 0) { if selecting { Color.clear.frame(height: 84) } }
        .overlay(alignment: .bottom) { importStatus }
        .dropDestination(for: URL.self) { urls, _ in importDropped(urls) }
        .onAppear { session.shared.refreshDue() }
        .onChange(of: notebooks.map(\.id)) { session.shared.refreshDue() }
    }

    private var documentOrder: [UUID] {
        folders.map(\.id) + selectableDocs.map(\.id)
    }

    @ViewBuilder var pageBody: some View {
        indexingStatus
        RepairBanner(session: session)
        if search.active { searchPage }
        else if let savedQuery {
            pageHeaderRow(stacked: compact && selecting, alignment: .bottom) { WSPageHeader(title: title) } trailing: {
                if selecting { selectionControls() } else if matches?.notebooks.isEmpty == false { selectToolButton() }
            }
            LibraryMatchesView(session: session, query: savedQuery, matches: $matches) {
                documentGrid($0, columns: nil, matched: true)
            }
            .id(location)
        }
        else if let folder = shownFolder { folderPage(folder) }
        else if location == .trash { trashPage }
        else if page.isCollection { collectionPage }
        else { homePage }
    }

    // MARK: Navigation

    /// Library pages show in place of the open notebook; its tab stays open.
    func showLibrary() { if session.editor != nil { session.close() } }

    func select(_ value: LibraryRoute) {
        compactSidebarShown = false
        showLibrary()
        search.close()
        location = value
        // R3: the sidebar tree opens down to the folder shown, and shows its subfolders.
        expandedFolders.formUnion(session.library.folderPath(to: value.folderID).map(\.id))
    }

    func startSearch() {
        endSelection()   // the bar must not act on documents the results hide
        let openID = session.activeID
        let documentFolder = openID.flatMap { session.library.summary($0) }.flatMap { session.library.primaryFolder(in: $0.folderIDs)?.id }
        compactSidebarShown = false   // the field is on the page there
        showLibrary()
        search.start(folder: folderID, notebook: openID, documentFolder: documentFolder)
    }

    /// iPad: a notebook open in a crowded window tucks the sidebar away (it comes back with the library) unless the person
    /// showed it again (`sidebarPinned`). Elsewhere the sidebar follows the toggle.
    /// Typing on the page in landscape with the on-screen keyboard and both sidebars open leaves the page a corner of the
    /// screen: this sidebar goes until the typing ends. `sidebarPinned` stays, so it comes back by itself;
    /// the sidebar button brings it back sooner (`sidebarOverTyping`).
    private func typingNeedsRoom(_ proxy: GeometryProxy) -> Bool {
        #if os(iOS)
        guard TextFocus.shared.isKeyboardDocked, let editor = session.editor, editor.textDraft != nil, Prefs.showPages.value else { return false }
        // The keyboard is part of the safe area, so the height without it is what is left above it.
        return proxy.size.width > proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom
        #else
        return false
        #endif
    }

    func sidebarCollapsed(width: CGFloat) -> Bool { sidebarCollapsed(WidthClass(width: width)) }
    func sidebarCollapsed(_ size: WidthClass) -> Bool {
        if size == .compact { return !compactSidebarShown }
        #if os(iOS)
        if session.editor != nil { return !sidebarPinned }   // V3.5: opening a document folds the sidebar away
        #endif
        return sidebarHidden
    }

    func toggleSidebar() {
        if workspaceSize == .compact { compactSidebarShown.toggle(); return }
        #if os(iOS)
        if session.editor != nil {
            // Hidden to make room for typing: the button says "Show sidebar", so it does.
            if typingHidesSidebar && !sidebarOverTyping { sidebarPinned = true; sidebarOverTyping = true } else { sidebarPinned.toggle() }
            return
        }
        #endif
        sidebarHidden.toggle()
    }

    /// The one-tap "New Notebook" (⌥⌘N on the Mac, + > New Notebook, an empty page's button): a notebook
    /// straight away with the last-used settings, placed in the folder shown (Home = top level). N6, the sheet with
    /// every choice, is `newDocumentAction`.
    func newNotebookAction() {
        #if os(macOS)
        guard overlay == nil else { return } // see `present`
        #endif
        quickNewNotebook()
    }

    /// The V3.5 N6 "New document" sheet (+ > New Notebook with Options…).
    func newDocumentAction() {
        #if os(macOS)
        present(.newDocument)
        #else
        sheet = .newDocument
        #endif
    }

    /// A double-click on "+", or the Quick Note command: a notebook straight away. Nobody was
    /// asked for a name, so the date and time tell quick notes apart.
    func quickNoteAction() {
        #if os(macOS)
        guard overlay == nil else { return } // see `present`
        #endif
        quickNewNotebook(title: "Quick Note \(Date.now.formatted(date: .abbreviated, time: .shortened))")
    }

    /// A notebook with the remembered settings (Dotted A4 portrait the first time), opened straight away.
    func quickNewNotebook(title: String = "") {
        var id: UUID?
        session.perform {
            let memory = NewDocumentMemory(defaults: Prefs.store)
            id = try NewDocumentCreator.quickCreate(title: title, folderID: folderID, in: session.library, memory: memory).id
        }
        if let id { session.open(id) }
    }

    func newFolderAction(parent: UUID?) {
        #if os(macOS)
        present(.newFolder(parent: parent))
        #else
        sheet = .newFolder(parent: parent)
        #endif
    }

    // MARK: Library home

    var filteredByKind: (NotebookSummary) -> Bool {
        let filter = filter
        return { filter == "pdf" ? $0.hasPDF : filter == "notes" ? !$0.hasPDF : true }
    }

    /// "Date Modified", "Date Created" or "Name": the sort as its menu shows it.
    private var sortTitle: String { LibrarySort(stored: sort).menuOrderItem.title }

    /// Sort order, and grid or list: the same two controls beside the documents of Home and of a folder.
    var viewOptions: some View {
        HStack(spacing: 6) {
            sortMenu
            viewSwitch
        }
        .padding(.vertical, -8)   // takes the room of its heading's line
        .accessibilityHidden(headerPinned)   // VoiceOver finds them in the pinned header then, once
    }

    /// Figma subfolder tile (`20:3166`): folder icon, name (Callout/Medium) and item count on `surface/raised`.
    /// Wider at accessibility sizes, so the names can be read.
    func folderCards(_ folders: [Folder]) -> some View {
        let large = typeMetrics.usesListLayout
        let column = compact ? GridItem(.adaptive(minimum: 220), spacing: 12)
            : GridItem(.adaptive(minimum: large ? 260 : 180, maximum: large ? .infinity : 240), spacing: 16)
        return LazyVGrid(columns: [column], alignment: .leading, spacing: 12) {
            ForEach(folders) { folder in
                let inside = Self.contentsText(folders: session.library.childFolders(of: folder.id).count,
                                               documents: session.library.notebookCount(inFolder: folder.id))
                Button { select(.folder(folder.id)) } label: {
                    HStack(spacing: 12) {
                        WSFolderIcon(folder: folder, width: 42)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(folder.name).mText(.calloutMedium).foregroundStyle(DS.token.textPrimary).lineLimit(large ? 2 : 1)
                            Text(inside).mText(.caption).foregroundStyle(DS.token.textSecondary).multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .frame(minHeight: 58)
                    .wsCard(fill: DS.token.surfaceRaised)
                    .contentShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(MPressStyle())
                .folderDrop(folder, session: session)
                .contextMenu { folderMenu(folder) }
                .accessibilityLabel("\(folder.name), folder, \(inside)").accessibilityIdentifier("folderTile_\(folder.name)")
                .accessibilityValue(FolderStyle.name(for: folder.symbol ?? "")).accessibilityAddTraits(.isButton)
            }
        }
    }

    @ViewBuilder func documentCollection(_ docs: [NotebookSummary]) -> some View {
        if showsList {
            if !docs.isEmpty { documentList(docs) }
        } else {
            documentGrid(docs, columns: nil)
        }
    }

    /// A document in a grid or a list: a tap opens it (or picks it while selecting), with its menu, its VoiceOver
    /// actions (people rarely find context menus with VoiceOver) and dragging onto a folder. The caller sets the button
    /// style. `matched` is a document a tag or smart folder found.
    func documentItem(_ notebook: NotebookSummary, matched: Bool = false, @ViewBuilder label: () -> some View) -> some View {
        Button {
            if selecting {
                toggleSelected(notebook.id)
            } else if notebook.deletedAt == nil {
                session.openFromLibrary(notebook.id)
            }
        } label: { label() }
            .contextMenu { notebookMenu(notebook) }
            .accessibilityActions { notebookActions(notebook) }
            .accessibilityAddTraits(selecting && selectedDocs.contains(notebook.id) ? .isSelected : [])
            .accessibilityIdentifier(matched ? "matchedNotebook_\(notebook.title)" : "notebookTile_\(notebook.title)")
            .draggable(NotebookDrag(id: notebook.id))
    }

    /// V3.5 DocCards in a grid: `columns` fixed (Home rows) or as many 180 pt cards as fit.
    func documentGrid(_ docs: [NotebookSummary], columns: Int?, matched: Bool = false) -> some View {
        let grid = columns.map { Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top), count: $0) }
            ?? [GridItem(.adaptive(minimum: compact ? 130 : 180, maximum: 260), spacing: 16, alignment: .top)]
        return LazyVGrid(columns: grid, alignment: .leading, spacing: 20) {
            ForEach(docs) { notebook in
                let selected = selectedDocs.contains(notebook.id)
                documentItem(notebook, matched: matched) {
                    MDocCard(summary: notebook, session: session, folder: folderShown(notebook), selected: selecting ? selected : nil)
                }
                .buttonStyle(MPressStyle())
                .accessibilityHint(selecting ? (selected ? "Selected. Tap to deselect." : "Tap to select.") : "")
            }
        }
    }

    /// Its folder's name, on pages that show documents of every folder; nil when it is in none.
    private func folderShown(_ notebook: NotebookSummary) -> String? {
        shownFolder == nil ? session.library.primaryFolder(in: notebook.folderIDs)?.name : nil
    }

    func documentList(_ docs: [NotebookSummary]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(docs.enumerated()), id: \.element.id) { index, notebook in
                documentItem(notebook) {
                    HStack(spacing: 10) {
                        if selecting { MSelectBadge(selected: selectedDocs.contains(notebook.id)) }
                        WSDocumentRow(summary: notebook, session: session, folder: folderShown(notebook))
                    }
                }
                .buttonStyle(.plain)
                if index < docs.count - 1 { Rectangle().fill(DS.token.borderSubtle).frame(height: 1) }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 4).wsCard()
    }

    // MARK: Folder page

    /// Figma R3 `136:26890`: the tappable path, the folder's icon, name and counts with sort, grid / list and New, then
    /// its subfolders and documents. Rename, colour and delete are on the folder's context menu (sidebar row, tile,
    /// title).
    @ViewBuilder func folderPage(_ folder: Folder) -> some View {
        let docs = notebooks.filter(filteredByKind)
        #if os(macOS)
        // M8 `140:15832`: on the Mac in List mode the documents are the sortable folder list (the header carries the
        // folder's name and actions). Grid mode and selection mode keep the page header below.
        if listMode && !selecting && !typeSize.isAccessibilitySize {
            folderPageList(folder, docs: docs)
        } else {
            folderPageHeader(folder, docs: docs)
        }
        #else
        folderPageHeader(folder, docs: docs)
        #endif
    }

    /// `isMacFolderList`: the Mac folder page showing the frame M8 list (its 20 pt top padding is reduced to 8).
    var isMacFolderList: Bool {
        #if os(macOS)
        session.editor == nil && !search.active && shownFolder != nil && listMode && !selecting && !typeSize.isAccessibilitySize
        #else
        false
        #endif
    }

    @ViewBuilder func folderPageHeader(_ folder: Folder, docs: [NotebookSummary]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            folderPath(folder).padding(.bottom, 8)
            pageHeaderRow(stacked: compact) {
                HStack(spacing: 14) {
                    WSFolderIcon(folder: folder, width: 51)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(folder.name).mText(.titleLarge).foregroundStyle(DS.token.textPrimary).lineLimit(1).accessibilityAddTraits(.isHeader)
                        Text(Self.contentsText(folders: folders.count, documents: notebooks.count)).mText(.caption).foregroundStyle(DS.token.textSecondary)
                    }
                    .contextMenu { folderMenu(folder) }
                }
            } trailing: {
                if selecting {
                    selectionControls()
                } else {
                    HStack(spacing: 8) {
                        MTypeFilterPopUp(filter: $filter)
                        if !docs.isEmpty { selectToolButton() }
                        if !compact { NewButton(press: pressNew).accessibilityIdentifier("folderNewButton") }
                    }
                    .accessibilityHidden(headerPinned)
                }
            }
            if !folders.isEmpty {
                MSectionTitle(title: "Folders", style: .headlineSmall).padding(.top, 26)
                folderCards(folders).padding(.top, 10)
            }
            if !docs.isEmpty {
                HStack(spacing: 12) {
                    MSectionTitle(title: "Documents", style: .headlineSmall)
                    Spacer(minLength: 0)
                    viewOptions
                }
                .padding(.top, 26)
                documentCollection(docs).padding(.top, 10)
            }
            if docs.isEmpty && !folders.isEmpty && !notebooks.isEmpty {
                WSEmpty(symbol: "line.3.horizontal.decrease", title: "No matching documents", message: "Choose All types to see everything.")
            }
            if docs.isEmpty && folders.isEmpty && session.library.isPartlyUnreadable {
                LibraryEmpty(library: session.library, title: "", message: "").padding(.top, 40)   // what was here may be what is damaged
            } else if docs.isEmpty && folders.isEmpty {
                // N15a `136:44339`: the EmptyState in the middle of the page.
                MEmptyState(title: filter == "all" ? "This folder is empty" : "Nothing of this type here",
                            message: "Create a notebook here, or drag documents and PDFs into this folder.") {
                    WSFolderIcon(folder: folder, width: 84)
                } actions: {
                    Button("New Notebook", systemImage: "plus") { newNotebookAction() }
                        .buttonStyle(.mPrimary).accessibilityIdentifier("emptyFolderNewNotebook")
                    Button("Import", systemImage: "square.and.arrow.down") { importPDF = true }
                        .buttonStyle(.mSecondary).accessibilityIdentifier("emptyFolderImport")
                }
                .containerRelativeFrame(.vertical, alignment: .center) { height, _ in
                    max(250, height - 160)
                }
                .accessibilityIdentifier("emptyFolderState")
            }
        }
    }

    /// What a folder holds, in the same words on its card and on its page.
    static func contentsText(folders: Int, documents: Int) -> String {
        folders + documents == 0 ? "Empty" : countText(folders: folders, documents: documents)
    }

    /// A page's title and, at the trailing edge, what can be done there; under the title where both don't fit.
    @ViewBuilder func pageHeaderRow(stacked: Bool, alignment: VerticalAlignment = .center, @ViewBuilder leading: () -> some View, @ViewBuilder trailing: () -> some View) -> some View {
        if stacked {
            VStack(alignment: .leading, spacing: 10) { leading(); trailing() }.frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: alignment, spacing: 14) { leading(); Spacer(minLength: 8); trailing() }
        }
    }

    static func countText(folders: Int, documents: Int, separator: String = " · ") -> String {
        var parts: [String] = []
        if folders > 0 { parts.append(folders == 1 ? "1 folder" : "\(folders) folders") }
        if documents > 0 || folders == 0 { parts.append(documents == 1 ? "1 document" : "\(documents) documents") }
        return parts.joined(separator: separator)
    }

    /// "‹ Home › University › Semester 1": every step opens that place. The parent is `folderBackButton`.
    func folderPath(_ folder: Folder) -> some View {
        let above = session.library.folderPath(to: folder.parentID)
        let steps: [(String, LibraryRoute)] = [("Home", LibraryRoute.home)] + above.map { ($0.name, LibraryRoute.folder($0.id)) }
        return ViewThatFits(in: .horizontal) {
            folderPathRow(steps, from: 0)
            folderPathRow(steps, from: steps.count - 1)   // too deep for the width: the folder above, which leads to the rest
        }
        .frame(minHeight: 16)
    }

    private func folderPathRow(_ steps: [(String, LibraryRoute)], from first: Int) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "chevron.left").font(.system(size: 9, weight: .semibold)).foregroundStyle(DS.token.accentBlue).accessibilityHidden(true)
            ForEach(Array(steps.enumerated()).dropFirst(first), id: \.offset) { index, step in
                if index > first { Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(DS.token.textTertiary) }
                Button { select(step.1) } label: { Text(step.0).mHitOutset() }
                    .buttonStyle(MPressStyle()).mText(.footnote).foregroundStyle(DS.token.accentBlue).lineLimit(1)
                    .accessibilityLabel(index == steps.count - 1 ? "Back to \(step.0)" : step.0)
                    .accessibilityIdentifier(index == steps.count - 1 ? "folderBackButton" : "folderPath_\(step.0)")
            }
        }
    }

    /// Figma Sort menu: sort icon and the order's name on `control/active`.
    var sortMenu: some View {
        MMenu {
            librarySortMenuItems(sort: $sort, newestFirst: $newestFirst)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.arrow.down").font(.system(size: 13, weight: .medium)).frame(width: 18, height: 18)
                if !compact { Text(sortTitle).mText(.footnoteMedium) }
            }
            .foregroundStyle(DS.token.textSecondary)
            .padding(.horizontal, 10).frame(height: 32)
            .background(DS.token.controlActive, in: RoundedRectangle(cornerRadius: 9))
            .mHitOutset()
        }
        .buttonStyle(.plain).fixedSize()
        .accessibilityLabel("Sort").accessibilityIdentifier("sortButton")
        .accessibilityValue(sortTitle)
    }

    /// Figma View switch: grid and list as two tool buttons on one `control/active` track.
    var viewSwitch: some View {
        HStack(spacing: 2) {
            ForEach([(false, "square.grid.2x2", "Grid"), (true, "list.bullet", "List")], id: \.0) { list, symbol, name in
                let selected = listMode == list
                Button { listMode = list } label: {
                    Image(systemName: symbol).font(.system(size: 15))
                        .foregroundStyle(selected ? DS.token.accentBlue : DS.token.textSecondary)
                        .frame(width: 44, height: 30)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 9).fill(DS.token.surfaceRaised)
                                    .overlay(RoundedRectangle(cornerRadius: 9).fill(DS.token.toolSelectedFill))
                                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(DS.token.toolSelectedRing, lineWidth: 1.5))
                            }
                        }
                        .mHitOutset()
                }
                .buttonStyle(MPressStyle())
                .accessibilityLabel("\(name) view").accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(list ? "listViewButton" : "gridViewButton")
            }
        }
        .padding(2)
        .background(DS.token.controlActive, in: RoundedRectangle(cornerRadius: 9))
    }

    // MARK: Recents and Favorites

    @ViewBuilder var collectionPage: some View {
        pageHeaderRow(stacked: compact && selecting, alignment: .bottom) { WSPageHeader(title: title) } trailing: {
            if selecting { selectionControls() } else if !notebooks.isEmpty {
                HStack(spacing: 6) { if compact && location != .recents { sortMenu }; selectToolButton() }
            }
        }
        if notebooks.isEmpty {
            if location == .recents {
                WSEmpty(symbol: "clock", title: "Nothing opened yet", message: "Documents you open show up here.")
            } else {
                WSEmpty(symbol: "star", title: "No favorites yet", message: "Add a document to Favorites from its menu to find it here.")
            }
        } else {
            documentList(notebooks)
        }
    }
}

// MARK: - Document card and row

/// A row in a folder, Favorites or search: the first page, title, star, "PDF · 3 pages", tags, when. It says the same as
/// the document's card (UX-053).
struct WSDocumentRow: View {
    let summary: NotebookSummary
    let session: AppSession
    var folder: String? = nil
    var body: some View {
        let tags = session.library.tags.filter { summary.tagIDs.contains($0.id) }
        HStack(spacing: 14) {
            MPageSheet(summary: summary, session: session).frame(width: 36, height: 48)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(summary.title).font(DS.workspace.rowTitle).foregroundStyle(DS.token.textPrimary).lineLimit(1)
                    if summary.isFavorite { MFavoriteStar() }
                }
                HStack(spacing: 6) {
                    MDocIcon(pdf: summary.hasPDF)
                    Text("\(summary.kindName) · \(summary.pagesText)").mText(.caption)
                    if let folder { MFolderName(name: folder) }
                    DocumentBadges(summary: summary, session: session).mText(.caption)
                }
                .foregroundStyle(DS.token.textSecondary)
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            MTagPills(tags: tags, limit: 3)
            Text(RecencyLabel.timeOrDay(summary.modifiedAt))
                .font(DS.workspace.date).foregroundStyle(DS.token.textSecondary).lineLimit(1).fixedSize()
        }
        .padding(.horizontal, 8).padding(.vertical, 8).frame(minHeight: 60)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

