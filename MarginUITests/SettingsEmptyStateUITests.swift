import XCTest

/// Phase 4d: Settings as a sheet on iPad (R5, S4a) and the empty states (N15a empty folder, N15b first launch).
@MainActor
final class SettingsEmptyStateUITests: XCTestCase {
    private func launch(demo: Bool) -> XCUIApplication {
        let app = launchApp(demo ? Seed.demo : [], canvasTimeout: nil)
        if demo { tapHome(app) }   // the demo opens its notebook
        return app
    }

    func testSettingsSheetChangesThemeAndCloses() {
        let app = launch(demo: true)
        app.buttons["settingsButton"].waitAndTap(timeout: 10)
        let appearance = app.buttons["settingsSection_appearance"]
        XCTAssertTrue(appearance.appears(timeout: 5), "Settings opens as a sheet with its sections")
        XCTAssertEqual(app.buttons["settingsSection_sync"].label, "Backup", "nothing about sync while it is off")
        XCTAssertEqual(app.staticTexts["settingsPageTitle"].label, "General")
        appearance.tap()
        XCTAssertTrue(wait("label == 'Appearance'", app.staticTexts["settingsPageTitle"]))
        let dark = app.element("themePicker").buttons["Dark"]
        XCTAssertTrue(dark.appears(timeout: 5))
        XCTAssertFalse(dark.isSelected)
        dark.tap()
        XCTAssertTrue(wait("isSelected == true", dark))
        shot("4d Settings Appearance dark", app)
        // Back to System so the theme does not leak into the next test (reset also clears it).
        app.descendants(matching: .any)["themePicker"].buttons["System"].tap()
        app.buttons["settingsDone"].tap()
        XCTAssertTrue(wait("exists == false", app.buttons["settingsSection_appearance"]))
    }

    /// THE-138: the sidebar's own layout. What is hidden stays under More, and the choice is remembered. THE-143: a folder
    /// can be made from the sidebar.
    func testCustomizeSidebarAndInlineDocuments() {
        useLandscape()
        let app = launch(demo: true)
        // Recents lists its documents in the sidebar; See All opens the page.
        let inline = app.element("sidebar_recents_Welcome to Margin"), home = app.buttons["libraryHomeButton"]
        XCTAssertTrue(inline.appears(timeout: 10))
        XCTAssertTrue(app.staticTexts["No favorites yet"].exists)
        shot("sidebar before", app)
        let recents = app.buttons["sidebarRecents"]
        recents.tap()
        XCTAssertTrue(wait("isSelected == true", recents))
        home.tap()
        XCTAssertTrue(wait("isSelected == true", home))
        // The Customize button is on Home's line and doesn't open Home.
        XCTAssertEqual(app.buttons["customizeSidebarButton"].frame.midY, home.frame.midY, accuracy: 4)
        // Hide Favorites: it moves under More.
        app.buttons["customizeSidebarButton"].tap()
        let toggle = app.switches["sidebarItem_favorites"]
        XCTAssertTrue(toggle.appears(timeout: 5))
        shot("customize sidebar", app)
        tapSwitch(toggle)
        XCTAssertTrue(wait("value == '0'", toggle))
        app.point(0.7, 0.9).tap()
        XCTAssertTrue(wait("exists == false", toggle))
        let favorites = app.buttons["sidebarFavorites"], more = app.buttons["sidebarMore"]
        XCTAssertFalse(favorites.exists)
        more.waitAndTap()
        XCTAssertTrue(favorites.appears(timeout: 5), "under More")
        XCTAssertTrue(app.buttons["settingsButton"].isHittable)
        shot("sidebar with More open", app)
        relaunch(app)
        XCTAssertTrue(more.appears(timeout: 15), "remembered")
        XCTAssertTrue(inline.exists, "Recents still lists its documents")
        XCTAssertFalse(app.buttons["sidebarAddFolder"].exists, "one New Folder button is enough while there are no folders")
        app.buttons["sidebarNewFolder"].tap()
        XCTAssertTrue(app.textFields["folderNameField"].appears(timeout: 5))
    }

    /// THE-149: a dragged row lands above the row it is dropped on from its top half, and below it from its bottom half.
    func testDraggingSidebarItemsDropsThemAboveOrBelowTheTarget() {
        useLandscape()
        let app = launch(demo: true)
        app.buttons["customizeSidebarButton"].waitAndTap(timeout: 10)
        let rows = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH 'sidebarItem_'"))
        func row(_ name: String) -> XCUIElement { app.switches["sidebarItem_\(name)"] }
        func order() -> [String] {
            rows.allElementsBoundByIndex.sorted { $0.frame.minY < $1.frame.minY }.map { String($0.identifier.dropFirst("sidebarItem_".count)) }
        }
        func drag(_ name: String, onto target: String, _ y: CGFloat, gives expected: [String]) {
            row(name).point(0.2, 0.5).press(forDuration: 0.6, thenDragTo: row(target).point(0.2, y), withVelocity: .slow, thenHoldForDuration: 0.5)
            XCTAssertTrue(waitFor { order() == expected }, "\(name) onto \(target): \(order())")
        }
        XCTAssertTrue(row("trash").appears(timeout: 5))
        waitStill(row("trash"))
        XCTAssertEqual(order(), ["recents", "favorites", "folders", "tags", "smartFolders", "trash"])
        drag("recents", onto: "folders", 0.15, gives: ["favorites", "recents", "folders", "tags", "smartFolders", "trash"])
        drag("tags", onto: "favorites", 0.85, gives: ["favorites", "tags", "recents", "folders", "smartFolders", "trash"])
        drag("favorites", onto: "trash", 0.85, gives: ["tags", "recents", "folders", "smartFolders", "trash", "favorites"])
        drag("favorites", onto: "tags", 0.15, gives: ["favorites", "tags", "recents", "folders", "smartFolders", "trash"])
        shot("sidebar items reordered", app)
    }

    func testLandscapeSettingsLaunchAndStoredDefaults() {
        useLandscape()
        // With a sync state, so the Sync & backup page is there.
        let app = launchApp(["-MarginOpenSettings", "YES", "-MarginSyncFixture", "sync-offline"], canvasTimeout: nil)
        let title = app.staticTexts["settingsPageTitle"]
        XCTAssertTrue(title.appears(timeout: 10))
        XCTAssertEqual(title.label, "General")
        XCTAssertGreaterThan(app.windows.firstMatch.frame.width, app.windows.firstMatch.frame.height)
        shot("w3-l7-R5-settings", app)
        app.buttons["settingsSection_sync"].tap()
        XCTAssertTrue(wait("label == 'Sync & backup'", title))
        XCTAssertTrue(app.staticTexts["Keep both"].exists ||
                      app.descendants(matching: .any).matching(NSPredicate(format: "value == 'Keep both'")).firstMatch.exists)
        shot("w3-l7-S1-sync-backup", app)
        app.buttons["settingsSection_appearance"].tap()
        XCTAssertTrue(wait("label == 'Appearance'", title))
        shot("w3-l7-S4a-appearance", app)
        app.buttons["settingsSection_general"].tap()
        let paper = app.buttons["settingsDefaultPaper"]
        paper.tap()
        app.buttons["Template"].tap()
        app.buttons["Squared"].tap()
        XCTAssertTrue(wait("label CONTAINS 'Squared'", paper))
        app.buttons["settingsStartScreen"].tap()
        // Landscape keeps the sidebar's Recents behind the sheet; tap the menu's.
        app.button(where: "label == 'Recents' AND identifier != 'sidebarRecents'").tap()
        app.terminate()

        app.launchArguments = ["-MarginUITestReset", "YES", "-MarginUITestResume", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["sidebarRecents"].appears(timeout: 10))
        XCTAssertTrue(wait("isSelected == true", app.buttons["sidebarRecents"]))
        app.buttons["libraryHomeButton"].tap()
        app.buttons["quickCreateNotebook"].waitAndTap(timeout: 8)
        let canvas = app.pageCanvas(showing: "paper=grid")
        XCTAssertTrue(canvas.appears(timeout: 10))
    }

    func testLibrarySwitchesChangeSidebarAndTabBehavior() {
        useLandscape()
        let app = launchApp(["-MarginSyncFixture", "library-restore-backup", "-MarginOpenSettings", "YES"], canvasTimeout: nil)
        let newTab = app.switches["settingsNewTab"]
        XCTAssertTrue(newTab.appears(timeout: 10))
        XCTAssertEqual(newTab.value as? String, "0")
        app.buttons["settingsDone"].tap()
        let fieldNotes = app.buttons["notebookTile_Field Notes"]
        fieldNotes.waitAndTap(timeout: 10)
        tapHome(app)
        let new = app.buttons["newButton"]
        new.tap()
        app.buttons["newFolderMenuItem"].tap()
        app.textFields["folderNameField"].enter("Counted Folder")
        app.buttons["createFolderButton"].tap()
        let folder = app.buttons["sidebarFolder_Counted Folder"]
        folder.waitAndTap()
        app.buttons["emptyFolderNewNotebook"].tap()
        XCTAssertTrue(app.pageCanvas.appears(timeout: 10))
        tapHome(app)
        folder.tap()
        XCTAssertTrue(wait("label == 'Counted Folder, 1'", folder))
        app.buttons["settingsButton"].tap()
        let counts = app.switches["settingsItemCounts"]
        XCTAssertTrue(counts.appears(timeout: 5))
        tapSwitch(counts)
        XCTAssertTrue(wait("value == '0'", counts))
        tapSwitch(newTab)
        XCTAssertTrue(wait("value == '1'", newTab))
        // The 28 pt switch takes a finger just above and just below it too.
        for (dy, value) in [(CGFloat(-19), "0"), (19, "1")] {
            newTab.point(1, 0.5).withOffset(CGVector(dx: -23, dy: dy)).tap()
            XCTAssertTrue(wait("value == '\(value)'", newTab), "a tap \(dy) pt from the middle")
        }
        app.buttons["settingsDone"].tap()
        XCTAssertTrue(wait("label == 'Counted Folder'", folder))
        app.button(where: "identifier BEGINSWITH 'notebookTile_' AND label CONTAINS 'Counted Folder · '").waitAndTap()
        app.documentTab("Field Notes").waitAndTap()
        app.buttons["Close Field Notes"].tap()
        tapHome(app)
        fieldNotes.waitAndTap()
        let tabs = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'documentTab_'"))
        XCTAssertEqual(tabs.count, 2)
        app.terminate()

        app.launchArguments = ["-MarginUITestReset", "YES", "-MarginUITestResume", "YES", "-MarginOpenSettings", "YES"]
        app.launch()
        XCTAssertTrue(counts.appears(timeout: 10))
        XCTAssertEqual(counts.value as? String, "0")
        XCTAssertEqual(newTab.value as? String, "1")
    }

    private func tapSwitch(_ element: XCUIElement) {
        element.point(1, 0.5).withOffset(CGVector(dx: -23, dy: 0)).tap()
    }

    func testEmptyLibraryShowsFirstLaunch() {
        let app = launch(demo: false)
        XCTAssertTrue(app.staticTexts["firstLaunchTitle"].appears(timeout: 10))
        XCTAssertTrue(app.buttons["tourCard"].exists)
        XCTAssertTrue(app.buttons["importFromGoodNotes"].exists)
        XCTAssertTrue(app.buttons["quickCreateNotebook"].exists)
        shot("4d First launch", app)
        app.buttons["tourCard"].tap()
        XCTAssertTrue(app.pageCanvas.appears(timeout: 10), "the tour opens as a notebook")
    }

    func testNewFolderShowsEmptyState() {
        let app = launch(demo: true)
        app.buttons["newButton"].waitAndTap(timeout: 10)
        app.buttons["newFolderMenuItem"].tap()
        app.textFields["folderNameField"].enter("Empty One\n")
        app.buttons["createFolderButton"].tap()
        let folder = app.buttons["sidebarFolder_Empty One"]
        folder.waitAndTap()
        XCTAssertTrue(app.staticTexts["This folder is empty"].appears(timeout: 5))
        XCTAssertTrue(app.buttons["emptyFolderNewNotebook"].exists)
        XCTAssertTrue(app.buttons["emptyFolderImport"].exists)
        shot("4d Empty folder", app)
    }
}

/// Opens Settings and, on iPad in regular width (the R5 sheet), the given section. Compact widths show every
/// group on one page, so there is nothing to choose.
@MainActor func openSettings(_ app: XCUIApplication, section: String) {
    app.buttons["settingsButton"].tap()
    let item = app.buttons["settingsSection_\(section)"]
    if item.appears(timeout: 3) { item.tap() }
}

/// Closes the Settings sheet when one is showing.
@MainActor func closeSettings(_ app: XCUIApplication) {
    let done = app.buttons["settingsDone"]
    if done.appears(timeout: 2) { done.tap() }
}
