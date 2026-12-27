import XCTest

/// Library sort order (date created, name) in the list view, and Duplicate from a notebook's menu.
/// Data: `Seed.testImage` (an empty library).
@MainActor
final class LibrarySortUITests: XCTestCase {
    func testSortChangesOrderAndDuplicateNotebook() {
        let app = launchApp(Seed.testImage, canvasTimeout: nil)
        showLibrary(app)
        createNotebook("Alpha", app)
        tapHome(app)
        XCTAssertTrue(app.buttons["notebookTile_Alpha"].appears(timeout: 10))
        createNotebook("Zebra", app)
        tapHome(app)
        XCTAssertTrue(app.buttons["notebookTile_Zebra"].appears(timeout: 10))
        app.buttons["sortButton"].tap(); app.buttons["List"].tap()
        let alpha = app.buttons["notebookTile_Alpha"], zebra = app.buttons["notebookTile_Zebra"]
        app.buttons["sortButton"].tap(); app.buttons["Date Created"].tap()
        XCTAssertTrue(wait("exists == true", zebra))
        XCTAssertLessThan(zebra.frame.minY, alpha.frame.minY)
        app.buttons["sortButton"].tap(); app.buttons["Name"].tap()
        XCTAssertTrue(waitFor(timeout: 5) { alpha.frame.minY < zebra.frame.minY })
        XCTAssertEqual(app.buttons["sortButton"].value as? String, "Name")
        shot("Library sorted by name", app)
        alpha.press(forDuration: 1)
        app.buttons["Duplicate"].tap()
        XCTAssertTrue(app.buttons["notebookTile_Alpha Copy"].appears(timeout: 5))
        shot("Duplicated notebook", app)
    }
}
