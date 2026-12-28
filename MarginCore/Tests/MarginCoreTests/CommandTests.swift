import Testing
@testable import MarginCore

extension CommandCatalog {
    /// Commands that share a shortcut, as "a / b".
    var shortcutConflicts: [String] {
        Dictionary(grouping: specs.filter { $0.shortcut != nil }, by: \.shortcut)
            .values.filter { $0.count > 1 }.map { $0.map(\.id.rawValue).joined(separator: " / ") }
    }
}

extension CommandMenus {
    /// Every layout, to check against the catalog.
    static var all: [[[CommandID]]] {
        [documentTitle, documentMore, share, documentCard, documentCardMore, deletedDocumentCard, folder, new, split, tagsSection]
    }
}

@Suite struct CommandTests {
    let catalog = CommandCatalog.standard

    @Test func idsAreUnique() {
        let ids = catalog.specs.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test func everyMenuLayoutUsesKnownCommandsOnce() {
        for layout in CommandMenus.all {
            let ids = layout.flatMap { $0 }
            #expect(Set(ids).count == ids.count, "a command appears twice in one menu")
            for id in ids { #expect(catalog[id] != nil, "unknown command \(id)") }
            #expect(!layout.contains { $0.isEmpty })
        }
    }

    @Test func noTwoLiveCommandsShareAShortcut() {
        // ⌘F searches the library or the open document: a window shows one or the other.
        #expect(catalog.shortcutConflicts == ["library.find / document.find"])
    }

    @Test func toolKeysAddedByTheAppAreCheckedToo() {
        let pen = CommandSpec(.tool("pen"), "Pen", shortcut: KeyShortcut("p"))
        let clash = CommandSpec(.tool("other"), "Other", shortcut: KeyShortcut("p"))
        #expect(catalog.adding([pen]).shortcutConflicts == catalog.shortcutConflicts)
        #expect(catalog.adding([pen, clash]).shortcutConflicts.contains("tool.pen / tool.other"))
    }

    /// The design's shortcut table (design plan §12 and the Figma title menu, 3.5-1c).
    @Test func shortcutsMatchTheDesign() {
        let expected: [(CommandID, String)] = [
            (.home, "⇧⌘H"), (.focusMode, "⇧⌘F"), (.inspector, "⌥⌘I"), (.toggleSidebar, "⌃⌘S"),
            (.reopenClosedTab, "⇧⌘T"), (.nextTab, "⌃⇥"), (.previousTab, "⌃⇧⇥"), (.quickOpen, "⌘K"),
            (.duplicate, "⌘D"), (.findInDocument, "⌘F"), (.export, "⇧⌘E"), (.print, "⌘P"),
            (.moveToRecentlyDeleted, "⌘⌫"),
        ]
        for (id, display) in expected { #expect(catalog[id]?.shortcut?.display == display, "\(id)") }
        // ⌘I stays Italic (Format menu); Document Info has no shortcut of its own.
        #expect(catalog[.documentInfo]?.shortcut == nil)
    }

    @Test func titleMenuMatchesFigmaOrder() {
        let titles = CommandMenus.documentTitle.map { $0.compactMap { catalog[$0]?.title } }
        #expect(titles == [
            ["Rename", "Move…", "Also Show In…", "Duplicate", "Add to Favorites", "Tags…"],
            ["Find in Document", "Page Template…"],
            ["Show in Folder", "Document Info"],
            ["Move to Recently Deleted"],
        ])
        #expect(catalog[.moveToRecentlyDeleted]?.isDestructive == true)
    }

    /// THE-147: the "Notebook" group of the "…" menu, and sharing in one menu of its own.
    @Test func moreMenuGroupsMatchFigmaOrder() {
        let titles = CommandMenus.documentMore.map { $0.compactMap { catalog[$0]?.title } }
        #expect(titles == [
            ["Rename", "Move…", "Also Show In…", "Duplicate", "Add to Favorites", "Tags…"],
            ["Open in Split", "Show in Folder", "Document Info"],
            ["Move to Recently Deleted"],
        ])
        #expect(CommandMenus.share.map { $0.compactMap { catalog[$0]?.title } } == [["Share or Export…", "Save a Copy…", "Print…"]])
    }

    /// Delete stays in sight on a card's menu: at most 9 rows, and no action is in two places.
    @Test func cardMenuIsShortAndHasEveryActionOnce() {
        let card = CommandMenus.documentCard.flatMap { $0 }
        #expect(card.count <= 9)
        #expect(card.last == .moveToRecentlyDeleted)
        let all = card + (CommandMenus.share + CommandMenus.documentCardMore).flatMap { $0 }
        #expect(Set(all).count == all.count)
    }

    @Test func toggleAndShortTitles() {
        let favorite = catalog[.favorite]!
        #expect(favorite.title(active: false) == "Add to Favorites")
        #expect(favorite.title(active: true) == "Remove from Favorites")
        #expect(favorite.shortTitle == "Favorite")
        #expect(catalog[.moveToRecentlyDeleted]?.shortTitle == "Delete")
    }

    @Test func shortcutDisplayOrderAndCase() {
        #expect(KeyShortcut("E", [.shift, .command]).display == "⇧⌘E")
        #expect(KeyShortcut("k", [.command, .option, .control, .shift]).display == "⌃⌥⇧⌘K")
        #expect(KeyShortcut("E", .command) == KeyShortcut("e", .command))
    }

    // MARK: Palette

    private func ranked(_ query: String, available: Set<CommandID>? = nil) -> [String] {
        CommandPalette.rank(query, in: catalog, available: available).map(\.title)
    }

    @Test func exactTitleBeatsPrefixBeatsWordStart() {
        #expect(ranked("export").first == "Share or Export…")
        #expect(ranked("dup").first == "Duplicate")
        // A title prefix ("Recently Deleted", the place) beats a later word start (Move to Recently Deleted).
        #expect(ranked("recently del").prefix(2) == ["Recently Deleted", "Move to Recently Deleted"])
    }

    @Test func keywordsAndInitialsMatch() {
        #expect(ranked("trash").contains("Move to Recently Deleted"))
        #expect(ranked("mtrd").contains("Move to Recently Deleted"))
        #expect(ranked("pdf").contains("Share or Export…"))
    }

    @Test func paletteSkipsHiddenUnavailableAndEmpty() {
        #expect(ranked("").isEmpty)
        #expect(!ranked("restore").contains("Restore"))   // only on a deleted card
        #expect(ranked("export", available: [.rename]).isEmpty)
        #expect(ranked("xqz").isEmpty)
    }

    @Test func toggleTitlesAreSearchable() {
        #expect(ranked("remove from fav").first == "Add to Favorites")
    }

    @Test func accentsAndEllipsesAreIgnored() {
        #expect(CommandPalette.normalize("Éxport…") == "export")
    }
}
