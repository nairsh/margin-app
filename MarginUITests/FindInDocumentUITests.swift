import XCTest

/// In-document find on regular width (V3.5 phase 5d, Figma T4). Data: `Seed.ai()`. Page 1's
/// handwriting OCR reads "The best seasn is autum" and page 2 has typed "…in the leaf.", so "the" matches on
/// two pages: handwriting on page 1, typed on page 2.
@MainActor
final class FindInDocumentUITests: XCTestCase {

    func testFindCountsNextScopesHintAndDone() {
        useLandscape()
        let app = launchApp(Seed.ai())

        let top = app.pageCanvas.frame.minY
        openFind(app, typing: "zyzzyva")
        XCTAssertEqual(app.pageCanvas.frame.minY, top, accuracy: 2, "the page stays where it was")
        app.textFields["findField"].enter("the", clearing: 7)
        let bar = app.otherElements["findBar"]
        XCTAssertTrue(bar.exists, "find bar")

        // Page 1 (handwriting) comes first in document order.
        XCTAssertTrue(wait("label == '1 of 2'", app.staticTexts["findCount"], timeout: 30), "count after typing: \(app.staticTexts["findCount"].label)")   // page 1 is read first (OCR), slow on a cold machine
        XCTAssertTrue(app.otherElements["searchHighlight"].firstMatch.appears(timeout: 15), "current match")
        XCTAssertTrue(app.otherElements["searchMatch"].firstMatch.exists || app.otherElements["searchHighlight"].exists)
        XCTAssertTrue(wait("label == 'Also on page 2 (1 match)'", app.staticTexts["findHint"]), "hint names page 2")
        shot("w3-l3-find-with-matches")

        // Next moves to the typed match on page 2, and the page follows it.
        app.buttons["findNext"].tap()
        XCTAssertTrue(wait("label == '2 of 2'", app.staticTexts["findCount"]), "count after next")
        XCTAssertTrue(wait("label == 'Page 2 of 3'", app.staticTexts["currentPageLabel"]), "page follows the match")
        XCTAssertTrue(wait("label == 'Also on page 1 (1 match)'", app.staticTexts["findHint"]), "hint names page 1")

        // Next again wraps to the first match.
        app.buttons["findNext"].tap()
        XCTAssertTrue(wait("label == '1 of 2'", app.staticTexts["findCount"]), "wrap-around")

        // Scope chips: Handwriting keeps only page 1, Typed only page 2.
        app.buttons["findScope_handwriting"].tap()
        XCTAssertTrue(wait("label == '1 of 1'", app.staticTexts["findCount"]), "handwriting scope")
        XCTAssertFalse(app.buttons["findNext"].isEnabled, "nowhere to go with one match")
        XCTAssertFalse(app.buttons["findScope_pdf"].exists, "no PDF in this notebook")
        app.buttons["findScope_typed"].tap()
        XCTAssertTrue(wait("label == '1 of 1'", app.staticTexts["findCount"]), "typed scope")
        XCTAssertTrue(wait("label == 'Page 2 of 3'", app.staticTexts["currentPageLabel"]), "typed match is on page 2")
        app.buttons["findScope_all"].tap()
        XCTAssertTrue(wait("label == '2 of 2'", app.staticTexts["findCount"]), "back to all keeps the match")

        // Done closes the bar and its highlights.
        app.buttons["findDone"].tap()
        XCTAssertTrue(wait("exists == false", bar), "bar closes")
        XCTAssertFalse(app.otherElements["searchHighlight"].firstMatch.exists)
    }

    /// Closing find clears every highlight; reopening (the title menu, then ⌘F again while open) keeps the query,
    /// restores the matches and focuses the field.
    func testReopenRestoresMatchesAndRepeatedFindRefocuses() {
        let app = launchApp(Seed.ai())
        let field = openFind(app, typing: "the")
        XCTAssertTrue(wait("label == '1 of 2'", app.staticTexts["findCount"], timeout: 30), "count after typing: \(app.staticTexts["findCount"].label)")   // page 1 is read first (OCR), slow on a cold machine
        XCTAssertTrue(app.otherElements["searchHighlight"].firstMatch.appears(timeout: 15))

        app.buttons["findDone"].tap()
        XCTAssertTrue(wait("exists == false", app.otherElements["findBar"]), "bar closes")
        XCTAssertTrue(wait("exists == false", app.otherElements["searchHighlight"].firstMatch), "highlights clear")
        XCTAssertFalse(app.otherElements["searchMatch"].firstMatch.exists, "no stray matches")

        tapTitleMenuItem("notebookSearchButton", app)
        XCTAssertTrue(field.appears(timeout: 5))
        XCTAssertTrue(wait("value == 'the'", field), "query kept")
        XCTAssertTrue(wait("label == '1 of 2'", app.staticTexts["findCount"]), "matches restored")
        XCTAssertTrue(app.otherElements["searchHighlight"].firstMatch.appears(timeout: 15), "highlight restored")

        // ⌘F while open: the bar stays and its field holds focus.
        app.typeKey("f", modifierFlags: .command)
        XCTAssertTrue(wait("hasKeyboardFocus == true", field), "⌘F focuses the field")
        XCTAssertTrue(app.otherElements["findBar"].exists)

        // The old word is selected: typing replaces it. The × empties the field.
        app.buttons["findDone"].tap()
        XCTAssertTrue(wait("exists == false", app.otherElements["findBar"]))
        tapTitleMenuItem("notebookSearchButton", app)
        XCTAssertTrue(wait("hasKeyboardFocus == true", field), "opening focuses the field")
        _ = waitFor(timeout: 1) { false }   // the selection follows the focus
        field.typeText("leaf")
        XCTAssertTrue(wait("value == 'leaf'", field), "\(field.value ?? "")")
        app.buttons["Clear search"].tap()
        XCTAssertTrue(wait("value == 'Find in document'", field), "\(field.value ?? "")")
    }

    /// Coming back to a tab whose find bar is open: page 1 starts under the bar, not behind it.
    func testPageStaysBelowTheOpenBarAfterSwitchingTabs() {
        let app = launchApp(Seed.tabs)
        app.documentTab("Chemistry").tap()
        XCTAssertTrue(wait("isSelected == true", app.documentTab("Chemistry")))
        openFind(app, typing: "zyzzyva")
        let bar = app.otherElements["findBar"]
        XCTAssertTrue(wait("label == 'No results'", app.staticTexts["findCount"]))
        waitStill(app.pageCanvas)
        app.documentTab("Research Notes").tap()
        XCTAssertTrue(wait("exists == false", bar), "the other notebook has no open bar")
        app.documentTab("Chemistry").tap()
        XCTAssertTrue(bar.appears(timeout: 10), "the bar is still open")
        waitStill(app.pageCanvas)
        XCTAssertGreaterThanOrEqual(app.pageCanvas.frame.minY, bar.frame.maxY - 2, "the top of page 1 is in view")
        shot("find bar after switching tabs", app)
    }

    func testNoMatchesReadsNoResults() {
        let app = launchApp(Seed.ai())
        openFind(app, typing: "zyzzyva")
        XCTAssertTrue(wait("label == 'No results'", app.staticTexts["findCount"]), "no results")
        XCTAssertFalse(app.buttons["findNext"].isEnabled)
    }
}
