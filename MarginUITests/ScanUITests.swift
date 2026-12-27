import XCTest

/// Scanning paper: a new document from the library, pages into the open one. `-MarginScanFixture` stands in for the
/// camera, which a simulator doesn't have, with two pages.
@MainActor
final class ScanUITests: XCTestCase {
    func testScanANewDocumentAndIntoTheOpenOne() {
        let app = launchApp(Seed.testImage + ["-MarginScanFixture", "YES"], canvasTimeout: nil)
        showLibrary(app)
        app.buttons["newButton"].tap()
        app.buttons["command.app.scanDocument"].tap()
        let page = app.staticTexts["currentPageLabel"]
        XCTAssertTrue(page.appears(timeout: 15), "the scan opens")
        XCTAssertTrue(wait("label == 'Page 1 of 2'", page))
        shot("Scanned document", app)

        tapMoreItem("insertMenu", app)
        app.buttons["scanPagesMenuButton"].tap()
        XCTAssertTrue(wait("label == 'Page 2 of 4'", page), "after the page on screen, which then shows the first new one")
        shot("Scanned pages inserted", app)

        tapHome(app)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Scan '")).firstMatch.appears(timeout: 8))
    }
}
