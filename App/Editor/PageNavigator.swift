import MarginCore
import SwiftUI

/// Page navigator sidebar (ref 079–082, 182): header, Pages / Bookmarks / Outline pill, thumbnails, empty states.
/// Mac: a single click selects a thumbnail, a double click opens the page. iOS keeps tap-to-open.
struct PageNavigator: View {
    let editor: EditorState
    let currentPageID: UUID?
    let requestDelete: (UUID) -> Void
    let openPanel: (EditorPanel) -> Void
    /// Adds a page at the end of the notebook (the dashed "New" cell).
    var appendPage: () -> Void = {}
    /// Opens N4b/T5 all pages (phase 5c). nil hides the entry (the compact sheet).
    var managePages: (() -> Void)? = nil
    /// Shows the header's close button; nil in the compact Pages sheet, which has its own Done button.
    var close: (() -> Void)?
    /// N10 "Bookmarks" picks the tab the sidebar opens on (the editor keeps it beside `showPages`).
    var segmentRequest: Binding<Segment>? = nil
    let jump: (UUID) -> Void
    enum Segment: String { case pages = "Pages", bookmarks = "Bookmarks", outline = "Outline" }
    @State private var localSegment = Segment.pages
    private var segment: Segment {
        get { segmentBinding.wrappedValue }
        nonmutating set { segmentBinding.wrappedValue = newValue }
    }
    private var segmentBinding: Binding<Segment> {
        segmentRequest ?? $localSegment
    }
    @Environment(\.mStroke) private var stroke
    @State private var selecting = false
    @State private var selected: Set<UUID> = []
    @State private var outline: [PageOutlineEntry] = []
    @State private var pictures = PagePreviews()
    /// Mac: the thumbnail a single click selected. Cleared when scrolling moves to another page.
    @State private var highlighted: UUID?
    /// The page whose bookmark is being renamed, and the title being typed.
    @State private var bookmarkPage: UUID?
    @State private var bookmarkTitle = ""
    /// B11 "Move to Page…" prompt.
    @State private var moveTarget: UUID?
    private var notebook: Notebook { editor.document.notebook }
    /// What the outline depends on. Compared after every stroke, over all pages, so no text is built for it.
    private struct OutlinePage: Equatable { let id: UUID, pdf: PDFPageRef? }
    private var outlineKey: [OutlinePage] { notebook.pages.map { OutlinePage(id: $0.id, pdf: $0.pdfBacking) } }
    /// The Mac sidebar always shows the Outline tab (with its empty state); iOS hides it until the PDF has an outline.
    private var showsOutlineTab: Bool {
        #if os(macOS)
        true
        #else
        !outline.isEmpty
        #endif
    }
    private var tabs: [MSegmented<Segment>.Item] {
        var items: [MSegmented<Segment>.Item] = [.init(id: .pages, title: "Pages", symbol: "doc"), .init(id: .bookmarks, title: "Bookmarks", symbol: "bookmark")]
        if showsOutlineTab { items.append(.init(id: .outline, title: "Outline", symbol: "list.bullet.indent")) }
        return items
    }
    private var title: String {
        switch segment {
        case .pages: "Pages"
        case .bookmarks: "Bookmarks"
        case .outline: "Outline"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let close {
                DSSidebarHeader(title: title, close: close) { headerMenu }.padding(.top, DS.metric.navigatorHeaderTop)
            }
            MSegmented(items: tabs, selection: segmentBinding, fillsWidth: true).padding(.horizontal, DS.metric.navigatorInset)
                .padding(.top, close != nil ? DS.metric.navigatorTabsTop : DS.space.md).padding(.bottom, DS.space.md)
                .accessibilityElement(children: .contain).accessibilityIdentifier("pageNavigationPicker")
            switch segment {
            case .pages: pagesTab
            case .outline: outlineTab
            case .bookmarks: bookmarksTab
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(DS.token.surfaceSidebar)
            .alert("Rename Bookmark", isPresented: renamingBookmark) {
                TextField("Title", text: $bookmarkTitle).accessibilityIdentifier("bookmarkTitleField")
                Button("Cancel", role: .cancel) { bookmarkPage = nil }
                Button("Save") { saveBookmarkTitle() }
            } message: { Text("The title shows in the bookmark list and in search.") }
            .moveToPagePrompt(editor: editor, pageID: $moveTarget)
            .task(id: outlineKey) { await loadOutline() }
            .onChange(of: notebook.pages.map(\.id)) { _, ids in selected.formIntersection(ids) }
            .onChange(of: currentPageID) { _, _ in highlighted = nil }
    }

    /// Header "…" menu (ref 082 slot): Margin's page-list actions.
    @ViewBuilder private var headerMenu: some View {
        if let managePages {
            Button("Manage Pages", systemImage: "square.grid.2x2", action: managePages).accessibilityIdentifier("managePagesButton")
        }
        Button(selecting ? "Done Selecting" : "Select Pages", systemImage: "checkmark.circle") { toggleSelecting() }
        Button("Add Page", systemImage: "plus") { appendPage() }
        Divider()
        Button("Deleted Pages", systemImage: "trash.slash") { openPanel(.deleted) }
    }

    // MARK: Pages

    private var pagesTab: some View {
        VStack(spacing: 0) {
            // On Mac the reference has no row here (grid starts 22 pt under the tabs); Select lives in the header "…" menu.
            #if os(macOS)
            if selecting { selectionRow }
            #else
            selectionRow
            #endif
            ScrollView {
                // Two columns in the 288 pt sidebar (cells 123 × 184 at x12 and x153); more across in the compact Pages sheet.
                // The room between the cells is their own padding, so that a page can be dropped there too.
                let gapX = (DS.metric.thumbnailPitch - DS.metric.thumbnailCell.width) / 2, gapY = DS.metric.thumbnailRowSpacing / 2
                LazyVGrid(columns: [GridItem(.adaptive(minimum: DS.metric.thumbnailPitch), spacing: 0)], alignment: Self.cellAlignment, spacing: 0) {
                    ForEach(Array(notebook.pages.enumerated()), id: \.element.id) { index, page in
                        cell(page: page, index: index).padding(.horizontal, gapX).padding(.vertical, gapY)
                            .reorderDrop(at: index, along: dropAxis) { dragged, gap in
                                guard let id = UUID(uuidString: dragged), notebook.pages.contains(where: { $0.id == id }) else { return }
                                editor.movePages([id], toGap: gap)
                            }
                    }
                    DSNewPageCell { appendPage() }.padding(.leading, DS.metric.thumbnailInset.width).padding(.top, DS.metric.thumbnailInset.height).frame(width: DS.metric.thumbnailCell.width, height: DS.metric.thumbnailCell.height, alignment: .topLeading)
                        .padding(.horizontal, gapX).padding(.vertical, gapY)
                }.padding(.horizontal, DS.metric.navigatorInset - gapX).padding(.top, DS.metric.navigatorGridTop - gapY).padding(.bottom, DS.space.lg - gapY)
            }
        }
    }

    /// The Mac sidebar places its two columns from the leading edge (ref 079). iOS keeps its 218 pt column, where
    /// one 123 pt cell fits: centred, as before the redesign, so the column doesn't look lopsided.
    private static var cellAlignment: HorizontalAlignment {
        #if os(macOS)
        .leading
        #else
        .center
        #endif
    }

    /// Pages run down the iPad's one-column sidebar, and across in the Mac sidebar and the compact Pages sheet.
    private var dropAxis: Axis {
        #if os(macOS)
        .horizontal
        #else
        close == nil ? .horizontal : .vertical
        #endif
    }

    private var selectionRow: some View {
            HStack {
                Button { toggleSelecting() } label: { Text(selecting ? "Done" : "Select").tapTarget() }.accessibilityIdentifier("selectPagesButton")
                Spacer()
                if selecting {
                    MMenu {
                        Button("Rotate Right", systemImage: "rotate.right") { rotateSelected(clockwise: true) }
                            .accessibilityIdentifier("selectedPagesRotateClockwise")
                        Button("Rotate Left", systemImage: "rotate.left") { rotateSelected(clockwise: false) }
                            .accessibilityIdentifier("selectedPagesRotateCounterclockwise")
                    } label: { Text("Rotate").tapTarget() }
                        .disabled(selected.isEmpty).accessibilityIdentifier("selectedPagesRotateMenu")
                    Button { openPanel(.template(notebook.pages.filter { selected.contains($0.id) }.map(\.id))) } label: { Text("Template").tapTarget() }
                        .disabled(selected.isEmpty).accessibilityIdentifier("selectedPagesTemplateButton")
                }
            }.mText(.caption).lineLimit(1).minimumScaleFactor(0.8).mTypeRole(.toolbar)   // three words in a 218 pt column
                .foregroundStyle(DS.token.accentBlue).buttonStyle(.plain).padding(.horizontal, DS.metric.navigatorInset + DS.space.xs)
    }

    private func isHighlighted(_ page: PageInfo) -> Bool {
        selecting ? selected.contains(page.id) : (highlighted ?? currentPageID) == page.id
    }

    private func fitted(_ page: PageInfo) -> CGSize { page.fitted(in: DS.metric.thumbnailPage) }

    @ViewBuilder private func cell(page: PageInfo, index: Int) -> some View {
        let content = VStack(alignment: .leading, spacing: DS.space.xs) {
            PageThumbnail(page: page, editor: editor) { pictures.shown[page.id] = $0 }
                .frame(width: fitted(page).width, height: fitted(page).height)   // exact page box, so the ring hugs the page
                .overlay { if !isHighlighted(page) { Rectangle().strokeBorder(DS.token.borderSeparator, lineWidth: stroke.hairlineWidth) } }   // page edge; the selection ring replaces it
                .overlay { if isHighlighted(page) { Rectangle().strokeBorder(DS.token.accentFill, lineWidth: stroke.selectionRingWidth) } }
                .overlay(alignment: .topTrailing) {
                    if selecting { Image(systemName: selected.contains(page.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(DS.token.accentFill).background(DS.token.surfaceRaised, in: Circle()).padding(DS.space.xxs) }
                    else { Image(systemName: page.bookmark != nil ? "bookmark.fill" : "bookmark").font(.system(size: DS.metric.smallGlyph))
                        .foregroundStyle(page.bookmark != nil ? DS.token.accentRed : DS.token.textSecondary.opacity(0.7)).padding(DS.space.xs) }
                }
                .frame(width: DS.metric.thumbnailPage.width)   // centred over the "New" cell below, which is this wide
            HStack {
                Text("\(index + 1)").mText(.caption).foregroundStyle(DS.token.textPrimary)
                Spacer(minLength: 0)
                #if os(macOS)
                // On iOS the whole cell is a button; the same menu is its long-press menu.
                MMenu { pageMenu(page) } label: { Image(systemName: "chevron.down").mText(.caption).foregroundStyle(DS.token.textPrimary) }
                    .buttonStyle(.plain).fixedSize().accessibilityLabel("Page \(index + 1) actions")
                #endif
            }.frame(maxWidth: DS.metric.thumbnailPage.width)
        }.padding(.leading, DS.metric.thumbnailInset.width).padding(.top, DS.metric.thumbnailInset.height).frame(width: DS.metric.thumbnailCell.width, height: DS.metric.thumbnailCell.height, alignment: .topLeading)
            .contentShape(Rectangle())
        let value = [currentPageID == page.id ? "Current page" : nil, page.bookmark != nil ? "Bookmarked" : nil].compactMap { $0 }.joined(separator: ", ")
        Group {
            #if os(macOS)
            // Single click selects; double click opens. Select mode toggles on one click.
            content.onTapGesture(count: 2) { if selecting { toggle(page.id) } else { jump(page.id) } }
                .onTapGesture { if selecting { toggle(page.id) } else { highlighted = page.id } }
                .accessibilityAddTraits(.isButton).accessibilityAction { if selecting { toggle(page.id) } else { jump(page.id) } }
            #else
            Button { if selecting { toggle(page.id) } else { jump(page.id) } } label: { content }.buttonStyle(.plain)
            #endif
        }
        .accessibilityLabel("Page \(index + 1)").accessibilityValue(value)
        .accessibilityIdentifier("pageThumbnail\(index + 1)")
        .accessibilityAddTraits(selected.contains(page.id) ? .isSelected : [])
        // B11: every drag has a non-drag path (VoiceOver actions here, the same items in the page menu).
        .pageMoveAccessibilityActions(editor: editor, pageID: page.id) { moveTarget = $0 }
        // Under the finger: the page itself, a little smaller, so it can be told by what is on it.
        .draggable(page.id.uuidString) { PageDragPreview(page: page, pictures: pictures, size: fitted(page)) }
        .contextMenu { pageMenu(page) }
        .background(alignment: .topLeading) {
            PageGhost(page: page).frame(width: fitted(page).width, height: fitted(page).height)
                .frame(width: DS.metric.thumbnailPage.width)
                .padding(.leading, DS.metric.thumbnailInset.width).padding(.top, DS.metric.thumbnailInset.height)
        }
    }

    private func pageMenu(_ page: PageInfo) -> some View {
        let id = page.id
        var h = editor.pageCommands(for: page, moveToPage: { moveTarget = $0 }, changeTemplate: { openPanel(.template([$0])) },
                                    requestDelete: { requestDelete($0) }, send: { openPanel(.sendPages([$0], moving: $1)) })
        h.add(.rotateClockwise) { editor.rotatePages([id], clockwise: true) }
        h.add(.rotateCounterclockwise) { editor.rotatePages([id], clockwise: false) }
        h.add(.sharePageImage) { if editor.commitText() { openPanel(.shareImage(id)) } }
        h.add(.pageHistory) { openPanel(.history(id)) }
        h.add(.pageTags) { openPanel(.tags(id)) }
        h.add(.linkPage) { openPanel(.link(id, CGRect(x: 48, y: 48, width: 150, height: 36))) }
        return CommandMenuContent(layout: CommandMenus.page, handlers: h)
    }

    private func toggle(_ id: UUID) { if !selected.insert(id).inserted { selected.remove(id) } }
    private func toggleSelecting() { selecting.toggle(); selected = [] }

    // MARK: Outline and bookmarks

    @ViewBuilder private var outlineTab: some View {
        if outline.isEmpty {
            WSEmpty(symbol: "list.bullet.indent", title: "No outline",
                         message: "A PDF with a table of contents shows it here.").padding(.horizontal, DS.space.lg)
            Spacer(minLength: 0)
        } else {
            List(outline) { entry in
                Button { if let id = entry.pageID { jump(id) } } label: {
                    HStack {
                        Text(entry.title).lineLimit(2).padding(.leading, CGFloat(min(entry.depth, 4)) * DS.space.md)
                        Spacer()
                        if let id = entry.pageID { Text("\(number(id))").foregroundStyle(DS.token.textSecondary).monospacedDigit() }
                    }.mText(.callout).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(entry.pageID == nil).listRowBackground(Color.clear)
                    .accessibilityIdentifier("outline_\(entry.title)")
            }.listStyle(.plain).scrollContentBackground(.hidden)
        }
    }

    @ViewBuilder private var bookmarksTab: some View {
        if notebook.bookmarkedPages.isEmpty {
            WSEmpty(symbol: "bookmark", title: "No bookmarks yet",
                         message: "Bookmark a page from its menu to find it here.").padding(.horizontal, DS.space.lg)
            Spacer(minLength: 0)
        } else {
            List(notebook.bookmarkedPages) { page in
                Button { jump(page.id) } label: {
                    Label { Text(page.bookmark?.isEmpty == false ? page.bookmark! : "Page \(number(page.id))") }
                        icon: { Image(systemName: "bookmark.fill").foregroundStyle(DS.token.accentRed) }
                        .mText(.callout).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).listRowBackground(Color.clear).accessibilityIdentifier("bookmarkPage\(number(page.id))")
                    .contextMenu { bookmarkMenu(page) }
            }.listStyle(.plain).scrollContentBackground(.hidden)
        }
    }

    private func number(_ id: UUID) -> Int { editor.pageNumber(of: id) }
    /// The selected pages in page order, one undo step (ADR-028). The selection stays, so a second turn is one tap.
    private func rotateSelected(clockwise: Bool) {
        let ids: [UUID] = notebook.pages.filter { selected.contains($0.id) }.map(\.id)
        editor.rotatePages(ids, clockwise: clockwise)
    }
    @ViewBuilder private func bookmarkMenu(_ page: PageInfo) -> some View {
        Button("Rename Bookmark…", systemImage: "pencil") {
            bookmarkTitle = page.bookmark ?? ""
            bookmarkPage = page.id
        }.contextMenuIcon()
        Button("Remove Bookmark", systemImage: "bookmark.slash", role: .destructive) {
            editor.change { try editor.document.setBookmark(nil, forPage: page.id) }
        }.contextMenuIcon(destructive: true)
    }
    private var renamingBookmark: Binding<Bool> {
        Binding(get: { bookmarkPage != nil }, set: { (shown: Bool) in if !shown { bookmarkPage = nil } })
    }
    /// An empty title keeps the page bookmarked, untitled. Undoable, like the toolbar toggle. If the bookmark was
    /// removed while the alert was up (sync, another window), Save does nothing rather than add it back.
    private func saveBookmarkTitle() {
        guard let id = bookmarkPage else { return }
        bookmarkPage = nil
        guard notebook.pages.contains(where: { (page: PageInfo) -> Bool in page.id == id && page.bookmark != nil }) else { return }
        let title: String = bookmarkTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        editor.change { try editor.document.setBookmark(title, forPage: id) }
    }
    private func loadOutline() async {
        let entries = await PageOutlineEntry.load(from: editor.document)
        guard !Task.isCancelled else { return }
        outline = entries
        if entries.isEmpty && segment == .outline && !showsOutlineTab { segment = .pages }
    }
}

/// One row of an imported PDF's table of contents. `pageID` is nil when the notebook no longer has that page.
struct PageOutlineEntry: Identifiable {
    let id: String
    let title: String
    let pageID: UUID?
    let depth: Int

    @MainActor static func load(from document: NotebookDocument) async -> [Self] {
        var entries: [Self] = []
        let assets = Set(document.notebook.pages.compactMap(\.pdfBacking?.assetID)).sorted()
        for asset in assets {
            let url = document.assetURL(asset)
            let task = Task.detached(priority: .utility) { (try? PDFOutline.items(at: url)) ?? [] }
            let items = await task.value
            guard !Task.isCancelled else { return [] }
            let mapping = document.notebook.pages(forPDF: asset)
            func flatten(_ items: [OutlineItem], path: String, depth: Int) {
                for (index, item) in items.enumerated() {
                    let key = "\(path)-\(index)"
                    entries.append(Self(id: key, title: item.title, pageID: item.pageIndex.flatMap { mapping[$0] }, depth: depth))
                    flatten(item.children, path: key, depth: depth + 1)
                }
            }
            flatten(items, path: asset, depth: 0)
        }
        return entries
    }
}
