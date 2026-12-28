import XCTest

/// Home and folders: the way back from a document, the "Get started" row, and a library with many documents.
@MainActor
final class LibraryHomeUITests: XCTestCase {
    /// UX-045, UX-112: a document goes back to the folder it was made in, and is named after it.
    func testADocumentGoesBackToItsFolder() {
        let app = launchApp(Seed.folders)
        tapHome(app)
        app.buttons["folderTile_Projects"].waitAndTap(timeout: 8)
        app.buttons["emptyFolderNewNotebook"].waitAndTap()
        XCTAssertTrue(app.pageCanvas.appears(timeout: 15))
        XCTAssertEqual(app.buttons["libraryHomeButton"].firstMatch.label, "Back to Projects")
        shot("back to the folder", app)
        tapLibrary(app)
        XCTAssertTrue(app.buttons["folderBackButton"].appears(timeout: 5), "in the folder, not on Home")
        XCTAssertTrue(app.button(where: "identifier BEGINSWITH 'notebookTile_' AND label CONTAINS 'Projects · '").appears(timeout: 5))
        shot("in the folder", app)
    }

    /// UX-025: the tour and the import stay on Home after the first notebook, until the row is closed. Settings keeps the tour.
    func testGettingStartedStaysUntilClosed() {
        let app = launchApp(gettingStarted: true, canvasTimeout: nil)
        app.buttons["quickCreateNotebook"].waitAndTap(timeout: 10)
        XCTAssertTrue(app.pageCanvas.appears(timeout: 15))
        tapHome(app)
        let tour = app.buttons["gettingStartedTour"]
        XCTAssertTrue(tour.appears(timeout: 8))
        XCTAssertTrue(app.buttons["gettingStartedImport"].exists)
        shot("get started row", app)
        app.buttons["gettingStartedClose"].tap()
        XCTAssertTrue(waitFor { !tour.exists })
        openSettings(app, section: "about")
        app.buttons["settingsTour"].waitAndTap()
        XCTAssertTrue(app.pageCanvas.appears(timeout: 15), "the tour opens from Settings")
        shot("tour page 1", app)
    }

    /// UX-106: with many documents, Home groups them by date and keeps its controls in reach while it scrolls.
    func testManyDocumentsKeepTheControlsInReach() {
        useLandscape()
        let app = launchApp(Seed.demoNoPages + ["-MarginManyNotebooks", "60"])
        tapHome(app)
        XCTAssertTrue(app.staticTexts["dateGroup_today"].appears(timeout: 10), "grouped by date")
        XCTAssertTrue(app.staticTexts["homeDocumentCount"].label.contains("61"))
        XCTAssertTrue(app.staticTexts["homeDocumentCount"].exists)
        shot("home with many", app)
        for _ in 0..<3 { app.swipeUp() }
        XCTAssertTrue(app.element("pinnedHeader").appears(timeout: 5))
        shot("home scrolled", app)
        app.buttons["listViewButton"].tap()
        XCTAssertTrue(wait("isSelected == true", app.buttons["listViewButton"]))
        app.buttons["libraryFilterButton"].tap()
        app.buttons["PDFs"].waitAndTap()
        XCTAssertTrue(wait("value == 'PDFs'", app.buttons["libraryFilterButton"]))
        shot("home scrolled as a list of PDFs", app)
    }

    /// The pinned header leaves the recovery banner in sight, and an upright page still has Sort, Grid and List.
    func testPinnedHeaderUprightUnderTheRecoveryBanner() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(Seed.demoNoPages + ["-MarginManyNotebooks", "60", "-MarginRecoveredNoticeTest", "YES", "-MarginRecoveredNoticeCount", "1"])
        tapHome(app)
        let message = app.staticTexts["recoveryMessage"].firstMatch
        XCTAssertTrue(message.appears(timeout: 10))
        for _ in 0..<2 { app.swipeUp() }
        let header = app.element("pinnedHeader")
        XCTAssertTrue(header.appears(timeout: 5))
        shot("pinned header under the banner", app)
        XCTAssertGreaterThanOrEqual(header.frame.minY, message.frame.maxY)
        app.buttons["sortButton"].tap()
        app.buttons["sortName"].waitAndTap()
        XCTAssertTrue(wait("value == 'Name'", app.buttons["sortButton"]))
        XCTAssertFalse(app.staticTexts["dateGroup_earlier"].exists, "no dates between names")
        // At its place on the screen: XCTest calls it covered by the documents that scrolled under the banner.
        app.buttons["recoveryDismissButton"].point(0.5, 0.5).tap()
        XCTAssertTrue(wait("exists == false", message), "a finger reaches Dismiss")

        // A window too narrow for the Grid and List buttons, but not yet the iPhone's layout: they are in the Sort menu.
        // The window stays centred while its corner is dragged, so it gets narrower by twice the way of the finger.
        let window = app.windows.firstMatch
        addTeardownBlock { @MainActor in self.restoreFullScreen(app) }
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.992, dy: 0.994)).press(forDuration: 0.1,
            thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.815, dy: 0.9)), withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(waitFor { (600..<700).contains(window.frame.width) }, "\(window.frame)")
        for _ in 0..<2 { app.swipeUp() }
        XCTAssertTrue(header.appears(timeout: 5))
        shot("pinned header in a narrow window", app)
        XCTAssertFalse(app.buttons["listViewButton"].exists)
        app.buttons["sortButton"].tap()
        XCTAssertTrue(app.buttons["sortName"].appears(timeout: 5))
        app.buttons["listViewButton"].waitAndTap()
        XCTAssertTrue(wait("exists == false", app.buttons["listViewButton"]))
    }
}
