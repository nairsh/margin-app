import XCTest

/// Undo notices: deleting a page shows "Page 1 deleted." with Undo (cleared by a later edit, still undoable after a
/// relaunch), and undoing a change that was partly edited on another device explains what was kept.
/// Also: Delete page targets the visible page and asks first. Data: `Seed.transfers` (`-MarginSkippedTitle` seeds the
/// remote edit) and the demo notebook.
@MainActor
final class UndoNoticesUITests: XCTestCase {
    func testNoticesLight() { notices(dark: false) }
    func testNoticesDark() { notices(dark: true) }

    func testALaterEditClearsTheUndoNotice() {
        let app = launchApp(Seed.transfers)
        deletePage(app)
        XCTAssertTrue(app.buttons["noticeUndoButton"].appears(timeout: 5))
        app.pageCanvas.drag(from: (0.2, 0.62), to: (0.6, 0.66))
        // Its Undo would now take back the stroke, not the delete.
        XCTAssertTrue(waitFor { !app.buttons["noticeUndoButton"].exists })
    }

    func testOpeningATextBoxClearsTheUndoNotice() {
        let app = launchApp(Seed.transfers)
        deletePage(app)
        XCTAssertTrue(app.buttons["noticeUndoButton"].appears(timeout: 5))
        app.buttons["toolText"].tap()
        app.pageCanvas.point(0.3, 0.62).tap()
        // Its Undo would take back the words typed here, not the delete.
        XCTAssertTrue(waitFor(timeout: 4) { !app.buttons["noticeUndoButton"].exists }, "before it goes by itself, after 10 s")
    }

    func testDeleteUndoSurvivesRelaunch() {
        let app = launchApp(Seed.transfers)
        deletePage(app)
        XCTAssertTrue(app.staticTexts["Page 1 deleted."].appears(timeout: 5))
        tapHome(app)
        XCTAssertTrue(app.buttons["notebookTile_Welcome to Margin"].appears(timeout: 8))
        relaunch(app)
        app.buttons["notebookTile_Welcome to Margin"].waitAndTap(timeout: 15)
        XCTAssertTrue(app.buttons["undoButton"].appears(timeout: 15))
        XCTAssertTrue(waitFor { app.buttons["undoButton"].isEnabled })
        app.buttons["undoButton"].tap()
        XCTAssertTrue(waitFor { app.staticTexts["currentPageLabel"].label == "Page 1 of 2" })
    }

    func testDeleteTargetsVisiblePageConfirmsAndUndoRestores() {
        let app = launchApp(Seed.demoNoPages + ["-MarginForcePencilOnly", "YES"], canvasTimeout: 10)
        tapMoreItem("addPageButton", app)
        XCTAssertTrue(wait("label == %@", app.staticTexts["currentPageLabel"], "Page 2 of 2"))
        app.buttons["pageSidebarButton"].tap()
        // Adding a page scrolls to it with an animation; a thumbnail tap that lands mid-scroll can be overridden,
        // so tap again until page 1 is current.
        let page = app.staticTexts["currentPageLabel"]
        for _ in 0..<3 where page.label != "Page 1 of 2" {
            app.buttons["pageThumbnail1"].tap()
            _ = wait("label == 'Page 1 of 2'", page)
        }
        XCTAssertTrue(wait("label == 'Page 1 of 2'", page))
        app.buttons["pageSidebarButton"].tap()
        let canvas = app.pageCanvas
        let start = app.point(0.5, 0.65)
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -150)), withVelocity: .slow, thenHoldForDuration: 0.5)
        XCTAssertTrue(wait("label == %@", app.staticTexts["currentPageLabel"], "Page 1 of 2"))
        tapMoreItem("Delete Page", app)
        let confirm = app.buttons["confirmDeletePageButton"].firstMatch
        XCTAssertTrue(confirm.appears(timeout: 5))
        XCTAssertEqual(confirm.label, "Delete Page 1")
        XCTAssertTrue(waitCount(4, canvas))
        shot("Confirm visible page deletion", app)
        if app.buttons["Cancel"].exists { app.buttons["Cancel"].tap() }
        else { app.point(0.05, 0.5).tap() }
        XCTAssertTrue(waitCount(4, canvas))
        tapMoreItem("Delete Page", app)
        app.buttons["confirmDeletePageButton"].firstMatch.tap()
        XCTAssertTrue(wait("label == %@", app.staticTexts["currentPageLabel"], "Page 1 of 1"))
        XCTAssertTrue(waitCount(0, app.pageCanvas))
        XCTAssertTrue(app.buttons["noticeUndoButton"].exists)
        app.buttons["noticeUndoButton"].tap()
        XCTAssertTrue(waitCount(4, app.pageCanvas))
        shot("Deleted page restored with ink", app)
    }

    private func notices(dark: Bool) {
        var app = launchApp(Seed.transfers, dark: dark)
        deletePage(app)
        XCTAssertTrue(app.staticTexts["Page 1 deleted."].appears(timeout: 5))
        assertControls(app, ["noticeUndoButton"])
        shot("Deleted page notice \(dark ? "dark" : "light")")
        app.buttons["noticeUndoButton"].tap()
        XCTAssertTrue(waitFor { app.staticTexts["currentPageLabel"].label == "Page 1 of 2" })
        app.terminate()
        app = launchApp(Seed.transfers + ["-MarginSkippedTitle", "YES"], dark: dark)
        XCTAssertTrue(app.staticTexts["Remote title"].appears(timeout: 10))
        XCTAssertTrue(waitFor { app.buttons["undoButton"].isEnabled })
        app.buttons["undoButton"].tap()
        let text = "Part of this change was edited on another device, so it was kept."
        XCTAssertTrue(app.staticTexts[text].appears(timeout: 5))
        XCTAssertFalse(app.buttons["noticeUndoButton"].exists)
        XCTAssertTrue(app.buttons["undoButton"].isEnabled, "older undo remains available in the toolbar")
        shot("Skipped change notice \(dark ? "dark" : "light")")
    }
}

/// Deletes the current page from the "…" menu and confirms.
@MainActor func deletePage(_ app: XCUIApplication) {
    tapMoreItem("Delete Page", app)
    app.buttons["confirmDeletePageButton"].firstMatch.tap()
}
