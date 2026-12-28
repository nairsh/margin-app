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
        let app = launch(extra: ["-MarginAIFixture", "YES", "-MarginAIOn", "YES", "-MarginFakeAI", "YES"])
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

    private func answerPassword(_ password: String, _ app: XCUIApplication) {
        let field = app.secureTextFields.firstMatch
        XCTAssertTrue(field.appears(timeout: 5))
        field.tap()
        field.typeText(password)
        shot("password for a protected PDF", app)
        app.alerts.buttons["Import"].firstMatch.tap()   // an alert lists each button twice
    }

    /// The same prompt when a protected PDF's pages go into an open notebook.
    func testInsertingAProtectedPDFAsksForItsPassword() {
        useLandscape()
        let app = launchApp(Seed.demoNoPages + ["-MarginTestPDFPages", "3", "-MarginLockedPDF", "YES"])
        let page = app.staticTexts["currentPageLabel"].firstMatch
        XCTAssertTrue(page.appears(timeout: 10))
        let before = Int(page.label.split(separator: " ").last ?? "") ?? 0
        tapMoreItem("insertPDFButton", app)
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

    /// A long document's handle at the right edge comes with a scroll, and one drag goes to any page (UX-110).
    func testDraggingTheHandleAtTheEdgeGoesThroughTheWholeDocument() {
        continueAfterFailure = false
        let app = launch(pages: 500, extra: ["-MarginSlowMotion", "YES"])   // the handle stays
        let page = app.staticTexts["currentPageLabel"].firstMatch, handle = app.element("fastScrollHandle")
        XCTAssertTrue(page.appears(timeout: 30))
        XCTAssertFalse(handle.exists, "nothing in the way before a scroll")
        app.swipeUp()
        XCTAssertTrue(handle.appears(timeout: 5))
        func number() -> Int { Int(page.label.split(separator: " ").dropFirst().first ?? "") ?? 0 }
        func drag(to y: CGFloat) {
            handle.point(0.5, 0.5).press(forDuration: 0.1, thenDragTo: app.point(0.98, y), withVelocity: .slow, thenHoldForDuration: 0.5)
        }
        drag(to: 0.5)
        XCTAssertTrue(waitFor { (150...350).contains(number()) }, page.label)
        XCTAssertTrue(app.pageCanvas.appears(timeout: 10))
        shot("Handle in the middle of 500 pages", app)
        drag(to: 0.99)
        XCTAssertTrue(wait("label == 'Page 500 of 500'", page), page.label)
        drag(to: 0.02)
        XCTAssertTrue(wait("label == 'Page 1 of 500'", page), page.label)
    }

    /// The page number shows the jump while the pop-over is still closing, and a tap then only finishes closing it.
    private func reopenGoToPage(_ app: XCUIApplication) {
        XCTAssertTrue(app.textFields["goToPageField"].waitForNonExistence(timeout: 5), "the pop-over closes after a jump")
        app.staticTexts["currentPageLabel"].firstMatch.tap()
        guard !app.textFields["goToPageField"].appears(timeout: 5) else { return }
        // Which tap does work says whether the number missed the tap or the pop-over didn't come.
        app.buttons["pagePillButton"].firstMatch.tap()
        let arrow = app.textFields["goToPageField"].appears(timeout: 5)
        XCTFail("a tap on the page number didn't open Go to Page; one on the arrow then \(arrow ? "did" : "didn't either")")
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

        reopenGoToPage(app)
        let field = app.textFields["goToPageField"]
        XCTAssertTrue(field.appears(timeout: 5))
        XCTAssertEqual(field.value as? String, "500")
        field.enter("499\n", clearing: 3)
        XCTAssertTrue(wait("label == 'Page 499 of 500'", page, timeout: 5))
        reopenGoToPage(app)
        field.enter("500\n", clearing: 3)
        XCTAssertTrue(wait("label == 'Page 500 of 500'", page, timeout: 5))
        // Typing replaces the number there: no deleting first.
        reopenGoToPage(app)
        field.waitAndTap()
        field.typeText("7")
        XCTAssertEqual(field.value as? String, "7")
        app.buttons["goToPageSubmit"].tap()
        XCTAssertTrue(wait("label == 'Page 7 of 500'", page, timeout: 5))
        // A page that isn't there says so and stays open for another try.
        reopenGoToPage(app)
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
