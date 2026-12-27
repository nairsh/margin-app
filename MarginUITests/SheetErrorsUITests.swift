import XCTest

/// An error raised while a sheet is open shows over the sheet at once, and only once (THE-63).
/// `-MarginSheetErrorTest` makes something fail 1 s after a sheet opens: in the open notebook, as an autosave does,
/// or in the library, as creating a notebook does.
@MainActor
final class SheetErrorsUITests: XCTestCase {
    func testErrorsShowOverTheOpenSheetExactlyOnce() {
        let app = launchApp(Seed.demoNoPages + ["-MarginSheetErrorTest", "YES"])
        tapMoreItem("exportMenuButton", app)
        check("Test error in the notebook.", sheet: "exportSheet", close: app.buttons["exportDismiss"], app)

        tapHome(app)
        app.buttons["newButton"].tap(); app.buttons[newNotebookFormItem].tap()
        check("Test error in the library.", sheet: "newDocumentSheet", close: app.buttons["newDocumentCancel"], app)
    }

    private func check(_ message: String, sheet id: String, close: XCUIElement, _ app: XCUIApplication,
                       file: StaticString = #filePath, line: UInt = #line) {
        let sheet = app.element(id)
        XCTAssertTrue(sheet.appears(timeout: 5), "no \(id)", file: file, line: line)
        let alert = app.alerts["Something went wrong"]
        XCTAssertTrue(alert.appears(timeout: 8), "the error waits behind \(id)", file: file, line: line)
        XCTAssertTrue(alert.staticTexts[message].exists, alert.debugDescription, file: file, line: line)
        XCTAssertTrue(sheet.exists, "the error closed \(id)", file: file, line: line)
        shot("Error over \(id)", app)
        alert.buttons["OK"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5), file: file, line: line)
        XCTAssertTrue(sheet.exists, "OK closed \(id)", file: file, line: line)
        close.tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5), file: file, line: line)
        XCTAssertFalse(alert.waitForExistence(timeout: 3), "the same error came back after \(id) closed", file: file, line: line)
    }
}
