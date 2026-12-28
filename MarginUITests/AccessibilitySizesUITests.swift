import XCTest

/// P7a: Dynamic Type through AX5 (Figma B4 `139:84674` at AX3, B4b `148:167854` at AX5) and Increase Contrast /
/// Reduce Transparency foundations (R1a Light·IC, R2 Dark·IC, N12 Light·IC).
///
/// Content size is set with UIKit's launch argument (`-UIPreferredContentSizeCategoryName`).
/// B4 also covers the accessibility2 argument used by the original handoff tests. Increase Contrast is the system setting: turn it on for the simulator with
/// `xcrun simctl ui <sim> increase_contrast enabled` before running `testHomeIncreasedContrastScreenshots`, and back
/// to `disabled` afterwards; those two IC screenshots are taken with it on. Dark mode uses the launch argument
/// `-MarginUITestDark YES` (Light·IC / Dark·IC).
@MainActor
final class AccessibilitySizesUITests: XCTestCase {
    private let ax2 = "UICTContentSizeCategoryAccessibilityL"
    private let ax3 = "UICTContentSizeCategoryAccessibilityXL"
    private let ax5 = "UICTContentSizeCategoryAccessibilityXXXL"

    /// B4 (AX3) and B4b (AX5): Home lists documents and the shared controls grow with Dynamic Type.
    func testHomeAtAX3AndAX5() {
        for (size, expected, width, name) in [(ax2, "accessibility2", 360.0, "home-ax2"),
                                               (ax3, "accessibility3", 360.0, "w3-l5-b4-ax3"),
                                               (ax5, "accessibility5", 400.0, "w3-l5-b4b-ax5")] {
            home(size: size, name: name, expectedType: expected, sidebarWidth: width)
        }
    }

    /// Upright, beside the sidebar, the controls take a second row.
    func testHomeControlsAtAX5InPortrait() {
        let app = launchApp(["-MarginScreenshotState", "library-home", "-UIPreferredContentSizeCategoryName", ax5], canvasTimeout: nil)
        XCTAssertTrue(app.staticTexts["homeTitle"].appears(timeout: 15))
        for id in ["libraryFilterButton", "selectButton", "sortButton", "customizeHomeButton", "homeNewButton"] {
            XCTAssertTrue(app.buttons[id].appears(timeout: 5) && app.buttons[id].isHittable, id)
            inside(app, app.buttons[id])
        }
        shot("home-ax5-portrait", app)
        app.buttons["customizeHomeButton"].tap()
        XCTAssertTrue(app.switches["homeSection_pinnedFolders"].appears(timeout: 5))
        shot("home-ax5-portrait-customize", app)
        app.staticTexts["homeTitle"].point(0.5, 0.5).tap()
        app.buttons["sortButton"].tap()
        XCTAssertTrue(app.buttons["Name"].firstMatch.appears(timeout: 5))
        shot("home-ax5-portrait-sort", app)
    }

    func testHomeReturnsToGridAtLarge() {
        let app = launchHome(size: nil, changesLive: true)
        let button = app.buttons["changeTestTextSize"]
        assertHome(app, name: "before live change", expectedType: "large", sidebarWidth: 260)
        button.tap()
        assertHome(app, name: "after growing", expectedType: "accessibility5", sidebarWidth: 400)
        button.tap()
        assertHome(app, name: "after returning to Large", expectedType: "large", sidebarWidth: 260)
    }

    /// THE-151: a card is narrow and shaped like an upright page; a landscape page takes the same room, so the titles of
    /// a row line up. The page itself is hidden from accessibility: look at it in the pictures.
    func testHomeCardsAreShapedLikeThePage() {
        useLandscape()
        let app = launchApp(Seed.demo + ["-MarginCapturePage", "cards"])
        tapHome(app)
        let upright = app.buttons["notebookTile_Photosynthesis"].firstMatch, landscape = app.buttons["notebookTile_Slides"].firstMatch
        for (orientation, name) in [(UIDeviceOrientation.landscapeLeft, "landscape"), (.portrait, "portrait")] {
            XCUIDevice.shared.orientation = orientation
            XCTAssertTrue(upright.appears(timeout: 10) && landscape.appears(timeout: 5))
            XCTAssertTrue(waitFor { (app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height) == orientation.isLandscape })
            waitStill(upright)
            shot("home-cards-\(name)")   // the whole screen: a turned app's own picture is cut off
            for card in [upright, landscape] {
                XCTAssertLessThan(card.frame.width, 240, "\(name): the card is narrow")
                XCTAssertGreaterThan(card.frame.height, card.frame.width * 1.4, "\(name): the card is shaped like an upright page")
            }
            XCTAssertEqual(upright.frame.height, landscape.frame.height, accuracy: 1, "\(name): a slide takes the same room")
        }
    }

    /// Folders are on Home from the start; switched off in Customize Home, they leave it.
    func testCustomizeHomeHidesFolders() {
        let app = launchHome(size: "UICTContentSizeCategoryL")
        let folder = app.buttons["folderTile_Biology"].firstMatch
        XCTAssertTrue(folder.appears(timeout: 8))
        XCTAssertTrue(folder.isHittable)
        app.buttons["customizeHomeButton"].tap()
        let folders = app.switches["homeSection_pinnedFolders"]
        XCTAssertTrue(folders.appears(timeout: 8))
        XCTAssertEqual(folders.label, "Folders")
        XCTAssertEqual(folders.value as? String, "1")
        shot("w3-l5-r2b-customize-home", app)
        // Tap the switch itself: the element spans the label too, and a tap on a switch's label doesn't flip it.
        XCTAssertTrue(folder.exists)
        folders.point(0.94, 0.5).tap()
        XCTAssertEqual(folders.value as? String, "0")
        app.staticTexts["homeTitle"].tap()
        XCTAssertTrue(waitFor { !folder.exists })
    }

    func testLandscapeFirstLaunch() {
        useLandscape()
        let app = launchApp(canvasTimeout: nil)
        XCTAssertTrue(app.staticTexts["firstLaunchTitle"].appears(timeout: 10))
        XCTAssertTrue(app.buttons["importPDFs"].isHittable)
        XCTAssertTrue(app.buttons["tourCard"].isHittable)
        shot("w3-l5-n15b-first-launch", app)
    }

    func testSidebarScrollKeepsSettingsVisible() {
        let app = launchHome(size: "UICTContentSizeCategoryL")
        let sidebar = app.element("workspaceSidebar")
        let trash = app.buttons["sidebarTrash"]
        let settings = app.buttons["settingsButton"]
        let initialFrame = settings.frame
        let start = sidebar.point(0.55, 0.80)
        let end = sidebar.point(0.55, 0.24)
        start.press(forDuration: 0.05, thenDragTo: end)
        XCTAssertTrue(trash.isHittable)
        XCTAssertTrue(settings.isHittable)
        XCTAssertEqual(settings.frame, initialFrame)
        shot("w3-l5-sidebar-scrolled", app)
    }

    /// B4b keeps an order the person saved in Customize Home (here folders above Recent, Favorites off; the default
    /// layout keeps the frame's Recent-first order). "+" is in the header at every text size.
    func testAccessibleHomeKeepsSectionOrder() {
        let app = launchHome(size: ax5, homeSections: "+pinnedFolders,+recent,-favorites,-openTabs")
        let folder = app.buttons["folderTile_Biology"].firstMatch
        let recent = app.staticTexts["Recent"].firstMatch
        XCTAssertTrue(folder.appears(timeout: 10))
        XCTAssertTrue(recent.appears(timeout: 10))
        XCTAssertLessThan(folder.frame.minY, recent.frame.minY, "the folders come before Recent, as saved")
        app.buttons["homeNewButton"].tap()
        XCTAssertTrue(app.buttons["newNotebookMenuItem"].appears(timeout: 3))
        shot("THE-152 options of + at AX5", app)
    }

    /// The Settings sections scroll at AX5, so the last one (AI) can still be opened (PR #47 review).
    func testSettingsSectionsReachableAtAX5() {
        let app = launchApp(["-MarginOpenSettings", "YES", "-UIPreferredContentSizeCategoryName", ax5], canvasTimeout: nil)
        let general = app.buttons["settingsSection_general"]
        XCTAssertTrue(general.appears(timeout: 15))
        let ai = app.buttons["settingsSection_ai"]
        XCTAssertTrue(ai.appears(timeout: 5))
        for _ in 0..<5 where !ai.isHittable { general.swipeUp() }
        XCTAssertTrue(ai.isHittable, "AI is reachable by scrolling the section list")
        shot("Settings at AX5", app)
        // The page starts beside the column of names. That the sidebar's colour reaches it too (THE-159) shows in the picture above.
        XCTAssertLessThan(app.buttons["settingsSection_appearance"].frame.maxX, app.staticTexts["settingsPageTitle"].frame.minX)
        ai.tap()
        XCTAssertTrue(ai.isSelected)
    }

    /// R1a Light·IC and R2 Dark·IC: with the system Increase Contrast setting on (simulator or System Settings).
    /// The IC screenshots only; this test does not assert the setting, so a run with it off still succeeds.
    func testHomeIncreasedContrastScreenshots() {
        home(size: nil, name: "w3-l5-r2-home", expectedType: "large", sidebarWidth: 260)
        home(size: nil, name: "home-ic-dark", dark: true, expectedType: "large", sidebarWidth: 260)
    }

    func testEditorAtAX5() {
        let app = launchApp(Seed.demoNoPages + ["-UIPreferredContentSizeCategoryName", ax5], canvasTimeout: nil)
        let canvas = app.pageCanvas
        XCTAssertTrue(canvas.appears(timeout: 15))
        assertProbe(app, type: "accessibility5")
        // The editor toolbar keeps its controls reachable at the largest accessibility size (handoff: bars cap).
        for id in ["libraryHomeButton", "toolPen", "toolEraser", "undoButton", "editorMoreButton"] {
            XCTAssertTrue(app.buttons[id].appears(timeout: 8), "\(id) exists at AX5")
            XCTAssertTrue(app.buttons[id].isHittable, "\(id) is hittable at AX5")
            inside(app, app.buttons[id])
        }
        shot("editor-ax5", app)
    }

    /// At accessibility XL the editor keeps its controls and the zoom menu, and the library becomes a one-column list.
    func testEditorAndLibraryAtAccessibilityXL() {
        let app = launchApp(Seed.ai() + ["-MarginAudioCardsFixture", "YES", "-MarginFakeRecorder", "YES",
                                         "-UIPreferredContentSizeCategoryName", ax3])
        XCTAssertTrue(app.buttons["libraryHomeButton"].appears(timeout: 8))
        for id in ["libraryHomeButton", "toolPen", "toolEraser", "undoButton", "editorMoreButton"] {
            XCTAssertTrue(app.buttons[id].isHittable, "\(id) is hittable at accessibility text sizes")
        }
        assertInsideWindow(app, app.buttons["toolPen"])
        assertInsideWindow(app, app.staticTexts["currentPageLabel"])
        shot("editor large text")
        // Not everyone can pinch: the More menu keeps zoom.
        openMoreMenu(at: "zoomInMenuButton", app)
        let menu = app.element("documentMoreMenu"), zoomIn = app.buttons["zoomInMenuButton"]
        revealDocumentItem(zoomIn, app)
        XCTAssertTrue(app.buttons["zoomOutMenuButton"].exists)
        // Nothing of a row is cut off at the card's sides.
        XCTAssertGreaterThanOrEqual(app.buttons["zoomOutMenuButton"].frame.minX, menu.frame.minX)
        XCTAssertLessThanOrEqual(zoomIn.frame.maxX, menu.frame.maxX)
        assertInsideWindow(app, menu)
        shot("more menu large text")
        zoomIn.tap()
        // At a zoom that fits neither the width nor the page, the control still says what it is.
        XCTAssertTrue(wait("label == 'Fit'", app.buttons["segmentedMenu"]))
        dismissDocumentMenu(app)
        XCTAssertTrue(app.buttons["libraryHomeButton"].appears(timeout: 5))
        tapHome(app)
        let tile = app.buttons["notebookTile_Welcome to Margin"]
        XCTAssertTrue(tile.appears(timeout: 8))
        // One column: a list row is far wider than a 220 pt grid tile.
        XCTAssertGreaterThan(tile.frame.width, 400, "large text shows the library as a list: \(tile.frame)")
        for id in ["newButton", "settingsButton"] {
            XCTAssertTrue(app.buttons[id].isHittable, "\(id) is hittable at accessibility text sizes")
        }
        XCTAssertTrue(tile.isHittable)
        assertInsideWindow(app, tile)
        shot("library large text")
    }

    // MARK: Helpers

    private func launchHome(size: String?, dark: Bool = false, changesLive: Bool = false,
                            homeSections: String? = nil) -> XCUIApplication {
        useLandscape()
        var arguments = ["-MarginScreenshotState", "library-home"]
        if changesLive { arguments += ["-MarginUITestLiveTypeSize", "YES"] }
        if let homeSections { arguments += ["-MarginUITestHomeSections", homeSections] }
        if let size { arguments += ["-UIPreferredContentSizeCategoryName", size] }
        let app = launchApp(arguments, dark: dark, canvasTimeout: nil)
        XCTAssertTrue(app.staticTexts["homeTitle"].appears(timeout: 15))
        XCTAssertGreaterThan(app.windows.firstMatch.frame.width, app.windows.firstMatch.frame.height)
        return app
    }

    private func home(size: String?, name: String, dark: Bool = false, expectedType: String, sidebarWidth: CGFloat) {
        let app = launchHome(size: size, dark: dark)
        assertHome(app, name: name, expectedType: expectedType, sidebarWidth: sidebarWidth)
        shot(name, app)
    }

    private func assertHome(_ app: XCUIApplication, name: String, expectedType: String, sidebarWidth: CGFloat) {
        let filter = app.buttons["libraryFilterButton"]
        XCTAssertTrue(filter.appears(timeout: 10), "Home shows its type filter")
        assertProbe(app, type: expectedType)
        let accessible = expectedType != "large"
        let header = app.staticTexts["homeTitle"]
        XCTAssertGreaterThanOrEqual(header.frame.height, accessible ? 40 : 20)
        XCTAssertLessThan(header.frame.height, accessible ? 82 : 45, "Home fits on one line")
        XCTAssertGreaterThan(header.frame.width, accessible ? 120 : 65, "Home fits at its full text width")
        XCTAssertGreaterThanOrEqual(filter.frame.height, accessible ? 44 : 24)
        let sidebar = app.element("workspaceSidebar")
        XCTAssertEqual(sidebar.frame.width, sidebarWidth, accuracy: 2)
        XCTAssertEqual(app.element("homeDocumentList").exists, accessible)
        XCTAssertEqual(app.element("homeRecentGrid").exists, !accessible)
        let notebook = app.buttons["notebookTile_Field Notes"].firstMatch
        let folder = app.buttons["folderTile_Biology"].firstMatch   // THE-153: above Recent, without scrolling
        for element in [header, filter, folder, notebook] {
            XCTAssertTrue(element.appears(timeout: 8), "\(element) exists at \(name)")
            XCTAssertTrue(element.isHittable, "\(element) is hittable at \(name)")
            inside(app, element)
        }
        if accessible {
            for id in ["selectButton", "sortButton", "customizeHomeButton", "homeNewButton"] {
                XCTAssertTrue(app.buttons[id].isHittable, "\(id) has a button of its own at \(name)")
                inside(app, app.buttons[id])
            }
            XCTAssertEqual(notebook.frame.height, expectedType == "accessibility5" ? 119 : 105, accuracy: 12)
        } else {
            XCTAssertGreaterThan(notebook.frame.height, notebook.frame.width * 1.4, "a card is an upright page")
        }
    }

    private func assertProbe(_ app: XCUIApplication, type: String) {
        let probe = app.element("accessibilityProbe")
        XCTAssertTrue(probe.appears(timeout: 10), "accessibility probe is present in DEBUG test runs")
        // The reader publishes UIKit's content size category on the next run loop turn; wait for it to settle.
        XCTAssertTrue(wait("value CONTAINS %@", probe, "type=\(type)"), "Dynamic Type: \(probe.value ?? "")")
    }

    private func inside(_ app: XCUIApplication, _ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThanOrEqual(element.frame.minX, window.minX - 1, "\(element) left edge in window", file: file, line: line)
        XCTAssertLessThanOrEqual(element.frame.maxX, window.maxX + 1, "\(element) right edge in window", file: file, line: line)
    }
}
