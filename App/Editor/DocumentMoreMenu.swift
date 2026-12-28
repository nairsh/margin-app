import MarginCore
import SwiftUI

// Figma: 182:2735 (THE-147 A1 "…" menu), 182:3684 and 182:4608 (its groups), 182:1849 (Share menu)

#if os(iOS)
/// The iPad and iPhone editor's "…" menu: three actions for every day, then five groups that open in the same card, so
/// nothing needs scrolling and each action is there once. Sharing has a menu of its own.
extension EditorView {
    @ViewBuilder func moreMenu(_ commands: CommandHandlers) -> some View {
        benchmarkItems
        moreHeader
        Divider()
        // Narrow bars have no room for these buttons.
        if !inWorkspace || workspaceSize == .compact {
            narrowItems(commands)
            Divider()
        }
        CommandMenuContent(layout: [[.findInDocument]], handlers: commands)
        if currentPageID != nil {
            Button(currentBookmarked ? "Remove Bookmark" : "Bookmark Page", systemImage: currentBookmarked ? "bookmark.slash" : "bookmark") { toggleBookmark() }
                .accessibilityIdentifier("bookmarkPageButton")
        }
        Button("Present", systemImage: "play.rectangle") { present() }.accessibilityIdentifier("presentButton")
        Divider()
        MSubmenu("Add & Insert", systemImage: "doc.badge.plus", detail: "New page, PDF pages, scan, paste") { insertGroup }
            .accessibilityIdentifier("moreInsertGroup")
        if let id = currentPageID {
            MSubmenu("This Page", systemImage: "doc.text", detail: "Template, rotate, tags, links, history",
                     note: "\(currentPageNumber) of \(document.notebook.pages.count)") { pageGroup(id, commands) }
                .accessibilityIdentifier("morePageGroup")
        }
        MSubmenu("Notebook", systemImage: "book.closed", detail: inWorkspace ? "Rename, move, tags, info, delete" : "Rename, bookmarks, deleted pages") { notebookGroup(commands) }
            .accessibilityIdentifier("moreNotebookGroup")
        MSubmenu("Study & AI", systemImage: "graduationcap", detail: session.library.showsAI ? "Flashcards, Ask AI, recordings" : "Flashcards, recordings") { studyGroup }
            .accessibilityIdentifier("moreStudyGroup")
        MSubmenu("View & Toolbar", systemImage: "slider.horizontal.3", detail: inWorkspace ? "Zoom, direction, finger, focus" : "Zoom, direction, finger") { viewGroup }
            .accessibilityIdentifier("moreViewGroup")
    }

    /// The Share button's menu.
    @ViewBuilder func shareMenu(_ commands: CommandHandlers) -> some View {
        if let export = commands[.export] {
            Button(action: export.run) {
                MMenuDetailLabel(title: "Share or Export…", detail: "PDF, images or Margin file", symbol: "square.and.arrow.up")
            }.accessibilityIdentifier("exportMenuButton")
        }
        if let saveCopy = commands[.saveCopy] {
            Button(action: saveCopy.run) {
                MMenuDetailLabel(title: "Save a Copy…", detail: "In Files, iCloud Drive or on a disk", symbol: "arrow.down.doc")
            }.accessibilityIdentifier("command.document.saveCopy")
        }
        CommandMenuContent(layout: [[.print]], handlers: commands)
        if let id = currentPageID {
            Divider()
            Button("Share Page as Image", systemImage: "photo") { editor.open(.shareImage(id)) }
                .accessibilityIdentifier("sharePageAsImageButton")
        }
    }

    @ViewBuilder private func narrowItems(_ commands: CommandHandlers) -> some View {
        // The phone layout has Redo in its own bar.
        if inWorkspace {
            Button("Redo", systemImage: "arrow.uturn.forward") { editor.redo() }.disabled(!document.canRedo)
                .accessibilityIdentifier("redoButton")
        }
        Button("Pages", systemImage: "square.grid.2x2") { if inWorkspace { pagesShown.wrappedValue.toggle() } else { showPagesSheet = true } }
            .accessibilityIdentifier("pageSidebarButton")
        MSubmenu("Share", systemImage: "square.and.arrow.up") { shareMenu(commands) }
            .accessibilityIdentifier("moreShareGroup")
        // The phone layout has no tab bar.
        let others: [NotebookSummary] = inWorkspace ? [] : session.openTabs.compactMap { id in (id == document.notebook.id ? nil : session.library.summary(id)) }
        if !others.isEmpty {
            MSubmenu("Switch Document", systemImage: "doc.on.doc") {
                ForEach(others) { notebook in Button(notebook.title) { session.open(notebook.id) } }
            }.accessibilityIdentifier("switchNotebookMenu")
        }
    }

    // MARK: Groups

    @ViewBuilder private var insertGroup: some View {
        Button("Add Page", systemImage: "doc.badge.plus") { editor.addPage(after: currentPageID, templates: session.shared.templates) }
            .accessibilityIdentifier("addPageButton")
        Button("New Page from Template…", systemImage: "squareshape.split.3x3") { editor.open(.newPage(currentPageID)) }
            .accessibilityIdentifier("newPageTemplateButton")
        Divider()
        Button("Insert PDF Pages", systemImage: "doc.richtext") { insertPDF = true }.accessibilityIdentifier("insertPDFButton")
        if DocumentScanner.isAvailable {
            Button("Scan Pages", systemImage: "doc.viewfinder") { scanning = true }.accessibilityIdentifier("scanPagesMenuButton")
        }
        Divider()
        Button("Paste", systemImage: "doc.on.clipboard") { if let id = currentPageID { editor.paste(into: id) } }.disabled(editor.clipboard.isEmpty)
        Button("Paste Image", systemImage: "photo.on.rectangle") { if let id = currentPageID { editor.pasteImage(on: id, in: session) } }
    }

    @ViewBuilder private func pageGroup(_ id: UUID, _ commands: CommandHandlers) -> some View {
        CommandMenuContent(layout: [[.pageTemplate]], handlers: commands)
        if let ref = editor.page(id)?.pdfBacking {
            Button("Save Page as Template", systemImage: "doc.badge.gearshape") { saveAsTemplate(ref) }
                .accessibilityIdentifier("saveTemplateButton")
        }
        RotatePageRow { editor.rotatePages([id], clockwise: $0) }
        Divider()
        Button("Page Tags", systemImage: "tag") { editor.panel = .tags(id) }
        Button("Link to…", systemImage: "link") { editor.panel = .link(id, CGRect(x: 48, y: 48, width: 150, height: 36)) }
        Button("Backlinks", systemImage: "arrowshape.turn.up.backward") { editor.panel = .backlinks(id) }
        Button("Version History", systemImage: "clock.arrow.circlepath") { editor.panel = .history(id) }
        Divider()
        Button("Delete Page", systemImage: "trash", role: .destructive) { pendingDeletePage = id }.disabled(document.notebook.pages.count <= 1)
    }

    @ViewBuilder private func notebookGroup(_ commands: CommandHandlers) -> some View {
        let bookmarks = document.notebook.pages.filter { $0.bookmark != nil }.count
        if commands[.rename] == nil {   // the phone layout, which has no library commands here
            Button("Rename", systemImage: "pencil") { startRenaming() }
        }
        CommandMenuContent(layout: [CommandMenus.documentMore[0]], handlers: commands)
        Divider()
        Button { openBookmarks() } label: {
            HStack(spacing: 8) {
                Label("Bookmarks", systemImage: "bookmark").frame(maxWidth: .infinity, alignment: .leading)
                if bookmarks > 0 { Text(bookmarks.formatted()).mText(.callout).foregroundStyle(DS.token.textSecondary) }
            }
        }
        .accessibilityLabel("Bookmarks").accessibilityValue(bookmarks > 0 ? bookmarks.formatted() : "")
        .accessibilityIdentifier("bookmarksButton")
        Button("Deleted Pages", systemImage: "trash.slash") { editor.panel = .deleted }
            .accessibilityIdentifier("deletedPagesMenuItem")
        let rest = CommandMenus.documentMore.dropFirst().filter { $0.contains { commands[$0] != nil } }
        if !rest.isEmpty {
            Divider()
            CommandMenuContent(layout: Array(rest), handlers: commands)
        }
    }

    @ViewBuilder private var studyGroup: some View {
        if let id = currentPageID {
            Button("Make Flashcards", systemImage: "rectangle.on.rectangle.angled") { editor.panel = .makeCards(id, nil) }
                .accessibilityIdentifier("makeFlashcardsButton")
        }
        Button("Flashcards", systemImage: "graduationcap") { editor.panel = .flashcards }.accessibilityIdentifier("flashcardsButton")
        Divider()
        if session.library.showsAI {
            Button("Ask AI about This Page", systemImage: "sparkles") { askAboutPage() }.accessibilityIdentifier("askAIPageMenuButton")
            Button("Ask AI about Notebook", systemImage: "sparkles.rectangle.stack") { askAboutNotebook() }
                .accessibilityIdentifier("askAINotebookButton")
            Divider()
        }
        Button("Recordings", systemImage: "waveform") { editor.audio.showList = true }.accessibilityIdentifier("recordingsMenuButton")
    }

    @ViewBuilder private var viewGroup: some View {
        ZoomRows(zoom: $zoom, fitWidth: fitWidthZoom, fitPage: fitPageZoom) { zoomTo($0) }
        PageDirectionRow()
        Divider()
        Toggle(isOn: $editor.drawWithFinger) { Label("Draw with Finger", systemImage: "hand.draw") }
            .accessibilityIdentifier("fingerDrawingButton")
        if inWorkspace {
            Button(session.focusMode ? "Exit Focus Mode" : "Enter Focus Mode", systemImage: "arrow.up.left.and.arrow.down.right") {
                session.setFocusMode(!session.focusMode)
            }.accessibilityIdentifier("focusModeButton")
        }
        if inWorkspace {
            Divider()
            Button("Customize Toolbar…", systemImage: "slider.horizontal.3") { customizeToolbar = true }
                .accessibilityIdentifier("customizeToolbarMenuItem")
        }
    }

    // MARK: Header

    /// Title, where the document lives, and "3 pages · Edited today, 14:02". A sync problem shows here in a narrow window.
    private var moreHeader: some View {
        let folders = session.library.folders
        var folder = folders.filter { document.notebook.folderIDs.contains($0.id) }
            .min { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var names: [String] = [], visited: Set<UUID> = []
        while let current = folder, visited.insert(current.id).inserted {
            names.append(current.name)
            folder = folders.first { $0.id == current.parentID }
        }
        let pages = document.notebook.pages
        let modified = session.library.summary(document.notebook.id)?.modifiedAt ?? document.notebook.modifiedAt
        let edited = Calendar.current.isDateInToday(modified)
            ? "today, " + modified.formatted(date: .omitted, time: .shortened)
            : modified.formatted(date: .abbreviated, time: .shortened)
        let status = session.shared.syncStatus(notebook: document.notebook.id)
        let details = [names.isEmpty ? "Home" : names.reversed().joined(separator: " › "),
                       "\(pageCountText(pages.count)) · Edited \(edited)",
                       compact && status.needsAttention ? status.message : ""].filter { !$0.isEmpty }
        return HStack(alignment: .top, spacing: 12) {
            MDocIcon(pdf: pages.contains { $0.pdfBacking != nil }, size: 18).foregroundStyle(DS.token.textSecondary)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(document.notebook.title).mText(.headlineSmall).foregroundStyle(DS.token.textPrimary).lineLimit(2)
                ForEach(details, id: \.self) { detail in
                    Text(detail).mText(.caption).foregroundStyle(DS.token.textSecondary).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 10)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("documentMoreHeader")
    }
}

// MARK: - Rows with controls

/// A row's label beside its control, or above it at the large text sizes, where a label would break over three lines.
private struct ControlRow<Control: View>: View {
    let title: String
    var symbol: String? = nil
    var stacked = false
    @ViewBuilder let control: () -> Control
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let above = stacked || typeSize.isAccessibilitySize
        let layout = above ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            Group {
                if let symbol {
                    HStack(spacing: 12) {
                        Image(systemName: symbol).foregroundStyle(DS.token.textSecondary).frame(width: 18, height: 18).accessibilityHidden(true)
                        Text(title)
                    }
                } else { Text(title) }
            }
            .mText(.body).foregroundStyle(DS.token.textPrimary)
            if !above { Spacer(minLength: 8) }
            control()
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }
}

/// Turns the page a quarter; the menu stays open for another turn.
private struct RotatePageRow: View {
    let rotate: (_ clockwise: Bool) -> Void

    var body: some View {
        ControlRow(title: "Rotate Page", symbol: "rotate.right") {
            HStack(spacing: 8) {
                MToolButton(symbol: "rotate.left", label: "Rotate Left") { rotate(false) }.accessibilityIdentifier("rotateCounterclockwiseButton")
                MToolButton(symbol: "rotate.right", label: "Rotate Right") { rotate(true) }.accessibilityIdentifier("rotateClockwiseButton")
            }
        }
    }
}

/// Fit width or fit page, then the zoom in steps; the percentage opens a list of levels. Not everyone can pinch.
private struct ZoomRows: View {
    private enum Fit { case width, page }
    /// A binding, so the open menu follows the steps.
    @Binding var zoom: CGFloat
    let fitWidth: CGFloat
    let fitPage: CGFloat
    let zoomTo: (CGFloat) -> Void
    @Environment(\.mMenu) private var menu

    private var fit: Fit? {
        if abs(zoom - fitWidth) < 0.005 { .width } else if abs(zoom - fitPage) < 0.005 { .page } else { nil }
    }

    var body: some View {
        ControlRow(title: "Zoom") {
            MSegmented(items: [.init(id: Fit?.some(.width), title: "Fit Width"), .init(id: Fit?.some(.page), title: "Fit Page")],
                       selection: Binding(get: { fit }, set: { new in menu?.close { zoomTo(new == .page ? fitPage : fitWidth) } }), noneTitle: "Fit")
        }
        ControlRow(title: "Zoom level") {
            HStack(spacing: 4) {
                MToolButton(symbol: "minus", label: "Zoom Out") { zoomTo(EditorZoom.zoomOut(zoom)) }
                    .disabled(zoom <= EditorZoom.minimum).accessibilityIdentifier("zoomOutMenuButton")
                Button { openLevels() } label: {
                    Text(EditorZoom.label(zoom)).mText(.bodyMedium).monospacedDigit().foregroundStyle(DS.token.textPrimary)
                        .frame(minWidth: 56, minHeight: 36).contentShape(Rectangle())
                }
                .buttonStyle(MPressStyle())
                .accessibilityLabel("Zoom level").accessibilityValue(EditorZoom.label(zoom)).accessibilityHint("Opens a submenu")
                .accessibilityIdentifier("zoomMenu")
                MToolButton(symbol: "plus", label: "Zoom In") { zoomTo(EditorZoom.zoomIn(zoom)) }
                    .disabled(zoom >= EditorZoom.maximum).accessibilityIdentifier("zoomInMenuButton")
            }
        }
    }

    private func openLevels() {
        let current = _zoom, choose = zoomTo   // not `self`, which holds `menu` (see `MSubmenu`)
        menu?.submenus.append(.init(title: "Zoom Level") {
            AnyView(ForEach(EditorZoom.presets, id: \.self) { level in
                MMenuChoice(title: EditorZoom.label(level), chosen: abs(current.wrappedValue - level) < 0.005) { choose(level) }
                    .accessibilityIdentifier("zoomPreset\(Int(level * 100))")
            })
        })
    }
}

/// Every document's page direction, also in Settings (THE-134).
private struct PageDirectionRow: View {
    @AppStorage(Prefs.pageDirection) private var direction
    @Environment(\.mMenu) private var menu

    var body: some View {
        ControlRow(title: "Page direction", stacked: true) {
            MSegmented(items: PageDirection.allCases.map { .init(id: $0, title: $0.title, identifier: "pageDirection_\($0.rawValue)") },
                       selection: Binding(get: { direction }, set: { new in menu?.close { direction = new } }), fillsWidth: true)
        }
    }
}
#endif
