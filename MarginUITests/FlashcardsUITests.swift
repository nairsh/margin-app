import XCTest

/// Flashcards: make cards from a highlight, review due cards from the library, and jump from a card to its source.
/// Data: `Seed.audioCards` (a highlight over "A little room" and 3 due cards on the demo page).
@MainActor
final class FlashcardsUITests: XCTestCase {
    func testMakeFlashcardsFromHighlight() {
        let app = launchAudioCards(self)
        tapMoreItem("makeFlashcardsButton", app)
        let front = app.textFields["cardFrontField"].firstMatch
        XCTAssertTrue(front.appears(timeout: 8))
        XCTAssertEqual(front.value as? String, "A little room")
        let back = app.textFields["cardBackField"].firstMatch
        back.enter("A tiny space")
        let title = app.staticTexts["Make Flashcards"].firstMatch.point(0.5, 0.5)
        title.press(forDuration: 0.05, thenDragTo: title.withOffset(CGVector(dx: 0, dy: 600)))
        XCTAssertFalse(back.waitForNonExistence(timeout: 2), "a swipe down doesn't throw typed answers away")
        XCTAssertEqual(back.value as? String, "A tiny space")
        shot("make flashcards", app)
        app.buttons["addCardsButton"].tap()
        tapMoreItem("flashcardsButton", app)
        XCTAssertTrue(app.staticTexts["A little room"].appears(timeout: 5))
        XCTAssertTrue(app.staticTexts["A tiny space"].exists)
        XCTAssertTrue(wait("label == '4 cards due'", app.staticTexts["dueCount"]))
    }

    func testReviewFromLibraryDropsDueCount() {
        let app = launchAudioCards(self)
        tapHome(app)
        let tile = app.buttons["notebookTile_Welcome to Margin"]
        XCTAssertTrue(tile.appears(timeout: 10))
        let badge = app.element("tileDue_Welcome to Margin")
        XCTAssertTrue(badge.appears(timeout: 5))
        XCTAssertEqual(badge.label, "3 cards due")
        XCTAssertTrue(app.buttons["notebookTile_Welcome to Margin"].label.contains("3 cards due"), "VoiceOver reads it with the card")
        tile.press(forDuration: 1)
        tapMenuItem("More Actions", app)
        tapMenuItem("Flashcards…", app)
        XCTAssertTrue(wait("label == '3 cards due'", app.staticTexts["dueCount"]))
        app.buttons["studyNowButton"].tap()
        for number in 1...3 {
            XCTAssertTrue(wait("label == %@", app.staticTexts["reviewProgress"], "Card \(number) of 3"))
            XCTAssertTrue(waitFor { app.buttons.matching(identifier: "showAnswerButton").count == 1 }, "the card before has gone")
            app.buttons["showAnswerButton"].tap()
            let good = app.buttons["grade_good"]
            XCTAssertTrue(good.appears(timeout: 5))
            XCTAssertEqual(good.value as? String, "Next in 2 days")
            XCTAssertEqual(app.buttons["grade_again"].value as? String, "Next in 10 min")
            if number == 1 { shot("review answer", app) }
            (number == 3 ? app.buttons["grade_again"] : good).tap()
        }
        let summary = app.staticTexts["reviewSummary"]
        XCTAssertTrue(summary.appears(timeout: 5))
        XCTAssertTrue(summary.label.contains("Good: 2") && summary.label.contains("Again: 1"), summary.label)
        shot("review done", app)
        XCTAssertFalse(app.buttons["studyBackButton"].exists, "nothing to go back to")
        app.buttons["reviewCardsButton"].tap()
        XCTAssertTrue(wait("label == 'Nothing due'", app.staticTexts["dueCount"]), "again comes back in 10 minutes, not now")
        // Practice goes through all of them and changes no dates.
        app.buttons["practiceAllButton"].tap()
        for (number, button) in [(1, "practice_again"), (2, "practice_gotIt"), (3, "practice_gotIt"), (4, "practice_gotIt")] {
            XCTAssertTrue(wait("label BEGINSWITH %@", app.staticTexts["reviewProgress"], "Card \(number) of "))
            XCTAssertTrue(waitFor { app.buttons.matching(identifier: "showAnswerButton").count == 1 })
            app.buttons["showAnswerButton"].tap()
            app.buttons[button].waitAndTap()
        }
        XCTAssertTrue(wait("label == 'Got it: 3  ·  Again: 1'", summary), summary.label)
        shot("practice done", app)
        app.buttons["reviewDoneButton"].tap()
        XCTAssertTrue(waitFor { !app.buttons["deckDone"].exists && !summary.exists }, "Done closes the deck in one tap")
        XCTAssertTrue(waitFor { !badge.exists }, "no badge when nothing is due")
    }

    /// A page without highlights offers its lines, none chosen; the deck also takes a card written by hand.
    func testDeckAddsCardsByHandAndFromThePagesText() {
        let app = launchApp(Seed.demo)
        tapMoreItem("flashcardsButton", app)
        XCTAssertTrue(app.staticTexts["No flashcards yet"].appears(timeout: 5))
        shot("empty deck", app)
        app.buttons["deckMakeCardsButton"].tap()
        let front = app.textFields["cardFrontField"].firstMatch
        XCTAssertTrue(front.appears(timeout: 15))
        XCTAssertEqual(front.value as? String, "A little room for big ideas.")
        XCTAssertFalse(app.buttons["addCardsButton"].isEnabled, "nothing is chosen yet")
        flip(app.switches["keepCard"].firstMatch)
        shot("cards from the page's text", app)
        app.buttons["addCardsButton"].waitAndTap()
        XCTAssertTrue(wait("label == '1 card due'", app.staticTexts["dueCount"]))
        app.buttons["addCardButton"].waitAndTap()
        app.textFields["editCardFront"].enter("Leaf")
        app.textFields["editCardBack"].enter("Where light is caught")
        app.buttons["saveCardButton"].tap()
        XCTAssertTrue(wait("label == '2 cards due'", app.staticTexts["dueCount"]))
        XCTAssertTrue(app.staticTexts["Leaf"].exists)
    }

    func testShowOnPageHighlightsTheCardSource() {
        let app = launchAudioCards(self)
        tapMoreItem("flashcardsButton", app)
        app.buttons["studyNowButton"].tap()
        XCTAssertTrue(wait("label == 'Mitochondria'", app.staticTexts["reviewFront"]))
        app.buttons["showOnPageButton"].tap()
        XCTAssertTrue(app.otherElements["searchHighlight"].firstMatch.appears(timeout: 8))
        XCTAssertFalse(app.buttons["studyNowButton"].exists, "the deck closes")
        shot("show on page", app)
    }
}
