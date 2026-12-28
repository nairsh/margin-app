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
        app.buttons["importShowInLibrary"].waitAndTap(timeout: 15)
        app.buttons["notebookTile_Orchard"].waitAndTap(timeout: 15)
        XCTAssertTrue(app.pageCanvas.appears(timeout: 10))
        shot("PDF first page with real text", app)
        tapHome(app)
        librarySearchField(app).enter("Apricot")
        let result = app.buttons["librarySearchResult"].firstMatch
        XCTAssertTrue(result.appears(timeout: 30))
        XCTAssertTrue(result.label.contains("Page 2"), result.label)
        shot("w3-l6-r4-library-search", app)
        result.tap()
        XCTAssertTrue(wait("label == 'Page 2 of 3'", app.staticTexts["currentPageLabel"]))
        openFind(app, typing: "Apricot")
        XCTAssertTrue(app.otherElements["searchHighlight"].firstMatch.appears(timeout: 15))
        shot("PDF notebook search highlighted word", app)
        app.buttons["Next match"].tap()
        XCTAssertTrue(wait("label == 'Page 2 of 3'", app.staticTexts["currentPageLabel"]))
        app.buttons["findDone"].tap()
        XCTAssertFalse(app.otherElements["searchHighlight"].firstMatch.exists)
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

    private func answerPassword(_ password: String, _ app: XCUIApplication) {
        let field = app.secureTextFields.firstMatch
        XCTAssertTrue(field.appears(timeout: 5))
        field.tap()
        field.typeText(password)
        shot("password for a protected PDF", app)
        app.alerts.buttons["Import"].tap()
    }

    /// The same prompt when a protected PDF's pages go into an open notebook.
    func testInsertingAProtectedPDFAsksForItsPassword() {
        useLandscape()
        let app = launchApp(Seed.demoNoPages + ["-MarginTestPDFPages", "3", "-MarginLockedPDF", "YES"])
        let page = app.staticTexts["currentPageLabel"].firstMatch
        XCTAssertTrue(page.appears(timeout: 10))
        let before = Int(page.label.split(separator: " ").last ?? "") ?? 0
        tapMoreItem("insertMenu", app)
        app.buttons["insertPDFButton"].waitAndTap(timeout: 5)
        answerPassword("orchard", app)
        XCTAssertTrue(wait("label ENDSWITH 'of \(before + 3)'", page, timeout: 20))
        shot("protected pages inserted", app)
    }

    /// THE-126: a protected PDF asks for its password in the report. A wrong one says so; the right one opens the PDF,
    /// saved without the password, so its text is found like any other.
    func testProtectedPDFAsksForItsPassword() {
        useLandscape()
        let app = launch(extra: ["-MarginLockedPDF", "YES"])
        let enter = app.buttons["importEnterPassword_Orchard.pdf"]
        enter.waitAndTap(timeout: 15)
        answerPassword("pear", app)
        XCTAssertTrue(app.staticTexts["That password didn’t open this PDF. Try again."].appears(timeout: 10))
        shot("wrong password", app)
        enter.waitAndTap()
        answerPassword("orchard", app)
        let page = app.staticTexts["currentPageLabel"].firstMatch
        XCTAssertTrue(wait("label == 'Page 1 of 3'", page, timeout: 20))
        shot("protected PDF open", app)
        // The outline still leads to its page.
        page.tap()
        app.buttons["goToPageOutline_Apricots"].waitAndTap(timeout: 5)
        XCTAssertTrue(wait("label == 'Page 2 of 3'", page))
        openFind(app, typing: "Apricot")
        XCTAssertTrue(app.otherElements["searchHighlight"].firstMatch.appears(timeout: 15))
        tapHome(app)
        XCTAssertTrue(app.buttons["notebookTile_Orchard"].appears(timeout: 10))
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
    }
}
