import XCTest

/// R4 library search and the M9 ⌘K Quick Open palette (V3.5 phase 4c).
@MainActor
final class SearchPaletteUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        // Pages 2 and 3 of the demo notebook get typed text ("Cell walls…" on page 3).
        let app = launchApp(Seed.demoNoPages + ["-MarginAIFixture", "YES"], canvasTimeout: nil)
        XCTAssertTrue(app.buttons["libraryHomeButton"].appears(timeout: 10))
        tapHome(app)
        return app
    }

    /// A result opened with find, then read on: another tab and back shows find again, on the page that was being read.
    /// The demo notebook has three pages in the tabs fixture, and the typed ones come after them.
    func testFindComesBackWithoutLeavingThePage() {
        let app = launchApp(Seed.tabs + ["-MarginShowPages", "NO", "-MarginAIFixture", "YES"], canvasTimeout: nil)
        XCTAssertTrue(app.buttons["libraryHomeButton"].appears(timeout: 10))
        tapHome(app)
        librarySearchField(app).enter("walls")
        let result = app.button(where: "identifier == 'librarySearchResult' AND label CONTAINS 'Page 5'")
        XCTAssertTrue(result.appears(timeout: 30), app.debugDescription)
        result.tap()
        let label = app.staticTexts["currentPageLabel"].firstMatch, count = app.staticTexts["findCount"]
        XCTAssertTrue(wait("label CONTAINS 'Page 5 of'", label))
        XCTAssertTrue(wait("label CONTAINS ' of '", count))

        label.tap()
        app.buttons["stripPage_1"].waitAndTap()
        XCTAssertTrue(wait("label CONTAINS 'Page 1 of'", label))
        app.documentTab("Chemistry").waitAndTap()
        XCTAssertTrue(wait("isSelected == true", app.documentTab("Chemistry")))
        app.documentTab("Welcome to Margin").tap()
        XCTAssertTrue(wait("isSelected == true", app.documentTab("Welcome to Margin")))
        XCTAssertTrue(wait("label CONTAINS ' of '", count), "find is back with its matches")
        XCTAssertFalse(wait("label CONTAINS 'Page 5 of'", label, timeout: 2), "the page being read stays")
        XCTAssertTrue(label.label.contains("Page 1 of"), label.label)
    }

    func testLibrarySearchOpensTheMatchingPage() {
        let app = launch()
        let search = librarySearchField(app)
        search.enter("walls")
        XCTAssertTrue(app.staticTexts["searchResultsTitle"].appears(timeout: 10))
        let result = app.button(where: "identifier == 'librarySearchResult' AND label CONTAINS 'Page 3'")
        XCTAssertTrue(result.appears(timeout: 30), app.debugDescription)
        shot("R4 search results", app)
        result.tap()
        XCTAssertTrue(wait("label CONTAINS 'Page 3 of'", app.staticTexts["currentPageLabel"]))

        // Find is open on the same word, and Done takes the marks away.
        XCTAssertTrue(wait("label CONTAINS ' of '", app.staticTexts["findCount"]))
        XCTAssertTrue(app.otherElements["searchHighlight"].firstMatch.appears(timeout: 8))
        XCTAssertFalse(app.keyboards.firstMatch.exists, "the page is to be read")
        shot("result opened with find", app)
        app.buttons["findDone"].tap()
        XCTAssertTrue(app.otherElements["searchHighlight"].firstMatch.waitForNonExistence(timeout: 5))

        // The library button comes back to the results, as they were.
        XCTAssertEqual(app.buttons["libraryHomeButton"].label, "Back to Search Results")
        tapLibrary(app)
        XCTAssertTrue(result.appears(timeout: 10))
        XCTAssertEqual(app.textFields["librarySearchField"].value as? String, "walls")
        shot("back at the results", app)

        // The query is remembered as a recent search.
        app.textFields["librarySearchField"].enter("", clearing: 5)
        XCTAssertTrue(app.buttons["recentSearch"].firstMatch.appears(timeout: 5))
        shot("R4 recent searches", app)
    }

    func testCommandKOpensPaletteFiltersAndReturnOpens() {
        let app = launch()
        app.typeKey("k", modifierFlags: .command)
        let palette = app.textFields["quickOpenField"]
        XCTAssertTrue(palette.appears(timeout: 5), "no palette")
        let row = app.descendants(matching: .any).matching(identifier: "quickOpenDocument").firstMatch
        XCTAssertTrue(row.appears(timeout: 5), "no recent documents\n\(app.debugDescription)")
        palette.typeText("Welcome")
        XCTAssertTrue(wait("label BEGINSWITH 'Welcome to Margin'", row), "not filtered: \(row.label)")
        shot("M9 palette filtered", app)
        palette.typeText("\n")
        XCTAssertTrue(app.staticTexts["currentPageLabel"].appears(timeout: 10), "Return did not open")
        XCTAssertTrue(wait("exists == false", palette), "palette still open")

        // ⌘K works from the editor too; a tap outside closes it without acting. (Esc is wired up, but the simulator
        // never delivers it to the focused field, so it is not checked here.)
        app.typeKey("k", modifierFlags: .command)
        XCTAssertTrue(palette.appears(timeout: 5), "no palette from the editor")
        app.point(0.04, 0.5).tap()
        XCTAssertTrue(wait("exists == false", palette), "a tap outside did not close it")
        XCTAssertTrue(app.staticTexts["currentPageLabel"].exists)
    }
}
