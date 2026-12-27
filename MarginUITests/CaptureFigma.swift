import XCTest

/// Takes the app's version of the canonical iPad frames for a side by side with Figma. Not a check: a step whose
/// control is missing is skipped and printed, so one run always gives every other picture. Each picture comes with the
/// frames of its elements (`<name>.txt`, points). Run it on an 11-inch iPad (the frames are 1194 × 834):
/// `MARGIN_SIM=<udid> scripts/capture.sh figma CaptureFigma`.
@MainActor
final class CaptureFigma: CaptureCase {
    private var prefix = ""

    // MARK: Editor

    func testEditor() { editor() }
    func testEditorDark() { prefix = "dark-"; editor() }

    private func editor() {
        let app = start(Seed.demoNoPages)
        snap("R1a", app)
        for (tool, name) in [("toolPen", "N2"), ("toolEraser", "T2a"), ("toolHighlighter", "T2b")] {
            if name != "N2" { tap(app.buttons[tool]) }
            tap(app.buttons[tool]); pause(); snap(name, app)
            retapTool(tool, app); pause()
        }
        tap(app.buttons["toolPen"])
        tap(app.buttons["documentTitleMenu"]); pause(); snap("1c", app)
        away(app)
        tap(app.buttons["editorMoreButton"]); pause(); snap("N10", app)
        away(app)
        tap(app.staticTexts["currentPageLabel"].firstMatch); pause(); snap("N4a", app)
        // The strip closes by itself after a while.
        if !app.buttons["showAllPagesButton"].exists { tap(app.staticTexts["currentPageLabel"].firstMatch); pause() }
        tap(app.buttons["showAllPagesButton"]); pause(); snap("N4b", app)
        tap(app.buttons["managePagesSelect"]); tap(app.buttons["pageThumb_1"]); pause(); snap("T5", app)
    }

    func testEditorSheets() {
        let app = start(Seed.demoNoPages)
        tap(app.buttons["exportToolbarButton"]); pause()
        if !app.descendants(matching: .any)["exportSheet"].exists { tapMoreItem("exportMenuButton", app); pause() }
        snap("N13", app)
        tap(app.buttons["exportDismiss"].firstMatch); pause()
        tap(app.buttons["editorMoreButton"]); tap(app.buttons["customizeToolbarMenuItem"]); pause(); snap("N9", app)
    }

    func testFind() {
        let app = start(Seed.ai())
        app.typeKey("f", modifierFlags: .command)
        let field = app.textFields["findField"]
        if field.appears(timeout: 5) { field.typeText("the") }
        pause(2); snap("T4", app)
    }

    func testTabs() {
        let app = start(Seed.tabs + ["-MarginShowPages", "NO"])
        tap(app.buttons["pageSidebarButton"].firstMatch)
        snap("R1", app)
        for _ in 0..<8 { tap(app.buttons["newTabButton"]); pause(); tap(app.buttons["newNotebookMenuItem"]); pause() }
        pause(); snap("B9", app)
        tap(app.buttons["tabOverflowButton"]); pause(); snap("B9-list", app)
    }

    func testLongPDF() {
        let app = start(Seed.folders + ["-MarginFoldersPDF", "YES", "-MarginTestPDFPages", "300"], wait: 60)
        tap(app.staticTexts["currentPageLabel"].firstMatch); pause(2); snap("B10", app)
    }

    func testLassoAndSplit() {
        snap("N3", state("editor-lasso"))
        snap("N12", state("editor-split"))
        prefix = "dark-"
        snap("N12", state("editor-split"))
    }

    /// #162 by hand: whose toolbar, Undo, tool and presets, after each step. The answers go to `log.txt`; pictures too.
    func testSplitWalkthrough() {
        let app = state("editor-split")
        var log: [String] = []
        let header = { (side: String) in app.descendants(matching: .any)["paneHeader_\(side)"].firstMatch }
        let page = { (left: Bool) -> XCUIElement in
            let all = app.otherElements.matching(identifier: "pageCanvas").allElementsBoundByIndex.sorted { $0.frame.minX < $1.frame.minX }
            return left ? all[0] : all[all.count - 1]
        }
        func look(_ name: String) {
            pause()
            log.append("\(name): left=\(header("left").value ?? "?") right=\(header("right").value ?? "?") "
                + "undo=\(app.buttons["undoButton"].isEnabled) pen=\(app.buttons["toolPen"].isSelected) highlighter=\(app.buttons["toolHighlighter"].isSelected) "
                + "lasso=\(app.buttons["toolLasso"].isSelected) toolbars=\(app.otherElements.matching(identifier: "editorToolbar").count) "
                + "presets=\(app.buttons.matching(NSPredicate(format: "identifier MATCHES 'toolbarPenPreset_[0-9]+'")).count) "
                + "L[\((page(true).value as? String ?? "").prefix(14))] R[\((page(false).value as? String ?? "").prefix(14))]")
            step(name)
            note("log", log.joined(separator: "\n"))   // after every step: a stop later on keeps it
        }
        look("1 start")
        page(true).drag(from: (0.2, 0.5), to: (0.7, 0.55)); look("2 wrote left")
        tap(app.buttons["undoButton"]); look("3 undo")
        page(true).drag(from: (0.2, 0.5), to: (0.7, 0.55)); pause()
        header("right").tap(); look("4 tapped right header")
        tap(app.buttons["toolHighlighter"]); look("5 highlighter on right")
        header("left").tap(); look("6 left keeps the pen")
        tap(app.buttons["toolbarPenPresetAdd"]); look("7 added a pen")
        header("right").tap(); tap(app.buttons["toolPen"]); look("8 right has it too")
        tap(app.buttons["toolPen"]); look("9 pen pop-up on right")
        retapTool("toolPen", app); pause(); header("left").tap(); pause(); chooseRectangleLasso(app); page(true).drag(from: (0.1, 0.14), to: (0.6, 0.4)); look("10 lasso on left")
        header("right").tap(); look("11 right again")
        let box = app.otherElements["selectionBox"].firstMatch
        if box.exists { box.drag(from: (0.5, 0.5), to: (0.7, 1.2)) } else { log.append("no selection box") }
        look("12 dragged the left selection")
        tap(app.buttons["undoButton"]); look("13 undid the move")
        app.typeKey(.rightArrow, modifierFlags: [.command, .option]); look("14 command-option-right")
    }

    func testFocus() {
        for (dock, name) in [("horizontal", "N1"), ("leading", "N1c"), ("trailing", "3.5-5"), ("minimised", "N1b")] {
            snap(name, state("editor-focus-\(dock)"))
        }
    }

    func testPortrait() {
        let editor = start(Seed.demoNoPages, .portrait)
        snap("N16a", editor)
        let home = state("library-home", .portrait)
        snap("N16b", home)
        tap(home.buttons["toggleSidebarButton"].firstMatch); pause(); snap("N16b-sidebar", home)
    }

    // MARK: Library

    func testHome() { home() }
    func testHomeDark() { prefix = "dark-"; home() }

    private func home() {
        let app = state("library-home")
        snap("R2", app)
        let sidebar = app.descendants(matching: .any)["workspaceSidebar"].firstMatch
        if sidebar.exists {
            sidebar.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.80)).press(forDuration: 0.05,
                thenDragTo: sidebar.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.1)))
            pause(); snap("3b", app)
        }
        tap(app.buttons["sidebarTrash"]); pause(); snap("N14-empty", app)
        sidebar.swipeDown(); tap(app.buttons["libraryHomeButton"].firstMatch); pause()
        tap(app.buttons["customizeHomeButton"]); pause(); snap("R2b", app)
        away(app)
        tap(app.buttons["libraryFilterButton"]); pause(); snap("R2-types", app)
        away(app)
        tap(app.buttons["librarySearchButton"]); pause()
        let field = app.textFields["librarySearchField"]
        if field.exists { field.tap(); field.typeText("a") }
        pause(2); snap("R4", app)
    }

    func testFolderSelectMoveTrash() {
        let app = start(Seed.folders + ["-MarginSelectMoveTest", "YES"])
        tapHome(app)
        tap(app.buttons["sidebarFolder_Projects"]); pause(); snap("N15a", app)
        tap(app.buttons["libraryHomeButton"].firstMatch); pause()
        tap(app.buttons["selectButton"]); tap(app.buttons["notebookTile_Lecture Notes"].firstMatch); pause(); snap("T3a", app)
        tap(app.buttons["actionBar_move"]); pause(); tap(app.buttons["moveFolder_School"]); pause(); snap("T3b", app)
        tap(app.buttons.matching(NSPredicate(format: "label == 'Move' AND identifier != 'actionBar_move'")).firstMatch); pause()
        tap(app.buttons["sidebarFolder_School"]); pause(); snap("R3", app)
        tap(app.buttons["selectButton"]); tap(app.buttons["selectAllButton"]); tap(app.buttons["actionBar_delete"]); pause()
        tap(app.buttons["sidebarTrash"]); pause(); snap("N14", app)
    }

    func testSettings() { settings() }
    func testSettingsDark() { prefix = "dark-"; settings() }

    private func settings() {
        let app = start(["-MarginOpenSettings", "YES"], wait: nil)
        pause(2)
        for (section, name) in [("general", "R5"), ("sync", "S1"), ("appearance", "S4a"), ("writing", "R5-writing"), ("organisation", "R5-tags")] {
            tap(app.buttons["settingsSection_\(section)"]); pause(); snap(name, app)
        }
    }

    func testSheets() {
        snap("N6", state("library-new-document"))
        snap("T1", state("library-tag-editor"))
        snap("B7", state("library-restore-backup"))
        snap("N15b", start([], wait: nil))
    }

    func testSync() {
        snap("S2a", state("sync-offline"))
        snap("B6", state("editor-icloud-full"))
        prefix = "dark-"
        snap("S2a", state("sync-offline"))
        prefix = ""
        let app = start(["-MarginRecoveredNoticeTest", "YES"], wait: nil)
        pause(2); snap("S2b", app)
    }

    // MARK: Accessibility

    func testTextSizes() {
        for (size, name) in [("UICTContentSizeCategoryAccessibilityXL", "B4"), ("UICTContentSizeCategoryAccessibilityXXXL", "B4b")] {
            let extra = ["-UIPreferredContentSizeCategoryName", size]
            snap(name, state("library-home", extra: extra))
            let app = start(Seed.demoNoPages + extra)
            snap("\(name)-editor", app)
            tap(app.buttons["pageSidebarButton"].firstMatch)
            let tabs = start(Seed.tabs + extra)
            snap("\(name)-tabs", tabs)
        }
    }

    func testIncreasedContrast() throws {
        try host("contrast enabled")
        defer { try? host("contrast disabled") }
        prefix = "ic-"
        snap("R1a", start(Seed.demoNoPages))
        snap("N12", state("editor-split"))
        prefix = "ic-dark-"
        snap("R2", state("library-home"))
    }

    // MARK: Helpers

    private func start(_ arguments: [String], _ orientation: UIDeviceOrientation = .landscapeLeft, wait: TimeInterval? = 15) -> XCUIApplication {
        XCUIDevice.shared.orientation = orientation
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        let app = launchApp(arguments, dark: prefix.contains("dark"), canvasTimeout: wait)
        continueAfterFailure = true
        pause(2)
        return app
    }

    private func state(_ name: String, _ orientation: UIDeviceOrientation = .landscapeLeft, extra: [String] = []) -> XCUIApplication {
        start(["-MarginScreenshotState", name, "-MarginScreenshotAppearance", prefix.contains("dark") ? "dark" : "light"] + extra,
              orientation, wait: nil)
    }

    private func pause() { pause(1) }

    private func tap(_ element: XCUIElement) {
        guard element.appears(timeout: 3), element.isHittable else { print("[figma] skipped \(element)"); return }
        element.tap()
    }

    /// Closes a popover or menu.
    private func away(_ app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.01)).tap()
        pause()
    }

    private func snap(_ name: String, _ app: XCUIApplication) {
        step(prefix + name)
        var lines: [String] = []
        func walk(_ e: any XCUIElementSnapshot) {
            let f = e.frame
            if !e.identifier.isEmpty || !e.label.isEmpty {
                lines.append("\(e.elementType.rawValue)\t\(e.identifier)\t\(e.label.prefix(60))\t\(f.minX.rounded()),\(f.minY.rounded()) \(f.width.rounded())x\(f.height.rounded())")
            }
            e.children.forEach(walk)
        }
        if let root = try? app.snapshot() { walk(root) }
        note(prefix + name, lines.joined(separator: "\n"))
    }
}
