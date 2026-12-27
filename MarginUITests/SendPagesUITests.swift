import XCTest

/// THE-139: selected pages go to another notebook, as copies or for good, and Undo takes that back in both.
@MainActor
final class SendPagesUITests: XCTestCase {
    func testCopyThenMovePagesToAnotherNotebookAndUndo() {
        useLandscape()
        let app = launchApp(Seed.tabs + ["-MarginShowPages", "NO"])
        let label = app.staticTexts["currentPageLabel"].firstMatch
        XCTAssertTrue(wait("label ENDSWITH ' of 3'", label), label.label)
        openAllPages(app)
        app.buttons["managePagesSelect"].tap()
        XCTAssertFalse(app.buttons["actionBar_copyTo"].isEnabled, "nothing selected yet")
        app.buttons["pageThumb_1"].tap()
        shot("page actions")

        // Copy: this notebook keeps its pages.
        app.buttons["actionBar_copyTo"].tap()
        let chemistry = app.buttons["sendPagesTo_Chemistry"]
        XCTAssertTrue(chemistry.appears(timeout: 5))
        XCTAssertFalse(app.buttons["sendPagesTo_Welcome to Margin"].exists, "not this notebook")
        XCTAssertFalse(app.buttons["sendPagesConfirm"].isEnabled)
        chemistry.tap()
        XCTAssertTrue(wait("isSelected == true", chemistry))
        shot("copy pages to")
        app.buttons["sendPagesConfirm"].tap()
        XCTAssertTrue(app.element("sendPagesSheet").waitForNonExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["allPagesCount"].label, "3 pages")

        // Move: all but one page can go.
        app.buttons["managePagesSelect"].waitAndTap()
        for page in 1...3 { app.buttons["pageThumb_\(page)"].tap() }
        XCTAssertFalse(app.buttons["actionBar_moveTo"].isEnabled, "a notebook keeps a page")
        app.buttons["pageThumb_1"].tap()
        app.buttons["actionBar_moveTo"].tap()
        chemistry.waitAndTap()
        app.buttons["sendPagesConfirm"].tap()
        XCTAssertTrue(wait("label == '1 page'", app.staticTexts["allPagesCount"]))
        shot("pages moved")
        XCTAssertEqual(pages(ofChemistryIn: app, added: 3), true)
    }

    func testUndoOfAMoveBringsThePagesBack() {
        useLandscape()
        let app = launchApp(Seed.tabs + ["-MarginShowPages", "NO"])
        openAllPages(app)
        app.buttons["managePagesSelect"].tap()
        app.buttons["pageThumb_2"].tap()
        app.buttons["actionBar_moveTo"].tap()
        app.buttons["sendPagesTo_Chemistry"].waitAndTap()
        app.buttons["sendPagesConfirm"].tap()
        XCTAssertTrue(wait("label == '2 pages'", app.staticTexts["allPagesCount"]))
        app.buttons["allPagesUndoButton"].waitAndTap()
        XCTAssertTrue(wait("label == '3 pages'", app.staticTexts["allPagesCount"]))
        XCTAssertEqual(pages(ofChemistryIn: app, added: 0), true)
    }

    private func openAllPages(_ app: XCUIApplication) {
        app.staticTexts["currentPageLabel"].firstMatch.tap()
        app.buttons["showAllPagesButton"].waitAndTap()
        XCTAssertTrue(app.element("allPages").appears(timeout: 5))
    }

    /// Leaves All Pages, opens Chemistry's tab and compares its page count with the one it starts with.
    private func pages(ofChemistryIn app: XCUIApplication, added: Int) -> Bool {
        if app.buttons["allPagesSelectDone"].exists { app.buttons["allPagesSelectDone"].tap() }
        app.buttons["allPagesDone"].tap()
        XCTAssertTrue(app.element("allPages").waitForNonExistence(timeout: 5))
        app.documentTab("Chemistry").tap()
        return wait("label ENDSWITH %@", app.staticTexts["currentPageLabel"].firstMatch, " of \(chemistryPages + added)")
    }
    private let chemistryPages = 1
}
