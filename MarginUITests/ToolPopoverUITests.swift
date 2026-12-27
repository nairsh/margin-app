import XCTest

/// Phase 5a: the V3.5 tool pop-ups — N2 pen, T2a eraser, T2b highlighter (Figma).
/// Each opens by tapping the already-selected tool in the iPad workspace toolbar; a second tap closes it.
@MainActor
final class ToolPopoverUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        launchApp(Seed.demoNoPages, canvasTimeout: 10)
    }

    func testLandscapePopupParity() {
        useLandscape()
        for (tool, popup, width) in [("Pen", "penPopover", 372.0), ("Eraser", "eraserPopover", 300.0),
                                     ("Highlighter", "highlighterPopover", 320.0)] {
            let app = launch()
            let button = app.buttons["tool\(tool)"]
            if !button.isSelected { button.tap() }
            if tool == "Eraser" {
                // The toolbar's pen presets (they replaced the inline swatches) stay usable with the eraser chosen.
                XCTAssertTrue(app.buttons["toolbarPenPreset_0"].isEnabled)
            }
            button.tap()
            let panel = app.element(popup)
            XCTAssertTrue(panel.appears(timeout: 5))
            // The column's accessibility frame is the union of its controls (the custom switches have no full-width
            // row), so it spans between the full width and the content inside the 17 pt sides; `MPopover` itself is
            // a fixed Figma width.
            XCTAssertLessThanOrEqual(panel.frame.width, width + 4)
            XCTAssertGreaterThanOrEqual(panel.frame.width, width - 36)
            if tool == "Highlighter" { XCTAssertTrue(app.buttons["highlighterColor_Yellow"].isSelected) }
            shot("w3-l3-\(popup)")
            app.terminate()
        }
    }

    func testPenPopoverColourWidthPresetsAndPressure() {
        let app = launch()
        app.buttons["toolPen"].tap()   // pen is selected at launch, so this opens the N2 pop-up
        let popup = app.element("penPopover")
        XCTAssertTrue(popup.appears(timeout: 5))
        // Every colour and every saved pen has 44 pt of its own.
        for prefix in ["penColor_", "penPreset_"] {
            let chips = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).allElementsBoundByIndex.map(\.frame)
            XCTAssertGreaterThan(chips.count, 1, prefix)
            for (index, chip) in chips.enumerated() {
                XCTAssertTrue(chip.width > 43 && chip.height > 43, "\(prefix) \(chip)")
                for other in chips.dropFirst(index + 1) {
                    let shared = chip.intersection(other)
                    XCTAssertTrue(shared.isNull || shared.width < 1 || shared.height < 1, "\(prefix) \(chip) lies over \(other)")
                }
            }
        }
        XCTAssertTrue(app.buttons["penType_ball"].exists)
        app.buttons["penType_ball"].tap()
        app.buttons["penColor_Red"].tap()
        // Move the width slider; the step snaps it, so read back what it landed on.
        app.sliders["penWidthSlider"].adjust(toNormalizedSliderPosition: 4.5 / 11.5)
        let width = app.sliders["penWidthSlider"].value as? String ?? ""   // "N.N mm"
        shot("5a N2 Pen pop-up", app)
        // Add the current pen, then edit mode removes a preset again (net: the row keeps its count).
        let presets = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'penPreset_'"))
        let before = presets.count
        app.buttons["penPresetAdd"].tap()
        XCTAssertEqual(presets.count, before + 1)
        app.buttons["penPresetsEdit"].tap()
        app.buttons["penPreset_0"].tap()   // edit mode: removes the first preset
        XCTAssertEqual(presets.count, before)
        app.buttons["penPresetsEdit"].tap()   // Done
        tapSwitch("penPressure", app)
        retapTool("toolPen", app)   // close
        XCTAssertTrue(wait("exists == false", popup))
        XCTAssertEqual(app.buttons["toolPen"].value as? String, "Red, \(width)")
        // The choices stick: reopening shows them still applied.
        app.buttons["toolPen"].tap()
        XCTAssertTrue(popup.appears(timeout: 5))
        XCTAssertTrue(app.buttons["penColor_Red"].isSelected)
        XCTAssertTrue(app.buttons["penType_ball"].isSelected)
        retapTool("toolPen", app)
        XCTAssertTrue(wait("exists == false", popup))
    }

    /// With a tool's options open, one tap on another tool selects that one and closes them.
    func testOneTapSwitchesToolsWhileOptionsAreOpen() {
        let app = launch()
        app.buttons["toolPen"].tap()
        let popup = app.element("penPopover")
        if !popup.appears(timeout: 2) { app.buttons["toolPen"].tap() }   // the pen was not in use yet
        XCTAssertTrue(popup.appears(timeout: 5))
        retapTool("toolEraser", app)
        XCTAssertTrue(wait("isSelected == true", app.buttons["toolEraser"]))
        XCTAssertTrue(popup.waitForNonExistence(timeout: 5))
        shot("eraser after one tap", app)
        let partial = app.buttons["eraserMode_partial"]
        XCTAssertFalse(partial.exists, "one tap selects the tool, and doesn't open its options")
        // The eraser's own options still open and close on its button.
        app.buttons["toolEraser"].tap()
        XCTAssertTrue(partial.appears(timeout: 5))
        retapTool("toolEraser", app)
        XCTAssertTrue(partial.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["toolEraser"].isSelected)
    }

    /// THE-100: what the Pencil's double-tap and squeeze do, for each choice in the iPad's Settings.
    func testPencilGesturesSwitchToolsAndOpenTheirOptions() {
        func pencil(_ action: String) {
            CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                CFNotificationName("com.nairsh.margin.test.pencil.\(action)" as CFString), nil, nil, true)
        }
        let app = launchApp(Seed.demoNoPages + ["-MarginPencilGesturesTest", "YES"], canvasTimeout: 10)
        func isSelected(_ tool: String) -> Bool { wait("isSelected == true", app.buttons[tool]) }
        app.buttons["toolHighlighter"].tap()
        pencil("switchEraser")
        XCTAssertTrue(isSelected("toolEraser"))
        pencil("switchEraser")
        XCTAssertTrue(isSelected("toolHighlighter"), "back to the tool before, not always the pen")
        app.buttons["toolLasso"].tap()
        pencil("switchPrevious")
        XCTAssertTrue(isSelected("toolHighlighter"))
        pencil("switchPrevious")
        XCTAssertTrue(isSelected("toolLasso"))
        app.buttons["toolPen"].tap()
        let popup = app.descendants(matching: .any)["penPopover"]
        pencil("showContextualPalette")
        XCTAssertTrue(popup.appears(timeout: 5))
        shot("pen options opened by a squeeze", app)
        pencil("showContextualPalette")
        XCTAssertTrue(wait("exists == false", popup))
    }

    /// THE-102: a scribble over a stroke deletes it and leaves none of its own; one Undo brings it back. Off by
    /// default: then it is a stroke. What counts as a scribble: `ScribbleEraseTests`.
    func testScribbleErasesInOneStepOnceSwitchedOn() {
        let app = launchApp(Seed.demoNoPages + ["-MarginScribbleTest", "YES"], canvasTimeout: 10)
        let canvas = app.otherElements["pageCanvas"].firstMatch
        func drag(_ from: CGFloat, _ to: CGFloat) {
            canvas.coordinate(withNormalizedOffset: CGVector(dx: from, dy: 0.6))
                .press(forDuration: 0.05, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: to, dy: 0.6)))
        }
        // Something to erase; only the pen's drags become scribbles.
        app.buttons["toolShapes"].tap()
        drag(0.3, 0.5)
        XCTAssertTrue(wait("value BEGINSWITH '5 elements'", canvas), "\(canvas.value ?? "")")
        app.buttons["toolPen"].tap()
        drag(0.27, 0.53)
        XCTAssertTrue(wait("value BEGINSWITH '6 elements'", canvas), "off by default: a stroke")
        app.buttons["undoButton"].tap()
        XCTAssertTrue(wait("value BEGINSWITH '5 elements'", canvas))
        app.buttons["toolPen"].tap()
        let popup = app.descendants(matching: .any)["penPopover"]
        XCTAssertTrue(popup.appears(timeout: 5))
        waitStill(popup)   // a tap while it opens misses the switch
        tapSwitch("penScribbleErases", app)
        XCTAssertTrue(wait("value == '1'", app.switches["penScribbleErases"]))
        shot("pen options with scribble to erase", app)
        closePopover(app)
        XCTAssertTrue(wait("exists == false", popup))
        drag(0.27, 0.53)
        XCTAssertTrue(wait("value BEGINSWITH '4 elements'", canvas), "\(canvas.value ?? "")")
        shot("scribbled out", app)
        app.buttons["noticeUndoButton"].tap()
        XCTAssertTrue(wait("value BEGINSWITH '6 elements'", canvas), "one step brings back the line, and the scribble in case it was ink")
        app.buttons["undoButton"].tap()
        XCTAssertTrue(wait("value BEGINSWITH '5 elements'", canvas))
    }

    func testHighlighterPopoverStraightModeAndColours() {
        let app = launch()
        app.buttons["toolHighlighter"].tap()   // selects
        app.buttons["toolHighlighter"].tap()   // opens the T2b pop-up
        let popup = app.element("highlighterPopover")
        XCTAssertTrue(popup.appears(timeout: 5))
        app.buttons["highlighterColor_Green"].tap()
        XCTAssertTrue(app.buttons["highlighterColor_Green"].isSelected)
        XCTAssertFalse(app.staticTexts["Draw behind ink"].exists, "no placeholder rows")
        shot("5a T2b Highlighter pop-up", app)
        app.buttons["highlighterMode_straight"].tap()
        // Close by tapping outside the popover (the system overlay over the toolbar makes the tool button
        // unreachable while a popover is open on iPadOS 27).
        closePopover(app)
        XCTAssertFalse(popup.appears(timeout: 1))
        XCTAssertEqual(app.buttons["toolHighlighter"].value as? String, "Green, 6.4 mm")
        // Straight mode: a diagonal drag lands as a two-point ruler line.
        let canvas = app.pageCanvas
        canvas.drag(from: (0.25, 0.55), to: (0.6, 0.35))
        XCTAssertTrue(wait("value CONTAINS 'samples=2'", canvas))
        XCTAssertTrue(app.buttons["undoButton"].isEnabled)
        app.buttons["undoButton"].tap()
    }

    /// A highlight stays as it was drawn; holding still at the end straightens it, and Undo first brings the drawn one back.
    func testHoldingStraightensTheHighlight() {
        let app = launch()
        app.buttons["toolHighlighter"].tap()
        let canvas = app.pageCanvas
        func highlight(hold: TimeInterval) {
            canvas.point(0.25, 0.55).press(forDuration: 0.05, thenDragTo: canvas.point(0.6, 0.35), withVelocity: .slow, thenHoldForDuration: hold)
        }
        highlight(hold: 0)
        XCTAssertTrue(wait("value BEGINSWITH '5 elements'", canvas), "\(canvas.value ?? "")")
        highlight(hold: 1)
        XCTAssertTrue(wait("value BEGINSWITH '6 elements'", canvas), "\(canvas.value ?? "")")
        shot("highlight straightened by holding", app)
        let straight = canvas.value as? String ?? ""
        app.buttons["undoButton"].tap()
        XCTAssertTrue(wait("value BEGINSWITH '6 elements' AND value != %@", canvas, straight), "the first Undo only takes the straightening back")
        app.buttons["undoButton"].tap()
        XCTAssertTrue(wait("value BEGINSWITH '5 elements'", canvas))
    }

    /// THE-101: a highlight drawn a little askew over a line of the PDF becomes a flat one as high as the line; with the
    /// switch off it stays as drawn (18 pt wide).
    func testHighlightFollowsTheTextLine() {
        let app = launchApp(Seed.demoNoPages + ["-MarginTestPDFPages", "1"], canvasTimeout: nil)
        XCTAssertTrue(app.buttons["libraryHomeButton"].appears(timeout: 10))
        tapHome(app)
        app.buttons["newButton"].tap()
        app.buttons["importPDFFixture"].tap()
        let canvas = app.otherElements["pageCanvas"].firstMatch
        XCTAssertTrue(canvas.appears(timeout: 20))
        app.buttons["toolHighlighter"].tap()
        // "Margin reference page 1": 28 pt type, its baseline 92 pt from the top of a 612 x 792 pt page.
        func highlight() {
            canvas.coordinate(withNormalizedOffset: CGVector(dx: 60.0 / 612, dy: 80.0 / 792))
                .press(forDuration: 0.05, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 300.0 / 612, dy: 88.0 / 792)))
        }
        highlight()
        XCTAssertTrue(wait("value BEGINSWITH '1 elements' AND value CONTAINS 'samples=2' AND NOT value CONTAINS 'width=18.0'", canvas), "\(canvas.value ?? "")")
        shot("highlight on a PDF line", app)
        app.buttons["undoButton"].tap()
        XCTAssertTrue(wait("value BEGINSWITH '0 elements'", canvas))
        app.buttons["toolHighlighter"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["highlighterPopover"].appears(timeout: 5))
        tapSwitch("highlighterSnapToText", app)
        shot("highlighter options", app)
        closePopover(app)
        highlight()
        XCTAssertTrue(wait("value BEGINSWITH '1 elements' AND value CONTAINS 'width=18.0'", canvas), "\(canvas.value ?? "")")
    }

    func testEraserPopoverModesSizesAndClearPage() {
        let app = launch()
        let canvas = app.pageCanvas
        XCTAssertTrue(wait("value BEGINSWITH '4 elements'", canvas))
        app.buttons["toolEraser"].tap()   // selects
        app.buttons["toolEraser"].tap()   // opens the T2a pop-up
        let popup = app.element("eraserPopover")
        XCTAssertTrue(popup.appears(timeout: 5))
        XCTAssertTrue(app.buttons["eraserMode_stroke"].isSelected)
        app.buttons["eraserSize_large"].tap()
        XCTAssertEqual(app.staticTexts["eraserSizeName"].label, "Large")
        shot("5a T2a Eraser pop-up", app)
        // Clear page asks for confirmation, clears, and Undo restores.
        app.buttons["eraserClearPage"].tap()
        XCTAssertTrue(app.alerts["Clear Page 1?"].appears(timeout: 5))
        app.alerts["Clear Page 1?"].buttons["Cancel"].tap()
        XCTAssertTrue(wait("exists == false", app.alerts["Clear Page 1?"]))
        XCTAssertTrue(wait("value BEGINSWITH '4 elements'", canvas))
        app.buttons["eraserClearPage"].tap()
        app.alerts["Clear Page 1?"].buttons["Clear Page"].tap()
        XCTAssertTrue(wait("value BEGINSWITH '0 elements'", canvas))
        app.buttons["noticeUndoButton"].waitAndTap("the cleared page offers Undo in the toast")
        XCTAssertTrue(wait("value BEGINSWITH '4 elements'", canvas))
    }

    func testEraserSwitchBackToPen() {
        let app = launch()
        let canvas = app.pageCanvas
        XCTAssertTrue(wait("value BEGINSWITH '4 elements'", canvas))
        app.buttons["toolEraser"].tap()
        app.buttons["toolEraser"].tap()
        XCTAssertTrue(app.element("eraserPopover").appears(timeout: 5))
        tapSwitch("eraserSwitchBack", app)
        closePopover(app)   // close: a tap outside the popover
        // Whole-stroke eraser: tap the demo ink; the tool switches back to the pen after erasing.
        canvas.point(250.0 / 595.28, 220.0 / 841.89).tap()
        XCTAssertTrue(wait("value BEGINSWITH '3 elements'", canvas))
        XCTAssertTrue(app.buttons["toolPen"].isSelected)
        app.buttons["undoButton"].tap()
        XCTAssertTrue(wait("value BEGINSWITH '4 elements'", canvas))
    }

    func testToolColourAndWidthSurviveSwitchingAndActiveRetap() {
        let app = launchApp(Seed.demoNoPages, canvasTimeout: 10)
        XCTAssertTrue(app.buttons["toolPen"].appears(timeout: 5))
        // The V3.5 pen pop-up (N2): colour grid + width slider. A second tap on the tool closes the pop-up.
        app.buttons["toolPen"].tap()
        app.buttons["penColor_Blue"].tap()
        app.sliders["penWidthSlider"].adjust(toNormalizedSliderPosition: 4.5 / 11.5)   // 5.0 pt in 0.5…12, step 0.5
        let penWidth = app.sliders["penWidthSlider"].value as? String ?? ""   // read back what the step snapped to
        retapTool("toolPen", app)
        app.buttons["toolHighlighter"].tap()
        app.buttons["toolHighlighter"].tap()   // opens the highlighter pop-up (T2b)
        app.buttons["highlighterColor_Green"].tap()
        retapTool("toolHighlighter", app)   // closes it (iPad: the bar's widths row gave way to pen presets)
        app.buttons["toolPen"].tap()
        XCTAssertEqual(app.buttons["toolPen"].value as? String, "Blue, \(penWidth)")
        app.buttons["toolPen"].tap()
        XCTAssertEqual(app.buttons["toolPen"].value as? String, "Blue, \(penWidth)")
        shot("Per-tool pen options", app)
        retapTool("toolPen", app)   // closes the pop-up
        app.buttons["toolHighlighter"].tap()
        XCTAssertEqual(app.buttons["toolHighlighter"].value as? String, "Green, 6.4 mm")
    }

    /// At accessibility text sizes the title stays on one line, and it and the choice (a menu there) stay inside the pop-up.
    func testPopupsFitAtAccessibilityTextSize() {
        let app = launchApp(Seed.demoNoPages + ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"], canvasTimeout: 10)
        for (tool, title, choice) in [("toolPen", "Pen", "penType_fountain"), ("toolHighlighter", "Highlighter", "highlighterMode_freehand"),
                                      ("toolEraser", "Eraser", "eraserMode_stroke"), ("toolLasso", "Lasso", "lassoFreehand")] {
            let button = app.buttons[tool]
            if !button.isSelected { button.tap() }
            button.tap()
            let popup = app.popovers.firstMatch
            XCTAssertTrue(popup.appears(timeout: 5), title)
            waitStill(popup)
            shot("\(title) options large text")
            let menu = popup.buttons[choice].firstMatch
            XCTAssertTrue(menu.exists, title)
            for element in [popup.staticTexts[title].firstMatch, menu] {
                XCTAssertTrue(popup.frame.contains(element.frame), "\(title): \(element.frame) in \(popup.frame)")
            }
            XCTAssertLessThan(popup.staticTexts[title].firstMatch.frame.height, 60, "\(title) on one line")
            closePopover(app)
            XCTAssertTrue(waitFor(timeout: 5) { !popup.exists })
        }
    }

    // MARK: Helpers

    /// Closes the open popover by tapping far from it (bottom-leading corner of the canvas): while an iPad
    /// popover is open, its overlay covers the toolbar, so the tool button that opened it is not hittable.
    private func closePopover(_ app: XCUIApplication) {
        app.point(0.03, 0.97).tap()
    }

    /// SwiftUI switches in a popover fail XCTest's hit-point computation (animations are off in UI test
    /// mode); a coordinate tap on the switch works. The switch sits at the element's trailing edge (a labelled
    /// `MSwitchRow` toggle spans the row, and its title does not toggle on iPad), so tap 26 pt in from there.
    private func tapSwitch(_ id: String, _ app: XCUIApplication) {
        let toggle = app.switches[id]
        XCTAssertTrue(toggle.appears(timeout: 5))
        toggle.point(1, 0.5).withOffset(CGVector(dx: -26, dy: 0)).tap()
    }
}
