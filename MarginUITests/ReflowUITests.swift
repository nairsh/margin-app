import XCTest

/// Reflow handwriting in a lasso selection: a blue preview at the chosen width that leaves saved ink alone, Apply as one
/// undo step, Cancel, and a message when no handwriting is recognised. Data: `Seed.transfers` with
/// `-MarginReflowFixture`.
@MainActor
final class ReflowUITests: XCTestCase {
    func testReflowLight() { reflow(dark: false) }
    func testReflowDark() { reflow(dark: true) }
    func testReflowNoWordsLight() { reflow(dark: false, noWords: true) }
    func testReflowNoWordsDark() { reflow(dark: true, noWords: true) }

    private func reflow(dark: Bool, noWords: Bool = false) {
        let app = launchApp(Seed.transfers + ["-MarginReflowFixture", "YES", "-MarginReflowNoWords", noWords ? "YES" : "NO"], dark: dark)
        let canvas = app.pageCanvas
        let original = canvas.value as? String
        openReflow(app)
        if noWords {
            XCTAssertTrue(app.staticTexts["reflowNoWords"].appears(timeout: 8))
            XCTAssertEqual(app.staticTexts["reflowNoWords"].label, "No handwriting recognized here.")
            XCTAssertFalse(app.buttons["reflowApplyButton"].exists)
            shot("Reflow no handwriting \(dark ? "dark" : "light")")
            app.buttons["reflowCloseButton"].tap()
        } else {
            let slider = app.sliders["reflowWidthSlider"]
            XCTAssertTrue(slider.appears(timeout: 8))
            assertControls(app, ["reflowApplyButton", "reflowCancelButton"])
            slider.adjust(toNormalizedSliderPosition: 0)
            shot("Reflow blue preview \(dark ? "dark" : "light")")
            XCTAssertEqual(canvas.value as? String, original, "preview leaves saved ink unchanged")
            app.buttons["reflowApplyButton"].tap()
            XCTAssertTrue(waitFor { canvas.value as? String != original })
            shot("Reflow applied \(dark ? "dark" : "light")")
            app.buttons["undoButton"].tap()
            XCTAssertTrue(waitFor { canvas.value as? String == original }, "one undo restores all words")
            openReflow(app)
            XCTAssertTrue(slider.appears(timeout: 8))
            slider.adjust(toNormalizedSliderPosition: 0)
            app.buttons["reflowCancelButton"].tap()
            XCTAssertTrue(waitFor { !slider.exists })
        }
        XCTAssertEqual(canvas.value as? String, original)
    }
}

@MainActor
extension XCTestCase {
    /// Rectangle-lassoes the fixture's handwriting, then the selection menu's Reflow.
    func openReflow(_ app: XCUIApplication) {
        lasso(from: (0.50, 0.33), to: (0.94, 0.41), app)
        // Regular width shows the N3 EditMenu above the box; compact width keeps the pre-V3.5 overlay
        // (owner decision 5), whose actions live behind the "Selection actions" menu.
        if app.otherElements["lassoMenu"].appears(timeout: 2) {
            app.buttons["lassoAction_more"].tap()
        } else {
            app.buttons["selectionActions"].waitAndTap()
        }
        let reflow = app.buttons["reflowSelectionButton"]
        XCTAssertTrue(reflow.appears(timeout: 5))
        waitStill(reflow)   // the menu grows open; at large text it also scrolls
        reflow.tap()
    }
}
