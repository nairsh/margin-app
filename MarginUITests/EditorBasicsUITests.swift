import XCTest

/// The editor's basics: create a notebook, draw, undo and redo, erase (whole stroke and partial), inline text, add a
/// page, and finger drags that scroll when only the Pencil draws; ink is saved when going back to the library.
@MainActor
final class EditorBasicsUITests: XCTestCase {
    func testCreateDrawUndoRedoAndReturnToLibrary() throws {
        let app = launchApp(canvasTimeout: nil)
        showLibrary(app)
        shot("Library", app)
        createNotebook("UI Test Notes", app)
        let canvas = app.pageCanvas
        XCTAssertTrue(app.buttons["toolPen"].isHittable)
        XCTAssertTrue((canvas.value as? String)?.hasPrefix("0 elements;") == true, "\(String(describing: canvas.value))")
        canvas.point(0.25, 0.25).press(forDuration: 0.1, thenDragTo: canvas.point(0.70, 0.35), withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertTrue(app.buttons["undoButton"].isEnabled)
        XCTAssertTrue(waitCount(1, canvas))
        shot("Editor with ink", app)
        // Also in portrait, where all four pens and the "+" don't fit.
        for pen in 0...2 { XCTAssertTrue(app.buttons["toolbarPenPreset_\(pen)"].isHittable, "pen \(pen) is in the toolbar") }
        app.buttons["undoButton"].tap()
        XCTAssertTrue(waitCount(0, canvas))
        app.buttons["redoButton"].tap()
        XCTAssertTrue(waitCount(1, canvas))
        tapHome(app)
        XCTAssertTrue(app.buttons["notebookTile_UI Test Notes"].appears(timeout: 5))
        shot("Library with notebook", app)
        app.buttons["notebookTile_UI Test Notes"].tap()
        XCTAssertTrue(waitCount(1, app.pageCanvas))
    }

    func testDemoLaunchAndPageTools() throws {
        let app = launchApp(Seed.demo, canvasTimeout: 10)
        if app.windows.firstMatch.horizontalSizeClass == .regular, !app.buttons["pageThumbnail1"].exists {
            // Without the page sidebar the page is centred under the toolbar (V3.5: the sidebar folds away in the editor).
            let page = app.pageCanvas.frame
            let card = app.element("editorToolbar").frame
            XCTAssertEqual(page.minX - card.minX, card.maxX - page.maxX, accuracy: 6, "page \(page) card \(card)")
        }
        shot("Demo editor", app)
        tapMoreItem("addPageButton", app)
        XCTAssertTrue(app.buttons["undoButton"].isEnabled)
        app.buttons["undoButton"].tap()
        tapHome(app)
        XCTAssertTrue(app.buttons["notebookTile_Welcome to Margin"].appears(timeout: 5))
    }

    func testErasersAndInlineText() throws {
        let app = launchApp(Seed.demo, canvasTimeout: nil)
        let canvas = app.pageCanvas
        XCTAssertTrue(canvas.appears(timeout: 10))
        XCTAssertTrue(waitCount(4, canvas))
        app.buttons["toolEraser"].tap()
        let inkPoint = canvas.point(250.0 / 595.28, 220.0 / 841.89)
        inkPoint.tap()
        XCTAssertTrue(waitCount(3, canvas))
        app.buttons["undoButton"].tap()
        XCTAssertTrue(waitCount(4, canvas))
        app.buttons["toolEraser"].tap()
        // The V3.5 eraser pop-up (T2a): Partial is the pixel eraser. A second tap on the tool closes the pop-up
        // (a coordinate tap: XCTest reports the tool as covered while the popover is up; the tap still closes it).
        app.buttons["eraserMode_partial"].tap()
        app.buttons["toolEraser"].point(0.5, 0.5).tap()
        inkPoint.tap()
        XCTAssertTrue(waitCount(5, canvas))
        app.buttons["undoButton"].tap()
        XCTAssertTrue(waitCount(4, canvas))
        app.buttons["toolText"].tap()
        canvas.point(0.2, 0.48).tap()
        let text = app.textViews["inlineTextEditor"]
        text.enter("Inline text works")
        app.buttons["finishTextButton"].tap()
        XCTAssertTrue(waitCount(5, canvas))
        // The tap reaches the page under the tick too; it must not open another box there (THE-116).
        XCTAssertFalse(text.appears(timeout: 1))
        XCTAssertEqual(app.buttons.matching(identifier: "finishTextButton").count, 0)
        // Beside an open box a tap only closes it.
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.8)).tap()
        XCTAssertTrue(text.appears(timeout: 5))
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.65)).tap()
        XCTAssertTrue(text.waitForNonExistence(timeout: 5))
        XCTAssertFalse(text.appears(timeout: 1))
        shot("Inline text and eraser tools", app)
        canvas.point(0.2, 0.65).tap()
        text.enter("Saved when closing")
        tapHome(app)
        app.buttons["notebookTile_Welcome to Margin"].tap()
        XCTAssertTrue(waitCount(6, app.pageCanvas))
    }

    /// Typing low on the page: the pages scroll so the line stays above the keyboard, and the last line is drawn whole.
    func testTheLineBeingTypedStaysAboveTheKeyboard() {
        let app = launchApp(Seed.demoNoPages, canvasTimeout: 10)
        app.buttons["toolText"].tap()
        app.point(0.3, 0.88).tap()
        let box = app.textViews["inlineTextEditor"]
        XCTAssertTrue(box.appears(timeout: 5))
        box.typeText("First line")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.appears(timeout: 5), "the on-screen keyboard is part of this test")
        waitStill(box)
        shot("Text box above the keyboard", app)
        XCTAssertLessThan(box.frame.maxY, keyboard.frame.minY, "\(box.frame) under \(keyboard.frame)")
        for line in 2...8 { box.typeText("\nLine \(line)") }
        waitStill(box)
        shot("Eight lines above the keyboard", app)
        XCTAssertLessThan(box.frame.maxY, keyboard.frame.minY, "\(box.frame) under \(keyboard.frame)")
        XCTAssertGreaterThan(box.frame.minY, 0)
        // Closed, the page takes the text; the pages are not left scrolled past their end.
        app.buttons["finishTextButton"].tap()
        XCTAssertTrue(waitCount(5, app.pageCanvas))
        shot("After the keyboard has gone", app)
    }

    /// A text box taller than the room above the keyboard: selecting leaves the pages where they are, moving the cursor doesn't.
    func testSelectingInALongTextBoxLeavesThePagesInPlace() {
        let app = launchApp(Seed.demoNoPages, canvasTimeout: 10)
        app.buttons["toolText"].tap()
        app.point(0.3, 0.16).tap()   // a new box at the top of the page
        let box = app.textViews["inlineTextEditor"], keyboard = app.keyboards.firstMatch
        XCTAssertTrue(box.appears(timeout: 5))
        box.typeText((1...30).map { "\nLine \($0)" }.joined())
        // `typeText` returns before a slow machine has shown it all.
        XCTAssertTrue(waitFor(timeout: 60) { (box.value as? String)?.hasSuffix("\nLine 30") == true }, "typed: \(box.value ?? "")")
        XCTAssertTrue(keyboard.appears(timeout: 5), "the on-screen keyboard is part of this test")
        // Halfway down the box's edge, so in view all the time. XCTest reports a wrong frame for a text view that is partly
        // off the screen: 551 pt for these lines, which are about 1035 pt tall.
        let edge = app.descendants(matching: .any)["Text box width"].firstMatch
        XCTAssertTrue(edge.appears(timeout: 5))
        func place() -> String { "edge \(edge.frame), page \(app.pageCanvas.frame), box \(box.frame)" }
        waitStill(edge)
        let atEnd = edge.frame.midY
        shot("Thirty lines in a text box", app)
        app.typeKey(.upArrow, modifierFlags: .command)
        let followed = waitFor { edge.frame.midY > atEnd + 50 }
        waitStill(edge)
        shot("First line of a long text box", app)
        XCTAssertTrue(followed, "the pages follow the cursor to the first line, was \(atEnd): \(place())")
        // The end of the text is now under the keyboard, so following it would move the pages.
        let atStart = edge.frame.midY
        app.typeKey("a", modifierFlags: .command)
        let moved = waitFor(timeout: 2) { abs(edge.frame.midY - atStart) > 1 }
        shot("All selected in a long text box", app)
        XCTAssertFalse(moved, "selecting leaves the pages, was \(atStart): \(place())")
        // It really was selected: typing takes its place.
        box.typeText("x")
        XCTAssertTrue(waitFor { box.value as? String == "x" }, "\(box.value ?? "")")
    }

    /// Landscape, both sidebars and the keyboard leave the page a corner: the library's sidebar goes while typing (UX-046).
    func testTypingInLandscapeMakesRoomForThePage() {
        useLandscape()
        let app = launchApp(Seed.demo + ["-MarginShowPages", "YES"], canvasTimeout: 10)
        let sidebar = app.element("workspaceSidebar")
        if !sidebar.appears(timeout: 2) { app.buttons["toggleSidebarButton"].firstMatch.tap() }
        XCTAssertTrue(sidebar.appears(timeout: 5))
        waitStill(sidebar)
        app.buttons["toolText"].tap()
        waitStill(app.pageCanvas)
        app.pageCanvas.point(0.3, 0.3).tap()
        let box = app.textViews["inlineTextEditor"]
        XCTAssertTrue(box.appears(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.appears(timeout: 5), "the on-screen keyboard is part of this test")
        XCTAssertTrue(sidebar.waitForNonExistence(timeout: 5))
        waitStill(box)
        shot("Typing in landscape", app)
        box.typeText("Still the same text box")
        app.buttons["finishTextButton"].tap()
        XCTAssertTrue(sidebar.appears(timeout: 5), "it comes back by itself")
    }

    /// Killed without a warning (a crash, an empty battery), with a text box still open: at most the last seconds are lost.
    func testAKilledAppKeepsInkAndTextStillBeingTyped() {
        let app = launchApp(Seed.demoNoPages, canvasTimeout: 10)
        let canvas = app.pageCanvas
        XCTAssertTrue(waitCount(4, canvas))
        canvas.point(0.25, 0.75).press(forDuration: 0.1, thenDragTo: canvas.point(0.70, 0.8), withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertTrue(waitCount(5, canvas))
        app.buttons["toolText"].tap()
        canvas.point(0.2, 0.48).tap()
        let text = app.textViews["inlineTextEditor"]
        text.enter("Not closed yet")
        // Open text goes onto the page after 5 s, and every change is saved 2 s after the last one. The time is the point here.
        _ = XCTWaiter.wait(for: [expectation(description: "time passes")], timeout: 10)
        XCTAssertTrue(text.exists, "the box is still open")
        XCTAssertTrue((canvas.value as? String)?.hasPrefix("6 elements") == true, "its text is on the page: \(canvas.value ?? "")")
        relaunch(app)
        XCTAssertTrue(app.pageCanvas.appears(timeout: 15))
        XCTAssertTrue(waitCount(6, app.pageCanvas), "\(app.pageCanvas.value ?? "")")
        shot("After a kill while typing", app)
    }

    /// THE-131: pulling past the last page and holding adds one page when the finger lets go; a quick pull adds none.
    func testPullPastTheEndAndHoldAddsOnePage() {
        let app = launchApp(Seed.demoNoPages + ["-MarginForcePencilOnly", "YES"], canvasTimeout: 10)
        let label = app.staticTexts["currentPageLabel"]
        func pull(hold: TimeInterval) {
            app.point(0.5, 0.8).press(forDuration: 0.05, thenDragTo: app.point(0.5, 0.25), withVelocity: .fast, thenHoldForDuration: hold)
        }
        func pages() -> Int { Int(label.label.components(separatedBy: " of ").last ?? "") ?? 0 }
        XCTAssertTrue(label.appears(timeout: 5))
        let before = pages()
        XCTAssertGreaterThan(before, 0, label.label)
        // To the very end, with flings: they bounce there and add nothing.
        for _ in 0..<4 { app.swipeUp(velocity: .fast) }
        XCTAssertEqual(pages(), before, "a fling adds nothing")
        pull(hold: 1.2)
        XCTAssertTrue(waitFor { pages() == before + 1 }, label.label)
        shot("page added by pulling", app)
        app.buttons["undoButton"].tap()
        XCTAssertTrue(waitFor { pages() == before }, "one Undo removes it: \(label.label)")
    }

    func testPencilOnlyFingerDragScrollsWithoutInk() {
        let app = launchApp(Seed.demoNoPages + ["-MarginForcePencilOnly", "YES"], canvasTimeout: 10)
        let canvas = app.pageCanvas
        XCTAssertFalse(fingerDrawingIsOn(app))
        let before = canvas.frame.minY
        let start = app.point(0.5, 0.7)
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -220)))
        XCTAssertTrue(waitCount(4, canvas))
        XCTAssertLessThan(canvas.frame.minY, before - 20)
        shot("Pencil only finger scroll", app)
    }
}
