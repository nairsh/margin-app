import XCTest

/// THE-133: the pill over a tapped line. A finger's tap opens it when the Pencil draws; with the lasso any tap does.
@MainActor
final class LineToolbarUITests: XCTestCase {
    private func drawLine(_ app: XCUIApplication, from start: (CGFloat, CGFloat) = (0.2, 0.62), to end: (CGFloat, CGFloat) = (0.7, 0.62)) {
        let canvas = app.pageCanvas
        if !app.buttons["shapeToolButton"].isHittable { moreTools(app) }
        app.buttons["shapeToolButton"].tap()
        canvas.drag(from: start, to: end)
        XCTAssertTrue(waitCount(5, canvas))
    }

    func testTapOnALineChangesDuplicatesAndDeletesIt() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(Seed.demoNoPages + ["-MarginUITestToolbarLayout", "+pen,+shapesSnap"])
        let canvas = app.pageCanvas
        drawLine(app)
        app.buttons["toolLasso"].tap()
        canvas.point(0.4, 0.62).tap()
        let style = app.buttons["lineToolbar_style"]
        XCTAssertTrue(style.appears(timeout: 5), "a tap with the lasso opens the pill")
        XCTAssertFalse(app.otherElements["lassoMenu"].exists)
        assertControls(app, ["lineToolbar_color", "lineToolbar_thickness", "lineToolbar_style", "lineToolbar_duplicate", "lineToolbar_delete"])
        shot("line toolbar", app)

        style.tap()
        tapMenuItem("Dashed", app)
        XCTAssertTrue(wait("value CONTAINS 'line=dashed'", canvas))
        app.buttons["lineToolbar_thickness"].tap()
        tapMenuItem("2.1 mm", app)   // 6 pt
        XCTAssertTrue(wait("value CONTAINS 'width=6.0'", canvas))
        XCTAssertTrue(style.exists, "the pill stays open between changes")
        shot("line dashed and thick", app)
        style.tap()
        tapMenuItem("Dotted", app)
        XCTAssertTrue(wait("value CONTAINS 'line=dotted'", canvas))
        shot("line dotted", app)
        app.buttons["undoButton"].tap()
        XCTAssertTrue(wait("value CONTAINS 'line=dashed'", canvas), "one undo step for each change")
        // Undo may close the pill: open it again on the line.
        if !style.exists { canvas.point(0.4, 0.62).tap() }
        app.buttons["lineToolbar_duplicate"].waitAndTap()
        XCTAssertTrue(waitCount(6, canvas))
        app.buttons["undoButton"].tap()
        XCTAssertTrue(waitCount(5, canvas))
        if !style.exists { canvas.point(0.4, 0.62).tap() }
        app.buttons["lineToolbar_delete"].waitAndTap()
        XCTAssertTrue(waitCount(4, canvas))
        XCTAssertTrue(wait("exists == false", style))
    }

    func testFingerTapWithThePenOpensItAndATapBesideClosesIt() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(Seed.demoNoPages + ["-MarginUITestToolbarLayout", "+pen,+shapesSnap"])
        let canvas = app.pageCanvas
        drawLine(app)
        tapMoreSwitch("fingerDrawingButton", app)
        canvas.point(0.4, 0.62).tap()
        let style = app.buttons["lineToolbar_style"]
        XCTAssertTrue(style.appears(timeout: 5), "a finger's tap opens the pill")
        XCTAssertTrue(waitCount(5, canvas), "and draws nothing")
        canvas.point(0.4, 0.85).tap()
        XCTAssertTrue(wait("exists == false", style))
        // Handwriting is no line.
        canvas.point(0.3, 0.26).tap()
        XCTAssertFalse(style.appears(timeout: 1.5))
        XCTAssertTrue(waitCount(5, canvas))
    }

    /// THE-150: the outline and its touch area follow the line, not the box around it.
    func testLassoMovesASlantedLineAndATapBesideItCloses() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(Seed.demoNoPages + ["-MarginUITestToolbarLayout", "+pen,+shapesSnap"])
        let canvas = app.pageCanvas
        drawLine(app, from: (0.2, 0.45), to: (0.7, 0.65))
        app.buttons["toolLasso"].tap()
        let middle = canvas.point(0.45, 0.55), style = app.buttons["lineToolbar_style"]
        middle.tap()
        XCTAssertTrue(style.appears(timeout: 5))
        XCTAssertTrue(app.otherElements["selectionBox"].firstMatch.exists, "VoiceOver finds the selection")
        shot("slanted line outline", app)
        // Beside the line by less than a finger's width.
        assertDragMovesTheLine(from: middle.withOffset(CGVector(dx: 0, dy: 16)), by: CGVector(dx: -70, dy: 90), app)
        shot("slanted line moved and undone", app)

        if !style.exists { middle.tap() }
        XCTAssertTrue(style.appears(timeout: 5))
        canvas.point(0.3, 0.62).tap()
        XCTAssertTrue(wait("exists == false", style), "in the line's box, but far from the line")
        XCTAssertTrue(waitCount(5, canvas))
    }

    func testAFingerMovesATappedLineWhileThePencilWrites() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(Seed.demoNoPages + ["-MarginUITestToolbarLayout", "+pen,+shapesSnap"])
        let canvas = app.pageCanvas
        drawLine(app)
        tapMoreSwitch("fingerDrawingButton", app)
        for tool in ["toolPen", "toolLasso"] {
            // A tap on the selected tool opens its pop-up.
            if !app.buttons[tool].isSelected { app.buttons[tool].tap() }
            canvas.point(0.4, 0.62).tap()
            XCTAssertTrue(app.buttons["lineToolbar_style"].appears(timeout: 5), tool)
            assertDragMovesTheLine(from: canvas.point(0.3, 0.62), by: CGVector(dx: 90, dy: -120), app)
        }
        // Beside the line a finger scrolls, and moves nothing.
        app.buttons["toolPen"].tap()
        canvas.point(0.4, 0.62).tap()
        XCTAssertTrue(app.buttons["lineToolbar_style"].appears(timeout: 5))
        let before = lineBounds(canvas), frame = canvas.frame
        canvas.drag(from: (0.4, 0.8), to: (0.4, 0.4))
        XCTAssertTrue(waitFor { canvas.frame != frame }, "the page scrolls")
        XCTAssertEqual(lineBounds(canvas), before)
    }

    private func lineBounds(_ canvas: XCUIElement) -> [Double] { numbers(after: "lastStroke=", in: canvas.value as? String ?? "") }

    /// The page stays where it is, the line follows the finger, and one Undo puts it back.
    private func assertDragMovesTheLine(from start: XCUICoordinate, by offset: CGVector, _ app: XCUIApplication) {
        let canvas = app.pageCanvas, value = canvas.value as? String ?? "", frame = canvas.frame
        let before = lineBounds(canvas), perPoint = (numbers(after: "size=", in: value, separator: "x").first ?? 0) / frame.width
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(offset))
        XCTAssertTrue(waitFor { self.lineBounds(canvas) != before }, "the line didn't move")
        let after = lineBounds(canvas)
        XCTAssertEqual(canvas.frame, frame, "the page scrolled")
        guard before.count == 4, after.count == 4 else { return XCTFail(value) }
        XCTAssertEqual(after[0] - before[0], offset.dx * perPoint, accuracy: 4 * perPoint, "it stays under the finger")
        XCTAssertEqual(after[1] - before[1], offset.dy * perPoint, accuracy: 4 * perPoint, "it stays under the finger")
        XCTAssertEqual(after[2], before[2], accuracy: 0.2)
        shot("line moved", app)
        app.buttons["undoButton"].tap()
        XCTAssertTrue(waitFor { self.lineBounds(canvas) == before }, "one Undo puts it back")
    }

    private func tapMoreSwitch(_ id: String, _ app: XCUIApplication) {
        app.buttons["editorMoreButton"].firstMatch.tap()
        let toggle = app.switches[id].firstMatch
        revealDocumentItem(toggle, app)
        flip(toggle)
        XCTAssertTrue(wait("value == '0'", toggle))
        dismissDocumentMenu(app)
    }
}
