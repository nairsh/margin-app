#if os(macOS)
import MarginCore
import SwiftUI

// Figma: 3.5·M3 · Mac — Library (Home) `140:8995` (title bar `140:9043`) and 3.5·M8 · Mac — Folder (list view)
// `140:15832` (title bar `140:15880`). The Mac library's title bar replaces the native toolbar (the window's title bar
// is transparent, see `DSTransparentTitleBar`): the page's name on the left, then the page's own actions on the right:
// the shared "All types" pop-up, grid / list (⌘1 / ⌘2, folders only), Sort, Select and "+ New" (⌘N). While selecting,
// the right side shows "N selected", Select all and Done. The bar is also a window drag area; its controls are not.

extension LibraryView {
    /// Hidden while searching, on the first-launch welcome page (N15b) and on the tag / smart-folder match pages, which
    /// have their own heading.
    var showsMacLibraryTitleBar: Bool {
        guard !search.active, session.editor == nil, savedQuery == nil else { return false }
        return !showsHome || !showsWelcome
    }

    /// One 52 pt bar on `surface/paper` with a `border/separator` line under it. Home (`140:9044`): "Home" in Headline,
    /// 20 pt from the edge. Folder: the folder's glyph, its name and "University › Semester 1 › 2 folders, 5 documents"
    /// (Caption, `text/secondary`).
    var macLibraryTitleBar: some View {
        HStack(spacing: 12) {
            macTitle
            Spacer(minLength: 8)
            if selecting { selectionControls(.macBody) } else { macActions.layoutPriority(1) }   // in a narrow window the title gives way
        }
        .padding(.leading, 20).padding(.trailing, 14)
        .frame(minHeight: typeSize.isAccessibilitySize ? 56 : 52)
        .background(DS.token.surfacePaper)
        .overlay(alignment: .bottom) { DS.token.borderSeparator.frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("macLibraryHeader")
    }

    // MARK: Title

    private var macTitle: some View {
        let folder = shownFolder
        let sidebarAway = workspaceSize == .compact || sidebarHidden
        return HStack(spacing: 8) {
            if sidebarAway {
                // With the sidebar away the toggle sits here, after the traffic lights (the bar has no other
                // control there). The leading padding of 20 makes up some of the 70 pt the traffic lights take.
                MToolButton(symbol: "sidebar.left", label: "Show sidebar", action: toggleSidebar)
                    .accessibilityIdentifier("toggleSidebarButton")
                if !showsHome {
                    Color.clear.frame(width: 1, height: 20)
                }
            }
            if let folder, !sidebarAway { MMacFolderGlyph(folder: folder) }
            // A folder's counts go under its name, Home's beside it.
            let layout = folder == nil ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            layout {
                Text(title).mText(.headline).foregroundStyle(DS.token.textPrimary).lineLimit(1)
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("macLibraryTitle")
                if let subtitle = macSubtitle {
                    Text(subtitle).mText(.caption).foregroundStyle(DS.token.textSecondary).lineLimit(1)
                        .accessibilityIdentifier("macLibrarySubtitle")
                }
            }
        }
        .frame(maxWidth: 420, alignment: .leading)
    }

    /// Home: "2 folders · 3 documents" (nothing while the library is empty: the welcome page has its own copy).
    /// A folder: the folders above it, then its counts.
    private var macSubtitle: String? {
        guard showsHome || shownFolder != nil else { return nil }
        let library = session.library
        let subfolders = library.childFolders(of: shownFolder?.id).count
        let documents = library.notebookCount(inFolder: shownFolder?.id)
        if let shownFolder {
            let counts = Self.countText(folders: subfolders, documents: documents, separator: ", ")
            return (library.folderPath(to: shownFolder.parentID).map(\.name) + [counts]).joined(separator: " › ")
        }
        return subfolders + documents == 0 ? nil : Self.countText(folders: subfolders, documents: documents)
    }

    // MARK: Actions

    private var macActions: some View {
        HStack(spacing: 6) {
            typeFilter
            if shownFolder != nil { MacGridViewSwitch(listMode: $listMode) }
            macSortButton
            if macCanSelect { selectToolButton(size: .regular).help("Select") }
            if showsHome { customizeHomeButton }
            macNewButton
        }
    }

    /// The sort tool button (`140:9052`, `140:15890`): every sort and direction in a menu, the current one checked.
    private var macSortButton: some View {
        MMenu { librarySortMenuItems(sort: $sort, newestFirst: $newestFirst, style: .toggle) } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
        .buttonStyle(MToolButtonStyle(size: .regular))
        .help("Sort")
        .accessibilityLabel("Sort")
        .accessibilityValue("\(LibrarySort(stored: sort).title), \(librarySortOrderTitle(sort: sort, newestFirst: newestFirst))")
        .accessibilityIdentifier("sortButton")
    }

    /// Figma `140:9054`: the "+ New" split button on `accent/fill`. The main part makes a notebook (⌘N is New Notebook in
    /// this app); the chevron opens the rest of `CommandMenus.new` with their shortcuts.
    private var macNewButton: some View {
        MSplitButton(title: "New", action: newNotebookAction, menu: {
            Button("New Notebook", systemImage: "book.closed", action: newNotebookAction).accessibilityIdentifier("newNotebookMenuItem")
            Button("New Notebook with Options…", systemImage: "plus.square.on.square", action: newDocumentAction).accessibilityIdentifier("newDocumentMenuItem")
            Button("New Folder", systemImage: "folder.badge.plus") { newFolderAction(parent: folderID) }.accessibilityIdentifier("newFolderMenuItem")
            Button("New Smart Folder", systemImage: "folder.badge.gearshape") { sheet = .smartFolder(nil) }.accessibilityIdentifier("newSmartFolderMenuItem")
            Divider()
            Button("Import PDF…", systemImage: "square.and.arrow.down") { importPDF = true }.accessibilityIdentifier("importPDFButton")
            Button("Import Margin File…", systemImage: "square.and.arrow.down.on.square") { importMargin = true }.accessibilityIdentifier("importMarginButton")
        })
        .accessibilityLabel("New")
        .accessibilityIdentifier("newButton")
    }

    /// Frames M3 and M8 draw Select on Home, folders, Favorites and Recents; not on Recently Deleted and only when there
    /// is a document to select.
    private var macCanSelect: Bool {
        switch page {
        case .trash: false
        case .favorites: session.library.notebooks.contains(where: \.isFavorite)
        case .recents: !session.library.notebooks.isEmpty
        case .home, .folder, .tag, .smart: session.library.notebookCount(inFolder: shownFolder?.id) > 0
        }
    }
}

/// Figma: `140:15882` FolderGlyph `20:2426`: the 18 pt folder glyph in the folder's own colour (`content/folder/*`).
struct MMacFolderGlyph: View {
    let folder: Folder
    var body: some View {
        Image(systemName: "folder.fill").font(.system(size: 15))
            .foregroundStyle(WSFolderPalette.for(folder.color, id: folder.id).front.swiftUIColor)
            .frame(width: 18, height: 18).accessibilityHidden(true)
    }
}

/// Figma: `140:15887` View switch: Grid (⌘1) and List (⌘2) as two compact tool buttons on one `control/active` track,
/// the chosen one on `surface/raised` with the 1.5 pt `v35/tool/selected-ring` and the accent icon (`MToolButton`
/// Active). Stores the same `MarginLibraryListMode` as the iPad's grid / list menu.
struct MacGridViewSwitch: View {
    @Binding var listMode: Bool

    var body: some View {
        HStack(spacing: 2) {
            MToolButton(symbol: "square.grid.2x2", label: "Grid view", isActive: !listMode, shortcut: "⌘1") { listMode = false }
                .accessibilityIdentifier("gridViewButton")
                .accessibilityAddTraits(listMode ? [] : .isSelected)
                .help("Grid view (⌘1)")
            MToolButton(symbol: "list.bullet", label: "List view", isActive: listMode, shortcut: "⌘2") { listMode = true }
                .accessibilityIdentifier("listViewButton")
                .accessibilityAddTraits(listMode ? .isSelected : [])
                .help("List view (⌘2)")
        }
        .padding(2)
        .background(DS.token.controlActive, in: RoundedRectangle(cornerRadius: 8))
    }
}
#endif
