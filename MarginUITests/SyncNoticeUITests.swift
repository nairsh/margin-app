import XCTest

/// The library banner for a notebook another device deleted forever, whose unseen work here sync kept in a copy.
/// `-MarginRecoveredNoticeTest` (App/Debug/RecoveredNoticeFixture.swift) feeds a recovered copy through the same path sync uses.
@MainActor
final class SyncNoticeUITests: XCTestCase {
    private func launch(count: Int = 1, dark: Bool = false, extra: [String] = []) -> XCUIApplication {
        launchApp(["-MarginRecoveredNoticeTest", "YES", "-MarginRecoveredNoticeCount", "\(count)"] + extra, dark: dark, canvasTimeout: nil)
    }

    private func message(_ app: XCUIApplication) -> XCUIElement { app.staticTexts["recoveryMessage"].firstMatch }

    func testRecoveredCopyBannerLightOpensCopy() {
        let app = launch()
        let text = message(app)
        XCTAssertTrue(text.appears(timeout: 10))
        XCTAssertEqual(text.label, "“Field Notes” was deleted on another device. Your changes were kept in “Field Notes (Recovered)”.")
        XCTAssertTrue(app.buttons["notebookTile_Field Notes (Recovered)"].appears(timeout: 8))
        shot("Recovered copy banner, light", app)
        app.buttons["recoveryOpenButton"].tap()
        // One document open: no tab row, the toolbar's title menu names it (V3.5 R1a).
        let copy = "Field Notes (Recovered)"
        XCTAssertTrue(app.button(where: "(identifier BEGINSWITH 'documentTab_' AND label == %@ AND isSelected == true) OR (identifier == 'documentTitleMenu' AND label BEGINSWITH %@)", copy, copy).appears(timeout: 8))
        // Opening the copy answers the notice: back in the library, it is gone.
        tapHome(app)
        XCTAssertTrue(app.buttons["notebookTile_Field Notes (Recovered)"].appears(timeout: 8))
        XCTAssertFalse(message(app).exists)
    }

    func testRecoveredCopyBannerDarkDismisses() {
        let app = launch(dark: true)
        let text = message(app)
        XCTAssertTrue(text.appears(timeout: 10))
        shot("Recovered copy banner, dark", app)
        app.buttons["recoveryDismissButton"].tap()
        XCTAssertTrue(wait("exists == false", text))
        // The copy stays; only the message goes.
        XCTAssertTrue(app.buttons["notebookTile_Field Notes (Recovered)"].appears(timeout: 8))
    }

    func testSeveralRecoveredCopiesSummariseAtLargeText() {
        let app = launch(count: 3, extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
        let text = message(app)
        XCTAssertTrue(text.appears(timeout: 10))
        XCTAssertEqual(text.label, "Your changes to 3 notebooks deleted on other devices were kept in copies.")
        let window = app.windows.firstMatch.frame
        let banner = app.element("recoveryBanner")
        XCTAssertTrue(banner.appears(timeout: 5))
        XCTAssertLessThanOrEqual(banner.frame.maxX, window.maxX + 1, "banner \(banner.frame) window \(window)")
        XCTAssertTrue(app.buttons["recoveryDismissButton"].isHittable)
        shot("Several recovered copies, large text", app)
        app.buttons["recoveryShowMenu"].tap()
        let copy = "Lab Notes (Recovered)"
        var item = app.buttons["recoveryShow_\(copy)"].firstMatch
        if !item.appears(timeout: 3) {
            // Menu items don't always carry their identifier; match the label, never the library tile.
            item = app.button(where: "label == %@ AND NOT (identifier BEGINSWITH 'notebookTile_') AND NOT (identifier BEGINSWITH 'documentTab_') AND NOT (identifier BEGINSWITH 'sidebar_')", copy)
        }
        item.waitAndTap()
        XCTAssertTrue(app.buttons["libraryHomeButton"].appears(timeout: 8))
        shot("Recovered copy opened from Show", app)
        // Opening a copy answers its notice: back in the library, two remain and Show no longer lists it.
        tapHome(app)
        XCTAssertTrue(wait("label == %@", message(app), "Your changes to 2 notebooks deleted on other devices were kept in copies."),
                      message(app).label)
        app.buttons["recoveryShowMenu"].tap()
        XCTAssertTrue(app.button(where: "identifier BEGINSWITH 'recoveryShow_' OR (label ENDSWITH '(Recovered)' AND NOT (identifier BEGINSWITH 'notebookTile_') AND NOT (identifier BEGINSWITH 'documentTab_') AND NOT (identifier BEGINSWITH 'sidebar_'))").appears(timeout: 5))
        XCTAssertFalse(app.buttons["recoveryShow_\(copy)"].exists)
        XCTAssertFalse(app.button(where: "label == %@ AND NOT (identifier BEGINSWITH 'notebookTile_') AND NOT (identifier BEGINSWITH 'documentTab_') AND NOT (identifier BEGINSWITH 'sidebar_')", copy).exists)
    }
}
