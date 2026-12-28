import XCTest

// Navigation helpers for the iPad UI tests: library search, Home, the editor's "…" and title menus.

// "New Notebook" creates straight away (Figma N6 note), so tests that name
// the notebook use the N6 sheet, "New Notebook with Options…", on the iPad and the Mac.
let newNotebookFormItem = "newDocumentMenuItem"
let createNotebookFormButton = "newDocumentCreate"

/// The library's search field. Newer iPadOS can collapse a `.searchable` toolbar field into a Search button until it
/// is tapped, so tap that first when no field shows. Prints the element tree when neither is found, so a CI failure
/// says what was on screen.
@MainActor
func librarySearchField(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
    // The workspace (iPad full width): the sidebar's Search button opens the search page and its field.
    let workspaceButton = app.buttons["librarySearchButton"]
    if workspaceButton.appears(timeout: 3) {
        workspaceButton.tap()
        let workspaceField = app.textFields["librarySearchField"]
        if workspaceField.appears(timeout: 5) { return workspaceField }
    }
    let field = app.searchFields.firstMatch
    if field.appears(timeout: 5) { return field }
    let button = app.button(where: "label ==[c] 'Search' OR identifier ==[c] 'Search'")
    if button.appears(timeout: 3) {
        button.tap()
        if field.appears(timeout: 5) { return field }
    }
    print("[ui] no library search field; element tree:\n\(app.debugDescription)")
    XCTFail("No library search field", file: file, line: line)
    return field
}

/// Back to the library, and there to Home when the document was opened from another page (the button goes back to that).
@MainActor
func tapHome(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    tapLibrary(app, file: file, line: line)
    let row = app.buttons["libraryHomeButton"].firstMatch
    if row.exists, row.isHittable, !row.isSelected { row.tap() }
}

/// From a document back to the library, at the page it was opened from (UX-045).
/// Waits, because the sidebar may be switching between its Home row and the editor's button as a notebook opens.
@MainActor
func tapLibrary(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    // The workspace's Library button, or the iPhone layout's back button in a narrow window.
    let home = app.buttons.matching(NSPredicate(format: "identifier IN %@", ["libraryHomeButton", "backToLibraryButton"]))
    XCTAssertTrue(home.firstMatch.appears(timeout: 15), "no Library button", file: file, line: line)
    // While the sidebar slides away there are two: its own, leaving, and the editor's. A tap on the leaving one misses.
    let deadline = Date.now + 5
    while home.count > 1, Date.now < deadline {}
    home.firstMatch.tap()
    // Let the editor leave before the caller taps the library (a tap mid-transition can miss). Not asserted: a
    // split or a narrow window may keep a page on screen.
    _ = app.pageCanvas.waitForNonExistence(timeout: 5)
}

/// Opens the workspace tools row's "More tools" pop-over when `button` isn't in the row (or there already): how many tools
/// fit depends on the window. The iPhone layout's toolbar shows those buttons directly.
@MainActor func moreTools(_ app: XCUIApplication, for button: String) {
    if app.buttons[button].firstMatch.exists, app.buttons[button].firstMatch.isHittable { return }
    let menu = app.buttons["accessoriesMenu"]
    if menu.appears(timeout: 2) { menu.tap() }
}

/// Scrolls the open "…" menu until `item` can be tapped: the workspace's popover, or the iPhone layout's menu.
@MainActor func revealDocumentItem(_ item: XCUIElement, _ app: XCUIApplication) {
    func shown() -> Bool { item.exists && item.isHittable }
    if shown() { return }   // already on screen: skip the menu wait (≥ 1 s each)
    // The "…" popover, the options of the library's "+", or the plain list of narrow windows.
    let menu = app.descendants(matching: .any)
        .matching(NSPredicate(format: "identifier IN %@", ["documentMoreMenu", "newMenu", "menuPanel"])).firstMatch
    _ = menu.appears(timeout: 2)
    for _ in 0..<15 where !shown() {
        if menu.exists {
            let frame = menu.frame
            let start = app.point(0, 0).withOffset(CGVector(dx: frame.midX, dy: frame.minY + frame.height * 0.8))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -frame.height * 0.55)),
                        withVelocity: .slow, thenHoldForDuration: 0.1)
        }
    }
    XCTAssertTrue(item.appears(timeout: 5) && item.isHittable, "Missing menu item \(item)")
}

@MainActor func retapTool(_ id: String, _ app: XCUIApplication) {
    let frame = app.buttons[id].frame
    app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
}

@MainActor func zoomStep(_ label: String, _ app: XCUIApplication) {
    tapMoreItem(label == "Zoom In" ? "zoomInMenuButton" : "zoomOutMenuButton", app)
    dismissDocumentMenu(app)
}

@MainActor func dismissDocumentMenu(_ app: XCUIApplication) {
    let menu = app.element("documentMoreMenu")
    if menu.exists {
        retapTool("toolPen", app)
        XCTAssertTrue(menu.waitForNonExistence(timeout: 5))
    }
}

/// The group of the "…" menu each item is in (`DocumentMoreMenu.swift`). Items that aren't here are in its first list.
private let moreGroups: [String: [String]] = [
    "moreInsertGroup": ["addPageButton", "newPageTemplateButton", "insertPDFButton", "scanPagesMenuButton", "Paste", "Paste Image"],
    "morePageGroup": ["command.document.pageTemplate", "saveTemplateButton", "rotateClockwiseButton", "rotateCounterclockwiseButton",
                      "Page Tags", "Link to…", "Backlinks", "Version History", "Delete Page"],
    "moreNotebookGroup": ["command.document.rename", "notebookFoldersButton", "notebookAlsoShowButton", "command.document.duplicate",
                          "command.document.favorite", "command.document.tags", "bookmarksButton", "deletedPagesMenuItem", "Deleted Pages",
                          "openInSplitButton", "command.document.showInFolder", "command.document.info", "command.document.moveToRecentlyDeleted"],
    "moreStudyGroup": ["makeFlashcardsButton", "flashcardsButton", "askAIPageMenuButton", "askAINotebookButton", "recordingsMenuButton"],
    "moreViewGroup": ["zoomMenu", "zoomInMenuButton", "zoomOutMenuButton", "fingerDrawingButton", "focusModeButton", "customizeToolbarMenuItem",
                      "pageDirection_horizontal", "pageDirection_vertical"],
    "moreShareGroup": shareItems,
]
private let shareItems = ["exportMenuButton", "command.document.saveCopy", "command.document.print", "sharePageAsImageButton"]

/// Opens the "…" menu at the group that has `id`. The Share button's own menu, where the toolbar has one, for its items.
@MainActor func openMoreMenu(at id: String, _ app: XCUIApplication) {
    let share = app.buttons["exportToolbarButton"].firstMatch
    if shareItems.contains(id), share.exists { return share.tap() }   // also under an alert, which the tap closes first
    app.buttons["editorMoreButton"].firstMatch.tap()
    guard let group = moreGroups.first(where: { $0.value.contains(id) })?.key else { return }
    let row = app.buttons[group]
    revealDocumentItem(row, app)
    row.tap()
    XCTAssertTrue(app.buttons["menuBack"].appears(timeout: 5), "\(group) didn't open")
}

/// Taps an item of the editor's "…" or Share menu, wherever it is in them.
@MainActor func tapMoreItem(_ id: String, _ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    openMoreMenu(at: id, app)
    let item = app.buttons[id]
    revealDocumentItem(item, app)
    // SwiftUI exposes the submenu row and its narrower, interactive label separately.
    let label = item.buttons.firstMatch
    if label.exists { label.tap() } else { item.tap() }
}

/// Opens the export sheet from the Share menu.
@MainActor func openExportSheet(_ app: XCUIApplication) {
    tapMoreItem("exportMenuButton", app)
    XCTAssertTrue(app.element("exportSheet").appears(timeout: 5))
}

/// Taps an item of the document title menu (V3.5: Find in Document lives there).
@MainActor func tapTitleMenuItem(_ id: String, _ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    // With two or more documents open the tabs replace the title; the active tab's chevron opens the same menu.
    let title = app.buttons["documentTitleMenu"]
    if title.exists { title.tap() }
    else { app.button(where: "identifier BEGINSWITH 'documentTab_' AND isSelected == true").tap() }
    app.buttons[id].waitAndTap("no \(id) in the title menu", file: file, line: line)
}

/// Opens Find in Document from the title menu and types `text`. Returns the find field.
@MainActor @discardableResult func openFind(_ app: XCUIApplication, typing text: String) -> XCUIElement {
    tapTitleMenuItem("notebookSearchButton", app)
    let field = app.textFields["findField"]
    field.enter(text)
    return field
}

/// Whether Draw with Finger is on, read from the "…" menu's toggle (the menu closes again).
@MainActor func fingerDrawingIsOn(_ app: XCUIApplication) -> Bool {
    openMoreMenu(at: "fingerDrawingButton", app)
    let toggle = app.switches["fingerDrawingButton"].firstMatch
    revealDocumentItem(toggle, app)
    let value = toggle.value as? String
    XCTAssertTrue(["0", "1"].contains(value ?? ""))
    dismissDocumentMenu(app)
    return value == "1"
}

/// Selects the lasso with its Rectangle shape and closes the pop-up again.
@MainActor func chooseRectangleLasso(_ app: XCUIApplication) {
    let lasso = app.buttons["toolLasso"]
    if !lasso.isSelected { lasso.tap() }
    lasso.tap()
    let rectangle = app.buttons["lassoRectangle"]
    let choice = app.buttons.matching(NSPredicate(format: "identifier IN {'lassoFreehand', 'lassoRectangle'}")).firstMatch
    XCTAssertTrue(choice.appears(timeout: 5), "lasso options")
    // At accessibility text sizes a segmented control is a menu that shows only the choice in use (`MSegmented`).
    if !rectangle.exists { choice.tap() }
    XCTAssertTrue(rectangle.appears(timeout: 5), "Rectangle in the lasso options")
    rectangle.tap()
    retapTool("toolLasso", app)
    // A drag that starts while the pop-up is still closing only dismisses it.
    XCTAssertTrue(rectangle.waitForNonExistence(timeout: 5))
}

/// Closes the open popover by tapping far from it (bottom-leading corner of the canvas): while an iPad
/// popover is open, its overlay covers the toolbar, so the tool button that opened it is not hittable.
@MainActor func closePopover(_ app: XCUIApplication) {
    app.point(0.03, 0.97).tap()
}

/// SwiftUI switches in a popover fail XCTest's hit-point computation (animations are off in UI test
/// mode); a coordinate tap on the switch works. The switch sits at the element's trailing edge (a labelled
/// `MSwitchRow` toggle spans the row, and its title does not toggle on iPad), so tap 26 pt in from there.
@MainActor func tapSwitch(_ id: String, _ app: XCUIApplication) {
    let toggle = app.switches[id]
    XCTAssertTrue(toggle.appears(timeout: 5), id)
    toggle.point(1, 0.5).withOffset(CGVector(dx: -26, dy: 0)).tap()
}
