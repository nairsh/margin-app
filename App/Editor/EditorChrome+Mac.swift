import MarginCore
import SwiftUI

#if os(macOS)
// MARK: Mac chrome (top bar and tool tray)

extension EditorView {
    /// Frame M1: the 52 pt toolbar, the tab strip under it (two or more documents), then the banners.
    var macTopBar: some View {
        let commands = (chrome?.documentCommands ?? CommandHandlers()).merging(editorCommands)
        return VStack(spacing: 0) {
            MacEditorTopBar(editor: editor, session: session, showPages: pagesShown, trayExpanded: $trayExpanded,
                            insertImage: { imageTarget = currentPageID; imageMenu = true },
                            askAI: { askAboutPage() }, showHistory: { if let id = currentPageID { editor.panel = .history(id) } },
                            commands: commands,
                            add: { popoverButton(.addPage, symbol: "plus.rectangle.portrait", label: "Add page", id: "addPageButton") },
                            share: { popoverButton(.share, symbol: "square.and.arrow.up", label: "Share or Export", id: "exportToolbarButton", commands) },
                            more: { popoverButton(.more, symbol: "ellipsis", label: "More options", id: "editorMoreButton") })
            if let tabRow = chrome?.tabRow { tabRow(commands) }
            statusBanners
        }
        .task { await watchDeviceStorage() }
    }
    /// The tray floats over the top of the page area and stays centred in what the page sidebar leaves free.
    func macToolTray(_ size: CGSize) -> some View {
        EditorToolTray(editor: editor, expanded: trayExpanded)
            .padding(.top, DS.metric.trayTop)
            .padding(.trailing, size.width - viewportWidth(size))
            .animation(DS.motion.panel, value: showPages)
    }

    /// A top-bar button with its popover anchored under it.
    private func popoverButton(_ kind: EditorPopover, symbol: String, label: String, id: String, _ commands: CommandHandlers = CommandHandlers()) -> some View {
        MToolButton(symbol: symbol, label: label, isActive: popover == kind) { popover = popover == kind ? nil : kind }
            .accessibilityIdentifier(id)
            .popover(isPresented: Binding(get: { popover == kind }, set: { if !$0 && popover == kind { popover = nil } }), arrowEdge: .bottom) {
                popoverContent(kind, commands)
            }
    }

    @ViewBuilder private func popoverContent(_ kind: EditorPopover, _ commands: CommandHandlers) -> some View {
        switch kind {
        case .addPage: addPagePopover
        case .share: sharePopover(commands)
        case .more: morePopover
        }
    }

    // MARK: Add page (ref 085)

    private var addPagePopover: some View {
        let pages = document.notebook.pages
        let current = editor.page(currentPageID)
        let currentIndex = editor.pageIndex(of: currentPageID) ?? max(0, pages.count - 1)
        return AddPagePopover(currentPaper: current?.paper ?? document.notebook.defaultPaper, basePaper: document.notebook.defaultPaper, size: current?.size ?? document.notebook.defaultPageSize,
            add: { position, paper in
                let index: Int? = switch position {
                case .before: currentIndex
                case .after: currentIndex + 1
                case .last: nil
                }
                editor.addPage(at: index, paper: paper, size: current?.size)
            },
            moreTemplates: { position in
                // The sheet inserts after the page it is given; Before uses the page above (the first page falls back to After).
                let anchor: UUID? = position == .last ? pages.last?.id : position == .before && currentIndex > 0 ? pages[currentIndex - 1].id : currentPageID
                editor.open(.newPage(anchor))
            },
            insertImage: { imageTarget = currentPageID; imageMenu = true },
            importPDF: { insertPDF = true }, scan: DocumentScanner.isAvailable ? { scanning = true } : nil)
    }

    // MARK: Share and export (ref 087)

    private func sharePopover(_ commands: CommandHandlers) -> some View {
        PopoverDismissing { run in
            DSPopoverSurface(title: "Share and Export", width: DS.metric.sharePanelWidth) {
                VStack(alignment: .leading, spacing: DS.space.md) {
                    // Ref 087 order: sharing first, then Export. Margin has no collaboration yet, so "Present" fills that slot.
                    DSRowGroup(heading: "Share") {
                        DSActionRow(title: "Present", symbol: "play.rectangle", height: DS.metric.infoRow) { run { present() } }
                            .accessibilityIdentifier("presentButton")
                    }
                    DSRowGroup(heading: "Export") {
                        DSActionRow(title: "Export This Page…", symbol: "photo", height: DS.metric.infoRow) { run { if let id = currentPageID { editor.open(.shareImage(id)) } } }
                            .accessibilityIdentifier("sharePageAsImageButton")
                        DSActionRow(title: "Export All…", symbol: "square.and.arrow.up", value: "PDF, image, Margin file", height: DS.metric.infoRow) { run { editor.open(.export) } }
                            .accessibilityIdentifier("exportMenuButton")
                        DSActionRow(title: "Save a Copy…", symbol: "folder.badge.plus", height: DS.metric.infoRow) { run { commands.run(.saveCopy) } }
                        DSActionRow(title: "Print…", symbol: "printer", height: DS.metric.infoRow) { run { commands.run(.print) } }
                    }
                }
            }
        }
    }

    // MARK: More (ref 088): every page, notebook and view action, grouped

    private var morePopover: some View {
        PopoverDismissing { run in
            DSPopoverSurface(title: "More", width: DS.metric.morePanelWidth) {
                ScrollView {
                    VStack(alignment: .leading, spacing: DS.space.md) {
                        if let page = editor.page(currentPageID) {
                            pageGroup(page, run)
                            pageToolsGroup(page.id, run)
                        }
                        notebookGroup(run)
                        settingsGroup(run)
                    }
                }.scrollIndicators(.hidden).frame(maxHeight: 560)
            }
        }
    }

    private func pageGroup(_ page: PageInfo, _ run: @escaping RunAfterDismiss) -> some View {
        DSRowGroup {
            HStack {
                Text("Page \(currentPageNumber)").mText(.headline)
                Spacer()
                PageThumbnail(page: page, editor: editor).frame(width: 26, height: 34).dsShadow(DS.shadow.paper)
            }.padding(.horizontal, DS.space.md).frame(height: 52)
            DSActionRow(title: currentBookmarked ? "Remove Bookmark" : "Bookmark Page", symbol: currentBookmarked ? "bookmark.slash" : "bookmark") { run { toggleBookmark() } }
                .accessibilityIdentifier("bookmarkPageButton")
            DSActionRow(title: "Duplicate Page", symbol: "plus.square.on.square") { run { editor.change { _ = try document.duplicatePage(page.id) } } }
            DSMenuRow(title: "Rotate Page", symbol: "rotate.right") {
                RotatePageItems(editor: editor, pageID: page.id)
            }.accessibilityIdentifier("rotatePageMenu")
            DSActionRow(title: "Page Template…", symbol: "squareshape.split.3x3") { run { editor.open(.template([page.id])) } }
                .accessibilityIdentifier("changeTemplateButton")
            GoToPageRow(pageCount: document.notebook.pages.count) { number in
                // Looked up when it runs: a page can go (sync, Undo) while the popover closes.
                run {
                    let pages = document.notebook.pages
                    if pages.indices.contains(number - 1) { editor.scrollRequest = pages[number - 1].id }
                }
            }
            DSActionRow(title: "Delete Page", symbol: "trash", destructive: true, disabled: document.notebook.pages.count <= 1) { run { pendingDeletePage = page.id } }
        }
    }

    /// Margin's own page actions, grouped after the page rows (ref 088 has none of these).
    private func pageToolsGroup(_ id: UUID, _ run: @escaping RunAfterDismiss) -> some View {
        DSRowGroup(heading: "Page Tools") {
            DSActionRow(title: "Share Page as Image…", symbol: "photo") { run { editor.open(.shareImage(id)) } }
            DSActionRow(title: "Version History", symbol: "clock.arrow.circlepath") { run { editor.open(.history(id)) } }
            DSActionRow(title: "Page Tags", symbol: "tag") { run { editor.open(.tags(id)) } }
            DSActionRow(title: "Link to…", symbol: "link") { run { editor.open(.link(id, CGRect(x: 48, y: 48, width: 150, height: 36))) } }
            DSActionRow(title: "Backlinks", symbol: "arrowshape.turn.up.backward") { run { editor.open(.backlinks(id)) } }
            DSActionRow(title: "Make Flashcards", symbol: "rectangle.on.rectangle.angled") { run { editor.open(.makeCards(id, nil)) } }
                .accessibilityIdentifier("makeFlashcardsButton")
        }
    }

    private func notebookGroup(_ run: @escaping RunAfterDismiss) -> some View {
        DSRowGroup(heading: "Notebook") {
            DSActionRow(title: "Flashcards", symbol: "graduationcap") { run { editor.panel = .flashcards } }.accessibilityIdentifier("flashcardsButton")
            if session.library.showsAI {
                DSActionRow(title: "Ask AI about This Page", symbol: "sparkles") { run { askAboutPage() } }.accessibilityIdentifier("askAIPageMenuButton")
                DSActionRow(title: "Ask AI about Notebook", symbol: "sparkles.rectangle.stack") { run { askAboutNotebook() } }.accessibilityIdentifier("askAINotebookButton")
            }
            DSActionRow(title: "Recordings", symbol: "waveform") { run { editor.audio.showList = true } }.accessibilityIdentifier("recordingsMenuButton")
            DSActionRow(title: "Deleted Pages", symbol: "trash.slash") { run { editor.open(.deleted) } }
            DSActionRow(title: "Insert PDF Pages", symbol: "doc.badge.plus") { run { insertPDF = true } }
            if DocumentScanner.isAvailable {
                DSActionRow(title: "Scan Pages", symbol: "doc.viewfinder") { run { scanning = true } }.accessibilityIdentifier("scanPagesMenuButton")
            }
            DSActionRow(title: "Paste", symbol: "doc.on.clipboard", disabled: editor.clipboard.isEmpty) { run { if let id = currentPageID { editor.paste(into: id) } } }
            DSActionRow(title: "Paste Image", symbol: "photo.on.rectangle") { run { if let id = currentPageID { editor.pasteImage(on: id, in: session) } } }
        }
    }

    private func settingsGroup(_ run: @escaping RunAfterDismiss) -> some View {
        DSRowGroup(heading: "Settings") {
            DSActionRow(title: "Rename Notebook…", symbol: "pencil") { run { startRenaming() } }
            DSMenuRow(title: "Zoom (\(EditorZoom.label(zoom)))", symbol: "plus.magnifyingglass") {
                zoomPresetItems
            }.accessibilityIdentifier("zoomMenu")
            DSActionRow(title: "Fit Page", symbol: "arrow.up.and.down") { run { zoomTo(1) } }
            DSActionRow(title: "Fit Width", symbol: "arrow.left.and.right") { run { zoomTo(fitWidthZoom) } }
        }
    }
}

/// "Go to Page" in the More popover: Return jumps, and a number past the end goes to the last page.
private struct GoToPageRow: View {
    let pageCount: Int
    let go: (Int) -> Void
    @State private var text = ""
    var body: some View {
        HStack(spacing: DS.space.sm) {
            Image(systemName: "arrow.right.square").font(.system(size: DS.metric.smallGlyph)).frame(width: DS.metric.sidebarGlyph)
            Text("Go to Page").mText(.macBody)
            Spacer()
            TextField("1 – \(pageCount)", text: $text).textFieldStyle(.plain).multilineTextAlignment(.trailing)
                .mText(.macBody).foregroundStyle(DS.token.textSecondary).frame(width: 60).accessibilityIdentifier("goToPageField")
                .onSubmit { if let number = Int(text) { go(min(max(number, 1), pageCount)) } }
        }.padding(.horizontal, DS.space.md).frame(height: 40)
    }
}
#endif
