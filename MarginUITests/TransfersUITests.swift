import XCTest

/// Import and export: cancelling a large import, PDF export, unreadable pages reported in PDF and bundle exports,
/// Export from the "…" menu, and these screens at large text and in a narrow window. Data: `Seed.transfers`.
@MainActor
final class TransfersUITests: XCTestCase {
    func testImportCancelLight() { importCancel(dark: false) }
    func testImportCancelDark() { importCancel(dark: true) }
    func testPDFExportLight() { export(dark: false) }
    func testPDFExportDark() { export(dark: true) }
    func testUnreadableExportLight() { export(dark: false, unreadable: true) }
    func testUnreadableExportDark() { export(dark: true, unreadable: true) }

    func testReflowAndTransfersAtAccessibilityTextSize() {
        let app = launchApp(Seed.transfers + ["-MarginReflowFixture", "YES",
                                              "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
        deletePage(app)
        assertControls(app, ["noticeUndoButton"])
        assertInsideWindow(app, app.staticTexts["Page 1 deleted."])
        shot("Deleted page notice large text")
        app.buttons["noticeUndoButton"].tap()
        XCTAssertTrue(waitFor { app.staticTexts["currentPageLabel"].label == "Page 1 of 2" })
        openReflow(app)
        assertControls(app, ["reflowApplyButton", "reflowCancelButton"])
        assertInsideWindow(app, app.sliders["reflowWidthSlider"])
        shot("Reflow large text")
        app.buttons["reflowCancelButton"].tap()
        XCTAssertTrue(waitFor { !app.buttons["reflowCancelButton"].exists })
        openExport(app)
        shot("Export large text")
        accessibleExport(app, name: "large text")
        app.buttons["Done"].tap()
        startImport(app)
        assertControls(app, ["cancelImportButton"])
        shot("Import large text")
        app.buttons["cancelImportButton"].tap()
        XCTAssertTrue(waitFor { !app.buttons["cancelImportButton"].exists })
    }

    func testReflowAtPageEdgeAndTransfersInCompactWidth() {
        let app = launchApp(Seed.transfers + ["-MarginReflowFixture", "YES"])
        narrowWindow(app)
        openReflow(app)
        assertControls(app, ["reflowApplyButton", "reflowCancelButton"])
        assertInsideWindow(app, app.sliders["reflowWidthSlider"])
        shot("Reflow compact at right edge")
        app.sliders["reflowWidthSlider"].adjust(toNormalizedSliderPosition: 0)
        app.buttons["reflowCancelButton"].tap()
        XCTAssertTrue(waitFor { !app.buttons["reflowApplyButton"].exists })
        deletePage(app)
        assertControls(app, ["noticeUndoButton"])
        // A narrow window shows both pages whole; the topmost is the current page, so page 1 is the one deleted.
        let notice = app.staticTexts["Page 1 deleted."]
        XCTAssertTrue(notice.appears(timeout: 5))
        assertInsideWindow(app, notice)
        shot("Deleted page notice compact")
        app.buttons["noticeUndoButton"].tap()
        XCTAssertTrue(waitFor { app.staticTexts["currentPageLabel"].label.hasSuffix(" of 2") })
        XCTAssertFalse(app.buttons["exportToolbarButton"].exists, "narrow windows keep Export in More")
        openExport(app)
        shot("Export compact")
        accessibleExport(app, name: "compact")
        app.buttons["Done"].tap()
        startImport(app)
        assertControls(app, ["cancelImportButton"])
        shot("Import compact")
        app.buttons["cancelImportButton"].tap()
        XCTAssertTrue(waitFor { !app.buttons["cancelImportButton"].exists })
    }

    private func startImport(_ app: XCUIApplication) {
        tapHome(app)
        XCTAssertTrue(app.buttons["notebookTile_Welcome to Margin"].appears(timeout: 8))
        let new = app.buttons["newButton"].firstMatch
        waitStill(new)   // a tap while the sidebar slides in lands beside the button
        new.tap()
        let bundle = app.buttons["importBundleFixture"]
        revealDocumentItem(bundle, app)   // at large text the menu scrolls
        bundle.tap()
        XCTAssertTrue(app.element("importProgress").appears(timeout: 15))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '10 of 200 pages'")).firstMatch.appears(timeout: 10))
    }

    private func importCancel(dark: Bool) {
        useLandscape()
        let app = launchApp(Seed.transfers, dark: dark)
        startImport(app)
        assertControls(app, ["cancelImportButton"])
        shot("w3-l6-s3a-import-progress-\(dark ? "dark" : "light")")
        app.buttons["cancelImportButton"].tap()
        XCTAssertTrue(waitFor { !app.buttons["cancelImportButton"].exists })
        XCTAssertFalse(app.buttons["notebookTile_Large import"].exists)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'notebookTile_' ")).count, 1)
        // A second import also cancels cleanly; stale callbacks must not revive the first overlay.
        app.buttons["notebookTile_Welcome to Margin"].tap()
        startImport(app)
        app.buttons["cancelImportButton"].tap()
        XCTAssertTrue(waitFor { !app.buttons["cancelImportButton"].exists })
        XCTAssertFalse(app.buttons["notebookTile_Large import"].exists)
    }

    /// The top-bar button in wide windows; More → Export… in narrow ones (scrolled to at large text sizes).
    private func openExport(_ app: XCUIApplication) {
        let toolbar = app.buttons["exportToolbarButton"]
        if toolbar.exists && toolbar.isHittable { toolbar.tap() } else { tapMoreItem("exportMenuButton", app) }
        // Regular width: the V3.5 sheet, Export… in its header. Compact width: the form, scrolled to Export.
        let sheet = app.buttons["exportConfirm"], formStart = app.buttons["startExportButton"]
        XCTAssertTrue(waitFor { sheet.exists || formStart.exists })
        if sheet.exists {
            XCTAssertTrue(sheet.isHittable)
            return
        }
        let form = app.collectionViews.containing(.any, identifier: "exportFormat").firstMatch
        XCTAssertTrue(form.appears(timeout: 5))
        for _ in 0..<6 where !(formStart.exists && formStart.isHittable) { form.swipeUp(velocity: .slow) }
        XCTAssertTrue(formStart.isHittable)
    }

    /// Export… (V3.5 sheet) or Export (compact form).
    private func startExport(_ app: XCUIApplication) {
        app.buttons["exportConfirm"].exists ? app.buttons["exportConfirm"].tap() : app.buttons["startExportButton"].tap()
    }

    private func export(dark: Bool, unreadable: Bool = false) {
        let app = launchApp(Seed.transfers + (unreadable ? ["-MarginUnreadableExport", "YES"] : []), dark: dark)
        openExport(app)
        shot("Export options \(unreadable ? "unreadable" : "pdf") \(dark ? "dark" : "light")")
        startExport(app)
        XCTAssertTrue(app.staticTexts["exportReady"].appears(timeout: 15))
        if unreadable {
            XCTAssertEqual(app.staticTexts["exportUnreadablePages"].label, "Page 2 couldn't be read and is blank.")
            shot("Unreadable PDF page \(dark ? "dark" : "light")")
            app.buttons["Export again"].tap()
            app.buttons["exportFormat_bundle"].tap()
            startExport(app)
            XCTAssertTrue(app.buttons["importExportedFixture"].appears(timeout: 15))
            XCTAssertEqual(app.staticTexts["exportUnreadablePages"].label, "Page 2 couldn't be read and is blank.")
            shot("Unreadable bundle page \(dark ? "dark" : "light")")
        } else { shot("PDF ready \(dark ? "dark" : "light")") }
    }

    private func accessibleExport(_ app: XCUIApplication, name: String) {
        startExport(app)
        XCTAssertTrue(app.staticTexts["exportReady"].appears(timeout: 15))
        assertInsideWindow(app, app.staticTexts["exportReady"])
        shot("PDF ready \(name)")
    }
}
