import MarginCore
import SwiftUI

#if os(iOS)
/// The iPad and iPhone editor chrome: the workspace tools row and the document menu.
extension EditorView {
    /// The iPad workspace's tools row: the Mac's row, with the iPad's own add, share and more actions.
    var iPadTopBar: some View {
        VStack(spacing: 0) {
            if splitToolbar == nil { iPadToolbar }
            statusBanners
        }
        .animation(DS.motion.panel, value: chrome?.sidebarHidden)   // beside the sidebar all the way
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
            .environment(\.insertImageMenu, InsertImageMenu(notebookID: document.notebook.id) { place, run in AnyView(imageSources(at: place, run)) })
    }
}
#endif
