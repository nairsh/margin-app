import XCTest

/// Phase 5c: N4a page strip (from the page pill), N4b all pages, T5 Manage pages and B11 reorder without dragging
/// (Figma). Page order is read from `pageOrderProbe` (page ids), so moves are checked by page.
@MainActor
final class PageNavigatorUITests: XCTestCase {
    private func launch(pdf: Bool = false) -> XCUIApplication {
        useLandscape()
        return launchApp(Seed.demoNoPages + (pdf ? ["-MarginTestPDFPages", "500"] : []), canvasTimeout: 10)
    }

    func testStripAllPagesReorderDuplicateDeleteAndUndo() {
        let app = launch()
        // N4a: the pill opens the strip.
        let canvas = app.pageCanvas
        let canvasWidth = canvas.frame.width
        app.staticTexts["currentPageLabel"].firstMatch.tap()
        let strip = app.element("pageNavigator")
        XCTAssertTrue(strip.appears(timeout: 5))
        XCTAssertTrue(app.buttons["stripPage_1"].exists)
        XCTAssertEqual(canvas.frame.width, canvasWidth, accuracy: 1)
        XCTAssertEqual(strip.frame.midX, app.windows.firstMatch.frame.midX, accuracy: 2)
        app.buttons["stripPage_1"].press(forDuration: 1)
        XCTAssertTrue(app.buttons["pageAction_duplicate"].appears(timeout: 5))
        app.point(0.9, 0.6).tap()
        XCTAssertTrue(wait("exists == false", app.buttons["pageAction_duplicate"]))
        if !strip.exists { app.staticTexts["currentPageLabel"].firstMatch.tap() }
        // Use three pages for the reference layout, then return to page one.
        for _ in 0..<max(0, 3 - pageCount(app)) { app.buttons["stripAddPage"].tap() }
        XCTAssertTrue(wait("label ENDSWITH %@", app.staticTexts["pageStripTitle"], "of 3"))
        app.buttons["stripPage_1"].tap()
        XCTAssertTrue(wait("label == %@", app.staticTexts["pageStripTitle"], "Page 1 of 3"))
        XCTAssertTrue(app.buttons["stripPage_1"].isSelected)
        shot("w3-l4-n4a-strip", app)

        // N4b: Show all.
        app.buttons["showAllPagesButton"].tap()
        XCTAssertTrue(app.element("allPages").appears(timeout: 5))
        XCTAssertFalse(strip.exists)
        let start = order(app)
        let n = start.count
        XCTAssertEqual(app.staticTexts["allPagesCount"].label, "\(n) pages")
        XCTAssertFalse(app.buttons["layoutContinuous"].exists, "no placeholder layout switch")
        shot("w3-l4-n4b-all-pages", app)

        // B11: the long-press menu moves page 1 after page 2, then "Move to Page…" sends it to the end.
        app.buttons["pageThumb_1"].press(forDuration: 1.0)
        XCTAssertTrue(app.buttons["Move After Page 2"].appears(timeout: 5))
        XCTAssertFalse(app.buttons["Move Before Page 0"].exists)

        app.buttons["Move After Page 2"].tap()
        XCTAssertTrue(waitForOrder([start[1], start[0]] + Array(start[2...]), app))
        app.buttons["pageThumb_1"].press(forDuration: 1.0)
        app.buttons["Move to Page…"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.appears(timeout: 5))
        // Return confirms: on the iOS 27 simulator a synthesized tap on an alert button whose text field has
        // keyboard focus is ignored, so the Move button can't be tapped here (it works by hand).
        field.typeText("\(n)\n")
        XCTAssertTrue(wait("exists == false", app.alerts.firstMatch), "the Move to Page alert stayed open")
        let afterMoves = [start[0]] + Array(start[2...]) + [start[1]]
        XCTAssertTrue(waitForOrder(afterMoves, app))

        // T5: select two pages, duplicate (each copy after its original, one step).
        app.buttons["managePagesSelect"].tap()
        app.buttons["pageThumb_1"].tap()
        app.buttons["pageThumb_2"].tap()
        XCTAssertEqual(app.staticTexts["allPagesSelectionCount"].label, "2 selected")
        XCTAssertTrue(app.buttons["pageThumb_1"].isSelected)
        XCTAssertTrue(app.buttons["actionBar_copyTo"].isHittable && app.buttons["actionBar_moveTo"].isHittable)
        app.buttons["pageThumb_1"].tap()
        XCTAssertEqual(app.staticTexts["allPagesSelectionCount"].label, "1 selected")
        shot("w3-l4-t5-manage-pages", app)
        app.buttons["pageThumb_2"].press(forDuration: 1)
        XCTAssertTrue(app.buttons["Move Before Page 1"].appears(timeout: 5))
        shot("w3-l4-b11-reorder", app)
        app.point(0.9, 0.7).tap()
        XCTAssertTrue(wait("exists == false", app.buttons["Move Before Page 1"]))
        app.buttons["pageThumb_1"].tap()
        app.buttons["actionBar_duplicate"].tap()
        XCTAssertTrue(wait("label == %@", app.staticTexts["allPagesCount"], "\(n + 2) pages"))
        let duplicated = order(app)
        XCTAssertEqual(duplicated[0], afterMoves[0])
        XCTAssertEqual(duplicated[2], afterMoves[1])
        XCTAssertEqual(Array(duplicated[4...]), Array(afterMoves[2...]))

        // Delete the two selected originals: confirm, then Undo brings both back in place.
        app.buttons["actionBar_delete"].tap()
        XCTAssertTrue(app.alerts.buttons["confirmDeletePages"].firstMatch.appears(timeout: 5))
        tapAlertButton("confirmDeletePages", app)
        XCTAssertTrue(wait("label == %@", app.staticTexts["allPagesCount"], "\(n) pages"))
        XCTAssertFalse(order(app).contains(afterMoves[0]))
        XCTAssertFalse(order(app).contains(afterMoves[1]))
        app.buttons["allPagesUndoButton"].waitAndTap()
        XCTAssertTrue(waitForOrder(duplicated, app))

        // Deleting ended the selection: Done goes back to the page.
        XCTAssertFalse(app.buttons["allPagesSelectDone"].exists)
        app.buttons["allPagesDone"].tap()
        XCTAssertTrue(app.pageCanvas.appears(timeout: 5))
        XCTAssertTrue(wait("exists == false", app.element("allPages")))
    }

    /// Deleting another page and Undo, both in All Pages: the page the person was on is still the one they go back to.
    func testUndoInAllPagesKeepsThePageBeingRead() {
        useLandscape()
        let app = launchApp(Seed.tabs + ["-MarginShowPages", "NO"])
        let label = app.staticTexts["currentPageLabel"].firstMatch
        label.tap()
        app.buttons["stripPage_3"].waitAndTap()
        XCTAssertTrue(wait("label == 'Page 3 of 3'", label))
        app.buttons["showAllPagesButton"].waitAndTap()
        app.buttons["managePagesSelect"].waitAndTap()
        app.buttons["allPagesSelectAll"].tap()
        XCTAssertEqual(app.staticTexts["allPagesSelectionCount"].label, "3 selected")
        app.buttons["allPagesSelectAll"].tap()
        XCTAssertEqual(app.staticTexts["allPagesSelectionCount"].label, "0 selected")
        app.buttons["pageThumb_1"].tap()
        app.buttons["actionBar_delete"].tap()
        XCTAssertTrue(app.alerts.staticTexts["You can undo this, or restore it later from Deleted Pages."].appears(timeout: 5))
        tapAlertButton("confirmDeletePages", app)
        XCTAssertTrue(wait("label == '2 pages'", app.staticTexts["allPagesCount"]))
        app.buttons["allPagesUndoButton"].waitAndTap()
        XCTAssertTrue(wait("label == '3 pages'", app.staticTexts["allPagesCount"]))
        app.buttons["allPagesDone"].tap()
        XCTAssertTrue(app.element("allPages").waitForNonExistence(timeout: 5))
        XCTAssertTrue(wait("label == 'Page 3 of 3'", label), label.label)
    }

    func testFiveHundredPagePDFThumbnailsStayLazyWhenScrolling() {
        let app = launch(pdf: true)
        importTestPDF(app)
        let pill = app.staticTexts["currentPageLabel"].firstMatch
        XCTAssertTrue(wait("label ENDSWITH %@", pill, "of 500"))
        // On a PDF a tap on the pill opens Go to page (B10); the strip is in the pill's menu.
        pill.press(forDuration: 1)
        app.buttons["showPagesButton"].waitAndTap()

        let strip = app.element("pageNavigator")
        XCTAssertTrue(strip.appears(timeout: 5))
        XCTAssertTrue(app.buttons["stripPage_1"].isSelected)
        let first = thumbnailSample(app)
        XCTAssertLessThan(first.requests, 40)
        let one = app.buttons["stripPage_1"].frame
        strip.scrollViews.firstMatch.swipeLeft()
        // A swipe can fling far on a 500-page strip, so check that page 1 moved out rather than which page landed.
        XCTAssertTrue(waitFor { !app.buttons["stripPage_1"].exists || app.buttons["stripPage_1"].frame.maxX < one.minX }, "the strip scrolled")
        XCTAssertTrue(waitFor { self.thumbnailSample(app).requests > first.requests }, "new thumbnails are asked for")

        app.buttons["showAllPagesButton"].tap()
        let all = app.element("allPages")
        XCTAssertTrue(all.appears(timeout: 5))
        XCTAssertEqual(app.staticTexts["allPagesCount"].label, "500 pages")
        let grid = all.scrollViews.firstMatch
        for _ in 0..<3 { grid.swipeUp() }
        XCTAssertFalse(app.buttons["pageThumb_1"].isHittable)
        let scrolled = thumbnailSample(app)
        XCTAssertGreaterThan(scrolled.requests, first.requests)
        XCTAssertLessThan(scrolled.requests, 150)
        XCTAssertGreaterThan(scrolled.memory, 0)
        XCTAssertLessThan(scrolled.memory, 400)
        XCTAssertLessThan(scrolled.memory - first.memory, 100)
        shot("w3-l4-500-page-grid", app)

        app.buttons["allPagesDone"].tap()
        XCTAssertTrue(wait("exists == false", all))
        pill.tap()
        let field = app.textFields["goToPageField"]
        XCTAssertTrue(field.appears(timeout: 5))
        shot("w3-l4-b10-go-to-page", app)
        field.enter("500\n", clearing: (field.value as? String ?? "1").count)
        XCTAssertTrue(wait("label == %@", pill, "Page 500 of 500"))
    }

    private func thumbnailSample(_ app: XCUIApplication) -> (requests: Int, memory: Int) {
        let probe = app.staticTexts["pageThumbnailProbe"].firstMatch
        XCTAssertTrue(probe.appears(timeout: 5))
        let label = probe.label
        print("[page-thumbnails] \(label)")
        let numbers = label.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        return (numbers.first ?? 500, numbers.last ?? 0)
    }

    // MARK: Helpers

    private func pageCount(_ app: XCUIApplication) -> Int {
        Int(app.staticTexts["pageStripTitle"].label.components(separatedBy: " of ").last ?? "") ?? 0
    }

    private func order(_ app: XCUIApplication) -> [String] {
        let probe = app.element("pageOrderProbe")
        if !probe.appears(timeout: 5) { print("TREE-DUMP\n" + app.debugDescription); XCTFail("no pageOrderProbe") }
        return (probe.value as? String ?? "").split(separator: ",").map(String.init)
    }

    /// Taps an alert button at its centre: on the iOS 27 simulator XCUITest computes no hit point for alert buttons
    /// ({-1, -1}), so a plain `tap()` lands nowhere and the alert stays open.
    private func tapAlertButton(_ identifier: String, _ app: XCUIApplication) {
        let button = app.alerts.buttons[identifier].firstMatch
        XCTAssertTrue(button.appears(timeout: 5), "no alert button \(identifier)")
        let frame = button.frame
        app.point(0, 0).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
        XCTAssertTrue(wait("exists == false", button), "the alert stayed open after \(identifier)")
    }

    /// THE-149: in the page sidebar a dragged page lands above the page it is dropped on from its top half, and below it
    /// from its bottom half or the gap under it. The bookmark tells which page it is.
    func testDraggingInThePageSidebarDropsAboveOrBelowTheTarget() {
        useLandscape()
        let app = launchApp(Seed.tabs)   // three pages, with the sidebar open
        let pages = (1...3).map { app.buttons["pageThumbnail\($0)"] }
        XCTAssertTrue(pages[2].appears(timeout: 10))
        tapMoreItem("bookmarkPageButton", app)
        XCTAssertTrue(wait("value CONTAINS 'Bookmarked'", pages[0]))
        waitStill(pages[2])
        pages[0].point(0.5, 0.5).press(forDuration: 0.6, thenDragTo: pages[2].point(0.5, 0.2), withVelocity: .slow, thenHoldForDuration: 0.5)
        XCTAssertTrue(wait("value CONTAINS 'Bookmarked'", pages[1]), "above page 3")
        waitStill(pages[1])
        pages[1].point(0.5, 0.5).press(forDuration: 0.6, thenDragTo: pages[2].point(0.5, 0.98), withVelocity: .slow, thenHoldForDuration: 0.5)   // the frame includes the gaps
        XCTAssertTrue(wait("value CONTAINS 'Bookmarked'", pages[2]), "below the last page")
        // A long press without a drag still opens the page's menu.
        waitStill(pages[0])
        pages[0].press(forDuration: 1)
        XCTAssertTrue(app.buttons["pageAction_duplicate"].appears(timeout: 5), "no page menu")
    }

    func testCompactSidebarAndDarkAppearance() {
        let app = launchApp(Seed.demoNoPages, dark: true, canvasTimeout: 10)
        XCTAssertTrue(app.buttons["toolPen"].isHittable)
        XCTAssertTrue(app.buttons["toolText"].isHittable)
        if app.buttons["pageSidebarButton"].exists { app.buttons["pageSidebarButton"].tap() }
        else { tapMoreItem("pageSidebarButton", app) }
        XCTAssertTrue(app.buttons["pageThumbnail1"].appears(timeout: 5))
        if app.windows.firstMatch.horizontalSizeClass == .regular {
            // The sidebar is on the right, under its button, and the page stays centred in what it leaves free.
            waitStill(app.buttons["pageThumbnail1"])   // the sidebar slides in
            let page = app.pageCanvas.frame, thumb = app.buttons["pageThumbnail1"].frame
            let window = app.windows.firstMatch.frame
            let sidebarEdge = thumb.midX - 109 // sidebar is 218 pt wide, thumbnail centred in it
            XCTAssertEqual(sidebarEdge + 218, window.maxX, accuracy: 6, "sidebar on the right: \(thumb) window \(window)")
            XCTAssertEqual(page.midX, (window.minX + sidebarEdge) / 2, accuracy: 6, "page \(page) window \(window)")
        }
        shot("Page navigation in dark appearance", app)
    }

    private func waitForOrder(_ expected: [String], _ app: XCUIApplication) -> Bool {
        let probe = app.element("pageOrderProbe")
        let done = wait("value == %@", probe, expected.joined(separator: ","))
        if !done {
            add(XCTAttachment(string: "expected \(expected.joined(separator: ","))\nactual   \(probe.value as? String ?? "nil")"))
            add(XCTAttachment(screenshot: app.screenshot()))
        }
        return done
    }
}
