import XCTest

/// The app as people use it, recorded for review (`scripts/capture.sh`). They check little: a failure means a journey
/// got stuck, and the recording shows where.
@MainActor
final class CaptureJourneys: CaptureCase {
    private func start(_ arguments: [String], dark: Bool = false, canvas: Bool = true) -> XCUIApplication {
        mark("launch")
        let app = launchApp(arguments + ["-MarginUITestAnimations", "YES"], dark: dark, canvasTimeout: canvas ? 30 : nil)
        continueAfterFailure = true   // one missed tap shouldn't end the recording
        return app
    }
    /// Taps when the element is there; logs the tap with its frame. A menu item is tapped once it has stopped moving.
    private func tap(_ element: XCUIElement, _ name: String, still: Bool = false) {
        guard element.appears(timeout: 8) else { XCTFail("not on screen: \(name)"); return }
        if still { waitStill(element) }
        mark(name, element)
        element.tap()
        // With its opening animation on, a menu can drop the first tap on a row.
        if still, waitFor(timeout: 1, { !element.exists }) == false, element.exists, element.isHittable { mark(name + " again", element); element.tap() }
    }
    private func page(_ app: XCUIApplication) -> XCUIElement { app.otherElements["pageCanvas"].firstMatch }

    // MARK: Student

    func testStudentFirstNotebook() {
        let app = start([], canvas: false)
        XCTAssertTrue(app.staticTexts["firstLaunchTitle"].appears(timeout: 15))
        step("first launch")
        tap(app.buttons["quickCreateNotebook"].exists ? app.buttons["quickCreateNotebook"] : app.buttons["newButton"], "new notebook")
        if !page(app).appears(timeout: 4) { tap(app.buttons["newNotebookMenuItem"], "new notebook menu item", still: true) }
        XCTAssertTrue(page(app).appears(timeout: 10))
        pause(1)
        step("empty page", page(app))
        for row in 0..<4 {
            mark("write line \(row + 1)")
            Fingers.write(from: CGPoint(x: 160, y: 330 + CGFloat(row) * 70), width: 520, height: 34, loops: 14, seconds: row.isMultiple(of: 2) ? 1.6 : 0.6)
        }
        pause(0.5)
        step("four lines written")
        tap(app.buttons["toolHighlighter"], "highlighter")
        mark("highlight a line")
        Fingers.play([(0...40).map { (Double($0) / 60, CGPoint(x: 160 + CGFloat($0) * 13, y: 385)) }])
        pause(0.5)
        step("highlighted")
        tap(app.buttons["toolText"], "text tool")
        page(app).coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.6)).tap()
        let editor = app.textViews["inlineTextEditor"]
        if editor.appears(timeout: 5) { editor.typeText("Photosynthesis stores light as sugar.") }
        step("typing in a text box")
        tap(app.buttons["finishTextButton"], "finish text")
        tap(app.buttons["toolPen"], "pen again")
        for _ in 0..<3 { tap(app.buttons["undoButton"], "undo"); pause(0.3) }
        for _ in 0..<3 { tap(app.buttons["redoButton"], "redo"); pause(0.3) }
        step("after undo and redo")
        tap(app.buttons["libraryHomeButton"], "back to the library")
        pause(1.5)
        step("library with one notebook")
    }

    func testStudentLectureAndCards() {
        let app = start(Seed.audioCards + ["-MarginUITestToolbarLayout", "+pen,+highlighter,+eraser,+lasso,+shapes,+text,+image,+audio,+recordings"])
        step("demo page")
        moreTools(app, for: "recordButton")
        tap(app.buttons["recordButton"], "record", still: true)
        XCTAssertTrue(app.otherElements["recordingIndicator"].appears(timeout: 8))
        Fingers.write(from: CGPoint(x: 200, y: 1000), width: 500, height: 34, loops: 12, seconds: 1.5)
        step("recording while writing")
        tap(app.buttons["stopRecordingButton"], "stop recording")
        pause(1)
        moreTools(app, for: "recordingsButton")
        tap(app.buttons["recordingsButton"], "recordings", still: true)
        pause(1)
        step("recordings list")
        tap(app.buttons["recordingsDone"], "close recordings")
        tapMoreItem("flashcardsButton", app)
        tap(app.buttons["studyNowButton"], "study now")
        pause(0.8)
        step("card front")
        for i in 0..<3 {
            tap(app.buttons["showAnswerButton"], "show answer")
            if i == 0 { pause(0.6); step("card back") }
            tap(app.buttons["grade_good"], "good")
        }
        pause(0.8)
        step("review done")
        tap(app.buttons["reviewDoneButton"], "done")
        tap(app.buttons["deckDone"], "close deck")
        tap(app.buttons["libraryHomeButton"], "library")
        let field = librarySearchField(app)
        field.tap()
        mark("type a search"); field.typeText("room")
        XCTAssertTrue(app.buttons["librarySearchResult"].firstMatch.appears(timeout: 20))
        step("search results")
        tap(app.buttons["librarySearchResult"].firstMatch, "open the result")
        XCTAssertTrue(page(app).appears(timeout: 10))
        pause(1)
        step("found on the page")
    }

    // MARK: PDF reader

    func testPDFReader() {
        let app = start(Seed.demoNoPages + ["-MarginTestPDFPages", "500", "-MarginForcePencilOnly", "YES", "-MarginTransferTest", "YES"], canvas: false)
        tap(app.buttons["libraryHomeButton"], "library")
        waitStill(app.buttons["newButton"])   // the library slides in
        tap(app.buttons["newButton"], "new")
        tap(app.buttons["importPDFFixture"], "import a 500-page PDF", still: true)
        XCTAssertTrue(app.staticTexts["currentPageLabel"].appears(timeout: 30))
        XCTAssertTrue(page(app).appears(timeout: 20))
        pause(1)
        step("PDF open")
        for i in 0..<4 { mark("fling \(i)"); app.swipeUp(velocity: .fast) }
        pause(1)
        step("after flinging")
        tap(app.staticTexts["currentPageLabel"], "go to page")
        let slider = app.sliders["goToPageScrubber"]
        if slider.appears(timeout: 5) {
            step("go to page popover")
            mark("jump to the end")
            slider.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        }
        pause(1.5)
        step("last page")
        tapTitleMenuItem("notebookSearchButton", app)
        let field = app.textFields["findField"]
        XCTAssertTrue(field.appears(timeout: 5))
        field.tap(); mark("find"); field.typeText("Apricot")
        pause(2)
        step("found in the PDF")
        mark("close find", app.otherElements["findBar"]); app.buttons["findDone"].tap()
        pause(1)
        tapMoreItem("exportMenuButton", app)
        pause(1)
        step("export sheet")
        tap(app.buttons["exportRange_current"], "this page only")
        tap(app.buttons["exportConfirm"], "export")
        XCTAssertTrue(app.staticTexts["exportReady"].appears(timeout: 20))
        step("export ready")
        tap(app.buttons["exportDone"], "close export")
        pause(0.8)
    }

    // MARK: Organiser

    func testOrganiser() {
        let app = start(Seed.demoNoPages + ["-MarginManyNotebooks", "300"], canvas: false)
        XCTAssertTrue(app.buttons["libraryHomeButton"].appears(timeout: 60))
        tap(app.buttons["libraryHomeButton"], "library")
        pause(1.5)
        step("home with 300 notebooks")
        if app.buttons["Documents"].exists { tap(app.buttons["Documents"], "documents"); pause(1); step("documents") }
        for i in 0..<4 { mark("fling \(i)"); app.swipeUp(velocity: .fast) }
        pause(1)
        step("scrolled")
        tap(app.buttons["sidebarFolder_Biology"], "open a folder"); pause(1); step("folder")
        tap(app.buttons["listViewButton"], "list view"); pause(0.8); step("list view")
        tap(app.buttons["gridViewButton"], "grid view"); pause(0.8)
        tap(app.buttons["selectButton"], "select")
        let tiles = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'notebookTile_'"))
        for i in 0..<3 { tap(tiles.element(boundBy: i), "select tile \(i)") }
        step("three selected")
        tap(app.buttons["actionBar_move"], "move")
        tap(app.buttons["moveFolder_Work"], "choose Work")
        step("move sheet")
        tap(app.buttons.matching(NSPredicate(format: "label == 'Move' AND identifier != 'actionBar_move'")).firstMatch, "confirm move")
        pause(1); step("moved")
        tap(app.buttons["selectButton"], "select")
        for i in 0..<2 { tap(tiles.element(boundBy: i), "select tile \(i)") }
        tap(app.buttons["actionBar_delete"], "delete")
        pause(1); step("deleted")
        tap(app.buttons["sidebarTrash"], "recently deleted")
        pause(1); step("recently deleted")
        tap(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'restoreButton_'")).firstMatch, "restore one")
        pause(1); step("one restored")
        waitStill(app.buttons["newButton"])   // the library slides in
        tap(app.buttons["newButton"], "new")
        tap(app.buttons["newFolderMenuItem"], "new folder", still: true)
        pause(0.8); step("new folder sheet")
        if app.buttons["Cancel"].exists { tap(app.buttons["Cancel"], "cancel") }
    }

    // MARK: Multitasker

    func testMultitasker() {
        let app = start(Seed.tabs)
        step("three tabs")
        func documentTab(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'documentTab_' AND label == %@", title)).firstMatch
        }
        for title in ["Chemistry", "Research Notes", "Welcome to Margin", "Chemistry", "Welcome to Margin"] { tap(documentTab(title), "tab \(title)"); pause(0.5) }
        step("back on the first tab")
        documentTab("Chemistry").press(forDuration: 1)
        tap(app.buttons.matching(NSPredicate(format: "label == 'Open in Split'")).firstMatch, "open in split", still: true)
        XCTAssertTrue(app.otherElements["splitDivider"].firstMatch.appears(timeout: 8))
        pause(1); step("split view")
        let divider = app.otherElements["splitDivider"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        mark("drag the divider"); divider.press(forDuration: 0.05, thenDragTo: divider.withOffset(CGVector(dx: 160, dy: 0)))
        pause(0.8); step("divider moved")
        mark("rotate to landscape"); XCUIDevice.shared.orientation = .landscapeLeft
        pause(2); step("landscape split")
        mark("rotate back"); XCUIDevice.shared.orientation = .portrait
        pause(2); step("portrait split")
        tap(app.buttons["closeSplitTab_right"].firstMatch, "close the right side"); pause(1); step("split closed")
        narrowWindow(app)
        pause(1); step("narrow window")
        tap(app.buttons["backToLibraryButton"], "library in the narrow window"); pause(1); step("narrow library")
        mark("widen"); restoreFullScreen(app); pause(1); step("wide again")
    }

    // MARK: Accessibility

    func testAccessibilityLargestText() { looks(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]) }
    func testAccessibilityDark() { looks([], dark: true) }
    func testAccessibilityContrast() throws { try host("contrast enabled"); looks([]); try host("contrast disabled") }
    func testAccessibilityContrastDark() throws { try host("contrast enabled"); looks([], dark: true); try host("contrast disabled") }
    /// The main screens in one appearance, each with its element tree (labels, values and order for VoiceOver).
    private func looks(_ arguments: [String], dark: Bool = false) {
        let app = start(Seed.audioCards + ["-MarginFoldersFixture", "YES", "-MarginTransferTest", "YES", "-MarginSpokenValues", "YES"] + arguments, dark: dark)
        func screen(_ name: String) { pause(1); step(name); note(name + " tree", app.debugDescription) }
        screen("editor")
        app.buttons["toolPen"].tap()
        screen("pen options")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()
        app.buttons["editorMoreButton"].tap()
        screen("more menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.9)).tap()
        tap(app.buttons["libraryHomeButton"], "library")
        screen("home")
        tap(app.buttons["settingsButton"], "settings")
        screen("settings")
        if app.buttons["settingsDone"].exists { app.buttons["settingsDone"].tap() }
        tap(app.buttons["sidebarTrash"], "recently deleted")
        screen("recently deleted")
    }

    // MARK: Clumsy

    func testClumsy() {
        let app = start(Seed.folders)
        let canvas = page(app)
        mark("double tap the page fast")
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        step("after double taps")
        mark("open and close menus fast")
        for _ in 0..<3 { app.buttons["editorMoreButton"].doubleTap() }
        pause(1); step("after the menu taps")
        dismissDocumentMenu(app)
        mark("write, then leave at once")
        Fingers.write(from: CGPoint(x: 200, y: 900), width: 500, height: 40, loops: 10, seconds: 0.5)
        tap(app.buttons["libraryHomeButton"], "library mid-save")
        let tile = app.buttons["notebookTile_Welcome to Margin"]
        XCTAssertTrue(tile.appears(timeout: 8))
        mark("double tap a notebook", tile); tile.doubleTap()
        XCTAssertTrue(canvas.appears(timeout: 8))
        pause(1); step("reopened with the last stroke")
        mark("start a stroke, then a second finger")
        Fingers.play([(0...30).map { (Double($0) / 60, CGPoint(x: 300 + CGFloat($0) * 6, y: 1000)) },
                      (15...30).map { (Double($0) / 60, CGPoint(x: 700, y: 1000 - CGFloat($0) * 2)) }])
        pause(0.5); step("cancelled stroke")
        tap(app.buttons["libraryHomeButton"], "library again")
        tap(app.buttons["newButton"], "new"); app.buttons["newButton"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        pause(1); step("after tapping New twice")
        mark("kill the app"); app.terminate()
        app.launchArguments += ["-MarginUITestResume", "YES", "-MarginDamagedFiles", "YES"]
        mark("launch with damaged files"); app.launch()
        pause(3); step("damaged files")
        if app.alerts.firstMatch.exists { app.alerts.buttons.firstMatch.tap() }
        pause(1); step("repair offered")
    }
}

/// Ink and zoom up close. The seeded pages (`-MarginCapturePage`) carry a red and a blue dot about the page's centre, so
/// a frame shows the page's exact place and scale.
@MainActor
final class CaptureInk: CaptureCase {
    private func start(_ kind: String, _ extra: [String] = [], dark: Bool = false) -> XCUIApplication {
        mark("launch")
        let app = launchApp(Seed.demoNoPages + ["-MarginCapturePage", kind, "-MarginUITestAnimations", "YES"] + extra, dark: dark, canvasTimeout: 30)
        continueAfterFailure = true
        pause(1.5)
        return app
    }

    func testZoomRuled() { zoom("ruled") }
    func testZoomDense() { zoom("dense") }
    func testZoomPhoto() { zoom("photo") }
    func testZoomPDF() { zoom("pdf") }
    private func zoom(_ kind: String) {
        let app = start(kind)
        let page = app.otherElements["pageCanvas"].firstMatch.frame
        let middle = CGPoint(x: page.midX, y: page.midY)
        func pinch(_ name: String, _ from: CGFloat, _ to: CGFloat, _ seconds: TimeInterval, drift: CGVector = .zero, rest: TimeInterval = 1) {
            mark(name)
            Fingers.pinch(at: middle, from: from, to: to, seconds: seconds, drift: drift)
            mark(name + " lifted")
            pause(rest)
        }
        step("fit", app.otherElements["pageCanvas"].firstMatch)
        pinch("slow in to 8x", 90, 800, 2.5); step("8x")
        pinch("slow out to fit", 800, 90, 2.5); step("fit again")
        for i in 0..<3 {
            pinch("fast in \(i)", 150, 600, 0.25, rest: 0.3)
            pinch("fast out \(i)", 600, 150, 0.25, rest: 0.3)
        }
        pause(1); step("after fast pinches")
        pinch("in while moving", 200, 600, 1, drift: CGVector(dx: 120, dy: 200)); step("3x moved")
        mark("scroll at 3x")
        Fingers.play([-40, 40].map { dx in (0...30).map { (Double($0) / 60, CGPoint(x: middle.x + dx, y: middle.y + 250 - CGFloat($0) * 16)) } })
        pause(1); step("3x scrolled")
        mark("fit"); app.buttons["fitWidthButton"].firstMatch.tap(); pause(1); step("back to fit")
        pinch("out to 50 percent", 400, 180, 0.8); step("50 percent")
    }

    /// Pinching far down a notebook, and with a text box open: neither the page nor the box may go away.
    func testZoomDeep() {
        let app = start("deep", ["-MarginForcePencilOnly", "YES"])   // one finger scrolls
        for i in 0..<5 { mark("fling \(i)"); app.swipeUp(velocity: .fast) }
        pause(1); step("far down")
        let middle = CGPoint(x: 516, y: 800)
        func pinch(_ name: String, _ from: CGFloat, _ to: CGFloat, _ seconds: TimeInterval) {
            mark(name); Fingers.pinch(at: middle, from: from, to: to, seconds: seconds); mark(name + " lifted"); pause(1)
        }
        pinch("slow in to 3x", 200, 600, 1); step("3x")
        pinch("slow out to fit", 600, 200, 1); step("fit again")
        // Several times: a fault in one frame doesn't show at every pinch.
        for i in 0..<6 { pinch("fast in \(i)", 200, 600, 0.25); pinch("back to fit \(i)", 600, 200, 0.5) }
        pinch("fast out", 700, 100, 0.25); step("after the fast ones")
        app.buttons["toolText"].tap()
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 300, dy: 700)).tap()
        let box = app.textViews["inlineTextEditor"]
        XCTAssertTrue(box.appears(timeout: 5)); box.typeText("Stays open")
        pinch("in with a text box", 200, 500, 0.8); step("text box while zoomed")
        XCTAssertTrue(box.exists, "the text box closed when the pinch ended")
        mark("go home in mid-pinch"); XCUIDevice.shared.press(.home); pause(1); app.activate(); pause(1); step("back from the home screen")
    }

    /// The words in an open text box, at fit and zoomed in, then as saved: equally sharp.
    func testTextBox() {
        let app = start("ruled")
        app.buttons["toolText"].tap()
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 420, dy: 700)).tap()
        let box = app.textViews["inlineTextEditor"]
        XCTAssertTrue(box.appears(timeout: 5)); box.typeText("Sharp while\ntyping, too")
        let middle = CGPoint(x: box.frame.minX + 60, y: box.frame.minY + 20)
        pause(0.5); step("open at fit")
        Fingers.pinch(at: middle, from: 200, to: 700, seconds: 0.8); pause(1); step("open zoomed in")
        box.typeText("\nand a new line"); pause(0.5); step("new line while zoomed")
        // Done is off the screen at this zoom; a tap on the page below closes the box too.
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 516, dy: 1200)).tap(); pause(1); step("saved")
        XCTAssertFalse(box.exists)
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: middle.x, dy: middle.y)).tap()
        XCTAssertTrue(box.appears(timeout: 5)); pause(0.5); step("opened again while zoomed")
    }

    func testPens() {
        let app = start("pens")
        step("pens at fit")
        for (label, count) in [("2x", 4), ("4x", 4), ("8x", 4)] {
            for _ in 0..<count { app.typeKey("=", modifierFlags: .command) }
            pause(1); step("pens at \(label)")
        }
    }
    func testPensDark() {
        let app = start("pens", dark: true)
        step("pens at fit"); _ = app
    }

    /// Written with real touches: what the live ink looks like, and whether anything moves when the pen lifts.
    func testLiveInk() {
        let app = start("ruled")
        for tool in ["toolPen", "toolHighlighter"] {
            app.buttons[tool].tap()
            // A second tap on a chosen tool opens its options; a tap outside closes them.
            if app.buttons["toolOptionsDone"].exists { app.buttons["toolOptionsDone"].tap() }
            let y: CGFloat = tool == "toolPen" ? 420 : 760
            mark("\(tool) slow"); Fingers.write(from: CGPoint(x: 160, y: y), width: 500, height: 60, loops: 6, seconds: 2)
            mark("\(tool) slow lifted"); pause(1); step("\(tool) slow")
            mark("\(tool) fast"); Fingers.write(from: CGPoint(x: 160, y: y + 110), width: 500, height: 60, loops: 6, seconds: 0.35)
            mark("\(tool) fast lifted"); pause(1); step("\(tool) fast")
        }
        app.buttons["toolPen"].tap()
        for _ in 0..<8 { app.typeKey("=", modifierFlags: .command) }
        pause(1)
        mark("pen at 4x"); Fingers.write(from: CGPoint(x: 160, y: 900), width: 600, height: 200, loops: 4, seconds: 1.2)
        mark("pen at 4x lifted"); pause(1); step("pen at 4x")
    }

    /// THE-108: the page after the find bar closes, and the first stroke after that.
    func testFindBar() {
        for kind in ["dense", "pdf"] {
            let app = start(kind)
            step("\(kind) before")
            for round in 1...3 {
                tapTitleMenuItem("notebookSearchButton", app)
                let field = app.textFields["findField"]
                XCTAssertTrue(field.appears(timeout: 5))
                field.tap(); field.typeText("zyzzyva")
                pause(4)   // long enough for Core Animation to drop tiles it doesn't need
                let done = app.buttons["findDone"]
                mark("\(kind) close \(round)", app.otherElements["findBar"]); done.tap()
                pause(1.5)
                mark("\(kind) first stroke \(round)")
                Fingers.write(from: CGPoint(x: 300, y: 1000), width: 200, height: 40, loops: 3, seconds: 0.4)
                pause(1)
            }
            step("\(kind) after")
        }
    }
}
