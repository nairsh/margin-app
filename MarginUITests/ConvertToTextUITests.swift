import XCTest

/// Convert to Text on a lasso selection (ADR-027). `-MarginConvertFixture` seeds two handwritten words on page 1
/// and stands in for Vision ("garden party"), so these run the same on any simulator.
@MainActor
final class ConvertToTextUITests: XCTestCase {
    func testConvertEditUndoLight() { convert(dark: false) }
    func testConvertEditUndoDark() { convert(dark: true) }

    func testCancelWhileReadingWritesNothing() {
        let app = launch(dark: false)
        let canvas = app.pageCanvas
        let original = canvas.value as? String
        open(app)
        // The fixture holds the reading briefly: cancel it mid-way.
        let cancel = app.buttons["convertCancelButton"]
        XCTAssertTrue(cancel.appears(timeout: 5))
        waitStill(cancel)   // a tap while the sheet slides in lands beside the button
        cancel.tap()
        XCTAssertTrue(waitFor { !app.buttons["convertCancelButton"].exists && !app.buttons["convertTextButton"].exists })
        XCTAssertEqual(canvas.value as? String, original)
    }

    private func convert(dark: Bool) {
        let app = launch(dark: dark)
        let canvas = app.pageCanvas
        let original = canvas.value as? String ?? ""
        XCTAssertTrue(original.hasPrefix("2 elements"), original)
        open(app)

        let field = app.textFields["convertTextField"].firstMatch
        XCTAssertTrue(field.appears(timeout: 10))
        XCTAssertTrue(waitFor { field.value as? String == "garden party" })
        assertControls(app, ["convertTextButton", "convertCancelButton"])
        let keep = app.switches["convertKeepHandwriting"].firstMatch
        XCTAssertTrue(keep.exists)
        XCTAssertEqual(keep.value as? String, "0", "replacing the ink is the default")
        XCTAssertGreaterThanOrEqual(keep.frame.height, 44)
        shot("Recognised \(dark ? "dark" : "light")")

        // Fix a "mistake": the caret goes to the end of the line, then the whole text is retyped.
        field.point(0.97, 0.5).tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 30) + "garden picnic")
        XCTAssertTrue(waitFor { field.value as? String == "garden picnic" })
        shot("Edited \(dark ? "dark" : "light")")
        app.buttons["convertTextButton"].tap()

        // The two strokes became one text box with the edited text.
        XCTAssertTrue(waitFor {
            let value = canvas.value as? String ?? ""
            return value.hasPrefix("1 elements") && value.contains("texts=1; lastText=garden picnic")
        }, "canvas: \(canvas.value ?? "")")
        XCTAssertFalse(app.buttons["convertTextButton"].exists)
        shot("Converted \(dark ? "dark" : "light")")

        // One undo brings the handwriting back exactly and removes the box.
        let undo = app.buttons["undoButton"]
        XCTAssertTrue(waitFor { undo.isEnabled })
        undo.tap()
        XCTAssertTrue(waitFor { canvas.value as? String == original }, "canvas: \(canvas.value ?? "")")
    }

    private func launch(dark: Bool) -> XCUIApplication {
        launchApp(Seed.demoNoPages + ["-MarginConvertFixture", "YES"], dark: dark)
    }

    /// Rectangle-lassoes the seeded words, then the selection menu's Convert to text (N3: the EditMenu
    /// shows above the selection once the lasso lands).
    private func open(_ app: XCUIApplication) {
        lasso(from: (0.50, 0.33), to: (0.94, 0.41), app)
        app.buttons["lassoAction_convert"].waitAndTap()
    }
}
