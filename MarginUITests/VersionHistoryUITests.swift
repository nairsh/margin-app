import XCTest

/// Page version history: restore a version from seven days ago (one undo takes it back), recover a deleted page, and
/// the history browser in dark mode. Data: `Seed.history`.
@MainActor
final class VersionHistoryUITests: XCTestCase {
    func testRestoreSevenDayVersionAndUndo() {
        let app = launchApp(Seed.history + ["-MarginTransferTest", "YES"])
        if !app.buttons["versionHistoryButton"].isHittable { moreTools(app) }
        app.buttons["versionHistoryButton"].tap()
        let current = app.buttons.matching(identifier: "historyVersion").matching(NSPredicate(format: "label CONTAINS %@", "Current")).firstMatch
        XCTAssertTrue(current.appears(timeout: 10))
        XCTAssertTrue(current.isSelected)
        XCTAssertTrue(app.staticTexts["Page 1 History"].exists, "it says what a restore changes")
        // Restore as Copy waits for the preview; then only Restore is left out, because the page looks like this already.
        XCTAssertTrue(wait("enabled == true", app.buttons["restoreVersionCopyButton"], timeout: 10))
        XCTAssertFalse(app.buttons["restoreVersionButton"].isEnabled)
        shot("History current version", app)
        app.buttons.matching(identifier: "historyVersion").matching(NSPredicate(format: "label CONTAINS %@", "4 items")).firstMatch.tap()
        XCTAssertTrue(wait("enabled == true", app.buttons["restoreVersionButton"], timeout: 10))
        shot("History seven days ago", app)
        app.buttons["restoreVersionButton"].tap()
        let canvas = app.pageCanvas
        XCTAssertTrue(wait("value BEGINSWITH '4 elements'", canvas))
        shot("Restored seven day version", app)
        app.buttons["undoButton"].tap()
        XCTAssertTrue(wait("value BEGINSWITH '5 elements'", canvas))
    }

    func testRecoverDeletedPage() {
        let app = launchApp(Seed.history + ["-MarginTransferTest", "YES"])
        tapMoreItem("Deleted Pages", app)
        XCTAssertTrue(app.buttons["restoreDeletedPageButton"].appears(timeout: 8))
        shot("Deleted pages with content", app)
        app.buttons["restoreDeletedPageButton"].tap()
        XCTAssertTrue(wait("label == 'Page 2 of 2'", app.staticTexts["currentPageLabel"]))
        shot("Recovered deleted page", app)
    }

    func testHistoryAndLibraryInDarkMode() {
        let app = launchApp(Seed.history + ["-MarginTransferTest", "YES"], dark: true)
        if !app.buttons["versionHistoryButton"].isHittable { moreTools(app) }
        app.buttons["versionHistoryButton"].tap()
        XCTAssertTrue(app.buttons["restoreVersionButton"].appears(timeout: 8))
        shot("Dark history browser", app)
        app.buttons["Done"].tap()
        tapHome(app)
        shot("Dark library organisation sidebar", app)
    }
}

/// A narrow iPad window keeps Version History in the More menu; the bar has Undo and Redo. A separate class keeps its window size out of others;
/// teardown restores it.
@MainActor
final class CompactVersionHistoryUITests: XCTestCase {
    func testNarrowIPadWindowRestoresAVersion() {
        let app = launchApp(Seed.history)
        let window = app.windows.firstMatch
        narrowWindow(app, left: 0.35)
        // The toolbar takes its narrow layout some frames after the window has its new size.
        XCTAssertTrue(waitFor { app.buttons["backToLibraryButton"].isHittable && app.buttons["redoButton"].isHittable }, app.debugDescription)
        XCTAssertTrue(waitFor { app.buttons["editorMoreButton"].isHittable })
        let canvas = app.pageCanvas
        shot("Compact iPad editor")
        XCTAssertTrue(waitFor(timeout: 5) {
            abs((canvas.frame.minX - window.frame.minX) - (window.frame.maxX - canvas.frame.maxX)) < 6
        }, "Window \(window.frame), page \(canvas.frame)")
        // The pen button: at this width the toolbar is tight and "Draw with finger" moves to the More menu.
        XCTAssertGreaterThanOrEqual(canvas.frame.minY - app.buttons["toolPen"].frame.maxY, 20)
        tapMoreItem("Version History", app)
        app.buttons.matching(identifier: "historyVersion").matching(NSPredicate(format: "label CONTAINS %@", "4 items")).firstMatch.waitAndTap(timeout: 10)
        shot("Compact iPad history preview")
        XCTAssertTrue(wait("enabled == true", app.buttons["restoreVersionButton"], timeout: 10))
        app.buttons["restoreVersionButton"].tap()
        XCTAssertTrue(wait("value BEGINSWITH '4 elements'", app.pageCanvas))
        app.buttons["undoButton"].tap()
        tapHome(app)
        if !app.buttons["newButton"].appears(timeout: 2), app.buttons["Documents"].exists { app.buttons["Documents"].tap() }
        XCTAssertTrue(app.buttons["newButton"].appears(timeout: 10))
        shot("Compact iPad library")
    }
}
