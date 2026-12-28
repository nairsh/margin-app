import XCTest

/// Phase 6: split view (N12 `136:40723`, M5 `129:2970`). Two documents side by side under one paired split
/// tab, a PaneHeader per side (V3.5/PaneHeader `117:1059`) and a divider with a grip. The active side is
/// the active pane (header value "active pane"), not the other one; tapping the other pane's header makes
/// it active; the split menu swaps sides and closes one side.
@MainActor
final class SplitViewUITests: XCTestCase {
    private func header(_ app: XCUIApplication, _ side: String) -> XCUIElement {
        app.otherElements["paneHeader_\(side)"].firstMatch
    }

    /// Open in Split from an inactive tab's context menu: both headers exist, right is active. Then tap the
    /// left header to make it active, swap sides from the split menu, and close the right side.
    func testOpenInSplitFromTheTabMenuThenSwapAndClose() {
        let app = launchApp(Seed.tabs)
        // "Chemistry" is an inactive tab (`Seed.tabs`; the demo notebook is active). Its long-press menu offers
        // Open in Split, which pairs it with the active document. The newly opened document is the right pane
        // and becomes the active one (as in V2, frame M5's right PDF/notes pane stays active).
        let tab = app.documentTab("Chemistry")
        XCTAssertTrue(tab.appears(timeout: 8))
        tab.press(forDuration: 1)
        tapMenuItem("Open in Split", app)

        XCTAssertTrue(header(app, "left").appears(timeout: 8))
        XCTAssertTrue(header(app, "right").exists)
        XCTAssertTrue(app.otherElements["splitDivider"].firstMatch.exists)
        XCTAssertTrue(app.otherElements["splitTab"].exists)
        XCTAssertEqual(header(app, "right").value as? String, "active pane")
        XCTAssertEqual(header(app, "left").value as? String, "inactive pane")
        XCTAssertEqual(header(app, "right").label, "Chemistry, Notebook, active pane")
        shot("p6b split open from tab menu", app)

        // N12: one toolbar over both panes. It works on the right side, also with the buttons over the left pane.
        let bars = app.otherElements.matching(identifier: "editorToolbar")
        XCTAssertEqual(bars.count, 1)
        XCTAssertEqual(bars.firstMatch.frame.width, app.windows.firstMatch.frame.width, accuracy: 2)
        let eraser = app.buttons["toolEraser"]
        XCTAssertLessThan(app.buttons["libraryHomeButton"].frame.maxX, header(app, "right").frame.minX)
        XCTAssertTrue(app.buttons["libraryHomeButton"].isHittable)
        XCTAssertTrue(app.buttons["toolPen"].isSelected)

        // Tap the left pane's header: it becomes the active pane, the right becomes inactive.
        header(app, "left").tap()
        XCTAssertTrue(wait("value == 'active pane'", header(app, "left")))
        XCTAssertEqual(header(app, "right").value as? String, "inactive pane")
        XCTAssertEqual(bars.count, 1)
        eraser.tap()
        XCTAssertTrue(wait("selected == true", eraser))
        XCTAssertEqual(header(app, "left").value as? String, "active pane", "using the toolbar keeps the side")
        shot("p6b left pane active", app)

        // Writing on the other side moves the toolbar there: its Undo takes that stroke back.
        let rightPage = app.otherElements.matching(identifier: "pageCanvas").allElementsBoundByIndex.first { $0.frame.minX > header(app, "left").frame.maxX }
        if let page = rightPage {
            page.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.4)).press(forDuration: 0.05,
                thenDragTo: page.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)))
            XCTAssertTrue(wait("value == 'active pane'", header(app, "right")), "drawing makes the side active")
            XCTAssertFalse(eraser.isSelected, "each side keeps its own tool")
            XCTAssertTrue(wait("enabled == true", app.buttons["undoButton"]))
            app.buttons["undoButton"].tap()
            XCTAssertTrue(wait("enabled == false", app.buttons["undoButton"]))
            header(app, "left").tap()
            XCTAssertTrue(wait("value == 'active pane'", header(app, "left")))
        } else { XCTFail("no page on the right side") }

        // Swap sides from the split menu on the paired tab: the same document stays active on the other side.
        let menu = app.buttons["splitTabMenuButton"]
        menu.waitAndTap()
        tapMenuItem("Swap Sides", app)
        XCTAssertTrue(wait("value == 'active pane' AND label BEGINSWITH 'Welcome to Margin'", header(app, "right")),
                      "after swap the active document moved to the right")
        XCTAssertEqual(header(app, "left").value as? String, "inactive pane")
        XCTAssertTrue(header(app, "left").label.hasPrefix("Chemistry"))
        shot("p6b after swap", app)

        // Close the right side: the left document (Chemistry) stays open full width; the split editor goes.
        menu.tap()
        tapMenuItem("Close Right Side", app)
        XCTAssertTrue(wait("exists == false", app.otherElements["splitDivider"].firstMatch))
        XCTAssertTrue(app.pageCanvas.appears(timeout: 8))
        XCTAssertFalse(header(app, "right").exists)
        shot("p6b one side closed", app)
    }

    /// The tab row's "+" beside two open sides makes a notebook, which opens like any other tab.
    func testPlusBesideASplitMakesANotebook() {
        let app = launchApp(Seed.tabs)
        let tab = app.documentTab("Chemistry")
        XCTAssertTrue(tab.appears(timeout: 8))
        tab.press(forDuration: 1)
        tapMenuItem("Open in Split", app)
        XCTAssertTrue(header(app, "right").appears(timeout: 8))
        app.buttons["newTabButton"].waitAndTap()
        XCTAssertTrue(app.button(where: "identifier BEGINSWITH 'documentTab_' AND label CONTAINS 'Notebook · '").appears(timeout: 10))
        XCTAssertTrue(app.pageCanvas(where: "value BEGINSWITH '0 elements'").appears(timeout: 10))
        shot("new notebook from split view", app)
    }

    /// Open in Split from a library card's context menu, then drag the divider grip to resize.
    func testOpenInSplitFromCardAndResizeDivider() {
        let app = launchApp(Seed.tabs)
        // Back to the library; the card menu has Open in Split.
        app.buttons["libraryHomeButton"].firstMatch.waitAndTap()
        let card = app.buttons["notebookTile_Chemistry"].firstMatch
        XCTAssertTrue(card.appears(timeout: 8))
        // The library slides in and the context menu animates open: act once each has settled, not mid-move.
        waitStill(card)
        card.press(forDuration: 1)
        tapMenuItem("Open in Split", app)
        XCTAssertTrue(header(app, "left").appears(timeout: 8))
        XCTAssertTrue(header(app, "right").exists)
        let divider = app.otherElements["splitDivider"].firstMatch
        XCTAssertTrue(divider.exists)
        waitStill(divider)
        waitStill(header(app, "left"))
        let before = header(app, "left").frame.midX
        // Drag the grip 120 pt to the right: the left pane widens.
        let start = divider.point(0.5, 0.5)
        let end = start.withOffset(CGVector(dx: 120, dy: 0))
        start.press(forDuration: 0.05, thenDragTo: end)
        XCTAssertTrue(waitFor { self.header(app, "left").frame.midX >= before + 60 }, "\(header(app, "left").frame.midX) vs \(before)")
        shot("p6b divider dragged", app)
    }

    /// Each side has its own "×". The divider's grip opens the split menu, and a double tap makes both sides equal.
    func testDividerMenuFocusModeAndClosingOneSide() {
        let app = launchApp(Seed.tabs)
        let tab = app.documentTab("Chemistry")
        XCTAssertTrue(tab.appears(timeout: 8))
        tab.press(forDuration: 1)
        tapMenuItem("Open in Split", app)
        XCTAssertTrue(header(app, "right").appears(timeout: 8))
        XCTAssertFalse(app.buttons["documentTitleMenu"].exists, "the side's header has the name")
        let divider = app.otherElements["splitDivider"].firstMatch
        waitStill(divider)
        let start = divider.point(0.5, 0.5)
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -120, dy: 0)))
        XCTAssertTrue(waitFor { divider.value as? String != "50 percent" })
        waitStill(divider)
        divider.point(0.5, 0.5).tap()
        tapMenuItem("50 / 50", app)
        XCTAssertTrue(wait("value == '50 percent'", divider))
        shot("split even", app)

        // Focus Mode shows the active side alone; leaving it brings the split back.
        app.buttons["toolbarFocusModeButton"].waitAndTap()
        XCTAssertTrue(app.element("focusModeOverlay").appears(timeout: 5))
        XCTAssertFalse(divider.exists)
        shot("focus from split", app)
        app.buttons["exitFocusModeButton"].waitAndTap()
        XCTAssertTrue(divider.appears(timeout: 8))
        XCTAssertEqual(header(app, "right").value as? String, "active pane")
        XCTAssertTrue(header(app, "right").label.hasPrefix("Chemistry"))

        let close = app.buttons["closeSplitTab_right"]
        XCTAssertEqual(close.label, "Close Chemistry")
        close.tap()
        XCTAssertTrue(wait("exists == false", divider))
        XCTAssertTrue(app.pageCanvas.appears(timeout: 8))
        XCTAssertFalse(app.documentTab("Chemistry").exists, "its tab closed, and only its")
        shot("right side closed", app)
    }

    /// The document that stays on screen stays on its page, however the split comes and goes.
    func testFocusModeAndClosingASideKeepThePage() {
        let app = launchApp(Seed.tabs)
        let page = app.staticTexts.matching(NSPredicate(format: "identifier == 'currentPageLabel' AND label ENDSWITH 'of 3'")).firstMatch
        app.buttons["pageThumbnail2"].waitAndTap()
        XCTAssertTrue(wait("label == 'Page 2 of 3'", page))
        app.documentTab("Chemistry").press(forDuration: 1)
        tapMenuItem("Open in Split", app)
        XCTAssertTrue(header(app, "left").appears(timeout: 8))
        let kept = wait("label == 'Page 2 of 3'", page)
        shot("split on page 2", app)
        XCTAssertTrue(kept, "opening the split")
        header(app, "left").tap()
        XCTAssertTrue(wait("value == 'active pane'", header(app, "left")))

        app.buttons["toolbarFocusModeButton"].waitAndTap()
        XCTAssertTrue(app.element("focusModeOverlay").appears(timeout: 5))
        XCTAssertTrue(wait("label == 'Page 2 of 3'", page), "entering Focus Mode")
        shot("focus on page 2", app)
        app.buttons["exitFocusModeButton"].waitAndTap()
        XCTAssertTrue(app.otherElements["splitDivider"].firstMatch.appears(timeout: 8))
        XCTAssertTrue(wait("label == 'Page 2 of 3'", page), "leaving Focus Mode")

        app.buttons["closeSplitTab_right"].waitAndTap()
        XCTAssertTrue(wait("exists == false", app.otherElements["splitDivider"].firstMatch))
        XCTAssertTrue(wait("label == 'Page 2 of 3'", page), "closing the other side")
    }

    func testReopeningLeftDocumentMovesSelectionShortcutsWithFocus() {
        let app = launchApp(["-MarginScreenshotState", "editor-split", "-MarginReopenLeftPane", "YES"], canvasTimeout: nil)
        XCTAssertTrue(header(app, "left").appears(timeout: 15))
        XCTAssertEqual(header(app, "left").value as? String, "active pane")
        let owners = app.otherElements.matching(identifier: "selectionShortcutOwner")
        XCTAssertEqual(owners.count, 1)
        XCTAssertTrue(owners.firstMatch.label.hasPrefix("Margin Reference"))
        header(app, "right").tap()
        XCTAssertTrue(wait("label BEGINSWITH 'Chemistry Notes'", owners.firstMatch))
        XCTAssertEqual(owners.count, 1)
    }
}
