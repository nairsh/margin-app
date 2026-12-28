import XCTest

/// Tags. A document's Tags… command opens a plain list to put tags on and take them off, and to make one (UX-035). The
/// tag editor (T1, Figma 137:65577) is for the whole library: rename, recolour, delete with the count of documents. It
/// opens from the sidebar's Tags section and from Manage Tags… in the list.
@MainActor
final class TagEditorUITests: XCTestCase {
    /// The list for the open document, from the title menu's Tags… command.
    private func openTags(_ app: XCUIApplication) {
        app.buttons["documentTitleMenu"].tap()
        app.buttons["Tags…"].waitAndTap()
        XCTAssertTrue(app.textFields["newTagName"].appears(timeout: 5))
    }

    private func closeEditor(_ app: XCUIApplication) {
        app.buttons["tagEditorDone"].tap()
        XCTAssertTrue(wait("exists == false", app.element("tagEditorSheet")), "Done closes the editor")
    }

    /// Makes sure the sidebar is showing (a document folds it away on a crowded window), and opens the editor there.
    private func openEditorFromSidebar(_ app: XCUIApplication) {
        let edit = app.buttons["editTagsButton"]
        if !edit.appears(timeout: 2) {
            app.buttons["toggleSidebarButton"].tap()
            XCTAssertTrue(edit.appears(timeout: 5), "the sidebar has a Tags section")
            waitStill(edit)   // a tap while the sidebar slides in lands beside the button
        }
        edit.tap()
        XCTAssertTrue(app.element("tagEditorSheet").appears(timeout: 5))
    }

    /// Two tags made in the document's list, one with Add and one only typed before Done; one taken off again.
    func testDocumentTagsAreAListToTick() {
        let app = launchApp(Seed.demoNoPages)
        openTags(app)
        XCTAssertFalse(app.buttons["tagDeleteButton"].exists, "nothing here changes tags for the whole library")
        app.textFields["newTagName"].enter("Biology")
        app.buttons["createTagButton"].tap()
        let biology = app.buttons["tagToggle_Biology"], exam = app.buttons["tagToggle_Exam"]
        XCTAssertTrue(biology.appears(timeout: 5))
        XCTAssertTrue(wait("isSelected == true", biology), "a new tag is on the document")
        app.textFields["newTagName"].enter("Exam")
        shot("document tags", app)
        app.buttons["saveTagsButton"].tap()
        XCTAssertTrue(app.textFields["newTagName"].waitForNonExistence(timeout: 5))

        openTags(app)
        XCTAssertTrue(wait("isSelected == true", exam), "Done keeps a name that was typed")
        biology.tap()
        XCTAssertTrue(wait("isSelected == false", biology))
        app.buttons["saveTagsButton"].tap()
        XCTAssertTrue(app.textFields["newTagName"].waitForNonExistence(timeout: 5))
        openTags(app)
        XCTAssertTrue(biology.appears(timeout: 5), "taken off the document, the tag stays in the library")
        XCTAssertFalse(biology.isSelected)
        XCTAssertTrue(exam.isSelected)

        // From here to the editor, which counts the documents of each tag.
        app.buttons["manageTagsButton"].tap()
        XCTAssertTrue(app.element("tagEditorSheet").appears(timeout: 5))
        XCTAssertTrue(app.buttons["tagRow_Exam"].label.contains("1 document"), app.buttons["tagRow_Exam"].label)
        XCTAssertTrue(app.buttons["tagRow_Biology"].label.contains("0 documents"), app.buttons["tagRow_Biology"].label)
        closeEditor(app)
    }

    /// The editor: create with a colour, rename (the same tag), recolour, delete with the count and the question.
    func testTagEditorCreateRenameRecolourDelete() {
        let app = launchApp(Seed.demoNoPages)
        openTags(app)
        app.textFields["newTagName"].enter("Biology")
        app.buttons["saveTagsButton"].tap()
        XCTAssertTrue(app.textFields["newTagName"].waitForNonExistence(timeout: 5))

        openEditorFromSidebar(app)
        app.buttons["tagNewButton"].tap()
        let field = app.textFields["tagNameField"]
        XCTAssertTrue(field.appears(timeout: 5))
        XCTAssertEqual(field.value as? String, "Tag name", "New tag starts with an empty name field (its placeholder)")
        field.typeText("Botany")
        closeEditor(app)
        XCTAssertTrue(app.buttons["sidebarTag_Botany"].appears(timeout: 5), "Done keeps a name without Return")

        // Rename in place (spaces trimmed) and recolour.
        openEditorFromSidebar(app)
        let row = app.buttons["tagRow_Biology"]
        row.waitAndTap()
        XCTAssertTrue(wait("isSelected == true", row), "tapping the row edits that tag")
        XCTAssertTrue(wait("value == 'Biology'", field))
        field.enter("  Cell Biology \n", clearing: 7)
        let renamed = app.buttons["tagRow_Cell Biology"]
        XCTAssertTrue(renamed.appears(timeout: 5), "renamed in the list")
        app.buttons["tagColor_red"].tap()
        XCTAssertTrue(wait("isSelected == true", app.buttons["tagColor_red"]), "recoloured red")
        shot("tag editor", app)
        closeEditor(app)
        XCTAssertTrue(app.buttons["sidebarTag_Cell Biology"].appears(timeout: 5), "the sidebar shows the new name")
        XCTAssertFalse(app.buttons["sidebarTag_Biology"].exists)

        // Delete: the question names the tag and the documents it is on; Cancel keeps it.
        openEditorFromSidebar(app)
        renamed.waitAndTap()
        XCTAssertTrue(wait("isSelected == true", renamed))
        XCTAssertTrue(app.buttons["tagColor_red"].isSelected)
        app.buttons["tagDeleteButton"].tap()
        let question = app.staticTexts["tagDeleteQuestion"]
        XCTAssertTrue(question.appears(timeout: 5))
        XCTAssertTrue(question.label.contains("Cell Biology"), question.label)
        XCTAssertTrue(question.label.contains("1 document"), question.label)
        XCTAssertTrue(app.staticTexts["tagDeleteMessage"].label.contains("can't be undone"))
        shot("8d delete confirmation with count", app)
        app.buttons["tagDeleteCancel"].tap()
        app.buttons["tagDeleteButton"].waitAndTap()
        app.buttons["tagDeleteConfirm"].tap()
        XCTAssertTrue(wait("exists == false", renamed))
        XCTAssertTrue(app.buttons["tagRow_Botany"].exists, "the other tag stays")
        closeEditor(app)
        XCTAssertFalse(app.buttons["sidebarTag_Cell Biology"].exists, "the tag is gone everywhere")
    }

    /// Page tags from the "…" menu and notebook tags from the library, both listed under the tag in the sidebar.
    /// Data: `Seed.history`.
    func testNotebookAndPageTagsAcrossLibrary() {
        let app = launchApp(Seed.history + ["-MarginTransferTest", "YES"])
        tapMoreItem("Page Tags", app)
        let name = app.textFields["newTagName"]
        name.enter("Biology\n")
        app.buttons["createTagButton"].tap()
        XCTAssertTrue(app.buttons["tagToggle_Biology"].appears(timeout: 5))
        app.buttons["saveTagsButton"].tap()
        tapHome(app)
        let tile = app.buttons["notebookTile_Welcome to Margin"]
        XCTAssertTrue(tile.appears(timeout: 8)); tile.press(forDuration: 0.7)
        app.buttons["Tags…"].tap()
        // The document's list has every tag: a tap puts it on.
        let row = app.buttons["tagToggle_Biology"]
        row.waitAndTap()
        XCTAssertTrue(wait("isSelected == true", row))
        shot("Notebook tag selection", app)
        app.buttons["saveTagsButton"].tap()
        showSidebar(app)
        app.buttons["sidebarTag_Biology"].tap()
        XCTAssertTrue(app.buttons["matchedNotebook_Welcome to Margin"].appears(timeout: 8))
        XCTAssertTrue(app.buttons["matchedPage_1"].exists)
        shot("Tag contains notebook and page", app)
        app.buttons["matchedPage_1"].tap()
        XCTAssertTrue(app.staticTexts["currentPageLabel"].appears(timeout: 5))
    }
}
