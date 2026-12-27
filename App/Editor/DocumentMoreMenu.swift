import MarginCore
import SwiftUI

// Figma: 135:19184 (N10 Document menu)

#if os(iOS)
/// The iPad's "…" menu: a 300 pt card with the canonical N10 groups above the extra editor items. `EditorView`
/// fills it in, so this file holds no editing logic.
struct DocumentMoreMenu<Extra: View, Debug: View>: View {
    var title: String
    /// "University › Semester 1 › Mathematik" (where the document lives).
    var path: String
    /// "3 pages · Edited today, 14:02".
    var detail: String
    var isPDF: Bool
    /// The document commands the library registered (rename, move, duplicate, favorites, …).
    var commands: CommandHandlers
    /// N10 "Bookmarks": opens the page navigator on its Bookmarks tab.
    var bookmarks: () -> Void
    var bookmarkCount: Int
    /// Zoom: Fit width = the editor's 100 %; Fit page fits the whole page in the window.
    var fitPage: () -> Void
    var fitWidth: () -> Void
    /// "Customize Toolbar…" opens the N9 sheet.
    var customizeToolbar: () -> Void
    var sharePageImage: (() -> Void)?
    /// The page and notebook actions the old system menu kept (flashcards, AI, recordings, deleted pages, …).
    @ViewBuilder var extraItems: Extra
    /// Debug builds only: UI-test rows drawn above the header, so a test never has to scroll the menu for them.
    @ViewBuilder var debugItems: Debug
    @AppStorage(Prefs.pageDirection) private var pageDirection
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Large text needs more of the screen; the popover shrinks to what there is.
        MMenuPanel(width: 300, maxHeight: typeSize.isAccessibilitySize ? 900 : 584, identifier: "documentMoreMenu") { rows }
            .presentationCompactAdaptation(horizontal: .sheet, vertical: .popover)
    }

    @ViewBuilder private var rows: some View {
        debugItems
        header
        separator
        commandGroup(CommandMenus.documentMore[0])
        separator
        OpenMenu { zoomRow($0) }
        OpenMenu { directionRow($0) }
        commandGroup(CommandMenus.documentMore[1])
        bookmarksRow
        separator
        commandGroup(CommandMenus.documentMore[2])
        separator
        commandGroup(CommandMenus.documentMore[3])
        separator
        Button("Customize Toolbar…", systemImage: "slider.horizontal.3", action: customizeToolbar)
            .accessibilityIdentifier("customizeToolbarMenuItem")
        if let sharePageImage {
            Button("Share Page as Image", systemImage: "photo", action: sharePageImage)
                .accessibilityIdentifier("sharePageAsImageButton")
        }
        extraItems
        Color.clear.frame(height: 6)
    }

    private var separator: some View {
        Rectangle().fill(DS.token.borderSubtle).frame(height: 1).padding(.horizontal, 1).accessibilityHidden(true)
    }

    // MARK: Header (Figma Info `135:19185`)

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if isPDF {
                    Image(systemName: "doc.richtext").font(.system(size: 18))
                } else {
                    Image("DocumentMenuNotebook")
                }
            }
            .foregroundStyle(DS.token.textSecondary)
            .frame(width: 22, height: 22)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).mText(.headlineSmall).foregroundStyle(DS.token.textPrimary).lineLimit(1)
                if !path.isEmpty {
                    Text(path).mText(.caption).foregroundStyle(DS.token.textSecondary).lineLimit(1).truncationMode(.middle)
                }
                Text(detail).mText(.caption).foregroundStyle(DS.token.textTertiary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 12)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("documentMoreHeader")
    }

    // MARK: N10 view rows

    /// N10 "Zoom" row: Fit width = the editor's 100 %; Fit page fits the whole page in the window.
    private func zoomRow(_ run: @escaping RunAfterDismiss) -> some View {
        // Large text: the label above the control, or "Zoom" breaks over three lines.
        let large = typeSize.isAccessibilitySize
        let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Text("Zoom").mText(.body).foregroundStyle(DS.token.textPrimary)
            if !large { Spacer(minLength: 8) }
            // Fires Fit width / Fit page instead of holding a choice: the menu closes right after.
            MSegmented(items: [
                .init(id: ZoomMode.fitWidth, title: "Fit width"),
                .init(id: ZoomMode.fitPage, title: "Fit page"),
            ], selection: Binding(get: { .fitWidth }, set: { mode in
                run(mode == .fitPage ? fitPage : fitWidth)
            }))
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .mHitOutset()
    }

    /// Every document's page direction, also in Settings (THE-134).
    private func directionRow(_ run: @escaping RunAfterDismiss) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Page direction").mText(.body).foregroundStyle(DS.token.textPrimary)
            MSegmented(items: PageDirection.allCases.map { .init(id: $0, title: $0.title, identifier: "pageDirection_\($0.rawValue)") },
                       selection: Binding(get: { pageDirection }, set: { value in run { pageDirection = value } }), fillsWidth: true)
        }
        .padding(.horizontal, 14).padding(.bottom, 12)
    }

    // MARK: Command groups (N10 documentMore, catalog titles + handlers)

    @ViewBuilder private func commandGroup(_ ids: [CommandID]) -> some View {
        ForEach(ids, id: \.self) { id in
            if let spec = AppCommands.catalog[id], let handler = commands[id] {
                menuRow(spec.title(active: handler.isActive), icon: icon(for: id), symbol: spec.symbol ?? "", destructive: spec.isDestructive, action: handler.run)
                .disabled(!handler.isEnabled)
                .accessibilityIdentifier(handler.accessibilityIdentifier(for: spec))
            }
        }
    }

    private func icon(for id: CommandID) -> String? {
        switch id {
        case .rename: "DocumentMenuRename"
        case .move: "DocumentMenuMove"
        case .duplicate: "DocumentMenuDuplicate"
        case .favorite: commands[.favorite]?.isActive == true ? nil : "DocumentMenuFavorite"
        case .pageTemplate: "DocumentMenuTemplate"
        case .export: "DocumentMenuExport"
        case .share: "DocumentMenuShare"
        case .moveToRecentlyDeleted: "DocumentMenuTrash"
        default: nil
        }
    }

    private var bookmarksRow: some View {
        menuRow("Bookmarks", icon: "DocumentMenuBookmark", count: bookmarkCount > 0 ? bookmarkCount : nil, action: bookmarks)
            .accessibilityIdentifier("bookmarksButton")
    }

    private func menuRow(_ title: String, icon: String?, symbol: String = "", count: Int? = nil,
                         destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(role: destructive ? .destructive : nil, action: action) {
            HStack(spacing: 12) {
                Group {
                    if let icon { Image(icon) } else { Image(systemName: symbol).font(.system(size: 16)) }
                }
                .frame(width: 18, height: 18)
                .foregroundStyle(destructive ? DS.token.accentRed : DS.token.textSecondary)
                .accessibilityHidden(true)
                Text(title).mText(.body)
                    .foregroundStyle(destructive ? DS.token.accentRed : DS.token.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let count {
                    Text(count.formatted()).mText(.callout).foregroundStyle(DS.token.textSecondary)
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityValue(count?.formatted() ?? "")
    }
}

/// Gives a control that is not a menu row (a segment) the way to close the menu before it acts.
private struct OpenMenu<Content: View>: View {
    @Environment(\.mMenu) private var menu
    @ViewBuilder let content: (@escaping RunAfterDismiss) -> Content
    var body: some View { content { menu?.close(then: $0) } }
}

/// N10 Zoom segment: Fit width (100 %) or Fit page.
private enum ZoomMode { case fitWidth, fitPage }
#endif
