import Foundation

// The command list and the menu layouts of the V3.5 freeze. Titles follow the frozen terminology (coverage report,
// "Terminology"); order follows the Figma frames (document title menu 3.5-1c `125:16914`, "…" menu N10 `135:19174`).
// Editor tools are added by the app from its `EditorTool` list (they carry their own single-letter keys).

public extension CommandID {
    // App: creation, windows, navigation
    static let newWindow: CommandID = "app.newWindow"
    static let newNotebook: CommandID = "app.newNotebook"
    /// N6: the "New document…" sheet, the long-press / "New…" path with type, paper, size and location.
    static let newDocument: CommandID = "app.newDocument"
    /// A notebook made and opened at once, with no question asked (THE-152); also a double-click on "+".
    static let quickNote: CommandID = "app.quickNote"
    static let newFolder: CommandID = "app.newFolder"
    static let newSmartFolder: CommandID = "app.newSmartFolder"
    static let importPDF: CommandID = "app.importPDF"
    static let scanDocument: CommandID = "app.scanDocument"
    static let importMargin: CommandID = "app.importMargin"
    static let home: CommandID = "app.home"
    static let favorites: CommandID = "app.favorites"
    static let recentlyDeleted: CommandID = "app.recentlyDeleted"
    static let search: CommandID = "app.search"
    /// ⌘F in the library (Edit ▸ Find…): the same search, with the standard Find key.
    static let find: CommandID = "library.find"
    static let quickOpen: CommandID = "app.quickOpen"
    static let toggleSidebar: CommandID = "app.toggleSidebar"
    static let closeTab: CommandID = "app.closeTab"
    static let nextTab: CommandID = "app.nextTab"
    static let previousTab: CommandID = "app.previousTab"
    static let reopenClosedTab: CommandID = "app.reopenClosedTab"
    static let focusMode: CommandID = "app.focusMode"
    static let inspector: CommandID = "app.inspector"

    // Document: the title menu, tab menu, library card menu
    static let rename: CommandID = "document.rename"
    static let move: CommandID = "document.move"
    static let alsoShowIn: CommandID = "document.alsoShowIn"
    static let duplicate: CommandID = "document.duplicate"
    static let favorite: CommandID = "document.favorite"
    static let tags: CommandID = "document.tags"
    static let findInDocument: CommandID = "document.find"
    static let pageTemplate: CommandID = "document.pageTemplate"
    static let export: CommandID = "document.export"
    static let print: CommandID = "document.print"
    static let showInFolder: CommandID = "document.showInFolder"
    static let documentInfo: CommandID = "document.info"
    static let moveToRecentlyDeleted: CommandID = "document.moveToRecentlyDeleted"
    /// The two groups of a document card's menu: `CommandMenus.share` and `CommandMenus.documentCardMore`.
    static let shareGroup: CommandID = "document.shareGroup"
    static let moreGroup: CommandID = "document.moreGroup"
    static let saveCopy: CommandID = "document.saveCopy"
    static let flashcards: CommandID = "document.flashcards"
    static let askAI: CommandID = "document.askAI"
    static let present: CommandID = "document.present"
    static let restore: CommandID = "document.restore"
    /// Opens this document beside the open (or another) document, as one paired split tab.
    static let openInSplit: CommandID = "document.openInSplit"

    // Split view (N12 `136:40723`, M5 `129:2970`): the split menu kept from V2.
    static let swapSplitSides: CommandID = "split.swapSides"
    static let splitEvenly: CommandID = "split.even"
    static let closeLeftSplitSide: CommandID = "split.closeLeft"
    static let closeRightSplitSide: CommandID = "split.closeRight"
    static let unsplit: CommandID = "split.unsplit"

    // Folder (library context menu)
    static let renameFolder: CommandID = "folder.rename"
    static let folderColor: CommandID = "folder.color"
    static let folderIcon: CommandID = "folder.icon"
    static let newSubfolder: CommandID = "folder.newSubfolder"
    static let deleteFolder: CommandID = "folder.delete"

    // Tags (the sidebar's Tags section and the T1 tag editor)
    static let editTags: CommandID = "library.editTags"

    // View and edit (canvas)
    static let zoomIn: CommandID = "view.zoomIn"
    static let zoomOut: CommandID = "view.zoomOut"
    static let fitWidth: CommandID = "view.fitWidth"
    static let undo: CommandID = "edit.undo"

    // Page: a thumbnail's menu
    static let movePageBefore: CommandID = "page.moveBefore"
    static let movePageAfter: CommandID = "page.moveAfter"
    static let movePageTo: CommandID = "page.moveTo"
    static let copyPageToNotebook: CommandID = "page.copyToNotebook"
    static let movePageToNotebook: CommandID = "page.moveToNotebook"
    static let duplicatePage: CommandID = "page.duplicate"
    static let bookmarkPage: CommandID = "page.bookmark"
    static let changeTemplate: CommandID = "page.changeTemplate"
    static let rotateClockwise: CommandID = "page.rotateClockwise"
    static let rotateCounterclockwise: CommandID = "page.rotateCounterclockwise"
    static let sharePageImage: CommandID = "page.shareImage"
    static let pageHistory: CommandID = "page.history"
    static let pageTags: CommandID = "page.tags"
    static let linkPage: CommandID = "page.link"
    static let deletePage: CommandID = "page.delete"
    static let redo: CommandID = "edit.redo"

    /// The command that selects an editor tool, e.g. `tool.pen`.
    static func tool(_ name: String) -> CommandID { CommandID(rawValue: "tool.\(name)") }
}

public struct CommandCatalog: Sendable {
    let specs: [CommandSpec]
    private let index: [CommandID: Int]

    public init(_ specs: [CommandSpec]) {
        self.specs = specs
        var index: [CommandID: Int] = [:]
        for (offset, spec) in specs.enumerated() where index[spec.id] == nil { index[spec.id] = offset }
        self.index = index
    }

    public subscript(id: CommandID) -> CommandSpec? { index[id].map { specs[$0] } }

    /// The standard catalog plus app-supplied commands (editor tools). Later entries never replace earlier ones.
    public func adding(_ more: [CommandSpec]) -> CommandCatalog { CommandCatalog(specs + more) }

    public static let standard = CommandCatalog([
        // App
        CommandSpec(.newWindow, "New Window", symbol: "macwindow.badge.plus", shortcut: KeyShortcut("n", .command)),
        CommandSpec(.newNotebook, "New Notebook", symbol: "book.closed", shortcut: KeyShortcut("n", [.command, .option]),
                    keywords: ["create", "add"], identifier: "newNotebookMenuItem"),
        CommandSpec(.quickNote, "Quick Note", symbol: "square.and.pencil", keywords: ["create", "add", "new", "notebook"]),
        CommandSpec(.newDocument, "New Notebook with Options…", symbol: "plus.square.on.square",
                    keywords: ["create", "add", "document", "paper", "template"], identifier: "newDocumentMenuItem"),
        CommandSpec(.newFolder, "New Folder", symbol: "folder.badge.plus", shortcut: KeyShortcut("n", [.command, .shift]),
                    keywords: ["create"], identifier: "newFolderMenuItem"),
        CommandSpec(.newSmartFolder, "New Smart Folder", symbol: "folder.badge.gearshape",
                    keywords: ["create", "filter"], identifier: "newSmartFolderMenuItem"),
        CommandSpec(.importPDF, "Import PDF…", symbol: "square.and.arrow.down", keywords: ["open", "add"],
                    identifier: "importPDFButton"),
        CommandSpec(.scanDocument, "Scan Document…", symbol: "doc.viewfinder", keywords: ["camera", "paper", "photo"]),
        CommandSpec(.importMargin, "Import Margin File…", symbol: "square.and.arrow.down.on.square",
                    keywords: ["restore", "backup"], identifier: "importMarginButton"),
        CommandSpec(.home, "Home", symbol: "house", shortcut: KeyShortcut("h", [.command, .shift]),
                    keywords: ["library"]),
        CommandSpec(.favorites, "Favorites", symbol: "star"),
        CommandSpec(.recentlyDeleted, "Recently Deleted", symbol: "trash", keywords: ["trash", "bin"]),
        // ⌥⌘F as in Apple Notes; ⇧⌘F is reserved for focus mode (design plan §12).
        CommandSpec(.search, "Search", symbol: "magnifyingglass", shortcut: KeyShortcut("f", [.command, .option]),
                    keywords: ["find"], inPalette: false),
        CommandSpec(.find, "Find…", symbol: "magnifyingglass", shortcut: KeyShortcut("f", .command),
                    inPalette: false),
        CommandSpec(.quickOpen, "Quick Open…", symbol: "magnifyingglass", shortcut: KeyShortcut("k", .command),
                    inPalette: false),
        CommandSpec(.toggleSidebar, "Show or Hide Sidebar", symbol: "sidebar.left", shortcut: KeyShortcut("s", [.command, .control]),
                    identifier: "toggleSidebarButton"),
        CommandSpec(.closeTab, "Close Tab", symbol: "xmark", shortcut: KeyShortcut("w", .command)),
        CommandSpec(.nextTab, "Show Next Tab", shortcut: KeyShortcut(.tab, .control)),
        CommandSpec(.previousTab, "Show Previous Tab", shortcut: KeyShortcut(.tab, [.control, .shift])),
        CommandSpec(.reopenClosedTab, "Reopen Closed Tab", symbol: "arrow.uturn.backward", shortcut: KeyShortcut("t", [.command, .shift])),
        CommandSpec(.focusMode, "Enter Focus Mode", symbol: "arrow.up.left.and.arrow.down.right",
                    shortcut: KeyShortcut("f", [.command, .shift]), activeTitle: "Exit Focus Mode"),
        CommandSpec(.inspector, "Show Inspector", symbol: "sidebar.right", shortcut: KeyShortcut("i", [.command, .option]),
                    activeTitle: "Hide Inspector"),

        // Document (title menu order)
        CommandSpec(.rename, "Rename", symbol: "pencil", shortcut: KeyShortcut("r", .command)),
        CommandSpec(.move, "Move…", symbol: "folder", keywords: ["folder", "folders"],
                    identifier: "notebookFoldersButton"),
        CommandSpec(.alsoShowIn, "Also Show In…", symbol: "folder.badge.plus", keywords: ["folder", "folders", "add"],
                    identifier: "notebookAlsoShowButton"),
        CommandSpec(.duplicate, "Duplicate", symbol: "plus.square.on.square", shortcut: KeyShortcut("d", .command),
                    keywords: ["copy"]),
        CommandSpec(.favorite, "Add to Favorites", symbol: "star", shortTitle: "Favorite",
                    activeTitle: "Remove from Favorites", keywords: ["star"]),
        CommandSpec(.tags, "Tags…", symbol: "tag", keywords: ["label"]),
        CommandSpec(.findInDocument, "Find in Document", symbol: "magnifyingglass", shortcut: KeyShortcut("f", .command),
                    keywords: ["search"]),
        CommandSpec(.pageTemplate, "Page Template…", symbol: "squareshape.split.3x3", keywords: ["paper", "background"]),
        CommandSpec(.export, "Share or Export…", symbol: "square.and.arrow.up", shortcut: KeyShortcut("e", [.command, .shift]),
                    keywords: ["pdf", "save", "send"]),
        CommandSpec(.print, "Print…", symbol: "printer", shortcut: KeyShortcut("p", .command)),
        CommandSpec(.showInFolder, "Show in Folder", symbol: "sidebar.left", keywords: ["reveal", "locate"]),
        // No ⌘I: it is Italic in the Format menu. The inspector (⌥⌘I) shows the same information on the Mac.
        CommandSpec(.documentInfo, "Document Info", symbol: "info.circle", keywords: ["details", "properties"]),
        CommandSpec(.moveToRecentlyDeleted, "Move to Recently Deleted", symbol: "trash",
                    shortcut: KeyShortcut(.delete, .command), shortTitle: "Delete", destructive: true,
                    keywords: ["delete", "trash", "bin", "remove"]),
        CommandSpec(.shareGroup, "Share & Export", symbol: "square.and.arrow.up", inPalette: false),
        CommandSpec(.moreGroup, "More Actions", symbol: "ellipsis.circle", inPalette: false),
        CommandSpec(.saveCopy, "Save a Copy…", symbol: "arrow.down.doc", keywords: ["files", "device", "pdf", "disk"]),
        CommandSpec(.flashcards, "Flashcards…", symbol: "graduationcap", keywords: ["study", "cards"]),
        CommandSpec(.askAI, "Ask AI…", symbol: "sparkles", keywords: ["question", "assistant"],
                    identifier: "askAINotebookTileButton"),
        CommandSpec(.present, "Present", symbol: "play.rectangle", keywords: ["slideshow", "presentation"]),
        CommandSpec(.restore, "Restore", symbol: "arrow.uturn.backward", inPalette: false),
        CommandSpec(.openInSplit, "Open in Split", symbol: "rectangle.split.2x1",
                    keywords: ["split", "side", "beside"], identifier: "openInSplitButton"),

        // Split view
        CommandSpec(.swapSplitSides, "Swap Sides", symbol: "arrow.left.arrow.right",
                    keywords: ["split", "swap"], identifier: "splitSwapButton", inPalette: false),
        CommandSpec(.splitEvenly, "50 / 50", symbol: "rectangle.split.2x1",
                    keywords: ["split", "equal", "half"], identifier: "splitEvenButton", inPalette: false),
        CommandSpec(.closeLeftSplitSide, "Close Left Side", symbol: "xmark",
                    keywords: ["split", "close"], identifier: "splitCloseLeftButton", inPalette: false),
        CommandSpec(.closeRightSplitSide, "Close Right Side", symbol: "xmark",
                    keywords: ["split", "close"], identifier: "splitCloseRightButton", inPalette: false),
        CommandSpec(.unsplit, "Unsplit into Two Tabs", symbol: "square.on.square",
                    keywords: ["split", "close"], identifier: "splitUnsplitButton", inPalette: false),

        // Folder
        CommandSpec(.renameFolder, "Rename", symbol: "pencil", inPalette: false),
        CommandSpec(.folderColor, "Customize Color", symbol: "paintpalette", inPalette: false),
        CommandSpec(.folderIcon, "Set Icon", symbol: "face.smiling", inPalette: false),
        CommandSpec(.newSubfolder, "New Folder", symbol: "folder.badge.plus", inPalette: false),
        CommandSpec(.deleteFolder, "Delete Folder…", symbol: "trash", destructive: true, inPalette: false),

        // Page (Figma B11 `139:99347`). The moves get their titles with the page number where they are shown.
        CommandSpec(.movePageBefore, "Move Before Previous Page", symbol: "arrow.up",
                    identifier: "pageAction_moveBefore", inPalette: false),
        CommandSpec(.movePageAfter, "Move After Next Page", symbol: "arrow.down",
                    identifier: "pageAction_moveAfter", inPalette: false),
        CommandSpec(.movePageTo, "Move to Page…", symbol: "square.grid.2x2",
                    identifier: "pageAction_moveToPage", inPalette: false),
        CommandSpec(.copyPageToNotebook, "Copy to Notebook…", symbol: "doc.on.doc",
                    identifier: "pageAction_copyToNotebook", inPalette: false),
        CommandSpec(.movePageToNotebook, "Move to Notebook…", symbol: "arrow.right.doc.on.clipboard",
                    identifier: "pageAction_moveToNotebook", inPalette: false),
        CommandSpec(.duplicatePage, "Duplicate", symbol: "plus.square.on.square",
                    identifier: "pageAction_duplicate", inPalette: false),
        CommandSpec(.bookmarkPage, "Bookmark", symbol: "bookmark", activeTitle: "Remove Bookmark",
                    identifier: "pageAction_bookmark", inPalette: false),
        CommandSpec(.changeTemplate, "Page Template…", symbol: "squareshape.split.3x3",
                    identifier: "pageAction_template", inPalette: false),
        CommandSpec(.rotateClockwise, "Rotate Right", symbol: "rotate.right", inPalette: false),
        CommandSpec(.rotateCounterclockwise, "Rotate Left", symbol: "rotate.left", inPalette: false),
        CommandSpec(.sharePageImage, "Share Page as Image", symbol: "photo", inPalette: false),
        CommandSpec(.pageHistory, "Version History", symbol: "clock.arrow.circlepath", inPalette: false),
        CommandSpec(.pageTags, "Page Tags", symbol: "tag", inPalette: false),
        CommandSpec(.linkPage, "Link to…", symbol: "link", inPalette: false),
        CommandSpec(.deletePage, "Delete Page", symbol: "trash", destructive: true,
                    identifier: "pageAction_delete", inPalette: false),

        // Tags
        CommandSpec(.editTags, "Edit Tags…", symbol: "tag", keywords: ["label", "rename", "colour", "color"],
                    identifier: "editTagsButton"),

        // View and edit
        CommandSpec(.zoomIn, "Zoom In", symbol: "plus.magnifyingglass", shortcut: KeyShortcut("=", .command)),
        CommandSpec(.zoomOut, "Zoom Out", symbol: "minus.magnifyingglass", shortcut: KeyShortcut("-", .command)),
        CommandSpec(.fitWidth, EditorZoom.wholeTitle, symbol: EditorZoom.wholeSymbol, shortcut: KeyShortcut("0", .command),
                    keywords: ["zoom", "actual size"]),
        CommandSpec(.undo, "Undo", symbol: "arrow.uturn.backward", shortcut: KeyShortcut("z", .command)),
        CommandSpec(.redo, "Redo", symbol: "arrow.uturn.forward", shortcut: KeyShortcut("z", [.command, .shift])),
    ])
}

/// Menu layouts: sections of command ids, in Figma order. A menu shows the commands the current context can run and
/// drops empty sections.
public enum CommandMenus {
    /// Document title menu (title ▾, active tab ▾, Mac window title), 3.5-1c. Sharing has its own button (`share`).
    public static let documentTitle: [[CommandID]] = [
        [.rename, .move, .alsoShowIn, .duplicate, .favorite, .tags],
        [.findInDocument, .pageTemplate],
        [.showInFolder, .documentInfo],
        [.moveToRecentlyDeleted],
    ]

    /// The "Notebook" group of the editor's "…" menu (THE-147). The view puts bookmarks and deleted pages after the
    /// first section.
    public static let documentMore: [[CommandID]] = [
        [.rename, .move, .alsoShowIn, .duplicate, .favorite, .tags],
        [.openInSplit, .showInFolder, .documentInfo],
        [.moveToRecentlyDeleted],
    ]

    /// Everything that takes a document out of the app: the editor's Share button, and a group in the menus without one.
    public static let share: [[CommandID]] = [[.export, .saveCopy, .print]]

    /// Context menu of a document card in the library (iPad and Mac share it). Short enough to show Delete without
    /// scrolling; the rest is in its two groups.
    public static let documentCard: [[CommandID]] = [
        [.openInSplit, .favorite],
        [.rename, .move, .tags, .duplicate],
        [.shareGroup, .moreGroup],
        [.moveToRecentlyDeleted],
    ]

    /// "More Actions" of a document card.
    public static let documentCardMore: [[CommandID]] = [
        [.alsoShowIn, .showInFolder],
        [.pageTemplate, .flashcards, .askAI],
        [.documentInfo],
    ]

    /// The split menu (N12, `136:40753`), also behind a tap on the divider.
    public static let split: [[CommandID]] = [
        [.swapSplitSides, .splitEvenly, .unsplit],
        [.closeLeftSplitSide, .closeRightSplitSide],
    ]

    /// Context menu of a document in Recently Deleted.
    public static let deletedDocumentCard: [[CommandID]] = [[.restore]]

    /// Context menu of a page thumbnail (page strip, All Pages, page navigator).
    public static let page: [[CommandID]] = [
        [.movePageBefore, .movePageAfter, .movePageTo],
        [.copyPageToNotebook, .movePageToNotebook],
        [.duplicatePage, .bookmarkPage, .changeTemplate, .rotateClockwise, .rotateCounterclockwise],
        [.sharePageImage, .pageHistory, .pageTags, .linkPage],
        [.deletePage],
    ]

    /// Context menu of a folder.
    public static let folder: [[CommandID]] = [
        [.renameFolder, .folderColor, .folderIcon],
        [.newSubfolder],
        [.deleteFolder],
    ]

    /// The options of every "+". A quick note is a double-click on the button; New Notebook does the same in one press.
    public static let new: [[CommandID]] = [
        [.newNotebook, .newDocument, .newFolder, .newSmartFolder],
        [.importPDF, .scanDocument, .importMargin],
    ]

    /// Context menu of the sidebar's Tags section (T1): the tag editor, on the whole library.
    public static let tagsSection: [[CommandID]] = [[.editTags]]
}
