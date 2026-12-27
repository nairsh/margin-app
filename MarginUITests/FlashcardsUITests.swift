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
        app.buttons["reviewDoneButton"].tap()
        XCTAssertTrue(wait("label == 'Nothing due'", app.staticTexts["dueCount"]), "again comes back in 10 minutes, not now")
        app.buttons["deckDone"].tap()
        XCTAssertTrue(waitFor { !badge.exists }, "no badge when nothing is due")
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
