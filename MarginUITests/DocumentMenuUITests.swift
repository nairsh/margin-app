import XCTest

/// The "…" menu (short: three actions and five groups that open in the same card), the Share menu, and the
/// Customize Toolbar sheet, where tools can be hidden, added, reordered (VoiceOver Move Down) and reset.
@MainActor
final class DocumentMenuUITests: XCTestCase {
    private func launch(extra: [String] = []) -> XCUIApplication {
        useLandscape()
        return launchApp(Seed.demoNoPages + extra)
    }

    func testMoreMenuIsShortAndItsGroupsHoldTheRest() {
        useLandscape()
        let app = launch()
        let more = app.buttons["editorMoreButton"]
        XCTAssertEqual(more.label, "More options")
        XCTAssertGreaterThanOrEqual(more.frame.height, 44, "44 pt hit target")
        more.tap()
        let menu = app.element("documentMoreMenu")
        XCTAssertTrue(menu.appears(timeout: 5))
        // 300 pt wide, a real popover (not collapsed to its arrow) placed under the toolbar.
        XCTAssertEqual(menu.frame.width, 300, accuracy: 1)
        XCTAssertGreaterThanOrEqual(menu.frame.minY, 73 - 1, "below the toolbar")
        XCTAssertGreaterThan(app.popovers.firstMatch.frame.height, 300, "popover frame \(app.popovers.firstMatch.frame)")
        waitStill(menu)
        shot("more menu")
        // Header: title and pages · edited are one VoiceOver element.
        let header = app.element("documentMoreHeader")
        XCTAssertTrue(header.appears(timeout: 3))
        XCTAssertTrue(header.label.contains("Welcome to Margin"), "header: \(header.label)")
        XCTAssertTrue(header.label.contains("page"), "header: \(header.label)")
        XCTAssertTrue(header.label.contains("Edited"), "header: \(header.label)")
        XCTAssertFalse(header.label.localizedCaseInsensitiveContains("sync"), "header: \(header.label)")
        // Everything is on screen without scrolling.
        let groups = ["moreInsertGroup", "morePageGroup", "moreNotebookGroup", "moreStudyGroup", "moreViewGroup"]
        for id in ["notebookSearchButton", "bookmarkPageButton", "presentButton"] + groups {
            XCTAssertTrue(app.popovers.buttons[id].firstMatch.isHittable, id)
        }
        // Each group opens in the card, and Back returns.
        let first: KeyValuePairs = ["moreInsertGroup": ["addPageButton", "insertPDFButton"],
                                    "morePageGroup": ["command.document.pageTemplate", "rotateClockwiseButton", "Delete Page"],
                                    "moreNotebookGroup": ["command.document.rename", "notebookFoldersButton", "bookmarksButton", "command.document.info"],
                                    "moreStudyGroup": ["flashcardsButton", "recordingsMenuButton"],
                                    "moreViewGroup": ["zoomMenu", "customizeToolbarMenuItem"]]
        let back = app.buttons["menuBack"]
        for (group, items) in first {
            app.buttons[group].tap()
            XCTAssertTrue(back.appears(timeout: 5), group)
            for id in items { XCTAssertTrue(app.popovers.buttons[id].firstMatch.exists, "\(id) in \(group)") }
            waitStill(menu)
            shot("more menu \(group)")
            back.tap()
            XCTAssertTrue(back.waitForNonExistence(timeout: 5))
        }
        // Sharing is in the Share menu only.
        XCTAssertFalse(app.buttons["exportMenuButton"].exists)

        // Zoom: Fit page changes the editor zoom (the pill shows the percentage), Fit width returns to 100 %.
        // The pill's "· 100 %" button appears while zoomed; it reads "Fit Width" because it fits again.
        app.buttons["moreViewGroup"].tap()
        let zoomValue = app.buttons["fitWidthButton"]
        app.popovers.buttons["Fit Page"].firstMatch.waitAndTap()
        XCTAssertTrue(wait("exists == false", menu), "the menu closes after a zoom choice")
        XCTAssertTrue(waitFor { zoomValue.exists && zoomValue.value as? String != "100%" }, "fit page changes zoom: \(String(describing: zoomValue.value))")
        shot("fit page zoom")
        openMoreMenu(at: "zoomMenu", app)
        app.popovers.buttons["Fit Width"].firstMatch.waitAndTap()
        XCTAssertTrue(wait("exists == false", menu))
        XCTAssertTrue(waitFor { !zoomValue.exists }, "fit width returns to 100 %")
        // The steps keep the menu open and the percentage follows.
        openMoreMenu(at: "zoomMenu", app)
        let level = app.buttons["zoomMenu"]
        XCTAssertTrue(level.appears(timeout: 5))
        let before = level.value as? String
        app.buttons["zoomInMenuButton"].tap()
        XCTAssertTrue(waitFor { level.exists && level.value as? String != before }, "still \(before ?? "")")
    }

    /// THE-146: the title menu is the app's own menu, as the "…" one: a submenu opens in the same card, and a tap outside
    /// closes it.
    func testTitleMenuIsTheAppsOwnMenu() {
        let app = launch()
        app.buttons["documentTitleMenu"].tap()
        let menu = app.element("menuPanel")
        XCTAssertTrue(menu.appears(timeout: 5), "the shared menu, not a system one")
        XCTAssertTrue(app.windows.firstMatch.frame.contains(menu.frame), "on screen: \(menu.frame)")
        shot("title menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 5), "a tap outside closes it")

        openMoreMenu(at: "insertPDFButton", app)
        let pdf = app.buttons["insertPDFButton"]
        shot("submenu")
        // The menu closes first, or the file picker can't open.
        pdf.waitAndTap()
        XCTAssertTrue(app.element("documentMoreMenu").waitForNonExistence(timeout: 5))
        // The system's picker comes from another process and took up to 15 s on a busy test machine.
        XCTAssertTrue(app.button(where: "label == 'Cancel' OR label == 'Close'").appears(timeout: 40), "the file picker")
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
        // Open Customize Toolbar… from the "…" menu.
        tapMoreItem("customizeToolbarMenuItem", app)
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
        // The drop lands a moment after the finger lifts; Done before that would close the sheet without it.
        XCTAssertTrue(waitFor { eraserTile.frame.minX < highlighter.frame.minX }, "the Highlighter tile moved after the Eraser")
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
        tapMoreItem("customizeToolbarMenuItem", app)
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
        tapMoreItem("customizeToolbarMenuItem", app)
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
        // 44 pt for a finger. Measured at a tab: at the top of the window the row's own frame reaches under the status bar.
        let tab = app.documentTab("Welcome to Margin")
        XCTAssertEqual(tab.frame.height, 44, accuracy: 1)
        XCTAssertEqual(tab.frame.maxY, tabs.frame.maxY, accuracy: 1, "the row has the height of its tabs")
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
                app.buttons["moreViewGroup"].tap()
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
