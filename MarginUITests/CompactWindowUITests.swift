import XCTest

/// A narrow iPad window (compact width) uses the iPhone layout: the editor's buttons fit, page thumbnails come as a
/// sheet, and the library's Sort, layout and Settings share one More menu. Its own class keeps the window size out of
/// others; teardown restores it.
@MainActor
final class CompactWindowUITests: XCTestCase {
    func testCompactWidth() {
        let app = launchApp(Seed.ai())
        narrowWindow(app)

        for id in ["backToLibraryButton", "toolPen", "undoButton", "redoButton", "editorMoreButton"] {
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

        app.buttons["backToLibraryButton"].tap()   // a narrow window uses the iPhone layout
        let more = app.buttons["libraryMoreButton"]
        XCTAssertTrue(more.appears(timeout: 8), "Sort, layout and Settings share one More menu")
        XCTAssertTrue(app.buttons["newButton"].isHittable)
        shot("library compact")
        more.tap()
        XCTAssertTrue(app.buttons["settingsButton"].appears(timeout: 5))
        XCTAssertTrue(app.buttons["libraryLayoutButton"].exists)
        shot("library menu compact")
        app.buttons["settingsButton"].tap()
        // Every section of the wide sheet is here too, one under the other.
        XCTAssertTrue(app.switches["aiToggle"].appears(timeout: 5))
        for id in ["settingsStartScreen", "settingsDefaultPaper", "settingsItemCounts", "settingsNewTab", "quickNewNotebookSwitch",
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
