import XCTest

/// Images on a page: insert the fixture image, lasso it, move, resize, delete, undo, and find it again after reopening
/// the notebook. Data: `Seed.testImage`.
@MainActor
final class ImageInsertionUITests: XCTestCase {
    func testImageInsertionMoveResizeDeleteUndoAndReopen() {
        let app = launchApp(Seed.testImage, canvasTimeout: nil)
        showLibrary(app)
        createNotebook("Image Notes", app)
        let canvas = app.pageCanvas
        XCTAssertTrue(canvas.appears(timeout: 10))
        app.buttons["insertImageButton"].tap()
        app.buttons["insertImageFixture"].firstMatch.tap()
        XCTAssertTrue(wait("value BEGINSWITH '1 elements'", canvas))
        let selection = app.otherElements["selectionBox"].firstMatch
        XCTAssertTrue(selection.appears(timeout: 5))
        shot("Inserted image on page", app)
        // A tap beside the image gives the pen back, and the toolbar kept its place meanwhile.
        XCTAssertFalse(app.staticTexts["lassoSelectionCount"].exists, "nothing in the toolbar about an image")
        canvas.point(0.1, 0.1).tap()
        XCTAssertTrue(wait("exists == false", selection))
        XCTAssertTrue(wait("isSelected == true", app.buttons["toolPen"].firstMatch))
        app.buttons["toolLasso"].firstMatch.tap()
        lasso(from: (0.25, 0.38), to: (0.75, 0.62), app)
        let before = selection.value as? String ?? ""
        let start = selection.point(0.4, 0.5), place = selection.frame
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 90, dy: 60)), withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(wait("value != %@", selection, before))
        // The picture goes exactly as far as the finger (THE-136).
        XCTAssertEqual(selection.frame.minX - place.minX, 90, accuracy: 3)
        XCTAssertEqual(selection.frame.minY - place.minY, 60, accuracy: 3)
        let moved = selection.value as? String ?? ""
        // Menus animate in; a tap that lands mid-animation is dropped, so wait for each level and retry once.
        app.buttons["lassoAction_more"].tap()
        let resize = app.buttons["Resize"], larger = app.buttons["Larger (125%)"]
        XCTAssertTrue(resize.appears(timeout: 5))
        for _ in 0..<2 where !larger.exists { resize.tap(); _ = larger.appears(timeout: 3) }
        larger.tap()
        XCTAssertTrue(wait("value != %@", selection, moved))
        shot("Image moved and resized", app)
        let delete = app.buttons["lassoAction_delete"]
        XCTAssertTrue(delete.appears(timeout: 5))
        shot("Selection delete menu", app)
        delete.tap()
        XCTAssertTrue(wait("value BEGINSWITH '0 elements'", canvas))
        app.buttons["undoButton"].tap()
        XCTAssertTrue(wait("value BEGINSWITH '1 elements'", canvas))
        app.buttons["undoButton"].tap(); app.buttons["redoButton"].tap()
        tapHome(app)
        app.buttons["notebookTile_Image Notes"].waitAndTap(timeout: 10)
        XCTAssertTrue(wait("value BEGINSWITH '1 elements'", app.pageCanvas))
        shot("Image persisted after reopening", app)
    }
}
