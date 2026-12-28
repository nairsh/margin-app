// Figma: 135:13925 (N4a page strip), 135:17014 (N4b all pages), 139:75639 (T5 Manage pages), 139:99347 (B11 menu)
import MarginCore
import SwiftUI

// Page navigator V3.5 (phase 5c). Order logic lives in MarginCore `PageArrangement`; every edit here is one undo step
// through `EditorState` (movePages, duplicatePages, deletePages, toggleBookmarks).

/// Drops a dragged page into the gap before a cell, with the blue "insert here" line (T5 `139:75694`: 4 pt, accent)
/// while it hovers there. Dragging a selected page moves the whole selection (T5).
private struct PageDropGap: ViewModifier {
    let editor: EditorState
    let gap: Int
    var selection: Set<UUID> = []
    /// The gap a drag is over, shared by all cells.
    @Binding var target: Int?
    let lineHeight: CGFloat
    let spacing: CGFloat
    /// Half the height of the page number under the thumbnail, so the line is centred on the page.
    let lift: CGFloat

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .leading) {
                if target == gap {
                    Capsule().fill(DS.token.accentBlue).frame(width: 4, height: lineHeight)
                        .offset(x: -(spacing / 2) - 2, y: -lift).accessibilityHidden(true)
                }
            }
            .dropDestination(for: String.self) { items, _ in
                target = nil
                return drop(items)
            } isTargeted: { over in
                if over { target = gap } else if target == gap { target = nil }
            }
    }

    private func drop(_ items: [String]) -> Bool {
        guard let first = items.first, let id = UUID(uuidString: first) else { return false }
        let order = editor.document.notebook.pages.map(\.id)
        guard order.contains(id) else { return false }
        let moving = selection.contains(id) ? PageArrangement.inOrder(selection, order) : [id]
        return editor.movePages(moving, toGap: gap)
    }
}

extension PageInfo {
    /// The page's shape, as large as fits in `box`.
    func fitted(in box: CGSize) -> CGSize {
        let ratio = size.width / max(size.height, 1)
        return ratio > box.width / box.height ? CGSize(width: box.width, height: box.width / ratio) : CGSize(width: box.height * ratio, height: box.height)
    }
}

// MARK: - B11 move commands

/// Figma: B11 context menu `139:99347`. "Move Before Page n" / "Move After Page n" pass one neighbour; "Move to Page…"
/// asks for a number. Every drag has this menu path (Switch Control, Voice Control, keyboard).
extension EditorState {
    /// The commands every thumbnail menu has (`CommandMenus.page`). Without `changeTemplate` and `requestDelete`, the
    /// moves only.
    func pageCommands(for page: PageInfo, moveToPage: @escaping (UUID) -> Void, changeTemplate: ((UUID) -> Void)?,
                      requestDelete: ((UUID) -> Void)?, send: ((UUID, _ moving: Bool) -> Void)? = nil) -> CommandHandlers {
        var h = CommandHandlers()
        let id = page.id, order = document.notebook.pages.map(\.id)
        if let m = PageArrangement.neighbourMove(id, later: false, in: order) {
            h.add(.movePageBefore, title: "Move Before Page \(m.passes)") { self.movePages([id], toGap: m.gap) }
        }
        if let m = PageArrangement.neighbourMove(id, later: true, in: order) {
            h.add(.movePageAfter, title: "Move After Page \(m.passes)") { self.movePages([id], toGap: m.gap) }
        }
        if order.count > 1 { h.add(.movePageTo) { moveToPage(id) } }
        if let send {
            h.add(.copyPageToNotebook) { send(id, false) }
            h.add(.movePageToNotebook, enabled: order.count > 1) { send(id, true) }
        }
        guard let changeTemplate, let requestDelete else { return h }
        h.add(.duplicatePage) { self.duplicatePages([id]) }
        h.add(.bookmarkPage, active: page.bookmark != nil) { self.toggleBookmarks([id]) }
        h.add(.changeTemplate) { changeTemplate(id) }
        h.add(.deletePage, enabled: order.count > 1) { requestDelete(id) }
        return h
    }
}

private extension View {
    func blueTextButton(_ text: MTextStyle) -> some View {
        buttonStyle(MPressStyle()).mText(text).foregroundStyle(DS.token.accentBlue).mHitOutset()
    }
}

extension View {
    /// The same B11 moves as VoiceOver custom actions on a thumbnail.
    func pageMoveAccessibilityActions(editor: EditorState, pageID: UUID, moveToPage: @escaping (UUID) -> Void) -> some View {
        accessibilityActions {
            let order = editor.document.notebook.pages.map(\.id)
            if let m = PageArrangement.neighbourMove(pageID, later: false, in: order) {
                Button("Move Before Page \(m.passes)") { editor.movePages([pageID], toGap: m.gap) }
            }
            if let m = PageArrangement.neighbourMove(pageID, later: true, in: order) {
                Button("Move After Page \(m.passes)") { editor.movePages([pageID], toGap: m.gap) }
            }
            if order.count > 1 { Button("Move to Page…") { moveToPage(pageID) } }
        }
    }

    /// B11 "Move to Page…": a number prompt for `pageID` (nil = hidden).
    func moveToPagePrompt(editor: EditorState, pageID: Binding<UUID?>) -> some View {
        modifier(MoveToPagePrompt(editor: editor, pageID: pageID))
    }
}

private struct MoveToPagePrompt: ViewModifier {
    let editor: EditorState
    @Binding var pageID: UUID?
    @State private var text = ""

    func body(content: Content) -> some View {
        let count = editor.document.notebook.pages.count
        content.alert("Move to Page", isPresented: Binding(get: { pageID != nil }, set: { if !$0 { pageID = nil } })) {
            TextField("Page number", text: $text)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
                .accessibilityIdentifier("moveToPageField")
                // Return (hardware keyboard) moves too, like the Move button.
                .onSubmit { move() }
            Button("Cancel", role: .cancel) { pageID = nil }
            Button("Move") { move() }.accessibilityIdentifier("moveToPageConfirm")
        } message: { Text("Enter a page number from 1 to \(count).") }
            .onChange(of: pageID) { _, _ in text = "" }
    }

    private func move() {
        defer { pageID = nil }
        guard let id = pageID, let n = Int(text.trimmingCharacters(in: .whitespaces)),
              let gap = PageArrangement.gap(moving: id, toPosition: n, in: editor.document.notebook.pages.map(\.id)) else { return }
        editor.movePages([id], toGap: gap)
    }
}

// MARK: - N4a page strip

/// Figma: N4a "Page strip" `135:13925`. Slides up from the page pill: "Page n of m", "Show all", the thumbnails
/// (76 × 95, current one ringed) and "Add" (a page with the last page's template). Tap jumps; drag reorders.
/// Thumbnails are lazy, so a 300-page PDF only renders what scrolls into view (B10).
struct PageStrip: View {
    let editor: EditorState
    let currentPageID: UUID?
    let jump: (UUID) -> Void
    let addPage: () -> Void
    let showAll: () -> Void
    var changeTemplate: ((UUID) -> Void)? = nil
    var requestDelete: ((UUID) -> Void)? = nil
    var goToPage: (() -> Void)? = nil
    @State private var dropGap: Int?
    @State private var moveTarget: UUID?

    private static let thumb = CGSize(width: 76, height: 95)
    private static let spacing: CGFloat = 12
    /// At the default text size.
    static let height: CGFloat = 173

    var body: some View {
        let pages = editor.document.notebook.pages
        let indices = Dictionary(uniqueKeysWithValues: pages.enumerated().map { ($1.id, $0) })
        let current = (currentPageID.flatMap { indices[$0] } ?? 0) + 1
        // Hugs short notebooks (Figma: 374 pt for three pages and Add); longer ones scroll inside 640 pt.
        let content = CGFloat(pages.count + 1) * Self.thumb.width + CGFloat(pages.count) * Self.spacing
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Page \(current) of \(pages.count)").mText(.calloutMedium).foregroundStyle(DS.token.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("pageStripTitle")
                Spacer()
                if let goToPage {
                    Button("Go to page…", action: goToPage).blueTextButton(.calloutMedium).accessibilityIdentifier("stripGoToPage")
                }
                // "Show all pages" reads better than "Show all" on its own; the visible text is unchanged.
                Button("Show all", action: showAll).blueTextButton(.calloutMedium).accessibilityIdentifier("showAllPagesButton")
                    .accessibilityLabel("Show all pages")
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: Self.spacing) {
                        ForEach(pages) { page in
                            let index = indices[page.id] ?? 0
                            cell(page, index: index, current: page.id == currentPageID)
                        }
                        addTile
                    }
                }
                .onChange(of: currentPageID, initial: true) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .center) }
                }
            }
            .frame(height: 117)
        }
        .padding(.horizontal, 17).padding(.top, 13).padding(.bottom, 15)
        .frame(width: min(content + 34, 640))
        .background(DS.token.surfaceRaised, in: RoundedRectangle(cornerRadius: DS.radius.popover))
        .overlay(RoundedRectangle(cornerRadius: DS.radius.popover).strokeBorder(DS.token.borderSubtle))
        .mElevation(.popover)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Page strip")
        .accessibilityIdentifier("pageNavigator")
        // Reading order: the title, Show all, the current page, the other pages, Add page (the current page
        // first, so VoiceOver finds your place in a long notebook without swiping through every page).
        .accessibilitySortPriority(1)
        .moveToPagePrompt(editor: editor, pageID: $moveTarget)
        #if DEBUG
        .overlay(alignment: .bottomLeading) { PageThumbnailProbe() }
        #endif
    }

    private func cell(_ page: PageInfo, index: Int, current: Bool) -> some View {
        Button { jump(page.id) } label: {
            VStack(spacing: 6) {
                PageThumbnail(page: page, editor: editor)
                    .frame(width: Self.thumb.width, height: Self.thumb.height)
                    .background(DS.token.surfacePaper)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(current ? DS.token.accentBlue : DS.token.borderSeparator,
                                                                            lineWidth: current ? 2 : 1))
                Text("\(index + 1)").mText(current ? .captionEmphasis : .caption).monospacedDigit()
                    .foregroundStyle(current ? DS.token.accentBlue : DS.token.textSecondary)
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(MPressStyle())
        .id(page.id)
        .accessibilityLabel("Page \(index + 1)")
        .accessibilityValue(AccessibilityLabelRule.value([current ? "Current page" : nil, page.bookmark != nil ? "Bookmarked" : nil]))
        .accessibilityHint("Opens the page. Reorder with the actions.")
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilitySortPriority(current ? 3 : 2)
        .accessibilityIdentifier("stripPage_\(index + 1)")
        .pageMoveAccessibilityActions(editor: editor, pageID: page.id) { moveTarget = $0 }
        .contextMenu {
            CommandMenuContent(layout: CommandMenus.page, handlers: editor.pageCommands(
                for: page, moveToPage: { moveTarget = $0 }, changeTemplate: changeTemplate, requestDelete: requestDelete,
                send: { editor.open(.sendPages([$0], moving: $1)) }))
        }
        .draggable(page.id.uuidString)
        .background(alignment: .top) { PageGhost(page: page).frame(width: Self.thumb.width, height: Self.thumb.height) }
        .modifier(dropsPages(before: index))
    }

    private func dropsPages(before index: Int) -> PageDropGap {
        PageDropGap(editor: editor, gap: index, target: $dropGap, lineHeight: Self.thumb.height, spacing: Self.spacing, lift: 10)
    }

    private var addTile: some View {
        let count = editor.document.notebook.pages.count
        return Button(action: addPage) {
            VStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 4).strokeBorder(DS.token.textTertiary, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .frame(width: Self.thumb.width, height: Self.thumb.height)
                    .overlay { Image(systemName: "plus").font(.system(size: 18, weight: .regular)).foregroundStyle(DS.token.textSecondary) }
                Text("Add").mText(.caption).foregroundStyle(DS.token.textSecondary)
            }.contentShape(Rectangle()).accessibilityElement(children: .combine)
        }
        .buttonStyle(MPressStyle())
        .accessibilityLabel("Add page").accessibilitySortPriority(0).accessibilityIdentifier("stripAddPage")
        .modifier(dropsPages(before: count))
    }
}

// MARK: - N4b all pages and T5 Manage pages

/// Figma: N4b "All pages" `135:17014` and T5 "Manage pages" `139:75639`. Full-screen grid: All pages / Bookmarked,
/// title and count, Select / Done; 180 × 226 thumbnails with the bookmark mark and the number; Add page. Select (or
/// the toolbar "Select") shows the ring and check, "n selected" and the action bar (Duplicate, Copy to, Move to,
/// Template, Bookmark, Export, Delete). The frame's Layout picker and template chip are left out until those features exist. Drag reorders with the insert line; dragging a selected
/// page moves the whole selection. Every drag also has the B11 menu path.
struct AllPagesView: View {
    let editor: EditorState
    let session: AppSession
    let currentPageID: UUID?
    /// Opens the page and closes the grid ("Done returns to the page").
    let jump: (UUID) -> Void
    let addPage: () -> Void
    let close: () -> Void

    private enum Filter: Hashable { case all, bookmarked }
    private struct PageSet: Identifiable { let ids: [UUID]; var moving = false; var id: String { "\(moving)" + ids.map(\.uuidString).joined() } }

    @State private var filter = Filter.all
    @State private var selecting = false
    @State private var selected: Set<UUID> = []
    @State private var dropGap: Int?
    @State private var confirmingDelete: [UUID]?
    @State private var templateFor: PageSet?
    @State private var exportFor: PageSet?
    @State private var sending: PageSet?
    @State private var moveTarget: UUID?
    /// The action bar's, so the toast sits above it.
    @State private var barHeight: CGFloat = 0

    @Environment(\.mWindowButtons) private var windowButtons

    private static let card = CGSize(width: 180, height: 226)
    private static let columnSpacing: CGFloat = 28

    private var notebook: Notebook { editor.document.notebook }
    private var order: [UUID] { notebook.pages.map(\.id) }
    private var shownPages: [PageInfo] { filter == .bookmarked ? notebook.bookmarkedPages : notebook.pages }
    private var allSelected: Bool { !shownPages.isEmpty && shownPages.allSatisfy { selected.contains($0.id) } }
    private var selection: [UUID] { PageArrangement.inOrder(selected, order) }

    var body: some View {
        VStack(spacing: 0) {
            header
            grid
        }
        .background(DS.token.surfaceWindow)
        .overlay(alignment: .bottom) { bottomBar }
        .mToast(editor.noticeToast(undo: "allPagesUndoButton", "allPagesNotice"), bottom: selecting ? 32 + barHeight : 20) { editor.notice = nil }
        .onChange(of: order) { _, ids in selected.formIntersection(ids) }
        .onChange(of: confirmingDelete != nil) { _, asks in if asks { session.dropPassingNotices() } }
        .moveToPagePrompt(editor: editor, pageID: $moveTarget)
        .alert(deleteTitle, isPresented: Binding(get: { confirmingDelete != nil }, set: { if !$0 { confirmingDelete = nil } })) {
            Button("Cancel", role: .cancel) { confirmingDelete = nil }
            Button("Delete", role: .destructive) {
                if let ids = confirmingDelete { editor.deletePages(ids); setSelecting(false) }
                confirmingDelete = nil
            }.accessibilityIdentifier("confirmDeletePages")
        } message: { Text("You can undo this, or restore \((confirmingDelete?.count ?? 1) == 1 ? "it" : "them") later from Deleted Pages.") }
        .sheet(item: $templateFor) { set in
            ChangeTemplateView(editor: editor, pageIDs: set.ids).windowSheet()
        }
        .sheet(item: $sending) { set in
            SendPagesSheet(editor: editor, session: session, pageIDs: set.ids, moving: set.moving) { if selecting { setSelecting(false) } }.windowSheet()
        }
        .sheet(item: $exportFor) { set in
            ExportView(session: session, notebookID: notebook.id, currentPageID: nil, pageIDs: set.ids).windowSheet()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("allPages")
        #if DEBUG
        .overlay(alignment: .bottomLeading) { PageThumbnailProbe() }
        #endif
    }

    private func sendPages(_ ids: [UUID], moving: Bool) { if editor.commitText() { sending = PageSet(ids: ids, moving: moving) } }

    private var deleteTitle: String {
        let n = confirmingDelete?.count ?? 1
        return n == 1 ? "Delete this page?" : "Delete \(n) pages?"
    }

    // MARK: Header (Figma `135:17019`)

    private var header: some View {
        ZStack {
            HStack {
                MSegmented(items: [.init(id: Filter.all, title: "All pages", identifier: "allPagesFilterAll"),
                                   .init(id: Filter.bookmarked, title: "Bookmarked", identifier: "allPagesFilterBookmarked")],
                           selection: $filter)
                if selecting {
                    Button(allSelected ? "Deselect All" : "Select All") { selected = allSelected ? [] : Set(shownPages.map(\.id)) }
                        .blueTextButton(.bodyMedium).padding(.leading, 12).disabled(shownPages.isEmpty)
                        .accessibilityIdentifier("allPagesSelectAll")
                }
                Spacer()
                HStack(spacing: 16) {
                    if selecting {
                        Text(selected.count == 1 ? "1 selected" : "\(selected.count) selected").mText(.callout)
                            .foregroundStyle(DS.token.textSecondary).monospacedDigit()
                            .accessibilityIdentifier("allPagesSelectionCount")
                        Button("Cancel") { setSelecting(false) }
                            #if os(iOS)
                            .blueTextButton(.bodyMedium).padding(.horizontal, 16)
                            #else
                            .buttonStyle(.mPrimary)
                            #endif
                            .accessibilityIdentifier("allPagesSelectDone")
                    } else {
                        Button("Select") { setSelecting(true) }.blueTextButton(.bodyMedium).accessibilityIdentifier("managePagesSelect")
                        Button("Done", action: close).blueTextButton(.bodyMedium).accessibilityIdentifier("allPagesDone")
                    }
                }
            }
            VStack(spacing: 0) {
                Text(notebook.title.isEmpty ? "Untitled" : notebook.title).mText(.bodyMedium).foregroundStyle(DS.token.textPrimary).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Text(pageCountText(notebook.pages.count)).mText(.caption)
                    .foregroundStyle(DS.token.textSecondary).monospacedDigit().accessibilityIdentifier("allPagesCount")
            }
            .frame(maxWidth: 360)
            #if DEBUG
            PageOrderProbe(order: order).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            #endif
        }
        .padding(.leading, windowButtons).padding(.horizontal, 20).frame(height: selecting ? 61 : 57)
        .overlay(alignment: .bottom) { DS.token.borderSubtle.frame(height: 1) }
    }

    // MARK: Grid (Figma `135:17041`)

    private var grid: some View {
        let numbers = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        let shown = shownPages
        return ScrollView {
            if shown.isEmpty {
                Text("No bookmarked pages. Bookmark a page from its menu or the action bar.").mText(.callout)
                    .foregroundStyle(DS.token.textSecondary).padding(.top, 60).accessibilityIdentifier("allPagesEmpty")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.card.width, maximum: Self.card.width), spacing: Self.columnSpacing)],
                      alignment: .leading, spacing: 24) {
                ForEach(shown) { page in cell(page, index: numbers[page.id] ?? 0) }
                if filter == .all { addTile }
            }
            .padding(.horizontal, 40).padding(.top, 28).padding(.bottom, selecting ? 120 : 28)
        }
    }

    private func cell(_ page: PageInfo, index: Int) -> some View {
        let isSelected = selecting && selected.contains(page.id)
        let current = page.id == currentPageID
        let size = page.fitted(in: Self.card)
        #if os(iOS)
        let showCurrentRing = current && !isSelected
        #else
        let showCurrentRing = false
        #endif
        return Button { tap(page.id) } label: {
            VStack(spacing: 10) {
                PageThumbnail(page: page, editor: editor)
                    .frame(width: size.width, height: size.height)
                    .background(DS.token.surfacePaper)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(DS.token.borderSeparator))
                    .mElevation(.card)
                    .background(alignment: .bottom) {
                        if showCurrentRing {
                            RoundedRectangle(cornerRadius: 6).fill(DS.token.accentBlue).offset(y: 3)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if page.bookmark != nil, !isSelected {
                            Image(systemName: "bookmark.fill").font(.system(size: 15)).foregroundStyle(DS.token.accentBlue)
                                .padding(.top, 8).padding(.trailing, 10).accessibilityHidden(true)
                        }
                    }
                    .overlay {
                        if isSelected { RoundedRectangle(cornerRadius: DS.radius.tool).strokeBorder(DS.token.accentBlue, lineWidth: 3).padding(-3) }
                    }
                    .overlay(alignment: .topTrailing) { if isSelected { MSelectBadge(selected: true).scaleEffect(26 / 24).padding(8) } }
                    .frame(width: Self.card.width, height: Self.card.height)
                Text("\(index + 1)").mText(current ? .calloutMedium : .callout).monospacedDigit()
                    .foregroundStyle(current ? DS.token.accentBlue : DS.token.textSecondary)
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(MPressStyle())
        .accessibilityLabel("Page \(index + 1)")
        .accessibilityValue(AccessibilityLabelRule.value([current ? "Current page" : nil, page.bookmark != nil ? "Bookmarked" : nil]))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(selecting ? "Selects or deselects the page." : "Opens the page.")
        .accessibilityIdentifier("pageThumb_\(index + 1)")
        .pageMoveAccessibilityActions(editor: editor, pageID: page.id) { moveTarget = $0 }
        .contextMenu { pageMenu(page) }
        .draggable(page.id.uuidString)
        .background(alignment: .top) {
            PageGhost(page: page).frame(width: size.width, height: size.height).frame(width: Self.card.width, height: Self.card.height)
        }
        .modifier(dropsPages(before: index))
    }

    private func dropsPages(before index: Int) -> PageDropGap {
        PageDropGap(editor: editor, gap: index, selection: selecting ? selected : [], target: $dropGap,
                    lineHeight: Self.card.height, spacing: Self.columnSpacing, lift: 14)
    }

    private var addTile: some View {
        let count = notebook.pages.count
        return Button(action: addPage) {
            VStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 6).strokeBorder(DS.token.textTertiary, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    .frame(width: Self.card.width, height: Self.card.height)
                    .overlay {
                        VStack(spacing: 6) {
                            Image(systemName: "plus").font(.system(size: 22))
                            Text("Add page").mText(.callout)
                        }.foregroundStyle(DS.token.textSecondary)
                    }
                Text(" ").mText(.callout).accessibilityHidden(true)
            }.contentShape(Rectangle()).accessibilityElement(children: .combine)
        }
        .buttonStyle(MPressStyle())
        .accessibilityLabel("Add page").accessibilityIdentifier("allPagesAddPage")
        .modifier(dropsPages(before: count))
    }

    private func pageMenu(_ page: PageInfo) -> some View {
        CommandMenuContent(layout: CommandMenus.page, handlers: editor.pageCommands(
            for: page, moveToPage: { moveTarget = $0 }, changeTemplate: { templateFor = PageSet(ids: [$0]) },
            requestDelete: { confirmingDelete = [$0] }, send: { sendPages([$0], moving: $1) }))
    }

    // MARK: Selection and the action bar (Figma `139:75695`)

    private func tap(_ id: UUID) {
        guard selecting else { jump(id); return }
        if !selected.insert(id).inserted { selected.remove(id) }
    }

    private func setSelecting(_ on: Bool) {
        withAnimation(DS.motion.quick) { selecting = on; selected = [] }
    }

    @ViewBuilder private var bottomBar: some View {
        Group {
            if selecting {
                let ids = selection
                let none = ids.isEmpty
                let bookmarkOn = PageArrangement.bookmarkTurnsOn(notebook.pages.filter { selected.contains($0.id) })
                MActionBar(items: [
                    .init(id: "duplicate", title: "Duplicate", symbol: "plus.square.on.square", enabled: !none) { editor.duplicatePages(ids) },
                    .init(id: "copyTo", title: "Copy to…", symbol: "doc.on.doc", enabled: !none) { sendPages(ids, moving: false) },
                    .init(id: "moveTo", title: "Move to…", symbol: "arrow.right.doc.on.clipboard",
                          enabled: PageArrangement.canDelete(selected, from: order)) { sendPages(ids, moving: true) },
                    .init(id: "template", title: "Template", symbol: "rectangle.split.2x1", enabled: !none) { templateFor = PageSet(ids: ids) },
                    .init(id: "bookmark", title: none || bookmarkOn ? "Bookmark" : "Unbookmark", symbol: none || bookmarkOn ? "bookmark" : "bookmark.slash",
                          enabled: !none) { editor.toggleBookmarks(ids) },
                    .init(id: "export", title: "Export", symbol: "square.and.arrow.down", enabled: !none) {
                        if editor.commitText() { exportFor = PageSet(ids: ids) }
                    },
                    .init(id: "delete", title: "Delete", symbol: "trash", destructive: true,
                          enabled: PageArrangement.canDelete(selected, from: order)) { confirmingDelete = ids },
                ])
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight = $0 }
                .transition(DS.motion.slide(.bottom))
            }
        }
        .padding(.bottom, 20).padding(.horizontal, 16)
    }
}

/// "Rotate Page" for one page. One undo step each.
struct RotatePageItems: View {
    let editor: EditorState
    let pageID: UUID
    var body: some View {
        Button("Rotate Right", systemImage: "rotate.right") { editor.rotatePages([pageID], clockwise: true) }
            .accessibilityIdentifier("rotateClockwiseButton")
        Button("Rotate Left", systemImage: "rotate.left") { editor.rotatePages([pageID], clockwise: false) }
            .accessibilityIdentifier("rotateCounterclockwiseButton")
    }
}

/// Holds a thumbnail's place in the list while the system lifts the thumbnail itself for a menu or a drag. Otherwise it is
/// covered.
struct PageGhost: View {
    let page: PageInfo
    var body: some View {
        Rectangle().fill(page.paper.backgroundColor.swiftUIColor)
            .overlay(Rectangle().strokeBorder(DS.token.borderSeparator))
            .opacity(0.45).padding(1).accessibilityHidden(true)
    }
}

/// The thumbnails on screen, for a drag: the system draws the preview at once, before a thumbnail of its own could load.
@MainActor @Observable
final class PagePreviews { var shown: [UUID: CGImage] = [:] }

/// A page under the finger while it is dragged to another place.
struct PageDragPreview: View {
    let page: PageInfo
    let pictures: PagePreviews
    let size: CGSize
    var body: some View {
        Rectangle().fill(page.paper.backgroundColor.swiftUIColor)
            .overlay { if let picture = pictures.shown[page.id] { Image(decorative: picture, scale: 1).resizable().scaledToFit() } }
            .frame(width: size.width * 0.85, height: size.height * 0.85)
            .overlay(Rectangle().strokeBorder(DS.token.borderSeparator))
    }
}

struct PageThumbnail: View {
    let page: PageInfo
    let editor: EditorState
    /// Told the picture when it is there, and nil when the thumbnail goes off the screen.
    var loaded: ((CGImage?) -> Void)? = nil
    @State private var image: CGImage?
    private struct ThumbKey: Hashable {
        let id: UUID
        let modifiedAt: Date
        let pageRevision: UInt64
    }
    var body: some View {
        let rev = editor.document.pageRevision(for: page.id)
        Group { if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() } else { Rectangle().fill(page.paper.backgroundColor.swiftUIColor) } }
            .task(id: ThumbKey(id: page.id, modifiedAt: page.modifiedAt, pageRevision: rev)) {
                do {
                    #if DEBUG
                    PageThumbnailProbe.count()
                    #endif
                    // Decode without polluting NotebookDocument's in-memory page cache when browsing All Pages.
                    let content = try await editor.document.loadContentForThumbnail(for: page.id)
                    try Task.checkCancellation()
                    let result = await ThumbnailCache.shared.image(page: page, content: content, pdfURL: page.pdfBacking.map { editor.document.assetURL($0.assetID) }, assetsURL: editor.document.assetURL(""), key: "\(page.id)-\(page.modifiedAt.timeIntervalSinceReferenceDate)-\(rev)")
                    if !Task.isCancelled { image = result.image; loaded?(result.image) }
                } catch {
                    if !Task.isCancelled, editor.document.notebook.pages.contains(where: { $0.id == page.id }) { editor.errorMessage = error.localizedDescription }
                }
            }
            .onDisappear { image = nil; loaded?(nil) }
    }
}
