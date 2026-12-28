import XCTest

/// P8c: the V3.5 "New document" sheet (N6, Figma `136:33869`). It opens from the options
/// of "+ New" on Home; Create makes the notebook with the chosen
/// template, size, orientation and title and opens it. Note and Board are entry points only (owner decision 1).
@MainActor
final class NewDocumentUITests: XCTestCase {
    /// A fresh library and the sheet's defaults (Dotted A4 portrait): the test reset clears the remembered settings
    /// with the rest of the preferences (`Prefs`).
    private func launch(demo: Bool = true) -> XCUIApplication {
        let app = launchApp(demo ? Seed.demo : [], canvasTimeout: nil)
        if demo { tapHome(app) }
        return app
    }

    private func sheet(_ app: XCUIApplication) -> XCUIElement { app.element("newDocumentSheet") }

    /// Home's "+ New", then New Notebook with Options….
    private func openSheet(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let new = app.buttons["homeNewButton"]
        XCTAssertTrue(new.appears(timeout: 10), file: file, line: line)
        waitStill(new, file: file, line: line)   // Home slides in after the editor closes
        new.tap()
        app.buttons["newDocumentMenuItem"].waitAndTap()
        XCTAssertTrue(sheet(app).appears(timeout: 5), file: file, line: line)
    }

    private func quickNotes(_ app: XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'notebookTile_' AND label BEGINSWITH 'Quick Note'"))
    }

    /// THE-152: one press of "+" shows the options and stays open; a press beside them or a late second press closes them
    /// and makes nothing. There are two ways to a notebook: at once, or with options.
    func testPlusShowsTheOptions() {
        let app = launch()
        let new = app.buttons["homeNewButton"], notebook = app.buttons["newNotebookMenuItem"]
        XCTAssertTrue(new.appears(timeout: 10))
        waitStill(new)
        new.tap()
        XCTAssertTrue(notebook.appears(timeout: 3))
        for id in ["newNotebookMenuItem", "newDocumentMenuItem", "newFolderMenuItem", "importPDFButton"] {
            XCTAssertTrue(app.buttons[id].isHittable, id)
        }
        XCTAssertEqual(app.buttons["newDocumentMenuItem"].label, "New Notebook with Options…")
        XCTAssertFalse(app.buttons["command.app.quickNote"].exists, "no third way")
        waitStill(notebook)
        shot("THE-152 options of +", app)
        app.point(0.6, 0.9).tap()
        XCTAssertTrue(notebook.waitForNonExistence(timeout: 3), "a press beside the options closes them")

        let place = app.point(0, 0).withOffset(CGVector(dx: new.frame.midX, dy: new.frame.midY))   // the button is behind the options
        place.tap()
        XCTAssertTrue(notebook.appears(timeout: 3))
        waitStill(notebook)   // longer than a double-click
        place.tap()
        XCTAssertTrue(notebook.waitForNonExistence(timeout: 3), "a late second press closes them")
        XCTAssertFalse(app.pageCanvas.appears(timeout: 1))
        XCTAssertEqual(quickNotes(app).count, 0)
    }

    /// THE-152: a double-click on any "+" opens one quick note, asks nothing and leaves no menu behind.
    func testDoubleTapOnPlusMakesOneQuickNote() {
        let app = launch()
        // A third tap must not open the options over the note. XCTest's taps are faster than a person's, so the last
        // time is two taps 0.25 s apart.
        for (index, (id, taps)) in [("homeNewButton", 2), ("newButton", 2), ("homeNewButton", 3), ("homeNewButton", 0)].enumerated() {
            let new = app.buttons[id]
            XCTAssertTrue(new.appears(timeout: 10), id)
            waitStill(new)
            if taps > 0 {
                new.tap(withNumberOfTaps: taps, numberOfTouches: 1)
            } else {
                let place = CGPoint(x: new.frame.midX, y: new.frame.midY)
                Fingers.play([[(0, place), (0.05, place)], [(0.25, place), (0.3, place)]])
            }
            let opened = app.pageCanvas.appears(timeout: 15)
            if !opened { shot("THE-152 no note after \(taps) taps on \(id)", app) }
            XCTAssertTrue(opened, "\(id), \(taps) taps: the note opens")
            XCTAssertFalse(sheet(app).exists, "\(id): nothing is asked")
            XCTAssertFalse(app.buttons["newNotebookMenuItem"].exists, "\(id): no menu over the note")
            tapHome(app)
            XCTAssertTrue(quickNotes(app).firstMatch.appears(timeout: 8))
            XCTAssertFalse(app.buttons["newNotebookMenuItem"].exists, "\(id): no menu on Home")
            XCTAssertEqual(quickNotes(app).count, index + 1, "\(id): one note each")
        }
        shot("THE-152 Home with quick notes", app)
    }

    /// Template, size, orientation and title, then Create opens the notebook with those settings.
    func testCreateWithTemplateAndSize() {
        let app = launch()
        openSheet(app)
        XCTAssertTrue(app.buttons["template_dotted"].isSelected)
        XCTAssertTrue(app.buttons["newDocumentSize_a4"].isSelected)
        XCTAssertTrue(app.buttons["newDocumentOrientation_portrait"].isSelected)
        XCTAssertEqual(app.buttons["newDocumentLocation"].value as? String, "Home")
        shot("p8c N6 new document sheet", app)

        app.buttons["template_grid"].tap()
        XCTAssertTrue(app.buttons["template_grid"].isSelected)
        XCTAssertFalse(app.buttons["template_dotted"].isSelected)
        app.buttons["newDocumentSize_letter"].tap()
        app.buttons["newDocumentOrientation_landscape"].tap()
        XCTAssertTrue(app.buttons["newDocumentSize_letter"].isSelected)
        XCTAssertTrue(app.buttons["newDocumentOrientation_landscape"].isSelected)
        XCTAssertTrue(app.staticTexts["ownTemplatesHint"].exists, "what My templates takes")
        XCTAssertFalse(app.buttons["clearNotebookTitle"].exists)
        app.textFields["notebookTitleField"].enter("Wrong name")
        app.buttons["clearNotebookTitle"].waitAndTap()
        app.textFields["notebookTitleField"].typeText("Analysis — Übung 3")   // still being typed in
        shot("p8c N6 choices", app)

        app.buttons["newDocumentCreate"].tap()
        XCTAssertTrue(app.pageCanvas.appears(timeout: 15), "Create opens the new notebook")
        XCTAssertFalse(sheet(app).exists)
        XCTAssertTrue(app.pageCanvas(showing: "paper=grid").appears(timeout: 8))
        XCTAssertTrue(app.pageCanvas(showing: "size=792.0x612.0").exists, "Letter in landscape")
        shot("p8c created notebook", app)

        tapHome(app)
        XCTAssertTrue(app.buttons["notebookTile_Analysis — Übung 3"].appears(timeout: 8), "the notebook is in the library with its title")
        shot("p8c library with new notebook", app)
    }

    /// The sheet remembers the last template, size and orientation, but not the title.
    func testSheetRemembersTheLastChoices() throws {
        useLandscape()
        let app = launch()
        openSheet(app)
        app.buttons["template_cornell"].tap()
        app.buttons["newDocumentSize_a5"].tap()
        app.buttons["newDocumentOrientation_landscape"].tap()
        app.textFields["notebookTitleField"].enter("Sketchbook")
        app.buttons["newDocumentCreate"].tap()
        XCTAssertTrue(app.pageCanvas.appears(timeout: 15))
        XCTAssertTrue(app.pageCanvas(showing: "paper=cornell").appears(timeout: 8))
        XCTAssertTrue(app.pageCanvas(showing: "size=595.28x419.53").exists, "A5 in landscape")
        tapHome(app)

        // Opened again: the last template, size and orientation are remembered; the title is not.
        openSheet(app)
        XCTAssertTrue(app.buttons["template_cornell"].isSelected)
        XCTAssertTrue(app.buttons["newDocumentSize_a5"].isSelected)
        XCTAssertTrue(app.buttons["newDocumentOrientation_landscape"].isSelected)
        XCTAssertTrue((app.textFields["notebookTitleField"].value as? String ?? "").hasPrefix("Notebook · "), "the title field starts empty and shows the placeholder")
        app.buttons["newDocumentCancel"].tap()
        XCTAssertTrue(wait("exists == false", sheet(app)))
        XCTAssertTrue(app.buttons["homeNewButton"].appears(timeout: 5))
    }

    /// Slide 16:9 is always landscape (Orientation fixed); picking another size offers the choice again.
    func testSlideSizeFixesOrientationToLandscape() throws {
        let app = launch()
        openSheet(app)
        // Landscape for the A4 portrait after it: the sheet opens again with that choice remembered.
        app.buttons["newDocumentOrientation_landscape"].tap()
        app.textFields["notebookTitleField"].enter("Wide notes")
        app.buttons["newDocumentCreate"].tap()
        XCTAssertTrue(app.pageCanvas.appears(timeout: 15))
        XCTAssertTrue(app.pageCanvas(showing: "size=841.89x595.28").appears(timeout: 8), "A4 in landscape")
        tapHome(app)

        openSheet(app)
        XCTAssertTrue(app.buttons["newDocumentSize_a4"].isSelected)
        XCTAssertTrue(app.buttons["newDocumentOrientation_landscape"].isSelected, "landscape was remembered")
        app.buttons["newDocumentSize_slide"].tap()
        XCTAssertTrue(app.buttons["newDocumentOrientation_landscape"].isSelected)
        XCTAssertFalse(app.buttons["newDocumentOrientation_portrait"].isEnabled, "Slide 16:9 has no orientation to choose")
        shot("p8c slide 16:9", app)
        app.buttons["newDocumentCreate"].tap()
        XCTAssertTrue(app.pageCanvas(showing: "size=960.0x540.0").appears(timeout: 15), "Slide 16:9 is 960 × 540")
        tapHome(app)
        // Opened again: Slide 16:9 is remembered (landscape, no orientation to choose); Cancel makes nothing.
        openSheet(app)
        XCTAssertTrue(app.buttons["newDocumentSize_slide"].isSelected)
        XCTAssertTrue(app.buttons["newDocumentOrientation_landscape"].isSelected)
        app.buttons["newDocumentCancel"].tap()
        XCTAssertTrue(wait("exists == false", sheet(app)))
    }

    /// Cancel creates nothing and leaves the library as it was.
    func testCancelCreatesNothing() throws {
        let app = launch()
        let tiles = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'notebookTile_'")).count
        openSheet(app)
        app.buttons["template_music"].tap()
        app.textFields["notebookTitleField"].enter("Never made")
        app.buttons["newDocumentCancel"].tap()
        XCTAssertTrue(wait("exists == false", sheet(app)))
        XCTAssertTrue(app.buttons["homeNewButton"].appears(timeout: 5))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'notebookTile_'")).count, tiles)
        XCTAssertFalse(app.pageCanvas.exists, "no notebook opened")
    }

    /// + > New Notebook creates and opens straight away with the remembered settings.
    func testQuickCreateFastPathKeepsLastSettings() throws {
        let app = launch()
        app.buttons["homeNewButton"].tap(); app.buttons["newNotebookMenuItem"].waitAndTap()
        XCTAssertTrue(app.pageCanvas.appears(timeout: 15), "one tap opens a notebook, no sheet")
        XCTAssertTrue(app.pageCanvas(showing: "paper=dotted").appears(timeout: 8), "Dotted A4 portrait by default")
        XCTAssertTrue(app.pageCanvas(showing: "size=595.28x841.89").exists)
        tapHome(app)
        XCTAssertTrue(app.button(where: "identifier BEGINSWITH 'notebookTile_' AND label CONTAINS 'Notebook · '").appears(timeout: 8), "named by the day")
    }

    /// Dark paper: chosen in the sheet, on the new page, and there the next time. Black ink is written so that it can be seen.
    func testDarkPaperInTheSheet() {
        let app = launch()
        openSheet(app)
        XCTAssertTrue(app.buttons["newDocumentColor_white"].isSelected)
        app.buttons["newDocumentColor_dark"].tap()
        XCTAssertTrue(app.buttons["newDocumentColor_dark"].isSelected)
        shot("New notebook with dark paper", app)
        app.buttons["newDocumentCreate"].tap()
        XCTAssertTrue(app.pageCanvas.appears(timeout: 15))
        app.pageCanvas.drag(from: (0.2, 0.3), to: (0.7, 0.35))
        XCTAssertTrue(wait("value BEGINSWITH '1 elements'", app.pageCanvas), "\(app.pageCanvas.value ?? "")")
        shot("Pen on dark paper", app)
        tapHome(app)
        openSheet(app)
        XCTAssertTrue(app.buttons["newDocumentColor_dark"].isSelected, "remembered")
        app.buttons["newDocumentCancel"].tap()
    }
}
