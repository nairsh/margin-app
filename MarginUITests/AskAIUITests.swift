import XCTest

/// Ask AI: off by default with no entry points, turned on in Settings; page and notebook questions cite their pages,
/// summaries, cancel, and a retry when the model's context overflows. Data: `Seed.ai()`; `-MarginFakeAI` swaps the
/// on-device model for a fixed answer that cites [1].
@MainActor
final class AskAIUITests: XCTestCase {
    func testAIOffShowsNoAIAnywhere() {
        let app = launchApp(Seed.ai(on: false))
        XCTAssertFalse(app.buttons["askAIButton"].exists, "toolbar")
        openMoreMenu(at: "flashcardsButton", app)
        XCTAssertTrue(app.buttons["flashcardsButton"].appears(timeout: 5))
        XCTAssertFalse(app.buttons["askAIPageMenuButton"].exists, "editor menu")
        XCTAssertFalse(app.buttons["askAINotebookButton"].exists, "editor menu")
        dismissMenu(app)
        lassoDemoStrokes(app)
        app.buttons["lassoAction_more"].tap()
        XCTAssertTrue(app.buttons["Duplicate"].appears(timeout: 5))
        XCTAssertFalse(app.buttons["askAISelectionButton"].exists, "lasso menu")
        dismissMenu(app)
        openTileMenu(app)
        tapMenuItem("More Actions", app)
        XCTAssertTrue(app.buttons["Flashcards…"].appears(timeout: 5))
        XCTAssertFalse(app.buttons["Ask AI…"].exists, "notebook tile menu")
    }

    func testTurningAIOnInSettingsShowsEntryPoints() {
        let app = launchApp(Seed.ai(on: false))
        tapHome(app)
        XCTAssertTrue(app.buttons["settingsButton"].appears(timeout: 5))  // the sidebar comes back with the library
        openSettings(app, section: "ai")
        let ai = app.switches["aiToggle"]
        XCTAssertTrue(ai.appears(timeout: 5))
        XCTAssertEqual(ai.value as? String, "0", "AI is off by default")
        flip(ai)
        XCTAssertTrue(wait("value == '1'", ai))
        shot("settings AI on", app)
        closeSettings(app)
        openTileMenu(app)
        tapMenuItem("More Actions", app)
        app.buttons["Ask AI…"].waitAndTap()
        XCTAssertTrue(app.textFields["askAIQuestionField"].appears(timeout: 8))
        XCTAssertTrue(wait("label CONTAINS 'Welcome to Margin'", app.element("askAIScope")))
        app.buttons["askAICloseButton"].tap()
        lassoDemoStrokes(app)
        app.buttons["lassoAction_more"].tap()
        app.buttons["askAISelectionButton"].waitAndTap("lasso menu")
        XCTAssertTrue(wait("label BEGINSWITH 'Your selection'", app.element("askAIScope")))
    }

    func testAskAboutPageCitesItAndChipHighlights() {
        let app = launchApp(Seed.ai())
        tapMoreItem("askAIPageMenuButton", app)
        let field = app.textFields["askAIQuestionField"]
        XCTAssertTrue(field.appears(timeout: 8))
        XCTAssertTrue(wait("label == 'Page 1'", app.element("askAIScope")))
        field.enter("What is this page about?")
        app.buttons["askAISendButton"].tap()
        let chip = app.buttons["citationChip0"]
        XCTAssertTrue(chip.appears(timeout: 15))
        XCTAssertEqual(chip.label, "Source: page 1")
        XCTAssertEqual(app.staticTexts["askAIAnswer"].label, "Your notes say this.", "markers are replaced by chips")
        XCTAssertEqual(field.value as? String, "Ask about your notes", "the question has gone")
        XCTAssertFalse((chip.value as? String ?? "").isEmpty, "the chip says what it cites")
        // Beside the panel every tool is there: in the row, or in More tools.
        moreTools(app, for: "toolEraser")
        XCTAssertTrue(app.buttons["toolEraser"].isHittable)
        app.buttons["toolEraser"].tap()
        shot("Ask AI page answer", app)
        chip.tap()
        XCTAssertTrue(app.otherElements["searchHighlight"].firstMatch.appears(timeout: 8))
        XCTAssertTrue(chip.isSelected)
        // The answer goes on the page in a text box, and the panel starts again.
        let before = Int((app.pageCanvas.value as? String ?? "").prefix { $0.isNumber }) ?? 0
        app.buttons["askAIInsertButton"].tap()
        XCTAssertTrue(waitCount(before + 1, app.pageCanvas), "\(app.pageCanvas.value ?? "")")
        shot("Ask AI answer on the page", app)
        app.buttons["askAIClearButton"].tap()
        XCTAssertTrue(app.staticTexts["askAIAnswer"].waitForNonExistence(timeout: 5))
        app.buttons["askAIScope_notebook"].tap()
        XCTAssertTrue(wait("label CONTAINS 'Welcome to Margin'", app.element("askAIScope")))
        app.buttons["askAIScope_page"].tap()
        XCTAssertTrue(wait("label == 'Page 1'", app.element("askAIScope")))
    }

    func testNotebookQuestionJumpsToTheCitedPage() {
        let app = launchApp(Seed.ai())
        // Ask AI ranks pages with the search index and falls back to notebook order (page 1 first) for pages it
        // doesn't have yet. Its own catch-up gives up after three rounds when other refreshes keep replacing them
        // (the launch pass, the handwriting seed), so wait until every page is in the index first.
        let index = app.element("searchIndexState")
        XCTAssertTrue(index.appears(timeout: 15))
        XCTAssertTrue(wait("value IN {'ready', 'failed'}", index, timeout: 60), "search index still: \(index.value ?? "none")")
        XCTAssertEqual(index.value as? String, "ready", "search indexing failed, so Ask AI can't rank pages; not a test timing issue")
        tapMoreItem("askAINotebookButton", app)
        let field = app.textFields["askAIQuestionField"]
        field.waitAndTap(timeout: 8)
        field.typeText("What does photosynthesis do?")
        app.buttons["askAISendButton"].tap()
        let chip = app.buttons["citationChip0"]
        XCTAssertTrue(chip.appears(timeout: 15))
        XCTAssertEqual(chip.label, "Source: page 2", "the best-matching page comes first")
        XCTAssertTrue(wait("label == 'Page 1 of 3'", app.staticTexts["currentPageLabel"]))
        chip.tap()
        XCTAssertTrue(wait("label == 'Page 2 of 3'", app.staticTexts["currentPageLabel"]))
        XCTAssertTrue(app.otherElements["searchHighlight"].firstMatch.appears(timeout: 8))
        shot("Ask AI jumped to page 2", app)
        // Closing Ask AI widens the page: the passage stays in view, still marked.
        let mark = app.otherElements["searchHighlight"].firstMatch
        waitStill(mark)
        app.buttons["askAICloseButton"].firstMatch.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertTrue(mark.exists)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(mark.frame) && mark.frame.minY > 60, "\(mark.frame)")
        XCTAssertEqual(app.staticTexts["currentPageLabel"].label, "Page 2 of 3")
        shot("Ask AI closed after a citation", app)
    }

    func testSummarizeNotebookFromTile() {
        let app = launchApp(Seed.ai())
        openTileMenu(app)
        tapMenuItem("More Actions", app)
        app.buttons["Ask AI…"].waitAndTap()
        app.buttons["askAISummarizeButton"].waitAndTap(timeout: 8)
        let answer = app.staticTexts["askAIAnswer"]
        XCTAssertTrue(answer.appears(timeout: 15))
        XCTAssertTrue(answer.label.hasPrefix("These notes are about plants and cells."), answer.label)
        XCTAssertEqual(app.buttons["citationChip0"].label, "Source: page 1")
        XCTAssertEqual(app.buttons["citationChip1"].label, "Source: page 3", "a summary reads the pages in order")
        shot("Ask AI notebook summary", app)
    }

    func testCancelStopsTheRequest() {
        let app = launchApp(Seed.ai() + ["-MarginFakeAIDelay", "30"])
        tapMoreItem("askAIPageMenuButton", app)
        let outline = app.buttons["askAIOutlineButton"]
        outline.waitAndTap(timeout: 8)
        let cancel = app.buttons["askAICancelButton"]
        XCTAssertTrue(cancel.appears(timeout: 8))
        shot("Ask AI in progress", app)
        cancel.tap()
        XCTAssertTrue(app.element("askAIStopped").appears(timeout: 5))
        XCTAssertFalse(cancel.exists)
        XCTAssertTrue(outline.isEnabled, "a new request can start")
        XCTAssertFalse(app.staticTexts["askAIAnswer"].appears(timeout: 2))
    }

    /// Closing the panel before the answer keeps the question for the next time.
    func testClosingBeforeTheAnswerKeepsTheQuestion() {
        let app = launchApp(Seed.ai() + ["-MarginFakeAIDelay", "30"])
        tapMoreItem("askAIPageMenuButton", app)
        let field = app.textFields["askAIQuestionField"]
        XCTAssertTrue(field.appears(timeout: 8))
        field.enter("What is this?")
        app.buttons["askAISendButton"].tap()
        XCTAssertTrue(app.buttons["askAICancelButton"].appears(timeout: 8))
        app.buttons["askAICloseButton"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        tapMoreItem("askAIPageMenuButton", app)
        XCTAssertTrue(field.appears(timeout: 8))
        XCTAssertTrue(wait("value == 'What is this?'", field), "\(field.value ?? "")")
    }

    /// The on-device model's window overflows once: Ask AI retries with less text and still answers.
    func testContextOverflowRetriesWithLessText() {
        let app = launchApp(Seed.ai() + ["-MarginFakeAITooLongOnce", "YES"])
        tapMoreItem("askAIPageMenuButton", app)
        app.buttons["askAISummarizeButton"].waitAndTap(timeout: 8)
        XCTAssertTrue(app.staticTexts["askAIAnswer"].appears(timeout: 15))
        XCTAssertFalse(app.element("askAIError").exists)
    }

    private func openTileMenu(_ app: XCUIApplication) {
        if app.buttons["libraryHomeButton"].exists { tapHome(app) }
        let tile = app.buttons["notebookTile_Welcome to Margin"]
        XCTAssertTrue(tile.appears(timeout: 10))
        tile.press(forDuration: 1)
    }
    /// A tap outside closes an open menu.
    private func dismissMenu(_ app: XCUIApplication) {
        app.point(0.02, 0.98).tap()
    }
}

/// The spellcheck popover, an Ask AI answer and Settings in dark mode.
@MainActor
final class AskAISpellcheckAppearanceUITests: XCTestCase {
    func testDarkModeScreenshots() {
        let app = launchApp(Seed.ai(spellcheck: true), dark: true)
        askAISpellcheckScreenshots(app, "dark", test: self)
    }
}

/// A narrow iPad window (compact width). Its own class keeps the window size out of others; teardown restores it.
@MainActor
final class CompactAskAISpellcheckUITests: XCTestCase {
    func testCompactScreenshots() {
        let app = launchApp(Seed.ai(spellcheck: true))
        narrowWindow(app)
        askAISpellcheckScreenshots(app, "compact", test: self)
    }
}

/// Ask AI about the page: the iPhone layout's toolbar button (narrow windows), else the workspace "…" menu.
@MainActor func openAskAboutPage(_ app: XCUIApplication) {
    let direct = app.buttons["askAIButton"].firstMatch
    if direct.exists && direct.isHittable { direct.tap() } else { tapMoreItem("askAIPageMenuButton", app) }
}

/// Spellcheck popover, an Ask AI answer and Settings, for one appearance or window size.
@MainActor func askAISpellcheckScreenshots(_ app: XCUIApplication, _ variant: String, test: XCTestCase) {
    let autum = app.element("misspelling_autum")
    XCTAssertTrue(autum.appears(timeout: 45))
    autum.point(0.5, 0.5).tap()
    app.button(where: "identifier BEGINSWITH 'spellingSuggestion_'").waitAndTap()
    test.shot("spellcheck popover \(variant)")
    app.buttons["spellingIgnore"].tap()
    XCTAssertTrue(test.wait("exists == false", autum, timeout: 5))
    openAskAboutPage(app)
    app.buttons["askAISummarizeButton"].waitAndTap(timeout: 8)
    XCTAssertTrue(app.buttons["citationChip0"].appears(timeout: 15))
    test.shot("Ask AI answer \(variant)")
    // A citation jump keeps the answer: the side panel stays; a narrow iPad window closes the sheet (iPad sheets
    // can't be lowered) and reopening Ask AI shows the answer again.
    app.buttons["citationChip0"].tap()
    XCTAssertTrue(app.otherElements["searchHighlight"].firstMatch.appears(timeout: 8))
    test.shot("Ask AI after jump \(variant)")
    if variant == "compact" {
        XCTAssertTrue(test.wait("exists == false", app.buttons["askAICloseButton"], timeout: 5))
        openAskAboutPage(app)
        XCTAssertTrue(app.staticTexts["askAIAnswer"].appears(timeout: 5), "reopening shows the last answer")
    } else {
        XCTAssertTrue(app.staticTexts["askAIAnswer"].exists, "the answer is still there after the jump")
    }
    app.buttons["askAICloseButton"].tap()
    tapHome(app)
    // Compact width moves Settings into the library's More menu.
    let more = app.buttons["libraryMoreButton"]
    if more.appears(timeout: 2), !app.buttons["settingsButton"].exists { more.tap() }
    XCTAssertTrue(app.buttons["settingsButton"].appears(timeout: 5))
    openSettings(app, section: "ai")
    XCTAssertTrue(app.switches["aiToggle"].appears(timeout: 5))
    test.shot("settings \(variant)")
    closeSettings(app)
}
