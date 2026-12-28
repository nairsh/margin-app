import XCTest

@MainActor
final class CapturePages: CaptureCase {
    private func start(_ arguments: [String], canvas: TimeInterval? = 30) -> XCUIApplication {
        mark("launch")
        let app = launchApp(arguments + ["-MarginUITestAnimations", "YES"], canvasTimeout: canvas)
        continueAfterFailure = true
        pause(1.5)
        return app
    }

    func testPullToAdd() {
        let app = start(Seed.demoNoPages + ["-MarginForcePencilOnly", "YES"])
        for _ in 0..<2 { app.swipeUp(velocity: .fast) }
        pause(1); mark("pull")
        app.point(0.5, 0.8).press(forDuration: 0.05, thenDragTo: app.point(0.5, 0.25), withVelocity: .slow, thenHoldForDuration: 1.2)
        mark("lifted"); pause(2); step("page added")
    }

    func testDragAPageAndAllPages() {
        let app = start(Seed.tabs)
        let first = app.buttons["pageThumbnail1"], third = app.buttons["pageThumbnail3"]
        XCTAssertTrue(first.appears(timeout: 8))
        mark("drag page 1")
        first.point(0.5, 0.5).press(forDuration: 1, thenDragTo: third.point(0.5, 0.2), withVelocity: .slow, thenHoldForDuration: 1.5)
        mark("dropped"); pause(1.5); step("after the drop")
        app.staticTexts["currentPageLabel"].firstMatch.tap(); pause(1); step("strip")
        mark("open all pages"); app.buttons["showAllPagesButton"].tap(); pause(1.5); step("all pages")
        let thumb = app.buttons["pageThumb_1"]
        mark("drag in all pages")
        thumb.point(0.5, 0.5).press(forDuration: 0.8, thenDragTo: app.buttons["pageThumb_3"].point(0.8, 0.5), withVelocity: .slow, thenHoldForDuration: 1)
        pause(1); step("after the drop in all pages")
    }

    func testLongPDF() {
        let app = start(Seed.demoNoPages + ["-MarginTestPDFPages", "500", "-MarginForcePencilOnly", "YES", "-MarginSlowMotion", "YES"], canvas: nil)
        importTestPDF(app)
        XCTAssertTrue(app.staticTexts["currentPageLabel"].firstMatch.appears(timeout: 30))
        app.swipeUp(); pause(1); step("handle")
        let handle = app.element("fastScrollHandle")
        mark("drag handle")
        handle.point(0.5, 0.5).press(forDuration: 0.1, thenDragTo: app.point(0.98, 0.5), withVelocity: .slow, thenHoldForDuration: 1.5)
        mark("let go"); pause(1); step("in the middle")
        app.staticTexts["currentPageLabel"].firstMatch.tap(); pause(1); step("go to page")
        app.buttons["goToPageToggleBookmark"].tap(); pause(0.7); step("bookmarked")
        app.point(0.4, 0.3).tap(); pause(1)
        app.staticTexts["currentPageLabel"].firstMatch.press(forDuration: 1.2); pause(1); step("pill menu")
    }

    func testPinchOverAPhoto() {
        let app = start(Seed.demoNoPages + ["-MarginCapturePage", "photo"])
        let page = app.pageCanvas.frame, middle = CGPoint(x: page.midX, y: page.midY)
        func pinch(_ name: String, _ from: CGFloat, _ to: CGFloat, _ seconds: TimeInterval) {
            mark(name); Fingers.pinch(at: middle, from: from, to: to, seconds: seconds); mark(name + " lifted"); pause(1)
        }
        step("fit"); pinch("in to 8x", 90, 800, 2.5); step("8x"); pinch("out to fit", 800, 90, 2.5); step("fit again")
        pinch("in from fit", 200, 600, 1); step("3x")
        mark("fit button"); app.buttons["fitWidthButton"].firstMatch.tap(); pause(1); step("after fit")
        pinch("out to 50 percent", 400, 180, 0.8); step("50 percent")
    }
}
