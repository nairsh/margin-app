import XCTest

/// THE-137: a copy of a document as a file in Files. THE-135: Share and Page Template in the library's long-press menu.
@MainActor
final class SaveCopyUITests: XCTestCase {
    func testLibraryMenuSavesACopySharesAndChangesTheTemplate() {
        useLandscape()
        let app = launchApp(Seed.demoNoPages)
        tapHome(app)
        let tile = app.buttons["notebookTile_Welcome to Margin"].firstMatch
        XCTAssertTrue(tile.appears(timeout: 10))
        tile.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Share…"].appears(timeout: 5))
        shot("library long-press menu")
        tapMenuItem("Page Template…", app)
        app.buttons["template_grid"].waitAndTap()
        app.buttons["applyTemplateButton"].tap()
        XCTAssertTrue(app.buttons["applyTemplateButton"].waitForNonExistence(timeout: 5))

        tile.press(forDuration: 1)
        tapMenuItem("Share…", app)
        XCTAssertTrue(app.element("exportSheet").appears(timeout: 5))
        app.buttons["exportDismiss"].tap()
        XCTAssertTrue(app.element("exportSheet").waitForNonExistence(timeout: 5))

        tile.press(forDuration: 1)
        tapMenuItem("Save a Copy…", app)
        XCTAssertTrue(app.element("saveCopySheet").appears(timeout: 5))
        XCTAssertTrue(app.buttons["saveCopyPDF"].isSelected)
        shot("save a copy")
        app.buttons["saveCopyBundle"].tap()
        XCTAssertTrue(wait("isSelected == true", app.buttons["saveCopyBundle"]))
        app.buttons["saveCopyConfirm"].tap()
        // The system's place picker (another process: only its buttons can be seen).
        let save = app.button(where: "label IN {'Save', 'Move', 'Export'}")
        XCTAssertTrue(save.appears(timeout: 20), "the place picker opens")
        waitStill(save)
        shot("save a copy, place picker")
        save.tap()
        // A copy from an earlier run is there: take its place.
        let replace = app.button(where: "label == 'Replace'")
        if !app.element("saveCopySheet").waitForNonExistence(timeout: 4), replace.exists { replace.tap() }
        XCTAssertTrue(app.element("saveCopySheet").waitForNonExistence(timeout: 10), "saved, so the sheet closes")

        // The document is still here, with its new paper.
        tile.tap()
        XCTAssertTrue(app.pageCanvas(showing: "paper=grid").appears(timeout: 10))
    }

    func testEditorMenuOffersSaveACopy() {
        let app = launchApp(Seed.demoNoPages)
        app.buttons["editorMoreButton"].firstMatch.tap()
        let item = app.button(where: "label == 'Save a Copy…'")
        revealDocumentItem(item, app)
        shot("save a copy in the menu")
        item.tap()
        XCTAssertTrue(app.element("saveCopySheet").appears(timeout: 5))
    }
}
