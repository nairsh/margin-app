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
                moreMenu(editorCommands)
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
        return iPadEditorTopBar(editor: editor, session: session, showPages: pages,
                            insertImage: { imageTarget = currentPageID; imageMenu = true },
                            commands: commands,
                            share: {
                                MMenu { shareMenu(commands) } label: { Image(systemName: "square.and.arrow.up") }
                                    .buttonStyle(MToolButtonStyle())
                                    .accessibilityShowsLargeContentViewer { Label("Share or Export", systemImage: "square.and.arrow.up") }
                                    .accessibilityLabel("Share or Export").accessibilityIdentifier("exportToolbarButton")
                            },
                            more: {
                                MToolButton(symbol: "ellipsis", label: "More options") { showDocumentMore.toggle() }
                                    .accessibilityIdentifier("editorMoreButton")
                                    .popover(isPresented: $showDocumentMore, arrowEdge: .top) {
                                        MMenuPanel(width: 300, maxHeight: 640, identifier: "documentMoreMenu") { moreMenu(commands) }
                                            .presentationCompactAdaptation(.popover)
                                    }
                            })
            .environment(\.insertImageMenu, InsertImageMenu(notebookID: document.notebook.id) { run in AnyView(imageSources(run)) })
    }
}
#endif
