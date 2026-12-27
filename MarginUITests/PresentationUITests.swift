import XCTest

/// Presentation mode: the laser pointer fades and never saves ink; page steps and hidden controls. Data: `Seed.tabs`;
/// `-MarginLaserFade 3` fades the laser after 3 s.
@MainActor
final class PresentationUITests: XCTestCase {
    func testPresentationLaserFadesAndDoesNotSaveInk() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(Seed.tabs + ["-MarginLaserFade", "3"])
        let canvas = app.pageCanvas
        let before = canvas.value as? String
        tapMoreItem("presentButton", app)
        XCTAssertTrue(app.buttons["endPresentationButton"].appears(timeout: 5))
        let page = app.element("presentationPage")
        page.point(0.25, 0.45).press(forDuration: 0.05,
            thenDragTo: page.point(0.7, 0.55), withVelocity: .slow, thenHoldForDuration: 0)
        XCTAssertEqual(page.value as? String, "Laser visible")
        shot("presentation laser", app)
        XCTAssertTrue(wait("value == 'Laser faded'", page))
        app.buttons["presentationNextButton"].tap()
        XCTAssertEqual(app.staticTexts["presentationPageLabel"].label, "Page 2 of 3")
        app.buttons["Hide presentation controls"].tap()
        XCTAssertFalse(app.buttons["endPresentationButton"].exists)
        shot("presentation without chrome", app)
        // Escape/arrow shortcuts are not asserted: typeKey delivery in the simulator proved unreliable (even Cmd-F).
        app.buttons["Show presentation controls"].tap()
        app.buttons["endPresentationButton"].waitAndTap()
        XCTAssertTrue(canvas.appears(timeout: 5))
        XCTAssertEqual(canvas.value as? String, before, "the laser never adds ink")
    }
}
