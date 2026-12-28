import MarginCloud
import MarginCore
import SwiftUI

/// The V3.5 sidebar. iPad (Figma R2 `136:19535`, 3.5-3b): sidebar toggle and New, the search field, then Home,
/// Recents, Favorites, the folder tree, tags, smart folders and Recently Deleted in one scrolling list, and a fixed
/// footer with Settings (and a sync problem, when there is one). Mac (M1 `140:6399`): the same list at 28 pt on the window's sidebar
/// material, the toggle at the end of the title-bar row beside the traffic lights, Recently Deleted pinned at the
/// bottom and Settings in the app menu (⌘,).
extension LibraryView {
    private var showsSidebarCounts: Bool {
        #if os(iOS)
        showSidebarCounts
        #else
        true
        #endif
    }

    private var isMac: Bool { MPlatformMetrics.current.isMac }

    var librarySidebarWidth: CGFloat {
        guard !isMac else { return MPlatformMetrics.current.sidebarWidth }
        let width = CGFloat(typeMetrics.sidebarWidth)
        return workspaceSize == .compact ? min(width, 360) : width
    }

    private var usesAccessibleSidebar: Bool { !isMac && typeMetrics.usesListLayout }
    private var folderGlyphSize: CGFloat { isMac ? 12 : usesAccessibleSidebar ? sidebarGlyphSize : 14 }
    /// The symbol in front of a row's title.
    private func rowGlyph(_ symbol: String, size: CGFloat? = nil, color: Color = DS.token.textPrimary) -> some View {
        Image(systemName: symbol).font(.system(size: size ?? sidebarGlyphSize)).foregroundStyle(color)
    }
    private var sidebarGlyphSize: CGFloat {
        isMac ? 13 : usesAccessibleSidebar ? CGFloat(typeMetrics.sidebarIconSize) - 4 : 15
    }

    var v35Sidebar: some View {
        VStack(alignment: .leading, spacing: isMac ? 6 : 2) {
            HStack(spacing: 0) {
                #if os(macOS)
                Color.clear.frame(width: 70, height: 1)   // the traffic lights
                Spacer(minLength: 0)
                // Interim: New stays here until the frame M3 library header (phase 4) carries "+ New".
                v35NewMenu
                MToolButton(symbol: "sidebar.left", label: "Hide sidebar", action: toggleSidebar)
                    .accessibilityIdentifier("toggleSidebarButton")
                #else
                Color.clear.frame(width: windowButtons, height: 1)
                MToolButton(symbol: "sidebar.left", label: "Hide sidebar", action: toggleSidebar)
                    .accessibilityIdentifier("toggleSidebarButton")
                Spacer(minLength: 0)
                if usesAccessibleSidebar && !search.active && session.editor == nil {
                    MToolButton(symbol: "magnifyingglass", label: "Search all notes", action: startSearch)
                        .accessibilityIdentifier("librarySearchButton")
                }
                v35NewMenu
                #endif
            }
            #if os(macOS)
            .frame(height: 38)
            .background { Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()) }
            #endif
            if search.active && session.editor == nil && !searchFieldOnPage {
                librarySearchField
            } else if !usesAccessibleSidebar {
                v35SearchButton
            }
            ScrollView {
                VStack(alignment: .leading, spacing: usesAccessibleSidebar ? 2 : 0) {
                    // On Home's line: at the top, and there whatever the person hides or moves.
                    v35Place(.home).accessibilityIdentifier("libraryHomeButton")
                        .overlay(alignment: .trailing) { customizeSidebarButton }
                    let layout = SidebarLayout(sidebarLayout)
                    ForEach(layout.shown) { item in
                        if !(isMac && item == .trash) { sidebarItem(item) }   // pinned at the bottom on the Mac
                    }
                    if !layout.more.isEmpty {
                        MSidebarRow(title: "More", expanded: isOpen("more"), trailingChevron: true, action: { isOpen("more").wrappedValue.toggle() }) {
                            rowGlyph("ellipsis")
                        }
                        .accessibilityIdentifier("sidebarMore")
                        if isOpen("more").wrappedValue { ForEach(layout.more) { sidebarItem($0) } }
                    }
                }
                .padding(.bottom, 12)
                .animation(DS.motion.quick, value: expandedFolders)
                .animation(DS.motion.quick, value: sidebarOpen)
            }
            .scrollIndicators(isMac ? .never : .automatic)
            #if os(macOS)
            if SidebarLayout(sidebarLayout).enabled.contains(.trash) { v35Place(.trash).accessibilityIdentifier("sidebarTrash") }
            v35SyncRow
            #else
            v35Footer
            #endif
        }
        #if os(macOS)
        .padding(.horizontal, 10).padding(.bottom, 10)
        .background { DSSidebarBackground().ignoresSafeArea() }
        .overlay(alignment: .trailing) { DS.token.borderSeparator.frame(width: 1).ignoresSafeArea() }
        #else
        .padding(.horizontal, usesAccessibleSidebar ? 10 : 12)
        .padding(.top, usesAccessibleSidebar ? 12 : 6).padding(.bottom, 4)   // the footer sits on the safe area (THE-142)
        .background(DS.token.surfaceSidebar.ignoresSafeArea())
        .overlay(alignment: .trailing) { DS.token.borderSubtle.frame(width: 1).ignoresSafeArea() }
        #endif
        .accessibilityElement(children: .contain).accessibilityIdentifier("workspaceSidebar")
    }

    // MARK: The person's own layout (THE-138)

    /// Whether a row is shown open; remembered.
    private func isOpen(_ name: String) -> Binding<Bool> {
        let open = sidebarOpen.split(separator: ",").map(String.init)
        return Binding(get: { open.contains(name) }, set: { sidebarOpen = ($0 ? open + [name] : open.filter { $0 != name }).joined(separator: ",") })
    }

    private var customizeSidebarButton: some View {
        MToolButton(symbol: "line.3.horizontal", label: "Customize Sidebar") { customizingSidebar = true }
            .accessibilityIdentifier("customizeSidebarButton")
            .popover(isPresented: $customizingSidebar) {
                let layout = SidebarLayout(sidebarLayout)
                ToggleListPopover(title: "Customize Sidebar", message: "Show, hide and reorder. What you hide moves under More.",
                                  order: layout.order, enabled: layout.enabled, name: \.title,
                                  note: { $0 == .tags || $0 == .smartFolders ? "Hidden while empty" : nil },
                                  identifier: "customizeSidebarPopover", itemIdentifier: "sidebarItem",
                                  reset: sidebarLayout == SidebarLayout.defaultValue ? nil : { sidebarLayout = SidebarLayout.defaultValue }) { sidebarLayout = ToggleList.encode($0, enabled: $1) }
            }
    }

    @ViewBuilder private func sidebarItem(_ item: SidebarItem) -> some View {
        switch item {
        case .recents: documentSection(.recents, .recents, limit: 5, empty: "Nothing opened yet", name: "recents", seeAll: "sidebarRecents")
        case .favorites: documentSection(.favorites, .favorites, limit: 10, empty: "No favorites yet", name: "favorites", seeAll: "sidebarFavorites")
        case .folders:
            let folders = session.library.childFoldersByName(of: nil)
            folderSectionHeader(adds: !folders.isEmpty)
            let chevrons = folders.contains { !session.library.childFolders(of: $0.id).isEmpty }
            ForEach(folders) { folder in v35FolderTree(folder, level: 0, chevrons: chevrons) }
            if folders.isEmpty {
                MSidebarRow(title: "New Folder", action: { newFolderAction(parent: nil) }) {
                    rowGlyph("folder.badge.plus", size: folderGlyphSize, color: DS.token.textSecondary)
                }
                .accessibilityIdentifier("sidebarNewFolder")
            }
        case .tags:
            if !session.library.tags.isEmpty {
                tagSectionHeader
                ForEach(sortedTags) { tag in v35Tag(tag) }
            }
        case .smartFolders:
            if !session.library.smartFolders.isEmpty {
                MSidebarSection(title: "Smart Folders")
                ForEach(session.library.smartFolders) { folder in v35Smart(folder) }
            }
        case .trash:
            v35Place(.trash).accessibilityIdentifier("sidebarTrash").padding(.top, isMac ? 0 : 2)
        }
    }

    /// Recents (the last five opened) or Favorites: the documents themselves under a heading, and "See All" for the page
    /// with all of them.
    @ViewBuilder private func documentSection(_ target: LibraryRoute, _ scope: LibraryScope, limit: Int, empty: String, name: String,
                                              seeAll identifier: String) -> some View {
        let documents = lists.notebooks(scope, in: session.library, sort: LibrarySort(stored: sort), newestFirst: newestFirst)
        let title = target.title(in: session.library), current = isCurrent(target)
        let count = scope == .favorites && showsSidebarCounts && !documents.isEmpty ? " (\(documents.count))" : ""
        let seeAll = Button { select(target) } label: { Text("See All\(count)").frame(minWidth: isMac ? nil : 44, alignment: .trailing) }
            .buttonStyle(TallLabelStyle())
            .mText(isMac ? .macCaption : .footnote).foregroundStyle(current ? DS.token.textPrimary : DS.token.textSecondary)
            .accessibilityLabel("See All \(title)\(count)").accessibilityAddTraits(current ? .isSelected : [])
            .accessibilityIdentifier(identifier)
        MSidebarSection(title: title, hasButton: !usesAccessibleSidebar)
            .overlay(alignment: .trailing) {
                if !usesAccessibleSidebar { seeAll.padding(.trailing, isMac ? 8 : 10).padding(.top, isMac ? 8 : 0) }
            }
        if documents.isEmpty {
            Text(empty).mText(isMac ? .macBody : .footnote).foregroundStyle(DS.token.textSecondary)
                .padding(.leading, isMac ? 6 : 8).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        ForEach(documents.prefix(limit)) { document in
            MSidebarRow(title: document.title, selected: session.editor?.document.notebook.id == document.id,
                        action: { session.openFromLibrary(document.id) }) {
                MDocIcon(pdf: document.hasPDF, size: isMac ? 13 : usesAccessibleSidebar ? sidebarGlyphSize : 15).foregroundStyle(DS.token.textSecondary)
            }
            .contextMenu { notebookMenu(document) }
            .accessibilityIdentifier("sidebar_\(name)_\(document.title)")
        }
        // At the accessibility sizes it doesn't fit beside the heading.
        if usesAccessibleSidebar { seeAll.padding(.leading, 12).frame(maxWidth: .infinity, alignment: .leading) }
    }

    /// The + at the top: every way to add something (`CommandMenus.new`).
    private var v35NewMenu: some View { NewButton(iconOnly: true, press: pressNew).accessibilityIdentifier("newButton") }

    /// Figma SearchField (sidebar): looks like the field and starts library search, which has the real field.
    private var v35SearchButton: some View {
        Button(action: startSearch) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: isMac ? 12 : 15, weight: .medium))
                    .foregroundStyle(DS.token.textSecondary).frame(width: isMac ? 14 : 18, height: isMac ? 14 : 18)
                Text("Search").mText(isMac ? .macBody : .callout).foregroundStyle(DS.token.textTertiary)
                Spacer(minLength: 0)
                if HardwareKeyboard.shared.attached { Text("⌘K").mText(isMac ? .macCaption : .caption).foregroundStyle(DS.token.textTertiary) }
            }
            .padding(.horizontal, isMac ? 8 : 10).frame(height: isMac ? 30 : 38)
            .background(isMac ? DS.token.controlHover : DS.token.surfaceRaised, in: RoundedRectangle(cornerRadius: isMac ? 8 : 10))
            .mContrastEdge(RoundedRectangle(cornerRadius: isMac ? 8 : 10))
            .mHitOutset()
        }
        .buttonStyle(MPressStyle())
        .accessibilityLabel("Search all notes").accessibilityIdentifier("librarySearchButton")
    }

    private func isCurrent(_ target: LibraryRoute) -> Bool { location == target && session.editor == nil && !search.active }

    private func v35Place(_ target: LibraryRoute) -> some View {
        let count = target == .trash ? shownCount(lists.notebooks(.trash, in: session.library, sort: LibrarySort(stored: sort), newestFirst: newestFirst).count) : nil
        return MSidebarRow(title: target.title(in: session.library), count: count, selected: isCurrent(target), action: { select(target) }) {
            rowGlyph(target.symbol)
        }
    }

    /// A row's number: none for an empty place, or when Settings turns the numbers off.
    private func shownCount(_ count: Int) -> Int? { showsSidebarCounts && count > 0 ? count : nil }

    /// A folder row and, when expanded, its subfolders indented per level. `chevrons`: a folder somewhere in the
    /// tree opens, so every row keeps the chevron's room and folders of one level line up (UX-033).
    private func v35FolderTree(_ folder: Folder, level: Int, chevrons: Bool) -> AnyView {
        let children = session.library.childFoldersByName(of: folder.id)
        let expanded = Binding(get: { expandedFolders.contains(folder.id) },
                               set: { if $0 { expandedFolders.insert(folder.id) } else { expandedFolders.remove(folder.id) } })
        let count = session.library.notebookCount(inFolder: folder.id)
        return AnyView(VStack(spacing: 0) {
            MSidebarRow(title: folder.name, count: shownCount(count), selected: isCurrent(.folder(folder.id)), level: level,
                        expanded: children.isEmpty ? nil : expanded, reservesDisclosure: chevrons, action: { select(.folder(folder.id)) }) {
                MFolderGlyph(folder: folder, size: usesAccessibleSidebar ? sidebarGlyphSize : 15)
            }
            .folderDrop(folder, session: session)
            .contextMenu { folderMenu(folder) }
            .accessibilityIdentifier("sidebarFolder_\(folder.name)")
            .accessibilityValue(FolderStyle.name(for: folder.symbol ?? ""))
            if expanded.wrappedValue {
                ForEach(children) { child in v35FolderTree(child, level: level + 1, chevrons: chevrons).transition(DS.motion.fade) }
            }
        })
    }

    /// The Folders heading is always there, with a + that makes a folder at the top level (THE-143). Without folders the
    /// "New Folder" row below it is that button (UX-102).
    private func folderSectionHeader(adds: Bool) -> some View {
        MSidebarSection(title: "Folders", hasButton: adds)
            .overlay(alignment: .trailing) {
                if adds { Button { newFolderAction(parent: nil) } label: {
                    Image(systemName: "plus").font(.system(size: isMac ? 11 : usesAccessibleSidebar ? 24 : 14, weight: .medium)).frame(minWidth: isMac ? 24 : 44, alignment: .trailing)
                }
                    .buttonStyle(TallLabelStyle()).foregroundStyle(DS.token.textSecondary)
                    .padding(.trailing, isMac ? 8 : 10).padding(.top, isMac ? 8 : 0)
                    .help("New Folder").accessibilityLabel("New Folder").accessibilityIdentifier("sidebarAddFolder")
                }
            }
    }

    /// The Tags section header: long-press (or right-click) for "Edit Tags…", the T1 editor opened on the
    /// library's tags. The command's own button (`editTagsButton`, from the command map) sits at the trailing end.
    private var tagSectionHeader: some View {
        MSidebarSection(title: "Tags", hasButton: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contextMenu {
                CommandMenuContent(layout: CommandMenus.tagsSection, handlers: commandHandlers)
            }
            .overlay(alignment: .trailing) {
                // On the header's line, ending where the counts below end.
                CommandButton(id: .editTags, handlers: commandHandlers)
                    .labelStyle(.titleOnly).buttonStyle(TallLabelStyle())
                    .mText(isMac ? .macCaption : .footnote).foregroundStyle(DS.token.textSecondary)
                    .padding(.trailing, isMac ? 8 : 10).padding(.top, isMac ? 8 : 0)   // Mac: centred on the header's text, 10 above and 2 below
            }
    }

    /// Sidebar tags in the editor's order (by name; `TagEditorLogic.ordered`), so the list does not jump when the
    /// editor renames one.
    private var sortedTags: [Tag] { TagEditorLogic.ordered(session.library.tags) }

    private func v35Tag(_ tag: Tag) -> some View {
        let target = LibraryRoute.tag(tag.id)
        let count = session.library.notebookCount(withTag: tag.id)
        return MSidebarRow(title: tag.name, count: shownCount(count), selected: isCurrent(target), action: { select(target) }) {
            MTagBadge(color: TagPalette.color(for: tag).swiftUIColor, content: .letter(tag.name), size: isMac ? 15 : usesAccessibleSidebar ? sidebarGlyphSize : 18)
        }
        .tagDrop(tag, session: session)
        .accessibilityIdentifier("sidebarTag_\(tag.name)")
        .contextMenu {
            CommandButton(id: .editTags, handlers: commandHandlers)
            tagMenu(tag)
        }
    }

    private func v35Smart(_ folder: SmartFolder) -> some View {
        let target = LibraryRoute.smart(folder.id)
        return MSidebarRow(title: folder.name, selected: isCurrent(target), action: { select(target) }) {
            rowGlyph("folder.badge.gearshape", size: folderGlyphSize)
        }
        .accessibilityIdentifier("sidebarSmart_\(folder.name)")
        .contextMenu { smartFolderMenu(folder) }
    }

    /// A sync problem, offline, or a recovered notebook: one row that opens the sync menu. Nothing otherwise, on both
    /// platforms (frame M1 has no footer; on iPad the owner removed the always-on status, 23 Dec 2026).
    @ViewBuilder private var v35SyncRow: some View {
        let status = session.shared.syncStatus()
        let recovered = !session.shared.visibleRecoveryNotices.isEmpty
        if status.needsAttention || recovered {
            Button { syncMenu = .footer } label: {
                HStack(spacing: isMac ? 6 : 8) {
                    Image(systemName: status.needsAttention ? status.footerSymbol : "arrow.uturn.backward.circle")
                        .font(.system(size: isMac ? 12 : 15)).frame(width: isMac ? 16 : 18, height: isMac ? 16 : 18)
                    Text(status.needsAttention ? status.footerMessage : "Recovered notebook")
                        .mText(isMac ? .macBody : .footnote).lineLimit(isMac ? 1 : nil)   // B4b: nothing is cut
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: !isMac)
                    if recovered { Circle().fill(DS.token.accentRed).frame(width: 7, height: 7) }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(status.isError ? DS.token.accentRed : DS.token.textSecondary)
                .padding(.leading, isMac ? 6 : 8).frame(minHeight: isMac ? 28 : 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(status.needsAttention ? status.message : "Recovered notebook").accessibilityIdentifier("libraryProfileButton")
        }
    }

    #if os(iOS)
    /// Figma V3.5/SidebarFooter `146:166617`, without its always-on sync status: the sync row when it has something to
    /// say, then Settings, which stays in the same place.
    private var v35Footer: some View {
        VStack(spacing: 2) {
            v35SyncRow
            MSidebarRow(title: "Settings", selected: sheet?.id == "settings", action: { sheet = .settings }) {
                rowGlyph("gearshape")
            }
            .accessibilityIdentifier("settingsButton")
        }
        .padding(.top, 8)
        .overlay(alignment: .top) { DS.token.borderSeparator.frame(height: 1) }
    }
    #endif
}

extension SyncStatus {
    /// Figma SidebarFooter copy: the situation only.
    var footerMessage: String {
        switch self {
        case .synced: SyncCopyTable.synced
        case .syncing: SyncCopyTable.syncing
        case .offline: SyncCopyTable.offline
        case .off: SyncCopyTable.offMessage
        case .error(.quotaExceeded): SyncCopyTable.iCloudFull
        case .error: SyncCopyTable.syncProblem
        }
    }

    /// cloud-check synced, sync syncing, cloud-off offline, alert error.
    var footerSymbol: String {
        switch self {
        case .synced: "checkmark.icloud"
        case .syncing: "arrow.triangle.2.circlepath"
        case .offline, .off: "icloud.slash"
        case .error: "exclamationmark.triangle"
        }
    }
}

/// A line of text with a full-size tap area; as an overlay it moves nothing.
private struct TallLabelStyle: ButtonStyle {
    @Environment(\.mMetrics) private var metrics
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.72 : 1)
            .frame(minHeight: metrics.hitTarget).contentShape(Rectangle())
    }
}
