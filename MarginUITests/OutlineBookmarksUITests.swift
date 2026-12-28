import XCTest

/// PDF outline and page bookmarks: jumps follow the notebook's page order, Go to page lists both, and a bookmark can
/// be renamed (undoable), found in library search and removed there. Data: `Seed.tabs`; `-MarginOutlineTest` adds a
/// 3-page PDF with an outline whose last page was moved to position 2.
@MainActor
final class OutlineBookmarksUITests: XCTestCase {
    private func launch(outline: Bool = false) -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        return launchApp(Seed.tabs + (outline ? ["-MarginOutlineTest", "YES"] : []))
    }

    func testOutlineAndBookmarkJumpUseNotebookPageMapping() {
        // Demo page, then a 3-page PDF with an outline whose last page was moved to position 2.
        let app = launch(outline: true)
        let pageLabel = app.staticTexts["currentPageLabel"]
        app.buttons["Outline"].tap()
        app.buttons["outline_Results"].waitAndTap()
        XCTAssertTrue(wait("label == 'Page 2 of 4'", pageLabel))
        shot("outline jump to reordered PDF page", app)
        tapMoreItem("bookmarkPageButton", app)
        XCTAssertTrue(app.element("pageBookmarkRibbon").appears(timeout: 5))
        app.buttons["outline_Methods"].tap()
        XCTAssertTrue(wait("label == 'Page 4 of 4'", pageLabel))
        app.buttons["Bookmarks"].tap()
        let bookmark = app.buttons["bookmarkPage2"]
        bookmark.waitAndTap()
        XCTAssertTrue(wait("label == 'Page 2 of 4'", pageLabel))
        shot("bookmark jump", app)
    }

    func testGoToPageOutlineUsesReorderedPageNumbersAndShowsBookmarks() {
        let app = launch(outline: true)
        let page = app.staticTexts["currentPageLabel"].firstMatch
        page.tap()
        let results = app.buttons["goToPageOutline_Results"]
        XCTAssertTrue(results.appears(timeout: 5))
        XCTAssertTrue(results.label.contains("2"), results.label)
        XCTAssertTrue(app.staticTexts["goToPageNoBookmarks"].exists)
        XCTAssertFalse(app.buttons["goToPageBookmarks"].exists, "no way into an empty list")
        results.tap()
        XCTAssertTrue(wait("label == 'Page 2 of 4'", page))
        // One tap bookmarks the page, and the popover stays open.
        page.tap()
        let bookmark = app.buttons["goToPageToggleBookmark"]
        bookmark.waitAndTap()
        XCTAssertTrue(wait("label CONTAINS 'Remove Bookmark'", bookmark))
        app.point(0.5, 0.3).tap()
        XCTAssertTrue(wait("exists == false", bookmark))
        XCTAssertTrue(app.element("pageBookmarkRibbon").appears(timeout: 5))

        page.tap()
        XCTAssertTrue(results.appears(timeout: 5))
        XCTAssertTrue(results.isSelected)
        let bookmarks = app.buttons["goToPageBookmarks"]
        XCTAssertTrue(bookmarks.label.contains("Bookmarks (1)"), bookmarks.label)
        shot("w3-l2-b10-outline", app)
        bookmarks.tap()
        XCTAssertTrue(app.buttons["bookmarkPage2"].appears(timeout: 5))
    }

    /// Rename a bookmark from the Bookmarks list (undoable), find it by its title in library search, and remove it
    /// from the search result: the row goes and stays gone while the index catches up.
    func testBookmarkRenameRemoveAndSearch() {
        let app = launch()   // the demo notebook with three pages
        let pageLabel = app.staticTexts["currentPageLabel"]
        app.buttons["pageThumbnail2"].waitAndTap()
        XCTAssertTrue(wait("label == 'Page 2 of 3'", pageLabel))
        tapMoreItem("bookmarkPageButton", app)
        XCTAssertTrue(app.element("pageBookmarkRibbon").appears(timeout: 5))
        app.buttons["Bookmarks"].tap()
        let row = app.buttons["bookmarkPage2"]
        XCTAssertTrue(row.appears(timeout: 5))
        XCTAssertTrue(wait("label CONTAINS 'Page 2'", row), "an untitled bookmark shows its page number")

        row.press(forDuration: 1)
        app.buttons["Rename Bookmark…"].waitAndTap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.appears(timeout: 5))
        let field = alert.textFields.firstMatch
        field.enter("Glossary")
        alert.buttons["Save"].tap()
        XCTAssertTrue(wait("label CONTAINS 'Glossary'", row))
        shot("renamed bookmark", app)

        app.buttons["undoButton"].tap()
        XCTAssertTrue(wait("label CONTAINS 'Page 2' AND NOT (label CONTAINS 'Glossary')", row))
        app.buttons["redoButton"].tap()
        XCTAssertTrue(wait("label CONTAINS 'Glossary'", row))

        tapHome(app)
        let search = librarySearchField(app)
        search.enter("glossary")
        // Only the bookmark title holds this word. The index catches up a couple of seconds after the save.
        let result = app.buttons["librarySearchResult"].firstMatch
        XCTAssertTrue(result.appears(timeout: 20))
        XCTAssertTrue(wait("label CONTAINS 'Bookmark'", result))
        shot("bookmark search result", app)

        result.press(forDuration: 1)
        app.buttons["Remove Bookmark"].waitAndTap()
        XCTAssertTrue(wait("exists == false", result))
        // The save re-runs the search before the delayed re-index; the stale row must not come back meanwhile.
        XCTAssertFalse(result.waitForExistence(timeout: 3), "the removed bookmark's result came back")
        XCTAssertTrue(app.staticTexts["No results for “glossary”"].appears(timeout: 10))   // "No results yet…" while pages are being read
    }

    func testOutlineSegmentHiddenWithoutPDFOutline() {
        let app = launch()
        XCTAssertTrue(app.buttons["Bookmarks"].appears(timeout: 5))
        XCTAssertFalse(app.buttons["Outline"].exists)
    }
}
