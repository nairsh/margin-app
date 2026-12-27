import XCTest

/// Pen presets in the toolbar (N2 "Pens in toolbar"): a preset sets the pen's colour and width for the next stroke,
/// and tool settings stay per tool; the tools row and library in dark mode.
@MainActor
final class PenPresetsUITests: XCTestCase {
    func testQuickSettingsAffectDrawnStrokeAndStayPerTool() {
        let app = launchApp(Seed.testImage + Seed.demo, canvasTimeout: nil)
        let canvas = app.pageCanvas
        XCTAssertTrue(canvas.appears(timeout: 10))
        guard app.windows.firstMatch.horizontalSizeClass == .regular else {
            XCTAssertFalse(app.buttons["toolbarPenPreset_1"].exists)
            app.buttons["toolPen"].tap()
            XCTAssertTrue(app.buttons["toolOptionsDone"].appears(timeout: 5))
            shot("Compact tool options", app)
            return
        }
        // The preset chips replace the old inline swatches. They only fit a wide tools row (portrait keeps them
        // behind the presets button).
        let blue = app.buttons["toolbarPenPreset_1"]
        if !blue.appears(timeout: 2) { useLandscape() }
        XCTAssertTrue(blue.appears(timeout: 5))
        // The previous class may have just widened the window again; a tap while the bar still moves misses.
        waitStill(blue)
        tapQuick("toolbarPenPreset_1", app)
        XCTAssertEqual(app.buttons["toolPen"].value as? String, "Blue, 1.5 points")
        canvas.drag(from: (0.2, 0.45), to: (0.6, 0.5))
        XCTAssertTrue(wait("value CONTAINS 'colour=47,111,235' AND value CONTAINS 'width=1.5' AND value BEGINSWITH '5 elements'", canvas))
        // Settings stay per tool: the highlighter shows and sets its own presets (T2b), and the pen keeps its preset.
        app.buttons["toolHighlighter"].tap()
        XCTAssertTrue(wait("label BEGINSWITH 'Green highlighter'", blue), blue.label)
        tapQuick("toolbarPenPreset_1", app)
        XCTAssertEqual(app.buttons["toolHighlighter"].value as? String, "Green, 18.0 points")
        shot("Highlighter presets", app)
        blue.press(forDuration: 1)
        let remove = app.buttons["toolbarPresetRemove"]
        XCTAssertTrue(remove.appears(timeout: 5))
        waitStill(remove)
        remove.tap()
        XCTAssertTrue(wait("label BEGINSWITH 'Pink highlighter'", blue), "the green one is gone: \(blue.label)")
        app.buttons["toolPen"].tap()
        XCTAssertEqual(app.buttons["toolPen"].value as? String, "Blue, 1.5 points")
        shot("Inline widths and favourite colours", app)
    }

    func testDarkQuickSettingsAndLibrary() {
        let app = launchApp(Seed.testImage + Seed.demo, dark: true, canvasTimeout: 10)
        XCTAssertTrue(app.buttons["toolPen"].isHittable)
        XCTAssertTrue(app.buttons["insertImageButton"].isHittable)
        shot("Dark inline tool row", app)
        tapHome(app)
        XCTAssertTrue(app.buttons["notebookTile_Welcome to Margin"].appears(timeout: 10))
        createFolder("Evening study", color: 4, symbol: "star", app)
        shot("Dark documents library", app)
    }

    /// Taps a quick setting and waits for it to show as chosen (the bar redraws after the tap).
    private func tapQuick(_ id: String, _ app: XCUIApplication) {
        let button = app.buttons[id]
        button.tap()
        XCTAssertTrue(wait("selected == true", button), "\(id) not chosen after a tap at \(button.frame), window \(app.windows.firstMatch.frame)")
    }
}
