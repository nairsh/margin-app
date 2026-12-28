import XCTest

/// The workspace on an iPhone and in iPad windows under 600 pt (THE-33): no button is cut off at the sides, at 320, 375,
/// 430 and 590 pt, in both orientations, with large text and with the keyboard up. What overlaps, and heights, need an eye on
/// the pictures (`.build/ui-shots/NarrowLayoutUITests`). On an iPhone simulator the tests run at its own width.
@MainActor
final class NarrowLayoutUITests: XCTestCase {
    private let seed = Seed.ai() + ["-MarginFoldersFixture", "YES", "-MarginShowPages", "NO"]
    private let tabs = Seed.tabs + ["-MarginShowPages", "NO"]
    /// The width the app keeps to inside its window. Sheets and menus have the window's.
    private var appWidth: CGFloat?

    func testEditorAt320() { editor(320) }
    func testEditorAt375() { editor(375) }
    func testEditorAt430() { editor(430) }
    func testEditorAt590() { editor(590) }
    func testLibraryAt320() { library(320) }
    func testLibraryAt375() { library(375) }
    func testLibraryAt430() { library(430) }
    func testLibraryAt590() { library(590) }
    func testEditorInLandscape() { useLandscape(); editor(480, height: 420, name: "landscape") }
    func testLibraryInLandscape() { useLandscape(); library(480, height: 420, name: "landscape") }
    func testEditorWithLargeText() { editor(375, large: true, name: "large") }
    func testLibraryWithLargeText() { library(375, large: true, name: "large") }

    /// Crossing the 600 pt limit, both ways, keeps the page, the selection, the box being typed in and a recording.
    func testResizingKeepsWhatIsOpen() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "an iPhone's window has one size")
        let app = launchApp(Seed.audioCards + ["-MarginShowPages", "NO", "-MarginUITestToolbarLayout", "+audio,+pen,+lasso,+text", "-MarginTestWidthSwitch", "430"])
        app.buttons["recordButton"].tap()
        XCTAssertTrue(app.otherElements["recordingIndicator"].appears(timeout: 8))
        lasso(from: (0.05, 0.05), to: (0.97, 0.5), app)
        let selection = app.element("selectionBox")
        XCTAssertTrue(selection.appears(timeout: 5))
        let selected = selection.label
        resizeWindow(app, width: 430, height: nil)
        XCTAssertTrue(selection.appears(timeout: 5), "the selection stays")
        XCTAssertEqual(selection.label, selected)
        XCTAssertTrue(app.otherElements["recordingIndicator"].exists, "the recording goes on")
        shot("resized with a selection", app)
        restoreFullScreen(app)
        XCTAssertEqual(selection.label, selected)
        // A text box, half typed. The keyboard covers the window's corner, so the app itself changes its width.
        app.buttons["toolText"].tap()
        app.pageCanvas.point(0.3, 0.7).tap()
        let box = app.textViews["inlineTextEditor"]
        XCTAssertTrue(box.appears(timeout: 5))
        box.typeText("Half a sen")
        switchWidth()
        let undo = app.buttons["undoButton"].firstMatch, text = app.buttons["toolText"].firstMatch
        XCTAssertTrue(waitFor { app.element("editorToolbar").frame.width < 600 && text.frame.minY >= undo.frame.maxY }, "the narrow toolbar has two rows")
        XCTAssertTrue(box.exists, "the box stays open")
        XCTAssertEqual(box.value as? String, "Half a sen")
        shot("resized while typing", app)
        switchWidth()
        XCTAssertTrue(waitFor { app.element("editorToolbar").frame.width > 600 && text.frame.minY < undo.frame.maxY }, "one row again")
        XCTAssertEqual(box.value as? String, "Half a sen")
        XCTAssertTrue(app.otherElements["recordingIndicator"].exists)
        app.buttons["stopRecordingButton"].tap()
    }

    /// The page on screen, and a split pair: a narrow window shows the active document, the other as a tab; both are back
    /// side by side in a wide one.
    func testResizingKeepsThePageAndTheSplit() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "an iPhone's window has one size")
        let app = launchApp(seed)
        openFind(app, typing: "leaf")   // on page 2
        XCTAssertTrue(wait("label == 'Page 2 of 3'", app.staticTexts["currentPageLabel"]))
        let hideKeyboard = app.buttons["Hide keyboard"]   // the keyboard covers the window's corner
        if hideKeyboard.exists && hideKeyboard.isHittable {
            hideKeyboard.tap()
            XCTAssertTrue(waitFor { !(hideKeyboard.exists && hideKeyboard.isHittable) })
        }
        resizeWindow(app, width: 430, height: nil)
        XCTAssertEqual(app.staticTexts["currentPageLabel"].label, "Page 2 of 3")
        XCTAssertEqual(app.textFields["findField"].value as? String, "leaf")
        restoreFullScreen(app)
        XCTAssertEqual(app.staticTexts["currentPageLabel"].label, "Page 2 of 3")
        app.terminate()

        let split = launchApp(tabs)
        split.staticTexts["currentPageLabel"].tap()
        // Long enough that a tall, narrow pane doesn't show it all. The spot in the middle of the view stays when it
        // shrinks, so the page named first there can be one up or down.
        for _ in 0..<6 { split.buttons["stripAddPage"].waitAndTap() }
        split.buttons["stripPage_5"].waitAndTap()
        let nearPage5 = split.staticTexts.matching(NSPredicate(
            format: "identifier == 'currentPageLabel' AND label IN %@", (3...7).map { "Page \($0) of 9" })).firstMatch
        XCTAssertTrue(nearPage5.appears(timeout: 5))
        split.documentTab("Chemistry").press(forDuration: 1)
        split.buttons["openInSplitButton"].waitAndTap()
        XCTAssertTrue(split.element("splitEditor").appears(timeout: 8))
        XCTAssertTrue(nearPage5.appears(timeout: 5), "opening the split keeps the place")
        resizeWindow(split, width: 430, height: nil)
        XCTAssertTrue(split.element("splitEditor").waitForNonExistence(timeout: 5))
        XCTAssertTrue(split.documentTab("Chemistry").exists && split.documentTab("Welcome to Margin").exists)
        split.documentTab("Welcome to Margin").tap()
        XCTAssertTrue(nearPage5.appears(timeout: 5), "the page it was on")
        shot("resized split", split)
        restoreFullScreen(split)
        XCTAssertTrue(split.element("splitEditor").appears(timeout: 8), "the pair is back")
        XCTAssertTrue(nearPage5.appears(timeout: 5), "still on its page")
    }

    // MARK: The screens

    private func launch(_ arguments: [String], _ width: CGFloat, _ height: CGFloat?, _ large: Bool) -> XCUIApplication {
        // A dragged window doesn't stop at a chosen width, nor under 375 pt: the app keeps to the exact one inside it.
        let narrower = UIDevice.current.userInterfaceIdiom == .pad ? ["-MarginTestWidth", "\(Int(width))"] : []
        let app = launchApp(arguments + narrower + (large ? ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"] : []))
        appWidth = width
        continueAfterFailure = true   // one run shows everything that doesn't fit
        resizeWindow(app, width: width, height: height)
        return app
    }

    private func editor(_ width: CGFloat, height: CGFloat? = nil, large: Bool = false, name: String? = nil) {
        let name = name ?? "\(Int(width))"
        var app = launch(seed, width, height, large)
        let canvas = app.pageCanvas
        // An iPhone on its side has one row, with Redo in the "…" menu.
        let oneRow = UIDevice.current.userInterfaceIdiom == .phone && XCUIDevice.shared.orientation.isLandscape
        for id in ["toggleSidebarButton", "documentTitleMenu", "toolPen", "accessoriesMenu", "undoButton", "editorMoreButton"] + (oneRow ? [] : ["redoButton"]) {
            XCTAssertTrue(app.buttons[id].appears(timeout: 5) && app.buttons[id].isHittable, id)
        }
        fits(app, "\(name) editor")
        app.buttons["accessoriesMenu"].tap()
        XCTAssertTrue(app.buttons["insertImageButton"].appears(timeout: 5) || app.buttons["toolText"].exists)
        fits(app, "\(name) more tools", onSheet: true)
        closeMenu(app)
        // A tool's options, with a way out.
        app.buttons["toolPen"].tap()
        if !app.otherElements["penPopover"].appears(timeout: 2) { app.buttons["toolPen"].tap() }
        XCTAssertTrue(app.buttons["toolOptionsDone"].appears(timeout: 5))
        fits(app, "\(name) pen options", onSheet: true)
        app.buttons["toolOptionsDone"].tap()
        XCTAssertTrue(app.buttons["toolOptionsDone"].waitForNonExistence(timeout: 5))
        // Find, with the keyboard up.
        openFind(app, typing: "the")
        XCTAssertTrue(wait("label == '1 of 2'", app.staticTexts["findCount"], timeout: 45), "indexed")
        for id in ["findPrevious", "findNext", "findDone"] + (large ? [] : ["findScope_typed"]) { XCTAssertTrue(app.buttons[id].isHittable, id) }
        fits(app, "\(name) find")
        app.buttons["findNext"].tap()
        XCTAssertTrue(wait("label == 'Page 2 of 3'", app.staticTexts["currentPageLabel"]))
        app.buttons["findDone"].tap()
        // Pages, and back to page 1.
        tapMoreItem("pageSidebarButton", app)
        XCTAssertTrue(app.buttons["pageThumbnail1"].appears(timeout: 5))
        fits(app, "\(name) pages", onSheet: true)
        app.buttons["pageThumbnail1"].tap()
        XCTAssertTrue(wait("label == 'Page 1 of 3'", app.staticTexts["currentPageLabel"]))
        app.buttons["editorMoreButton"].tap()
        XCTAssertTrue(app.buttons["pageSidebarButton"].appears(timeout: 5))
        XCTAssertLessThanOrEqual(app.buttons.matching(identifier: "redoButton").count, 1, "Redo is in the bar or in the menu, not in both")
        menuPicture(app, "\(name) more")
        closeMenu(app)
        openMoreMenu(at: "zoomInMenuButton", app)
        menuPicture(app, "\(name) more view")
        closeMenu(app)
        app.buttons["documentTitleMenu"].tap()
        XCTAssertTrue(app.buttons["notebookSearchButton"].appears(timeout: 5))
        menuPicture(app, "\(name) title menu")
        closeMenu(app)
        // A lasso selection: its menu is all on the page.
        let inMoreTools = !app.buttons["toolLasso"].exists   // in the narrowest window
        for _ in 0..<2 {
            if inMoreTools { app.buttons["accessoriesMenu"].tap() }
            app.buttons["toolLasso"].waitAndTap()
            if inMoreTools { XCTAssertTrue(app.buttons["toolLasso"].waitForNonExistence(timeout: 5)) }
        }
        if large { app.buttons["lassoFreehand"].waitAndTap() }   // the two shapes are a menu
        app.buttons["lassoRectangle"].waitAndTap()
        if app.buttons["toolOptionsDone"].exists { app.buttons["toolOptionsDone"].tap() }
        XCTAssertTrue(app.buttons["toolOptionsDone"].waitForNonExistence(timeout: 5))
        canvas.drag(from: (0.05, 0.05), to: (0.97, height == nil ? 0.5 : 0.3))
        XCTAssertTrue(app.otherElements["lassoMenu"].appears(timeout: 5))
        for id in ["lassoAction_copy", "lassoAction_cut", "lassoAction_delete", "lassoAction_more"] { XCTAssertTrue(app.buttons[id].isHittable, id) }
        fits(app, "\(name) selection")
        app.buttons["lassoAction_more"].tap()
        XCTAssertTrue(app.buttons["Duplicate"].firstMatch.appears(timeout: 5))
        menuPicture(app, "\(name) selection more")
        closeMenu(app)
        app.terminate()

        app = launch(tabs, width, height, large)
        XCTAssertTrue(app.documentTab("Chemistry").appears(timeout: 5))
        fits(app, "\(name) tabs")
        tapMoreItem("focusModeButton", app)
        XCTAssertTrue(app.buttons["exitFocusModeButton"].appears(timeout: 5) && app.buttons["exitFocusModeButton"].isHittable)
        fits(app, "\(name) focus")
        app.buttons["exitFocusModeButton"].tap()
        openExportSheet(app)
        fits(app, "\(name) export", onSheet: true)
    }

    private func library(_ width: CGFloat, height: CGFloat? = nil, large: Bool = false, name: String? = nil) {
        let name = name ?? "\(Int(width))"
        let app = launch(seed + ["-MarginSelectMoveTest", "YES"], width, height, large)
        if app.buttons["libraryHomeButton"].exists { app.buttons["libraryHomeButton"].tap() }
        else { app.buttons["toggleSidebarButton"].tap(); app.buttons["libraryHomeButton"].waitAndTap() }
        for id in ["toggleSidebarButton", "librarySearchButton", "newButton"] {
            XCTAssertTrue(app.buttons[id].appears(timeout: 5) && app.buttons[id].isHittable, id)
        }
        fits(app, "\(name) home")
        app.buttons["newButton"].tap()
        XCTAssertTrue(app.buttons["newDocumentMenuItem"].appears(timeout: 5))
        menuPicture(app, "\(name) new menu")
        app.buttons["newDocumentMenuItem"].tap()
        XCTAssertTrue(app.element("newDocumentSheet").appears(timeout: 5))
        fits(app, "\(name) new document", onSheet: true)
        app.buttons["newDocumentCancel"].tap()
        // Select: the bar with its six actions.
        if app.buttons["selectButton"].firstMatch.exists { app.buttons["selectButton"].firstMatch.tap() }
        else { app.buttons["libraryFilterButton"].tap(); app.buttons["Select"].waitAndTap() }
        app.buttons["selectAllButton"].waitAndTap()
        for id in ["move", "tag", "duplicate", "export", "favorite", "delete"] { XCTAssertTrue(app.buttons["actionBar_\(id)"].isHittable, id) }
        fits(app, "\(name) select")
        app.buttons["selectDoneButton"].tap()
        // The drawer, a folder, search.
        app.buttons["toggleSidebarButton"].tap()
        XCTAssertTrue(app.buttons["sidebarRecents"].appears(timeout: 5))
        waitStill(app.buttons["sidebarRecents"])   // it slides in
        let school = app.buttons["sidebarFolder_School"]
        for _ in 0..<4 where !(school.exists && school.frame.maxY < app.buttons["settingsButton"].frame.minY) { app.buttons["sidebarFavorites"].swipeUp(velocity: .slow) }   // landscape
        fits(app, "\(name) sidebar")
        school.tap()
        XCTAssertTrue(app.buttons["folderBackButton"].appears(timeout: 5))
        fits(app, "\(name) folder")
        for _ in 0..<4 where !app.buttons["folderTile_Archive"].isHittable { scrollDown(app) }
        app.buttons["folderTile_Archive"].tap()
        XCTAssertTrue(app.buttons["emptyFolderNewNotebook"].appears(timeout: 5))
        fits(app, "\(name) empty folder")
        app.buttons["librarySearchButton"].tap()
        let field = app.textFields["librarySearchField"]
        field.enter("the")
        XCTAssertTrue(field.isHittable, "what was typed stays in view")
        if large { app.buttons["Archive"].firstMatch.tap() }   // the scopes are a menu
        app.buttons["Everywhere"].firstMatch.waitAndTap()
        XCTAssertTrue(app.buttons["librarySearchResult"].firstMatch.appears(timeout: 15))
        fits(app, "\(name) search")
        app.buttons["searchCancelButton"].tap()
        // Settings, tags, Move.
        app.buttons["toggleSidebarButton"].tap()
        app.buttons["settingsButton"].waitAndTap()
        XCTAssertTrue(app.buttons["settingsDone"].appears(timeout: 5))
        fits(app, "\(name) settings", onSheet: true)
        app.buttons["settingsDone"].tap()
        app.buttons["libraryHomeButton"].waitAndTap()
        documentMenu(app, "Tags…")
        XCTAssertTrue(app.element("documentTagsSheet").appears(timeout: 5))
        fits(app, "\(name) document tags", onSheet: true)
        let manage = app.buttons["manageTagsButton"]
        for _ in 0..<4 where !manage.isHittable { scrollDown(app) }
        manage.tap()
        XCTAssertTrue(app.element("tagEditorSheet").appears(timeout: 5))
        fits(app, "\(name) tags", onSheet: true)
        app.buttons["tagEditorDone"].tap()
        documentMenu(app, "Move…")
        XCTAssertTrue(app.buttons["Cancel"].firstMatch.appears(timeout: 5))
        fits(app, "\(name) move", onSheet: true)
    }

    private func documentMenu(_ app: XCUIApplication, _ item: String) {
        let tile = app.buttons["notebookTile_Welcome to Margin"].firstMatch
        XCTAssertTrue(app.element("workspaceSidebar").waitForNonExistence(timeout: 5), "the sidebar slid away")
        XCTAssertTrue(tile.appears(timeout: 5))
        for _ in 0..<4 where !tile.isHittable { scrollDown(app) }
        tile.press(forDuration: 1)
        tapMenuItem(item, app)
    }

    /// To the width of `-MarginTestWidthSwitch`, or back.
    private func switchWidth() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName("com.nairsh.margin.test.switchWidth" as CFString), nil, nil, true)
    }

    private func scrollDown(_ app: XCUIApplication) {
        let window = app.windows.firstMatch
        window.point(0.5, 0.7).press(forDuration: 0.05, thenDragTo: window.point(0.5, 0.4))
    }

    /// A tap in the bottom corner of the window (`app.point` counts from the screen's corner), beside a menu that is nearly as
    /// high as the window; then a moment for it to go.
    private func closeMenu(_ app: XCUIApplication) {
        app.windows.firstMatch.point(0.03, 0.97).tap()
        waitStill(app.buttons["undoButton"])
    }

    // MARK: The check

    /// A menu: iPadOS places it, so only a picture.
    private func menuPicture(_ app: XCUIApplication, _ name: String) {
        waitStill(app.buttons.firstMatch)
        shot(name, app)
    }

    /// Every button that can be tapped is inside the window, or on the app's own screens inside `appWidth`, at its full width. Rows that scroll sideways are left out, and
    /// so is the keyboard, which is as wide as the screen.
    private func fits(_ app: XCUIApplication, _ name: String, onSheet: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
        waitStill(app.buttons.firstMatch, file: file, line: line)
        shot(name, app)
        var window = app.windows.allElementsBoundByIndex.map(\.frame).max { $0.width < $1.width }!
        if !onSheet, UIDevice.current.userInterfaceIdiom == .pad, let appWidth, appWidth < window.width {
            window = window.insetBy(dx: (window.width - appWidth) / 2, dy: 0)
        }
        window = window.insetBy(dx: -0.5, dy: -0.5)
        // Its keys can stand out by 2 pt, and its row of suggested words lies on top of it: buttons without an identifier.
        let keyboard = app.keyboards.firstMatch.exists ? app.keyboards.firstMatch.frame.insetBy(dx: -4, dy: -4) : .null
        let words = keyboard.isNull ? .null : CGRect(x: keyboard.minX, y: keyboard.minY - 60, width: keyboard.width, height: 70)
        let scrolling = ["documentTab_", "closeTab_", "searchChip_"]
        let cut = app.buttons.allElementsBoundByIndex.filter { button in
            let frame = button.frame
            guard !frame.isEmpty, !keyboard.contains(frame), !(button.identifier.isEmpty && words.contains(frame)),
                  frame.intersects(window), frame.minX < window.minX || frame.maxX > window.maxX else { return false }
            return !scrolling.contains { button.identifier.hasPrefix($0) } && button.isHittable
        }
        XCTAssertTrue(cut.isEmpty, "\(name): cut off: \(cut.map { "\($0.identifier) \($0.label) \($0.frame)" })", file: file, line: line)
    }

    /// Drags the window's corner until it is about this size: it stops up to about 100 pt wider. Nothing on an iPhone.
    private func resizeWindow(_ app: XCUIApplication, width: CGFloat, height: CGFloat?) {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        addTeardownBlock { @MainActor in self.restoreFullScreen(app) }
        let window = app.windows.firstMatch, narrowest: CGFloat = 375
        for _ in 0..<5 {
            let size = window.frame.size, tooWide = size.width - max(width, narrowest)
            if (0...110).contains(tooWide) { break }
            // The window stays centred, so a long drag takes off more than its length.
            let step = tooWide > 200 && width > 500 ? tooWide / 2 : tooWide
            let corner = window.point(1, 1).withOffset(CGVector(dx: -10, dy: -10))
            corner.press(forDuration: 0.1, thenDragTo: corner.withOffset(CGVector(dx: -step, dy: height.map { $0 - size.height } ?? -40)),
                         withVelocity: .slow, thenHoldForDuration: 0.3)
            waitStill(window)
        }
        XCTAssertLessThan(window.frame.width, max(width, narrowest) + 120, "the window is about \(width) wide")
        XCTAssertGreaterThanOrEqual(window.frame.width, max(width, narrowest) - 1)
    }
}
