import XCTest

/// Handwriting spellcheck: misspelled words are underlined, a tap opens suggestions, and words can be added to the
/// dictionary (listed and removable in Settings) or ignored. Data: `Seed.ai(spellcheck: true)`; page 1's handwriting
/// OCR reads "The best seasn is autum".
@MainActor
final class SpellcheckUITests: XCTestCase {
    func testSpellcheckUnderlinesAndAddToDictionaryRemovesIt() {
        let app = launchApp(Seed.ai(spellcheck: true))
        let autum = app.element("misspelling_autum")
        XCTAssertTrue(autum.appears(timeout: 45), "seeded OCR words get checked")  // cold first launch: OCR model load + seed retries
        XCTAssertTrue(app.element("misspelling_seasn").exists)
        XCTAssertFalse(app.element("misspelling_best").exists)
        let canvas = app.pageCanvas
        let before = canvas.value as? String ?? ""
        autum.point(0.5, 0.5).tap()
        let suggestion = app.button(where: "identifier BEGINSWITH 'spellingSuggestion_'")
        XCTAssertTrue(suggestion.appears(timeout: 5))
        XCTAssertEqual(canvas.value as? String, before, "the tap left no ink")
        let autumn = app.buttons["spellingSuggestion_autumn"]
        (autumn.exists ? autumn : suggestion).tap()
        XCTAssertTrue(app.staticTexts["spellingChosen"].appears(timeout: 5))
        shot("spellcheck popover", app)
        app.buttons["spellingAddToDictionary"].tap()
        XCTAssertTrue(waitFor { !autum.exists }, "added words aren't underlined")
        XCTAssertTrue(app.element("misspelling_seasn").exists)
        // The word is listed in Settings and can be removed there.
        tapHome(app)
        XCTAssertTrue(app.buttons["settingsButton"].appears(timeout: 5))  // the sidebar comes back with the library
        openSettings(app, section: "writing")
        let remove = app.buttons["removeWord_autum"]
        remove.waitAndTap()
        XCTAssertTrue(waitFor { !remove.exists })
    }

    /// A real iPad has finger drawing off: the canvas ignores fingers, so a finger tap needs its own path to the word.
    /// XCUITest taps and drags are finger touches. A tap on the underline opens the suggestions; a tap on blank paper
    /// opens nothing; a finger drag still scrolls and leaves no ink.
    func testFingerTapOpensSuggestionsWhenFingerDrawingIsOff() {
        let app = launchApp(Seed.ai(spellcheck: true) + ["-MarginForcePencilOnly", "YES"])
        XCTAssertFalse(fingerDrawingIsOn(app))
        let autum = app.element("misspelling_autum")
        XCTAssertTrue(autum.appears(timeout: 45))
        let canvas = app.pageCanvas
        let before = canvas.value as? String ?? ""
        let suggestion = app.button(where: "identifier BEGINSWITH 'spellingSuggestion_'")
        // Blank paper right of the words (the demo ink ends at x 401): no suggestions, no ink.
        autum.point(0.5, 0.5).withOffset(CGVector(dx: 150, dy: 0)).tap()
        XCTAssertFalse(suggestion.appears(timeout: 2), "a finger tap off the words opens nothing")
        XCTAssertEqual(canvas.value as? String, before, "the tap left no ink")
        // On the underline: the suggestions open and one can be chosen.
        autum.point(0.5, 0.5).tap()
        XCTAssertTrue(suggestion.appears(timeout: 5))
        XCTAssertEqual(canvas.value as? String, before, "the tap left no ink")
        let autumn = app.buttons["spellingSuggestion_autumn"]
        (autumn.exists ? autumn : suggestion).tap()
        XCTAssertTrue(app.staticTexts["spellingChosen"].appears(timeout: 5))
        app.buttons["spellingIgnore"].tap()
        XCTAssertTrue(waitFor { !suggestion.exists }, "Ignore closes the suggestions")
        XCTAssertTrue(waitFor { !autum.exists }, "an ignored word loses its underline")
        // A finger drag on the page still scrolls and draws nothing.
        let top = canvas.frame.minY
        let start = app.point(0.5, 0.7)
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -220)))
        XCTAssertTrue(waitFor { canvas.frame.minY < top - 20 }, "the finger drag scrolled the page")
        XCTAssertEqual(canvas.value as? String, before, "the drag left no ink")
    }
}
