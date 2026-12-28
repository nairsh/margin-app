import XCTest

/// A narrow iPad window: the editor's buttons fit, page thumbnails come as a sheet, and the library keeps New and search
/// on the page and the rest, with Settings, in its sidebar. Its own class keeps the window size out of others; teardown
/// restores it.
@MainActor
final class CompactWindowUITests: XCTestCase {
    func testCompactWidth() {
        let app = launchApp(Seed.ai())
        narrowWindow(app)

        for id in ["libraryHomeButton", "toolPen", "undoButton", "redoButton", "editorMoreButton"] {
            XCTAssertTrue(app.buttons[id].isHittable, "\(id) fits a narrow window")
        }
        shot("editor compact")
        // Page thumbnails come as a sheet, not a squeezed sidebar.
        tapMoreItem("pageSidebarButton", app)
        let thumbnail = app.buttons["pageThumbnail1"]
        XCTAssertTrue(thumbnail.appears(timeout: 5))
        XCTAssertEqual(thumbnail.label, "Page 1")
        shot("page thumbnails compact")
        thumbnail.tap()
        XCTAssertTrue(wait("exists == false", thumbnail, timeout: 5))
        // The page number opens them too.
        app.staticTexts["currentPageLabel"].point(0.5, 0.5).tap()
        XCTAssertTrue(thumbnail.appears(timeout: 5))
        waitStill(thumbnail)
        thumbnail.tap()
        XCTAssertTrue(wait("exists == false", thumbnail, timeout: 5))

        app.buttons["libraryHomeButton"].tap()
        let options = app.buttons["sortButton"]
        XCTAssertTrue(options.appears(timeout: 8))
        XCTAssertTrue(app.buttons["newButton"].isHittable)
        XCTAssertTrue(app.buttons["librarySearchButton"].isHittable)
        shot("library compact")
        options.tap()
        XCTAssertTrue(app.buttons["Name"].appears(timeout: 5))
        shot("library menu compact")
        app.buttons["Name"].tap()
        app.buttons["listViewButton"].waitAndTap()
        XCTAssertTrue(wait("isSelected == true", app.buttons["listViewButton"]))
        app.buttons["toggleSidebarButton"].waitAndTap()
        app.buttons["settingsButton"].waitAndTap()
        // Every section of the wide sheet is here too, one under the other.
        XCTAssertTrue(app.switches["aiToggle"].appears(timeout: 5))
        for id in ["settingsStartScreen", "settingsDefaultPaper", "settingsItemCounts", "settingsNewTab",
                   "drawWithFingerToggle", "spellcheckToggle", "themePicker", "storageUsed"] {
            XCTAssertTrue(app.descendants(matching: .any)[id].exists, "\(id) can be reached in a narrow window")
        }
        shot("settings compact top")
        let storage = app.descendants(matching: .any)["storageUsed"].firstMatch
        let window = app.windows.firstMatch   // `app.swipeUp()` swipes in the middle of the display, beside a small window
        for _ in 0..<12 where !storage.isHittable {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.8)).press(forDuration: 0.05,
                thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3)))
        }
        shot("settings compact")
        XCTAssertTrue(storage.isHittable, "the last row can be scrolled to")
        app.buttons["settingsDone"].tap()
        XCTAssertTrue(wait("exists == false", app.switches["aiToggle"]))
    }
}
