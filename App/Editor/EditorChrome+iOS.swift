import MarginCore
import SwiftUI

#if os(iOS)
/// The iPad and iPhone editor chrome: the iPhone layout's navigation bar, the workspace tools row and the document menu.
extension EditorView {
    /// The iPhone layout's bar. What doesn't fit (search, redo, pages, bookmark, export) is in its More menu.
    @ToolbarContentBuilder var editorToolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button { Task { await session.returnToLibrary(from: editor) } } label: { Label("Documents", systemImage: "chevron.left") }.accessibilityIdentifier("backToLibraryButton")
        }
        ToolbarItem(placement: .principal) {
            Button(document.notebook.title) { startRenaming() }.font(.headline).foregroundStyle(.primary)
                .accessibilityHint("Rename notebook").accessibilityIdentifier("editorTitle")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            // Only when something is wrong (account changed, storage full). The banner says "offline".
            if session.shared.syncStatus(notebook: document.notebook.id).isError {
                SyncIndicator(shared: session.shared, notebookID: document.notebook.id)
            }
            Button { editor.undo() } label: { Image(systemName: "arrow.uturn.backward") }.disabled(!document.canUndo).paneShortcut("z", modifiers: .command).accessibilityLabel("Undo").accessibilityIdentifier("undoButton")
            if session.library.showsAI {
                Button { askAboutPage() } label: { Image(systemName: "sparkles") }
                    .accessibilityLabel("Ask AI").accessibilityIdentifier("askAIButton")
            }
            Button { if let id = currentPageID { editor.panel = .history(id) } } label: { Image(systemName: "clock.arrow.circlepath") }
                .accessibilityLabel("Version History").accessibilityIdentifier("versionHistoryButton")
            MMenu {
                moreMenuItems()
                moreNotebookItems
            } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("More options").accessibilityIdentifier("editorMoreButton")
                // The menu's own rows exist only while it is open.
                .background {
                    Group {
                        Button("Find in Document") { editor.openFind() }.paneShortcut("f", modifiers: .command)
                        Button("Redo") { editor.redo() }.disabled(!document.canRedo).paneShortcut("z", modifiers: [.command, .shift])
                    }.hidden().accessibilityHidden(true)
                }
        }
    }

    /// The iPad workspace's tools row: the Mac's row, with the iPad's own add, share and more actions.
    var iPadTopBar: some View {
        VStack(spacing: 0) {
            if splitToolbar == nil { iPadToolbar }
            statusBanners
        }
        .task { await watchDeviceStorage() }
    }

    var iPadToolbar: some View {
        let pages = pagesShown
        let commands = (chrome?.documentCommands ?? CommandHandlers()).merging(editorCommands)
        // A split pane is narrow, but its toolbar has the whole window.
        let narrow = compact && splitToolbar == nil
        return iPadEditorTopBar(editor: editor, session: session, showPages: pages,
                            insertImage: { imageTarget = currentPageID; imageMenu = true },
                            commands: commands,
                            share: {
                                MToolButton(symbol: "square.and.arrow.up", label: "Share or Export") { editor.open(.export) }
                                    .accessibilityIdentifier("exportToolbarButton")
                            },
                            more: {
                                // N10: the "…" document menu (popover with header, view segments and the command groups).
                                // Compact widths get the commands as one list (owner decision 5).
                                if narrow || workspaceSize == .compact {
                                    MMenu {
                                        if workspaceSize == .compact {
                                            Button("Redo", systemImage: "arrow.uturn.forward") { editor.redo() }
                                                .disabled(!document.canRedo).accessibilityIdentifier("redoButton")
                                            Button("Pages", systemImage: "square.grid.2x2") { pages.wrappedValue.toggle() }
                                                .accessibilityIdentifier("pageSidebarButton")
                                            Button("Share or Export", systemImage: "square.and.arrow.up") {
                                                editor.open(.export)
                                            }.accessibilityIdentifier("exportToolbarButton")
                                            Button("Customize Toolbar…", systemImage: "slider.horizontal.3") { customizeToolbar = true }
                                                .accessibilityIdentifier("customizeToolbarMenuItem")
                                            Divider()
                                        }
                                        let status = session.shared.syncStatus(notebook: document.notebook.id)
                                        MMenuHeader(title: document.notebook.title, details: [chrome?.location ?? "", status.needsAttention ? status.message : ""])
                                        CommandMenuContent(layout: Array(CommandMenus.documentMore.dropLast()), handlers: commands)
                                        Divider()
                                        moreMenuItems()
                                        moreNotebookItems
                                        Divider()
                                        CommandMenuContent(layout: [CommandMenus.documentMore.last ?? []], handlers: commands)
                                    } label: {
                                        Image(systemName: "ellipsis")
                                    }
                                    .buttonStyle(MToolButtonStyle())
                                    .accessibilityShowsLargeContentViewer { Label("More options", systemImage: "ellipsis") }
                                    .accessibilityLabel("More options").accessibilityIdentifier("editorMoreButton")
                                } else {
                                    MToolButton(symbol: "ellipsis", label: "More options") { showDocumentMore.toggle() }
                                        .accessibilityIdentifier("editorMoreButton")
                                        .popover(isPresented: $showDocumentMore, arrowEdge: .top) {
                                            documentMoreMenu(commands: commands)
                                        }
                                }
                            })
            .environment(\.insertImageMenu, InsertImageMenu(notebookID: document.notebook.id) { run in AnyView(imageSources(run)) })
    }

    /// The iPad document menu combines the document commands with editor actions.
    private func documentMoreMenu(commands: CommandHandlers) -> some View {
        let summary = session.library.summary(document.notebook.id)
        let folders = session.library.folders
        var folder = folders.filter { document.notebook.folderIDs.contains($0.id) }
            .min { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var folderNames: [String] = []
        var visited: Set<UUID> = []
        while let current = folder, visited.insert(current.id).inserted {
            folderNames.append(current.name)
            folder = folders.first { $0.id == current.parentID }
        }
        let path = folderNames.isEmpty ? "Home" : folderNames.reversed().joined(separator: " › ")
        let pages = document.notebook.pages
        let modified = summary?.modifiedAt ?? document.notebook.modifiedAt
        let edited = Calendar.current.isDateInToday(modified)
            ? "today, " + modified.formatted(date: .omitted, time: .shortened)
            : modified.formatted(date: .abbreviated, time: .shortened)
        let count = pageCountText(pages.count)
        var menuCommands = commands
        if menuCommands[.share] == nil {
            // Export prepares a shareable file and presents the system share sheet.
            menuCommands.add(.share) { commands.run(.export) }
        }
        let sharePageImage: (() -> Void)? = currentPageID.map { id in { editor.open(.shareImage(id)) } }
        return DocumentMoreMenu(
            title: document.notebook.title,
            path: path,
            detail: "\(count) · Edited \(edited)",
            isPDF: pages.contains { $0.pdfBacking != nil },
            commands: menuCommands,
            bookmarks: { openBookmarks() },
            bookmarkCount: pages.filter { $0.bookmark != nil }.count,
            fitPage: { zoomTo(fitPageZoom) },
            fitWidth: { zoomTo(fitWidthZoom) },
            customizeToolbar: { customizeToolbar = true },
            sharePageImage: sharePageImage) {
                moreMenuItems(inPopover: true)
                moreNotebookItems
            } debugItems: { benchmarkItems }
    }
}
#endif
