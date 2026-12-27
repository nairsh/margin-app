import XCTest

/// Phase 5 (P8a): the N10 "…" document menu and the N9 Customize toolbar sheet (Figma).
/// Regular-width iPad: the "…" button opens the N10 popover (header, command groups, Pages and Zoom segments), the
/// Zoom segment changes the editor zoom, and "Customize Toolbar…" opens the N9 sheet where tools can be hidden, added,
/// reordered (VoiceOver Move Down) and reset; the toolbar follows the saved layout.
@MainActor
final class DocumentMenuUITests: XCTestCase {
    private func launch(extra: [String] = []) -> XCUIApplication {
        useLandscape()
        return launchApp(Seed.demoNoPages + extra)
    }

    func testDocumentMoreMenuHeaderGroupsAndZoomSegment() {
        useLandscape()
        let app = launch()
        let more = app.buttons["editorMoreButton"]
        XCTAssertEqual(more.label, "More options")
        XCTAssertGreaterThanOrEqual(more.frame.height, 44, "44 pt hit target")
        more.tap()
        let menu = app.element("documentMoreMenu")
        XCTAssertTrue(menu.appears(timeout: 5), "N10 popover")
        // Figma N10: 300 pt wide, a real popover (not collapsed to its arrow) placed under the toolbar.
        XCTAssertEqual(menu.frame.width, 300, accuracy: 1)
        XCTAssertGreaterThan(menu.frame.height, 400, "menu height \(menu.frame.height)")
        XCTAssertGreaterThanOrEqual(menu.frame.minY, 73 - 1, "below the toolbar")
        XCTAssertTrue(app.popovers.firstMatch.frame.height > 400, "popover frame \(app.popovers.firstMatch.frame)")
        shot("w3-l2-n10-document-menu", app)
        // Header: title and pages · edited are one VoiceOver element.
        let header = app.element("documentMoreHeader")
        XCTAssertTrue(header.appears(timeout: 3))
        XCTAssertTrue(header.label.contains("Welcome to Margin"), "header: \(header.label)")
        XCTAssertTrue(header.label.contains("page"), "header: \(header.label)")
        XCTAssertTrue(header.label.contains("Edited"), "header: \(header.label)")
        XCTAssertFalse(header.label.localizedCaseInsensitiveContains("sync"), "header: \(header.label)")
        XCTAssertEqual(app.buttons["notebookFoldersButton"].label, "Move…")
        let template = app.buttons["command.document.pageTemplate"]
        XCTAssertEqual(template.label, "Page Template…")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] 'Page template'")).count, 1)
        let bookmarks = app.buttons["bookmarksButton"]
        XCTAssertEqual(bookmarks.label, "Bookmarks")
        XCTAssertNotEqual(bookmarks.value as? String, "0", "no count when there is nothing to count")
        let share = app.buttons["command.document.share"]
        XCTAssertEqual(share.label, "Share…")
        let orderedRows: [XCUIElement] = [
            app.buttons["command.document.rename"], app.buttons["notebookFoldersButton"],
            app.buttons["notebookAlsoShowButton"],
            app.buttons["command.document.duplicate"], app.buttons["command.document.favorite"],
            app.popovers.staticTexts["Zoom"].firstMatch,
            template, bookmarks, app.buttons["exportMenuButton"], share,
            app.buttons["command.document.print"], app.buttons["command.document.info"],
            app.buttons["command.document.moveToRecentlyDeleted"], app.buttons["customizeToolbarMenuItem"],
            app.buttons["sharePageAsImageButton"]
        ]
        for (previous, next) in zip(orderedRows, orderedRows.dropFirst()) {
            XCTAssertTrue(previous.exists && next.exists)
            XCTAssertLessThan(previous.frame.minY, next.frame.minY, "\(previous.label) before \(next.label)")
        }
        // No placeholder Pages (Paged / Continuous) row.
        XCTAssertFalse(app.buttons["Continuous"].exists)
        // Zoom: Fit width / Fit page.
        XCTAssertTrue(app.buttons["Fit width"].firstMatch.exists)
        XCTAssertTrue(app.buttons["Fit page"].firstMatch.isEnabled)
        // Existing page actions stay in the menu (the old system menu's items).
        XCTAssertTrue(app.buttons["bookmarkPageButton"].exists)
        XCTAssertTrue(app.buttons["zoomMenu"].exists)

        // Zoom: Fit page changes the editor zoom (the pill shows the percentage), Fit width returns to 100 %.
        // The pill's "· 100 %" button appears while zoomed; it reads "Fit page" because it fits again.
        let zoomValue = app.buttons["fitWidthButton"]
        app.popovers.buttons["Fit page"].firstMatch.tap()
        XCTAssertTrue(wait("exists == false", menu), "the menu closes after a zoom choice")
        XCTAssertTrue(waitFor { zoomValue.exists && zoomValue.value as? String != "100%" }, "fit page changes zoom: \(String(describing: zoomValue.value))")
        shot("5 N10 fit page zoom", app)
        app.buttons["editorMoreButton"].tap()
        XCTAssertTrue(menu.appears(timeout: 5))
        app.popovers.buttons["Fit width"].firstMatch.tap()
        XCTAssertTrue(wait("exists == false", menu))
        XCTAssertTrue(waitFor { zoomValue.value as? String == "100%" || !zoomValue.exists }, "fit width returns to 100 %")
    }

    /// THE-146: the title menu is the app's own menu, as the "…" one: a submenu opens in the same card, and a tap outside
    /// closes it.
    func testTitleMenuIsTheAppsOwnMenu() {
        let app = launch()
        app.buttons["documentTitleMenu"].tap()
        let menu = app.element("menuPanel")
        XCTAssertTrue(menu.appears(timeout: 5), "the shared menu, not a system one")
        XCTAssertTrue(app.windows.firstMatch.frame.contains(menu.frame), "on screen: \(menu.frame)")
        shot("title menu", app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 5), "a tap outside closes it")

        tapMoreItem("insertMenu", app)
        let back = app.buttons["menuBack"], pdf = app.buttons["insertPDFButton"]
        XCTAssertTrue(pdf.appears(timeout: 5) && back.exists, "the submenu's rows")
        shot("submenu", app)
        back.tap()
        XCTAssertTrue(pdf.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["bookmarksButton"].appears(timeout: 5), "back at the menu's own rows")
        // Closing it first, or the file picker can't open.
        let insert = app.buttons["insertMenu"]
        revealDocumentItem(insert, app)
        insert.tap()
        pdf.waitAndTap()
        XCTAssertTrue(app.element("documentMoreMenu").waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.button(where: "label == 'Cancel' OR label == 'Close'").appears(timeout: 15), "the file picker")
        shot("file picker", app)
    }

    /// THE-146: menus round their corners by 10 pt, not by the system popover's 34. Upright, because a landscape
    /// screenshot isn't aligned with the window.
    func testMenusHaveTheSmallCorner() {
        let app = launchApp(Seed.demoNoPages, dark: true)
        app.buttons["documentTitleMenu"].tap()
        let menu = app.element("menuPanel")
        XCTAssertTrue(menu.appears(timeout: 5))
        waitStill(menu)
        shot("title menu dark", app)
        // The menu's list starts 6 pt below the card's top edge. 3 pt in and 9 pt down is on the card with a small corner only.
        let corner = CGPoint(x: menu.frame.minX + 3, y: menu.frame.minY + 3), side = CGPoint(x: corner.x, y: corner.y + 31)
        let found = colours(at: [corner, side], app)
        guard found.count == 2 else { return XCTFail("no screenshot") }
        for (a, b) in zip(found[0], found[1]) { XCTAssertEqual(Double(a), Double(b), accuracy: 4, "corner and side: \(found)") }
    }

    private func colours(at points: [CGPoint], _ app: XCUIApplication) -> [[UInt8]] {
        guard let image = app.screenshot().image.cgImage else { return [] }
        let scale = CGFloat(image.width) / app.windows.firstMatch.frame.width
        return points.compactMap { point in
            var pixel = [UInt8](repeating: 0, count: 4)
            guard let part = image.cropping(to: CGRect(x: (point.x * scale).rounded(), y: (point.y * scale).rounded(), width: 1, height: 1)),
                  let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.draw(part, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return pixel
        }
    }

    /// THE-135: Document Info and Print from the "…" menu.
    func testDocumentInfoAndPrint() {
        let app = launch()
        tapMoreItem("command.document.info", app)
        let info = app.element("documentInfoSheet")
        XCTAssertTrue(info.appears(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Welcome to Margin'")).firstMatch.exists)
        shot("document info", app)
        app.buttons["documentInfoDone"].tap()
        XCTAssertTrue(wait("exists == false", info))
        tapMoreItem("command.document.print", app)
        // The system's print panel; its title is "Options" or "Print", its button "Print".
        XCTAssertTrue(app.button(where: "label == 'Print'").appears(timeout: 20), "print panel")
        shot("print panel", app)
    }

    func testCustomizeToolbarHideAddReorderReset() {
        let app = launch()
        // Everything is in the toolbar to begin with.
        for id in ["toolPen", "toolHighlighter", "toolEraser", "toolLasso", "toolShapes", "toolText", "insertImageButton"] {
            XCTAssertTrue(app.buttons[id].exists, "\(id) in the default toolbar")
        }
        // Open Customize Toolbar… from the N10 menu.
        app.buttons["editorMoreButton"].tap()
        let customize = app.buttons["customizeToolbarMenuItem"]
        revealDocumentItem(customize, app)
        customize.tap()
        let sheet = app.element("customizeToolbarSheet")
        XCTAssertTrue(sheet.appears(timeout: 5), "N9 sheet")
        XCTAssertTrue(app.buttons["customizeToolbarReset"].exists)
        XCTAssertTrue(app.buttons["customizeToolbarDone"].exists)
        shot("5 N9 customize toolbar", app)
        // Tools with no feature behind them are not offered.
        XCTAssertFalse(app.element("toolbarTile_ruler").exists)
        XCTAssertFalse(app.element("toolbarTile_selectText").exists)

        // Remove Text from the toolbar (its red – button).
        app.buttons["toolbarTile_remove_text"].waitAndTap(timeout: 3)
        XCTAssertTrue(wait("exists == true", app.buttons["toolbarTile_add_text"]), "Text moved to More tools")
        // Add Search (its green + button).
        app.buttons["toolbarTile_add_search"].tap()
        XCTAssertTrue(wait("exists == true", app.buttons["toolbarTile_remove_search"]), "Search moved into the toolbar")
        // Reorder: drag the Highlighter tile onto the Eraser tile, so Eraser comes before Highlighter. (The same move
        // is the tile's VoiceOver "Move Down" action, in `CustomizeToolbarSheet`.)
        if !app.buttons["toolbarTile_remove_highlighter"].isHittable { sheet.scrollViews.firstMatch.swipeDown() }
        let highlighter = app.element("toolbarTile_highlighter"), eraserTile = app.element("toolbarTile_eraser")
        // A slow drag with a hold, so the sheet's scroll view doesn't take the gesture and the drop registers.
        highlighter.press(forDuration: 1.0, thenDragTo: eraserTile, withVelocity: .slow, thenHoldForDuration: 0.6)
        shot("5 N9 after edits", app)
        // Done: the toolbar follows the layout.
        app.buttons["customizeToolbarDone"].tap()
        XCTAssertTrue(wait("exists == false", sheet))
        XCTAssertFalse(app.buttons["toolText"].exists, "Text is hidden")
        XCTAssertTrue(app.buttons["notebookSearchButton"].appears(timeout: 5), "Search is shown")
        let eraserX = app.buttons["toolEraser"].frame.minX, highlighterX = app.buttons["toolHighlighter"].frame.minX
        XCTAssertLessThan(eraserX, highlighterX, "Highlighter moved after Eraser: eraser \(eraserX), highlighter \(highlighterX)")
        shot("5 toolbar after customize", app)
        // Reset restores the default layout.
        app.buttons["editorMoreButton"].tap()
        revealDocumentItem(customize, app)
        customize.tap()
        XCTAssertTrue(sheet.appears(timeout: 5))
        app.buttons["customizeToolbarReset"].tap()
        XCTAssertTrue(wait("exists == true", app.buttons["toolbarTile_remove_text"]))
        app.buttons["customizeToolbarDone"].tap()
        XCTAssertTrue(wait("exists == false", sheet))
        XCTAssertTrue(app.buttons["toolText"].appears(timeout: 5), "Text is back")
        XCTAssertFalse(app.buttons["notebookSearchButton"].exists, "Search is back in More tools")
        XCTAssertLessThan(app.buttons["toolHighlighter"].frame.minX, app.buttons["toolEraser"].frame.minX, "default order restored")
    }

    func testLandscapeToolbarPresetsFocusAndCustomize() {
        let app = launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(waitFor { window.frame.width >= 1150 }, "Needs the full-width landscape iPad window")
        let pen = app.buttons["toolPen"]
        let preset = app.buttons["toolbarPenPreset_1"]
        XCTAssertTrue(preset.appears(timeout: 5) && preset.isHittable)
        XCTAssertTrue(app.buttons["toolbarPenPresetAdd"].isHittable)
        shot("w3-l1-R1a-after")
        preset.tap()
        XCTAssertTrue(preset.isSelected)
        let applied = (preset.label.components(separatedBy: ", ").last ?? "")
        XCTAssertTrue((pen.value as? String)?.hasSuffix(applied) == true)
        XCTAssertTrue((pen.value as? String)?.hasPrefix(preset.label.components(separatedBy: " ").first ?? "") == true)

        let focus = app.buttons["toolbarFocusModeButton"]
        XCTAssertTrue(focus.isHittable)
        focus.tap()
        XCTAssertTrue(app.otherElements["focusModeOverlay"].firstMatch.appears(timeout: 5))
    }

    func testLandscapeCustomizeSheetWidthAndPresetSwitch() {
        let app = launch()
        XCTAssertTrue(waitFor { app.windows.firstMatch.frame.width >= 1150 })
        app.buttons["editorMoreButton"].tap()
        app.buttons["customizeToolbarMenuItem"].waitAndTap()
        let sheet = app.element("customizeToolbarSheet")
        XCTAssertTrue(sheet.appears(timeout: 5))
        // The id sits on MSheet's content, inside its 24 pt side padding: 720 pt sheet = 672 pt content.
        XCTAssertEqual(sheet.frame.width + 48, 720, accuracy: 1)
        let firstY = app.buttons["toolbarTile_remove_pen"].frame.midY
        for tool in ["highlighter", "eraser", "lasso", "shapes", "text", "image"] {
            let tile = app.buttons["toolbarTile_remove_\(tool)"]
            XCTAssertTrue(tile.isHittable)
            XCTAssertEqual(tile.frame.midY, firstY, accuracy: 1)
        }
        shot("w3-l1-N9-after")
        let toggle = sheet.switches["toolbarShowPenPresets"]
        XCTAssertEqual(toggle.value as? String, "1")
        toggle.tap()
        app.buttons["customizeToolbarDone"].tap()
        XCTAssertTrue(wait("exists == false", sheet))
        XCTAssertFalse(app.buttons["toolbarPenPreset_0"].exists)
        XCTAssertFalse(app.buttons["penPresetsButton"].exists)
    }

    func testLandscapeEditorWithTabs() {
        let app = launch(extra: ["-MarginTabsFixture", "YES"])
        XCTAssertTrue(waitFor { app.windows.firstMatch.frame.width >= 1150 })
        let tabs = app.element("documentTabs")
        XCTAssertTrue(tabs.appears(timeout: 5))
        // Figma R1: a 40 pt row. Its accessibility frame is the union of the 36 pt tabs inside, so allow 36–40.
        XCTAssertTrue((35...41).contains(tabs.frame.height), "tab row \(tabs.frame.height)")
        XCTAssertTrue(app.buttons["toolbarFocusModeButton"].isHittable)
        shot("w3-l1-R1-after")
    }

    func testLandscapeToolbarAt1032Points() {
        let app = launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(waitFor { window.frame.width >= 1150 })
        addTeardownBlock { @MainActor in self.restoreFullScreen(app) }
        let edge = window.point(0.992, 0.994)
        let delta = CGVector(dx: (1032 - window.frame.width) / 2, dy: -70)
        edge.press(forDuration: 0.1, thenDragTo: edge.withOffset(delta), withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(waitFor { abs(window.frame.width - 1032) < 32 }, "Window: \(window.frame)")
        for id in ["toolPen", "editorMoreButton", "toolbarFocusModeButton", "penPresetsButton"] {
            XCTAssertTrue(app.buttons[id].isHittable, id)
        }
        shot("w3-l1-R1a-1032")
    }
}

/// The editor's title and "…" menu stay reachable in a portrait window and at 660 pt, where Customize Toolbar still
/// fits. A separate class keeps its window size out of others; teardown restores it.
@MainActor
final class EditorWidthUITests: XCTestCase {
    func testResponsiveTitleAndOverflow() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-MarginUITestReset", "YES"] + Seed.demoNoPages
        for (state, target) in [("portrait", CGFloat(834)), ("660", CGFloat(660))] {
            app.launch()
            let window = app.windows.firstMatch
            let title = app.buttons["documentTitleMenu"]
            XCTAssertTrue(title.appears(timeout: 15))
            if state == "portrait" {
                addTeardownBlock { @MainActor in self.restoreFullScreen(app) }
            }
            // The iPad resizes a centred portrait window equally on both sides. On a busy Mac the window can stop short of
            // where the drag ended: drag again from there.
            for _ in 0..<4 where abs(window.frame.width - target) > 24 {
                let edge = window.point(0.992, 0.994)
                let delta = CGVector(dx: (target - window.frame.width) / 2, dy: window.frame.height > 1300 ? -110 : 0)
                edge.press(forDuration: 0.1, thenDragTo: edge.withOffset(delta), withVelocity: .slow, thenHoldForDuration: 0.3)
                _ = waitFor(timeout: 5) { abs(window.frame.width - target) < 32 }
                waitStill(window)
            }
            XCTAssertLessThan(abs(window.frame.width - target), 32, "\(window.frame)")
            XCTAssertTrue(title.appears(timeout: 8) && title.isHittable)
            let more = app.buttons["editorMoreButton"]
            XCTAssertTrue(more.isHittable)
            let sidebarButton = app.buttons["toggleSidebarButton"].firstMatch
            XCTAssertTrue(sidebarButton.isHittable)
            if #available(iOS 26, *) {
                XCTAssertGreaterThan(sidebarButton.frame.minX - window.frame.minX, 70, "clear of the window's own buttons")
            }
            shot("p7c-\(state)-editor")
            more.tap()
            let pages = app.buttons["pageSidebarButton"].firstMatch
            XCTAssertTrue(pages.appears(timeout: 5))
            shot("p7c-\(state)-overflow")
            if state == "660" {
                app.buttons["customizeToolbarMenuItem"].waitAndTap()
                let sheet = app.element("customizeToolbarSheet")
                XCTAssertTrue(sheet.appears(timeout: 5))
                XCTAssertLessThanOrEqual(sheet.frame.width, window.frame.width + 1)
                XCTAssertTrue(app.switches["toolbarShowPenPresets"].isHittable)
                shot("w3-l1-N9-660")
                app.buttons["customizeToolbarDone"].tap()
            } else {
                window.point(0.15, 0.65).tap()
            }
            tapHome(app)
            XCTAssertTrue(app.buttons["customizeHomeButton"].appears(timeout: 8))
            shot("p7c-\(state)-home")
        }
        // At 660 pt the library's sidebar opens over the page, from the window's edge.
        app.buttons["toggleSidebarButton"].firstMatch.tap()
        let sidebar = app.element("workspaceSidebar"), window = app.windows.firstMatch
        XCTAssertTrue(sidebar.appears(timeout: 5))
        waitStill(sidebar)
        shot("p7c-660-home-sidebar")
        XCTAssertLessThan(sidebar.frame.minX - window.frame.minX, 20, "\(sidebar.frame) in \(window.frame)")
    }
}
