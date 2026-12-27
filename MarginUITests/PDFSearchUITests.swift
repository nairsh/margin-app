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
