import XCTest

/// The writing tools from the usability audit: a menu for a finger held on the page, one-tap widths, what the
/// lasso picks up and where a new page goes, and text controls while typing. Data: `Seed.demoNoPages`,
/// four elements on page 1: three strokes and a text box.
@MainActor
final class WritingToolsUITests: XCTestCase {
    func testAHeldFingerOpensAMenuAndLeavesNoDot() {
        let app = launchApp(Seed.demoNoPages, canvasTimeout: 10)
        let canvas = app.pageCanvas
        XCTAssertTrue(waitCount(4, canvas))
        canvas.point(0.5, 0.6).press(forDuration: 0.9)
        let text = app.buttons["canvasMenu_text"]
        XCTAssertTrue(text.appears(timeout: 5))
        XCTAssertTrue(waitCount(4, canvas), "no dot: \(canvas.value ?? "")")
        shot("menu of a held finger", app)
        // A tap beside it closes it and draws nothing.
        canvas.point(0.3, 0.8).tap()
        XCTAssertTrue(wait("exists == false", text))
        XCTAssertTrue(waitCount(4, canvas))
        // A stroke that starts slowly stays a stroke.
        canvas.point(0.3, 0.7).press(forDuration: 0.7, thenDragTo: canvas.point(0.6, 0.72))
        XCTAssertTrue(waitCount(5, canvas), "\(canvas.value ?? "")")
        XCTAssertFalse(text.exists)
        app.buttons["undoButton"].tap()
        XCTAssertTrue(waitCount(4, canvas))

        canvas.point(0.3, 0.6).press(forDuration: 0.9)
        text.waitAndTap()
        let box = app.textViews["inlineTextEditor"]
        XCTAssertTrue(box.appears(timeout: 5), "Text Box opens one there")
        XCTAssertEqual(box.frame.minX, canvas.frame.minX + canvas.frame.width * 0.3, accuracy: 12)
        box.typeText("From the menu")
        app.buttons["finishTextButton"].tap()
        XCTAssertTrue(wait("value CONTAINS 'lastText=From the menu'", canvas))
    }

    /// With the Pencil drawing, a held finger opens the same menu; a finger that scrolls doesn't.
    func testAHeldFingerOpensTheMenuWhileThePencilDraws() {
        let app = launchApp(Seed.demoNoPages, canvasTimeout: 10)
        tapMoreSwitch("fingerDrawingButton", app)
        let canvas = app.pageCanvas
        canvas.point(0.5, 0.6).press(forDuration: 0.9)
        let text = app.buttons["canvasMenu_text"]
        XCTAssertTrue(text.appears(timeout: 5))
        canvas.point(0.3, 0.75).tap()
        XCTAssertTrue(wait("exists == false", text))
        canvas.point(0.5, 0.7).press(forDuration: 0.1, thenDragTo: canvas.point(0.5, 0.4))
        XCTAssertFalse(text.appears(timeout: 1))
        XCTAssertTrue(waitCount(4, canvas))
    }

    func testShapesAreAToolOfTheirOwnAndWidthsTakeOneTap() {
        let app = launchApp(Seed.demoNoPages + ["-MarginUITestToolbarLayout", "+pen,+shapesSnap"], canvasTimeout: 10)
        let pen = app.buttons["toolPen"], shapes = app.buttons["shapeToolButton"]
        moreTools(app, for: "shapeToolButton")
        shapes.tap()
        XCTAssertTrue(wait("isSelected == true", shapes))
        XCTAssertFalse(pen.isSelected, "one tool is lit")
        shot("shapes chosen", app)
        pen.tap()
        XCTAssertTrue(wait("isSelected == true", pen))
        XCTAssertFalse(shapes.isSelected)
        XCTAssertFalse(app.element("penPopover").appears(timeout: 1), "the first tap goes back to the pen")

        pen.tap()
        XCTAssertTrue(app.element("penPopover").appears(timeout: 5))
        let width = app.buttons["penWidth_1.5"]
        width.waitAndTap()
        XCTAssertTrue(wait("isSelected == true", width))
        XCTAssertEqual(app.sliders["penWidthSlider"].value as? String, "1.5 mm")
        shot("pen widths", app)
    }

    /// "Snap Drawn Shapes" quietly switched "Scribble to erase" off.
    func testAScribbleErasesWhileShapesAreDrawn() {
        let app = launchApp(Seed.demoNoPages + ["-MarginScribbleTest", "YES", "-MarginUITestToolbarLayout", "+pen,+shapes,+shapesSnap"], canvasTimeout: 10)
        let canvas = app.pageCanvas
        app.buttons["toolShapes"].tap()
        canvas.drag(from: (0.3, 0.6), to: (0.5, 0.6))
        XCTAssertTrue(waitCount(5, canvas))
        let pen = app.buttons["toolPen"]
        pen.tap()
        pen.tap()
        let popup = app.element("penPopover")
        XCTAssertTrue(popup.appears(timeout: 5))
        waitStill(popup)
        tapSwitch("penScribbleErases", app)
        closePopover(app)
        XCTAssertTrue(wait("exists == false", popup))
        app.buttons["shapeToolButton"].tap()
        canvas.drag(from: (0.27, 0.6), to: (0.53, 0.6))
        XCTAssertTrue(waitCount(4, canvas), "\(canvas.value ?? "")")
    }

    func testTheLassoTakesOnlyWhatIsSwitchedOn() {
        let app = launchApp(Seed.demoNoPages, canvasTimeout: 10)
        let lasso = app.buttons["toolLasso"], canvas = app.pageCanvas
        lasso.tap()
        lasso.tap()
        app.buttons["lassoRectangle"].waitAndTap()
        tapSwitch("lassoKind_handwriting", app)
        shot("lasso options", app)
        closePopover(app)
        canvas.drag(from: (0.05, 0.05), to: (0.95, 0.5))
        let box = app.otherElements["selectionBox"].firstMatch
        XCTAssertTrue(box.appears(timeout: 5))
        XCTAssertEqual(box.label, "Selection, 1 item", "the text box, not the writing around it")
        shot("lasso without handwriting", app)
    }

    func testTextControlsTakeThePensPlaceWhileTyping() {
        useLandscape()
        let app = launchApp(Seed.demoNoPages, canvasTimeout: 10)
        let canvas = app.pageCanvas
        app.buttons["toolText"].tap()
        XCTAssertFalse(app.buttons["toolbarPenPreset_0"].exists)
        let bold = app.buttons["textBoldButton"], bullets = app.buttons["textBulletsButton"]
        // Without a box they set how the next one starts.
        bold.waitAndTap()
        XCTAssertTrue(wait("isSelected == true", bold))
        XCTAssertFalse(bullets.isEnabled)
        canvas.point(0.2, 0.3).tap()
        let box = app.textViews["inlineTextEditor"]
        XCTAssertTrue(box.appears(timeout: 5))
        XCTAssertTrue(bold.isSelected, "the new box starts bold")
        XCTAssertTrue(wait("isEnabled == true", bullets))
        bullets.tap()
        box.typeText("Milk\nBread")
        XCTAssertTrue(wait("value CONTAINS '• Bread'", box), "\(box.value ?? "")")
        XCTAssertTrue(bullets.isSelected)
        shot("typing with text controls", app)
        // The handle widens the box and doesn't close it.
        let handle = app.element("textWidthHandle"), before = box.frame.width
        let start = handle.point(0.3, 0.5)
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 120, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertTrue(waitFor { box.exists && box.frame.width > before + 80 }, "\(box.frame.width) from \(before)")
        XCTAssertFalse(handle.frame.intersects(app.buttons["finishTextButton"].frame.insetBy(dx: 2, dy: 2)), "the tick has its own place")
        shot("wider text box", app)
        app.buttons["finishTextButton"].tap()
        XCTAssertTrue(wait("value CONTAINS '• Bread'", canvas))
    }

    func testANewPageCanLieOnItsSideAtTheEnd() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(Seed.tabs)
        tapMoreItem("newPageTemplateButton", app)
        app.buttons["newPageOrientation_landscape"].waitAndTap()
        app.buttons["newPagePlace_end"].tap()
        shot("new page options", app)
        app.buttons["applyTemplateButton"].tap()
        XCTAssertTrue(wait("label == 'Page 4 of 4'", app.staticTexts["currentPageLabel"]))
        XCTAssertTrue(app.pageCanvas(showing: "size=841.89x595.28").appears(timeout: 8))
    }
}
