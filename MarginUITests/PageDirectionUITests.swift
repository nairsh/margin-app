import XCTest

/// THE-134: pages from left to right, one setting for every document.
@MainActor
final class PageDirectionUITests: XCTestCase {
    private func label(_ app: XCUIApplication) -> XCUIElement { app.staticTexts["currentPageLabel"].firstMatch }

    func testLeftToRightTurnsPagesSidewaysAndIsRemembered() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(Seed.tabs + ["-MarginShowPages", "NO", "-MarginForcePencilOnly", "YES"])
        for _ in 0..<2 { tapMoreItem("addPageButton", app) }
        XCTAssertTrue(wait("label ENDSWITH ' of 5'", label(app)), label(app).label)
        openMoreMenu(at: "pageDirection_horizontal", app)
        let sideways = app.buttons["pageDirection_horizontal"]
        revealDocumentItem(sideways, app)
        shot("page direction in the menu", app)
        sideways.tap()
        XCTAssertTrue(app.element("documentMoreMenu").waitForNonExistence(timeout: 5))
        let start = label(app).label
        XCTAssertTrue(start.hasPrefix("Page 3"), "the page being read stays: \(start)")
        let window = app.windows.firstMatch
        waitStill(app.pageCanvas)
        shot("left to right", app)

        // A swipe turns one page, and it rests in the middle.
        window.point(0.8, 0.5).press(forDuration: 0.02, thenDragTo: window.point(0.2, 0.5), withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(wait("label BEGINSWITH 'Page 4'", label(app)), label(app).label)
        XCTAssertTrue(waitFor { self.isCentred(app) }, "a whole page in the view")
        window.point(0.2, 0.5).press(forDuration: 0.02, thenDragTo: window.point(0.8, 0.5), withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(wait("label BEGINSWITH 'Page 3'", label(app)), label(app).label)

        // Turning the iPad keeps the page in the middle.
        useLandscape()
        XCTAssertTrue(waitFor { window.frame.width > window.frame.height })
        XCTAssertTrue(waitFor { self.isCentred(app) && self.label(app).label.hasPrefix("Page 3") }, label(app).label)
        shot("left to right, landscape")

        relaunch(app)
        XCTAssertTrue(app.pageCanvas.appears(timeout: 15))
        openMoreMenu(at: "pageDirection_horizontal", app)
        revealDocumentItem(sideways, app)
        XCTAssertTrue(sideways.isSelected, "remembered")
        app.buttons["pageDirection_vertical"].tap()
        XCTAssertTrue(app.element("documentMoreMenu").waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.pageCanvas.appears(timeout: 5))
    }

    func testPullAtTheEndAddsAPageLeftToRight() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(Seed.demoNoPages + ["-MarginForcePencilOnly", "YES", "-MarginPageDirection", "horizontal"])
        XCTAssertTrue(wait("label ENDSWITH ' of 1'", label(app)), label(app).label)
        let window = app.windows.firstMatch
        window.point(0.85, 0.5).press(forDuration: 0.05, thenDragTo: window.point(0.1, 0.5), withVelocity: .default, thenHoldForDuration: 1.5)
        XCTAssertTrue(wait("label ENDSWITH ' of 2'", label(app)), label(app).label)
        shot("left to right, page added", app)
        // Undo takes the page away again, and page 1 is back in the middle.
        app.buttons["undoButton"].tap()
        XCTAssertTrue(wait("label == 'Page 1 of 1'", label(app)), label(app).label)
        XCTAssertTrue(waitFor { self.isCentred(app) }, "page 1 in view")
    }

    func testUndoAfterPullingInAPageShowsThePageBefore() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(Seed.demoNoPages + ["-MarginForcePencilOnly", "YES"])
        let window = app.windows.firstMatch
        window.point(0.5, 0.85).press(forDuration: 0.05, thenDragTo: window.point(0.5, 0.1), withVelocity: .default, thenHoldForDuration: 1.5)
        XCTAssertTrue(wait("label == 'Page 2 of 2'", label(app)), label(app).label)
        waitStill(app.pageCanvas)
        app.buttons["undoButton"].tap()
        XCTAssertTrue(wait("label == 'Page 1 of 1'", label(app)), label(app).label)
        XCTAssertTrue(waitFor { app.pageCanvas.frame.intersection(window.frame).height > window.frame.height * 0.7 }, "\(app.pageCanvas.frame)")
        shot("page undone", app)
    }

    /// While a finger draws, it can't turn pages: the arrows do, and a message says that two fingers do too.
    func testArrowsTurnPagesWhileAFingerDraws() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(Seed.tabs + ["-MarginShowPages", "NO", "-MarginUITestAnimations", "YES"])
        XCTAssertFalse(app.buttons["nextPageButton"].exists)
        openMoreMenu(at: "pageDirection_horizontal", app)
        let sideways = app.buttons["pageDirection_horizontal"]
        revealDocumentItem(sideways, app)
        sideways.tap()
        XCTAssertTrue(app.element("editorNotice").appears(timeout: 5) || app.staticTexts["Swipe with two fingers to turn pages while Draw with Finger is on."].exists)
        XCTAssertFalse(app.buttons["previousPageButton"].isEnabled)
        shot("left to right with arrows", app)
        app.buttons["nextPageButton"].tap()
        XCTAssertTrue(wait("label == 'Page 2 of 3'", label(app)), label(app).label)
        XCTAssertTrue(waitFor { self.isCentred(app) })
        app.buttons["nextPageButton"].tap()
        XCTAssertTrue(wait("label == 'Page 3 of 3'", label(app)), label(app).label)
        XCTAssertFalse(app.buttons["nextPageButton"].isEnabled)
        XCTAssertFalse(app.pageCanvas(where: "value BEGINSWITH '1 elements'").exists, "nothing was drawn")
        XCTAssertTrue(app.pageCanvas(where: "value BEGINSWITH '0 elements'").exists)
    }

    /// Whether some page stands in the middle of the editor.
    private func isCentred(_ app: XCUIApplication) -> Bool {
        let middle = app.windows.firstMatch.frame.midX
        return app.otherElements.matching(identifier: "pageCanvas").allElementsBoundByIndex.contains { abs($0.frame.midX - middle) < 3 }
    }
}
