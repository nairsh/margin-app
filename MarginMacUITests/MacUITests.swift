import AppKit
import XCTest

/// The Mac app as a person uses it: keys, menus, windows and sheets. The iPad tests cover what both share.
/// Few tests that each look at many things, because a launch and a Mac machine are dear; they go on after a failure and
/// keep a picture of the whole screen at every step.
@MainActor
final class MacUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    private func launch(_ arguments: [String] = []) {
        app = XCUIApplication()
        // A window left by the test before must not come back.
        app.launchArguments = ["-MarginUITestReset", "YES", "-ApplePersistenceIgnoreState", "YES", "-NSQuitAlwaysKeepsWindows", "NO"] + arguments
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 30), "no window")
        app.activate()
        // Connects the test itself to the screen: a key typed before that crashes it (CGS_REQUIRE_INIT).
        _ = XCUIScreen.main.screenshot()
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @discardableResult
    private func expect(_ element: XCUIElement, _ message: String, timeout: TimeInterval = 5, line: UInt = #line) -> Bool {
        let there = element.waitForExistence(timeout: timeout)
        if !there { shot("missing: \(message)") }
        XCTAssertTrue(there, message, line: line)
        return there
    }

    private func expectGone(_ element: XCUIElement, _ message: String, line: UInt = #line) {
        let gone = element.waitForNonExistence(timeout: 5)
        if !gone { shot("still there: \(message)") }
        XCTAssertTrue(gone, message, line: line)
    }

    private func waitUntil(_ message: String, line: UInt = #line, _ condition: () -> Bool) {
        let deadline = Date.now + 5
        while !condition(), Date.now < deadline { usleep(100_000) }
        let holds = condition()
        if !holds { shot("not so: \(message)") }
        XCTAssertTrue(holds, message, line: line)
    }

    /// A click on something that isn't there would end the whole test, so it is looked for first.
    private func click(_ id: String, line: UInt = #line) {
        if expect(element(id), id, line: line) { element(id).click() }
    }

    private func key(_ key: String, _ flags: XCUIElement.KeyModifierFlags = []) { app.typeKey(key, modifierFlags: flags) }
    private func key(_ key: XCUIKeyboardKey, _ flags: XCUIElement.KeyModifierFlags = []) { app.typeKey(key, modifierFlags: flags) }

    /// Chooses an item of the menu bar.
    private func menuBar(_ menu: String, _ path: String..., line: UInt = #line) {
        app.menuBars.menuBarItems[menu].click()
        for title in path {
            let item = app.menuBars.menuItems[title].firstMatch
            guard expect(item, "\(menu) > \(title)", line: line) else { return key(.escape) }
            item.click()
        }
    }

    private func value(_ id: String) -> String { element(id).value as? String ?? "" }

    // MARK: Menus

    func testMenusWorkWithTheKeyboard() {
        launch(["-MarginDemo", "YES", "-MarginFoldersFixture", "YES"])
        let canvas = element("pageCanvas")
        expect(canvas, "the notebook is open", timeout: 20)
        key("h", [.command, .shift])
        guard expect(element("sortButton"), "Home's sort button") else { return }
        shot("home")

        let before = value("sortButton")
        click("sortButton")
        expect(element("menuPanel"), "the sort menu")
        key(.tab); key(.tab)
        shot("sort menu, second row")
        key(.space)
        waitUntil("Tab and Space choose a sort (was \(before), is \(value("sortButton")))") { value("sortButton") != before }
        if element("menuPanel").exists { key(.escape) }
        expectGone(element("menuPanel"), "Esc closes the sort menu")

        // The sidebar's "+", drawn in the window.
        let sidebarNew = element("workspaceSidebar").buttons["newButton"].firstMatch
        sidebarNew.click()
        if expect(element("newMenu"), "the + menu") {
            key(.downArrow)
            shot("plus menu, first row")
            key(.delete, .command)   // nothing behind a menu may happen
            key("h", [.command, .shift])
            sleep(1)
            XCTAssertTrue(element("newMenu").exists, "shortcuts leave an open menu alone")
            key(.escape)
            expectGone(element("newMenu"), "Esc closes the + menu")
            sidebarNew.click()
            key(.downArrow); key(.downArrow); key(.downArrow); key(.return)
            sleep(1)
            shot("plus menu, third row chosen")
            expectGone(element("newMenu"), "Return chooses a row of the + menu")
            key(.escape)
        }

        // A form on Home, where ⌘W would close the window.
        key("n", [.command, .shift])
        if expect(element("folderNameField"), "⇧⌘N opens the new folder form on Home") {
            app.typeText("Pelt")
            key("w", .command)
            key("f", .command)
            sleep(1)
            shot("new folder on Home after ⌘W and ⌘F")
            XCTAssertEqual(value("folderNameField"), "Pelt", "⌘W and ⌘F leave the form and its text")
            key(.escape)
            expectGone(element("folderNameField"), "Esc closes the form on Home")
        }

        // A menu in a menu, in the Settings window.
        key(",", .command)
        guard expect(element("settingsDefaultPaper"), "Settings") else { return }
        click("settingsDefaultPaper")
        expect(element("menuPanel"), "the paper menu")
        key(.downArrow); key(.rightArrow)
        expect(element("menuBack"), "→ opens the submenu")
        shot("paper submenu")
        key(.leftArrow)
        expectGone(element("menuBack"), "← goes back")
        key(.escape)
        expectGone(element("menuPanel"), "Esc closes the paper menu")
    }

    // MARK: Typing in the editor

    func testTypingKeepsItsKeys() {
        launch(["-MarginDemo", "YES", "-MarginShowPages", "NO"])
        let canvas = element("pageCanvas")
        guard expect(canvas, "the notebook is open", timeout: 20) else { return }
        shot("editor")
        key("p")
        waitUntil("P picks the pen") { !value("toolWriting").isEmpty }

        let empty = canvas.value as? String ?? ""
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.75)).click(forDuration: 0.1, thenDragTo:
            canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.8)))
        waitUntil("a line is drawn (\(empty))") { canvas.value as? String != empty }
        let drawn = canvas.value as? String ?? ""
        sleep(2)
        shot("line drawn")

        key("f", .command)
        let find = element("findField")
        guard expect(find, "⌘F opens Find") else { return }
        app.typeText("pencil hits")
        shot("typed in Find")
        XCTAssertEqual(find.value as? String, "pencil hits", "every letter reaches the field")
        XCTAssertFalse(value("toolWriting").isEmpty, "the pen is still picked")
        key("z", .command)
        waitUntil("⌘Z undoes the typing (\(find.value ?? ""))") { find.value as? String != "pencil hits" }
        XCTAssertEqual(canvas.value as? String, drawn, "⌘Z in a field leaves the page alone")
        key("z", [.command, .shift])
        waitUntil("⇧⌘Z brings the typing back") { find.value as? String == "pencil hits" }
        key(.delete, .command)
        waitUntil("⌘⌫ clears the field") { (find.value as? String ?? "").contains("pencil") == false }
        XCTAssertTrue(canvas.exists, "⌘⌫ in a field leaves the document alone")
        key(.escape)
        expectGone(find, "Esc closes Find")

        key("z", .command)
        waitUntil("⌘Z undoes the line") { canvas.value as? String == empty }
        key("z", [.command, .shift])
        waitUntil("⇧⌘Z draws it again") { canvas.value as? String == drawn }
        menuBar("Edit", "Undo")
        waitUntil("Edit > Undo undoes the line") { canvas.value as? String == empty }

        // A text box on the page.
        key("t")
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.7)).click()
        let box = element("inlineTextEditor")
        if expect(box, "a text box") {
            app.typeText("hello pvelt")
            XCTAssertEqual(box.value as? String, "hello pvelt", "every letter reaches the text box")
            key("z", .command)
            waitUntil("⌘Z undoes typing in the box") { box.value as? String != "hello pvelt" }
            shot("text box after ⌘Z")
            key(.escape)
            expectGone(box, "Esc closes the text box")
        }

        let whole = canvas.frame.width
        key("=", .command); key("=", .command)
        waitUntil("⌘= zooms in (\(whole))") { element("pageCanvas").frame.width > whole * 1.1 }
        menuBar("View", "Fit Page")
        waitUntil("Fit Page shows the whole page again (\(whole))") { abs(element("pageCanvas").frame.width - whole) < 3 }
        shot("fit page")
    }

    // MARK: Forms and sheets

    func testFormsAndSheetsKeepWhatIsBehindThem() {
        launch(["-MarginTabsFixture", "YES", "-MarginDemo", "YES"])
        let canvas = element("pageCanvas")
        guard expect(canvas, "the notebooks are open", timeout: 20) else { return }
        shot("tabs")
        let tabs = element("tabOverflowButton").label   // "All 3 tabs"
        XCTAssertLessThan(element("pagePillButton").frame.maxX, app.windows.firstMatch.frame.maxX - 8, "the page pill is inside the window")
        app.menuBars.menuBarItems["File"].click()
        shot("file menu")
        key(.escape)

        key("n", [.command, .shift])
        let name = element("folderNameField")
        if expect(name, "⇧⌘N opens the new folder form") {
            app.typeText("Pens")
            XCTAssertEqual(name.value as? String, "Pens", "every letter reaches the name")
            click("folderColour3")
            key("w", .command)
            key("f", .command)
            sleep(1)
            shot("new folder after ⌘W and ⌘F")
            XCTAssertFalse(element("findField").exists, "⌘F opens nothing behind the form")
            XCTAssertEqual(name.value as? String, "Pens", "⌘F leaves the typing in the form")
            key(.delete, .command)
            XCTAssertTrue(name.exists, "the form is still there")
            key(.escape)
            expectGone(name, "Esc closes the form")
        }
        expect(canvas, "the document is still open")
        XCTAssertEqual(element("tabOverflowButton").label, tabs, "no tab was closed behind the form")

        for item in ["Document Info", "Move…", "Tags…", "Page Template…", "Save a Copy…", "Share or Export…"] {
            menuBar("File", item)
            let sheet = app.sheets.firstMatch
            guard expect(sheet, "\(item) opens a sheet") else { continue }
            key("w", .command)
            key("d", .command)
            sleep(1)
            shot(item)
            XCTAssertTrue(sheet.exists, "\(item) stays open")
            key(.escape)
            expectGone(sheet, "Esc closes \(item)")
        }
        XCTAssertEqual(element("tabOverflowButton").label, tabs, "no tab was closed or opened behind a sheet")

        // The system's save panel, whose name field isn't one of our text views.
        menuBar("File", "Share or Export…")
        click("exportConfirm")
        if expect(element("shareExportButton"), "the export is ready", timeout: 30) {
            click("shareExportButton")
            let file = app.textFields["saveAsNameTextField"].firstMatch
            if expect(file, "the save panel", timeout: 10) {
                app.typeText("pelt")
                shot("typed in the save panel")
                XCTAssertEqual(file.value as? String, "pelt", "every letter reaches the save panel")
                key("z", .command)
                waitUntil("⌘Z undoes typing in the save panel") { file.value as? String != "pelt" }
                shot("save panel after ⌘Z")
                key(.escape)
                expectGone(file, "Esc closes the save panel")
            }
        }
        key(.escape)
        expectGone(app.sheets.firstMatch, "Esc closes the export")
        XCTAssertEqual(element("tabOverflowButton").label, tabs, "the save panel's keys leave the tabs alone")

        key("w", .command)
        waitUntil("⌘W closes one tab, not the window") { element("tabOverflowButton").label != tabs }
        expect(canvas, "⌘W leaves the window and the next document open")

        menuBar("File", "Import", "PDF…")
        sleep(2)
        shot("import")
        key(.escape)
        sleep(1)

        let left = element("tabOverflowButton").label
        key("k", .command)
        expect(element("quickOpenField"), "⌘K opens Quick Open")
        key("w", .command)
        key("k", .command)
        expectGone(element("quickOpenField"), "⌘K closes Quick Open again")
        XCTAssertEqual(element("tabOverflowButton").label, left, "⌘W closed no tab behind Quick Open")
        key("k", .command)
        expect(element("quickOpenField"), "⌘K opens Quick Open again")
        app.typeText("chem")
        XCTAssertEqual(element("quickOpenField").value as? String, "chem", "every letter reaches Quick Open")
        shot("quick open")
        key(.return)
        expectGone(element("quickOpenField"), "Return opens the document")
        shot("after quick open")

        // The Fonts panel floats over the notebook: ⌘W is for the panel.
        let open = element("tabOverflowButton").label
        menuBar("Format", "Font", "Show Fonts")
        sleep(1)
        shot("fonts panel")
        key("w", .command)
        sleep(1)
        shot("fonts panel after ⌘W")
        XCTAssertEqual(element("tabOverflowButton").label, open, "⌘W in the Fonts panel closes no tab")
    }

    // MARK: Printing

    /// The last test by name: the print panel makes macOS ask about the local network, in a window that stays over the others.
    func testZPrinting() {
        launch(["-MarginDemo", "YES"])
        guard expect(element("pageCanvas"), "the notebook is open", timeout: 20) else { return }
        let windows = app.windows.count
        key("p", .command)
        // The system's, not the one of our own sheet behind it.
        let cancel = app.buttons.matching(NSPredicate(format: "title == 'Cancel' AND identifier != 'printCancel'")).firstMatch
        guard expect(cancel, "⌘P opens the print panel", timeout: 20) else { return }
        sleep(3)
        shot("print")
        cancel.click()
        expectGone(element("printSheet"), "Cancel closes printing")
        waitUntil("the print panel is gone") { app.windows.count == windows }
        shot("after print")
    }

    // MARK: Pages in a row

    func testLeftToRightFitsTheWindow() {
        launch(["-MarginTabsFixture", "YES", "-MarginDemo", "YES", "-MarginPageDirection", "horizontal"])
        let canvas = element("pageCanvas")
        guard expect(canvas, "the notebooks are open", timeout: 20) else { return }
        sleep(1)
        shot("three pages in a row")
        XCTAssertLessThan(element("pagePillButton").frame.maxX, app.windows.firstMatch.frame.maxX - 8, "the page pill is inside the window")
        XCTAssertLessThan(canvas.frame.maxY, app.windows.firstMatch.frame.maxY - 8, "the whole page is inside the window")
        key("w", .command)
        waitUntil("one page sits in the middle") { abs(canvas.frame.midX - element("editorToolbar").frame.midX) < 3 }
        shot("one page in a row")
    }

    // MARK: Windows

    func testSettingsWindowsAndPresenting() {
        launch(["-MarginDemo", "YES"])
        let canvas = element("pageCanvas")
        guard expect(canvas, "the notebook is open", timeout: 20) else { return }

        key(",", .command)
        guard expect(element("themePicker"), "Settings") else { return }
        shot("settings")
        app.buttons["Dark"].firstMatch.click()
        sleep(1)
        shot("settings dark")
        app.buttons["Light"].firstMatch.click()
        sleep(1)
        shot("settings light")
        app.buttons["System"].firstMatch.click()
        key("w", .command)
        expectGone(element("themePicker"), "⌘W closes Settings")
        expect(canvas, "⌘W in Settings leaves the document open")

        let normal = app.windows.firstMatch.frame.width
        for round in ["first", "second"] {
            click("exportToolbarButton")
            guard expect(element("presentButton"), "Present in the share menu") else { break }
            click("presentButton")
            let page = element("presentationPage")
            guard expect(page, "presenting, \(round) time", timeout: 10) else { break }
            sleep(6)
            shot("presenting, \(round) time")
            let presenting = app.windows.containing(.any, identifier: "presentationPage").firstMatch
            XCTAssertGreaterThan(presenting.frame.width, normal, "the \(round) presentation fills the screen")
            key(.rightArrow)
            sleep(1)
            key(.escape)
            expectGone(page, "Esc ends the \(round) presentation")
            sleep(2)
        }
        shot("after presenting")

        app.activate()
        key("n", .command)
        waitUntil("⌘N opens a second window") { app.windows.count >= 2 }
        shot("two windows")
        key("h", [.command, .shift])
        let windows = app.windows.count
        key("w", .command)
        waitUntil("⌘W closes a window that shows the library") { app.windows.count == windows - 1 }
        shot("one window again")

        // Last: the menu bar is hidden in full screen, so a test can't reliably leave it. A window opened there gets a screen of
        // its own, and XCTest counts only the one in front.
        app.menuBars.menuBarItems["View"].click()
        shot("view menu")
        let enter = app.menuBars.menuItems["Enter Full Screen"]
        guard expect(enter, "View > Enter Full Screen") else { return }
        enter.click()
        waitUntil("the notebook fills the screen") { app.windows.firstMatch.frame.width > normal }
        sleep(2)
        shot("notebook full screen")
    }
}
