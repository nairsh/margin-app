import XCTest

@MainActor
final class PDFSearchUITests: XCTestCase {
    private func launch(pages: Int = 3, extra: [String] = []) -> XCUIApplication {
        let app = launchApp(Seed.demoNoPages + ["-MarginTestPDFPages", "\(pages)", "-MarginForcePencilOnly", "YES"] + extra, canvasTimeout: nil)
        importTestPDF(app)
        return app
    }

    func testImportPDFLibrarySearchAndNotebookHighlights() {
        useLandscape()
        let app = launch()
        XCTAssertTrue(app.pageCanvas.appears(timeout: 20), "one imported PDF opens by itself")
        XCTAssertFalse(app.buttons["importShowInLibrary"].exists, "nothing to close first")
        shot("PDF first page with real text", app)
        tapHome(app)
        librarySearchField(app).enter("Apricot")
        let result = app.buttons["librarySearchResult"].firstMatch
        XCTAssertTrue(result.appears(timeout: 30))
        XCTAssertTrue(result.label.contains("Page 2"), result.label)
        shot("w3-l6-r4-library-search", app)
        result.tap()
        XCTAssertTrue(wait("label == 'Page 2 of 3'", app.staticTexts["currentPageLabel"]))
        XCTAssertEqual(app.textFields["findField"].value as? String, "Apricot", "find is open on the word")
        XCTAssertTrue(app.otherElements["searchHighlight"].firstMatch.appears(timeout: 15))
        shot("PDF notebook search highlighted word", app)
        XCTAssertTrue(app.buttons["findScope_pdf"].exists, "the page is a PDF")
        XCTAssertFalse(app.buttons["findNext"].isEnabled, "it is the only match")
        XCTAssertTrue(wait("label == 'Page 2 of 3'", app.staticTexts["currentPageLabel"]))
        app.buttons["findDone"].tap()
        XCTAssertFalse(app.otherElements["searchHighlight"].firstMatch.exists)
    }

    /// Four scopes and the Ask AI panel, upright: the scopes get their own line, and the field and Done stay usable.
    func testFindBarFitsBesideAskAI() {
        let app = launch(extra: ["-MarginAIOn", "YES", "-MarginFakeAI", "YES"])
        XCTAssertTrue(app.pageCanvas.appears(timeout: 20))
        tapMoreItem("askAIPageMenuButton", app)
        let panel = app.buttons["askAICloseButton"]
        XCTAssertTrue(panel.appears(timeout: 8))
        let field = openFind(app, typing: "Apricot")
        XCTAssertTrue(wait("label == '1 of 1'", app.staticTexts["findCount"], timeout: 30))
        let bar = app.otherElements["findBar"].frame, done = app.buttons["findDone"], scope = app.buttons["findScope_pdf"]
        XCTAssertGreaterThan(field.frame.width, 60, "room for the words")
        for element in [done, scope, app.buttons["findNext"]] {
            XCTAssertTrue(element.exists && element.frame.minX >= bar.minX && element.frame.maxX <= bar.maxX, "\(element.frame) in \(bar)")
        }
        XCTAssertTrue(done.isHittable)
        shot("find bar beside Ask AI", app)
        scope.tap()
        XCTAssertTrue(wait("isSelected == true", scope))
        done.tap()
        XCTAssertTrue(app.otherElements["findBar"].waitForNonExistence(timeout: 5))
    }

    func testMixedImportReportsEachFileAndKeepsTheImportedNotebook() {
        useLandscape()
        let app = launch(extra: ["-MarginMixedImportFixture", "YES"])
        let show = app.buttons["importShowInLibrary"]
        XCTAssertTrue(show.appears(timeout: 15))
        XCTAssertTrue(app.staticTexts["1 of 2 files imported"].exists)
        for name in ["Orchard.pdf", "Unreadable fixture.pdf"] {
            XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch.exists)
        }
        shot("w3-l6-s3b-import-report", app)
        show.tap()
        XCTAssertTrue(app.buttons["notebookTile_Orchard"].appears(timeout: 8))
    }

    func testFiveHundredPagePDFImportOpenAndScrollBenchmark() {
        let app = launch(pages: 500)
        XCTAssertTrue(app.staticTexts["benchmarkMemory"].appears(timeout: 30))
        print("[app-bench] \(app.otherElements["editorNotice"].debugDescription)")
        print("[app-bench] initial \(app.staticTexts["benchmarkMemory"].label)")
        for _ in 0..<15 { app.swipeUp(velocity: .fast) }
        print("[app-bench] after scrolling \(app.staticTexts["benchmarkMemory"].label), \(app.staticTexts["currentPageLabel"].label)")
        shot("500-page PDF after scrolling memory", app)
        tapMoreItem("benchmarkLastPage", app)
        XCTAssertTrue(wait("label == 'Page 500 of 500'", app.staticTexts["currentPageLabel"]))
        print("[app-bench] last page \(app.staticTexts["benchmarkMemory"].label)")
        shot("500-page PDF last page bounded tiles", app)
        XCTAssertTrue(app.pageCanvas.exists)
    }

    func testGoToPageScrubberAndFieldReachPage500() {
        continueAfterFailure = false
        useLandscape()
        let app = launch(pages: 500)
        let page = app.staticTexts["currentPageLabel"].firstMatch
        XCTAssertTrue(page.appears(timeout: 30))
        XCTAssertEqual(page.label, "Page 1 of 500")
        page.tap()
        XCTAssertTrue(app.staticTexts["goToPageCount"].appears(timeout: 5))
        XCTAssertEqual(app.staticTexts["goToPageCount"].label, "of 500")
        shot("w3-l2-b10-500-page-pdf", app)

        let slider = app.sliders["goToPageScrubber"]
        XCTAssertTrue(slider.exists)
        slider.point(0.98, 0.5).tap()
        XCTAssertTrue(wait("label == 'Page 500 of 500'", page, timeout: 5))

        page.tap()
        let field = app.textFields["goToPageField"]
        XCTAssertTrue(field.appears(timeout: 5))
        XCTAssertEqual(field.value as? String, "500")
        field.enter("499\n", clearing: 3)
        XCTAssertTrue(wait("label == 'Page 499 of 500'", page, timeout: 5))
        page.tap()
        field.enter("500\n", clearing: 3)
        XCTAssertTrue(wait("label == 'Page 500 of 500'", page, timeout: 5))
        // Typing replaces the number there: no deleting first.
        page.tap()
        field.waitAndTap()
        field.typeText("7")
        XCTAssertEqual(field.value as? String, "7")
        app.buttons["goToPageSubmit"].tap()
        XCTAssertTrue(wait("label == 'Page 7 of 500'", page, timeout: 5))
        // A page that isn't there says so and stays open for another try.
        page.tap()
        field.enter("501\n")
        let error = app.staticTexts["goToPageError"]
        XCTAssertTrue(error.appears(timeout: 5))
        XCTAssertEqual(error.label, "Enter a page from 1 to 500.")
        shot("Go to page 501 of 500", app)
        XCTAssertTrue(field.exists)
        field.enter("12", clearing: 3)
        XCTAssertTrue(error.waitForNonExistence(timeout: 5))
        field.typeText("\n")
        XCTAssertTrue(wait("label == 'Page 12 of 500'", page, timeout: 5))
    }
}
