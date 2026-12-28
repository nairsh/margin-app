import MarginCore
import SwiftUI

typealias RunAfterDismiss = (@escaping () -> Void) -> Void

/// Runs `action` after the popover has gone, so a sheet an action opens never races the popover's dismissal.
struct PopoverDismissing<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    @ViewBuilder var content: (_ run: @escaping RunAfterDismiss) -> Content
    var body: some View {
        content { action in
            dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { action() }
        }
    }
}

#if os(macOS)
/// Which top-bar popover is open on the Mac editor (ref 085, 087, 088).
enum EditorPopover { case addPage, share, more }

/// Row that opens a menu, in the popover's row style (ref 088 "Rotate Page").
struct DSMenuRow<Items: View>: View {
    let title: String
    var symbol: String?
    @ViewBuilder var items: () -> Items
    var body: some View {
        MMenu(content: items) {
            HStack(spacing: DS.space.sm) {
                if let symbol { Image(systemName: symbol).font(.system(size: DS.metric.smallGlyph)).frame(width: DS.metric.sidebarGlyph) }
                Text(title).mText(.macBody)
                Spacer(minLength: DS.space.sm)
                Image(systemName: "chevron.right").mText(.macCaption).foregroundStyle(DS.token.textSecondary)
            }.foregroundStyle(DS.token.textPrimary).padding(.horizontal, DS.space.md).frame(maxWidth: .infinity, minHeight: DS.metric.compactRow, alignment: .leading)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

// MARK: - Add page (ref 085)

struct AddPagePopover: View {
    enum Position: Int, CaseIterable { case before, after, last
        var label: String { ["Before", "After", "Last Page"][rawValue] }
    }
    let currentPaper: PaperStyle
    /// The notebook's own template, so "Squared Paper" keeps the notebook's paper colour even on a cover page.
    let basePaper: PaperStyle
    let size: PageSize
    let add: (Position, PaperStyle) -> Void
    let moreTemplates: (Position) -> Void
    let insertImage: () -> Void
    let importPDF: () -> Void
    /// nil without a camera.
    let scan: (() -> Void)?
    @State private var position = Position.after

    private var recents: [(title: String, paper: PaperStyle)] {
        [("Current Template", currentPaper),
         ("Squared Paper", PaperStyle(pattern: .grid, spacing: 24, lineColor: basePaper.lineColor, backgroundColor: basePaper.backgroundColor)),
         ("Blank", PaperStyle(pattern: .blank, spacing: currentPaper.spacing, lineColor: currentPaper.lineColor, backgroundColor: .white))]
    }

    var body: some View {
        PopoverDismissing { run in
            DSPopoverSurface(title: "Add Page", width: DS.metric.addPagePanelWidth) {
                VStack(alignment: .leading, spacing: DS.space.md) {
                    MSegmented(items: Position.allCases.map { .init(id: $0, title: $0.label) }, selection: $position, fillsWidth: true)
                        .accessibilityIdentifier("addPagePosition")
                    VStack(alignment: .leading, spacing: DS.space.xxs) {
                        Text("Recent templates").mText(.macBodyEmphasised).padding(.horizontal, DS.space.sm)
                        Text("New pages keep this page's size.")
                            .mText(.macCaption).foregroundStyle(DS.token.textSecondary).padding(.horizontal, DS.space.sm)
                    }
                    HStack(alignment: .top, spacing: DS.space.md) {
                        ForEach(Array(recents.enumerated()), id: \.offset) { index, item in
                            Button { run { add(position, item.paper) } } label: {
                                VStack(spacing: DS.space.sm) {
                                    PaperPreview(paper: item.paper, size: size)
                                        .frame(width: DS.metric.recentTemplate.width, height: DS.metric.recentTemplate.height)
                                        .dsShadow(DS.shadow.paper)
                                    Text(item.title).mText(.macCaption).foregroundStyle(DS.token.textPrimary)
                                }.frame(maxWidth: .infinity)
                            }.buttonStyle(.plain).accessibilityIdentifier("addPageRecent\(index)")
                        }
                    }
                    DSRowGroup {
                        DSActionRow(title: "More from Templates…", symbol: "doc", height: DS.metric.templateRow) { run { moreTemplates(position) } }
                            .accessibilityIdentifier("newPageTemplateButton")
                        DSActionRow(title: "Image", symbol: "photo", height: 42) { run { insertImage() } }
                        DSActionRow(title: "Import", symbol: "square.and.arrow.down", height: 42) { run { importPDF() } }
                            .accessibilityIdentifier("insertPDFButton")
                        if let scan {
                            DSActionRow(title: "Scan", symbol: "doc.viewfinder", height: 42) { run { scan() } }
                                .accessibilityIdentifier("scanPagesButton")
                        }
                    }
                }
            }
        }
    }
}

#endif

#if os(iOS)
/// Figma: B10 Go to page, 139:98103. Page numbers are one-based in the controls.
struct GoToPagePopover: View {
    let editor: EditorState
    let currentPage: Int
    let toggleBookmark: () -> Void
    let showBookmarks: () -> Void
    @State private var pageText = ""
    /// Go was pressed with something that isn't a page here.
    @State private var isInvalid = false
    @FocusState private var fieldFocused: Bool
    /// The table of contents' rows that lead to a page, with its number.
    @State private var outline: [(entry: PageOutlineEntry, number: Int)] = []

    private var pages: [PageInfo] { editor.document.notebook.pages }
    private var candidate: Int {
        validPage ?? currentPage
    }
    private var validPage: Int? {
        guard let number = Int(pageText.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...max(1, pages.count)).contains(number), !pages.isEmpty else { return nil }
        return number
    }

    var body: some View {
        PopoverDismissing { run in
            VStack(alignment: .leading, spacing: 10) {
                field {
                    if let validPage { run { jump(to: validPage) } } else {
                        isInvalid = true
                        AccessibilityNotification.Announcement(invalidText).post()
                        DispatchQueue.main.async { fieldFocused = true }   // Return takes the focus away
                    }
                }
                if pages.count > 1 {
                    PageScrubber(page: candidate, count: pages.count) { number in
                        pageText = String(number)
                    } commit: { number in
                        run { jump(to: number) }
                    }
                }
                if !outline.isEmpty {
                    Text("Outline").mText(.sectionLabel).foregroundStyle(DS.token.textSecondary)
                        .accessibilityAddTraits(.isHeader)
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(outline, id: \.entry.id) { item in
                                outlineRow(item.entry, number: item.number) { run { jump(to: item.number) } }
                            }
                        }
                    }
                    .frame(height: min(340, CGFloat(outline.count) * 50 - 10))
                    .scrollBounceBehavior(.basedOnSize)
                }
                let count = pages.count { $0.bookmark != nil }
                let bookmarked = pages.indices.contains(currentPage - 1) && pages[currentPage - 1].bookmark != nil
                Button(action: toggleBookmark) {
                    row(bookmarked ? "Remove Bookmark from Page \(currentPage)" : "Bookmark Page \(currentPage)", symbol: bookmarked ? "bookmark.fill" : "bookmark")
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("goToPageToggleBookmark")
                if count > 0 {
                    Button { run(showBookmarks) } label: {
                        row("Bookmarks (\(count))", trailing: "›")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("goToPageBookmarks")
                } else {
                    Text("No bookmarks yet").mText(.callout).foregroundStyle(DS.token.textSecondary)
                        .padding(.horizontal, 10).frame(height: 28)
                        .accessibilityIdentifier("goToPageNoBookmarks")
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 14)
            .padding(.bottom, 10)
            .frame(width: 340)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("goToPagePopover")
            .presentationBackground(DS.token.surfaceRaised)
            .onAppear { pageText = String(currentPage) }
            .task(id: pages.map(\.id)) { await loadOutline() }
        }
    }

    private var invalidText: String { pages.count > 1 ? "Enter a page from 1 to \(pages.count)." : "This document has one page." }

    private func field(submit: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Go to page").mText(.sectionLabel).foregroundStyle(DS.token.textSecondary).accessibilityHidden(true)
            HStack(spacing: 8) {
                TextField("Go to page", text: $pageText)
                    .textFieldStyle(.plain)
                    .keyboardType(.numbersAndPunctuation)
                    .submitLabel(.go)
                    .focused($fieldFocused)
                    .onSubmit(submit)
                    .accessibilityIdentifier("goToPageField")
                    // The number there is the page on screen: typing replaces it. After the tap has placed the cursor.
                    .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
                        guard let field = note.object as? UITextField, field.text == pageText else { return }
                        DispatchQueue.main.async { field.selectAll(nil) }
                    }
                    .onChange(of: pageText) { isInvalid = false }
                    .mText(.body)
                    .foregroundStyle(DS.token.textPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                    .background(DS.token.surfaceWindow, in: RoundedRectangle(cornerRadius: DS.radius.button))
                    .overlay {
                        RoundedRectangle(cornerRadius: DS.radius.button)
                            .strokeBorder(isInvalid ? DS.token.accentRed : DS.token.accentBlue, lineWidth: 2)
                            .allowsHitTesting(false)
                    }
                Text("of \(pages.count)").mText(.callout).foregroundStyle(DS.token.textSecondary)
                    .fixedSize()
                    .accessibilityIdentifier("goToPageCount")
                Button("Go", action: submit).buttonStyle(.mPrimary).fixedSize()
                    .accessibilityIdentifier("goToPageSubmit")
            }
            if isInvalid {
                Text(invalidText).mText(.footnote).foregroundStyle(DS.token.accentRed)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("goToPageError")
            }
        }
    }

    private func outlineRow(_ entry: PageOutlineEntry, number: Int, action: @escaping () -> Void) -> some View {
        let selected = number == currentPage
        return Button(action: action) {
            row(entry.title, trailing: number.formatted(), indent: CGFloat(min(entry.depth, 5)) * 12,
                selected: selected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("goToPageOutline_\(entry.title)")
    }

    private func row(_ title: String, trailing: String = "", symbol: String? = nil, indent: CGFloat = 0, selected: Bool = false) -> some View {
        HStack(spacing: 8) {
            Text(title).mText(selected ? .bodyMedium : .body).foregroundStyle(DS.token.textPrimary)
                .lineLimit(1).padding(.leading, indent)
            Spacer(minLength: 0)
            if let symbol { Image(systemName: symbol).mText(.callout).foregroundStyle(DS.token.accentBlue).accessibilityHidden(true) }
            else { Text(trailing).mText(.callout).foregroundStyle(DS.token.textSecondary) }
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(selected ? DS.token.controlSelected : .clear, in: RoundedRectangle(cornerRadius: DS.radius.row))
        .contentShape(Rectangle())
    }

    private func jump(to number: Int) {
        let index = number - 1
        guard pages.indices.contains(index), editor.commitText() else { return }
        editor.scrollRequest = pages[index].id
    }

    private func loadOutline() async {
        outline = []
        let entries = await PageOutlineEntry.load(from: editor.document)
        guard !Task.isCancelled else { return }
        outline = entries.compactMap { entry in editor.pageIndex(of: entry.pageID).map { (entry, $0 + 1) } }
    }
}

private struct PageScrubber: View {
    let page: Int
    let count: Int
    let preview: (Int) -> Void
    let commit: (Int) -> Void

    var body: some View {
        GeometryReader { proxy in
            let thumbInset: CGFloat = 10
            let travel = max(1, proxy.size.width - 2 * thumbInset)
            let x = thumbInset + travel * CGFloat(page - 1) / CGFloat(count - 1)
            ZStack(alignment: .leading) {
                Capsule().fill(DS.token.controlActive).frame(height: 6)
                Capsule().fill(DS.token.accentBlue).frame(width: x, height: 6)
                Circle().fill(DS.token.textOnAccent).frame(width: 20, height: 20)
                    .overlay(Circle().strokeBorder(DS.token.borderSeparator, lineWidth: 1))
                    .dsShadow(DS.shadow.paper)
                    .position(x: x, y: proxy.size.height / 2)
            }
            .mHitOutset()
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { preview(number(at: $0.location.x, inset: thumbInset, travel: travel)) }
                .onEnded { commit(number(at: $0.location.x, inset: thumbInset, travel: travel)) })
        }
        .frame(height: 26)
        .accessibilityRepresentation {
            Slider(value: Binding(get: { Double(page) }, set: { commit(Int($0.rounded())) }),
                   in: 1...Double(count), step: 1) {
                Text("Page scrubber")
            }
            .accessibilityValue("Page \(page) of \(count)")
            .accessibilityIdentifier("goToPageScrubber")
        }
    }

    private func number(at x: CGFloat, inset: CGFloat, travel: CGFloat) -> Int {
        let fraction = min(1, max(0, (x - inset) / travel))
        return 1 + Int((fraction * CGFloat(count - 1)).rounded())
    }
}
#endif
