import XCTest

/// Delete belongs to the text field that is being typed in, never to a lasso selection behind it (THE-64).
/// `-MarginSelectionKeysTest` adds a probe that says whether the Delete shortcut would reach the selection: the
/// simulator doesn't deliver every hardware key, and a key that never arrives would prove nothing.
@MainActor
final class SelectionKeysUITests: XCTestCase {
    func testDeleteInTheFindBarKeepsTheSelection() {
        let app = launchApp(Seed.demoNoPages + ["-MarginSelectionKeysTest", "YES"])
        let canvas = app.pageCanvas
        XCTAssertTrue(waitCount(4, canvas), "\(canvas.value ?? "")")
        lassoDemoStrokes(app)
        let probe = app.element("selectionShortcutOwner")
        XCTAssertTrue(wait("value == 'Delete on'", probe), "Delete deletes a selection")

        // An open menu has the keys too (THE-146). Check by hand that Esc closes it: the simulator doesn't deliver the key.
        app.buttons["documentTitleMenu"].tap()
        XCTAssertTrue(wait("value == 'Delete off'", probe), "Delete still reaches the ink behind an open menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
        XCTAssertTrue(app.element("menuPanel").waitForNonExistence(timeout: 5))
        XCTAssertTrue(wait("value == 'Delete on'", probe), "the selection is still there")

        tapTitleMenuItem("notebookSearchButton", app)
        let field = app.textFields["findField"]
        field.waitAndTap()
        XCTAssertTrue(wait("value == 'Delete off'", probe), "Delete still reaches the ink while the find field has focus")
        field.typeText("zyzzyva")
        app.typeKey(.delete, modifierFlags: [])
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertTrue(waitFor { (field.value as? String ?? "").count < 7 }, "Backspace edits the query: \(field.value ?? "")")
        XCTAssertTrue(app.otherElements["selectionBox"].firstMatch.exists, "the selection is gone")
        XCTAssertTrue(waitCount(4, canvas), "Backspace in find deleted ink: \(canvas.value ?? "")")
        shot("Backspace in find keeps the selection", app)

        app.buttons["findDone"].tap()
        XCTAssertTrue(wait("value == 'Delete on'", probe), "Delete works again once no field has focus")
        // Cut follows the same rule. The simulator never delivers a plain Delete to a shortcut: check that key by hand.
        // The simulator can lose the first ⌘ key after text was typed: it never reaches the app (3 of 40 in trials, found by
        // logging the app's key events). Copy goes first and changes nothing, so Cut itself has to work at once.
        app.typeKey("c", modifierFlags: .command)
        app.typeKey("x", modifierFlags: .command)
        XCTAssertTrue(wait("value BEGINSWITH '1 elements'", canvas), "Cut reaches the selection again: \(canvas.value ?? "")")
    }

    /// ⌘N while Export is open must not put a second sheet behind it, which popped up when Export closed.
    func testCommandNWaitsForAnOpenSheet() {
        let app = launchApp(Seed.demoNoPages)
        openExportSheet(app)
        let export = app.element("exportSheet")
        waitStill(export)
        app.typeKey("n", modifierFlags: .command)
        app.buttons["exportDismiss"].tap()
        XCTAssertTrue(wait("exists == false", export))
        XCTAssertTrue(app.pageCanvas.exists)
        let title = app.textFields["notebookTitleField"]
        XCTAssertFalse(title.waitForExistence(timeout: 3), "a second sheet waited behind Export")
        // The same key with nothing open: it arrives, and it still works.
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(title.waitForExistence(timeout: 10), "⌘N works with no sheet open")
    }
}
