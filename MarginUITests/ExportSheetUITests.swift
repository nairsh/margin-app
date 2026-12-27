import XCTest

/// Phase 5e: the V3.5 export sheet (N13), its in-progress state (B8) and the entry points (Margin's Figma
/// file). `-MarginTransferTest` holds each export for 2 s (a cancel window) and shows the result
/// in the sheet instead of opening the share sheet.
@MainActor
final class ExportSheetUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        launchApp(Seed.demoNoPages + ["-MarginTransferTest", "YES"])
    }

    func testCurrentPagePDFFromTheDocumentMenu() {
        useLandscape()
        let app = launch()
        openExportSheet(app)
        // N13 defaults: PDF, all pages, page template on, the title as the file name.
        XCTAssertTrue(app.buttons["exportFormat_pdf"].isSelected)
        XCTAssertTrue(app.buttons["exportRange_all"].isSelected)
        XCTAssertEqual(app.switches["exportIncludeTemplate"].value as? String, "1")
        XCTAssertTrue((app.textFields["exportFileName"].value as? String ?? "").hasSuffix(".pdf"))
        XCTAssertFalse(app.buttons["exportFormat_markdown"].exists, "no placeholder Markdown format")
        shot("w3-l6-n13-export", app)

        app.buttons["exportRange_current"].tap()
        XCTAssertTrue(app.buttons["exportRange_current"].isSelected)
        app.buttons["exportConfirm"].tap()
        XCTAssertTrue(app.element("exportProgress").appears(timeout: 5))
        XCTAssertTrue(app.staticTexts["exportReady"].appears(timeout: 15))
        XCTAssertTrue(app.staticTexts["exportFileResult"].label.hasSuffix(".pdf"))
        XCTAssertTrue(app.buttons["shareExportButton"].isEnabled)
        shot("5e export ready", app)
        app.buttons["exportDone"].tap()
        XCTAssertTrue(wait("exists == false", app.element("exportSheet")))
    }

    func testCustomRangeIsCheckedThenExportsImages() {
        let app = launch()
        openExportSheet(app)
        app.buttons["exportFormat_image"].tap()
        XCTAssertTrue(app.buttons["exportFormat_image"].isSelected)
        app.buttons["exportRange_custom"].tap()
        let field = app.textFields["exportRangeField"]
        XCTAssertTrue(field.appears(timeout: 5))
        // Empty: Export… waits for a range; a page past the end explains itself.
        XCTAssertFalse(app.buttons["exportConfirm"].isEnabled)
        field.enter("1-99")
        XCTAssertTrue(app.staticTexts["exportRangeError"].appears(timeout: 5))
        XCTAssertTrue(app.staticTexts["exportRangeError"].label.contains("doesn't exist"))
        XCTAssertFalse(app.buttons["exportConfirm"].isEnabled)
        shot("5e range error", app)
        field.typeText(XCUIKeyboardKey.delete.rawValue + XCUIKeyboardKey.delete.rawValue + XCUIKeyboardKey.delete.rawValue)
        // "1" is left: page 1 only.
        XCTAssertTrue(wait("exists == false", app.staticTexts["exportRangeError"]))
        // One page as an image: a single PNG named after the notebook.
        XCTAssertTrue(wait("value ENDSWITH '.png'", app.textFields["exportFileName"]))
        XCTAssertTrue(app.buttons["exportConfirm"].isEnabled)
        app.buttons["exportConfirm"].tap()
        XCTAssertTrue(app.staticTexts["exportReady"].appears(timeout: 15))
        XCTAssertTrue(app.staticTexts["exportFileResult"].label.hasSuffix(".png"))
        app.buttons["exportDone"].tap()
    }

    func testCancelInProgressExportLeavesTheSheetReady() {
        useLandscape()
        let app = launch()
        openExportSheet(app)
        app.buttons["exportConfirm"].tap()
        let cancel = app.buttons["exportCancel"]
        XCTAssertTrue(cancel.appears(timeout: 5))
        XCTAssertTrue(app.element("exportProgress").exists)
        shot("w3-l6-b8-export-progress", app)
        cancel.tap()
        XCTAssertTrue(wait("label CONTAINS 'canceled'", app.staticTexts["exportMessage"]))
        XCTAssertFalse(app.staticTexts["exportReady"].exists)
        // The options are back and the same export runs to the end.
        app.buttons["exportConfirm"].waitAndTap()
        XCTAssertTrue(app.staticTexts["exportReady"].appears(timeout: 15))
    }

    func testManagePagesExportPreselectsTheSelection() {
        let app = launch()
        app.staticTexts["currentPageLabel"].firstMatch.tap()
        app.buttons["showAllPagesButton"].waitAndTap()
        XCTAssertTrue(app.element("allPages").appears(timeout: 5))
        app.buttons["managePagesSelect"].tap()
        app.buttons["pageThumb_1"].tap()
        XCTAssertTrue(wait("label == %@", app.staticTexts["allPagesSelectionCount"], "1 selected"))
        app.buttons["actionBar_export"].tap()
        let selected = app.buttons["exportRange_selected"]
        XCTAssertTrue(selected.appears(timeout: 5))
        XCTAssertTrue(selected.isSelected)
        XCTAssertEqual(selected.label, "Selected 1")
        shot("5e export selected pages", app)
        app.buttons["exportConfirm"].tap()
        XCTAssertTrue(app.staticTexts["exportReady"].appears(timeout: 15))
        app.buttons["exportDone"].tap()
    }

    /// Export from the top-bar button: cancel mid-way, then a PDF, then an open-data bundle that imports as a second
    /// copy. Data: `Seed.history`.
    func testExportCancelPDFAndImportBundle() {
        let app = launchApp(Seed.history + ["-MarginTransferTest", "YES"])
        app.buttons["exportToolbarButton"].tap()   // one tap, as in Goodnotes; compact widths use More → Export…
        app.buttons["exportConfirm"].tap()
        app.buttons["exportCancel"].waitAndTap()
        XCTAssertTrue(wait("label CONTAINS 'canceled'", app.staticTexts["exportMessage"]))
        shot("Export cancelled safely", app)
        app.buttons["exportConfirm"].tap()
        XCTAssertTrue(app.staticTexts["exportReady"].appears(timeout: 12))
        shot("PDF export ready", app)
        app.buttons["Export again"].tap()
        app.buttons["exportFormat_bundle"].tap()
        app.buttons["exportConfirm"].tap()
        app.buttons["importExportedFixture"].waitAndTap(timeout: 12)
        XCTAssertTrue(wait("label CONTAINS 'imported'", app.staticTexts["exportMessage"]))
        shot("Open data bundle imported", app)
        app.buttons["Done"].tap()
        tapHome(app)
        XCTAssertEqual(app.buttons.matching(identifier: "notebookTile_Welcome to Margin").count, 2)
    }
}
