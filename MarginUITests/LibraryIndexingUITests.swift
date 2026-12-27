import XCTest

@MainActor
final class LibraryIndexingUITests: XCTestCase {
    func testIndexFailureExplainsThatNotesAreSafe() {
        let app = launch(extra: ["-MarginForceIndexFailure", "YES"])
        let message = app.element("indexingError")
        XCTAssertTrue(message.appears(timeout: 15))
        XCTAssertTrue(message.label.contains("Your notes are safe"))
        shot("w3-l6-b5-index-error", app)
    }

    /// The index is the app's business: Home says nothing while it is built or when it is done.
    func testIndexingIsQuietOnHome() {
        let app = launch()
        XCTAssertTrue(app.buttons["notebookTile_Welcome to Margin"].appears(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["indexingProgress"].firstMatch.appears(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["libraryNotice"].firstMatch.exists)
        shot("w3-l6-b5-index-finished", app)
    }

    private func launch(extra: [String] = []) -> XCUIApplication {
        useLandscape()
        let app = launchApp(Seed.demoNoPages + extra, canvasTimeout: nil)
        tapHome(app)
        return app
    }
}
