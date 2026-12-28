import XCTest

/// A damaged library.json and notebook.json are repaired from the library, only after a confirmation (THE-48).
/// `-MarginDamagedFiles` cuts both off before they are read.
@MainActor
final class RepairUITests: XCTestCase {
    func testDamagedLibraryAndNotebookAreRepaired() {
        let app = launchApp(Seed.folders)
        relaunch(app, ["-MarginDamagedFiles", "YES"])

        let library = app.buttons["repairLibraryButton"], notebooks = app.buttons["repairNotebooksButton"]
        XCTAssertTrue(library.appears(timeout: 15), "the damage is told at launch")
        XCTAssertFalse(app.alerts["Something went wrong"].exists, "once, not in an alert too")
        XCTAssertTrue(app.element("libraryUnreadable").exists)
        XCTAssertFalse(app.staticTexts["Room for your next idea"].exists, "it doesn't look like an empty library")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "“Welcome to Margin”")).firstMatch.exists, "the notebook is named")
        XCTAssertTrue(notebooks.exists)
        XCTAssertFalse(app.buttons["sidebarFolder_School"].exists)
        shot("Damaged files", app)

        library.tap()
        XCTAssertTrue(app.buttons["Repair"].firstMatch.appears(timeout: 5), "it asks first")
        shot("Repair folders and tags", app)
        app.buttons["Repair"].firstMatch.tap()
        XCTAssertTrue(app.buttons["sidebarFolder_School"].appears(timeout: 8), "the folders are back")
        XCTAssertTrue(waitFor { !library.exists })

        waitStill(notebooks)
        notebooks.tap()
        app.buttons["Repair"].firstMatch.waitAndTap()
        let tile = app.buttons["notebookTile_Welcome to Margin"]
        XCTAssertTrue(tile.appears(timeout: 8), "the notebook is back under its title")
        XCTAssertTrue(waitFor { !notebooks.exists })
        shot("Repaired", app)

        tile.tap()
        XCTAssertTrue(waitCount(5, app.pageCanvas), "its page kept everything on it")
    }
}
