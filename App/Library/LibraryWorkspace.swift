import MarginCloud
import MarginCore
import SwiftUI

/// The Mac and iPad layout (Figma V3.5 frames R1, R2, M1): a full-height sidebar and an edge-to-edge main area with the open
/// document or a library page. iPhone keeps `iosRoot`.
extension LibraryView {
    // MARK: Root

    var workspaceRoot: some View {
        // The width is read during layout, so a crowded window never draws the sidebar first and then drops it.
        GeometryReader { proxy in
            // Focus mode (phase 6) hides the sidebar too: only the page and the floating toolbar stay.
            let hidden = sidebarCollapsed(width: proxy.size.width) || (session.focusMode && session.editor != nil)
            HStack(spacing: 0) {
                // V3.5 (frames R1, R2, M1): a full-height sidebar and an edge-to-edge main area; no card, and tabs only
                // inside the editor with two or more documents.
                HStack(spacing: 0) {
                    if !hidden && WidthClass(width: proxy.size.width) != .compact {
                        v35Sidebar.frame(width: librarySidebarWidth).transition(DS.motion.slide(.leading))
                    }
                }
                .frame(maxHeight: .infinity, alignment: .topLeading)   // empty, it would shrink to its middle and take the leaving sidebar along
                // Here, not in `toggleSidebar`: opening a notebook, going Home and focus mode move the sidebar too.
                .animation(DS.motion.panel, value: hidden)
                .zIndex(1)   // on its way out it slides over the page, not under it
                v35Main(sidebarHidden: hidden)
                    // The library moves with it. An open page takes its new place at once: one that slid along would bend a
                    // stroke that starts meanwhile (THE-127).
                    .animation(session.editor == nil ? DS.motion.panel : nil, value: hidden)
                    .environment(\.mWindowButtons, hidden || WidthClass(width: proxy.size.width) == .compact ? windowButtons : 0)   // else the sidebar has the corner
            }
            .overlay {
                // A stack of its own: an overlay's alignment places its views as one group, which left the sidebar centered.
                ZStack(alignment: .leading) {
                    if !hidden && WidthClass(width: proxy.size.width) == .compact {
                        Color.black.opacity(0.15).ignoresSafeArea().onTapGesture { toggleSidebar() }
                            .transition(DS.motion.fade)
                        v35Sidebar.frame(width: librarySidebarWidth)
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
        .overlay { macOverlay.animation(DS.motion.standard, value: overlay) }
        // Only the Mac menu bar reads the table today; the iPad menu bar (phase 7) will publish it there too.
        .focusedSceneValue(\.marginCommands, commandHandlers)
        // ⌘1 grid, ⌘2 list on the Mac library (frame M8 view switch). Hidden buttons: the keys only.
        .background {
            Button("Grid view") { listMode = false }.keyboardShortcut("1", modifiers: .command).hidden()
            Button("List view") { listMode = true }.keyboardShortcut("2", modifiers: .command).hidden()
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
            if session.split != nil {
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
                            .zIndex(1).transition(DS.motion.bar(.top))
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
                            }
                            .padding(.leading, 12 + windowButtons).padding(.top, 6)
                        }
                        #endif
                    }
                    .background((MPlatformMetrics.current.isMac ? DS.token.surfacePaper : DS.token.surfaceWindow).ignoresSafeArea())
                    .mToast(statusToast) { offlineToastDismissed = true }
                    .onChange(of: session.shared.syncStatus() == .offline) { _, offline in if offline { offlineToastDismissed = false } }
                    .overlay(alignment: .bottom) { selectionActionBar }
                    .animation(DS.motion.standard, value: selecting)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(DS.motion.panel, value: session.editor == nil)
        // Split view comes and goes at once: the same document would be on screen twice during a fade, and the old view
        // tidies up shared state (visible pages, find) when it goes.
    }

    /// The sidebar toggle, Home and the open document's library commands, for the editor's toolbar and menus.
    func workspaceChrome(for id: UUID, sidebarHidden: Bool) -> WorkspaceChrome {
        let summary = session.library.summary(id)
        var location = summary.flatMap { session.library.primaryFolder(in: $0.folderIDs)?.name } ?? "Home"
        if let summary {
            let today = Calendar.current.isDateInToday(summary.modifiedAt)
            location += " · Edited " + summary.modifiedAt.formatted(date: today ? .omitted : .abbreviated, time: .shortened)
        }
        var chrome = WorkspaceChrome(sidebarHidden: sidebarHidden, toggleSidebar: toggleSidebar, home: { select(.home) }, openSyncMenu: { syncMenu = .toolbar },
                                     documentCommands: summary.map(documentCommands(for:)) ?? CommandHandlers(), location: location)
        let liveCount = session.openTabs.reduce(0) { $0 + (session.library.summary($1) != nil ? 1 : 0) }
        // In split view the paired tab row belongs to the split editor, not to each pane's toolbar.
        if liveCount >= 2 && session.split == nil {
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
                // Documents and folders move to their new places when one is added, deleted or sorted. Not when
                // another page is shown: that is a new view.
                .animation(DS.motion.standard, value: documentOrder)
                .animation(DS.motion.standard, value: showsList)
                .padding(homePageInsets ?? DS.workspace.pagePadding)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .id(location)   // every page is a new view and starts at its top (THE-117)
        .scrollDismissesKeyboard(.interactively)
        // Frame M8: on the Mac the folder list starts closer to its header (8 pt below the title bar, like the frame).
        .contentMargins(.top, isMacFolderList ? 8 : nil, for: .scrollContent)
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
            HStack(alignment: .bottom) {
                WSPageHeader(title: title)
                Spacer()
                if selecting { selectionControls() } else if matches?.notebooks.isEmpty == false { selectButton }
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
        showLibrary()
        search.start(folder: folderID, notebook: openID, documentFolder: documentFolder)
    }

    /// iPad: a notebook open in a crowded window tucks the sidebar away (it comes back with the library) unless the person
    /// showed it again (`sidebarPinned`). Elsewhere the sidebar follows the toggle.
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
        if session.editor != nil { sidebarPinned.toggle(); return }
        #endif
        sidebarHidden.toggle()
    }

    /// The one-tap "New Notebook" (⌥⌘N on the Mac, + > New Notebook, an empty page's button): a notebook
    /// straight away with the last-used settings, placed in the folder shown (Home = top level), unless Quick New
    /// Notebook is off in Settings. N6, the sheet with every choice, is `newDocumentAction`.
    func newNotebookAction() {
        #if os(iOS)
        // iPhone and compact width aren't restyled (owner decision 5): they keep the New Notebook form.
        if compact { sheet = .newNotebook; return }
        #else
        guard overlay == nil else { return } // see `present`
        #endif
        // Settings > General > Skip the options (on by default): straight away, or always the N6 options sheet.
        if NewNotebookPreference.isQuick { quickNewNotebook() } else { newDocumentAction() }
    }

    /// The V3.5 N6 "New document" sheet (+ > New Document…).
    func newDocumentAction() {
        #if os(macOS)
        present(.newDocument)
        #else
        sheet = .newDocument
        #endif
    }

    /// A double-click on "+", or + > Quick Note: a notebook straight away, whatever "Skip the options" says. Nobody was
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

    /// "Date modified", "Date created" or "Name": the sort as its menu shows it.
    private var sortTitle: String { LibrarySort(stored: sort).menuOrderItem.title }

    /// Sort order and grid or list.
    var viewOptions: some View {
        MMenu {
            librarySortMenuItems(sort: $sort, newestFirst: $newestFirst)
            Divider()
            MMenuChoice(title: "Grid", symbol: "square.grid.2x2", chosen: !listMode) { listMode = false }
            MMenuChoice(title: "List", symbol: "list.bullet", chosen: listMode) { listMode = true }
        } label: {
            HStack(spacing: 4) {
                Text(sortTitle)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .font(DS.workspace.date).foregroundStyle(DS.token.textSecondary)
            .frame(minHeight: MPlatformMetrics.current.hitTarget).contentShape(Rectangle())
        }
        .buttonStyle(.plain).fixedSize()
        .padding(.vertical, (16 - MPlatformMetrics.current.hitTarget) / 2)   // takes the room of its 16 pt line, as in the frame
        .accessibilityLabel("View options").accessibilityIdentifier("sortButton")
        .accessibilityValue(sortTitle)
    }

    /// Figma subfolder tile (`20:3166`): folder icon, name (Callout/Medium) and item count on `surface/raised`.
    /// Wider at accessibility sizes, so the names can be read.
    func folderCards(_ folders: [Folder]) -> some View {
        let large = typeMetrics.usesListLayout
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: large ? 260 : 180, maximum: large ? .infinity : 240), spacing: 16)], alignment: .leading, spacing: 12) {
            ForEach(folders) { folder in
                let count = session.library.notebookCount(inFolder: folder.id) + session.library.childFolders(of: folder.id).count
                Button { select(.folder(folder.id)) } label: {
                    HStack(spacing: 12) {
                        WSFolderIcon(folder: folder, width: 42)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(folder.name).mText(.calloutMedium).foregroundStyle(DS.token.textPrimary).lineLimit(large ? 2 : 1)
                            Text(count == 0 ? "Empty" : count == 1 ? "1 item" : "\(count) items").mText(.caption).foregroundStyle(DS.token.textSecondary)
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
                .accessibilityLabel("\(folder.name), folder, \(count == 1 ? "1 item" : "\(count) items")").accessibilityIdentifier("folderTile_\(folder.name)")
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
            ?? [GridItem(.adaptive(minimum: 180, maximum: 260), spacing: 16, alignment: .top)]
        return LazyVGrid(columns: grid, alignment: .leading, spacing: 20) {
            ForEach(docs) { notebook in
                let selected = selectedDocs.contains(notebook.id)
                documentItem(notebook, matched: matched) {
                    MDocCard(summary: notebook, session: session, selected: selecting ? selected : nil)
                }
                .buttonStyle(MPressStyle())
                .accessibilityHint(selecting ? (selected ? "Selected. Tap to deselect." : "Tap to select.") : "")
            }
        }
    }

    func documentList(_ docs: [NotebookSummary]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(docs.enumerated()), id: \.element.id) { index, notebook in
                documentItem(notebook) {
                    HStack(spacing: 10) {
                        if selecting { MSelectBadge(selected: selectedDocs.contains(notebook.id)) }
                        WSDocumentRow(summary: notebook)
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
            HStack(alignment: .center, spacing: 14) {
                WSFolderIcon(folder: folder, width: 51)
                VStack(alignment: .leading, spacing: 2) {
                    Text(folder.name).mText(.titleLarge).foregroundStyle(DS.token.textPrimary).lineLimit(1).accessibilityAddTraits(.isHeader)
                    Text(docs.isEmpty && folders.isEmpty ? "Empty" : Self.countText(folders: folders.count, documents: docs.count)).mText(.caption).foregroundStyle(DS.token.textSecondary)
                }
                .contextMenu { folderMenu(folder) }
                Spacer(minLength: 8)
                if selecting {
                    selectionControls()
                } else {
                    HStack(spacing: 6) {
                        sortMenu
                        viewSwitch
                        selectToolButton()
                        NewButton(press: pressNew).accessibilityIdentifier("folderNewButton")
                    }
                }
            }
            if !folders.isEmpty {
                MSectionTitle(title: "Folders", style: .headlineSmall).padding(.top, 26)
                folderCards(folders).padding(.top, 10)
            }
            if !docs.isEmpty {
                MSectionTitle(title: "Documents", style: .headlineSmall).padding(.top, 26)
                documentCollection(docs).padding(.top, 10)
            }
            if docs.isEmpty && folders.isEmpty {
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

    static func countText(folders: Int, documents: Int, separator: String = " · ") -> String {
        var parts: [String] = []
        if folders > 0 { parts.append(folders == 1 ? "1 folder" : "\(folders) folders") }
        if documents > 0 || folders == 0 { parts.append(documents == 1 ? "1 document" : "\(documents) documents") }
        return parts.joined(separator: separator)
    }

    /// "Home › University › Semester 1": every step opens that place. The parent is `folderBackButton`.
    func folderPath(_ folder: Folder) -> some View {
        let above = session.library.folderPath(to: folder.parentID)
        let steps: [(String, LibraryRoute)] = [("Home", LibraryRoute.home)] + above.map { ($0.name, LibraryRoute.folder($0.id)) }
        return HStack(spacing: 4) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                if index > 0 { Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(DS.token.textTertiary) }
                Button(step.0) { select(step.1) }
                    .buttonStyle(MPressStyle()).mText(.footnote).foregroundStyle(DS.token.textSecondary).lineLimit(1)
                    .accessibilityLabel(index == steps.count - 1 ? "Back to \(step.0)" : step.0)
                    .accessibilityIdentifier(index == steps.count - 1 ? "folderBackButton" : "folderPath_\(step.0)")
            }
        }
        .frame(minHeight: 16)
    }

    /// Figma Sort menu: sort icon and the order's name on `control/active`.
    var sortMenu: some View {
        MMenu {
            librarySortMenuItems(sort: $sort, newestFirst: $newestFirst)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.arrow.down").font(.system(size: 13, weight: .medium)).frame(width: 18, height: 18)
                Text(sortTitle).mText(.footnoteMedium)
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
                        .contentShape(Rectangle())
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
        HStack(alignment: .bottom) {
            WSPageHeader(title: title)
            Spacer()
            if selecting { selectionControls() } else if !notebooks.isEmpty { selectButton }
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

extension View {
    /// Notebooks dropped on a folder join it (and keep their other folders). One that can't move doesn't stop the rest.
    func folderDrop(_ folder: Folder, session: AppSession, isTargeted: @escaping (Bool) -> Void = { _ in }) -> some View {
        dropDestination(for: NotebookDrag.self) { items, _ in
            for id in items.map(\.id) {
                session.perform {
                    let existing = session.library.summary(id)?.folderIDs ?? []
                    try session.library.moveNotebook(id, toFolders: existing.union([folder.id]))
                }
            }
            return !items.isEmpty
        } isTargeted: { isTargeted($0) }
    }
}

// MARK: - Document card and row

/// A row in a folder, Favorites or search: type icon, title, "PDF · 3 pages", when, ›.
struct WSDocumentRow: View {
    let summary: NotebookSummary
    var body: some View {
        HStack(spacing: 14) {
            MDocIcon(pdf: summary.hasPDF, size: 22).foregroundStyle(DS.token.textSecondary).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(summary.title).font(DS.workspace.rowTitle).foregroundStyle(DS.token.textPrimary).lineLimit(1)
                    if summary.isFavorite { WSAsset("Star", size: 11).foregroundStyle(DS.workspace.star) }
                }
                Text("\(summary.kindName) · \(summary.pagesText)").mText(.caption).foregroundStyle(DS.token.textSecondary)
            }
            Spacer(minLength: 8)
            Text(RecencyLabel.dated(summary.modifiedAt))
                .font(DS.workspace.date).foregroundStyle(DS.token.textSecondary).lineLimit(1)
            Text("›").font(DS.workspace.ui(18, .regular, .body)).foregroundStyle(DS.token.textSecondary).accessibilityHidden(true)
        }
        .padding(.horizontal, 8).padding(.vertical, 12).frame(minHeight: 60)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

