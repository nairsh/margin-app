import XCTest

/// Document tabs: switch, reorder, close, and restore across a relaunch. Data: `Seed.tabs` (the demo notebook plus
/// "Chemistry" and "Research Notes", all open as tabs).
@MainActor
final class DocumentTabsUITests: XCTestCase {
    private func launch(dark: Bool = false) -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        return launchApp(Seed.tabs, dark: dark)
    }

    func testTabsSwitchCloseReorderAndRestoreAcrossLaunch() {
        let app = launch()
        XCTAssertEqual(tabTitles(app).count, 3)
        app.documentTab("Chemistry").tap()
        XCTAssertTrue(wait("isSelected == true", app.documentTab("Chemistry")))
        app.documentTab("Research Notes").press(forDuration: 1)
        let left = app.buttons["Move Tab Left"]
        XCTAssertTrue(left.appears(timeout: 5))
        let before = tabTitles(app)
        left.tap()
        var moved = before
        let index = moved.firstIndex(of: "Research Notes")!
        moved.swapAt(index, index - 1)
        XCTAssertTrue(waitFor { self.tabTitles(app) == moved }, "\(self.tabTitles(app))")
        // Closing the open tab opens a neighbour; closed tabs stay closed.
        app.buttons["Close Chemistry"].tap()
        XCTAssertTrue(waitFor { !app.documentTab("Chemistry").exists })
        app.documentTab("Research Notes").tap()
        XCTAssertTrue(wait("isSelected == true", app.documentTab("Research Notes")))
        let open = tabTitles(app)
        shot("document tabs reordered and closed", app)
        relaunch(app)
        XCTAssertTrue(app.documentTab("Research Notes").appears(timeout: 15))
        XCTAssertTrue(wait("isSelected == true", app.documentTab("Research Notes")))
        XCTAssertEqual(tabTitles(app), open)
        shot("restored document tabs", app)
    }

    /// The tab is drawn 36 pt high; a finger just above or below that still selects it.
    func testATabTakesTouchesAt44Points() {
        let app = launch()
        let first = app.documentTab("Chemistry"), second = app.documentTab("Research Notes")
        XCTAssertTrue(first.appears(timeout: 10) && second.appears(timeout: 5))
        first.point(0.3, 0.5).withOffset(CGVector(dx: 0, dy: -20)).tap()
        XCTAssertTrue(wait("isSelected == true", first), "20 pt above the middle")
        second.point(0.3, 0.5).withOffset(CGVector(dx: 0, dy: 20)).tap()
        XCTAssertTrue(wait("isSelected == true", second), "20 pt below the middle")
        shot("tabs with room for a finger", app)
    }

    /// THE-25: a trashed notebook leaves the screen at once and stays trashed, even though closing it saves the text
    /// box that was still open. What it saves and which tab is next: `TrashTests`, `TabsModelTests`.
    func testTrashingTheOpenNotebookOpensTheNextTabAndSaysWhy() {
        let app = launch()
        app.documentTab("Chemistry").tap()
        XCTAssertTrue(wait("isSelected == true", app.documentTab("Chemistry")))
        let titles = tabTitles(app), index = titles.firstIndex(of: "Chemistry")!
        let left = titles.filter { $0 != "Chemistry" }, next = left[min(index, left.count - 1)]
        app.buttons["toolText"].tap()
        app.pageCanvas.point(0.2, 0.3).tap()
        let text = app.textViews["inlineTextEditor"]
        text.enter("Still typing")
        tapTitleMenuItem("command.document.moveToRecentlyDeleted", app)
        XCTAssertTrue(waitFor { !app.documentTab("Chemistry").exists })
        XCTAssertTrue(wait("isSelected == true", app.documentTab(next)))
        XCTAssertTrue(app.element("editorNotice").appears(timeout: 5))
        shot("trashed notebook replaced by the next tab", app)
        tapHome(app)
        XCTAssertTrue(app.buttons["settingsButton"].appears(timeout: 5))
        XCTAssertFalse(app.buttons["notebookTile_Chemistry"].exists, "the saved text must not bring it back")
    }

    /// THE-34: tool options are the same in every tab, so a change in one can't bring an older copy back in another.
    /// The selected tool stays the tab's own.
    func testAPenPresetAddedInOneTabStaysWhenAnotherTabChangesThePen() {
        let app = launch()
        let popup = app.descendants(matching: .any)["penPopover"].firstMatch
        let presets = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'penPreset_'"))
        func open(_ title: String) {
            app.documentTab(title).tap()
            XCTAssertTrue(wait("isSelected == true", app.documentTab(title)))
        }
        func penPopup(_ change: () -> Void) {
            app.buttons["toolPen"].tap()
            XCTAssertTrue(popup.appears(timeout: 5))
            change()
            retapTool("toolPen", app)
            XCTAssertTrue(wait("exists == false", popup))
        }
        open("Chemistry")
        open("Research Notes")
        var count = 0
        penPopup {
            count = presets.count
            app.buttons["penType_ball"].tap()
            app.buttons["penPresetAdd"].tap()
            XCTAssertEqual(presets.count, count + 1)
        }
        app.buttons["toolEraser"].tap()
        open("Chemistry")
        XCTAssertTrue(app.buttons["toolPen"].isSelected, "the eraser was picked in the other tab")
        penPopup {
            XCTAssertEqual(presets.count, count + 1, "the new preset shows in every tab")
            app.buttons["penColor_Red"].tap()
        }
        open("Research Notes")
        XCTAssertTrue(app.buttons["toolEraser"].isSelected)
        app.buttons["toolPen"].tap()
        XCTAssertTrue((app.buttons["toolPen"].value as? String ?? "").hasPrefix("Red"))
        penPopup { XCTAssertEqual(presets.count, count + 1) }
    }

    /// THE-20: a new window doesn't open the notebook the first one shows, and opening it there brings the first one back.
    func testANotebookOpenInAnotherWindowBringsThatWindowForward() {
        func post(_ name: String) {
            CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                CFNotificationName("com.nairsh.margin.test.window.\(name)" as CFString), nil, nil, true)
        }
        let app = launchApp(Seed.demoNoPages + ["-MarginSecondWindowTest", "YES"], canvasTimeout: 10)
        let canvas = app.otherElements["pageCanvas"].firstMatch
        XCTAssertTrue(canvas.isHittable)
        post("open")
        addTeardownBlock { post("closeOthers") }
        let tile = app.buttons["notebookTile_Welcome to Margin"].firstMatch
        XCTAssertTrue(waitFor { tile.exists && tile.isHittable }, "the second window starts in the library")
        shot("second window", app)
        tile.tap()
        XCTAssertTrue(waitFor { canvas.exists && canvas.isHittable && !(tile.exists && tile.isHittable) })
        shot("first window again", app)
    }

    /// THE-43: a memory warning lets the saved editors of hidden tabs go. The tab stays, and comes back on its page with
    /// its ink and undo. Which editors may go: `TabsModelTests`, `DocumentSaverTests`.
    func testAMemoryWarningLetsHiddenTabsGoAndTheyComeBackOnTheirPage() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(Seed.tabs + ["-MarginMemoryWarningTest", "YES"])
        let editors = app.staticTexts["liveEditorCount"], page = app.staticTexts["currentPageLabel"]
        XCTAssertTrue(wait("label == '3 editors'", editors))
        app.buttons["pageThumbnail2"].tap()
        XCTAssertTrue(wait("label == 'Page 2 of 3'", page))
        let inked = app.pageCanvas(where: "value BEGINSWITH '1 elements'"), empty = app.pageCanvas(where: "value BEGINSWITH '0 elements'")
        XCTAssertTrue(empty.appears(timeout: 5))
        waitStill(empty)
        empty.drag(from: (0.3, 0.3), to: (0.6, 0.35))
        XCTAssertTrue(inked.appears(timeout: 5))
        app.documentTab("Chemistry").tap()
        XCTAssertTrue(wait("isSelected == true", app.documentTab("Chemistry")))
        // SwiftUI itself keeps the screen it took away last until the next touch, so go on working first.
        XCTAssertTrue(empty.appears(timeout: 5))
        waitStill(empty)
        empty.drag(from: (0.3, 0.3), to: (0.6, 0.35))
        XCTAssertTrue(inked.appears(timeout: 5))
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName("com.nairsh.margin.test.memoryWarning" as CFString), nil, nil, true)
        XCTAssertTrue(wait("label == '1 editors'", editors), "only the tab on screen keeps its editor. Now: \(editors.value ?? "")")
        XCTAssertEqual(tabTitles(app).count, 3)
        app.documentTab("Welcome to Margin").tap()
        XCTAssertTrue(wait("label == 'Page 2 of 3'", page))
        XCTAssertTrue(inked.appears(timeout: 5))
        shot("tab back after a memory warning", app)
        XCTAssertTrue(waitFor { app.buttons["undoButton"].isEnabled })
        app.buttons["undoButton"].tap()
        XCTAssertTrue(waitFor { !inked.exists }, "undo still works")
    }

    /// An action chosen in a group of the "…" menu, two menus deep, must not keep the menu and the notebook behind it.
    func testAMenuGroupLetsItsNotebookGo() {
        XCUIDevice.shared.orientation = .portrait
        let app = launchApp(Seed.tabs + ["-MarginMemoryWarningTest", "YES"])
        let editors = app.staticTexts["liveEditorCount"]
        XCTAssertTrue(wait("label == '3 editors'", editors))
        tapMoreItem("zoomMenu", app)
        app.buttons["zoomPreset100"].waitAndTap()
        XCTAssertTrue(app.element("documentMoreMenu").waitForNonExistence(timeout: 5))
        app.documentTab("Chemistry").tap()
        XCTAssertTrue(wait("isSelected == true", app.documentTab("Chemistry")))
        // As above: SwiftUI itself keeps the screen it took away last until the next touch. A menu that holds its notebook does so for good.
        let inked = app.pageCanvas(where: "value BEGINSWITH '1 elements'"), empty = app.pageCanvas(where: "value BEGINSWITH '0 elements'")
        XCTAssertTrue(empty.appears(timeout: 5))
        waitStill(empty)
        empty.drag(from: (0.3, 0.3), to: (0.6, 0.35))
        XCTAssertTrue(inked.appears(timeout: 5))
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName("com.nairsh.margin.test.memoryWarning" as CFString), nil, nil, true)
        XCTAssertTrue(wait("label == '1 editors'", editors), "only the tab on screen keeps its editor. Now: \(editors.value ?? "")")
    }

    func testDarkEditorTabsAndTemplatePicker() {
        let app = launch(dark: true)
        shot("dark editor tabs", app)
        tapMoreItem("newPageTemplateButton", app)
        XCTAssertTrue(app.buttons["template_cornell"].appears(timeout: 5))
        app.buttons["paperColor2"].tap()
        shot("dark template picker", app)
        app.buttons["Cancel"].tap()
        tapHome(app)
        XCTAssertTrue(app.buttons["settingsButton"].appears(timeout: 5))
        shot("dark library", app)
    }

    private func tabTitles(_ app: XCUIApplication) -> [String] {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'documentTab_'")).allElementsBoundByIndex
            .sorted { $0.frame.minX < $1.frame.minX }.map(\.label)
    }
}

/// A narrow iPad window: the tabs scroll and the overflow lists them all, the page navigator comes in a sheet. Its own class keeps the window size
/// out of others.
@MainActor
final class NarrowWindowNavigationUITests: XCTestCase {
    func testNarrowWindowSwitchesTabsAndShowsNavigatorSheet() {
        // The seed turns the sidebar on; in compact width that would open the sheet at launch.
        let app = launchApp(Seed.tabs + ["-MarginOutlineTest", "YES", "-MarginShowPages", "NO"])
        narrowWindow(app)
        XCTAssertTrue(app.documentTab("Welcome to Margin").isHittable, "the open document's tab")
        shot("narrow editor")
        chooseInOverflow("Chemistry", app)
        XCTAssertTrue(wait("isSelected == true", app.documentTab("Chemistry")), "the overflow switches documents")
        chooseInOverflow("Welcome to Margin", app)
        XCTAssertTrue(wait("isSelected == true", app.documentTab("Welcome to Margin")))
        tapMoreItem("bookmarkPageButton", app)
        tapMoreItem("pageSidebarButton", app)
        XCTAssertTrue(app.buttons["Outline"].appears(timeout: 5))
        app.buttons["Bookmarks"].tap()
        XCTAssertTrue(app.buttons["bookmarkPage1"].appears(timeout: 5))
        shot("narrow navigator bookmarks")
        app.buttons["Outline"].tap()
        app.buttons["outline_Results"].waitAndTap()
        XCTAssertTrue(wait("label == 'Page 2 of 4'", app.staticTexts["currentPageLabel"]))
        tapHome(app)
        XCTAssertTrue(app.buttons["librarySearchButton"].appears(timeout: 10))
        shot("narrow library")
    }

    /// Not `tapMenuItem`: the document's own tab, scrolled out of the row, has the same name.
    private func chooseInOverflow(_ title: String, _ app: XCUIApplication) {
        app.buttons["tabOverflowButton"].tap()
        let item = app.button(where: "label == %@ AND NOT identifier BEGINSWITH 'documentTab_'", title)
        XCTAssertTrue(item.appears(timeout: 5), title)
        waitStill(item)
        item.tap()
    }
}
