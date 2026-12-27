import MarginCore
import SwiftUI

/// Document search as a sidebar (ref 089/090): header, search field, Notes / Bookmarks selector, results list.
/// Same search backend as `NotebookSearch` (the iOS top bar); results jump to the exact spot on the page.
struct DocumentSearchSidebar: View {
    @Bindable var editor: EditorState
    let session: AppSession
    let dismiss: () -> Void
    @State private var matches = NotebookMatches()
    @State private var scope = 0
    @FocusState private var focused: Bool
    @Environment(\.mStroke) private var stroke

    /// Shared with the find bar, so a resize keeps what was typed.
    private var query: String { editor.find.query }
    /// The Notes scope hides bookmark titles; the Bookmarks scope shows only them.
    private var shown: [(offset: Int, hit: SearchHit)] {
        Array(matches.hits.enumerated()).filter { (scope == 1) == ($0.element.source == .bookmark) }.map { (offset: $0.offset, hit: $0.element) }
    }

    var body: some View {
        VStack(spacing: 0) {
            DSSidebarHeader(title: "Search", close: { editor.searchHit = nil; dismiss() }, closeLabel: "Close search") {
                Button("Clear Search", systemImage: "xmark.circle") { editor.find.query = "" }.disabled(query.isEmpty)
            }.padding(.top, DS.metric.navigatorHeaderTop)
            field.padding(.horizontal, DS.metric.navigatorInset).padding(.top, DS.space.sm)
            scopePicker.padding(.horizontal, DS.metric.navigatorInset).padding(.top, DS.space.md).padding(.bottom, DS.space.md)
            if query.isEmpty {
                WSEmpty(symbol: "magnifyingglass", title: "Search this notebook",
                             message: "Handwriting, typed text, PDF text and bookmarks.").padding(.horizontal, DS.space.lg)
                Spacer(minLength: 0)
            } else if shown.isEmpty {
                // Ref 089: "No Results Found" in the empty state's place. The search-failure message keeps its own line.
                if let error = matches.error {
                    Text(error).mText(.callout).foregroundStyle(DS.token.textSecondary).padding(.top, DS.space.xl)
                        .accessibilityIdentifier("searchNoResults")
                } else {
                    WSEmpty(symbol: "magnifyingglass", title: "No results",
                                 message: scope == 1 ? "No bookmarks match “\(query)”." : "Nothing in this notebook matches “\(query)”.")
                        .padding(.horizontal, DS.space.lg).accessibilityElement(children: .combine).accessibilityIdentifier("searchNoResults")
                }
                Spacer(minLength: 0)
            } else {
                results
                footer
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(DS.token.surfaceSidebar)
            .onAppear { focused = true }
            // ⌘F again while open: take focus back.
            .onChange(of: editor.findFocusRequest) { _, _ in focused = true }
            // Its highlight goes with it (resize to the find bar, tab switch, close).
            .onDisappear { editor.clearFindMatches() }
            .task(id: "\(query)-\(session.shared.searchState)") { _ = await matches.search(in: editor, session: session) }
    }

    private var field: some View {
        HStack(spacing: DS.space.sm) {
            Image(systemName: "magnifyingglass").font(.system(size: DS.metric.smallGlyph)).foregroundStyle(DS.token.textPrimary)
            TextField("Search", text: $editor.find.query).textFieldStyle(.plain).mText(.callout).focused($focused)
                .accessibilityIdentifier("notebookSearchField")
            if !query.isEmpty {
                Button { editor.find.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(DS.token.textPrimary) }
                    .buttonStyle(.plain).accessibilityLabel("Clear search text")
            }
        }.padding(.horizontal, DS.space.sm).frame(height: DS.metric.sidebarSearchField)
            .background(DS.token.surfaceRaised, in: Capsule())
            .overlay { Capsule().strokeBorder(focused ? DS.token.accentFill.opacity(0.55) : DS.token.borderSeparator, lineWidth: focused ? stroke.focusRingWidth : stroke.hairlineWidth) }
    }

    private var scopePicker: some View {
        MSegmented(["Notes", "Bookmarks"], selection: $scope, fillsWidth: true)
    }

    private var results: some View {
        ScrollView {
            LazyVStack(spacing: DS.space.xxs) {
                ForEach(shown, id: \.offset) { item in
                    let page = editor.pageIndex(of: item.hit.pageID)
                    Button { matches.select(item.offset, in: editor) } label: {
                        HStack(alignment: .top, spacing: DS.space.sm) {
                            VStack(alignment: .leading, spacing: DS.space.xxs) {
                                if let page { Text("Page \(page + 1)").mText(.caption).foregroundStyle(DS.token.textSecondary) }
                                Text(item.hit.snippet).mText(.callout).lineLimit(3).multilineTextAlignment(.leading)
                                if item.hit.isSimilar { SimilarMatchLabel() }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            // Page preview at the trailing edge of a page hit (ref 090).
                            if let page { PageThumbnail(page: editor.document.notebook.pages[page], editor: editor).frame(width: DS.metric.searchThumbnail, height: DS.metric.searchThumbnail).clipped() }
                        }.padding(.horizontal, DS.space.md).padding(.vertical, DS.space.sm)
                            .background(item.offset == matches.selected ? DS.token.controlSelected : .clear, in: RoundedRectangle(cornerRadius: DS.radius.tool))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.padding(.horizontal, DS.space.sm)
        }
    }

    private var footer: some View {
        HStack {
            Text(matches.countText).mText(.caption).monospacedDigit()
                .foregroundStyle(DS.token.textSecondary)
            Spacer()
            DSToolbarIconButton(symbol: "chevron.up", label: "Previous match", small: true) { move(-1) }
            DSToolbarIconButton(symbol: "chevron.down", label: "Next match", small: true) { move(1) }
        }.padding(.horizontal, DS.metric.navigatorInset).frame(height: DS.metric.header)
    }

    private func move(_ delta: Int) {
        guard !matches.hits.isEmpty else { return }
        matches.move(delta, in: editor)
        AccessibilityNotification.Announcement(matches.announcement(in: editor)).post()
    }
}
