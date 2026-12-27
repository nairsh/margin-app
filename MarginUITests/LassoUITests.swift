import XCTest

/// N3 lasso selection (V3.5 phase 5b): the dashed box and corner handles, the EditMenu above the selection
/// (Copy · Cut · Delete · Convert to text · More), and the toolbar's selection actions (count, Colour,
/// Duplicate, Move to page). Every menu edit is one undo step. The demo notebook's page 1 holds three
/// strokes (rows at y ≈ 220, 285, 350, x 85…401 page points) and one text box (y 85…185); the rectangle
/// lasso below catches the strokes only.
@MainActor
final class LassoUITests: XCTestCase {
    func testLandscapeSelectionActionsFitAtWideWidth() {
        // Restore portrait, not the starting value: a freshly booted simulator reports .unknown, which rotates nothing.
        useLandscape()
        let app = launchApp(Seed.demoNoPages)
        lassoDemoStrokes(app)
        let count = app.staticTexts["lassoSelectionCount"]
        XCTAssertEqual(count.label, "3 selected")
        let move = app.buttons["lassoToolbar_moveToPage"]
        XCTAssertTrue(move.appears(timeout: 5))
        let window = app.windows.firstMatch.frame
        if max(window.width, window.height) >= 1194 {
            XCTAssertTrue(waitFor { move.frame.width > 80 }, "Move to page has room for its title")
        }
        XCTAssertTrue(move.isHittable)
        shot("w3-l3-lasso")
    }

    func testSelectionActionsStayReachableAt1032Points() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(Seed.demoNoPages)
        try XCTSkipUnless(abs(app.windows.firstMatch.frame.width - 1032) < 12, "Requires a 13-inch iPad at its 1032 pt width")
        lassoDemoStrokes(app)
        XCTAssertEqual(app.staticTexts["lassoSelectionCount"].label, "3 selected")
        for id in ["lassoToolbar_colour", "lassoToolbar_duplicate", "lassoToolbar_moveToPage"] {
            let action = app.buttons[id]
            XCTAssertTrue(waitFor { action.isHittable }, id)
        }
        shot("w3-l3-lasso-1032")
    }

    func testEditMenuDuplicateDeleteAndUndo() {
        let app = launchApp(Seed.demoNoPages)
        let canvas = app.pageCanvas
        XCTAssertTrue(waitCount(4, canvas), "\(canvas.value ?? "")")
        lassoDemoStrokes(app)

        // The EditMenu floats above the selection; the toolbar shows the count and the labelled actions.
        XCTAssertTrue(app.otherElements["lassoMenu"].appears(timeout: 5))
        XCTAssertEqual(app.staticTexts["lassoSelectionCount"].label, "3 selected")
        for id in ["lassoAction_copy", "lassoAction_cut", "lassoAction_delete", "lassoAction_convert", "lassoAction_more"] {
            let button = app.buttons[id]
            XCTAssertTrue(button.exists, id)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44, "\(id) hit target")
            XCTAssertFalse(button.label.isEmpty, id)
        }
        for id in ["lassoToolbar_colour", "lassoToolbar_duplicate", "lassoToolbar_moveToPage"] {
            XCTAssertTrue(app.buttons[id].appears(timeout: 3), id)
        }
        XCTAssertTrue(app.element("selectionHandle_bottomRight").exists, "corner handle")
        shot("N3 selection and menu")

        // Duplicate (toolbar): the three strokes double and stay selected.
        app.buttons["lassoToolbar_duplicate"].tap()
        XCTAssertTrue(waitCount(7, canvas), "\(canvas.value ?? "")")
        XCTAssertEqual(app.staticTexts["lassoSelectionCount"].label, "3 selected")
        // Delete (menu): the copies go. One undo brings them back, the next undo undoes the duplicate.
        app.buttons["lassoAction_delete"].tap()
        XCTAssertTrue(waitCount(4, canvas), "\(canvas.value ?? "")")
        app.buttons["undoButton"].tap()
        XCTAssertTrue(waitCount(7, canvas), "\(canvas.value ?? "")")
        app.buttons["undoButton"].tap()
        XCTAssertTrue(waitCount(4, canvas), "\(canvas.value ?? "")")
    }

    func testMoreMenuAndRecolour() {
        let app = launchApp(Seed.demoNoPages)
        let canvas = app.pageCanvas
        lassoDemoStrokes(app)
        // More holds the rest of the commands (the EditMenu spec's "›").
        app.buttons["lassoAction_more"].tap()
        for label in ["Copy", "Cut", "Duplicate", "Color", "Resize", "Move to Page", "Link to…", "Convert to Text"] {
            XCTAssertTrue(app.buttons[label].firstMatch.appears(timeout: 3), "More: \(label)")
        }
        let paste = app.buttons["Paste"]
        XCTAssertTrue(paste.exists && !paste.isEnabled, "Paste waits for the clipboard")
        app.point(0.02, 0.98).tap()   // close the menu

        // Colour from the toolbar recolours the whole selection as one undo step.
        app.buttons["lassoToolbar_colour"].tap()
        app.buttons["Red"].waitAndTap(timeout: 3)
        XCTAssertTrue(waitFor { (canvas.value as? String ?? "").contains("colour=215,40,40") }, "\(canvas.value ?? "")")
        app.buttons["undoButton"].tap()
        XCTAssertTrue(waitFor { !(canvas.value as? String ?? "").contains("colour=215,40,40") }, "\(canvas.value ?? "")")
    }

    func testMoveSelectionToANewPage() {
        let app = launchApp(Seed.demoNoPages)
        let canvas = app.pageCanvas
        lassoDemoStrokes(app)
        app.buttons["lassoToolbar_moveToPage"].tap()
        app.buttons["moveToPage_new"].waitAndTap(timeout: 3)
        // The ink leaves page 1 (the text box stays); the toast offers Undo.
        XCTAssertTrue(waitCount(1, canvas), "\(canvas.value ?? "")")
        let toast = app.otherElements["editorNotice"]
        XCTAssertTrue(toast.appears(timeout: 5))
        XCTAssertTrue(app.staticTexts["Moved to page 2."].exists)
        waitStill(toast)
        app.buttons["noticeUndoButton"].tap()
        XCTAssertTrue(waitCount(4, canvas),
                      "message still there: \(toast.exists); \(canvas.value ?? "")")   // still there: the tap missed it
    }

    func testCornerHandleResizesAroundTheOppositeCorner() {
        let app = launchApp(Seed.demoNoPages)
        let canvas = app.pageCanvas
        lassoDemoStrokes(app)
        let selection = app.otherElements["selectionBox"].firstMatch
        XCTAssertTrue(selection.appears(timeout: 5))
        let originalCanvas = canvas.value as? String ?? ""
        let before = numbers(selection.value as? String ?? "")
        XCTAssertEqual(before.count, 4, selection.value as? String ?? "")
        let handle = app.element("selectionHandle_bottomRight")
        XCTAssertTrue(handle.appears(timeout: 5))
        handle.point(0.5, 0.5).press(forDuration: 0.05,
            thenDragTo: handle.point(0.5, 0.5).withOffset(CGVector(dx: 80, dy: 60)))
        XCTAssertTrue(wait("value != %@", selection, before.map { "\($0)" }.joined(separator: ",")))
        let after = numbers(selection.value as? String ?? "")
        XCTAssertEqual(after.count, 4, selection.value as? String ?? "")
        if before.count == 4 && after.count == 4 {
            XCTAssertGreaterThan(after[2], before[2] + 20, "wider")
            XCTAssertGreaterThan(after[3], before[3] + 10, "taller")
            XCTAssertEqual(after[0], before[0], accuracy: 2, "the top left corner anchors")
            XCTAssertEqual(after[1], before[1], accuracy: 2, "the top left corner anchors")
        }
        // One undo step restores the original ink (undo also clears the selection).
        app.buttons["undoButton"].tap()
        XCTAssertTrue(waitFor { canvas.value as? String == originalCanvas }, "\(canvas.value ?? "")")
    }

    /// A near-full-page selection has no room above or below on the page: the EditMenu stays inside the
    /// visible canvas (not clipped under it) and every command is reachable.
    func testNearFullPageSelectionKeepsTheMenuOnScreen() {
        let app = launchApp(Seed.demoNoPages)
        let canvas = app.pageCanvas
        lasso(from: (0.01, 0.01), to: (0.99, 0.99), app)
        let menu = app.otherElements["lassoMenu"]
        XCTAssertTrue(menu.appears(timeout: 5))
        let visible = canvas.frame.intersection(app.windows.firstMatch.frame)
        shot("Near-full-page selection menu")
        for id in ["lassoAction_copy", "lassoAction_delete", "lassoAction_more"] {
            let button = app.buttons[id]
            XCTAssertTrue(button.appears(timeout: 3), id)
            XCTAssertTrue(visible.contains(button.frame), "\(id) \(button.frame) outside \(visible)")
            XCTAssertTrue(waitFor { button.isHittable }, "\(id) not hittable at \(button.frame)")
        }
    }

    func testLassoSelectsMovesCutsPastesResizesAndDeletes() {
        let app = launchApp(Seed.demoNoPages, canvasTimeout: 10)
        tapMoreItem("addPageButton", app)
        let canvas = app.pageCanvas(where: "value BEGINSWITH '0 elements'")
        XCTAssertTrue(canvas.appears(timeout: 5))
        // The new page scrolls into view; draw once it has stopped moving, or the stroke lands off its aim.
        waitStill(canvas)
        let aimedFrame = canvas.frame
        let first = canvas.point(0.25, 0.2)
        first.press(forDuration: 0.05, thenDragTo: canvas.point(0.55, 0.3))
        // Re-query by page position after its content value changes.
        let inkCanvas = app.pageCanvas(where: "value BEGINSWITH '1 elements'")
        XCTAssertTrue(inkCanvas.appears(timeout: 5))
        chooseRectangleLasso(app)
        waitStill(inkCanvas)
        // Lasso 40 page points around where the stroke really is (the canvas reports it), so the check is the
        // lasso, not where the page happened to be scrolled when the stroke was drawn.
        let value = inkCanvas.value as? String ?? ""
        let ink = numbers(after: "lastStroke=", in: value), size = numbers(after: "size=", in: value, separator: "x")
        XCTAssertEqual(ink.count, 4, value); XCTAssertEqual(size.count, 2, value)
        guard ink.count == 4, size.count == 2 else { return }
        // The lasso aims at the reported bounds, so keep the old test's implicit check explicit: the stroke lies inside
        // the box the fixed lasso used to draw (0.15,0.12 → 0.65,0.38 of the page).
        XCTAssertGreaterThanOrEqual(ink[0] / size[0], 0.15, "stroke left: \(value)")
        XCTAssertGreaterThanOrEqual(ink[1] / size[1], 0.12, "stroke top: \(value)")
        XCTAssertLessThanOrEqual((ink[0] + ink[2]) / size[0], 0.65, "stroke right: \(value)")
        XCTAssertLessThanOrEqual((ink[1] + ink[3]) / size[1], 0.38, "stroke bottom: \(value)")
        inkCanvas.drag(from: ((ink[0] - 40) / size[0], (ink[1] - 40) / size[1]),
                       to: ((ink[0] + ink[2] + 40) / size[0], (ink[1] + ink[3] + 40) / size[1]))
        let selection = app.otherElements["selectionBox"].firstMatch
        XCTAssertTrue(selection.appears(timeout: 5),
            "No selection. Stroke aimed in \(aimedFrame), canvas now \(inkCanvas.frame): \(inkCanvas.value as? String ?? "")")
        let before = selection.value as? String ?? ""
        let move = selection.point(0.4, 0.5)
        move.press(forDuration: 0.05, thenDragTo: move.withOffset(CGVector(dx: 65, dy: 75)))
        XCTAssertTrue(wait("value != %@", selection, before))
        let after = numbers(selection.value as? String ?? "")
        let original = numbers(before)
        XCTAssertEqual(after.count, 4)
        if after.count == 4 && original.count == 4 { XCTAssertGreaterThan(after[0], original[0] + 10); XCTAssertGreaterThan(after[1], original[1] + 10) }
        XCTAssertTrue(waitCount(1, inkCanvas))
        shot("Lasso moved selection", app)
        app.buttons["lassoAction_cut"].tap()
        XCTAssertFalse(selection.exists)
        let empty = app.pageCanvas(where: "value BEGINSWITH '0 elements'")
        XCTAssertTrue(empty.appears(timeout: 5))
        tapMoreItem("Paste", app)
        XCTAssertTrue(selection.appears(timeout: 5))
        let unscaled = selection.value as? String ?? ""
        // Resize lives in the menu's "More" (N3), under its own submenu as before.
        app.buttons["lassoAction_more"].tap()
        app.buttons["Resize"].tap()
        app.buttons["Larger (125%)"].tap()
        XCTAssertTrue(wait("value != %@", selection, unscaled))
        app.buttons["lassoAction_delete"].tap()
        XCTAssertFalse(selection.exists)
        XCTAssertTrue(empty.appears(timeout: 5))
        shot("Lasso deleted selection", app)
    }
}
