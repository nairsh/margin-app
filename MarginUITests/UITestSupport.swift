import XCTest

// Shared launch, wait and screenshot helpers for the iPad UI tests. Navigation helpers (tapHome, tapMoreItem, …)
// are in UITestNavigation.swift.

/// Launch-argument fixtures. Each flag seeds data in DEBUG builds only, inside the disposable UI-test library
/// (`-MarginUITestReset`); the app reads them once in App/Platform/TestHooks.swift and the seeds live in
/// App/Debug/*Fixture.swift.
enum Seed {
    /// The demo notebook "Welcome to Margin", open in the editor.
    static let demo = ["-MarginDemo", "YES"]
    /// The demo notebook with the page sidebar hidden.
    static let demoNoPages = demo + ["-MarginShowPages", "NO"]
    /// Demo plus "Chemistry" and "Research Notes", all open as tabs (App/Debug/TabsFixture.swift).
    static let tabs = demo + ["-MarginTabsFixture", "YES"]
    /// Demo page with a highlight, two strokes timed into a 6 s recording and 3 due flashcards; a fake microphone
    /// (App/Debug/AudioCardsFixture.swift).
    static let audioCards = demo + ["-MarginAudioCardsFixture", "YES", "-MarginFakeRecorder", "YES"]
    /// Demo with the School, Projects and Archive folders (App/Debug/FoldersFixture.swift).
    static let folders = demoNoPages + ["-MarginFoldersFixture", "YES"]
    /// Transfer and reflow fixtures; exports wait 2 s and show their result in the sheet (App/Debug/TransfersFixture.swift).
    static let transfers = demoNoPages + ["-MarginTransfersFixture", "YES", "-MarginTransferTest", "YES"]
    /// An empty library (the app opens on it); Insert Image offers a fixture image.
    static let testImage = ["-MarginTestImage", "YES", "-MarginShowPages", "NO"]
    /// Version history, deleted pages and links, with Version History in the toolbar (App/Debug/HistoryFixture.swift).
    static let history = demo + ["-MarginHistoryFixture", "YES", "-MarginUITestToolbarLayout", "+pen,+versionHistory"]

    /// Typed text on pages 2 and 3, misspelled handwriting OCR on page 1, and a fake on-device model that answers
    /// citing [1] (App/Debug/AIFixture.swift).
    static func ai(on: Bool = true, spellcheck: Bool = false) -> [String] {
        demo + ["-MarginAIFixture", "YES", "-MarginFakeAI", "YES",
                "-MarginAIOn", on ? "YES" : "NO", "-MarginSpellcheckOn", spellcheck ? "YES" : "NO"]
    }
}

@MainActor
extension XCUIElement {
    /// `waitForExistence`, but true at once when the element is already there: XCTest's first check comes about 1 s
    /// after the wait starts, and the suite has hundreds of these waits.
    func appears(timeout: TimeInterval) -> Bool { exists || waitForExistence(timeout: timeout) }

    /// Waits until the element is there, then taps it; fails with `message` when it doesn't come.
    func waitAndTap(_ message: String? = nil, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(appears(timeout: timeout), message ?? "\(self) did not appear", file: file, line: line)
        tap()
    }

    /// Focuses the field, deletes `clearing` characters before the cursor and types `text`.
    func enter(_ text: String, clearing: Int = 0, file: StaticString = #filePath, line: UInt = #line) {
        waitAndTap(file: file, line: line)
        typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: clearing) + text)
    }

    /// The point at `x`, `y` as fractions of the element's width and height.
    func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }

    /// A quick drag between two points, as `point` counts them: one stroke, or one lasso, on a page canvas.
    func drag(from start: (CGFloat, CGFloat), to end: (CGFloat, CGFloat)) {
        point(start.0, start.1).press(forDuration: 0.05, thenDragTo: point(end.0, end.1))
    }
}

@MainActor
extension XCUIApplication {
    /// The first page canvas. Its value says what the page holds ("4 elements; paper=lined; …"; the app's `canvasSummary`).
    var pageCanvas: XCUIElement { otherElements["pageCanvas"].firstMatch }

    /// The first page canvas whose value contains `text`, e.g. "paper=grid".
    func pageCanvas(showing text: String) -> XCUIElement { pageCanvas(where: "value CONTAINS %@", text) }

    /// The first page canvas that matches an NSPredicate format, e.g. "value BEGINSWITH '1 elements'".
    func pageCanvas(where format: String, _ args: Any...) -> XCUIElement {
        otherElements.matching(identifier: "pageCanvas").matching(NSPredicate(format: format, argumentArray: args)).firstMatch
    }

    /// The first element with this identifier, whatever kind SwiftUI makes of it.
    func element(_ id: String) -> XCUIElement { descendants(matching: .any)[id].firstMatch }

    /// The first button that matches an NSPredicate format. Menu items don't always carry their identifier: find those by label.
    func button(where format: String, _ args: Any...) -> XCUIElement {
        buttons.matching(NSPredicate(format: format, argumentArray: args)).firstMatch
    }

    /// Tab identifiers carry the notebook id (titles can repeat); tests find a tab by its title label.
    func documentTab(_ title: String) -> XCUIElement {
        button(where: "identifier BEGINSWITH 'documentTab_' AND label == %@", title)
    }
}

@MainActor
extension XCTestCase {
    /// Launches a fresh app (`-MarginUITestReset YES` plus `arguments`), in dark mode if asked. Waits up to
    /// `canvasTimeout` seconds for the page canvas; pass nil when the app opens on the library. The window is full screen.
    @discardableResult
    /// `gettingStarted`: Home's "Get started" row, which small libraries have, shows.
    func launchApp(_ arguments: [String] = [], dark: Bool = false, gettingStarted: Bool = false, canvasTimeout: TimeInterval? = 15) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-MarginUITestReset", "YES"] + arguments
        if !gettingStarted { app.launchArguments += ["-MarginGettingStartedClosed", "YES"] }
        if dark { app.launchArguments += ["-MarginUITestDark", "YES"] }
        app.launch()
        if let canvasTimeout {
            XCTAssertTrue(app.pageCanvas.appears(timeout: canvasTimeout))
        }
        // The system sometimes brings back an older window size, although the test that changed it restored it.
        restoreFullScreen(app)
        return app
    }

    /// Quits the app and opens it again on the same library and settings.
    func relaunch(_ app: XCUIApplication, _ arguments: [String] = []) {
        app.terminate()
        app.launchArguments += ["-MarginUITestResume", "YES"] + arguments
        app.launch()
    }

    /// Turns the iPad to landscape until the test ends. Call it before the launch. It goes back to portrait, not to the
    /// starting value: a freshly booted simulator reports .unknown, which rotates nothing.
    func useLandscape() {
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
    }

    /// Waits for `element` to match `format` (an NSPredicate format with `args`).
    /// This and `waitFor` check once straight away: XCTest's own first check comes about 1 s after the wait starts,
    /// which cost every test a second per wait even when the condition already held.
    func wait(_ format: String, _ element: XCUIElement, _ args: Any..., timeout: TimeInterval = 10) -> Bool {
        let predicate = NSPredicate(format: format, argumentArray: args)
        // Only read an attribute of an element that exists: reading one that doesn't fails the test.
        return (element.exists && predicate.evaluate(with: element))
            || XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
    }

    /// Waits for `condition` to become true.
    func waitFor(timeout: TimeInterval = 10, _ condition: @escaping () -> Bool) -> Bool {
        condition()
            || XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)], timeout: timeout) == .completed
    }

    /// Waits for the page canvas to report `count` elements (its value starts "<count> elements").
    func waitCount(_ count: Int, _ canvas: XCUIElement) -> Bool {
        wait("value BEGINSWITH %@", canvas, "\(count) elements")
    }

    /// Waits until the element's frame is the same on two reads in a row (scrolling and window resizes settle).
    /// The time is generous because one read can take 4 s on GitHub's machines; it ends as soon as two agree.
    func waitStill(_ element: XCUIElement, timeout: TimeInterval = 25, file: StaticString = #filePath, line: UInt = #line) {
        var last = CGRect.null
        let still = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let frame = element.frame
            defer { last = frame }
            return !frame.isEmpty && frame == last
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [still], timeout: timeout), .completed, "Still moving: \(element.frame)", file: file, line: line)
    }

    /// Taps an item of a menu that is still opening, once it stopped moving: a tap on a moving item can miss it.
    func tapMenuItem(_ label: String, _ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let item = app.button(where: "label == %@", label)
        XCTAssertTrue(item.appears(timeout: 5), label, file: file, line: line)
        waitStill(item, file: file, line: line)
        item.tap()
    }

    /// Attaches a screenshot of `app` (or the whole screen) to the test result and saves it as
    /// `.build/ui-shots/<TestClass>/<name>.jpg` in the repository.
    func shot(_ name: String, _ app: XCUIApplication? = nil) {
        var image = XCUIScreen.main.screenshot().image
        if let app {
            // `app.screenshot()` takes its size from the window but starts at the screen's corner.
            let window = app.windows.firstMatch.frame, full = image
            image = UIGraphicsImageRenderer(size: window.size).image { _ in full.draw(at: CGPoint(x: -window.minX, y: -window.minY)) }
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/ui-shots/\(type(of: self))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? image.jpegData(compressionQuality: 0.8)?.write(to: dir.appendingPathComponent("\(name).jpg"))
    }

    /// Drags the iPad window down to compact width (≤ 520 pt). The system remembers the size
    /// across launches, so teardown widens it again for later classes. `left` is where the corner is dragged to.
    func narrowWindow(_ app: XCUIApplication, left: CGFloat = 0.49) {
        let window = app.windows.firstMatch
        addTeardownBlock { @MainActor in self.restoreFullScreen(app) }
        if window.frame.width > 600 {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.992, dy: 0.994)).press(forDuration: 0.1,
                thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: left, dy: 0.8)), withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        XCTAssertTrue(waitFor { window.frame.width <= 520 })
    }

    /// Drags the iPad window back to the full display, width and height: the system remembers its size across launches.
    /// Checking only the width once left a shorter window, pushed down the screen, for every later class.
    func restoreFullScreen(_ app: XCUIApplication) {
        let w = app.windows.firstMatch
        guard app.state == .runningForeground, w.exists else { return }
        // The home screen's frame is the whole display, but it stays the portrait one when the iPad is turned.
        let display = XCUIApplication(bundleIdentifier: "com.apple.springboard").frame.size
        let short = min(display.width, display.height), long = max(display.width, display.height)
        let turned = XCUIDevice.shared.orientation.isLandscape
        let screen = CGSize(width: turned ? long : short, height: turned ? short : long)
        func full() -> Bool { w.frame.width > screen.width - 40 && w.frame.height > screen.height - 40 }
        // The window may still be turning with the iPad: a drag now would make a full one smaller.
        if waitFor(timeout: 3, full) { return }
        for _ in 0..<3 where !full() {
            let corner = CGVector(dx: screen.width - w.frame.minX - 1, dy: screen.height - w.frame.minY - 1)
            w.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.994)).press(forDuration: 0.1,
                thenDragTo: w.coordinate(withNormalizedOffset: .zero).withOffset(corner), withVelocity: .slow, thenHoldForDuration: 0.3)
            _ = waitFor { full() }
        }
        XCTAssertTrue(full(), "Window not restored to the full display: \(w.frame) in \(screen)")
    }

    /// The element lies inside the app window (1 pt tolerance): nothing is clipped.
    func assertInsideWindow(_ app: XCUIApplication, _ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(window.insetBy(dx: -1, dy: -1).contains(element.frame), "\(element.identifier) clipped: \(element.frame) in \(window)",
                      file: file, line: line)
    }

    /// Each button exists, is hittable, at least 44 pt tall, labelled and inside the window.
    func assertControls(_ app: XCUIApplication, _ ids: [String], file: StaticString = #filePath, line: UInt = #line) {
        for id in ids {
            let button = app.buttons[id]
            XCTAssertTrue(button.appears(timeout: 5), id, file: file, line: line)
            XCTAssertTrue(button.isHittable, id, file: file, line: line)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44, id, file: file, line: line)
            XCTAssertFalse(button.label.isEmpty, id, file: file, line: line)
            assertInsideWindow(app, button, file: file, line: line)
        }
    }
}

// MARK: Lasso

@MainActor
extension XCTestCase {
    /// Lassoes a rectangle of the first page (as `XCUIElement.drag` counts it) and waits for the selection.
    func lasso(from start: (CGFloat, CGFloat), to end: (CGFloat, CGFloat), _ app: XCUIApplication) {
        chooseRectangleLasso(app)
        app.pageCanvas.drag(from: start, to: end)
        XCTAssertTrue(app.otherElements["selectionBox"].firstMatch.appears(timeout: 5))
    }

    /// Lassoes the demo page's three strokes, not its text box.
    func lassoDemoStrokes(_ app: XCUIApplication) {
        lasso(from: (0.06, 0.245), to: (0.75, 0.44), app)
    }
}

/// "1.0,2.0,3.0" as numbers.
func numbers(_ list: some StringProtocol, separator: Character = ",") -> [Double] {
    list.split(separator: separator).compactMap { Double($0) }
}

/// The numbers of one field of a canvas value: "…; lastStroke=1.0,2.0,3.0,4.0; …" gives [1, 2, 3, 4].
func numbers(after key: String, in value: String, separator: Character = ",") -> [Double] {
    guard let range = value.range(of: key) else { return [] }
    return numbers(value[range.upperBound...].prefix { $0 != ";" }, separator: separator)
}

// MARK: Library

@MainActor
extension XCTestCase {
    /// Shows the library's documents with the New button.
    func showLibrary(_ app: XCUIApplication) {
        XCTAssertTrue(app.buttons["newButton"].appears(timeout: 10))
    }

    /// Imports the generated PDF (`-MarginTestPDFPages <n>`) from the library's New menu. The app opens in the demo notebook.
    func importTestPDF(_ app: XCUIApplication) {
        tapHome(app)
        app.buttons["newButton"].tap()
        app.buttons["importPDFFixture"].tap()
    }

    /// New → New document…, typed title, Create; waits for the editor.
    func createNotebook(_ name: String, _ app: XCUIApplication) {
        app.buttons["newButton"].tap(); app.buttons[newNotebookFormItem].tap()
        let title = app.textFields["notebookTitleField"]
        guard title.appears(timeout: 5) else {
            shot("Notebook form failed to appear", app)
            XCTFail("The New Notebook form did not appear")
            return
        }
        // The simulator keyboard sometimes drops characters typed right after it appears; retype until it sticks.
        for _ in 0..<3 where title.value as? String != name {
            title.tap(); title.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40) + name)
        }
        // Dismissing the keyboard moves the sheet. Finish that transition before
        // targeting its toolbar, rather than tapping a stale toolbar position.
        // iOS 27 can list the key while it is off screen (no on-screen keyboard); tapping it then fails the test.
        let hideKeyboard = app.buttons["Hide keyboard"]
        if hideKeyboard.exists && hideKeyboard.isHittable { hideKeyboard.tap() }
        XCTAssertEqual(title.value as? String, name)
        let create = app.buttons[createNotebookFormButton]
        XCTAssertTrue(create.appears(timeout: 5))
        create.tap()
        XCTAssertTrue(app.pageCanvas.appears(timeout: 10))
    }

    /// New → New Folder with a colour and symbol; waits for its sidebar row.
    func createFolder(_ name: String, color: Int, symbol: String, _ app: XCUIApplication) {
        app.buttons["newButton"].tap(); app.buttons["newFolderMenuItem"].tap()
        app.textFields["folderNameField"].enter(name + "\n")
        app.buttons["folderColour\(color)"].tap()
        XCTAssertTrue(app.buttons["folderColour\(color)"].isSelected)
        app.buttons["folderSymbol_\(symbol)"].tap()
        XCTAssertTrue(app.buttons["folderSymbol_\(symbol)"].isSelected)
        app.buttons["createFolderButton"].tap()
        XCTAssertTrue(app.buttons["sidebarFolder_\(name)"].appears(timeout: 5))
    }
}

/// Shows the workspace sidebar unless it is already there (hidden with the toggle, the tab row shows the toggle).
@MainActor func showSidebar(_ app: XCUIApplication) {
    // Settings is only there; New is on a narrow window's page too.
    if !app.buttons["settingsButton"].exists { app.buttons["toggleSidebarButton"].firstMatch.tap() }
    XCTAssertTrue(app.buttons["settingsButton"].appears(timeout: 5))
}

/// A SwiftUI Toggle in a Form: tap the switch itself, not the row.
@MainActor func flip(_ toggle: XCUIElement) {
    let inner = toggle.switches.firstMatch
    if inner.exists { inner.tap() } else { toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5)).tap() }
}

@MainActor
extension XCTestCase {
    func tapMoreSwitch(_ id: String, _ app: XCUIApplication) {
        openMoreMenu(at: id, app)
        let toggle = app.switches[id].firstMatch
        revealDocumentItem(toggle, app)
        flip(toggle)
        XCTAssertTrue(wait("value == '0'", toggle))
        dismissDocumentMenu(app)
    }
}

/// Taps an alert button at its centre: on the iOS 27 simulator XCUITest computes no hit point for alert buttons
/// ({-1, -1}), so a plain `tap()` lands nowhere and the alert stays open.
@MainActor func tapAlertButton(_ identifier: String, _ app: XCUIApplication) {
    let button = app.alerts.buttons[identifier].firstMatch
    XCTAssertTrue(button.appears(timeout: 5), "no alert button \(identifier)")
    let frame = button.frame
    app.point(0, 0).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
    XCTAssertTrue(button.waitForNonExistence(timeout: 10), "the alert stayed open after \(identifier)")
}
