import MarginCore
import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    let session: AppSession
    /// What the main area shows when no notebook is open. Kept in the session so the sidebar can change it while a
    /// notebook is open. nil: nothing picked in the iPhone's list; the page is Home.
    var location: LibraryRoute? {
        get { session.location }
        nonmutating set { session.location = newValue }
    }
    /// `location`, or Home while nothing is picked.
    var page: LibraryRoute { location ?? .home }
    @State var search = LibrarySearch()
    @AppStorage(Prefs.newestFirst) var newestFirst
    @State var sidebarHidden = false
    #if os(iOS)
    @AppStorage(Prefs.sidebarItemCounts) var showSidebarCounts
    #endif
    /// iPad: the sidebar shown again over an open notebook in a crowded window (see `sidebarCollapsed`).
    @State var sidebarPinned = false
    /// iPad: typing on the page hides the sidebar for now, and the person showed it again meanwhile.
    @State var typingHidesSidebar = false
    @State var sidebarOverTyping = false
    /// iPad sidebar folder tree: folders shown open.
    @State var expandedFolders: Set<UUID> = []
    /// iPad library: the offline toast (S2a) was closed; it comes back the next time the device goes offline.
    @State var offlineToastDismissed = false
    @Environment(\.mWidthClass) var workspaceSize
    @Environment(\.mWindowButtons) var windowButtons
    @State var compactSidebarShown = false
    /// V3.5 Home (R2, R2b): which sections show and in what order (see `HomeLayout`).
    @AppStorage(Prefs.homeSections) var homeSections
    @State var customizingHome = false
    @AppStorage(Prefs.sidebarLayout) var sidebarLayout
    @AppStorage(Prefs.sidebarOpen) var sidebarOpen
    @State var customizingSidebar = false
    @State var homeWidth: CGFloat = 900
    /// iPad: the page's own header has scrolled away (`headerPinned`).
    @State var pageScrolled = false
    /// The width of that header.
    @State var pageWidth: CGFloat = 900
    @State var gettingStartedClosed = Prefs.gettingStartedClosed.value
    /// The ⌘K Quick Open palette (M9) is showing.
    @State var quickOpenShown = false
    /// R4 recent searches, as `RecentSearches` JSON.
    @AppStorage(Prefs.recentSearches) var recentSearchesData
    /// Library type filter: "all", "pdf" or "notes".
    @State var filter = "all"
    #if os(macOS)
    @State var overlay: LibraryOverlay?
    #endif
    @AppStorage(Prefs.listMode) var listMode
    @AppStorage(Prefs.librarySort) var sort
    /// Keeps the sorted lists between reads (`notebooks`, `folders`, `homeNotebooks`).
    @State var lists = LibraryLists()
    @State var prompt: NamePrompt?
    @State var name = ""
    /// T3a: selection mode on the workspace's library pages, and the documents picked.
    @State var selecting = false
    @State var selectedDocs: Set<UUID> = []
    /// The one sheet that is showing.
    @State var sheet: LibrarySheet?
    @State var deletion: LibraryDeletion?
    /// What the open tag or smart folder found (`savedQuery`); nil while it is looked up.
    @State var matches: LibraryMatches?
    @State var importPDF = false
    @State var importMargin = false
    @State var scanning = false
    #if DEBUG && os(iOS)
    @State private var openedLaunchSettings = false
    #endif
    /// The options of "+" (`NewButton`); nil when closed.
    @State var newMenu: NewMenu?
    /// What was chosen there; it runs once the menu has gone.
    @State var afterNewMenu: (() -> Void)?
    /// When a double-click on "+" last made a quick note.
    @State var quickNoteMade: ContinuousClock.Instant?
    /// The open sync menu, by where it hangs from; nil when closed.
    @State var syncMenu: SyncMenuOverlay.Anchor?
    /// B7: the menu asked for the Restore sheet; it is presented once the menu has gone.
    @State var restoresAfterSyncMenu = false
    @Environment(\.dynamicTypeSize) var typeSize
    @Environment(\.mTypeMetrics) var typeMetrics
    @Environment(\.mPhoneLayout) var compact
    /// At accessibility text sizes a grid column is too narrow for a title, so tiles become list rows.
    var showsList: Bool { listMode || typeSize.isAccessibilitySize }
    private var searchRun: LibrarySearchRun {
        search.run(state: session.shared.searchState, editorOpen: session.editor != nil)
    }

    var folderID: UUID? { location?.folderID }
    /// nil on any other page, and once the folder was deleted.
    var shownFolder: Folder? { folderID.flatMap { session.library.folder(for: $0) } }
    /// Home, also in place of a folder, tag or smart folder that was deleted.
    var showsHome: Bool { savedQuery == nil && shownFolder == nil && !page.isCollection }
    var selectedTag: Tag? { session.library.tags.first { location == .tag($0.id) } }
    var selectedSmart: SmartFolder? { session.library.smartFolders.first { location == .smart($0.id) } }
    var savedQuery: LibraryQuery? {
        if let selectedTag { return LibraryQuery(rules: [.tagsAny([selectedTag.id])]) }
        return selectedSmart?.query
    }
    /// The page's name; the iPhone calls Home "Documents".
    var title: String { page.title(in: session.library, home: compact ? "Documents" : "Home") }
    var notebooks: [NotebookSummary] {
        lists.notebooks(page.scope, in: session.library, sort: LibrarySort(stored: sort), newestFirst: newestFirst)
    }
    var folders: [Folder] {
        guard !page.isCollection else { return [] }
        return lists.folders(in: folderID, of: session.library, sort: LibrarySort(stored: sort), newestFirst: newestFirst)
    }

    var body: some View {
        #if os(macOS)
        presentations(workspaceRoot)
        #else
        if compact { presentations(iosRoot) } else { presentations(workspaceRoot) }
        #endif
    }

    #if os(iOS)
    /// iPhone and narrow windows (see `MarginScene`): `compact` is always true here.
    var iosRoot: some View {
        NavigationSplitView {
            List(selection: Binding(get: { location }, set: { location = $0 })) {
                NavigationLink(value: LibraryRoute.home) { Label("Documents", systemImage: "doc.on.doc") }
                NavigationLink(value: LibraryRoute.favorites) { Label("Favorites", systemImage: "star") }
                NavigationLink(value: LibraryRoute.trash) { Label("Recently Deleted", systemImage: "trash") }
                Section("Folders") {
                    ForEach(session.library.folders) { folder in
                        NavigationLink(value: LibraryRoute.folder(folder.id)) { Label(folder.name, systemImage: folder.symbol ?? "folder") }
                    }
                }
                Section("Tags") {
                    ForEach(session.library.tags) { tag in
                        NavigationLink(value: LibraryRoute.tag(tag.id)) {
                            Label { Text(tag.name) } icon: { Image(systemName: "tag.fill").foregroundStyle((tag.color ?? .inkBlue).swiftUIColor) }
                        }.accessibilityIdentifier("sidebarTag_\(tag.name)")
                            .contextMenu { tagMenu(tag) }
                    }
                }
                Section("Smart Folders") {
                    ForEach(session.library.smartFolders) { folder in
                        NavigationLink(value: LibraryRoute.smart(folder.id)) { Label(folder.name, systemImage: "folder.badge.gearshape") }
                            .accessibilityIdentifier("sidebarSmart_\(folder.name)")
                            .contextMenu { smartFolderMenu(folder) }
                    }
                    Button("New Smart Folder", systemImage: "plus") { sheet = .smartFolder(nil) }.accessibilityIdentifier("newSmartFolderButton")
                }
            }.navigationTitle("Margin")
                // Large text: room for "Documents" and "Recently Deleted" without breaking words.
                .navigationSplitViewColumnWidth(min: 190, ideal: typeSize.isAccessibilitySize ? 340 : 230)
        } detail: {
            ScrollView {
                indexingStatus.padding(.horizontal, 16)
                if !search.trimmedQuery.isEmpty {
                    LazyVStack(alignment: .leading) {
                        let documents = SearchGrouping.byDocument(search.hits, page: search.pageNumber(ofPage:))
                        let hits = (documents.exact + documents.similar).flatMap(\.hits)
                        ForEach(Array(hits.enumerated()), id: \.offset) { _, hit in
                            Button { session.openFromLibrary(hit) } label: {
                                SearchResultRow(hit: hit, summary: session.library.summary(hit.notebookID), pageNumber: search.pageNumber(of: hit))
                            }.buttonStyle(.plain).accessibilityIdentifier("librarySearchResult")
                                .contextMenu { searchHitMenu(hit) }
                            Divider()
                        }
                        if search.hits.isEmpty && search.answered { Text(noResultsTitle).foregroundStyle(.secondary).padding() }
                    }.padding(24)
                } else if let savedQuery {
                    LibraryMatchesView(session: session, query: savedQuery, matches: $matches) { docs in
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 220), spacing: 16)], alignment: .leading, spacing: 24) {
                            ForEach(docs) { compactTile($0, matched: true) }
                        }
                    }
                    .id(location).padding(16)
                } else {
                    if let folder = shownFolder {
                        Button {
                            location = folder.parentID.map(LibraryRoute.folder) ?? .home
                        } label: {
                            Label(folder.parentID.flatMap { session.library.folder(for: $0) }?.name ?? "Documents", systemImage: "chevron.left")
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 30).padding(.top, 16)
                            .accessibilityIdentifier("folderBackButton")
                    }
                    RepairBanner(session: session)
                    if location == .trash {
                        Text("Items are deleted permanently after \(TrashRetention.days) days.").mText(.footnote).foregroundStyle(DS.token.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.top, 8)
                    }
                    LazyVGrid(columns: showsList ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 140, maximum: 220), spacing: 16)], alignment: .leading, spacing: 20) {
                        ForEach(folders) { folder in
                            Button { location = .folder(folder.id) } label: {
                                FolderTile(folder: folder, session: session, listMode: showsList)
                            }.buttonStyle(.plain).accessibilityLabel("\(folder.name), folder").accessibilityIdentifier("folderTile_\(folder.name)")
                                .accessibilityValue(FolderStyle.name(for: folder.symbol ?? "book.closed"))
                                .contextMenu { folderMenu(folder) }
                        }
                        ForEach(notebooks) { compactTile($0) }
                    }.padding(16)
                    if notebooks.isEmpty && folders.isEmpty {
                        switch location {
                        case .trash: WSEmpty(symbol: "trash", title: "Nothing deleted", message: "Documents you delete show up here.")
                        case .favorites: WSEmpty(symbol: "star", title: "No favorites yet", message: "Add a document to Favorites from its menu to find it here.")
                        default: LibraryEmpty(library: session.library, title: "Room for your next idea", message: "Create a notebook to start writing.")
                        }
                    }
                }
            }
            .background(.primary.opacity(0.025))
            // Above the scrolling content, so it stays in view until it is answered.
            .safeAreaInset(edge: .top, spacing: 0) { recoveryBanner }
            .navigationTitle(title)
            .onAppear { session.shared.refreshDue() }   // cards fall due as time passes
            .onChange(of: notebooks.map(\.id)) { session.shared.refreshDue() }   // duplicated or imported decks
            .searchable(text: $search.query, prompt: "Search all notes")
            .dropDestination(for: URL.self) { urls, _ in importDropped(urls) }
            .toolbar {
                // One item per control, so each gets a full toolbar tap area and the bar can make room on iPhone.
                ToolbarItemGroup(placement: .primaryAction) {
                    if session.shared.syncStatus().needsAttention { SyncIndicator(shared: session.shared) }
                    MMenu {
                        CommandButton(id: .newNotebook, handlers: commandHandlers)
                        CommandButton(id: .newDocument, handlers: commandHandlers)
                        Button("Folder", systemImage: "folder.badge.plus") { sheet = .newFolder(parent: folderID) }.accessibilityIdentifier("newFolderMenuItem")
                        Button("Import PDF", systemImage: "square.and.arrow.down") { importPDF = true }.accessibilityIdentifier("importPDFButton")
                        CommandButton(id: .scanDocument, handlers: commandHandlers)
                        Button("Import Margin File", systemImage: "square.and.arrow.down.on.square") { importMargin = true }.accessibilityIdentifier("importMarginButton")
                        Button("Smart Folder", systemImage: "folder.badge.gearshape") { sheet = .smartFolder(nil) }
                        #if DEBUG
                        fixtureImportButtons
                        #endif
                    } label: {
                        // The symbol alone: the bar has no room for the word, and cut it off.
                        Image(systemName: "plus").fontWeight(.semibold).frame(width: 36, height: 32)
                            .foregroundStyle(DS.token.textOnAccent).background(DS.token.accentFill, in: RoundedRectangle(cornerRadius: 9))
                    }.buttonStyle(.plain).accessibilityLabel("New").accessibilityIdentifier("newButton")
                    // Sort, layout and Settings share one menu so the title keeps its room.
                    MMenu {
                        MSubmenu("Sort by", systemImage: "arrow.up.arrow.down") {
                            librarySortMenuItems(sort: $sort, newestFirst: $newestFirst, style: .buttons)
                        }
                        Button(listMode ? "Grid view" : "List view", systemImage: listMode ? "square.grid.2x2" : "list.bullet") { listMode.toggle() }
                            .accessibilityIdentifier("libraryLayoutButton")
                        Button("Settings", systemImage: "gearshape") { sheet = .settings }.accessibilityIdentifier("settingsButton")
                    } label: { Image(systemName: "ellipsis.circle") }
                        .accessibilityLabel("More options").accessibilityIdentifier("libraryMoreButton")
                }
            }
            .overlay(alignment: .bottom) { importStatus }
        }
    }

    private func compactTile(_ notebook: NotebookSummary, matched: Bool = false) -> some View {
        documentItem(notebook, matched: matched) {
            NotebookTile(summary: notebook, session: session, listMode: showsList && !matched)
        }
        .buttonStyle(.plain)
        .accessibilityHint(notebook.deletedAt != nil ? "Use actions to restore it" : "")
    }
    #endif

    /// Presentations shared by the iOS split view and the Mac layout.
    func presentations<Content: View>(_ root: Content) -> some View {
        root
        .fileImporter(isPresented: $importPDF, allowedContentTypes: [.pdf, .image], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): importFiles(urls)
            case .failure(let error): session.errorMessage = error.localizedDescription
            }
        }
        .documentScanner(isPresented: $scanning, failed: { session.errorMessage = $0 }) { session.imports.open($0, into: folderID) }
        .fileImporter(isPresented: $importMargin, allowedContentTypes: [.marginExport, .folder], allowsMultipleSelection: true) { result in
            do {
                importFiles(try result.get())
            } catch { session.errorMessage = TransferMessage.importError(error) }
        }
        .sheet(isPresented: Bindable(session.imports).showsReport) {
            if let batch = session.imports.batch {
                ImportReportSheet(batch: batch, cancel: { session.imports.cancel() },
                                  close: { session.imports.dismissReport() }, showInLibrary: {
                    session.imports.dismissReport()
                    select(batch.folderID.map(LibraryRoute.folder) ?? .home)
                }, retry: session.imports.canRetry ? { session.imports.retry() } : nil,
                   unlock: { file, password in Task { await session.imports.unlock(file, password: password) } })
                .frame(idealWidth: 560)
                .presentationSizing(.form.fitted(horizontal: true, vertical: true))
                .interactiveDismissDisabled(!batch.finished || batch.unlocking != nil)
                .windowSheet()
            }
        }
        .sheet(item: $sheet, onDismiss: { session.openCreatedNotebook() }) { sheetContent($0) }
        #if os(iOS)
        #if DEBUG
        .task {
            if !openedLaunchSettings, TestHooks.current.openSettings {
                openedLaunchSettings = true
                sheet = .settings
            }
        }
        #endif
        #endif
        .task(id: searchRun) {
            // Behind an open notebook the results stay as they are until the person comes back.
            guard searchRun != .paused else { return }
            await search.update(in: session.shared)
        }
        .selectsAlertText(while: prompt != nil)
        .onChange(of: deletion != nil || prompt != nil || selecting) { _, asks in if asks { session.dropPassingNotices() } }
        .alert(prompt?.title ?? "", isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } })) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) { prompt = nil }
            Button("Save") { saveName() }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        // An alert: beside a sidebar row a dialog is a popover, which leaves out Cancel (UX-034).
        .alert(deletion?.question ?? "", isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }),
               presenting: deletion) { deletion in
            Button(deletion.confirm.title, role: .destructive) { delete(deletion) }.accessibilityIdentifier(deletion.confirm.identifier)
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.consequence(in: session.library)) }
    }

    /// Sync kept this device's work in a copy of a notebook another device deleted forever (docs/sync.md).
    @ViewBuilder var recoveryBanner: some View {
        let notices: [RecoveryNotice] = session.shared.visibleRecoveryNotices
        if !notices.isEmpty {
            RecoveryBanner(notices: notices, open: { (notice: RecoveryNotice) in openRecovered(notice) },
                           dismiss: { session.shared.dismissRecoveryNotices() })
                .padding(.horizontal, compact ? 16 : 30)
                .padding(.top, 8)
                .transition(DS.motion.slide(.top))
        }
    }

    func openRecovered(_ notice: RecoveryNotice) {
        session.shared.dismissRecovery(notice.id)
        session.open(notice.copyID)
    }

    @ViewBuilder func notebookActions(_ notebook: NotebookSummary) -> some View {
        if notebook.deletedAt != nil {
            Button("Restore") { session.restore([notebook.id]) }
        } else {
            Button(notebook.isFavorite ? "Remove Favorite" : "Favorite") { session.perform { try session.library.setFavorite(notebook.id, !notebook.isFavorite) } }
            Button("Move…") { sheet = .folders(.move([notebook.id])) }
            Button("Also Show In…") { sheet = .folders(.alsoShow(notebook.id)) }
            Button("Move to Recently Deleted") { session.moveToRecentlyDeleted([notebook.id]) }
        }
    }

    /// A bookmark hit can drop its bookmark without opening the notebook (`LibraryStore.setBookmark`, not undoable,
    /// like untagging from the tag view). Other hits have no menu.
    @ViewBuilder func searchHitMenu(_ hit: SearchHit) -> some View {
        if hit.source == .bookmark, let pageID = hit.pageID {
            Button("Remove Bookmark", systemImage: "bookmark.slash") {
                let notebookID: UUID = hit.notebookID
                do {
                    try session.library.setBookmark(notebookID: notebookID, pageID: pageID, nil)
                    // The index catches up after its usual delay; drop the row now.
                    search.dropBookmarkHit(notebookID: notebookID, pageID: pageID)
                } catch { session.errorMessage = error.localizedDescription }
            }.contextMenuIcon()
        }
    }

    /// A document card's context menu (iPhone, iPad and Mac): CommandMenus.documentCard, or Restore for one in
    /// Recently Deleted.
    @ViewBuilder func notebookMenu(_ notebook: NotebookSummary) -> some View {
        CommandMenuContent(layout: notebook.deletedAt != nil ? CommandMenus.deletedDocumentCard : CommandMenus.documentCard,
                           handlers: documentCommands(for: notebook))
    }

    func saveName() {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        session.perform {
            switch prompt {
            case .folder(let id): try session.library.renameFolder(id, to: value)
            case .notebook(let id): try session.library.renameNotebook(id, to: value)
            case .tag(let id): try session.library.renameTag(id, to: value)
            case nil: break
            }
        }
        prompt = nil
    }
    func importFiles(_ urls: [URL]) { session.imports.start(urls, into: folderID) }
    /// PDFs, images and Margin exports dropped on the library.
    func importDropped(_ urls: [URL]) -> Bool {
        let files = urls.filter { url in
            guard url.isFileURL else { return false }   // a link dragged from Safari
            // A package, which `UTType(filenameExtension:)` doesn't look for.
            if url.pathExtension.lowercased() == UTType.marginExport.preferredFilenameExtension { return true }
            guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
            return type.conforms(to: .pdf) || type.conforms(to: .image)
        }
        importFiles(files)
        return !files.isEmpty
    }

    @ViewBuilder var importStatus: some View {
        if let batch = session.imports.batch, !session.imports.showsReport {
            Button { session.imports.showsReport = true } label: {
                HStack(spacing: 8) {
                    // S3a: a hidden import shows how far it is as a small ring.
                    if !batch.finished {
                        Circle().stroke(DS.token.borderSeparator, lineWidth: 2.5)
                            .overlay(Circle().trim(from: 0, to: batch.progressFraction).stroke(DS.token.accentBlue, lineWidth: 2.5).rotationEffect(.degrees(-90)))
                            .frame(width: 16, height: 16).accessibilityHidden(true)
                    }
                    Text(batch.finished ? "Show import report" : "Show import progress")
                }
            }
                .buttonStyle(.mSecondary)
                .padding()
        }
    }

    enum NamePrompt {
        case folder(UUID), notebook(UUID), tag(UUID)
        var title: String {
            switch self {
            case .folder: "Rename Folder"
            case .notebook: "Rename Notebook"
            case .tag: "Rename Tag"
            }
        }
    }
}
