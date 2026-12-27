import XCTest

/// Links between pages: link to a page in another notebook, follow it, see the backlink, and a link whose target
/// page was deleted explains itself. Data: `Seed.history` ("Linked notebook").
@MainActor
final class PageLinksUITests: XCTestCase {
    func testLinkFollowBacklinkAndDeletedTarget() {
        let app = launchApp(Seed.history + ["-MarginTransferTest", "YES"])
        tapMoreItem("Link to…", app)
        app.buttons["linkTargetNotebook_Linked notebook"].tap()
        app.buttons["linkTargetPage2"].tap()
        app.buttons["toolLasso"].tap()
        let link = app.buttons["pageLink"].firstMatch
        XCTAssertTrue(link.appears(timeout: 5))
        shot("Page link badge", app)
        link.tap()
        XCTAssertTrue(wait("label == 'Page 2 of 2'", app.staticTexts["currentPageLabel"]))
        tapMoreItem("Backlinks", app)
        XCTAssertTrue(app.buttons["backlinkRow"].appears(timeout: 5))
        shot("Backlinks to current page", app)
        app.buttons["Done"].tap()
        tapMoreItem("Delete Page", app)
        app.buttons["confirmDeletePageButton"].firstMatch.tap()
        tapHome(app)
        app.buttons["notebookTile_Welcome to Margin"].tap()
        XCTAssertTrue(app.buttons["brokenPageLink"].appears(timeout: 8))
        shot("Broken link explains deleted target", app)
    }
}
