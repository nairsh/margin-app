import XCTest

/// Shape recognition: hold at the end of a stroke to snap it to a shape (undo returns the original stroke), the shape
/// tool that snaps without holding, and a held stroke that stretches into a shape.
@MainActor
final class ShapesUITests: XCTestCase {
    func testHoldAndShapeToolSnapUndoReturnsOriginal() {
        XCUIDevice.shared.orientation = .portrait   // canvas coordinates assume the portrait page
        let app = launchApp(Seed.tabs + ["-MarginUITestToolbarLayout", "+pen,+shapesSnap"])
        let canvas = app.pageCanvas
        let start = canvas.point(0.2, 0.62)
        let end = canvas.point(0.7, 0.64)
        // Draw and hold: the stroke snaps to a straight line.
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.9)
        XCTAssertTrue(wait("value BEGINSWITH '5 elements' AND value CONTAINS 'timed=true'", canvas))
        let snapped = canvas.value as? String ?? ""
        shot("shape hold snap", app)
        // Undo returns the original stroke (still 5 elements, different geometry), then removes it.
        app.buttons["undoButton"].tap()
        XCTAssertTrue(wait("value BEGINSWITH '5 elements' AND value != %@", canvas, snapped))
        shot("shape original after undo", app)
        app.buttons["undoButton"].tap()
        XCTAssertTrue(wait("value BEGINSWITH '4 elements'", canvas))
        // Shape tool: every stroke snaps without holding.
        if !app.buttons["shapeToolButton"].isHittable { moreTools(app) }
        app.buttons["shapeToolButton"].tap()
        start.press(forDuration: 0.05, thenDragTo: end)
        XCTAssertTrue(wait("value BEGINSWITH '5 elements'", canvas))
        let tool = canvas.value as? String ?? ""
        shot("shape tool", app)
        app.buttons["undoButton"].tap()
        XCTAssertTrue(wait("value BEGINSWITH '5 elements' AND value != %@", canvas, tool), "the shape tool snapped the stroke")
    }

    func testStretchLight() { stretch(dark: false) }
    func testStretchDark() { stretch(dark: true) }

    private func stretch(dark: Bool) {
        let app = launchApp(Seed.folders + ["-MarginShapeHoldStretch", "YES"], dark: dark)
        let canvas = app.pageCanvas
        let start = canvas.point(0.2, 0.65)
        let end = canvas.point(0.6, 0.65)
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.9)
        XCTAssertTrue(waitCount(6, canvas))
        let stretched = bounds(canvas)
        XCTAssertGreaterThan(stretched.width, 340)
        XCTAssertGreaterThan(stretched.height, 70)
        shot("Stretched shape \(dark ? "dark" : "light")")
        app.buttons["undoButton"].tap()
        XCTAssertTrue(waitFor { (canvas.value as? String ?? "").hasPrefix("6 elements") && self.bounds(canvas).width < stretched.width - 80 })
        XCTAssertLessThan(bounds(canvas).height, 15)
        app.buttons["undoButton"].tap()
        XCTAssertTrue(waitCount(5, canvas))
    }

    /// The last stroke's bounds from the canvas value ("lastStroke=x,y,w,h;").
    private func bounds(_ canvas: XCUIElement) -> CGRect {
        let box = numbers(after: "lastStroke=", in: canvas.value as? String ?? "")
        guard box.count == 4 else { return .zero }
        return CGRect(x: box[0], y: box[1], width: box[2], height: box[3])
    }
}
