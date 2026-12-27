import XCTest

/// Page templates: a new page from the template grid, and a template change on selected pages that one undo reverts.
/// Data: `Seed.tabs`.
@MainActor
final class PageTemplatesUITests: XCTestCase {
    func testTemplateNewPageAndSelectedPagesSingleUndo() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(Seed.tabs)
        tapMoreItem("newPageTemplateButton", app)
        app.buttons["template_cornell"].waitAndTap(); app.buttons["paperColor1"].tap(); app.buttons["Letter"].tap()
        shot("new page template grid", app)
        app.buttons["applyTemplateButton"].tap()
        XCTAssertTrue(wait("label == 'Page 2 of 4'", app.staticTexts["currentPageLabel"]))
        XCTAssertTrue(app.pageCanvas(showing: "paper=cornell").appears(timeout: 8))
        XCTAssertTrue(app.pageCanvas(showing: "size=612.0x792.0").exists)
        // Change template for pages 1 and 2 at once; one undo restores both.
        app.buttons["selectPagesButton"].tap()
        app.buttons["pageThumbnail1"].tap(); app.buttons["pageThumbnail2"].tap()
        app.buttons["selectedPagesTemplateButton"].tap()
        app.buttons["template_grid"].waitAndTap()
        shot("selected pages change template", app)
        app.buttons["applyTemplateButton"].tap()
        app.buttons["selectPagesButton"].tap()
        XCTAssertTrue(waitFor { !app.pageCanvas(showing: "paper=cornell").exists && app.pageCanvas(showing: "paper=grid").exists })
        shot("selected pages after template change", app)
        app.buttons["undoButton"].tap()
        XCTAssertTrue(app.pageCanvas(showing: "paper=cornell").appears(timeout: 8))
        app.buttons["pageThumbnail1"].tap()
        XCTAssertTrue(app.pageCanvas(showing: "paper=lined").appears(timeout: 8))
    }
}
