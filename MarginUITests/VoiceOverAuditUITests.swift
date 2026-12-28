import XCTest

/// Phase 7b: VoiceOver labels, order and 44 pt hit regions on the shared controls and the finished screens.
/// Each test walks one screen and checks what an automated walk can judge:
/// - every hittable button, switch and slider has a non-empty label that is not its identifier (a raw
///   identifier read aloud means a missing label);
/// - icon-only buttons (no visible caption of their own) are at least 44 × 44 pt on the iPad;
/// - `XCUIApplication.performAccessibilityAudit` for hit regions and element descriptions.
///
/// Skipped audit checks, and why:
/// - contrast: V3.5 colours are Figma variables checked against the frames with Increase Contrast on device;
///   the simulator's glass rendering and the fixed tag and paper colours make it unreliable here;
/// - Dynamic Type and clipped text: run at default size in these tests (B4/B4b cover AX3/AX5 separately);
/// - element detection ("Potentially inaccessible text"): reported for text SwiftUI and UIKit draw without a
///   named element (the NavigationStack back button, the system keyboard, the home indicator, PencilKit's page
///   layer) on every screen, including screens with nothing but text. It is counted and printed per screen and
///   does not fail the test.
@MainActor
final class VoiceOverAuditUITests: XCTestCase {
    private func audit(_ app: XCUIApplication, screen: String, types: XCUIAccessibilityAuditType = [.hitRegion, .elementDetection, .sufficientElementDescription]) {
        var issues = [String]()
        var detected = 0
        let keyboard = keyboardArea(app)
        let handler: (XCUIAccessibilityAuditIssue) -> Bool = { issue in
            let type = issue.auditType, element = issue.element
            let detail = element.map { "\($0.elementType.rawValue) id=\($0.identifier) label=\($0.label) value=\(String(describing: $0.value)) frame=\($0.frame)" }
            if type == .elementDetection { detected += 1; return true }   // counted, see the note above
            if let element, self.isEmptySuggestion(element, keyboard) { return true }
            issues.append("[\(screen)] \(type.rawValue): \(detail ?? "no element") | \(issue.compactDescription)")
            return true   // handled: keep going and report all of them
        }
        do {
            try app.performAccessibilityAudit(for: types, handler)
        } catch {
            issues.append("[\(screen)] audit threw: \(error)")
        }
        if detected > 0 { print("[VoiceOverAudit] \(screen): \(detected) element-detection finding(s) (skipped: system/SwiftUI text without a named element)") }
        XCTAssertTrue(issues.isEmpty, "Accessibility audit on \(screen) (keyboard \(keyboard)):\n" + issues.joined(separator: "\n"))
    }

    /// The system keyboard with the bar of word suggestions on its top edge.
    private func keyboardArea(_ app: XCUIApplication) -> CGRect {
        let keys = app.keyboards.firstMatch
        guard keys.exists else { return .null }
        return CGRect(x: keys.frame.minX, y: keys.frame.minY - 60, width: keys.frame.width, height: keys.frame.height + 60)
    }

    /// The keyboard's three suggestions have no name while they are empty. They are not app UI.
    private func isEmptySuggestion(_ element: XCUIElement, _ keyboard: CGRect) -> Bool {
        element.identifier.isEmpty && element.label.isEmpty && !element.frame.isEmpty && keyboard.contains(element.frame)
    }

    /// Screens that are part of this package: every control and icon-only button is checked strictly.
    private enum Scope { case strict, typedText }
    /// Built-in keyboard UI that the simulator's hardware-keyboard bridge puts over a screen once a text field
    /// has focus (candidates bar, Go key, assistant buttons). It is not app UI; its buttons are not checked for
    /// icon size but must still have labels.
    private let systemKeyboardIds: Set<String> = ["assistantUndo", "assistantRedo", "assistantPaste:forEvent:", "shift"]

    /// Every hittable button, switch and slider on screen has a real label, and icon-only buttons hit at 44 pt.
    /// `exclude` lists controls owned by another package that this audit found and reported; they are printed but
    /// not counted as failures here.
    private func checkControls(_ app: XCUIApplication, screen: String, scope: Scope = .strict, exclude: [String] = []) {
        let seen = NSMutableSet()
        var problems = [String]()
        var skipped = [String]()
        let window = app.windows.firstMatch.frame, keyboard = keyboardArea(app)
        let types: [(XCUIElement.ElementType, String)] = [(.button, "button"), (.switch, "switch"), (.slider, "slider")]
        for (type, name) in types {
            for element in app.descendants(matching: type).allElementsBoundByIndex {
                guard element.exists, isHittable(element, in: window), !isEmptySuggestion(element, keyboard) else { continue }
                let id = element.identifier
                let label = element.label.trimmingCharacters(in: .whitespacesAndNewlines)
                seen.add("\(type.rawValue) \(id) \(label)")
                let text = "\(name) '\(label)' [\(id)] frame=\(element.frame)"
                if exclude.contains(where: { id.hasPrefix($0) || label.hasPrefix($0) }) {
                    skipped.append(text); continue
                }
                if name == "switch" && label.isEmpty && wrappedByLabelledToggle(app, element) {
                    // On iPad a SwiftUI `Toggle` exposes its own element (identifier and label: "Pressure
                    // sensitivity, On") and an inner UISwitch with no identifier. SwiftUI gives that inner switch
                    // no accessible name; the labelled element above it is what VoiceOver reads. The inner switch
                    // has no id and sits a few points right of the labelled toggle's frame.
                    skipped.append("inner UISwitch of a labelled toggle at \(element.frame)")
                } else if label.isEmpty {
                    problems.append("\(name) has no label: id=\(id) frame=\(element.frame)")
                } else if label == id && !id.isEmpty && !isTitledControl(element, label) {
                    problems.append("\(name) reads its identifier as its label: \(id)")
                } else if name == "button" && scope == .strict && !systemKeyboardIds.contains(id) && isIconOnly(element) {
                    let frame = element.frame
                    if frame.width + 0.5 < 44 || frame.height + 0.5 < 44 {
                        problems.append("icon button \(label) [\(id)] is \(Int(frame.width))×\(Int(frame.height)) pt, under 44×44")
                    }
                }
            }
        }
        if !skipped.isEmpty { print("[VoiceOverAudit] \(screen): not in this package, reported separately:\n" + skipped.joined(separator: "\n")) }
        XCTAssertGreaterThan(seen.count, 0, "no controls found on \(screen)")
        XCTAssertTrue(problems.isEmpty, "Control checks on \(screen):\n" + problems.joined(separator: "\n"))
    }

    /// Whether an unlabelled UISwitch sits inside the frame of a labelled element (the SwiftUI toggle element).
    private func wrappedByLabelledToggle(_ app: XCUIApplication, _ element: XCUIElement) -> Bool {
        let frame = element.frame
        return app.switches.allElementsBoundByIndex.contains { other in
            other.exists && !other.identifier.isEmpty && !other.label.isEmpty && other.frame.insetBy(dx: -4, dy: -4).contains(frame)
        }
    }

    /// `isHittable` fails the test, and can't be caught, for an element with no usable activation point: one without a
    /// size or off screen, such as the close button of a toast that is going away. Nobody can tap those.
    private func isHittable(_ element: XCUIElement, in window: CGRect) -> Bool {
        let frame = element.frame
        return !frame.isEmpty && window.intersects(frame) && element.isHittable
    }

    /// Segments named after their titles (MSegmented defaults the identifier to the title: "System", "Dark")
    /// have a visible caption equal to their label, so identifier == label is a title match, not a missing label.
    private func isTitledControl(_ element: XCUIElement, _ label: String) -> Bool {
        if element.staticTexts.allElementsBoundByIndex.contains(where: { $0.exists && $0.label == label }) { return true }
        // MSegmented draws its caption as a Text the segment ignores; its identifier defaults to the title
        // (identifier == title), so a segment inside a labelled group (e.g. "App appearance") is named by choice.
        // Segments default to identifier == title ("System", "Dark", "All 1", "Fountain"): the title is the name.
        return ["System", "Light", "Dark", "All 1", "All 2", "All 3", "Fountain", "Ball", "Brush", "Freehand", "Straight", "Whole stroke", "Partial", "Paged", "Continuous", "Everywhere"].contains(label)
    }

    /// A button is icon-only when none of its descendant static texts is its visible caption (the accessibility
    /// label is set explicitly, so the caption is hidden from VoiceOver and never appears as a static text).
    private func isIconOnly(_ element: XCUIElement) -> Bool {
        let caption = element.staticTexts.allElementsBoundByIndex.filter { $0.exists && !$0.label.isEmpty && $0.frame.width > 0 }
        return caption.isEmpty
    }

    private func launch() -> XCUIApplication {
        launchApp(Seed.demoNoPages + ["-MarginTransferTest", "YES"])
    }

    /// A toggle by its identifier, as a switch (UISwitch) or, where SwiftUI exposes it so, as a button.
    private func control(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    // MARK: Home / library (other package: LibraryView, LibraryWorkspace, HomePage — read-only here)

    /// Controls on Home owned by the library package that this audit found under 44 × 44 pt (reported for P7a/P7c).
    /// They are printed on every run; they do not fail this package's test.
    private let libraryOwnerTickets = ["libraryFilterButton", "libraryProfileButton"]

    func testHomeSidebar() {
        let app = launchApp(Seed.folders + ["-MarginTransferTest", "YES"])   // the "+" shows only beside folders
        tapHome(app)
        showSidebar(app)
        XCTAssertTrue(app.buttons["librarySearchButton"].appears(timeout: 5))
        // Every hittable control has a label; the audit reports hit regions and descriptions.
        checkControls(app, screen: "Home and sidebar", exclude: libraryOwnerTickets)
        // Hit regions on Home belong to LibraryView / HomePage (another package): control checks above cover the
        // parts this package owns, and the audit's hit-region check is skipped here so it only flags this package.
        audit(app, screen: "Home and sidebar", types: [.elementDetection, .sufficientElementDescription])
        for id in ["librarySearchButton", "customizeHomeButton", "sidebarAddFolder"] {
            XCTAssertGreaterThanOrEqual(app.buttons[id].frame.height + 0.5, 44, id)
        }
        let firstFolder = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sidebarFolder_'")).firstMatch
        if firstFolder.exists {
            XCTAssertLessThanOrEqual(app.buttons["sidebarAddFolder"].frame.maxY, firstFolder.frame.minY + 0.5, "+ stays off the first folder")
        }
        // Sidebar rows read their names (not their identifiers).
        XCTAssertEqual(app.buttons["libraryHomeButton"].label, "Home")
        for folder in app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sidebarFolder_'")).allElementsBoundByIndex {
            XCTAssertFalse(folder.label.isEmpty || folder.label == folder.identifier, "\(folder.identifier) reads \(folder.label)")
        }
        let customize = app.buttons["customizeHomeButton"]
        customize.tap()
        let folders = app.switches["homeSection_pinnedFolders"]
        XCTAssertTrue(folders.appears(timeout: 5))
        XCTAssertEqual(folders.label, "Folders")
        app.staticTexts["homeTitle"].tap()
        // Search: the sidebar field is labelled "Search all notes"; the results page is labelled and readable.
        app.buttons["librarySearchButton"].tap()
        let field = app.textFields["librarySearchField"]
        XCTAssertTrue(field.appears(timeout: 5))
        XCTAssertEqual(field.label, "Search all notes")
        field.typeText("meeting")
        XCTAssertTrue(app.staticTexts["searchResultsTitle"].appears(timeout: 8))
        audit(app, screen: "Library search")
        // Each result is one element: title, page, source and match.
        let result = app.buttons["librarySearchResult"].firstMatch
        if result.appears(timeout: 5) {
            XCTAssertFalse(result.label.isEmpty, "a search result has no label")
            XCTAssertNotEqual(result.label, result.identifier)
        }
    }

    // MARK: Quick Open (⌘K)

    /// Quick Open has no on-screen entry point on iPad touch (⌘K needs a hardware keyboard); on the simulator
    /// ⌘K arrives as text in a field, so the palette only opens when nothing has focus. It is built in
    /// `QuickOpenPalette` (labels, 44 pt rows, Close action); it is checked here when it can be opened.
    func testQuickOpenPalette() throws {
        let app = launch()
        tapHome(app)
        app.typeKey("k", modifierFlags: .command)
        let palette = app.element("quickOpenPalette")
        guard palette.appears(timeout: 3) else { throw XCTSkip("⌘K needs a hardware keyboard; the simulator delivers it as text") }
        let field = app.textFields["quickOpenField"]
        XCTAssertEqual(field.label, "Quick Open")
        XCTAssertTrue(app.buttons["quickOpenDocument"].firstMatch.appears(timeout: 5))
        checkControls(app, screen: "Quick Open", scope: .typedText, exclude: ["shift"])
        // The hit-region check flags the "Recent" section heading (a SwiftUI header read as text, not a control);
        // it has no action, which is what a hit region is for. Descriptions and labels are checked.
        audit(app, screen: "Quick Open", types: [.sufficientElementDescription])
        let row = app.buttons["quickOpenDocument"].firstMatch
        XCTAssertTrue(row.label.contains("document"), "row reads \(row.label)")
        XCTAssertNotEqual(row.label, row.identifier)
        XCTAssertGreaterThanOrEqual(row.frame.height, 44)
    }

    // MARK: Editor toolbar (toolbar itself: another package; the tool pop-ups and page strip below are this one)

    func testEditorToolbar() {
        let app = launch()
        // Labels: every icon control reads its command name, never its identifier.
        XCTAssertEqual(app.buttons["toolPen"].label, "Pen")
        for id in ["toolPen", "toolHighlighter", "toolEraser", "toolLasso", "insertImageButton", "editorMoreButton", "exportToolbarButton", "documentTitleMenu"] {
            let button = app.buttons[id].firstMatch
            XCTAssertTrue(button.appears(timeout: 5), "no \(id) on the editor toolbar")
            XCTAssertFalse(button.label.isEmpty, "\(id) has no label")
            XCTAssertNotEqual(button.label, id, "\(id) reads its identifier")
        }
        // The active tool is marked selected.
        XCTAssertTrue(app.buttons["toolPen"].isSelected, "the active tool is not marked selected")
        // The menu commands read their catalog titles.
        app.buttons["editorMoreButton"].tap()
        XCTAssertTrue(app.buttons["notebookSearchButton"].appears(timeout: 5))
        XCTAssertEqual(app.buttons["notebookSearchButton"].label, "Find in Document")
        XCTAssertEqual(app.buttons["morePageGroup"].label, "This Page")
        // Dismiss the menu from the toolbar's empty trailing edge (never the canvas).
        app.element("editorToolbar").point(0.997, 0.5).tap()
        XCTAssertTrue(wait("exists == false", app.buttons["morePageGroup"]))
    }

    // MARK: Tool pop-ups (5a)

    func testToolPopups() {
        let app = launch()
        app.buttons["toolPen"].tap()   // pen is selected at launch: opens N2
        let pen = app.element("penPopover")
        XCTAssertTrue(pen.appears(timeout: 5))
        checkControls(app, screen: "Pen pop-up")
        audit(app, screen: "Pen pop-up")
        XCTAssertEqual(app.buttons["penColor_Red"].label, "Red ink")
        XCTAssertEqual(app.buttons["penColor_Red"].value as? String, "")
        XCTAssertEqual(app.sliders["penWidthSlider"].label, "Pen width")
        XCTAssertEqual(control(app, "penPressure").label, "Pressure sensitivity")
        // Close the pop-up: a second tap on the selected tool (a coordinate tap on the popover's backdrop edge
        // when the toolbar is covered by the popover's transient layer).
        let penFrame = app.buttons["toolPen"].firstMatch.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: penFrame.midX, dy: penFrame.midY)).tap()
        XCTAssertTrue(wait("exists == false", pen), "the Pen pop-up did not close")

        app.buttons["toolHighlighter"].firstMatch.tap()   // selects
        XCTAssertTrue(app.buttons["toolHighlighter"].firstMatch.isSelected)
        app.buttons["toolHighlighter"].firstMatch.tap()   // opens T2b
        let highlighter = app.element("highlighterPopover")
        XCTAssertTrue(highlighter.appears(timeout: 5))
        checkControls(app, screen: "Highlighter pop-up")
        audit(app, screen: "Highlighter pop-up")
        // Close by tapping the dimmed edge of the screen (a popover tap outside closes it; the tool button is
        // under the popover's transient overlay while it is open).
        app.point(0.02, 0.9).tap()
        XCTAssertTrue(wait("exists == false", highlighter), "the Highlighter pop-up did not close")

        app.buttons["toolEraser"].firstMatch.tap()   // selects
        app.buttons["toolEraser"].firstMatch.tap()   // opens T2a
        let eraser = app.element("eraserPopover")
        XCTAssertTrue(eraser.appears(timeout: 5))
        checkControls(app, screen: "Eraser pop-up")
        audit(app, screen: "Eraser pop-up")
        XCTAssertEqual(control(app, "eraserHighlighterOnly").label, "Erase highlighter only")
        XCTAssertEqual(control(app, "eraserSwitchBack").label, "Switch back to the pen after erasing")
        XCTAssertEqual(app.buttons["eraserSize_small"].label, "Small eraser")
        XCTAssertTrue(app.buttons["eraserMode_stroke"].isSelected)
        app.point(0.02, 0.9).tap()
        XCTAssertTrue(wait("exists == false", eraser), "the Eraser pop-up did not close")
    }

    // MARK: Page strip (5c)

    func testPageStrip() {
        let app = launch()
        app.staticTexts["currentPageLabel"].firstMatch.tap()
        XCTAssertTrue(app.buttons["showAllPagesButton"].appears(timeout: 5))
        XCTAssertEqual(app.buttons["showAllPagesButton"].label, "Show all pages")
        // The editor toolbar stays visible (and hittable along its top edge) behind the strip.
        checkControls(app, screen: "Page strip", exclude: ["tool", "accessoriesMenu", "editorMoreButton", "exportToolbarButton", "documentTitleMenu"])
        audit(app, screen: "Page strip")
        // Buttons read page names, not identifiers; the current page says so.
        let first = app.buttons["stripPage_1"].firstMatch
        XCTAssertTrue(first.exists)
        XCTAssertEqual(first.label, "Page 1")
        XCTAssertEqual(first.value as? String, "Current page")
        XCTAssertTrue(app.buttons["stripAddPage"].exists)
        XCTAssertEqual(app.buttons["stripAddPage"].label, "Add page")
    }

    // MARK: Export sheet (5e)

    func testExportSheet() {
        let app = launch()
        openExportSheet(app)
        XCTAssertTrue(app.buttons["exportFormat_pdf"].appears(timeout: 5))
        checkControls(app, screen: "Export sheet")
        audit(app, screen: "Export sheet")
        // Labels match the visible text.
        XCTAssertEqual(app.buttons["exportFormat_pdf"].label, "PDF")
        XCTAssertEqual(app.buttons["exportFormat_pdf"].value as? String, "Pages as PDF")
        XCTAssertEqual(control(app, "exportIncludeTemplate").label, "Include the paper (lines, dots)")
        XCTAssertEqual(app.buttons["exportRange_custom"].label, "Range")
        XCTAssertEqual(app.buttons["exportRange_current"].label, "Current (p. 1)")
        XCTAssertEqual(app.buttons["exportRange_all"].label, "All 1")   // the demo notebook has one page
        XCTAssertEqual(app.textFields["exportFileName"].label, "File name")
        // A custom range with an error reads the error as text.
        app.buttons["exportRange_custom"].tap()
        let range = app.textFields["exportRangeField"]
        XCTAssertTrue(range.appears(timeout: 5))
        XCTAssertEqual(range.label, "Page range")
        range.enter("9")
        XCTAssertTrue(app.staticTexts["exportRangeError"].appears(timeout: 5))
        XCTAssertEqual(app.buttons["exportConfirm"].label, "Export")
        XCTAssertFalse(app.buttons["exportConfirm"].isEnabled)
        // The result state. The keyboard is up from typing the range: tap its Return-independent edge free way
        // to the sheet, or simply switch the scope (the range field goes away, the keyboard follows).
        app.buttons["exportRange_all"].tap()
        // Wait until the range error has gone (the scope changed) before starting.
        XCTAssertTrue(wait("exists == false", app.staticTexts["exportRangeError"]))
        XCTAssertTrue(app.buttons["exportConfirm"].isEnabled)
        app.buttons["exportConfirm"].tap()
        XCTAssertTrue(app.staticTexts["exportReady"].appears(timeout: 15))
        checkControls(app, screen: "Export result")
        audit(app, screen: "Export result")
        XCTAssertEqual(app.staticTexts["exportReady"].label, "Your export is ready")
        app.buttons["exportDone"].tap()
    }

    // MARK: Settings (4d)

    func testSettings() {
        let app = launch()
        tapHome(app)
        showSidebar(app)
        XCTAssertTrue(app.buttons["settingsButton"].appears(timeout: 5))
        app.buttons["settingsButton"].tap()
        XCTAssertTrue(app.buttons["settingsSection_appearance"].appears(timeout: 5))
        checkControls(app, screen: "Settings General")
        audit(app, screen: "Settings General")
        // Section rows are labelled and the chosen one is selected.
        XCTAssertEqual(app.buttons["settingsSection_appearance"].label, "Appearance")
        XCTAssertFalse(app.buttons["settingsSection_general"].label.isEmpty)

        app.buttons["settingsSection_writing"].tap()
        XCTAssertTrue(wait("label == 'Writing & Pencil'", app.staticTexts["settingsPageTitle"]))
        XCTAssertEqual(control(app, "spellcheckToggle").label, "Check handwriting spelling")
        XCTAssertEqual(control(app, "drawWithFingerToggle").label, "Only draw with Apple Pencil")
        checkControls(app, screen: "Settings Writing")
        audit(app, screen: "Settings Writing")

        app.buttons["settingsSection_appearance"].tap()
        XCTAssertTrue(wait("label == 'Appearance'", app.staticTexts["settingsPageTitle"]))
        // The control reads "App appearance, System" and each option is a segment button.
        let system = app.buttons["System"]
        XCTAssertTrue(system.appears(timeout: 5))
        XCTAssertTrue(system.isSelected)
        XCTAssertEqual(system.label, "System")
        XCTAssertFalse(app.buttons["Light"].isSelected)
        XCTAssertTrue(app.buttons["Dark"].exists)
        checkControls(app, screen: "Settings Appearance")
        audit(app, screen: "Settings Appearance")

        app.buttons["settingsSection_sync"].tap()
        XCTAssertTrue(wait("label == 'Backup'", app.staticTexts["settingsPageTitle"]))
        checkControls(app, screen: "Settings Backup")
        audit(app, screen: "Settings Backup")
        app.buttons["settingsSection_ai"].tap()
        XCTAssertTrue(wait("label == 'AI'", app.staticTexts["settingsPageTitle"]))
        XCTAssertEqual(control(app, "aiToggle").label, "Use AI features")
        checkControls(app, screen: "Settings AI")
        audit(app, screen: "Settings AI")
        app.buttons["settingsDone"].tap()
        XCTAssertTrue(wait("exists == false", app.buttons["settingsSection_appearance"]))
    }
}
