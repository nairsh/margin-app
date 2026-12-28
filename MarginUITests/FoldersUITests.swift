import XCTest

/// Folders: create one with a colour and symbol; a notebook can be in several folders ("Also Show In…" and drag and
/// drop), Cancel keeps its membership, and the sheet works at large text and in a narrow window. Data: `Seed.folders`
/// (School, Projects and Archive) unless a test starts from an empty library.
@MainActor
final class FoldersUITests: XCTestCase {
    func testFoldersLight() { folders(dark: false) }
    func testFoldersDark() { folders(dark: true) }

    /// Dragging onto a folder moves out of the folder on screen, says so, and can be undone. Cancel in "Also Show In…" changes nothing.
    func testDragMovesToTheFolderWithUndo() {
        let app = launchApp(Seed.folders)
        tapHome(app)
        let tile = app.buttons["notebookTile_Welcome to Margin"]
        XCTAssertTrue(tile.appears(timeout: 8))
        openFolders(app, tile)
        app.buttons["moveFolder_School"].tap()
        app.buttons["foldersDoneButton"].tap()
        XCTAssertTrue(waitFor { !app.buttons["foldersDoneButton"].exists })
        app.buttons["sidebarFolder_School"].tap()
        XCTAssertTrue(tile.appears(timeout: 5))
        // Slow, with a hold on the target, so the drop lands every run (a fast release sometimes missed it).
        tile.press(forDuration: 0.5, thenDragTo: app.buttons["folderTile_Archive"], withVelocity: .slow, thenHoldForDuration: 0.5)
        XCTAssertTrue(tile.waitForNonExistence(timeout: 5), "it left School")
        shot("Dragged onto a folder", app)
        app.buttons["undoMoveButton"].waitAndTap()
        XCTAssertTrue(tile.appears(timeout: 5), "Undo brings it back")
        openFolders(app, tile)
        XCTAssertTrue(app.buttons["moveFolder_School"].isSelected)
        // The list opens School only when something inside it is ticked.
        let archive = app.buttons["moveFolder_Archive"]
        XCTAssertFalse(archive.exists && archive.isSelected, "Undo took it out of Archive")
        app.buttons["moveFolder_School"].tap()
        XCTAssertFalse(app.buttons["moveFolder_School"].isSelected)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(waitFor { !app.buttons["foldersDoneButton"].exists })
        openFolders(app, tile)
        XCTAssertTrue(app.buttons["moveFolder_School"].isSelected)
    }

    /// "Move…" takes a document out of the folder the window shows and leaves it in the others.
    func testMoveLeavesOnlyTheFolderOnScreen() {
        let app = launchApp(Seed.folders)
        tapHome(app)
        let tile = app.buttons["notebookTile_Welcome to Margin"]
        XCTAssertTrue(tile.appears(timeout: 8))
        openFolders(app, tile)
        app.buttons["moveFolder_School"].tap()
        app.buttons["moveFolder_Projects"].tap()
        app.buttons["foldersDoneButton"].tap()
        XCTAssertTrue(waitFor { !app.buttons["foldersDoneButton"].exists })

        app.buttons["sidebarFolder_School"].tap()
        XCTAssertTrue(tile.appears(timeout: 5))
        tile.press(forDuration: 1)
        app.buttons["notebookFoldersButton"].tap()
        XCTAssertTrue(app.buttons["moveFolder_Archive"].appears(timeout: 5), "the tree is open at the current folder")
        XCTAssertFalse(app.buttons["moveConfirmButton"].isEnabled)
        app.buttons["moveFolder_Archive"].tap()
        shot("Move one document", app)
        app.buttons["moveConfirmButton"].tap()
        XCTAssertTrue(waitFor { !tile.exists }, "it left School")
        shot("Moved with undo", app)
        app.buttons["undoMoveButton"].tap()
        XCTAssertTrue(tile.appears(timeout: 5), "Undo brings it back")
        tile.press(forDuration: 1)
        app.buttons["notebookFoldersButton"].tap()
        XCTAssertTrue(app.buttons["moveFolder_Archive"].appears(timeout: 5))
        app.buttons["moveFolder_Archive"].tap()
        app.buttons["moveConfirmButton"].tap()
        XCTAssertTrue(waitFor { !tile.exists })
        app.buttons["folderTile_Archive"].tap()
        XCTAssertTrue(tile.appears(timeout: 5))
        openFolders(app, tile)
        XCTAssertTrue(app.buttons["moveFolder_Archive"].isSelected)
        XCTAssertTrue(app.buttons["moveFolder_Projects"].isSelected, "still in its other folder")
        XCTAssertFalse(app.buttons["moveFolder_School"].isSelected)
        shot("Also show in", app)
    }

    /// THE-117: a folder opened from a Home that was scrolled down shows its name and buttons, not its last rows.
    func testFolderOpensAtItsTopAfterHomeWasScrolled() {
        let app = launchApp(Seed.demoNoPages + ["-MarginManyNotebooks", "200"], canvasTimeout: 60)
        tapHome(app)
        let title = app.staticTexts["homeTitle"]
        XCTAssertTrue(title.appears(timeout: 10))
        for _ in 0..<4 { app.swipeUp(velocity: .fast) }
        XCTAssertFalse(title.isHittable, "Home is scrolled down")
        let folder = app.buttons["sidebarFolder_Biology"]
        folder.waitAndTap()
        XCTAssertTrue(wait("isSelected == true", folder))
        let select = app.buttons["selectButton"]
        XCTAssertTrue(waitFor(timeout: 5) { select.exists && select.isHittable && !title.exists })
        XCTAssertLessThan(select.frame.maxY, app.windows.firstMatch.frame.height / 4, "the folder's header is at the top")
        shot("Folder at its top", app)
    }

    func testFoldersAtAccessibilityTextSize() {
        let app = launchApp(Seed.folders + ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
        tapHome(app)
        let tile = app.buttons["notebookTile_Welcome to Margin"]
        XCTAssertTrue(tile.appears(timeout: 8))
        openFolders(app, tile)
        for id in ["moveFolder_School", "moveFolder_Projects", "foldersDoneButton"] {
            XCTAssertTrue(app.buttons[id].isHittable, id)
        }
        shot("Folders large text")
    }

    func testFoldersAndShareInCompactWidth() {
        let app = launchApp(Seed.folders)
        narrowWindow(app)
        app.buttons["backToLibraryButton"].tap()   // a narrow window uses the iPhone layout
        let tile = app.buttons["notebookTile_Welcome to Margin"]
        XCTAssertTrue(tile.appears(timeout: 8))
        openFolders(app, tile)
        XCTAssertTrue(app.buttons["moveFolder_Projects"].isHittable)
        shot("Folders compact")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(waitFor { !app.buttons["foldersDoneButton"].exists })
        tile.tap()
        XCTAssertTrue(app.buttons["editorMoreButton"].appears(timeout: 8))
        tapMoreItem("sharePageAsImageButton", app)
        XCTAssertTrue(app.staticTexts["pageImagePixelSize"].appears(timeout: 15))
        shot("Share compact")
        app.buttons["pageImageDoneButton"].tap()
        XCTAssertTrue(app.buttons["editorMoreButton"].appears(timeout: 8))
    }

    /// THE-153: Home shows every top-level folder as soon as it is made (more than one row of them), and no folder that
    /// is inside another one.
    func testHomeShowsEveryTopLevelFolder() {
        let app = launchApp(Seed.folders)
        tapHome(app)
        showSidebar(app)
        XCTAssertTrue(app.buttons["folderTile_School"].appears(timeout: 8))
        for (index, name) in ["Biology", "Chemistry", "History", "Physics"].enumerated() {
            createFolder(name, color: index, symbol: "flask", app)
            XCTAssertTrue(app.buttons["folderTile_\(name)"].appears(timeout: 5), "\(name) is on Home once it is made")
        }
        for name in ["School", "Projects", "Biology", "Chemistry", "History", "Physics"] {
            XCTAssertTrue(app.buttons["folderTile_\(name)"].isHittable, name)
        }
        XCTAssertFalse(app.buttons["folderTile_Archive"].exists, "it is inside School")
        shot("Folders on Home", app)
        app.buttons["folderTile_School"].tap()
        XCTAssertTrue(app.buttons["folderTile_Archive"].appears(timeout: 5))
    }

    /// New Folder with a colour and symbol, then a notebook moved into it from its Folders sheet. Starts from an empty
    /// library (`Seed.testImage`).
    func testCreateColouredFolderMoveNotebookAndOpenIt() {
        let app = launchApp(Seed.testImage, canvasTimeout: nil)
        showLibrary(app)
        createNotebook("Chemistry Notes", app)
        tapHome(app)
        XCTAssertTrue(app.buttons["notebookTile_Chemistry Notes"].appears(timeout: 10))
        createFolder("School", color: 2, symbol: "flask", app)
        let folder = app.buttons["sidebarFolder_School"]
        XCTAssertEqual(folder.value as? String, "Chemistry")
        createFolder("Research", color: 3, symbol: "book.closed", app)
        createFolder("Personal", color: 0, symbol: "heart", app)
        createFolder("Work", color: 1, symbol: "briefcase", app)
        shot("Pastel folder library", app)
        app.buttons["notebookTile_Chemistry Notes"].press(forDuration: 1)
        app.buttons["notebookFoldersButton"].tap()
        XCTAssertTrue(app.buttons["moveFolder_School"].appears(timeout: 5))
        app.buttons["moveFolder_School"].tap()
        app.buttons["moveConfirmButton"].tap()
        XCTAssertTrue(folder.appears(timeout: 5))
        folder.tap()
        XCTAssertTrue(app.buttons["notebookTile_Chemistry Notes"].appears(timeout: 5))
        XCTAssertTrue(app.buttons["folderBackButton"].exists)
        shot("Notebook moved into folder", app)
        app.buttons["listViewButton"].tap()
        shot("Folder contents in list view", app)
        app.buttons["folderBackButton"].tap()
        XCTAssertTrue(folder.appears(timeout: 5))
        shot("Folder list view", app)
    }

    func testDragNotebookOntoFolder() {
        let app = launchApp(Seed.testImage, canvasTimeout: nil)
        showLibrary(app)
        createFolder("Projects", color: 4, symbol: "briefcase", app)
        createNotebook("Project plan", app)
        tapHome(app)
        XCTAssertTrue(app.buttons["notebookTile_Project plan"].appears(timeout: 10))
        let folder = app.buttons["sidebarFolder_Projects"], notebook = app.buttons["notebookTile_Project plan"]
        XCTAssertTrue(folder.appears(timeout: 5))
        notebook.press(forDuration: 0.5, thenDragTo: folder)
        folder.tap()
        XCTAssertTrue(notebook.appears(timeout: 5))
        shot("Notebook moved by drag and drop", app)
    }

    /// A smart folder with a Favourite rule lists the favourite notebook only. Data: `Seed.history`.
    func testCreateSmartFolderAndResults() {
        let app = launchApp(Seed.history + ["-MarginTransferTest", "YES"])
        tapHome(app)
        let tile = app.buttons["notebookTile_Welcome to Margin"]
        XCTAssertTrue(tile.appears(timeout: 8)); tile.press(forDuration: 0.7)
        app.buttons["Add to Favorites"].tap()
        showSidebar(app)
        app.buttons["newButton"].tap()
        app.buttons["newSmartFolderMenuItem"].tap()
        let name = app.textFields["smartFolderName"]
        name.enter("Study favourites\n")
        app.buttons["addSmartRuleButton"].tap()
        app.buttons["Favorite"].firstMatch.waitAndTap()
        shot("Smart folder favourite rule", app)
        app.buttons["saveSmartFolderButton"].tap()
        app.buttons["sidebarSmart_Study favourites"].tap()
        XCTAssertTrue(app.buttons["matchedNotebook_Welcome to Margin"].appears(timeout: 8))
        XCTAssertFalse(app.buttons["matchedNotebook_Linked notebook"].exists)
        // Its results have the document menu and Select, like every other page.
        let match = app.buttons["matchedNotebook_Welcome to Margin"]
        app.buttons["selectButton"].tap()
        app.buttons["selectAllButton"].tap()
        XCTAssertTrue(waitFor { match.isSelected })
        XCTAssertEqual(app.staticTexts["selectionCount"].label, "1 selected")
        shot("Smart folder selection", app)
        app.buttons["selectDoneButton"].tap()
        match.press(forDuration: 0.7)
        XCTAssertTrue(app.buttons["command.document.rename"].appears(timeout: 5))
        app.buttons["command.document.rename"].tap()
        XCTAssertTrue(app.alerts.firstMatch.appears(timeout: 5))
        app.alerts.buttons["Cancel"].tap()

        // Deleting it can't be undone, so it asks first. Its document stays.
        app.buttons["sidebarSmart_Study favourites"].press(forDuration: 0.7)
        app.buttons["Delete Smart Folder…"].tap()
        XCTAssertTrue(app.buttons["confirmDeleteSmartFolder"].firstMatch.appears(timeout: 5))
        shot("Smart folder delete asks", app)
        app.buttons["confirmDeleteSmartFolder"].firstMatch.tap()
        XCTAssertTrue(waitFor { !app.buttons["sidebarSmart_Study favourites"].exists })
        XCTAssertTrue(tile.appears(timeout: 5))
        shot("Smart folder matching notebooks", app)
    }

    private func folders(dark: Bool) {
        let app = launchApp(Seed.folders, dark: dark)
        tapHome(app)
        let tile = app.buttons["notebookTile_Welcome to Margin"]
        XCTAssertTrue(tile.appears(timeout: 8))
        openFolders(app, tile)
        XCTAssertFalse(app.buttons["moveFolder_School"].isSelected)
        app.buttons["Expand School"].tap()
        app.buttons["moveFolder_School"].tap()
        app.buttons["moveFolder_Projects"].tap()
        XCTAssertTrue(app.buttons["moveFolder_School"].isSelected)
        XCTAssertTrue(app.buttons["moveFolder_Projects"].isSelected)
        XCTAssertFalse(app.buttons["moveFolder_Archive"].isSelected)
        XCTAssertGreaterThanOrEqual(app.buttons["moveFolder_School"].frame.height, 44)
        XCTAssertGreaterThan(app.buttons["moveFolder_Archive"].staticTexts["Archive"].frame.minX,
                             app.buttons["moveFolder_School"].staticTexts["School"].frame.minX)
        shot("Folders \(dark ? "dark" : "light")")
        app.buttons["foldersDoneButton"].tap()
        XCTAssertTrue(waitFor { !app.buttons["foldersDoneButton"].exists })
        for folder in ["School", "Projects"] {
            app.buttons["sidebarFolder_\(folder)"].tap()
            XCTAssertTrue(tile.appears(timeout: 5))
            app.buttons["folderBackButton"].tap()
        }
        app.buttons["sidebarFolder_Projects"].tap()
        XCTAssertTrue(tile.appears(timeout: 5))
        openFolders(app, tile)
        XCTAssertTrue(app.buttons["moveFolder_School"].isSelected)
        XCTAssertTrue(app.buttons["moveFolder_Projects"].isSelected)
        app.buttons["moveFolder_School"].tap()
        app.buttons["moveFolder_Projects"].tap()
        app.buttons["foldersDoneButton"].tap()
        XCTAssertTrue(waitFor { !tile.exists })
        app.buttons["folderBackButton"].tap()
        XCTAssertTrue(tile.appears(timeout: 5))
        app.buttons["sidebarFolder_School"].tap()
        XCTAssertTrue(waitFor { !tile.exists })
    }

    private func openFolders(_ app: XCUIApplication, _ tile: XCUIElement) {
        tile.press(forDuration: 1)
        XCTAssertTrue(app.buttons["notebookAlsoShowButton"].appears(timeout: 5))
        waitStill(app.buttons["notebookAlsoShowButton"])   // the menu grows into place
        app.buttons["notebookAlsoShowButton"].tap()
        XCTAssertTrue(app.buttons["moveFolder_School"].appears(timeout: 5))
    }
}
