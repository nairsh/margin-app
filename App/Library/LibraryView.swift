import MarginCore
import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    let session: AppSession
    /// What the main area shows when no notebook is open. Kept in the session so the sidebar can change it while a
    /// notebook is open. nil is Home.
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
    @State var quickOpenKey = HeldKeyToggle()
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
    var title: String { page.title(in: session.library) }
    var notebooks: [NotebookSummary] {
        lists.notebooks(page.scope, in: session.library, sort: LibrarySort(stored: sort), newestFirst: newestFirst)
    }
    var folders: [Folder] {
        guard !page.isCollection else { return [] }
        return lists.folders(in: folderID, of: session.library, sort: LibrarySort(stored: sort), newestFirst: newestFirst)
    }

    var body: some View {
        presentations(workspaceRoot)
    }

    /// What the library presents over itself.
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
