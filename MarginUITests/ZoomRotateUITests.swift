import XCTest

/// Zoom to 800 % and "Rotate page" (ADR-028), and drawing while zoomed. Data: `Seed.tabs`, the demo notebook (page 1
/// has 3 strokes and a text box, A4 portrait) with two more pages, and the page sidebar shown.
@MainActor
final class ZoomRotateUITests: XCTestCase {
    /// The More menu's Zoom levels go straight to 800 %; the zoom label reads it, the page is still drawn (its canvas,
    /// which exists only once its content and tiles are up), and Zoom in stops there. Then the bottom bar's steps
    /// come back down and Fit width returns to 100 %.
    func testZoomTo800PercentFromTheMenuKeepsThePageDrawn() {
        let app = launchApp(Seed.tabs)
        let label = app.buttons["fitWidthButton"]
        XCTAssertFalse(label.exists, "no zoom button, not even an invisible one, while the page fits")
        XCTAssertTrue(app.buttons["pagePillButton"].exists)
        let fitFrame = app.pageCanvas.frame
        tapMoreItem("zoomMenu", app)
        let preset = menuItem(app, "zoomPreset800", label: "800%")
        preset.waitAndTap()
        dismissDocumentMenu(app)
        XCTAssertTrue(wait("value == '800%'", label), "zoom label: \(label.value ?? "")")
        let canvas = app.pageCanvas
        XCTAssertTrue(canvas.appears(timeout: 10), "the page is drawn at 800%")
        XCTAssertTrue(wait("value CONTAINS 'elements'", canvas))
        XCTAssertGreaterThan(canvas.frame.width, fitFrame.width * 6, "the page is 8 times as wide: \(canvas.frame) vs \(fitFrame)")
        shot("Zoom 800 percent", app)

        step("Zoom In", app)
        XCTAssertEqual(label.value as? String, "800%", "800% is the most")
        step("Zoom Out", app)
        XCTAssertTrue(wait("value == '700%'", label))
        label.tap()
        XCTAssertTrue(wait("exists == false", label), "back at 100%")
        // Twelve steps in from fit width reach 800% (25% to 200%, 50% to 400%, then 100%). ⌘= is the same Zoom in
        // step as the menu item tested above; twelve trips through the More menu took over two minutes at 800%.
        for _ in 0..<12 { app.typeKey("=", modifierFlags: .command) }
        XCTAssertTrue(wait("value == '800%'", label))
        XCTAssertTrue(app.pageCanvas.exists)
        label.tap()
        XCTAssertTrue(wait("exists == false", label), "back at 100%")
    }

    /// Written two thirds down the page, then the iPad turns: the writing is still on screen. And back.
    func testTurningTheIPadKeepsTheWritingInView() {
        XCUIDevice.shared.orientation = .portrait
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        let app = launchApp(Seed.tabs + ["-MarginShowPages", "NO"])
        let canvas = app.pageCanvas, window = app.windows.firstMatch
        canvas.drag(from: (0.3, 0.66), to: (0.6, 0.66))
        func writing() -> CGFloat { canvas.frame.minY + canvas.frame.height * 0.66 }
        XCTAssertLessThan(writing(), window.frame.maxY)
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(waitFor { window.frame.width > window.frame.height })
        waitStill(canvas)
        XCTAssertTrue(writing() > 100 && writing() < window.frame.maxY, "\(canvas.frame)")
        shot("turned with the writing in view", app)
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(waitFor { window.frame.width < window.frame.height })
        waitStill(canvas)
        XCTAssertTrue(writing() > 100 && writing() < window.frame.maxY, "\(canvas.frame)")
    }

    /// Quick presses of Zoom In: what was in the middle of the page area stays there.
    func testQuickZoomStepsKeepTheMiddle() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(Seed.tabs + ["-MarginShowPages", "NO"])
        let canvas = app.pageCanvas, label = app.buttons["fitWidthButton"]
        let fit = canvas.frame
        for _ in 0..<8 { app.typeKey("=", modifierFlags: .command) }
        XCTAssertTrue(wait("value == '400%'", label), "\(label.value ?? "")")
        waitStill(canvas)
        let middle = app.windows.firstMatch.frame.midX, zoomed = canvas.frame
        let before: CGFloat = (middle - fit.minX) / fit.width, after: CGFloat = (middle - zoomed.minX) / zoomed.width
        XCTAssertEqual(after, before, accuracy: 0.01)
        // The page area starts under the toolbar, so its middle is a little below the window's: solve for the point that stayed.
        let grown: CGFloat = zoomed.height - fit.height
        let above: CGFloat = fit.minY * zoomed.height, below: CGFloat = zoomed.minY * fit.height
        let still: CGFloat = (above - below) / grown
        XCTAssertEqual(still, app.windows.firstMatch.frame.midY, accuracy: 80, "\(fit) \(zoomed)")
    }

    /// One zoom step: the iPhone strip's button, or the More menu's Zoom submenu in the workspace.
    private func step(_ label: String, _ app: XCUIApplication) {
        if app.buttons[label].isHittable { app.buttons[label].tap(); return }
        zoomStep(label, app)
    }

    /// Rotate from the page's More menu, undo; then rotate pages 1 and 2 from the sidebar's Select mode, undo once.
    /// Each undo gives back page 1 exactly as it was (same size, same stroke bounds).
    func testRotateFromThePageMenuAndFromTheSidebarSelectionThenUndo() {
        let app = launchApp(Seed.tabs)
        let upright = pageOne(app, "size=595.28x841.89")
        XCTAssertTrue(upright.appears(timeout: 8))
        let before = upright.value as? String ?? ""

        tapMoreItem("rotateClockwiseButton", app)   // the menu stays open for another turn
        dismissDocumentMenu(app)
        let turned = pageOne(app, "size=841.89x595.28")
        XCTAssertTrue(turned.appears(timeout: 8), "page 1 is landscape")
        XCTAssertNotEqual(turned.value as? String, before, "the ink turned with the page")
        shot("Rotate page clockwise", app)
        app.buttons["undoButton"].tap()
        XCTAssertTrue(waitFor { (self.pageOne(app, "size=595.28x841.89").value as? String) == before }, "undo restores page 1 exactly")

        // Pages 1 and 2 from the sidebar, counter-clockwise, in one step.
        app.buttons["selectPagesButton"].tap()
        // Select mode is on (its Rotate menu shows) before the thumbnails are tapped, and both are selected (the
        // menu is enabled) before it opens.
        let sidebarMenu = app.buttons["selectedPagesRotateMenu"]
        XCTAssertTrue(sidebarMenu.appears(timeout: 5))
        app.buttons["pageThumbnail1"].tap()
        app.buttons["pageThumbnail2"].tap()
        XCTAssertTrue(wait("isEnabled == true", sidebarMenu))
        sidebarMenu.tap()
        let counterclockwise = app.buttons["selectedPagesRotateCounterclockwise"]
        counterclockwise.waitAndTap()
        dismissDocumentMenu(app)
        app.buttons["selectPagesButton"].tap()
        XCTAssertTrue(pageOne(app, "size=841.89x595.28").appears(timeout: 8), "page 1 is landscape")
        let landscape = pageOne(app, "size=841.89x595.28").value as? String ?? ""
        XCTAssertNotEqual(landscape, before)
        shot("Rotate selected pages counterclockwise", app)
        app.buttons["pageThumbnail2"].tap()
        XCTAssertTrue(app.pageCanvas(where: "value BEGINSWITH '0 elements' AND value CONTAINS 'size=841.89x595.28'")
            .appears(timeout: 8), "page 2 turned in the same step")
        app.buttons["undoButton"].tap()
        app.buttons["pageThumbnail1"].tap()
        XCTAssertTrue(waitFor { (self.pageOne(app, "size=595.28x841.89").value as? String) == before }, "one undo restores both pages")
        XCTAssertTrue(app.pageCanvas(where: "value CONTAINS 'size=841.89x595.28'").exists == false, "no page is left turned")
    }

    /// An item of a submenu (Zoom, Rotate Page) inside the More menu. iOS 27 drops the identifiers of a nested menu's
    /// items (seen on the iOS 27.2 simulator; 26.5 keeps them), so the item is found by identifier or by its title.
    func testZoomThenDrawUsesPageCoordinates() {
        let app = launchApp(Seed.demoNoPages, canvasTimeout: 10)
        // Two steps in from the More menu's Zoom submenu (the iPhone strip's buttons when compact).
        for _ in 0..<2 {
            if app.buttons["Zoom In"].isHittable { app.buttons["Zoom In"].tap(); continue }
            zoomStep("Zoom In", app)
        }
        let canvas = app.pageCanvas
        let frame = canvas.frame
        let start = app.point(0.4, 0.4)
        let end = start.withOffset(CGVector(dx: 120, dy: 80))
        let point = CGPoint(x: app.frame.width * 0.4, y: app.frame.height * 0.4)
        let expectedX = (point.x - frame.minX) * 595.28 / frame.width
        let expectedY = (point.y - frame.minY) * 841.89 / frame.height
        start.press(forDuration: 0.05, thenDragTo: end)
        XCTAssertTrue(waitCount(5, canvas))
        let bounds = numbers(after: "lastStroke=", in: canvas.value as? String ?? "")
        XCTAssertEqual(bounds.count, 4)
        if bounds.count == 4 {
            // Include half the remembered pen width in the expected painted bounds.
            let radius = bounds[2] - 120 * 595.28 / frame.width
            XCTAssertEqual(bounds[0], expectedX - radius / 2, accuracy: 4)
            XCTAssertEqual(bounds[1], expectedY - radius / 2, accuracy: 4)
            XCTAssertEqual(bounds[3] - radius, 80 * 841.89 / frame.height, accuracy: 4)
        }
        shot("Zoomed ink page coordinates", app)
    }

    /// With Draw with Finger, short strokes in quick succession (a "t", an "i") are all ink: none is lost, and the zoom stays.
    func testQuickShortStrokesWithAFingerAreAllKept() {
        let app = launchApp(Seed.demoNoPages, canvasTimeout: 10)
        zoomStep("Zoom In", app)
        let canvas = app.pageCanvas
        waitStill(canvas)
        let before = canvas.frame, from = CGPoint(x: app.frame.width * 0.4, y: app.frame.height * 0.45)
        // Six strokes of 8 pt, 0.15 s apart, close together: UIKit would call each pair a double tap.
        var strokes: [Fingers.Path] = []
        for stroke in 0..<6 {
            let start = 0.21 * Double(stroke), x = from.x + 14 * CGFloat(stroke)
            var path: Fingers.Path = []
            for step in 0...4 {
                let time: TimeInterval = start + 0.015 * Double(step)
                path.append((time, CGPoint(x: x, y: from.y + 2 * CGFloat(step))))
            }
            strokes.append(path)
        }
        Fingers.play(strokes)
        XCTAssertTrue(waitCount(10, canvas), "six strokes more than the page's four: \(canvas.value ?? "")")
        // And two taps are two dots.
        app.point(0.4, 0.6).doubleTap()
        XCTAssertTrue(waitCount(12, canvas), "\(canvas.value ?? "")")
        XCTAssertEqual(canvas.frame.width, before.width, accuracy: 1, "the zoom stays")
        shot("Quick short finger strokes", app)
    }

    /// Two fingers in turn: one lifts at the moment the next lands, five times. Each stroke is ink, the first of a pair too.
    func testAStrokeIsKeptWhenTheNextFingerLandsAsItLifts() {
        let app = launchApp(Seed.demoNoPages, canvasTimeout: 10)
        let canvas = app.pageCanvas
        let y = app.frame.height * 0.45
        for round in 0..<5 {
            // `Fingers` lifts 0.01 s after a path's last point.
            let x = app.frame.width * 0.35 + 24 * CGFloat(round)
            Fingers.play([
                [(0, CGPoint(x: x, y: y)), (0.03, CGPoint(x: x, y: y + 10)), (0.06, CGPoint(x: x, y: y + 20))],
                [(0.07, CGPoint(x: x + 90, y: y + 60)), (0.10, CGPoint(x: x + 90, y: y + 70)), (0.13, CGPoint(x: x + 90, y: y + 80))],
            ])
            XCTAssertTrue(waitCount(6 + 2 * round, canvas), "round \(round + 1): \(canvas.value ?? "")")
        }
    }

    /// The app hangs for a second at the end of a stroke, and six short ones are written meanwhile: all of them are ink.
    func testStrokesWrittenWhileTheAppHangsAreKept() {
        let app = launchApp(Seed.demoNoPages + ["-MarginStallsMidStroke", "YES"], canvasTimeout: 10)
        let canvas = app.pageCanvas
        let from = CGPoint(x: app.frame.width * 0.35, y: app.frame.height * 0.45)
        // The hang starts 0.75 s into this stroke.
        var strokes: [Fingers.Path] = [(0...17).map { (0.05 * Double($0), CGPoint(x: from.x + 10 * CGFloat($0), y: from.y)) }]
        for stroke in 0..<6 {
            let start = 0.95 + 0.12 * Double(stroke), x = from.x + 20 * CGFloat(stroke)
            var path: Fingers.Path = []
            for step in 0...4 { path.append((start + 0.015 * Double(step), CGPoint(x: x, y: from.y + 60 + 4 * CGFloat(step)))) }
            strokes.append(path)
        }
        Fingers.play(strokes)
        XCTAssertTrue(waitCount(11, canvas), "seven strokes more than the page's four: \(canvas.value ?? "")")
    }

    /// While fingers only scroll, two taps fit the page.
    func testDoubleTapFitsThePageWhileFingersScroll() {
        let app = launchApp(Seed.demoNoPages + ["-MarginForcePencilOnly", "YES"], canvasTimeout: 10)
        zoomStep("Zoom In", app)
        let zoom = app.buttons["fitWidthButton"]
        XCTAssertNotEqual(zoom.value as? String, "100%")
        app.point(0.4, 0.4).doubleTap()
        XCTAssertTrue(wait("exists == false", zoom), "back at 100%")
        XCTAssertTrue(waitCount(4, app.pageCanvas), "no ink")
    }

    /// A pinch zooms about the fingers, also on the last page, and doesn't close the text box being written in (THE-123).
    func testPinchKeepsThePointUnderTheFingersAndTheOpenTextBox() {
        let app = launchApp(Seed.tabs)
        app.buttons["pageThumbnail3"].tap()
        let page = app.pageCanvas(where: "label BEGINSWITH 'Page 3 of 3'")
        XCTAssertTrue(page.appears(timeout: 8))
        waitStill(page)
        app.buttons["toolText"].tap()
        page.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3)).tap()
        let box = app.textViews["inlineTextEditor"]
        XCTAssertTrue(box.appears(timeout: 5))
        box.typeText("Open")
        // Between the fingers: the text box, a scroll view of its own.
        let before = page.frame, middle = CGPoint(x: box.frame.midX, y: box.frame.midY)
        let point = CGPoint(x: (middle.x - before.minX) / before.width, y: (middle.y - before.minY) / before.height)
        Fingers.pinch(at: middle, from: 150, to: 450, seconds: 0.6)
        waitStill(page)
        let after = page.frame
        XCTAssertGreaterThan(after.width / before.width, 2)   // 3, less the first bit of spread that decides it is a pinch
        XCTAssertEqual((middle.x - after.minX) / after.width, point.x, accuracy: 0.01)
        XCTAssertEqual((middle.y - after.minY) / after.height, point.y, accuracy: 0.01)
        XCTAssertTrue(box.exists, "the text box is still open")
    }

    /// A pinch back to about reading size ends exactly at fit width, and the pill then shows no percentage (UX-080, UX-091).
    func testPinchingBackNearFitWidthRestsOnFitWidth() {
        let app = launchApp(Seed.demoNoPages, canvasTimeout: 10)
        let canvas = app.pageCanvas, label = app.buttons["fitWidthButton"], fit = canvas.frame
        for _ in 0..<4 { app.typeKey("=", modifierFlags: .command) }
        XCTAssertTrue(wait("value == '200%'", label))
        waitStill(canvas)
        shot("Page pill at 200 percent", app)
        // To about 103 %.
        Fingers.pinch(at: CGPoint(x: fit.midX, y: app.frame.midY), from: 500, to: 230, seconds: 1.5)
        XCTAssertTrue(wait("exists == false", label), "the pill still shows a percentage")
        waitStill(canvas)
        XCTAssertEqual(canvas.frame.width, fit.width, accuracy: 1)
        XCTAssertEqual(canvas.frame.midX, fit.midX, accuracy: 1)
        shot("Page pill at fit width", app)
    }

    /// Zooming out, the page goes with the fingers off-centre and slides back to the middle when they lift (THE-145). A stroke
    /// that starts in mid-slide is drawn on a page that keeps still: straight, and off-centre as the page was then.
    func testZoomedOutPageFollowsTheFingersAndAStrokeStartedAsItSettlesStaysStraight() {
        let app = launchApp(Seed.demoNoPages + ["-MarginSlowMotion", "YES", "-MarginStrokePoints", "YES"])
        let canvas = app.pageCanvas
        let middle = CGPoint(x: canvas.frame.midX, y: app.frame.midY)
        // Two fingers together from 500 to 270 pt apart, and 250 pt to the right; 0.2 s after they lift, a finger draws straight down.
        func finger(_ side: CGFloat) -> Fingers.Path {
            (0...40).map { i in
                let t = CGFloat(i) / 40, half = (500 - 230 * t) / 2 * side
                return (0.8 * Double(t), CGPoint(x: middle.x + 250 * t + half, y: middle.y))
            }
        }
        // Simulated touches skip a pause in which no finger is down, so one moves on Redo until then: it is off and does nothing.
        let redo = app.buttons["redoButton"]
        XCTAssertFalse(redo.isEnabled)
        let pause: Fingers.Path = (0...10).map { i in (0.86 + 0.015 * Double(i), CGPoint(x: redo.frame.midX - 5 + CGFloat(i), y: redo.frame.midY)) }
        let x = middle.x + 200
        let stroke: Fingers.Path = (0...30).map { i in (1.03 + 0.6 * Double(i) / 30, CGPoint(x: x, y: middle.y - 100 + 5 * CGFloat(i))) }
        Fingers.play([finger(-1), finger(1), pause, stroke])
        XCTAssertTrue(waitCount(5, canvas), "the stroke is on the page: \(canvas.value ?? "")")
        waitStill(canvas)
        shot("Zoomed out, a stroke while the page settled", app)
        let page = canvas.frame, value = canvas.value as? String ?? "", scale = page.width / 595.28
        XCTAssertLessThan(page.width, app.frame.width * 0.75, "zoomed out")
        XCTAssertEqual(page.midX, app.frame.midX, accuracy: 2, "the page rests in the middle")
        // Each point: x, y, seconds.
        let points = value.components(separatedBy: "points=").last?.prefix { $0 != ";" }.split(separator: " ").map { numbers($0) } ?? []
        let xs = points.compactMap(\.first), ys = points.compactMap { $0.dropFirst().first }
        guard let left = xs.min(), let right = xs.max(), let top = ys.min(), let bottom = ys.max() else { return XCTFail("no stroke: \(value)") }
        XCTAssertLessThan((right - left) * scale, 2, "the page moved under the stroke: \(value)")
        XCTAssertEqual((bottom - top) * scale, 150, accuracy: 10)
        XCTAssertLessThan(page.minX + left * scale, x - 60, "the page was right of the middle when the stroke began")
    }

    /// Turning page 1 makes it shorter; the page being read stays where it is on screen.
    func testTurningAPageAboveKeepsTheVisiblePageInPlace() {
        let app = launchApp(Seed.tabs)
        app.buttons["pageThumbnail3"].tap()
        let page = app.pageCanvas(where: "label BEGINSWITH 'Page 3 of 3'")
        XCTAssertTrue(page.appears(timeout: 8))
        waitStill(page)
        let before = page.frame
        app.buttons["selectPagesButton"].tap()
        let rotate = app.buttons["selectedPagesRotateMenu"]
        XCTAssertTrue(rotate.appears(timeout: 5))
        app.buttons["pageThumbnail1"].tap()
        XCTAssertTrue(wait("isEnabled == true", rotate))
        rotate.tap()
        app.buttons["selectedPagesRotateClockwise"].waitAndTap()
        XCTAssertTrue(waitFor { app.buttons["undoButton"].isEnabled })
        waitStill(page)
        XCTAssertEqual(page.frame.minY, before.minY, accuracy: 3)
        XCTAssertEqual(app.staticTexts["currentPageLabel"].label, "Page 3 of 3")
    }

    private func menuItem(_ app: XCUIApplication, _ identifier: String, label: String) -> XCUIElement {
        app.button(where: "identifier == %@ OR label == %@", identifier, label)
    }

    /// Page 1's canvas (the only page with 4 elements) when its value contains `text`.
    private func pageOne(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.pageCanvas(where: "value BEGINSWITH '4 elements' AND value CONTAINS %@", text)
    }
}
