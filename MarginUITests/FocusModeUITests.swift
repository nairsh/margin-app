import XCTest

/// Phase 6a: focus mode with the docking floating toolbar (Figma V3.5/FloatingToolbar `118:1459`,
/// N1/N1b/N1c). Entering hides the toolbar, tabs and sidebar; the glass pill docks leading,
/// trailing or top, minimises, and the dock is remembered on this device.
@MainActor
final class FocusModeUITests: XCTestCase {
    private func launch(resume: Bool = false) -> XCUIApplication {
        launchApp(Seed.demoNoPages + (resume ? ["-MarginUITestResume", "YES"] : []))
    }

    private func enterFocusMode(_ app: XCUIApplication) {
        app.buttons["editorMoreButton"].tap()
        app.buttons["focusModeButton"].waitAndTap()
        XCTAssertTrue(toolbar(in: app).appears(timeout: 5))
    }

    /// The grip's dock menu: the same choices as the floating toolbar's VoiceOver actions
    /// (Dock Left / Right / Top / Minimise), which XCUI cannot invoke directly.
    private func dock(_ app: XCUIApplication, _ dock: String) {
        let grip = app.element("floatingToolbarGrip")
        XCTAssertTrue(grip.appears(timeout: 5))
        waitStill(grip)   // the pill glides to its dock: a press that lands beside the moving grip opens no menu
        grip.press(forDuration: 1.2)
        let item = app.buttons["focusDockButton_\(dock)"]
        item.waitAndTap("dock menu item for \(dock)")
        XCTAssertTrue(wait("value == %@", toolbar(in: app), dock), "toolbar docked \(dock)")
        assertOnDockEdge(app, dock)
    }

    /// The pill sits on the edge its dock says: within 24 pt of the leading, trailing or top edge of the page area.
    /// Polls briefly: the pill is replaced with a transition after the dock changes.
    private func assertOnDockEdge(_ app: XCUIApplication, _ dock: String, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(5)
        var frame = app.otherElements["focusModeOverlay"].firstMatch.frame
        func onEdge(_ frame: CGRect) -> Bool {
            let screen = app.windows.firstMatch.frame
            switch dock {
            case "leading": return frame.minX < 24
            case "trailing": return frame.maxX > screen.maxX - 24 && frame.maxX <= screen.maxX + 0.5
            case "horizontal": return frame.minY < 60
            case "minimised": return abs(frame.maxX - screen.maxX) < 24 && abs(frame.midY - screen.midY) < 24
            default: return true
            }
        }
        while !onEdge(frame) && Date() < deadline {
            frame = app.otherElements["focusModeOverlay"].firstMatch.frame
        }
        XCTAssertTrue(onEdge(frame), "\(dock) dock frame=\(frame)", file: file, line: line)
    }

    func testFocusModeDocksMinimisesRemembersAndExits() {
        let app = launch()
        enterFocusMode(app)
        // Chrome is gone; the page and the floating toolbar remain.
        XCTAssertFalse(app.element("editorToolbar").exists)
        XCTAssertFalse(app.buttons["documentTitleMenu"].exists)
        XCTAssertTrue(app.buttons["toolPen"].exists)
        XCTAssertTrue(app.buttons["toolEraser"].exists)
        XCTAssertTrue(app.buttons["exitFocusModeButton"].exists)
        XCTAssertTrue(app.buttons["focusPenPreset"].firstMatch.exists)
        XCTAssertEqual(toolbar(in: app).value as? String, "horizontal")
        assertOnDockEdge(app, "horizontal")
        shot("6a focus horizontal", app)

        dock(app, "leading")
        XCTAssertTrue(app.buttons["focusPenPreset"].firstMatch.exists)
        shot("6a focus leading", app)
        dock(app, "trailing")
        XCTAssertTrue(app.buttons["focusPenPreset"].firstMatch.exists)
        shot("6a focus trailing", app)
        dock(app, "minimised")
        XCTAssertTrue(app.buttons["expandFocusToolbarButton"].appears(timeout: 5))
        XCTAssertTrue(app.buttons["exitFocusModeButton"].exists)
        shot("6a focus minimised", app)
        // Expanding returns to the last real dock.
        app.buttons["expandFocusToolbarButton"].tap()
        XCTAssertTrue(wait("value == %@", toolbar(in: app), "trailing"))
        app.buttons["exitFocusModeButton"].tap()
        XCTAssertTrue(app.element("editorToolbar").appears(timeout: 5))
        XCTAssertFalse(toolbar(in: app).exists)

        // The dock is remembered on this device: dock leading, relaunch, re-enter.
        enterFocusMode(app)
        // Each dock keeps its edge in landscape too.
        useLandscape()
        for edge in ["horizontal", "trailing", "leading", "minimised"] { dock(app, edge) }
        app.buttons["expandFocusToolbarButton"].waitAndTap()
        XCTAssertTrue(wait("value == %@", toolbar(in: app), "leading"))
        app.terminate()
        let relaunched = launch(resume: true)
        enterFocusMode(relaunched)
        XCTAssertEqual(toolbar(in: relaunched).value as? String, "leading")
        relaunched.buttons["exitFocusModeButton"].tap()
        XCTAssertTrue(relaunched.descendants(matching: .any)["editorToolbar"].firstMatch.appears(timeout: 5))
    }

    private func toolbar(in app: XCUIApplication) -> XCUIElement {
        app.otherElements["focusModeOverlay"].firstMatch
    }
}
