import MarginCore
import SwiftUI

// The library's command table (see App/Commands/CommandRouting.swift). The library owns the document sheets (rename,
// tags, folders, export, flashcards), so it also runs document commands for the open document; the editor adds the
// ones only it can run (find, page template, zoom).

extension LibraryView {
    /// Everything the library can do right now: creation, navigation, tabs, and document commands for the open
    /// document. Published to the menu bar, later to the title menu and ⌘K.
    var commandHandlers: CommandHandlers {
        var h = CommandHandlers()
        h.add(.newNotebook) { newNotebookAction() }
        h.add(.quickNote) { quickNoteAction() }
        h.add(.newDocument) { newDocumentAction() }
        h.add(.newFolder) { newFolderAction(parent: folderID) }
        h.add(.newSmartFolder) { sheet = .smartFolder(nil) }
        h.add(.importPDF) { importPDF = true }
        if DocumentScanner.isAvailable { h.add(.scanDocument) { scanning = true } }
        h.add(.importMargin) { importMargin = true }
        h.add(.home) { select(.home) }
        h.add(.favorites) { select(.favorites) }
        h.add(.recentlyDeleted) { select(.trash) }
        h.add(.search) { startSearch() }
        h.add(.quickOpen) { toggleQuickOpen() }
        h.add(.editTags) { session.openTagEditorFromSidebar() }
        h.add(.toggleSidebar) { toggleSidebar() }
        if session.editor == nil { h.add(.find) { startSearch() } }

        let tabs = session.openTabs
        let openID = session.activeID
        h.add(.closeTab, enabled: openID != nil) { if let openID { session.closeTab(openID) } }
        h.add(.nextTab, enabled: tabs.count > 1) { cycleTab(1) }
        h.add(.previousTab, enabled: tabs.count > 1) { cycleTab(-1) }

        if let openID, let open = session.library.summary(openID) {
            h = h.merging(documentCommands(for: open))
        }
        // Split view commands act on the active pane's window (frames N12/M5 split menu).
        if session.split != nil {
            h.add(.swapSplitSides) { session.swapSplitSides() }
            h.add(.splitEvenly) { session.split?.divideEvenly() }
            h.add(.closeLeftSplitSide) { if let split = session.split { session.closeTab(split.leftID) } }
            h.add(.closeRightSplitSide) { if let split = session.split { session.closeTab(split.rightID) } }
            h.add(.unsplit) { session.unsplit() }
        }
        return h
    }

    /// Commands for one document: its card's context menu, and the title menu when it is the open document.
    func documentCommands(for notebook: NotebookSummary) -> CommandHandlers {
        var h = CommandHandlers()
        let id = notebook.id
        if session.library.trashedNotebooks.contains(where: { $0.id == id }) {
            h.add(.restore) { session.perform { try session.library.restoreNotebook(id) } }
            return h
        }
        h.add(.rename) { name = notebook.title; prompt = .notebook(id) }
        h.add(.move) { sheet = .folders(.move([id])) }
        h.add(.alsoShowIn) { sheet = .folders(.alsoShow(id)) }
        h.add(.duplicate) { session.perform { _ = try session.library.duplicateNotebook(id) } }
        h.add(.favorite, active: notebook.isFavorite) {
            session.perform { try session.library.setFavorite(id, !notebook.isFavorite) }
        }
        h.add(.tags) {
            // Regular-width iPad and the Mac use the V3.5 tag editor (T1); compact width keeps the old picker.
            #if os(macOS)
            session.openTagEditor(for: notebook)
            #else
            if compact { sheet = .tags(notebook) } else { session.openTagEditor(for: notebook) }
            #endif
        }
        h.add(.export) { sheet = .export(notebook) }
        h.add(.saveCopy) { sheet = .saveCopy(id) }
        h.add(.pageTemplate) { sheet = .template(id) }
        h.add(.flashcards) { sheet = .flashcards(notebook) }
        if session.library.showsAI { h.add(.askAI) { askAI(about: notebook) } }
        h.add(.print) { sheet = .print(id) }
        h.add(.documentInfo) { sheet = .info(id) }
        h.add(.openInSplit, enabled: session.split?.contains(id) != true) { session.openInSplit(id) }
        h.add(.showInFolder) { select(session.library.primaryFolder(in: notebook.folderIDs).map { LibraryRoute.folder($0.id) } ?? .home) }
        h.add(.moveToRecentlyDeleted) { session.moveToRecentlyDeleted([id]) }
        // The groups of the card's menu.
        let commands = h
        h.addSubmenu(.shareGroup) { CommandMenuContent(layout: CommandMenus.share, handlers: commands) }
        h.addSubmenu(.moreGroup) { CommandMenuContent(layout: CommandMenus.documentCardMore, handlers: commands) }
        return h
    }

    /// A folder's context menu, on its card, tile and sidebar row, and its "…" menu.
    func folderMenu(_ folder: Folder) -> some View {
        CommandMenuContent(layout: CommandMenus.folder, handlers: folderCommands(for: folder))
    }

    func folderCommands(for folder: Folder) -> CommandHandlers {
        var h = CommandHandlers()
        h.add(.renameFolder) { name = folder.name; prompt = .folder(folder.id) }
        #if os(macOS)
        h.add(.folderColor) { overlay = .customize(folder.id, icons: false) }
        h.add(.folderIcon) { overlay = .customize(folder.id, icons: true) }
        #else
        h.addSubmenu(.folderColor) {
            ForEach(FolderStyle.colors.indices, id: \.self) { index in
                Button(FolderStyle.colors[index].name) {
                    session.perform { try session.library.setFolderAppearance(folder.id, color: FolderStyle.colors[index].color, symbol: folder.symbol) }
                }
            }
        }
        h.addSubmenu(.folderIcon) {
            ForEach(FolderStyle.symbols, id: \.self) { symbol in
                Button(FolderStyle.name(for: symbol), systemImage: symbol) {
                    session.perform { try session.library.setFolderAppearance(folder.id, color: folder.color, symbol: symbol) }
                }
            }
        }
        #endif
        h.add(.newSubfolder) { newFolderAction(parent: folder.id) }
        h.add(.deleteFolder) { deletion = .folder(folder) }
        return h
    }

    /// A tag's context menu, on its sidebar row.
    @ViewBuilder func tagMenu(_ tag: Tag) -> some View {
        Button("Rename", systemImage: "pencil") { name = tag.name; prompt = .tag(tag.id) }.contextMenuIcon()
        Button("Delete Tag…", systemImage: "trash", role: .destructive) { deletion = .tag(tag) }.contextMenuIcon(destructive: true)
    }

    /// A smart folder's context menu, on its sidebar row.
    @ViewBuilder func smartFolderMenu(_ folder: SmartFolder) -> some View {
        Button("Edit Smart Folder…", systemImage: "pencil") { sheet = .smartFolder(folder) }.contextMenuIcon()
        Button("Delete Smart Folder…", systemImage: "trash", role: .destructive) { deletion = .smartFolder(folder) }.contextMenuIcon(destructive: true)
    }

    private func askAI(about notebook: NotebookSummary) {
        guard let editor = session.open(notebook.id) else { return }
        editor.askAI = .notebook(notebookID: notebook.id, pageIDs: editor.document.notebook.pages.map(\.id))
    }

    private func cycleTab(_ step: Int) {
        // A tab whose notebook is on screen in another window would bring that window forward, every time.
        let tabs = session.openTabs.filter { !session.isInAnotherWindow($0) }
        guard tabs.count > 1 || session.editor == nil && !tabs.isEmpty else { return }
        let index = session.editor.flatMap { tabs.firstIndex(of: $0.document.notebook.id) } ?? -step
        session.open(tabs[(index + step + tabs.count) % tabs.count])
    }
}
