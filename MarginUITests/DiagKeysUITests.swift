import XCTest

@MainActor
final class DiagKeysUITests: XCTestCase {
    private func note(_ s: String) { print("[diag] \(s)") }

    private func paletteLoop(_ name: String) {
        let app = launchApp(Seed.demoNoPages + ["-MarginAIFixture", "YES"])
        let palette = app.textFields["quickOpenField"]
        var missed = 0, second = 0
        for i in 0..<14 {
            app.typeKey("k", modifierFlags: .command)
            if !palette.appears(timeout: 5) {
                missed += 1
                app.typeKey("k", modifierFlags: .command)
                let again = palette.appears(timeout: 5)
                if !again { second += 1 }
                note("\(name) \(i) missed, pressed again: \(again)"); note("LOG \(app.element("diagKeys").label)")
                if !again { app.pageCanvas.tap(); continue }
            }
            palette.typeText("Welcome")
            palette.typeText("\n")
            _ = wait("exists == false", palette)
            if i == 1 { note("GOOD \(app.element("diagKeys").label)") }
        }
        note("\(name) done: missed \(missed) of 14, second press missed \(second)")
    }
    func testPaletteA() { paletteLoop("paletteA") }
    func testPaletteB() { paletteLoop("paletteB") }

    private func cutLoop(_ name: String) {
        let app = launchApp(Seed.demoNoPages + ["-MarginSelectionKeysTest", "YES"])
        let canvas = app.pageCanvas, probe = app.element("selectionShortcutOwner")
        var missed = 0, second = 0
        for i in 0..<8 {
            lassoDemoStrokes(app)
            _ = wait("value == 'Delete on'", probe)
            tapTitleMenuItem("notebookSearchButton", app)
            let field = app.textFields["findField"]
            field.waitAndTap()
            field.typeText("zy")
            app.buttons["findDone"].tap()
            note("\(name) \(i) keys back: \(wait("value == 'Delete on'", probe))")
            app.typeKey("c", modifierFlags: .command)
            app.typeKey("x", modifierFlags: .command)
            if !wait("value BEGINSWITH '1 elements'", canvas) {
                missed += 1
                app.typeKey("x", modifierFlags: .command)
                let again = wait("value BEGINSWITH '1 elements'", canvas)
                if !again { second += 1 }
                note("\(name) \(i) missed, pressed again: \(again)"); note("LOG \(app.element("diagKeys").label)")
            }
            app.buttons["undoButton"].tap()
            note("\(name) \(i) undone: \(waitCount(4, canvas))")
        }
        note("\(name) done: missed \(missed) of 8, second press missed \(second)")
    }
    func testCutA() { cutLoop("cutA") }
    func testCutB() { cutLoop("cutB") }
    func testPaletteC() { paletteLoop("paletteC") }
    func testPaletteD() { paletteLoop("paletteD") }
    func testCutC() { cutLoop("cutC") }
}
