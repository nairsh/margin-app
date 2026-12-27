import XCTest

/// Share Page as Image: the rendered size (PDF pages at their own resolution, large pages capped at 4096 px) and the
/// system share sheet. Data: `Seed.folders`; `-MarginFoldersPDF` and `-MarginLargePage` add the test pages.
@MainActor
final class SharePageImageUITests: XCTestCase {
    func testShareImageLight() { share(dark: false) }
    func testShareImageDark() { share(dark: true) }

    func testPDFPageImageAndLargePageCap() {
        for (extra, expected) in [
            (["-MarginFoldersPDF", "YES", "-MarginTestPDFPages", "1"], "1224x1584"),
            (["-MarginLargePage", "YES"], "4096x2731")
        ] {
            let app = launchApp(Seed.folders + extra + ["-MarginShowPages", "YES"])
            XCTAssertTrue(app.buttons["pageThumbnail2"].appears(timeout: 5))
            app.buttons["pageThumbnail2"].press(forDuration: 1)
            app.buttons["Share Page as Image"].waitAndTap()
            let size = app.staticTexts["pageImagePixelSize"]
            XCTAssertTrue(size.appears(timeout: 15))
            XCTAssertEqual(size.value as? String, expected)
            app.buttons["pageImageDoneButton"].tap()
            XCTAssertTrue(waitFor { !size.exists })
            app.terminate()
        }
    }

    private func share(dark: Bool) {
        let app = launchApp(Seed.folders, dark: dark)
        tapMoreItem("sharePageAsImageButton", app)
        let size = app.staticTexts["pageImagePixelSize"]
        XCTAssertTrue(size.appears(timeout: 15))
        XCTAssertEqual(size.value as? String, "1191x1684")
        app.buttons["sharePageImageButton"].tap()
        let activity = app.otherElements["ActivityListView"].firstMatch
        XCTAssertTrue(activity.appears(timeout: 10), app.debugDescription)
        shot("Share sheet \(dark ? "dark" : "light")")
        let close = app.buttons["Close"].firstMatch
        if close.exists { close.tap() }
        else { app.buttons["pageImageDoneButton"].tap() }
        XCTAssertTrue(waitFor { !activity.exists })
        if app.buttons["pageImageDoneButton"].exists { app.buttons["pageImageDoneButton"].tap() }
        XCTAssertTrue(waitFor { !size.exists })
    }
}
